# Changelog

## 0.65.0

- **The pinned Telegram status stays fresh during a long turn.** It was refreshed only at the end of a turn and with a
  change, so for an hour of work it showed what was known when the prompt was sent. A tool call now queues it too once
  the pinned message is `pinned_min` minutes old, at most once in that time. It only edits the pinned message, and the
  end of the turn does not wait for the interval after such a refresh.
- **A pinned status is no longer lost or stuck.** A turn that ended while the status was being sent got no update of its
  own; one queued by a sender that was then killed waited for the next message; and after the computer's clock was set
  back, the updates stopped until it caught up.
- **Work and idle time of the day in the status.** `orch status set yesterday=on today=on` adds a block `Activity (this
  project)` to `orch status` and the pinned Telegram status: `Today  work 1h 53m · idle 20h 15m`, the figures of `orch
  activity --totals`. `overlap=off` counts the time when several sessions run at once only once.
- **Options for what the status shows.** `orch status set FIELD=on|off …` and `orch status settings [--json]`, kept per
  machine in `~/.lanewise/status.json`: `yesterday`, `today`, `overlap`, `outside_orch`. By default the status shows what
  it did before.
- **What was spent on a key outside `orch`** (`outside_orch=on`): `≈$4.34 spent outside orch` after the account's balance,
  when a prepaid key's account holds less than `orch`'s own count leaves of the limit set for the key, by at least $0.10
  and 5% of what `orch` spent.
- **A Codex 5-hour window nobody has begun no longer shows a reset time.** Codex reports it as 0% with a reset "5 hours
  from now", which moves with every question. The row now reads `0% used, not started: 5 hours from the first request`,
  the status line `5h 0% not started`.
- **Waiting for a Codex reset counts as waiting.** A background `orch quota wait …` was taken for work in `orch activity`
  when its description named Codex; its command decides now. A command that does more than wait still goes by its words.
- For contributors: the check for private names no longer takes a folder that only holds the projects (`Projects`,
  `repos`, `src`) for the name of one, when project rules are kept on it.

## 0.64.0

- **An early reset of the Codex limits now reaches every session while it works.** OpenAI sometimes resets the Codex
  week before its reset time (in the holidays perhaps every day), so the week can fall from 45% to 0% and its reset
  time jump to seven days ahead while a session is busy. `orch` asks Codex for the figures after a tool call too (at
  most once in 20 minutes, as before), notices the fall when the stored week had not yet reached its own reset time
  and its share dropped by 5 points or more, and keeps that reset for 24 hours: the Codex block adds a `reset` row
  and a phone line, and a `💡` event tells each session once, also when the mode did not change (mode and reset
  together make one event). Sessions of different accounts are not told of each other's reset.
- **The blocks a reset ended lift by themselves.** When such a reset is seen and both windows of the new reading
  stand below 90%, the automatic `exhausted` entries of that Codex account in `availability.json` that were set
  before the reading are removed; blocks set by the operator, `busy`, `disabled`, `low` and
  another account's entries stay. The `lifted` row of the reset event names the keys removed.
- **A background task can wait for the reset.** `orch quota wait codex [--every MIN] [--timeout TIME]` remembers the
  week's share at the start and prints one line and exits 0 when it falls 5 points or more; at the timeout (default
  `+24h`) it exits 124, and after 6 failed readings 1. It asks Codex at the interval (20 minutes by default) and
  refuses at once where `orch quota refresh` does.
- **Daily Codex resets can be recorded.** `orch promo daily codex --at HH:MM --until WHEN [--note TEXT]` (and
  `--remove`) stores that Codex resets every day for a while (`claude` is refused for now); `orch promo list` shows
  `codex  daily about 02:00 until …`. The Codex week then ends at the next expected daily moment (local wall clock,
  right across a clock change) when it comes first and lies before `until`: the week's projection, its shrinking
  reserve and TIGHT use that end, and the week row notes `a reset is expected daily about 02:00, until Jan 4`.
  Around the last expected moment a reset seen in `week_history` (or the week already under 5%) gives the next daily
  moment, one less than 3 hours ago is still awaited at P + 3 h, a measurement 3 hours or more after P without a fall
  marks it missed (`reset  expected daily about 02:00, not seen this time`) and the natural reset ends the week again
  until a reset is seen, and with no measurement since P the next daily moment stands. Without a record and with the
  week more than 24 hours away nothing changes.
- **Codex can be `SURPLUS`.** When the block is not TIGHT, the week's end (natural or daily) is at most 24 hours away,
  the weekly measurement is fresh, there is a pace, and at least `week_surplus` % of the week (a `codex` profile
  field, default 20, `off` disables it, accepted by `orch profile set codex … --opt`) would be left beyond the week
  reserve at that end, the verdict is `🔵 Codex subscription — SURPLUS` with the advice `until 02:00 give Codex the
  work that waits for it, reviews first: ≈61% of the week would expire`; the status line says `surplus: Codex first`
  (`surplus` where a key profile's `prefer for` holds) and a `💡` event marks a change to and from it.

## 0.63.1

- **The private-path guard no longer takes a search pattern or a `sed` script for a folder.** `sed 's/name:/title:/' x.md`
  or `grep 'name:/' x.md` was read as naming the root of the drive, `grep '/usr' x.md` as naming that folder; once
  something private lay below it, the command was denied. The pattern of a search, the script of `sed` and `awk` and a
  separator (`cut -d /`) are text now; the folders next to them are judged as before, and a word that names a private
  path itself is still denied.
- **Nor does it take a command quoted in a text for one that runs.** In a here-document whose end word is quoted
  (`<<'EOF'`) a `$(…)` or a command in backticks is plain text, and is judged as text; when a shell reads the
  here-document (`bash <<'EOF'`, `… | bash`), it is judged as a command, as before.

## 0.63.0

- **A Codex limit that was reset early shows without a Codex run.** `orch` knew the limits only from Codex's own
  session logs, so while Codex rested the status kept a spent week, and with it the advice to avoid Codex. A figure
  over 20 minutes old is now asked of Codex itself (`codex app-server`, which runs no model): in the background at a
  session's start and on a prompt, and by `orch status`. `orch quota refresh` asks at once; `ORCH_CODEX_LIMITS=off`
  turns it off.

## 0.62.4

- **The Codex status names the model that is running.** Codex writes the model once per turn, and a long turn pushed it
  out of the part of the session log `orch` reads; the status then kept the model of an earlier session (Sol, while
  Astra was at work). The log is now read further back when its end names no model.

## 0.62.3

- **The private-path guard no longer refuses everyday commands for their own backslash on Windows.** It took the
  backslash of a continued line, of `find … \;` and `\( … \)`, or of a jq template (`"\(.name) \(.status)"`) for the
  root of the drive. That holds the private sessions' folder once a local lead or a private run has been used, so such
  a command was denied for every program the guard does not know.

## 0.62.2

The first live checks of `orch launch local` (LM Studio on Windows), and what they found:

- **A local lead answers on models whose chat template takes a system message only at the start** (Qwen, for one).
  Claude Code puts system messages inside the conversation for a model id it does not know, and the server answered
  every request with a 500. The session now sends its requests in the form of an older Claude model.
- **Auto mode is off in a private session.** Claude Code now starts sessions in it, and its classifier would have been
  the local model, approving its own commands. You are asked instead.
- **The conversation is compacted where the real context calls for it.** LM Studio counts cached tokens twice, so Claude
  Code took the conversation for double its size and compacted it before nearly every request. A launch now finds out
  how the server counts (a short fixed prompt, sent twice to the loaded model) and sets the point accordingly.
- **No settings question at every start**: a key Claude Code reads only from managed settings is gone from the file.
- **No question before reading a project file on Windows.** `orch` told the session the project's path in lower case;
  a model copied it into its tool calls, and Claude Code took the file for one outside the project. Messages now name
  paths in their own case, in every session.
- The status line of a private session names the launched model, whatever Claude Code calls it.

## 0.62.1

- **Plan credits the operator disabled are no longer reported as blocked by the provider.** `orch quota set
  claude-sdk@<profile> disabled --until …` showed `none: blocked until <the period's end>`, `blocked by the provider`.
  The block now reads `TIGHT (disabled)`, keeps showing what is left and names the day the operator chose, as do the
  status line and Telegram. A block that ends before the period does (a rate limit) shows its own end too, and one
  reported by hand says so.

## 0.62.0

- **Old week readings after a limit reset no longer count.** An idle session kept sending the week from before a limit
  reset, without a 5-hour window once its own had passed. That was saved over the true figure, so the status jumped
  between 3% and 56%, read `TIGHT`, and projected several times the real pace. One rule now says which of two readings
  is newer: the 5-hour window first, then the week, then the shares. A response to an account with 5-hour windows always
  brings a current one, so a reading without it is old, however long the session was idle; only a later week is taken
  from it. An account that never shows a 5-hour window is read as before, also after `orch budget set`.
- **The stored history heals by itself.** The first reading with a current 5-hour window after the upgrade takes out of
  the weekly history what old readings left there: a jump of 10 points or more after a reset that a later reading takes
  back. The daily limit totals are folded again once after that. What is saved since is never judged so. Codex is
  unchanged: its readings carry the time they were measured.
- **After a limit reset the pace starts anew.** Once 24 hours have passed since a reset inside the week, the weekly
  pace and the week's average count from the reset. Until then the pace of the last 7 days still counts, without an
  average. The Claude block's `week pace` row says which. A promotion's usage factor applies as before.

## 0.61.0

- **A graceful stop on Windows.** When `orch run` stops an executor (time limit, spend limit, Ctrl+C), its adapter now
  gets a signal and time to clean up on Windows too, as on Linux and macOS: a console break (CTRL_BREAK, `SIGBREAK` in
  Python) to the adapter's process group, then up to 5 seconds, or what the adapter's `# orch-stop-grace:` asks for (at
  most 120). Then the job object ends the whole tree as before, whatever the adapter did. Until now the job was ended
  at once, so the local lane left its model loaded, and an adapter of yours could not save its usage.
- No signal is sent, and nothing is waited for, when the adapter has already ended, when `orch` and the adapter share no
  console (`orch` started detached), or when no job object could be made. The break is sent only to an adapter that is
  on `orch`'s own console: Windows would deliver one for any other process to everything on that console.
- The built-in `codex`, `claude`, `claude-sdk` and `deepseek` adapters end at the signal at once, as they do at SIGTERM.
  So does an adapter written in bash: Git Bash ends at a break without running its traps.
- **The local lane stops while the model works.** On Windows a signal does not interrupt a program that waits for a
  server's answer, so the `local` adapter now closes the request itself, then unloads the model and stops the server it
  started.
- **Ctrl+C on Windows is noticed at once.** `orch run` used to see it only when its 15-second wait ended, and two
  within one wait counted as one.
- **A second Ctrl+C ends the grace** on every system: the tree is killed at once and the run is still recorded. On Linux
  and macOS it used to skip that kill, start a second grace and end `orch` without a record of the run.
- **One stop is one signal and one grace.** SIGTERM or SIGHUP during a stop no longer signals the adapter again or starts
  the grace anew, and a run ended by its time or spend limit keeps that status and exit code.

## 0.60.0

- **The newest models by default.** A registry slot or `orch run --model` may name a family instead of a version:
  Codex `luna`, `terra`, `sol`, `astra` and DeepSeek `deepseek-pro`. `orch` runs the newest version the provider lists:
  the highest version number among the listed, non-hidden ids of the family, compared as numbers (`gpt-6.10-sol` is
  newer than `gpt-6.9-sol`). When the provider lists the family's name itself, that name is passed as is. A full id
  (`gpt-6.2-sol`) is a pin and passes unchanged; a dated id (`deepseek-v4.1-pro-1214`) is no member of the family.
  Claude's aliases and `deepseek-flash` already follow the newest model. Only the ids Codex lists for its picker count
  (`visibility` absent or `list`). A run whose effort the newest version does not support (Codex lists each version's
  efforts) runs the newest that supports it, and a profile whose `models` name versions runs the newest of those it
  allows; the run says why it is not the newest. A list that has no model of a family is "not listed", with a warning.
- **The built-in registry names the families**: the Codex slots `luna`, `terra`, `sol`, `astra`, DeepSeek Pro
  `deepseek-pro`; its header gives the rule. `orch registry update` brings them to a personal copy that still holds
  the old built-in versions, and keeps a version you set where the built-in now names the family (it says which), when
  that `model:` line is the hunk's only change; any other change in the hunk stays a conflict.
- **Where the versions come from**: `codex debug models`, in the environment a run of the profile gets (its
  `CODEX_HOME` and key; no lead's, operator's or other profile's key; the command takes no `--profile`, so a profile's
  config layer does not apply to the list), its whole process tree stopped on the 20-second timeout; Codex answers from
  its catalog cache and refreshes it from OpenAI with your login when that is a few minutes old. And DeepSeek's
  `GET https://api.deepseek.com/models` with the key a run uses, only while runs go to DeepSeek: with another
  `ORCH_DEEPSEEK_BASE_URL` no list is read unless `ORCH_DEEPSEEK_MODELS_URL` names one (https; http only on loopback).
  They are read at most once a day (an hour after a failed read, which keeps the stored list) by
  `orch run codex|deepseek` with a family, `orch registry show` and the new `orch registry models [--refresh]`, never by
  a hook or the status line, never for a profile that is off or while the profiles cannot be read (both commands show
  the profile error), and kept in `~/.lanewise/models.json`. Without a list a family runs the newest version this
  release knows, and the output says it is unchecked. `ORCH_MODEL_LISTS=off` reads no list and uses none stored, nor
  does a private session (`orch launch local`, which says so); a list withheld from a profile (another endpoint) is
  not used from storage either, also by `orch launch` and `orch quota check`. A run that does not start, or runs
  without a list in use, records no version, so a notice already shown does not come again when lists are back.
- **Visible, not silent**: `orch registry show` gives a family slot as `sol→gpt-6.2-sol` (at the slot's effort,
  lowered to the profile's `max_effort` as a run's); `orch registry models` shows every family's version now, the
  version it replaced and when the list was read. When a family moves to a newer version and a run takes it,
  `orch run` says so in one line and `orch status` shows it once; a run held to an older version (profile `models`,
  effort) says which is the newest and why it did not run, and leaves the notice to the first run that takes it. The run
  records it once it has ended, so the query commands take nothing of that notice. The usage log records the version
  that ran.
- **Quota keys**: a block on a version (`codex/gpt-6.2-sol`) stops a family run that resolves to it, and one on the
  family (`codex/sol`) stops every version of it, each also for its `[1m]` variant; `orch quota check codex/sol` also
  sees the block on the version it resolves to under the project's bound profile (or the one named,
  `codex@work/sol`), at the newest version its `models` allow (the check names no effort), and the version this plugin
  knows when that profile is off, unreadable or missing (no stored list). A check takes the worst restriction
  along the key chain (a `low` on `codex/sol` no longer hides `codex` exhausted). A profile's `--models sol` allows
  every Sol version; `--models gpt-6.2-sol` makes a `sol` slot run gpt-6.2-sol, and one that allows no Sol refuses it.
  A version the profile names with a variant (`deepseek-v4-pro[1m]`) runs with it once, also under a plain slot.
- **Prices**: estimates use the version that ran. One that `prices.json` does not price yet is priced like the newest
  version of its family with a price in force, of the same major version; a newer major version at the higher of that
  and the default rate, rate by rate, and then without the family's off-peak discount; a family's own name (`terra`)
  as its newest version known here; never $0, so spend limits hold. The order is the exact id, the family, the
  existing prefix rule (now only at a boundary: `gpt-6.1` prices `gpt-6.1-sol`, not `gpt-6.10-sol`), the default. The
  run says `price assumed from <id>` and the usage log keeps it as `price_from`. The DeepSeek executor treats every
  DeepSeek Pro version, dated and preview ids included, as unable to see images, as V4 Pro is. DeepSeek's prices are
  unchanged (checked 2026-12-23).
- `orch launch deepseek --model deepseek-pro` starts the lead on the version stored for the family.
- The `registry-brief` size budget is raised from 1950 to 2300 tokens (measured 1956): the family slots show the
  version they run.

## 0.59.0

- **A local lead: `orch launch local`.** An interactive Claude Code session whose every model (the main thread,
  background calls, subagents) is a model on this machine, in Ollama or LM Studio, so that what you say and what the
  session reads stay here. The model is chosen as the local lane chooses: `--model`, else the profile's `medium`, else
  its `small`; `--window` and `--dry-run` work as for `orch launch deepseek`, run every check that needs no load, and
  load, unload and write nothing (on Ollama the context a running server gives a request shows only in a load, which
  the launch itself checks).
