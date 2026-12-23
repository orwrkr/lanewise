# ───────────────────────── local lane (models on this machine: Ollama, LM Studio) ─────────────────────────
#
# The requests, the servers and the memory check live in adapters/local and adapters/_local_servers.py. Here only what
# `orch` itself does: the input files of a run, `orch local scan`, the status line and the doctor rows. Nothing here
# opens a connection or starts a server.

ORCH_INPUTS_MAX_CHARS = 30000        # Windows limits one environment variable to 32,767 characters
LOCAL_SCAN_STOP_WAIT = 60            # seconds a scan interrupted by Ctrl-C gets to stop the servers it started


def expand_inputs(patterns, cwd):
    """The files of `orch run --input PATH …` as absolute paths, relative ones and globs from the run's directory, in
    the order given, each once. ValueError for a path that is no file or a pattern that matches none."""
    import glob
    out = []
    for pattern in patterns:
        path = Path(os.path.expanduser(pattern))
        path = path if path.is_absolute() else cwd / path
        if path.is_file():
            found = [path]
        elif any(c in pattern for c in "*?["):
            text = os.path.expanduser(pattern)
            if not os.path.isabs(text):
                text = os.path.join(glob.escape(str(cwd)), text)
            found = [Path(p) for p in sorted(glob.glob(text, recursive=True)) if os.path.isfile(p)]
        else:
            found = []
        if not found:
            raise ValueError("no input file %s (relative to %s)" % (pattern, cwd))
        out += [str(p.resolve()) for p in found]
    out = list(dict.fromkeys(out))
    if len(json.dumps(out)) > ORCH_INPUTS_MAX_CHARS:
        raise ValueError("too many input files (%d): pass fewer" % len(out))
    return out


def local_status_block(where):
    """The 'Local models' block (size, model) while the directory's local profile names any, else None. Reads the
    profiles only."""
    try:
        prof = resolve_profile("local", where)
    except ProfileError:
        return None
    models = [(a, prof.data[a]) for a in ("small", "medium") if prof.data.get(a)]
    if not models:
        return None
    block = status_block("Local models")
    for size, model in models:
        status_row(block, size, model)
    status_foot(block, "what runs on this machine: orch local scan")
    return block


def local_binaries():
    """{'ollama': path or None, 'lmstudio': path or None} as the adapter finds them: no server, no network."""
    import subprocess
    adapter = find_adapter("local")
    if adapter is None:
        return {}
    try:
        r = subprocess.run([sys.executable, str(adapter), "--binaries"], stdout=subprocess.PIPE,
                           stderr=subprocess.DEVNULL, stdin=subprocess.DEVNULL, timeout=30)
        found = json.loads(r.stdout.decode("utf-8", "replace"))
        return found if isinstance(found, dict) else {}
    except (OSError, ValueError, subprocess.SubprocessError):
        return {}


def cmd_local(a):
    """`orch local scan`: the adapter does the looking, with the settings of this directory's local profile."""
    import subprocess
    adapter = find_adapter("local")
    if adapter is None:
        raise SystemExit("orch: no adapter for 'local'")
    cwd = project_dir()
    try:
        prof = resolve_profile("local", cwd)
    except ProfileError as ex:
        print("PROFILE_ERROR local — %s" % ex)
        return 1
    extra = profile_env(prof, adapter_directives(adapter_head(adapter)))
    extra.update({"ORCH_HOME": str(ORCH_HOME),
                  "ORCH_PROFILE": "%s (%s)" % (prof.name, prof.source) if prof.explicit else ""})
    command = [sys.executable, str(adapter), "--scan"] + (["--json"] if a.json else []) + \
        (["--start"] if a.start else [])
    sys.stdout.flush()
    proc = subprocess.Popen(command, env=worker_env(extra, where=cwd), stdin=subprocess.DEVNULL)
    try:
        return proc.wait()
    except KeyboardInterrupt:          # the adapter got it too and is stopping what it started: let it finish
        try:
            proc.wait(timeout=LOCAL_SCAN_STOP_WAIT)
        except (subprocess.TimeoutExpired, KeyboardInterrupt):
            proc.kill()
            proc.wait()
        return 130
