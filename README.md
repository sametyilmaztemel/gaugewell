<div align="center">

<img src="app/icons/icon.png" alt="" width="96">

# Gaugewell

**Know what your AI coding tools use, and what is left, before they stop you.**

[![Release](https://img.shields.io/github/v/release/sametyilmaztemel/gaugewell?filter=v*&label=release&color=33d4ab)](https://github.com/sametyilmaztemel/gaugewell/releases/latest)
[![Build](https://github.com/sametyilmaztemel/gaugewell/actions/workflows/build.yml/badge.svg?branch=main)](https://github.com/sametyilmaztemel/gaugewell/actions/workflows/build.yml)
[![License](https://img.shields.io/badge/license-MIT-blue)](LICENSE)

[**Download for Windows, macOS and Linux**](https://github.com/sametyilmaztemel/gaugewell/releases/latest) · [Roadmap](https://github.com/sametyilmaztemel/gaugewell/issues/15)

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/panel-dark.png">
  <img src="docs/panel-light.png" alt="The Gaugewell panel: tokens today, two Claude accounts with their limits, a chart of daily use, and Codex, OpenCode Go and DeepSeek" width="420">
</picture>

</div>

Gaugewell sits in the tray or the menu bar. One click shows how many tokens you used, on which account, and how much of each limit is left. Free, open source, and everything stays on your computer.

## Every limit in one place

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/limits-dark.png">
  <img src="docs/limits-light.png" alt="Limits of Claude, Codex and OpenCode Go with the share left and the time until they reset" width="400" align="right">
</picture>

See what is left of the 5-hour and weekly limits, and when they reset. A bar turns orange when you are on the way to run out early, and red when little is left.

If Claude Code or Codex is already signed in on your computer, its limits appear by themselves. Work and personal accounts stand side by side.

<br clear="both">

## Every day at a glance

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/chart-dark.png">
  <img src="docs/chart-light.png" alt="A chart of the last 30 days with the details of one day" width="400" align="right">
</picture>

Look back 7 to 120 days. Point at a day to see what each account used. Older records are counted at the first start, and from then on Gaugewell keeps its own history, because Claude Code deletes its records after a while.

<br clear="both">

## Limits over time

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/history-dark.png">
  <img src="docs/history-light.png" alt="A chart of a weekly limit over the last 30 days, with the days on which it was used up in red" width="400" align="right">
</picture>

Pick a limit above the chart to see how far it was used on each day. Red is a day on which it ran out. Providers only tell what is left now, so this history starts when you install Gaugewell. On a Mac, readings that the Claude app has noted itself are added.

<br clear="both">

## Down to the model

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/models-dark.png">
  <img src="docs/models-light.png" alt="One account opened: output, input, cache and the tokens of each model" width="400" align="right">
</picture>

Open an account for its output, input, cache and models. Most of a total is usually cache: every turn reads the conversation again.

<br clear="both">

## What works today

| | Windows | macOS | Linux |
|---|:-:|:-:|:-:|
| Claude Code tokens by account, model and day | ✓ | ✓ | ✓ |
| Claude and Codex limits | ✓ | ✓ | ✓ |
| OpenCode Go limits, OpenRouter and DeepSeek balance | ✓ | ✓ | ✓ |
| Updates inside the app | ✓ | ✓ | ✓ |
| Total beside the icon | | ✓ | on desktops that show it |
| Open, close and update several Claude Desktop profiles | | ✓ | |

See [the roadmap](https://github.com/sametyilmaztemel/gaugewell/issues/15) for what comes next.

## Install

Get it from the [newest release](https://github.com/sametyilmaztemel/gaugewell/releases/latest). A notification and a dot on the icon tell you about a newer version: press Update in the panel, or let Gaugewell install it by itself in the settings.

**Windows 10 and 11.** Open the `.exe`. It needs no administrator. It is not signed for Windows yet, so Windows may say that it protected your PC: choose "More info", then "Run anyway". The icon is next to the clock, often behind the small arrow.

**macOS 12 and later.** Open the `.dmg` and move Gaugewell to Applications. The icon is in the menu bar.

**Linux, 64-bit Intel or AMD.** On Ubuntu 22.04, Debian 12 and later, open the `.deb` with the software centre or run `sudo apt install ./Gaugewell_*_amd64.deb`. Updates ask for your password. Elsewhere take the `.AppImage`, make it executable and open it. Gaugewell is a normal window there and keeps running when you close it. GNOME shows tray icons only with the AppIndicator extension, which Ubuntu has. Without it, open Gaugewell again from the list of apps.

## Your data stays yours

- Gaugewell reads the records that Claude Code leaves on your computer. It keeps counts, models, times, session ids, account emails and file paths, and no conversation text.
- Claude and Codex limits come from the official `claude` and `codex` tools. Gaugewell runs them and never reads their credentials.
- Your API keys are in the Credential Manager or the Keychain.
- It connects to OpenCode, OpenRouter and DeepSeek only if you add a key, and to GitHub to look for updates. There is no account, no server of ours and no tracking.

[How Gaugewell works](HOW-IT-WORKS.md) lists every source, every file and every connection.

## Questions

**Why is my total zero?** Tokens come from Claude Code and the Code tab of the Claude app. Chats on claude.ai leave no records on the computer. On Windows, Claude Code inside WSL [is not read yet](https://github.com/sametyilmaztemel/gaugewell/issues/2).

**Does it use up my limits?** No. Reading the limits starts no conversation.

**Can you add my tool?** [Ask for it](https://github.com/sametyilmaztemel/gaugewell/issues/new/choose), and say whether you could test it.

## Take part

Bug reports, ideas and code are welcome. [CONTRIBUTING.md](CONTRIBUTING.md) says how to build and try it.

Gaugewell is not affiliated with Anthropic, OpenAI or any other provider. Claude and Codex are names of their owners. The pictures show made-up data.

[MIT License](LICENSE) · [Code from others](THIRD_PARTY.md) · [Report a security problem](SECURITY.md)