- **Isolated as a private agent run is**, with the same code: the managed settings check that refuses a private run,
  cloud models refused, LM Link clearly off on the server `lms` manages, the memory check, the scrubbed environment
  (none of your `ANTHROPIC_*`/`CLAUDE_*` variables), Claude Code's background traffic off, the dead proxy for all but
  loopback, `--strict-mcp-config` and `--setting-sources user` (so the project's hooks do not run). Also: its own config
  folder `~/.lanewise/lead/local-<platform>/`, its temporary files in `tmp/` there (no login, plugin or setting of
  yours; a launch is refused while its own user settings hold what the managed settings check refuses (one judge for
  both: its keys, a permission mode other than `default`, `plan` or `dontAsk`, more folders), `availableModels`,
  plugins or marketplaces, or an allow
  rule of a whole tool or MCP server (a file tool's rule for a filesystem or drive root, `Edit(//c/**)`,
  `Edit(C:/**)`, `Edit(~/**)`, counts as one; a specific allow rule stays, where managed settings may hold none), or
  while the folder holds user agents, skills, commands (anything in
  `agents/`, `skills/`, `commands/` but empty folders: a file, a link, a junction) or installed plugins; the launch
  empties its own temporary folder and removes everything else in `tmp/` but the folders of launchers that still run),
  the plugin loaded with `--plugin-dir`, and a settings file and the project rules (`CLAUDE.md`, `AGENTS.md`) in
  `~/.lanewise/lead/launch/<project>/<hash>/` (one folder per content: launches on other models never rewrite each
  other's; a launch removes the project's other folders in which nothing was written for 30 days), out of the project
  and of the shared temporary folder. A launch checks first and writes last, in one step: `orch` hands the adapter the
  project rules as text, so a dry run, the check before a window and a refused launch leave no file at all (the
  writing step begins with the one thing in it that can refuse, the session's temporary folder); and
  nothing is removed through a link (a link or junction in the place of a folder is removed itself). The
  settings deny
  `WebFetch`, `WebSearch`, the `orch-*` subagents by their scoped and bare names (they would run on the local model
  anyway), the commands that start another lane, a manual task or another lead (`orch run claude|claude-sdk|codex
  |deepseek`, `orch handoff new|offer|take`, `orch launch deepseek`, `codex`, `claude`), in Bash and PowerShell, by
  prefix and with
  options before the provider (`orch run * claude *`); `Edit` in `~/.lanewise/lead/` (an `Edit` rule covers every tool
  that writes a file; a `Write` rule matches nothing); `Read` of any `secrets.env` (`//**/secrets.env`, and the
  personal folder's and the project's by their paths) and a command that names one; and every deny rule of the
  project's own, a `/path` one kept and made absolute at the project's root, by the path given and the real one. They
  pin the
  endpoint, the token's placeholder, every model, the traffic switches, the proxies and the private marks in their
  `env`, above any user settings, and allow no model but the launched one (`availableModels`, matched exactly); the
  status line is
  orch's. No variable named in `secrets.env` or a profile, or that has a KEY, TOKEN, SECRET, SECRETS, PASS, PWD, PAT,
  AUTH or CREDENTIALS part or APIKEY, PASSWORD, PASSWD or PASSPHRASE anywhere in it, or holds a URL with a user name or
  a password, nor `SSH_AUTH_SOCK` or the OpenTelemetry headers (`OTEL_EXPORTER_OTLP_.*HEADERS`); and
  `ORCH_TELEGRAM=off`, `ORCH_BALANCE=off`. A launch on Ollama warns when Ollama lists cloud models: Claude Code also
  allows a model id that extends the allowed one (`<id>-cloud`).
- **A model that cannot lead is refused up front** (exit 75): the lead's prompt (Claude Code's full prompt and tools,
  the plugin's skill and lists, the project rules) plus an answer and room to work must fit the new profile field
  `lead_ctx` (default 65536) and the model's maximum; the refusal gives the figures and the setting to change. The
  context is then made sure of as for an agent run; a model that does not report tool use is named in a warning.
- The server must already run (a lead's server is not started for it). The launch loads the model with `lead_ctx`
  unless an instance with enough context is there, and unloads what it loaded when the session ends, or when it cannot
  start, if it is still as the launch left it, also when the launcher gets SIGHUP (its terminal closed) or SIGTERM on
  POSIX, once the session has ended (SIGTERM ends it; after SIGHUP it gets 10 s to end by its own hangup first). While
  the session runs, the LM Studio instance's entry names its launcher, so no local run unloads it, and a local run
  after a killed launcher does.
  `~/.lanewise/.local-loaded.json` now holds one entry per instance: a local run beside a
  lead's session notes, sweeps and forgets only its own, and the release removes only the lead's (a note of the old
  format is read as one entry). Two leads on one model share its instance, and the first one's end unloads
  it: `orch guide local` says what to do.
- **One rule for what a process loads**, for a single request, an agent run and a lead: only what it loaded itself is
  unloaded, by that process when it is done, else by the next local run, and only if it is still as it was left; the
  load, the unload and every change of the notes happen under the run lock. So a lead's release is an unload like a
  run's: beside another local run in progress, or on a busy server, it unloads nothing and says so (exit 75). The LM
  Studio instance is then unloaded by the next local run after the launcher has ended (in a window that stays open
  after a failed session: once it is closed), the Ollama model by Ollama's own idle time. A launch, like every local
  run, first releases what earlier runs left loaded, since that memory is what its own check counts: a launch that is
  then refused has done that; a dry run and the check before a window do not. A limit: the holder of a lead's
  instance is its launcher, not the session, so a launcher killed alone, or a session that outlives the 10 s a
  signalled launcher gives it, has its model unloaded under it (`orch guide local`).
- **A private run's folder is guarded like the lead's.** Every `--private` run, asked for or forced by a private
  path, keeps its run folder (prompt, answer, log) in `~/.lanewise/lead/runs/<id>/`, wherever it is started, and
  `orch` says so. The folder is under the built-in rule below, so the guard denies the session that started the run
  a read of `output.md`, and a cloud executor a prompt, an input or a working folder that holds it; 0.55.0 left that
  open (the session was only told not to read it). The run's title in the usage log is `--task`, else `private run`,
  never the prompt's first line (a run that became private by its prompt kept that line). What it costs: once such a
  folder exists, every guarded session has that one rule, list or not (the hook launcher's quick exit for the
  reading tools, below), and a cloud executor is refused a working folder that holds `~/.lanewise`.
- **Inside the session** `orch run` refuses every lane but `local`, and `orch handoff new|offer|take` and `orch launch`
  of another provider refuse too (exit 75, `PRIVATE_LEAD`); every `orch run local` there gets all the checks of a
  `--private` run, with or without `--private`. These refusals keep the model's own routing on this machine; the
  session is marked by its environment, which a command the operator approves can change. `orch status`, the session
  start and the status line say `… — private`; the status and the hooks leave out the Claude, Codex and API-key blocks
  and events, Telegram sends nothing, and the session's tokens count as local, at $0, by a mark in its own counter file,
  so that folding other sessions' counters from inside it keeps their providers.
- **Its conversations are private elsewhere**: every other guarded session treats `~/.lanewise/lead/` as a private
  path, with or without a private path list, by its real path too (a link or junction), and so do `orch run` and the
  manual lane (the working folder, a prompt, `--prompt-file`, `--input`, an `@import` of the project's instructions)
  and `orch private check`. The hook launcher reads the
  call of a reading tool (`Read`, `NotebookRead`, `LSP`) itself and lets one whose input says neither `lead` nor
  `/proc/` pass with no Python, so other sessions pay little for it; such a call can reach the folder only through a
  link or alias of it made outside the guard. Every other tool goes to Python unread. This holds in Claude Code
  sessions that load this plugin; Codex, manual agents and other programs read the folder freely.
- Agent runs (0.56.0), from its cross-check: an answer that begins with a STATUS word `orch` does not know is marked
  PARTIAL like one with none, when the run's context was reached; a run that timed out or failed goes straight to
  the unload, without asking Ollama for the model's context first; a run in which the context was reached and Ollama
  loaded the model again says both.
- **What a private session leaves outside `~/.lanewise/lead/` is numbers only**: its usage snapshot has no title and
  no subagent's task (`private session` in their place), its activity file times and classes but no description,
  command words, note or error; every `orch run local` from it, `--private` or not, keeps its run folder in
  `~/.lanewise/lead/runs/<id>/` (an agent run's Claude Code folder inside it) and a neutral task in the usage log
  (the sweep of runs killed with their `orch` looks there too); `orch activity` keeps no reading state of a private
  transcript, nor of any read from inside a private session.
- `orch launch` reads the adapter's launch spec from the last line when other output came before it, and says when
  there is none; a session that cannot start still releases the model its launch loaded.
- Verified with the self-test's fake servers and a fake `claude` (section 58-local-lead); what needs a live check is
  listed in `orch guide local` (A local lead).

## 0.58.0

- **Plan credits: a forecast past the Claude week's reset.** The credits were `SURPLUS` only in their period's last
  week. Now the forecast asks whether a `TIGHT` Claude week is expected before they expire (the week's own pace carried
  over the following weeks): if not, they have no use after the reset and are `SURPLUS` now, and the block, the status
  line and Telegram say why (`no TIGHT Claude expected before Dec 27`). The forecast goes by the Claude block's own
  rule of `TIGHT` (one function for both): if the pace holds, the block of any later moment says `TIGHT` exactly in
  the hours the forecast expects, so a week that would run out is expected `TIGHT` from its 24th hour, and a planned
  free reset counts in whichever week it lies. `TIGHT` hours expected before the credits expire keep only what they
  can use (the hours × the burn of a Claude task, else the credits' own pace, less what that pace draws in those hours
  anyway): what would still be left over is `SURPLUS` now (`why  the TIGHT Claude expected from Thu 03:00 (≈20 h of it
  before Dec 27) can use ≈$40.00 of them`; the pace row reads `≈$11.33 would expire beyond what a TIGHT Claude can
  use`), priced by a kept burn of a task only within a day of its estimate. A week's measurement holds until that
  week's reset, however old (the used share only grows within a week, so the forecast starts from it now): the verdict
  does not flip with an idle hour; until the next measurement the Claude block, which shows the verdict as measured,
  may differ. Without a week forecast (no status line, or a measurement of a week that has reset) the old rule holds.
- **Runs in progress count.** Every `orch run` lists itself in `~/.lanewise/runs_live.json` while it runs; the spend
  lines, the credits' balance and forecast, `orch spend` and the mid-run stop add the live usage of every session's
  runs (`running  2 runs, ≈$3.10 so far`, `(1 running)` on the status line). A run whose process died counts until the
  sweep logs it as `KILLED`, which now also covers runs listed there, and no longer shows as a running Claude executor.
  A run records its executor's process: on POSIX, where the executor has a process group of its own, a run whose `orch`
  was killed counts as running while the executor runs on, and the sweep (or a reserve stop of another run) stops that
  recorded group, all such groups together: SIGTERM, one wait of at most 3 seconds in all, then SIGKILL to each whole
  group, so a member that ignores SIGTERM goes too. Only a process recognised exactly by the boot's id and its start in
  clock ticks, recorded at launch, in the same pid namespace and WSL distro, is stopped, never one found by name; where
  nothing was recorded (macOS, an older `orch`) the process is left and its run logged once quiet, and a run of another
  WSL distro is left to that distro. A zombie `orch` counts as gone. Every dollar counts once: a run stays listed
  until its ledger line is written, and one found in both is the ledger's. The ledger line comes first, at a run's end
  and in the sweep, and the mark that the run is over after it: a line that cannot be written leaves the run listed,
  counted by its final usage, for a later sweep to log. With a Console figure, a run already going
  when it was read counts only what it has spent since, the run checking itself included: what it had spent by then is
  kept with the figure (exact for a figure typed in as it is read; for one dated back with `--at`, estimated once, its
  cost spread over its time). The recent pace of both expiring spreads a run's cost over its time.
  "Every session" is every session of one `~/.lanewise` (Windows and WSL keep their own); a Codex run on a key counts
  $0 until it ends.
- **Never below zero.** Plan credits keep a reserve (`orch profile set claude-sdk <name> --credits-reserve 5`, default
  $3). A run whose likely cost (the new `orch run --max-usd` cap, else the model's recent average on the key, else twice
  the reserve) does not fit above it, beside what the runs in progress still likely spend, is refused with exit 75
  `CREDITS_RESERVE`; runs started together check and list themselves one at a time, and one that cannot list itself
  does not start; a `runs_live.json` that cannot be read refuses the start, a corrupt one (not UTF-8 included) is moved
  aside and that start refused, and a run whose `meta.json` cannot be read counts at its likely cost. `--force` bypasses
  none of it, nor a provider block of the credits: it is money. Credits with no money for a run (at the reserve or
  used up by orch's count, or refused by the provider: the adapter reports the refusal and orch blocks them until their
  period ends as the forecast counts it, with or without a cycle day or a month reset) or blocked by hand
  count as exhausted for the profile's `fallback`, which takes over; a block that passes by itself (a rate limit, a
  model at capacity) does not. A running one stops
  (`SPEND_LIMIT`) when the key's runs from all sessions, its own cost included, reach it, or (`RUN_CAP`, a status of its
  own) at its own `--max-usd`; with both reached it is `SPEND_LIMIT`. The check runs every 15 seconds; one that cannot
  be made is skipped and the next one checks again. At the reserve, exhausted or blocked, the block says so until the
  period's end instead of an estimated amount left. With under 15% left, or runs spending on an old Console figure,
  the status line, `orch status` and Telegram ask for a fresh one (`Console figure?`).
- **Both expiring: the pace.** The `Both would expire unused` block adds the pace that uses both, in parallel Claude
  tasks from the recent burn of a task, says when the last two hours fell `behind` it (a `💡` event too), and, when
  more tasks would be needed than run at once (`claude` profile `--opt parallel=N`, default 4) and the week weighs more,
  advises to stop drawing the plan credits, their reserve kept. A session hears of it when it appears or changes side,
  and when it falls behind (under 80% of the pace needed, cleared at 100%) or both cannot be used, those two at most
  once in 3 hours, not on every toggle; a block that goes away and returns on the same side within 3 hours is no news.
- **Reminders before the week ends.** 12 and 4 hours before the Claude week ends (its reset or a planned free reset)
  with 5% or more unused, the subscription block, the status line (`⏳ ≈19% of the week unused by 22:00`), a `💡` hook
  event and Telegram say so, with the parallel tasks that would use it (the burn of a task estimated for it where it is
  missing or over a day old, before the hook or `orch budget` takes its lock, never under a lock or by the status
  line); once per mark and end, a reset time reported up to an hour differently included, while the natural reset
  after a planned one gets its own; none with `week_surplus` off or the `claude` profile off.
- **A planned free reset.** `orch promo reset claude --plan "2026-12-25 09:30"` records when you will use a promotion's
  free reset (`--unplan` or `--used` clear it; Claude only: the Codex forecast has no use for it); until then the forecast treats it as the week's end (`week end  the
  week ends at the planned reset Fri 09:30`, `↺ free reset planned` on the status line), its week reserve shrinking
  toward it. A plan after the reset's deadline is refused. Once the planned moment has passed, or the reset is marked
  used, with no measurement since, the forecast assumes the reset was used then: the week counts from 0% at that time (`week reset  assumed, not
  measured`, `↺ reset assumed` on the status line) until a measurement after it arrives. `orch watch` and the pause
  question count the week the same way.
- **Status words.** Plan credits used up or at their reserve read `🔴 Claude plan credits — TIGHT (exhausted)`, blocked
  by the provider `— TIGHT (blocked)`: still `TIGHT`, the word the routing reads.

## 0.57.0

- **A readable status.** `orch status`, the session start, the hook events and the Telegram status were long run-on
  lines; they are now **blocks by source**, a blank line between them: the Claude subscription, the plan credits,
  Codex, the API keys, local models, private paths, availability restrictions, executor profiles, manual tasks.
- **The heading carries the verdict** with a marker: `🔵 Claude subscription — SURPLUS` (spend it), `🟡 … — TIGHT`
  (conserve), `🔴 … — TIGHT (exhausted)` (a window, a key's limit or the credits used up: still `TIGHT`, the word the
  routing reads, and the `why` row says what is used up), `🟢 … — OK`; a block without a verdict (profiles,
  restrictions) has none.
- **One fact per line**, `label   value`, the labels aligned within a block and wrapped under the value at the
  terminal's width (100 columns at most);
  the advice on its own `→` line; where a figure comes from, its age or the guide to read after ` · `.
  `orch status --brief` (the session start) keeps the verdicts, the main rows, the reserves and the advice (a
  SURPLUS with its `API-billed: DeepSeek, API-key profiles` note).
- **No near-duplicates.** Each API key is one entry with labelled parts (`month $5.30 of $6 limit (88%)` or `top-up
  ≈$0.48 left of $5.78 ($5.30 spent, 92%)`, then `account $0.47 (1m ago)`); the 80% warning, once a separate `API
  spend:` line, is the block's `🟡 API keys — TIGHT` and its `→` line. A Claude plan's API credits have their own
  block and are no longer repeated under the API keys: it carries their 80% warning on a `→` line, a fallback's note
  and session budget, and their plain figures when the forecast fails.
- **Hook events** (`💡` budget, Codex and `Both would expire unused`, `⚠` limit watch) show only the block that changed,
  in the brief form.
- **Telegram** gets the same blocks as HTML for a phone: a bold heading with the marker, short lines, secondary details
  in italics, the `→` advice. The pinned status, `orch telegram send --status`, the Claude block under a digest and the
  changes the hooks send all use it; the pinned status is no longer plain text (plain only if Telegram refuses the
  HTML, then without any tag). A balance's age shows on the phone only past 30 minutes, so the pinned status does
  not change every minute; every message stays within Telegram's 4096 characters as it counts them (an emoji is two),
  a digest with the Claude block under it too; a status cut to that length closes its tags; the limit-watch question
  lists all three answers. The Claude Code status line (`orch statusline`) is unchanged.
- One block model, three renderers (terminal, brief, Telegram HTML), so a figure reads the same everywhere.

## 0.56.0

- **Agent runs on the local lane.** `orch run local --mode write --cd <folder>`, or `--mode analysis` without `--input`,
  now runs a headless Claude Code on the model on this machine, which reads (and with write, changes) the folder itself;
  `--mode analysis` with `--input` stays the single request. It uses the server's Anthropic-compatible `/v1/messages`
  (LM Studio 0.4.1+, Ollama 0.14+; older servers: exit 75), needs the `claude` CLI, and has the tools and permission
  rules of the other headless executors, without web tools.
- **Isolated and offline.** Its own config folder `~/.lanewise/workers/local-<platform>`, `--bare` by default, none of
  the session's `ANTHROPIC_*`/`CLAUDE_*` variables, every model variable set to the local model, background traffic off
  and a dead proxy with loopback excepted. The guards of the single request apply (memory, one run at a time, loopback,
  cloud models, LM Link, unloading only what it loaded).
- **Context made sure of.** The model gets `agent_ctx` tokens (default 32768): LM Studio loads it so; Ollama gets
  `OLLAMA_CONTEXT_LENGTH` from a server orch starts, and a running server must show at least that in `/api/ps`, else
  the run is refused.
- **Profile fields** `agent_ctx`, `agent_tools`, `agent_full_prompt`, `agent_turn_timeout`.
- **Private agent runs** (`--private`) show tool names only in the run's log. An agent run in a folder that holds private
  paths, or whose prompt names one, is always treated as private.
- A model that writes a tool call as text, or a server that answers 500 from its chat template, fails the run with a note
  on what to try.
- **Managed settings checked.** An organization's managed Claude Code settings outrank what an agent run sets. Before
  one, the adapter reads them (`managed-settings.json`, `managed-settings.d/`, `managed-mcp.json`, the Windows policy
  registry values, the macOS managed preferences): one that sets `env`, a credential or header helper, `policyHelper`,
  hooks, login or provider keys, MCP servers or permissions that add to the run's own, or that cannot be read, refuses a
  `--private` run (exit 75, naming the source and key) and puts a warning in the log of any other.
- A private agent run keeps Claude Code's temporary files in its run folder too (`CLAUDE_CODE_TMPDIR`, `TMPDIR`, `TMP`,
  `TEMP`) and removes them with its config folder.
- Ollama: memory is checked for the larger of `agent_ctx` and the Modelfile's `num_ctx`; a load that gets a larger
  context than that goes ahead only while the RAM reserve is still free, else it is unloaded and refused; a model
  someone else loaded is never reloaded, only used when its context is enough; one that Ollama itself loaded again during
  the run with less than `agent_ctx` makes a `DONE` report `PARTIAL`, with a note. On LM Studio a model whose maximum, or a
  load whose context, is below `agent_ctx` is exit 75.
- The size check counts Claude Code's own prompt and tools (≈2k tokens with `--bare`, ≈14k without); a request that
  reaches the loaded context makes a `DONE` report `PARTIAL`, with a note; a failing request is retried twice
  (`CLAUDE_CODE_MAX_RETRIES`); `agent_turn_timeout` is 300–1800 s, the range Claude Code takes.
- An LM Studio instance a stopped run left loaded (a stop on Windows ends the adapter at once) is noted in
  `~/.lanewise/.local-loaded.json` and unloaded by the next local run, if still loaded as that run left it.
- `--allow` takes one permission rule each time (`Bash(npm test:*)`, `WebSearch`): the `claude`, `claude-sdk`,
  `deepseek` and local agent executors refuse any other value (exit 2), which Claude Code could read as an option of its
  own (`--dangerously-skip-permissions`) or as several rules.
- An analysis agent run refuses an `--allow` rule that names no command (`Bash`, `Bash(*)`, `Bash(./*)`); a run that ends
  right at its deadline is no longer reported as a timeout.
- **Changed:** `--mode write` was refused, and analysis without `--input` sent the prompt alone; both are agent runs now.

## 0.55.0

- **Private paths, enforced.** `orch private add <glob>…` lists files that must not reach Claude or a cloud executor
  (`~/.lanewise/private_paths.json`: per directory, globs relative to it; `**` crosses folders; a glob that names a
  directory covers all in it). Also `orch private remove`, `list [--all] [--json]` and `check <path>…`. Before, only a
  rule in the skill kept the orchestrator from reading the files of an `orch run local --private` task.
- **A PreToolUse guard** (`orch hook private-guard`, a second PreToolUse entry in `hooks.json`) denies `Read`, `Edit`,
  `Write`, `MultiEdit`, `NotebookEdit`, `NotebookRead` of a private path and `Grep` over a private path or a tree that
  holds one (unless `path` or `glob` leaves them out; `type` never does), for the session and for subagents, naming the
  rule and never the content.
  `Glob` and `LS` stay allowed: names are not protected. `Bash` and `PowerShell` are checked best effort on the text of
  the command, by two rules: a word that is a private path, or a wildcard that expands to one, is denied; and a folder
  that holds a private path is denied to every program that is not known to be harmless. An
  unreadable or malformed list, or an error in the guard, denies these tools instead of allowing them; with no
  list file `hooks/run.sh` exits before Python starts. The guard also runs with `ORCH_WORKER` set; the headless Claude Code
  of the `claude`, `claude-sdk` and `deepseek` executors loads no plugin hooks, so for them the next item is the protection.
  The `--input` values of an `orch run local --private` command are not read as paths (that is how private files are
  processed), and only when `orch` is the command's program. The list, the hook's interpreter cache and the folder
  `~/.lanewise` itself (not every file in it)
  are guarded against edits from a file tool or a shell command (resolved paths, not words), `orch
  private remove` is denied from a guarded shell (only the operator removes a rule), the launcher runs a cached
  interpreter only if it is an absolute path named `python*`/`py*`, and a home folder that cannot be searched is not
  read as "no list". An executor cannot run `orch private add|remove`. Rules also apply at the same relative place in
  each linked worktree, wherever the rule's directory lies; globs take `{a,b}`, and `**` crosses folders only as a
  whole path segment (`add` warns about `secret/**.key`).
- **`orch run` and the manual lane refuse where private paths are.** No executor except `local` starts in a working
  folder that holds them (or whose parent rule directory does, or that holds a link to one), and `orch handoff
  new|offer|take` hands out no task while the project folder holds any (exit 2), pointing to a worktree (which holds
  tracked files only: a tracked private file is in it too) or to `orch run local --private`. A `local` run refuses a
  private `--input` or `--prompt-file` without `--private`; every other executor refuses a private `--prompt-file`.
- `orch status` and the session start show `Private paths: 3 rules, 12 files (…)` for a project that has any.
- **What a security review of the guard found, fixed before release.** The guard never touches the network: a URL or
  `user@host:path` in a command is not read as a path, and a path on another machine (`\\server\share\…`) is judged by
  its text alone (looking at one opened an SMB connection and could time the hook out); `\\localhost\C$\…` counts as
  `C:\…`. `hooks/run.sh` finds the personal folder as `orch` does (on Windows under `USERPROFILE`, not Git Bash's
  `HOME`), so a different `HOME` no longer turns the guard off. `Monitor` and `LSP` are guarded. PowerShell commands are
  read with PowerShell's quoting (a backslash is literal, the backtick escapes). Moving, renaming or deleting a folder
  that holds private paths is denied, and so are `Copy-Item`, `robocopy`, `xcopy`,
  `Compress-Archive`, `scp`, and `git add -A`/`.`, `git commit -a`, `git stash -u`, `git archive` over private files
  git does not ignore; a lister in a substitution (`cat $(git ls-files)`) feeds its command like a pipe.
- **Fewer false denials, faster scans.** `Grep` and `rg` count only files git does not ignore, where it is certain
  that they skip them (see the last item); names stay unprotected
  in fact (`ls`, `stat`, `du`, `find` without `-exec`, `fd` without `-x` may name private paths); a rule that starts
  with `**` does not send a search into `node_modules`, `.venv`, `build` and the like unless it names them; a folder is
  scanned once per decision.
  `orch run` and the manual lane look for private paths in the project only, its git top level (a rule on `~` no
  longer refuses every run below it), and the refusal names the rules' directories and the file count.
- **Project instructions and prompts.** A private `@import` of `CLAUDE.md`/`AGENTS.md` is left out of what `orch run`
  hands a cloud executor (a marker line, and a note); `orch private add` and `orch status` warn about one, since
  Claude Code loads imports itself. `orch run` refuses to send a cloud executor a prompt that names a private path.
  The launcher's code cache (`.pycache/orch_core.*.bin`) is guarded like the interpreter cache.
- **What the release review found, fixed before release.** A search that names no path is checked over the folder it
  runs in even when its pattern, an option's value or a redirection (`rg x 2>/dev/null`) is the name of something
  there; `cd` is followed with its options, back (`popd`, `cd -`), out of a subshell and as `Push-Location`; `rg -un`
  and `rg -Ln` count like `-u` and `-L`; `tar -CDIR`, `file://` URLs, a comma in a file name and a wildcard with more
  than 2000 matches are read as they work. A `Grep` `glob` is judged as ripgrep does: the last matching pattern
  decides, and an exclusion in another case excludes nothing. `orch run` and the manual lane also refuse for a link to
  a folder that holds a private path, and in a subfolder of a project that a rule from above it reaches into; the
  prompt check reads paths with spaces, wildcards and paths on another machine; `orch handoff new|offer` refuses a
  private `--prompt-file`. The prompt file of a `--private` run is not copied into the run's folder, and its first
  line is no longer the task's title in the usage log. `bin/orch` checks the cached interpreter as the hooks do.
- **One place for each rule, before release.** The guard's code was taken as a whole after the reviews; where a
  promise above could not be kept in every case it is narrower now, and says so:
  - *Files git ignores count as skipped only where that is certain.* A `Grep` whose `glob` includes files (`*.key`,
    `*`) and an `rg --glob` of that kind read ignored files that match, and both read an ignored folder they are given
    (`rg x build`): there a private file that git ignores counts. A search with no such glob, or with exclusions
    only, of a project whose `.env` is private and git-ignored still works.
  - *What the shell guard is for.* It keeps the ordinary commands of an agent that means no harm away from private
    files. It is not a wall against a command built to get around it (code handed to an interpreter, a script file,
    an encoded or computed name, an alias); a separate account, a sandbox, or keeping the file elsewhere is. The
    README and PRIVACY.md say so.
  - *Unknown programs count as readers.* The guard no longer lists the programs that read: it lists the few that are
    harmless (they show names or open nothing) and takes every other for one that reads, copies, moves, deletes or
    changes what it is given. Every folder among a command's words counts for such a program, the destination
    included (`mv pub/a.txt .` is denied in a folder that holds a private path: write `mv pub/a.txt ./a.txt`), and so
    do the folders a wildcard expands to. `docker build .`, `rsync -a . host:x` and `python tool.py .` are therefore
    denied beside a private path: name the folders that hold none. A program with no folder among its words is not
    judged and reads what it likes where it runs: `npm test`, `python -m pytest`, `make`, `git commit`, `git status`
    work as before. So do the tools that work on a project and do not show its files (linters, formatters, type
    checkers, test runners, builders, package managers, script runners) when a folder is named to them: `eslint .`,
    `pip install -e .`, `cmake ..`, `npm run build`; a private file named to one is denied, and so are the names a
    lister feeds it. A lister counts whenever its names go on to a program that takes them (`ls | xargs cat`, `wc -l $(ls)`,
    `Get-ChildItem -Recurse | Remove-Item`), not into one that only reads text (`ls | wc -l`, `ls | cat` in a POSIX
    shell). `if`, `then`, `do`,
    `while`, `!` and more programs that only start another (`watch`, `doas`, `strace`, …) are looked through. A
    quoted string is a command only to a program that may run it (`bash -c "…"`); to one that takes text (`echo`,
    `grep`, `git commit -m`) it is words, so a message or a pattern that mentions `rg` or a folder is not judged as
    a command. The lines of a here-document are words as well (a commit message, a file's content), unless a shell
    or `ssh` reads them; a `$(…)` in a string or a here-document runs, and is judged. The denial says how to
    rephrase.
  - *Read more exactly:* a shell `rg --glob` as the Grep tool's `glob` (`rg -g '!secret/**' x` works); `rg --files`
    as a lister; git by what it does not ignore (`git grep x` beside an ignored `.env` works); the words after
    `git -C DIR`, `tar -C DIR`, `make -C DIR` in DIR; a redirection's target for every program (`ls > secret.txt` is
    denied); a drive path written with two slashes after the colon as the path it is; a `cd` with no folder as going
    home, and one in a pipeline as going nowhere; a relative path with spaces in a prompt.
  - *Fails closed in three more places:* `orch run local` when the list cannot be read; the hook's fast exit when
    the personal folder is a file; a prompt whose wildcard covers a folder too large to check.
  - *No longer denied:* moving or deleting a rule's directory that holds no private path.
  - *`orch run` and the manual lane judge the whole project*, wherever in it the executor would start: before, a run
    in a subfolder was refused only when a rule's directory included that subfolder.
  - *Nothing is remembered between two checks.* The 60-second trust in a folder found free of private paths, and
    its file `~/.lanewise/.private-scan-cache.json`, are gone: a private file that appears is seen by the next check,
    at any depth. A file of that name left by an earlier build can be deleted.
  - *Still open, by decision:* the output of a loop or a group piped on (`for …; done | xargs cat`) and a `cd` in the
    background; a file that becomes private between the check and the read; on Linux and macOS a file
    name with a backslash in it; a Windows volume path (`\\?\Volume{…}\…`); and the answer of a private run
    (`output.md` in its run folder), which the session is told not to read but is not denied (denied since 0.59.0,
    which keeps that folder under a built-in private path).

## 0.54.0

- **A `local` executor lane: models in Ollama or LM Studio on this machine**, at $0. One request with the prompt and
  the text of the given files, one answer: no tools, no writes. For content that must not leave the machine, and for
  simple text processing. Loopback addresses only; cloud models are refused; a model is loaded only if it fits in
  memory. A server that is down is started for the run and stopped after it. Set the models in a profile:
  `orch profile set local <name> --opt small=ollama:<id> --opt medium=lmstudio:<id>`; details: `orch guide local`.
- **`orch local scan`** lists the backends, their installed models and whether each fits now.
- **`orch run local --input PATH`** sends files with the prompt, and **`--private`** keeps the answer in the run's
  folder: `orch` prints only the outcome, the STATUS word, token counts and the path of `output.md`.
- Local runs show in `orch usage` as a kind of their own at $0, never added to paid totals.
- **Care for what a run loads, starts and sends**: a model or LM Studio instance that was there before is never
  unloaded (instances are listed before a load, and the echoed context is checked); a load that times out is cleaned up
  afterwards; a started server is stopped even after a failed start, and checked to be down; LM Studio's app is closed
  only if it is the process this run saw start; `ollama serve` stays in the adapter's process group and an adapter can
  ask for a longer stop grace (`# orch-stop-grace`, 45 s for `local`); input sized at 2.5 characters per token and the
  server's own token count checked, so nothing is silently cut; a private run on LM Studio needs the server `lms`
  manages and LM Link clearly off, and shows no text from a CLI or server; odd numbers from a server count as missing.

## 0.53.0

- **The Claude week that would expire is named.** When 20% of the week or more would be unused at its reset beyond the
  week reserve, the subscription line says `week ≈35% would expire unused at the reset (Wed 06:00)` (`claude` profile:
  `--opt week_surplus=N|off`). The 5-hour window still decides the mode.
- **A week and plan credits that would both expire are weighed against each other.** `orch status`, the session start and
  the Telegram status add which to spend first: the unused share of the week at the API-rate value of one of its points
  (this machine's Claude use over the last 7 days, per week point consumed) against the credits' dollars that would
  expire; without that value, the unused shares of the two. A `💡` event says so when it appears or changes side.

## 0.52.0

- **`orch registry update` keeps a personal or project registry copy current.** It merges what the built-in registry
  changed since the copy was made into the copy, three-way with `git merge-file`, and keeps your edits. `--dry-run`
  shows the diff first. Lines changed both ways are shown and nothing is written, until `--prefer mine` or `--prefer
  builtin`. A merge that does not parse is not written. The copy as it was is kept as `providers.yaml.bak-<version>`.
- **The built-in registry a copy was made from is kept beside it** (`providers.base.yaml`), written by `orch registry
  init`, `update` and `diff --accept`. A copy from before 0.52.0 has none: in a git checkout the file at its version's
  tag serves; otherwise merge once by hand with `orch registry diff`, then `diff --accept`.
- **The notice of a stale copy points to `orch registry update`.**

## 0.51.0

- **Limit promotions: the forecast knows when usage counts at a fraction.** `orch promo add claude --factor 0.5 --from
  WHEN --until WHEN` records an offer such as Claude's holiday one (half until 2027-01-03 16:00 PT), Codex's too. What
  was measured under it and the time still ahead each count at their own factor, so the week is no longer called TIGHT
  early during the offer, nor late after it: the modes, the 5-hour window, the limit watch and its exhaustion times all
  use it. `orch status` says `usage counts ×0.5 until Jan 4 03:00`, the status line `×0.5`. Without a recorded offer
  nothing changes.
- **The free limit reset is not forgotten.** `orch promo reset claude --by WHEN` records one with its deadline: shown in
  `orch status`, the status line and the Telegram status, named in the pause question (use it in claude.ai Settings >
  Usage and go on working), and a reminder 24 and 3 hours before it expires, also in Telegram. It is marked used by
  itself when the week drops by 10 points or more with its reset time unchanged, or with `--used`.
- **A limit reset that leaves both reset times as they were is seen at once.** Its lower figures looked like an idle
  session's old ones and were dropped until the next 5-hour window; they are now recognized by a week lower than it was
  when the window opened.
- **`claude-sdk` runs read large images.** The Agent SDK took at most 1 MiB per message from the CLI, so a run
  whose agent read an image of about 750 KB or more failed (`JSON message exceeded maximum buffer size`); the limit is
  now 64 MiB.

## 0.50.3

- **The built-in registry runs GPT-6.2 Sol and GPT-6.3 Astra,** the newest Codex models, with their names and prices.
  GPT-6.3 Astra is cheaper than GPT-6 Astra: $8 input, $40 output per 1M tokens against $10 and $50.
- **A personal registry copy keeps its own choice of models** until it is updated (`orch registry diff`).

## 0.50.2

- **Claude Opus 5.6, Sonnet 5.6 and Fable 5.2,** the models behind the `opus`, `sonnet` and `fable` aliases, are shown
  by name, and the executor subagents and registry slots say so.
- **Fable 5.2 is priced at its own rates** ($8 input, $40 output per 1M tokens); Fable usage was estimated 25% high.
  Fable 5.1 keeps its rates under its own id, `claude-fable-5-1`, which takes precedence over the `fable` entry.
- **A run's main model is the one it was started with,** not the background model of a short run: a one-word `sonnet`
  run was logged as Haiku, which wrote more output tokens.

## 0.50.1

- **Setting up a plan's API credits is easier to find.** `orch doctor` shows the Agent SDK behind `claude-sdk`: its
  version and Python, "optional … orch agent-sdk install" while it is not installed, and a problem when its
  environment does not load the SDK. The README's quick start has the install line and the two profile commands, and
  `orch guide settings` names `orch agent-sdk install`, the credits fields and how to keep the credits out of a
  project (`orch profile use claude-sdk off`).
- **Plan credits left are rounded down,** as the Console shows them: $99.997 is $99.99, never $100.00.
- **`claude-sdk` runs on Windows whatever the size of the project rules.** The role and the rules went to the CLI as
  text on its command line, which Windows limits to 32,767 characters: a project with a 41k-character AGENTS.md
  failed every run in 2 seconds ("Claude Code not found"). They now go as a file (`--append-system-prompt-file`), as
  the `claude` and `deepseek` adapters already passed them.
- **Runs that use several models are no longer counted low.** A headless Claude run with background calls on another
  model (Haiku) kept only each model's uncached input and output: its cache reads and writes were lost, and an Opus
  review was logged at $1.81 where the Agent SDK said $4.51. Each model now carries its cache reads and writes, in
  `usage.json` and in the live usage of the mid-run spend check.
- **Cache writes are priced at the cache-write rate** (Anthropic's 5-minute rate, 1.25 × input) where the price list
  has one, through a new `cache_write_tokens` field (a part of `input_tokens`); DeepSeek and Codex are priced as before.
  The same Opus review now costs $4.507, the SDK's own figure $4.5076. Lead sessions on Claude and the API-rate
  equivalents of subscription work use the same rule from now on; days already totalled keep their figures.
- **Plan credits renew at 00:00 UTC** on the cycle day, which the Console shows as their expiry in your time zone
  (03:00 on the 27th in GMT+3 is day 27). The period was counted from local midnight, hours off.
- **The Console's figure for plan credits:** `orch balance claude-sdk@credits --set 92.77 [--at 00:39]`. Anthropic
  offers no balance API for an ordinary key, and the credits are also spent outside `orch`; from such a figure, what
  is left is that amount less `orch`'s runs recorded after it (`Console $92.77 at 00:39, less orch's runs since`), and
  `orch status` shows it for the API key in place of "no balance API". A fetch never overwrites it; a figure from an
  earlier period is ignored. Runs still in progress are counted when they finish.
- **What plan credits show as spent agrees with the Console.** With a Console figure typed in, the status line, the
  Telegram status and the API keys line of `orch status` show the credits less what is left (`est. $30.78/$100` beside
  the Console's $69.22), not `orch`'s own counter; the spend limit check still uses the counter.
- **The plan-credits pace counts from the first use in the period,** the earlier of the first run that spent and the
  Console figure's time, not from the period's start: credits first used mid-period in one evening read "≈$65 would
  expire — SURPLUS" where they would run out in days.
- **Runs killed together with `orch run` are logged as `KILLED`.** When Claude Code stops a background shell for low
  memory, the executor goes with it and the run never reached the usage log: what it spent was missing from
  `orch usage`, the spend counters and the credits forecast. `orch status` (and with it SessionStart) and the start of
  `orch run` now find such runs in every project with a run in the last 14 days — no status, the `orch run` process
  gone, files quiet for 5 minutes — and log each once from its live usage, stamped with its last write, so a Console
  figure read later does not count it twice. A run started on another host or platform (a folder shared by WSL and
  Windows) is left to the `orch` that started it.

## 0.50.0

- **Claude on a plan's API credits: the `claude-sdk` executor.** Max, Ultra and Team plans include monthly API
  credits that pay for the API and the Agent SDK but not for Claude Code. `orch run claude-sdk` spends them: the
  official Claude Agent SDK runs the task on the key of a `claude-sdk` profile, with the Claude executor's tools, deny
  rules, role and project rules, and no claude.ai login, user settings, hooks, MCP servers or session files.
  `orch agent-sdk install` makes its virtual environment in `~/.lanewise/agent-sdk/` (a Python 3.10+ or uv, then pip
  downloads `claude-agent-sdk` from pypi.org); `orch agent-sdk` shows its status. The registry has `claude-sdk/*`
  slots, first in `fallback_when_claude_exhausted`.
- **Plan credits in profiles and spend.** `orch profile set claude-sdk <name> --key VAR --credits 100 --cycle-day 26`
  marks a key as a plan's credits: its spend counter restarts on the cycle day with the credits as the limit, and
  running out blocks the profile until the next period. The key is refused for a `claude` profile, `orch run claude`
  and the session's `apiKeyHelper`. The Claude executor now reports "Credit balance too low" (a key whose
  organization has no credits for Claude Code) as exit 75 and blocks that profile.
- **A forecast of the credits.** `orch status` and the session start show what is left, until when, the pace and what
  would expire; the status line and the Telegram status show the state next to the key's spend. `SURPLUS` (credits
  would expire unused within the period's last week) sends Claude work to them; otherwise they are kept for a
  `TIGHT` Claude week, and the Claude `TIGHT` advice then names them first.

## 0.49.4

- **Subscription points in `orch usage --daily` no longer grow with every hook.** After a figure dropped within a
  window, each fold counted the older samples above it again, so a day could show hundreds or thousands of points
  of a weekly limit. Counted samples are now skipped, and a reset time that moves by seconds between readings
  (Codex's) no longer looks like a new window. The first fold after the update repairs the stored days: those the
  retained samples cover are counted again, and on older days a figure no day can reach is dropped, so the report
  shows no limit data there instead of a wrong number.
- **Limit resets: a Fable limit reset and promotional resets by Anthropic or OpenAI.** A reset that gives back part
  of a week (Fable's "Reset for free") made the week's average the figure left after the drop over the hours since
  it, several times the real pace, and the limit-watch question repeated it. The week's average now counts
  consumption from the window start, a drop adding nothing, and `orch usage --daily` (and its `--json`) shows what
  each reset gave back.

## 0.49.3

- **The lead's key no longer crosses a pipe.** `orch launch deepseek` fills `ANTHROPIC_AUTH_TOKEN` from the
  environment it gave the adapter, where it put the key itself; the adapter's `--launch-env` output now names the
  variable instead of printing the key (`"secrets": {"ANTHROPIC_AUTH_TOKEN": "DEEPSEEK_API_KEY"}`), so code scanning
  has nothing to flag. Adapter authors: put a secret in the new `secrets` field, `{LEAD_VAR: NAME}` — orch reads
  `NAME` from the adapter's environment; a value in `set` still works as before. A missing variable is refused with
  its name, and `--dry-run` shows the lead's secret variables masked.

## 0.49.2

- **A message that fails on a network fault is retried by the waiting flusher.** It retries with increasing delays,
  without waiting for another hook, and drops permanent Telegram refusals at once.
- **A session started without `--channels` gets its permission prompts on the phone.** Lanewise took
  `TELEGRAM_STATE_DIR` for "the channel runs here", but the project's settings give it to every session, so such a
  session's prompts reached neither the plugin nor Lanewise. It now reads the launch command of the Claude Code
  process (`CLAUDE_PID`); `orch telegram status` says whether the channel runs in this session, and the limit-watch
  question offers the chat only when it does. `orch guide telegram` now says when to start with the flag, that
  further sessions of a project belong in worktrees (in the project folder each one takes the bot), and how a
  project already on the channel plugin adds Lanewise.
- **A pinned status held back by `pinned_min` no longer waits for the next hook.** The hooks start
  `orch telegram flush --wait`, which stays until the update is due, checking for new messages every 5 seconds;
  before, a session that went quiet left the status stale for hours.
- **Telegram messages are formatted.** The digest and the notices turn the session's Markdown into Telegram's own
  formatting (bold, italics, code, links, tables as monospace) instead of showing `**` and backticks; if Telegram
  refuses it, the plain text goes instead. The pinned status stays plain.

## 0.49.1

- **The pinned Telegram status no longer sinks far up the chat.** Once the pinned message is a day old, the next
  change goes into a new message, pinned silently in its place; the old one is unpinned and stays in the history.
  If the new one cannot be pinned, the old pin stays.
- `orch telegram status` labels the channel plugin's folder by where it came from: `channel_dir=` when it is
  the project's setting, `--channel-dir=` only when it was given on the command line, else
  `TELEGRAM_STATE_DIR=`. Before, a folder from the settings was shown as `--channel-dir=`.

## 0.49.0

**Where a bot token and an API key may live.** A project can use the Telegram channel plugin's own bot without
copying its token anywhere, and keys may sit in the project's own `.lanewise/secrets.env` as well as in the shared
`~/.lanewise/secrets.env`. Details: `orch guide telegram`, `orch guide settings`.

- **The channel plugin's bot.** `orch telegram setup` with no `--key` takes the bot of the channel plugin's folder —
  `--channel-dir PATH`, else `TELEGRAM_STATE_DIR` — and reads its `TELEGRAM_BOT_TOKEN` from that folder's `.env` at
  each send, never showing it; the setting is `channel_dir` in `~/.lanewise/telegram.json`. A project has either
  `key` or `channel_dir`, and setting one clears the other. With no `--key`, `--channel-dir` or `TELEGRAM_STATE_DIR`
  the setup refuses; the process environment's `TELEGRAM_BOT_TOKEN` is never used. The channel's poller and
  Lanewise's sends share the bot, because sending does not poll.
- **A project's own secrets file.** `<project>/.lanewise/secrets.env`, the same format as `~/.lanewise/secrets.env`,
  is read for every key `orch` resolves — a Telegram `--key`, a profile's `key`, an adapter's declared secrets — only
  by `orch` working in that project (a worktree maps to its project). The order is the environment, then the project
  file, then the shared file. `orch doctor` checks its permissions (Linux, macOS, WSL) and warns when git does not
  ignore it. The DeepSeek and Claude executors are denied reading any `secrets.env`, as they already were any `.env`.
- **A clearer guide.** `orch guide telegram` now lays out the three token sources — the channel plugin's bot, the
  project's secrets file, the shared one — with when to choose each, and says plainly that a line in a shared file
  turns nothing on until `setup` in a project binds that project to it.

## 0.48.0

**Telegram: what needs you, on the phone.** Anthropic's Telegram channel plugin brings the chat into a Claude Code
session; Lanewise adds its own outbound messages through the same bot or another, so a session that needs you says so
where you will see it. **Off by default**, per project, set up with `orch telegram setup`; with it off Lanewise sends
nothing. Lanewise contacts `api.telegram.org` only when you have turned it on, and `ORCH_TELEGRAM=off` turns every
send and every queue off. Details: `orch guide telegram`.

- **A turn digest that does not depend on the model.** The Stop hook queues Claude Code's own `last_assistant_message`
  and a detached process sends it, so the hook never waits on the network; a turn that already called the channel
  plugin's `reply` tool is skipped. The digest is cut to `digest_max` characters (3500 by default).
- **"The session waits for you".** A question dialog (with its option labels), a permission prompt and an idle
  session are queued from the PreToolUse and Notification hooks. With `waiting=auto` (the default) a permission
  prompt is left to the channel plugin where it is configured, since it relays one itself with buttons; the modes are
  chosen with a comma list.
- **The status in the chat.** The `status` modes (default `change,pinned`):
  - `line`: one compact Claude status line under each digest;
  - `change`: a message when the hooks detect a change (budget or Codex mode, spend at 80% or 100%, the limit-watch
    question, the end of a pause, a fallback move; a pause itself shows in the pinned status);
  - `pinned`: a status message edited in place at most every `pinned_min` minutes (5 by default) and only on a
    change, with the Claude, pause, Codex, session-token and spend lines the status line shows;
  - `ask`: the status on request from the chat, `orch telegram send --status`.
- **A second session on the same bot.** One Telegram bot serves one session; when another live session records the
  same `TELEGRAM_STATE_DIR`, SessionStart says so in one line and points to `orch guide telegram`.
- **A stale poller after a crash.** `orch telegram status` lists the processes running the channel plugin's
  `server.ts`, tells whether their parent still runs and whether each is the project's `bot.pid`, and names the
  command to stop a leftover one; `orch` never stops a process itself.
- **The commands and their settings.** `orch telegram setup --key VAR [--chat ID] [--label TEXT]` turns it on and,
  without `--chat`, takes the one user the channel plugin's `access.json` allows; `orch telegram set FIELD=VALUE …`
  changes `key`, `chat`, `label` (default: the project folder's name), `digest`, `digest_max`, `waiting`, `status`
  and `pinned_min`; `on|off|remove`, `status [--json]`, `test`, `send [--status] [TEXT…]`, and `flush` (the hooks'
  detached sender). Settings live in `~/.lanewise/telegram.json` per project, the outbox in
  `~/.lanewise/telegram_state.json`. The settings hold the **name** of the token variable (environment, then
  `~/.lanewise/secrets.env`), never the token; every message carries the project label and has secrets masked, and
  errors are scrubbed of the token. Executors (`ORCH_WORKER`) cannot send.

## 0.47.1

- **What a wait waited for, with a monitor running.** An idle stretch while a background task ran was put down to the
  first task running. A session with one long-lived monitor (an artifact's live updates) all day had every such
  stretch, 6h 59m, named after the monitor: 3h 26m were waits for free memory, by the session's own tasks, and 3h 33m
  waits for the operator's answer. Now the cause is the waiting task started last: a shell task counted as waiting, or
  a monitor whose description starts with "Wait"/"Poll" and names what it waits for; a monitor that names nothing
  never gives one. With no waiting task, a limit the hooks saw, a scheduled wake-up, else the operator. When the task
  ends, the cause changes there and the wait splits. A waiting task now comes before a limit the hooks saw.
- **A wait on the operator through a task.** A task whose words name the operator ("Wait for the operator's
  RESULT.md"), or marked with the new `orch activity mark [TASK] operator`, makes the wait the operator's, named
  "via" the task. The hook's notice for a new background task says so, or names the mark.
- **Another session's message is not always what a wait awaited.** A wait for the operator that another session's
  message ended was put down to that message: 2h 37m after a turn that ended with a question to the operator showed as
  "message from another session", because a peer's status message happened to start the next turn. Now that holds
  only when the turn before the wait sent a message (the session awaited the reply); otherwise the wait stays the
  operator's.
- "owner", "maintainer" and "the user" now count as naming the operator in a task's words, like "operator".

## 0.47.0

Three findings in a real day's `orch activity` report, from another project's lead session.

- **A mark without a task never changes a monitor.** A script that ran `orch activity mark work` also switched a
  long-lived monitor (live updates of an artifact) running then, and the monitor outlived the script: it stayed work
  until the next mark, so 3h 16m of waits (for the operator, for two permission prompts) showed as background work,
  and every interval carried the monitor's name. A script never runs inside a monitor: the mark now sets the shell
  tasks running then, and with none, the wait open then, as before.
- **Modern standby is not always sleep.** Windows logs Kernel-Power 506 and 507 around a modern standby, a low-power
  idle in which processes may keep running (on AC power). On the machine the findings came from, 18 of about 30 such
  spans since the activity log began held hook lines, some every 3–4 minutes over two hours, so turns, CI runs and
  commits were reported as "computer asleep". Within a sleep span the stretches where any session's activity lines
  follow each other within 10 minutes now count as awake; the rest stays asleep. A frozen computer writes no line, so
  a real sleep (or a standby that froze the processes) stays whole.
- **`orch activity fix` over a span cut as sleep.** A fix changed only the running time outside the sleep spans
  (17 s of a 32-minute span), so the operator could not say the computer was awake. A fixed span is no longer cut out
  as sleep: it is running time with the operator's class, and the confirmation says how much of it had been asleep.

## 0.46.1

- **A Claude limit reset reaches the budget.** After a limit reset Claude reported a new 5-hour window and the week at
  2% with its reset time unchanged, but `orch` took the lower week for an idle session's old figure and kept 99%:
  TIGHT, the advice to move work to paid executors and the pause question went on until the scheduled reset. Now the
  5-hour window of a status line reading says how old the whole reading is: a later window or a higher share of the
  same one saves the reading whole, a lower week too; an earlier window (not yet passed) or a lower share drops it
  whole, its week included — before, a session idle since before the reset could bring back the old 5-hour window
  and the old week even after `orch budget set`.
- **The week after a limit reset.** The weekly pace counts the rise on from the drop and ends the hours at 100% at
  it (it counted the window's last figure minus its first, so a drop zeroed the week's part and projected ≈9% where
  the pace gave ≈40%); the week's average is the one since the limit reset; the daily limit points count on from the
  new figure instead of waiting for the share to pass the old one; a session paused until the scheduled reset is no
  longer paused once its window has been reset early.

## 0.46.0

- **The computer's sleep is time not running.** While the computer sleeps every process is frozen, so a session open
  then neither works nor waits: `orch activity` cuts the system log's sleep spans out of the sessions' time and shows
  them as "computer asleep" within the time not running (also in `--json`, the joint line and `orch usage --daily`),
  whether a session was open or not. On a machine with modern standby it was most of the idle time a session left
  open overnight showed; on the machine it was checked on, not one activity line was written inside a standby span.
  - The log: Windows' System log through `wevtutil` (Kernel-Power 506 and 507, a modern standby entered and left;
    Power-Troubleshooter 1, a sleep or hibernation with both its times), also from WSL; systemd's journal
    (`systemd-sleep`); macOS's `pmset -g log`. Where none can be read nothing is cut. The Linux and macOS forms are
    read as documented and checked against samples, not yet on such a machine.
  - `~/.lanewise/activity/sleep.json` keeps the spans read (their times only) for 60 days, past the log's rotation;
    `ORCH_SLEEP=0` turns this off.
- **The idle time by what was awaited:** `orch activity` gives each session's idle time per kind (the operator, a
  permission prompt, a waiting task…) next to its sum, in text and in `--json` (`idle_by`); `orch usage --daily` adds
  the same over its days.

## 0.45.0

Follow-ups to `orch activity` from a first real check against a session's hand-kept idle log.

- **`orch activity fix HH:MM-HH:MM work|idle`: the operator's correction of a past span.** When the operator says a
  wait was not idle (they were reading the session's output, or name the time their own work on the answer began), the
  span counts as work, marked as the operator's time in the report and `"operator": true` in `--json`, with their
  words (`--reason`). `--day` and `--session` (an id or its start) reach another day or session; a later correction
  wins over an earlier one; the time a session did not run stays as it was. The guide tells the model to record it.
- **A wait while a background task works is work, also within a turn:** a permission prompt or a question dialog
  open while a CI run goes on in the background no longer counts as idle.
- **`orch activity mark work` without a task lasts:** the background tasks running at the mark count as work across
  turns, until they end or a later mark. Before, it held only until the next turn, so a script that waited for memory
  and then ran the suite showed its run as idle after any turn. With no task running it switches the wait open then,
  as before.
- **The transcript estimate** (sessions with no activity lines):
  - a call's permission decision, which transcripts have carried since Claude Code 2.1.325, settles a long call: one
    that needed no prompt (settings, auto mode) works, one the operator allowed at a prompt is the wait for their
    answer. In two weeks of this machine's sessions the undecided time went from 24 hours to none;
  - `/exit` ends the run, and other local commands (`/model`, `/usage`…) show the session still ran. Before, a
    session that waited and was then closed with `/exit` showed that wait as not running;
  - a transcript's `/exit` also ends a run whose SessionEnd line was lost.
  The kept readings of large transcripts are read again once, since what they hold changed.

- **`orch activity` and `/lanewise:activity`: each session's work and idle time.** The hooks now record, for every
  interactive session, when it works and when it only waits, and `orch activity` lists a day's work intervals and idle
  intervals with what each wait was for, their sums, the time the session did not run, and a check that the three add
  up to 24 hours (23 or 25 on a day the clocks change); several sessions of a project are also joined. A session that
  waited hours at a permission prompt or for free memory while the limit window ran out was invisible before.
  - Idle: a wait for the operator's message, a permission prompt, a question dialog, a limit or its reset, or a
    background task that itself only waits (for free memory, a limit, a timer). Work: turns, tool calls and background
    tasks that work (a test or CI run, an executor, a subagent).
  - The record needs nothing from the model. A background task counts by its type or by the words of its description;
    when one starts, the hook tells the model how it counts, and `orch activity mark` corrects it, also from a script
    that first waits and then works. `orch activity note` adds an optional reason to a wait.
  - New hooks, for this record only and silent: Notification (a permission prompt or a dialog still open after 6
    seconds), PostToolUseFailure, StopFailure (a turn ended by an API error or a limit) and Interrupt. There is no
    PermissionRequest hook: Claude Code holds a prompt until such a hook ends, and counts it as one that may answer
    the prompt. The activity line is written before a hook does anything else, so a hook cut off at its timeout still
    leaves it.
  - A subagent's tool calls are background work; a call begun before a permission prompt counts as work while the
    prompt is open.
  - A session with no activity lines, older than this version, is estimated from its Claude Code transcript and marked
    so; a long foreground command there is shown as undecided, since a transcript does not tell a permission prompt from
    a running command. Checked against a day logged by hand: every idle interval but the permission prompt was found,
    within about a minute.
  - `~/.lanewise/activity/<session>.jsonl` holds per event its time and kind, tool names and durations, the running
    background tasks' descriptions cut to 80 characters and the noted reasons; never a prompt, a command or a reply.
    A session's record is removed 60 days after its last line; `ORCH_ACTIVITY=0` turns it off.
  - A transcript of 1 MB or more is read once: `~/.lanewise/activity/transcripts/<session>.json` keeps what the report
    read and where it stopped, and the next report reads only the lines added since (a project folder whose sessions
    ran to 800 MB of transcripts in two weeks: 13 s, then under a second). It holds the same kinds of events, the
    session's title and working folder, never a command, and goes 60 days after its last update.
- **`orch usage --daily` adds the session time of its days:** each session's own work and idle time added up, and all
  sessions together (work while at least one works, idle while the running ones all wait, and the time none ran), per
  project with `--under` and `--all-projects` and per day with `--by day`; `--json` carries it as `activity`. A
  `--provider`, `--model` or `--key` filter leaves it out, since it is not per provider.

## 0.43.0

- **`orch launch deepseek --window` and `/lanewise:lead`: a DeepSeek-led session in a new terminal window.** A lead
  session could only be started by hand in a terminal; inside a Claude Code session `orch launch` refused. `--window`
  works there too: it makes the usual checks (the project's profile and key, availability, the spend limit), so a
  refusal shows in the session, then opens a terminal in the project folder that runs the launch.
  - The key is the project's own, as before, and the new window resolves it itself: it is never on a command line.
    Under WSL and on macOS the new terminal does not inherit the shell's environment, so a key that is only exported
    there, not in `secrets.env`, is refused before a window opens.
  - The current session's `CLAUDE*` variables, and a DeepSeek lead's endpoint and token, do not reach the window.
  - Windows opens the default terminal, WSL Windows Terminal, macOS Terminal, Linux `x-terminal-emulator`;
    `ORCH_TERMINAL` names another command. With none to open, `orch` prints the command to run by hand.
  - On a failure the window stays open until Enter, so the reason can be read.

## 0.42.0

- **The week is projected from the last 7 days, across its reset.** The weekly pace used only the current week's own
  samples (the last three days, or the average so far), so the first days of a week were projected from a few hours of
  work: 4% used in the morning read `≈262%`. The pace is now what was spent in the last 7 days, the days before the
  reset included, for Claude and Codex alike. On three logged weeks (which ended at 94–97%) the projection's mean error
  fell from 51–121 to 2–21 points in the first day and from 30–47 to 14–15 on the second, and from the third day on it
  is 3–9 instead of 4–12; TIGHT was no more frequent (20 of 51 checks, 22 before).
  - Hours a past week stood at 100% until its reset are left out; a stretch before the first sample is not taken for
    idle time; a reset time reported a little differently is still the same week.
  - `week_history` is kept for 8 days instead of 80 hours (a sample is written only when the share changes), so after
    the update the pace covers about three days and grows to seven.
  - In the first 24 hours of a week the projection still raises no TIGHT. With under 24 hours of samples (a new
    installation, a long break) there is none to show, in the status line or in the pause question.
  - After a change of habits the projection follows over several days, more slowly than with three.

## 0.41.1

- **The pause question quotes the status line's projection.** Both took the same pace, but the question gave only
  when the limit runs out (an early one, two such times), while the status line gave the share at the reset: `week
  70% → ≈118% by Sat` beside `at the last 1d 6h exhausted around Dec 04 09:32, at the week's average around Dec 04
  05:41`, with nothing to match them up. The question now gives the status line's figure from the same pace and
  rounding, names that pace, and says when it runs the limit out: `70% used → ≈118% by the reset at this pace (the
  last 1d 6h), exhausted around Dec 04 09:32`; an early one then adds the other estimate (`; at the week's average
  around Dec 04 05:41`). `orch watch` gives the projection for an early limit too, rounded like the status line.

## 0.41.0

- **`orch usage --daily --under PATH`: the daily totals of every project in one folder.** One piece of work can
  span several projects: a repository (its linked worktrees already count toward it), a parent folder that is not a
  repository, a separate clone. `--under` sums every project that is the folder or lies inside it, at a path
  boundary (`/work/a` does not hold `/work/ab`), and shows the per-project split; a path inside a repository or one
  of its worktrees names the repository, as `--project` does. Projects are named relative to the folder, the
  subscription block lists each project's share and adds their sum, and `--json` carries the folder as `under` (null
  otherwise). `--under` goes with neither `--project` nor `--all-projects`.
- **A long project path in the per-project split is cut from the left.** `--all-projects` cut it from the right, so
  projects in one parent folder all read `c:/users/…/clients/…`; the end of the path now shows.

## 0.40.2

- **A usage report says what a project is, and `orch usage --list` sees worktree sessions.** The sessions and runs
  in a repository's linked worktrees already counted toward the repository, but nothing said so, and an agent asked
  for one project's spend went searching every project for its worktrees' paths. The guide (`orch guide usage`) and
  the README now define the project: the main working tree of a git repository, its linked worktrees included; a
  folder outside any repository and a separate clone are projects of their own, listed by `--all-projects`. And
  `orch usage --list` (and `orch usage` with no session) now also reads the transcript folders of the repository's
  linked worktrees, found from its git files, so a session started in one shows up while it runs, not only after
  its SessionEnd snapshot reaches the usage log.

## 0.40.1

- **The DeepSeek executor is told how to read a PDF.** On DeepSeek's endpoint Read without `pages` answers
  `[Unsupported document type: application/pdf]`, and a worker on `deepseek-flash` gave up there; asked to pass
  `pages`, it got the page as an image (with `pdftoppm` on `PATH`) and read it exactly. Its system prompt now says
  to read a PDF page by page with `pages`, and to say so when `pdftoppm` is missing instead of guessing. A model
  without vision keeps its no-vision note instead, and the interactive lead is unchanged. The README names the
  Poppler packages for Windows, Debian and Ubuntu, and macOS.

## 0.40.0

- **The DeepSeek executor sees images, and the model without vision is told so.** `deepseek-flash` reads a PNG,
  JPEG, GIF or WebP the worker opens with Read and describes it (verified with a real run; DeepSeek bills an image
  at most 1024 input tokens). `deepseek-v4-pro` has no vision — an image arrives as `[Unsupported Image]` — so its
  system prompt now says it cannot see and must not guess, and `orch launch deepseek --model deepseek-v4-pro` passes
  the same note to the lead session. PDFs come only as page images, which needs `pdftoppm` (Poppler) on `PATH`.
  `orch run … --allow WebSearch` adds DeepSeek's server-side web search: DeepSeek bills it per call (USD 0.75 per
  1,000 searches) and `orch spend` counts tokens only. A worker allowed a screenshot command pinned to the installed
  Playwright, `--allow 'Bash(npx playwright@1.61.1 screenshot:*)'`, takes a screenshot of a page and reads it
  (verified), so `deepseek/flash-high` joins the `ui_verify` route after Claude. The registry notes and `good_for`
  of the Flash slots, the README and PRIVACY.md say so.

## 0.39.4

- **An old measurement keeps its projection, in one place.** With numbers older than 20 minutes the status line left
  the projection out beside the window, yet the mode was still decided on it and the mode text brought the number
  back: `week 59% · tight: week 173% projected · stale: 15h 2m ago`. Now the projection stays beside its window, the
  mode text no longer repeats it, and the age at the end dates every number in the part:
  `week 59% → ≈173% by Thu · tight: week · stale: 15h 2m ago`. The `Claude subscription:` line keeps its
  `(≈N% by the reset)` the same way, followed by the measurement's age. Routing is unchanged: TIGHT already rested
  on this projection. The Claude and the Codex part change alike.

## 0.39.3

- **The status line says what its projections mean.** `5h 41% (≈66%) → 05:10 · week 56% (≈83%)` left the figure in
  parentheses unexplained, and its arrow pointed at a clock time. It now reads `5h 41% → ≈66% by 05:10 · week 56% →
  ≈83% by Wed`: the share used now, then the share each window reaches by its reset at the current pace, and when that
  is. The week's reset is the time when it falls today, the weekday within the next six days and the date further
  ahead. Without a projection (the window's first hour, a stale measurement) the five-hour part reads
  `5h 41% until 05:10` and the weekly one `week 56%`, as before. The Claude and the Codex part change alike.

## 0.39.2

- **Old limit numbers say how old they are.** Nothing fetches fresh numbers on its own, since any request spends
  tokens and may open a new 5-hour window, so after a break a new session starts with the last measurement, which
  can be hours old. Once a measurement is older than 20 minutes, or its time is missing:
  - the status line marks the Claude part `stale: 14h ago` also when it shows only the week (the 5-hour window has
    reset since), where it used to show no age, and `stale: age unknown` without a time; both the Claude and the
    Codex part take the older measurement of the windows they show;
  - the `Claude subscription:` line ends in `measured 14h ago (stale: the next Claude reply refreshes it)`, or
    `the next Claude reply or orch budget set refreshes it` for reported numbers, and takes the older of the windows
    it shows. With the 5-hour window reset since, it no longer disappears: it shows the week, its age and when the
    recorded window reset (`5-hour window: the last one reset at 09:10, week 45%; measured 14h ago …`), as does
    `orch budget`; a 5-hour figure with no reset time is shown as such instead of as no window;
  - the `Codex subscription:` line gives the date and the age instead of a bare clock time that could be days old:
    `(measured Nov 12 23:57, 1d 14h ago; stale: the next Codex run refreshes it)`;
  - the pause question and `orch watch` add it after the used share: `44% used (measured 14h ago)`.

## 0.39.1

- **`orch doctor` checks who can read `secrets.env`.** On Linux, macOS and WSL it warns when
  `~/.lanewise/secrets.env` is readable or writable by group or others, naming the file's mode and the fix
  (`chmod 600`); at `0600` or stricter it reports the file as fine. A missing file is not a problem, and native
  Windows has no such mode bits, so the check is skipped there.
- **The status line shows where each Claude window is heading.** Beside each window's used share it now shows the
  share that window reaches at its reset at the current pace — `5h 16% (≈38%) → 01:30 · week 41% (≈170%)` — from the
  budget's own projection, and the same figure follows the windows in the `Claude subscription:` line. The figure is
  left out when it cannot be computed (too little data, a stale measurement) and never falls below the used share;
  the mode text says `tight: week` instead of repeating the number, and keeps the number only when it cannot stand
  beside the window. The Codex windows show it the same way.

## 0.39.0

- **Daily token totals, kept for two months.** For every local day and each project × provider × model × account,
  Lanewise keeps the runs, the input, cache-read, cache-write and output tokens and the estimated cost at that day's
  prices, plus the subscription limit points used and each day's first and last account balance. `orch usage --daily`
  shows them (`--days N`, `--since`/`--until`, `--provider`, `--model`, `--key`, `--project`, `--all-projects`,
  `--by day`, `--json`; `--csv` for the token and subscription rows); `ORCH_USAGE_LOG=0` turns them off along with
  the usage log. For a subscription account it estimates the project's share of the limit from its
  token share and cost share among this machine's projects, separately for the weekly and 5-hour windows and only
  over days with both tokens and samples; missing coverage is named. Both windows' totals and estimates appear in
  text, per-day output, JSON and CSV, including zero use or missing samples. The account is the profile label
  (`deepseek@work`, `codex`, `claude`),
  never the key. A lead session and its subagents count by each message's day, so a session crossing midnight splits;
  an executor run counts on the day it ended. The totals live in `~/.lanewise/daily_usage.json` (60 days, pruned),
  apart from the transcript, so they survive its deletion; a session's counts are folded by reports, at its end,
  and for a crashed session once its counter file has been quiet for a day — each token counted once. Writing them
  never breaks a run or a hook.
- **Limit warnings include both windows.** A subscription warning also names the other window's usage and reset,
  unless it is already at risk; an inactive 5-hour window is explicitly shown as "none open now", also in the
  Claude subscription budget line.

## 0.38.1

- **A session waiting on its executor stays active.** The Claude budget splits the five-hour window's surplus and
  reserve between the active sessions, counting a Claude-led session seen within 15 minutes and every running Claude
  executor. A session that handed a long task to `orch run` (Codex, DeepSeek or Claude) sends no hook events while it
  waits, so after 15 minutes it dropped out of the count — the status line showed fewer sessions than there were, and
  each share came out too large. Now the run refreshes the session that launched it at the start and about once a
  minute until the executor exits (any provider; a Claude executor still counts as its own `run:` consumer), and the
  refreshes stop with the run, so the session ages out as usual. This never creates a session: only an id orch has
  already recorded as a session is refreshed, so a run from a plain terminal, a headless session or a script adds no
  consumer. A busy lock skips a beat and any error is swallowed — a run is never slowed or failed for it.

## 0.38.0

- **The orchestrator's own limits are watched.** The budget mode decides where work goes; this watcher decides
  whether the orchestrator is about to lose its own capacity. It uses the same snapshot and the same pace and
  projection as the budget — no second model of usage. **A five-hour window** (shorter than a day) is at risk when
  its projection at the reset reaches 100%. **A window of a day or more** (the week, a monthly spend limit, a prepaid
  balance, a manual spend counter) is at risk when it runs out before the reset *and* either in under
  `watch_horizon_h` (2 h) or with under `watch_low` (5%) left; without a pace only non-Claude spend/balance limits
  use the low test. A balance has no scheduled reset. For the week and a monthly spend limit there is also an
  **early** rule: both pace estimates (recent pace and window average)
  run out before the reset, the lower one at least `watch_early_share` (15%) of the window length before it, on at
  least `watch_early_min_data_h` (24 h) of samples behind each estimate — the question names both exhaustion times
  and the reset. A session led by another model watches that model's spend limit and account balance at its spend pace
  instead. **It asks per session:** SessionStart and UserPromptSubmit print the question, PostToolUse adds it as
  context (at most once per 2 minutes per session), and an unanswered question is repeated after 15 minutes. The three
  answers:
  **pause** this session until the reset (a reminder on every prompt, and the next hook says once when the pause is
  over; a balance pause lasts until the user answers continue), **continue** (ask again after `watch_ask_again_min`,
  60 min, or `watch_ask_again_step`, 10 points, of
  growth; for the rest of a five-hour window a risk counts only while the lower pace estimate agrees, and the
  window's reset ends that bar), or **continue-session** (never ask again there) — `orch watch answer …`. `orch
  watch` shows every limit with its projection, time to exhaustion and reset (`--json`), this session's answer and
  the settings. Settings live in the `claude` profile next to the budget's (`orch profile set claude <name> --opt
  watch_horizon_h=2 --opt watch_low=5 …`; `watch=off`, `watch_early=off`). The answers live in
  `~/.lanewise/watch.json`, are read-only for the status line (a paused session shows `⏸ paused until 16:50`), and
  die with the session.

## 0.37.0

- **Account balances stay fresh while you work.** A long session used to show a figure fetched hours ago unless you
  reran `orch status`. Now SessionStart and every user prompt start a detached `orch balance --quiet` when any stored
  figure is older than 10 minutes, so the balance keeps up with the work even in a session that runs no `orch status`.
  This covers **every key** the provider has a balance API for, including the ones the current project does not use.
  Hooks start at most one fetch every two minutes (a marker in `~/.lanewise/.balance-refresh`), so several sessions and
  prompts do not multiply requests; a failed fetch counts as asked, so a down provider is retried only after the same
  10 minutes. `orch spend` now refreshes every stale key (its table shows every key) and `orch status` keeps refreshing
  the project's active ones. `ORCH_BALANCE=off` still stops every request, and nothing runs inside an executor.

## 0.36.0

- **Partitura is now Lanewise.** An AI-agent orchestration product named Partitura already exists, so the plugin
  takes a name of its own. **Where:** the repository is now [orwrkr/lanewise](https://github.com/orwrkr/lanewise);
  [orwrkr/partitura](https://github.com/orwrkr/partitura) stays for a while with a notice pointing here.
- **What changes, what stays.** Commands are `/lanewise:*`, subagent types `lanewise:orch-*`, the skill
  `lanewise:orchestrate`, and the folders `~/.lanewise` and `<project>/.lanewise`. The `orch` CLI and the `ORCH_*`
  variables keep their names, so scripts and settings that name them still work.
- **Upgrading from a clone** (in every environment where you installed it — Git Bash and WSL):
  `git remote set-url origin https://github.com/orwrkr/lanewise.git`, then `git pull`, `bash install.sh`,
  `orch migrate --all --home` (a dry run) and `orch migrate --all --home --yes`, then `/reload-plugins` in open
  sessions.
- **Upgrading without a clone:** `claude plugin uninstall partitura@partitura && claude plugin marketplace remove
  partitura`, then `claude plugin install lanewise --marketplace orwrkr/lanewise`.
- **Old names that keep working.** A personal registry made before 0.36.0 still names subagents `partitura:orch-…`
  (or `orchestra:orch-…` from before 0.34.0), and `orch registry show` reads them as `lanewise:orch-…` in every
  view. The Antigravity rule `.agents/rules/partitura-task.md` (or `orchestra-task.md` before 0.34.0) becomes
  `lanewise-task.md` at a project's next manual task, and `orch footprint` lists the old file until then. Folders
  keep working where they are: `orch` reads `~/.partitura` and `~/.orchestra` (and `<project>/.partitura`,
  `<project>/.orchestra`) until `orch migrate` moves them, and a place that has more than one of them is reported
  instead of merged.

## 0.35.0

- **The plugin's folders follow its name.** The personal folder is `~/.partitura` and a project's state folder is
  `<project>/.partitura` (the `orch` CLI, the `ORCH_*` variables and `ORCH_HOME` keep their names). Both old names
  keep working: `orch` reads `~/.orchestra` and `<project>/.orchestra` where they exist, so an upgrade changes
  nothing in place and a project that keeps the old folder is not touched.
- **`orch migrate` moves them** — `orch migrate [PATH] [--all] [--home] [--yes]`, a dry run by default: it prints
  what would move and changes nothing until run with `--yes`. For a project it renames the folder, rewrites the
  stored paths in `handoffs/*/meta.json` (workdir, TASK.md and RESULT.md paths, the paste line), repairs the git
  worktrees under `wt/`, replaces the `.orchestra/` line in `.git/info/exclude`, rewrites the Antigravity rule and
  regenerates `MANUAL.md`. `--home` moves `~/.orchestra` and the absolute paths into it in the home's top-level JSON
  files (a Codex profile's `home`, say), and open sessions pick the new home up after `/reload-plugins`. `--all`
  covers every known project — the usage log, the profile bindings and the current one. It skips, and says why: a
  task that is handed out and unfinished (its agent writes RESULT.md to the old folder), a run whose process is
  still alive, a personal folder another `orch` process is using, and a project that already has both folders
  (nothing is merged). A rename that fails changes nothing, so it can be retried.
- **`orch doctor` points at the old name**: one line when the current project or the personal folder still uses it;
  hooks and the status line stay silent about it.

## 0.34.1

- **The rename reaches the last two texts.** The six subagents' descriptions said "per the orchestra registry", and
  the plugin README said to disable it through `/plugin` → orchestra; both now use the new name. The self-test
  checks the plugin and its documents for the old name, except where a line explains the rename.

## 0.34.0

- **Orchestra is now Partitura.** Anthropic's plugin directory reserves "Orchestra" for an existing publisher, so
  the plugin, its marketplace, its documentation and the repository (now
  [orwrkr/partitura](https://github.com/orwrkr/partitura); GitHub redirects the old address) take the new name.
  Commands are `/partitura:*`, subagent types `partitura:orch-*`, the skill `partitura:orchestrate`, and the plugin
  folder `plugins/partitura`. The `orch` CLI, `~/.orchestra`, the `ORCH_*` variables and `<project>/.orchestra/`
  keep their names, so limits, profiles, keys, the usage log and manual tasks carry over as they are.
- **Upgrading.** From a clone: `git pull`, then `bash install.sh` in every environment where you installed it (Git
  Bash and WSL). It removes `orchestra@orchestra` and its marketplace and installs `partitura@partitura`. Without a
  clone:
  `claude plugin uninstall orchestra@orchestra && claude plugin marketplace remove orchestra && claude plugin install partitura --marketplace orwrkr/partitura`.
- **Old names keep working where they were stored.**
  - A personal registry made before 0.34.0 still names subagents `orchestra:orch-…`. `orch registry show` reads
    them as `partitura:orch-…` in every view. `orch registry diff --accept` brings the copy up to date.
  - The Antigravity rule `.agents/rules/orchestra-task.md` becomes `partitura-task.md` at a project's next manual
    task, and `orch footprint` lists the old file until then.
- **The self-test moved** from `plugins/orchestra/tests` to `tests/` at the repository root, so installs no longer
  carry it.

## 0.33.3

The first release since the repository went public. Behaviour is unchanged.

- **The plugin has an icon** (`.claude-plugin/icon.png`, source `assets/icon.svg`), so `claude plugin validate
  --strict` passes without warnings.
- **The plugin README says what it runs, sends and fetches.** There is no telemetry. `orch` makes one network
  request of its own, DeepSeek's balance, and the section lists what triggers it; `ORCH_BALANCE=off` turns it off. It
  also says what each executor sends to which provider and where keys go.
- **CodeQL and Dependabot** run on the repository. CodeQL checks the Python code and the workflows. Dependabot keeps
  the workflows' actions current. Two names CodeQL took for secrets were renamed: `ENV_FILE_DENY`, the deny rules
  that keep workers away from `.env` files, and `key_origin()`, which says where a key variable is set.

## 0.33.2

- **Forked sessions no longer count copied history again.** Claude Code's `--fork-session` copies the earlier
  transcript into a new session, so its usage and lead spend included those messages twice. Usage reports,
  session snapshots and status line tokens now count the fork's own messages only. Plain `--resume` already
  used the same session and was counted correctly.

## 0.33.1

- **A lead session's spend is split at counter resets and month starts.** A session run on an API key (`orch launch
  deepseek`, or Claude through an apiKeyHelper profile) was recorded once, at SessionEnd, with the whole session priced
  at that moment. So a counter reset in the middle of a session counted the whole session in the new counter, including
  what was spent before the reset (even when an earlier snapshot of the session had already counted that part in the
  old one); a session across a month boundary landed wholly in the new month; and every token was priced at the hour
  the session ended, although DeepSeek's off-peak hours cost half. Now each message is priced at its own time, and the
  session record carries `spend_parts`: the spend per interval between the cuts, which are each 1st of a month and every
  manual baseline stored for the lead's scope. `spend_usd` is their sum. The spend counters give one record per part, at
  the part's last message time, so a reset or a month start leaves the earlier parts out; of a session's snapshots,
  all the parts of the last one count. Records without parts (written by older versions) count as one, as before, and
  `orch run` records are unchanged. The spend cache is rebuilt from the ledger once (format 4). A monthly counter
  starts at local midnight on the 1st with that day's own UTC offset; after a daylight-saving change in the month it
  started an hour off.

## 0.33.0

- **`orch registry show` is brief by default.** It used to print the whole registry file, comments, per-model notes
  and folded `notes:` paragraphs included, and every orchestrating session carried that text (about 4.4k tokens for
  the built-in file). The default view now holds what picking a slot needs: the file in effect (built-in, personal or
  project copy, with the stale-copy warning when there is one), the `policy` settings and `never_auto`, the
  `operator` numbers, the difficulty scale, each provider's header (`lane`, `billing`, `quota_key`, `efforts`, the
  call) with one aligned line per slot (id, model, effort, cost, `max_difficulty`, the full `good_for`, `agent`), and
  the routes with their comments (`# cross-review`); unknown fields are shown as `key=value` and other top-level
  sections by name. About 1.6k tokens for the built-in registry. `orch registry show <provider>` prints one provider
  in full (its `notes` as one wrapped paragraph, its slots, the routes that name them; an unknown provider exits 2 and
  names the known ones), `--full` the file byte for byte and `--json` the parsed registry (the route comments under
  `routing_comments`). A small parser for the YAML subset the registry uses (nested maps, lists of maps, flow lists
  over several lines, folded scalars, comments) reads personal and project copies made from older versions: unknown
  keys are kept, missing optional fields are fine; a copy that cannot be parsed is shown as is after one line saying
  why. `registry_providers()`, which the status line uses, is unchanged. The skill's step 2 tells the orchestrator to
  read a provider's notes before first using it.
- **A size budget for what the plugin puts into a session.** `tests/check_sizes.py` (the self-test runs it, so CI
  does) estimates tokens as characters / 4 and holds to a budget: the frontmatter descriptions of every agent, skill
  and command together, `skills/orchestrate/SKILL.md`, each `agents/orch-*.md`, `AGENTS.md` plus `CLAUDE.md`, and the
  output of `orch registry show` and of `orch hook session-start` in the self-test's used home. A budget at 85% prints a warning; one over exits 1
  and says to move rarely needed text to `skills/orchestrate/reference/` or to raise the budget with the reason in
  the commit message. `CLAUDE.md` points to it instead of quoting figures that nothing checked.

## 0.32.0

- **`orch prices`: a way to refresh the prices behind the spend estimate.** `orch spend` warned that a provider's
  prices were more than 30 days old but nothing helped to renew them. `orch prices check [--provider P]…` now writes a
  self-contained `TASK.md` (under `~/.orchestra/prices/check-<stamp>/`) for a cheap agent with web access: each
  provider's official page and the model keys of the table that belong to it (the new `price_provider`: Claude
  families, `gpt-*`, `deepseek-*`), the rules (official site only, never guess, a promotion goes to `notes`) and the
  JSON schema of the answer. `orch prices diff FILE` reads the proposal from a JSON file or from the fenced `json`
  block of a report, validates it (known provider, the provider's own model keys, rates that are numbers >= 0, no
  future date; exit 2 otherwise) and prints `field: current → proposed (±N%)`, with a mark from 25%, the unchanged
  models, the models the proposal leaves out, new keys (reported, never applied) and the notes. `orch prices apply
  FILE [--provider P]… [--model M]… --yes` writes the personal `prices.json` under the home lock: each changed model
  becomes a dated list (open-ended elements are closed at the check date, DeepSeek's peak fields are kept), and
  each checked provider's source gets `as_of`, `source` and `models`, a check with no changes included (a provider
  whose change `--model` left out keeps its date); without `--yes` nothing is written. `orch prices show [--json]` prints the table in effect with source, date, age and
  origin, and flags a provider older than 30 days. Nothing happens by itself and `orch` makes no web request.
- **A newer plugin wins over an old check.** A personal source written by `apply` (it has a `models` list) that is
  older than the built-in source of the same provider is ignored together with its model entries, so the built-in
  prices of a newer plugin replace it; entries written by hand always override, as before. The staleness warning of
  `orch spend` now says "run `orch prices check`".
- **A Claude or DeepSeek executor can read a web page when granted.** An allowed `WebFetch(...)` rule given with `orch
  run … --allow` also adds the `WebFetch` tool to the worker's tool list, in analysis and write mode; without such a
  rule the tool stays out.
- **`orch.cmd` without warnings under the Python install manager.** Since 0.31.1 `bin/orch` starts with `#!/bin/sh`,
  and the install manager's `py` and `python` (python.org's default Windows installer) read a script's first line:
  `py -3 bin\orch` printed three warnings on every call before falling back to the default Python. `orch.cmd` now
  starts Python with `-c` and runs `bin\orch` through `runpy`, so there is no script argument to read. The self-test
  likewise prefers a real interpreter to a `WindowsApps` alias, as the hooks do.

## 0.31.2

- **A stale status line reading no longer lowers the shared Claude usage.** Usage never goes down within one limit
  window, but a session that comes back after a quiet spell refreshes its status line before its first new response
  and writes its own old, lower figure with a fresh time, and the last writer won: on one machine with several
  sessions the weekly history had 21 drops (one 40 → 28) and the five-hour history 17, so the pace projections were
  computed from wrong numbers. `save_usage` now drops a status line reading of a window that has already reset, and
  one lower than the stored status line reading of the same window (the same reset within 10 minutes, not yet
  passed): the stored `used`, `resets_at` and `updated` stay and no history sample is added; when every window of an
  update is dropped nothing is written. A new window and an equal or higher reading are saved as before. `orch budget
  set` always wins, as a correction, and the next status line reading replaces the operator's estimate.
- **The Claude and DeepSeek executors find `claude` where its native installer puts it.** They looked only at
  `ORCH_CLAUDE_BIN` and PATH, so `orch run claude` from a session whose shell lacks the user's own PATH entries (seen
  in Git Bash, with a hand-started DeepSeek lead) failed with "claude CLI not found"; `~/.local/bin/claude`
  (`claude.exe` on Windows) is now the last place they look.

## 0.31.1

- **`orch` from the plugin's own `bin/` finds its Python.** Claude Code puts the plugin's `bin/` on the Bash tool's
  PATH, and `bin/orch` began with `#!/usr/bin/env python3`: in a shell without `python3` (on Windows often only
  `python`, or a disabled Store alias) every `orch` call of the session failed with `/usr/bin/env: 'python3': No such
  file or directory`, while hooks and the status line, which find Python their own way, kept working. `bin/orch` now
  starts as a shell script that searches like `hooks/run.sh` (a real `python3`, `python` or `py` before a Store alias,
  version 3.8+) and shares its per-platform cache (`~/.orchestra/.hook-python-<platform>`), so a call starts a single
  interpreter; to Python the shell part is a string, so `python bin/orch` and the installed launchers run as before.
  No Python at all → exit 127 with a message. The skill's fallback is now `sh ${CLAUDE_PLUGIN_ROOT}/bin/orch`.

## 0.31.0

- **A session started by hand on another provider's endpoint is a lead, like `orch launch`.** A Claude Code session
  whose own `ANTHROPIC_BASE_URL` points at an endpoint an adapter declares (`# orch-endpoint:` — DeepSeek's
  Anthropic-compatible API) and whose `ORCH_LEAD` is unset is now detected on the first `orch` process of every
  command, hooks and the status line included: the endpoint is compared normalised, the token
  (`ANTHROPIC_AUTH_TOKEN`, else `ANTHROPIC_API_KEY`) against the profiles' key variables, and `ORCH_LEAD`,
  `ORCH_LEAD_MODEL`, `ORCH_LEAD_ENV` and `ORCH_LEAD_VIA=detected` are set, so routing, the Claude lane (`orch key`
  refuses), the worker environment and the status line behave as under `orch launch`. Anthropic's own API and other
  proxies are not a lead, and with no `ANTHROPIC_BASE_URL` nothing is read. The Lead line says
  `(detected: ANTHROPIC_BASE_URL)`; when the token is none of the profile keys it names the bare provider and notes
  that the session's spend is not under a profile's limit. A detected lead has already started, so SessionStart
  prints the spend warning instead of refusing.
- **A lead's own thread is billed to its account.** Session token counters now attribute the transcript of a lead
  session (its main thread and its `orch-*` subagents) to the lead's profile label, `DeepSeek@work`, not the bare
  provider — for a detected lead and for `orch launch` alike, closing the gap where the lead's thread was counted
  as a plain account.
- **`orch run claude` refuses when the user settings it reloads would take it off Claude.** The Claude executor
  loads the user settings of its config dir (`--setting-sources user`); if their `env` points `ANTHROPIC_BASE_URL` at
  another provider's lead endpoint (an adapter's `# orch-endpoint:`; a gateway to Claude is fine) or sets
  `ANTHROPIC_MODEL` to a non-Claude model, the worker would never reach Claude, so it fails before starting
  with exit 1 and a `STATUS: BLOCKED` report naming the setting and the file, instead of silently running on
  another provider.
