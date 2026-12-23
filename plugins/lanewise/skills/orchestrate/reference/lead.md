# Non-Claude lead: `orch launch deepseek`, `orch launch local`

Use DeepSeek when Claude limits are exhausted, to save Claude quota, or for a setup without Claude at all. Use a model
on this machine (`orch launch local`) when nothing of the session may leave it: see [Local lead](#local-lead-private).

## Launch (from a terminal, in the project)

```bash
orch launch deepseek [--profile P] [--model M] [--no-claude] [--use PROVIDER=PROFILE]... [-- <claude args>]
orch launch deepseek --window …     # the same in a new terminal window; the only one that starts a lead from a session
orch launch deepseek --dry-run      # print the command and the environment (key masked), start nothing
```

Claude Code starts with your usual config and plugins, but every model request goes to DeepSeek's
Anthropic-compatible API: the main thread runs on M (default `deepseek-flash`), background calls on the profile's
fast model, every subagent on M. The DeepSeek key comes from the profile (`orch profile … deepseek`) or
`~/.lanewise/secrets.env`; your `ANTHROPIC_*` variables and `CLAUDE_CODE_OAUTH_TOKEN` are dropped for the session. The session spends the DeepSeek balance (402 → top up, then `orch quota clear deepseek[@P]`).

`--no-claude` and `--use` are session-wide profile choices (`ORCH_PROFILES=claude=off,codex=work`): they win over
directory bindings and defaults, including the lead itself and the Claude lane. `--profile` on `launch` or a
single `run` is stronger. `--use deepseek=off` refuses to launch; an unknown profile is an error.

`--window` (`/lanewise:lead`) is for the operator's direct request only: it opens a session that spends the DeepSeek
balance. It makes every check of a launch here, then opens a terminal in the project folder that runs the launch
again with `--hold`: there the key is read anew, and on a failure the window waits for Enter. The window gets none
of this session's `CLAUDE*` variables (only `CLAUDE_CONFIG_DIR` and `CLAUDE_CODE_GIT_BASH_PATH`) or lead variables.
Terminals that do not inherit the environment (WSL, macOS) get `PATH`, `CLAUDE_CONFIG_DIR`, `API_TIMEOUT_MS` and the
`ORCH_*` settings on the command line, never a key: a key that is only exported in the shell, or differs from
`secrets.env`, is refused there. `ORCH_TERMINAL` (a command the launch is appended to, such as
`x-terminal-emulator -e`) replaces the platform's terminal. The new session starts its own conversation.

## A session started by hand (detected)

A Claude Code session started outside `orch launch` — for example `ANTHROPIC_BASE_URL=https://api.deepseek.com/anthropic
ANTHROPIC_AUTH_TOKEN=… claude` — is recognised as a non-Claude lead by the first `orch` process of every command,
hooks and the status line included, when:

- `ORCH_LEAD` and `ORCH_WORKER` are unset, and
- `ANTHROPIC_BASE_URL` is an endpoint an adapter declares for a lead (`# orch-endpoint:`; DeepSeek's is
  `https://api.deepseek.com/anthropic`, and the adapter's own `base_url` variable, `ORCH_DEEPSEEK_BASE_URL`, counts
  too). Anthropic's own API and other proxies are not a lead, and with no `ANTHROPIC_BASE_URL` nothing is read.

The label comes from the session's token (`ANTHROPIC_AUTH_TOKEN`, else `ANTHROPIC_API_KEY`): the profile whose key
variable holds it (`deepseek@work`), preferring the profile this project resolves to; with several matches and no
binding, the provider's default profile, else the first label alphabetically. A token that matches no key (and is
not the provider's default key variable) gives the bare provider (`deepseek`), and the Lead line says the session's
spend is not under a profile's limit. The token is never printed or stored.

Such a session behaves like a launched one: `orch status` starts with `Lead: … (detected: ANTHROPIC_BASE_URL)`,
`orch key claude` refuses, workers never get the endpoint or token, and the session's own thread counts under the
lead's label in `orch usage` and the status line. Two differences: no `--no-claude`/`--use` choices and no `--model`
of their own are applied (the overrides are already in the environment), and the session has already started, so at
SessionStart `orch` only warns when the lead's spend scope is at its limit — it cannot refuse.

## `orch run claude` from a lead

The Claude executor loads the user settings of its config dir (`--setting-sources user`). If that `settings.json`
has an `env` whose `ANTHROPIC_BASE_URL` is another provider's lead endpoint (one an adapter declares with
`# orch-endpoint:`), or an `ANTHROPIC_MODEL` that is not a Claude model, every request would go there instead of
Claude, so the run fails before starting (a gateway or proxy to Claude itself is fine): exit 1, `STATUS: BLOCKED`, the file and
the setting named. Remove the entry from the file's `env`, or give the profile a config dir without it
(`orch profile set claude <name> --home <dir>`).

