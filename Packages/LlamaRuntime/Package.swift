// swift-tools-version: 6.2
import Foundation
import PackageDescription

// llama.cpp als statische Bibliothek (gebaut von scripts/build-llama.sh). Liegt hier ein selbst gebautes
// XCFramework, gilt das; sonst lädt Xcode das geprüfte ZIP aus den Releases.
let local = FileManager.default.fileExists(atPath: Context.packageDirectory + "/llama.xcframework")

let package = Package(
    name: "LlamaRuntime",
    platforms: [.macOS(.v26)],
    products: [.library(name: "llama", targets: ["llama"])],
    targets: [
        local
            ? .binaryTarget(name: "llama", path: "llama.xcframework")
            : .binaryTarget(name: "llama",
                            url: "https://github.com/pyMoLt/Verso/releases/download/v5.1.1/llama-b13548-macos-arm64.xcframework.zip",
                            checksum: "56729b723a635b702fd99f352888b5330ba8cec618f8fffeb7b581a02a7c3759"),
    ]
)
