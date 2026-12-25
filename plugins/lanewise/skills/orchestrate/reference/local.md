# Local lane: models on this machine (Ollama, LM Studio)

For two kinds of work:

- content that must not leave the machine (a client's data, logs with secrets): summarize, classify, extract, search,
  and simple private tasks that need tools;
- simple work (difficulty ≤ 2) at no cost, chiefly when the paid lanes are TIGHT or low.

Not for: reviews, design, cross-module changes, difficulty above 2. A run is one of two kinds:

| Run | What happens |
|---|---|
| `--mode analysis` with `--input` | one request with the prompt and the text of the given files, one answer: no tools, no writes |
| `--mode analysis` without `--input`, or `--mode write --cd <folder>` | an **agent run**: a headless Claude Code on the local model, which reads (and, with write, changes) the folder itself ([Agent runs](#agent-runs)) |

## Setup

1. `orch local scan` — the backends found, their installed models and whether each fits in memory now
   (`GPU`, `GPU+RAM`, `no`, at a 16k context). `--start` also lists the models of a server that is down (it starts it
   for the scan and stops it); `--json` for data. Ollama's cloud models are listed as `cloud — never used`.
2. `orch profile set local <name> --opt small=ollama:<id> --opt medium=lmstudio:<id>`
3. `orch profile use local <name> --default`

Without `small` or `medium` the lane is unavailable. Other profile fields (`--opt FIELD=VALUE`):

| Field | Default | Meaning |
|---|---|---|
| `max_ctx` | 32768 | single requests: the largest context one may ask for |
| `max_output` | 4096 | the room for the answer (and for thinking); in an agent run, for each of its answers |
| `ram_reserve_gb` | 6 | RAM left to everything else |
| `ollama_url` | `OLLAMA_HOST`, else `http://127.0.0.1:11434` | loopback addresses only |
| `lmstudio_url` | the port `lms server status` reports, else 1234 | loopback addresses only |
| `ollama_models` | `OLLAMA_MODELS`, else the Ollama app's "Model location" | the model folder of an `ollama serve` orch starts |
| `rules` | off | `yes`: also send the executor role and the project rules with a single request (large for a small model; an agent run always has them) |
| `agent_ctx` | 32768 | agent runs: the context the model gets, 8192 or more. A generic default: what fits depends on your model and memory |
| `agent_tools` | the mode's tools | agent runs: a comma list that narrows them (`Bash,Read,Edit,Write,Grep,Glob`) |
| `agent_full_prompt` | no | agent runs: `yes` drops `--bare`, so Claude Code sends its full system prompt and tools' descriptions |
| `agent_turn_timeout` | 900 | agent runs: seconds one request to the model may take, 300–1800 (the range Claude Code takes for a stream's idle time; the whole run is bounded by `--timeout`) |
| `lead_ctx` | 65536 | a local lead (`orch launch local`): the context its model gets; it must hold the lead's prompt, an answer and room to work ([A local lead](#a-local-lead-orch-launch-local)) |

## Running a single request

    orch run local --model small --effort low --mode analysis --input <path> [--input <glob>] --prompt-file F

- `--model`: `small`, `medium`, `ollama:<id>` or `lmstudio:<id>`.
- `--input`: a file or a glob, relative to `--cd`; every file the model needs, since it can open none itself.
- `--effort`: `low` turns thinking off (or takes the lowest level), `medium` and `high` set it.
- The context is a deliberately high estimate of the input (characters / 2.5) plus `max_output`, in steps of 4096, at
  least 8192. An input that does not fit the model's maximum or `max_ctx` ends the run (exit 1) with the numbers: split
  it, or raise `max_ctx`. Nothing is truncated: Ollama gets `truncate: false`, and after the answer the server's own
  count is checked (LM Studio: input tokens + `max_output` against the context it ran in; Ollama: `prompt_eval_count`
  against `num_ctx`): over it, the run fails (exit 1, "the input may have been cut") and the answer is not kept.

## Agent runs

    orch run local --model medium --mode write --cd <worktree> [--allow 'Bash(<command>:*)'] [--private] --prompt-file F
    orch run local --model medium --mode analysis --prompt-file F        # read-only: no --input

For small, well-described tasks that need tools: a small edit, a rename, running a test and fixing an obvious bug.
Check the result yourself (diff, tests), as for any executor. `--mode write` needs `--cd`; use a worktree. `--input`
is for single requests only: name the files in the prompt.

**What runs.** `claude -p` (the Claude Code CLI must be installed; no Anthropic account or key is used), pointed at the
server's Anthropic-compatible `/v1/messages` (LM Studio 0.4.1 or newer, Ollama 0.14 or newer; older: exit 75):

- its own config folder `~/.lanewise/workers/local-<platform>` (a private run: inside its run folder, removed after it),
  no operator settings, plugins, hooks, MCP servers, sessions or auto-memory; no settings of the project
  (`--setting-sources user`); the executor role and the project rules in the appended system prompt;
- `--bare` by default: Claude Code's short system prompt and its shell and file tools only;
- tools and permissions as the other headless executors: `--permission-mode dontAsk`, reads inside the folder, git
  reads, `--allow` rules, `Edit`/`Write` only inside `--cd`; no `WebFetch` or `WebSearch` (an `--allow` rule that asks
  for one is refused);
- none of your `ANTHROPIC_*` or `CLAUDE_*` variables: every model variable names the local model, the window is
  `agent_ctx`, and one file read or command output is capped to a part of it; a failing request is retried twice
  (`CLAUDE_CODE_MAX_RETRIES=2`), not for minutes.
- Before the server is touched, the prompt, the role, the project rules and Claude Code's own prompt and tools (taken as
  ≈2k tokens with `--bare`, ≈14k with the full prompt) plus `max_output` must fit `agent_ctx`, else exit 1.
- **Managed settings.** An organization's managed Claude Code settings outrank all of this. Before an agent run the
  adapter reads them where Claude Code does: `managed-settings.json`, `managed-settings.d/*.json` and `managed-mcp.json`
  in `C:\Program Files\ClaudeCode\`, `/Library/Application Support/ClaudeCode/` or `/etc/claude-code/`, the
  `Settings` value of `HKLM` and `HKCU\SOFTWARE\Policies\ClaudeCode` on Windows, the managed preferences
  `com.anthropic.claudecode` on macOS (on WSL, a Windows policy it inherits is not read). If one sets `env` (beyond switching Claude Code's
  traffic off), a credential or header helper (`apiKeyHelper`, `awsAuthRefresh`, `awsCredentialExport`,
  `gcpAuthRefresh`, `customHeadersHelper`, `otelHeadersHelper`), `policyHelper`, `processWrapper`, `hooks`, login or
  provider keys (`forceLoginMethod`, `forceLoginGatewayUrl`, `inferenceIdpOidc`, `modelOverrides`), MCP servers, or
  `permissions` that add to the run's own (`allow`, `additionalDirectories`, a `defaultMode` that does), or cannot be
  read, a private run is refused (exit 75, naming the file or key, never its values) and any other run gets a warning in
  its log. Server-managed settings need a Claude login or key, which the run does not have.

**The context** is made sure of before Claude Code starts, else the run is refused (exit 75):

- LM Studio: a loaded instance with at least `agent_ctx`, or one the run loads with it (and unloads afterwards). A model
  whose maximum is below `agent_ctx`, or a load that gets less, is exit 75.
- Ollama: the endpoint takes no context per request, so a request gets the server's default (or the model's Modelfile
  `num_ctx`). A server orch starts gets `OLLAMA_CONTEXT_LENGTH=agent_ctx`. For a server that is already up the model is
  loaded with no options and `/api/ps` must then report at least `agent_ctx`: set `OLLAMA_CONTEXT_LENGTH` for that
  server, give the model a Modelfile with `PARAMETER num_ctx`, or quit the server so that orch starts its own. Memory is
  checked for the larger of `agent_ctx` and the Modelfile's `num_ctx`; a load that reports a context more than 1/16
  above that goes ahead only while the RAM reserve is still free, else it is unloaded and refused (raise `agent_ctx` to
  it only if it fits). A model someone else loaded is never
  reloaded: it is used when its context is at least `agent_ctx`, else the run is refused.
- During the run, a request whose input tokens plus `max_output` reach the loaded context may have been cut by the
  server: the run's note and its answer say so, and a report of `DONE` becomes `PARTIAL`. The same when Ollama has loaded
  the model again with less than `agent_ctx` by the end of the run (one that someone else loaded with its own context gets
  the server's default then).

**Choosing a model and settings** (what worked and failed in trials; yours may differ, so test with a toy task):

- Tool use is what matters: check the model's card for tool-use support (`orch local scan` shows what the server
  reports). A model without it writes its tool call as text; such a run fails and says so.
- Small models need the default `--bare` and few tools (`agent_tools`); the full prompt is many times longer and can
  bury the task.
- A model whose chat template allows a system message only at the start fails with the full prompt (the server answers
  500).
- Give it enough context: a too small window is cut silently by some servers, or forces constant compaction.
- A list in `agent_tools` must fit every mode you use the profile in: a run whose mode lacks a listed tool (`Edit` in
  analysis) is refused, so keep separate profiles, or list only reading tools.

**Failures** end with exit 1 and a note saying what to try (a tool call written as text, a 500 from the chat template,
a conversation that outgrew the context); a refused or overloaded server is exit 75, `CAPACITY`, as elsewhere. Usage is
logged at $0 with the token counts the server reports (some report 0 output tokens).

**Traffic.** The run talks to the server on loopback. Claude Code's own background traffic is switched off
(`CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC`, `DISABLE_TELEMETRY`, `DISABLE_ERROR_REPORTING`, `DISABLE_AUTOUPDATER`,
`DISABLE_FEEDBACK_COMMAND`, `CLAUDE_CODE_DISABLE_FEEDBACK_SURVEY`, `CLAUDE_CODE_DISABLE_OFFICIAL_MARKETPLACE_AUTOINSTALL`),
and `HTTP_PROXY`/`HTTPS_PROXY` point to a closed local port with `NO_PROXY` for loopback, so anything left, and any
command the model runs that honours a proxy, fails instead of leaving the machine. That is not a sandbox: a command you
`--allow` that opens its own connection still can (an analysis run refuses a rule that names no command, such as `Bash`,
`Bash(*)` or `Bash(./*)`: name the commands), and managed settings are only checked as above. To check a run: while it
runs, list the connections of its processes (`netstat -ano` or `Get-NetTCPConnection` on
Windows, `ss -tnp` or `lsof -nP -i` elsewhere) and expect loopback only, or block outgoing traffic for the `claude` and
server programs at your firewall and look at its log.

## Private runs

Content the operator says must not leave the machine: do not read it, not even a part of it, to write the prompt —
name the files with `--input` and add `--private`. Private work that needs tools:
`orch run local --mode write --cd <worktree> --private`. In an agent run `--private` also keeps what the model read and
wrote out of the run's log (tool calls show the tool's name only); the raw stream (`stream.jsonl`) and Claude Code's
errors (`stderr.txt`) stay in the run folder, and so do its config folder and temporary files (`CLAUDE_CODE_TMPDIR`,
`TMPDIR`, `TMP`, `TEMP`), removed after the run (a run stopped on Windows, or killed, leaves these two there: delete
`claude-config` and `tmp` in its folder). Managed settings that could send requests away refuse it (above). What a write
run puts into files is in those files: do not read a diff that may hold private content.

- `orch` prints only the outcome line, the STATUS word the answer starts with, the token counts and the path of
  `output.md`. Do not read that file: it is for the operator. The answer goes into no log, message or summary.
- The run's folder (prompt, answer, log) is not in the project: `orch` keeps it in `~/.lanewise/lead/runs/<id>/`,
  wherever the run is started, and says so. That folder is a private path for every session but a private one, with
  or without a private path list ([A local lead](#a-local-lead-orch-launch-local), Its conversations), so the guard
  denies your `Read` of the answer and a command that names it, as it does for a file of the list. The run's title in
  the usage log is `--task`, else `private run`: never the prompt's first line.
- No other lane and no fallback: if the run cannot happen, wait or ask the operator.
- A cloud model is refused. On LM Studio a private run goes on only when the address it uses is the server `lms`
  manages (the port `lms server status` reports while it runs, or the one this run started) and `lms link status`
  clearly says LM Link is off (LM Link can serve a localhost request on another device): ask the operator for
  `lms link disable`. Anything unclear counts as not off.
- A failed private run says why in its own words only: no text from `lms` or from a server (which can repeat the
  request) reaches the note, the log or the output, and no message points to another lane.
- The inputs' paths and the prompt are yours and are not secret to this session: keep the content out of both.

## A local lead: `orch launch local`

A whole Claude Code session on a model on this machine, for work where what the operator says and what the session
reads must stay here. From a terminal in the project (`--window` opens one, also from a session):

    orch launch local [--model small|medium|ollama:<id>|lmstudio:<id>] [--window] [--dry-run] [-- <claude args>]

- **The model**: `--model`, else the profile's `medium`, else its `small`. The server must be up (`ollama serve` or
  the Ollama app; `lms server start`): it is not started for a lead, which would outlive the launch. Every check of a
  private agent run applies first: managed settings, cloud models, LM Link clearly off on the server `lms` manages,
  Ollama 0.14+ / LM Studio 0.4.1+, memory.
- **The context**: the model gets `lead_ctx` tokens (profile field, default 65536). A lead's prompt is large: Claude
  Code's full prompt and tools (≈14k tokens), the plugin's skill and lists, the project rules; with one answer
  (`max_output`) and 16k tokens to work it must fit `lead_ctx` and the model's maximum, else the launch is refused before
  anything loads (exit 75) with the figures and the setting to change (`orch profile set local <name> --opt
  lead_ctx=N`). Then the context is made sure of as for an agent run (`lead_ctx` in place of `agent_ctx`). A model that
  does not report tool use is named in a warning: a lead calls tools on almost every turn.
- **`--dry-run` and `--window`** run every check that needs no load, and load, unload and write nothing; the window's
  own launch loads. A launch itself first unloads what an earlier local run left loaded and noted, as every local run
  does (that memory is what its own check counts): a launch that is then refused has done that, and nothing else.
  On Ollama the context a request gets from a running server (its `OLLAMA_CONTEXT_LENGTH`) shows only in a load: the
  check says it is left to the launch, which refuses before the session starts if it is below `lead_ctx`.
- **Loading**: the launch loads the model with `lead_ctx` unless an instance with enough context is there, and unloads
  what it loaded when the session ends, or when the session cannot start, if it is still as the launch left it (the
  same LM Studio instance, or the Ollama model with the same context). That release is an unload like a run's, under
  the run lock: beside a local run in progress, or on a busy server, it unloads nothing and says so; the LM Studio
  instance is then unloaded by the next local run after the launcher has ended (a window that stays open after a
  failed session: once it is closed), the Ollama model by Ollama's own idle time.
  On POSIX a launcher that gets SIGHUP (its terminal closed) or SIGTERM unloads it too, once the session has
  ended: after SIGTERM it ends the session (and waits up to 10 s), after SIGHUP it gives the session 10 s to end by its
  own hangup, then ends it the same way. While the session runs, the LM Studio instance's entry in
  `.local-loaded.json` (one entry per instance, so a local run meanwhile notes and forgets only its own) names the
  launcher, so a local run meanwhile leaves it loaded; the entry goes once the instance is unloaded, and if the
  launcher is killed outright (SIGKILL, its window closed on Windows) the first local run after it unloads the
  instance. **A limit**: the holder is the launcher, not the session. If the launcher alone is killed and its session
  goes on, or the session outlives the 10 s a signalled launcher gives it, the instance is unloaded under that session
  (by the next local run, or by the launcher's own release); its next request makes LM Studio load the model again,
  maybe with less context. End such a session. Ollama may unload an idle model and load it again on
  the next request, with the same context but no new memory check. **Two leads on one model**: the second uses the instance the first loaded, and the first one's
  end unloads it; the second's next request then makes LM Studio load it again, maybe with less context, and Ollama
  load it with the server's default. Run one lead per model, or load the model yourself first (a model the launch did
  not load is never unloaded by it).
- **The session's isolation**, as for a private agent run: every model variable (main thread, background calls,
  subagents) names the local model, `ANTHROPIC_BASE_URL` the server, the token is `local`; none of your
  `ANTHROPIC_*`/`CLAUDE_*` variables; Claude Code's background traffic off and the dead proxy with loopback excepted
  (in both cases of the names on POSIX; `all_proxy` dropped); `--strict-mcp-config` (no MCP servers, the Telegram channel
  included) and `--setting-sources user` (no project settings, so the project's hooks do not run). Besides:
  - its own config folder `~/.lanewise/lead/local-<platform>/`: its conversations and trust answers, no login, plugin or
    setting of yours; the plugin comes from `--plugin-dir`. Its user settings there (`settings.json`,
    `settings.local.json`) are judged by the check of managed settings (the same keys, a `permissions.defaultMode`
    other than `default`, `plan` or `dontAsk`, `permissions.additionalDirectories`), with two differences:
    `availableModels`, `enabledPlugins` and `extraKnownMarketplaces` count too, and of the allow rules only one of a
    whole tool (`Bash`, `Bash(*)`, `Monitor`, `Read`, `Edit`, `Write(//**)`, `WebFetch(domain:*)`, …) or MCP server
    (`mcp__server`, `mcp__server__*`): a specific allow rule
    you approved stays. A launch is also refused while the folder holds files in `agents/`, `skills/` or `commands/`,
    or a plugin in `plugins/installed_plugins.json` (an empty record, as a first run leaves, is fine). The refusal
    names the file and the key. An allow rule of a file tool for a filesystem or drive root (`Edit(//c/**)`,
    `Edit(C:/**)`, `Edit(~/**)`) counts as a whole tool; and those three folders may hold nothing but empty folders:
    a link (to a file or a folder) or a junction there is refused like a file;
  - its temporary files (`CLAUDE_CODE_TMPDIR`, `TMPDIR`, `TMP`, `TEMP`) in `tmp/<the launcher's pid>/` of that folder,
    never the shared temporary folder; a launch empties its own folder there (an earlier launcher may have had its
    pid) and removes everything else there but the folders of launchers that still run. A link or junction in the
    place of one of these folders is removed itself, never what it leads to, and a launch whose temporary folder
    cannot be made a folder of its own is refused;
  - its settings file (`--settings`) and the project rules (`--append-system-prompt-file`: the project's `CLAUDE.md` and
    `AGENTS.md`, which user settings alone do not load; orch hands them to the adapter as text, so no file of them
    exists before that) in `~/.lanewise/lead/launch/<project>/<hash of both>/`, out of the project, written by the
    one step of a launch that writes, once every check has
    passed, through a rename: a launch on another model, context or profile gets another folder and never rewrites the
    files a running session uses, and launches that would write the same files share one. Each launch removes the
    project's other launch folders in which nothing was written for 30 days (not through a link). The settings deny
    `WebFetch` and `WebSearch`; the `orch-*` subagents, by their scoped and bare names (`Agent(lanewise:orch-…)`,
    `Agent(orch-…)`: they would run on the local model anyway); in `Bash` and `PowerShell`, `orch run claude:*`,
    `claude-sdk`, `codex`, `deepseek`, `orch handoff new`, `offer` and `take` (each by prefix, as
    `Bash(<command>:*)`; not `list`, `show` or `done`; `orch handoff` takes no option before them), `orch launch deepseek:*`, `codex:*`, `claude:*`, and the same
    with options before the provider (`orch run * claude *`, `orch run * claude`, …, `orch launch * deepseek*`), which
    may also catch a task's text that names the word and still miss a lane's CLI called by its path or inside `sh -c`;
    `Edit` in `~/.lanewise/lead/` (these files and the config folder, by the path given and the real one; an `Edit`
    rule covers every tool that writes a file, and a `Write` rule matches nothing); `Read` of any `secrets.env`
    (`Read(//**/secrets.env)`, on every drive or root, and the personal folder's and the project's by their paths), and
    `Bash(*secrets.env*)`, `PowerShell(*secrets.env*)`, judged on the command's text only (a script can still read
    one); and every deny rule of the project's own, a `/path` one kept as it is and made absolute at the project's
    root (`//<root>/path`: in a `--settings` file `/path` would be read from the settings' folder), by the path given
    and by the real one (a `subst` drive, a junction, a link); a root with glob characters (`*`, `?`, `[`) in its path
    is matched as a pattern. Their
    `env` sets again the endpoint, the token's placeholder, every model variable, the traffic switches, the proxies
    (`ALL_PROXY` empty) and `ORCH_LEAD`, `ORCH_LEAD_PRIVATE`, `ORCH_LEAD_MODEL`, which outranks a user settings' `env`;
    `availableModels` is the launched model alone, which holds `/model`, a subagent's `model:` and the alias variables
    to it. Claude Code also lets through an id that extends an allowed one by a segment (`<id>-cloud`), and takes the
    setting against it only from managed settings, so a launch on Ollama
    warns when Ollama lists cloud models: remove those you do not need, or sign Ollama out. Auto mode, Claude Code's default, is off
    (`permissions.disableAutoMode`): its classifier would be the local model, approving its own commands; you are asked
    instead. A `modelPicker` entry (`behavesAs`) gives the requests the form of an older Claude model: an id Claude Code does not know gets
    system messages inside the conversation, which many chat templates refuse (the server answers 500). It then assumes
    that model's 200k window (`/context` shows it), so the point where the conversation is compacted is set from
    `lead_ctx` (`CLAUDE_CODE_AUTO_COMPACT_WINDOW`, `CLAUDE_AUTOCOMPACT_PCT_OVERRIDE`). LM Studio counts cached tokens
    twice, so Claude Code sees up to double the size: a launch asks the loaded model with a short fixed prompt, sent
    twice, and then sets the point later. The entry's label keeps the real model's name on the screen;
  - no variable whose name is in `secrets.env` or a profile's `key`, or that has a KEY, TOKEN, SECRET, SECRETS, PASS,
    PWD, PAT, AUTH or CREDENTIALS part or APIKEY, PASSWORD, PASSWD or PASSPHRASE anywhere in it, or holds a URL with a
    user name or a password, nor `SSH_AUTH_SOCK` or the OpenTelemetry headers (`OTEL_EXPORTER_OTLP_.*HEADERS`)
    (`GITHUB_TOKEN`, `AWS_SECRET_ACCESS_KEY`, `MYSQL_PWD`, `PGPASSWORD`, `GITHUB_PAT`, `NPM_AUTH`; not `PWD` or
    `OLDPWD`);
    `ORCH_TELEGRAM=off` and `ORCH_BALANCE=off`.
- **Inside it** `orch run` refuses every lane but `local`, and so do `orch handoff new|offer|take` and `orch launch` of
  another provider (exit 75, `PRIVATE_LEAD`). Every `orch run local` gets all the checks of a `--private` run (LM Link
  off, the server `lms` manages, the managed settings refusal), with or without `--private`; only `--private` keeps the
  answer out of the session. `orch status`, the session start and the status line say `… — private`; the Claude, Codex
  and API-key blocks and their hook events are left out, Telegram gets nothing, and the session's tokens count as
  local, at $0 (frozen in its own counter file, so a fold of other sessions' counters from inside it keeps theirs). The
  private-path guard holds for this session as for any other: work on those files with `orch run local --private`.
- **Its conversations** (transcripts, `history.jsonl`, file history) are plain files under `~/.lanewise/lead/`, and so
  are the folders of its `orch run local` runs, `--private` or not, and of every `--private` run of any session
  (`runs/<id>/`, an agent run's Claude Code folder
  inside; the sweep of runs killed with their `orch` looks there too). Every other Claude Code session that loads this
  plugin's hooks treats that folder as a private path, list or not, by its real path too; the private sessions
  themselves (both `ORCH_LEAD` and `ORCH_LEAD_PRIVATE=1`) are not kept from it. For the reading tools (`Read`,
  `NotebookRead`, `LSP`, whose inputs are small) the hook launcher reads the call itself and lets one whose input says
  neither `lead` nor `/proc/` pass without Python, so a reading tool that reaches the folder through any link or alias
  of it made outside the guard is not caught; every other tool (`Edit`, `Write`, commands, searches) goes to the guard,
  which also expands a command's wildcards (`l?ad`) against the files there. Codex, manual agents, Claude Code without the plugin and other programs of the
  account read it freely; delete a conversation under `local-<platform>/projects/`, or the whole folder.
- **What it leaves outside that folder is numbers only**: its usage snapshot (`usage.jsonl`) has `private session` for
  its title and its subagents' tasks; its activity file keeps times and classes, no task description, waiting
  command's words, note or error; a run it starts is logged with the task `private session`; `orch activity` keeps no
  reading state of its transcripts, nor of any transcript it reads from inside a private session.
- **What the refusals are for**: they keep the model's own routing on this machine. The session is marked private by
  its environment (`ORCH_LEAD`, `ORCH_LEAD_PRIVATE`), and a command the operator approves can change that (`env -u
  ORCH_LEAD_PRIVATE … orch run claude …`) or call a program by a path the deny rules do not name: the deny rules are a
  second layer, not a wall. Approve no such command.
- **Limits.** Not a sandbox, as for an agent run: a command the operator allows can open its own connection, and the
  session's tools read what the account can (Bash can write where Edit is denied). Claude Code features that
  need Anthropic's servers (web search, remote control, cloud sessions) do not work.
- **Verified** with the self-test's fake servers and a fake `claude`: the refusals, the environment, the arguments
  and settings file, loading and unloading, the guard of the lead's folder, the token accounting. **Live**, on LM Studio
  and Windows (2026-12-26): the start (one question, whether to trust the folder), the status line, a second launch,
  answers, `Read` and Bash, no early compaction, `orch handoff list` allowed, `orch run claude …` and the `Read` of a `secrets.env` denied, `/model
  opus` staying on the local model, the unload at the end, and connections to the model server only (sampled every few
  seconds). Claude Code offered no PowerShell tool there. **Still needs a live check**
  on a real server and Claude Code: that the session starts without first-run questions in its new config folder; loads
  the plugin, its hooks and the status line from `--plugin-dir` and `--settings`; takes `--append-system-prompt-file`
  interactively; offers no `orch-*` subagent (which of the `Agent(lanewise:orch-…)` and `Agent(orch-…)` rules matches);
  refuses `orch run claude …`, `orch run --task t claude …` (Bash and PowerShell) and `Edit` of a file in
  `~/.lanewise/lead/` by its deny rules (the `Bash(…:*)`, wildcard and `//`-path forms, on Windows too); applies the
  settings file's `env` over a user settings' `env`; holds `/model <other id>` and a subagent's `model:` to
  `availableModels` from a `--settings` file; reads a forwarded `//<root>/path` rule as the project's path, and `Read(//**/secrets.env)` as any
  `secrets.env` (Windows too); denies `Bash(*secrets.env*)` and `orch handoff new` but runs `orch handoff list`;
  writes its temporary files in `tmp/` of its config folder; leaves a fresh config folder without user agents,
  skills, commands or installed plugins (so a second launch is not refused); runs the plugin's two guard entries
  (`private-guard quick` for `Read`, `NotebookRead`, `LSP`); unloads the model when its terminal is closed (POSIX);
  and opens no connection but loopback (`netstat -ano` / `ss -tnp`, or a firewall log).

## Private paths

`orch private add <glob>…` lists what must not reach Claude or a cloud executor: `~/.lanewise/private_paths.json`, per
directory, globs relative to it (`secret/**`, `**/*.key`, `clients/acme`; a glob that names a directory covers all in
it; `*` stays inside one folder, `**` crosses folders). `--path DIR` names another directory; `orch private list
[--all]`, `remove`, `check <path>…` (exit 1 when one is private). A glob that would cover the whole directory needs
`--force`. Only `orch run local --private` takes these files: named with `--input` (without `--private` such an input is
refused), or read by an agent run. An agent run in a folder that holds private paths is always treated as `--private`,
with or without the flag, since the model can read them there; so is one whose prompt names a private path.

What is enforced, and where:

- **You and your subagents** (a PreToolUse hook, which also runs for subagents' calls): `Read`, `Edit`, `Write`,
  `MultiEdit`, `NotebookEdit`, `NotebookRead`, `LSP` of a private path are denied; so is `Grep` over a private path or
  a tree that holds one (narrow `path`, or `glob` so that none can match; `type` never narrows). A private file that
  git ignores does not count for a `Grep` with no `glob` or with exclusions only (`!*.md`); with a `glob` that
  includes files (`*.key`, `*`) it does, and so it does when the folder searched is itself ignored. `Glob` and `LS`
  give file names only and are allowed: names are not protected. The denial names the rule, never the content. Do not
  look for another route to the file.
- **Bash, PowerShell and Monitor** are checked on the text of the command, by two rules. A word that is a private
  path (after `~`, `..`, quotes, `=`, `$(…)`, a `cd`), or a wildcard that expands to one, is denied, a redirection's
  target included. A folder that holds a private path is denied to **every program that is not known to be
  harmless** (those that show names or open nothing: `ls`, `find`, `stat`, `echo`, `cd`, `mkdir`, …): every folder
  among the words, a destination too (`mv pub/a.txt ./a.txt`, not `mv pub/a.txt .`). So `docker build .`,
  `tar czf x.tgz .`, `python tool.py .` are denied beside a private path: name the files, or folders that hold none.
  A command with no folder among its words runs as before (`npm test`, `python -m pytest`, `make`, `git commit`,
  `git status`), and so does a project tool that is given one (a linter, formatter, type checker, test runner,
  builder, package manager: `eslint .`, `pip install -e .`, `cmake ..`); a private file named to it is denied. A
  here-document's lines are text (a commit message), unless a shell reads them. A search that names no path counts the folder it runs in
  (`rg x`, `grep -r x`, `git grep x`; give it a path after its pattern, or `cd` there first), also inside `if`,
  loops and after `!`. A lister counts when its names go on to a program that takes them (`cat $(ls)`,
  `for f in $(ls)`, `ls | xargs cat`, `Get-ChildItem -Recurse | Remove-Item`), not into one that only reads text
  (`ls | wc -l`, `find . | grep x | head`, `gci | Select-Object Name`; `ls | cat` in a POSIX shell only). `rg` and git count only what git does not
  ignore, `rg` not with `-u`, `--hidden`, `--no-ignore`, a `--glob` that includes files or an ignored folder as its
  path. Naming a private file is denied (even in `echo`), except to a program that shows names
  only (`ls`, `dir`, `stat`, `du`, `find` without `-exec`, …); the `--input` values of `orch run local --private` are
  not read as paths. For a rule that starts with `**`, a search skips `node_modules`, `.venv`, `build`, `dist`,
  `target` and the like unless the rule names them. Left open: a script, a variable, `git diff` / `git log -p` of a
  tracked private file, a bare name for a file that does not exist yet, other MCP tools, `LSP`'s `workspaceSymbol`.
  The folder of a private run, with its `output.md`, is in `~/.lanewise/lead/runs/`, private by the built-in rule
  (above): do not read it. The guard is for ordinary commands, not a wall: do not route around a denial with a
  script, an interpreter or a computed name.
  The list, its folder and the hook's caches are not changed from a shell (denied), and only the operator runs
  `orch private remove`; you may `orch private add` at their word.
- **Cloud executors** (`codex`, `deepseek`, `claude`, `claude-sdk`) and **manual agents** read their working folder
  themselves: `orch run` and `orch handoff new|offer|take` refuse (exit 2) when the project holds private paths (the
  whole of it, its git top level, wherever in it the executor would start; what a rule covers outside the project
  does not count), and `orch run` refuses a prompt that names one that
  exists. Run them in a worktree (`orch worktree add`): untracked and ignored files are not copied, but a private path
  that git tracks is, and then only the local lane can work on it. That keeps private files out of where they are sent,
  not out of reach: Codex reads outside `--cd`. The `claude`, `claude-sdk` and `deepseek` executors load no plugin
  hooks; this refusal is what protects them.
- **Project instructions**: a private `@import` in `CLAUDE.md`/`AGENTS.md` is left out of what `orch run` hands a cloud
  executor (a marker line instead), but Claude Code loads it itself for you and the `claude` executor: never import a
  private file (`orch private add` and `orch status` warn).
- A list that cannot be read, or a guard that fails, denies these tools for every path until fixed, and `orch run`
  starts no executor, `local` included.

## Memory and servers

- Before loading, the model must fit: its size × 1.15 plus 0.1 GB per 1024 tokens of context (0.2 above 14B
  parameters) against the free VRAM plus the free RAM above the reserve. Else exit 75, `CAPACITY`.
- One local run at a time: a second one ends with exit 75.
- A server that is down is started for the run and stopped after it (`ollama serve` with `OLLAMA_NO_CLOUD=1`;
  `lms server start`, and the daemon only if it was down); one that is up is left up. Whatever a run tried to start is
  stopped, even when the start failed or timed out, and afterwards the server must no longer answer (the log says so
  when it does). `ollama serve` stays in the adapter's process group, so a stop by `orch` takes it too.
- Models: one that was already loaded stays, and is never unloaded. Ollama: only a model known not to be loaded before
  the run (`/api/ps` readable) gets `keep_alive: 30s` and the explicit unload after it. LM Studio: the instances of the
  model are listed before the load; an instance with enough context is used as it is; the one a load returns is the
  run's only if it was not listed, its echoed context must be at least what was asked, and a load that fails or times
  out is followed by unloading any new instance of the model.
- Stopped by `orch` (time limit, interrupt): the adapter gets 45 s between the stop signal (SIGTERM; a console break on
  Windows) and the kill of its process tree (`# orch-stop-grace`) to unload and stop what it loaded and started. `orch
  local scan` waits up to 60 s after Ctrl-C for the adapter to do the same. An adapter killed outright (`orch` itself
  was killed, a second Ctrl-C, on Windows an `orch` without a console) unloads nothing, and LM Studio's load endpoint
  takes no time-to-live. So while a run holds an instance it loaded, it notes it in `~/.lanewise/.local-loaded.json` (one
  entry per instance; a run or a launch changes the file only under the run lock, which it holds to load and unload
  anyway), and the next local run unloads that instance if the model still has one of that id and
  context (then drops the entry). An entry whose holder, a local lead's launcher, still runs is left. One rule for a
  single request, an agent run and a lead: only what the process itself loaded is unloaded, by that process when it is
  done, else by the next run.
- Numbers from a server (sizes, contexts, token counts) must be finite, not negative and bounded, else they count as
  missing; a model with no usable size is not loaded.
- Ollama: a server orch starts gets the desktop app's model folder (its "Model location"), which plain `ollama serve`
  would not see. The app's own server may listen on the whole network ("Expose Ollama to the network"): the lane still
  talks to it on loopback only, but other devices can then use it too.
- LM Studio: without a headless daemon, `lms server start` opens the LM Studio app itself, and `lms daemon down` will
  not close it. When the daemon was not running before, the run asks `lms daemon status --json` right after the start;
  an app it names (`isDaemon: false`) is closed afterwards (with its processes) only if that process, by id and creation
  time, started with this run. Anything less certain is left running and the log says so; a pid is never looked up at
  cleanup time.
- The first load reads the whole model from disk: from a hard disk that is a minute or more for a few GB. Keep the
  models you use most on an SSD.
- Exit 75 from this lane records no availability block: `PROFILE_OFF` (no model set) or `CAPACITY` (memory, a server
  that does not start, another run).
