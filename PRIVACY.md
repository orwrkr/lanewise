# Privacy policy

Lanewise is a Claude Code plugin that runs on your computer. Its author runs no service for it: there is no
account, no server, no telemetry and no analytics, and nothing about you or your work is sent to the author.

## What stays on your computer

- With Telegram on, the hooks read the launch command of the Claude Code process (`CLAUDE_PID`) to see whether it
  runs the Telegram channel, and nothing else of that process; it is neither stored nor sent.
- `~/.lanewise/`: your settings, executor profiles, API keys (`secrets.env`), spend limits, balances (the providers' figures and any you type in, such as a Claude plan's API credits as the Console shows them), the
  providers' model lists and the version each model family ran (`models.json`: profile labels, model names, the
  times of each read and the text of a failed one; no key), each
  session's answer to the limit-watch question (`watch.json`), the limit promotions you record with `orch promo`
  (`promotions.json`: factors, dates, your notes; no request is made for them), what the status shows
  (`status.json`: on or off per option), the runs in progress (`runs_live.json`:
  run ID, folder, provider, model, project, start and `--max-usd` cap, removed as each run ends), the usage log (which model did what, and how many
  tokens it spent), the daily totals: per day, project, provider, model and account the tokens and the estimated
  cost, with the subscription limit points used and each day's first and last account balance, kept for two months,
  and, when you turn the Telegram integration on, its per-project settings and the messages queued for it.
  `ORCH_USAGE_LOG=0` turns off both the usage log and the daily totals.
- `~/.lanewise/activity/`: each session's activity record, from which `orch activity` reports when it worked and
  when it waited: the time and kind of each hook event, the names and durations of tool calls, the running
  background tasks' descriptions (cut to 80 characters), the reasons the model notes and the operator's corrections
  of past spans (`orch activity fix`: the span, work or idle, and the words given with it). It holds no prompt, no
  command and no reply, and a session's record is removed 60 days after its last line. `ORCH_ACTIVITY=0` turns it
  off. For a session transcript of 1 MB or more, `~/.lanewise/activity/transcripts/` keeps what the report read from
  it, so the next report reads only what was added: the same kinds of events, the session's title and working folder,
  and where the reading stopped; no command either. It is removed 60 days after its last update.
  `~/.lanewise/activity/sleep.json` keeps the computer's sleep spans that `orch activity` read from the system log
  (Windows' System log, systemd's journal or macOS's power log): their start and end times, nothing else, for 60
  days. `ORCH_SLEEP=0` turns the reading off.
- `~/.lanewise/agent-sdk/`, once you install the Claude Agent SDK (`orch agent-sdk install`): its virtual
  environment and the Claude config folder of the `claude-sdk` executor's runs.
- `<project>/.lanewise/` in projects where you used the plugin: executor runs, task prompts and manual tasks, and
  the project's own API keys if you put them in its `secrets.env`.

Before 0.36.0 both folders were named `.partitura`; before 0.35.0, `.orchestra`. `orch` reads either where it is,
and `orch migrate` moves it to the new name.

`orch footprint` lists everything the plugin created. `bash uninstall.sh --purge` removes the plugin and
`~/.lanewise`; project folders are yours to delete.

## What leaves your computer, and to whom

- **Executors you choose.** When the orchestrator gives a task to Codex, DeepSeek or Claude, that executor sends the
  task, your project's rules (CLAUDE.md, AGENTS.md) and the files it reads to its own provider: OpenAI, DeepSeek or
  Anthropic. It uses your account or API key, under that provider's terms and privacy policy; the `claude-sdk`
  executor sends to Anthropic through the Claude Agent SDK, on its profile's API key (a plan's API credits). Images
  the worker opens are sent like any file it reads, and a worker granted `--allow WebSearch` sends its search
  queries to the provider's server-side search (DeepSeek's). Claude subagents run inside your Claude Code session, like any subagent.
