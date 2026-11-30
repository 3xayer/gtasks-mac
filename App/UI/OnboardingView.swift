import AuthenticationServices
import SwiftUI

struct OnboardingView: View {
    @EnvironmentObject private var auth: GoogleAuth
    @EnvironmentObject private var sync: SyncCoordinator
    @Environment(\.webAuthenticationSession) private var webAuth
    @State private var error: String?
    @State private var busy = false

    var body: some View {
        VStack(spacing: 22) {
            Image(systemName: "checklist")
                .font(.system(size: 56))
                .foregroundStyle(Color.accentColor)
            Text("Willkommen bei GTasks").font(.largeTitle.bold())
            Text("Deine Google-Aufgaben auf dem Mac – mit Widgets, Mitteilungen und Abgleich mit Apple Erinnerungen.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .frame(maxWidth: 440)

            VStack(alignment: .leading, spacing: 10) {
                Text("OAuth-Client-ID aus der Google Cloud Console (Typ „iOS“):")
                    .font(.callout)
                TextField("123456-abc.apps.googleusercontent.com", text: $auth.clientId)
                    .textFieldStyle(.roundedBorder)
                Text("Anleitung: README auf github.com/3xayer/gtasks-mac")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: 440)

            Button {
                signIn()
            } label: {
                if busy { ProgressView().controlSize(.small) } else { Text("Mit Google anmelden") }
            }
            .controlSize(.large)
            .buttonStyle(.borderedProminent)
            .disabled(auth.clientId.trimmingCharacters(in: .whitespaces).isEmpty || busy)

            if let error {
                Text(error).foregroundStyle(.red).font(.callout).frame(maxWidth: 440)
            }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func signIn() {
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do {
                try await auth.signIn(using: webAuth)
                sync.scheduleSync(delay: 0, full: true)
            } catch let e as ASWebAuthenticationSessionError where e.code == .canceledLogin {
                // abgebrochen
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
