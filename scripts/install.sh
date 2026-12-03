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
# Build-Kopien abmelden und löschen: sonst schlägt Spotlight GTasks mehrfach vor, das Widget erscheint
# doppelt, und eine zweite Kopie startet als eigener Prozess neben der installierten App
LSREG=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
for old in build/Build/Products/*/GTasks.app build/Build/Products/*/GTasksWidget.appex; do
  [ -d "$old" ] || continue
  "$LSREG" -u "$old" >/dev/null 2>&1 || true
  rm -rf "$old"
done
"$LSREG" -f /Applications/GTasks.app
open /Applications/GTasks.app
echo "GTasks installiert: /Applications/GTasks.app"
