# ───────────────────────── a non-Claude lead (orch launch) ─────────────────────────

SECRET_VAR_RE = re.compile(r"KEY|TOKEN|SECRET|PASSWORD", re.I)


def masked(name, value):
    return (value[:4] + "…" + value[-2:] if len(value) > 10 else "…") if SECRET_VAR_RE.search(name) else value


def redacted(text, values):
    """`text` with each of `values` (the keys orch handed an adapter) replaced by "…", whole: no part is kept."""
    for value in values:
        if value:
            text = text.replace(value, "…")
    return text


LEAD_VIA_DETECTED = "detected"
# The variables an override sets for a session started by hand: they are the lead's, not an executor's.
LEAD_OVERRIDE_VARS = ("ANTHROPIC_BASE_URL", "ANTHROPIC_AUTH_TOKEN", "ANTHROPIC_API_KEY", "ANTHROPIC_MODEL",
                      "ANTHROPIC_SMALL_FAST_MODEL", "ANTHROPIC_DEFAULT_OPUS_MODEL",
                      "ANTHROPIC_DEFAULT_SONNET_MODEL", "ANTHROPIC_DEFAULT_HAIKU_MODEL",
                      "CLAUDE_CODE_SUBAGENT_MODEL")


def lead_via_text():
    """'(orch launch)' or '(detected: ANTHROPIC_BASE_URL)' for the Lead line and the doctor's row."""
    return "(detected: ANTHROPIC_BASE_URL)" if os.environ.get("ORCH_LEAD_VIA") == LEAD_VIA_DETECTED else "(orch launch)"


def private_lead():
    """This session is a private one (`orch launch local`): its lead is a model on this machine, and nothing of it may
    reach a cloud model or a manual agent."""
    return bool(os.environ.get("ORCH_LEAD")) and os.environ.get("ORCH_LEAD_PRIVATE") == "1"


PRIVATE_LEAD_WHY = "this session is private (orch launch local): what it holds may not leave this machine"
# What a private session's records outside ~/.lanewise/lead say in place of a title, a task or a description: they keep
# numbers, times and classes only
PRIVATE_SESSION_LABEL = "private session"


def private_lead_refusal(what):
    """The PRIVATE_LEAD line for a lane this session may not use, or None outside a private session."""
    if not private_lead():
        return None
    return "PRIVATE_LEAD %s — %s, so only the local lane runs here: orch run local." % (what, PRIVATE_LEAD_WHY)


def normalize_endpoint(url):
    """scheme://host[:port][/path] with a lowercase host and no trailing slash; None when it is not an http(s) URL."""
    from urllib.parse import urlsplit
    try:
        p = urlsplit(str(url or "").strip())
        scheme = p.scheme.lower()
        port = p.port
    except ValueError:
        return None
    if scheme not in ("http", "https") or not p.hostname:
        return None
    host = p.hostname.lower()
    if port is not None and (scheme, port) not in (("http", 80), ("https", 443)):
        host += ":%d" % port
    return "%s://%s%s" % (scheme, host, p.path.rstrip("/"))


def lead_endpoints():
    """{normalised endpoint: provider} of the adapters that can lead a session (`# orch-launch: env` and
    `# orch-endpoint:`). The adapter's own `base_url` variable (ORCH_DEEPSEEK_BASE_URL) is accepted too."""
    out = {}
    seen = set()
    for base in (ORCH_HOME / "adapters", PLUGIN_ROOT / "adapters"):
        try:
            adapters = sorted(base.iterdir())
        except OSError:
            continue
        for adapter in adapters:
            name = adapter.name.lower()
            try:
                is_file = adapter.is_file()
            except OSError:
                is_file = False
            if not is_file or name.startswith(("_", ".")) or name in seen:
                continue
            seen.add(name)                     # a user adapter replaces the built-in one, launch support included
            directives = adapter_directives(adapter_head(adapter))
            if directives.get("launch") != "env":
                continue
            urls = [directives.get("endpoint")]
            override = profile_env_map(directives).get("base_url")
            if override:
                urls.append(os.environ.get(override))
            for url in urls:
                key = normalize_endpoint(url)
                if key:
                    out.setdefault(key, name)
    return out


