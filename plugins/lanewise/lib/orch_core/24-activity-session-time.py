# ───────────────────────── session activity: work and idle time (orch activity) ─────────────────────────
#
# Every interactive Claude Code session the plugin is loaded in appends one line per hook event to
# ~/.lanewise/activity/<session id>.jsonl: the time, the event and the few fields that classify it — never a prompt,
# a tool input, a command or assistant text. `orch activity` turns the lines into intervals per local day:
#   idle        — the session only waits: for the operator's message, a permission prompt, a question dialog, a limit,
#                 or a background task that itself only waits (for free memory, a limit, a timer, the operator);
#   work        — everything else while it runs: turns, tool calls, background work (a test or CI run, a subagent);
#   not running — no Claude Code process for the session: between SessionEnd and a resume, outside its life;
# the three add up to 24 hours a day. What an idle stretch waited for: the background task started last that waits on
# what it names (a shell task in class wait; a monitor whose words start with Wait or Poll and name it, or one marked),
# the operator where those words or a mark say so; else a limit the hooks saw, a scheduled wake-up, else the operator.
# A monitor that names no wait (an artifact's live updates) never gives a wait its cause. The transcript refines the lines while it exists (the exact start of a turn a
# background task's report began, a question dialog, the end of a background task, /exit); a session with no lines at
# all is estimated from its transcript alone, and the report says so. The operator's corrections of past spans
# (`orch activity fix`) are lines too, applied over the intervals and marked as theirs, a span cut as sleep included.
# While the computer sleeps (Windows' sleep or hibernation; a Linux suspend; a Mac's sleep) every process is frozen,
# so a session open then does not run: the system log's sleep spans are cut out of the intervals and shown as
# "computer asleep" within the time not running, whether a session was open or not. Windows' modern standby
# (Kernel-Power 506 to 507) is a low-power idle, not a freeze: on AC power processes may run through it. So within a
# sleep span the stretches where the activity lines of any session on the machine follow each other within
# ACTIVITY_STANDBY_GAP_MIN minutes count as awake; a frozen computer writes none, so a real sleep stays whole.
# One writer per session, so no lock: a line is one small append, written before the hook does anything else, since
# Claude Code cancels a hook that runs past its timeout. A file goes ACTIVITY_KEEP_DAYS after its last line.
# Subagents' tool calls come through the same hooks, marked "sub": they are background work. A permission prompt
# comes from the Notification hook, which Claude Code runs 6 seconds into a prompt still open and never waits for;
# a PermissionRequest hook would hold every prompt for the hook's run and counts as one that may answer it.
# A long session's transcript runs to hundreds of megabytes, and a transcript only grows: what a report read from
# one of ACTIVITY_TR_CACHE_BYTES or more is kept in ACTIVITY_TR_DIR with where the reading stopped, so the next report
# reads only the lines added since.

ACTIVITY_DIR = ORCH_HOME / "activity"
ACTIVITY_TR_DIR = ACTIVITY_DIR / "transcripts"
ACTIVITY_TR_CACHE_BYTES = 1 << 20  # a smaller transcript is read whole each time: a few milliseconds
ACTIVITY_TR_VERSION = 4            # raise it when what activity_transcript gives changes (activity_task_class too)
ACTIVITY_TR_MARKERS = tuple(m.encode() for m in ('"origin"', '"tool_use"', '"tool_result"', "turn_duration",
                                                  "SessionStart:", "scheduled_task_fire", '"ai-title"',
                                                  "interrupted by user", "<command-name>"))
ACTIVITY_EXIT_COMMANDS = ("exit", "quit")   # local commands that end the session's process
ACTIVITY_SLEEP_FILE = ACTIVITY_DIR / "sleep.json"   # the computer's sleep spans, kept past the system log's rotation
ACTIVITY_ASLEEP = "computer asleep"
ACTIVITY_STANDBY_GAP_MIN = 10      # minutes: activity lines this close within a sleep span show the computer awake
ACTIVITY_KEEP_DAYS = 60
ACTIVITY_DESC_CHARS = 80
ACTIVITY_REASON_CHARS = 200
ACTIVITY_WHOLE = dt.datetime.max.replace(tzinfo=dt.timezone.utc)   # estimated_until of a session with no lines
ACTIVITY_DIALOG_TOOLS = ("AskUserQuestion", "ExitPlanMode")
ACTIVITY_STOP_TOOLS = ("TaskStop", "KillShell", "KillBash")
ACTIVITY_SEND_TOOLS = ("SendMessage", "CrossSessionMessage")   # a message to another session (or an agent)
ACTIVITY_UNSURE_SECONDS = 180      # transcript only: a foreground tool call this long may hold a permission prompt
ACTIVITY_WAIT_COMMAND_SECONDS = 60   # a foreground command this long whose words only wait (free memory) is idle
ACTIVITY_SHELL_TOOLS = ("Bash", "PowerShell")
ACTIVITY_NOTICE_LEAD = 6           # Claude Code sends a permission_prompt notification 6 s into an open prompt
ACTIVITY_NOTICE_TYPES = ("permission_prompt", "worker_permission_prompt", "elicitation_dialog",
                         "elicitation_url_dialog")
ACTIVITY_EVENTS = {"session-start": "start", "session-end": "end", "user-prompt": "prompt", "stop": "stop",
                   "post-tool": "tool", "tool-failure": "tool", "notification": "notice",
                   "stop-failure": "stopfail", "interrupt": "interrupt"}
ACTIVITY_ONLY_EVENTS = ("tool-failure", "notification", "stop-failure", "interrupt")   # nothing else
# a PermissionRequest hook of a 0.44.0 development build: a session that loaded it still calls it, and an unknown event
# would exit 2, which denies the prompt; it is accepted and does nothing
ACTIVITY_RETIRED_EVENTS = ("permission",)
ACTIVITY_WORK_TYPES = ("subagent", "workflow", "teammate", "cloud session", "MCP task")
ACTIVITY_SKIP_TYPES = ("dream", "auto-mode scan", "memory save")
ACTIVITY_ENDED = ("completed", "failed", "killed", "stopped", "cancelled", "done", "error")
# A background task that waits for what makes a session idle (free memory, a limit and its reset, the operator).
ACTIVITY_IDLE_OBJECT = re.compile(r"\b(?:memory|ram|free|\d+(?:[.,]\d+)?\s*[gm]i?b|limits?|reset|quota|operator|"
                                  r"approval|owner|maintainer|user['’]s|the\s+user(?![-_]))\b", re.I)
# Of those, the ones that are the operator: a task waiting on them makes the wait the operator's
ACTIVITY_OPERATOR_OBJECT = re.compile(r"(?:operator|approval|owner|maintainer|user['’]s|the\s+user)", re.I)
ACTIVITY_WORK_WORDS = re.compile(r"\b(?:ci|tests?|testing|suite|builds?|building|compil(?:e|ing)|lint|deploy(?:ing)?|"
                                 r"executors?|runs?|review(?:s|ing)?|deepseek|codex|install(?:ing)?|"
                                 r"download(?:ing)?|upload(?:ing)?|benchmark|render(?:ing)?)\b", re.I)
ACTIVITY_WAIT_START = re.compile(r"\s*(?:wait|sleep|poll)", re.I)
ACTIVITY_WAIT_WORDS = re.compile(r"\b(?:wait(?:s|ing)?|wakes?|wake-?up|watch(?:es|er|ing)?|until|sleep(?:s|ing)?|"
                                 r"poll(?:s|ing)?|timer)\b", re.I)
ACTIVITY_QUOTA_WAIT = re.compile(r"""(?:"([^"]+)"|'([^']+)'|(\S+))[ \t]+quota[ \t]+wait(?=\s|$)""")
ACTIVITY_COMPOUND = re.compile(r"[;|`\n]|\$\(|(?<!>)&(?!>)")     # more than one command; 2>&1 and &> are redirections
ACTIVITY_KIND_LABEL = {"operator": "waiting for the operator", "perm": "permission prompt",
                       "dialog": "question dialog", "task": "waiting task", "timer": "scheduled wake-up",
                       "limit": "limit or its reset", "error": "API error", "peer": "message from another session",
                       "command": "waiting command", "turn": "turn", "bg": "background work", "unsure": "tool call, or a permission prompt",
                       "optime": "the operator's time", "opidle": "idle by the operator's word"}
ACTIVITY_FIX_KIND = {"work": "optime", "idle": "opidle"}   # an interval the operator corrected (orch activity fix)
ACTIVITY_MARK_CLASSES = ("work", "wait", "operator")      # orch activity mark: operator is a wait on the operator
ACTIVITY_MARKED = {"work": "work", "wait": "waiting", "operator": "waiting for the operator"}


def activity_path(sid):
    """The session's activity file, or None for an id that is not a plain name."""
    sid = str(sid or "")
    return ACTIVITY_DIR / (sid + ".jsonl") if re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9_.-]{0,127}", sid) else None


def activity_enabled():
    """Off with ORCH_ACTIVITY=0, inside a worker and for a headless SDK run (an executor: already a run in the log)."""
    return os.environ.get("ORCH_ACTIVITY", "1") != "0" and not os.environ.get("ORCH_WORKER") \
        and not (os.environ.get("CLAUDE_CODE_ENTRYPOINT") or "").startswith("sdk")


def activity_private(rec):
    """`rec` as a private session (orch launch local) keeps it outside ~/.lanewise/lead: times and classes, no
    description, waiting command's words, note, reason or error text."""
    rec = dict(rec)
    if isinstance(rec.get("bg"), dict):
        rec["bg"] = dict(rec["bg"], desc="")
    elif isinstance(rec.get("bg"), list):
        rec["bg"] = [dict(b, desc="") if isinstance(b, dict) else b for b in rec["bg"]]
    if rec.get("wait"):
        rec["wait"] = "command"
    for key in ("text", "reason"):
        if rec.get(key):
            rec[key] = PRIVATE_SESSION_LABEL
    rec.pop("err", None)
    return rec


def activity_append(sid, rec, first=True):
    """Append one line; a new file starts with the session's project and Claude Code's process id (not with
    first=False: a line about another session's past, which may belong to another project). Never raises."""
    path = activity_path(sid)
    if path is None:
        return False
    try:
        if private_lead():
            rec = activity_private(rec)
        path.parent.mkdir(parents=True, exist_ok=True)
        with path.open("a", encoding="utf-8") as f:
            if f.tell() == 0 and first:
                try:
                    rec["project"] = canon_path(project_root(project_dir()))
                except Exception:
                    pass
                if os.environ.get("CLAUDE_PID") and "pid" not in rec:
                    rec["pid"] = os.environ["CLAUDE_PID"]
            f.write(json.dumps(rec, ensure_ascii=False, separators=(",", ":")) + "\n")
        return True
    except Exception:
        return False


def activity_stamp(t=None):
    return (t or now()).isoformat(timespec="milliseconds")


def activity_prompt_kind(prompt):
    """What started a turn, from the start of its prompt (the text is never stored)."""
    s = prompt.lstrip() if isinstance(prompt, str) else ""
    if s.startswith("<task-notification>"):
        return "task"
    if s.startswith("Another Claude session sent a message") or s.startswith("<agent-message"):
        return "peer"
    if s.startswith("Your claude.ai usage limit has reset"):
        return "limit"
    return "operator"


