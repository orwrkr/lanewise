# The model servers on this machine (Ollama, LM Studio), for Lanewise's `local` adapter.
#
# Not an adapter itself: orch ignores adapter names that start with "_". `local` imports it from its own directory, so
# if you override `local` in the personal folder's adapters/, copy this file next to it.
#
# Everything here talks to loopback addresses only, through no proxy and following no redirect. A server is started
# only when it is down, and only what was started here is stopped. Nothing a server or a CLI prints is copied into a
# message: that text can repeat the request.
import http.client
import ipaddress
import json
import math
import os
import platform
import re
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import threading
import time
import urllib.error
import urllib.request
from pathlib import Path
from urllib.parse import urlsplit

OLLAMA_PORT = 11434
LMSTUDIO_PORT = 1234
START_WAIT = 60                     # seconds a server gets to answer after it was started
CLI_TIMEOUT = 60                    # seconds an `lms` command gets
GIB = 1024.0 ** 3
BACKENDS = ("ollama", "lmstudio")
BACKEND_NAMES = {"ollama": "Ollama", "lmstudio": "LM Studio"}
MAX_CTX = 10000000                  # a context length or token count above this is not believed
MAX_SIZE = 10 * 1024 ** 4           # nor is a model of more than 10 TB
STOP_WAIT = 10                      # seconds a server gets to end, and to stop answering, once it was told to stop
CLEAN_CLI_TIMEOUT = 12              # seconds an `lms` command gets while this run cleans up


class Unavailable(Exception):
    """The lane cannot run now (no server, not enough memory, busy): exit 75, CAPACITY, no availability block."""


class NotConfigured(Exception):
    """No model is set for what was asked: exit 75, PROFILE_OFF, no availability block."""


class Refused(Exception):
    """What was asked is not allowed (a remote address, a cloud model, writing): exit 2."""


class Failed(Exception):
    """An ordinary error: exit 1."""


class TimedOut(Exception):
    """The run's time is up: exit 124."""


class Down(Exception):
    """Nothing answers at the address."""


class ServerError(Exception):
    """A server answered with an error. `detail` is its own text, which may repeat parts of the request."""

    def __init__(self, status, path, detail=""):
        Exception.__init__(self, "%s answered %s" % (path, status))
        self.status, self.path, self.detail = status, path, detail


# ───────── addresses and HTTP ─────────

def is_loopback(host):
    if host == "localhost":
        return True
    try:
        ip = ipaddress.ip_address(host)
    except ValueError:
        return False
    return ip.is_loopback if ip.version == 4 else ip == ipaddress.ip_address("::1")


def loopback_url(url, source, port, bind_all=False):
    """`url` rebuilt as scheme://host:port from its checked parts, so nothing but those reaches urllib. Refused unless
    the host is this machine. `bind_all`: the value is a server's bind address (OLLAMA_HOST), where 0.0.0.0, :: or no
    host mean "every interface" and are reached through 127.0.0.1."""
    text = str(url).strip()
    if "://" not in text:
        text = "http://" + text
    try:
        parts = urlsplit(text)
        host, given_port = parts.hostname or "", parts.port
    except ValueError:
        raise Refused("%s is not a usable address: %s" % (source, url))
    if bind_all and host in ("", "0.0.0.0", "::"):
        host = "127.0.0.1"
    if parts.scheme not in ("http", "https") or "@" in parts.netloc or "\\" in text or not is_loopback(host):
        raise Refused("%s (%s) is not an address of this machine: the local lane talks to 127.x, ::1 or localhost only"
                      % (source, url))
    if host == "localhost":
        host = "127.0.0.1"          # not through the hosts file
    return "%s://%s:%d" % (parts.scheme, "[%s]" % host if ":" in host else host, given_port or port)


class _NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        return None                 # a 3xx stays an error: a redirect could lead to another host


class _Connection(http.client.HTTPConnection):
    current = None                  # the socket of the newest request

    def connect(self):
        http.client.HTTPConnection.connect(self)
        _Connection.current = self.sock


class _HTTPHandler(urllib.request.HTTPHandler):
    def http_open(self, req):
        return self.do_open(_Connection, req)


_OPENER = urllib.request.build_opener(urllib.request.ProxyHandler({}), _NoRedirect(), _HTTPHandler())     # no proxy


def cut_requests_on_signal(unless):
    """Windows: a signal's handler runs only once the main thread is back in Python, and there a socket read does not
    end for a signal as it does on POSIX, so an answer that takes minutes would outlast the grace of a stop. A thread
    hears of the signal at once (set_wakeup_fd) and ends the request that is waited on, except while `unless()`. A
    request over https is not known here: the handler runs once it is answered or its time is up. A signal that finds no
    request open is not lost: whatever else the main thread waits in is short or polls, and the handler runs then."""
    hear, wake = socket.socketpair()
    wake.setblocking(False)
    signal.set_wakeup_fd(wake.fileno(), warn_on_full_buffer=False)

    def listen():
        while wake.fileno() >= 0 and hear.recv(1):          # this thread keeps both sockets open
            sock = _Connection.current      # picked before asking: a later request, of the cleanup, is never cut
            if sock is not None and not unless():
                try:                        # closed: a shutdown does not end a read there. detach() first, so that
                    socket.close(sock.detach())     # its owner does not close the same handle number again
                except OSError:             # already over
                    pass

    threading.Thread(target=listen, daemon=True).start()


