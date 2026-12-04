# Session activity: work and idle time

The plugin's hooks record, for every interactive session, when it works and when it only waits. Nothing is needed from
you for the totals; this section covers the two cases where you know more than the hooks.

**The rule.** Idle: the session only waits for the operator's message, a permission prompt, a question dialog, a limit
or its reset, or a background task that itself only waits (free memory, a limit, a timer, the operator). Work:
everything else while it runs: turns, tool calls, and background tasks that do the work (a test or CI run, an
executor, a subagent, a build). Not running: no Claude Code process for the session.

**Background tasks.** When you start a background shell or monitor, the hook tells you, in the same turn, how the task
counts while the session waits, and by what (its type, its words or the default). If that is wrong, correct it once:
`orch activity mark <task-id> wait` (it only waits) or `orch activity mark <task-id> work` (it works).

**A task that first waits, then works** (waits for free memory, then runs the suite): start it as waiting, and have
the script run `orch activity mark work` when the work begins (and `orch activity mark wait` if it waits again). Without
a task id the mark switches this session's current wait, from that moment until the next turn.

**A foreground command that only waits** counts as idle when its description starts with "Wait"/"Sleep"/"Poll" and names
what it waits for: free memory, a limit or its reset, the operator ("Wait for 9 GB of free memory for the CI"). Name a
command that does work as work ("Run the suite").

**Reasons (optional).** `orch activity note "<what the session waits for>"` attaches a reason to the wait that is open
now, or else to the next one. Use it for a wait whose cause the report could not know (the operator's signal on X).

**The report.** `orch activity` (today, this project): every work and idle interval, what each wait was for, the sums,
the time the session did not run, and a check that they add up to the day (24 hours; 23 or 25 when the clocks
change). `--day`, `--since`/`--until`, `--days N`, `--session ID`, `--project PATH`, `--under PATH`, `--totals`,
`--json`. A session without hook lines (older, or before the plugin was updated) is estimated from its transcript and
marked so; there a long foreground command is "undecided": a transcript cannot tell a permission prompt from the
command running. `orch usage --daily` adds the sums for its days next to the tokens: each session's own work and idle
time added up, and all sessions together.
