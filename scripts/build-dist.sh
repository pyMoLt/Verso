#!/bin/zsh
# Builds an ad-hoc signed Release Lernassist.app (arm64, hardened runtime, no App Sandbox),
# updates /Applications/Lernassist.app (unless --no-install is passed), and packages
# ../releases/LernAssist-4.0.0-macos-arm64.zip.
set -euo pipefail
cd "$(dirname "$0")/.."

ROOT="$(pwd)"
RELEASES_DIR="$(cd "$ROOT/.." && pwd)/releases"
DERIVED="${LERNASSIST_DERIVED_DATA:-/private/tmp/LernAssist-Release-DD}"
VERSION="4.0.0"
ZIP_NAME="LernAssist-${VERSION}-macos-arm64.zip"

echo "Building Lernassist.app (Release, arm64, ad-hoc signed)..."
xcodebuild -project "$ROOT/Lernassist.xcodeproj" \
  -scheme Lernassist \
  -configuration Release \
  -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath "$DERIVED" \
  CODE_SIGN_IDENTITY="-" \
  DEVELOPMENT_TEAM="" \
  CODE_SIGN_STYLE=Manual \
  CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO ENABLE_CODE_COVERAGE=NO CLANG_COVERAGE_MAPPING=NO \
  build | grep -E "error:|BUILD (SUCCEEDED|FAILED)"

APP="$DERIVED/Build/Products/Release/Lernassist.app"
[[ -d "$APP" ]] || { echo "Build failed: $APP not found" >&2; exit 1; }

# Symbols stay in the dSYM; the package must not contain them or any local folder paths.
strip -x -S "$APP/Contents/MacOS/Lernassist" 2>/dev/null
if grep -qa "$HOME" "$APP/Contents/MacOS/Lernassist"; then echo "The binary contains the home folder path" >&2; exit 1; fi
codesign --force --options runtime --preserve-metadata=entitlements --sign - "$APP"
codesign --verify --deep --strict "$APP"

mkdir -p "$RELEASES_DIR"
rm -rf "$RELEASES_DIR/Lernassist.app" "$RELEASES_DIR/$ZIP_NAME"
cp -R "$APP" "$RELEASES_DIR/Lernassist.app"
ditto -c -k --sequesterRsrc --keepParent "$RELEASES_DIR/Lernassist.app" "$RELEASES_DIR/$ZIP_NAME"
echo "Packaged: $RELEASES_DIR/$ZIP_NAME ($(du -sh "$RELEASES_DIR/$ZIP_NAME" | cut -f1))"

if [[ "${1:-}" != "--no-install" ]]; then
  TARGET="/Applications/Lernassist.app"
  STAGED="/Applications/.Lernassist.app.new"
  rm -rf "$STAGED"
  cp -R "$RELEASES_DIR/Lernassist.app" "$STAGED"
  codesign --verify --deep --strict "$STAGED"
  osascript -e 'tell application "Lernassist" to quit' >/dev/null 2>&1 || true
  for _ in {1..10}; do pgrep -f "$TARGET/Contents/MacOS/" >/dev/null || break; sleep 1; done
  if [[ -d "$TARGET" ]]; then
    rm -rf "$TARGET.old"
    mv "$TARGET" "$TARGET.old"
  fi
  if mv "$STAGED" "$TARGET"; then
    rm -rf "$TARGET.old"
    echo "Updated $TARGET"
  else
    [[ -d "$TARGET.old" ]] && mv "$TARGET.old" "$TARGET"
    echo "Failed to update $TARGET; restored previous version." >&2
    exit 1
  fi
fi