before_request = None               # called before every request: the adapter ends the run here once it was stopped


def call(base, path, body=None, timeout=10):
    """GET (no body) or POST JSON → the answer object."""
    if before_request is not None:
        before_request()
    data = None if body is None else json.dumps(body).encode("utf-8")
    request = urllib.request.Request(base + path, data=data, headers={"Content-Type": "application/json"})
    try:
        with _OPENER.open(request, timeout=timeout) as response:
            raw = response.read()
    except urllib.error.HTTPError as ex:
        try:
            detail = ex.read(2000).decode("utf-8", "replace")
        except Exception:
            detail = ""
        raise ServerError(ex.code, path, detail)
    except urllib.error.URLError as ex:
        if isinstance(ex.reason, socket.timeout):
            raise TimedOut("no answer from %s in %d s" % (path, timeout))
        raise Down("nothing answers at %s" % base)
    except socket.timeout:
        raise TimedOut("no answer from %s in %d s" % (path, timeout))
    except (OSError, http.client.HTTPException):
        raise Down("the connection to %s broke" % base)
    try:
        out = json.loads(raw.decode("utf-8", "replace"))
    except ValueError:
        out = None
    if not isinstance(out, dict):
        raise ServerError(200, path, "not a JSON object")
    return out


def _dict(v):
    return v if isinstance(v, dict) else {}


def _dicts(v):
    return [x for x in v if isinstance(x, dict)] if isinstance(v, list) else []


def number(v, high=1e15):
    """A number a server sent, or None: finite, not negative, at most `high` (no OverflowError for 1e400)."""
    if isinstance(v, bool) or not isinstance(v, (int, float)):
        return None
    try:
        ok = math.isfinite(float(v)) and 0 <= v <= high
    except OverflowError:
        return None
    return v if ok else None


def ctx_number(v):
    return number(v, MAX_CTX)


def size_number(v):
    return number(v, MAX_SIZE)


def log(msg):
    """A line in the run's log (stderr: a scan prints its data on stdout)."""
    print("[local] " + msg, file=sys.stderr, flush=True)


# ───────── programs ─────────

def argv(binary):
    return [sys.executable, binary] if binary.endswith(".py") else [binary]


def _first_file(paths):
    for path in paths:
        if path and path.is_file():
            return str(path)
    return None


def find_ollama():
    """ORCH_OLLAMA_BIN, else `ollama` on PATH, else the standard install locations."""
    found = os.environ.get("ORCH_OLLAMA_BIN") or shutil.which("ollama")
    if found:
        return found
    if os.name == "nt":
        places = [Path(os.environ[var]).joinpath(*rest) for var, rest in
                  (("LOCALAPPDATA", ("Programs", "Ollama", "ollama.exe")), ("ProgramFiles", ("Ollama", "ollama.exe")))
                  if os.environ.get(var)]
    else:
        places = [Path("/usr/local/bin/ollama"), Path("/usr/bin/ollama"), Path("/opt/homebrew/bin/ollama"),
                  Path("/Applications/Ollama.app/Contents/Resources/ollama")]
    return _first_file(places)


def ollama_app_models():
    """The model folder the Ollama desktop app gives its own server (its settings, "Model location"), or None. A server
    started with `ollama serve` does not read the app's settings and would see the default folder, often empty. Read
    only, best effort: the app's SQLite settings on Windows and macOS."""
    import sqlite3
    if os.name == "nt":
        places = [Path(os.environ["LOCALAPPDATA"]) / "Ollama" / "db.sqlite"] if os.environ.get("LOCALAPPDATA") else []
    else:
        places = [Path.home() / "Library" / "Application Support" / "Ollama" / "db.sqlite"]
    for db in places:
        if not db.is_file():
            continue
        try:
            con = sqlite3.connect("file:%s?mode=ro" % db.as_posix(), uri=True, timeout=1)
            try:
                row = con.execute("SELECT models FROM settings LIMIT 1").fetchone()
            finally:
                con.close()
        except (sqlite3.Error, OSError):
            continue
        folder = str(row[0]).strip() if row and row[0] else ""
        if folder and Path(folder).is_dir():
            return folder
    return None


def find_lms():
    """ORCH_LMS_BIN, else `lms` on PATH, else ~/.lmstudio/bin."""
    return (os.environ.get("ORCH_LMS_BIN") or shutil.which("lms")
            or _first_file([Path.home() / ".lmstudio" / "bin" / ("lms.exe" if os.name == "nt" else "lms")]))


