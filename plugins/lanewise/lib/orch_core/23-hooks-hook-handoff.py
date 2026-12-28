# ───────────────────────── hooks (orch hook) and handoff wait, show, done, close ─────────────────────────

def notify(message):
    """Optional desktop notification: set ORCH_NOTIFY_CMD to a command that takes the message as $1."""
    import subprocess
    cmd = os.environ.get("ORCH_NOTIFY_CMD")
    if not cmd:
        return
    sh = find_bash() if IS_WINDOWS else "/bin/sh"
    if not sh:
        return
    try:
        subprocess.run([sh, "-c", cmd + ' "$1"', "orch-notify", message], timeout=15,
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    except Exception:
        pass


def hook_input():
    try:
        raw = sys.stdin.read() if not sys.stdin.isatty() else ""
        return json.loads(raw) if raw.strip() else {}
    except Exception:
        return {}


def cmd_hook(a):
    """Claude Code hook entry point. Never fails: any error -> silent exit 0 (the private-path guard alone fails closed)."""
    if a.event == "private-guard":
        return private_guard_main()      # also inside a worker: a Claude-based executor is guarded like the session
    if os.environ.get("ORCH_WORKER"):
        return 0      # inside a worker the plugin (if loaded at all) must stay silent: events belong to the orchestrator
    try:
        data = hook_input()
        learn_session_id(data)
        if data.get("cwd") and not os.environ.get("ORCH_PROJECT_DIR") and not os.environ.get("CLAUDE_PROJECT_DIR"):
            os.environ["ORCH_PROJECT_DIR"] = data["cwd"]
        sid = data.get("session_id") or session_id()
        activity = activity_record(a.event, data, sid)     # first: Claude Code cancels a hook past its timeout
        telegram_hook(a.event, data, sid)     # early too: a digest or a waiting notice is queued, never sent here
        if a.event in ACTIVITY_ONLY_EVENTS + ACTIVITY_RETIRED_EVENTS + TELEGRAM_ONLY_EVENTS:
            return 0
        if a.event == "session-end":
            forget(sid)               # no longer a Claude consumer
            log_session(data)         # usage snapshot of the main thread + subagents; silent
            daily_maintenance(sid, ended=True)   # SessionEnd folds its own counter even inside the maintenance gap
            try:
                fallback_forget(sid)  # its fallback entry (and any expired one) must not outlive the session
            except Exception:         # a busy lock costs only this cleanup, never the hook
                pass
            try:
                watch_forget(sid)     # neither must this session's watch answer
            except Exception:
                pass
            activity_prune()          # activity files untouched for 60 days; one directory listing
            return 0
        has_state = (project_dir() / state_dir_name()).exists()
        if private_lead():
            return private_lead_hook(a, sid, has_state, activity)
        entrypoint = os.environ.get("CLAUDE_CODE_ENTRYPOINT") or ""
        if not entrypoint.startswith("sdk"):
            # an active instance (for the budget's consumer count); a headless run doesn't count. With the channel
            # plugin's state folder: a second session on the same bot is warned at its start
            heartbeat(sid, telegram=telegram_channel_key())
        try:
            session_budget_hooks(project_dir())
        except Exception:             # a budget problem must not cost this hook its other work
            pass
        if a.event == "session-start":
            out = io_capture(lambda: cmd_status(SimpleNamespace(brief=True)))
            print(out.rstrip())
            print("Route tasks to models with the lanewise:orchestrate skill "
                  "(registry — at the path above; availability — `orch status`).")
            try:                      # a detected lead has already started: the spend check is a warning only
                warning = detected_lead_spend_line()
                if warning:
                    print(warning)
            except Exception:
                pass
            budget_event(sid, announce=False)        # the status above already shows the budget mode
            codex_event(sid, announce=False)         # record the Codex mode so a change later raises a 💡 event
            spend_event(announce=False)              # record the 80%/100% spend thresholds so a change later raises 💡
            fallback_event(announce=False)           # record a move to a fallback profile so the way back raises 💡
            try:
                watch = watch_event(sid, "session-start")     # a limit may already be about to run out
                if watch:
                    print(watch)
            except Exception:         # a watch problem must not cost the session's status
                pass
            shared_bot = quietly(telegram_session_warning, sid)
            if shared_bot:
                print(shared_bot)
            balance_start_refresh()     # a stale balance is fetched by a detached process, not awaited
            codex_start_limits_refresh()     # nor is Codex asked for its limits here, when the figure is old
            quietly(session_paid_via_note, sid, project_dir())
            daily_maintenance(sid)      # the daily totals: the limit samples and a crashed session's counters
            return 0
        if a.event == "user-prompt":
            quietly(session_paid_via_note, sid, project_dir())
            balance_start_refresh()     # every key with a balance API, not only this directory's
            codex_start_limits_refresh()
            daily_maintenance(sid)
            spending = spend_event()    # refresh the existing spend cache before the watcher's read-only projection
            try:
                watch = watch_event(sid, "user-prompt")       # the pause reminder, its end, or the question
            except Exception:
                watch = None
            events = [e for e in [budget_event(sid), codex_event(sid), watch] if e] + spending + fallback_event() \
                + (check_events(mark=True) if has_state else [])
            events += quietly(week_remind_event) or []      # the week ends within 12 h with much unused: once a mark
            events += quietly(promo_event) or []      # last: a reminder is given once, so nothing may fail after it
            if events:
                print("Lanewise — events since the last message:\n" + "\n".join(events))
            telegram_changes(sid, events, watch, data.get("transcript_path"))     # the same strings, queued
            return 0
        if a.event == "post-tool":
            codex_start_limits_refresh()     # on a tool call too, when the figure is old; nothing fresh or in a worker
            spending = spend_event()
            try:
                watch = watch_event(sid, "post-tool")         # a question, or the pause's end; at most once per 2 min
            except Exception:
                watch = None
            events = [e for e in [budget_event(sid), codex_event(sid), watch, activity] if e] + spending \
                + fallback_event()    # on a change only; `activity`: a background task just started, and its class
            if has_state:
                stamp = state_dir() / ".last_hook_check"
                last = stamp.stat().st_mtime if stamp.exists() else 0
                if time.time() - last >= a.throttle:
                    stamp.touch()
                    events += check_events(mark=True, fast=True)
            events += quietly(week_remind_event) or []
            events += quietly(promo_event) or []      # last, as above
            telegram_changes(sid, [e for e in events if e is not activity], watch, data.get("transcript_path"))
            if events:
                print(json.dumps({"hookSpecificOutput": {
                    "hookEventName": "PostToolUse",
                    "additionalContext": "Lanewise — event:\n" + "\n".join(events)}},
                    ensure_ascii=False))
            return 0
        if not has_state:
            return 0
        if a.event == "stop":
            events = check_events(mark=True)
            if events:
                print(json.dumps({"decision": "block", "reason":
                    "Lanewise: manual lane events came in while you were working. Handle them per the "
                    "lanewise:orchestrate skill (integrate the result / remind / pool / reassign), then "
                    "continue:\n" + "\n".join(events)}, ensure_ascii=False))
            return 0
    except Exception:
        return 0
    return 0


def private_lead_hook(a, sid, has_state, activity):
    """The hooks of a private session (orch launch local): its status, the manual lane's events and the activity
    record; nothing about the Claude, Codex or API budgets, which it may not use, and nothing for Telegram. The session
    is no Claude consumer."""
    if a.event == "session-start":
        print(io_capture(lambda: cmd_status(SimpleNamespace(brief=True))).rstrip())
        print("Route tasks with the lanewise:orchestrate skill: in this private session only `orch run local` runs "
              "(orch guide lead, Local lead).")
        daily_maintenance(sid)
        return 0
    if a.event == "user-prompt":
        daily_maintenance(sid)
        events = check_events(mark=True) if has_state else []
        if events:
            print("Lanewise (private session) — events since the last message:\n" + "\n".join(events))
        return 0
    if a.event == "post-tool":
        events = [activity] if activity else []
        if has_state:
            stamp = state_dir() / ".last_hook_check"
            last = stamp.stat().st_mtime if stamp.exists() else 0
            if time.time() - last >= a.throttle:
                stamp.touch()
                events += check_events(mark=True, fast=True)
        if events:
            print(json.dumps({"hookSpecificOutput": {
                "hookEventName": "PostToolUse",
                "additionalContext": "Lanewise (private session) — event:\n" + "\n".join(events)}}, ensure_ascii=False))
        return 0
    if a.event == "stop" and has_state:
        events = check_events(mark=True)
        if events:
            print(json.dumps({"decision": "block", "reason":
                "Lanewise: manual lane events came in while you were working. Handle them per the "
                "lanewise:orchestrate skill, then continue:\n" + "\n".join(events)}, ensure_ascii=False))
    return 0


def io_capture(fn):
    import io
    buf, old = io.StringIO(), sys.stdout
    sys.stdout = buf
    try:
        fn()
    finally:
        sys.stdout = old
    return buf.getvalue()


@locked("project")
def wait_poll(targets, any_task):
    metas = {m["id"]: m for m in all_metas()}
    if targets:
        watch = []
        for hid in targets:
            if hid not in metas:
                raise SystemExit("orch: handoff %s not found" % hid)
            watch.append(metas[hid])
    else:
        watch = [m for m in metas.values() if not m.get("archived") and (
            result_status(m) not in TERMINAL + ("OFFERED",) or (
                result_status(m) in TERMINAL and result_status(m) not in ("CANCELLED", "REASSIGNED")
                and not (m.get("notified") or {}).get("final")))]
    for m in watch:
        st = result_status(m)
        if st in TERMINAL:
            mark_final(m, st)
            save_meta(m)
            return m, None, [x["id"] for x in watch]
    pooled = [m for m in metas.values() if not m.get("archived") and result_status(m) == "OFFERED"]
    event = pool_event([m for m in metas.values() if not m.get("archived")]) if any_task and pooled else None
    return None, event, [m["id"] for m in watch + (pooled if any_task else [])]


def cmd_handoff_wait(a):
    deadline = time.time() + parse_duration(a.timeout, "m") if a.timeout else None
    targets = [h.upper() for h in a.ids]
    if not targets and not a.any:
        raise SystemExit("orch: pass handoff IDs or --any")
    while True:
        m, event, watch = wait_poll(targets, a.any)
        if m:
            st = result_status(m)
            print("%s: STATUS %s — %s\n%s" % (m["id"], st, m["title"], result_excerpt(m)))
            notify("Lanewise: %s — %s (%s)" % (m["id"], st, m["title"]))
            return 0 if st == "DONE" else 2
        if not watch:
            print("No manual tasks to wait for.")
            return 0
        if event:
            print(event)
            notify("Lanewise: manual pool check — nothing taken for a while")
            return 3
        if deadline and time.time() >= deadline:
            print("TIMEOUT: not finished: %s. Check orch handoff list; reassign if needed." % ", ".join(watch))
            return EXIT_TIMEOUT
        time.sleep(a.interval)


def cmd_handoff_show(a):
    m = load_meta(a.id.upper())
    print(operator_card(m))
    print("\nState: %s" % effective_state(m))
    if m.get("task_path"):
        print("TASK:   %s\nRESULT: %s" % (m["task_path"], m["result_path"]))
    if Path(m["result_path"]).exists() or m.get("manual_status"):
        print("\n" + result_excerpt(m, 80))
    return 0


@locked("project")
def cmd_handoff_done(a):
    m = load_meta(a.id.upper())
    st = a.status.upper()
    if st not in TERMINAL:
        raise SystemExit("orch: status must be one of %s" % ", ".join(TERMINAL))
    rp = Path(m["result_path"])
    current = result_status(m)
    if current in TERMINAL and (m.get("reclaim") or {}).get("kind") and not m["reclaim"].get("finished"):
        finish_reclaimed(m["id"], st)      # the orchestrator executed a reclaimed pooled task another way
        print("%s: the reclaimed task is finished (%s)%s" % (m["id"], st, "; the next pooled task may be reclaimed"
                                                             if m["reclaim"]["kind"] == "next" else ""))
        return 0
    if current in TERMINAL and not a.force:
        print("%s is already %s" % (m["id"], current))
        return 0
    m["manual_status"] = st
    m["manual_note"] = a.note or "marked manually by the operator"
    m["closed"] = iso(now())
    mark_final(m, st)        # orchestrator did this itself — no hook event
    if st in ("CANCELLED", "REASSIGNED"):
        if rp.parent.exists():
            rp.write_text("STATUS: %s\n\n%s\n" % (st, m["manual_note"]), encoding="utf-8")
    save_meta(m)
    print("%s → %s (%s)" % (m["id"], st, m["manual_note"]))
    return 0


def cmd_handoff_close(a):
    with state_lock(state_dir(create=True) / ".state.lock"):
        m = load_meta(a.id.upper())
        m["archived"] = iso(now())
        save_meta(m)
    if a.remove_worktree and m.get("branch"):
        r = git(["worktree", "remove", "--force", m["workdir"]], project_dir()) if a.force else \
            git(["worktree", "remove", m["workdir"]], project_dir())
        print("worktree removed" if r and r.returncode == 0 else "worktree remove failed: %s" % (r.stderr.strip() if r else "git?"))
    elif a.remove_worktree:
        print("nothing to remove: %s ran in the project folder, without a worktree" % m["id"])
    print("%s closed." % m["id"])
    return 0


