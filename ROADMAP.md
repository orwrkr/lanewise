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

- **Telegram: what needs the user, on the phone.** *product* Builds on Anthropic's Telegram channel plugin
  (`telegram@claude-plugins-official`, Channels research preview). It runs one bot per running session, its state
  folder set by `TELEGRAM_STATE_DIR` in the project's local settings. It brings the user's messages into the session
  and sends only what the model passes to its `reply` tool. Lanewise adds, off by default and turned on and
  configured with an `orch` command:
  1. **A turn digest that does not depend on the model.** The Stop hook sends `last_assistant_message` from a
     detached process, so the hook never waits on the network; a turn that already called `reply` is skipped.
  2. **"The session waits for you".** The plugin relays permission prompts itself; the Notification hook sends the
     rest, such as question dialogs and an idle session.
  3. **The status line in the bot**: the Claude windows with projections and resets, the budget mode, the pause,
     the Codex line, the session's tokens and spend. A hook rebuilds it from saved state, since the status line
     itself starts no process. Each mode is a setting; (b) and (c) are on by default:
     - (a) one compact line under each digest;
     - (b) a message only on a change the hooks already detect: the budget mode, the Codex mode, spend at 80% or
       100%, the watch question, a pause and its end, a move to a fallback profile;
     - (c) a pinned message edited in place (an edit makes no push notification), at most every few minutes and
       only on a change;
     - (d) on request from the chat.
  4. **A warning at SessionStart** when another live session already holds the project's bot (its `bot.pid`): a
     second session in the same folder takes the bot even without `--channels`, and the messages it gets are lost.
  5. **A stale poller after a crash.** The plugin looks for one with `ps`, which native Windows may lack; `orch`
     finds the process holding the bot and names it.

  The token lives in `~/.lanewise/secrets.env` under a variable a profile or folder binding names, never read from
  the plugin's own file. Sending (`sendMessage`, `editMessageText`) does not conflict with the plugin's polling of
  the same bot. The new endpoint, `api.telegram.org`, goes into PRIVACY.md and the README's network section
  (section 46, `docs-facts`), and both say plainly that Lanewise contacts it only when the user has turned the
  Telegram integration on, and that it is off by default. Not planned: one bot for all sessions with session labels,
  which needs a broker process that outlives the sessions.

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