def wait_polling(proc, timeout):
    """The exit code of a process waited for in short sleeps: on Windows a signal's handler does not run during
    proc.wait(). The process is killed when its time is up, or when the wait is cut short."""
    end = time.time() + timeout
    try:
        while proc.poll() is None:
            if time.time() >= end:
                raise subprocess.TimeoutExpired(proc.args, timeout)
            time.sleep(0.05)
    except BaseException:
        proc.kill()
        proc.wait()
        raise
    return proc.returncode


def run_cli(binary, args, timeout=CLI_TIMEOUT, env=None):
    """(exit code or None, stdout, stderr). Through files, not pipes: a daemon the command leaves running would hold a
    pipe open long after the command itself ended."""
    with tempfile.TemporaryFile() as out, tempfile.TemporaryFile() as err:
        try:
            rc = wait_polling(subprocess.Popen(argv(binary) + args, stdin=subprocess.DEVNULL, stdout=out, stderr=err,
                                               env=env), timeout)
        except (OSError, subprocess.TimeoutExpired):
            rc = None
        texts = []
        for f in (out, err):
            f.seek(0)
            texts.append(f.read().decode("utf-8", "replace"))
    return rc, texts[0], texts[1]


def cli_json(text):
    """The JSON object in a command's output, or {}."""
    start, end = text.find("{"), text.rfind("}")
    try:
        return _dict(json.loads(text[start:end + 1])) if 0 <= start < end else {}
    except ValueError:
        return {}


def _win_job(proc):
    """Put a suspended process into a kill-on-close job object and resume it: its children go with it, and it goes
    with this process (as orch does for adapters, lib/orch_core)."""
    import ctypes
    from ctypes import wintypes

    class Basic(ctypes.Structure):
        _fields_ = [("PerProcessUserTimeLimit", ctypes.c_int64), ("PerJobUserTimeLimit", ctypes.c_int64),
                    ("LimitFlags", wintypes.DWORD), ("MinimumWorkingSetSize", ctypes.c_size_t),
                    ("MaximumWorkingSetSize", ctypes.c_size_t), ("ActiveProcessLimit", wintypes.DWORD),
                    ("Affinity", ctypes.c_size_t), ("PriorityClass", wintypes.DWORD),
                    ("SchedulingClass", wintypes.DWORD)]

    class Extended(ctypes.Structure):
        _fields_ = [("Basic", Basic), ("Io", ctypes.c_ulonglong * 6), ("ProcessMemoryLimit", ctypes.c_size_t),
                    ("JobMemoryLimit", ctypes.c_size_t), ("PeakProcessMemoryUsed", ctypes.c_size_t),
                    ("PeakJobMemoryUsed", ctypes.c_size_t)]

    k32 = ctypes.WinDLL("kernel32", use_last_error=True)
    k32.CreateJobObjectW.restype = wintypes.HANDLE
    handle = int(proc._handle)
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
        ctypes.WinDLL("ntdll").NtResumeProcess(wintypes.HANDLE(handle))
    return job


class ServerProcess(object):
    """A server this run starts. Windows: a kill-on-close job object holds its process tree. POSIX: it stays in this
    process's own group (no new session), so when orch stops the adapter by its group, the server goes with it. Its
    output is dropped: a server's log may hold request content."""

    def __init__(self, command, env):
        nt = os.name == "nt"
        detach = {"creationflags": subprocess.CREATE_NEW_PROCESS_GROUP | 0x4} if nt else {}
        self.proc = subprocess.Popen(command, env=env, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                                     stderr=subprocess.DEVNULL, **detach)
        self.job = _win_job(self.proc) if nt else None

    def poll(self):
        return self.proc.poll()

    def stop(self):
        """Ask it to end, give it STOP_WAIT seconds, then kill it."""
        try:
            if os.name == "nt":
                import ctypes
                if not (self.job and ctypes.WinDLL("kernel32").TerminateJobObject(ctypes.c_void_p(self.job), 1)):
                    subprocess.run(["taskkill", "/PID", str(self.proc.pid), "/T", "/F"], stdout=subprocess.DEVNULL,
                                   stderr=subprocess.DEVNULL, timeout=30)
            else:
                self.proc.terminate()
                try:
                    self.proc.wait(timeout=STOP_WAIT)
                except subprocess.TimeoutExpired:
                    pass
        except (OSError, subprocess.SubprocessError):
            pass
        try:
            self.proc.kill()
            self.proc.wait(timeout=STOP_WAIT)
        except (OSError, subprocess.SubprocessError):
            pass


# ───────── process identity: what a process was when this run saw it start ─────────

