---
description: Session activity — each session's work and idle intervals per day, what it waited for, and the sums
argument-hint: "[today | yesterday | YYYY-MM-DD | totals | <session id>]"
---
The operator wants to see the session activity: "$ARGUMENTS"

- Empty or "today" → `orch activity`. "yesterday" or a date → `orch activity --day YYYY-MM-DD`. "totals" →
  `orch activity --totals`. A session id or prefix → `orch activity --session <id>`.
- Show the work and idle intervals and the sums as printed, and the check that they add up to 24 hours.
- Add 1–2 takeaways: the longest waits and what they were for (the operator, a permission prompt, free memory).
  Details — `orch guide activity`.
- If the operator corrects a span ("I was reading the output 10:05–10:20, that was not idle"), record it with
  `orch activity fix 10:05-10:20 work --reason "<their words>"` and show the report again.