- `reference/lead.md` and the README's DeepSeek-lead section describe detection, how the account is chosen, and the
  user-settings caveat.

## 0.30.0

- **A read-only command leaves an unused folder untouched.** In a folder where the plugin had never been used,
  `orch status` (its project lock and event check) and `orch handoff list` (the handoff scan) created `.orchestra/` —
  and with it the `.orchestra/` line in `.git/info/exclude` — though the README promises such projects "get
  nothing"; `profile show`, `guide` and `doctor` already created nothing. State is now created only by a command
  that writes it (`handoff new`, `offer`, `take`, `worktree add`, `run`, `launch`): a read in a folder with no
  `.orchestra/` skips the project lock and returns its default, and `orch status` skips the event check there. The
  status line and the hooks keep checking for state and still create none. `orch footprint` also names a project's
  paths relative to it instead of printing the folder twice.
- **`orch usage` outside a session is a report, not an error.** With no `CLAUDE_CODE_SESSION_ID` (a plain terminal)
  and no data it now exits 0 and says usage is collected per Claude Code session, naming `orch usage --list` and
  `orch usage --session <id>`. Records made with no session at all — a manual task closed from a terminal, an
  `orch run` outside a session — used to be unreachable: `--list` now ends with one `(outside a session)` row, and
  `--session none` shows them in the usual format (a pseudo-session in `--json`). Both READMEs and
  `reference/usage.md` say so.