class ProcessIdentity(object):
    """A process by its id and its creation time. An id alone can be reused by another program after the process ends.
    Windows: the handle, kept open until close(), reserves the id for as long as it is held."""

    def __init__(self, pid, token, created, handle=None):
        self.pid, self.token, self.created, self.handle = pid, token, created, handle

    def matches(self):
        """Still the same process, and running."""
        if self.handle is not None:
            import ctypes
            from ctypes import wintypes
            return ctypes.WinDLL("kernel32").WaitForSingleObject(wintypes.HANDLE(self.handle), 0) == 0x102
        now = process_identity(self.pid)
        try:
            return now is not None and now.token == self.token
        finally:
            if now is not None:
                now.close()

    def close(self):
        if self.handle is not None:
            import ctypes
            from ctypes import wintypes
            ctypes.WinDLL("kernel32").CloseHandle(wintypes.HANDLE(self.handle))
            self.handle = None

    def kill_tree(self):
        """End this process and the programs it started, only if it is still the one that was recorded. Returns False
        when it was not touched."""
        if not self.matches():
            return False
        try:
            if os.name == "nt":
                subprocess.run(["taskkill", "/PID", str(self.pid), "/T", "/F"], stdout=subprocess.DEVNULL,
                               stderr=subprocess.DEVNULL, stdin=subprocess.DEVNULL, timeout=30)
                return True
            family = [self.pid] + descendants(self.pid)
            for pid in reversed(family):
                try:
                    os.kill(pid, signal.SIGTERM)
                except OSError:
                    pass
            end = time.time() + STOP_WAIT
            while time.time() < end and self.matches():
                time.sleep(0.2)
            if self.matches():
                for pid in family:
                    try:
                        os.kill(pid, signal.SIGKILL)
                    except OSError:
                        pass
        except (OSError, subprocess.SubprocessError):
            pass
        return True


def _identity_nt(pid):
    import ctypes
    from ctypes import wintypes
    k32 = ctypes.WinDLL("kernel32", use_last_error=True)
    k32.OpenProcess.restype = wintypes.HANDLE
    handle = k32.OpenProcess(0x1000 | 0x100000, False, pid)         # QUERY_LIMITED_INFORMATION | SYNCHRONIZE
    if not handle:
        return None
    times = [wintypes.FILETIME() for _ in range(4)]
    if not k32.GetProcessTimes(wintypes.HANDLE(handle), *[ctypes.byref(t) for t in times]) \
            or k32.WaitForSingleObject(wintypes.HANDLE(handle), 0) != 0x102:        # not running any more
        k32.CloseHandle(wintypes.HANDLE(handle))
        return None
    ticks = (times[0].dwHighDateTime << 32) | times[0].dwLowDateTime               # 100 ns since 1601
    return ProcessIdentity(pid, ticks, (ticks - 116444736000000000) / 1e7, handle)


def _identity_proc(pid):
    with open("/proc/%d/stat" % pid, "rb") as f:
        text = f.read().decode("ascii", "replace")
    fields = text[text.rindex(")") + 2:].split()          # the name in parentheses may hold spaces
    if fields[0] in ("Z", "X"):
        return None
    start = int(fields[19]) / float(os.sysconf("SC_CLK_TCK"))        # seconds after boot
    with open("/proc/uptime", "rb") as f:
        up = float(f.read().split()[0])
    return ProcessIdentity(pid, fields[19], time.time() - (up - start))


def _identity_ps(pid):
    rc, out, _ = run_cli("ps", ["-o", "lstart=", "-p", str(pid)], timeout=10, env=dict(os.environ, LC_ALL="C", LANG="C"))
    started = " ".join(out.split())
    if rc != 0 or not started:
        return None
    return ProcessIdentity(pid, started, time.mktime(time.strptime(started, "%a %b %d %H:%M:%S %Y")))


def process_identity(pid):
    """ProcessIdentity of a running process, or None when it is not running or cannot be read."""
    try:
        if os.name == "nt":
            return _identity_nt(pid)
        return _identity_ps(pid) if sys.platform == "darwin" else _identity_proc(pid)
    except (OSError, ValueError, IndexError, OverflowError, AttributeError, subprocess.SubprocessError):
        return None


def descendants(pid):
    """The ids of the programs `pid` started, and theirs (POSIX)."""
    rc, out, _ = run_cli("ps", ["-A", "-o", "pid=,ppid="], timeout=20)
    children = {}
    for line in out.splitlines():
        parts = line.split()
        if rc == 0 and len(parts) == 2 and all(p.isdigit() for p in parts):
            children.setdefault(int(parts[1]), []).append(int(parts[0]))
    found, todo = [], [pid]
    while todo:
        for child in children.get(todo.pop(), []):
            if child not in found and child != pid:
                found.append(child)
                todo.append(child)
    return found


def wait_up(check, process=None, seconds=START_WAIT):
    end = time.time() + seconds
    while True:
        if check():
            return True
        if time.time() >= end or (process is not None and process.poll() is not None):
            return False
        time.sleep(0.25)


# ───────── the two backends ─────────

