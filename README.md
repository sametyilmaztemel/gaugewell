<div align="center">

<img src="desktop/app/icons/icon.png" alt="" width="96">

# Gaugewell

**Know what your AI coding tools use, and what is left, before they stop you.**

[![Release](https://img.shields.io/github/v/release/sametyilmaztemel/gaugewell?filter=v*&label=release&color=33d4ab)](https://github.com/sametyilmaztemel/gaugewell/releases/latest)
[![Windows](https://github.com/sametyilmaztemel/gaugewell/actions/workflows/windows.yml/badge.svg?branch=main)](https://github.com/sametyilmaztemel/gaugewell/actions/workflows/windows.yml)
[![License](https://img.shields.io/badge/license-MIT-blue)](LICENSE)

[**Download for Windows**](https://github.com/sametyilmaztemel/gaugewell/releases/latest) · [**Download for macOS**](https://github.com/sametyilmaztemel/gaugewell/releases/tag/mac-v1.0.0) · [Roadmap](https://github.com/sametyilmaztemel/gaugewell/issues/15)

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

## Down to the model

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/models-dark.png">
  <img src="docs/models-light.png" alt="One account opened: output, input, cache and the tokens of each model" width="400" align="right">
</picture>

Open an account for its output, input, cache and models. Most of a total is usually cache: every turn reads the conversation again.

<br clear="both">

## What works today

| | Windows | macOS |
|---|:-:|:-:|
| Claude Code tokens by account, model and day | ✓ | ✓ |
| Claude and Codex limits | ✓ | ✓ |
| OpenCode Go limits | ✓ | ✓ |
| OpenRouter and DeepSeek balance | ✓ | ✓ |
| Updates inside the app | ✓ | |
| Open, close and update several Claude Desktop profiles | | ✓ |

Linux, and one app for all three systems, [come next](https://github.com/sametyilmaztemel/gaugewell/issues/15).

## Install

**Windows 10 and 11.** Get the installer from the [newest release](https://github.com/sametyilmaztemel/gaugewell/releases/latest). It needs no administrator. It is not signed for Windows yet, so Windows may say that it protected your PC: choose "More info", then "Run anyway". The icon is next to the clock, often behind the small arrow.

**macOS 15 and later, Apple silicon.** Get the [app](https://github.com/sametyilmaztemel/gaugewell/releases/tag/mac-v1.0.0) and move it to Applications. It is not notarized yet: open System Settings › Privacy & Security and press "Open Anyway".

## Your data stays yours

- Gaugewell reads the records that Claude Code leaves on your computer. It keeps counts, models, times, session ids, account emails and file paths, and no conversation text.
- Claude and Codex limits come from the official `claude` and `codex` tools. Gaugewell runs them and never reads their credentials.
- Your API keys are in the Credential Manager or the Keychain.
- It connects to OpenCode, OpenRouter and DeepSeek only if you add a key, and to GitHub to look for updates. There is no account, no server of ours and no tracking.

The details are in the notes for [Windows](desktop/README.md#privacy) and [macOS](mac/README.md#privacy).

## Questions

**Why is my total zero?** Tokens come from Claude Code and the Code tab of the Claude app. Chats on claude.ai leave no records on the computer. On Windows, Claude Code inside WSL [is not read yet](https://github.com/sametyilmaztemel/gaugewell/issues/2).

**Does it use up my limits?** No. Reading the limits starts no conversation.

**Can you add my tool?** [Ask for it](https://github.com/sametyilmaztemel/gaugewell/issues/new/choose), and say whether you could test it.

## Take part

Bug reports, ideas and code are welcome. [CONTRIBUTING.md](CONTRIBUTING.md) says how to build and try it.

Gaugewell is not affiliated with Anthropic, OpenAI or any other provider. Claude and Codex are names of their owners. The pictures show made-up data.

[MIT License](LICENSE) · [Code from others](THIRD_PARTY.md) · [Report a security problem](SECURITY.md)