- **The manual-lane cards match the commands they name.** The pool card's slash form is now
  `/orchestra:manual <id> to Antigravity`, the form `commands/manual.md` documents in its `argument-hint` (the
  board's take line too), and the card also gives the terminal form `orch handoff take <id>`; the take card adds
  that from a terminal `orch handoff check` picks completion up (in a session the hooks do). The README's clipboard
  claim now says it holds with `--clip`, which `/orchestra:manual` passes. The board no longer loses its history: a
  closed task is archived, so filtering archived tasks emptied "Recently finished" right after `close`; it is now
  built from all tasks, up to the last ten; `reference/manual.md` says what `close` still does.
- **The portability guard tells a generic key from a private name, and says where a name came from.** A key variable
  built as a standard key name plus one of the guard's generic labels (`CODEX_API_KEY_WORK`: `work`, like `client`
  or `personal`) is no longer flagged; a bound folder's name still is. Every finding now names its source (`a private name: proj (a folder
  bound in profiles.json)`), and `CONTRIBUTING.md` explains `~/.orchestra/private_terms.txt`.
- **`install.sh` and `uninstall.sh` print Windows paths on Windows** (`cygpath -w`), as `orch doctor` does;
  `uninstall.sh` closes by saying that the clone folder and any PATH line the user added (`~/.bashrc`, the user PATH
  on Windows) are theirs to remove.
- **The README quick start reads as a quick start.** The internal detail — the 20-minute projection window, atomic
  writes and locks, `--force` and manual capacity, `wait --any`, `STATUS: BLOCKED`/`PARTIAL`, exit 75 for capacity,
  the Windows sandbox note — moved to the plugin README; the root README keeps the plugin, routing, budget mode,
  a DeepSeek-led session and the requirements. The commented API-key profiles line is now a labelled example where
  profiles are introduced: `work` is a free label, the key lives in `~/.orchestra/secrets.env` as
  `CODEX_API_KEY_WORK=…` and never in the command, `profile use` binds it to the current project, and none of it is
  needed with the usual ChatGPT login. The command table links to the full eight commands, and the no-clone install
  line uses the documented `claude plugin install orchestra --marketplace orwrkr/orchestra`.
- **`CONTRIBUTING.md` warns about the native Windows suite:** it takes half an hour or more in Git Bash — use WSL or CI
  and keep a local Windows run for a Windows-specific failure.

## 0.29.1

- **A fallback move no longer leaves state behind for a dead session.** A per-session fallback entry was removed only
  when that same session saw its provider return, so a session that ended while its provider was on a fallback left
  its entry in `spend_events.json` forever, and every hook call read it. A per-session entry now records its session
  and time, is dropped when that session ends (`session-end`), and expires after seven days like a session budget
  baseline, which now shares the same constant; the move-once comparison still looks only at the profile names, and a
  project-wide entry is unchanged.

## 0.29.0

- **The session line gives each account its own line.** Since 0.27.0 every account's counter carried its cache reads,
  so a session with a subscription login and several API accounts produced one long line
  (`Session in/out: Claude 1.2M/180k +40M cache · DeepSeek@personal 805k/242k +28M cache (est. $3.81/$12.16,
  account $6.84) · Codex 224k/19k +4.8M cache`) that the terminal wrapped at arbitrary places. The first account now
  stands on the `Session in/out:` heading line and each further one follows on its own line, indented by two spaces; a
  scope with money but no tokens in this session gets such a line too, and a session with no tokens at all has no
  heading and starts with its first item. The order of the accounts, the filtering and each account's text are
  unchanged, the spend estimate still in parentheses on its account's line.

## 0.28.0

- **`orch` compiles once and reuses the bytecode.** Python never caches the bytecode of the script it is started
  with, so every hook and every status line update compiled all of `bin/orch` (7700 lines): 0.14 s of a hook's
  ~0.4 s on a calm Windows machine. The code now lives in `lib/orch_core.py`, and `bin/orch` is a short launcher
  that keeps the compiled code under `~/.orchestra/.pycache/orch_core.<cache tag>.bin`, keyed by a hash of the
  source and `sys.version`. An edited source or another interpreter compiles again; a missing, corrupt or unwritable
  cache only means compiling as before, and `python -B` writes nothing. The code still runs in the launcher's own
  namespace, so loading `bin/orch` as a module yields the real functions and the tests' patches reach them unchanged.

## 0.27.0

- **The session line shows cache reads too.** After the input/output pair comes the account's cache reads:
  `Session in/out: Claude 370k/111k · DeepSeek@personal 805k/242k +28M cache (est. $3.81/$12.16, account $6.84) ·
  Codex 224k/19k`, left out for an account whose cache reads are zero, with the spend text in parentheses where it
  was. The transcript side takes `cache_read_input_tokens` through `claude_tokens`, like `orch usage`, and the run
  records their `cached_input_tokens`, so the figures agree with that report's `cache` column. A project that
  budgets tasks in tokens of all kinds warned at 34.1 million while the line showed hundreds of thousands: the same
  five runs had 1.03M input, 261k output and 32.8M cache reads. The saved entry format is 3, so an older entry is
  rebuilt from the start: its ledger part and also its transcript files, whose totals have no cache; a long
  transcript catches up over a few updates, and until then the counters may show less.
- **`orch usage` survives a ledger line that isn't an object.** A stray JSON value in `usage.jsonl`, such as a list,
  made the report fail with `AttributeError`; such a line is now skipped, as a malformed one already was.
- **A timing check no longer races slower runs.** The test of a capacity block's ten minutes now reads the block
  right after the run that set it, not after four more runs, which on a loaded machine took over a minute.

## 0.26.0

- **Hooks and the status line stop paying for the Microsoft Store `python3` alias.** In Git Bash `command -v python3`
  often finds the Store's app execution alias, which redirects to the real interpreter at about 0.2 s a start, and
  `hooks/run.sh` started it twice per hook (a version check, then `exec`). The interpreter that passed the check is
  now cached in `~/.orchestra/.hook-python-<platform>` (one line, `sys.executable`; per platform, since WSL and Git
  Bash may share the folder) and the usual hook run is one start of that
  path; a fresh check skips a `…/WindowsApps/` alias while a real candidate passes and takes one only as the last
  resort. `install.sh` writes the same absolute path into the Git Bash launcher (`~/.local/bin/orch`) instead of the
  bare command name, so every `orch` call, the status line included, saves the redirect; re-running `bash install.sh`
  refreshes it, also after installing or upgrading Python. `orch doctor` warns about an old launcher that still runs
  the alias, or one naming an interpreter that is gone.
- **`orch hook <event>` no longer builds the command-line parser.** `main()` recognises the hook command and its event
  (and `--throttle`) directly, as it already does for the status line, so the 46 subparsers (about 0.07 s) are not
  built on every user message and tool call; unknown input, errors and `--help` still take the full parser.

## 0.25.0

- **The weekly pace is measured over three days, not one.** The projection of the week's limit takes its recent pace
  from the earliest sample of the last 72 hours with the same reset and at least 6 hours before the measurement (the
  history now keeps 80 hours, capped at 400 samples), so a single heavy or light day no longer swings it; a burst
  still shows in the five-hour window. Longer bases read `the last 2d 12h`.
- **A personal or project registry copy that went stale is named.** `orch registry init` writes the plugin version
  and the built-in registry's hash into the copy. When the built-in one changes afterwards, SessionStart and
  `orch doctor` warn that the copy is stale; `orch registry diff` shows what it changes against the built-in one, and
  `orch registry diff --accept` records the built-in one as current once what is needed has been taken over.

## 0.24.0

- **Flash is DeepSeek's default model, and Pro is taken only when it is known to be needed.** Flash is newer, ahead
  on coding and agentic work and several times cheaper, so the adapter's default, the lead and every DeepSeek route
  are Flash. Pro keeps a slot each for a second opinion when Flash failed or its answer is in doubt, and for the
  hardest knowledge-heavy reasoning. `deepseek/flash-high` now reaches difficulty 4, and a new `deepseek/flash-max`
  covers hard debugging, cross-module changes and an architecture critic.

## 0.23.0

- **A model at capacity is not a used-up limit.** The run ends `[CAPACITY]`, still exit 75, and the entry on that model
  alone is the new status `busy` for about ten minutes; it never moves a profile to its fallback. The report says that
  whatever the run already changed stays in its folder.
- **Only Codex's real messages decide what a failure was.** Its own tracing lines (a timestamp, then `ERROR`) were read
  as errors: a skill folder or a file named like `quota` turned any failed run into a recorded limit, and the limit
  message showed startup noise instead of the reason. They now count only when nothing else explains the failure.
- **A git-ignored `CLAUDE.md` or `AGENTS.md` reaches a worker in a worktree.** It comes from the project folder, also
  for Codex, which can't read it there itself; its `@` imports resolve on the branch first. A tracked file missing on
  the branch stays missing.
- **`orch handoff hold <id>`** keeps a pooled task out of the pool checks while the operator means to take it later
  (`--until WHEN`, `--off`). A take or a reclaim ends the hold.

## 0.22.0

- **Session budgets for accounts with a balance API.** Profile fields `session_soft`, `session_hard` and
  `balance_floor` move a project to its fallback as the account falls from its session baseline. Claude TIGHT
  suspends only the soft threshold; top-ups reset the baseline, and hooks announce moves both ways with figures.
  Budgeted runs require a fresh balance and refuse with exit 75 `SESSION_BUDGET` on a failed read or a hard stop,
  including with `--force` or explicit `--profile`. Status and profile show expose the account changes; the status
  line remains read-only for this budget. The existing spend limit continues independently.
- **An `@` import reaches a worker in a worktree.** A worktree holds no git-ignored files, so an import of one, such
  as notes on the machine's environment, stayed a dead line. It now comes from the project folder.
- **What a read ban covers, in the settings guide.** Only what its rules name, and only for DeepSeek and Claude
  executors. A secret committed to the repository is the project's to replace and remove, not something a ban fixes;
  until then, a reminder in the project rules warns every session.

## 0.21.0

- **Project rules survive a key change.** `orch profile rules --set "TEXT"` records private directory requirements
  for the orchestrator, shown with profiles in status and SessionStart. Parent and project rules all apply; `--path`
  selects a directory and `--clear` removes its entry. A fallback also reports when the configured key's rules lapse.

## 0.20.2

Fixes from an independent review of 0.19.1 to 0.20.1.

- **Something at a worktree's path must really be that worktree.** `make_worktree` accepted any existing path. Inside a
  plain folder under the project git answers for the project around it, so with `.orchestra/wt/<id>` a leftover folder
  would have let a writing task's review and commit land on the project's own branch. Now a path is reused only if it is
  the root of a worktree of this repository, on the expected branch; otherwise `handoff take`, `handoff new` and
  `orch worktree add` refuse and say why. `orch worktree add` on an existing worktree reports its real branch.
- **A failure after the worktree was made leaves it on record.** A task whose preparation failed later (the Antigravity
  rule can't be written, for one) had no `workdir` or `branch`, so nothing could find its worktree. Now a task back in the
  pool reuses it at the next take, and a failed `handoff new` says how to remove it: `orch handoff close <id>
  --remove-worktree`.
- **The status line joins money to its account by label, not by display name.** Two accounts that display alike could get
  each other's figures. The match is on the lowercase label, the key the run ledger uses.

## 0.20.1

- **`orch` on PATH, said where a new user looks.** `install.sh` now prints the PATH advice last, after the doctor
  table and the pointers (only when `~/.local/bin` is really off PATH), with `source ~/.bashrc` or a new terminal and,
  on Windows, the PowerShell line. The root README's Quick start has the same under "If `orch` isn't found", worded
  as conditional, and the plugin README points to it. The doctor row `orch on PATH` no longer tells you to re-run
  `install.sh` when the launcher already exists: it says the folder is off PATH.
- **No false alarms about Codex.** `install.sh` grepped for `Codex CLI` in the wrong case and warned that Codex was
  missing on every machine; fixed, and the DeepSeek profile pattern had the same mismatch. The `Codex CLI` row of
  `orch doctor` is optional (`·`, no exit 1), as the README says. The self-test checks that the patterns `install.sh`
  greps for occur in doctor's output.
- **What to do after installing.** The Quick start names Claude Code among the requirements, says what to run next
  (`claude`, `/orchestra:status`, `claude plugin list`) and how to read `✔`, `·` and `✘` in `orch doctor`.
- **The Antigravity rule no longer contradicts a writing task**: outside the task's RESULT.md it allows the task's
  own worktree under `.orchestra/`.

## 0.20.0

- **The agent's window stays on the project folder.** The operator keeps one folder open in the agent and never
  switches it, the way they work with Claude Code. A read-only task works right there; a task that changes files works
  in a git worktree that `orch` makes **inside** the project folder, so nothing needs opening.
- **Read-only by default, `--write` for a task that changes files.** `offer` and `new` take `--write`, stored as
  `write` in the meta; an old meta without the field counts as writing, since it made no promise. A read-only task
  may write only its RESULT.md and is told to run no shell commands (each can stop and wait for the operator's
  confirmation).
- **`--write` means a worktree of its own**: `<project>/.orchestra/wt/<id>` on branch `ag/<id>`, made at the take (or
  at `new`) and git-ignored with `.orchestra/`. `--base <ref>` picks its start and goes only with `--write`; without
  it, a clear error. `--worktree` is gone and fails with a line naming `--write`. Several writing tasks may be open at
  once and the project folder may be dirty. `--write` needs a git repository and is refused at `offer` and `new`
  outside one (an old offer that counts as writing is not taken there); read-only tasks work anywhere, nothing
  needs git. `make_worktree` takes a root; `orch worktree` for automated executors keeps `<project>.wt/`.
- **TASK.md and RESULT.md stay in the project's `.orchestra/handoffs/<id>/`** for both kinds, so the agent finds them
  the same way; `task_path` and `result_path` point there, `workdir` is the worktree. The writing protocol says to work
  only inside the worktree (never its same-named original at the project root), to install dependencies without
  copying secrets, and not to commit or switch branches: the orchestrator reviews the changes in the worktree and
  commits them (this keeps the agent's shell commands, and so its confirmation prompts, to a minimum).
- **The paste line is one line**, for the clipboard too. A read-only task's says to run no shell commands unless the
  task lists them; a writing task's names its worktree. Both say that if the agent's file tools cannot open
  `.orchestra/` because git ignores it, it should say so in the chat and stop instead of reaching it through the
  terminal.
- **One general Antigravity rule** instead of one per task: `.agents/rules/orchestra-task.md` in the project folder,
  written at each Antigravity assignment when absent or different and excluded through `.git/info/exclude`. It applies
  only when a message names a task id, so several open tasks do not mislead each other, and it tells a writing task to
  stay in its worktree. It stays after a task closes; `orch footprint`, `uninstall.sh` and the README name it among
  what the plugin leaves behind, with `git worktree prune` for the case of `.orchestra/` deleted by hand.
- **A start is detected from RESULT.md only** for a read-only task: it works in the shared project folder, where a
  changed file says nothing about the agent, so it stays `WAITING` until RESULT.md appears and never shows `STARTED?`
  from someone else's edit. A task with a worktree of its own keeps the folder scan and `STARTED?`.
- Tasks taken by an older version, with their worktree next to the project in `<project>.wt/`, keep working (card,
  `check`, `done`); `close --remove-worktree` is now the normal end of a writing task. The card says
  `In Antigravity, in the project folder: <path>` and, for a writing task, `It works in: .orchestra/wt/<id> (its own
  worktree, branch ag/<id>); no need to open it`; the pool card says `(changes files, in its own worktree)`;
  `.orchestra/MANUAL.md` follows.

## 0.19.1

- **The status line says each name once**: the money of an API-billed scope joins the token counter of the same
  displayed name, in parentheses, instead of repeating the name after a `·` and sitting under the "Session" heading
  (the money is not the session's): `Session in/out: Claude 6.7M/1.2M · DeepSeek@personal 1.5M/988k (est. $0.99/$12,
  account $9.73)`. A scope with money but no tokens in this session follows the counters
  (`DeepSeek@client (est. $1.47/$10, account $15.09)`), and with no session tokens at all the line is only that, with
  no `Session in/out:` heading. The age of the account figure goes inside the same parentheses
  (`, 3h ago`), the limit off leaves `(est. $1.47, account $15.09)`, no balance yet leaves `(est. $0.99/$12)`, and a
  fallback is the first item inside them: `(fallback: DeepSeek@client at its limit; est. $0.99/$12, account $9.73)`.
  `orch status` and `orch spend` keep their formats.

## 0.19.0

- **The provider's balance of the account**: `orch balance` asks the provider how much the account behind a key has
  left, with that key, for every profile that has a `key` and for DeepSeek's built-in `DEEPSEEK_API_KEY`
  (`GET /user/balance`; `--json`; `--quiet`). Only what an ordinary key can read counts, so only DeepSeek has it.
  OpenAI, Anthropic and Google offer a key no balance (OpenAI and Anthropic keep billing and cost reports behind admin
  keys; the Gemini API and Vertex AI have none), and `orch balance` says so for those: "no balance API: see `orch
  spend`". Another provider is one fetch function and one table entry (`BALANCE_PROVIDERS`).
- **It is the account's figure, not the key's**: all keys of a DeepSeek account share one balance, and the account can
  be spent from outside `orch` (other tools, other people). So it is worded as the account's balance everywhere
  (`account`), two keys of one account show the same figure, and it is never presented as comparable with one key's
  estimate: a drop in the account balance says nothing about one key's spend. Spend limits stay hand-set budgets for
  `orch`'s own runs; what actually stops an empty account is the provider's refusal (402), which moves a project with a
  `fallback` to that profile.
- **The status always shows both kinds of data**, not only from 80%: for every API-billed scope active in the
  directory (a fallback included), the status line has our estimate and limit and, where a balance was fetched, the
  provider's figure: `DeepSeek@client est. $1.47/$10 · account $15.09`, with `(3h ago)` once the figure is older than
  30 minutes; `est. $1.47` alone when the limit is `off`; only our part before a balance was ever fetched or for a
  provider with no balance API; a limit that is not whole shows as it is (`$12.16`). The built-in DeepSeek profile
  stays silent until it has a key, some spend or a balance. `orch status` has a line for each such scope, balance or
  not, under a heading saying where each number comes from (spend and limit: our estimate of `orch`'s own runs;
  account: the provider's figure, for all keys of that account), with the age of the figure, `no balance API`, or the
  last failed fetch. `orch spend` has an `account` column and a header that says `spent` is our estimate of `orch`'s
  runs and `account` can include spending outside `orch`. The warning at 80% (`API spend:` in `orch status`) and the 💡
  events are unchanged. The currency is the one the provider reports (`$`, `¥` for CNY), never converted.
- **When it is fetched**: `orch balance` always; `orch status` and `orch spend show` when the figure is older than 10
  minutes; the end of every `orch run` for its scope; and SessionStart, which starts a detached `orch balance --quiet`
  instead of waiting. Every request has a 5-second timeout. A failure never fails a run, a status or a hook: the last
  amount stays in `~/.orchestra/balances.json` with the error beside it and shows as age. The status line only reads
  that file: no request, no process. `ORCH_BALANCE=off` turns every request off; `ORCH_DEEPSEEK_BALANCE_URL` points
  the DeepSeek request elsewhere (tests).
- The key is read the way a run reads it (environment, then `secrets.env`), sent only as the bearer token, and appears
  in no message, no `--json`, no cache. A rejected key (401) names its variable. Spend limits work as before.

## 0.18.4

- **No five-hour TIGHT from a few minutes of data**: a projection of the five-hour window now needs at least 60
  minutes of the window behind it, for Claude and for Codex. Seen for real: Claude "TIGHT" at 5% used, 30 minutes in,
  from one heavy step projected over hours (gone minutes later), and Codex "TIGHT" at 15% used a few minutes after its
  reset, because the average of a young window was scaled up to the whole five hours. Before the hour, a used share
  that has reached the reserve is still TIGHT at once; anything else shows no mode. SURPLUS reads the same pace, so it
  cannot appear in that first hour either.
- **The recent pace needs a longer baseline**: the Claude pace of all sessions is measured from a sample 30–60 minutes
  old (it was 15–60), so it covers at least 30 minutes.
- **A young week no longer blocks SURPLUS**: at week 5%, nine hours after a reset, "98% projected" held back SURPLUS
  while TIGHT already ignored that projection for its first 24 hours. Now neither uses it. A used share over the
  reserve still counts at once.

## 0.18.3

Fixes from the first CI run. No change in how the plugin behaves.

- The portability guard took CI's own placeholder e-mail for a local identity and flagged the workflow that sets it.
- The self-test compared paths under a Windows short name (`RUNNER~1`) with the long form `orch` reports.
- For contributors: the portability guard also stops private names, read at run time from `~/.orchestra`, and a new
  `pre-push` hook checks every commit a push would send, messages and annotated tags included.

## 0.18.2

- **SURPLUS and a project's own key**: with `prefer for` on the key profile active in the directory (say
  `deepseek@client`) and budget on that key, that provider goes first for those task types, ahead of Claude, also in a
  SURPLUS. The status line used to say `surplus: Claude first` there, and `orch status`, the `💡` event and the skill
  "give subtasks to Claude subagents rather than to API-billed executors". Now the status line says `surplus`, and the
  line and the event add ", except the task types preferred for DeepSeek@client (tests, docs)". When the key is
  exhausted, the profile's `fallback` takes over and the text is as before unless the fallback has a `prefer for`
  of its own. With no such profile nothing changes. `SKILL.md` section 1 and `reference/budget.md` say the same.
- **A fallback shows on the status line**: while a provider's active profile is a fallback, the spend part of the
  status line says `DeepSeek@personal (fallback: DeepSeek@client at its limit)` (or `exhausted`, `disabled`), whatever
  the fallback's own spend is; its `$spent/$limit` follows from 80%. With no session tokens yet the note stands on a
  line of its own. Before, the exhausted key's `$10.50/$10` just vanished from the line.
- **Codex's model**: the status line named `codex-auto-review`, the model of Codex's internal auto-review step, which
  also writes `turn_context` events. It is ignored: the last real model of the tail is shown, else just `Codex`. An
  entry that older versions saved with that model counts as no model, and a re-scan drops it.

## 0.18.1

- **A fast status line**: it went blank in busy sessions although the command works, because Claude Code runs it on
  every update and a slow run gets replaced by the next one. A run now starts no process, rewrites no large file and
  loads only what it needs.
- **No `git`**: the project root comes from looking upward for `.git` (a folder, or a file in a linked worktree or a
  submodule), for every command, so the status line and `orch run` always agree on a project's profiles. Only
  `--then`, the operator's own command, still starts a process.
- **One small file per session**: `~/.orchestra/session_tokens/<session>.json` replaces the shared
  `session_tokens.json`, so a refresh leaves other sessions' data alone. It is saved at most once per 30 seconds; in
  between a refresh parses from the saved offset and shows the result without saving it. A backlog over 8 MB (a long
  transcript seen for the first time) is parsed in steps, each saved at once, so runs that get killed still get
  through it. A running session continues from its entry in the old file, which goes once it is a day old.
- **Bounded ids**: a file keeps the ids of its newest 100 messages, none once it has not grown for 10 minutes. In this
  project's transcripts every one of 1956 re-sent lines was adjacent to its first copy, at most 87 seconds later. A
  copy that comes after its id was dropped is recognized by its timestamp, older than the newest id dropped (or that
  very message) and is skipped. A copy with a new timestamp would count again; none was seen.
- **Imports**: `argparse`, `shutil`, `subprocess`, `tempfile`, `platform`, `random`, `shlex`, `signal` and others are
  imported where they are used, and a plain `orch statusline` does not build the argument parser. `write_json` no
  longer needs `tempfile`.
- **A busy lock costs nothing**: the status line does not wait for a lock, and prints what is cached. Readers of
  `~/.orchestra` state take no lock unless a file is corrupt. A part that fails costs only that part, not the whole
  line. Each file is opened once per run until it is written or a lock is taken.
- **The Codex scan keeps to its throttle**: a scan that found nothing, or a run killed mid-scan, made the next update
  scan the rollouts again. Now the start of a scan is recorded, which also limits all sessions together to one scan a
  minute per account, and the scan runs outside the lock.
- `*.tmp` files left by killed writes and the files of quiet sessions go after a day.

## 0.18.0

- **A fallback profile**: `orch profile set <provider> <name> --fallback <profile>` (`--fallback none` clears it). While
  the profile is exhausted, every place that resolves a provider's profile for a directory gets the fallback instead:
  its key, models, limits, `use_for`, `prefer_for` and `rules`. So a project's priorities, which exist only to spend
  that project's key, disappear with the key and return with it, with no command and no reading of `rules` by the
  session. Runs, `orch status`, `orch profile show`, SessionStart, the spend scopes and the ledger's `label` all follow,
  because they all resolve the profile. Before, this was a paragraph in `rules` plus `--profile` on each run, and a
  run on an empty key just got exit 75.
  - *Exhausted* means the profile's spend scope is at its limit under mode `stop` or `evaluate` (`continue` never
    is), or an availability entry on the profile's own key (`deepseek@work`) is `exhausted` or `disabled`, such as the
    one `orch run` records when a provider reports an empty balance (402). `low`, an entry on the whole provider or on
    one model, a rate limit (the timed entry `orch run` records on a 429), and an unreadable `spend_limits.json` or
    `profiles.json` are not exhaustion: the project stays on its profile and the run refuses as before.
  - A Claude session's own thread keeps billing to the key in its `apiKeyHelper`, which names the bound profile, so
    its status and token counter stay on that account while `orch run claude` moves to the fallback.
  - The target must be another profile of the same provider (or the built-in `default`); one level only, a target's
    own `fallback` is not followed; a target deleted later means no fallback, and `orch profile show` says so.
  - `--profile <name>` on a run is the operator's direct request and bypasses it: an exhausted profile still refuses
    (exit 75), and the refusal says which fallback takes over without the flag. A session-wide choice
    (`ORCH_PROFILES`, `orch launch --use`) follows the fallback like a binding.
  - `orch profile show` and `orch status` print `personal (fallback: client is at its limit)` while it applies, and the
    configured profile shows `fallback: personal` when it does not. A 💡 event fires once when a project moves to its
    fallback and once when it returns.


## 0.17.0

- **The status line counts tokens per account**: `Session in/out:` keyed each run by its provider, so `DeepSeek@client`
  and `DeepSeek@personal` came out as one `DeepSeek` figure. It now has one counter per profile label (`Codex`,
  `Codex@work`, `DeepSeek@client`, a subscription login next to API keys), for every provider, never a sum over a
  provider's accounts. A run record without a label falls back to its provider. The session's own Claude thread counts
  under its key profile's label when it bills to a key, else as `Claude`, together with `orch run claude` on the same
  default login. Within a provider the plain account comes first, then the labels alphabetically. The cache
  `session_tokens.json` marks the new format: an entry without the mark restarts its ledger part from the start, so
  old sessions get correct labels, and malformed cache entries or ledger lines no longer blank the line. `orch usage`
  and the ledger format are unchanged.
- **Executors are told not to wrap commands**: the executor role says to run an allowed command on its own, without
  `cd`, `&&`, `;` or pipes around it. A permission rule such as `Bash(node scripts/test.mjs:*)` does not match
  `cd <dir> && node scripts/test.mjs; echo $?`, so an executor that wrapped its test run was denied and ended PARTIAL.
  The line is general; Codex runs under its own sandbox and has no such rules, so for it the line is only harmless.

## 0.16.0

- **Subscriptions before API keys**: among the slots that suit a task, the orchestrator now takes subscription slots
  before API-billed ones (DeepSeek, any profile with a key), since what stays unused at a reset is lost and a balance
  is money. A subscription that is TIGHT or low goes after them. Before, the cheapest slot won whatever its billing, so
  DeepSeek could take work while a subscription had plenty left. Suitability still comes first, and `prefer for` and
  required cross-review outrank this order. In a SURPLUS, Claude also goes ahead of Codex on a tie.

## 0.15.1

- **A flat day no longer trips the weekly TIGHT alarm**: once the last-changed sample ages out of the 24-hour recent
  window, the weekly projection fell back to the week's average — so after an idle day a 70%-used week with the reset
  two days away projected ~98% and went TIGHT again, the exact false alarm 0.14.0 removed. When no sample qualifies,
  `week_base_sample` now takes the newest older sample with the same reset: if its `used` equals the current one, the
  recent pace is zero and the basis reads `the last 24 h` instead of the week's average.
- **`worker_env` no longer drops declared keys while leaking others**: a declared secret that isn't
  `# orch-secrets-explicit` again takes its value from the real environment ("real environment wins"), so an adapter
  declaring `# orch-secrets: OPENAI_API_KEY` with the key only in the shell keeps it. Every variable named as some
  profile's `key` and every `ANTHROPIC_*` ending in `_API_KEY` or `_AUTH_TOKEN` is now dropped from every worker
  unless this run's profile or adapter supplies that name. A Claude worker on a login profile therefore no longer sees
  `ANTHROPIC_AUTH_TOKEN` — someone authenticating through a gateway needs a profile key.