class Backend(object):
    name = ""
    probe_path = ""

    def __init__(self, url):
        self.url = url
        self.attempted = False      # this run tried to start the server: whatever came of it, stop() ends it again
        self.started = False        # ...and it answered afterwards

    def up(self):
        try:
            call(self.url, self.probe_path, timeout=3)
        except (Down, TimedOut):
            return False
        except ServerError:
            return True             # something listens there; the next request says what is wrong
        return True

    def verify_down(self):
        """After a stop: the server must not answer any more. A line in the log when it still does."""
        if not wait_up(lambda: not self.up(), seconds=STOP_WAIT):
            log("%s still answers at %s after it was stopped" % (BACKEND_NAMES[self.name], self.url))


class Ollama(Backend):
    name = "ollama"
    probe_path = "/api/version"

    def __init__(self, url=None):
        if url:
            url = loopback_url(url, "ollama_url", OLLAMA_PORT)
        elif os.environ.get("OLLAMA_HOST"):
            url = loopback_url(os.environ["OLLAMA_HOST"], "OLLAMA_HOST", OLLAMA_PORT, bind_all=True)
        else:
            url = "http://127.0.0.1:%d" % OLLAMA_PORT
        Backend.__init__(self, url)
        self.binary = find_ollama()
        self.process = None
        self.models_dir = os.environ.get("ORCH_LOCAL_OLLAMA_MODELS") or None    # profile ollama_models
        self.context_length = None          # agent runs: the default context of a server this run starts

    def start(self):
        if not self.binary:
            raise Unavailable("Ollama is not running at %s and the ollama program was not found" % self.url)
        env = dict(os.environ, OLLAMA_HOST=urlsplit(self.url).netloc, OLLAMA_NO_CLOUD="1")
        env.pop("OLLAMA_DEBUG", None)       # debug logs can hold prompts
        if self.context_length:
            env["OLLAMA_CONTEXT_LENGTH"] = str(self.context_length)
        folder = self.models_dir or (None if env.get("OLLAMA_MODELS") else ollama_app_models())
        if folder:
            env["OLLAMA_MODELS"] = folder
        self.attempted = True
        try:
            self.process = ServerProcess(argv(self.binary) + ["serve"], env)
        except OSError as ex:
            self.attempted = False
            raise Unavailable("cannot start %s serve: %s" % (self.binary, ex))
        if not wait_up(self.up, self.process):
            code = self.process.poll()
            self.stop()
            raise Unavailable("ollama serve did not come up at %s (%s)" % (
                self.url, "it ended with code %s" % code if code is not None else "no answer in %d s" % START_WAIT))
        self.started = True

    def stop(self):
        if self.process is not None:
            self.process.stop()
            self.process = None
            self.verify_down()
        self.attempted = self.started = False

    def loaded(self):
        """{model name: context length, 0 when not reported}; None when /api/ps does not say reliably (not an object
        with a list of objects): then it is not known which models someone else loaded."""
        raw = call(self.url, "/api/ps").get("models")
        if not isinstance(raw, list) or not all(isinstance(m, dict) for m in raw):
            return None
        out = {}
        for m in raw:
            for key in ("model", "name"):
                if m.get(key):
                    out[str(m[key])] = int(ctx_number(m.get("context_length")) or 0)
        return out

    def models(self):
        inventory = self.loaded()
        loaded = inventory or {}
        out = []
        for m in _dicts(call(self.url, "/api/tags").get("models")):
            name = str(m.get("model") or m.get("name") or "")
            if not name:
                continue
            d = _dict(m.get("details"))
            names = {name, str(m.get("name") or name)}
            hit = [loaded[n] for n in names if n in loaded]
            out.append({"id": name, "names": names, "size": size_number(m.get("size")),
                        "params": d.get("parameter_size"), "quant": d.get("quantization_level"),
                        "max_ctx": ctx_number(d.get("context_length")), "family": d.get("family"),
                        "caps": m.get("capabilities") if isinstance(m.get("capabilities"), list) else None,
                        "cloud": bool(m.get("remote_model") or m.get("remote_host")
                                      or re.search(r"[:-]cloud$", name)),
                        "loaded": bool(hit), "loaded_ctx": max(hit) if hit else 0, "instance": None,
                        "ownership_known": inventory is not None})
        return out

    def find(self, model_id):
        models = self.models()
        for wanted in (model_id, model_id + ":latest"):
            for m in models:
                if wanted in m["names"]:
                    return m
        return None

    def describe(self, model):
        """Fill in what only /api/show says: capabilities, the maximum context, whether it is a cloud model."""
        info = call(self.url, "/api/show", {"model": model["id"]}, timeout=30)
        if info.get("remote_model") or info.get("remote_host"):
            model["cloud"] = True
        if isinstance(info.get("capabilities"), list):
            model["caps"] = info["capabilities"]
        for key, value in _dict(info.get("model_info")).items():
            if str(key).endswith(".context_length") and ctx_number(value):
                model["max_ctx"] = int(value)
        d = _dict(info.get("details"))
        model["params"] = model["params"] or d.get("parameter_size")
        model["family"] = model["family"] or d.get("family")
        found = re.search(r"^\s*num_ctx\s+(\d+)", str(info.get("parameters") or ""), re.M)
        model["num_ctx"] = int(found.group(1)) if found else None     # the Modelfile's own: every request gets it
        return model

    def version(self):
        """(major, minor, patch) of the server, or None when it does not say (a development build says 0.0.0)."""
        found = re.match(r"v?(\d+)\.(\d+)(?:\.(\d+))?", str(call(self.url, "/api/version").get("version") or ""))
        numbers = tuple(int(n or 0) for n in found.groups()) if found else None
        return None if numbers == (0, 0, 0) else numbers

    def load_default(self, model_id, keep_alive, timeout):
        """Load the model with no options, so with exactly the context a request that names none gets (the
        Anthropic-compatible endpoint cannot name one)."""
        body = {"model": model_id, "stream": False}
        if keep_alive:
            body["keep_alive"] = keep_alive
        call(self.url, "/api/generate", body, timeout=timeout)

    def unload(self, model_id, timeout):
        call(self.url, "/api/chat", {"model": model_id, "messages": [], "keep_alive": 0}, timeout=timeout)


