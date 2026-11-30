import AuthenticationServices
import CryptoKit
import Foundation
import SwiftUI

enum AuthError: LocalizedError {
    case missingClientId, invalidClientId, notSignedIn, stateMismatch, noCode
    case tokenEndpoint(String)

    var errorDescription: String? {
        switch self {
        case .missingClientId: return "Bitte zuerst eine OAuth-Client-ID eintragen."
        case .invalidClientId: return "Die Client-ID muss auf „.apps.googleusercontent.com“ enden."
        case .notSignedIn: return "Nicht bei Google angemeldet."
        case .stateMismatch: return "Ungültige Antwort von Google (state)."
        case .noCode: return "Google hat keinen Autorisierungscode geliefert."
        case .tokenEndpoint(let msg): return "Google-Anmeldung fehlgeschlagen: \(msg)"
        }
    }
}

/// OAuth 2.0 mit PKCE für einen Google-OAuth-Client vom Typ „iOS“ (funktioniert auch für macOS, ohne Client-Secret).
@MainActor
final class GoogleAuth: ObservableObject {
    static let shared = GoogleAuth()

    static let scopes = ["https://www.googleapis.com/auth/tasks", "openid", "email"]

    @Published var clientId: String {
        didSet { UserDefaults.standard.set(clientId.trimmingCharacters(in: .whitespaces), forKey: "googleClientId") }
    }
    @Published private(set) var email: String?
    @Published private(set) var isSignedIn: Bool

    private var refreshToken: String?
    private var accessToken: String?
    private var accessTokenExpiry = Date.distantPast
    private var refreshTask: Task<String, Error>?

    private init() {
        clientId = UserDefaults.standard.string(forKey: "googleClientId") ?? ""
        refreshToken = Keychain.get("refresh_token")
        email = UserDefaults.standard.string(forKey: "googleEmail")
        isSignedIn = refreshToken != nil
    }

    /// "123-abc.apps.googleusercontent.com" → "com.googleusercontent.apps.123-abc"
    var redirectScheme: String? {
        let suffix = ".apps.googleusercontent.com"
        let id = clientId.trimmingCharacters(in: .whitespaces)
        guard id.hasSuffix(suffix) else { return nil }
        return "com.googleusercontent.apps." + id.dropLast(suffix.count)
    }

    private var redirectURI: String? { redirectScheme.map { "\($0):/oauth2redirect" } }

    func signIn(using session: WebAuthenticationSession) async throws {
        let id = clientId.trimmingCharacters(in: .whitespaces)
        guard !id.isEmpty else { throw AuthError.missingClientId }
        guard let scheme = redirectScheme, let redirectURI else { throw AuthError.invalidClientId }

        let verifier = Self.randomURLSafe(64)
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64URLEncoded
        let state = Self.randomURLSafe(24)

        var comps = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        comps.queryItems = [
            .init(name: "client_id", value: id),
            .init(name: "redirect_uri", value: redirectURI),
            .init(name: "response_type", value: "code"),
            .init(name: "scope", value: Self.scopes.joined(separator: " ")),
            .init(name: "code_challenge", value: challenge),
            .init(name: "code_challenge_method", value: "S256"),
            .init(name: "state", value: state),
            .init(name: "access_type", value: "offline"),
            .init(name: "prompt", value: "consent"),
        ]

        let callback = try await session.authenticate(using: comps.url!, callbackURLScheme: scheme,
                                                      preferredBrowserSession: .shared)
        let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        if let err = items.first(where: { $0.name == "error" })?.value { throw AuthError.tokenEndpoint(err) }
        guard items.first(where: { $0.name == "state" })?.value == state else { throw AuthError.stateMismatch }
        guard let code = items.first(where: { $0.name == "code" })?.value else { throw AuthError.noCode }

        let json = try await tokenRequest([
            "code": code, "client_id": id, "redirect_uri": redirectURI,
            "grant_type": "authorization_code", "code_verifier": verifier,
        ])
        guard let refresh = json["refresh_token"] as? String else {
            throw AuthError.tokenEndpoint("kein Refresh-Token erhalten")
        }
        refreshToken = refresh
        Keychain.set(refresh, for: "refresh_token")
        applyAccessToken(json)
        if let idToken = json["id_token"] as? String { email = Self.email(fromIDToken: idToken) }
        UserDefaults.standard.set(email, forKey: "googleEmail")
        isSignedIn = true
    }

    func signOut() {
        if let token = refreshToken {
            // Token bei Google widerrufen (best effort)
            var req = URLRequest(url: URL(string: "https://oauth2.googleapis.com/revoke?token=\(token)")!)
            req.httpMethod = "POST"
            URLSession.shared.dataTask(with: req).resume()
        }
        refreshToken = nil
        accessToken = nil
        accessTokenExpiry = .distantPast
        Keychain.set(nil, for: "refresh_token")
        UserDefaults.standard.removeObject(forKey: "googleEmail")
        email = nil
        isSignedIn = false
    }

    /// Gültiges Access-Token; erneuert es bei Bedarf über das Refresh-Token.
    func validAccessToken(forceRefresh: Bool = false) async throws -> String {
        if !forceRefresh, let accessToken, accessTokenExpiry > Date().addingTimeInterval(60) {
            return accessToken
        }
        if let refreshTask { return try await refreshTask.value }
        guard let refreshToken else { throw AuthError.notSignedIn }
        let id = clientId.trimmingCharacters(in: .whitespaces)
        let task = Task { () throws -> String in
            let json = try await self.tokenRequest([
                "client_id": id, "refresh_token": refreshToken, "grant_type": "refresh_token",
            ])
            self.applyAccessToken(json)
            guard let token = self.accessToken else { throw AuthError.tokenEndpoint("kein Access-Token") }
            return token
        }
        refreshTask = task
        defer { refreshTask = nil }
        do {
            return try await task.value
        } catch AuthError.tokenEndpoint(let msg) where msg.contains("invalid_grant") {
            // Refresh-Token widerrufen oder abgelaufen → neu anmelden
            signOut()
            throw AuthError.notSignedIn
        }
    }

    private func applyAccessToken(_ json: [String: Any]) {
        accessToken = json["access_token"] as? String
        let expiresIn = (json["expires_in"] as? Double) ?? 3000
        accessTokenExpiry = Date().addingTimeInterval(expiresIn)
    }

    private func tokenRequest(_ params: [String: String]) async throws -> [String: Any] {
        var req = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        req.httpBody = params.map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")" }
            .joined(separator: "&").data(using: .utf8)
        let (data, response) = try await URLSession.shared.data(for: req)
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            let err = (json["error"] as? String) ?? "HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)"
            let desc = (json["error_description"] as? String).map { " – \($0)" } ?? ""
            throw AuthError.tokenEndpoint(err + desc)
        }
        return json
    }

    private static func randomURLSafe(_ bytes: Int) -> String {
        var data = Data(count: bytes)
        _ = data.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, bytes, $0.baseAddress!) }
        return data.base64URLEncoded
    }

    private static func email(fromIDToken token: String) -> String? {
        let parts = token.split(separator: ".")
        guard parts.count >= 2 else { return nil }
        var b64 = String(parts[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while b64.count % 4 != 0 { b64 += "=" }
        guard let data = Data(base64Encoded: b64),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return json["email"] as? String
    }
}

extension Data {
    var base64URLEncoded: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
