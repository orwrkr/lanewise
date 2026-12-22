# ───────────────────────── status / doctor ─────────────────────────

def cmd_status(a):
    killed = sweep_orphan_runs()       # first: the spend figures below must count what a killed run spent
    if not a.brief:                    # the SessionStart hook (brief) starts a detached fetch instead of waiting for one
        balance_refresh_stale(project_dir())
    data = load_avail()
    lines = [lead_line()] if lead_line() else []
    if killed:
        lines.append("Logged %d run%s killed together with orch run (status KILLED): %s" % (
            len(killed), "" if len(killed) == 1 else "s",
            ", ".join("%s $%.2f" % (rid, cost) for rid, cost in killed[:3]) + (" …" if len(killed) > 3 else "")))
    if a.brief:
        line = "Lanewise: executor registry — %s" % registry_path()
        note = registry_stale_note()
        if note:
            line += " · " + note
        lines.append(line)
    mode, budget = claude_budget()
    if mode != "api":                  # the offers on the limits show without current numbers too
        budget = promo_line("claude", budget)
    if budget:
        lines.append(budget)
    lines += quietly(credits_status_lines, project_dir()) or []     # informational: never costs the rest
    lines += quietly(both_surplus_lines, project_dir()) or []
    _, codex = codex_budget()
    if codex or codex_reserve() is not None:     # None: Codex is off here or bills to a key
        codex = promo_line("codex", codex)
    if codex:
        lines.append(codex)
    spend = spend_status_part(project_dir())
    if spend:
        lines.append(spend)
    lines += balance_status_lines(project_dir())
    local = quietly(local_status_line, project_dir())
    if local:
        lines.append(local)
    private = quietly(private_status_line, project_dir())
    if private:
        lines.append(private)
    if data["entries"]:
        lines.append("Availability restrictions:")
        lines += ["  " + describe_entry(k, e) for k, e in sorted(data["entries"].items())]
    else:
        lines.append("No availability restrictions — every executor in the registry is available.")
    if PROFILES_FILE.exists():
        where = project_dir()
        lines.append("Executor profiles for %s (orch profile show):" % canon_path(project_root(where)))
        lines += profile_lines(where, budget=False)
    has_state = (project_dir() / state_dir_name()).exists()
    metas = [m for m in all_metas() if result_status(m) not in TERMINAL] if has_state else []
    if metas:
        lines.append("Open manual tasks (pooled and handed out; board %s/MANUAL.md):" % state_dir_name())
        lines += ["  " + handoff_line(m) for m in metas]
    if not a.brief and has_state:       # a read-only command must not create the state folder in a folder it never used
        events = check_events(mark=False)
        if events:
            lines.append("Unreported events:")
            lines += ["  " + ev.splitlines()[0] for ev in events]
    print("\n".join(lines))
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