class LMStudio(Backend):
    name = "lmstudio"
    probe_path = "/api/v1/models"

    def __init__(self, url=None):
        self.binary = find_lms()
        self.daemon_was = self.daemon_status()     # before any other command, which might bring the daemon up
        self.daemon_attempted = False
        self.running_port = None            # the port `lms` says its server runs on, when it runs
        self.started_port = None            # the port this run started it on
        self.app = None                     # the LM Studio app this run opened: its ProcessIdentity
        self.app_left = None                # why an app that may have been opened was not closed
        status = {}
        if self.binary:
            status = cli_json(run_cli(self.binary, ["server", "status", "--json", "--quiet"])[1])
        port = status.get("port")
        port = port if isinstance(port, int) and 0 < port < 65536 else None
        if status.get("running") is True:
            self.running_port = port or LMSTUDIO_PORT
        url = loopback_url(url, "lmstudio_url", LMSTUDIO_PORT) if url else \
            "http://127.0.0.1:%d" % (port or LMSTUDIO_PORT)
        Backend.__init__(self, url)

    def daemon_status(self):
        """'running' | 'not-running' | None when unknown (no lms, or one without daemon commands)."""
        if not self.binary:
            return None
        rc, out, _ = run_cli(self.binary, ["daemon", "status", "--json"])
        status = cli_json(out).get("status")
        return status if status in ("running", "not-running") else None

    def managed(self):
        """The server at this address is the one `lms` manages: it reported that port while it ran, or this run
        started it there. Another program on another port is not what LM Link and `lms link` speak for."""
        port = urlsplit(self.url).port
        return bool(port) and port in (self.running_port, self.started_port)

    def start(self):
        if not self.binary:
            raise Unavailable("LM Studio's server is not running at %s and the lms program was not found" % self.url)
        if self.running_port:       # it runs, but not where this run looks: not ours to start or stop
            raise Unavailable("LM Studio's server runs on port %d and does not answer at %s (profile lmstudio_url)"
                              % (self.running_port, self.url))
        if self.daemon_was == "not-running":
            self.daemon_attempted = True
            run_cli(self.binary, ["daemon", "up"])
        before = time.time()
        self.attempted = True       # even a failed start may have opened the server or the app
        rc = run_cli(self.binary, ["server", "start", "--port", str(urlsplit(self.url).port)])[0]
        if self.daemon_was == "not-running":
            self.note_app(before)
        if rc != 0 or not wait_up(self.up):
            self.stop()
            raise Unavailable("`lms server start` did not bring up a server at %s" % self.url)
        self.started = True
        self.started_port = urlsplit(self.url).port

    def note_app(self, before):
        """Without a headless daemon `lms server start` opens LM Studio itself: `lms daemon status --json` then says
        {"status": "running", "pid": …, "isDaemon": false}, and `lms daemon down` refuses ("exit LM Studio to stop it").
        The app was not running before this run, so this run ends it: but only a process seen starting right now, by its
        id and creation time. What cannot be shown to be this run's is left running, and said so."""
        state = cli_json(run_cli(self.binary, ["daemon", "status", "--json"])[1])
        if state.get("status") == "not-running":
            return
        pid = state.get("pid")
        if state.get("status") != "running":
            self.app_left = "its status could not be read"
        elif state.get("isDaemon") is True:
            return                  # a headless daemon: `lms daemon down` ends it
        elif not isinstance(pid, int) or isinstance(pid, bool) or pid <= 0 or pid == os.getpid():
            self.app_left = "its status names no process"
        else:
            found = process_identity(pid)
            if found is not None and found.created >= before - 2:
                self.app = found
            else:
                self.app_left = "it was not shown to start with this run"
                if found is not None:
                    found.close()

    def stop(self):
        try:
            if self.attempted:
                run_cli(self.binary, ["server", "stop"], timeout=CLEAN_CLI_TIMEOUT)
            if self.daemon_attempted or (self.attempted and self.daemon_was == "not-running"):
                run_cli(self.binary, ["daemon", "down"], timeout=CLEAN_CLI_TIMEOUT)
            self.close_app()
        finally:
            if self.app is not None:
                self.app.close()
                self.app = None
        if self.attempted:
            self.verify_down()
        self.attempted = self.started = self.daemon_attempted = False

    def close_app(self):
        if self.app is not None:
            if self.app.kill_tree():
                log("LM Studio's app, which this run opened, was closed")
            else:
                log("LM Studio's app was not closed: the process recorded for it has ended or changed")
        elif self.app_left:
            log("LM Studio's app may be running and was left running (%s)" % self.app_left)
        self.app_left = None

    def link_state(self):
        """LM Link, which may serve a localhost request on another device: 'off' only when `lms` clearly says so, else
        'on' or 'unknown'. JSON: `enabled` decides; else a status of disabled or off; "offline" counts only with no
        peers and no device (LM Studio 0.4.32: {"status": "offline", "issues": ["notLoggedIn"], "peers": [],
        "deviceIdentifier": null}). Text: an off phrase and no on phrase."""
        if not self.binary:
            return "unknown"
        for args in (["link", "status", "--json"], ["link", "status"]):
            rc, out, err = run_cli(self.binary, args)
            if rc != 0:
                continue
            data = cli_json(out)
            if data:
                if isinstance(data.get("enabled"), bool):
                    return "on" if data["enabled"] else "off"
                word = str(data.get("status") or data.get("state") or "").lower().replace("_", " ").replace("-", " ")
                if word in ("disabled", "off", "not enabled"):
                    return "off"
                if word == "offline":
                    peers = data.get("peers")
                    idle = (peers is None or peers == []) and data.get("deviceIdentifier") is None
                    return "off" if idle else "unknown"
                return "on" if word in ("enabled", "on", "connected", "online") else "unknown"
            text = (out + "\n" + err).lower()
            if re.search(r"(?<!not )(?<!not-)\b(enabled|connected|online)\b", text):
                return "on"
            if (re.search(r"\blm ?link (?:is )?not running\b", text) or re.search(r"\b(?:disabled|not enabled)\b", text)
                    or re.search(r"^\s*(?:(?:lm ?link(?: status)?|status|state)\s*)?(?::|is)?\s*off\b", text, re.M)):
                return "off"            # "LM Link not running because you are not logged in."
        return "unknown"

    def _instances(self, entry):
        return [(str(i["id"]), int(ctx_number(_dict(i.get("config")).get("context_length")) or 0))
                for i in _dicts(entry.get("loaded_instances")) if i.get("id")]

    def models(self):
        out = []
        for m in _dicts(call(self.url, "/api/v1/models", timeout=30).get("models")):
            key = str(m.get("key") or "")
            if not key:
                continue
            caps = _dict(m.get("capabilities"))
            instances = self._instances(m)
            best = max(instances, key=lambda i: i[1]) if instances else (None, 0)
            reasoning = _dict(caps.get("reasoning"))
            options = reasoning.get("allowed_options")
            names = [n for n, on in (("tools", caps.get("trained_for_tool_use")), ("vision", caps.get("vision")),
                                     ("thinking", reasoning)) if on]
            out.append({"id": key, "names": {key}, "size": size_number(m.get("size_bytes")),
                        "params": m.get("params_string"), "quant": _dict(m.get("quantization")).get("name"),
                        "max_ctx": ctx_number(m.get("max_context_length")), "family": m.get("architecture"),
                        "type": m.get("type"), "caps": names,
                        "reasoning": [str(o) for o in options] if isinstance(options, list) else [],
                        "cloud": False, "loaded": bool(instances), "loaded_ctx": best[1], "instance": best[0],
                        "ownership_known": True})
        return out

    def serves_messages(self):
        """Whether the server has the Anthropic-compatible /v1/messages (LM Studio 0.4.1 and newer). An empty request
        is refused by one that has it; one that does not says 404, or 200 with "Unexpected endpoint"."""
        try:
            out = call(self.url, "/v1/messages", {}, timeout=30)
        except ServerError as ex:
            return ex.status not in (404, 405)
        return "unexpected endpoint" not in str(out.get("error") or "").lower()

    def find(self, model_id):
        return next((m for m in self.models() if m["id"] == model_id), None)

    def instances(self, model_id, timeout=30):
        """[(instance id, context)] of the model now loaded."""
        for m in _dicts(call(self.url, "/api/v1/models", timeout=timeout).get("models")):
            if str(m.get("key") or "") == model_id:
                return self._instances(m)
        return []

    def load(self, model_id, ctx, timeout):
        return call(self.url, "/api/v1/models/load",
                    {"model": model_id, "context_length": ctx, "echo_load_config": True}, timeout=timeout)

    def unload(self, instance_id, timeout):
        call(self.url, "/api/v1/models/unload", {"instance_id": instance_id}, timeout=timeout)