## Orchestrating as a non-Claude lead

- Same skill, registry, profiles and manual pool. `orch status` starts with `Lead: …`.
- **The orch-\* subagents are not Claude here**: they run on the lead's model. Use them only to isolate context,
  never as a "Claude" slot in routing or cross-review.
- **Claude lane** — headless Claude Code on the operator's Claude login (subscription limits apply), in the
  background like Codex:
  `orch run claude --model <alias> --effort <effort> --mode analysis|write [--cd <worktree>] --task "…" "<task>"`.
  Registry slot `claude/<alias>-<effort>` → `--model <alias> --effort <effort>` (aliases: haiku, sonnet, opus, fable;
  `never_auto` still applies). Exit 75 = Claude limit → fallback.
- **Claude off** (`--no-claude`, `orch profile use claude off`): `orch run claude` answers `PROFILE_OFF`; plan no
  Claude slots; cross-review goes Codex ↔ DeepSeek.
- `orch run deepseek` workers are separate isolated instances: use them for parallel or write tasks in their own
  worktree, exactly as in a Claude-led session.
- Cross-review: the lead's own code is DeepSeek-family code, so it is reviewed by Codex or the Claude lane.

## Local lead (private)

`orch launch local` (`/lanewise:lead local`) starts the session on a model in Ollama or LM Studio on this machine, set
up as a private agent run of the local lane: no cloud model, credential, web tool, MCP server or Telegram, and the
model must have the context the lead's prompt needs (profile field `lead_ctx`). Setup, checks and limits: `orch guide
local` (A local lead). Orchestrating there:

- `orch status` starts with `Lead: Local@<profile> · <model> (orch launch) — private`.
- **Only the local lane**: `orch run local` (single requests and agent runs). `orch run` of any other provider,
  `orch handoff new|offer|take` and `orch launch` of another provider answer `PRIVATE_LEAD` (exit 75). There is no
  fallback: do the work here, or tell the operator what it needs. Every `orch run local` here gets the checks of a
  `--private` run; `--private` still keeps its answer out of the session.
- These refusals keep your own routing on this machine; they are not a wall against a command the operator approves
  (the private mark is the session's environment). Never suggest a command that unsets it or calls another lane's CLI.
- The orch-* subagents are denied (they would run on the local model anyway). A built-in subagent runs on the same
  local model: use one only to isolate context.
- The Claude, Codex and API-key blocks and events are left out; there is no cross-review by another family.
- Private paths stay guarded for you as in any session: work on them with `orch run local --private`.
- Keep steps small: the context is `lead_ctx`, and Claude Code compacts the conversation at it.

## Limits of the mode

The lead runs with the operator's config directory and its tools can read what the operator's account can,
so dropping credentials from its environment is credential hygiene, not a sandbox.

- Claude Code features that rely on Anthropic-only API capabilities (web search, image input, some server tools)
  may fail on the DeepSeek endpoint; do such steps through Codex or the Claude lane.
- `orch usage`: the transcript shows DeepSeek model ids; Claude Code's cost estimate assumes Claude prices and is
  not meaningful for this session.
