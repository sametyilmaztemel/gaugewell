# Taking part

Thank you for looking. Small things can go straight into a pull request. For anything bigger, open an issue first, so that nobody works for nothing.

## Where things are

| Folder | What |
|---|---|
| `desktop/core` | Counting, limits and accounts, in Rust, without a window |
| `desktop/app` | Tray, window and updates, with Tauri |
| `desktop/ui` | The panel, in plain HTML, CSS and JavaScript |
| `mac` | The macOS app, in Swift. It will move into `desktop` |

## Build and try

You need [Rust](https://rustup.rs) and the [Tauri prerequisites](https://v2.tauri.app/start/prerequisites/).

```bash
cd desktop
cargo test --workspace
cargo run -p gaugewell -- --pinned
```

`--pinned` keeps the panel open. `GAUGEWELL_HOME=/some/folder` starts with an empty computer instead of your own data, and `cargo run --example fixture /some/folder` fills it with made-up records.

To change only the panel, run `python3 -m http.server` in `desktop` and open `/dev/preview.html`. `dev/pictures.sh` takes the pictures for the README again.

For the macOS app, see [mac/README.md](mac/README.md).

## Rules that keep it trustworthy

- Only official commands, documented requests and keys that the user enters. No browser cookies, and no sign-in tokens of other apps.
- What could not be read is unknown, never zero.
- A file that cannot be read is set aside or left alone, never overwritten.
- No account emails, keys or paths of real people in tests, pictures or issues.

## A new tool

Say which command or request gives its limits, link its documentation, and add a test with a real answer from which everything private was removed.
