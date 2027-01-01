# Taking part

Thank you for looking. Small things can go straight into a pull request. For anything bigger, open an issue first, so that nobody works for nothing.

## Where things are

| Folder | What |
|---|---|
| `core` | Counting, limits, accounts, profiles and server, in Rust, without a window |
| `app` | Tray or menu bar, window and updates, with Tauri |
| `ui` | The panel, in plain HTML, CSS and JavaScript |
| `dev` | Made-up data, pictures, packages and releases |

[HOW-IT-WORKS.md](HOW-IT-WORKS.md) says where the numbers come from.

## Build and try

You need [Rust](https://rustup.rs) and the [Tauri prerequisites](https://v2.tauri.app/start/prerequisites/).

```bash
cargo test --workspace
cargo run -p gaugewell -- --pinned
```

`--pinned` keeps the panel open. `GAUGEWELL_HOME=/some/folder` starts with an empty computer instead of your own data, and `cargo run --example fixture /some/folder` fills it with made-up records.

To change only the panel, run `python3 -m http.server` and open `/dev/preview.html`. `?mac` and `?server` show more parts. `dev/pictures.sh` takes the pictures for the README again.

`dev/package-mac.sh` builds the macOS package and `dev/package-linux.sh` the Linux ones. Linux needs `libwebkit2gtk-4.1-dev libayatana-appindicator3-dev librsvg2-dev libxdo-dev libdbus-1-dev` first.

## Release

Raise the version in `Cargo.toml` and `app/tauri.conf.json`, describe it in `CHANGELOG.md`, and push a tag such as `v1.1.0`. CI builds, tries, signs and publishes it (`dev/mac-signing.sh` set up the Apple certificate once), and then updates an installed older version to it.

## Rules that keep it trustworthy

- Only official commands, documented requests and keys that the user enters. No browser cookies, and no sign-in tokens of other apps.
- What could not be read is unknown, never zero.
- A file that cannot be read is set aside or left alone, never overwritten.
- No account emails, keys or paths of real people in tests, pictures or issues.

## A new tool

Say which command or request gives its limits, link its documentation, and add a test with a real answer from which everything private was removed.
