#!/bin/zsh
# Baut llama.cpp (Metal, arm64) als statisches XCFramework für die lokalen Reranker.
#
#   scripts/build-llama.sh            Packages/LlamaRuntime/llama.xcframework und das ZIP daneben
#
# Nur nötig, um die Bibliothek zu aktualisieren: Xcode lädt sonst das fertige ZIP aus den GitHub-Releases.
# Statisch statt als Framework, damit die Hardened Runtime der App keine Ausnahme für fremde
# Bibliotheken braucht. Benötigt cmake (und nutzt ninja, wenn vorhanden).
#
#   LLAMA_WORK   Arbeitsordner für Quelltext und Bau (Standard: ein Temp-Ordner, der danach gelöscht wird)
set -euo pipefail
TAG=b13548
COMMIT=18e1bd7e513971330432b4d0f5b217cf5237dbc1

PACKAGE="$(cd "$(dirname "$0")/../Packages/LlamaRuntime" && pwd)"
if [[ -n "${LLAMA_WORK:-}" ]]; then WORK="$LLAMA_WORK"; mkdir -p "$WORK"; else WORK="$(mktemp -d /private/tmp/llama-build.XXXXXX)"; trap 'rm -rf "$WORK"' EXIT; fi
command -v cmake >/dev/null || { echo "cmake fehlt (z. B. brew install cmake)" >&2; exit 1; }

SOURCE="$WORK/llama.cpp" BUILD="$WORK/build" STAGE="$WORK/stage"
[[ -d "$SOURCE" ]] || git -c advice.detachedHead=false clone --quiet --depth 1 --branch "$TAG" https://github.com/ggml-org/llama.cpp "$SOURCE"
[[ "$(git -C "$SOURCE" rev-parse HEAD)" == "$COMMIT" ]] || { echo "$TAG gehört nicht zu Commit $COMMIT" >&2; exit 1; }

# Ordnernamen des Baurechners haben in der Bibliothek nichts zu suchen.
MAP="-ffile-prefix-map=$SOURCE=llama.cpp -ffile-prefix-map=$BUILD=build"
cmake -S "$SOURCE" -B "$BUILD" -G "$(command -v ninja >/dev/null && echo Ninja || echo 'Unix Makefiles')" \
  -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=26.0 \
  -DCMAKE_C_FLAGS="$MAP" -DCMAKE_CXX_FLAGS="$MAP" -DCMAKE_OBJC_FLAGS="$MAP" -DCMAKE_ASM_FLAGS="$MAP" \
  -DBUILD_SHARED_LIBS=OFF -DGGML_METAL=ON -DGGML_METAL_EMBED_LIBRARY=ON -DGGML_NATIVE=OFF \
  -DLLAMA_BUILD_COMMON=OFF -DLLAMA_BUILD_TOOLS=OFF -DLLAMA_BUILD_SERVER=OFF -DLLAMA_BUILD_EXAMPLES=OFF \
  -DLLAMA_BUILD_TESTS=OFF -DLLAMA_BUILD_APP=OFF -DLLAMA_BUILD_UI=OFF -DLLAMA_BUILD_MTMD=OFF -DLLAMA_OPENSSL=OFF >/dev/null
cmake --build "$BUILD" --config Release -j "$(sysctl -n hw.ncpu)" --target llama >/dev/null

rm -rf "$STAGE"; mkdir -p "$STAGE/include/llama"   # Unterordner: Andere Pakete bringen auch eine module.modulemap mit
xcrun libtool -static -no_warning_for_no_symbols -o "$STAGE/libllama.a" "${(@f)$(find "$BUILD" -name '*.a')}"
xcrun strip -S -x "$STAGE/libllama.a"
if grep -qa "$HOME" "$STAGE/libllama.a"; then echo "Der Benutzerordner steht in der Bibliothek" >&2; exit 1; fi
cp "$SOURCE/include/llama.h" "$SOURCE"/ggml/include/{ggml,ggml-alloc,ggml-backend,ggml-cpu,ggml-opt,gguf}.h "$STAGE/include/llama/"
cat > "$STAGE/include/llama/module.modulemap" <<'MAP'
module llama {
    header "llama.h"
    header "gguf.h"
    link "c++"
    link framework "Accelerate"
    link framework "Foundation"
    link framework "Metal"
    export *
}
MAP
cp "$SOURCE/LICENSE" "$PACKAGE/LICENSE-llama.cpp"
rm -rf "$PACKAGE/llama.xcframework"
xcodebuild -create-xcframework -library "$STAGE/libllama.a" -headers "$STAGE/include" -output "$PACKAGE/llama.xcframework" >/dev/null
ZIP="$PACKAGE/llama-$TAG-macos-arm64.xcframework.zip"
rm -f "$ZIP"; (cd "$PACKAGE" && ditto -c -k --keepParent llama.xcframework "$ZIP")
echo "llama.cpp $TAG: $(du -h "$ZIP" | cut -f1), Prüfsumme $(swift package compute-checksum "$ZIP")"