def activity_quota_wait(command):
    """True for a command that is nothing but `orch quota wait …` (bare or by its path, orch.cmd too): it only waits
    for a limit's reset."""
    command = re.sub(r"^&[ \t]+", "", str(command or "").strip())           # PowerShell's call operator
    m = ACTIVITY_QUOTA_WAIT.match(command)
    if not m or ACTIVITY_COMPOUND.search(command):
        return False
    return re.split(r"[/\\]", m.group(1) or m.group(2) or m.group(3))[-1].lower() in ("orch", "orch.cmd")


def activity_task_class(ttype, desc, command=""):
    """(class, rule) of a background task: ('work'|'wait'|None, why). A subagent or a workflow works; a shell or a
    monitor is read by its description (its command when it has none): one that names what makes a session idle (free
    memory, a limit, its reset, the operator) before any work waits; one that names a test, CI, build, executor or
    review run works; other waiting words (wait, watch, until, sleep) mean waiting; the rest of the shells work and the
    rest of the monitors wait. Naming memory or a limit alone is no wait ("Measure memory usage" works): it takes a
    waiting word too. A shell whose whole command is `orch quota wait …` waits, whatever its description says.
    `orch activity mark` overrides it."""
    if ttype in ACTIVITY_SKIP_TYPES:
        return None, "type"
    if ttype in ACTIVITY_WORK_TYPES:
        return "work", "type"
    if ttype == "shell" and activity_quota_wait(command):
        return "wait", "command"
    text = str(desc or "").strip() or str(command or "")
    m = ACTIVITY_IDLE_OBJECT.search(text)
    if m and ACTIVITY_WAIT_WORDS.search(text) and not ACTIVITY_WORK_WORDS.search(text[:m.start()]):
        return "wait", "words"
    if ACTIVITY_WORK_WORDS.search(text):
        return "work", "words"
    if ACTIVITY_WAIT_WORDS.search(text):
        return "wait", "words"
    return ("wait" if ttype == "monitor" else "work"), "default"     # a monitor waits for its event by nature


def activity_waiting_command(desc):
    """True for a foreground command that only waits: its description starts with wait, sleep or poll and names free
    memory, a limit, its reset or the operator before any work ("Wait for 9 GB of free memory for the CI")."""
    desc = str(desc or "")
    m = ACTIVITY_IDLE_OBJECT.search(desc)
    return bool(ACTIVITY_WAIT_START.match(desc) and m and not ACTIVITY_WORK_WORDS.search(desc[:m.start()])
                and not re.search(r"\bwhile\b", desc, re.I))


def activity_awaits(desc):
    """What a waiting task's words say it waits on: 'operator' when the first thing they name as awaited, before any
    work, is the operator ("Wait for the operator's RESULT.md"), else 'task' (free memory, a limit, an event)."""
    desc = str(desc or "")
    m = ACTIVITY_IDLE_OBJECT.search(desc)
    return "operator" if m and ACTIVITY_OPERATOR_OBJECT.fullmatch(m.group(0)) and \
        not ACTIVITY_WORK_WORDS.search(desc[:m.start()]) else "task"


def activity_cut(text, n=ACTIVITY_DESC_CHARS):
    text = " ".join(str(text or "").split())
    return text if len(text) <= n else text[:n - 1] + "…"


def activity_bg_launch(data):
    """(id, type, description, command) of a background shell or monitor the tool call just started, else None."""
    name = data.get("tool_name")
    inp = data.get("tool_input") if isinstance(data.get("tool_input"), dict) else {}
    if name == "Bash" and inp.get("run_in_background"):
        ttype = "shell"
    elif name == "Monitor":
        ttype = "monitor"
    else:
        return None
    resp = data.get("tool_response")
    text = resp if isinstance(resp, str) else json.dumps(resp, ensure_ascii=False, default=str)
    m = re.search(r"with ID:\s*([A-Za-z0-9_-]+)", text) or \
        re.search(r"[\"'](?:backgroundTaskId|taskId|task_id|shellId)[\"']\s*:\s*[\"']([A-Za-z0-9_-]+)", text)
    if not m:
        return None
    return m.group(1), ttype, str(inp.get("description") or ""), str(inp.get("command") or "")


def activity_record(event, data, sid):
    """The hook's activity line for `event`; → a notice for the model when a background task started (its class and
    how to correct it), else None. Never raises."""
    try:
        short = ACTIVITY_EVENTS.get(event)
        if not short or not activity_enabled() or not isinstance(data, dict):
            return None
        rec = {"t": activity_stamp(), "e": short}
        notice = None
        if short == "start":
            rec["src"] = str(data.get("source") or "")
            if os.environ.get("CLAUDE_PID"):
                rec["pid"] = os.environ["CLAUDE_PID"]     # a resumed session runs in a new process
        elif short == "end":
            rec["why"] = str(data.get("reason") or "")
        elif short == "prompt":
            rec["kind"] = activity_prompt_kind(data.get("prompt"))
        elif short in ("stop", "stopfail", "interrupt"):
            bg = []
            for task in data.get("background_tasks") or []:
                if not isinstance(task, dict) or str(task.get("status") or "").lower() in ACTIVITY_ENDED:
                    continue
                ttype = str(task.get("type") or "")
                cls, by = activity_task_class(ttype, task.get("description"), task.get("command"))
                if cls:
                    bg.append({"id": str(task.get("id") or ""), "type": ttype, "cls": cls, "by": by,
                               "desc": activity_cut(task.get("description"))})
            if bg:
                rec["bg"] = bg
            crons = data.get("session_crons")
            if isinstance(crons, list) and crons:
                rec["crons"] = len(crons)
            if short == "stopfail":
                rec["err"] = activity_cut(data.get("error"), 40)
        elif short == "tool":
            rec["tool"] = str(data.get("tool_name") or "")
            ms = data.get("duration_ms")
            if isinstance(ms, (int, float)) and not isinstance(ms, bool) and ms > 0:
                rec["ms"] = int(ms)
            launch = activity_bg_launch(data)
            inp = data.get("tool_input") if isinstance(data.get("tool_input"), dict) else {}
            if not launch and rec["tool"] in ACTIVITY_SHELL_TOOLS and \
                    rec.get("ms", 0) >= ACTIVITY_WAIT_COMMAND_SECONDS * 1000 and \
                    activity_waiting_command(inp.get("description")):
                rec["wait"] = activity_cut(inp.get("description")) or "command"
            if launch:
                tid, ttype, desc, command = launch
                cls, by = activity_task_class(ttype, desc, command)
                rec["bg"] = {"id": tid, "type": ttype, "cls": cls, "by": by, "desc": activity_cut(desc)}
                op = cls == "wait" and by != "command" and activity_awaits(desc) == "operator" and \
                    (ttype != "monitor" or activity_waiting_command(desc))
                notice = ("Lanewise activity: background task %s counts as %s while the session waits (by its %s). "
                          "Wrong? `orch activity mark %s %s`%s. A task that first waits (memory, a limit) and then "
                          "works: `orch guide activity`." % (
                              tid, "work" if cls == "work" else "waiting for the operator (the session is idle)" if op
                              else "waiting (the session is idle)",
                              by,
                              tid, "wait" if cls == "work" else "work",
                              "" if op else " (`operator` if it waits for the operator)"))
        elif short == "notice":
            rec["type"] = str(data.get("notification_type") or "")
            if rec["type"] not in ACTIVITY_NOTICE_TYPES:
                return None           # an idle prompt (wired for Telegram) is no prompt the session waits on
        if short == "tool" and data.get("agent_id"):
            rec["sub"] = 1                    # a subagent's call, not the main thread's
        activity_append(sid, rec)
        return notice
    except Exception:
        return None


def activity_prune():
    """Delete the activity files whose last line is ACTIVITY_KEEP_DAYS old (the last line is the last write): a
    session's whole record goes together; so does a transcript's kept reading not updated for as long, and a day-old
    *.tmp a killed write left. Never raises."""
    try:
        cutoff = time.time() - ACTIVITY_KEEP_DAYS * 86400
        for p, mtime in activity_scan(ACTIVITY_DIR, 1).values():
            if mtime < cutoff:
                try:
                    p.unlink()
                except OSError:
                    pass
        try:
            with os.scandir(str(ACTIVITY_TR_DIR)) as it:
                entries = list(it)
        except OSError:
            entries = []
        for e in entries:
            try:
                if e.name.endswith(".json") and e.stat().st_mtime < cutoff or                         e.name.endswith(".tmp") and e.stat().st_mtime < time.time() - 86400:
                    os.unlink(e.path)
            except OSError:
                pass
    except Exception:
        pass


# ───────────── reading: the activity lines and the transcript as one stream of events ─────────────

def activity_time(s):
    """A transcript's UTC stamp or a line's local one → local time (the report reads the local clock)."""
    t = parse_iso(str(s or "").replace("Z", "+00:00")) if s else None
    return t.astimezone() if t else None


def activity_read(path):
    """(events, meta) of an activity file: events sorted by time (file order within the same moment); meta holds the
    project and process id of its first line, and the operator's corrections (`fixes`, in the order written), which
    are no events: they change the intervals made from them."""
    events, meta = [], {"fixes": []}
    try:
        with Path(path).open(encoding="utf-8", errors="replace") as f:
            for i, line in enumerate(f):
                try:
                    rec = json.loads(line)
                except ValueError:
                    continue
                if not isinstance(rec, dict):
                    continue
                t = activity_time(rec.get("t"))
                if t is None or not rec.get("e"):
                    continue
                if rec["e"] == "fix":
                    s, e = activity_time(rec.get("s")), activity_time(rec.get("until"))
                    if s and e and e > s and rec.get("cls") in ACTIVITY_FIX_KIND:
                        meta["fixes"].append({"s": s, "e": e, "cls": rec["cls"], "reason": rec.get("reason")})
                    continue
                if rec.get("project") and "project" not in meta:
                    meta["project"] = rec["project"]
                if rec.get("pid"):
                    meta["pid"], meta["pid_t"] = rec["pid"], t     # the process of the latest start
                rec["_t"], rec["_i"] = t, i
                events.append(rec)
    except OSError:
        pass
    events.sort(key=lambda r: (r["_t"], r["_i"]))
    return events, meta


def activity_transcript(path):
    """(events, info) from a session transcript: turn starts by their origin, turn ends (with the background tasks
    running then, as the Stop hook gives them), tool calls, question dialogs, background task starts and ends,
    SessionStart. info: the title and the first cwd. A large transcript is read from where the last call stopped
    (activity_tr_cache)."""
    cache = activity_tr_cache(path)
    try:
        fh = Path(path).open("rb")
    except OSError:
        return [], activity_tr_fresh()["info"]
    with fh:
        st = activity_tr_resume(cache, path, fh) if cache is not None else None
        st = st or activity_tr_fresh()
        start = st["offset"]
        fh.seek(start)
        activity_tr_read(fh, st)
        if cache is not None and st["offset"] != start:
            activity_tr_save(cache, path, fh, st)
    return sorted(st["events"], key=lambda r: (r["_t"], r["_i"])), st["info"]


def activity_tr_fresh():
    """The reading state of a transcript not read yet: what it gave so far, the tool calls without a result, the
    background tasks running, the event count and the byte offset where the reading stopped."""
    return {"info": {"title": None, "cwd": None}, "events": [], "uses": {},
            "running": {}, "n": 0, "offset": 0}


