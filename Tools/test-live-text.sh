#!/bin/bash
# The app builds with Xcode 27. Exercise the same VisionKit code and tests on the
# older runtime without requiring that toolchain to compile the rest of the app.
set -euo pipefail
cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.."
package=$(mktemp -d "${TMPDIR:-/tmp}/mktown-live-text.XXXXXXXX")
trap 'rm -rf -- "$package"' EXIT

mkdir -p "$package/Sources/MKTownEditor" "$package/Tests/MKTownEditorTests"
cp Sources/MKTownEditor/ImageTextRecognizer.swift "$package/Sources/MKTownEditor/"
cp Tests/MKTownEditorTests/ImageTextRecognizerTests.swift "$package/Tests/MKTownEditorTests/"
cat > "$package/Package.swift" <<'SWIFT'
// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "LiveTextTests",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "MKTownEditor"),
        .testTarget(name: "MKTownEditorTests", dependencies: ["MKTownEditor"])
    ]
)
SWIFT
swift test --package-path "$package"
