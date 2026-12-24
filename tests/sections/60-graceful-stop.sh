echo "── graceful stop: the signal, the grace, then the whole tree (POSIX: SIGTERM and the group; Windows: a break and the job)"
# Every run is in a console of its own ($CONSOLE, lib.sh), so on Windows a break that went astray meets only the test.
GD="$T/graceful"; mkdir -p "$GD" "$ORCH_HOME/adapters"; export GRACE_DIR; GRACE_DIR="$(native "$GD")"
# stopme: FAKE_STOP says what it does at the stop signal. `clean`: it takes 7 s to clean up, longer than the default
# grace; `ignore`: it notes the signal (asked) and runs on, as its child does, which ignores it; `end`: it does not
# wait for a stop, it ends at once and leaves the child behind.
cat > "$GD/body.py" <<'EOF'
import json, os, signal, subprocess, sys, time
D, mode = os.environ["GRACE_DIR"], os.environ["FAKE_STOP"]
STOP = getattr(signal, "SIGBREAK", signal.SIGTERM)


def note(name, text=""):
    with open(os.path.join(D, name + ".tmp"), "w") as f:
        f.write(text)
    os.replace(os.path.join(D, name + ".tmp"), os.path.join(D, name))


def on_stop(signum, frame):
    with open(os.path.join(D, "asked"), "a") as f:      # one line for each signal
        f.write("signal\n")
    if mode == "clean":
        time.sleep(7)
        with open(os.path.join(os.environ["ORCH_RUN_DIR"], "usage.json"), "w") as f:
            json.dump({"input_tokens": 4321, "cached_input_tokens": 0, "output_tokens": 1, "model": "m"}, f)
        note("cleaned")
        sys.exit(9)


signal.signal(STOP, on_stop)
CHILD = ("import signal, time; signal.signal(getattr(signal, 'SIGBREAK', signal.SIGTERM), signal.SIG_IGN); "
         "print(1, flush=True); time.sleep(300)")
child = subprocess.Popen([sys.executable, "-c", CHILD], stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                         creationflags=int(os.environ.get("FAKE_CHILD_FLAGS", "0")))
child.stdout.readline()                         # it ignores the signal from here on
note("pids", "%d %d" % (os.getpid(), child.pid))
if mode != "end":
    end = time.time() + 300
    while time.time() < end:
        time.sleep(0.1)
EOF
gadapter() { printf '#!/usr/bin/env python3\n# orch-stop-grace: %s\n' "$2" | cat - "$GD/body.py" > "$ORCH_HOME/adapters/$1"; }
gadapter stopshort 5; gadapter stoplong 40; gadapter stopmax 120; gadapter stoponce 12
rundir_g() { local d; d="$(sed -n 's/^-- files: \(.*\)output\.md.*/\1/p' <<<"$1" | tr -d '\r')"; printf '%s' "${d//\\//}"; }
greset() { rm -f "$GD/asked" "$GD/cleaned" "$GD/pids"; }
gthere() { [[ -f "$GD/$1" ]] && ok "$2" || bad "$2"; }
gclear() {      # gclear <name>: neither the adapter nor its child runs (a killed process may take a moment to go)
  $PY - "$(native "$GD/pids")" <<'EOF' && ok "$1" || bad "$1"
import os, sys, time


def alive(pid):
    if os.name == "nt":
        import ctypes
        k32 = ctypes.WinDLL("kernel32")
        k32.OpenProcess.restype = ctypes.c_void_p
        handle = k32.OpenProcess(0x100000, False, pid)
        if not handle:
            return False
        running = k32.WaitForSingleObject(ctypes.c_void_p(handle), 0) == 0x102
        k32.CloseHandle(ctypes.c_void_p(handle))
        return running
    try:
        with open("/proc/%d/stat" % pid) as f:
            return f.read().rsplit(")", 1)[1].split()[0] not in ("Z", "X")
    except OSError:
        pass
    try:
        os.kill(pid, 0)
        return True
    except OSError:
        return False


pids = [int(x) for x in open(sys.argv[1]).read().split()]
end = time.time() + 10
while any(map(alive, pids)) and time.time() < end:
    time.sleep(0.2)
sys.exit(1 if len(pids) != 2 or any(map(alive, pids)) else 0)
EOF
}

