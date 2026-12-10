# Product behavior

These are the user-facing expectations for Lisan, not a list of every implementation detail. Update this guide and the README together when a behavior changes.

## Dictation

- Hold the configured shortcut to dictate and release to finish. Local Parakeet transcription starts during speech and the provisional preview appears as words become available. Live text is on by default; very short or interrupted sessions can use full-recording recognition.
- Opening a configured app or Shortcut takes precedence when its action key is pressed during the hold. Canceling must not paste text or create a new note.
- Insert into the original editable field if the target remains valid. Without an editable field, or when the user explicitly chooses Note, save one note instead. A paste dispatched to an editor that cannot expose its contents is not proof that the text appeared.
- Describe basic on-device cleanup and optional OpenRouter in public material. Do not promise Apple Intelligence as a feature or a requirement. OpenRouter is opt-in and uses the user's own key; dictation audio stays on the Mac.

## Settings

1. Show **Permissions** at the top only while an applicable permission is missing. Name the missing access, point to the right macOS pane, and recheck when the user returns. The user grants access to the copy they actually run.
2. Put **Hold to dictate**, then **Shortcut actions**, above speech recognition, post-processing, and Launch at login.
3. Keep **Your notes** at the bottom. Do not add a general Troubleshooting or Dictation timing section back into Settings.

## Notes and diagnostics

- Notes are text in local SQLite. A note is saved once; Markdown is an explicit export, not a second automatic write. Existing exports are independent copies and are not erased by deleting notes in Lisan.
- The copyable report describes the latest attempt using coarse stages, not content. Do not include audio, transcript, credentials, clipboard contents, window titles, or raw errors. Never send a report automatically.
- A local build receipt identifies a candidate artifact. It does not establish hosted CI, the installed build, permissions, or real-device behavior.

## Reviewing a change

- For Settings work, show the missing-permissions and fully ready layouts using fictional preview data. Check that the requested sections kept their order and that neither screenshots nor review artifacts disclose personal settings.
- For an installer or launch change, distinguish automatic checks from any real macOS permission grant or microphone test. For a dictation bug, record the first failing stage and keep a focused test once it can reproduce the issue.
- Keep README claims scoped to behavior people can use. Put historical diagnostics and benchmark details in development notes, not the product feature list.