- **Requests of the plugin's own, each turned off by its own switch.** `orch` reads your DeepSeek account balance
  from DeepSeek (`GET https://api.deepseek.com/user/balance`), with your DeepSeek key; `ORCH_BALANCE=off` turns it off.
  It reads the list of DeepSeek's models (`GET https://api.deepseek.com/models`), with the DeepSeek key a run would use
  and only while runs go to DeepSeek (with another `ORCH_DEEPSEEK_BASE_URL` it reads none unless
  `ORCH_DEEPSEEK_MODELS_URL` names an https address), to run the newest DeepSeek Pro; and for the same purpose it runs
  `codex debug models` in the environment a run of the profile gets, which answers from Codex's own catalog cache and
  refreshes it from OpenAI with your Codex login when that is a few minutes old. Each is read at most once a day, an
  hour after a failed read, and when you ask for it (`orch registry models --refresh`); none for a profile that is off
  or when the profiles cannot be read. Only model names come back, kept in `~/.lanewise/models.json`;
  `ORCH_MODEL_LISTS=off` turns both off.
  In the same environment it runs `codex app-server` to ask Codex for the limits of your ChatGPT subscription
  (`account/rateLimits/read`), which Codex fetches from OpenAI with your login; no model runs, and nothing about a
  project is sent. That happens when the last known figure is over 20 minutes old, at most once in 20 minutes, at a
  session's start, on a prompt and after a tool call during work, on `orch status`, and when you run `orch quota refresh`
  or `orch quota wait codex` (which asks at intervals while it waits); on its own not for an
  account whose Codex has never been used; never for a profile that is off, bills to a key or has a `--codex-profile`,
  or in a private session. The figures stay
  in `~/.lanewise/codex_usage.json`; `ORCH_CODEX_LIMITS=off` turns it off.
  It also sends messages to Telegram (`POST https://api.telegram.org/bot<token>/<method>`), **only when you have
  turned the Telegram integration on** for a project with `orch telegram setup` — **it is off by default**. What is
  sent, to the chat you configured, is a digest of each turn, "the session waits for you" notices (a question
  dialog, a permission prompt, an idle session), a message when the hooks detect a change, a pinned status message
  kept up to date, and the test or status messages you ask for (`orch telegram test`, `orch telegram send`). Every
  message carries the project label; secrets are masked before sending (the values in `~/.lanewise/secrets.env` and
  the project's own, bot tokens and `sk-…`-style keys); the bot token itself stays in the channel plugin's folder or
  in a `secrets.env`, and the plugin never prints or stores it. `ORCH_TELEGRAM=off` turns every send and every queue
  off. **Telegram's chats with bots are not end-to-end encrypted**: Telegram, and anyone who holds the bot's token
  or can open the chat, can read what is sent.
- **An install you start.** `orch agent-sdk install` has pip (or uv) download the `claude-agent-sdk` package and its
  dependencies from the Python Package Index (pypi.org); like any download, it tells pypi.org your IP address and the
  versions it asks for. It runs only when you type it.
- **Manual agents** (Antigravity and similar) receive nothing from the plugin. It writes task files into your
  project, and you hand them over yourself.

## Local models

`orch run local` and `orch local scan` talk to Ollama or LM Studio on your computer, through loopback addresses only
(`127.0.0.1`, `::1`, `localhost`), and the plugin sends those runs to no one else. A run may start the server
(`ollama serve` with cloud models turned off, `lms server start`) and stops what it started.

- **What reaches your session.** The prompt, the file names and the label of a run are written by the session, so its
  model provider has them. Without `--private` the answer is printed into the session too, and so reaches that
  provider. With `--private` the session gets only the outcome, the STATUS word, token counts and the path of
  `output.md`; the answer stays in the run's folder, and is in no usage log, status, digest or Telegram message. That
  folder is kept in `~/.lanewise/lead/runs/`, not in the project, and is a private path for Claude Code sessions that
  load this plugin's hooks (the local lead's folder, below).