greset; out=$(FAKE_STOP=clean $CONSOLE $ORCH run stoplong --timeout 12s "x"); expect_rc 124 $? "a run over its time"
gthere cleaned "…whose adapter cleans up at the stop signal: it gets the time its stop-grace asks for"
contains "$(cat "$(rundir_g "$out")usage.json" 2>/dev/null)" "4321" "…the usage it saved then is there"
gclear "…and its child, which ignores the signal, is gone"
lacks "$out" "STRAY-BREAK" "…the signal reaches neither orch nor the rest of its console"

greset; out=$(FAKE_STOP=ignore $CONSOLE $ORCH run stopshort --timeout 12s "x"); expect_rc 124 $? "an adapter that ignores the stop signal"
gthere asked "…got it"
gclear "…and is ended after the grace, with its child"

greset; t0=$SECONDS
out=$(FAKE_STOP=ignore $CONSOLE -c "$GRACE_DIR/pids" -c "$GRACE_DIR/pids" $ORCH run stopmax "x"); expect_rc 130 $? "Ctrl+C, and again 3 s later, with a grace of 120 s"
gthere asked "…the first one is noticed at once: the adapter got the signal"
[[ $((SECONDS-t0)) -lt 100 ]] && ok "…the second one ends the grace" || bad "…the second one ends the grace: $((SECONDS-t0)) s"
gclear "…and nothing is left running"
contains "$out" "\[FAILED\]" "…and the run is recorded as any other"

greset; t0=$SECONDS
out=$(FAKE_STOP=end $CONSOLE $ORCH run stopmax "x"); expect_rc 0 $? "an adapter that ends by itself"
[[ $((SECONDS-t0)) -lt 60 ]] && ok "…is not waited for" || bad "…is not waited for: $((SECONDS-t0)) s"
gclear "…and the child it left behind is gone"

# a shell adapter (Git Bash on Windows): the signal ends it, no wait for the rest of its grace
printf '#!/usr/bin/env bash\n# orch-stop-grace: 120\nsleep 300\n' > "$ORCH_HOME/adapters/stopshell"
t0=$SECONDS; out=$($CONSOLE $ORCH run stopshell --timeout 5s "x"); expect_rc 124 $? "a shell adapter over its time"
[[ $((SECONDS-t0)) -lt 90 ]] && ok "…ends at the stop signal" || bad "…ends at the stop signal: $((SECONDS-t0)) s"

# signals that come while a stop is under way, sent from inside orch's own process: at a chosen moment, on both systems
cat > "$GD/within.py" <<'EOF'
import importlib.machinery, importlib.util, io, os, signal, subprocess, sys, threading, time
from contextlib import redirect_stdout
sys.dont_write_bytecode = True
loader = importlib.machinery.SourceFileLoader("orch_within", sys.argv[1])
m = importlib.util.module_from_spec(importlib.util.spec_from_loader(loader.name, loader))
loader.exec_module(m)
D = os.environ["GRACE_DIR"]
here = lambda name: os.path.join(D, name)


def there(name, seconds=60):
    end = time.time() + seconds
    while not os.path.exists(here(name)) and time.time() < end:
        time.sleep(0.05)
    return os.path.exists(here(name))


def send(name):
    if hasattr(signal, name):
        if os.name == "nt":
            signal.raise_signal(getattr(signal, name))
        else:
            os.kill(os.getpid(), getattr(signal, name))


if sys.argv[2] == "limit":          # a run over its time; SIGTERM and SIGHUP come during the grace
    def signals():
        if there("asked"):
            for name in ("SIGTERM", "SIGHUP"):
                time.sleep(1)
                send(name)
    threading.Thread(target=signals, daemon=True).start()
    buf = io.StringIO()
    with redirect_stdout(buf):
        rc = m.main(["run", "stoponce", "--timeout", "8s", "x"])
    asked = open(here("asked")).read().count("signal")
    print("rc=%s asked=%d %s" % (rc, asked, "[TIMEOUT]" if "[TIMEOUT]" in buf.getvalue() else buf.getvalue()[:80]))
