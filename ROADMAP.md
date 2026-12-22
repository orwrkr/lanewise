# Roadmap

What is open, roughly in order. Finished work goes to [CHANGELOG.md](CHANGELOG.md) and the git history, not here: when
an item ships, delete it from this file in the same pull request.

Each item is marked:
- **product**: changes what the plugin does for the people who use it;
- **process**: changes how this repository is developed (docs, tests layout, CI, workflow).

At most one process item is in progress at a time. A new one starts only with the maintainer's go, given with its
expected benefit and a limit on what it may cost ([AGENTS.md](AGENTS.md#rules)). Work on the workflow itself can
quietly crowd out the product, and this rule keeps it in view.

## Next

- **Private paths that Claude cannot read.** *product* The `local` lane keeps a private answer out of the session, but
  only a SKILL.md rule keeps the orchestrator from reading the private files themselves. A project's list of private
  paths (globs, in its profile or a `.lanewise` file), enforced: a PreToolUse hook denies Read, Grep, Glob, Edit,
  Write and Bash commands naming them, for the session and its Claude subagents; `orch run` refuses a cloud executor
  (Codex, DeepSeek, claude-sdk, claude) whose working directory holds them unless they are left out of its worktree;
  `orch run local --input` takes them. Hook errors stay silent and never block other paths.
- **Agentic local runs: a feasibility trial, then the lane.** *product* Claude Code headless on a local model through
  the servers' Anthropic-compatible `/v1/messages` (as `adapters/deepseek` does for DeepSeek), for private work that
  needs tools. First a trial on this hardware class (8 GB VRAM): one toy task on gpt-oss-20b in LM Studio, measuring
  the prompt size, time per turn and tool-call reliability, with the full and a trimmed tool set, and Codex CLI `--oss`
  for comparison. Then, if the numbers hold: the context set before the run (LM Studio preload, Ollama
  `OLLAMA_CONTEXT_LENGTH` or a derived model), every model setting on the local model, nonessential traffic off, a
  dead-port `HTTPS_PROXY` with `NO_PROXY` for loopback only, and the 0.54.0 guards (memory, one run, loopback, cloud
  models, LM Link). A local lead (`orch launch local`) only after that, as a fully private session.
- **Runs in progress in spend and plan credits.** *product* A run counts only when it finishes, so an hour-long Opus
  review on plan credits is invisible to `orch status` until then. Each run already writes its live usage
  (`usage_live.json`); a small shared record of the runs in progress per scope would let the spend lines and the
  credits forecast add them, with stale entries of crashed runs dropped.

## Parked

- **A Gemini executor.** *product* Gemini CLI fits the adapter contract technically:
  - headless `-p` with JSON output;
  - a read-only plan mode;
  - a separate config home;
  - token counts per model.

  But since 2026-06-18, individual and Google AI Pro/Ultra accounts use Antigravity CLI instead, which stays manual
  here (AGENTS.md). Gemini CLI is left to Code Assist Enterprise and paid Gemini API or Vertex keys, and scripted use
  through a consumer login risks the account. Revisit if a paid Gemini API key or Vertex project is wanted. A quota hit
  shows up only as exit 1 with text on stderr, so the adapter would have to read that text.

- **DeepSeek Harness as an executor.** *product* DeepSeek's own open-source agent (`dsh`, npm `@deepseek-ai/dsh`,
  MIT) fits the contract technically:
  - headless mode (`dsh --profile headless "task"`) with `--json` events, `--approval-policy never` and
    `--permission-mode`;
  - a Python SDK and a JSON-RPC stdio server;
  - it reads AGENTS.md/CLAUDE.md, and has `read_image`, web search and web fetch.

  Not adopted yet because, as of 2026-11-16: only pre-releases (`dsh-v0.2.2-rc.3`, 2026-11-13) with announced
  breaking changes; the `--json` event schema is undocumented; no token usage per run, which orch's spend limits
  need; no documented read-only preset, and its workspace-write preset leaves reads and network unconfined, so a
  worker could read files such as `~/.lanewise/secrets.env` that the current executor is denied; no flags for model
  or working directory. Revisit at a stable release that reports usage and confines reads.

- **Anthropic's own cost figure for plan credits (Admin API).** *product* The `claude-sdk` spend counter and the
  credits forecast count only orch's own runs, priced from the usage the API reports. Credits spent elsewhere
  (Console, Playground, other programs) are invisible to them. The Usage and Cost Analytics API
  (`GET /v1/organizations/analytics/cost`, beta header `analytics-usage-cost-2026-08-24`) would fill that gap as an
  account figure beside the estimate, like DeepSeek's balance in `orch balance`: cost by day, API key and model since
  the cycle day, correcting the forecast. What it does not give, as of 2026-12-21:
  - no credit balance and no billing period: `amount` is the cost before credits are applied, so the cycle day stays
    a profile field and what is left stays credits minus cost;
  - no live data: it typically refreshes within 4 hours and can take up to 24, so the live counter and the spend stop
    stay orch's own estimate;
  - no access without an organization: an individual Console account cannot create an Admin API key, and
    organizations on the claude.ai Team plan have no Admin API.

  The credential is the hard part. A Console Admin API key (`sk-ant-admin01-…`) manages the whole organization
  (members, workspaces, API keys), far too much power to keep in `secrets.env` for reading one number. If built, it
  should use a short-lived token with the `org:admin` scope (`ant auth login --profile <name> --admin`), read only the
  cost endpoint, and show the figure with its `data_refreshed_at`. Like any new request, it also needs disclosing in
  PRIVACY.md and the README. Parked: it is out of reach for an individual account, and when the credits are spent only
  through orch, the estimate is enough. It is wanted later, for organizations and for credits also spent outside orch.
