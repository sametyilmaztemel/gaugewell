# Gaugewell

A tray app that shows how many tokens your AI coding tools use and what is left of your limits. This is the first trial version, for Windows 10 and 11. macOS and Linux will come from the same code.

Not affiliated with Anthropic, OpenAI or any other provider.

## What it shows

- Claude Code tokens per account and model: today, 7 days, 30 days and everything.
- A chart of the last 7 to 120 days. Point at a day for its details.
- Live limits of Claude and Codex accounts, and of OpenCode Go.
- OpenRouter and DeepSeek balances.

If Claude Code or Codex is already signed in on the computer, its limits appear by themselves. Others are added with "Add account". Older Claude Code records are counted at the first start. From then on the app keeps its own history, because Claude Code deletes its records after a while.

Tokens come from the records that Claude Code and the Code tab of the Claude app leave on the computer. Chats on claude.ai leave none. Claude Code inside WSL is not read yet.

## Install on Windows

Open `Gaugewell_…_x64-setup.exe`. It installs for your user only and needs no administrator. The trial version is not signed, so Windows may say that it protected your PC: choose "More info", then "Run anyway". If Smart App Control is on, Windows 11 does not run unsigned apps at all.

When a newer version is out, the panel offers it. Press Update, and the app installs it and starts again. It accepts only files signed with Gaugewell's own key.

The app sits in the tray, next to the clock. New icons are often behind the small arrow there.

To uninstall, first remove your API keys in the app's settings, because Windows keeps them in its Credential Manager. Then use Settings › Apps, and tick the box for deleting the app's data if you want the history gone too.

## Privacy

Everything stays on your computer. The app itself connects to GitHub once a day to look for a newer version, which you can switch off in its settings, and to OpenCode, OpenRouter and DeepSeek, only if you added a key for it. Claude and Codex limits are read by running the official `claude` and `codex` tools, which keep their own sign-ins. The app does not read those credentials.

Its files are in `%LOCALAPPDATA%\app.gaugewell.desktop`: token counts, times, models, session ids, account emails and file paths, but no conversation text. Accounts that you sign in inside the app get a folder of their own there, in which the official tool keeps its credential. Don't share that folder. API keys are in the Credential Manager.

## Development

```bash
cargo test --workspace
cargo run --release --example report        # the totals of this computer as JSON
cargo run -p gaugewell -- --pinned          # the app, with its panel open
python3 -m http.server                      # then open /dev/preview.html: the panel with made-up data
```

To release, raise the version in `Cargo.toml` and `app/tauri.conf.json`, describe it in `CHANGELOG.md`, and push a tag such as `v0.2.0`. CI builds, tries, signs and publishes it, and then updates an installed older version to it.

`GAUGEWELL_HOME` puts everything under one folder, for trying the app without your own data. `core` counts and reads limits, `app` is the tray and the window, `ui` is the panel. CI builds the installer, installs it on Windows, runs it with made-up data and takes pictures.

The limit pace calculation comes from [OpenUsage](https://github.com/robinebers/openusage), see [THIRD_PARTY.md](../THIRD_PARTY.md).