- **Agent runs** (`--mode write`, or analysis without `--input`) run the `claude` CLI on your machine with its API
  address set to the local server, so the prompt, the project rules, the files the model reads and its answer go to
  that server and nowhere else. No Anthropic account, key or setting of yours is passed to it, Claude Code's telemetry,
  error reports, update checks and other background requests are switched off, web tools are not given, and
  `HTTP_PROXY`/`HTTPS_PROXY` point to a closed port (`http://127.0.0.1:9`) with loopback excepted. This is not a
  sandbox: a command you `--allow` that opens its own connection can still send data. An organization's managed Claude
  Code settings outrank the run's own: before an agent run the plugin reads them on this machine (the managed settings
  files, and on Windows the policy registry values, on macOS the managed preferences), and if one could send requests
  elsewhere (`env`, credential or header helpers, hooks, login or provider keys, MCP servers, permissions that add to
  the run's own) or cannot be read, a `--private` run does not start and any other run gets a warning. With
  `--private`, tool arguments, file contents, the answer, Claude Code's config and its temporary files are kept in the
  run's folder (the last two removed after it, unless the run was killed or, on Windows, stopped), out of the session's
  log. A file the model wrote is in your folder, like any other edit.
- **A local lead** (`orch launch local`) is a whole interactive Claude Code session on the local server, set up as a
  `--private` agent run (the same managed settings check, environment, switches and dead proxy), so what you type, the
  project rules and the files the session reads go to that server and nowhere else. It has its own Claude Code folder
  (`~/.lanewise/lead/local-<platform>/`, holding its conversations and its temporary files), loads this plugin but none
  of your other plugins, settings, hooks or MCP servers (your project's deny rules are carried over, its hooks do not
  run; a launch is refused while that folder holds plugins, user agents, skills or commands, or settings that would let
  the model act unasked), has no web tools,
  and gets no variable whose name is in `secrets.env` or a profile's `key`, or that has a KEY, TOKEN, SECRET, SECRETS,
  PASS, PWD, PAT, AUTH or CREDENTIALS part or APIKEY, PASSWORD, PASSWD or PASSPHRASE anywhere in it, or holds a URL with
  a user name or a password, nor `SSH_AUTH_SOCK` or the OpenTelemetry headers (`OTEL_EXPORTER_OTLP_.*HEADERS`); its
  settings file sets the endpoint, the models, the switches and the proxies again above any user settings, allows no
  other model, and denies a Read of any `secrets.env`; its settings and the project rules are kept in
  `~/.lanewise/lead/launch/`, never in the shared temporary folder; and the plugin sends nothing to Telegram and asks
  no provider for a balance from it. Inside it, `orch run` starts no executor but the local one, every local run gets the checks of a
  `--private` one, and `orch handoff` hands out no task. These refusals guard against the model's own routing, not against a command you approve: the
  session is marked private by its environment, which a command can change (`env -u …`), and the deny rules on such
  commands in its settings file are a second layer, not a wall. The same limits apply as above: it is not a sandbox, so
  a command you allow can still open its own connection, and Claude Code features that need Anthropic's servers do not
  work there. The plugin's checks of this were made with stand-ins for Claude Code and the servers; `orch guide local`
  (A local lead) lists what to verify on your own machine.
- **The local lead's conversations are plain files** in `~/.lanewise/lead/` (transcripts, prompt history, file
  history), and so are the folders of every `orch run local` started from such a session, with or without
  `--private`, and of every `--private` run of any session (`~/.lanewise/lead/runs/`: prompt, answer, log). Every
  other Claude Code session that loads this plugin's hooks treats that folder as a
  private path (its tools are denied it, as for `orch private add`; a reading tool that reaches it through a link or
  alias of it made outside the guard is not caught). Codex, manual agents, Claude Code without the plugin and other programs of your account
  read it freely. Delete a conversation with its files under `~/.lanewise/lead/local-<platform>/projects/`, or all of
  them with the folder `~/.lanewise/lead/`.
- **Outside that folder a private session leaves numbers only**: its usage snapshot in `usage.jsonl` keeps tokens,
  models and times with `private session` for its title and its subagents' tasks; its activity file keeps times and
  classes, no description, command words, note or error; the usage log names its runs' task `private session`, also
  when a run was killed with its `orch`; and `orch activity` keeps no reading state of its transcripts (nor of any
  transcript read from inside it) in `~/.lanewise/activity/transcripts/`.
- **What the servers do themselves** is theirs, under their own terms, and the plugin does not control it:
  - Ollama checks for updates, and serves cloud models through the same local address. The plugin refuses a cloud
    model, and a server it starts has `OLLAMA_NO_CLOUD=1`. For a server you run yourself, set it there.
  - LM Studio checks for updates, and **LM Link** can serve a request to `localhost` on another device of yours. A
    private run goes on only when `lms link status` clearly says it is off; `lms link disable` turns it off.
  - Turn update checks off in each program's settings where it offers that, or block it at your firewall.
  - A server that was already running keeps whatever logs you set it to keep.

## Private paths

`orch private add` lists files that must not reach Claude or a cloud executor, in `~/.lanewise/private_paths.json` (only
directories and globs, never content), and Lanewise enforces it on your machine:

