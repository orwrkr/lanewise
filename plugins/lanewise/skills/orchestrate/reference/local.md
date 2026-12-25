# Local lane: models on this machine (Ollama, LM Studio)

For two kinds of work:

- content that must not leave the machine (a client's data, logs with secrets): summarize, classify, extract, search;
- simple text processing (difficulty ≤ 2) at no cost, chiefly when the paid lanes are TIGHT or low.

Not for: anything with several steps, code changes, reviews, reading the project on its own, difficulty above 2. The
lane is not an agent: one request with the prompt and the text of the given files, one answer. No tools, no writes.

## Setup

1. `orch local scan` — the backends found, their installed models and whether each fits in memory now
   (`GPU`, `GPU+RAM`, `no`, at a 16k context). `--start` also lists the models of a server that is down (it starts it
   for the scan and stops it); `--json` for data. Ollama's cloud models are listed as `cloud — never used`.
2. `orch profile set local <name> --opt small=ollama:<id> --opt medium=lmstudio:<id>`
3. `orch profile use local <name> --default`

Without `small` or `medium` the lane is unavailable. Other profile fields (`--opt FIELD=VALUE`):

| Field | Default | Meaning |
|---|---|---|
| `max_ctx` | 32768 | the largest context a run may ask for |
| `max_output` | 4096 | the room for the answer (and for thinking) |
| `ram_reserve_gb` | 6 | RAM left to everything else |
| `ollama_url` | `OLLAMA_HOST`, else `http://127.0.0.1:11434` | loopback addresses only |
| `lmstudio_url` | the port `lms server status` reports, else 1234 | loopback addresses only |
| `ollama_models` | `OLLAMA_MODELS`, else the Ollama app's "Model location" | the model folder of an `ollama serve` orch starts |
| `rules` | off | `yes`: also send the executor role and the project rules (large for a small model) |

## Running

    orch run local --model small --effort low --mode analysis --input <path> [--input <glob>] --prompt-file F

- `--model`: `small`, `medium`, `ollama:<id>` or `lmstudio:<id>`.
- `--input`: a file or a glob, relative to `--cd`; every file the model needs, since it can open none itself.
- `--effort`: `low` turns thinking off (or takes the lowest level), `medium` and `high` set it.
- `--mode write` is refused.
- The context is a deliberately high estimate of the input (characters / 2.5) plus `max_output`, in steps of 4096, at
  least 8192. An input that does not fit the model's maximum or `max_ctx` ends the run (exit 1) with the numbers: split
  it, or raise `max_ctx`. Nothing is truncated: Ollama gets `truncate: false`, and after the answer the server's own
  count is checked (LM Studio: input tokens + `max_output` against the context it ran in; Ollama: `prompt_eval_count`
  against `num_ctx`): over it, the run fails (exit 1, "the input may have been cut") and the answer is not kept.

## Private runs

Content the operator says must not leave the machine: do not read it, not even a part of it, to write the prompt —
name the files with `--input` and add `--private`.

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
`--force`. Only `orch run local --private --input …` takes these files; without `--private` such an input is refused.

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
  for the adapter to do the same. Windows ends the adapter at once with its job object.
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
