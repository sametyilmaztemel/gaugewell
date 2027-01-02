# How Gaugewell works

## Where the numbers come from

| Figure | Source |
|---|---|
| Tokens | The `usage` fields in Claude Code's records, `~/.claude/projects/**/*.jsonl` |
| A message's account | The `userEmail` field in the record: the account signed in at that moment |
| A session's account, without an email | Claude Desktop's list of sessions |
| Claude limits | The `get_usage` request of the official `claude` tool |
| Codex limits | `codex app-server`, `account/rateLimits/read` |
| OpenCode Go limits | `opencode.ai/inference/go/v1/usage` |
| OpenRouter and DeepSeek balances | `openrouter.ai/api/v1/key`, `api.deepseek.com/user/balance` |

- A message appears on several lines. It is counted once, by its id.
- When a session moves to another account, its old messages stay with the old one. Subagents count toward the account of their session.
- Most of a total is cache reads: every turn reads the conversation again. "New" leaves them out. Tokens are not the same as the share of a limit.
- Claude Code deletes its records after a while. Gaugewell keeps what it has counted.
- Limits are read every 5 minutes, which spends no tokens.

**Not counted:** chats on claude.ai, Claude Code inside WSL, Codex and OpenCode tokens, and accounts that you switched off in the settings.

## Limits over time

Limits are read about every 5 minutes while Gaugewell runs. It keeps the highest reading of an hour where something changed, for 400 days. The chart shows the highest share used on each day. A reading that failed adds nothing, and a day without any stays empty: the app cannot know what was used while it was closed. Organizations under one email, and Codex plans, have a history each.

The Claude app on macOS notes its own limits now and then. Those notes are added to the history, so there are fewer of them for the time before the installation.

## Accounts

If Claude Code or Codex is already signed in on the computer, its limits appear by themselves. "Add account" opens the official sign-in page for more of them. Each gets a folder of its own, in which the official tool keeps its credential, so don't share that folder. On macOS Gaugewell runs only copies of the tools that carry their vendor's signature. Windows and Linux have no such check yet.

An account that has sent no message yet has no known email. You can enter it, and the real one takes over once it turns up.

## Claude Desktop profiles (macOS)

Each profile is a Claude window with a sign-in of its own. Gaugewell opens and closes them, adds new ones, and shows which account each one has.

All profiles share one app, so a downloaded Claude update is installed only once every one of them has closed. Update closes them as Cmd+Q would, waits for the installation and opens them again. Nothing is forced to quit. It asks before, and names what it will close.

"Same SSH hosts in all Claude profiles" copies the SSH hosts of the main profile to the others while they are closed, and keeps a copy of what they had.

## Worker accounts on a server

For people who run Claude Code accounts on a server of their own. Enter the SSH host in the settings. The app runs `~/.local/bin/ekip-ozet` there every 5 minutes with your own SSH set-up, and adds the accounts and the API use it reports to the total. [server/ekip-ozet](server/ekip-ozet) is that command for one particular set-up, in Turkish. It is a starting point rather than something ready to use, see [the plan for it](https://github.com/sametyilmaztemel/gaugewell/issues/14).

The server keeps about a month. The app keeps the days it has read. Anthropic has no request for the remaining API balance, so you enter it once, and the app takes off what was spent from then on. The cost is an estimate from tokens and list prices.

## Privacy

Everything stays on your computer. The app connects to GitHub once a day to look for a newer version, which you can switch off, to OpenCode, OpenRouter and DeepSeek only if you added a key for it, to your own server only if you entered one, and to `downloads.claude.ai` when you press "Check for Claude updates".

Its files are in `%LOCALAPPDATA%\app.gaugewell.desktop` on Windows, `~/Library/Application Support/app.gaugewell.desktop` on macOS and `~/.local/share/app.gaugewell.desktop` on Linux:

| File | Holds |
|---|---|
| `history.bin` | Token counts, times, models, session ids, account ids and emails, file paths |
| `accounts.json` | Added accounts, with plan and last limits |
| `limits.json` | Limits over time: account, organization or plan, limit, share used, time and reset |
| `settings.json` | Your choices, names, and emails by account id |
| `servers.json` | Tokens per day, model and worker, and the API cost per day |
| `sign-ins/` | The folders of the official tools |

None of them holds conversation text. API keys are in the Credential Manager, the Keychain or, on Linux, GNOME Keyring or KWallet. Without one of those, Linux keeps no keys. The first macOS version with an Apple signature is 1.2.2. macOS may ask once more for access to a key that an older version saved: choose "Always Allow". Cookies are never opened. Claude Desktop's `config.json` also contains its sign-in cache: the file is read for the account id and the rest is dropped.

## Uninstall

First remove your accounts and keys in the settings, because keys are kept by the system and not in the app's files. On Windows use Settings › Apps, and tick the box for the app's data if you want the history gone too. On macOS move the app to the Trash, and the folder above if you like. On Linux run `sudo apt remove gaugewell` or delete the AppImage, and the folder above if you like.