def activity_tr_read(fh, st):
    """Read a transcript's lines from the open binary file's position into the state `st`. A last line without its
    newline is read only when it is whole JSON: otherwise it is still being written, and the offset stays before it."""
    info, events, uses, running = st["info"], st["events"], st["uses"], st["running"]

    def add(t, e, **kw):
        st["n"] += 1
        kw.update({"e": e, "_t": t, "_i": st["n"], "src_tr": True})
        events.append(kw)

    def snapshot():
        return [{"id": tid, "type": ttype, "cls": cls, "by": by, "desc": desc}
                for tid, (ttype, desc, cls, by) in running.items() if cls]

    for raw in fh:
        if not raw.endswith(b"\n"):
            try:
                json.loads(raw.decode("utf-8", "replace"))
            except ValueError:
                break
        st["offset"] += len(raw)
        if not any(m in raw for m in ACTIVITY_TR_MARKERS) and not (info["cwd"] is None and b'"cwd"' in raw):
            continue
        try:
            ev = json.loads(raw.decode("utf-8", "replace"))
        except ValueError:
            continue
        if not isinstance(ev, dict):
            continue
        if ev.get("type") == "ai-title" and ev.get("aiTitle"):
            info["title"] = ev["aiTitle"]
        if info["cwd"] is None and isinstance(ev.get("cwd"), str):
            info["cwd"] = ev["cwd"]
        t = activity_time(ev.get("timestamp"))
        if t is None or ev.get("isSidechain"):
            continue
        kind = ev.get("type")
        att = ev.get("attachment") if isinstance(ev.get("attachment"), dict) else None
        if att and str(att.get("hookName") or "").startswith("SessionStart:"):
            src = att["hookName"].split(":", 1)[1]
            if src in ("startup", "resume"):
                running.clear()          # background tasks end with the process that started them
            add(t, "start", src=src)
            continue
        if att and att.get("type") == "queued_command":
            # a background task's report that came during a turn: the task has ended, the turn goes on
            m = re.search(r"<task-id>([^<]+)</task-id>", str(att.get("prompt") or ""))
            if m and m.group(1).strip() in running:
                running.pop(m.group(1).strip(), None)
                add(t, "taskend", task=m.group(1).strip())
            continue
        if kind == "system":
            sub = ev.get("subtype")
            if sub == "turn_duration":
                add(t, "stop", bg=snapshot())
            elif sub == "scheduled_task_fire":
                add(t, "prompt", kind="timer")
            continue
        msg = ev.get("message") if isinstance(ev.get("message"), dict) else {}
        content = msg.get("content")
        if kind == "assistant" and isinstance(content, list):
            for c in content:
                if isinstance(c, dict) and c.get("type") == "tool_use" and c.get("id"):
                    inp = c.get("input") if isinstance(c.get("input"), dict) else {}
                    # what its result needs, worked out now: the state is kept, never a command or a long text
                    desc, command = str(inp.get("description") or ""), str(inp.get("command") or "")
                    slim = {k: inp[k] for k in ("task_id", "shell_id", "id", "run_in_background") if k in inp}
                    slim.update(desc=activity_cut(desc), waits=activity_waiting_command(desc),
                                cls={tt: activity_task_class(tt, desc, command) for tt in ("shell", "monitor")})
                    uses[c["id"]] = (t, str(c.get("name") or ""), slim)
                    if c.get("name") in ACTIVITY_DIALOG_TOOLS:
                        add(t, "perm", tool=c["name"])
            continue
        if kind != "user":
            continue
        origin = ev.get("origin") if isinstance(ev.get("origin"), dict) else None
        if origin:
            okind = str(origin.get("kind") or "")
            text = content if isinstance(content, str) else ""
            if okind == "task-notification":
                m = re.search(r"<task-id>([^<]+)</task-id>", text)
                if m:
                    running.pop(m.group(1).strip(), None)
                    add(t, "taskend", task=m.group(1).strip())
            elif okind == "peer" and origin.get("senderTaskId") in running:   # a subagent's hand-back
                running.pop(origin["senderTaskId"], None)
                add(t, "taskend", task=origin["senderTaskId"])
            add(t, "prompt", kind={"human": "operator", "task-notification": "task", "peer": "peer",
                                   "auto-continuation": "limit"}.get(okind, "operator"))
            continue
        if isinstance(content, str) and content.startswith("[Request interrupted by user"):
            add(t, "interrupt")
            continue
        if isinstance(content, str):
            # a local command the operator typed (/exit, /model, /usage…): /exit ends the process, the rest show it ran
            m = re.match(r"\s*<command-name>/?([A-Za-z0-9:_-]+)</command-name>", content)
            if m:
                if m.group(1) in ACTIVITY_EXIT_COMMANDS:
                    add(t, "end", why="exit")
                else:
                    add(t, "local")
            continue
        if not isinstance(content, list):
            continue
        # whether the operator answered a permission prompt for the call (seen from Claude Code 2.1.325 on): "config"
        # means the settings or the auto mode let it run with no prompt
        pd = ev.get("permissionDecision") if isinstance(ev.get("permissionDecision"), dict) else {}
        asked = str(pd.get("source") or "")
        for c in content:
            if not isinstance(c, dict):
                continue
            if c.get("type") == "text" and str(c.get("text") or "").startswith("[Request interrupted by user"):
                add(t, "interrupt")
            if c.get("type") != "tool_result" or c.get("tool_use_id") not in uses:
                continue
            use_t, name, inp = uses.pop(c["tool_use_id"])
            ms = max(0, int((t - use_t).total_seconds() * 1000))
            if name in ACTIVITY_STOP_TOOLS and not c.get("is_error"):     # a failed stop leaves the task running
                tid = str(inp.get("task_id") or inp.get("shell_id") or inp.get("id") or "")
                if tid in running:
                    running.pop(tid, None)
                    add(t, "taskend", task=tid)
            body = c.get("content")
            body = body if isinstance(body, str) else json.dumps(body, ensure_ascii=False, default=str)[:2000]
            bg = None
            m = re.search(r"with ID:\s*([A-Za-z0-9_-]+)", body[:2000])
            if m and (inp.get("run_in_background") or name == "Monitor"):
                bg = (m.group(1), "monitor" if name == "Monitor" else "shell")
            elif name in ("Agent", "Task") and inp.get("run_in_background"):
                m = re.search(r"agentId:\s*([A-Za-z0-9_-]+)", body[:2000])
                bg = (m.group(1), "subagent") if m else None
            kw = {"asked": True} if asked.startswith("user") and name not in ACTIVITY_DIALOG_TOOLS else {}
            if bg:
                cls = inp["cls"][bg[1]] if bg[1] in inp["cls"] else activity_task_class(bg[1], inp["desc"])
                running[bg[0]] = (bg[1], inp["desc"], cls[0], cls[1])
                if cls[0]:
                    kw["bg"] = {"id": bg[0], "type": bg[1], "cls": cls[0], "by": cls[1], "desc": inp["desc"]}
                add(t, "tool", tool=name, ms=ms, **kw)
            elif name in ACTIVITY_SHELL_TOOLS and ms >= ACTIVITY_WAIT_COMMAND_SECONDS * 1000 and inp["waits"]:
                add(t, "tool", tool=name, ms=ms, wait=inp["desc"] or "command", **kw)
            else:
                add(t, "tool", tool=name, ms=ms, unsure=ms >= ACTIVITY_UNSURE_SECONDS * 1000 and not asked and
                    name not in ACTIVITY_DIALOG_TOOLS, **kw)


def activity_tr_cache(path):
    """The file that keeps what a transcript of ACTIVITY_TR_CACHE_BYTES or more gave, or None: a smaller one, an id
    that is not a plain name, or the record switched off (ORCH_ACTIVITY=0). Never for a private session's transcript
    (orch launch local), nor for any transcript read from inside one: the kept state holds the title and the events'
    descriptions, and nothing of a private session is written outside ~/.lanewise/lead."""
    p = Path(path)
    if not activity_enabled() or not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9_.-]{0,127}", p.stem):
        return None
    if private_lead() or local_transcript(p):
        return None
    try:
        if p.stat().st_size < ACTIVITY_TR_CACHE_BYTES:
            return None
    except OSError:
        return None
    return ACTIVITY_TR_DIR / (p.stem + ".json")


def activity_tr_edges(fh, offset):
    """SHA-256 of the open transcript's first 128 bytes and of the 64 bytes before `offset`: a file that only grew
    still has both, and the transcript's own bytes are not kept."""
    import hashlib
    fh.seek(0)
    head = fh.read(min(128, offset))
    fh.seek(max(0, offset - 64))
    tail = fh.read(offset - max(0, offset - 64))
    return hashlib.sha256(head).hexdigest(), hashlib.sha256(tail).hexdigest()


def activity_tr_resume(cache, path, fh):
    """The kept reading state of this transcript, or None: none kept, kept by another version of this reading or for
    another file, or the file did not only grow since (shorter, or other bytes where the reading stopped)."""
    try:
        data = json.loads(Path(cache).read_text(encoding="utf-8"))
        if data.get("v") != ACTIVITY_TR_VERSION or data.get("path") != str(path):
            return None
        offset = int(data["offset"])
        fh.seek(0, 2)
        if offset < 1 or fh.tell() < offset or list(activity_tr_edges(fh, offset)) != [data["head"], data["tail"]]:
            return None

        def tm(x):
            return dt.datetime.fromtimestamp(x, dt.timezone.utc).astimezone() if x is not None else None

        info = {"title": data["info"]["title"], "cwd": data["info"]["cwd"]}
        events = [dict(ev, _t=tm(ev["_t"])) for ev in data["events"]]
        uses = {k: (tm(v[0]), v[1], v[2]) for k, v in data["uses"].items()}
        running = {k: tuple(v) for k, v in data["running"].items()}
        return {"info": info, "events": events, "uses": uses, "running": running, "n": int(data["n"]),
                "offset": offset}
    except (OSError, ValueError, KeyError, TypeError, AttributeError, OverflowError):
        return None


def activity_tr_save(cache, path, fh, st):
    """Keep the reading state with the bytes that show the file only grew. Never raises: without it the next report
    reads the transcript again."""
    def ts(t):
        return round(t.timestamp(), 6) if t else None

    try:
        head, tail = activity_tr_edges(fh, st["offset"])
        write_json(cache, {"v": ACTIVITY_TR_VERSION, "path": str(path), "offset": st["offset"], "head": head,
                           "tail": tail, "n": st["n"],
                           "info": st["info"],
                           "events": [dict(ev, _t=ts(ev["_t"])) for ev in st["events"]],
                           "uses": {k: [ts(v[0]), v[1], v[2]] for k, v in st["uses"].items()},
                           "running": st["running"]}, compact=True)
    except Exception:
        pass


PID_START_TOLERANCE = 60     # seconds between a process's creation time and the start recorded for it


def proc_stat(pid):
    """The fields of /proc/<pid>/stat after the command name, its state first; None without them (no /proc: macOS,
    Windows; the process gone)."""
    if IS_WINDOWS:
        return None
    try:
        return Path("/proc/%d/stat" % int(pid)).read_text().rsplit(")", 1)[1].split()
    except Exception:
        return None


def proc_start_ticks(pid):
    """A running process's start in clock ticks after the boot (field 22 of /proc/<pid>/stat): unlike a time of day it
    never moves with the clock (WSL steps it after the host sleeps). None without /proc, or for a process that is gone
    or a zombie."""
    stat = proc_stat(pid)
    if not stat or len(stat) < 20 or stat[0] in ("Z", "X"):
        return None
    try:
        return int(stat[19])
    except ValueError:
        return None