- **A BOM no longer silently drops a project's deny rules**: `settings_deny` reads with `utf-8-sig` (PowerShell 5
  writes such files), and when a settings file exists but can't be parsed the worker names it instead of continuing as
  if there were no deny rules.
- **A transient read error on `spend_limits.json` no longer refuses a run**: `load_spend_limits` retries a
  `PermissionError` the way `_read_json` already did (they share the same helper), so a parallel `orch spend` or
  `ensure_baseline` no longer fails another run or a Claude key fetch on Windows.
- **`orch spend limit <provider>@default` is refused** unless a profile named `default` really exists; the built-in
  profile's label is just the provider, so the limit used to add a second row that silently did nothing.
- **A `.orchestra` symlink no longer breaks handoff paths**: `meta_base` uses path arithmetic instead of `.resolve()`,
  so it still maps `meta.json` to the project (not the symlink target), and `all_metas` computes the base once per
  load instead of resolving every file.
- **The surplus gate uses the effective weekly reserve**, so a 95% weekly projection close to the reset no longer
  blocks surplus mode that is about to expire.
- **A corrupt usage file no longer loses a run's ledger line**: the post-run usage read and cost are guarded — a
  corrupt `usage_live.json` or bad price data keeps whatever tokens were read, prices them at 0, and notes
  "cost not priced" on the run's output line instead of raising before `ledger_append`. A `Ctrl-C` during the mid-run
  spend poll now stops the run rather than escaping the handler.
