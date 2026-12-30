# ───────────────────────── status / doctor ─────────────────────────

# What `orch status` and the pinned Telegram status show beyond the default is chosen per machine in
# ~/.lanewise/status.json (`orch status set FIELD=on|off`).
STATUS_FILE = ORCH_HOME / "status.json"
STATUS_OPTIONS = (             # field, default, what it does
    ("yesterday", False, "work and idle time of yesterday, this project's sessions"),
    ("today", False, "work and idle time of today so far, this project's sessions"),
    ("overlap", True, "on: every session's own time adds up; off: time when several sessions run at once counts once"),
    ("outside_orch", False, "what was spent on an API key outside orch, estimated from the account's balance"),
)


def status_options():
    """({field: value}, error) of status.json: the default for a field that is not set or not on/off, and all defaults
    with the error for a file that cannot be read."""
    try:
        data, error = read_json(STATUS_FILE, {}), None
    except StateError as ex:
        data, error = {}, str(ex)
    return {f: data[f] if isinstance(data.get(f), bool) else default for f, default, _ in STATUS_OPTIONS}, error


def status_option(field):
    return status_options()[0][field]


def cmd_status_set(pairs):
    """orch status set FIELD=on|off …: all of them or none; an empty value restores the default."""
    fields = ", ".join(f for f, _, _ in STATUS_OPTIONS)
    if not pairs:
        raise SystemExit("orch: orch status set FIELD=on|off … (fields: %s; an empty value restores the default)" % fields)
    changes = {}
    for pair in pairs:
        field, sep, value = pair.partition("=")
        field, value = field.strip().lower(), value.strip().lower()
        if not sep:
            raise SystemExit("orch: %r is not FIELD=on|off (fields: %s)" % (pair, fields))
        if field not in [f for f, _, _ in STATUS_OPTIONS]:
            raise SystemExit("orch: unknown status option %r (options: %s)" % (field, fields))
        if value not in ("", "on", "yes", "true", "1", "off", "no", "false", "0"):
            raise SystemExit("orch: %s=on|off (an empty value restores the default), got %r" % (field, value))
        changes[field] = None if not value else value in ("on", "yes", "true", "1")
    with state_lock(ORCH_HOME / ".state.lock"):
        data = dict({"version": 1}, **read_json(STATUS_FILE, {}))      # unreadable: StateError, nothing overwritten
        for field, value in changes.items():
            if value is None:
                data.pop(field, None)
            else:
                data[field] = value
        write_json(STATUS_FILE, data)
    values = status_options()[0]
    print("Status options: %s." % ", ".join("%s %s" % (f, "on" if values[f] else "off") for f, _, _ in STATUS_OPTIONS))
    return 0


def cmd_status_settings(as_json):
    values, error = status_options()
    if as_json:
        print(json.dumps({"file": str(STATUS_FILE), "error": error, "options": [
            {"field": f, "value": values[f], "default": default, "is_default": values[f] == default, "shows": what}
            for f, default, what in STATUS_OPTIONS]}, ensure_ascii=False, indent=2))
        return 0
    if error:
        print("orch: warning: %s; the defaults are in use" % error, file=sys.stderr)
    print("Status options of this machine (orch status set FIELD=on|off; an empty value restores the default):")
    for f, default, what in STATUS_OPTIONS:
        print("  %-13s %-4s %-10s %s" % (f, "on" if values[f] else "off",
                                         "(default)" if values[f] == default else "", what))
    return 0