_proc_ids = {}


def proc_boot_id():
    """This boot's id (/proc/sys/kernel/random/boot_id): start ticks compare only within one boot. None without /proc."""
    if "boot" not in _proc_ids:
        try:
            _proc_ids["boot"] = None if IS_WINDOWS else (
                Path("/proc/sys/kernel/random/boot_id").read_text().strip() or None)
        except Exception:
            _proc_ids["boot"] = None
    return _proc_ids["boot"]


def proc_pid_ns():
    """This process's pid namespace ('pid:[4026531836]'): each WSL distro has its own, so a pid means something only
    in the namespace it was taken in. None without /proc."""
    if "ns" not in _proc_ids:
        try:
            _proc_ids["ns"] = None if IS_WINDOWS else (os.readlink("/proc/self/ns/pid") or None)
        except Exception:
            _proc_ids["ns"] = None
    return _proc_ids["ns"]


def pid_created(pid):
    """(alive, creation time as Unix time or None) of a process (POSIX: signal 0 and /proc; Windows: its exit code is
    still STILL_ACTIVE, GetProcessTimes). The creation time is None where it cannot be read (macOS has no /proc). A
    zombie (state Z or X in /proc) is not alive: it has ended, only its exit status is left to collect."""
    try:
        pid = int(pid)
    except (TypeError, ValueError):
        return False, None
    if pid <= 0:
        return False, None
    created = None
    if IS_WINDOWS:
        try:
            import ctypes
            k = ctypes.windll.kernel32
            h = k.OpenProcess(0x1000, False, pid)
            if not h:
                return False, None
            try:
                code = ctypes.c_ulong()
                if not (k.GetExitCodeProcess(h, ctypes.byref(code)) and code.value == 259):
                    return False, None
                times = [ctypes.c_ulonglong() for _ in range(4)]
                if k.GetProcessTimes(h, *[ctypes.byref(x) for x in times]):
                    created = times[0].value / 1e7 - 11644473600       # FILETIME → Unix time
            finally:
                k.CloseHandle(h)
        except Exception:
            return False, None
    else:
        try:
            os.kill(pid, 0)
        except PermissionError:
            pass
        except OSError:
            return False, None
        stat = proc_stat(pid)
        if stat and stat[0] in ("Z", "X"):
            return False, None
        try:
            btime = next(int(x.split()[1]) for x in Path("/proc/stat").read_text().splitlines() if x.startswith("btime"))
            created = btime + int(stat[19]) / os.sysconf("SC_CLK_TCK")
        except Exception:
            created = None
    return True, created


def activity_pid_alive(pid, started=None):
    """True while the process runs (pid_created). With `started` (when the session recorded the id), a process created
    more than a minute later is another one that got the id; without a creation time (macOS) the id is trusted."""
    alive, created = pid_created(pid)
    if not alive:
        return False
    if started is not None and created is not None and created > started.timestamp() + PID_START_TOLERANCE:
        return False
    return True


# ───────────── the intervals ─────────────

def activity_intervals(events, alive_until=None):
    """[{s, e, cls, kind, detail, reason}] of one session from its events, cls one of work, idle, unsure; the time
    between them is not running. A turn is work from its start to its Stop; a permission prompt, a question dialog or
    a command that only waits inside it is idle until the next event of the session; after a Stop the session waits.
    A wait is work while a background task that works runs, else idle. With no SessionEnd the last running span ends
    at the last event, or at `alive_until` when the session is known to run still.
    The background tasks: those of the latest Stop, the ones started since and not ended. `mark TASK` sets a task's
    class for its whole life; `mark` alone sets the class of the shell tasks running at that moment, until a later
    mark — never a monitor's: a script that marks never runs inside one, and a monitor outlives it (with no shell task
    running, it switches only the wait open then, until the next turn). A mark `operator` is `wait`, on the operator.
    What a wait after a Stop waited for, at each moment: the background task started last that waits on what it names
    (see awaited below), labelled by it; else a limit or an API error the hooks saw; a scheduled wake-up; else the
    operator. When the tasks change (one ends, a mark), the cause is decided again and the wait splits there. A wait
    for the operator that another session's message ended was a wait for that message only when the turn before it
    sent one (it awaited the reply); a limit's reset or a scheduled wake-up that ended it was what it waited for."""
    out = []
    overrides = {}
    for ev in events:
        if ev.get("e") == "mark" and ev.get("task") and ev.get("cls") in ACTIVITY_MARK_CLASSES:
            overrides[str(ev["task"])] = ev["cls"]
    st = {"cur": None, "state": None, "perm": None, "reason": None, "tasks": {}, "last": None, "crons": 0,
          "floor": None, "fail": None, "held": None, "sticky": {}, "monitors": set(), "descs": {}, "forced": False,
          "sent": False, "asked": False}

    def close(t):
        cur = st["cur"]
        if cur and t > cur["s"]:
            out.append(dict(cur, e=t))
            st["floor"] = t if st["floor"] is None else max(st["floor"], t)
        st["cur"] = None

    def open_(t, cls, kind, detail=None):
        close(t)
        st["held"] = None
        if st["floor"] is not None and t < st["floor"]:
            t = st["floor"]                   # never back over a closed interval
        reason = None
        if cls == "idle" and st["reason"]:
            reason, st["reason"] = st["reason"], None
        st["cur"] = {"s": t, "cls": cls, "kind": kind, "detail": detail, "reason": reason}
        st["forced"] = False

    def hold(t, kind, detail=None):
        """A wait inside a turn (a permission prompt, a question dialog, a command that only waits, an undecided call):
        work while a background task that works runs, else idle (undecided for an undecided call)."""
        work = names("work")
        if work:
            open_(t, "work", "bg", "; ".join(work))
        else:
            open_(t, "unsure" if kind == "unsure" else "idle", kind, detail)
        st["held"] = (kind, detail)

    def name(tid):
        """A running background task as the report names it."""
        d, c = st["tasks"][tid]
        return "%s (marked as %s)" % (d, ACTIVITY_MARKED[c]) if tid in st["sticky"] else d

    def names(cls):
        """The running background tasks of a class, as the report names them."""
        return [name(tid) for tid, (_, c) in st["tasks"].items() if c == cls]

    def add_task(task):
        """A background task from a Stop's list or a start: (id, (name, class)), or None for one not counted."""
        if not isinstance(task, dict) or not task.get("id"):
            return None
        tid = str(task["id"])
        if task.get("type") == "monitor":
            st["monitors"].add(tid)
        st["descs"][tid] = "" if task.get("by") == "command" else str(task.get("desc") or "")
        cls = st["sticky"].get(tid) or overrides.get(tid) or task.get("cls")
        return (tid, (("%s %s" % (tid, task.get("desc") or "")).strip(), cls)) if cls in ACTIVITY_MARK_CLASSES else None

    def awaited(tid, cls):
        """What a running background task makes the session wait on: 'operator' (marked so, or its words name the
        operator), 'task' (something else it names), or None — a task that works, or a monitor that names no wait
        and was not marked (a watcher such as an artifact's live updates says nothing of what the session waits for)."""
        if cls == "operator":
            return "operator"
        if cls != "wait":
            return None
        desc = st["descs"].get(tid, "")
        if tid in st["monitors"] and tid not in overrides and not activity_waiting_command(desc):
            return None
        return activity_awaits(desc)

    def wait_target():
        """(class, kind, detail) of the wait after a Stop, from the background tasks running now: work while one works,
        even after a turn that a limit ended; else the cause of the wait (see the docstring above)."""
        work = names("work")
        if work:
            return "work", "bg", "; ".join(work)
        waiting = [(tid, k) for tid, (_, c) in st["tasks"].items() for k in [awaited(tid, c)] if k]
        if waiting:
            tid, kind = waiting[-1]           # the one started last
            return "idle", kind, ("via " if kind == "operator" else "") + name(tid)
        if st["fail"]:
            return "idle", st["fail"][0], st["fail"][1]
        if st["crons"]:
            return "idle", "timer", None
        return "idle", "operator", None

    def recheck(t):
        """The background tasks or their classes changed: a wait open now becomes work or stops being work, and a
        wait after a Stop takes its cause again (one a mark with no task running set changes only with work)."""
        cur = st["cur"]
        if cur is None:
            return
        work = any(c == "work" for _, c in st["tasks"].values())
        flips = (cur["cls"] == "work") != work
        if st["held"]:
            if flips:
                hold(t, *st["held"])
        elif st["state"] == "wait" and cur["kind"] not in ("perm", "dialog"):
            if flips or (not st["forced"] and wait_target() != (cur["cls"], cur["kind"], cur["detail"])):
                wait_class(t)

    def begin(t, busy):
        st["state"], st["perm"], st["tasks"], st["fail"] = ("busy" if busy else "wait"), None, {}, None
        st["sent"] = st["asked"] = False
        open_(t, "work" if busy else "idle", "turn" if busy else "operator")

    def wait_class(t):
        """Open the wait that follows a Stop, from the background tasks still running."""
        open_(t, *wait_target())

    for ev in events:
        e, t = ev.get("e"), ev["_t"]
        if e in ("mark", "reason"):
            if e == "reason":
                cur = st["cur"]
                if st["state"] is not None and cur and cur["cls"] == "idle":     # a wait open now, a prompt's too
                    cur["reason"] = ev.get("text")
                else:
                    st["reason"] = ev.get("text")
            elif ev.get("cls") not in ACTIVITY_MARK_CLASSES:
                pass
            elif ev.get("task"):
                tid = str(ev["task"])
                st["sticky"].pop(tid, None)   # a later mark of the session no longer holds for it
                if tid in st["tasks"]:
                    st["tasks"][tid] = (st["tasks"][tid][0], ev["cls"])
                    recheck(t)
            elif st["state"] is not None and any(tid not in st["monitors"] for tid in st["tasks"]):
                for tid, (desc, _) in list(st["tasks"].items()):
                    if tid in st["monitors"]:
                        continue              # a script never runs inside a monitor: the mark is not the monitor's
                    st["sticky"][tid] = ev["cls"]
                    st["tasks"][tid] = (desc, ev["cls"])
                recheck(t)
            elif st["state"] == "wait" and st["cur"]:      # no background task known: the wait open now
                cur = st["cur"]
                if ev.get("cls") == "work" and cur["cls"] == "idle":
                    open_(t, "work", "bg", "marked as work")
                    st["forced"] = True
                elif ev.get("cls") == "wait" and cur["cls"] == "work":
                    open_(t, "idle", "task", "marked as waiting")
                    st["forced"] = True
                elif ev.get("cls") == "operator" and (cur["cls"], cur["kind"]) != ("idle", "operator"):
                    open_(t, "idle", "operator", "marked as waiting for the operator")
                    st["forced"] = True
            if st["state"] is not None:
                st["last"] = t
            continue
        if e == "start":
            if st["state"] is not None and ev.get("src") in ("compact", "clear"):
                st["last"] = t
                continue                       # the session goes on: /compact does not end a wait
            if st["state"] is not None:        # no SessionEnd: the previous run ended with its last event
                close(st["last"] or t)
            begin(t, False)
        elif e == "end":
            if st["state"] is not None:
                close(t)
            st["state"], st["perm"] = None, None
            continue
        elif e == "prompt":
            if st["state"] is None:
                begin(t, True)
            elif st["state"] == "wait":
                cur = st["cur"]
                # what the session really waited for (not a task on the operator); another session's message only
                # when the turn before the wait sent one: it awaited the reply, else the message just ended the wait
                if cur and cur["cls"] == "idle" and cur["kind"] == "operator" and not cur["detail"] and \
                        (ev.get("kind") in ("limit", "timer") or (ev.get("kind") == "peer" and st["asked"])):
                    cur["kind"] = ev["kind"]
                st["state"], st["perm"], st["fail"] = "busy", None, None
                open_(t, "work", "turn")
        elif e in ("stop", "stopfail", "interrupt"):
            if st["state"] is None:
                st["state"] = "busy"
            close(t)
            st["perm"] = None
            st["asked"], st["sent"] = st["sent"], False     # the wait that follows awaits a reply to a message sent
            st["crons"] = int(ev.get("crons") or 0)
            st["tasks"] = dict(x for x in map(add_task, ev.get("bg") or []) if x)   # the Stop knows them all
            st["state"] = "wait"
            if e == "stopfail":
                err = str(ev.get("err") or "")
                st["fail"] = ("limit" if "rate" in err or "limit" in err else "error", err or None)
            else:
                st["fail"] = None
            wait_class(t)
        elif e == "taskend":
            if st["state"] is not None and str(ev.get("task")) in st["tasks"]:
                st["tasks"].pop(str(ev.get("task")))
                recheck(t)
        elif e == "local":                     # a local command: the session runs
            if st["state"] is None:
                begin(t, False)
        elif e in ("perm", "notice"):
            sub = bool(ev.get("sub")) or ev.get("type") == "worker_permission_prompt"
            if e == "notice":
                if ev.get("type") not in ACTIVITY_NOTICE_TYPES or st["perm"]:
                    st["last"] = t
                    continue
                start = t - dt.timedelta(seconds=ACTIVITY_NOTICE_LEAD)
                if st["last"] is not None:
                    start = max(start, st["last"])     # the prompt came after the session's last event
                kind = "dialog" if "elicitation" in str(ev.get("type")) else "perm"
            else:
                if st["perm"] and st["perm"]["tool"] == ev.get("tool") and (t - st["perm"]["t"]).total_seconds() < 60:
                    st["last"] = t
                    continue                   # the same dialog seen twice (hook and transcript)
                start = t
                kind = "dialog" if ev.get("tool") in ACTIVITY_DIALOG_TOOLS else "perm"
            back = False
            if st["state"] is None:
                if sub:
                    continue
                begin(start, True)
            elif st["state"] == "wait":
                if sub:
                    back = True                # a background agent asks: the wait goes on after the answer
                else:                          # a turn that started on its own (its prompt was not seen)
                    st["state"] = "busy"
                    open_(start, "work", "turn")
            if st["cur"]:
                start = max(start, st["cur"]["s"])
            hold(start, kind, ev.get("tool") or None)
            st["perm"] = {"t": start, "tool": ev.get("tool"), "back": back}
        elif e == "tool":
            if ev.get("tool") in ACTIVITY_SEND_TOOLS and not ev.get("sub"):
                st["sent"] = True              # a message to another session: a reply may end the wait after the turn
            ms = ev.get("ms") if isinstance(ev.get("ms"), (int, float)) else 0
            start = t - dt.timedelta(milliseconds=ms)
            sub = bool(ev.get("sub"))
            p = st["perm"]
            if p:
                # Claude Code times a call from its start, after the prompt was answered: a call that starts after
                # the prompt ends the wait (its own, or work that went on meanwhile, such as a subagent's); a call
                # begun before the prompt worked while the session waited
                if ev.get("src_tr") and ev.get("tool") == p["tool"]:
                    end = t                    # a transcript's dialog lasts from its call to its result
                elif start >= p["t"]:
                    end = min(start, t)
                else:
                    end = None
                if end is None:
                    cur = st["cur"]
                    s0 = max(start, cur["s"]) if cur else start
                    if cur and cur["cls"] == "idle" and t > s0:
                        kind, detail = cur["kind"], cur["detail"]
                        open_(s0, "work", "bg" if p["back"] or sub else "turn", "a subagent" if sub else None)
                        hold(t, kind, detail)
                    st["last"] = t
                    continue
                st["perm"] = None
                if p["back"]:
                    wait_class(end)
                    st["last"] = t
                    continue
                open_(end, "work", "turn")
            elif sub:
                st["last"] = t if st["state"] is not None else st["last"]
                continue                       # a subagent's call: its work shows as a background task
            elif st["state"] is None:
                begin(start, True)
            elif st["state"] == "wait":
                st["state"] = "busy"
                open_(max(start, st["cur"]["s"]) if st["cur"] else start, "work", "turn")
            elif ev.get("tool") in ACTIVITY_DIALOG_TOOLS and ms >= 1000:
                s0 = max(start, st["cur"]["s"]) if st["cur"] else start
                hold(s0, "dialog", ev.get("tool"))
                open_(t, "work", "turn")
            if ev.get("asked") and st["cur"] and st["state"] == "busy":
                # the operator answered a permission prompt (transcript): the call is the wait for the answer, its
                # run after the answer not told apart (usually seconds)
                hold(max(start, st["cur"]["s"]), "perm", ev.get("tool") or None)
                open_(t, "work", "turn")
            elif ev.get("wait") and st["cur"] and st["state"] == "busy":
                hold(max(start, st["cur"]["s"]), "command", ev["wait"] if ev["wait"] != "command" else None)
                open_(t, "work", "turn")
            elif ev.get("unsure") and st["cur"]:
                hold(max(start, st["cur"]["s"]), "unsure", ev.get("tool") or None)
                open_(t, "work", "turn")
            launched = add_task(ev.get("bg")) if st["state"] is not None and not sub else None
            if launched:
                st["tasks"][launched[0]] = launched[1]
        st["last"] = t
    if st["state"] is not None:
        end = st["last"]
        if alive_until is not None and (end is None or alive_until > end):
            end = alive_until
        if end is not None:
            close(end)
    return activity_merge(out)


