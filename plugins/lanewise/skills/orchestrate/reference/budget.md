# Claude subscription budget: use it or lose it

The 5-hour window of a Claude subscription expires at its reset: what is not used by then is lost. API-billed
executors — `billing: api` in the registry (DeepSeek) and any profile with an API `key` — cost money per token. So
when the window is going to expire with a lot unused, work that would go to them should go to Claude instead.

The numbers are account-wide: every session on the account — other orchestrators, other projects, the apps — is
already in them. `orch` projects the 5-hour window at the **current pace**: the higher of the window average and the
pace of the last 30–60 minutes, measured back from the same snapshot (the base sample is at least 30 minutes old, so a
short burst is not extrapolated). A five-hour projection needs at least 60 minutes of the window behind it, at the
measurement, for Claude and Codex alike: before that only a used share that has reached the reserve counts, and
neither TIGHT nor SURPLUS is projected. The week is projected from its **recent pace**: what was spent in the last 7
days, across the reset, over those 7 days (`week_history`: at most one sample per 15 minutes, kept for 8 days). The
days before a reset say as much about the days ahead as those after it, so a new week is projected from the week
before instead of from its first hours, and every day of the week is in the pace once. With a shorter history the pace
covers what there is, from 6 hours up; with none it is the week's average. Hours a past week stood at 100% until its
reset are left out: nothing could be spent. The price of 7 days is a slower turn: after a change of habits the
projection follows over several days, while a burst still shows in the five-hour window. In the first 24 hours of a
week with under 24 hours of samples (a new installation, a long break) there is no projection. A limit reset inside the
week starts the pace anew: once 24 hours have passed since it (a day with its night, so that the burst a reset is often
used for does not set the pace), the recent pace and the week's average count from the reset; until then only the pace
of the last 7 days counts, mostly the one from before it. The block's `week pace` row says which. Each window has its own
measurement time; projections are anchored to it and do not improve merely as the numbers age. A
**reserve** is kept for sessions orch doesn't know about and as a safety margin: 10% of the 5-hour window, and for
the week a reserve that shrinks with the time left to the reset — `reserve × (time left / 7 days)`, floored at
1 point and never below a reserve of 0 (to a planned free reset, while one ends the week: see below). So a 10% weekly reserve is 10 at the start of the week, 5 at mid-week,
about 1.85 with 31 hours left, and 1 (the floor) in the last hour. The mode is in `orch status` / SessionStart, in the
heading of the Claude block (`🔵 Claude subscription — SURPLUS`, `🟡 … — TIGHT`, `🟢 … — OK`; a window at 100% reads
`🔴 … — TIGHT (exhausted)`, still TIGHT, and its `why` row names the window used up), with a row per window
(`5-hour window   40% now, ≈70% by 18:00 (in 2h 10m)`, `week   60% now, ≈80% by Fri 18:00`) and the advice on a
`→` line; it arrives as a `💡` event, the same block, when it changes. The `≈` figure is the share each window
reaches at its reset at that pace — the same number the mode is decided on — left out while no projection can be
computed (too early in the window, no rate) and never below the used share. A stale measurement keeps its projection,
since the mode still rests on it, and a `measured` row gives the measurement's age.

By default, among the slots that suit a task, subscriptions go before API-billed executors (DeepSeek, any profile with
a key): what stays unused at a reset is lost, and a balance is money. The modes adjust that order:

- **SURPLUS** — at least N % of the window (N = the `claude` profile's `surplus`, default 30) would expire unused
  beyond the reserve, and the weekly limit has room beyond its reserve. The block names the active orchestrator
  sessions and each one's share of the surplus: plan for your share, not for the whole. Until the reset shown:
  - a subtask still headed for an API-billed executor goes to the cheapest Claude slot that handles its difficulty
    (a subagent; in a session led by another model — `orch run claude`) — except the task types the active profile of
    an API-billed provider has in `prefer for` (an `→ except …` line names them): while that key has budget, they go to it first.
    When the key runs out, the profile's `fallback` takes over and its own `prefer for` (if any) applies instead;
  - Codex and the manual pool keep their tasks; on a tie between Claude and Codex, take Claude;
  - cross-review of Claude's code stays with Codex (DeepSeek only if Codex is unavailable);
  - don't spend for the sake of spending: no extra subtasks, no effort above what the task needs.
- **TIGHT** — the five-hour window reaches its (flat) reserve before reset (projected only once 60 minutes of the
  window have passed; a used share already at the reserve is TIGHT at once), or the weekly used share has reached its
  effective reserve, or the weekly projection reaches it after at least 24 hours of the week have been measured.
  Weekly TIGHT works even without current five-hour numbers; without a weekly reset only the used share counts. The
  line names the weekly limit, the basis the projection used (`N% projected from the week's average` or `N% projected
  from the last 7 d`) and the effective reserve, shown with what it comes from when it has shrunk (`reserve 2% (10%
  at the start of the week)`). The status line's mode part says `tight: week` (or `tight: week over reserve` for the
  used share, `tight: 5h` for a five-hour-only squeeze); the projection itself is shown beside the window, and only
  when it cannot be shown there does the mode text keep it (`tight: week N% projected`). Treat Claude as `low`: it goes after the
  API-billed executors, so work moves to another subscription with room, then to them. In the first 24 hours of a
  week its projection is shown but neither raises TIGHT nor blocks SURPLUS: it speaks of the week before, not of this one.
