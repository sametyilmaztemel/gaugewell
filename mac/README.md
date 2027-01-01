# Claude Manager

A macOS menu bar app that opens several Claude Desktop profiles and shows token use and remaining limits for each account.

## Install

Needs macOS 15 or later and the Command Line Tools. Xcode is not required.

```bash
./script/build.sh --install
```

This installs and opens `/Applications/Claude Manager.app`. Opening profiles and syncing SSH settings use the `~/.local/bin/claude-manager` command. If you don't have it:

```bash
install -m 700 cli/claude-manager ~/.local/bin/claude-manager
```

## What it shows

- The total of everything: the accounts on this Mac, the workers on the server and the API key, with each part under it. The menu bar shows the same total.
- Tokens per account for today, 7 days, 30 days and all records. Click a row for input, output, cache and models.
- A chart of the last 7, 14, 30, 60, 90 or 120 days in the accounts' colours, with workers in brown and the API in mint. Point at a day for what each of them used.
- Each Claude account's email, the share left of its 5-hour and weekly limits, and the time until they reset.
- Server: the Dev Team Lead accounts on an SSH host with their limits, tokens per role and model, running workers, and a warning a week before a sign-in ends.
- Claude API: what the lead's API key used, about what it cost, and about what is left of the balance.
- Limits of Codex and OpenCode Go accounts, and OpenRouter and DeepSeek balances.
- Profiles: which account, which version, and whether it is open, with Open, Close and Update buttons. Update closes every open profile, waits for the installation and opens them again. Nothing is forced to quit.
- A notice while a Claude update waits. It installs only once every profile has closed, and until then idle windows close by themselves.

Right-click a row to give an account a name. The email stays below it.

## Accounts

| Provider | Sign-in | Needs |
|---|---|---|
| Claude | Browser, the official `claude auth login` | The Claude app, whose copy of Claude Code is used |
| Codex | Browser, the official `codex login` | The ChatGPT app, whose copy of `codex` is used |
| OpenCode Go, OpenRouter, DeepSeek | API key | |

Use "Sign in for live limits…" on an account's row, or "Add Account". If the browser is signed in to another account, switch on the sign-in page.

To remove accounts, open Settings with the gear, tick them and press "Remove Selected…". This signs them out here and keeps their token history. Claude accounts can be restored under "Removed", others must be added again. Sessions in the Claude app are not touched.

Limits are read every 5 minutes, which spends no tokens. An account that is not signed in here shows the last percentage the Claude app recorded, with its age, until that limit resets.

## Server accounts

Enter the SSH host under Settings › Server. The app runs `~/.local/bin/ekip-ozet` there every 5 minutes with your own SSH set-up. [server/ekip-ozet](server/ekip-ozet) is that command: it needs the `ekip` tool of the Dev Team Lead beside it. Its figures are part of the total at the top. Sessions that Claude Desktop opened over SSH are left out because the Mac already counts them. After updating the app, copy the newer `ekip-ozet` to the server too, or the panel says that the server is not in the total yet.

The server keeps about a month. The app keeps the days it has read, so "All" goes on counting older ones. Each worker's own row still covers 30 days at most.

Anthropic has no request for the remaining API balance. Enter the balance from [Billing](https://platform.claude.com/spending/billing) once under "Claude API", and the app takes off what the lead spends from then on. Enter it again after buying credit. The cost is worked out from the lead's tokens and the list prices in `ekip-ozet`, so it is an estimate, and it does not include anything else that uses the same credit.

Omnigent reports only running totals for the lead, so what it used between two reads counts toward the day of the later one. After a night with the Mac asleep, a part of yesterday can show as today.

## Where the numbers come from

| Figure | Source |
|---|---|
| Tokens | The `usage` fields in `~/.claude/projects/**/*.jsonl` |
| A message's account | The `userEmail` field in the record: the account signed in at that moment |
| A session's account, without an email | `<profile>/claude-code-sessions/<account>/<organization>/*.json` |
| A profile's current account | `lastKnownAccountUuid` in `<profile>/config.json` |
| Email of a new account without messages | `oauthAccount` in `~/.claude.json` and the copies beside it, else a sign-in here or what you enter |
| Last known limit | `<profile>/plan-usage-history.json` |
| Claude limits | The `get_usage` request of the `claude` tool |
| Codex limits | `codex app-server`, `account/rateLimits/read` |
| Workers and API on the server | `ekip-ozet`: the records there, and Omnigent for the lead |
| Claude API balance | The amount you enter, less the lead's cost since then |
| OpenCode Go limits | `opencode.ai/inference/go/v1/usage` |
| OpenRouter and DeepSeek balances | `openrouter.ai/api/v1/key`, `api.deepseek.com/user/balance` |

- A message appears on several lines. It is counted once, by its id.
- When a session moves to another account, its old messages stay with the old one.
- Subagents count toward the account of their parent session.
- Sessions that Claude Desktop opens over SSH are included, because their records are copied to the Mac.
- **Not included:** accounts you removed from the panel, Codex and OpenCode tokens, Claude Code on a server other than the one in Settings, claude.ai and phone chats.
- Most of the total is cache reads: every turn reads the conversation again. The "New" figure leaves them out. Tokens are not the same as the limit percentage.

## Privacy

The app itself connects only to OpenCode, OpenRouter and DeepSeek, and only if you added a key for it. It runs `ssh` to your server, and only if you entered one. "Check for Updates" reads the latest version number from `downloads.claude.ai`.

The official tools handle Claude and Codex sign-ins. The app gives each account its own folder under `~/Library/Application Support/ClaudeManager/hesaplar/`, checks the tool's signature and does not read the credential. Claude keeps its credential in the Keychain, Codex in `auth.json` in that folder, so don't share the folder. API keys are in the Keychain.

In `~/Library/Application Support/ClaudeManager/`:

- `hesaplar.json` holds the added accounts' email, id, organization, plan, last limits or balance and last error. It holds no credential.
- `sunucu.json` holds the server's token counts per day, model and worker email, and the API cost per day.
- `defter.plist` holds token counts, times, models, session and account ids, emails and record paths. It holds no conversation text, and it stays when Claude deletes old records.

Cookies are not opened. A profile's `config.json` also contains Claude's sign-in cache: the file is parsed in memory and only the account id is kept. `~/.claude.json` and its copies are parsed too, for the account id and email.

## Development

```bash
./script/test.sh                                   # tests
.build/release/ClaudeManager --json                # the panel's totals
.build/release/ClaudeManager --snapshot a.png week # an image of the panel
.build/release/ClaudeManager --add-claude a@b.com  # lists an account without signing in, while the app is closed
```

The limit pace calculation comes from [OpenUsage](https://github.com/robinebers/openusage), see [THIRD_PARTY.md](THIRD_PARTY.md).