def activity_merge(intervals):
    """Join touching intervals of the same class and kind (a turn split by nothing, two waits for the same thing)."""
    out = []
    for iv in sorted(intervals, key=lambda x: x["s"]):
        if out and out[-1]["e"] >= iv["s"] and out[-1]["cls"] == iv["cls"] and out[-1]["kind"] == iv["kind"] \
                and out[-1]["detail"] == iv["detail"] and \
                (not (out[-1]["reason"] and iv["reason"]) or out[-1]["reason"] == iv["reason"]):
            out[-1]["e"] = max(out[-1]["e"], iv["e"])
            out[-1]["reason"] = out[-1]["reason"] or iv["reason"]
        else:
            out.append(dict(iv))
    return out


def activity_session(sid, path=None, transcript=None, now_t=None):
    """One session's intervals: {session, title, project, estimated_until, intervals, unslept}. Its activity lines when
    it has them, refined by its transcript (turn starts, question dialogs, background task ends); the time before its
    first line (the plugin came later, or the hooks did not run) is estimated from the transcript alone. The computer's
    sleep is cut out, except where the operator corrected a span (their word wins); `unslept` is before that cut."""
    now_t = now_t or now()
    events, meta = activity_read(path) if path else ([], {})
    tr_events, info = activity_transcript(transcript) if transcript else ([], {})
    alive = None
    if events:
        first = events[0]["_t"]
        before = [ev for ev in tr_events if ev["_t"] < first]
        extra = [ev for ev in tr_events if ev["_t"] >= first and
                 (ev["e"] in ("prompt", "taskend", "interrupt", "end") or     # end: /exit, if SessionEnd was lost
                  (ev["e"] in ("perm", "tool") and ev.get("tool") in ACTIVITY_DIALOG_TOOLS))]
        for ev in extra:
            ev.pop("unsure", None)
        stream = before + sorted(events + extra, key=lambda r: (r["_t"], 0 if r.get("src_tr") else 1, r["_i"]))
        estimated_until = first if before else None
        if events[-1].get("e") != "end" and (sid == session_id() or
                                             (meta.get("pid") and activity_pid_alive(meta["pid"], meta.get("pid_t")))):
            alive = now_t                     # still running: its last wait lasts until now
    else:
        stream = tr_events
        estimated_until = ACTIVITY_WHOLE if tr_events else None
    unslept = activity_fixed(activity_intervals(stream, alive_until=alive), meta.get("fixes"))
    intervals = activity_awake(unslept, activity_sleeps_unfixed(activity_sleeps(now_t), meta.get("fixes")))
    project = meta.get("project")
    if not project and info.get("cwd"):
        try:
            project = canon_path(project_root(Path(local_path(info["cwd"]))))
        except Exception:
            project = canon_path(info["cwd"])
    return {"session": sid, "title": info.get("title"), "project": project, "estimated_until": estimated_until,
            "intervals": intervals, "unslept": unslept}


def activity_sleeps_unfixed(sleeps, fixes):
    """The sleep spans less the spans the operator corrected: they say the computer was awake while the session ran."""
    fixed = activity_union([(fx["s"], fx["e"]) for fx in fixes or []])
    return activity_minus(sleeps, fixed) if fixed and sleeps else sleeps


def activity_fixed(intervals, fixes):
    """The intervals with the operator's corrections applied, the later over the earlier: where the session ran, a
    fixed span takes the class the operator gave, marked as theirs; where it did not run, a correction changes
    nothing (not running is a fact of the process, not a judgement). The computer's sleep is no such fact: the log
    cannot tell a frozen computer from a standby that let processes run, so a fixed span is not cut out as sleep."""
    for fx in fixes or []:
        out = []
        for iv in intervals:
            if iv["e"] <= fx["s"] or iv["s"] >= fx["e"]:
                out.append(iv)
                continue
            if iv["s"] < fx["s"]:
                out.append(dict(iv, e=fx["s"]))
            out.append(dict(iv, s=max(iv["s"], fx["s"]), e=min(iv["e"], fx["e"]), cls=fx["cls"],
                            kind=ACTIVITY_FIX_KIND[fx["cls"]], detail=None, reason=fx.get("reason")))
            if iv["e"] > fx["e"]:
                out.append(dict(iv, s=fx["e"]))
        intervals = activity_merge(out)
    return intervals


# ───────────── the computer's sleep: no session runs then ─────────────

_activity_sleep_memo = {}


