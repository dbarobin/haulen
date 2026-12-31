# Developing Haulen

You need Xcode 26 or later and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).

```sh
scripts/test.sh                         # rules, arguments, strings and colors
xcodegen && open Haulen.xcodeproj       # the app
scripts/build.sh                        # universal installers in build/out
```

There are no third-party packages. Run `xcodegen` again after adding or removing files in `App`; the project file is generated and not in Git.

`scripts/test.sh --live` also downloads from a server on this Mac with the installed aria2. `--network` adds a real torrent and a real video.

A debug build draws every screen with sample data: `Haulen --snapshots <folder>`. The README pictures come from there.

## Architecture

| Path | Contents |
|---|---|
| `Packages/HaulenKit/Sources/HaulenCore` | Models, link recognition, tag rules, schedule, limits, settings; no processes or network |
| `…/HaulenEngine` | aria2, yt-dlp, ffmpeg, installer, proxies, port mapping, search, and `TransferCenter`, which runs the queue |
| `…/HaulenUI` | Everything you see, and `AppCoordinator` for windows, menu bar and Dock |
| `App` | `main.swift`, strings and icons |
| `browser-extension` | The extensions, which only send `haulen://add?url=…` |

## Rules

- **Programs are started with argument arrays**, never through a shell.
- **Secrets stay out of arguments, files and logs.** aria2 reads its settings from a pipe-like file that is already unlinked; passwords are in the Keychain. `Redactor` cleans what is logged.
- **Haulen stops only the aria2c it started**, found by process id, start time and marker.
- **Only flags in the program's own help.** aria2 has no µTP, NAT-PMP or UPnP; `PortMapper` does the port mapping.
- **No red**, not in icons, errors or buttons. macOS draws Dock badges and destructive buttons in red, so Haulen draws its own. Colors come from `Theme`.
- **Every string is in `App/Resources/Localizable.xcstrings`**, in English and Chinese.

Tests check the last three.

## Releasing

```sh
scripts/version.sh 0.2.0
git commit -am "Release 0.2.0" && git tag v0.2.0
git push origin main v0.2.0
```

Write the release notes in `.github/release-notes/v0.2.0.md` before you tag; without that file, GitHub generates them. Pushing a `v*` tag builds the installers, creates a GitHub Release with `SHA256SUMS.txt`, and commits the new version and checksum to `Casks/haulen.rb`. To redo the last step by hand, run `scripts/update-cask.sh 0.2.0`.

Releases are signed ad hoc. To sign with a Developer ID and notarize, add the repository secrets `APPLE_CERTIFICATE` (a base64 `.p12`), `APPLE_CERTIFICATE_PASSWORD`, `APPLE_SIGNING_IDENTITY`, `APPLE_ID`, `APPLE_PASSWORD` and `APPLE_TEAM_ID`.

After editing `assets/logo/haulen.svg`, run `swift scripts/make-icons.swift`.
