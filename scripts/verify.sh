#!/bin/bash
# Verify and archive a production Lisan build without installing it.
set -euo pipefail
cd "$(dirname "$0")/.."

root="$(pwd -P)"
output="$root/build/verified"
mkdir -p "$output"
if ! mkdir "$output/.verify-lock" 2>/dev/null; then
    echo "A verification is already running (or left build/verified/.verify-lock behind)." >&2
    exit 1
fi
stage=""
cleanup() {
    if [[ -n "$stage" ]]; then rm -rf "$stage"; fi
    rmdir "$output/.verify-lock"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
stage="$(mktemp -d "$output/.stage.XXXXXX")"

# SwiftPM versions can refresh Package.resolved's derived originHash even
# when the pins are identical. Don't mistake that cache metadata for an edit
# to the inputs being packaged; any other lockfile change is significant.
checkout_state() {
    local status
    status="$(git status --porcelain --untracked-files=normal -- . ':(exclude)Package.resolved')" || return
    if [[ -n "$status" ]]; then
        echo dirty
        return
    fi
    python3 - <<'PYTHON'
import json
import pathlib
import subprocess

try:
    committed = json.loads(subprocess.check_output(["git", "show", "HEAD:Package.resolved"]))
    working = json.loads(pathlib.Path("Package.resolved").read_bytes())
    committed.pop("originHash", None)
    working.pop("originHash", None)
    print("clean" if committed == working else "dirty")
except (OSError, ValueError, subprocess.CalledProcessError):
    print("dirty")
PYTHON
}

commit="$(git rev-parse HEAD)"
if [[ "${GITHUB_ACTIONS:-}" == "true" && -n "${GITHUB_SHA:-}" && "$commit" != "$GITHUB_SHA" ]]; then
    echo "Hosted checkout does not match this run's commit." >&2
    exit 1
fi
source_state="$(checkout_state)"
if [[ "$source_state" != "clean" ]]; then
    if [[ "${GITHUB_ACTIONS:-}" == "true" ]]; then
        echo "Hosted verification requires a clean checkout." >&2
        exit 1
    fi
    echo "Verifying local changes on top of $commit; the commit alone does not reproduce this package."
fi

# build-app.sh uses the same SwiftPM flags for regression tests and the app.
# Keep its intermediate app out of the normal build location and Spotlight.
VOICEBAR_PREVIEW=0 CONFIGURATION=release LISAN_BUILD_OUTPUT="$stage/build" ./scripts/build-app.sh "$@"
if [[ "$commit" != "$(git rev-parse HEAD)" ]]; then
    echo "The checkout moved during verification. Re-run on the intended commit." >&2
    exit 1
fi
if [[ "$(checkout_state)" != "clean" ]]; then
    source_state="dirty"
fi
if [[ "${GITHUB_ACTIONS:-}" == "true" && "$source_state" != "clean" ]]; then
    echo "Hosted verification modified the source checkout." >&2
    exit 1
fi

app="$stage/build/lisan.app"
archive="$stage/lisan.zip"
ditto -c -k --sequesterRsrc --keepParent "$app" "$archive"
# Verify a copy unpacked from the deliverable, not just the staging bundle.
ditto -x -k "$archive" "$stage/unpacked"
verified="$stage/unpacked/lisan.app"
codesign --verify --strict --deep "$verified"

plist="$verified/Contents/Info.plist"
plist_read() { /usr/libexec/PlistBuddy -c "Print :$1" "$plist"; }
bundle_id="$(plist_read CFBundleIdentifier)"
version="$(plist_read CFBundleShortVersionString)"
build_number="$(plist_read CFBundleVersion)"
build_id="$(plist_read LisanBuildID)"
[[ "$bundle_id" == "app.lisan.mac" && "$build_id" =~ ^[0-9a-f]{12}$ ]]
[[ -d "$verified/Contents/Resources/FluidAudio_FluidAudio.bundle" ]]
executable="$verified/Contents/MacOS/$(plist_read CFBundleExecutable)"
binary_sha="$(shasum -a 256 "$executable" | cut -d ' ' -f1)"
archive_sha="$(shasum -a 256 "$archive" | cut -d ' ' -f1)"
signature="$(codesign -dv --verbose=2 "$verified" 2>&1)"
signing_kind="identity-signed"
if [[ "$signature" == *"Signature=adhoc"* ]]; then
    signing_kind="ad-hoc"
fi

receipt="$stage/receipt.json"
python3 - "$receipt" "$commit" "$source_state" "$version" "$build_number" "$bundle_id" "$build_id" "$binary_sha" "$archive_sha" "$signing_kind" <<'PY'
import datetime
import json
import os
import subprocess
import sys

_, output, commit, source_state, version, number, bundle, fingerprint, binary_sha, archive_sha, signature = sys.argv
repo, run_id = os.environ.get("GITHUB_REPOSITORY"), os.environ.get("GITHUB_RUN_ID")
run_url = f"{os.environ.get('GITHUB_SERVER_URL', 'https://github.com')}/{repo}/actions/runs/{run_id}" if repo and run_id else None
receipt = {
    "verified_at_utc": datetime.datetime.now(datetime.timezone.utc).isoformat(timespec="seconds"),
    "commit": commit,
    "checkout": source_state,
    "version": version,
    "build_number": number,
    "bundle_id": bundle,
    "build_fingerprint": fingerprint,
    "signed_executable_sha256": binary_sha,
    "artifact": "build/verified/lisan.zip",
    "artifact_sha256": archive_sha,
    "signing_kind": signature,
    "notarization_checked": False,
    "checks": {"regression_tests": "passed", "production_packaging": "passed", "unpacked_signature": "passed"},
    "swift": subprocess.check_output(["swift", "--version"], text=True).strip(),
    "hosted_run": run_url,
}
with open(output, "w", encoding="utf-8") as stream:
    json.dump(receipt, stream, indent=2)
    stream.write("\n")
PY

# The managed location holds at most a current package and one rollback.
# Only promote a previous package when its on-disk checksum matches its receipt.
if [[ -f "$output/lisan.zip" && -f "$output/receipt.json" ]]; then
    previous_sha="$(shasum -a 256 "$output/lisan.zip" | cut -d ' ' -f1)"
    if previous_receipt_sha="$(plutil -extract artifact_sha256 raw "$output/receipt.json" 2>/dev/null)" &&
       previous_binary_sha="$(plutil -extract signed_executable_sha256 raw "$output/receipt.json" 2>/dev/null)" &&
       [[ "$previous_sha" == "$previous_receipt_sha" && "$previous_binary_sha" != "$binary_sha" ]]; then
        cp -p "$output/lisan.zip" "$stage/lisan-previous.zip"
        mv -f "$stage/lisan-previous.zip" "$output/lisan-previous.zip"
    fi
fi
mv -f "$archive" "$output/lisan.zip"
mv -f "$receipt" "$output/receipt.json"

printf '\nVerified lisan %s (build %s, fingerprint %s)\n' "$version" "$build_number" "$build_id"
printf 'Commit: %s (%s checkout)\n' "$commit" "$source_state"
printf 'Artifact: %s/lisan.zip\nReceipt: %s/receipt.json\n' "$output" "$output"
printf 'Archive SHA-256: %s\n' "$archive_sha"
if [[ "$signing_kind" == "ad-hoc" ]]; then
    echo "Ad-hoc signed development build; not a notarized public release."
fi

if [[ -n "${GITHUB_STEP_SUMMARY:-}" ]]; then
    {
        printf '## Verified Lisan package\n\n'
        printf -- '- Version: %s (build %s)\n' "$version" "$build_number"
        printf -- '- Commit: `%s`\n' "$commit"
        printf -- '- Build fingerprint: `%s`\n' "$build_id"
        printf -- '- Package SHA-256: `%s`\n' "$archive_sha"
        printf -- '- The package was verified on the runner and is not published.\n'
        printf -- '- Signature: %s; notarization not checked.\n' "$signing_kind"
    } >> "$GITHUB_STEP_SUMMARY"
fi
