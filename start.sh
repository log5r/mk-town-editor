#!/bin/bash
# Build a Release MKTownEditor.app from the Swift package and open it, optionally with documents.
# See docs/production-launcher.md.
set -euo pipefail

usage() {
    echo "Usage: $0 [rebuild] [FILE ...]" >&2
    exit 2
}

rebuild=false
if [[ $# -gt 0 && "$1" == "rebuild" ]]; then
    rebuild=true
    shift
fi

documents=()
for document in "$@"; do
    if [[ -z "$document" || ! -f "$document" ]]; then
        echo "$0: not a file: '$document'" >&2
        usage
    fi
    [[ "$document" == /* ]] || document="$PWD/$document"
    documents+=("$document")
done

cd -- "$(dirname -- "${BASH_SOURCE[0]}")"

if $rebuild; then
    swift package clean
fi

# swift-driver links through clang with --sysroot, and clang reads the SDK version only from
# -isysroot or SDKROOT, which SwiftPM does not pass on. Without this the executable records the
# deployment target (14.0) as its SDK and AppKit draws the pre-Liquid Glass compatibility look.
# See docs/swiftpm-sdk-version.md.
sdk=$(xcrun --sdk macosx --show-sdk-path)
link_flags=(-Xswiftc -Xclang-linker -Xswiftc -isysroot -Xswiftc -Xclang-linker -Xswiftc "$sdk")
swift build --configuration release "${link_flags[@]}"
products=$(swift build --configuration release "${link_flags[@]}" --show-bin-path)
app="$PWD/.build/MKTownEditor.app"
Tools/make-app-bundle.sh "$products" "$app" > /dev/null

if $rebuild; then
    ./install.sh --app "$app"
fi

# Match the executable path column exactly; the full command line would also match this grep itself.
if ps -axo comm= | grep -Fxq -- "$app/Contents/MacOS/MKTownEditor"; then
    echo "$0: MKTownEditor is already running from $app; quit it to use the new build." >&2
fi

exec open -a "$app" ${documents[@]+"${documents[@]}"}