def backend(name, url=None):
    return Ollama(url) if name == "ollama" else LMStudio(url)


# ───────── memory ─────────

def params_billions(text):
    """'8.0B' → 8.0, '567M' → 0.567, '8x7B' → 56.0; None when it cannot be read (or is not believable)."""
    m = re.match(r"\s*(?:(\d{1,4})\s*x\s*)?(\d{1,9}(?:\.\d{1,9})?)\s*([kmbt])", str(text or ""), re.I)
    if not m:
        return None
    scale = {"k": 1e-6, "m": 1e-3, "b": 1.0, "t": 1e3}[m.group(3).lower()]
    value = int(m.group(1) or 1) * float(m.group(2)) * scale
    return value if value <= 1e5 else None


def need_gb(size_bytes, ctx, params):
    """The memory a model takes: its weights and some overhead, plus the KV cache of the context. A negative number
    never lowers it."""
    billions = params_billions(params)
    per_1024 = 0.15 if billions is None else 0.1 if billions <= 14 else 0.2
    return max(0.0, float(size_bytes)) * 1.15 / GIB + per_1024 * max(0, ctx) / 1024.0


def apple_silicon():
    return sys.platform == "darwin" and platform.machine() == "arm64"


def free_vram_gb():
    tool = shutil.which("nvidia-smi")
    if not tool or apple_silicon():
        return 0.0
    rc, out, _ = run_cli(tool, ["--query-gpu=memory.free", "--format=csv,noheader,nounits"], timeout=20)
    if rc != 0:
        return 0.0
    return sum(int(line) for line in out.split() if line.isdigit()) / 1024.0


