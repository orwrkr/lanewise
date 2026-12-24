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

- **A local lead: `orch launch local` as a fully private session.** *product* The whole session on a model on this
  machine, with no Claude or cloud executor: what the operator says and the files it reads stay here. It builds on the
  agent runs of the local lane (isolation, context, traffic), and needs a model that copes with the lead's prompt.
  In progress as 0.59.0.
- **Status layout: blocks, verdicts in headings, one fact per line.** *product* `orch status`, the hook events and
  the Telegram status as blocks per source with a marked verdict (SURPLUS, TIGHT, …), aligned facts, advice on its own
  line and merged API key entries; one block model, three renderers. In progress as 0.57.0.
- **Plan credits: runs in progress, a forecast past the reset, never below zero.** *product* A run counts only when it
  finishes, so long runs on plan credits (several at once, from several sessions) stay invisible until then and the
  balance can run out while `orch status` still shows money left. Count each run's live usage (`usage_live.json`,
  stale entries of crashed runs dropped) in the spend lines and the credits forecast. Judge the credits by whether
  Claude would be TIGHT before they expire, not by today's pace alone: if the next Claude week covers the work, the
  credits have no use after its reset and count as SURPLUS now. Keep a reserve (a profile setting): below it no new
  run starts on the credits and running ones stop, as at a spend cap; a run whose likely cost does not fit above it is
  refused; near the end orch asks the operator for a fresh Console figure. When both the Claude week and the credits
  would expire, name the pace that uses both (parallel tasks) and whether it falls behind, stop drawing the credits
  when both cannot be used, remind 12 and 4 hours before the week ends, and let a planned use of a promotion's free
  reset (`orch promo reset claude --plan`) end the week for the forecast. In progress as 0.58.0.
- **A graceful stop on Windows.** *product* On POSIX a stopped executor gets SIGTERM and a grace (5 s, up to 120 s
  by `# orch-stop-grace:`) before its process group is killed; on Windows its job is terminated at once, so an adapter
  cannot save its usage or end its agent cleanly. Start the adapter in a process group of its own, send it a console
  break first, wait the same grace, then terminate the job; keep the job as the guarantee that nothing outlives the
  stop. Next after 0.60.0 ships.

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
