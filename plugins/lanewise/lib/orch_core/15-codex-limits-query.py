# ───────────────────────── Codex subscription limits, asked of Codex itself ─────────────────────────
#
# The session logs (05-codex-subscription-limits.py) say nothing while Codex rests: a week OpenAI reset early went on
# showing its old, nearly spent share, and that share kept work away from Codex. Codex answers for its limits without
# running a model: `account/rateLimits/read` of `codex app-server`, JSON-RPC lines over stdio. It is asked only once
# the stored figure is old, at most once in USAGE_FRESH_SECONDS per account, by a process no hook waits for; the status
# line never asks. Any failure leaves the stored figure, with its age.

CODEX_ASK_TIMEOUT = 20           # seconds for the whole exchange (it takes about three)


def codex_limits_off():
    """ORCH_CODEX_LIMITS=off: Codex is never asked for its limits. Nor from a private session or by an executor."""
    return os.environ.get("ORCH_CODEX_LIMITS", "").strip().lower() in ("off", "0", "no", "false") \
        or bool(os.environ.get("ORCH_WORKER")) or private_lead()


def codex_limits_answer(result):
    """({window_minutes: {used, resets_at}}, plan_type) of an account/rateLimits/read result, or None."""
    limits = result.get("rateLimits") if isinstance(result, dict) else None
    if not isinstance(limits, dict):
        return None
    windows = {}
    for name in ("primary", "secondary"):
        w = limits.get(name)
        if not isinstance(w, dict):
            continue
        minutes, used, resets = w.get("windowDurationMins"), w.get("usedPercent"), epoch_iso(w.get("resetsAt"))
        if isinstance(minutes, (int, float)) and isinstance(used, (int, float)) and resets is not None:
            windows[int(minutes)] = {"used": float(used), "resets_at": resets}
    return (windows, limits.get("planType")) if windows else None


def codex_ask_limits(prof, where):
    """codex_limits_answer of `codex app-server`, run in the environment a run of the profile gets and in the home
    folder (the question is about the account, not the project); None on any failure. Its process tree is stopped as
    soon as it has answered, or on the timeout."""
    import subprocess
    import threading
    exe = codex_exe()
    if not exe:
        return None
    env = model_list_env("codex", prof, where)[0]
    detach = ({"creationflags": subprocess.CREATE_NEW_PROCESS_GROUP | 0x08000000 | 0x4} if IS_WINDOWS
              else {"start_new_session": True})              # Windows: | CREATE_NO_WINDOW | CREATE_SUSPENDED
    proc = subprocess.Popen(exe_command(exe) + ["app-server"], env=env, cwd=str(Path.home()), stdin=subprocess.PIPE,
                            stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, **detach)
    job = win_job(proc) if IS_WINDOWS else None
    answers = []

    def send(message):
        proc.stdin.write((json.dumps(message) + "\n").encode("utf-8"))
        proc.stdin.flush()

    def talk():
        try:
            send({"id": 1, "method": "initialize",
                  "params": {"clientInfo": {"name": "lanewise", "title": "Lanewise", "version": "1"}}})
            for line in proc.stdout:
                try:
                    message = json.loads(line.decode("utf-8", "replace"))
                except ValueError:
                    continue
                if not isinstance(message, dict) or "method" in message:      # a notification, or a question to us
                    continue
                if message.get("id") == 1 and "result" in message:
                    send({"method": "initialized"})
                    send({"id": 2, "method": "account/rateLimits/read"})
                elif message.get("id") in (1, 2):
                    answers.append(message.get("result"))
                    return
        except (OSError, ValueError):
            pass                                   # it ended, or was stopped on the timeout

    reader = threading.Thread(target=talk, daemon=True)
    reader.start()
    try:
        reader.join(CODEX_ASK_TIMEOUT)
        answered = list(answers)
        if answered:                               # its input closed, it ends by itself; the stop below is for the rest
            try:
                proc.stdin.close()
                proc.wait(timeout=3)
            except Exception:
                pass
    finally:
        kill_tree(proc, job, grace=0 if IS_WINDOWS else 1)
        close_job(job)
        reader.join(2)
        if not reader.is_alive():
            for pipe in (proc.stdin, proc.stdout):
                try:
                    pipe.close()
                except Exception:
                    pass
    return codex_limits_answer(answered[0]) if answered else None