def free_ram_bytes():
    """Memory available to a new program, or None when it cannot be measured."""
    try:
        if os.name == "nt":
            import ctypes

            class Status(ctypes.Structure):
                _fields_ = [("dwLength", ctypes.c_ulong), ("dwMemoryLoad", ctypes.c_ulong)] + [
                    (n, ctypes.c_ulonglong) for n in (
                        "ullTotalPhys", "ullAvailPhys", "ullTotalPageFile", "ullAvailPageFile", "ullTotalVirtual",
                        "ullAvailVirtual", "ullAvailExtendedVirtual")]

            status = Status()
            status.dwLength = ctypes.sizeof(status)
            ok = ctypes.WinDLL("kernel32").GlobalMemoryStatusEx(ctypes.byref(status))
            return status.ullAvailPhys if ok else None
        if sys.platform == "darwin":
            rc, out, _ = run_cli("vm_stat", [], timeout=20)
            page = re.search(r"page size of (\d+) bytes", out)
            pages = [int(n) for n in re.findall(r"Pages (?:free|inactive|speculative|purgeable):\s+(\d+)", out)]
            return int(page.group(1)) * sum(pages) if rc == 0 and page and pages else None
        with open("/proc/meminfo", encoding="ascii", errors="replace") as f:
            found = re.search(r"^MemAvailable:\s+(\d+) kB", f.read(), re.M)
        return int(found.group(1)) * 1024 if found else None
    except (OSError, ValueError, AttributeError):
        return None


def free_memory(reserve_gb):
    """(free VRAM, free RAM above the reserve) in GB; the second is None when RAM cannot be measured. In the self-test
    (ORCH_TESTING) ORCH_LOCAL_FREE_GB stands for the measurement: 'RAM' or 'VRAM+RAM', the reserve already off."""
    fake = os.environ.get("ORCH_LOCAL_FREE_GB") if os.environ.get("ORCH_TESTING") else None
    if fake:
        parts = [float(x) for x in fake.split("+")]
        return (parts[0], parts[1]) if len(parts) > 1 else (0.0, parts[0])
    ram = free_ram_bytes()
    return free_vram_gb(), None if ram is None else max(0.0, ram / GIB - reserve_gb)


def fit(need, vram, ram):
    """'GPU' | 'GPU+RAM' | 'no'. On Apple silicon the GPU uses the RAM."""
    ram = ram or 0.0
    if need <= (ram if apple_silicon() else vram):
        return "GPU"
    return "GPU+RAM" if need <= vram + ram else "no"


# ───────── one local run at a time ─────────

class RunLock(object):
    """An interprocess lock the OS releases when the process ends; taking it never waits."""

    def __init__(self, path):
        self.path, self.file = path, None

    def __enter__(self):
        self.path.parent.mkdir(parents=True, exist_ok=True)
        f = self.path.open("a+b")
        try:
            f.seek(0, os.SEEK_END)
            if f.tell() == 0:
                f.write(b"\0")
                f.flush()
            f.seek(0)
            if os.name == "nt":
                import msvcrt
                msvcrt.locking(f.fileno(), msvcrt.LK_NBLCK, 1)
            else:
                import fcntl
                fcntl.flock(f.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
        except OSError:
            f.close()
            raise Unavailable("another local run is in progress")
        self.file = f
        return self

    def __exit__(self, *exc):
        self.file.close()
        return False
