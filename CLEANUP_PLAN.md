# Lisan code cleanup plan

Reviewed December 4, 2026 against commit `9ba5e7e`.

## Proposed changes

| Order | Change | Evidence and verification |
| --- | --- | --- |
| 1 | Delete `AppState.lastTranscript`, its assignment in `DictationController.finish()`, and `SpeechService.cleanupDescription`. | The transcript property has one writer and zero readers. The delivery path passes the local `cleaned` string directly to insertion and Notes. The description has zero callers. Run the existing insertion, Notes, and OpenRouter checks. |
| 2 | Remove the dormant insertion diagnostic from `DictationController.swift`. | Only `startInsertionTest()` can set `insertionTestActive` to true. No menu, Settings control, command-line flag, or test calls it. Remove the flag and its branches in `begin()`, `finish()`, and `cancel()`. Exercise the separate Settings **Test shortcut** button, real dictation into TextEdit, and saving a note with no field focused. |
| 3 | Retire `HoldTracker` from `Sources/VoiceBarCore/DictationCore.swift`. | Only two tests instantiate it. The app uses `ShortcutRecognizer`. Check that duplicate key events produce one start and one stop, and that the next hold works after a reset, using the production recognizer. Then delete the obsolete helper and its test registrations. |
| 4 | Remove two unused copies of the full-size icon from the packaged app. | The app and preview draw the brand with `BrandIcon.menuBarImage()`. Both package manifests copy the source PNG into a SwiftPM resource bundle, and `scripts/build-app.sh` copies the same PNG into the app again. Keep the artwork as the input for generating `lisan.icns`, exclude it from the Swift target, and remove the standalone copy step. Build into an empty staging directory so stale files cannot ship. Verify Finder, the menu bar, the preview, the code signature, and the FluidAudio resource bundle. Expected saving is roughly 2.8 MiB per app. |
| 5 | Run the regression suite once per CI production build. | `.github/workflows/macos.yml` runs `scripts/test.sh` directly and then runs `scripts/build-app.sh`, which invokes the same suite. Remove the standalone workflow step and retain the packaging gate. Verify a test failure stops packaging and a successful CI run executes both test commands once. |

## Validation

Make the changes in small commits. Run the existing regression suite through the production packaging script, then build the preview with `VOICEBAR_PREVIEW=1` in a separate scratch directory. Smoke-test Bluetooth dictation, the custom shortcut action, typing into a focused field, and saving a note when no field is focused. Compare the packaged resource list and on-disk size before and after the icon change.

The VoiceBar preferences migration, both Swift toolchain manifests, and the Bluetooth recovery code have active callers or documented compatibility roles. Preserve them during this cleanup.
