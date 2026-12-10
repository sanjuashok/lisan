# Lisan repository guidance

- Before changing user-visible behavior, read [the product behavior guide](docs/product-behavior.md). Update it when the intended behavior changes, and keep the README's user-facing claims in sync.
- For a Settings layout change, check both missing-permissions and ready states. Attach a screenshot or preview using fictional data only. Never capture API keys, editing instructions, or real notes.
- Use `./scripts/verify.sh` for a production build handoff. Report the receipt, local result, and hosted CI result separately. Never represent a successful local build as a hosted result or as the app currently installed.
- Do not install an artifact, change permission settings, publish, or change branch protection unless the user authorized that action. The user grants macOS permissions. Keep CI packages on the runner; uploading to this public repo is distribution.
- For dictation bugs, start with the local, redacted diagnostic report and add a focused regression when it can capture the failure. Keep physical mic, keyboard permissions, and editor behavior separate from simulated tests.