- **`🟢 … — OK` or no block** — the default order (too early in the window to tell — the first 60 minutes of a
  five-hour window — or no numbers).

`orch budget` shows the numbers, the active consumers orch knows of (Claude Code sessions with this plugin active in
the last 15 minutes, running `orch run claude` executors; sessions led by another model don't count) and the
thresholds. A Claude-led session that is waiting for an `orch run` it started (any provider) stays in that count while
the run lasts, although it sends no hook events meanwhile; a run from a session orch has not seen creates no entry.

## The week that would expire

The week has a surplus signal of its own. At the week's projection above, `100 − week reserve − projected` is the
share that would be unused at its reset; from the `claude` profile's `week_surplus` up (default 20, `off` disables it)
the Claude block adds a row `expiring   week ≈35% would expire unused at the reset (Wed 06:00)`. It needs a projection (not the
thin first day) and a weekly measurement no older than 20 minutes. It changes no mode: the 5-hour window still decides
SURPLUS and TIGHT, and its cap still binds.

**Against plan credits.** When the week would expire and the plan credits say `SURPLUS` (below), both are about to be
lost, and `orch status` (so the session start and the Telegram status too) adds a block naming the bigger loss:

```
🔵 Both would expire unused — SURPLUS
   Claude week    ≈$120 (35% of the week)
   plan credits   ≈$40
   → spend the Claude week first: give Claude work to Claude subagents before orch run claude-sdk
```

or `→ spend the plan credits first: give Claude work to orch run claude-sdk (it does not use the week)`. Follow it.
A `💡` event says the same when it appears or changes side.

**The pace that uses both.** With the burn of a task known, the block adds what it takes to use both:

```
   pace needed    ≈3 parallel Claude tasks: ≈2 on the subscription until Fri 12:00, ≈1 on the plan credits until Mon 00:00 · a task ≈$2.00/h at API rates, the last 7 days
   behind         the last 2 h: the week 0.7%/h of ≈0.9%/h needed; the credits $0.00/h of ≈$0.39/h needed
```

A task's burn is the cost per hour of the `claude` and `claude-sdk` runs of the last 7 days (at least an hour of them),
in week points through the value of a point; without it there are no pace rows. The pace needed is the whole room
left: the week all of it above the week reserve by its end, the credits all they hold above their reserve by the
period's end (at the current pace alone some of either would expire; this is the pace that uses it all). `behind` (the
last two hours' rise of the week and spend of the credits under what is needed; a run's cost spread over its time, so
only its last two hours count) is also a `💡` event, sent when the pace falls under 80% of what is needed and cleared
once back at 100%, at most once in 3 hours per session, as is `at most` below; a block that appears or changes side is
news at once, but one that went away (the credits crossed the $1 threshold) and returns on the same side within 3 hours
is not. A limit reset within the last two hours does not hide the rise since it: the rises are summed, a drop adds
nothing. When more tasks would be needed than run at once (the `claude` profile's `--opt parallel=N`, default 4), both
cannot be used: the row says `at most 4 at once`, and when the week is the bigger loss the advice is `→ stop drawing the
plan credits (their reserve stays): give the remaining Claude work to Claude subagents, not to orch run claude-sdk`.
Follow it; `orch` does not enforce it.

**Before the week ends.** 12 and 4 hours before the week ends (its reset, or a planned free reset), with 5% or more of
it unused beyond the week reserve at the current pace, the subscription block's `expiring` row, the status line (`⏳ ≈19%
of the week unused by 22:00`), Telegram and a `💡` hook event (once per mark) say so, with the pace that would use it:
`≈19% of the week would expire unused at the reset 22:00 (in 10h): ≈5 more parallel Claude tasks would use it`. A mark
is sent once per end: a reset time that moves by up to an hour is the same end, while the natural reset after a planned
free reset is another one, with its own reminders. The parallel tasks come from a burn of a task kept within the last
day; an older one is estimated again first (never under a lock).

- **The week's loss** is its unused share × the **value of a week point**: the Claude subscription's use at API rates,
  as `orch usage --daily` estimates it (API-key use left out), divided by the week points consumed over the same days,
  counted as work (a promotion's factor taken out). The days are the last 7 (from the first whole day of the samples,
  when they begin later), else the current week; under 10 points or with no estimate there is no value. It is estimated
  at most once an hour, and never by the status line. It sees only this machine's use, while the points are the whole
  account's: with other devices it comes out low.
- **The credits' loss** is the dollars that would expire.
- **Without a value per point** the shares are compared: the week's unused share against the expiring credits as a
  share of the credits left, and the block says so.

The dollars of the week are an API-rate equivalent and those of the credits are credits: compared, never added.

## The orchestrator's own limits

The budget mode decides where work goes; this watcher decides whether the orchestrator is about to lose its own
capacity before a limit resets. It reads the same snapshot and the same pace and projection (`window_pace`,
`week_rate`, `projected_at_reset`) — no second model of usage. A session led by another model (`ORCH_LEAD`) watches
that model's spend limit and account balance at its spend pace instead of Claude's windows.

- **A five-hour window** (shorter than a day) is at risk when its projection at the reset reaches 100%. The
  projection minimum applies: less than 60 minutes into the window is no risk.
- **A window of a day or more** (the week, a monthly spend limit, a prepaid balance, a manual spend counter) is at
  risk when it runs out before the reset *and* either in under `watch_horizon_h` hours or with under `watch_low` %
  left. Claude needs a projection; only a non-Claude spend limit or balance uses the low test without a pace.
  A balance has no scheduled reset: its exhaustion must be within the horizon or its remaining share low.
  A manual counter with no baseline watches its balance.
- **Early** (a window of a day or more with a reset: the week and a monthly spend limit — not a balance or a manual
  counter): both pace estimates (the recent pace and the window average) run out before the reset, the lower one at
  least `watch_early_share` % of the window length before it, and each estimate rests on at least
  `watch_early_min_data_h` hours of samples. The question says it is early and names both projected exhaustion times
  and the reset.

A question about a Claude window gives its projection at the reset as the status line shows it, from the same pace with
the same rounding, names that pace and says when it runs the limit out: `70% used → ≈118% by the reset at this pace
(the last 1d 6h), exhausted around Dec 04 09:32` beside the status line's `week 70% → ≈118% by Sat`. An early question
then adds the other estimate, which the status line does not show (`; at the week's average around Dec 04 05:41`);
`orch watch` gives the same figures. A planned free reset (below) ends the week here too, and one that has passed since the
measurement counts the week from 0% (`0% used (reset assumed Fri 09:30)`). A monthly spend limit reads the same way, though
the status line has no projection for it; a limit without a reset (a balance, a manual counter) has none.

Hooks ask per session. SessionStart and UserPromptSubmit print the question; PostToolUse adds it as context (at most
once per 2 minutes per session, a marker file); an unanswered question repeats after 15 minutes, not before. The operator
answers in that session with `orch watch answer …`:

- `pause` — record "paused until <reset>"; the session's UserPromptSubmit reminds to finish nothing new and answer
  briefly. The pause ends by itself at the reset, and the next hook says once "▶ … the pause is over"; other
  sessions are unaffected. A balance pause has no end time: it says "until the balance is topped up" and ends when
  the user answers `continue`, including when a spend limit is also at risk.
- `continue` — record the time and the used % of every limit at risk; ask again after `watch_ask_again_min` minutes
  or when one of those limits grew by `watch_ask_again_step` points, whichever first, while the risk persists. For
  the five-hour window, after `continue`, a risk counts only while the lower of its two pace estimates also projects
  100% before the reset; the window's reset ends the answer and that raised bar. Windows of a day or more keep their
  rule.
- `continue-session` — never ask again in that session.

`orch watch` shows every current limit with its used %, reset, projection at the reset, time to exhaustion and risk,
this session's standing answer and the settings in effect (`--json` for tools). The thresholds are the `claude`
profile's, next to the budget's: `orch profile set claude <name> --opt watch_horizon_h=2 --opt watch_low=5
--opt watch_early_share=15 --opt watch_early_min_data_h=24 --opt watch_ask_again_min=60 --opt watch_ask_again_step=10`,
then `orch profile use claude <name>` for a project or `--default`. `--opt watch=off` silences the watcher
(`watch_early=off` only the early rule). The answers live in `~/.lanewise/watch.json`, are removed at SessionEnd and
after 7 quiet days, and the status line only reads them: a paused session shows `⏸ paused until HH:MM`.

## Limit promotions and the free limit reset

Sometimes Anthropic or OpenAI lets usage count at a fraction for a while (half: the percentages rise half as fast, the
cap stays 100%) or gives a free limit reset to use before a deadline. `orch` cannot see an offer: when the operator
reports one, record it, with the announcement's own time zone, and show them the line it prints:

- `orch promo add claude --factor 0.5 --from 2026-12-21T11:00-08:00 --until 2027-01-03T16:00-08:00 [--note TEXT]`
  (`codex` too; a promotion covers all of a subscription's models). `orch promo` lists what is recorded, `orch promo
  remove claude --index N` drops a window. Keep an ended window for a week: the pace still looks back on its days.
- `orch promo reset claude --by 2026-12-24T23:59-08:00` for each free reset; `--used [--at WHEN]` marks it used,
  `--remove` drops it. `--plan "2026-12-25 09:30"` (Claude only) records when the operator means to use it (`--unplan`
  clears it, `--used` too): until then the forecast treats that moment as the week's end (the projection, what would expire, the
  plan credits' forecast, the reminders, and the week reserve, which shrinks toward it), the block adds `week end  the
  week ends at the planned reset Fri 09:30`, the status line `↺ free reset planned Fri 09:30`. Once the moment has
  passed, or the reset is marked used (`--used [--at WHEN]`), a measurement from before that no longer says where the
  week stands: until one after it arrives, the forecast assumes the reset was used then and counts the week from 0%
  at that time at the usual pace (`week  0% from Fri 09:30
  (assumed), …`, a row `week reset  assumed, not measured: …`, `↺ reset assumed Fri 09:30` on the status line).
- `orch promo daily codex --at HH:MM --until WHEN [--note TEXT]` when the operator says Codex resets every day for a
  while (a holiday, a promotion): `--at` is the earliest local time of day a reset is expected, `--until` when the
  daily resets end, `--remove` drops it. `orch promo` lists it (`codex  daily about 02:00 until Jan 4 09:00`). Only
  the operator records it; Codex only for now (`claude` is refused). The forecast ends the Codex week at the next
  expected daily moment when that comes first and lies before `until` (local wall clock, right across a clock
  change), so the week's projection, its shrinking reserve and TIGHT use that end, and what is left at it counts as
  expiring. Around the last expected moment P after the record was added: a fall of 5 points or more in
  `week_history` at a sample at or after P − 6 h, or the week standing under 5% at P (nothing to see), shows the
  reset and the end is the next daily moment; not seen and P less than 3 hours ago is still expected (the end is
  P + 3 h); not seen with a measurement taken 3 hours or more after P is missed, so the natural reset ends the week
  until a reset is seen again and the block says `reset  expected daily about 02:00, not seen this time`; not seen
  and no measurement since P: the end is the next daily moment. The week row notes `a reset is expected daily about
  02:00, until Jan 4`.

**The factor in the forecast.** A rise measured while usage counted half is twice the work, and the time ahead counts
at the factor it will have: the pace before the offer is not projected into it at the full rate, nor the halved one
beyond its end. Every projection uses it, for the week and the 5-hour window, Claude and Codex, the modes and the limit
watch. The subscription block's `offer` row says `usage counts ×0.5 until Jan 4 03:00` (from 24 hours before the start), the
status line `×0.5`.

**The free reset** clears the 5-hour and the weekly usage; their reset times stay. **Never use it yourself: only the
operator does, in claude.ai Settings > Usage.** While one is unused, the subscription block says `free limit reset
available until Dec 25 10:59 · claude.ai Settings > Usage`, the status line `↺ free reset by Fri`, and the pause question
adds that using it lets work simply continue: pass that on with the three answers. A `💡` event reminds 24 and 3 hours
before the deadline: tell the operator. It is worth most when the week's share is high and its natural reset still far,
or when a limit blocks work; little shortly before the weekly reset, which zeroes the week anyway. `orch` marks the
earliest one used when a reading shows the week 10 points or more lower under the same reset time. A Fable limit reset
looks the same: if it was that, record the free reset again.

## Where the numbers come from

Claude Code gives its status line command the subscription usage (`rate_limits`). Use `orch statusline` as the
status line once — in `~/.claude/settings.json`:

```json
"statusLine": {"type": "command", "command": "orch statusline"}
```

(or ask `/statusline` in Claude Code to set it). Every session that shows it adds samples to the shared history —
that is what the current pace and the session count are made of. To keep your own status line: `orch statusline
--then "<your command>"`. Without it the operator can tell you the numbers: "Claude: 40% of the session used,
resets at 18:00, week 60%" → `orch budget set --used 40 --resets 18:00 --week 60`.
Omitting `--week` preserves the weekly measurement time. Older snapshots fall back to their top-level `updated`.
Five-hour numbers older than 20 minutes cannot enable SURPLUS; TIGHT remains possible.

**Old readings and limit resets.** A session that comes back after a quiet spell shows its own old figures until its
first new response. A reading is judged whole, by the first of these that tells: a later 5-hour window is newer and an
earlier one older; a later week is newer; a reading without a current 5-hour window is old once the account has shown
one within the last 7 days, since every response then brings one; a share that is lower than the stored one in the same
window is older, the 5-hour share before the week's. So a newer 5-hour window or a higher share of it brings even a
lower week. An account that never shows a 5-hour window is judged by its week alone. Your `orch budget set` stands until
the next newer reading; when no reading has shown a 5-hour window yet, one without it that is 10 points or more off your
week waits until the window you named has passed. After a switch to an account without 5-hour windows,
`orch budget clear` starts afresh. Codex keeps its newest reading whatever the share.
A free limit reset lowers both windows and moves neither reset time, so its first reading looks old; it is saved when its week stands 10 points or more below where the week was as this
5-hour window opened, which no older reading of the window can show, and idle sessions' readings from before the reset
(their week at that share or above) are then dropped until the window passes. When the week was that low already at the opening (or no sample says), the
new figures show with the next 5-hour window; `orch budget set` corrects them at once.

A **limit reset** lowers a figure before its scheduled reset, in these ways: a free reset (above); Claude's own early reset (a new 5-hour
window, a lower week with the same reset time); a Fable limit reset ("Reset for free"), which refills the 5-hour
window and gives back to the week only what Fable models used, so the weekly figure drops part of the way (62% →
12%) and rises again in the same week; a promotional reset by Anthropic or OpenAI, which drops a figure to about
zero or starts a new window early. A Codex early reset (the week falls 5 points or more while its stored reset time
is still ahead) adds a row `reset   the week went back from 45% to 0%, seen …`, and one `💡` event tells each
session once, also when the mode did not change; a `lifted` row names the automatic `exhausted` blocks of that
account that were set before the reading and removed because both windows are now below 90% (manual blocks and
another account's stay). Lanewise counts consumption, never the drop: the recent weekly pace and the
week's average add up the rises within the window (the average from the window start; a drop adds nothing, hours
at 100% end at it); daily limit points count the same rises, and `orch usage --daily` lists what each reset gave
back (`2026-12-17: a limit reset gave back 50 points of the weekly limit`). A reset time that moves by seconds
between readings (Codex's) is the same window. A session paused until the scheduled reset is released when the
figure drops below the share it paused at, or a later window begins.
A reserve time already in the past is replaced by a warning instead of an obsolete clock time.
Before 0.62.0 idle sessions' old weeks could reach the history. The first reading with a current 5-hour window after the
upgrade takes them out, once: after a reset, a jump of 10 points or more, to no more than the share before the reset,
that a later reading takes back. The daily limit points are then folded again once.

**How current the numbers are.** Nothing fetches fresh numbers on its own: any request spends tokens and may open a
new 5-hour window, and a session that has just started should start nothing until you write. So the numbers are those
of the last measurement, which after a break can be hours old. Once a measurement is older than 20 minutes (or its
time is missing), the status line, the subscription blocks and the pause question say how old it is; where windows
of different ages are shown together, the age is the older one's:

- the status line appends `stale: 14h ago` (`stale: age unknown` without a time) to the Claude or Codex part,
  whichever windows it shows (the week alone too, once the 5-hour window has reset);
- the Claude subscription block (`orch status`, the session start, `orch budget`) gets a row `measured   14h ago ·
  stale: the next Claude reply refreshes it`, or `the next Claude reply or orch budget set refreshes it` for numbers
  you reported. With the 5-hour window reset since, it still shows the week and says when that window reset, since a
  new one may have opened unseen: `5-hour window   the last one reset at 09:10`;
- the Codex subscription block gives the date and age: `measured   Nov 12 23:57, 1d 14h ago · stale: the next Codex
  run refreshes it`. Over 20 minutes old, it is asked of Codex itself (no model runs): in the background at the session
  start, on a prompt and after a tool call during work, at once by `orch status`, `orch quota refresh` and
  `orch quota wait`. So this row means Codex gave no answer, or `ORCH_CODEX_LIMITS=off`;
- the pause question and `orch watch` say it after the used share: `44% used (measured 14h ago)`.

Account balances show their age as well: `account $0.47 (5m ago)` in the API keys block (on the phone only once it is
older than 30 minutes), `, 3h ago` in the status line. The session start tries to refresh an old
one in the background, a request to the provider's balance API that spends no tokens; `orch guide spend` says when
it doesn't.

## Settings (profile `claude`)

`orch profile set claude <name> --opt reserve=25 --opt week_reserve=15 --opt surplus=40 --opt week_surplus=30` (or
`surplus=off`, `week_surplus=off`), then
`orch profile use claude <name>` for a project or `--default`. "Keep more for my other sessions" → raise `reserve`.
With the `claude` profile `off` there is no surplus mode (Claude is not used at all).

## A Claude plan's API credits

A `claude-sdk` profile with `credits` adds a block to `orch status`, the session start and the Telegram status, and
the credits' state to the status line:

```
🔵 Claude plan credits — SURPLUS · Claude SDK@credits
   left    $72.40 of $100 until Dec 26 00:00 (in 4d 6h)
   pace    $1.10/day: ≈$68.00 would expire
   → give Claude work to orch run claude-sdk
```

The pace is this period's spend per day, counted
from the first use in the period (the earlier of the first recorded run and the Console figure's time; never before the
period's start; at least one day), not from the period's start. The period runs from 00:00 UTC on the profile's cycle day to the same moment a month later, shown in local
time. Credits spent outside `orch` are invisible to it: `orch balance claude-sdk@credits --set 92.77 [--at 00:39]`
types in the Console's figure, and the block then reads `left   $91.02 of $100 …` with a row `console   $92.77 at
00:39; left is that less orch's runs since`. Runs in progress count too (`running  2 runs, ≈$3.10 so far, counted
above`): each `orch run` lists itself in `~/.lanewise/runs_live.json`, priced from its `usage_live.json`, from every
session; a dead one counts until the sweep logs it. "Every session" means every session of this `~/.lanewise`: Windows
and WSL keep separate homes and see only their own runs, and a Codex run reports its cost only through its rollout
(counted $0 while it runs). Every dollar counts once: a run is in that list until its ledger line is written, and one
found in both is the ledger's. With a Console figure, a run already going when it was read counts only what it has
spent since: what it had spent by then is kept with the figure (exact for a figure typed in as it is read; for one
dated back with `--at`, estimated once, the run's cost spread evenly over its time). A figure stored by an older orch
holds no such amounts and counts those runs whole, so less is left, never more. Under a project's own spend limit (`orch spend limit <scope> N --project`) the credits' estimate
and the reserve see only that project's runs, while the credits are one balance for the key: keep plan credits on the
shared counter. The states:

- `SURPLUS` — no `TIGHT` Claude week is expected before the credits expire, and at least $1 above the reserve would
  expire: spend them now, Claude work first (`orch run claude-sdk`, the slots `claude-sdk/*`), ahead of subscriptions
  and other keys — unless the Claude week would expire too and is the bigger loss (The week that would expire). The
  `why` row says `no TIGHT Claude expected before Dec 27`. The week's forecast carries its own pace over the weeks
  after its reset (a planned free reset included, in whichever week it lies), by the rule the Claude block itself goes
  by (TIGHT and the weekly reserve, above): if the pace holds, the block of any later moment says `TIGHT` exactly in
  the hours the forecast expects. So a week that would run out is expected `TIGHT` from its 24th hour, not from the
  hour it runs out. `TIGHT` hours expected before the credits expire keep only what they can use: the hours × the burn
  of a Claude task (kept within the last day; else the credits' own pace per hour), less what the credits' own pace
  draws in those hours anyway; what would still be left over, when it is $1 or more above the reserve, is `SURPLUS`
  now (`pace   $4.00/day: ≈$11.33 would expire beyond what a TIGHT Claude can use`, `why   the TIGHT Claude expected
  from Thu 03:00 (≈20 h of it before Dec 27) can use ≈$40.00 of them; the rest has no use`). The week's measurement
  holds until that week's reset, however old: the used share only grows within a week, so it is a lower bound and the
  forecast starts from it now; the verdict does not change while Claude is idle (the 5-hour window keeps its own
  20-minute staleness). With an old measurement the two can differ until the next one: the Claude block shows the
  verdict as measured, the forecast counts from that share now. Without
  a week forecast (no status line, a measurement of a week that has reset since, a short history, Claude on a key), or
  without a burn to price the stretch, only the period's last 7 days are `SURPLUS`.
- `TIGHT` — at this pace they come down to the reserve before the period ends: use them only while Claude is `TIGHT`.
- neither (`keep them for the TIGHT Claude week expected from …`) — use them only while Claude is `TIGHT`; then they
  come before Codex and DeepSeek, and the Claude `TIGHT` advice names them.
- `🔴 … — TIGHT (exhausted)` (`at the reserve`, `used up`) / `🔴 … — TIGHT (blocked)` — nothing until the next
  period, or until the block ends; the `left` row says `none: blocked until Dec 27`, never an estimate.
- `🔴 … — TIGHT (disabled)` — the operator set them aside (`orch quota set … disabled`): what is left is still shown,
  and the `state` row says until when. Do not use them before that without asking.
- At 80% of the limit (the credits, or a lower spend limit) the block adds `→ <scope> is at 85% of its limit: orch
  spend`; its verdict stays the forecast's. A scope whose forecast cannot be computed still shows its spend, without a
  verdict, and a credits profile that stands in for another says so (`fallback   for … (at its limit)`).

**Never below zero.** The profile's `credits_reserve` (default $3; `orch profile set claude-sdk <name>
--credits-reserve 5`) stays untouched. `orch run` refuses a run whose likely cost does not fit above it beside what the
runs in progress of every session likely still spend (exit 75 `CREDITS_RESERVE`). A run's likely cost is its own cap
`--max-usd`, else the average of the model's last 10 runs on the key in 30 days, else (no such run) twice the reserve
(at least $6): give `--max-usd` to say less. A run in progress likely still spends that less what it has spent. The
check and the run's entry in `runs_live.json` are one step under the home lock, so runs started together see each other; a
run that cannot write its entry does not start. The check fails closed: a `runs_live.json` that cannot be read refuses the
start (exit 75, with the reason), a corrupt one (not UTF-8 included) is moved aside (`runs_live.json.corrupt`) and that
start is refused naming it, and a run in progress whose `meta.json` cannot be read (or whose entry names no folder) counts
at its likely cost; the status line and the hooks stay silent about it. `--force` bypasses none of this: it is money.
Credits with no money for a run count as exhausted for the profile's `fallback`, which then takes over: at their
reserve or used up by orch's count, or as the provider says (its refusal blocks them until the period ends), and when
blocked by hand (`orch quota set`). A block that passes by itself before the period ends (a rate limit, a model at
capacity) moves nothing: the runs are refused until it passes. A refusal names the fallback only for credits with no
money; a run that merely does not fit is no reason to move. A run in progress stops (exit 75 `SPEND_LIMIT`) when the
runs on the key from every session, its own cost included, reach the reserve, or (exit 75 `RUN_CAP`) at its own
`--max-usd`; with several reached at once it names the widest: the reserve, then the spend limit, then its cap. The
check is made every 15 seconds on what the runs have reported by then; one that cannot be made (a file being replaced)
is skipped, and the next one checks again. A run whose `orch` was killed while its executor ran on (POSIX: the executor has a
process group of its own) counts as running while that recorded process does, and the sweep, or a reserve stop of
another run (after its own), stops those process groups together: SIGTERM to each, one wait of at most 3 seconds in all,
then SIGKILL to each group, members that ignore SIGTERM included (the adapter's own stop grace is for `orch`'s stop of
its own run). It stops only a process recognised exactly by what its run recorded at launch, the boot's id and the
process's start in clock ticks (which no clock step moves), in the same pid namespace and WSL distro, never one found by
name; a run of another distro is left to that distro's own sweep, and where nothing was recorded (macOS has no `/proc`,
an older `orch`) the process is left running and its run logged once quiet. A child that left the group (`setsid`) is
not stopped. An `orch` that is a zombie counts as gone. With under 15% left and a Console figure over an hour old (or
none), or runs spending on one over six hours old, the block, the status line (`Console figure?`) and Telegram ask for a
fresh one: `→ read the Console's figure and type it in: orch balance claude-sdk@credits --set AMOUNT`. Ask the operator
for it. The provider's "credit balance is too low" remains the last line of defence.

## Codex subscription limits

Codex writes its own rate limits into its session logs, `$CODEX_HOME/sessions/YYYY/MM/DD/rollout-*.jsonl`
(`CODEX_HOME` defaults to `~/.codex`; a profile with `--home` is another account with its own entry). The format
is undocumented, so `orch` parses it defensively and treats any surprise as "no data" — never an error or noise.
It reads only the newest files and just a tail of each, and refreshes at most once a minute from the status line
and once after every `orch run codex`.

The limits appear as a block after the Claude ones in `orch status`:

```
🟡 Codex subscription — TIGHT
   5-hour window   81% now, ≈96% by 18:28 (in 1h 40m)
   week            95% used, resets Nov 04 21:08
   measured        14:46
   → treat Codex as low; offload to other providers
```

A 5-hour window no request has begun has no reset time yet (Codex reports 0% and "now + 5 hours", which moves with every
question): the row reads `0% used, not started: 5 hours from the first request`, the status line `5h 0% not started`.

The mode reuses the Claude thresholds (`reserve`, `week_reserve` from the `codex` profile, default 10): **TIGHT**
when a window's used share is at or above its cap, or its projection at reset is, with the same rule that a weekly
projection counts only after 24 h of the week and a five-hour projection only after 60 minutes of its window. Codex
keeps its own `week_history` in its cached entry, so its weekly projection and the shrinking effective reserve work
exactly as for Claude. A recorded daily reset (`orch promo daily codex`, above) ends the week at its next expected
moment: the week's projection, its reserve and TIGHT go to that end, and the row notes `a reset is expected daily
about 02:00, until Jan 4`; a missed one adds `reset  expected daily about 02:00, not seen this time` and leaves the
natural reset. Treat Codex as `low` then — offload to
other providers; a window at 100% reads `🔴 Codex subscription — TIGHT (exhausted)` with a `why` row naming it.

Codex has a **SURPLUS** mode too: when the block is not TIGHT, the week's end (natural or daily) is at most 24 hours
away, the weekly measurement is fresh (not stale), there is a pace, and the share left beyond the week reserve at
that end is at least `week_surplus` (a `codex` profile field like `reserve`, default 20, `off` turns it off), the
verdict is `🔵 Codex subscription — SURPLUS` with the advice `until 02:00 give Codex the work that waits for it,
reviews first: ≈61% of the week would expire`, and the status line says `surplus: Codex first` (`surplus` where a key
profile's `prefer for` holds). A warm 5-hour window still decides TIGHT over it: one at its reserve keeps the block
TIGHT. The block and its `💡` event only appear with current data and while the `codex` profile isn't `off`;
`orch run codex` itself is not blocked by this (real exhaustion is still the adapter's exit 75).

The status line shows the limits on a line of their own, and a further `Session in/out:` block with this session's
tokens per account: one account per line, the first on the heading line and each further one indented by two spaces.
Each counter is input and output, then the cache reads as `+N cache` (`Claude 370k/111k +28M cache`), left out
when an account had none. One counter per profile label (`Codex`, `Codex@work`, `DeepSeek@client`,
`DeepSeek@personal`), never a sum over a provider's accounts. The session's own Claude thread counts as `Claude`, or
under its key profile's label when it bills to a key. Each account's line carries the API-billed scope of the same
name active in the directory, always, in parentheses after the counter: `DeepSeek@client 1.5M/988k (est. $1.47/$10,
account $15.09)` (our estimate and limit, then the provider's figure for the account once one was fetched, with
`, 3h ago` once it is old; `orch guide spend`). A scope with money but no tokens in this session follows the counters
on a line of its own (`DeepSeek@client (est. $1.47/$10, account $15.09)`), and with no session tokens at all the block
is only those, with no `Session in/out:` heading. While a provider's active profile is a fallback it says so inside the
parentheses:
`DeepSeek@personal 1.5M/988k +28M cache (fallback: DeepSeek@client at its limit; est. $0.99/$12, account $9.73)`
(the cause: `at its limit`, `exhausted` or `disabled`). None of this costs tokens: the status line never reaches the
model.

## The status line format

Every provider's part of the status line is built the same way, as
`name · 5h N% → ≈P% by HH:MM · week N% → ≈P% by <day> · [offers] · [N session(s)] · mode · stale: age`, with any part
that has no data left out. The offers are a limit promotion's marks: `×0.5` (`×0.5 from 22:00` in the 24 hours before
it starts) and `↺ free reset by Fri`. `N%` is the share used now; `→ ≈P% by …` is the share the window reaches by its reset at
the current pace — the budget's own projection, never below the used share — and the reset itself: the time for the
five-hour window; for the week the time when it resets today, the weekday within the next six days (`by Wed`), else
the date (`by Nov 22`). The projection is left out when it cannot be computed (too early in the window, no rate):
the five-hour part then reads `5h N% until HH:MM` and the weekly one just `week N%`. A stale measurement keeps it,
and the `stale: <age>` at the end dates it with the used share:

- the Claude part is `Claude <model> · 5h 40% → ≈70% by 18:00 · week 60% → ≈80% by Wed · 3 sessions · surplus:
  Claude first` (a session led by another model shows the model's display name with no `Claude ` prefix);
- the Codex part is the model of the last `turn_context` event in the same rollout file that gave the limits, except
  the internal `codex-auto-review` step, which is skipped (`Codex GPT-6.1 Terra · 5h 81% → ≈90% by 18:28 · week
  95% · tight: week over reserve`; just `Codex` when no model is logged, an unknown model id as-is). It has no session
  count.
- the mode text is the same on both (`tight: 5h`, `tight: week`, or `tight: week N% projected` when the week's
  projection is not shown beside the window, `tight: week over reserve`; Claude also `surplus: Claude first`, Codex
  `surplus: Codex first`, or just `surplus` where a key profile's `prefer for` holds), and both append
  `stale: <age>` once the older measurement of the windows shown is older than 20 minutes.