def lead_token():
    return (os.environ.get("ANTHROPIC_AUTH_TOKEN") or os.environ.get("ANTHROPIC_API_KEY") or "").strip()


def detect_lead_label(provider, token):
    """(label, matched) for the provider an endpoint belongs to: the profile whose key is the token (preferring the
    one this project resolves to), else the bare provider. `matched` is False only when the token is none of the
    profile keys and not the provider's default key variable. The token is never stored or printed."""
    data, err = load_profiles()
    if err:
        return provider, False
    sec, profs = provider_section(data, provider)
    stored = None

    def secret(var):
        nonlocal stored
        val = os.environ.get(str(var))
        if val:
            return val.strip()
        if stored is None:
            stored = load_secrets()
        return (stored.get(str(var)) or "").strip()

    matches = []
    if token:
        for name in sorted(profs):
            d = profs.get(name)
            var = d.get("key") if isinstance(d, dict) else None
            if var and secret(var) == token:
                matches.append(provider + "@" + name)
    if matches:
        try:
            resolved = resolve_profile(provider, project_dir(), follow=False).label
        except Exception:
            resolved = None
        if resolved in matches:
            return resolved, True
        default = str(sec.get("default")).lower() if sec.get("default") else None
        preferred = provider + "@" + default if default else None
        return (preferred if preferred in matches else matches[0]), True
    adapter = find_adapter(provider)
    default_vars = adapter_directives(adapter_head(adapter)).get("secrets", "").split() if adapter else []
    if token and any(secret(v) == token for v in default_vars):
        return provider, True
    return provider, False


def detect_lead():
    """A Claude Code session started by hand with its own ANTHROPIC_BASE_URL override is a non-Claude lead when the
    endpoint is one an adapter declares (`# orch-endpoint:`). Sets the variables `orch launch` sets, so every reader
    of ORCH_LEAD treats the session alike. Never prints, never raises: an error leaves it a Claude session."""
    try:
        if os.environ.get("ORCH_LEAD") or os.environ.get("ORCH_WORKER"):
            return None
        base = os.environ.get("ANTHROPIC_BASE_URL")
        if not base or not base.strip():
            return None                    # the common path: no file is read
        provider = lead_endpoints().get(normalize_endpoint(base))
        if not provider:
            return None                    # Anthropic itself, a corporate gateway or another proxy is no lead
        label, matched = detect_lead_label(provider, lead_token())
        os.environ.update({
            "ORCH_LEAD": label,
            "ORCH_LEAD_MODEL": os.environ.get("ANTHROPIC_MODEL") or "",
            "ORCH_LEAD_ENV": ",".join(sorted(v for v in LEAD_OVERRIDE_VARS if os.environ.get(v))),
            "ORCH_LEAD_VIA": LEAD_VIA_DETECTED,
        })
        if not matched:
            os.environ["ORCH_LEAD_KEY"] = "none"
        return label
    except Exception:
        return None