- The settings guide now gives the full pair for budget thresholds (`orch profile set …` **and**
  `orch profile use …`), and its "what is not a setting" line says a worker receives only the key its own profile
  names.

## 0.15.0

- **A settings guide, so any project's session can discuss the plugin's settings** (`orch guide settings`): one
  place that says what can be configured, where it is stored and what it reaches, starting with the split between
  what is scoped to this project and what is personal (`~/.orchestra/`). It maps each topic — executor profiles,
  API keys, spend limits, subscription budgets, availability, the registry, the status line — to its command and
  points to the deeper guides instead of repeating them, and ends with how a project's own process takes precedence.
- **The `orchestrate` skill now loads for configuration and spend-limit questions**: its `description` names "how to
  configure the plugin" and "spend limits", the guide list includes `settings`, and the profiles section points
  setup questions to `orch guide settings`. The two places that still called a spend limit "monthly" now say what it
  is — a manual counter for a prepaid key, not a monthly one.
- **`/orchestra:profile` points broader setup questions at the settings guide**.
- The self-test covers the new guide: it is served as a topic, names `secrets.env` and `orch registry show`, and the
  skill's description names configuration.

## 0.14.0

- **The weekly TIGHT alarm no longer fires on a stale burst**: the weekly projection used to be the whole week's
  linear average, so yesterday's heavy use counted as if it were still going on, and the reserve was a flat 10% of
  the week right up to the reset. `orch` now keeps a `week_history` series (one sample per 15 minutes, kept 72 h)
  for both Claude and Codex and projects the week from the recent pace — the earliest sample from the last 24 h with
  the same reset and at least 6 h before the measurement — falling back to the window average while there is no such
  sample. The weekly reserve also shrinks with the time left to the reset (`reserve × remaining / week`, floored at
  1 point), so a nearly-finished week does not keep unused quota behind a now-pointless margin. The TIGHT line shows
  which basis the projection used and the effective reserve in place of the flat one (`reserve 2% (10% at the start
  of the week)`); the compact status line texts are unchanged. The five-hour window keeps its existing pace and flat
  reserve.

