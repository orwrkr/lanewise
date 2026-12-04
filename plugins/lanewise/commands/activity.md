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