def lead_block():
    """The 'Lead: DeepSeek@work · DeepSeek V4 Pro …' block for status / SessionStart, or None in a Claude-led
    session."""
    lead = os.environ.get("ORCH_LEAD")
    if not lead:
        return None
    if private_lead():
        block = status_block("Lead: %s · %s (orch launch) — private" % (
            scope_name(lead), display_name(os.environ.get("ORCH_LEAD_MODEL")) or "?"))
        status_row(block, "you are", "a model on this machine (%s), not Claude; the orch-* subagents are denied "
                                     "(they would run on the local model anyway)"
                   % (os.environ.get("ANTHROPIC_BASE_URL") or "?"))
        status_row(block, "private", "nothing of this session leaves the machine: only orch run local; no other lane, "
                                     "manual task, web tool, MCP server or Telegram")
        status_advice(block, "Read `orch guide lead` (Local lead) before planning.")
        return block
    try:
        claude = resolve_profile("claude", project_dir())
        lane = "off (%s)" % claude.source if claude.name == "off" else "only as an executor: orch run claude"
    except ProfileError as ex:
        lane = "unknown (%s)" % ex
    block = status_block("Lead: %s · %s %s" % (
        scope_name(lead), display_name(os.environ.get("ORCH_LEAD_MODEL")) or "?", lead_via_text()))
    status_row(block, "you are", "not Claude; orch-* subagents run on this model too")
    status_row(block, "Claude", lane)
    if os.environ.get("ORCH_LEAD_KEY") == "none":
        status_row(block, "token", "none of your profiles' keys, so this session's spend is not under a profile's "
                                   "limit")
    status_advice(block, "Read `orch guide lead` before planning.")
    return block


def detected_lead_spend_line():
    """The line `spend_lead_start` gives for a detected lead: its session has already started, so it is a warning,
    never a refusal. None in a launched or Claude-led session, or when there is nothing to say."""
    lead = (os.environ.get("ORCH_LEAD") or "").strip().lower()
    if not lead or os.environ.get("ORCH_LEAD_VIA") != LEAD_VIA_DETECTED:
        return None
    provider, _, name = lead.partition("@")
    scope = lead if name else provider
    return spend_lead_start(scope, project_dir())[1] if scope else None


# The window opened by `orch launch --window` is not part of this session: besides the session's CLAUDE* variables
# (KEEP_CLAUDE_VARS apart) these describe the old terminal or the project, and the new one works them out itself.
WINDOW_DROP = ("CLAUDECODE", "AI_AGENT", "ORCH_PROJECT_DIR", "TERM", "COLORTERM", "TERM_PROGRAM",
               "TERM_PROGRAM_VERSION", "WT_SESSION", "WT_PROFILE_ID")
# What a terminal that does not inherit this environment is given on its command line, with the ORCH_* settings.
WINDOW_PASS = ("PATH", "CLAUDE_CONFIG_DIR", "API_TIMEOUT_MS")


def window_env():
    """This environment without the session's own variables and a non-Claude lead's endpoint, token and marks."""
    lead = lead_vars()
    return {k: v for k, v in os.environ.items()
            if k in KEEP_CLAUDE_VARS or not (k in lead or k in WINDOW_DROP or k.startswith(("CLAUDE_", "ORCH_LEAD")))}


def window_pass_env():
    """['NAME=value'] for such a terminal: what makes the launch there resolve as it did here, never a key or token."""
    env = window_env()
    names = [k for k in WINDOW_PASS if env.get(k)]
    names += sorted(k for k in env if k.startswith("ORCH_") and env[k] and not SECRET_VAR_RE.search(k))
    return ["%s=%s" % (k, env[k]) for k in names]


def shell_only_keys(names):
    """Key variables whose value is in this environment but not, or not the same, in secrets.env: a terminal that does
    not inherit the environment would find no key there, or another one."""
    stored = load_secrets()
    return [n for n in names if os.environ.get(n) and stored.get(n) != os.environ[n]]


def window_launch_args(a):
    """The `orch launch` the new window runs: the same options, with --hold in place of --window."""
    args = [sys.executable, str(Path(__file__).resolve()), "launch", a.provider.lower(), "--hold"]
    for flag, value in (("--profile", a.profile), ("--model", a.model)):
        if value:
            args += [flag, value]
    for spec in a.use or []:
        args += ["--use", spec]
    args += ["--no-claude"] if a.no_claude else []
    args += ["--force"] if a.force else []
    return args + (["--"] + list(a.claude_args) if a.claude_args else [])


