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
- No other lane and no fallback: if the run cannot happen, wait or ask the operator.
- A cloud model is refused. On LM Studio a private run goes on only when the address it uses is the server `lms`
  manages (the port `lms server status` reports while it runs, or the one this run started) and `lms link status`
  clearly says LM Link is off (LM Link can serve a localhost request on another device): ask the operator for
  `lms link disable`. Anything unclear counts as not off.
- A failed private run says why in its own words only: no text from `lms` or from a server (which can repeat the
  request) reaches the note, the log or the output, and no message points to another lane.
- The inputs' paths and the prompt are yours and are not secret to this session: keep the content out of both.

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
  tracked private file, a bare name for a file that does not exist yet, other MCP tools, `LSP`'s `workspaceSymbol`,
  and the `output.md` of a private run, which is not denied: do not read it. The guard is for ordinary commands, not
  a wall: do not route around a denial with a script, an interpreter or a computed name.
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
- Stopped by `orch` (time limit, interrupt): the adapter gets 45 s between SIGTERM and the group kill
  (`# orch-stop-grace`) to unload and stop what it loaded and started. `orch local scan` waits up to 60 s after Ctrl-C
  for the adapter to do the same. Windows ends the adapter at once with its job object; LM Studio's load endpoint takes
  no time-to-live, so while a run holds an instance it loaded, it notes it in `~/.lanewise/.local-loaded.json`, and the
  next local run unloads that instance if the model still has one of that id and context (then drops the note).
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
