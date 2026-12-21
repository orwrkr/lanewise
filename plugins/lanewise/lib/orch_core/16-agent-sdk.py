# ───────────────────────── Agent SDK environment (the claude-sdk executor) ─────────────────────────
#
# The claude-sdk adapter drives the official Claude Agent SDK, which needs Python 3.10+ and packages of its own
# (claude-agent-sdk, with a bundled Claude Code binary of about 160 MB). orch itself stays standard library, so the SDK
# gets a virtual environment of its own: ORCH_HOME/agent-sdk/venv, made by `orch agent-sdk install` from a Python
# 3.10+ found on this machine, or by uv, which can fetch one. ORCH_HOME/agent-sdk/config is the Claude config folder
# of the SDK's runs (the adapter creates it): no claude.ai login and no user settings ever reach them.

AGENT_SDK_DIR = ORCH_HOME / "agent-sdk"
AGENT_SDK_VENV = AGENT_SDK_DIR / "venv"
AGENT_SDK_PACKAGE = "claude-agent-sdk>=0.2.200"
AGENT_SDK_MIN_PYTHON = (3, 10)


def agent_sdk_python():
    """The interpreter of the agent-sdk virtual environment, or None while it is not made."""
    p = AGENT_SDK_VENV / ("Scripts/python.exe" if IS_WINDOWS else "bin/python")
    return p if p.is_file() else None


def _python_version(cmd):
    """(major, minor) of a Python command, or None when it does not run."""
    import subprocess
    try:
        r = subprocess.run(cmd + ["-c", "import sys; print('%d.%d' % sys.version_info[:2])"],
                           stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, stdin=subprocess.DEVNULL, timeout=30)
    except (OSError, subprocess.SubprocessError):
        return None
    m = re.fullmatch(r"(\d+)\.(\d+)", r.stdout.decode("utf-8", "replace").strip())
    return (int(m.group(1)), int(m.group(2))) if r.returncode == 0 and m else None


def find_sdk_base_python(explicit=None):
    """A Python 3.10+ to make the environment from → (command, (major, minor)), or (None, None). --python wins and
    must qualify; otherwise orch's own interpreter, then py -3.N (Windows) or python3.N, newest first."""
    import shutil
    if explicit:
        v = _python_version([explicit])
        if v is None:
            raise SystemExit("orch: %s does not run as Python" % explicit)
        if v < AGENT_SDK_MIN_PYTHON:
            raise SystemExit("orch: %s is Python %d.%d; the Agent SDK needs 3.10 or newer" % ((explicit,) + v))
        return [explicit], v
    cands = [[sys.executable]]
    for minor in range(16, AGENT_SDK_MIN_PYTHON[1] - 1, -1):
        cands.append(["py", "-3.%d" % minor] if IS_WINDOWS else ["python3.%d" % minor])
    cands.append(["python3"])
    for cmd in cands:
        if cmd[0] != sys.executable and not shutil.which(cmd[0]):
            continue
        v = _python_version(cmd)
        if v and v >= AGENT_SDK_MIN_PYTHON:
            return cmd, v
    return None, None


def agent_sdk_version():
    """(python version, package version) of the environment, or None when it is missing or broken."""
    import subprocess
    py = agent_sdk_python()
    if py is None:
        return None
    probe = ("import sys, importlib.metadata as m; "
             "print('%d.%d.%d' % sys.version_info[:3], m.version('claude-agent-sdk'))")
    try:
        r = subprocess.run([str(py), "-c", probe], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                           stdin=subprocess.DEVNULL, timeout=60)
    except (OSError, subprocess.SubprocessError):
        return None
    out = r.stdout.decode("utf-8", "replace").split()
    return (out[0], out[1]) if r.returncode == 0 and len(out) == 2 else None


def _agent_sdk_step(cmd):
    import subprocess
    print("$ " + " ".join(cmd), flush=True)
    rc = subprocess.call(cmd, stdin=subprocess.DEVNULL)
    if rc != 0:
        raise SystemExit("orch: the step failed (exit %d); %s is left as it is" % (rc, AGENT_SDK_VENV))


def cmd_agent_sdk(a):
    if os.environ.get("ORCH_WORKER"):
        raise SystemExit("orch: an executor (ORCH_WORKER) may not change the Agent SDK environment")
    if a.action == "install":
        import shutil
        base, ver = find_sdk_base_python(a.python)
        uv = shutil.which("uv")
        AGENT_SDK_DIR.mkdir(parents=True, exist_ok=True)
        print("The Agent SDK for orch run claude-sdk: %s from pypi.org (it bundles Claude Code, about 160 MB) into %s"
              % (AGENT_SDK_PACKAGE, AGENT_SDK_VENV))
        if base:
            print("Python %d.%d: %s" % (ver + (" ".join(base),)))
            _agent_sdk_step(base + ["-m", "venv", str(AGENT_SDK_VENV)])
            _agent_sdk_step([str(agent_sdk_python()), "-m", "pip", "install", "--upgrade", AGENT_SDK_PACKAGE])
        elif uv:
            print("no Python 3.10+ here: uv makes the environment with a Python of its own")
            _agent_sdk_step([uv, "venv", "--python", "3.12", str(AGENT_SDK_VENV)])
            _agent_sdk_step([uv, "pip", "install", "--python", str(agent_sdk_python()), "--upgrade", AGENT_SDK_PACKAGE])
        else:
            raise SystemExit("orch: no Python 3.10+ found (nor uv): install one, or name it with --python PATH")
    found = agent_sdk_version()
    if found is None:
        print("Agent SDK: %s — orch agent-sdk install" % ("not installed" if agent_sdk_python() is None
                                                         else "the environment is broken (%s)" % AGENT_SDK_VENV))
        return 1
    print("Agent SDK: claude-agent-sdk %s · Python %s · %s" % (found[1], found[0], AGENT_SDK_VENV))
    print("Runs need a claude-sdk profile with a key: orch profile set claude-sdk <name> --key VAR "
          "[--credits N --cycle-day D], then orch profile use claude-sdk <name>")
    return 0