- **Enforced.** A hook denies Claude and its subagents `Read`, `Edit`, `Write`, `MultiEdit`, `NotebookEdit`,
  `NotebookRead` and `LSP` of a private path and `Grep` over one, naming the rule and never the content. `orch run`
  refuses to start Codex, DeepSeek, `claude` or `claude-sdk`, and `orch handoff` refuses to hand a manual agent a task,
  in a project that holds private paths (the whole of it, its git top level); `orch run` also refuses a prompt that names one, and
  leaves a private `@import` of the project's instructions out of what it hands a cloud executor. `orch run local
  --private` is the one way to process them, with a model on this machine (named with `--input`, or read by an
  agent run, which is always treated as `--private` there). An unreadable list denies instead of allowing.
- **The shell guard is not a wall.** Bash, PowerShell and Monitor commands are checked as text. That keeps the
  ordinary commands of an agent that means no harm away from private files: a word that names one is denied, and so
  is a folder that holds one when it is given to any program not known to be harmless. It does not stop a command
  built to get around it: code handed to an interpreter, a script file, a name that is encoded or computed (a
  variable, a file of names), an alias. Only something outside Lanewise does: a separate operating-system account or
  a sandbox for the agent, or keeping the file where that account cannot read it. A program with no folder among its
  words (`npm test`, `make`, `git commit`) is not judged and reads what it likes in the folder it runs in; so does a
  tool that works on a project when a folder is named to it (a linter, a builder, a package manager: `eslint .`). Also not
  seen: `git diff` or `git log -p` of a tracked private file, a bare name for a file that does not exist yet, a file
  that becomes private between the check and the read. Tools of other MCP servers are not checked. The answer of a private run (`output.md`)
  is in its run folder in `~/.lanewise/lead/runs/`, which the guard denies like a listed path, with the same limits.
  A private file that git ignores does not count for a search that
  skips ignored files (`Grep`, `rg`), where it is certain that it does. A search
  for a rule that starts with `**` does not walk dependency and build folders (`node_modules`, `.venv`, `build`, …)
  unless the rule names them. The list, its folder and
  the hook's interpreter and code caches are guarded against edits from a shell, and `orch private remove` is denied
  there, but this is a guard against accidents, not a sandbox against an agent that sets out to get around it. The
  hook does not reach into the headless Claude Code of the `claude`, `claude-sdk` and `deepseek` executors; the refusal
  to start them in a folder with private paths is what protects them. That refusal is not a sandbox either: Codex's
  sandbox limits writes, not reads, so it can read files outside its working folder if it goes looking.
- **Not checked by any hook:** an `@import` in `CLAUDE.md` or `AGENTS.md`, which Claude Code loads itself for the session
  and for the `claude` executor. Do not import a private file; `orch private add` and `orch status` warn when one is.
- **No network.** The guard never connects anywhere: a URL or `user@host:path` in a command is not read as a path, and a
  path on another machine (`\\server\share\…`) is judged by its text alone.
- **Not protected.** **The names** of private files and folders: `Glob` and `LS`, `ls`, `dir`, `stat`, `find` without
  `-exec` and the like are allowed, and the rules and a count of matching files are shown in the session
  (`orch status`, `orch private list`), so your model provider sees them. A file you already showed the session earlier
  is not recalled.

What those providers do with the data is governed by their own privacy policies:

- Anthropic (Claude, and Claude Code itself): [anthropic.com/legal/privacy](https://www.anthropic.com/legal/privacy)
- OpenAI (Codex): [openai.com/policies](https://openai.com/policies/), which lists the privacy policy for your region
- DeepSeek: [DeepSeek Privacy Policy](https://cdn.deepseek.com/policies/en-US/deepseek-privacy-policy.html)
- Telegram (when you turn its integration on): [telegram.org/privacy](https://telegram.org/privacy)
- Google (Antigravity, when you use it for a manual task): [policies.google.com/privacy](https://policies.google.com/privacy)

The plugin README lists every case, with what triggers it:
[What it runs, sends and fetches](plugins/lanewise/README.md#what-it-runs-sends-and-fetches).

## The website

[orwrkr.github.io/lanewise](https://orwrkr.github.io/lanewise/) is a static page. It loads nothing from other
sites, sets no cookies and runs no analytics. GitHub hosts it and the repository, and GitHub's own privacy statement
covers what GitHub itself records.

## Questions and changes

Ask through [GitHub issues](https://github.com/orwrkr/lanewise/issues). Report security problems privately, as
[SECURITY.md](SECURITY.md) describes. Changes to this policy are in this file's git history.
