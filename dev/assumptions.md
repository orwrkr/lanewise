# What we assume about sources outside Lanewise

Lanewise reads figures and formats it does not control. A wrong assumption about them passes every test, because the
tests imitate the source as we imagine it. So each assumption is written down, with how `orch` notices that it no longer
holds. "Nothing" in *Noticed by* is an open finding, not a description.

- New code that reads an outside source, or relies on more of a known one, adds or changes an entry in the same pull
  request.
- *Checked* is the day someone last compared the assumption with the real source ("live") or only read our code for it
  ("code"). An entry not compared for 60 days gets a warning from `tests/check_assumptions.py`; before a release that
  touches a source, compare its entries again.
- An open security weakness does not belong in this public file: [SECURITY.md](../SECURITY.md).

## Claude Code

### Claude limits in the status line input
- **We assume**: `rate_limits` holds `five_hour` and `seven_day`, each with `used_percentage` and `resets_at`; both come
  from one response; a share only grows inside its window, except at a reset.
- **Noticed by**: the age of the last reading, and `newer_reading`, which drops a reading older than the stored one.
- **The user sees**: the last figures with their age after 20 minutes; without any, no limits and no advice.
- **Where**: `04-claude-subscription-budget.py`, `06-session-tokens-provider.py`
- **Checked**: 2026-12-31, live

### A Claude window can end before its reset time
- **We assume**: the provider may reset a limit early or for free, and usage may count at another rate for a while.
- **Noticed by**: a share that falls inside its window. A changed rate is noticed by nothing: the operator records it
  (`orch promo`).
- **The user sees**: the new figures after the next response; forecasts off by the rate until it is recorded.
- **Where**: `04-claude-subscription-budget.py`, `04-limit-promotions.py`
- **Checked**: 2026-12-31, code

### Session transcripts
- **We assume**: JSON lines; an answer is `"type":"assistant"` with `message.model`, `message.usage` and an id that
  repeats when the answer is written again; a subagent's lines carry `isSidechain`.
- **Noticed by**: nothing. A line in another form is skipped.
- **The user sees**: tokens, cost and work time too low, or none, with no sign that anything is missing.
- **Where**: `06-session-tokens-provider.py`, `24-usage-report-usage.py`, `24-activity-session-time.py`
- **Checked**: 2026-12-31, code

### Hook input and hook order
- **We assume**: a hook gets `session_id`, `cwd`, `transcript_path`, `tool_name` and `tool_input`; Stop comes at the end of
  each turn and SessionEnd at the end of a session, except when Claude Code is killed.
- **Noticed by**: only partly. A hook that cannot read its input stays silent; the private-path guard refuses input that
  is not JSON.
- **The user sees**: events, notices or activity missing, with no sign of it.
- **Where**: `23-hooks-hook-handoff.py`, `17-private-paths.py`, `24-activity-session-time.py`
- **Checked**: 2026-12-31, code

## Codex

### Codex limits
- **We assume**: a run's log (`token_count`) and `codex app-server` (`account/rateLimits/read`) give two windows, of 300
  and 10080 minutes, with the used share and the reset time.
- **Noticed by**: no usable answer leaves the stored figure to age. A window of another length is noticed by nothing: it
  is dropped.
- **The user sees**: the last figures with their age; for a new kind of window, no line about it.
- **Where**: `05-codex-subscription-limits.py`, `15-codex-limits-query.py`
- **Checked**: 2026-12-31, live

### A Codex window's reset time is not a promise
- **We assume**: the week can go back to 0% before its reset time; a 5-hour window begins with the first request, and
  until then its reset time moves with every question.
- **Noticed by**: a week that falls by 5 points or more; a window at 0% that resets 5 hours after the question.
- **The user sees**: an event and a "reset" row; "not started" for a window nobody has begun.
- **Where**: `05-codex-subscription-limits.py`
- **Checked**: 2026-12-31, live

### How a Codex refusal reads
- **We assume**: a run stopped by a limit says so in words we look for ("usage limit", "rate limit", "at capacity", …).
- **Noticed by**: nothing. Other words make it an ordinary failure.
- **The user sees**: `[FAILED]` instead of `[QUOTA_EXHAUSTED]`: no block is recorded and no fallback is taken by itself.
- **Where**: `adapters/codex`
- **Checked**: 2026-12-31, code

### Codex model list
- **We assume**: `codex debug models` prints JSON with `slug`, `visibility` and the reasoning levels; the highest version
  number in a family is its newest model.
- **Noticed by**: a failed read or an answer with no list, with the reason.
- **The user sees**: "unchecked, the newest versions this plugin knows".
- **Where**: `12-model-families.py`
- **Checked**: 2026-12-31, code

## DeepSeek

### Balance
- **We assume**: `GET /user/balance` gives `balance_infos` with an amount and a currency; it is the account's, shared by all
  its keys, and may lag behind a run that has just ended.
- **Noticed by**: any other answer is an error with its reason. A lag is noticed by nothing.
- **The user sees**: the last figure with its age and the error in `orch balance`.
- **Where**: `15-provider-account-balances.py`
- **Checked**: 2026-12-31, live

### How a DeepSeek refusal reads
- **We assume**: 402 or "insufficient balance" is an empty account, 429 a rate limit.
- **Noticed by**: nothing. Another code makes it an ordinary failure.
- **The user sees**: `[FAILED]` with the provider's text.
- **Where**: `adapters/deepseek`
- **Checked**: 2026-12-31, code

## Prices and plan credits

### Prices
- **We assume**: the dated table in `prices.json` is what providers charge; a model without a price costs what its family
  or the default does.
- **Noticed by**: a table older than 30 days. A price changed sooner, and a model at the default rate, by nothing.
- **The user sees**: a warning about old prices; estimates and spend limits off by the difference.
- **Where**: `11-monthly-spend-limits.py`, `12-price-freshness-prices.py`
- **Checked**: 2026-12-31, code

### A plan's API credits
- **We assume**: the amount and the day in the profile are right; a period runs from 00:00 UTC of that day; the credits
  are spent only through `orch`.
- **Noticed by**: only the provider's refusal ("credit balance is too low"). Credits spent elsewhere, or a period that
  begins at another hour, by nothing, until the operator types in the Console's figure (`orch balance … --set`).
- **The user sees**: more left than there is, and a forecast built on it.
- **Where**: `13-spend-accounting-costs.py`, `14-spend-during-run.py`, `adapters/claude-sdk`
- **Checked**: 2026-12-31, code

## Telegram

### Bot API answers
- **We assume**: `ok` with a `result` means delivered; 400, 401, 403 and 404 will not get better by trying again; 429
  names how long to wait; a pinned message that is gone answers with one of three known texts.
- **Noticed by**: every other answer is an error, kept and tried again a few times.
- **The user sees**: the last error in `orch telegram status` and nothing in the chat itself, where it would be missed.
- **Where**: `23-telegram.py`
- **Checked**: 2026-12-31, code

## Local models

### Ollama and LM Studio
- **We assume**: a cloud model is marked by `remote_model`, `remote_host` or a name ending in `cloud`; the servers report
  which models are loaded and with what context.
- **Noticed by**: an answer without a list of loaded models: then no model is unloaded, since it may be someone else's.
  A cloud model marked in another way is noticed by nothing.
- **The user sees**: a message that the server gave no usable answer; for an unmarked cloud model, nothing.
- **Where**: `adapters/_local_servers.py`, `16-local-lane.py`
- **Checked**: 2026-12-31, code