def status_minutes(sec):
    """'5h 10m', '53m', '0m': whole minutes, cut off as `orch activity` cuts its hours and minutes."""
    h, m = divmod(int(sec) // 60, 60)
    return "%dh %02dm" % (h, m) if h else "%dm" % m


def status_day_block(where):
    """The work and idle time of yesterday and today (local days) of the sessions of a directory's project, the figures
    of `orch activity --totals`; None with both options off. Reading a long history takes seconds: never in the status
    line, a hook or the brief status."""
    values = status_options()[0]
    t = now()
    shown = [(label, (t.date() - dt.timedelta(days=back)).isoformat())
             for field, label, back in (("yesterday", "Yesterday", 1), ("today", "Today", 0)) if values[field]]
    if not shown:
        return None
    _activity_sleep_memo.clear()       # a flusher may have lived through a sleep since it last read them
    totals = activity_totals([day for _, day in shown], project=canon_path(project_root(where)), now_t=t)
    found = {d["day"]: d for d in totals["days"]}
    block = status_block("Activity (this project)")
    for label, day in shown:
        d = found.get(day)
        if d is None:
            status_row(block, label, "no session ran")
            continue
        d = d if values["overlap"] else d["all_sessions"]
        status_row(block, label, "work %s · idle %s%s" % (
            status_minutes(d["work"]), status_minutes(d["idle"]),
            " · undecided %s" % status_minutes(d["undecided"]) if d["undecided"] >= 60 else ""))
    return block


def restrictions_block(data):
    """The availability restrictions, one per key; without any, that fact as the heading."""
    if not data["entries"]:
        return status_block("No availability restrictions — every executor in the registry is available.")
    block = status_block("Availability restrictions")
    for key, e in sorted(data["entries"].items()):
        until = parse_iso(e.get("until"))
        when = ("until %s (%s)" % (status_when(until), human_delta(until))) if until else "until cleared manually"
        status_row(block, key, "%s %s" % (e.get("status"), when), note=e.get("note"), keep_note=True)
    return block


def profiles_block(where):
    """The executor profiles of a directory: its project rules and each provider's effective profile, a long
    profile's limits one per line. None without a profiles file."""
    if not PROFILES_FILE.exists():
        return None
    title = "Executor profiles for %s (orch profile show)" % shown_path(project_root(where))
    block = status_block(title, heading=title)          # a path: never wrapped
    data, err = load_profiles()
    if err:
        warn_state(PROFILES_FILE, err)
        status_raw(block, profiles_unreadable(err))
        return block
    for label, text in profile_entries(where, data, budget=False):     # the API keys block carries the session budgets
        if label.startswith("Project rules"):
            source = label[len("Project rules ("):-1]        # rules of a parent directory: said after them
            status_row(block, "Project rules", text, note="from " + source if source else None, keep_note=True)
            continue
        parts = text.split(" · ") if label else [text]
        status_row(block, label, parts if len(parts) > 2 else text)
    return block


def status_blocks(brief):
    """What `orch status` shows, as blocks by source."""
    killed = sweep_orphan_runs()       # first: the spend figures below must count what a killed run spent
    private = private_lead()           # a private session uses no paid lane: their blocks would only mislead it
    if not brief and not private:      # the SessionStart hook (brief) starts a detached fetch instead of waiting for one
        balance_refresh_stale(project_dir())
        codex_limits_refresh(project_dir())
    data = load_avail()
    blocks = [lead_block()]
    if killed:
        blocks.append(status_block("Logged %d run%s killed together with orch run (status KILLED): %s" % (
            len(killed), "" if len(killed) == 1 else "s",
            ", ".join("%s $%.2f" % (rid, cost) for rid, cost in killed[:3]) + (" …" if len(killed) > 3 else ""))))
    if brief:
        title = "Lanewise: executor registry — %s" % registry_path()
        registry = status_block(title, heading=title)
        note = registry_stale_note()
        if note:
            status_raw(registry, "⚠ " + note)
        blocks.append(registry)
    paid = len(blocks)                 # the paid lanes' blocks start here
    mode, claude = claude_block()
    if mode != "api":                  # the offers on the limits show without current numbers too
        claude = promo_block("claude", claude)
    blocks.append(claude)
    blocks += quietly(credits_blocks, project_dir()) or []     # informational: never costs the rest
    both = quietly(both_surplus, project_dir())
    if both:
        blocks.append(both[1])
    _, codex = codex_block()
    if codex or codex_reserve() is not None:     # None: Codex is off here or bills to a key
        codex = promo_block("codex", codex)
    blocks.append(codex)
    blocks.append(api_keys_block(project_dir()))
    if private:
        del blocks[paid:]
    if not brief:                      # a session start must not wait for it
        blocks.append(quietly(status_day_block, project_dir()))
    if not private:                    # a family that moved to a newer version: shown once
        blocks.append(quietly(model_news_block))
    blocks.append(quietly(local_status_block, project_dir()))
    blocks.append(quietly(private_status_block, project_dir()))
    blocks.append(restrictions_block(data))
    blocks.append(profiles_block(project_dir()))
    has_state = (project_dir() / state_dir_name()).exists()
    metas = [m for m in all_metas() if result_status(m) not in TERMINAL] if has_state else []
    if metas:
        tasks = status_block("Open manual tasks (pooled and handed out; board %s/MANUAL.md)" % state_dir_name())
        for m in metas:
            status_raw(tasks, handoff_line(m))
        blocks.append(tasks)
    if not brief and has_state:        # a read-only command must not create the state folder in a folder it never used
        events = check_events(mark=False)
        if events:
            unreported = status_block("Unreported events")
            for ev in events:
                status_raw(unreported, ev.splitlines()[0])
            blocks.append(unreported)
    return [b for b in blocks if b]


def cmd_status(a):
    """orch status [--brief] | set FIELD=on|off … | settings [--json]"""
    action = getattr(a, "action", None)
    if action == "set":
        return cmd_status_set(a.pairs)
    if action == "settings":
        return cmd_status_settings(a.json)
    print(status_text(status_blocks(a.brief), brief=a.brief))
    return 0


def orch_path_hint(home=None):
    """The doctor hint for an `orch` that is not on PATH: the launchers may exist already, with their folder off PATH."""
    bindir = Path(home or Path.home()) / ".local" / "bin"
    if (bindir / ("orch.cmd" if IS_WINDOWS else "orch")).exists():
        return ("the launcher exists in ~/.local/bin, but that folder is not on PATH: add it, then open a new terminal "
                "(README: If orch isn't found)")
    if IS_WINDOWS:
        return "bash install.sh (creates the orch and orch.cmd launchers in ~/.local/bin)"
    return "ln -s %s ~/.local/bin/orch" % Path(__file__).resolve()


def launcher_python_warning(home=None):
    """The doctor warning for the Git Bash launcher in ~/.local/bin/orch: a bare interpreter command that resolves to
    the Microsoft Store alias, or an interpreter path that is gone, makes every `orch` call slower (about 0.2 s a
    start) or impossible; re-running install.sh records the current interpreter. None on POSIX (a symlink), when the
    launcher is missing and when it is fine."""
    try:
        path = Path(home or Path.home()) / ".local" / "bin" / "orch"
        if path.is_symlink():
            return None                 # POSIX install: a symlink to bin/orch, no interpreter named
        with path.open(encoding="utf-8", errors="replace") as f:
            if f.readline().strip() != "#!/bin/sh":
                return None
            match = None
            for line in f:
                match = re.match(r"\s*exec\s+(?:\"([^\"]+)\"|'([^']+)'|(\S+))", line)
                if match:
                    break
    except (OSError, RuntimeError):
        return None
    if not match:
        return None
    exe = match.group(1) or match.group(2) or match.group(3)
    if "/" not in exe and "\\" not in exe:      # the launcher of an older install: the bare command name
        import shutil
        resolved = shutil.which(exe)
        if resolved and "windowsapps" in resolved.replace("\\", "/").lower():
            return ("runs the Microsoft Store alias %s (%s): every orch call pays about 0.2 s more; re-run "
                    "`bash install.sh` to record the real interpreter" % (exe, resolved))
        return None
    if not Path(exe).exists():
        return ("records %s, which does not exist: orch does not start; re-run `bash install.sh` to record the "
                "current interpreter" % exe)
    return None


def old_state_folders():
    """Paths still stored under an older folder name: the current project's and the personal one (not when ORCH_HOME
    decides the home — nothing to move then). Hooks and the status line never mention them: only `orch doctor`."""
    found = []
    proj = project_dir()
    if not (proj / STATE_DIR_NAME).exists():
        found += [proj / n for n in LEGACY_STATE_DIR_NAMES if (proj / n).exists()]
    home = Path.home()
    if not os.environ.get("ORCH_HOME") and not (home / STATE_DIR_NAME).exists():
        found += [home / n for n in LEGACY_STATE_DIR_NAMES if (home / n).exists()]
    return found


def cmd_doctor(a):
    import shutil
    import subprocess
    ok = True

    def row(name, good, info, optional=False):
        nonlocal ok
        ok = ok and (good or optional)
        print("%s %-22s %s" % ("✔" if good else "·" if optional else "✘", name, info))

    row("platform", True, platform_name())
    row("python", sys.version_info >= (3, 8), sys.version.split()[0])
    row("git", bool(shutil.which("git")), shutil.which("git") or "not found")
    if IS_WINDOWS:
        bash = find_bash()
        row("bash (shell adapters)", bool(bash), bash or "needed only for shell adapters: Git for Windows", optional=True)
    cx, note = find_codex()
    row("Codex CLI", bool(cx), (cx + note) if cx else "optional: npm i -g @openai/codex && codex login (or ORCH_CODEX_BIN)",
        optional=True)
    if cx:
        try:
            r = subprocess.run(exe_command(cx) + ["login", "status"], capture_output=True, text=True, timeout=20,
                               stdin=subprocess.DEVNULL)
            row("Codex login", r.returncode == 0, (r.stdout or r.stderr).strip().splitlines()[0] if (r.stdout or r.stderr).strip() else "?")
        except Exception as ex:
            row("Codex login", False, str(ex))
    cl = os.environ.get("ORCH_CLAUDE_BIN") or shutil.which("claude")
    row("Claude CLI (headless)", bool(cl), cl or "needed for the DeepSeek and Claude executors and orch launch",
        optional=True)
    made = agent_sdk_python() is not None            # the environment exists: a failing probe is then a real problem
    sdk = agent_sdk_version() if made else None
    row("Agent SDK (claude-sdk)", bool(sdk),
        ("claude-agent-sdk %s · Python %s" % (sdk[1], sdk[0])) if sdk else
        ("%s does not load claude-agent-sdk: orch agent-sdk install" % AGENT_SDK_VENV) if made else
        "optional, for a Claude plan's API credits: orch agent-sdk install", optional=not made)
    found = local_binaries()                         # the local lane's servers: found or not, never started or asked
    for key, name, info in (("ollama", "Ollama (local lane)", "optional: a model on this machine (orch guide local)"),
                            ("lmstudio", "LM Studio lms (local)", "optional: LM Studio's command (orch guide local)")):
        row(name, bool(found.get(key)), found.get(key) or info, optional=True)
    if os.environ.get("ORCH_LEAD"):
        row("lead", True, "%s · %s %s" % (scope_name(os.environ["ORCH_LEAD"]),
                                          display_name(os.environ.get("ORCH_LEAD_MODEL")) or "?", lead_via_text()))
    src = key_origin("DEEPSEEK_API_KEY")
    row("DEEPSEEK_API_KEY", bool(src), ("set: " + src) if src else "missing — " + key_line_hint("DEEPSEEK_API_KEY"),
        optional=True)
    if not IS_WINDOWS:                 # Windows has no mode bits; WSL is Linux and is checked
        try:
            mode = SECRETS_FILE.stat().st_mode & 0o777
        except FileNotFoundError:
            pass                       # no secrets.env: nothing to check
        except OSError as ex:
            print("⚠ %-22s cannot read its permissions: %s" % ("secrets.env", ex))
        else:
            if mode & 0o077:
                print("⚠ %-22s %s can be read or written by group or others (%04o): run chmod 600 %s"
                      % ("secrets.env", SECRETS_FILE, mode, SECRETS_FILE))
            else:
                row("secrets.env mode", True, "%04o" % mode)
    proj_keys = project_keys_file()
    if proj_keys and proj_keys.exists():    # the project's own secrets file: its mode, whether git publishes it
        if not IS_WINDOWS:
            try:
                mode = proj_keys.stat().st_mode & 0o777
            except OSError as ex:
                print("⚠ %-22s cannot read its permissions: %s" % ("project secrets.env", ex))
            else:
                if mode & 0o077:
                    print("⚠ %-22s %s can be read or written by group or others (%04o): run chmod 600 %s"
                          % ("project secrets.env", proj_keys, mode, proj_keys))
                else:
                    row("project secrets.env mode", True, "%04o" % mode)
        check = git(["check-ignore", "-q", str(proj_keys)], proj_keys.parent.parent)   # the main tree
        if check is not None and check.returncode in (0, 1):
            if check.returncode == 0:
                row("project secrets.env", True, "ignored by git")
            else:
                print("⚠ project secrets.env %s is not ignored by git: a commit would publish it — add it to "
                      ".gitignore or .git/info/exclude" % proj_keys)
    data, err = load_profiles()
    if err:
        row("profiles", False, err)
    elif PROFILES_FILE.exists():
        row("profiles", True, str(PROFILES_FILE))
        for provider in sorted(data["providers"]):
            for name, d in provider_section(data, provider)[1].items():
                d = d if isinstance(d, dict) else {}
                if d.get("key"):
                    src = key_origin(d["key"])
                    row("%s@%s key" % (display_name(provider), name), bool(src), ("%s set: %s" % (d["key"], src)) if src else
                        "missing — " + key_line_hint(d["key"]), optional=True)
                if provider == "codex" and d.get("home") and not d.get("key") and cx:
                    home = local_path(str(d["home"]))
                    try:
                        r = subprocess.run(exe_command(cx) + ["login", "status"], capture_output=True, text=True,
                                           timeout=20, stdin=subprocess.DEVNULL,
                                           env=dict(os.environ, CODEX_HOME=home))
                        info = ((r.stdout or r.stderr).strip().splitlines() or ["?"])[0]
                        row("Codex@%s login" % name, r.returncode == 0, info if r.returncode == 0 else
                            "%s — %s" % (info, login_hint(home)), optional=True)
                    except Exception as ex:
                        row("Codex@%s login" % name, False, str(ex), optional=True)
    row("orch on PATH", bool(shutil.which("orch")), shutil.which("orch") or orch_path_hint())
    note = launcher_python_warning()
    if note:
        print("⚠ %-22s %s" % ("orch launcher", note))
    row("registry", registry_path().exists(), str(registry_path()))
    note = registry_stale_note()
    if note:
        print("⚠ %-22s %s" % ("registry copy", note))
    row("adapters", True, ", ".join(sorted({p.name for b in (ORCH_HOME / "adapters", PLUGIN_ROOT / "adapters")
                                             if b.exists() for p in b.iterdir()
                                             if p.is_file() and not p.name.startswith(("_", "."))})) or "none")
    clip = next((c for c in ("clip.exe", "wl-copy", "xclip", "pbcopy") if shutil.which(c)), None)
    row("clipboard (optional)", True, clip or "none — copy the paste line by hand")
    for p in old_state_folders():
        print("⚠ %-22s %s is still under the name %s: orch migrate moves it (orch migrate --all --home for everything)"
              % ("old folder name", p, p.name))
    return 0 if ok else 1


