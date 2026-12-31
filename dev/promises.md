# What Lanewise promises

At most twelve promises, in the words of someone who uses the plugin, not of its code. A review of a change that
matters starts here ([CONTRIBUTING.md](../CONTRIBUTING.md#reviews)): first the ways a promise can break, then the code.
A promise says what the user may rely on, including when a source outside the plugin answers wrongly, late or not at
all. It is kept in every setting unless it names one.

1. **A number is right, or it says that it is not.** A limit, a balance, a spend or a time that `orch`, the status line
   or Telegram shows is what holds now, or it carries its age, or it reads "unknown" or "estimated". It is never an
   old figure that looks current.
2. **The same figure everywhere.** The status line, `orch status`, Telegram and an event name the same state at the
   same time. Where one of them leaves something out, that is said in the documentation.
3. **Advice that can be followed.** "Give Codex the work", "treat Claude as low" or a forecast rests on every limit
   that applies, the 5-hour window and the week, and names an amount that can really be used.
4. **Money stops where I said.** No run starts beyond a spend limit, a reserve or a session budget, and one that
   reaches it is stopped. What may be spent past it is the last step of a run already under way.
5. **My rules for executors hold.** A provider, a model, an effort or writing that a profile forbids is refused by
   `orch` itself. It is refused too when the profiles cannot be read.
6. **A key goes only where it belongs.** Its value is never shown, logged or sent to Telegram, and reaches only the
   adapter that declares it.
7. **A private file stays on this machine.** Nothing on the private list, and no text taken from it, reaches a cloud
   model by any way `orch` or its guard handles. What the guard cannot judge it refuses.
8. **My work is not lost.** `orch` deletes or overwrites no file it did not make. Parallel writers do not touch each
   other's folders. An interrupted run leaves its log, and its cost is counted.
9. **I learn what needs me.** A finished or stuck task, a limit running out, a limit reset and a question waiting for
   me are told once, soon, and not again and again. A message that could not be sent leaves a trace I can find.
10. **It does not get in the way.** A hook or the status line does not break, block or noticeably slow a session. The
    one exception is the private-path guard, which refuses when in doubt.
11. **Nothing is left behind.** When `orch` ends, stops or is stopped, no process of its own goes on running, and
    uninstalling lists what stays.
12. **Nothing happens unseen.** Every request `orch` makes on its own is named in [PRIVACY.md](../PRIVACY.md) and can be
    turned off. Manual agents (Antigravity) are never driven by a program.

A new promise replaces or joins an old one: a list too long to hold in mind is not read. Changing one is the
maintainer's decision.