else:                               # a Ctrl+C at the moment of the kill: by taskkill here on Windows (no job)
    nt = os.name == "nt"
    proc = subprocess.Popen([sys.executable, here("body.py")], stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                            **({"creationflags": subprocess.CREATE_NEW_PROCESS_GROUP} if nt else
                               {"start_new_session": True}))
    assert there("pids")
    where, name = (subprocess, "run") if nt else (os, "killpg")
    real = getattr(where, name)

    def kill(*args, **kw):
        if nt or args[1] == signal.SIGKILL:
            send("SIGINT")
        return real(*args, **kw)
    setattr(where, name, kill)
    try:
        m.kill_tree(proc, None, 1)
        print("no-ctrl-c")
    except KeyboardInterrupt:
        print("ctrl-c passed on, adapter %s" % ("ended" if proc.poll() is not None else "RUNS"))
EOF
within() { FAKE_STOP=ignore $CONSOLE $PY "$(native "$GD/within.py")" "$(native "$PLUGIN/bin/orch")" "$1" 2>&1; }
greset; out=$(within limit)
contains "$out" "rc=124 .*TIMEOUT" "SIGTERM (and SIGHUP) during the grace of a run over its time: it stays a TIMEOUT"
contains "$out" "asked=1 " "…and the adapter gets one signal, not another with another grace"
gclear "…and nothing is left running"
greset; out=$(within kill)
contains "$out" "ctrl-c passed on, adapter ended" "a Ctrl+C at the moment of the kill: the kill is done, then the Ctrl+C passed on"
gclear "…and nothing is left running"

# where no break may be sent (Windows): the tree is ended at once, and nothing else hears of it
if command -v cygpath >/dev/null 2>&1; then
  cat > "$GD/direct.py" <<'EOF'
import importlib.machinery, importlib.util, os, signal, subprocess, sys, time
sys.dont_write_bytecode = True
loader = importlib.machinery.SourceFileLoader("orch_stop", sys.argv[1])
m = importlib.util.module_from_spec(importlib.util.spec_from_loader(loader.name, loader))
loader.exec_module(m)
D = os.environ["GRACE_DIR"]
stray = []
signal.signal(signal.SIGBREAK, lambda *a: stray.append(1))


def case(name, flags=0, job=True, before=None):
    for f in ("asked", "pids"):
        if os.path.exists(os.path.join(D, f)):
            os.remove(os.path.join(D, f))
    proc = subprocess.Popen([sys.executable, os.path.join(D, "body.py")], stdin=subprocess.DEVNULL,
                            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                            env=dict(os.environ, FAKE_STOP="ignore", FAKE_CHILD_FLAGS=str(0x08000000 if flags else 0)),
                            creationflags=subprocess.CREATE_NEW_PROCESS_GROUP | 0x4 | flags)
    handle = m.win_job(proc)
    assert handle, "no job"
    end = time.time() + 60
    while not os.path.exists(os.path.join(D, "pids")) and time.time() < end:
        time.sleep(0.1)
    if before:
        before()
    start = time.time()
    m.kill_tree(proc, handle if job else None, 100)
    took = time.time() - start
    time.sleep(1)
    good = proc.poll() is not None and took < 60 and not stray and not os.path.exists(os.path.join(D, "asked"))
    print("%s %s (%.0f s, stray %d)" % (name, "GOOD" if good else "BAD", took, len(stray)), flush=True)


# DETACHED_PROCESS: a break for it would go to the whole console (its child: CREATE_NO_WINDOW, so no window opens)
case("not-on-the-console", flags=0x8)
case("no-job", job=False)
import ctypes
case("no-console", before=ctypes.WinDLL("kernel32").FreeConsole)
EOF
  out=$($CONSOLE $PY "$(native "$GD/direct.py")" "$(native "$PLUGIN/bin/orch")" 2>&1)
  contains "$out" "not-on-the-console GOOD" "an adapter on another console: ended at once, and the break does not go to orch's own"
  contains "$out" "no-job GOOD" "no job to end: taskkill at once, while the adapter still leads to its children"
  contains "$out" "no-console GOOD" "orch without a console: the tree is ended at once"
  lacks "$out" "STRAY-BREAK" "…and no break reached anything else"
fi
rm -f "$ORCH_HOME"/adapters/stop{short,long,max,once,shell}
unset GRACE_DIR
