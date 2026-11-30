#!/bin/zsh
# Baut GTasks (Release) und installiert es nach /Applications.
# Nutzung: ./scripts/install.sh
set -euo pipefail
cd "$(dirname "$0")/.."

export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
command -v xcodegen >/dev/null && xcodegen generate -q

xcodebuild -project GTasks.xcodeproj -scheme GTasks -configuration Release \
  -derivedDataPath build -allowProvisioningUpdates -quiet build

APP="build/Build/Products/Release/GTasks.app"
osascript -e 'quit app "GTasks"' 2>/dev/null || true
sleep 1
rm -rf /Applications/GTasks.app
ditto "$APP" /Applications/GTasks.app
# Alte Debug-Builds abmelden, damit das Widget nicht doppelt in der Galerie erscheint
LSREG=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
for old in build/Build/Products/Debug/GTasks.app; do
  [ -d "$old" ] && "$LSREG" -u "$old" >/dev/null 2>&1 || true
done
"$LSREG" -f /Applications/GTasks.app
open /Applications/GTasks.app
echo "GTasks installiert: /Applications/GTasks.app"