## 0.13.0

- **A broken `spend_limits.json` now refuses runs instead of letting them through**: a corrupt limits file made a
  manual scope look like it had spent nothing (its baseline was lost, so `current_spend` returned $0 and the run
  proceeded). `orch run`, `orch launch` and `orch key` now name the broken file and refuse when they cannot check
  the limit — fail-closed, like a broken `profiles.json`. Reads (`orch spend`) still show the defaults.
- **Interrupted and failed runs are logged, not dropped**: a run killed by a signal or `Ctrl-C` no longer exits
  without a ledger line — its partial usage is recorded (and its cost counted against the limit). The token usage of
  every run now prefers the adapter's `usage.json` and falls back to `usage_live.json`, so a failed run keeps the
  tokens it reported before failing instead of logging $0.
- **One spend count per lead session**: a `SessionEnd` snapshot is cumulative, and the same session could be logged
  more than once, so a lead's tokens were summed twice. The spend cache now keys session records by session id and
  keeps only the last snapshot (cache format 3, which also clears any previously double-counted totals).
- **A mid-run spend poll can no longer crash the run**: a half-written `usage_live.json` or an unreadable Codex
  rollout used to raise out of the poll loop, killing `orch run` without a ledger line. The poll now skips one round
  on a read error, the adapter writes `usage_live.json` atomically, and the process tree is reaped in a `finally`.
