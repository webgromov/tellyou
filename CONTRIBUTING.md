# Contributing to tellyou

Thanks for looking. tellyou is a small native macOS app with no dependencies beyond the system frameworks.

## Build and run

```bash
./build.sh
open build/tellyou.app
```

Launch it through `open`, not by running the binary: macOS ties the granted permissions to the app bundle. The log is at `~/Library/Logs/tellyou.log`.

## What helps most

- **Translations.** Files in [`Languages/`](Languages) were machine-made. Fix a phrase that reads wrong in your language, or add a language: copy `en.json`, translate the values, keep every `%@`, and add one line to `Lang.swift`.
- **Stock voices.** `Voice.inworldVoices` in [`Speech.swift`](Sources/tellyou/Speech.swift) lists a male and a female voice per language. If a better one exists for your language, change it.
- **Speech and model providers.** A provider is one `case` in `Speech.swift` or one line in `Model.swift`.
- **Bug reports** with the relevant lines of the log and your macOS version.

## Pull requests

- Keep a change small and about one thing.
- There are no automated tests yet, so say how you checked the change on a real Mac.
- Interface text is written in English in the code, wrapped in `t("...")`. Add the new key to `Languages/en.json`; other languages fall back to English until translated.
- Never commit keys. They live in `~/.config/tellyou/config.json`, outside the repository.

## Releasing

For maintainers. The in-app updater takes the file `tellyou.zip` from the latest GitHub release, and the release tag is the version.

```bash
./release.sh 1.2.0
```

It sets the version, builds the app, packs the installer `build/tellyou.dmg` and the update `build/tellyou.zip` with its signature, and prints the two commands that publish them.

It needs two things on the maintainer's Mac: `dmgbuild` (`pip3 install dmgbuild`) for the installer window, and the release key in `~/.config/tellyou/release-key`, made once with `swift tools/sign.swift keygen`. The app carries the public half in `Updater.swift` and takes no update that is not signed with it. Keep a copy of the key somewhere safe: without it no installed copy will accept a new version.

The installer's background is drawn by `swift tools/dmg-background.swift assets/dmg`. To try an update before it is public, serve a release description yourself and start the app with `TELLYOU_UPDATE_FEED` pointing at it.

## License

By contributing you agree that your contribution is licensed under the [Apache License 2.0](LICENSE).
