# Session activity: work and idle time

The plugin's hooks record, for every interactive session, when it works and when it only waits. Nothing is needed from
you for the totals; this section covers the two cases where you know more than the hooks.

**The rule.** Idle: the session only waits for the operator's message, a permission prompt, a question dialog, a limit
or its reset, or a background task that itself only waits (free memory, a limit, a timer, the operator). Work:
everything else while it runs: turns, tool calls, and background tasks that do the work (a test or CI run, an
executor, a subagent, a build). Not running: no Claude Code process for the session.

**Background tasks.** When you start a background shell or monitor, the hook tells you, in the same turn, how the task
counts while the session waits, and by what (its type, its words, its command or the default). A shell whose whole
command is `orch quota wait …` waits, whatever its description says. If a class is wrong, correct it once:
`orch activity mark <task-id> wait` (it only waits), `orch activity mark <task-id> work` (it works) or
`orch activity mark <task-id> operator` (it waits for the operator: their file, answer or approval).

**What a wait waited for.** An idle stretch after a turn is put down to the background task started last that waits on
something it names: a shell task counted as waiting, or a monitor whose description starts with "Wait"/"Poll" and names
what it waits for. A monitor that names nothing (an artifact's live updates and similar watchers) never gives a cause,
so describe a waiting monitor by what it waits for ("Wait for the limit reset"). The wait is the operator's when that
task's words name them ("Wait for the operator's RESULT.md") or it is marked `operator`; with no such task, it is a
limit the hooks saw, a scheduled wake-up, else the operator. When the task ends, the cause changes there. Another
session's message is what a wait awaited only when the turn before it sent one (the wait was for the reply).

**A task that first waits, then works** (waits for free memory, then runs the suite): start it as waiting, and have
the script run `orch activity mark work` when the work begins (and `orch activity mark wait` if it waits again). Without
a task id the mark sets the class of the background shell tasks running at that moment, across turns, until they end
or a later mark — never a monitor's, which outlives the script; with none running, it switches only the wait open then,
until the next turn. A script that waits for the operator runs `orch activity mark operator`.

**A foreground command that only waits** counts as idle when its description starts with "Wait"/"Sleep"/"Poll" and names
what it waits for: free memory, a limit or its reset, the operator ("Wait for 9 GB of free memory for the CI"). Name a
command that does work as work ("Run the suite").

**Reasons (optional).** `orch activity note "<what the session waits for>"` attaches a reason to the wait that is open
now, or else to the next one. Use it for a wait whose cause the report could not know (the operator's signal on X).

**The operator's corrections.** When the operator says a past wait was not idle (they were reading the session's
output, thinking, gathering what to answer, or name the time their own work on the answer began), record it:
`orch activity fix HH:MM-HH:MM work --reason "<their words>"` (`--day YYYY-MM-DD` for another day, `--session ID` for
another session; `idle` for the reverse). It counts as work, marked as the operator's time, also over a span the report
cut out as the computer's sleep (the operator knows it was awake); ask for the span if they did not give it.

**In the status.** `orch status set yesterday=on today=on` adds the work and idle time of those days to `orch status`
and the pinned Telegram status (`orch guide settings`). `overlap=on`, the default, adds up each session's own time;
`overlap=off` gives the report's "All N sessions": work while at least one works, idle while the running ones all wait.

**The report.** `orch activity` (today, this project): every work and idle interval, what each wait was for, the sums,
the time the session did not run, and a check that they add up to the day (24 hours; 23 or 25 when the clocks
change). `--day`, `--since`/`--until`, `--days N`, `--session ID`, `--project PATH`, `--under PATH`, `--totals`,
`--json`. A session without hook lines (older, or before the plugin was updated) is estimated from its transcript and
marked so; there a call the operator allowed at a prompt is idle, one that needed no prompt works, `/exit` ends the
run, and only a long call whose entry does not say how it was allowed is "undecided". A wait while a background task
works is work, within a turn too. The idle time is also summed by what was awaited (see above); a wait on the operator
that came through a task names it ("via <task>"). While the computer slept (the
system log's sleep spans) no session ran: that time is "computer asleep", within the time not running. Windows' modern
standby may let processes run, so within a sleep span the stretches where any session's activity lines follow each
other within 10 minutes count as awake.
`orch usage --daily` adds the sums for its days next to the tokens: each session's own work and idle time added up,
by what was awaited, and all sessions together.
