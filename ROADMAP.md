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

- **Limit promotions and the free limit reset.** *product* Usage that counts at a fraction for a while (Claude's
  holiday 2026 offer: half until 2027-01-03 16:00 PT) makes the weekly forecast project from the old rate and call
  the week TIGHT too early. Declare such a window (factor, from, until; Codex promotions too) so the forecast counts
  consumption at its own rate, and record a one-time limit reset with its deadline: shown in `orch status`, the status
  line and Telegram, offered in place of a pause when the limit runs out, a reminder before the deadline, marked used
  when the percentages drop.
- **Runs in progress in spend and plan credits.** *product* A run counts only when it finishes, so an hour-long Opus
  review on plan credits is invisible to `orch status` until then. Each run already writes its live usage
  (`usage_live.json`); a small shared record of the runs in progress per scope would let the spend lines and the
  credits forecast add them, with stale entries of crashed runs dropped.
- **Personal registry kept current: `orch registry update`.** *product* A personal copy of the registry
  (`~/.lanewise/providers.yaml`, a project's `.lanewise/providers.yaml`) stays at the built-in version it was copied
  from, so new models, slots and routes of later versions never reach it; `orch registry diff` shows the difference
  but leaves the merge to hand. `init` and `diff --accept` keep the base they record (its version and hash are already
  in the copy's first line) beside the copy; `update` merges the built-in changes since that base into the copy
  (three-way, with `git merge-file`), keeps the operator's edits, shows conflicts instead of guessing, keeps a backup
  and records the new base. The SessionStart notice that the built-in registry has changed points to it. Done by hand
  once on 2026-12-22 (base 0.40.1 from the tag, one conflict).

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