def window_command(args, where):
    """(command that opens a terminal window running `args` in `where`, extra Popen options, whether the window
    inherits the environment). ORCH_TERMINAL — a command the launch is appended to (`x-terminal-emulator -e`) — wins
    over the platform's own terminal. None when this machine offers none."""
    import shlex
    import shutil
    custom = (os.environ.get("ORCH_TERMINAL") or "").strip()
    if custom:
        parts = [p.strip('"') for p in shlex.split(custom, posix=not IS_WINDOWS)]
        return exe_command(parts[0]) + parts[1:] + args, {}, True
    if IS_WINDOWS:
        return args, {"creationflags": 0x00000010}, True         # CREATE_NEW_CONSOLE: the user's default terminal
    plain = ["env"] + window_pass_env() + args
    distro = os.environ.get("WSL_DISTRO_NAME")
    if distro and shutil.which("wt.exe"):
        inner = ["wsl.exe", "-d", distro, "--cd", str(where), "--exec"] + plain
        # wt reads an unescaped ; as the end of a command
        return [shutil.which("wt.exe"), "-w", "new"] + [x.replace(";", "\\;") for x in inner], {}, False
    if sys.platform == "darwin" and shutil.which("osascript"):
        line = "cd %s && %s" % (shlex.quote(str(where)), " ".join(shlex.quote(x) for x in plain))
        script = line.replace("\\", "\\\\").replace('"', '\\"')
        return ["osascript", "-e", 'tell application "Terminal" to do script "%s"' % script,
                "-e", 'tell application "Terminal" to activate'], {}, False
    if (os.environ.get("DISPLAY") or os.environ.get("WAYLAND_DISPLAY")) and shutil.which("x-terminal-emulator"):
        return ["x-terminal-emulator", "-e"] + plain, {}, True
    return None


