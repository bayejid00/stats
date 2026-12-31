#!/bin/bash
# Personal local build: builds the current commit into ~/Downloads/Stats-build, signed with
# your own Apple Development certificate. The bundled fan helper accepts only that certificate.
# Does not modify the repo and does not install anything.
set -euo pipefail
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
OUT="$HOME/Downloads/Stats-build"

xcodebuild -version >/dev/null 2>&1 || { echo "Xcode is not set up. Install it, then run: sudo xcode-select -s /Applications/Xcode.app/Contents/Developer"; exit 1; }
HASH=$(security find-identity -v -p codesigning | awk '/"Apple Development:/{print $2; exit}')
[ -n "$HASH" ] || { echo "No Apple Development certificate found. Create one in Xcode > Settings > Accounts > Manage Certificates."; exit 1; }
[ ! -e "$OUT" ] || { echo "$OUT already exists. Move it away, then run again."; exit 1; }

mkdir -p "$OUT/src"
git -C "$REPO" archive HEAD | tar -x -C "$OUT/src"
cd "$OUT/src"

# Let the fan helper accept only an app signed with your own certificate.
PIN="certificate leaf = H\"$HASH\""
PB=/usr/libexec/PlistBuddy
$PB -c 'Delete :SMAuthorizedClients' -c 'Add :SMAuthorizedClients array' SMC/Helper/Info.plist
plutil -insert SMAuthorizedClients.0 -string "identifier \"eu.exelban.Stats\" and $PIN" SMC/Helper/Info.plist
plutil -replace SMPrivilegedExecutables -json '{}' "Stats/Supporting Files/Info.plist"
plutil -insert 'SMPrivilegedExecutables.eu\.exelban\.Stats\.SMC\.Helper' -string \
  "identifier \"eu.exelban.Stats.SMC.Helper\" and $PIN" "Stats/Supporting Files/Info.plist"

echo "Building..."
if ! xcodebuild -project Stats.xcodeproj -scheme Stats -configuration Release \
  -destination 'generic/platform=macOS' -derivedDataPath "$OUT/dd" \
  build ARCHS="$(uname -m)" CODE_SIGNING_ALLOWED=NO > "$OUT/build.log" 2>&1; then
  grep "error:" "$OUT/build.log" | sort -u | head -20 || true
  echo "BUILD FAILED. Full log: $OUT/build.log"; exit 1
fi

echo "Signing..."
ditto "$OUT/dd/Build/Products/Release/Stats.app" "$OUT/Stats.app"
APP="$OUT/Stats.app"
SANDBOX="$OUT/src/LaunchAtLogin/LaunchAtLogin.entitlements"
sign() { codesign --force --options runtime --timestamp=none --sign "$HASH" "$@"; }
find "$APP/Contents/Library" "$APP/Contents/Resources" -type f -not -path '*.app/*' -print0 |
  while IFS= read -r -d '' f; do
    if file -b "$f" | grep -q Mach-O; then sign -i "$(basename "$f")" "$f"; fi
  done
find "$APP/Contents/Frameworks" -mindepth 1 -maxdepth 1 -print0 | while IFS= read -r -d '' f; do sign "$f"; done
find "$APP/Contents" \( -name '*.app' -o -name '*.appex' \) -print0 |
  while IFS= read -r -d '' f; do sign --entitlements "$SANDBOX" "$f"; done
sign "$APP"

codesign --verify --deep --strict -R="identifier \"eu.exelban.Stats\" and $PIN" "$APP"
codesign --verify --strict -R="identifier \"eu.exelban.Stats.SMC.Helper\" and $PIN" \
  "$APP/Contents/Library/LaunchServices/eu.exelban.Stats.SMC.Helper"
echo "BUILD SUCCEEDED: $APP"