def activity_sleep_text(since):
    """The system log's sleep and wake records since `since`, as its tool prints them, or None where no log can be read:
    Windows' System log through wevtutil (also from WSL, whose machine is the Windows one), systemd's journal, macOS's
    pmset log. ORCH_SLEEP names a file to read instead (any of the three forms)."""
    src = os.environ.get("ORCH_SLEEP", "")
    if src:
        try:
            return Path(src).read_text(encoding="utf-8", errors="replace")
        except OSError:
            return None
    import platform
    import shutil
    import subprocess
    wsl = bool(os.environ.get("WSL_DISTRO_NAME")) or "microsoft" in platform.release().lower()
    if os.name == "nt" or wsl:
        exe = shutil.which("wevtutil") or shutil.which("wevtutil.exe")    # WSL: on the Windows PATH it appends
        stamp = since.astimezone(dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.000Z")
        argv = [exe, "qe", "System", "/f:xml",
                "/q:*[System[((Provider[@Name='Microsoft-Windows-Kernel-Power'] and (EventID=506 or EventID=507)) or "
                "(Provider[@Name='Microsoft-Windows-Power-Troubleshooter'] and EventID=1)) and "
                "TimeCreated[@SystemTime>='%s']]]" % stamp]
    elif sys.platform == "darwin":
        argv = [shutil.which("pmset"), "-g", "log"]
    else:
        argv = [shutil.which("journalctl"), "-q", "--no-pager", "-o", "short-iso-precise", "-t", "systemd-sleep",
                "--since", since.astimezone().strftime("%Y-%m-%d %H:%M:%S")]
    if not argv[0]:
        return None
    try:
        r = subprocess.run(argv, capture_output=True, timeout=30, stdin=subprocess.DEVNULL,
                           creationflags=0x08000000 if os.name == "nt" else 0)    # CREATE_NO_WINDOW
    except (OSError, ValueError, subprocess.SubprocessError):
        return None
    return r.stdout.decode("utf-8", "replace") if r.returncode == 0 else None


def activity_sleep_spans(text):
    """[(asleep, awake)] from sleep and wake records: Windows' (wevtutil XML: Kernel-Power 506 and 507, a modern standby
    entered and left; Power-Troubleshooter 1, logged at the wake from a sleep or hibernation with both times), systemd's
    (systemd-sleep: entering a sleep state, returned from it) or macOS's (pmset: Sleep, then Wake or DarkWake). An entry
    with no exit is dropped at the next entry: its exit record was lost."""
    def stamp(s):
        s = re.sub(r"(\.\d{6})\d+", r"\1", s.strip()).replace("Z", "+00:00")
        s = re.sub(r"([+-]\d\d)(\d\d)$", r"\1:\2", s.replace(" +", "+").replace(" -", "-"))
        t = parse_iso(s.replace(" ", "T", 1))
        return t.astimezone() if t else None      # local, as the report reads the clock

    marks = []                                # (when it was logged, "in" | "out" | "whole", its span)
    for ev in re.findall(r"<Event[ >].*?</Event>", text, re.S):
        eid = re.search(r"<EventID[^>]*>(\d+)</EventID>", ev)
        when = re.search(r"SystemTime=['\"]([^'\"]+)['\"]", ev)
        t = stamp(when.group(1)) if when else None
        if not (eid and t):
            continue
        if "Microsoft-Windows-Kernel-Power" in ev and eid.group(1) in ("506", "507"):
            marks.append((t, "in" if eid.group(1) == "506" else "out", None))
        elif "Microsoft-Windows-Power-Troubleshooter" in ev and eid.group(1) == "1":
            got = dict(re.findall(r"<Data Name=['\"](SleepTime|WakeTime)['\"]>([^<]+)</Data>", ev))
            s, e = stamp(got.get("SleepTime", "")), stamp(got.get("WakeTime", ""))
            if s and e and e > s:
                marks.append((e, "whole", (s, e)))
    for line in text.splitlines():
        m = re.match(r"(\d{4}-\d\d-\d\dT\S+)\s+\S+\s+systemd-sleep\[\d+\]:\s+(.*)", line)
        if m:
            kind = "in" if re.search(r"Entering sleep state|Suspending system|Hibernating system", m.group(2)) else \
                "out" if re.search(r"returned from sleep|System resumed", m.group(2)) else None
        else:
            m = re.match(r"(\d{4}-\d\d-\d\d \d\d:\d\d:\d\d [+-]\d{4}) (Sleep|Wake|DarkWake)\s", line)
            kind = ("in" if m.group(2) == "Sleep" else "out") if m else None
        t = stamp(m.group(1)) if kind else None
        if t:
            marks.append((t, kind, None))
    spans, entered = [], None
    for t, kind, whole in sorted(marks, key=lambda x: x[0]):
        if kind == "in":
            entered = t
        elif kind == "out":
            if entered is not None and t > entered:
                spans.append((entered, t))
            entered = None
        else:                                 # Windows logs it at the wake, after an empty standby of that moment
            spans.append(whole)
            entered = None
    return activity_union(spans)


def activity_sleeps(now_t=None):
    """The computer's sleep spans of the last ACTIVITY_KEEP_DAYS days, sorted: those ACTIVITY_SLEEP_FILE keeps and
    those the system log adds since its last reading (a day back, for a record written late); the file keeps what the
    log's rotation drops. Read once per run; [] with ORCH_SLEEP=0 or where no log was ever read."""
    if "spans" in _activity_sleep_memo:
        return _activity_sleep_memo["spans"]
    if os.environ.get("ORCH_SLEEP") == "0":
        return []
    now_t = now_t or now()
    floor = now_t - dt.timedelta(days=ACTIVITY_KEEP_DAYS)
    keep = activity_enabled()
    try:
        cache = read_json(ACTIVITY_SLEEP_FILE, {}) if keep else {}
        cache = cache if isinstance(cache, dict) else {}
    except Exception:
        cache = {}
    spans = []
    for pair in cache.get("spans") or []:
        try:
            s, e = parse_iso(pair[0]), parse_iso(pair[1])
        except (TypeError, IndexError):
            continue
        if s and e and e > s:
            spans.append((s.astimezone(), e.astimezone()))
    checked = parse_iso(cache.get("checked")) if isinstance(cache.get("checked"), str) else None
    text = activity_sleep_text(max(floor, checked - dt.timedelta(days=1)) if checked else floor)
    if text is not None:
        spans.extend(activity_sleep_spans(text))
    spans = [(s, e) for s, e in activity_union(spans) if e > floor and s < now_t]
    if keep and text is not None:
        try:
            write_json(ACTIVITY_SLEEP_FILE, {"v": 1, "checked": iso(now_t), "spans": [[iso(s), iso(e)] for s, e in spans]},
                       compact=True)
        except Exception:                     # the report stands without its copy
            pass
    spans = activity_sleep_trim(spans, activity_machine_times())
    _activity_sleep_memo["spans"] = spans
    return spans


def activity_machine_times():
    """The times of every session's activity lines on this machine, sorted: what shows the computer ran then."""
    out = []
    try:
        paths = sorted(ACTIVITY_DIR.glob("*.jsonl"))
    except OSError:
        return out
    for p in paths:
        try:
            text = p.read_text(encoding="utf-8", errors="replace")
        except OSError:
            continue
        for s in re.findall(r'"t":\s*"([^"]+)"', text):     # each line's own time (no nested record has one)
            t = activity_time(s)
            if t:
                out.append(t)
    out.sort()
    return out


def activity_sleep_trim(spans, times):
    """The sleep spans less the stretches the computer was evidently awake: within a span that holds activity lines,
    each stretch between two of them, or between one and the span's edge, of at most ACTIVITY_STANDBY_GAP_MIN
    minutes (modern standby lets processes run). A span with no line inside stays whole."""
    import bisect
    if not times:
        return spans
    gap = dt.timedelta(minutes=ACTIVITY_STANDBY_GAP_MIN)
    out = []
    for s, e in spans:
        inside = times[bisect.bisect_right(times, s):bisect.bisect_left(times, e)]
        if not inside:
            out.append((s, e))
            continue
        points = [s] + inside + [e]
        awake = activity_union([(a, b) for a, b in zip(points, points[1:]) if b - a <= gap])
        out.extend(activity_minus([(s, e)], awake))
    return out


def activity_sleep_between(sleeps, a, b):
    """The sleep spans (sorted, joined) that reach into [a, b)."""
    import bisect
    memo = _activity_sleep_memo
    if memo.get("of") is not sleeps:          # the starts, listed once per list of spans
        memo["of"], memo["starts"] = sleeps, [s for s, _ in sleeps]
    i = max(0, bisect.bisect_right(memo["starts"], a) - 1)
    out = []
    while i < len(sleeps) and sleeps[i][0] < b:
        if sleeps[i][1] > a:
            out.append(sleeps[i])
        i += 1
    return out


def activity_awake(intervals, sleeps):
    """The intervals with the computer's sleep cut out: no session runs while it sleeps."""
    if not sleeps or not intervals:
        return intervals
    out = []
    for iv in intervals:
        start = iv["s"]
        for s, e in activity_sleep_between(sleeps, iv["s"], iv["e"]):
            if s > start:
                out.append(dict(iv, s=start, e=s))
            start = max(start, e)
        if start < iv["e"]:
            out.append(dict(iv, s=start, e=iv["e"]))
    return out


def activity_both(spans, sleeps):
    """The parts of the joined `spans` that the sleep spans cover."""
    if not spans or not sleeps:
        return []
    return activity_minus(spans, activity_minus(spans, activity_sleep_between(sleeps, spans[0][0], spans[-1][1])))


# ───────────── days, projects and the report ─────────────

def activity_clip(intervals, a, b):
    out = []
    for iv in intervals:
        s, e = max(iv["s"], a), min(iv["e"], b)
        if e > s:
            out.append(dict(iv, s=s, e=e))
    return out


def activity_union(spans):
    """Sorted, joined (start, end) pairs."""
    out = []
    for s, e in sorted(spans):
        if out and s <= out[-1][1]:
            out[-1] = (out[-1][0], max(out[-1][1], e))
        else:
            out.append((s, e))
    return out


def activity_minus(spans, cut):
    """spans minus cut, both joined and sorted."""
    out = []
    for s, e in spans:
        pieces = [(s, e)]
        for cs, ce in cut:
            nxt = []
            for ps, pe in pieces:
                if ce <= ps or cs >= pe:
                    nxt.append((ps, pe))
                    continue
                if cs > ps:
                    nxt.append((ps, cs))
                if ce < pe:
                    nxt.append((ce, pe))
            pieces = nxt
        out.extend(pieces)
    return out


def activity_secs(spans):
    return sum((e - s).total_seconds() for s, e in spans)


def activity_dur(sec):
    sec = int(round(sec))
    h, rem = divmod(sec, 3600)
    m, s = divmod(rem, 60)
    if h:
        return "%dh %02dm" % (h, m)
    if m:
        return "%dm %02ds" % (m, s)
    return "%ds" % s


def activity_day_bounds(day):
    a = day_start(day)
    b = day_start((dt.date.fromisoformat(day) + dt.timedelta(days=1)).isoformat())
    return a, b


def activity_day(session, day, now_t):
    """A session's day: its intervals clipped to the day, the not-running spans and the totals (seconds); None when
    the session did not run that day."""
    a, b = activity_day_bounds(day)
    ivs = activity_clip(session["intervals"], a, b)
    if not ivs:
        return None
    upto = min(b, max(now_t, a))
    running = activity_union([(iv["s"], iv["e"]) for iv in ivs])
    off = activity_minus([(a, upto)], running)
    asleep = activity_both(off, activity_sleeps(now_t))
    later = [(upto, b)] if upto < b else []
    tot = {c: sum((iv["e"] - iv["s"]).total_seconds() for iv in ivs if iv["cls"] == c) for c in ("work", "idle", "unsure")}
    tot["off"] = activity_secs(off)
    tot["asleep"] = activity_secs(asleep)
    tot["later"] = activity_secs(later)
    by = {}
    for iv in ivs:
        if iv["cls"] == "idle":
            label = ACTIVITY_KIND_LABEL.get(iv["kind"], iv["kind"])
            by[label] = by.get(label, 0) + (iv["e"] - iv["s"]).total_seconds()
    tot["idle_by"] = by
    est = session["estimated_until"]
    return {"session": session["session"], "title": session["title"], "project": session["project"],
            "estimated_until": est if est and est > a else None, "intervals": ivs,
            "off": sorted(asleep + activity_minus(off, asleep)), "asleep": asleep, "totals": tot}


def activity_scan(folder, depth):
    """{stem: (path, mtime)} of the *.jsonl files in `folder` (depth 1) or in its subfolders (depth 2). os.scandir
    gives each file's time with the listing on Windows, where a separate stat per file is slow."""
    out = {}
    try:
        with os.scandir(str(folder)) as it:
            entries = list(it)
    except OSError:
        return out
    for d in entries:
        try:
            if depth == 2 and d.is_dir():
                out.update(activity_scan(d.path, 1))
            elif depth == 1 and d.name.endswith(".jsonl") and d.is_file():
                out[d.name[:-6]] = (Path(d.path), d.stat().st_mtime)
        except OSError:
            continue
    return out


def activity_sessions(project=None, folder=None, sid=None, since=None, every=False):
    """Sessions to report: [(id, activity path or None, transcript path or None)] whose project is `project`, lies
    under `folder`, or whose id is (or starts with) `sid`, or all with `every`; only those touched since the `since`
    timestamp."""
    lines = activity_scan(ACTIVITY_DIR, 1)
    transcripts = activity_scan(claude_dir() / "projects", 2)
    out, roots = [], {}
    for s in sorted(set(lines) | set(transcripts)):
        ap, tp = lines.get(s), transcripts.get(s)
        if sid and not s.startswith(sid):
            continue
        if since and max(x[1] for x in (ap, tp) if x) < since and not (ap and activity_maybe_live(s, ap[0])):
            continue
        out.append((s, ap[0] if ap else None, tp[0] if tp else None))
    if sid:
        return out
    keep = []
    for s, ap, tp in out:
        proj = None
        if ap is not None:
            try:
                with ap.open(encoding="utf-8", errors="replace") as f:
                    for line in f:
                        try:
                            rec = json.loads(line)
                        except ValueError:
                            continue
                        if isinstance(rec, dict) and rec.get("project"):
                            proj = rec["project"]
                            break
            except OSError:
                pass
        if proj is None and tp is not None:
            cwd = activity_transcript_cwd(tp)
            if cwd:
                if cwd not in roots:
                    try:
                        roots[cwd] = canon_path(project_root(Path(local_path(cwd))))
                    except Exception:
                        roots[cwd] = canon_path(cwd)
                proj = roots[cwd]
        if every or (proj and ((folder and daily_under(folder, proj)) or (not folder and proj == project))):
            keep.append((s, ap, tp))
    return keep


def activity_maybe_live(sid, path):
    """True when a session's activity file does not end with its SessionEnd and its process still runs: a session
    that has waited since an earlier day, with no line written since."""
    try:
        with Path(path).open("rb") as f:
            f.seek(0, 2)
            f.seek(max(0, f.tell() - 4096))
            tail = f.read().decode("utf-8", "replace").splitlines()
    except OSError:
        return False
    for line in reversed(tail):
        try:
            rec = json.loads(line)
        except ValueError:
            continue
        if isinstance(rec, dict) and rec.get("e") and rec["e"] != "fix":     # a correction is written any time later
            if rec["e"] == "end":
                return False
            break
    else:
        return False
    if sid == session_id():
        return True
    events, meta = activity_read(path)
    return bool(meta.get("pid") and activity_pid_alive(meta["pid"], meta.get("pid_t")))


def session_live(sid, entry, t):
    """True for a session of sessions.json seen within ACTIVE_MIN minutes, or whose process still runs."""
    seen = parse_iso(str(entry.get("seen") or ""))
    if seen is not None and (t - seen).total_seconds() < ACTIVE_MIN * 60:
        return True
    path = activity_path(sid)
    return bool(path is not None and path.exists() and activity_maybe_live(sid, path))


def activity_transcript_cwd(path):
    """The working folder a transcript names first (within its first 200 lines), or None."""
    try:
        with Path(path).open(encoding="utf-8", errors="replace") as f:
            for i, line in enumerate(f):
                if i > 200:
                    break
                if '"cwd"' in line:
                    try:
                        ev = json.loads(line)
                    except ValueError:
                        continue
                    if isinstance(ev, dict) and isinstance(ev.get("cwd"), str):
                        return ev["cwd"]
    except OSError:
        pass
    return None


def activity_days(a):
    """The local days a report covers, oldest first: --day, --since/--until or --days; default today."""
    today = now().date()
    if getattr(a, "day", None):
        return [dt.date.fromisoformat(a.day).isoformat()]
    until = dt.date.fromisoformat(a.until) if getattr(a, "until", None) else today
    if getattr(a, "since", None):
        since = dt.date.fromisoformat(a.since)
    elif getattr(a, "days", None):
        since = until - dt.timedelta(days=max(1, a.days) - 1)
    else:
        since = until
    if since > until:
        raise ValueError("--since %s is after --until %s" % (since.isoformat(), until.isoformat()))
    return [(since + dt.timedelta(days=i)).isoformat() for i in range((until - since).days + 1)]


def activity_iv_json(iv):
    out = {"start": iso(iv["s"]), "end": iso(iv["e"]), "seconds": round((iv["e"] - iv["s"]).total_seconds())}
    if iv["cls"] == "idle":
        out["waiting_for"] = ACTIVITY_KIND_LABEL.get(iv["kind"], iv["kind"])
    elif iv["cls"] == "work":
        out["what"] = ACTIVITY_KIND_LABEL.get(iv["kind"], iv["kind"])
    if iv.get("detail"):
        out["detail"] = iv["detail"]
    if iv.get("reason"):
        out["reason"] = iv["reason"]
    if iv["kind"] in ACTIVITY_FIX_KIND.values():
        out["operator"] = True                # the operator's correction (orch activity fix)
    return out


def activity_clock(t, b):
    """HH:MM:SS of a moment within the day that ends at `b` (23 or 25 hours after its start on a day the clocks
    change); the day's end reads 24:00:00."""
    if (b - t).total_seconds() <= 0.5:
        return "24:00:00"
    return t.strftime("%H:%M:%S")


def activity_report_day(day, rows, now_t, totals_only):
    """Text lines of one day: each session's work and idle intervals and their sums, then all sessions together."""
    a, b = activity_day_bounds(day)
    lines = ["%s" % day]
    for r in rows:
        tot = r["totals"]
        est = r["estimated_until"]
        note = ""
        if est:
            note = " (estimated from its transcript%s)" % (
                "" if est >= min(b, now_t) else " until %s" % activity_clock(est, b))
        head = "  Session %s%s%s" % (r["session"][:8], " · " + activity_cut(r["title"], 60) if r["title"] else "", note)
        lines.append(head)
        groups = [("Work", "work"), ("Idle", "idle")]
        if tot["unsure"]:
            groups.append(("Undecided", "unsure"))
        for label, cls in groups:
            ivs = [iv for iv in r["intervals"] if iv["cls"] == cls]
            lines.append("    %s: %s%s" % (label, activity_dur(tot[cls]),
                                           " — " + activity_by_kind(tot["idle_by"]) if cls == "idle" and tot[cls] else ""))
            if totals_only:
                continue
            for iv in ivs:
                what = ACTIVITY_KIND_LABEL.get(iv["kind"], iv["kind"])
                if iv.get("detail") and iv["kind"] != "turn":
                    what += (": " if what else "") + activity_cut(iv["detail"], 90)
                if iv.get("reason"):
                    what += " — reason: " + iv["reason"]
                lines.append("      %s–%s  %8s  %s" % (activity_clock(iv["s"], b), activity_clock(iv["e"], b),
                                                     activity_dur((iv["e"] - iv["s"]).total_seconds()), what))
        lines.append("    Not running: %s%s" % (activity_dur(tot["off"]), " — %s %s" % (
            ACTIVITY_ASLEEP, activity_dur(tot["asleep"])) if tot["asleep"] else ""))
        if not totals_only:
            for s, e in r["off"]:
                lines.append(("      %s–%s  %8s  %s" % (activity_clock(s, b), activity_clock(e, b), activity_dur(
                    (e - s).total_seconds()), ACTIVITY_ASLEEP if (s, e) in r["asleep"] else "")).rstrip())
        parts = [activity_dur(tot["work"]), activity_dur(tot["idle"])] + \
            ([activity_dur(tot["unsure"])] if tot["unsure"] else []) + [activity_dur(tot["off"])]
        whole = tot["work"] + tot["idle"] + tot["unsure"] + tot["off"]
        span = (min(b, max(now_t, a)) - a).total_seconds()
        check = "✓" if abs(whole - span) < 1.5 else "✗ (%s expected)" % activity_dur(span)
        lines.append("    Check: %s = %s %s%s" % (" + ".join(parts), activity_dur(whole), check,
                                                ", the rest of the day is still ahead" if tot["later"] else ""))
    if len(rows) > 1:
        u = activity_union_totals(rows, a, b, now_t)
        lines.append("  All %d sessions: work %s (at least one session working)%s · idle %s (running, none working) · "
                     "not running %s%s" % (len(rows), activity_dur(u["work"]),
                                           " · undecided %s" % activity_dur(u["undecided"]) if u["undecided"] else "",
                                           activity_dur(u["idle"]), activity_dur(u["off"]),
                                           " (%s %s)" % (ACTIVITY_ASLEEP, activity_dur(u["asleep"])) if u["asleep"] else ""))
    return lines


def activity_by_kind(by):
    """'waiting for the operator 2h 10m · permission prompt 12m 00s', the longest first."""
    return " · ".join("%s %s" % (k, activity_dur(v)) for k, v in sorted(by.items(), key=lambda x: (-x[1], x[0])) if v)


def activity_union_totals(rows, a, b, now_t):
    upto = min(b, max(now_t, a))
    work = activity_union([(iv["s"], iv["e"]) for r in rows for iv in r["intervals"] if iv["cls"] == "work"])
    unsure = activity_minus(activity_union([(iv["s"], iv["e"]) for r in rows for iv in r["intervals"]
                                            if iv["cls"] == "unsure"]), work)
    running = activity_union([(iv["s"], iv["e"]) for r in rows for iv in r["intervals"]])
    off = activity_minus([(a, upto)], running)
    return {"work": activity_secs(work), "undecided": activity_secs(unsure),
            "idle": activity_secs(activity_minus(activity_minus(running, work), unsure)),
            "off": activity_secs(off), "asleep": activity_secs(activity_both(off, activity_sleeps(now_t)))}


def activity_totals(days, project=None, folder=None, every=False, now_t=None):
    """The session time of `orch usage --daily` over `days` (YYYY-MM-DD, oldest first), in whole seconds: each
    session's work, idle and undecided time added up, and the idle time by what was awaited; all sessions together
    (work while at least one works, idle while the running ones all wait, not running while none runs, up to now, and
    of that the computer's sleep); the same per day a session ran, and per project."""
    now_t = now_t or now()
    since = activity_day_bounds(days[0])[0].timestamp()
    sessions = [activity_session(s, ap, tp, now_t)
                for s, ap, tp in activity_sessions(project=project, folder=folder, since=since, every=every)]
    seen, by_project, per_day = set(), {}, []
    whole = {"work": 0.0, "idle": 0.0, "undecided": 0.0}
    whole_by = {}
    together = {"work": 0.0, "undecided": 0.0, "idle": 0.0, "not_running": 0.0, "asleep": 0.0}
    estimated = False
    for day in days:
        a, b = activity_day_bounds(day)
        rows = [r for r in (activity_day(s, day, now_t) for s in sessions) if r]
        if not rows:
            upto = min(b, max(now_t, a))
            together["not_running"] += (upto - a).total_seconds()
            together["asleep"] += activity_secs(activity_both([(a, upto)], activity_sleeps(now_t)))
            continue
        u = activity_union_totals(rows, a, b, now_t)
        day_all = {"work": u["work"], "undecided": u["undecided"], "idle": u["idle"], "not_running": u["off"],
                   "asleep": u["asleep"]}
        day_sum = {"work": 0.0, "idle": 0.0, "undecided": 0.0}
        day_by = {}
        for r in rows:
            seen.add(r["session"])
            estimated = estimated or bool(r["estimated_until"])
            p = by_project.setdefault(r["project"], {"sessions": set(), "work": 0.0, "idle": 0.0, "undecided": 0.0})
            p["sessions"].add(r["session"])
            for k, c in (("work", "work"), ("idle", "idle"), ("undecided", "unsure")):
                day_sum[k] += r["totals"][c]
                p[k] += r["totals"][c]
            for k, v in r["totals"]["idle_by"].items():
                day_by[k] = day_by.get(k, 0) + v
                whole_by[k] = whole_by.get(k, 0) + v
        for k in whole:
            whole[k] += day_sum[k]
        for k in together:
            together[k] += day_all[k]
        per_day.append(dict({k: round(v) for k, v in day_sum.items()}, day=day, sessions=len(rows),
                            idle_by={k: round(v) for k, v in day_by.items()},
                            all_sessions={k: round(v) for k, v in day_all.items()}))
    projects = [dict({k: round(p[k]) for k in ("work", "idle", "undecided")}, project=proj, sessions=len(p["sessions"]))
                for proj, p in by_project.items()]
    projects.sort(key=lambda p: (-p["work"], -p["idle"], p["project"] or ""))
    return dict({k: round(v) for k, v in whole.items()}, sessions=len(seen), estimated=estimated,
                idle_by={k: round(v) for k, v in whole_by.items()},
                all_sessions={k: round(v) for k, v in together.items()}, days=per_day, projects=projects)


def cmd_activity(a):
    action = getattr(a, "action", None)
    if action in ("note", "mark"):
        return cmd_activity_write(a)
    if action == "fix":
        return cmd_activity_fix(a)
    try:
        days = activity_days(a)
    except ValueError as ex:
        print("orch: %s" % ex, file=sys.stderr)
        return 2
    if getattr(a, "project", None) and getattr(a, "under", None):
        print("orch: use either --project or --under, not both", file=sys.stderr)
        return 2
    now_t = now()
    project = daily_project_of(getattr(a, "project", None))
    folder = daily_project_of(a.under) if getattr(a, "under", None) else None
    since = activity_day_bounds(days[0])[0].timestamp()
    found = activity_sessions(project=project, folder=folder, sid=getattr(a, "session", None), since=since)
    sessions = [activity_session(s, ap, tp, now_t) for s, ap, tp in found]
    report, lines = [], []
    scope = ("sessions %s…" % a.session) if getattr(a, "session", None) else \
        ("every project under %s" % folder) if folder else project
    lines.append("Activity of %s (local time; work and idle by the session's hooks, a session without them is "
                 "estimated from its transcript)" % scope)
    for day in days:
        rows = [r for r in (activity_day(s, day, now_t) for s in sessions) if r]
        a0, b0 = activity_day_bounds(day)
        if getattr(a, "json", False):
            report.append({"day": day, "sessions": [{
                "session": r["session"], "title": r["title"], "project": r["project"],
                "estimated": bool(r["estimated_until"]),
                "estimated_until": iso(r["estimated_until"]) if r["estimated_until"] not in (None, ACTIVITY_WHOLE) else None,
                "work": [activity_iv_json(iv) for iv in r["intervals"] if iv["cls"] == "work"],
                "idle": [activity_iv_json(iv) for iv in r["intervals"] if iv["cls"] == "idle"],
                "undecided": [activity_iv_json(iv) for iv in r["intervals"] if iv["cls"] == "unsure"],
                "not_running": [dict({"start": iso(s), "end": iso(e), "seconds": round((e - s).total_seconds())},
                                     **({"asleep": True} if (s, e) in r["asleep"] else {})) for s, e in r["off"]],
                "totals": {"work": round(r["totals"]["work"]), "idle": round(r["totals"]["idle"]),
                           "undecided": round(r["totals"]["unsure"]), "not_running": round(r["totals"]["off"]),
                           "asleep": round(r["totals"]["asleep"]), "ahead": round(r["totals"]["later"]),
                           "idle_by": {k: round(v) for k, v in r["totals"]["idle_by"].items()}}} for r in rows],
                "all_sessions": {("not_running" if k == "off" else k): round(v)
                                 for k, v in activity_union_totals(rows, a0, b0, now_t).items()}})
            continue
        if not rows:
            lines.append("%s\n  no session ran" % day)
            continue
        lines.extend(activity_report_day(day, rows, now_t, getattr(a, "totals", False)))
    if getattr(a, "json", False):
        print(json.dumps({"scope": scope, "days": report}, ensure_ascii=False, indent=1))
    else:
        print("\n".join(lines))
    return 0


def cmd_activity_write(a):
    """`orch activity note TEXT` and `orch activity mark [TASK] wait|work|operator`: a line in this session's activity
    file."""
    sid = getattr(a, "session", None) or session_id()
    if not activity_path(sid):
        print("orch: no Claude Code session here (CLAUDE_CODE_SESSION_ID is not set): give --session ID", file=sys.stderr)
        return 2
    rec = {"t": activity_stamp()}
    if a.action == "note":
        text = activity_cut(" ".join(a.args or []), ACTIVITY_REASON_CHARS)
        if not text:
            print("orch: activity note needs the reason, e.g. orch activity note \"waiting for free memory\"",
                  file=sys.stderr)
            return 2
        rec.update(e="reason", text=text)
        done = "Noted as the reason of the wait open now, or else of the next one: %s" % text
    else:
        args = list(a.args or [])
        if not args or args[-1] not in ACTIVITY_MARK_CLASSES or len(args) > 2:
            print("orch: activity mark [TASK] wait|work|operator", file=sys.stderr)
            return 2
        rec.update(e="mark", cls=args[-1])
        what = ACTIVITY_MARKED[args[-1]]
        if len(args) == 2:
            rec["task"] = args[0]
            done = "Background task %s counts as %s." % (args[0], what)
        else:
            done = ("From now, the background shell tasks running now (not monitors) count as %s until they end or the "
                    "next mark; with none running, the wait open now counts as %s until the next turn." % (
                        what, "work" if args[-1] == "work" else "idle" if args[-1] == "wait" else what))
    if not activity_append(sid, rec):
        print("orch: could not write %s" % activity_path(sid), file=sys.stderr)
        return 1
    print(done)
    return 0


def cmd_activity_fix(a):
    """`orch activity fix HH:MM[:SS]-HH:MM[:SS] work|idle`: the operator's correction of a past span of a session (the
    operator was reading its output, so it was not idle; or the reverse). A line in the session's activity file; the
    report applies it over what the hooks and the transcript give, marked as the operator's."""
    args = list(a.args or [])
    m = re.fullmatch(r"(\d{1,2}):(\d{2})(?::(\d{2}))?\s*[-–]\s*(\d{1,2}):(\d{2})(?::(\d{2}))?", " ".join(args[:-1]))
    if len(args) < 2 or args[-1] not in ACTIVITY_FIX_KIND or not m:
        print("orch: activity fix HH:MM[:SS]-HH:MM[:SS] work|idle [--day YYYY-MM-DD] [--reason TEXT]", file=sys.stderr)
        return 2
    try:
        day = dt.date.fromisoformat(a.day) if getattr(a, "day", None) else now().date()
        hms = [int(x or 0) for x in m.groups()]
        span = []
        for h, mi, s in (hms[:3], hms[3:]):
            if mi > 59 or s > 59 or h > 24 or (h == 24 and (mi or s)):
                raise ValueError("no such time of day: %02d:%02d:%02d" % (h, mi, s))
            span.append(dt.datetime.combine(day, dt.time(0)) + dt.timedelta(hours=h, minutes=mi, seconds=s))
    except ValueError as ex:
        print("orch: %s" % ex, file=sys.stderr)
        return 2
    s, e = (x.astimezone() for x in span)
    if e <= s:
        e += dt.timedelta(days=1)             # a span across midnight: 23:30-00:30
    now_t = now()
    if s >= now_t:
        print("orch: %s is still ahead: a correction is of the past" % s.strftime("%Y-%m-%d %H:%M:%S"),
              file=sys.stderr)
        return 2
    e = min(e, now_t)
    target = getattr(a, "session", None) or session_id()
    if not target:
        print("orch: no Claude Code session here (CLAUDE_CODE_SESSION_ID is not set): give --session ID",
              file=sys.stderr)
        return 2
    found = activity_sessions(sid=target)
    found = [x for x in found if x[0] == target] or found      # an id, or the start of one (as the report shows it)
    if len(found) != 1:
        print("orch: %s" % ("no session %s" % target if not found else
                            "%d sessions start with %s: give more of the id" % (len(found), target)), file=sys.stderr)
        return 2
    sid, ap, tp = found[0]
    session = activity_session(sid, ap, tp, now_t)
    ran = activity_clip(session["unslept"], s, e)          # a span cut as sleep is the operator's to correct too
    stamp = "%s–%s" % (s.strftime("%Y-%m-%d %H:%M:%S"), e.strftime("%H:%M:%S"))
    if not ran:
        print("orch: session %s did not run %s: nothing to correct" % (sid[:8], stamp), file=sys.stderr)
        return 2
    reason = activity_cut(getattr(a, "reason", None) or "", ACTIVITY_REASON_CHARS)
    rec = {"t": activity_stamp(now_t), "e": "fix", "s": s.isoformat(timespec="seconds"),
           "until": e.isoformat(timespec="seconds"), "cls": args[-1]}
    if reason:
        rec["reason"] = reason
    if not activity_append(sid, rec, first=False):      # the session's project comes from its own lines or transcript
        print("orch: could not write %s" % activity_path(sid), file=sys.stderr)
        return 1
    was = {}
    for iv in activity_clip(session["intervals"], s, e):
        c = {"unsure": "undecided"}.get(iv["cls"], iv["cls"])
        was[c] = was.get(c, 0) + (iv["e"] - iv["s"]).total_seconds()
    total = activity_secs(activity_union([(iv["s"], iv["e"]) for iv in ran]))
    if total - sum(was.values()) >= 1:
        was[ACTIVITY_ASLEEP] = total - sum(was.values())
    was = {c: v for c, v in was.items() if v >= 0.5}       # a log's fraction of a second at a span's edge
    print("Session %s, %s: %s%s counts as %s, marked as %s (was %s)." % (
        sid[:8], stamp, activity_dur(total), " of running time" if total < (e - s).total_seconds() - 1 else "",
        args[-1], ACTIVITY_KIND_LABEL[ACTIVITY_FIX_KIND[args[-1]]],
        ", ".join("%s %s" % (c, activity_dur(v)) for c, v in sorted(was.items()))))
    return 0