def open_window(found, where, label):
    """Start the terminal and return at once: the window belongs to the operator, not to this session."""
    import subprocess
    cmd, options, _ = found
    if not IS_WINDOWS:
        options = dict(options, start_new_session=True)
    if not options.get("creationflags"):       # a new console brings its own stdio
        options.update(stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    try:
        proc = subprocess.Popen(cmd, cwd=str(where), env=window_env(), close_fds=True, **options)
        rc = proc.wait(timeout=2)              # a terminal that could not start says so at once
    except subprocess.TimeoutExpired:
        rc = 0
    except OSError as ex:
        raise SystemExit("orch: cannot open a terminal window: %s" % ex)
    if rc:
        raise SystemExit("orch: the terminal exited with code %s: %s" % (rc, cmd[0]))
    print("Opened a terminal window in %s: %s leads there." % (canon_path(where), scope_name(label)))
    return 0


def launch_held(a):
    """`--hold`, what --window runs: on a failure the window stays open until Enter, so the reason can be read."""
    try:
        rc = start_lead(a)
    except SystemExit as ex:
        if ex.code and not isinstance(ex.code, int):
            print(ex.code)
        rc = ex.code if isinstance(ex.code, int) else 1 if ex.code else 0
    if rc:
        try:
            input("\norch launch ended with code %s. Press Enter to close this window. " % rc)
        except (EOFError, KeyboardInterrupt):
            pass
    return rc


def cmd_launch(a):
    return launch_held(a) if a.hold else start_lead(a)


def start_lead(a):
    """Start an interactive Claude Code session whose every model request goes to another provider (the lead)."""
    import shutil
    import subprocess
    if os.environ.get("ORCH_WORKER"):
        raise SystemExit("orch: you are an executor (ORCH_WORKER=%s) — an executor does not start lead sessions"
                         % os.environ["ORCH_WORKER"])
    if os.environ.get("CLAUDECODE") and not (a.dry_run or a.window):
        raise SystemExit("orch: run `orch launch` from a terminal, not inside a Claude Code session; --window opens "
                         "one in this project")
    provider = a.provider.lower()
    adapter = find_adapter(provider)
    if adapter is None:
        raise SystemExit("orch: no adapter for %r (looked in %s/adapters and %s/adapters)" % (provider, ORCH_HOME,
                                                                                            PLUGIN_ROOT))
    head = adapter_head(adapter)
    directives = adapter_directives(head)
    if directives.get("launch") != "env":
        raise SystemExit("orch: %s cannot lead a session (its adapter declares no `# orch-launch: env`)" % provider)
    private = directives.get("billing") == "local"         # a model on this machine leads a private session
    refusal = None if private else private_lead_refusal("orch launch %s" % provider)
    if refusal:
        print(refusal)
        return EXIT_QUOTA
    choices = [c.strip().lower() for c in os.environ.get("ORCH_PROFILES", "").split(",") if c.strip()]
    for spec in a.use or []:
        if not re.fullmatch(r"[a-z0-9_.-]+=[a-z0-9_.-]+", spec.strip().lower()):
            raise SystemExit("orch: --use expects PROVIDER=PROFILE (e.g. codex=alt), got %r" % spec)
        choices.append(spec.strip().lower())
    if a.no_claude:
        choices.append("claude=off")
    selected = session_profiles(",".join(choices))
    cwd = project_dir()
    try:
        prof = resolve_profile(provider, cwd, a.profile, choices=selected)
        if prof.name == "off":
            raise SystemExit("orch: PROFILE_OFF %s — off for %s (%s); choose one: orch launch %s --profile <name>"
                             % (provider, canon_path(project_root(cwd)), prof.source, provider))
        allow = prof.data.get("models") or None
        model, _, notes, denied = profile_limits(prof, resolve_cached(provider, prof.label, a.model, allow, prof=prof),
                                                 None, "write")
        model = resolve_cached(provider, prof.label, model, allow, prof=prof)  # a family (deepseek-pro): its newest stored
        if denied:
            raise SystemExit("orch: PROFILE_DENIED %s — %s (%s)" % (prof.label, denied, prof.source))
        declared = directives.get("secrets", "").split()
        secret_env, remaining = profile_secret(prof, declared, cwd)
        secret_names = fallback_secret_names(directives, remaining)
    except ProfileError as ex:
        raise SystemExit("orch: PROFILE_ERROR %s — %s" % (provider, ex))
    key = prof.label + ("/" + model if model else "")
    ok, e, k = availability(key)
    if not ok and not a.force:
        raise SystemExit("orch: %s %s — %s (orch quota show; --force starts anyway)"
                         % (availability_status(e), k, describe_entry(k, e)))
    scope = profile_api_scope(prof, provider, cwd)
    if scope:
        allowed, line = spend_lead_start(scope, cwd)
        if line:
            print(line)
        if not allowed:                                    # --force does not bypass a spend limit
            raise SystemExit("orch: %s" % line)

    claude = os.environ.get("ORCH_CLAUDE_BIN") or shutil.which("claude")
    if not claude:                               # before the adapter, which may load a model for the session
        raise SystemExit("orch: claude CLI not found (or set ORCH_CLAUDE_BIN)")
    handed = sorted(set(secret_names) | set(secret_env))   # the key variables the adapter gets: never printed
    env = dict(os.environ)                       # the adapter computes the lead's environment from this one
    stored = load_secrets() if secret_names else {}
    for name in secret_names:
        if name in stored and not env.get(name):
            env[name] = stored[name]
    env.update(profile_env(prof, directives))
    env.update(secret_env)
    env.update({"ORCH_MODEL": model or "", "ORCH_PROFILE": prof.name if prof.explicit else "",
                "ORCH_HOME": str(ORCH_HOME)})
    built = None                                 # a private lead's rules, built in its folder for the adapter
    try:
        if private:
            files, built = private_lead_files(cwd)
            env.update(files)
            env["ORCH_LEAD_LABEL"] = prof.label          # the adapter pins it in the session's settings
            env["ORCH_LAUNCH_PID"] = str(os.getpid())   # the process that holds the session (and the model it loads)
            # a dry run, or the check before a window, loads and writes nothing: the window's own launch does
            env.update({"ORCH_LAUNCH_CHECK_ONLY": "1" if a.dry_run or a.window else "", "ORCH_TIMEOUT": "600"})
        r = subprocess.run(adapter_command(adapter, head) + ["--launch-env"], env=env, stdin=subprocess.DEVNULL,
                           stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=660 if private else 60)
    except (OSError, subprocess.TimeoutExpired) as ex:
        raise SystemExit("orch: %s --launch-env failed: %s" % (adapter, ex))
    finally:
        if built:
            private_lead_files_done(*built)
    spec = launch_spec(r.stdout) if r.returncode == 0 else None
    # the model a launch loaded for the session: released after the session, and also when the session never starts
    # (read before anything else can fail: the adapter has handed it over and no longer notes it)
    release = spec.get("release") if private and isinstance(spec, dict) and isinstance(spec.get("release"), dict) \
        else None
    hung_up = []                                 # a signal ended the launcher: its terminal may be gone
    running = {}                                 # the session's process, for the release after a signal
    try:
        if not isinstance(spec, dict) or not isinstance(spec.get("set"), dict):
            print(redacted((r.stdout + r.stderr).decode("utf-8", "replace").rstrip(), [env.get(n) for n in handed]))
            if r.returncode == 0:
                print("orch: %s --launch-env printed no launch spec%s" % (
                    adapter, ": a model it loaded may still be loaded (orch local scan shows it)" if private else ""))
            return r.returncode or 1
        said = redacted(r.stderr.decode("utf-8", "replace").rstrip(), [env.get(n) for n in handed])
        if said:                                     # what the adapter checked and loaded
            print(said)

        unset = set(spec.get("unset") or [])
        # a terminal that is itself a detected lead must not mark the launched session as detected
        lead = {k: v for k, v in os.environ.items() if k not in unset and k not in ("ORCH_LEAD_VIA", "ORCH_LEAD_KEY")}
        lead.update({k: str(v) for k, v in spec["set"].items()})
        # a key is named, not printed: orch fills it from the environment it gave the adapter
        named = spec.get("secrets") or {}
        if not isinstance(named, dict):
            raise SystemExit("orch: %s --launch-env: secrets must be an object" % adapter)
        filled = {}
        for var, name in named.items():
            if not isinstance(var, str) or not isinstance(name, str) or not VAR_RE.fullmatch(var):
                raise SystemExit("orch: %s --launch-env: bad secrets entry %r: %r" % (adapter, var, name))
            if not env.get(name):
                raise SystemExit("orch: %s --launch-env names %s for %s, but it is not set" % (adapter, name, var))
            filled[var] = str(env[name])
        lead.update(filled)
        if choices:
            lead["ORCH_PROFILES"] = ",".join(choices)
        lead.pop("ORCH_LEAD_PRIVATE", None)
        if private:                                  # no key of any provider either: the session's tools could read it
            keys = (set(load_secrets(cwd)) | profile_key_vars() | set(WORKER_LEAK_VARS)) - set(spec["set"]) - \
                set(filled)
            unset |= {k for k in keys if k in lead}
            lead = {k: v for k, v in lead.items() if k not in keys}
            lead["ORCH_LEAD_PRIVATE"] = "1"
        lead.update({"ORCH_LEAD": prof.label, "ORCH_LEAD_MODEL": str(spec.get("model") or model or ""),
                     "ORCH_LEAD_ENV": ",".join(sorted(set(spec["set"]) | set(filled)))})
        cmd = exe_command(claude) + [str(x) for x in spec.get("args") or []] + list(a.claude_args or [])
        session = "the new window's session" if a.window else "this session"
        if private:
            print("Lead: %s · %s — a private session: every model request of %s goes to %s, on this machine"
                  % (scope_name(prof.label), lead["ORCH_LEAD_MODEL"], session, spec.get("endpoint") or provider))
            print("Claude: none — no Claude or cloud model; the orch-* subagents are denied (they would run on the "
                  "local model anyway); orch run takes the local lane only, orch handoff hands out nothing")
            print("Off for %s: web tools, MCP servers, Telegram, balance checks, Claude Code's own traffic (a closed "
                  "proxy for all but loopback) and every key variable" % session)
        else:
            try:
                claude_off = resolve_profile("claude", cwd, choices=selected).name == "off"
            except ProfileError as ex:
                raise SystemExit("orch: PROFILE_ERROR claude — %s" % ex)
            print("Lead: %s · %s (background calls: %s) — every model request of %s goes to %s"
                  % (scope_name(prof.label), display_name(lead["ORCH_LEAD_MODEL"]),
                     display_name(spec.get("fast_model")) or "?", session,
                     display_name(spec.get("endpoint") or provider)))
            print("Claude: %s" % ("off — no Claude model is used in %s" % session if claude_off else
                                  "only as an executor (orch run claude, on your Claude login)"))
        for n in notes:
            print("profile %s: %s" % (scope_name(prof.label), n))
        if unset:
            print("Dropped for %s: %s" % (session, ", ".join(sorted(unset))))
        args = window_launch_args(a)
        window = window_command(args, cwd) if a.window else None
        if a.dry_run:
            if a.window:
                print("Window: %s" % (" ".join(window[0]) if window else "none — no terminal to open here"))
            print("Command: %s" % " ".join(cmd))
            if private:
                print("  (its --settings and --append-system-prompt-file files are written at launch, once every check "
                      "has passed: a dry run writes neither)")
            for name in sorted(n for n in lead if os.environ.get(n) != lead[n]):
                print("  %s=%s" % (name, masked(name, lead[name])))
            return 0
        sys.stdout.flush()
        if a.window and not window:                     # POSIX only: Windows always has a console to open
            import shlex
            raise SystemExit("orch: no terminal to open here (set ORCH_TERMINAL, e.g. 'x-terminal-emulator -e'). In a "
                             "terminal outside any Claude Code session: cd %s && orch %s" % (
                                 shlex.quote(str(cwd)), " ".join(shlex.quote(x) for x in args[2:4] + args[5:])))
        if window:
            missing = [] if window[2] else shell_only_keys(([str(prof.data["key"])] if secret_env else []) +
                                                           secret_names)
            if missing:
                raise SystemExit("orch: %s is set in this shell only, and the new terminal does not inherit it: %s, "
                                 "or set ORCH_TERMINAL" % (", ".join(missing), key_line_hint(missing[0])))
            return open_window(window, cwd, prof.label)
        try:
            if not IS_WINDOWS and not a.hold and not release:
                os.execve(cmd[0], cmd, lead)            # the session replaces orch
            if not IS_WINDOWS and release:
                release_on_signal(hung_up)
            proc = running["proc"] = subprocess.Popen(cmd, env=lead)
        except OSError as ex:
            raise SystemExit("orch: cannot start %s: %s" % (cmd[0], ex))
        while True:
            try:
                rc = proc.wait()
                break
            except KeyboardInterrupt:                   # Ctrl+C belongs to Claude Code, not to its launcher
                continue
        return rc
    finally:
        if release:
            quiet = subprocess.DEVNULL if hung_up else None     # a closed terminal: nothing to print to
            if not IS_WINDOWS:
                import signal
                for name in ("SIGHUP", "SIGTERM"):              # a second signal does not cut the release short
                    signal.signal(getattr(signal, name), signal.SIG_IGN)
            if hung_up and running.get("proc") is not None:
                end_session(running["proc"], hung_up[0])     # the model is not unloaded from under a live session
            try:
                subprocess.run(adapter_command(adapter, head) + ["--launch-release"], stdin=subprocess.DEVNULL,
                               stdout=quiet, stderr=quiet, timeout=60,
                               env=dict(env, ORCH_LAUNCH_RELEASE=json.dumps(release)))
            except (OSError, subprocess.TimeoutExpired) as ex:
                try:
                    print("orch: could not unload the session's model: %s" % ex)
                except OSError:
                    pass


def release_on_signal(hung_up):
    """POSIX: SIGHUP (its terminal closed) and SIGTERM end the launcher of a session whose model it loaded through
    SystemExit, as Ctrl+C would not, so its `finally` ends the session (end_session) and then unloads the model.
    `hung_up` (a list) gets the signal. The handler only marks and raises: the wait it interrupted holds the process's
    wait lock, so the session is waited for in the `finally`."""
    import signal

    def on_signal(signum, frame):
        hung_up.append(signum)
        raise SystemExit(128 + signum)

    for name in ("SIGHUP", "SIGTERM"):
        signal.signal(getattr(signal, name), on_signal)


SESSION_END_WAIT = 10               # seconds a signalled launcher gives its session to end, each step


def end_session(proc, signum):
    """POSIX, after a signal ended the launcher, before the release: SIGTERM ends the session (terminate, then up to
    SESSION_END_WAIT seconds); after SIGHUP the session gets that long to end by its own hangup, then it is ended the
    same way. A session that still runs after that keeps running; the release goes on."""
    import signal
    import subprocess

    def ended(wait):
        try:
            proc.wait(timeout=wait)
            return True
        except subprocess.TimeoutExpired:
            return False

    try:
        if signum == getattr(signal, "SIGHUP", None) and ended(SESSION_END_WAIT):
            return
        if proc.poll() is None:
            proc.terminate()
        ended(SESSION_END_WAIT)
    except OSError:
        pass


def launch_spec(stdout):
    """The JSON object `--launch-env` printed: the whole of stdout, else its last line (a line printed before it by
    something else), else None."""
    text = stdout.decode("utf-8", "replace").strip()
    for candidate in (text, text.rsplit("\n", 1)[-1]):
        try:
            value = json.loads(candidate)
        except ValueError:
            continue
        if isinstance(value, dict):
            return value
    return None


def private_lead_files(cwd):
    """A private lead's files, as the adapter's environment, and what private_lead_files_done removes: the project's
    folder of launches in the local lead's folder (`lead/launch/<project>`), out of the project and of the session's
    file-writing tools, never in the shared temporary folder; the project rules (CLAUDE.md and AGENTS.md, which the
    session's user settings do not load), assembled there in a file of this launch's own. The adapter keeps its copy
    of them and the settings file in a folder below, once every check has passed (a dry run or a refused launch keeps
    nothing there)."""
    import hashlib
    key = hashlib.sha256(canon_path(cwd).encode("utf-8", "replace")).hexdigest()[:16]
    folder = ORCH_HOME / "lead" / "launch" / key
    created = [p for p in (folder, folder.parent, folder.parent.parent) if not p.exists()]
    folder.mkdir(parents=True, exist_ok=True)
    rules = folder / (".rules-%d.md" % os.getpid())
    built = build_context(cwd, [], rules)
    return ({"ORCH_LEAD_DIR": str(folder), "ORCH_CWD": str(cwd), "ORCH_PLUGIN_ROOT": str(PLUGIN_ROOT),
             "ORCH_CONTEXT_FILE": str(rules) if built else ""}, (rules, created))


def private_lead_files_done(rules, created):
    """Remove the launch's own rules file, and the folders private_lead_files created that are left empty."""
    try:
        rules.unlink()
    except OSError:
        pass
    for folder in created:                      # the deepest first
        try:
            folder.rmdir()
        except OSError:
            pass


