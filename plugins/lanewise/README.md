# Lanewise — a multi-model orchestrator for Claude Code

Claude Code stays in charge: it breaks the task down and decides on its own who gets each subtask and at what effort:

- **Claude subagents** — Haiku, Sonnet, Opus, Fable at different effort levels;
- **Codex CLI** — on a ChatGPT subscription or an API key, automatically, in the background;
- **DeepSeek** — with an API key (paid from your balance), automatically, in the background, with the same tools Claude has;
- **local models** — Ollama or LM Studio on this machine, at $0: simple text processing and small agent tasks, and content that must not leave the machine (see [Local models](#local-models-ollama-lm-studio));
- **the manual task pool** — you pick a task yourself and hand it to Antigravity (or Cursor, etc.) with a single pasted line.

It takes into account subscription limits and balance (which you report in plain words or which executors report themselves), your availability and the project's executor profiles, and it caps API-billed spend with a **spend limit** (`orch spend`, default $10 — a manual counter for prepaid keys, a monthly budget otherwise) so DeepSeek or a key profile cannot run up the bill. It keeps the manual channel off the critical path so you don't become the bottleneck, and for every session it keeps a log: which model did what and how many tokens it spent.

Claude doesn't have to be the lead: `orch launch deepseek` starts the same setup with DeepSeek as the orchestrator, and `--no-claude` keeps Claude models out of it entirely (see [DeepSeek as the lead](#deepseek-as-the-lead)). `orch launch local` starts a private session on a model on this machine, where nothing reaches a cloud model (see [A local lead](#a-local-lead-a-private-session)).

```
                ┌──────────────── Claude Code (orchestrator, skill orchestrate) ────────────────┐
 registry ─────►│ decomposition → difficulty 1–5 → slot (model × effort) → fallback             │◄── orch status
 providers.yaml │                                                                               │    (limits, manual tasks)
                └──────┬──────────────────┬──────────────────────┬─────────────────────┬────────┘
                       │ Agent tool       │ orch run codex       │ orch run deepseek   │ orch handoff offer
                       ▼                  ▼  (background)        ▼  (background)       ▼
              orch-* subagents     Codex CLI (gpt-6.x-*)   headless Claude Code   pool → you take it → TASK.md
              (model + effort)     codex sandbox           + DeepSeek API         → Antigravity → RESULT.md
                                   exit 75 = limit         exit 75 = balance      hooks detect completion
                       └──────────────────┴──────────────────────┴─────────────────────┴─► tokens → orch usage
```

## Installation

Requirements: Claude Code, Python ≥ 3.8 and git; optionally Codex CLI and a DeepSeek API key.

```bash
git clone https://github.com/orwrkr/lanewise && cd lanewise && bash install.sh
```

Or, without a clone, from a terminal: `claude plugin install lanewise --marketplace orwrkr/lanewise`. The
plugin's `orch` is then available to the session's Bash tool, but not in your terminal: for `orch launch` and the
terminal commands below use the clone and `install.sh`.

Lanewise works in Claude Code only. Its `bin/` folder puts `orch` on the Bash tool's PATH, and claude.ai and
Cowork don't install a plugin that has one. It would not work there anyway: it needs hooks, local CLIs (`claude`,
`codex`), `~/.lanewise/` and git worktrees on your machine.

You can keep the clone anywhere: the plugin is installed straight from this folder, and edits in it are "live" — they take effect after `/reload-plugins` or in a new session. Both environments are supported: Claude Code in **WSL** and Claude Code running **natively on Windows** (where its Bash tool is Git Bash). Each environment has its own Claude Code installation, so run `install.sh` in every environment you work in:

```bash
# WSL (a repository on the Windows drive lives under /mnt/c/...)
cd /path/to/repo && bash install.sh

# Windows: in Git Bash (or from Claude Code on Windows — its Bash tool is Git Bash)
cd /c/path/to/repo && bash install.sh
```

The script registers the marketplace, installs the plugin, puts `orch` into `~/.local/bin` (if `orch` isn't found afterwards, that folder is not on your PATH: see the root README, "Quick start"), creates your personal registry and then runs `orch doctor`. On Windows, instead of a symlink it installs the launchers `orch` (for Git Bash) and `orch.cmd` (for PowerShell and cmd); the Git Bash launcher records the interpreter's absolute path, so `orch` doesn't go through the Microsoft Store `python3` alias, and re-running `bash install.sh` refreshes it (also after installing or upgrading Python). Inside Claude Code sessions the Bash tool also finds the plugin's own `bin/orch`; it looks for Python itself, the same way the hooks do, so it works without a `python3` on PATH.

`install.sh` is safe to re-run, including after moving the folder: it re-registers the marketplace at the current location. Personal data lives in `~/.lanewise/`, not in the repository: limits, your model registry, API keys. WSL and Windows use separate folders. If you want limits, registry and keys to be shared, set `export ORCH_HOME=/mnt/c/Users/<you>/.lanewise` in WSL (in `~/.bashrc`).

If you already have a personal registry `~/.lanewise/providers.yaml`, it overrides the built-in one. Copy new entries into it from `registry/providers.yaml`, or recreate it: `orch registry init --force`. When the built-in registry changes later, SessionStart and `orch doctor` warn that the copy is stale: `orch registry update` merges the changes into your copy (see [Model registry](#model-registry)). Up to version 0.4 the marketplace was called `orchestra-local`; `install.sh` removes that installation before adding the current one.

### What the plugin changes and how to remove it

It is installed and removed **the standard way**: `install.sh` calls `claude plugin marketplace add` and `claude plugin install` and never edits `settings.json` or other Claude Code files by hand. Hooks, commands, subagents and the skill live inside the plugin and go away with it. To disable it without removing: `/plugin` → lanewise → Disable, or `claude plugin disable lanewise@lanewise` (re-enable with `enable`).

Outside Claude Code the plugin creates only:
- the launchers `~/.local/bin/orch` (plus `orch.cmd` on Windows);
- personal data in `~/.lanewise/` (limits, profiles, keys, usage log, the limit-watch answers, the isolated config of
  the DeepSeek executor);
- in projects where you have used it: a `<project>/.lanewise/` folder (with the worktrees of manual tasks that change files in `.lanewise/wt/`: if you delete it by hand, run `git worktree prune`), `<project>.wt/` worktrees (`orch worktree`), for Antigravity the rule `<project>/.agents/rules/lanewise-task.md` (it stays after a task closes), and their lines in `.git/info/exclude`. `.gitignore` is left alone; projects where the plugin was never used get nothing;
- Codex account directories, if you created such profiles (`--home`).

`orch footprint` shows the full list for the current environment. `bash uninstall.sh` removes the plugin and the launchers and lists what is left in projects; `--purge` also deletes `~/.lanewise/`.

Line endings are pinned to LF (`.gitattributes`), except for `*.cmd`, which use CRLF. If files still end up with CRLF (which breaks the bash scripts and `orch`), `install.sh` detects it and tells you how to fix it.

### What it runs, sends and fetches

Lanewise has no telemetry: it reports nothing to its author or to anyone else.

- **Hooks** (SessionStart, UserPromptSubmit, PreToolUse, PostToolUse, Stop, SessionEnd, and for the activity record only PostToolUseFailure, Notification, StopFailure, Interrupt) run `orch hook <event>` on your machine. They read and write `~/.lanewise/` and the project's `.lanewise/`, and print short events into the session. The status line (`orch statusline`, if you set it) only reads local files.
  - Each hook is one line in `hooks/hooks.json`, `sh "${CLAUDE_PLUGIN_ROOT}/hooks/run.sh" <event>`. `run.sh` only finds a Python 3.8+ interpreter and runs the plugin's own `bin/orch hook <event>`; it remembers the interpreter in `~/.lanewise/.hook-python-<platform>`.
  - The PreToolUse hook `private-guard` can **deny** a tool call, the only hook that does: it keeps Claude and its subagents from reading or changing the files you listed with `orch private add` (see [Private paths](#private-paths)). With no `~/.lanewise/private_paths.json` it exits before Python starts, and a list with no rules in it guards nothing either. With a list it checks the call's path or command against it, prints nothing but a denial, and fails closed: an unreadable list or an error denies the file and shell tools rather than opening them (`onFailure: block`, Claude Code 2.1.295 or later; on an older one a crash or a timeout of the hook lets the call through). Its timeout is 60 s: a guard that runs out of time also denies, and with a list present each guarded tool call costs a Python start (about half a second; on a machine where starting a process takes seconds, as long as that).
  - A hook is written as one line, not as a program plus a list of arguments, because of native Windows: Claude Code runs a one-line hook in Git Bash, while a hook with arguments starts only where Windows itself finds `sh`.
- **The `orch` launcher** (`bin/orch`; Claude Code puts the plugin's `bin/` on the Bash tool's PATH) runs the plugin's own Python source, `lib/orch_core/*.py`, as one program.
  - The status line and every hook start it, so it keeps the compiled bytecode in `~/.lanewise/.pycache/` and runs it from there, as Python's own `__pycache__` does.
  - The cache is keyed by a SHA-256 of those sources and the Python version, so a changed file or another Python compiles anew. `PYTHONDONTWRITEBYTECODE=1` keeps it from writing the cache.
  - Nothing is downloaded, and nothing but these files is decoded or run.
- **Nothing is installed for you.** Commands in this README that install software, such as `npm i -g @openai/codex` for the optional Codex executor, are for you to run if you want that tool; the plugin downloads and installs nothing on its own. The one install command of its own, `orch agent-sdk install`, runs only when you type it: pip (or uv) downloads the `claude-agent-sdk` package and its dependencies from `https://pypi.org` into `~/.lanewise/agent-sdk/venv` (about 160 MB with the Claude Code binary it bundles).
- **Codex is asked for its limits** by running `codex app-server` (`account/rateLimits/read`): Codex fetches the figures of your ChatGPT subscription from OpenAI with your login, and no model runs. It happens when the last known figure is over 20 minutes old, at most once in 20 minutes per account: detached on SessionStart, on a user prompt and after a tool call during work, and on `orch status`; also on `orch quota refresh` and while `orch quota wait codex` waits for an early reset (asking again every 20 minutes by default). Never from the status line, for a profile that is off, bills to a key or has a `--codex-profile` (`codex app-server` takes none), or in a private session. `ORCH_CODEX_LIMITS=off` turns it off.
- **`orch`'s own network requests**, three, each off by its own switch (`orch prices check` makes none: it writes a task for an agent):
  - **DeepSeek's model list**, `GET https://api.deepseek.com/models`, sent with the DeepSeek key a run uses, only to DeepSeek, as a run sends it: at most once a day per profile (an hour after a failed read; now with `orch registry models --refresh`), when `orch run deepseek` runs a family (`deepseek-pro`), and on `orch registry show` and `orch registry models`, never from a hook or the status line. When runs go elsewhere (`ORCH_DEEPSEEK_BASE_URL` or a profile's `base_url`), no list is read unless `ORCH_DEEPSEEK_MODELS_URL` names one; that address must be https (http only for a loopback address). For Codex the same commands run `codex debug models` in the environment a run of the profile gets (its `CODEX_HOME` and key, no other key): Codex answers from its own catalog cache and refreshes it from OpenAI with your login when the cache is a few minutes old. No list is read for a profile that is off, nor while the profiles cannot be read. `ORCH_MODEL_LISTS=off` turns both off; families then run the newest version the plugin knows. See [Model registry](#model-registry).
  - **DeepSeek's balance**, `GET https://api.deepseek.com/user/balance`, sent with each DeepSeek key your profiles use. It happens on `orch balance`, `orch status` and `orch spend`, before a DeepSeek run that a per-session budget checks and after every DeepSeek run, and on SessionStart and on each user prompt through a detached `orch balance --quiet` when any stored figure is older than 10 minutes. That covers every key, including the ones the current project does not use; hooks start at most one fetch every two minutes. `ORCH_BALANCE=off` turns it off everywhere; `ORCH_DEEPSEEK_BALANCE_URL` replaces the address.
  - **Telegram**, `POST https://api.telegram.org/bot<token>/<method>`, **only when you have turned the Telegram
    integration on** for a project (`orch telegram setup`) — **it is off by default**. It sends the turn digest, "the
    session waits for you" notices, the changes the hooks detect, a pinned status message and the test or status
    messages you ask for, to the chat you configured, with secrets masked. `ORCH_TELEGRAM=off` turns every send and
    queue off. See [Telegram](#telegram-what-needs-you-on-the-phone).
- **Executors** start only through `orch run …` or `orch launch`. Each sends its provider the task prompt, the project rules (CLAUDE.md, AGENTS.md) and whatever files it reads or commands it runs in its working folder:
  - Codex: `codex exec` → OpenAI, on your Codex login or API key;
  - DeepSeek: headless Claude Code (`claude -p`) → `https://api.deepseek.com/anthropic` with your DeepSeek key (`ORCH_DEEPSEEK_BASE_URL` changes the address);
  - Claude: headless Claude Code on your own Claude login or API key → Anthropic;
  - Claude SDK: the official Claude Agent SDK on the API key of a `claude-sdk` profile → Anthropic (`https://api.anthropic.com`), with no Claude login;
  - `orch launch deepseek`: an interactive Claude Code session whose every model request goes to DeepSeek;
  - `orch launch local`: an interactive Claude Code session whose every model request goes to the local server below,
    with the isolation of a private agent run ([A local lead](#a-local-lead-a-private-session)).
- **The local lane** (`orch run local`, `orch local scan`) talks only to model servers on this machine: Ollama
  (`http://127.0.0.1:11434`, or `OLLAMA_HOST`) and LM Studio (`http://127.0.0.1:1234`, or the port `lms server status`
  reports). Only loopback addresses are accepted (127.x, `::1`, `localhost`), through no proxy and following no
  redirect. A single request sends the prompt and the text of the `--input` files, the project rules only with
  `rules=yes`. An [agent run](#local-models-ollama-lm-studio) is a headless Claude Code whose API address is that
  server, with its background traffic switched off and a dead proxy (`http://127.0.0.1:9`) for anything else.
  - A run may start a server that is down (`ollama serve` with `OLLAMA_NO_CLOUD=1`; `lms server start`, with
    `lms daemon up` if the daemon is down) and stops what it started. `orch local scan` does so only with `--start`.
  - `orch status` and hooks start nothing and ask no server; `orch doctor` only looks for the `ollama` and `lms`
    programs.
  - What the two programs do on the network themselves (update checks, LM Link) is theirs: see
    [PRIVACY.md](../../PRIVACY.md#local-models).
- **Claude subagents** (`orch-*`) run inside your session, like any Claude Code subagent.
- **Manual agents** (Antigravity and similar) are never started or driven: Lanewise writes task files and reads the results.
- **Keys** live in `~/.lanewise/secrets.env`, a project's own `<project>/.lanewise/secrets.env`, or the environment. Each reaches only the adapter that declares it (`# orch-secrets: …`), and `orch key` hands a Claude API-key profile's key to Claude Code as its `apiKeyHelper`. They are not plugin options (`userConfig`), which Claude Code keeps in secure storage. Claude Code passes those values to hooks and MCP servers but not to commands run through the Bash tool, and that is how `orch run` starts. Exporting a key into the session instead would hand it to every command the session runs.

### Codex
Requires Codex CLI signed in with ChatGPT: `npm i -g @openai/codex && codex login`. The login is stored in `~/.codex` and is separate for Windows and WSL. The adapter is written in Python and drives `codex exec --json`: from the event stream it builds a compact log and a token count. On Windows it runs the native `codex.exe` from the npm package, bypassing the `codex.cmd` wrapper, and needs no Git Bash. If only the Codex app is installed, the adapter finds the `codex.exe` bundled with it. You can also point it at a binary explicitly: `ORCH_CODEX_BIN=<path>`. `codex debug models` lists the models available to your account.

### DeepSeek
1. Get a key at platform.deepseek.com and put it in `~/.lanewise/secrets.env` (or in the `DEEPSEEK_API_KEY` environment variable):
   ```
   DEEPSEEK_API_KEY=sk-…
   ```
   Only the `deepseek` adapter receives the key, because it declares `# orch-secrets: DEEPSEEK_API_KEY` in its header. Keys from this file are not passed to other executors.
2. The `claude` CLI must be available in the same environment: the DeepSeek executor is headless Claude Code, see below.
3. `orch doctor` should show `✔ DEEPSEEK_API_KEY`; on Linux, macOS and WSL it also warns when `secrets.env` can be read or written by group or others.

Multiple keys (personal, work) and per-project key selection are handled by [profiles](#executor-profiles-keys-accounts-rules-projects). A second Codex account is a profile too.

`deepseek-flash` sees images: a screenshot, a UI mockup, a diagram or a photographed document the worker opens with Read, as long as the file is inside `--cd` (DeepSeek bills an image at most 1024 input tokens). `deepseek-v4-pro` has no vision — the image arrives as `[Unsupported Image]` — so its system prompt says it cannot see and must not guess. PDFs are read only as page images, and the executor's system prompt tells it to call Read with `pages`; rendering them needs `pdftoppm` (Poppler) on `PATH`: `winget install --id oschwartz10612.Poppler -e` or `choco install poppler` on Windows (winget adds the folder to your user `PATH`, which only a terminal opened after the install has, so start Claude Code from a new one), `apt install poppler-utils` on Debian and Ubuntu, `brew install poppler` on macOS. A task run with `--allow WebSearch` gets DeepSeek's server-side web search: DeepSeek bills it per call (USD 0.75 per 1,000 searches) on top of tokens, and `orch spend` counts tokens only. To have the worker look at a web page itself, allow a screenshot command pinned to the Playwright version whose browsers are installed, for example `--allow 'Bash(npx playwright@1.61.1 screenshot:*)'`: it takes the screenshot and reads it. A bare `npx playwright` fetches the newest version, whose browser may not be installed.

`orch balance` reads the balance of the DeepSeek account behind a key from DeepSeek itself (`GET /user/balance`) and keeps it in `~/.lanewise/balances.json`. The status line then shows, for every API-billed scope of the directory, our own estimate and limit next to it, in parentheses after the session counter of the same name: `DeepSeek@client 1.5M/988k (est. $1.47/$10, account $15.09)`. The account figure is the provider's, shared by all keys of that account (which can also be spent from outside `orch`), so it is never a key's balance and a drop in it says nothing about one key's spend; limits stay hand-set budgets for `orch`'s own runs, and the provider's refusal (402) is what stops an empty account. Other providers give an ordinary key no balance to read, so they show only the estimate (a Claude plan's API credits: plus the figure you type in from the Console with `orch balance SCOPE --set`). See `orch guide spend`.

`orch spend` prices tokens from a table (`registry/prices.json`, overridden by `~/.lanewise/prices.json`) and warns when a provider's prices are older than 30 days. `orch prices show` prints the table in effect with each provider's source and date. To refresh it, `orch prices check` writes a task for a cheap agent with web access (`orch` itself makes no web request); `orch prices diff <its report>` shows what the report would change, and `orch prices apply <its report> --yes`, after your confirmation, writes dated entries to your personal file. A newer plugin version's built-in prices replace an older check. See `orch guide spend`.

Codex model capacity failures return exit 75 and block only the selected model for about ten minutes.
On native Windows, write workers may need a scratch directory with readable parents and explicit `--add-dir`
permission for tests using temp repositories; see the Codex [registry notes](registry/providers.yaml).

## How CLI executors work

A Claude subagent (Agent tool) is an agent loop inside the same Claude Code session: the session itself executes its tool calls. You can't plug a foreign model in there, since subagents call the same API as the session. Claude Code doesn't drive an external process; to Claude Code it is just a command: start it in the background, get notified when it finishes, read the output. So the executor needs an agent loop of **its own**:

- **Codex** has one (`codex exec`), with a `read-only` / `workspace-write` sandbox;
- **DeepSeek** has none — over the API it only answers with text. The loop comes from headless Claude Code (`claude -p`) pointed at DeepSeek's Anthropic-compatible API (`https://api.deepseek.com/anthropic`). The DeepSeek model gets Read/Grep/Glob/Edit/Write/Bash and works like a Sonnet subagent. You pay from your DeepSeek balance; subscription limits are not consumed.

To the orchestrator both look the same: `orch run <provider> … ` in the background → a `STATUS: DONE | PARTIAL | BLOCKED` report with the sections "Done / Changed files / Verification / Blockers", plus the paths to `output.md` and `log.txt`. `orch` adds the executor role to the task itself: who the executor is, that another Claude Code instance is directing it, the rules and the report format. For DeepSeek the role goes into the system prompt, for Codex at the top of the prompt. The role also tells the executor to run an allowed command on its own, without `cd`, `&&`, `;` or pipes around it, because a permission rule matches the command as written.

Reports beginning `STATUS: BLOCKED` or `PARTIAL` keep that outcome in the run header and usage ledger even
when the adapter exits 0; the orchestrator reads and handles the report.

### Why the nested Claude Code doesn't conflict with yours

| Risk | Mitigation |
|---|---|
| The executor latches onto your session (message-channel socket and token, session id, effort) | `orch` strips every `CLAUDECODE` / `CLAUDE_*` variable from the executor's environment (except the Git Bash path) |
| It uses your Claude subscription, your settings or your `ANTHROPIC_*` variables | a config directory of its own, `~/.lanewise/workers/deepseek-<platform>` (no OAuth, plugins or sessions); all `ANTHROPIC_*` are replaced with DeepSeek values; the variables are set only for the child process, your terminal is unchanged |
| Hooks fire — yours, the plugin's or the project's | no plugins are installed in its config; `--setting-sources user` doesn't load the project's `.claude/settings*.json`; `ORCH_WORKER` silences Lanewise's hooks if the plugin loads anyway (all but the private-path guard, which stays on). The `claude` executor runs with `disableAllHooks` and the `claude-sdk` one with no settings at all, so none of the three loads the plugin's hooks, the guard included: what keeps them out of private files is `orch run` refusing to start where [private paths](#private-paths) are |
| MCP servers, auto-memory | `--strict-mcp-config`, `CLAUDE_CODE_DISABLE_AUTO_MEMORY=1` |
| The executor starts delegating on its own | with `ORCH_WORKER` set, `orch run` / `orch handoff` refuse to run; it is not given the Agent tool |
| It goes beyond the task | `--permission-mode dontAsk`: only what is explicitly allowed runs. Reading and search only inside `--cd`; writing via `Edit(./**)`, `Write(./**)`; Bash: read-only git plus whatever the orchestrator granted with `--allow 'Bash(npm test:*)'`. Everything else is denied without prompting, and the list of denials comes at the end of the report |
| A hung or orphaned process burns money | on a timeout, a spend stop or Ctrl+C `orch` ends the whole tree. First comes a stop signal (SIGTERM; a console break on Windows, if `orch` has a console) and a grace of 5 s, or what the adapter's `# orch-stop-grace` asks for, so that the adapter can clean up; then whatever is left is killed: the process group on Linux, a Job Object on Windows (where the tree also dies, at once, together with `orch`). A second Ctrl+C ends the grace |
| It doesn't see the project rules | `--setting-sources user` also skips the project's CLAUDE.md, so `orch` passes CLAUDE.md (with `@` imports expanded) and AGENTS.md into the system prompt itself — see "Project rules for every executor" |

Out of balance (HTTP 402) → exit 75, and DeepSeek is blocked until `orch quota clear deepseek`. Rate limit (429) → blocked for 15 minutes. Invalid key (401) is an ordinary error. The words "quota" and "429" in the DeepSeek executor's own output do not trigger a block (`# orch-limit-detect: exit-code`).

### Claude as an external executor

`adapters/claude` runs headless Claude Code on **your own** Claude login (`orch run claude --model sonnet --effort high …`). In a Claude-led session you don't need it — Claude workers are the plugin's subagents. It is the Claude lane of a [non-Claude lead](#deepseek-as-the-lead), where every in-session request goes to the lead's API. Same isolation as the DeepSeek executor, but on your Claude config, because that is where the login lives: `--setting-sources user` plus `disableAllHooks`, no MCP servers, no auto-memory or session files, and the lead's endpoint and token are stripped from its environment. A profile can point it at another config directory (`--home`, a second account) or at an API key (`--key`). A usage limit → exit 75 with the reset time. A key whose organization has no credits that pay for Claude Code ("Credit balance too low") → exit 75, and that profile is blocked until `orch quota clear`.

### Claude on a plan's API credits (`claude-sdk`)

Max, Ultra and Team plans include monthly API credits (claimed on claude.ai). They pay for the Claude API and the
Agent SDK, **not for Claude Code**, expire at the end of each billing period and do not carry over. `adapters/claude-sdk`
spends them: it runs the task through the official [Claude Agent SDK](https://code.claude.com/docs/en/agent-sdk)
(`claude-agent-sdk`) on the key, with the same tools, deny rules, role and project rules as the Claude executor, but
no claude.ai login, no user settings, hooks, MCP servers, auto-memory or session files (its own config folder
`~/.lanewise/agent-sdk/config`).

```bash
orch agent-sdk install          # once per machine: a Python 3.10+ (or uv) and pip; status: orch agent-sdk
# the key goes in ~/.lanewise/secrets.env as ANTHROPIC_CREDITS_KEY=sk-ant-…
orch profile set claude-sdk credits --key ANTHROPIC_CREDITS_KEY --credits 100 --cycle-day 26
orch profile use claude-sdk credits --default
orch run claude-sdk --model sonnet --effort medium --mode write --task "…" --prompt-file …
```

`--credits` is the monthly amount and `--cycle-day` the day of the month the credits renew, at 00:00 UTC (the API
credits' own period; without it, the calendar month). The Console shows that moment in your time zone as the credits'
expiry: 03:00 on the 27th in GMT+3 is day 27, and so is 16:00 on the 26th in GMT-8. The spend counter restarts then with
the credits as its limit (`orch spend`), and running out (a `billing_error`) blocks the profile until the next period.
The credits key is never
used for Claude Code: `orch` refuses it for a `claude` profile, for `orch run claude` and as the session's
`apiKeyHelper`. A key with purchased credits, which do pay for Claude Code, stays an ordinary `claude` key profile.

`orch status` forecasts the credits at this period's pace: what is left, until when, and what would expire. The pace
is counted from the first use in the period (the first recorded run, or the time of the Console's figure, whichever is
earlier; at least one day), not from the period's start: credits are often first used mid-period and in bursts.
The forecast looks past the Claude week's next reset: when no `TIGHT` Claude week is expected before the credits expire
(the week's own pace, carried over the following weeks), they are `SURPLUS` now and Claude work goes to them (`why  no
TIGHT Claude expected before Dec 27`); when one is, they are kept for what it can use (its hours × the burn of a
Claude task, else the credits' own pace) and the rest is `SURPLUS` now, or all of them are kept and the block says from
when. The forecast and the Claude block go by one rule of `TIGHT`: a week that would run out is expected `TIGHT` from
its 24th hour. The week's measurement holds until that week's reset, however old (the used share only grows within a week).
Without a week forecast (no status line, a measurement of a week that has reset since, a short history, Claude on a
key) the old rule holds: `SURPLUS` only within the period's last week. The status line shows the same state next to
the key's spend, the Telegram status the same block as `orch status`.

Runs in progress count: every `orch run` lists itself in `~/.lanewise/runs_live.json` while it runs, so the spend
lines, the credits' balance and the forecast of every session add what its `usage_live.json` reports (`running  2 runs,
≈$3.10 so far, counted above`). A run whose process died is counted until the sweep logs it as `KILLED`, and is no
longer counted as a running Claude executor. A run whose `orch` was killed while its executor ran on (POSIX) counts as
running while that process does, and the sweep stops that recorded process group (SIGTERM, then SIGKILL to the whole
group), only when the process's creation time matches the recorded start (on macOS, where it cannot be read, the
process is left and its run logged once quiet). "Every session" is every session of this `~/.lanewise`: Windows and
WSL keep separate homes, and a Codex run on a key counts $0 until it ends.

The credits never go below zero: a **reserve** (default $3, `--credits-reserve 5` on the profile) stays untouched. A
run that would not fit above it, beside what the runs in progress likely still spend, is refused (exit 75
`CREDITS_RESERVE`; `--force` does not bypass it): its likely cost is the cap `orch run --max-usd 2` gives it, else the
average of the model's last ten runs on the key in 30 days, else twice the reserve (at least $6). Runs started together check and list
themselves one at a time, and a run that cannot list itself does not start. A run in progress stops (exit 75
`SPEND_LIMIT`) when the runs on the key, from every session, bring the credits down to the reserve, or (exit 75
`RUN_CAP`) when it reaches its own `--max-usd`. At the reserve, exhausted or blocked, the block says so until the
period's end (`left  none: blocked until Dec 27`) instead of an estimate. Credits you disabled yourself
(`orch quota set … disabled --until …`) keep their figure, with `disabled by the operator until …`. With under 15% left, or runs spending on an
old or missing Console figure, the status line, `orch status` and Telegram ask for a fresh one (`Console figure?`).
The provider's "credit balance is too low" stays the last line of defence.

Anthropic offers no balance API for an ordinary key, and the credits are also spent outside `orch` (the Console's
Workbench, other programs on the same key), while the forecast only sees `orch`'s own finished runs. So type in what
the Console shows: `orch balance claude-sdk@credits --set 92.77 [--at 00:39]` (`--at`: `HH:MM` today, or an ISO time;
default now). From then on what is left is that figure less `orch`'s runs recorded after it, and `orch status` says so
(`console   $92.77 at 00:39; left is that less orch's runs since`); a figure from an earlier period is ignored. A later
`orch balance` fetch never overwrites it. With such a figure the status line and the plan credits block of `orch status`
show the credits' spend as the Console would: `est. $30.78/$100` on the status line, `spent   $30.78 of $100` beside
`left   $69.22 of $100` in the block, the limit less what is left (the spend
limit check of `orch run` still uses `orch`'s own counter).

The SDK needs Python 3.10 or newer and packages of its own, so it lives in its own virtual environment; `orch` and the
adapter stay standard-library Python 3.8, and only `adapters/_agent_sdk_runner.py` runs in that environment.

### Local models (Ollama, LM Studio)

`adapters/local` runs a model installed in Ollama or LM Studio on this machine. It is for two kinds of work: content
that must not leave the machine, and simple work (difficulty 2 or lower) that should cost nothing. A run is one of two
kinds:

- **A single request** (`--mode analysis` with `--input`): the prompt and the text of the given files, one answer. No
  tools, no files written.
- **An agent run** (`--mode write --cd <folder>`, or `--mode analysis` without `--input`): a headless Claude Code on the
  local model, which reads the folder itself and, with `write`, changes it. For small edits, renames, running a test
  and fixing an obvious bug. It needs the `claude` CLI (no account or key is used) and LM Studio 0.4.1+ or Ollama
  0.14+. It runs with `--bare`, its own config folder, the tools and permission rules of the other headless executors
  (no web tools) and none of your `ANTHROPIC_*`/`CLAUDE_*` variables; the model gets `agent_ctx` tokens of context
  (default 32768). Small models often use tools badly: try yours on a toy task first. An organization's managed Claude
  Code settings that could send requests elsewhere (`env`, credential helpers, hooks, MCP servers…) refuse a
  `--private` agent run and put a warning in the log of any other; see `orch guide local`.

```bash
orch local scan                 # backends, installed models, whether each fits in memory now (--start, --json)
orch profile set local box --opt small=ollama:<id> --opt medium=lmstudio:<id>
orch profile use local box --default
orch run local --model small --effort low --mode analysis --input notes.log --task "summary" "Summarize the errors."
orch run local --model medium --mode write --cd <worktree> --task "rename" "Rename <old> to <new>."
```

- Without `small` or `medium` in the profile the lane is unavailable.
- `--input PATH` (repeatable, globs allowed) names the files sent with the prompt. An input that does not fit the
  context ends the run with the numbers; nothing is truncated.
- `--private`: `orch` prints only the outcome, the STATUS word, the token counts and the path of `output.md`, and the
  answer goes into no log, message or summary. The run's folder is kept in `~/.lanewise/lead/runs/`, not in the
  project: a private path for every other session, with or without a private path list. Cloud models are refused, and on LM Studio the run goes on only when
  `lms link status` clearly says LM Link is off. Without `--private` the answer is printed into your session, like
  any executor's, and so reaches the session's model provider. In an agent run it also keeps what the model read and
  wrote out of the run's log.
- A model is loaded only if it fits in free VRAM and RAM above a reserve; one local run at a time. A run that cannot
  happen now exits 75 (`CAPACITY` or `PROFILE_OFF`) without blocking the lane.

Profile fields, the memory rule and the servers: `orch guide local`.

#### A local lead: a private session

`orch launch local` starts Claude Code with a model on this machine as the orchestrator, so that what you say and what
the session reads stay here:

```bash
orch launch local                          # the profile's medium (else small) leads; the server must be running
orch launch local --model ollama:<id> --window   # another model, in a new terminal window
orch launch local --dry-run                # the checks, the command and the environment; nothing is loaded
```

- Its every model (main thread, background calls, subagents) is the local one, set up as a private agent run: the
  managed settings check, no cloud model, LM Link off, none of your `ANTHROPIC_*`/`CLAUDE_*` variables and no key
  variable, Claude Code's background traffic off with a dead proxy for all but loopback, no MCP servers, no web tools,
  the `orch-*` subagents denied (they would run on the local model anyway), Telegram off. It has its own config folder
  (`~/.lanewise/lead/local-<platform>/`, its temporary files in `tmp/` there; a launch is refused while that folder's
  user settings could send requests away or let the model act unasked, or it holds plugins, user agents, skills or
  commands) and loads this plugin, not your other plugins, settings or project hooks; its settings file and project
  rules are kept in `~/.lanewise/lead/launch/<project>/<hash>/` (never in the shared temporary folder), where its Edit
  tool (which covers every tool that writes a file) is denied. The settings pin its endpoint, models and proxies above
  any user settings, allow no model but the launched one, and deny a Read of any `secrets.env`.
- Inside it, `orch run` takes only the local lane, with every check of a `--private` run; other lanes, manual tasks
  and other leads answer `PRIVATE_LEAD` (exit 75). These refusals keep the model's own routing local; a command you
  approve can get around them. `orch status` and the status line say `… — private`.
- Its conversations, and the folders of the `orch run local` runs it starts, stay in `~/.lanewise/lead/`, which every
  other Claude Code session that loads this plugin treats as a private path; Codex, manual agents and other programs
  read it freely. Outside it the session leaves numbers only: no title, task, description or note in the usage log or
  the activity files.
- The lead's prompt is large: the launch is refused (exit 75) unless it fits, with an answer and room to work, in the
  profile's `lead_ctx` (default 65536) and the model's maximum, and the reason names the setting to change. The model
  is loaded for the session and unloaded after it.
- Not a sandbox: a command you allow can still open its own connection. What was checked only with the self-test's
  fakes, and what to check on a real server, is in `orch guide local` (A local lead).

### Private paths

Files that must not reach Claude or a cloud executor are listed once and then enforced, not left to the model's good
behaviour:

```bash
orch private add 'clients/**' '**/*.key'      # globs relative to this project; --path DIR for another directory
orch private list [--all] [--json]             # what applies here, and how many files match now
orch private check some/file.txt               # private or not, and by which rule (exit 1 when private)
orch private remove '**/*.key'
orch run local --private --input clients/a.txt "Summarize it."   # the only lane that reads them
```

- **The list** is `~/.lanewise/private_paths.json`: per directory (an absolute path), globs that apply to it and
  everything below. `**` crosses folders **only as a whole path segment** (`secret/**/*.key`; in `secret/**.key` it is
  no more than `*`, and `add` warns), `*` and `?` stay in one folder, `[…]` is a character class, `{a,b}` is an
  alternative, and a glob that names a directory covers all in it. Paths are compared after resolving symlinks and
  `..`, ignoring case on Windows and macOS (there also the forms `\\?\C:\…`, `\\?\UNC\…`, a trailing dot or space and
  `::$DATA`). A glob that would cover the whole directory needs `--force`. A project's linked worktrees
  (`orch worktree`) have every rule of the main tree at the same relative place, wherever the rule's directory lies.
- **Claude and its subagents** (a PreToolUse hook; Claude Code runs it for a subagent's calls too): `Read`, `Edit`,
  `Write`, `MultiEdit`, `NotebookEdit` and `NotebookRead` of a private path are denied, and so is `Grep` over a private
  path or over a tree that holds one, unless its `path` or `glob` leaves them all out (its `type` is never trusted to).
  The reason names the rule, never the content. A `Grep` follows no links and skips what git ignores, so a private file
  that git ignores does not count, but only where that is certain: not when its `glob` includes files (`*.key`, `*`:
  ripgrep then reads ignored files that match; a `glob` of exclusions only, `!*.md`, changes nothing), and not when the
  folder searched is itself ignored. An ordinary search of a project whose `.env` is private and git-ignored works.
  `LSP` on a private file is denied too (`workspaceSymbol`, which names no file, is not checked).
  `Glob` and `LS` show file names only and are allowed: **names are not protected.**
- **Folders a scan skips.** For a rule that starts with `**` (`**/*.key`), a search does not walk `node_modules`, `.venv`,
  `venv`, `__pycache__`, `.git`, `dist`, `build`, `target`, `.gradle` and `.tox` unless the rule names the folder
  (`**/node_modules/**/*.key`); a path there still matches it, only a search over the parent, and the check before
  `orch run` or a manual task, does not look (a certificate bundle in `.venv` would refuse every run). Nothing is
  remembered between two checks: each one looks at the folder again.
- **Bash, PowerShell and Monitor: what the shell guard is, and is not.** It keeps the ordinary commands of an agent
  that means no harm away from private files. It is **not a wall against a command built to get around it**: code
  handed to an interpreter (`python -c …`, a here-document), a script file, a name that is encoded or computed (a
  variable, a file of names, `eval`), an alias or a function. Nothing that reads the text of a command can stop
  those, and a finding that needs one is not a defect of the guard. What does stop them is outside Lanewise: a
  separate operating-system account for the agent, a sandbox (a container, a VM), or keeping the file where that
  account cannot read it.
  The command is only read, never run or expanded (PowerShell by its own quoting: a backslash is a plain character,
  the backtick escapes), by two rules.
  **A word** that is a private path (after `~`, `..`, quotes, `=`, `$(…)` and `cd`), or a wildcard that expands to
  one, is denied, a mere mention (`echo secret.txt`) and the target of a redirection included. The exception is a
  program that shows names only (`ls`, `dir`, `Get-ChildItem`, `stat`, `du`, `tree`, `test`, `find` without `-exec`,
  `fd` without `-x`, `rg --files`, `git ls-files`, …) and whose output goes to no program that takes the names.
  **A folder that holds a private path** is denied to every program that is not known to be harmless. The guard
  keeps a short list of programs that show names or open nothing (`ls`, `find`, `stat`, `echo`, `cd`, `mkdir`, …)
  and takes any other for one that reads, copies, moves, deletes or changes what it is given: a program it has never
  heard of is denied, not let through. That holds for every folder among the command's words, the destination of a
  copy or a move included (write `mv pub/a.txt ./a.txt`, not `mv pub/a.txt .`), and the folders a wildcard expands
  to. So `docker build .`, `rsync -a . host:x`, `tar czf x.tgz .` and `python tool.py .` are denied in a folder that
  holds a private path, like `cp -r . /tmp/x`: name the folders that hold none.
  **A program with no folder among its words is not judged, and reads what it likes in the folder it runs in:**
  `npm test`, `python -m pytest`, `make`, `git commit`, `git status` go on working beside private files. The same
  holds for the **tools that work on a project** and do not show its files, when a folder is named to them: linters,
  formatters, type checkers, test runners, builders, package managers and script runners (`eslint`, `prettier`,
  `black`, `ruff`, `mypy`, `pytest`, `make`, `cmake`, `cargo`, `go`, `npm`, `pip`, `uv`, `claude`, …, also as
  `python -m pytest`). `eslint .`, `pip install -e .`, `cmake ..` and `npm run build` work; a private file named to
  one of them is denied, and so are the names a lister feeds it (`eslint $(ls)`).
  A search that names no path is judged over the folder it runs in (`rg x`, `grep -r x`, `git grep x`,
  `find -exec`, `Select-String`), also after `if`, `then`, `do`, `while` or `!` and behind a program that only starts
  another (`sudo`, `env`, `time`, `xargs`, `watch`, …). A quoted string is read as a command for a program that may
  run it (`bash -c "…"`, `ssh host "…"`); to one that takes text (`echo`, `grep`, `git commit -m`) it is words, read
  by the first rule only. So are the lines of a here-document (a commit message, a file's content, code for an
  interpreter), unless a shell or `ssh` reads them (`bash <<EOF`): then they are commands. A `$(…)` in a string or
  in a here-document runs, and is judged. A program that lists names counts like a reader when its output goes on to a program
  that takes the names: as the words of a command (`cat $(ls)`, `for f in $(ls)`), or through a pipe unless the next
  program only reads text (`grep`, `head`, `sort`, `wc`, `Select-Object`, `Where-Object`, …, and `cat` in a POSIX
  shell; in PowerShell `cat` is `Get-Content` and takes the names); so
  `ls | xargs cat`, `Get-ChildItem -Recurse | Remove-Item` and `git ls-files | xargs cat` are denied where
  `ls | wc -l` is not.
  `rg` and `git` count only files git does not ignore: `rg` unless it has `--no-ignore`, `-u`, `--hidden` or a
  `--glob` that includes files (its globs are read as the Grep tool's `glob`), or is given an ignored folder; git
  unless it takes ignored files too (`add -f`, `stash --all`, `clean -x`, `grep --no-index`, `ls-files -o`).
  `git add -A`, `commit -a`, `stash -u`, `clean` and `archive` are judged over the whole working tree. After
  `git -C DIR`, `tar -C DIR` and `make -C DIR` the words are found in DIR. The denial says how to rephrase.
  The `--input` values of an
  `orch run local --private` command, and the operands of `orch private add|check`, are not read as paths, and only
  when `orch` itself is the program of the command. A URL (`https://host/…`) or `user@host:path` is not read as a
  path, and a path on another machine (`\\server\share\…`) is judged by its text alone: the guard never connects to
  a host a command names. **Left open besides:** `git diff` / `git log -p` of a tracked private file, a bare name
  for a file that does not exist yet (`echo x > secret.key`: writing, not reading), the output of a loop or a group
  piped on (`for …; done | xargs cat`), a `cd` in the background, text piped into a shell (`cat <<EOF | bash`), a
  file that becomes private between the check and
  the read, a file name with a backslash in it on Linux and macOS, a Windows volume path (`\\?\Volume{…}\…`), and
  other MCP servers' tools.
- **The list and its surroundings are guarded.** `Edit`/`Write` of `private_paths.json`, of the hook's interpreter
  cache or of the launcher's code cache (`.pycache/orch_core.*.bin`) is denied; so is a
  shell command with a word that resolves (quotes, wildcards and `..` undone) to one of them, or that gives the
  folder `~/.lanewise` itself or the cached interpreter to a program that is not known to be harmless (`mv`,
  `rm -r`, `chmod`, `tar`; looking with `ls` is fine, and so is running the interpreter) or writes it with a
  redirection. `orch private remove` from
  a guarded shell is denied: only the operator removes a rule, in their own terminal or with `!` (`orch private add`
  stays open to the orchestrator). The launcher runs the cached interpreter only if it is an absolute path to a file
  named `python*` or `py*`. Anyone who can already run arbitrary code as you is not stopped: this is a guard against
  accidents, not a sandbox.
- **Executors and the manual lane** read their working folder themselves. `orch run` refuses (exit 2) to start any
  executor except `local` in a project that holds private paths, wherever in it the executor would start: it scans the
  whole project (the git top level of the working folder; outside git, the working folder itself) and names the
  rules' directories and how many files they cover. A link to a private path, or to a folder that holds one, counts
  too; a rule of a folder above the project (`~`: `.ssh/**`) does not
  stop runs in the projects below it. `orch handoff new|offer|take` refuses by the same scan of the project folder (the
  manual worktree sits inside it), and `new|offer` a private `--prompt-file`.
  Run an executor in a worktree (`orch worktree add`), which holds tracked files only;
  a private path that git tracks is in it too, and then only the local lane can work on it. The refusal keeps private
  files out of where an executor is sent, not out of its reach: Codex's sandbox limits writes, not reads, so it can
  read files outside `--cd` (the main folder of a worktree included) if it goes looking. `orch run local` takes
  private files as `--input` or `--prompt-file`, and without `--private` refuses them; an agent run in a folder that
  holds private paths is allowed and is always treated as `--private`. Every other executor refuses a private
  `--prompt-file`, and a prompt that names a private path that exists, or a wildcard that reaches one (naming the
  rule).
- **Project instructions.** For every executor except `local`, an `@import` of the project's `CLAUDE.md` or
  `AGENTS.md` that is private (or whose copy in the main folder, for a worktree, is) is left out of the instructions
  `orch run` hands over, with the line `[a private file is left out: orch private list]`, and `orch run` says so once.
  Claude Code itself loads those imports for the session and for the `claude` executor before any hook runs, so **do
  not `@import` a private file**: `orch private add` and `orch status` warn when one is.
- **`codex`** is guarded by that refusal alone. **`claude`, `claude-sdk` and `deepseek`** run a headless Claude Code
  with hooks off or no plugin installed, so they never load the guard either; the same refusal is their protection.
- **If the list cannot be read** (broken JSON, an unknown version, an invalid glob), the guard denies the file and
  shell tools for every path and `orch run` starts no executor, the local one included, until it is fixed
  (`orch private list` says what is wrong). `orch status` and the session start show a `Private paths` block (`covered   3 rules, 12 files (…)`) when the
  project has any.

## Usage

Usually there is nothing special to do: give it a task and the skill kicks in on its own. To invoke it explicitly:

Configuring the plugin is done in the session, in plain words; "how do I set this up here?" is answered by the
[`settings` guide](skills/orchestrate/reference/settings.md) (`orch guide settings`), which maps every setting to its
command, storage and scope.

| Command | What it does |
|---|---|
| `/lanewise:run <task>` | split → assign models and effort → execute |
| `/lanewise:status` | who is unavailable, what is pending on the manual channel, what comes next |
| `/lanewise:quota codex is out until 18:00` | report a limit (or "Codex works again", "topped up DeepSeek") |
| `/lanewise:profile deepseek work` | executor profiles: which key/account, models and rules, per project or by default (see below) |
| `/lanewise:manual` · `AG-0004 to Antigravity` | the manual task pool: show it, take a task, mark it done or cancel it |
| `/lanewise:done AG-0003` | a manual task is done (if the agent did not write RESULT.md) |
| `/lanewise:away until 19:00` / `back` | close or reopen the manual channel |
| `/lanewise:usage` · `list` | session usage: which model did what and how many tokens it spent |
| `/lanewise:activity` · `yesterday` | each session's work and idle intervals, what it waited for, and the sums ([below](#session-activity-work-and-idle-time)) |
| `/lanewise:lead` · `no claude` · `local` | a new terminal window where DeepSeek leads in this project ([below](#deepseek-as-the-lead)), or privately a model on this machine ([A local lead](#a-local-lead-a-private-session)) |

You can also report limits without commands, in plain words: "Sol is out until 9 am tomorrow", "Argon's weekly quota ran out, it resets on Wednesday", "Opus is running low — go easy on it". Restrictions with a stated time lift on their own. If Codex hits a limit or DeepSeek runs out of balance, exit code 75 signals it: the block is set automatically and the task goes to a fallback.

## Claude subscription budget: use it or lose it

A Claude subscription's 5-hour window expires at its reset, and whatever was not used is gone, while DeepSeek and
other API-key executors cost money per token. Lanewise projects the window to its reset at the current pace. The
status line shows it after the used share, with the reset it is heading for: `5h 40% → ≈70% by 18:00 · week 60% →
≈80% by Wed`; the Claude subscription block of `orch status` says `5-hour window   40% now, ≈70% by 18:00 (in 2h
10m)`. It is the same number the mode is
decided on, left out only while it cannot be computed (too early in the window) and never below the used share; an
old measurement keeps it, followed by its age. The
usage numbers are account-wide, so every session on the account is included. The pace is the higher of the window
average and the last 30–60 minutes, which tracks every instance that is consuming right now (neither is projected
during the first hour of the window; a used share already at the reserve counts at once). The week's pace is that of
the last 7 days, across the weekly reset, so a new week is projected from the week before and not from its first
hours; it follows a change of habits over several days. A reserve (10% of the
window and 10% of the week by default) is kept for your other sessions and as a safety margin:

- **surplus** — at least 30% of the window would expire unused beyond the reserve, and the weekly limit has room.
  Until the reset, the orchestrator gives Claude subagents the subtasks it would otherwise give to API-billed
  executors. Codex and the manual pool keep their tasks. When several sessions are active, each one
  gets its share of the surplus, so they don't all pile onto Claude at once.
- **tight** — the five-hour window reaches its reserve, or weekly usage reaches its reserve, or the weekly
  projection reaches it after the first 24 hours. Weekly TIGHT works without current five-hour numbers. The
  orchestrator treats Claude as low and offloads to Codex and DeepSeek.

Each figure is used with its own measurement time: a five-hour sample older than 20 minutes shows its age and cannot
enable SURPLUS, while a weekly overrun raises TIGHT without current five-hour numbers.

The mode appears in `orch status` and at session start, in the heading of the Claude block, and the orchestrator
gets an event, the same block, when it changes:

```
🔵 Claude subscription — SURPLUS
   5-hour window   6% now, ≈30% by 03:00 (in 3h 56m)
   week            87% now, ≈94% by Wed 06:00 · reserve 10%
   sessions        3 active
   → until 03:00 give subtasks to Claude subagents, not to API-billed executors: ≈60% of the window
     would expire · unused beyond the reserve at the current pace (window average); API-billed:
     DeepSeek, API-key profiles · orch guide budget
   offer           usage counts ×0.5 until Jan 4 03:00
```

`orch status` shows each source as such a block (plan credits, Codex, API keys, local models, private paths,
restrictions, profiles, manual tasks), its verdict in the heading (`🔵 SURPLUS` spend it, `🟡 TIGHT` conserve,
`🔴 TIGHT (exhausted)` a limit or the money used up, `🟢 OK`), one fact per line and the advice after `→`; `orch status --brief` (the session start) the
same with less detail, and the Telegram status the same blocks in short lines for a phone. `orch status set
yesterday=on today=on` adds the work and idle time of those days, `outside_orch=on` what was spent on a key outside
`orch`; `orch status settings` lists the options. The numbers come from Claude Code itself, which passes them to the status line command (`rate_limits`). Set Lanewise's
command as your status line once, in `~/.claude/settings.json`:

```json
"statusLine": {"type": "command", "command": "orch statusline"}
```

To keep your own status line, use `orch statusline --then "<your command>"`. Without the status line you can give the
numbers in plain words ("Claude: 40% of the session used, resets at 18:00") → `orch budget set --used 40 --resets 18:00`.
`orch budget` shows the current state and the active consumers Lanewise knows of. Those are the Claude Code
sessions with this plugin active in the last 15 minutes and running `orch run claude` executors; a session led by
DeepSeek doesn't count. A Claude-led session waiting for an `orch run` it started (any provider) stays in that
count while the run lasts; a run from a session Lanewise has not seen creates no entry. The thresholds live in the
`claude` profile: `--opt reserve=25` (keep more for other
sessions), `week_reserve=15`, `surplus=50`, or `surplus=off` to switch the mode off; `week_surplus=20` (default) — the
status line of the Claude subscription says when that much of the week would expire unused at its reset, and when the
plan credits would expire too, `orch status` names the one with more to lose, to spend first, and the pace that uses
both: `pace needed  ≈3 parallel Claude tasks` from the recent burn of a task, `behind` when the last two hours fell
short, and, when more would be needed than run at once (`--opt parallel=4`, default 4), to stop drawing the credits.
12 and 4 hours before the week ends (its reset or a planned free reset) with 5% or more still unused, the status line,
`orch status`, a hook event and Telegram remind you, with the pace needed (`orch guide budget`).
Lanewise also watches the orchestrator's own limits: before a five-hour window would run out at its reset, or a
week, spend limit or balance would run out within two hours or with under 5% left, the hooks ask one question in
each session — pause this session until the reset, continue and ask again later (after an hour or ten points of
growth), or continue without questions in this session (`orch watch answer …`). It uses the budget's own pace and
projection; for the week and a monthly spend limit it also warns early, when both pace estimates exhaust the limit
well before the reset. For a Claude window the question quotes the status line's projection and names its pace (`70%
used → ≈118% by the reset at this pace (the last 1d 6h)`). `orch watch` shows every limit projected, and the status line marks a paused
session.
Thresholds are `--opt` settings of the `claude` profile (`watch_horizon_h=2`, `watch_low=5`, `watch_early_share=15`,
`watch_early_min_data_h=24`, `watch_ask_again_min=60`, `watch_ask_again_step=10`), `watch_early=off` turns off only
the early warning, and `watch=off` silences the watcher — `orch guide budget`.

**Limit promotions.** When a provider announces that usage counts at a fraction for a while, tell the orchestrator, or
record it yourself; the forecast, the modes and the limit watch then reckon with it before, during and after:

```bash
orch promo add claude --factor 0.5 --from 2026-12-21T11:00-08:00 --until 2027-01-03T16:00-08:00   # usage counts half
orch promo reset claude --by 2026-12-24T23:59-08:00                                               # one free limit reset
orch promo reset claude --plan "2026-12-25 09:30"                                                 # when you will use it
orch promo                                                                                        # what is recorded
orch promo remove claude --index 1                                                                # drop a window
```

`orch status` then says `usage counts ×0.5 until Jan 4 03:00` and `free limit reset available until Dec 25 10:59 ·
claude.ai Settings > Usage` in its `offer` rows, the Telegram status `🎁 usage ×0.5 until Jan 4 03:00` and `🎁 free
reset until Dec 25 10:59`, and the status line `×0.5 · ↺ free reset by Fri`. You use the reset,
in claude.ai; Lanewise reminds you 24 and 3 hours before it expires, names it in the pause question, and marks it used
when it sees the week drop by 10 points or more with its reset time unchanged (or `orch promo reset claude --used`).
A planned use (`--plan`, cleared by `--unplan` or `--used`) ends the week for the forecast until then: `week end  the
week ends at the planned reset Fri 09:30`, and what would expire, the plan credits' forecast and the reminders count
to it. Codex offers work the same way (`orch promo add codex …`) — `orch guide budget`.

A project whose Claude or Codex profile has an API `key` is API-billed instead: no subscription block, no mode, and the
session doesn't write its numbers into the shared snapshot.

Codex's limits are read the same way from its own session logs (`$CODEX_HOME/sessions/…`, an undocumented format
parsed defensively) and shown as a `Codex subscription` block next to the Claude one, `🟡 Codex subscription — TIGHT`
with `→ treat Codex as low` when a window or its projection reaches the reserve — see the `codex` profile's
`reserve`/`week_reserve`.
The status line gets up to three more blocks: `⏸ paused until 16:50` while the session is paused, the Codex limits,
and the current session's tokens per account, one account per
line — the first on the heading line, each further one indented by two spaces — with cache reads as a third figure and
left out when an account had none, which agrees with `orch usage`:

```
Session in/out: Claude 370k/111k +28M cache
  Codex 450k/84k
```

An account is a profile label, so a provider whose usage goes to different accounts shows one counter each, never a
sum: with a subscription login and two DeepSeek keys,

```
Session in/out: Claude 1.5k/150 +6.0k cache
  Codex 400/40
  DeepSeek@client 500/60
  DeepSeek@personal 100/10
```

The plain account (the built-in profile) comes first within a provider, then the labels alphabetically. This session's
own Claude thread counts under its key profile's label when it bills to a key, else as `Claude`, together with
`orch run claude` on the same default login. A non-Claude lead's own thread and its `orch-*` subagents count under
the lead's label — `DeepSeek@work`, not plain `DeepSeek` — whether the lead was launched or detected.

## DeepSeek as the lead

When Claude limits run out, to save Claude quota, or for a setup without Claude at all, start the session with
DeepSeek as the orchestrator — from a terminal, in the project:

```bash
orch launch deepseek                       # DeepSeek leads; Claude is still available as an executor
orch launch deepseek --no-claude           # no Claude models at all in this session
orch launch deepseek --profile work --model deepseek-v4-pro --use codex=alt -- --resume   # Pro on purpose
orch launch deepseek --window              # the same in a new terminal window; works inside a session too
orch launch deepseek --dry-run             # show the command and the environment (key masked)
```

The key, the models and the limits are the project's: each project uses the `deepseek` profile bound to it or to a
directory above it (`orch profile show`), and a project where DeepSeek is off refuses.

`--window`, or `/lanewise:lead` in a session, checks all that first and then opens the window, so a refusal shows
where you asked. The new window resolves the key itself, so no key is on its command line, and it gets neither the
current session's `CLAUDE*` variables (your config directory apart) nor a DeepSeek lead's endpoint and token. It opens
your default terminal on Windows, Windows Terminal under WSL, Terminal on macOS and `x-terminal-emulator` on Linux;
`ORCH_TERMINAL` names another one, as a command the launch is appended to (`ORCH_TERMINAL='kitty --'`). Under WSL and
on macOS the new terminal does not inherit your shell's environment, so the key must be in `secrets.env`: `--window`
refuses when it is only exported in the shell. If the launch fails, the window stays open until Enter.

This is the same Claude Code with your settings and plugins, but every model request goes to DeepSeek's
Anthropic-compatible API: the main thread and all subagents run on the lead model (default `deepseek-flash`), and
background calls run on the profile's fast model. The key comes from the `deepseek` profile or `secrets.env`. Your
`ANTHROPIC_*` variables are dropped for the session, so no Anthropic credential is sent to DeepSeek. The skill, the
registry, profiles and the manual pool work as usual; `orch status` starts with `Lead: …`, and the orchestrator
follows [`reference/lead.md`](skills/orchestrate/reference/lead.md):

- Claude is reached only through the Claude executor (`orch run claude`, on your Claude login and its limits);
- `--no-claude` (or `orch profile use claude off`) turns that off too: `orch run claude` answers `PROFILE_OFF`, and
  cross-review goes Codex ↔ DeepSeek;
- `--use PROVIDER=PROFILE` picks profiles for the whole session, including the lead itself; only an explicit
  `--profile` overrides it. Disabled or unknown lead profiles refuse to launch.

A session started by hand on DeepSeek's endpoint (`ANTHROPIC_BASE_URL=https://api.deepseek.com/anthropic` plus
`ANTHROPIC_AUTH_TOKEN`, no `ORCH_LEAD`) is detected as a lead by every `orch` process, hooks and the status line
included: the endpoint is one an adapter declares (`# orch-endpoint:`), and the token picks the profile whose key it
is (`DeepSeek@work`), else the bare provider. `orch status` then says
`Lead: DeepSeek@work · … (detected: ANTHROPIC_BASE_URL)`, routing, `orch key` and the worker environment follow as
under `orch launch`, and the session's own thread counts under the lead's label in `orch usage` and the status
line. Anthropic's own API and other proxies are not a lead. A detected lead has already started, so SessionStart
only warns when its spend scope is at the limit.

Limits of the mode: images need a model with vision — `deepseek-flash` sees them, and `deepseek-v4-pro` is told it
cannot and must not guess (a PDF only as page images, with `pdftoppm` on `PATH`); web search is DeepSeek's
server-side one, billed per call; and Claude Code's cost estimate in `orch usage` assumes Claude prices.
The launch environment drops `ANTHROPIC_*` and `CLAUDE_CODE_OAUTH_TOKEN`; the lead still uses the operator's config
directory and tools, so this is credential hygiene, not a sandbox. The Claude executor (`orch run claude`) reloads
the user settings of its config dir: if their `env` points `ANTHROPIC_BASE_URL` at another provider's lead endpoint
(or sets a non-Claude `ANTHROPIC_MODEL`), the run fails before starting with `STATUS: BLOCKED` and names the setting, rather than running off Claude.

Parallel sessions serialize shared state through bounded OS locks and atomic JSON writes, so tasks and usage survive
them; busy hooks and the status line skip their update silently. Manual `new` and `take` obey the profile's hard
`max_open` even with `--force`. `handoff wait --any` returns an existing unreported final result once.

## Executor profiles: keys, accounts, rules, projects

A profile describes **how** the orchestrator uses an executor: with which API key or account, which models and effort levels are allowed, whether it may change files, which tasks to use it for. Each provider (`claude`, `deepseek`, `codex`, `antigravity`) has a default profile, and a project can pin a different profile or switch the executor off entirely (`off`). With no configuration the built-in `default` profile applies: the normal environment (`~/.codex`, `DEEPSEEK_API_KEY`) with no restrictions, so everything works out of the box.

An executor on an API key instead of a login is a profile too — Codex here, and the same shape for Claude:

```bash
# `work` is a free label, not a fixed word; the key itself goes into ~/.lanewise/secrets.env as
#   CODEX_API_KEY_WORK=sk-…  (never into the command, the repository or your shell history)
orch profile set codex work --key CODEX_API_KEY_WORK
orch profile use codex work       # binds the profile to the project in the current directory
```

None of this is needed with the usual ChatGPT login (`codex login`): the built-in `default` profile uses it.

You can manage profiles right in the session, in plain words or with `/lanewise:profile`: "don't use DeepSeek in this project", "use DeepSeek with the work key here", "don't offer Antigravity in this project", "leave Codex alone by default". The orchestrator turns this into commands:

```bash
# several DeepSeek keys: the keys themselves go in ~/.lanewise/secrets.env, the profile holds only the variable name
#   DEEPSEEK_API_KEY=sk-…        (personal)
#   DEEPSEEK_API_KEY_WORK=sk-…   (work)
orch profile set deepseek personal --key DEEPSEEK_API_KEY --default
orch profile set deepseek work --key DEEPSEEK_API_KEY_WORK --models deepseek-flash,deepseek-v4-pro \
  --max-effort high --write no --use-for tests,review --rules "open-source code only"

# a second Codex account: its own CODEX_HOME (login) and, optionally, a codex --profile settings layer
orch profile set codex alt --home ~/.codex-alt --codex-profile fast
CODEX_HOME=~/.codex-alt codex login          # PowerShell: $env:CODEX_HOME="$HOME\.codex-alt"; codex login

# manual channel: Argon only, and no more than one task in hand
orch profile set antigravity argon --models gemini-4-argon --max-open 1

orch profile use deepseek work               # for the current project (the whole git project, including its worktrees)
orch profile use antigravity off             # no manual tasks in this project
orch profile use codex off --default         # Codex is off by default
orch profile use claude off                  # no Claude workers in this project (no orch-* subagents, no orch run claude)
orch profile use deepseek work --path ~/work # every project under ~/work
orch profile use deepseek inherit            # remove the project binding
orch profile rules --set "Do not touch credentials" # requirements for every executor here
orch profile rules                           # show applicable project rules
orch profile rules --clear                   # remove the project's entry
orch profile show                            # what applies here and where it comes from
orch profile list                            # all profiles, defaults and bindings
```

Resolution order: `--profile` on a specific run (only when you ask for it) → session-wide choices (`ORCH_PROFILES=claude=off,codex=alt`, set by `orch launch --no-claude` / `--use`) → the binding of the project or of the nearest directory above it → the default profile → the built-in `default`.

Project rules are private requirements for the orchestrator, independent of profiles and their fallbacks. Use
`--path /path/to/dir` to set or clear a directory's rules; all matching parent rules apply.

| Field | Meaning | Enforced by |
|---|---|---|
| `session_soft`, `session_hard`, `balance_floor` | optional session account decrease percentages (above 0 to 100; soft below hard) and nonnegative floor in the account currency; DeepSeek balance API only. Soft yields to Claude TIGHT; hard/floor always apply. Fresh balance required before a run; exit 75 `SESSION_BUDGET`, fallback takes over. Each session has its own baseline and counts all account spending; spend limits still apply. Empty CLI values clear fields. See `orch guide spend`. | `orch` |
| `key` | name of the variable holding the API key (from the environment or `secrets.env`); the adapter receives its value as `DEEPSEEK_API_KEY` (`ANTHROPIC_API_KEY` for `claude`, `CODEX_API_KEY` for `codex`) | `orch` |
| `home`, `codex_profile` | Codex account (`CODEX_HOME`) and the `codex --profile` settings layer; for `claude`, its config directory (`CLAUDE_CONFIG_DIR`) | `orch` |
| `fast_model`, `base_url` | DeepSeek: model for light background calls, endpoint | `orch` |
| `small`, `medium`, `max_ctx`, `max_output`, `ram_reserve_gb`, `ollama_url`, `lmstudio_url`, `ollama_models`, `rules` | `local` only, set with `--opt`: the two models (`ollama:<id>` or `lmstudio:<id>`), context and answer limits, RAM left free, loopback server addresses, the Ollama model folder, whether the project rules are sent. See `orch guide local` | `orch` |
| `agent_ctx`, `agent_tools`, `agent_full_prompt`, `agent_turn_timeout` | `local` agent runs, set with `--opt`: the context the model gets (default 32768, at least 8192), a comma list narrowing the mode's tools, `yes` for Claude Code's full prompt instead of `--bare`, and seconds per request (default 900, 300–1800) | `orch` |
| `lead_ctx` | `local`, set with `--opt`: the context of a local lead's model (`orch launch local`, default 65536) | `orch` |
| `credits`, `cycle_day` | `claude-sdk`: a Claude plan's monthly API credits in USD and the day of the month they renew (at 00:00 UTC); the spend counter follows that period, and the key is refused for Claude Code | `orch` |
| `credits_reserve` | `claude-sdk` with `credits`: USD left untouched (default 3); a run that would not fit above it is refused, a running one stops at it (`CREDITS_RESERVE`, `SPEND_LIMIT`, exit 75) | `orch` |
| `off` (instead of a profile) | the executor is not started: `orch run` / `orch handoff new` → `PROFILE_OFF`, exit 75 (`--force` doesn't help) | `orch` |
| `models` | allowed models, the first one is the default; for Antigravity, model keys (`gemini-4-argon`) | `orch` |
| `max_effort` | effort ceiling: anything higher is lowered, with a note in the report | `orch` |
| `write: false` | `analysis` only, writing tasks are rejected | `orch` |
| `max_open` | Antigravity: how many manual tasks at once | `orch` |
| `use_for`, `prefer_for` | task types (`tests`, `docs`, `review`, `implement`…): only for these / these first | orchestrator |
| `rules` | free-form rules ("open-source code only", "don't touch migrations") | orchestrator |

What a project binding gives you:
- **Its own balance and its own limit.** If the `work` key runs out of money, only `deepseek@work` is blocked. Projects on other keys keep working. "Topped up DeepSeek" lifts the blocks on all keys.
- **Keys stay out of the repository.** Everything is stored in `~/.lanewise/profiles.json`, with the project path recorded in a normalized form (`c:/users/…`). If `ORCH_HOME` is shared, the bindings match between Windows and WSL.
- **A corrupted file doesn't re-enable what you turned off.** If `profiles.json` can't be read, CLI executors and manual tasks are not started, and `orch status` warns about it.

A profile with an API `key` is **API-billed** (per token), not a subscription: `orch status` shows it bills to the key,
there is no `Claude subscription` / `Codex subscription` block and no SURPLUS/TIGHT, and routing treats it as the
offload lane. The key is *explicit-only* — only the profile's `key` supplies it, so a stray `CODEX_API_KEY=` line in
`secrets.env` never switches a login profile to API billing. A rejected key (401) names the profile and is an ordinary
error; an exhausted balance still reports the limit as usual.

For Claude, `orch profile use claude <profile>` with a key profile also writes Claude Code's `apiKeyHelper` into the
project's `.claude/settings.local.json` (git-excluded), so **the session itself and its subagents** bill to that key;
`--default` writes it to your user settings instead. It takes effect after a restart, and `/status` shows the active
credential. Switching back to a login profile (or `inherit` / `off`) removes the helper when orch wrote it. `--path`
binds a profile for `orch run claude` only and says so.

## Manual channel: a task pool for Antigravity and other agents

Tasks that are worth doing by hand in Antigravity (UI checks in a browser, a broad review, a second opinion from another model family, long autonomous work) go **into a pool** instead of being dumped on you right away. You choose what to take and when.

1. **Browse the pool:** `/lanewise:manual` (or "what's in the pool?"). The same list is in `<project>/.lanewise/MANUAL.md`, which you can keep open in your editor. It shows each task, the suggested agent and model, and how long it has been waiting.
2. **Take a task:** "AG-0004 to Antigravity" (or "AG-0004 to Cursor"). The orchestrator runs `orch handoff take`: it completes TASK.md in the project folder and shows a card with the folder, the model and thinking level, and the line to paste — on your clipboard only with `--clip`, which `/lanewise:manual` passes.
3. You keep the project folder open in the agent, pick the model and paste the line. **That's it.** You don't need to report back when it's done: the agent writes `RESULT.md` itself.

The pool has a clock that runs from your last take (or from when the pool opened). Each time 5 minutes pass without a take, the orchestrator checks the pool. It takes back every task that is no longer worth waiting for — you are away, the task now blocks other work, or an automated executor would do it just as well — and runs them, in parallel where that is allowed. If there is no such task, it takes back only the next one, and only once the previous one it took this way has finished. So while you are picking tasks nothing is taken away, and an ignored pool drains one task at a time. A take restarts the clock. It hands a task straight to you, bypassing the pool, only when you ask (`orch handoff new`).

**How the agent learns it is part of the system.** `orch` adds to TASK.md:
- the role: you are a Lanewise executor, the task was set by the orchestrator (Claude Code), which will also review the result;
- links to the project rules (`CLAUDE.md`, `AGENTS.md` — whichever exist);
- the protocol: on start, `RESULT.md` with the lines `STATUS: IN_PROGRESS` and `AGENT: product · model`, at the end `DONE`, `BLOCKED` or `FAILED` and a report; the scope; a ban on launching other agents. A task is **read-only** by default: the agent may write only its `RESULT.md` and is told to run no shell commands, since each one can stop and wait for your confirmation. A task that changes files (`--write`) works in a git worktree of its own that `orch` makes inside the project folder (`.lanewise/wt/<id>`, branch `ag/<id>`) when the task is taken; it leaves the changes uncommitted and the orchestrator reviews and commits them. Either way the agent keeps the project folder open and is never switched: you do not open the worktree. Several such tasks can be open at once, and the project folder may be dirty. A folder that is not a git repository takes read-only tasks only. Tools that walk hidden folders (jest, for one) may see an open nested worktree.

For Antigravity, the project folder also gets one general rule, `.agents/rules/lanewise-task.md`, with `trigger: always_on`. Antigravity injects it into every turn, so the protocol isn't lost in a long session; it applies only when a message names a task id, so several open tasks do not mislead each other. The rule is excluded from git and stays after a task closes. Antigravity needs no extra setup. If you like, add a line to your global rules (`~/.gemini/GEMINI.md`): "follow tasks from `.lanewise/handoffs/*/TASK.md` strictly according to their protocol".

The `AGENT:` line goes into the usage log, so you can see who completed a manual task and with which model.

How the orchestrator learns that a task is finished:
- **while it is working** — a hook after tool calls, at most once a minute;
- **at the end of each of its turns** — the Stop hook won't let it finish if a result has arrived and makes it process the result: verification, cross-review, merge;
- **on any message from you** — the prompt-submit hook;
- **when there is nothing else to wait for** — it starts `orch handoff wait --any` in the background. If your version of Claude Code wakes the session when a background command finishes, it carries on by itself. If not, the event is picked up with your next message, even just "so?". For desktop notifications, set `ORCH_NOTIFY_CMD` to any command that takes the text as `$1`.

If an assigned task hasn't been started within 30 minutes, you get a single reminder. If it hasn't been started within 180 minutes, the orchestrator reassigns it to a fallback. You have at most two tasks in hand at once, and the pool holds at most five. Small tasks are batched and handed out together. All these numbers are configurable in the registry, in the `operator` section. An `antigravity` profile (or `cursor`, etc.) lets you turn off the manual channel for a project and limit the models and the number of tasks.

**Important (Google ToS):** the plugin does not control Antigravity programmatically. It doesn't run `agy`, doesn't use computer use, doesn't paste text and doesn't touch OAuth. It only writes and reads files in the project folder (TASK.md, RESULT.md, the general rule and the task's own worktree). Do not add such automation: Google bans accounts for it.

## Usage log: who did what and how much it spent

`orch usage` (or `/lanewise:usage`) shows, for the current session:

```
Session 3f9a1c2e · “Config parser” · 29.10 12:01–16:40
  who                          model                    effort  what for                          input   cache  output
  orchestrator                 claude-opus-5-6          xhigh   main thread                        1.2M     45M    310k
  subagent orch-sonnet-high    claude-sonnet-5-6        high    Find parse() calls                  80k    1.1M     12k
  codex                        gpt-6.1-terra            high    Implement the parser · OK · 6m     210k    1.8M     25k
  deepseek@work                deepseek-flash           high    Parser tests · OK · 3m              95k    600k    9.0k
  antigravity (manual)         Antigravity · Gemini 4…  High    Form UI check · DONE · 42m            —       —       —
  Totals by model: …
```

- **Claude: main thread and subagents** — taken straight from the Claude Code session transcript: the model, effort and tokens of every response. For a subagent, its type and the task `description` are shown.
- **Codex, DeepSeek and the Claude executor** — every `orch run` writes to `~/.lanewise/usage.jsonl` the model, the task (`--task` or the first line of the prompt), the status, the time and the tokens reported by the adapter. A run killed together with `orch run` is logged as `KILLED` with the usage it had reached.
- **A DeepSeek-led session** shows `lead: deepseek…` in its header and DeepSeek model ids for the main thread and subagents.
- **Local runs** are a kind of their own at $0, never added to subscription or API-billed totals.
- **Manual agents** don't report tokens. For them you see who did the work (the `AGENT:` line from RESULT.md), with which model and how long it took.

There are other modes too: `orch usage --list` shows the project's recent sessions, `--session <id>` a specific one, `--json` gives output for your own reports. Usage is collected per Claude Code session, so from a terminal pick one with `--list` and `--session <id>`; `--session none` shows the records made outside a session (a manual task closed from a terminal, an `orch run` outside one). The project is the main working tree of a git repository: the sessions and runs in its linked worktrees (`git worktree add`, `orch worktree`, `orch run --cd <worktree>`) count toward it, in `--list` and `--daily` alike, so a report from the repository or any of its worktrees covers them all; a folder outside any repository (even one that holds the repository) and a separate clone are projects of their own, which `--all-projects` lists; `--daily --under <folder>` sums every project in one folder. Claude Code deletes old transcripts over time, so the SessionEnd hook saves the session's numbers to the log when the session ends. To disable the log and the daily totals below, set `ORCH_USAGE_LOG=0`.

**Daily totals:** `orch usage --daily` sums the last 14 days for the current project by provider, with per-model and per-account rows under each, and the estimated cost; `--days N`, `--since YYYY-MM-DD` / `--until YYYY-MM-DD` (inclusive local days, at most the 60 kept), `--by day`, `--provider`, `--model`, `--key` (`deepseek@work` or the key's variable name), `--project PATH`, `--under PATH` (every project in that folder, summed, with the per-project split; a path inside a repository or one of its worktrees names the repository), `--all-projects` (with the per-project split), `--json` and `--csv`. The account is the profile label, never the key. A lead session and its subagents count on each message's day, so a session crossing midnight splits between the two days; an executor run counts on the day it ended. Where the provider reports an account balance, a block after the table shows each account's first and last figure over the interval (a top-up shows as a rise); `--by day` shows each day's own first and last figure, and `--json` carries them per day. For a subscription account, the table also estimates the project's share of the limit: both the weekly and 5-hour points used in the interval and the project's estimates by tokens and by cost, computed separately per window over days with both token data and limit samples (coverage is named; zero use and missing samples stay explicit, also per day, in JSON and CSV) — sessions from other devices and claude.ai are not in the denominator, so the share can come out too high. Days older than 60 are pruned. A block after the table gives the session time of the same days and projects, as [`orch activity`](#session-activity-work-and-idle-time) counts it: each session's own work and idle time added up (the idle time also by what was awaited), and all sessions together (work while at least one works, idle while the running ones all wait, and the time none ran, of it the computer's sleep); per project with `--under` and `--all-projects`, per day with `--by day`, and in `--json` as `activity` (seconds). It is left out with `--provider`, `--model` or `--key`, since it is not per provider; `--csv` holds the tokens and limits only.

## Session activity: work and idle time

The hooks record, for every interactive session, when it works and when it only waits, with no help from the model.
`orch activity` (or `/lanewise:activity`) shows a day of the current project:

```
2026-12-03
  Session 3f9a1c2e · Config parser
    Work: 4h 02m
      09:01:00–09:05:00    4m 00s  turn
      09:45:00–10:00:00   15m 00s  background work: b2 Run the test suite
      …
    Idle: 10h 58m — waiting for the operator 9h 01m · waiting task 1h 56m · permission prompt 1m 59s
      09:05:00–09:06:59    1m 59s  permission prompt: Bash
      09:20:00–09:30:00   10m 00s  waiting task: b1 Wait for free memory
      10:05:00–10:30:00   25m 00s  waiting for the operator — reason: the next task
      …
    Not running: 9h 00m — computer asleep 6h 30m
      00:00:00–02:30:00    2h 30m
      02:30:00–09:00:00    6h 30m  computer asleep
    Check: 4h 02m + 10h 58m + 9h 00m = 24h 00m ✓
  All 2 sessions: work 5h 01m (at least one session working) · idle 2h 30m (running, none working) · not running 16h 29m (computer asleep 6h 30m)
```

- **Idle** is a session that only waits: for your message, a permission prompt, a question dialog, a limit or its
  reset, or a background task that itself only waits (for free memory, a limit, a timer). **Work** is everything else
  while it runs: turns, tool calls and background tasks that work (a test or CI run, an executor, a subagent). **Not
  running** is the time with no Claude Code process for the session. The three add up to the day: 24 hours, 23 or 25
  on the day the clocks change; a day still in progress adds up to the time so far.
- A wait while a background task works is work, also within a turn: a permission prompt or a question dialog open
  while a CI run goes on in the background.
- The idle time is also summed by what the session waited for (your message, a permission prompt, a waiting task…).
- While the computer sleeps, every process is frozen, so no session runs: the sleep spans of the system log are cut
  out of the sessions' time and shown as "computer asleep" within the time not running, whether a session was open or
  not. The log is Windows' System log (modern standby, sleep and hibernation, read with `wevtutil`, also from WSL),
  systemd's journal (`journalctl`) or macOS's `pmset -g log`; where none can be read, nothing is cut.
  `~/.lanewise/activity/sleep.json` keeps the spans read (their times only) for 60 days, past the log's rotation;
  `ORCH_SLEEP=0` turns this off.
- A permission prompt is seen through the Notification hook, which Claude Code runs 6 seconds into a prompt still
  open, so a prompt answered sooner counts as work. There is no PermissionRequest hook: Claude Code would hold every
  prompt until such a hook ended, and count it as one that may answer the prompt.
- A background task counts by its type (a subagent works, a monitor waits) or by the words of its description (one
  that waits for free memory or a limit waits; a test, CI, build or executor run works). When one starts, the hook
  tells the model how it counts, and `orch activity mark <task> wait|work|operator` corrects it (`operator`: it waits
  for you). A script that waits and then works runs `orch activity mark work` when the work begins: the background
  tasks running then count as work, across turns, until they end or a later mark (`orch guide activity`).
- An idle stretch is put down to the waiting background task started last (free memory, a limit's reset), or to you
  when that task's words or a mark say it waits for you; a monitor that names no wait (an artifact's live updates)
  never gives a cause, so with no other task the wait is yours. Another session's message is what a wait awaited
  only when the turn before it sent one.
- `orch activity note "<reason>"` adds a reason to a wait; the totals never depend on it.
- `orch activity fix HH:MM-HH:MM work|idle [--day YYYY-MM-DD] [--reason TEXT]` is your correction of a past span:
  you were reading the session's output, so it was not idle. The report applies it over what the hooks recorded and
  marks it as yours ("the operator's time"; `"operator": true` in `--json`); a later correction wins over an earlier
  one, and the time the session did not run stays as it was.
- Each session's waits and work are its own; with several sessions, the last line joins them.
- Options: `--day YYYY-MM-DD`, `--since`/`--until`, `--days N`, `--session ID`, `--project PATH`, `--under PATH`
  (every project in a folder), `--totals` (sums only), `--json`.
- A session with no activity lines (from before 0.44.0) is estimated from its Claude Code transcript and marked so.
  There a call you allowed at a permission prompt counts as the wait for your answer, a call that needed no prompt
  works, and `/exit` ends the run. Only a long foreground command whose transcript entry does not say how it was
  allowed (an older Claude Code) is shown as undecided.
- `orch usage --daily` adds these sums for its days next to the tokens ([Daily totals](#usage-log-who-did-what-and-how-much-it-spent)).
- A long session's transcript runs to hundreds of megabytes. What a report read from one of 1 MB or more is kept in
  `~/.lanewise/activity/transcripts/`, so the next report reads only the lines added since; a transcript that changed
  otherwise is read again from its start. A private session's transcript (`orch launch local`) is never kept there,
  nor any transcript read from inside one.
- A session's record is removed 60 days after its last line. `ORCH_ACTIVITY=0` turns the record off.

## Telegram: what needs you, on the phone

Anthropic's Telegram channel plugin brings the chat into a Claude Code session: your messages reach the session, and
the session answers through the plugin's `reply` tool. Lanewise adds its own outbound messages through the same bot
or another one, so a session that needs you can say so where you will see it. It is **off by default**, per project,
and contacts Telegram only once you turn it on with `orch telegram setup`:

- a **turn digest** at the end of each turn, formatted from Claude Code's last message — skipped when the turn already
  answered in the chat;
- **"the session waits for you"**: a question dialog, a permission prompt (unless the session runs the channel,
  whose plugin relays it with buttons) or an idle session;
- a message on each **change** the hooks detect: the budget or Codex mode, spend thresholds, the limit-watch
  question, the end of a pause, a fallback move;
- a **pinned status** message, edited in place at most every few minutes and only on a change, with the Claude,
  pause, Codex, session-token and spend lines the status line shows; once it is a day old, a new one replaces it at
  the bottom of the chat;
- the status on request (`orch telegram send --status`), when `ask` is one of the project's `status` modes.

Setup, the channel plugin, every field and its default: `orch guide telegram`. The bot token stays in the channel
plugin's folder (the plugin's own bot) or is a **variable name** in a secrets file — the project's
`.lanewise/secrets.env` or `~/.lanewise/secrets.env` — never a value in the settings; Lanewise masks every secret
before sending and scrubs the token from every error. Telegram's chats with bots are not end-to-end encrypted: never
put keys, tokens or passwords in a message.

## Project rules for every executor

Different agents read project rules from different files:
- Claude Code — `CLAUDE.md` with `@` imports;
- Codex and Antigravity — `AGENTS.md`;
- the DeepSeek executor (headless Claude Code without project settings) — nothing.

`orch` evens this out: each CLI executor gets exactly the files it doesn't read on its own. Codex gets CLAUDE.md, DeepSeek gets CLAUDE.md and AGENTS.md. `@` imports are expanded, and no rule arrives twice. For a manual agent, TASK.md points to these files.

A convenient layout for a project that uses this workflow is the one this repository uses itself:
- shared rules go in `AGENTS.md`: every agent reads them;
- `CLAUDE.md` holds the line `@AGENTS.md` plus whatever only Claude Code needs.

This way the rules don't drift apart, and each agent sees them exactly once.

## Model registry

`orch registry path` shows which file is currently in effect. Precedence: `<project>/.lanewise/providers.yaml`, then `~/.lanewise/providers.yaml`, then the built-in one. A copy records the version it was made from; when the built-in registry changes later, `orch status`, SessionStart and `orch doctor` warn that the copy is stale.

| Command | What it does |
|---|---|
| `orch registry path` | prints the file in effect |
| `orch registry show [<provider>] [--full] [--json]` | the registry in brief, one provider with its notes, the whole file, or the parsed data |
| `orch registry init [--project] [--force]` | copies the built-in registry to edit, personal or for this project |
| `orch registry models [--refresh]` | the version each model family runs now, the version it replaced and when the provider's list was read; `--refresh` reads the lists now |
| `orch registry update [--dry-run] [--prefer mine\|builtin]` | merges what the built-in registry changed since the copy was made into the copy in effect, keeping your edits |
| `orch registry diff [--accept]` | shows how the copy differs from the built-in registry; `--accept` records the built-in one as current after a merge by hand |

`update` is a three-way merge (`git merge-file`, so it needs git). Its base is the built-in registry the copy was made from: `providers.base.yaml`, which `init`, `update` and `diff --accept` store beside the copy, or else, when the plugin is a git checkout, the file at that version's tag. With neither, it refuses, and you merge by hand with `diff` and `diff --accept`. Where you and the built-in registry changed the same or adjacent lines, it shows the conflicting hunks and writes nothing: rerun with `--prefer mine` or `--prefer builtin`, or edit the copy and `diff --accept`. A merged file that does not parse is not written either. Before writing, it saves the copy as `providers.yaml.bak-<old version>` (then `-2`, `-3`, …).

What it contains:
- **slots** — provider × model × effort, each with a cost (`cost`: the load on the subscription limit; for DeepSeek, the relative token price), a difficulty ceiling (`max_difficulty`) and strengths (`good_for`);
- **default routes** (`routing`) for each task type, including cross-review between the Claude · OpenAI · DeepSeek families;
- **`policy.never_auto`** — slots that are used only with your permission (Codex ultra, Fable);
- **manual channel parameters** (`operator`).

**The newest models by default.** A slot names a moving alias or a family, so a new model release needs no edit:
- Claude's `opus`, `sonnet`, `haiku`, `fable` (Claude Code's aliases) and DeepSeek's `deepseek-flash` follow the newest model by themselves (for a 1M context, `--model deepseek-flash[1m]`).
- Codex `luna`, `terra`, `sol`, `astra` and DeepSeek `deepseek-pro` are **families**: `orch run` runs the newest version the provider lists, the highest version number among the ids of the family it lists for the picker (`gpt-6.10-sol` is newer than `gpt-6.9-sol`; a hidden one does not count). When the provider lists the family's name itself, that name is passed as is. A dated id (`deepseek-v4.1-pro-1214`) is no member of the family: the family stays on the newest plain id. When the run's effort is one the newest version does not support (Codex lists each version's efforts), it runs the newest that supports it; when the profile's `models` name versions, the newest of those; the run says why. `orch registry show` gives each such slot as `sol→gpt-6.2-sol` (for the slot's effort); `orch registry models` lists what every family runs now, and warns when the provider's list has no model of a family.
- A full id (`gpt-6.2-sol`, `deepseek-v4-pro`) **pins** a slot to that version. `orch registry update` keeps a version you set where the built-in registry moved to the family.
- The lists come from `codex debug models` and DeepSeek's `GET /models`, read at most once a day (an hour after a failed read) by `orch run codex|deepseek` with a family, `orch registry show` and `orch registry models`, and kept in `~/.lanewise/models.json`. Without a list a family runs the newest version the plugin knew at its release, and the output says it is unchecked.
- When a family moves to a newer version and a run takes it, `orch run` says so in one line and `orch status` (also the status at session start) shows it once; a run held to an older version (profile `models`, effort) says which is the newest and why it did not run, and leaves the notice to the first run that takes it; a run that does not start records nothing. `orch registry show` and `orch registry models` take nothing of that notice. `ORCH_MODEL_LISTS=off` uses no list, also none stored: families run the newest version the plugin knows, marked unchecked; so does a private session (`orch launch local`), and a profile whose list is withheld (runs on another endpoint) uses no stored one. Such a run records no move. The usage log records the version that ran. A version that `prices.json` does not price yet is estimated at the price of its family's newest version priced now of the same major version (`gpt-6.11-sol` like `gpt-6.2-sol`), a newer major version at the higher of that and the default rate (without the family's off-peak discount), a family's own name (`terra`) as its newest version known here, and the run says `price assumed from <id>`.
- An `orch quota` block on a version (`codex/gpt-6.2-sol`) stops a family run that resolves to it; one on the family (`codex/sol`) stops every version of it, and a block holds for the model's `[1m]` variant too. `orch quota check codex/sol` resolves the family under the profile the project is bound to (or the one named, `codex@work/sol`), at the newest version its `models` allow (the check names no effort), and at the version this plugin knows when that profile is off, unreadable or missing (no stored list). `orch registry show` resolves a slot at its effort lowered to the profile's `max_effort`. A profile's `--models sol` allows every Sol version; `--models gpt-6.2-sol` makes a `sol` slot run `gpt-6.2-sol`.

Effort levels change too: check `/model` in Claude Code and in Codex, the Antigravity model picker and api-docs.deepseek.com.

## New executors (CLI / API / MCP)

- **CLI or API:** copy `adapters/_template.example` to `~/.lanewise/adapters/<name>` and add the provider with its slots to the registry. An adapter can be bash or Python: `orch` runs a Python adapter with its own interpreter, which is simpler on Windows. Invocation: `orch run <name> --model … --effort … --mode analysis|write [--allow …]`. The adapter contract is described in the template: environment variables, exit codes, `usage.json` with tokens, and the `orch-secrets`, `orch-limit-detect`, `orch-context-native`, `orch-profile-env`, `orch-inputs`, `orch-billing` and `orch-stop-grace` directives. Examples: `adapters/codex` is a CLI with its own agent loop, `adapters/deepseek` is an API without one (any Anthropic-compatible endpoint will do), `adapters/claude` is headless Claude Code on your own login; the last two share `adapters/_claude_headless.py`. An adapter that declares `# orch-launch: env` can also lead a session (`orch launch <name>`).
- **A manual agent** (Cursor, Windsurf, Jules…) needs no adapter: the same pool, `orch handoff take <id> --agent cursor`. Its profile and quota are tracked under its own name.
- **MCP:** add the server to Claude Code and describe the provider in the registry with `lane: mcp`. You keep track of such a provider's quota with `orch quota`.

## Where things are stored

| Path | Contents |
|---|---|
| `~/.lanewise/availability.json` | limits and availability, shared by all projects |
| `~/.lanewise/providers.yaml` | your registry |
| `~/.lanewise/providers.base.yaml` | the built-in registry your copy was made from, the base of `orch registry update`; a project copy has its own beside it in `<project>/.lanewise/`. Never read as a registry |
| `~/.lanewise/providers.yaml.bak-<version>` | your registry as it was before an `orch registry update` |
| `~/.lanewise/adapters/` | your own adapters; one here overrides the built-in adapter of the same name |
| `~/.lanewise/secrets.env` | API keys (`DEEPSEEK_API_KEY=…`, `DEEPSEEK_API_KEY_WORK=…`), only for the adapters that declare them |
| `~/.lanewise/profiles.json` | executor profiles, defaults and project bindings (`orch profile …`) |
| `~/.lanewise/private_paths.json` | the private paths: per directory, globs of files Claude and cloud executors cannot read (`orch private …`); only paths and globs, never file contents |
| `~/.lanewise/usage.jsonl` | usage log: runs, manual tasks, session snapshots (`orch usage`); a local lead's private session and its runs are logged with `private session` for their title and tasks |
| `~/.lanewise/daily_usage.json` | daily token totals per project, provider, model and account, the subscription limit points used and each day's first and last account balance, kept for 60 days (`orch usage --daily`) |
| `~/.lanewise/claude_usage.json` | the Claude subscription's last known window usage and its recent history, for the budget mode (`orch budget`) |
| `~/.lanewise/codex_usage.json` | the Codex account's last known limits, per `CODEX_HOME` (the Codex subscription block) |
| `~/.lanewise/session_tokens/<session>.json` | one session's offsets, token totals, `paid_via` (subscription or API) and daily buckets; after a day quiet, hooks/reports fold it and remove it only after the daily store update succeeds |
| `~/.lanewise/activity/<session>.jsonl` | each session's activity record for `orch activity`: per hook event its time and kind, the kind of a turn's start (operator, background task, another session), the tool name and duration of a call, the running background tasks' ids, types, classes and descriptions (cut to 80 characters), your reasons and your corrections (`orch activity fix`: a span, a class, your words); never a prompt, a command or a reply; a local lead's private session keeps no description, words or reason there, only times and classes; removed 60 days after its last line |
| `~/.lanewise/activity/sleep.json` | the computer's sleep spans `orch activity` read from the system log (their start and end only), kept 60 days so they outlive the log's rotation |
| `~/.lanewise/activity/transcripts/<session>.json` | what `orch activity` read from a session transcript of 1 MB or more, so the next report reads only the lines added since: the same kinds of events, the session's title and working folder, the bytes where the reading stopped; never a command; removed 60 days after its last update |
| `~/.lanewise/sessions.json` | active Claude Code sessions and Claude executor runs: the budget's consumer count |
| `~/.lanewise/runs_live.json` | the `orch run` runs in progress on this machine, from every session: run ID, run folder, provider, label, model, project, session, start and `--max-usd` cap; a run leaves it when it ends, so spend lines count the cost its `usage_live.json` reports |
| `~/.lanewise/watch.json` | each session's limit-watch answer (pause until the reset, continue, continue-session) and the limits it answered for; removed at SessionEnd or once the session has been quiet for 7 days |
| `~/.lanewise/promotions.json` | the limit promotions you recorded (`orch promo`): windows in which usage counts at a factor, free limit resets with their deadline, when you plan to use one, when one was used and which reminders were given; local only, nothing is fetched or sent for it |
| `~/.lanewise/balances.json` | each API key's account balance as its provider reported it, and when (`orch balance`); and, for a Claude plan's API credits, the figure you typed in from the Console (`orch balance SCOPE --set`), with what each run going at that time had spent by then |
| `~/.lanewise/status.json` | what `orch status` and the pinned Telegram status show beyond the default (`orch status set`): on/off per option |
| `~/.lanewise/telegram.json` | Telegram settings per project (`orch telegram`): on/off, the variable name holding the bot token or the channel plugin's folder (`key` / `channel_dir`), chat, label, digest size, and the `waiting` and `status` modes |
| `~/.lanewise/telegram_state.json` | the Telegram outbox: messages the hooks queued until the detached sender sends them, the last send result and error per project, and the pinned status message's ID |
| `~/.lanewise/spend_limits.json` | spend limits, their mode and reset, per scope (`orch spend`) |
| `~/.lanewise/session_budget.json` | each session's starting account balance, for the per-session budgets (`session_soft`, `session_hard`, `balance_floor`) |
| `~/.lanewise/prices.json` | your price overrides and the dated entries `orch prices apply` writes |
| `~/.lanewise/models.json` | the model lists `codex debug models` and DeepSeek's `/models` gave, per profile, with when they were read and the last failure; the version each model family last ran; the moves to a newer version `orch status` has yet to show |
| `~/.lanewise/prices/` | one folder per `orch prices check` run: the task written for an agent, then its report |
| `~/.lanewise/workers/deepseek-<platform>/` | isolated Claude Code config for the DeepSeek executor |
| `~/.lanewise/workers/local-<platform>/` | isolated Claude Code config for the local lane's agent runs (a `--private` run uses one inside its run folder and removes it) |
| `~/.lanewise/lead/local-<platform>/` | the Claude Code config folder of a local lead's sessions (`orch launch local`): their conversations and trust answers; no login, plugin or setting of yours. A private path for every other session; delete it to delete those conversations |
| `~/.lanewise/lead/local-<platform>/tmp/<pid>/` | a local lead's session's temporary files (Claude Code's and its tools'), one folder per launcher (`orch launch local`'s process); a launch empties its own and removes everything else there but the folders of launchers that still run (a link is removed itself, never what it leads to) |
| `~/.lanewise/lead/launch/<project hash>/<hash>/` | a local lead's settings file (`settings.json`: denied tools and commands, the project's deny rules, the pinned variables, the one model it may use, the status line) and the project rules it is given (`rules.md`), written at an `orch launch local` once its checks have passed; one folder per content, so launches on other models or contexts do not rewrite each other's. Nothing of a launch is written before that. A launch removes the project's other folders in which nothing was written for 30 days |
| `~/.lanewise/lead/runs/<id>/` | the folder of every `orch run local --private`, and of every `orch run local` started from a local lead's session, `--private` or not (prompt, answer, log, tokens; an agent run's Claude Code folder while it runs): a private path for every other session, like the rest of `~/.lanewise/lead/` |
| `~/.lanewise/.local-loaded.json` | the LM Studio instances local runs and local leads' launches loaded, one entry per instance (backend, address, model, instance id, context; for a lead, the launcher's process id and start), each while its run or launcher holds it: the next local run unloads one a stop left loaded, never while a lead's launcher runs; each run and launch changes only its own entry, under the run lock |
| `~/.lanewise/agent-sdk/` | the Claude Agent SDK for `claude-sdk`: its virtual environment (`venv/`, made by `orch agent-sdk install`) and the Claude config folder of its runs (`config/`) |
| `<project>/.lanewise/runs/` | executor runs: prompt, role, project rules, response, log, tokens |
| `<project>/.lanewise/secrets.env` | API keys for this project only, the same format as `~/.lanewise/secrets.env`; read by `orch` working in the project; the DeepSeek and Claude executors are denied reading it |
| `<project>/.lanewise/handoffs/AG-…/` | manual tasks: meta, BODY.md, TASK.md, RESULT.md |
| `<project>/.lanewise/MANUAL.md` | the manual task board: pool, assigned, completed |
| `<project>/.lanewise/wt/<id>/` | the worktree of a manual task that changes files (inside the project folder, git-ignored) |
| `<project>.wt/<name>/` | worktrees for isolated tasks of automated executors (`orch worktree`, next to the repository) |
| `<project>/.agents/rules/lanewise-task.md` | the general Antigravity rule (always on, applies only to a named task); stays after a task closes |

`.lanewise/` and the Antigravity rule are added to `.git/info/exclude` automatically (nothing is added outside a git repository), and `.gitignore` is left alone. `orch footprint` lists everything outside Claude Code.

Before 0.36.0 both folders were named `.partitura` (`~/.partitura/` and `<project>/.partitura/`); before 0.35.0,
`.orchestra` (`~/.orchestra/` and `<project>/.orchestra/`). `orch` reads either where it is; `orch migrate` moves it
to the new name — it prints what would move and changes nothing until run with `--yes` (`orch migrate --all --home`
covers every known project and the personal folder). A place that has more than one of them is reported, never
merged.

## Alongside maestro-flow

You can install both: maestro commands also run inside Claude Code, and this skill will suggest the model and effort. In maestro's `cli-tools.json`, keep `agy` disabled (`"enabled": false`) for the same ToS reason. For Codex and DeepSeek, prefer `orch run …` over `maestro delegate`: only `orch` automatically catches limits and balance and isolates the executor.

## Testing

The self-test lives at the repository root (`tests/`), not in the installed plugin. From the root, `bash tests/run_tests.sh` runs regression checks against a temporary repository with fake `codex` and `claude`: limits, detection of exhausted quotas and balance, timeouts and process-tree termination, DeepSeek and Claude executor isolation (environment, permissions, role, CLAUDE.md), the DeepSeek lead (`orch launch`: endpoint, token, models, no Anthropic credentials, `--no-claude`), profiles (keys and accounts, project and directory bindings, `off`, models, effort, write ban, separate per-key balance blocks), project rules for each executor (CLAUDE.md with imports, AGENTS.md), the usage log (transcript parsing, Codex/DeepSeek tokens, SessionEnd snapshot), the manual task pool (offer → take → result, the Antigravity rule, the pool clock and its checks, one-at-a-time reclaims), the Claude budget mode (status line snapshot, surplus / tight projection, reserves, the recent pace of all sessions, active consumers and the shared surplus, profile thresholds), the ban on nested delegation, worktrees, reminders, hooks, guide and footprint. The tests run both in WSL/Linux and in Git Bash on Windows — run them in both.

The suite is a preamble (`tests/lib.sh`) and sections (`tests/sections/NN-<slug>.sh`). `bash tests/run_tests.sh
--list` names them, and `bash tests/run_tests.sh <section>` runs one alone, together with what it needs.

The suite aborts on setup failures and supports `ORCH_TEST_TIMING=1` for per-check timings. Regression checks
include real parallel offers, take/reclaim races and status-line updates; shared-state I/O failures and rollback;
launch profile precedence; every worker handoff guard; measurement freshness and weekly TIGHT without five-hour
numbers; hard manual capacity; existing wait results; inferred activity warnings; OAuth hygiene; and run outcomes.
Claude budget projections use independent window measurement times: five-hour samples older than 20 minutes
show their age and cannot enable SURPLUS, while weekly pressure can still raise TIGHT.
