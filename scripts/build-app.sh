#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

configuration="${CONFIGURATION:-release}"
if [[ "${VOICEBAR_PREVIEW:-0}" != "1" ]]; then
    swift_version="$(swift --version | head -1)"
    if [[ ! "$swift_version" =~ Swift\ version\ ([0-9]+)\.([0-9]+) ]]; then
        echo "Cannot determine the selected Swift toolchain." >&2
        exit 1
    fi
    if (( BASH_REMATCH[1] < 6 || (BASH_REMATCH[1] == 6 && BASH_REMATCH[2] < 2) )); then
        echo "lisan requires Xcode 26+ or current Command Line Tools (Swift 6.2+ and a macOS 26+ SDK)." >&2
        echo "Select it with: sudo xcode-select -s /Applications/Xcode.app/Contents/Developer" >&2
        echo "For a UI-only preview: VOICEBAR_PREVIEW=1 ./scripts/build-app.sh" >&2
        exit 1
    fi
    sdk_path="$(xcrun --show-sdk-path)"
    if [[ ! -d "$sdk_path/System/Library/Frameworks/FoundationModels.framework" ]]; then
        echo "Select an Xcode 26+ SDK containing FoundationModels." >&2
        exit 1
    fi
fi

# Forward optional SwiftPM flags, e.g. --disable-sandbox when the caller already
# runs inside a restricted environment that cannot create a nested sandbox.
./scripts/test.sh "$@"
swift build "$@" -c "$configuration" --product lisan
binary_dir="$(swift build "$@" -c "$configuration" --show-bin-path)"
output="$(pwd)/build"
mkdir -p "$output"
stage="$(mktemp -d "$output/.lisan-stage.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
app="$stage/lisan.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$binary_dir/lisan" "$app/Contents/MacOS/lisan"
cp Resources/Info.plist "$app/Contents/Info.plist"
# Distinguish local builds that share the same marketing version in dictation timing.
binary_hash="$(shasum -a 256 "$app/Contents/MacOS/lisan" | cut -c1-12)"
/usr/libexec/PlistBuddy -c "Add :LisanBuildID string $binary_hash" "$app/Contents/Info.plist"
# Finder and the Dock use the ICNS. The app draws its own menu and Settings mark.
icon_source="$(pwd)/Sources/VoiceBar/Brand/lisan-icon.png"
# ICNS supports PNG representations at each standard and Retina size.
# Resize each distinct pixel size once, including sizes shared by two slots.
xcrun python3 - "$icon_source" "$stage" "$app/Contents/Resources/lisan.icns" <<'PYICON'
from pathlib import Path
import struct
import subprocess
import sys

source, stage, destination = map(Path, sys.argv[1:])
slots = [(16, b"icp4", b"ic11"), (32, b"icp5", b"ic12"), (128, b"ic07", b"ic13"),
         (256, b"ic08", b"ic14"), (512, b"ic09", b"ic10")]
chunks = bytearray()
for size, standard, retina in slots:
    for pixels, tag in ((size, standard), (size * 2, retina)):
        png = stage / f"{pixels}.png"
        if not png.exists():
            subprocess.run(["sips", "-z", str(pixels), str(pixels), source, "--out", png],
                           check=True, stdout=subprocess.DEVNULL)
        data = png.read_bytes()
        chunks.extend(struct.pack(">4sI", tag, 8 + len(data)) + data)
destination.write_bytes(struct.pack(">4sI", b"icns", 8 + len(chunks)) + chunks)
PYICON
if [[ "${VOICEBAR_PREVIEW:-0}" == "1" ]]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier app.lisan.preview" "$app/Contents/Info.plist"
    /usr/libexec/PlistBuddy -c "Set :CFBundleName lisan preview" "$app/Contents/Info.plist"
    /usr/libexec/PlistBuddy -c "Set :CFBundleDisplayName lisan preview" "$app/Contents/Info.plist"
else
    # Incremental builds can retain bundles from removed targets.
    cp -R "$binary_dir/FluidAudio_FluidAudio.bundle" "$app/Contents/Resources/"
fi
codesign --force --sign "${CODE_SIGN_IDENTITY:--}" --options runtime \
    --entitlements Resources/VoiceBar.entitlements "$app"
codesign --verify --strict "$app"

# Publish the signed directory in one operation, including on repeated builds.
# After a swap the exit trap removes the previous bundle from staging.
swift - "$app" "$output/lisan.app" <<'SWIFT'
import Darwin
let source = CommandLine.arguments[1]
let destination = CommandLine.arguments[2]
if renamex_np(source, destination, UInt32(RENAME_EXCL)) != 0 {
    guard errno == EEXIST, renamex_np(source, destination, UInt32(RENAME_SWAP)) == 0 else {
        perror("Publish lisan.app")
        exit(1)
    }
}
SWIFT
echo "Built $output/lisan.app"
echo "Open with: open \"$output/lisan.app\""