- **The operator's API key no longer leaks into workers**: `worker_env` now strips `ANTHROPIC_API_KEY`,
  `ANTHROPIC_AUTH_TOKEN`, `CODEX_API_KEY` and `OPENAI_API_KEY`, so a login-profile worker can't silently switch to
  API billing on the operator's key. A profile's own key still reaches the worker through its declared secret.
- **`orch spend` scope handling**: scopes are lowercased (`orch spend limit DEEPSEEK 5` now means `deepseek`);
  `orch spend limit <provider>@<profile>` refuses a profile that doesn't exist; and `orch spend reset … --project`
  refuses a project that has no limit of its own instead of writing a baseline that would never be read.
- **`--profile` is honoured by every part of a run**: `orch run codex --profile work` now reads mid-run spend and
  refreshes the account limits from `work`'s `--home`, and the Claude consumer / API-billing checks use the resolved
  profile instead of re-resolving the default.
- **Limits reject `nan`/`inf`** instead of accepting a non-finite dollar amount.
- **The spend cache persists its byte offset** even when new ledger bytes contain no API-billed records, so it no
  longer re-reads them on every check.
- **Model names display correctly**: `deepseek-v4-pro[1m]` now shows as *DeepSeek V4 Pro*, and an unknown model
  version such as `claude-opus-6-0` stays as-is instead of collapsing to *Claude*.
- **Headless workers don't read secret files by accident**: the DeepSeek and Claude adapters deny `.env` and `.env.*`
  (`.env.example` too, since a deny outranks an allow; a tracked one reads with `git show HEAD:.env.example`) and
  Bash searches that print ignored files (`grep`, `rg`, `git grep --no-index`), and forward the target project's
  `permissions.deny` Read and Bash rules, which `--setting-sources user` would otherwise skip. Checked against the
  real CLI. It stops accidents, not intent: `cat .en*` still gets through, and Codex has no such rule.
- **Codex 401 wording matches the profile**: a 401 on a `codex login` account now says "log in again" instead of
  blaming an API key, and the auth detector no longer matches a bare `401` in unrelated output.

## 0.12.0

- **Manual tasks survive a moved project folder and a Windows↔WSL switch**: `meta.json` no longer stores
  absolute paths. `workdir`, `task_path` and `result_path` are written relative to the project root (forward
  slashes), and a worktree task keeps its `../Project.wt/<id>` sibling path; only a path with no relative form
  (a different drive on Windows, or one written by the other OS) stays absolute. In memory the same fields are
  still absolute native paths — one conversion on load and one on save — so the board, the handoff card and
  `orch handoff` output keep printing a full path for the current environment. The base is taken from where
  `meta.json` lives, so the same commands work from a subdirectory. Old metas with absolute paths still load;
  one under the current root becomes relative on the next save, one that isn't is left alone. `workdir_win` is
  no longer stored — it is derived from the resolved workdir for display.

## 0.11.0

- **One status line format for every provider**: Claude and Codex build their status-line part with the same
  `provider_line` helper — `name · 5h N% → HH:MM · week N% · [N session(s)] · mode · stale: age`. The compact mode
  text is identical on both (`tight: 5h`, `tight: week N% projected`, `tight: week over reserve`; Claude also
  `surplus: Claude first`), and both mark a measurement older than 20 minutes as `stale:`. The third line now reads
  `Session in/out:`.
- **Official names in all output**: ids are mapped to their display names (claude → Claude, codex → Codex,
  deepseek → DeepSeek, gemini → Gemini, antigravity → Antigravity, gpt-6.1-terra → GPT-6.1 Terra, deepseek-v4-pro →
  DeepSeek V4 Pro, …; unknown ids stay as-is) in the status line, `orch status` (including the profile table),
  the `orch run` header, `orch usage` tables and totals, `orch doctor`, spend surfaces and event/prose text. Raw
  ids are kept in suggested commands, `--json`, the ledger and profile/cache files. The Codex status line now names
  the model of the last `turn_context` event in the same rollout file that gave the limits (kept when it scrolls out
  of the tail).
- **Session count on the Claude line**: the Claude status line always shows `N session(s)` (including `1 session`),
  describing Claude Code sessions with this plugin active in the last 15 minutes. A headless `sdk-*` entrypoint
  no longer registers as a consumer.
- **`orch spend limit … --project PATH`** can set another project's own limit from a different directory; that
  project shows the limit while the current one keeps its default.

## 0.10.0

- **Spend limits for API-billed executors**: `orch spend` caps how much DeepSeek (always) and Codex/Claude on a key
  profile may spend — default $10, per scope (a profile label), with a global counter and a separate counter per
  project that sets its own limit. `stop` refuses a new run at the limit and kills a running one that crosses it;
  `evaluate` (the executor default) refuses at the start but lets a running one finish until the limit plus an
  overrun (default 20%); `continue` (the lead default) only warns. `--force` does not bypass it, like profile
  `max_open`. A refused or killed run exits 75 (`SPEND_LIMIT`); a killed run logs the partial usage it spent.
- **Two kinds of limit**: a profile with an API key (prepaid — DeepSeek, Codex/Claude/Gemini on a key) has a
  **manual** counter that never rolls over; it stays blocked until the operator tops up and `orch spend reset
  <scope> [--limit N]` (the reset can also raise the limit). Everything else API-billed has a **monthly** counter
  that clears on the 1st. `--reset month|manual` overrides the default per scope; `--project [PATH]` sets a
  project's own counter; `orch spend limit default 20` sets the fallback.
- **Lead spend**: the orchestrator itself on a key is governed by a separate lead mode — `orch launch` refuses at the
  limit under `stop`/`evaluate`, and `orch key` (the apiKeyHelper) refuses past the threshold, which fails a Claude
  session's requests. A DeepSeek lead has no per-request hook, so only `orch launch` refuses at the start.
- **Live cost during a run**: headless adapters (DeepSeek, Claude) write `usage_live.json` per message; Codex's
  mid-run usage is read from its rollout `token_count` (best-effort). `orch run` polls every ~15 s and stops the
  whole process tree at the limit.
- **Counting**: spend is estimated from the usage ledger (tokens × `registry/prices.json`, overridden by a personal
  `~/.orchestra/prices.json`). The cost is frozen into each run's ledger entry as `cost_usd` (with the price
  `as_of`), so later price changes don't rewrite history; entries without it are priced when read. Counters are
  cached incrementally in `~/.orchestra/spend_cache.json` and restart on a shrunken ledger; a reset takes effect
  at once. Ledger entries and baselines carry microseconds, so a run that ended just before a reset stays out of the
  new count. `prices.json` now holds dated entries (promotions that end) and DeepSeek peak windows — the peak rate
  applies 01:00–04:00 and 06:00–10:00 UTC Mon–Fri and is halved otherwise. `orch spend` warns when a provider's
  prices are older than 30 days.
- **Surfaces**: `orch status` shows a line at ≥ 80%, the status line's `session in/out:` gains `deepseek $8.10/$10`,
  and a `💡` event fires once per counter period (per month or per baseline) at 80% and 100%. New guide section
  `orch guide spend`.

## 0.9.0

- **Codex on an API key**: `orch profile set codex <name> --key VAR` now works like DeepSeek — the profile's key is
  supplied to `codex exec` as `CODEX_API_KEY`. Only an explicit profile `key` turns the key on: a stray
  `CODEX_API_KEY=` line in `secrets.env` never switches a login profile to API billing (`# orch-secrets-explicit`).
  A key profile is API-billed: `orch status` shows no `Codex subscription:` line, no TIGHT, no `💡` event, and the
  status line shows no Codex limits, whatever the session logs hold. A rejected key (401) names the profile and
  exits 1 (no quota block); an exhausted balance still exits 75 via the existing limit detection.
- **Claude executor on an API key**: `orch run claude` on a key profile (and its `--key`) now treats the key as
  explicit-only, shows it as API-billed, and a 401 names the profile's key. Claude worker runs on a key project no
  longer count as subscription consumers.
- **The session itself on an API key**: `orch profile use claude <profile>` with a key profile writes Claude Code's
  `apiKeyHelper` into the project's `.claude/settings.local.json` (`--default` → user `settings.json` under
  `CLAUDE_CONFIG_DIR`), so the session and its subagents bill to that key. The helper runs the hidden
  `orch key claude@<profile>` (prints only the key; refuses inside a worker or a non-Claude lead). Switching to a
  login profile / `inherit` / `off` removes the helper only when orch wrote it; a broken settings file is refused;
  writes are atomic and locked. `--path` binds the profile for `orch run claude` only and says so.
- **Budget on a key**: a project whose Claude profile has a key bills to it, not the subscription — no SURPLUS/TIGHT,
  `orch status` says it bills to the key, the status line shows no subscription percentages from the shared snapshot,
  and the session does not write its numbers into that snapshot.

## 0.8.0

- **Codex limits in routing**: `orch status` reads the Codex account's rate limits from its session logs
  (`$CODEX_HOME/sessions/…/rollout-*.jsonl`, parsed defensively — the format is undocumented) and shows a
  `Codex subscription: 5-hour window … week …` line next to the Claude one, with `TIGHT: treat Codex as low`
  when a window or its projection reaches the reserve. The mode is announced as a `💡` event on change, like the
  Claude budget. No line when there is no current snapshot or the `codex` profile is `off`.
- **Status line**: two more lines, each left out when it has no data. The Codex limits, and `session in/out:` with
  the current session's cumulative tokens per provider (claude from the transcript, codex/deepseek from the usage
  ledger), in compact `k`/`M` form and without cache reads, agreeing with `orch usage`. Reads are incremental and
  cached per session. With `--then`, your own line stays first and these lines still follow.
- **Rounding**: percentages in the status line and `Claude subscription:` line are rounded to the nearest
  integer instead of truncated.
- **Worker write scope**: the write permission of DeepSeek and Claude executors no longer shrinks after they
  `cd` to another directory.

## 0.7.0

- **Recovery**: corrupt rebuildable state is preserved before reset; damaged task records are skipped in reports,
  and unreadable availability is ignored for reads but protected from writes. Stale assignment claims return
  offered tasks to the pool; failed or stale direct assignments are cancelled and archived.
- **Reclaimed tasks**: the first status line determines the outcome even after a preamble; PARTIAL and BLOCKED
  keep the slot busy until explicitly marked done.
- **Shared state**: unique atomic-write temp files with Windows sharing-violation retries; reentrant OS locks,
  bounded CLI waits and quiet short hook/status-line waits. Manual IDs, capacity, transitions, notifications,
  pool checks, sessions, budget snapshots, quota and profile updates are serialized. Take claims ownership
  before worktree creation outside the lock and rolls back on failure; lost/corrupt counters cannot reuse IDs.
- **Lead and worker rules**: launch session choices govern the lead and Claude lane; explicit profiles still
  win. Every handoff subcommand refuses inside a worker. Non-Claude leads drop the OAuth token too; the lead
  documentation clarifies that credential hygiene does not sandbox the operator's tools or config directory.
- **Claude budget**: independent measurement times anchor average/recent pace and projections. Five-hour numbers
  older than 20 minutes cannot enable SURPLUS and show their age. Weekly usage or a projection after day one
  raises TIGHT, including without five-hour numbers; obsolete reserve clock times are suppressed.
- **Manual lane**: profile capacity cannot be bypassed with force; wait-any reports an existing unreported final
  result once. Inferred STARTED? activity gets the overdue warning; fast checks still avoid workdir scans.
- **Run outcomes**: BLOCKED/PARTIAL reports retain their status in headers and usage (exit 0); Codex model
  capacity produces exit 75 and a model-only ten-minute block. Registry notes explain native Windows sandbox
  temp-directory access and the scratch-directory remedy.
- **Self-test**: fail-safe setup aborts before running checks in the wrong directory; optional ORCH_TEST_TIMING
  reports per-check time; literal patterns match without grep. Added real process races and regression checks
  for state failure/rollback, profile precedence, worker guards, budget freshness, weekly limits and run outcomes.

## 0.6.0

- **Budget reserve**: a share of the Claude window (default 10%) and of the week (10%) is kept for other sessions
  and as a safety margin — profile `claude`: `--opt reserve=N`, `week_reserve=N`. TIGHT now means "reaches the
  reserve before the reset", SURPLUS counts only what would be left beyond it.
- **All instances in the forecast**: the pace is the higher of the window average and the last 15–60 minutes of
  samples, which every session's `orch statusline` adds to a shared history — so the projection follows every
  instance consuming right now. Active orchestrator sessions and running Claude executors are tracked in
  `~/.orchestra/sessions.json`; a surplus is split between the active sessions; `orch budget` lists them.

## 0.5.0 — first public release

- **DeepSeek as the lead**: `orch launch deepseek` starts Claude Code with DeepSeek as the orchestrator; `--no-claude`
  keeps Claude models out of the session entirely; `--use PROVIDER=PROFILE` picks profiles for the session.
- **Claude budget mode**: `orch statusline` records the subscription usage Claude Code reports; when the 5-hour
  window would expire largely unused (a surplus), the orchestrator gives Claude what would go to API-billed
  executors, and when it would run out early (tight) it conserves Claude (`orch budget`, profile `surplus=N|off`).
- **Claude executor** (`orch run claude`): headless Claude Code on your own Claude login — the Claude lane of a
  non-Claude lead; `orch profile use claude off` turns Claude workers off.
- **Manual pool checks**: every 5 minutes without a take from the pool (`operator.pool_check_min`) the
  orchestrator reclaims every task no longer worth waiting for, or else just the next one — one at a time
  (`orch handoff reclaim --next`, `orch run --handoff`); `orch handoff wait --any` wakes it up for the checks.
  Replaces the 45-minute per-task timeout.
- Marketplace renamed `orchestra-local` → `orchestra`; `install.sh` migrates an existing installation.
- Everything in English; MIT license; CI on Ubuntu and Windows.

## 0.4.0

- Codex CLI and DeepSeek executors (isolated workers with a role brief), WSL and native Windows.
- Executor profiles: keys and accounts, models, effort ceiling, write ban, rules, project and directory bindings.
- The manual task pool for Antigravity and similar agents, the `.orchestra/MANUAL.md` board, the always-on
  Antigravity rule in the task's worktree.
- Per-session usage log (`orch usage`), project rules for every executor, `orch guide`, `orch footprint`,
  `uninstall.sh`.
