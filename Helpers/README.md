# Helpers

`phonon-coreml-export` — the `export_coreml` example of
[gradium-ai/xn-ptts](https://github.com/gradium-ai/xn-ptts) at tag **v0.9.0** (MIT OR Apache-2.0),
built with `RUSTFLAGS="-C target-cpu=apple-m1" cargo build --release -p ptts --example export_coreml`
(arm64, no `hub` feature: it only reads local model folders).
sha256 `03aca8a6…7b892`.

Verso copies it into `Contents/MacOS` (build phase „Embed Helpers“) and uses it to turn a downloaded
Phonon model (40m or 31m) into a Core ML bundle for the Neural Engine
(`SpeechModelInstaller.installPhonon`). No Rust is needed on the user's Mac.
