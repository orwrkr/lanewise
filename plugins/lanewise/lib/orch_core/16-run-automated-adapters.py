# ───────────────────────── run (automated adapters) ─────────────────────────

LIMIT_PATTERNS = [
    r"usage limit", r"rate[ _-]?limit", r"\b429\b", r"too many requests", r"quota",
    r"limit (?:has been )?(?:reached|exceeded)", r"exceeded your", r"out of credits",
]
UNTIL_IN = re.compile(r"(?:try again|retry|resets?|available again)\s+in\s+(?:about\s+)?(\d+)\s*(second|sec|minute|min|hour|hr|day|h|m|d)s?", re.I)
UNTIL_AT = re.compile(r"(?:try again|retry|resets?|available again)\s+(?:at|after)\s+(\d{1,2}):(\d{2})\s*(am|pm)?", re.I)


def detect_limit(text):
    low = text.lower()
    if not any(re.search(p, low) for p in LIMIT_PATTERNS):
        return (False, None)
    m = UNTIL_IN.search(text)
    if m:
        n, u = int(m.group(1)), m.group(2).lower()
        secs = n * (60 if u.startswith("m") else 3600 if u.startswith("h") else 86400 if u.startswith("d") else 1)
        return (True, now() + dt.timedelta(seconds=secs))
    m = UNTIL_AT.search(text)
    if m:
        h, mi, ap = int(m.group(1)), int(m.group(2)), (m.group(3) or "").lower()
        if ap == "pm" and h < 12:
            h += 12
        if ap == "am" and h == 12:
            h = 0
        t = now().replace(hour=h, minute=mi, second=0, microsecond=0)
        if t <= now():
            t += dt.timedelta(days=1)
        return (True, t)
    return (True, None)


def find_adapter(provider):
    for base in (ORCH_HOME / "adapters", PLUGIN_ROOT / "adapters"):
        p = base / provider
        if p.exists():
            return p
    return None


def adapter_head(adapter, lines=40):
    try:
        with open(str(adapter), encoding="utf-8", errors="replace") as f:
            return "".join(f.readline() for _ in range(lines))
    except OSError:
        return ""


def adapter_directives(head):
    """'# orch-secrets: A B' / '# orch-limit-detect: exit-code' comments in an adapter's header."""
    return {m.group(1): m.group(2).strip() for m in re.finditer(r"^#\s*orch-([a-z-]+):\s*(.+)$", head, re.M)}


def adapter_command(adapter, head):
    """Python adapters → this interpreter; shell adapters → bash (Git Bash on Windows)."""
    if adapter.suffix == ".py" or (head.startswith("#!") and "python" in head.splitlines()[0]):
        return [sys.executable, str(adapter)]
    if not IS_WINDOWS and os.access(str(adapter), os.X_OK):
        return [str(adapter)]
    bash = find_bash()
    if not bash:
        raise SystemExit("orch: bash not found for adapter %s (Windows needs Git for Windows; the path can be set "
                         "in CLAUDE_CODE_GIT_BASH_PATH)" % adapter)
    return [bash, str(adapter)]


SECRETS_FILE = ORCH_HOME / "secrets.env"


def parse_env_text(text):
    """NAME=value lines of a secrets file: an `export ` prefix, a NAME matching [A-Za-z_][A-Za-z0-9_]*, matching
    quotes stripped, other lines ignored."""
    out = {}
    for line in text.splitlines():
        line = line.strip()
        if line.startswith("export "):
            line = line[7:].strip()
        k, sep, v = line.partition("=")
        k, v = k.strip(), v.strip()
        if not sep or not re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]*", k):
            continue
        if len(v) >= 2 and v[0] == v[-1] and v[0] in "'\"":
            v = v[1:-1]
        out[k] = v
    return out


def _env_file_values(path):
    try:
        return parse_env_text(Path(path).read_text(encoding="utf-8-sig"))
    except (OSError, UnicodeDecodeError):
        return {}


def project_keys_file(where=None):
    """<project>/.lanewise/secrets.env — keys for this project only, or None where that is the global file itself
    (orch run from the home folder, whose .lanewise is ORCH_HOME). Never creates the folder."""
    root = project_root(Path(where) if where else project_dir())
    path = root / state_dir_name(root) / "secrets.env"
    same = os.path.normcase(str(path.resolve())) == os.path.normcase(str(SECRETS_FILE.resolve()))
    return None if same else path


def load_secrets(where=None):
    """The global ~/.lanewise/secrets.env, with the project's own secrets.env on top (its value wins for the same
    name). API keys for adapters; never stored in a repository. A missing or unreadable file is ignored."""
    out = _env_file_values(SECRETS_FILE)
    own = project_keys_file(where)
    if own:
        out.update(_env_file_values(own))
    return out


def key_files_text(where=None):
    """'<project file> or <global file>' for messages that say where a key was not found."""
    own = project_keys_file(where)
    return "%s or %s" % (own, SECRETS_FILE) if own else str(SECRETS_FILE)


def key_line_hint(var, where=None):
    """Where to put a key: the global file (all projects) or the project's own (this project only)."""
    own = project_keys_file(where)
    if not own:
        return "add a line %s=… to %s" % (var, SECRETS_FILE)
    return "add a line %s=… to %s (all projects) or to %s (this project only)" % (var, SECRETS_FILE, own)