def codex_asked_lately(home, snap, entry):
    """True while the stored figure, or the last question about it, is younger than USAGE_FRESH_SECONDS."""
    asked = snap.get("asked") if isinstance(snap.get("asked"), dict) else {}
    for stamp in (iso(codex_entry_measured(entry)), asked.get(home)):
        at = parse_iso(stamp) if isinstance(stamp, str) else None
        if at and 0 <= (now() - at).total_seconds() < USAGE_FRESH_SECONDS:
            return True
    return False


def codex_ask_due(where=None):
    """(home, profile) of the Codex subscription in `where` when its figure is old and nobody has asked lately, else
    None. An account without session logs is not asked about: Codex has not been used there."""
    if codex_limits_off() or codex_reserve(where) is None:
        return None
    prof = resolve_profile("codex", where or project_dir())
    if prof.data.get("codex_profile"):             # app-server takes no --profile: it could answer for another login
        return None
    home = codex_home(where, prof)
    if not (Path(home) / "sessions").is_dir():
        return None
    return None if codex_asked_lately(home, *read_codex_cache(home)) else (home, prof)


def codex_claim_ask(home):
    """Note the question before it is asked, so that sessions starting together ask once. False: another one has, or a
    fresh figure came in meanwhile."""
    with state_lock(ORCH_HOME / ".state.lock"):
        snap, entry = read_codex_cache(home)
        if codex_asked_lately(home, snap, entry):
            return False
        asked = snap.get("asked") if isinstance(snap.get("asked"), dict) else {}
        asked[home] = iso(now())
        snap["asked"] = asked
        write_json(CODEX_USAGE_FILE, snap)
    return True


def codex_limits_refresh(where=None):
    """Ask Codex for its limits when that is due (codex_ask_due) and store the answer. Never fails. → True when a new
    figure was stored."""
    try:
        refresh_codex(where)                       # the logs first: a run may just have written a fresh figure
        due = codex_ask_due(where)
        return bool(due and codex_claim_ask(due[0]) and codex_ask_and_store(due[0], due[1], where))
    except Exception:
        return False


def codex_ask_and_store(home, prof, where=None):
    got = codex_ask_limits(prof, where or project_dir())
    if not got:
        return False
    codex_store(home, now(), got[0], got[1], None)
    return True


def cmd_quota_refresh(a):
    """orch quota refresh [--quiet]: ask Codex for its subscription limits now and show them. --quiet (the detached
    process of a hook): only when the stored figure is old, no output, always exit 0."""
    if a.quiet:
        codex_limits_refresh()
        return 0
    if codex_limits_off():
        print("Codex is not asked for its limits here (ORCH_CODEX_LIMITS=off, an executor or a private session).")
        return 0
    if codex_reserve() is None:
        print("Codex is off for this project or bills to an API key: it has no subscription limits to read.")
        return 0
    try:
        prof = resolve_profile("codex", project_dir())
    except ProfileError as ex:
        raise SystemExit("orch: %s" % ex)
    if prof.data.get("codex_profile"):
        print("Codex cannot be asked for the limits of a profile with --codex-profile: its next run shows them.")
        return 0
    try:
        asked = codex_ask_and_store(codex_home(None, prof), prof)
    except (OSError, ModelListError):
        asked = False
    if not asked:
        print("orch: Codex did not give its limits (not installed, not logged in, or no answer); the last known figure "
              "stays", file=sys.stderr)
    shown = codex_budget()[1]
    if shown:
        print(shown)
    return 0 if asked else 1


def codex_start_limits_refresh():
    """SessionStart / UserPromptSubmit: when the Codex figure is old, start `orch quota refresh --quiet` detached and go on."""
    try:
        if codex_ask_due():
            start_detached(["quota", "refresh", "--quiet"])
    except Exception:
        pass
