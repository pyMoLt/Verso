#!/bin/zsh
# Baut Verso (Release, arm64, Hardened Runtime, keine App-Sandbox).
#
#   scripts/build-dist.sh --install   /Applications/Verso.app ersetzen, mit einem festen Zertifikat signiert
#   scripts/build-dist.sh --release   ../releases: ZIP, DMG und Prüfsummen, ad hoc signiert (für GitHub)
#   beide zusammen sind erlaubt
#
# Warum zwei Signaturen: Mit einem festen Zertifikat erkennt macOS neue Fassungen wieder – Schlüsselbund,
# Mikrofon, Bildschirmaufnahme und Bedienungshilfen fragen dann nicht nach jedem Update. In den öffentlichen
# Paketen hat dieses persönliche Zertifikat (mit Namen) nichts zu suchen; sie bleiben ad hoc signiert.
#
#   VERSO_SIGN_IDENTITY   Zertifikat für --install (Standard: das erste „Apple Development“, sonst ad hoc)
#   VERSO_DERIVED_DATA    Bauordner (Standard: /private/tmp/Verso-Release-DD)
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$(pwd)"
DERIVED="${VERSO_DERIVED_DATA:-/private/tmp/Verso-Release-DD}"
INSTALL=0 RELEASE=0
for argument in "$@"; do
  case "$argument" in
    --install) INSTALL=1 ;;
    --release) RELEASE=1 ;;
    *) echo "Unbekannt: $argument" >&2; exit 2 ;;
  esac
done
(( INSTALL || RELEASE )) || { sed -n '2,8p' "$0"; exit 2; }

xcodebuild -project Verso.xcodeproj -scheme Verso -configuration Release -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath "$DERIVED" CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= CODE_SIGN_STYLE=Manual CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO \
  ENABLE_CODE_COVERAGE=NO CLANG_COVERAGE_MAPPING=NO \
  build | grep -E "error:|BUILD (SUCCEEDED|FAILED)"
BUILT="$DERIVED/Build/Products/Release/Verso.app"
[[ -d "$BUILT" ]] || { echo "Nicht gebaut: $BUILT" >&2; exit 1; }
# Symbole liegen im dSYM; im Paket haben sie samt Ordnerpfaden nichts zu suchen.
strip -x -S "$BUILT/Contents/MacOS/Verso" 2>/dev/null
if grep -qa "$HOME" "$BUILT/Contents/MacOS/Verso"; then echo "Der Benutzerordner steht im Programm" >&2; exit 1; fi
VERSION="$(plutil -extract CFBundleShortVersionString raw "$BUILT/Contents/Info.plist")"
[[ "$VERSION" == *.*.* ]] || VERSION="$VERSION.0"   # Paketnamen wie die Tags: 5.1.0
BUILD="$(plutil -extract CFBundleVersion raw "$BUILT/Contents/Info.plist")"

# Erst der Helfer (ohne die Berechtigungen der App), dann die App; danach prüfen.
sign() {
  local app="$1" identity="$2"
  codesign --force --options runtime --sign "$identity" "$app/Contents/MacOS/phonon-coreml-export"
  codesign --force --options runtime --sign "$identity" --entitlements "$ROOT/Config/Verso.entitlements" "$app"
  codesign --verify --deep --strict "$app"
  codesign -d --entitlements - --xml "$app" 2>/dev/null | grep -q "device.audio-input" || { echo "Mikrofon-Berechtigung fehlt in der Signatur" >&2; exit 1; }
  if codesign -d --entitlements - --xml "$app" 2>/dev/null | grep -q "get-task-allow"; then echo "Debug-Berechtigung in der Signatur" >&2; exit 1; fi
}

if (( RELEASE )); then
  OUT="$(cd "$ROOT/.." && pwd)/releases"; mkdir -p "$OUT"
  STAGE="$(mktemp -d /private/tmp/Verso-release.XXXXXX)"
  ditto "$BUILT" "$STAGE/Verso.app"
  sign "$STAGE/Verso.app" "-"
  NAME="Verso-$VERSION-macos-arm64"
  rm -f "$OUT/$NAME".{zip,dmg,sha256}
  ditto -c -k --sequesterRsrc --keepParent "$STAGE/Verso.app" "$OUT/$NAME.zip"
  ln -s /Applications "$STAGE/Applications"
  hdiutil create -quiet -volname "Verso $VERSION" -srcfolder "$STAGE" -format UDZO -ov "$OUT/$NAME.dmg"
  hdiutil verify -quiet "$OUT/$NAME.dmg"
  (cd "$OUT" && shasum -a 256 "$NAME.zip" "$NAME.dmg" > "$NAME.sha256")
  rm -rf "$STAGE"
  echo "Pakete: $OUT/$NAME.zip und .dmg ($(du -h "$OUT/$NAME.dmg" | cut -f1)), ad hoc signiert"
fi

if (( INSTALL )); then
  IDENTITY="${VERSO_SIGN_IDENTITY:-$(security find-identity -v -p codesigning | sed -n 's/.*"\(Apple Development[^"]*\)".*/\1/p' | head -1)}"
  [[ -n "$IDENTITY" ]] || { IDENTITY="-"; echo "Kein Zertifikat gefunden, signiere ad hoc: macOS fragt dann nach jedem Update erneut."; }
  TARGET=/Applications/Verso.app STAGED=/Applications/.Verso.app.new
  if pgrep -f "^$TARGET/Contents/MacOS/Verso" >/dev/null; then echo "Verso läuft noch. Beende es und starte das Skript erneut." >&2; exit 1; fi
  rm -rf "$STAGED"; ditto "$BUILT" "$STAGED"
  sign "$STAGED" "$IDENTITY"
  rm -rf "$TARGET.old"; [[ -d "$TARGET" ]] && mv "$TARGET" "$TARGET.old"
  if mv "$STAGED" "$TARGET"; then rm -rf "$TARGET.old"; else [[ -d "$TARGET.old" ]] && mv "$TARGET.old" "$TARGET"; echo "Nicht ersetzt, alte Fassung ist wieder da." >&2; exit 1; fi
  # Symbol und Dokumenttypen neu anmelden, sonst zeigt das Dock teils das alte Symbol.
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$TARGET" || true
  echo "Eingesetzt: Verso $VERSION ($BUILD), $([[ "$IDENTITY" == "-" ]] && echo "ad hoc" || echo "festes Zertifikat")"
fi