# Variables of the orchestrating Claude Code session (messaging socket and token, session id, effort, …) must not
# reach a worker: a nested `claude` would attach to our session, and for any other CLI they are just leaked secrets.
KEEP_CLAUDE_VARS = ("CLAUDE_CODE_GIT_BASH_PATH", "CLAUDE_CONFIG_DIR")
# The operator's own API credentials must not leak into a worker either: a login-profile worker would silently
# switch to API billing on the operator's key. A profile's own key re-enters via `extra` (its declared secret name).
WORKER_LEAK_VARS = ("ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "CODEX_API_KEY", "OPENAI_API_KEY")


def anthropic_key_var(name):
    """An operator Anthropic credential beyond the four in WORKER_LEAK_VARS (a gateway/foundry key, a token)."""
    return name.startswith("ANTHROPIC_") and (name.endswith("_API_KEY") or name.endswith("_AUTH_TOKEN"))


def lead_vars():
    """Variables a non-Claude lead (orch launch) set for its own session: endpoint, token, models."""
    return {v for v in os.environ.get("ORCH_LEAD_ENV", "").split(",") if v}


def worker_env(extra, secrets=(), where=None):
    lead = lead_vars()          # a DeepSeek lead's endpoint and token are not the worker's business
    keep = set(secrets)         # names the adapter declares (# orch-secrets, not explicit): the real env wins
    drop = set(WORKER_LEAK_VARS) | profile_key_vars()
    env = {}
    for k, v in os.environ.items():
        if k in lead:
            continue
        if k in KEEP_CLAUDE_VARS:
            env[k] = v
            continue
        if k == "CLAUDECODE" or k.startswith("CLAUDE_"):
            continue
        if k in keep or not (k in drop or anthropic_key_var(k)):
            env[k] = v
    stored = load_secrets(where) if secrets else {}
    for name in secrets:          # only the keys the adapter declares (# orch-secrets: …), real environment wins
        if name in stored and not env.get(name):
            env[name] = stored[name]
    env.update(extra)
    return env


WORKER_BRIEF = """# Role: Lanewise executor ({provider} · {model} · effort {effort} · mode {mode})

You are an executor in the Lanewise system. Tasks are assigned by the orchestrator — another Claude Code
instance that talks to the operator. It gives you exactly one subtask. You do not see its conversation,
and the operator does not talk to you directly: your only reader is the orchestrator, and it checks the
result itself (diff, tests) before accepting it.

Rules:
- Do exactly what the task says: do not widen the scope, do not touch files beyond the ones named.
- Work only in the working directory: {cwd}
- {mode_rule}
- Do not commit, push or switch branches unless the task explicitly requires it.
- Do not delegate or start other executors (`orch run`, `orch handoff`, other CLI agents): the orchestrator decides.
- If the task is unclear or contradicts the code, do not guess: STATUS: BLOCKED with questions under "Blockers".
- If permissions deny an action, you may do the same thing by allowed means (e.g. search with a tool
  instead of a command), but do not work around the restriction itself. If you need a command (tests, build),
  name it under "Blockers" and the orchestrator will grant it.
- You already run in the working directory. Run an allowed command on its own, without `cd`, `git -C`, `&&`, `;` or
  pipes around it: a permission rule matches the command as written, and a wrapped command is denied.
- Verify the result yourself (build, tests) if the task and your permissions allow it.

Reply to the orchestrator (your last message) — brief, strictly in this form:
STATUS: DONE | PARTIAL | BLOCKED
## Done
## Changed files
## Verification  (commands and outcome)
## Blockers / questions
"""
MODE_RULES = {
    "analysis": "analysis mode: read and analyse only — do not change files.",
    "write": "write mode: you may change files inside the working directory.",
}


def win_job(proc):
    """Windows: put the (suspended) adapter into a kill-on-close job object, then resume it.
    Git Bash/MSYS children lose their parent-PID chain, so taskkill /T misses them; a job holds every
    descendant, and because it is closed when orch exits, workers die with orch even if orch is killed."""
    import ctypes
    from ctypes import wintypes

    class Basic(ctypes.Structure):
        _fields_ = [("PerProcessUserTimeLimit", ctypes.c_int64), ("PerJobUserTimeLimit", ctypes.c_int64),
                    ("LimitFlags", wintypes.DWORD), ("MinimumWorkingSetSize", ctypes.c_size_t),
                    ("MaximumWorkingSetSize", ctypes.c_size_t), ("ActiveProcessLimit", wintypes.DWORD),
                    ("Affinity", ctypes.c_size_t), ("PriorityClass", wintypes.DWORD), ("SchedulingClass", wintypes.DWORD)]

    class Extended(ctypes.Structure):
        _fields_ = [("Basic", Basic), ("Io", ctypes.c_ulonglong * 6), ("ProcessMemoryLimit", ctypes.c_size_t),
                    ("JobMemoryLimit", ctypes.c_size_t), ("PeakProcessMemoryUsed", ctypes.c_size_t),
                    ("PeakJobMemoryUsed", ctypes.c_size_t)]

    k32 = ctypes.WinDLL("kernel32", use_last_error=True)
    k32.CreateJobObjectW.restype = wintypes.HANDLE
    handle = int(proc._handle)          # full-access handle owned by Popen
    job = None
    try:
        job = k32.CreateJobObjectW(None, None)
        info = Extended()
        info.Basic.LimitFlags = 0x2000                       # JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE
        if not (job and k32.SetInformationJobObject(wintypes.HANDLE(job), 9, ctypes.byref(info), ctypes.sizeof(info))
                and k32.AssignProcessToJobObject(wintypes.HANDLE(job), wintypes.HANDLE(handle))):
            job = None
    except Exception:
        job = None
    finally:
        ctypes.WinDLL("ntdll").NtResumeProcess(wintypes.HANDLE(handle))   # never leave the adapter suspended
    return job


STOP_GRACE = 5                         # seconds an adapter gets between the stop signal and the kill of its tree
STOP_GRACE_MAX = 120


def stop_grace(directives):
    """STOP_GRACE, or the longer time an adapter asks for with `# orch-stop-grace: SECONDS` (it has more to clean up)."""
    try:
        return max(STOP_GRACE, min(STOP_GRACE_MAX, int(directives.get("stop-grace", "").split()[0])))
    except (ValueError, IndexError):
        return STOP_GRACE


def win_break(proc):
    """Windows: send CTRL_BREAK to the process group `proc` leads (CREATE_NEW_PROCESS_GROUP). → whether it was sent.
    Only while `proc` runs and is on this process's console: a break for a process that is not on it goes to everything
    that is, orch and the shell that called it included. The Popen handle keeps the id from being reused meanwhile."""
    import ctypes
    from ctypes import wintypes
    k32 = ctypes.WinDLL("kernel32")
    k32.GetConsoleProcessList.argtypes = [ctypes.POINTER(wintypes.DWORD), wintypes.DWORD]
    k32.GetConsoleProcessList.restype = wintypes.DWORD
    k32.GenerateConsoleCtrlEvent.argtypes = [wintypes.DWORD, wintypes.DWORD]
    k32.GenerateConsoleCtrlEvent.restype = wintypes.BOOL
    size, count = 0, 64
    while count > size:                         # a buffer too small gets the number needed, and no ids
        size = count + 16
        pids = (wintypes.DWORD * size)()
        count = k32.GetConsoleProcessList(pids, size)           # 0: this process has no console
    if proc.poll() is not None or proc.pid not in pids[:count]:
        return False
    return bool(k32.GenerateConsoleCtrlEvent(1, proc.pid))      # 1 = CTRL_BREAK_EVENT


def win_end_job(job):
    """Windows: end every process in the job. → whether that was done."""
    import ctypes
    from ctypes import wintypes
    k32 = ctypes.WinDLL("kernel32")
    k32.TerminateJobObject.argtypes = [wintypes.HANDLE, wintypes.UINT]
    k32.TerminateJobObject.restype = wintypes.BOOL
    return bool(job and k32.TerminateJobObject(job, 1))


def wait_exit(proc, seconds):
    """proc.wait(timeout=seconds). On Windows in short sleeps: there a Ctrl+C does not end a wait for a process, only a
    sleep, and two of them during one wait would count as one."""
    if not IS_WINDOWS:
        return proc.wait(timeout=seconds)
    import subprocess
    end = time.monotonic() + seconds
    while True:
        rc = proc.poll()
        if rc is not None:
            return rc
        left = end - time.monotonic()
        if left <= 0:
            raise subprocess.TimeoutExpired(proc.args, seconds)
        time.sleep(min(0.1, left))


class HeldCtrlC(object):
    """A block that a Ctrl+C does not cut short: `pressed` says that one came, and it is passed on after the block (by
    default: KeyboardInterrupt). Outside the main thread nothing is held: no Ctrl+C arrives there."""

    def __enter__(self):
        import signal
        import threading
        self.pressed = False
        self.before = signal.getsignal(signal.SIGINT)
        self.held = callable(self.before) and threading.current_thread() is threading.main_thread()
        if self.held:
            signal.signal(signal.SIGINT, self.note)
        return self

    def note(self, signum, frame):
        self.pressed = True

    def __exit__(self, *exc):
        import signal
        if self.held:
            signal.signal(signal.SIGINT, self.before)
            if self.pressed:
                self.before(signal.SIGINT, None)
        return False


def kill_tree(proc, job=None, grace=STOP_GRACE):
    """Stop the adapter and everything it started (codex, claude, test runs): an orphaned agent keeps spending. First
    the stop signal to its group and up to `grace` seconds for the adapter to clean up: SIGTERM on POSIX, CTRL_BREAK on
    Windows (grace 0: neither). Then the group is killed (POSIX: SIGKILL; Windows: the job), whatever the adapter did.
    Windows sends no break, and does not wait, when the adapter has ended, when it shares no console with orch, or when
    there is no job: without one only taskkill is left, which finds the adapter's children through the adapter, so it
    must still run. A Ctrl+C meanwhile ends the grace, never the stop: it is raised once the tree is gone."""
    import signal
    import subprocess
    with HeldCtrlC() as ctrl_c:
        try:
            if IS_WINDOWS:
                wait = grace and job and win_break(proc)
            elif grace:
                os.killpg(proc.pid, signal.SIGTERM)
                wait = True
            else:
                wait = False
            end = time.monotonic() + grace
            while wait and proc.poll() is None and time.monotonic() < end and not ctrl_c.pressed:
                time.sleep(0.05)
        except Exception:
            pass
        try:
            if not IS_WINDOWS:
                os.killpg(proc.pid, signal.SIGKILL)
            elif not win_end_job(job):              # in a group of its own, taskkill does not get a Ctrl+C
                subprocess.run(["taskkill", "/PID", str(proc.pid), "/T", "/F"], stdout=subprocess.DEVNULL,
                               stderr=subprocess.DEVNULL, timeout=30,
                               creationflags=subprocess.CREATE_NEW_PROCESS_GROUP)
        except Exception:
            pass
        try:
            proc.kill()
            proc.wait(timeout=10)
        except Exception:
            pass


# A run whose `orch run` was killed (Claude Code stops background shells when memory runs low) never writes its end:
# meta.json keeps no status and the ledger never hears of what the executor spent. The sweep below finds such runs
# and logs them once, as KILLED, with the usage the adapter had written to usage_live.json.
ORPHAN_QUIET_SECONDS = 300             # a run whose files have not changed this long, and whose process is gone
ORPHAN_NO_PID_SECONDS = 6 * 3600       # a run of an older orch (no pid in its meta): dead after this much quiet
ORPHAN_PROJECT_DAYS = 14               # other projects are swept when the ledger has a run of theirs this recent
ORPHAN_LEDGER_MAX_BYTES = 256 << 20


def run_host():
    """This machine's name, as meta.json records it beside the pid (platform.node(): no socket, no request)."""
    import platform
    try:
        return platform.node()
    except Exception:
        return ""


def run_where():
    """Where this orch's pids live, for meta.json beside `host`: the pid namespace (a WSL distro has its own, on the
    same host name) and the WSL distro's name, each only where it is known."""
    out = {"pid_ns": proc_pid_ns(), "distro": os.environ.get("WSL_DISTRO_NAME") or None}
    return {k: v for k, v in out.items() if v}


def run_identity(pid):
    """What tells the process `pid` from any other that later gets its id, for meta.json: this boot's id and the
    process's start in clock ticks (proc_start_ticks). Empty without /proc (macOS, Windows): such a process is never
    recognised, so never stopped by a sweep."""
    boot, ticks = proc_boot_id(), proc_start_ticks(pid)
    return {"boot_id": boot, "ticks": ticks} if boot and ticks is not None else {}


def orphan_pid_here(meta):
    """False for a run started on another machine or platform (a project folder shared by WSL and Windows), or in
    another pid namespace or WSL distro of this one: its pid means nothing here, so it is neither judged nor stopped
    here, but where it was started. The distro counts only where both sides know it. A run without these fields (an
    older orch) is judged here."""
    host, platform = meta.get("host"), meta.get("platform")
    if (host and host != run_host()) or (platform and platform != sys.platform):
        return False
    here = run_where()
    if meta.get("pid_ns") and meta["pid_ns"] != here.get("pid_ns"):
        return False
    return not (meta.get("distro") and here.get("distro") and meta["distro"] != here["distro"])


def proc_matches(pid, ticks, boot):
    """True/False when the process `pid` is (or is not) the one recorded by run_identity: the same boot and the same
    start in clock ticks, exactly; None when that cannot be told here (nothing recorded, no /proc)."""
    if isinstance(pid, bool) or not isinstance(pid, int) or pid <= 0:
        return False
    if isinstance(ticks, bool) or not isinstance(ticks, int) or not boot:
        return None
    here = proc_boot_id()
    if here is None:
        return None
    return here == boot and proc_start_ticks(pid) == ticks


def orphan_ledger_projects(days=ORPHAN_PROJECT_DAYS):
    """Project paths of the ledger's runs of the last `days` days: reads the end of the ledger only."""
    cutoff = now() - dt.timedelta(days=days)
    try:
        total = USAGE_FILE.stat().st_size
    except OSError:
        return []
    size = 1 << 20
    while True:
        found, oldest = [], None
        for line in tail_lines(USAGE_FILE, size):
            try:
                rec = json.loads(line)
            except ValueError:
                continue
            ts = parse_iso(str(rec.get("ts") or "")) if isinstance(rec, dict) else None
            if ts is None:
                continue
            oldest = ts if oldest is None or ts < oldest else oldest
            if rec.get("kind") == "run" and ts >= cutoff and rec.get("project_path"):
                found.append(str(rec["project_path"]))
        if size >= total or size >= ORPHAN_LEDGER_MAX_BYTES or (oldest is not None and oldest < cutoff):
            return list(dict.fromkeys(found))
        size *= 4


def orphan_candidates(runs_dir, t_now, stop=None):
    """[(run dir, meta, time of the last change)] of the runs under `runs_dir` that look killed with their `orch run`:
    no status, the process gone, and nothing written for a while. Reads no file of a run older than the horizon. A run
    started on another machine, platform or pid namespace is not judged here (its pid is not ours to look up). The
    meta of a run whose adapter runs on, recognised, after its `orch` was killed goes to `stop` (a list) instead, for
    stop_orphan_groups; its run is logged once quiet, at a later sweep."""
    out = []
    stop = [] if stop is None else stop
    try:
        entries = list(os.scandir(str(runs_dir)))
    except OSError:
        return out
    for e in entries:
        try:
            run_dir = Path(e.path)
            if not e.is_dir() or (run_dir / "meta.json").stat().st_mtime < t_now - ORPHAN_PROJECT_DAYS * 86400:
                continue
            meta = read_json(run_dir / "meta.json", None)
            if not isinstance(meta, dict) or meta.get("status") or not orphan_pid_here(meta):
                continue
            times = []
            for name in ("usage_live.json", "log.txt"):
                try:
                    times.append((run_dir / name).stat().st_mtime)
                except OSError:
                    pass
            last = max(times) if times else (run_dir / "meta.json").stat().st_mtime
            if adapter_alive(meta):
                # its orch was killed (SIGKILL) while the adapter, in a group of its own, runs on and spends: stop it;
                # it is logged once quiet, at a later sweep. An adapter that cannot be recognised (no identity
                # recorded: macOS, an older orch) is left running, and its run is judged below like any other: logged
                # once quiet
                if IS_WINDOWS or orch_alive(meta):
                    continue
                if orphan_stoppable(meta) is not None:
                    stop.append(meta)
                    continue
            if meta.get("pid") is not None:
                if t_now - last < ORPHAN_QUIET_SECONDS or activity_pid_alive(meta["pid"], parse_iso(meta.get("started"))):
                    continue
            elif t_now - last < ORPHAN_NO_PID_SECONDS:
                continue
            out.append((run_dir, meta, last))
        except Exception:
            continue
    return out


def orphan_entry(run_dir, meta, last):
    """(meta fields to add, ledger record, cost) of a killed run, priced as a finished run is. Takes no lock."""
    provider = str(meta.get("provider") or "")
    cwd = Path(meta["cwd"]) if meta.get("cwd") else run_dir
    usage = None
    try:
        usage = read_json(run_dir / "usage_live.json", None)
        if provider == "codex" and not usage:
            usage = live_usage(run_dir, provider, cwd)
    except Exception:
        usage = None
    usage = usage if isinstance(usage, dict) and usage else None
    label, billing = meta.get("label"), meta.get("billing")
    if not label or billing not in ("api", "subscription", "local"):   # a run of an orch that did not record them
        try:
            prof = resolve_profile(provider, cwd, meta.get("profile") or None)
            label = label or prof.label
            if billing not in ("api", "subscription", "local"):
                billing = "api" if profile_api_scope(prof, provider, cwd) else "subscription"
        except Exception:
            label = label or provider
    cost = 0.0
    if usage:
        try:
            cost = usage_cost(usage, provider, usage.get("model") or meta.get("model"))
        except Exception:
            cost = 0.0                   # bad price data must not lose the tokens
    finished = dt.datetime.fromtimestamp(last).astimezone()
    started = parse_iso(str(meta.get("started") or ""))
    elapsed = max(0, int((finished - started).total_seconds())) if started else 0
    proj = project_root(cwd)
    model = (usage or {}).get("model") or meta.get("model")
    fields = {"finished": iso(finished), "elapsed_s": elapsed, "status": "KILLED", "usage": usage}
    record = {"kind": "run", "session": meta.get("session"), "project": canon_path(proj), "project_path": str(proj),
              "id": meta.get("id") or run_dir.name, "provider": provider, "label": label, "model": model,
              "effort": meta.get("effort"), "mode": meta.get("mode"), "task": meta.get("task"), "status": "KILLED",
              "elapsed_s": elapsed, "usage": usage, "handoff": meta.get("handoff"), "billing": billing,
              "cost_usd": cost, "cost_as_of": price_as_of(provider)}
    return fields, record, finished, cost


def ledger_has_run(run_id):
    """True when the usage ledger (its last 2 MB) has the record of this run."""
    for line in reversed(tail_lines(USAGE_FILE, 2 << 20)):
        if str(run_id) in line:
            try:
                rec = json.loads(line)
            except ValueError:
                continue
            if isinstance(rec, dict) and rec.get("kind") == "run" and rec.get("id") == run_id:
                return True
    return False


def orphan_mark(run_dir, fields, record, finished):
    """Log the run and mark it over, once, the ledger line first (scope_runs: a run is in the list, in the ledger or in
    both, never in neither): decided under the home lock, with meta.json read again inside it, so two sweeps at the
    same time log a run one time. A ledger line that cannot be written leaves the run as it is, for the next sweep. A
    run the ledger already has (its `orch` logged it at its end and was gone before it marked it: cmd_run) is only
    marked. → True when it logged the run."""
    with state_lock(ORCH_HOME / ".state.lock"):
        meta = read_json(run_dir / "meta.json", None)
        if not isinstance(meta, dict) or meta.get("status"):
            return False
        had = ledger_has_run(record["id"])
        if not had and not ledger_append(record, finished):
            return False
        write_json(run_dir / "meta.json", dict(meta, **fields))
    return not had


# Runs in progress, from every session and project: ~/.lanewise/runs_live.json lists each `orch run` from its start to
# its end ({run id: {dir, label, provider, model, project, session, started}}), so the spend lines, the plan credits and
# their forecast can count what a run has spent so far (its usage_live.json) before the ledger hears of it. A run's
# dollars are counted once: by the ledger once its line is there, by this list before (scope_runs). So a run that ends
# writes its ledger line first, then leaves the list, then gets its status in meta.json; a reader that finds it in both
# takes the ledger's. A run whose meta.json has a status is over (finished, or killed and logged by the sweep): its
# entry is dropped at the next write and ignored by every reader before that. A run whose process is gone but which is
# not logged yet has still spent what its usage_live.json says, so that counts until the sweep logs it; it no longer
# counts as running.
LIVE_RUNS_FILE = ORCH_HOME / "runs_live.json"
LIVE_RUN_MAX_DAYS = ORPHAN_PROJECT_DAYS     # an entry older than this is dropped, whatever its run says
_live_runs_memo = {"at": None, "runs": None}


def adapter_alive(meta):
    """True/False when the run's meta.json records its adapter process (adapter_pid, adapter_started) and it can be
    judged here; None when it does not or cannot (another machine or pid namespace, an older orch). With its start in
    clock ticks recorded (run_identity) the process must match it exactly; else one created more than a minute after
    the adapter started is another one that got the id (activity_pid_alive)."""
    pid = meta.get("adapter_pid")
    if isinstance(pid, bool) or not isinstance(pid, int) or pid <= 0 or not orphan_pid_here(meta):
        return None
    same = proc_matches(pid, meta.get("adapter_ticks"), meta.get("boot_id"))
    if same is not None:
        return same
    return activity_pid_alive(pid, parse_iso(str(meta.get("adapter_started") or "")))


def orch_alive(meta):
    """True while the `orch run` that started the run (meta pid) runs, judged here: by its start in clock ticks when
    recorded (a clock that stepped does not make it look gone), else by its creation time."""
    if meta.get("pid") is None or not orphan_pid_here(meta):
        return False
    same = proc_matches(meta["pid"], meta.get("pid_ticks"), meta.get("boot_id"))
    if same is not None:
        return same
    return activity_pid_alive(meta["pid"], parse_iso(str(meta.get("started") or "")))


def adapter_recognised(meta):
    """True when the run's recorded adapter process is the one running under its id: the same boot (boot_id) and the
    same start in clock ticks (adapter_ticks), exactly, in this pid namespace (orphan_pid_here). A run that recorded no
    such identity (an older orch; macOS has no /proc) is never recognised, so never stopped."""
    if not orphan_pid_here(meta):
        return False
    return bool(proc_matches(meta.get("adapter_pid"), meta.get("adapter_ticks"), meta.get("boot_id")))


ORPHAN_STOP_WAIT = 3       # seconds a sweep waits, in all, between SIGTERM to the orphaned groups and their SIGKILL


def orphan_stoppable(meta):
    """The process group to stop for a run whose `orch run` is gone while its adapter runs on (POSIX: orch SIGKILLed
    with nothing to stop the group, which the adapter led from its start: start_new_session), or None: only that
    recorded tree, recognised exactly (adapter_recognised) and still the leader of its own group, never by name. On
    Windows the job object closes with orch and takes the tree with it."""
    if IS_WINDOWS or orch_alive(meta) or not adapter_recognised(meta):
        return None
    pid = meta["adapter_pid"]
    try:
        return pid if os.getpgid(pid) == pid else None     # else not the group the adapter led: another has the id
    except OSError:
        return None


def stop_orphan_groups(metas):
    """Stop the orphaned adapters of these runs (orphan_stoppable) together: SIGTERM to every group first, one wait of
    at most ORPHAN_STOP_WAIT seconds in all for their leaders to end, then SIGKILL to every one of those groups whatever
    their leaders did, as kill_tree does: a member that ignores SIGTERM would spend on. Not the adapter's own stop grace:
    a hook that sweeps must not wait for it, nor add one per orphan. A process that cannot be recognised is left alone,
    and the sweep logs its run once quiet. → the groups signalled."""
    import signal
    groups = []
    for meta in metas:
        pid = orphan_stoppable(meta)
        if pid is None or pid in groups:
            continue
        try:
            os.killpg(pid, signal.SIGTERM)
            groups.append(pid)
        except OSError:
            pass
    deadline = time.monotonic() + ORPHAN_STOP_WAIT
    while groups and time.monotonic() < deadline and any(activity_pid_alive(pid) for pid in groups):
        time.sleep(0.1)
    for pid in groups:
        try:
            os.killpg(pid, signal.SIGKILL)  # the group outlives its leader while a member does
        except OSError:                     # ProcessLookupError: the whole group is gone already
            pass
    return groups


def stop_orphan_adapter(meta):
    """stop_orphan_groups for one run. True when it sent the signals."""
    return bool(stop_orphan_groups([meta]))


def stop_orphan_adapters(scope, where):
    """stop_orphan_groups for the runs in progress on `scope` (runs_live.json): the plan credits are at their reserve."""
    metas = []
    for _, entry, _, _, _ in scope_runs(scope, where)[1]:
        try:
            meta = read_json(Path(str(entry["dir"])) / "meta.json", None)
        except Exception:
            continue
        if isinstance(meta, dict) and not meta.get("status"):
            metas.append(meta)
    return stop_orphan_groups(metas)


@locked("home")
def credits_claim(run_id, entry, scope, where, likely):
    """A run on plan credits checks the reserve (credits_start, the runs in progress of every session counted with
    what they likely still spend) and lists itself in runs_live.json in one step under the home lock: of runs started
    together, each sees those before it. → the refusal, or None once listed."""
    refusal = credits_start(scope, where, likely)
    if refusal:
        return refusal
    live_runs_note(run_id, entry)
    return None


def live_run_state(entry, t_now=None):
    """'running', 'dead' (its process is gone, the run not logged yet), 'unknown' (its meta.json cannot be read: its
    folder is there, or the entry has a label and names none; the money checks count it at its likely cost, everything
    else leaves it out) or None (over, gone, or not a run entry). A run whose adapter process is recorded is running
    while that process is (its `orch` may be gone)."""
    if not isinstance(entry, dict) or not (entry.get("dir") or entry.get("label")):
        return None
    t_now = time.time() if t_now is None else t_now
    run_dir = Path(str(entry["dir"])) if entry.get("dir") else None
    try:
        meta = read_json(run_dir / "meta.json", None) if run_dir else False
    except StateError:
        meta = False
    if not isinstance(meta, dict) and (meta is False or run_dir.is_dir()):
        started = parse_iso(str(entry.get("started") or ""))
        recent = started is not None and t_now - started.timestamp() <= LIVE_RUN_MAX_DAYS * 86400
        return "unknown" if recent else None
    if not isinstance(meta, dict) or meta.get("status"):
        return None
    started = parse_iso(str(meta.get("started") or entry.get("started") or ""))
    if started is None or t_now - started.timestamp() > LIVE_RUN_MAX_DAYS * 86400:
        return None
    alive = adapter_alive(meta)
    if alive is not None:
        return "running" if alive else "dead"
    if meta.get("pid") is not None and orphan_pid_here(meta):
        return "running" if activity_pid_alive(meta["pid"], started) else "dead"
    times = []
    for name in ("usage_live.json", "log.txt", "meta.json"):
        try:
            times.append((run_dir / name).stat().st_mtime)
        except OSError:
            pass
    return "running" if times and t_now - max(times) < ORPHAN_NO_PID_SECONDS else "dead"


class LiveRunsError(Exception):
    """runs_live.json cannot be read, or was corrupt (then moved aside): a money check cannot count the runs in
    progress, so it refuses the start."""


def live_runs_strict_file():
    """The runs of runs_live.json for a money check, failing closed: {} when there is no file; LiveRunsError when it
    cannot be read, or when it is corrupt — moved aside first (preserve_corrupt, under the home lock), so the next start
    finds it gone."""
    # read as latin-1, one character a byte: a file that is not UTF-8 reads too, and is judged corrupt below
    try:
        text = _read_text_retry(LIVE_RUNS_FILE, "latin-1")
    except FileNotFoundError:
        return {}
    except OSError:
        try:                    # every writer holds the home lock: read once more under it, so a replace racing a
            with state_lock(ORCH_HOME / ".state.lock"):     # read on Windows is not taken for an unreadable file
                text = _read_text_retry(LIVE_RUNS_FILE, "latin-1")
        except FileNotFoundError:
            return {}
        except (OSError, StateError) as ex:
            raise LiveRunsError("cannot read %s (%s)" % (LIVE_RUNS_FILE, ex))
    try:
        data = json.loads(text.encode("latin-1").decode("utf-8"))
        runs = data.get("runs", {}) if isinstance(data, dict) else None
        if not isinstance(runs, dict):
            raise ValueError("no object of runs in it")
        return runs
    except (ValueError, RecursionError) as ex:
        problem = str(ex) or type(ex).__name__
    try:
        with state_lock(ORCH_HOME / ".state.lock"):
            if _read_text_retry(LIVE_RUNS_FILE, "latin-1") != text:    # replaced meanwhile: this start reads it again
                raise LiveRunsError("%s changed while it was read" % LIVE_RUNS_FILE)
            backup = preserve_corrupt(LIVE_RUNS_FILE)
    except (StateError, OSError) as ex:
        raise LiveRunsError("%s is corrupt (%s) and could not be moved aside (%s)" % (LIVE_RUNS_FILE, problem, ex))
    raise LiveRunsError("%s was corrupt (%s): moved aside to %s" % (LIVE_RUNS_FILE, problem, backup))


def live_runs(strict=False):
    """[(run id, entry, state, usage or None, cost USD)] of the runs in progress on this machine, from every session
    (runs_live.json), each priced from its usage_live.json as a finished run is. Read once per process and second:
    the status line asks for every scope. Never fails: no file or an odd one is no run, an entry that cannot be read is
    left out. `strict`, for a money check that decides a start, fails closed instead: an unreadable or corrupt file
    raises LiveRunsError (live_runs_strict_file), and an entry whose meta.json cannot be read is listed as 'unknown'
    with no cost known (its likely cost is counted: live_pending)."""
    t_now = time.time()
    if not strict and _live_runs_memo["at"] is not None and 0 <= t_now - _live_runs_memo["at"] < 1.0:
        return _live_runs_memo["runs"]
    out = []
    try:
        if strict:
            runs = live_runs_strict_file()
        else:
            data = read_json(LIVE_RUNS_FILE, {})
            runs = data.get("runs") if isinstance(data, dict) and isinstance(data.get("runs"), dict) else {}
        for rid, entry in runs.items():
            try:
                state = live_run_state(entry, t_now)
            except Exception:
                state = "unknown" if isinstance(entry, dict) else None
            if state is None or (state == "unknown" and not strict):
                continue
            usage, cost = None, 0.0
            if state != "unknown":
                try:
                    usage = read_json(Path(str(entry["dir"])) / "usage_live.json", None)
                    usage = usage if isinstance(usage, dict) and usage else None
                except Exception:
                    if not strict:
                        continue             # an entry that cannot be read is no run here, as before
                    state = "unknown"        # its spend so far unknown: counted at its likely cost
            if usage:
                try:
                    cost = usage_cost(usage, str(entry.get("provider") or ""), usage.get("model") or entry.get("model"))
                except Exception:
                    cost = 0.0
            out.append((rid, entry, state, usage, cost))
    except LiveRunsError:
        raise
    except Exception:
        if strict:
            raise
        out = []
    if not strict:
        _live_runs_memo.update(at=t_now, runs=out)
    return out


def live_run_running(run_id):
    """True while the run `run_id` is in progress and its process alive (runs_live.json)."""
    return any(rid == run_id and state == "running" for rid, _, state, _, _ in live_runs())


@locked("home")
def live_runs_note(run_id, entry=None):
    """Add a run that starts (`entry`) or drop one that ended (None); entries of runs that are over go too."""
    data = read_json(LIVE_RUNS_FILE, {}, recover_corrupt=True)
    runs = data.get("runs") if isinstance(data, dict) and isinstance(data.get("runs"), dict) else {}
    runs.pop(run_id, None)
    t_now = time.time()
    runs = {k: v for k, v in runs.items() if live_run_state(v, t_now) is not None}
    if entry is not None:
        runs[run_id] = entry
    write_json(LIVE_RUNS_FILE, {"version": 1, "runs": runs})
    _live_runs_memo.update(at=None, runs=None)


def live_run_dirs():
    """The state folders (…/.lanewise) of the runs runs_live.json lists: the sweep looks there too, so a run that died
    in a project with no run in the ledger yet is logged as well."""
    out = []
    try:
        data = read_json(LIVE_RUNS_FILE, {})
        for entry in ((data.get("runs") or {}).values() if isinstance(data, dict) else []):
            if isinstance(entry, dict) and entry.get("dir"):
                out.append(Path(str(entry["dir"])).parent.parent)
    except Exception:
        pass
    return out


def sweep_orphan_runs():
    """Log the runs killed together with their `orch run` (see above): the current project's, those of every project
    with a run in the ledger in the last 14 days, those runs_live.json lists, and the private runs and private
    sessions' runs in ~/.lanewise/lead/runs. → [(run id, cost USD)] of the runs
    logged now. Never raises (a hook must not crash), takes the lock only for a run it is about to log, and is not
    called from the status line."""
    logged = []
    try:
        if os.environ.get("ORCH_WORKER") or os.environ.get("ORCH_USAGE_LOG", "1") == "0":
            return logged
        t_now = time.time()
        here = project_dir()
        dirs = [here / state_dir_name(here), project_root(here) / state_dir_name(project_root(here))]
        dirs.append(lead_home())                # private runs, and those of private sessions: lead/runs/<id>
        dirs += live_run_dirs()
        for p in orphan_ledger_projects():
            try:
                base = Path(local_path(p))
                dirs.append(base / state_dir_name(base))
            except Exception:
                continue
        seen, stop = set(), []
        found = []
        for d in dirs:
            try:
                key = os.path.normcase(str(Path(d).resolve()))
                if key in seen or not (Path(d) / "runs").is_dir():
                    continue
                seen.add(key)
                found.append(orphan_candidates(Path(d) / "runs", t_now, stop))
            except Exception:
                continue
        try:
            stop_orphan_groups(stop)    # every orphaned adapter at once: one short wait in all, whatever their grace
        except Exception:
            pass
        for candidates in found:
            for run_dir, meta, last in candidates:
                try:
                    fields, record, finished, cost = orphan_entry(run_dir, meta, last)
                    if orphan_mark(run_dir, fields, record, finished):
                        logged.append((record["id"], cost))
                except Exception:
                    continue
    except Exception:
        pass
    return logged


def cmd_run(a):
    import shutil
    import signal
    import subprocess
    if os.environ.get("ORCH_WORKER"):
        raise SystemExit("orch: you are an executor (ORCH_WORKER=%s) — nested delegation is not allowed, "
                         "return your result to the orchestrator" % os.environ["ORCH_WORKER"])
    provider = a.provider.lower()
    refusal = private_lead_refusal("orch run %s" % provider) if provider != "local" else None
    if refusal:                                 # a private session: every other lane is a cloud model
        print(refusal)
        return EXIT_QUOTA
    sweep_orphan_runs()
    adapter = find_adapter(provider)
    if adapter is None:
        raise SystemExit("orch: no adapter for %r (looked in %s/adapters and %s/adapters)" % (provider, ORCH_HOME, PLUGIN_ROOT))
    head = adapter_head(adapter)
    directives = adapter_directives(head)
    command = adapter_command(adapter, head)
    grace = stop_grace(directives)
    cwd = Path(a.cd).resolve() if a.cd else project_dir()
    takes_inputs = directives.get("inputs") == "yes"
    if a.private and provider != "local":
        print("orch: --private is for `orch run local` only: every other executor sends what it reads to its provider",
              file=sys.stderr)
        return 2
    if a.input and not takes_inputs:
        print("orch: --input is for `orch run local`; %s reads files itself: name them in the prompt" % provider,
              file=sys.stderr)
        return 2
    try:
        inputs = expand_inputs(a.input or [], cwd)
    except ValueError as ex:
        print("orch: %s" % ex, file=sys.stderr)
        return 2
    # a local run is one request with the --input files, or else an agent run that reads for itself
    agent = provider == "local" and (a.mode == "write" or not inputs)
    if provider == "local" and a.mode == "write":
        if not a.cd:
            problem = "orch run local --mode write needs --cd <folder>, the one it may change (a worktree is best: " \
                      "orch worktree add <name>)"
        elif inputs:
            problem = "--input goes with a single request (--mode analysis); an agent run reads files itself: name " \
                      "them in the prompt"
        else:
            problem = None
        if problem:
            print("orch: %s" % problem, file=sys.stderr)
            return 2
    # private paths: only the local lane may read them, and only on request (--private); any other executor reads its
    # working directory itself, so it does not start where one is
    if provider == "local":             # also with nothing to check: a list that cannot be read starts no executor
        problem = private_input_refusal([] if a.private else inputs, cwd)
    else:
        problem = private_run_refusal(cwd)
    if not problem and a.prompt_file:       # read below: a private prompt file is an input like --input
        problem = private_prompt_refusal(a.prompt_file, provider, a.private)
    if problem:
        print("orch: %s" % problem, file=sys.stderr)
        return 2
    # a local agent started where private paths are can read them: its answer must not reach this session
    if agent and not a.private and private_run_refusal(cwd):
        a.private = True
        print("orch: the folder may hold private paths (orch private list) and a local agent reads files itself: the "
              "run is treated as --private, the answer stays in its output.md")
    retry = "Wait and retry, or ask the operator: private content goes to no other lane."   # for a --private run
    # profile of the project the worker works on: off / allowed models, write, effort cap / key or account
    try:
        prof, budget_denied = session_budget_preflight(provider, cwd, a.profile)
        if budget_denied:
            print("[SESSION_BUDGET] %s — %s. %s" % (prof.label, budget_denied, retry if a.private else
                                                    "Take the fallback; do not work around it."))
            ledger_append({"kind": "run", "session": session_id(), "project": canon_path(project_root(cwd)),
                           "provider": provider, "label": prof.label, "model": a.model, "mode": a.mode,
                           "status": "SESSION_BUDGET", "cost_usd": 0, "elapsed_s": 0})
            return EXIT_QUOTA
        if prof.name == "off":
            print("PROFILE_OFF %s — executor disabled by the profile (%s) for %s." % (
                provider, prof.source, canon_path(project_root(cwd))))
            print("%s To enable: orch profile use %s <profile>." % (
                "Ask the operator, or wait; private content goes to no other lane." if a.private
                else "Assign the task to another provider.", provider))
            return EXIT_QUOTA
        # a family (sol, deepseek-pro) runs its newest version, of those the profile allows and that support the
        # effort: the list is read first when a day old. Without --model, the profile's first model may name one.
        requested = a.model or (str(prof.data["models"][0]) if prof.data.get("models") else None)
        family = None
        if is_family(provider, requested):
            family = resolve_model(provider, prof.label, requested, effort=profile_effort(prof, a.effort),
                                   allow=prof.data.get("models") or None,
                                   entry=refresh_model_list(provider, prof, cwd)[0])
        model, effort, notes, denied = profile_limits(prof, family["model"] if family and a.model else a.model,
                                                      a.effort, a.mode)
        if family and not a.model:
            model = family["model"]
        if denied:
            print("PROFILE_DENIED %s — %s (%s)." % (prof.label, denied, prof.source))
            print("Pick a slot the profile allows (orch profile show) %s." % (
                "or ask the operator: private content goes to no other lane" if a.private else "or another provider"))
            return EXIT_QUOTA
        declared = directives.get("secrets", "").split()
        secret_env, remaining = profile_secret(prof, declared, cwd)
        secret_names = fallback_secret_names(directives, remaining)
    except ProfileError as ex:
        print("PROFILE_ERROR %s — %s" % (provider, ex))
        return 1
    key_var = prof.data.get("key") if prof.explicit else None    # the run's own API key variable (--profile honoured)
    owner = credit_key_owner(key_var) if provider == "claude" else None
    if owner:                     # profiles.json edited by hand: `orch profile set` refuses this pairing
        print("PROFILE_DENIED %s — its key %s holds the Claude plan's API credits of %s, which do not pay for Claude "
              "Code (%s)." % (prof.label, key_var, owner, prof.source))
        print("Give the task to orch run %s instead." % owner.split("@")[0])
        return EXIT_QUOTA
    key = prof.label + ("/" + model if model else "")
    ok, e, k = availability(key)
    if not ok and not a.force:
        print("%s %s — %s" % (availability_status(e), key, describe_entry(k, e)))
        print(retry + " (orch quota show)" if a.private else
              "Pick a fallback from the registry or wait for the reset (orch quota show).")
        return EXIT_QUOTA

    scope = profile_api_scope(prof, provider, cwd)          # the spend scope, or None when not API-billed
    billing = "local" if directives.get("billing") == "local" else "api" if scope else "subscription"
    spend_kill = None
    cap = parse_run_cap(a.max_usd)                           # --max-usd: the run's own cost stops it there
    credits = bool(scope) and scope_credits(scope)[0] is not None
    likely = None
    if scope:
        # plan credits: the run's likely cost must fit above their reserve beside what the runs in progress likely still
        # spend (its cap, else the model's recent average, else a multiple of the reserve)
        likely = run_likely(scope, model, cap, credits_reserve(scope)) if credits else None
        allowed, line = spend_start(scope, cwd, likely)
        if line:
            print(line)
        if not allowed:                                      # like profile max_open: --force does not bypass
            return EXIT_QUOTA
        eff = resolve_spend(load_spend_limits()[0], scope, cwd)
        spend_kill = spend_kill_at(eff)

    if a.prompt_file:
        prompt = Path(a.prompt_file).read_text(encoding="utf-8")
    elif a.prompt:
        prompt = " ".join(a.prompt)
    elif not sys.stdin.isatty():
        prompt = sys.stdin.read()
    else:
        raise SystemExit("orch: no prompt (pass text, --prompt-file or stdin)")
    if not prompt.strip():
        raise SystemExit("orch: empty prompt")
    if provider != "local" or (agent and not a.private):    # an executor would read what its prompt points to
        problem = private_prompt_text_refusal(prompt, cwd)
        if problem and agent:
            a.private = True
            print("orch: the prompt names a private path (orch private list) and a local agent may read it: the run is "
                  "treated as --private, the answer stays in its output.md")
        elif problem:
            print("orch: %s" % problem, file=sys.stderr)
            return 2
    if a.private and not a.task:        # a private run's title is never taken from its prompt, or its prompt file
        a.task = "private run"

    handoff = a.handoff.upper() if a.handoff else None
    if handoff:
        load_meta(handoff)                 # a reclaimed pooled task this run executes: must exist
    run_id = "%s-%s-%s" % (provider[:3], now().strftime("%m%d-%H%M%S"), rand_suffix())
    # a private run, and any run from a private session (orch launch local), is kept as privately as such a session:
    # its folder, with the answer, in the local lead's folder, which the guard keeps from every other session; and it
    # gets every check of a private run (LM Link off, the server `lms` manages, the managed settings refusal). Only
    # --private keeps the answer from the session that started it; only a private session's task is left out of the log
    guarded = a.private or private_lead()
    run_dir = (lead_home() / "runs" if guarded else state_dir(create=True) / "runs") / run_id
    run_dir.mkdir(parents=True)
    prompt_file = run_dir / "prompt.md"
    if a.private and a.prompt_file:     # the adapter reads the file itself: no copy of it in the project folder
        prompt_file = Path(a.prompt_file).resolve()
    else:
        prompt_file.write_text(prompt, encoding="utf-8")
    out_file = run_dir / "output.md"
    log_file = run_dir / "log.txt"
    task = PRIVATE_SESSION_LABEL if private_lead() else task_title(prompt, a.task)
    meta = {"id": run_id, "provider": provider, "profile": prof.name if prof.explicit else None,
            "profile_source": prof.source, "model": model, "effort": effort, "mode": a.mode, "task": task,
            "session": session_id(), "cwd": str(cwd), "started": iso(now()), "adapter": str(adapter),
            "allow": a.allow or [], "pid": os.getpid(), "label": prof.label, "billing": billing, "handoff": handoff,
            "host": run_host(), "platform": sys.platform}      # where the pid lives: only that orch can judge it
    meta.update(run_where())                    # its pid namespace and WSL distro, where known
    ident = run_identity(os.getpid())           # which process the pid is: the boot and its start in clock ticks
    if ident:
        meta.update(boot_id=ident["boot_id"], pid_ticks=ident["ticks"])
    write_json(run_dir / "meta.json", meta)
    # a run in progress counts in the spend lines and the plan credits of every session
    live_entry = {"dir": str(run_dir), "label": prof.label, "provider": provider, "model": model,
                  "project": canon_path(project_root(cwd)), "session": meta["session"], "started": meta["started"],
                  "billing": billing, "cap": cap}
    if credits:
        # checked again and listed in one step under the home lock, so runs started together each see the others; a
        # run that cannot list itself would be invisible to every other run's reserve check, so it does not start
        try:
            refusal = credits_claim(run_id, live_entry, scope, cwd, likely)
        except Exception as ex:
            refusal = ("CREDITS_RESERVE %s — the run could not list itself in %s (%s), so no other run would count its "
                       "spend: not started. Retry, or give the work to the subscription or another provider." % (
                           scope_name(scope), LIVE_RUNS_FILE, str(ex) or type(ex).__name__))
        if refusal:
            shutil.rmtree(str(run_dir), ignore_errors=True)       # nothing ran
            print(refusal)
            return EXIT_QUOTA
    else:
        try:
            live_runs_note(run_id, live_entry)
        except Exception:
            pass
    role_file = run_dir / "role.md"
    role_file.write_text(WORKER_BRIEF.format(provider=provider, model=model or "default model",
                                             effort=effort or "default", mode=a.mode, cwd=cwd,
                                             mode_rule=MODE_RULES[a.mode]), encoding="utf-8")
    left_out = []           # private files the project instructions import: they reach no cloud executor
    context = build_context(cwd, directives.get("context-native", "").split(), run_dir / "context.md",
                            private_context_filter(cwd, left_out) if provider != "local" else None)
    if left_out:
        print("orch: a private file the project instructions import is left out of the executor's instructions (orch "
              "private list)", file=sys.stderr)

    extra = {"ORCH_MODEL": model or "", "ORCH_EFFORT": effort or "", "ORCH_MODE": a.mode,
             "ORCH_CWD": str(cwd), "ORCH_PROMPT_FILE": str(prompt_file),
             "ORCH_OUTPUT_FILE": str(out_file), "ORCH_RUN_DIR": str(run_dir),
             "ORCH_ROLE_FILE": str(role_file), "ORCH_CONTEXT_FILE": str(context) if context else "",
             "ORCH_ALLOW": "\n".join(a.allow or []),
             "ORCH_HOME": str(ORCH_HOME), "ORCH_WORKER": run_id, "ORCH_PROFILE": prof.name if prof.explicit else ""}
    extra.update(profile_env(prof, directives))     # profile fields the adapter declares (CODEX_HOME, …)
    extra.update(secret_env)                         # the profile's key under the adapter's secret name
    timeout = parse_duration(a.timeout) if a.timeout else None
    extra["ORCH_TIMEOUT"] = str(timeout or "")
    if takes_inputs:
        extra.update({"ORCH_INPUTS": json.dumps(inputs), "ORCH_PRIVATE": "1" if a.private else "",
                      "ORCH_PRIVATE_CHECKS": "1" if guarded else ""})
    env = worker_env(extra, secrets=secret_names, where=cwd)
    # own process group (POSIX) / kill-on-close job (Windows, started suspended until it is in the job):
    # on timeout or stop the whole tree goes, not just the adapter
    detach = ({"creationflags": subprocess.CREATE_NEW_PROCESS_GROUP | 0x4} if IS_WINDOWS   # | CREATE_SUSPENDED
              else {"start_new_session": True})
    consumer = "run:" + run_id if provider == "claude" and not key_var else None
    if consumer:
        try:
            heartbeat(consumer, cwd, kind="executor")
        except Exception:
            consumer = None
    # the session that launched the run waits for it without hooks: keep it an active Claude consumer until it ends
    heartbeat_session(meta["session"])
    t0 = time.time()
    # what ends the run first decides its status: a signal (its number, in `signal`), or a stop that has begun by itself
    # (a time or spend limit, the adapter's own end). Later signals change nothing, but one more Ctrl+C ends the grace
    state = {"signal": None, "ending": False, "waiting": False, "grace": grace}

    def on_signal(signum, frame):
        if state["signal"] is None and not state["ending"]:
            state["signal"] = signum
            if state["waiting"]:                # else the loop below sees it when it starts
                raise KeyboardInterrupt
        elif signum == signal.SIGINT:
            state["grace"] = 0

    def end_run():
        """Stop the adapter's tree. The first call gives it the signal and the grace, a later one only kills."""
        state["ending"] = True                  # from here on on_signal raises nothing: the kill is not skipped
        wait, state["grace"] = state["grace"], 0
        kill_tree(proc, job, wait)

    ctrl_c = signal.getsignal(signal.SIGINT)
    for name in ("SIGTERM", "SIGHUP") + (("SIGINT",) if callable(ctrl_c) else ()):      # an ignored Ctrl+C stays so
        if hasattr(signal, name):
            signal.signal(getattr(signal, name), on_signal)
    rc = None
    with log_file.open("w", encoding="utf-8") as log:
        try:
            proc = subprocess.Popen(command, env=env, cwd=str(cwd), stdout=log, stderr=subprocess.STDOUT,
                                    stdin=subprocess.DEVNULL, **detach)
        except OSError as ex:
            raise SystemExit("orch: cannot start adapter %s: %s" % (adapter, ex))
        job = win_job(proc) if IS_WINDOWS else None
        try:        # the adapter's own process (POSIX: its group): judged alive, and stopped, if this orch dies
            meta.update(adapter_pid=proc.pid, adapter_started=iso(now()))
            ident = run_identity(proc.pid)      # recognised by this alone when a sweep finds it orphaned
            if ident and ident["boot_id"] == meta.get("boot_id"):
                meta["adapter_ticks"] = ident["ticks"]
            write_json(run_dir / "meta.json", meta)
        except Exception:
            pass

        deadline = (time.time() + timeout) if timeout else None
        spend_killed = None             # why a spend check stopped the run: cap, limit or reserve (run_stop_reason)
        try:
            state["waiting"] = True
            while state["signal"] is None:
                heartbeat_session(meta["session"])     # at most one write a minute; a busy lock skips this beat
                wait = SPEND_POLL_SECONDS
                if deadline:
                    remaining = deadline - time.time()
                    if remaining <= 0:
                        end_run()
                        rc = EXIT_TIMEOUT
                        log.write("\n[orch] killed after timeout %ss\n" % timeout)
                        break
                    wait = min(wait, remaining)
                try:
                    rc = wait_exit(proc, wait)
                    end_run()   # reap what the worker left behind (e.g. codex's Windows sandbox helper)
                    break
                except subprocess.TimeoutExpired:
                    if (scope and (spend_kill is not None or credits)) or cap is not None:
                        try:
                            live = live_usage(run_dir, provider, cwd, prof)
                            own = usage_cost(live, provider, model) if live else 0.0
                            why = run_stop_reason(scope, cwd, run_id, own, spend_kill, cap, credits,
                                                  parse_iso(meta["started"]))
                        except Exception:
                            continue      # a half-written usage_live.json / unreadable rollout skips one poll
                        if why:
                            end_run()
                            rc = EXIT_QUOTA
                            spend_killed = why
                            log.write("\n[orch] killed: %s (%s)\n" % (RUN_STOP_WORDS[why], scope or provider))
                            if why == "reserve":     # its own run first: nothing else would stop the orphans
                                quietly(stop_orphan_adapters, scope, cwd)
                            break
        except KeyboardInterrupt:       # on_signal's, for whichever signal: the run is still recorded below
            pass
        finally:
            end_run()         # an orphaned agent keeps spending; kill it whatever happened
    if state["signal"] is not None:
        rc = 128 + state["signal"]              # Ctrl+C: 130
    elif callable(ctrl_c):                      # a run stopped by a signal keeps the handler: a second Ctrl+C that
        signal.signal(signal.SIGINT, ctrl_c)    # comes late does not cost its record
    elapsed = int(time.time() - t0)
    if consumer:
        try:
            forget(consumer)
        except Exception:
            pass
    log_text = log_file.read_text(encoding="utf-8", errors="replace")

    output = out_file.read_text(encoding="utf-8", errors="replace") if out_file.exists() else ""
    if a.private:           # nothing of a private answer is read beyond the STATUS word it starts with
        report = re.match(r"\s*STATUS:[ \t]*(DONE|BLOCKED|PARTIAL)\b", output)
    else:
        report = re.search(r"^[ \t]*STATUS:[ \t]*(DONE|BLOCKED|PARTIAL)\b", output, re.M)
    status = (report.group(1) if report and report.group(1) != "DONE" else "OK") if rc == 0 else "FAILED"
    if spend_killed:
        status = "RUN_CAP" if spend_killed == "cap" else "SPEND_LIMIT"
    quota_note = ""
    if rc != 0 and rc != EXIT_TIMEOUT and not spend_killed:
        # adapters that report limits themselves opt out of scanning the log (worker output may mention "quota")
        scan = directives.get("limit-detect") != "exit-code"
        hit, until = (True, None) if rc == EXIT_QUOTA else detect_limit(log_text) if scan else (False, None)
        qfile = run_dir / "quota_until"
        manual = False
        if qfile.exists():
            qtext = qfile.read_text(encoding="utf-8", errors="replace").strip()
            manual = qtext.lower() in ("manual", "none", "never")
            try:
                until = (None if manual else parse_until(qtext)) or until
            except SystemExit:
                pass
        kind_file = run_dir / "quota_kind"
        kind = kind_file.read_text(encoding="utf-8", errors="replace").strip() if hit and kind_file.exists() else ""
        if kind == "credits":             # the provider refused for the plan credits: blocked until their period ends,
            try:                          # as the forecast counts it (credits_period); none on the profile: a top-up
                period = credits_period(prof.label, cwd)
                until, manual = (period[1], False) if period else (None, True)
            except Exception:
                pass
        if hit and kind == "config":      # the executor is not set up: nothing ran out, so nothing is blocked
            status = "PROFILE_OFF"
            rc = EXIT_QUOTA
        elif hit:
            capacity = kind == "capacity"
            status = "CAPACITY" if capacity else "QUOTA_EXHAUSTED"
            # An adapter may narrow an availability failure to the selected model (never widen its scope).
            scoped_model = read_json(run_dir / "quota_model.json", None)
            block = (prof.label + "/" + scoped_model if isinstance(scoped_model, str) and scoped_model
                     else prof.label if a.quota_scope == "provider" else key)
            if manual:
                quota_note = " (no timed reset — after topping up: orch quota clear %s)" % block
            elif until is None:
                until = now() + dt.timedelta(minutes=a.quota_backoff)
                quota_note = " (reset time not recognised — rechecking in %d min)" % a.quota_backoff
            if scoped_model == "":
                quota_note = " (model id unknown — no availability block recorded)"
            else:
                set_avail(block, "busy" if capacity else "exhausted", until,
                          ("auto: model at capacity at the provider, not a limit (%s)" if capacity else
                           "auto: limit detected in the output of %s") % run_id, source="auto")
            rc = EXIT_QUOTA
    if rc == EXIT_TIMEOUT:
        status = "TIMEOUT"

    usage = None
    try:
        usage = read_usage(run_dir)
    except Exception:
        usage = None
    if not usage:
        try:
            usage = live_usage(run_dir, provider, cwd, prof)
        except Exception:
            usage = None
    # the cost is frozen at run time (peak/off-peak and dated prices as of now); later price changes don't rewrite it.
    # A corrupt usage file or bad price data must not lose the ledger line: keep the tokens, price 0, and say so.
    run_cost = 0.0
    cost_note = ""
    price_from = None
    if usage:
        try:
            run_cost = usage_cost(usage, provider, usage.get("model") or model)
        except Exception:
            cost_note = " (cost not priced)"
        price_from = price_assumed_from(usage.get("model") or model, provider) if billing != "local" else None
        if price_from and scope and not cost_note:      # a version prices.json does not list yet (orch prices)
            cost_note = " · est. $%.2f, price assumed from %s" % (run_cost, price_from)
    run_cost_as_of = price_as_of(provider)
    meta.update({"finished": iso(now()), "elapsed_s": elapsed, "exit": rc, "status": status, "usage": usage,
                 "billing": billing})
    proj = project_root(cwd)
    logged = ledger_append({
        "kind": "run", "session": meta["session"], "project": canon_path(proj), "project_path": str(proj), "id": run_id,
        "provider": provider, "label": prof.label, "model": (usage or {}).get("model") or model, "effort": effort,
        "mode": a.mode, "task": task, "status": status, "elapsed_s": elapsed, "usage": usage, "handoff": handoff,
        "billing": billing, "cost_usd": run_cost, "cost_as_of": run_cost_as_of,
        **({"price_from": price_from} if price_from else {})})
    try:
        # the ledger line first, as for a run the sweep logs (orphan_mark). One that could not be written, with the log
        # on: the run stays listed and unmarked, counted by its final usage, and the sweep logs it (as KILLED) once quiet
        unlogged = not logged and os.environ.get("ORCH_USAGE_LOG", "1") != "0"
        if unlogged:
            if usage:
                write_json(run_dir / "usage_live.json", usage)
            print("orch: the usage log could not be written: %s stays listed as in progress, and a later orch command "
                  "logs it" % run_id, file=sys.stderr)
        else:
            live_runs_note(run_id)      # logged: the ledger counts it from now on
    except Exception:
        pass
    if not unlogged:    # its status last: until here the run was in the list, in the ledger or in both, never in neither
        write_json(run_dir / "meta.json", meta)
    if handoff and status == "OK":
        finish_reclaimed(handoff, "DONE", run_id)     # frees the one-at-a-time slot of the pool
    elif handoff and status in ("PARTIAL", "BLOCKED"):
        print("The reclaimed task slot stays busy until orch handoff done %s." % handoff)

    if family:      # only now: a refused run moves no family, and a busy lock or a closed stdout costs no watched run
        for line in model_run_notes(prof.label, family, quietly(model_record, provider, prof.label, family)):
            print(line)
    if not output.strip() and rc == 0 and not a.private:
        output = log_text[-a.max_chars:]
    shown = display_name(model) or ("(default: %s)" % display_name(usage["model"])
                                    if usage and usage.get("model") else "(default)")
    if billing == "local" and usage and usage.get("model"):
        shown = usage["model"]                  # the model on this machine, not the profile's alias for it
    usage_note = (" · " + usage_brief(usage) + cost_note) if usage else cost_note
    print("[%s] %s · %s %s effort=%s mode=%s · %ds%s" % (status, run_id, scope_name(prof.label), shown,
                                                       effort or "(default)", a.mode, elapsed, usage_note))
    if prof.explicit:
        print("profile %s (%s)%s" % (scope_name(prof.label), prof.source, ("; " + "; ".join(notes)) if notes else ""))
    if status == "QUOTA_EXHAUSTED":
        print("Limit exhausted (subscription or balance), recorded in orch quota%s. %s" % (
            quota_note, retry if a.private else "Reassign the task to a fallback."))
    if status in ("CAPACITY", "PROFILE_OFF") and billing == "local":
        note_file = run_dir / "note.txt"
        note = note_file.read_text(encoding="utf-8", errors="replace").strip() if note_file.exists() else ""
        print("%s local — %s" % (status, note or "the local lane is not available now"))
        print("No availability block was recorded. %s" % (retry if a.private else "Take a fallback, or retry later."))
    elif status == "CAPACITY":
        scope_note =("no availability block was recorded because the model id is unknown" if scoped_model == "" else
                      "only this model is blocked until %s" % until.astimezone().strftime("%H:%M"))
        print("Model at capacity at the provider, not your limit; %s. Take a fallback or another model of the provider. "
              "Whatever the run already changed stays in its folder: check it before running the task again." % scope_note)
    if status in ("SPEND_LIMIT", "RUN_CAP"):
        print(run_stop_text(spend_killed, scope, cwd, cap, run_id, run_cost))
    if a.private:
        # no answer text and no log: only the STATUS word it starts with, and why it failed in the adapter's own words
        if report:
            print("STATUS: %s" % report.group(1))
        note_file = run_dir / "note.txt"
        if rc and status not in ("CAPACITY", "PROFILE_OFF") and note_file.exists():
            print(note_file.read_text(encoding="utf-8", errors="replace").strip())
        print("Private run: the answer is not shown; do not read it into this session. Its folder is in orch's "
              "personal folder (lead/runs), which the private-path guard keeps from every session but a private one.")
        print("\n-- files: %s (output)" % out_file)
    else:
        body = output if output.strip() else log_text
        if len(body) > a.max_chars:
            body = body[:a.max_chars] + "\n…[truncated, full text: %s]" % (out_file if output.strip() else log_file)
        print(body.rstrip())
        print("\n-- files: %s (output) · %s (log)" % (out_file, log_file))
    if provider == "codex" and not key_var:
        try:
            refresh_codex(cwd, force=True, prof=prof)   # the run just spent the Codex limits: read the freshest numbers
        except Exception:
            pass
    if scope:
        balance_refresh_run(prof)                       # the run just spent the key's money: read what is left
    return rc


