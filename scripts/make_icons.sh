#!/bin/zsh
# Rendert Verso/Verso.icon (Icon Composer) mit Apples ictool:
#  - alle Größen von AppIcon.appiconset (Rückfall für ältere Werkzeuge; das Target nutzt Verso.icon)
#  - Vorschauen in hell, dunkel und getönt nach design/icon/
# Die Ebenen liegen als SVG in Verso/Verso.icon/Assets (Kopie in design/icon/).
set -e
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ICTOOL="${ICTOOL:-/Applications/Xcode.app/Contents/Applications/Icon Composer.app/Contents/Executables/ictool}"
ICON="$ROOT/Verso/Verso.icon"
OUT="$ROOT/Verso/Assets.xcassets/AppIcon.appiconset"
render() { "$ICTOOL" "$ICON" --export-image --output-file "$1" --platform macOS --rendition "$2" --width "$3" --height "$3" --scale 1 >/dev/null; }
find "$OUT" -maxdepth 1 \( -name "*.png" -o -name "*.jpeg" -o -name "*.jpg" \) -delete
images=""
for s in 16 32 128 256 512; do
  for scale in 1 2; do
    px=$((s * scale)); name="icon_${s}x${s}@${scale}x.png"
    render "$OUT/$name" Default $px
    images="$images{\"idiom\":\"mac\",\"size\":\"${s}x${s}\",\"scale\":\"${scale}x\",\"filename\":\"$name\"},"
  done
done
echo "{\"images\":[${images%,}],\"info\":{\"version\":1,\"author\":\"make_icons.sh\"}}" > "$OUT/Contents.json"
render "$ROOT/design/icon/preview_light.png" Default 512
render "$ROOT/design/icon/preview_dark.png" Dark 512
render "$ROOT/design/icon/preview_tinted.png" TintedLight 512
render "$ROOT/design/icon/preview_tinted_dark.png" TintedDark 512
echo "Icons erzeugt: $OUT und design/icon/preview_*.png"
