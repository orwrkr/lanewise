echo "── local lane: models on this machine (fake Ollama and LM Studio on localhost)"
# No real server, model or download: ORCH_OLLAMA_BIN and ORCH_LMS_BIN name fakes, the servers are a small HTTP server
# on two free localhost ports, and ORCH_LOCAL_FREE_GB (read only with ORCH_TESTING) stands for the free memory.
# Here: the single request (--input). Agent runs are in 55-local-agent, which uses the same fakes.
LD="$T/local"; mkdir -p "$LD"
cat > "$T/fakebin/fake_local.py" <<'EOF'
import json, os, signal, subprocess, sys, threading, time, urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
D = os.environ["FAKE_LOCAL_DIR"]
GIB = 1024 ** 3


def read(name, default=None):
    try:
        with open(os.path.join(D, name), encoding="utf-8") as f:
            return json.load(f)
    except (OSError, ValueError):
        return default


def put(name, value):
    with open(os.path.join(D, name), "w", encoding="utf-8") as f:
        json.dump(value, f)


LOCK = threading.Lock()


def model(name, gib, params, caps, **more):
    return dict({"name": name, "model": name, "size": int(gib * GIB), "capabilities": caps,
                 "details": {"family": "llama", "parameter_size": params, "quantization_level": "Q4_K_M"}}, **more)


THINKS = ["completion", "tools", "thinking"]
TAGS = [model("small:7b", 4, "7B", THINKS), model("mid:13b", 9, "13B", ["completion"]),
        model("big:70b", 40, "70B", ["completion"]), model("gpt-oss:20b", 4, "20B", THINKS),
        model("plain:latest", 4, "7B", ["completion"]),
        model("far:cloud", 0, "70B", ["completion"], remote_model="far", remote_host="https://ollama.invalid"),
        dict(model("neg:7b", 4, "7B", ["completion"]), size=-4 * GIB),             # numbers a server should never send
        dict(model("hugesize:7b", 4, "7B", ["completion"]), size="__HUGE__"),
        model("bigctx:7b", 4, "7B", ["completion"])]
LM = [{"key": "vendor/small-7b", "type": "llm", "architecture": "llama", "size_bytes": 4 * GIB, "params_string": "7B",
       "quantization": {"name": "Q4_K_M"}, "max_context_length": 32768,
       "capabilities": {"vision": False, "trained_for_tool_use": True,
                        "reasoning": {"allowed_options": ["off", "low", "medium", "high"], "default": "medium"}}},
      {"key": "vendor/embed", "type": "embedding", "size_bytes": GIB, "max_context_length": 2048},
      {"key": "vendor/neg", "type": "llm", "size_bytes": -GIB, "max_context_length": 32768},
      {"key": "vendor/hugectx", "type": "llm", "size_bytes": 4 * GIB, "params_string": "7B", "max_context_length": "__HUGE__"}]
ANSWER = "STATUS: DONE\nANSWER-MARKER"


class Handler(BaseHTTPRequestHandler):
    kind = ""

    def log_message(self, *args):
        pass

    def reply(self, value, status=200, headers=()):
        data = json.dumps(value).encode("utf-8").replace(b'"__HUGE__"', b"1e400")     # a number no float holds
        self.send_response(status)
        for k, v in headers:
            self.send_header(k, v)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        try:
            self.wfile.write(data)
        except OSError:
            pass                                    # the client gave up (the time-limit test)

    def handle_one(self, method):
        body = None
        if method == "POST":
            body = json.loads(self.rfile.read(int(self.headers["Content-Length"])).decode("utf-8"))
        if self.path == "/__shutdown":
            self.reply({})
            threading.Thread(target=self.server.shutdown, daemon=True).start()
            return
        if self.path == "/__up":
            return self.reply({})
        with open(os.path.join(D, self.kind + ".jsonl"), "a", encoding="utf-8") as f:
            f.write(json.dumps({"method": method, "path": self.path, "body": body}) + "\n")
        redirect = read("redirect")
        if redirect and self.kind == "ollama" and self.path == "/api/tags":
            return self.reply({}, 302, [("Location", redirect)])
        getattr(self, self.kind)(method, body or {})

    def do_GET(self):
        self.handle_one("GET")

    def do_POST(self):
        self.handle_one("POST")

    def ollama(self, method, body):
        loaded = read("ollama-loaded", {})
        if self.path == "/api/version":
            return self.reply({"version": read("ollama-version", "0.40.0")})
        if self.path == "/api/generate":      # a load: the request's num_ctx, else the Modelfile's, else the server's
            ctx = read("ollama-num-ctx") or int(os.environ.get("OLLAMA_CONTEXT_LENGTH")
                                                or read("ollama-default-ctx", 4096))
            loaded[body["model"]] = (body.get("options") or {}).get("num_ctx", ctx)
            put("ollama-loaded", loaded)
            return self.reply({"done": True})
        if self.path == "/api/tags":
            return self.reply({"models": TAGS})
        if self.path == "/api/ps":
            if read("ollama-ps") == "malformed":
                return self.reply({"models": "unavailable"})
            return self.reply({"models": [{"model": m, "context_length": c} for m, c in loaded.items()]})
        if self.path == "/api/show":
            hit = [m for m in TAGS if m["name"] == body["model"]][0]
            num_ctx = read("ollama-num-ctx")
            return self.reply(dict({k: hit[k] for k in ("capabilities", "details")},
                                   parameters="temperature 0.7\nnum_ctx                        %d" % num_ctx if num_ctx else "",
                                   model_info={"llama.context_length": "__HUGE__" if hit["name"] == "bigctx:7b"
                                               else read("ollama-max-ctx", 40960)}))
        if self.path == "/api/chat" and not body["messages"]:
            loaded.pop(body["model"], None)
            put("ollama-loaded", loaded)
            return self.reply({"done": True})
        if self.path == "/api/chat" and read("ollama-chat-error"):
            return self.reply({"error": read("ollama-chat-error")}, 500)
        if self.path == "/api/chat":
            loaded[body["model"]] = body["options"]["num_ctx"]
            put("ollama-loaded", loaded)
            time.sleep(read("slow", 0))
            return self.reply({"message": {"content": "<think>THINKING-TEXT</think>\n" + ANSWER,
                                           "thinking": "THINKING-TEXT"},
                               "done_reason": read("done_reason", "stop"),
                               "prompt_eval_count": read("ollama-input-tokens", 123), "eval_count": 45,
                               "total_duration": 2000000000, "load_duration": 500000000, "eval_duration": 1500000000})
        self.reply({"error": "no such endpoint"}, 404)

    def lmstudio(self, method, body):
        """Stateful: lm-loaded holds {model: [[instance id, context]]}; a load adds an instance, an unload removes it."""
        if self.path == "/v1/messages":       # the Anthropic-compatible endpoint; an older LM Studio has none
            if read("lm-messages") == "old":
                return self.reply({"error": "Unexpected endpoint or method. (POST /v1/messages)"})
            if body.get("messages") and read("lm-messages-usage"):      # one usage per request, the last one repeated
                left = read("lm-messages-usage")
                if len(left) > 1:
                    with open(os.path.join(D, "lm-messages-usage"), "w", encoding="utf-8") as f:
                        json.dump(left[1:], f)
                return self.reply({"type": "message", "content": [], "usage": left[0]})
            return self.reply({"type": "error", "error": {"type": "invalid_request_error", "message": "no model"}}, 400)
        if self.path == "/api/v1/models":
            loaded, top = read("lm-loaded", {}), read("lm-max-ctx")      # lm-max-ctx: vendor/small-7b's maximum
            return self.reply({"models": [dict(m, loaded_instances=[
                {"id": i, "config": {"context_length": c}} for i, c in loaded.get(m["key"], [])],
                **({"max_context_length": top} if top and m["key"] == "vendor/small-7b" else {})) for m in LM]})
        if self.path == "/api/v1/models/load":
            time.sleep(read("lm-load-slow", 0))
            with LOCK:
                loaded = read("lm-loaded", {})
                instances = loaded.setdefault(body["model"], [])
                if read("lm-load-mode") == "existing" and instances:     # names an instance that was there already
                    name, ctx = instances[0]
                    return self.reply({"instance_id": name, "load_time_seconds": 0.1, "status": "loaded",
                                       "load_config": {"context_length": read("lm-load-ctx", ctx)}})
                count = read("lm-counter", 0) + 1
                put("lm-counter", count)
                ctx = read("lm-load-ctx", body["context_length"])
                instances.append(["inst-%d" % count, ctx])
                put("lm-loaded", loaded)
            return self.reply({"instance_id": "inst-%d" % count, "load_time_seconds": 1.5, "status": "loaded",
                               "load_config": {"context_length": ctx}})
        if self.path == "/api/v1/models/unload":
            if read("lm-unload-slow"):
                put("lm-unload-asked", True)
                time.sleep(read("lm-unload-slow"))
            if read("lm-unload-error"):
                return self.reply({"error": "busy"}, 500)
            with LOCK:
                loaded = read("lm-loaded", {})
                for key in loaded:
                    loaded[key] = [i for i in loaded[key] if i[0] != body["instance_id"]]
                put("lm-loaded", loaded)
            return self.reply({"instance_id": body["instance_id"]})
        if self.path == "/api/v1/chat":
            if not any(i[0] == body["model"] for v in read("lm-loaded", {}).values() for i in v):
                return self.reply({"error": "no such instance"}, 404)
            if read("lm-chat-error"):
                return self.reply({"error": read("lm-chat-error")}, 500)
            return self.reply({"output": [{"type": "reasoning", "content": "THINKING-TEXT"},
                                          {"type": "message", "content": ANSWER}],
                               "stats": {"input_tokens": read("lm-input-tokens", 100), "total_output_tokens": 30,
                                         "reasoning_output_tokens": 5, "tokens_per_second": 20.0,
                                         "time_to_first_token_seconds": 0.5}})
        self.reply({"error": "no such endpoint"}, 404)


def serve(kind, port):
    time.sleep(float(os.environ.get("FAKE_SERVE_DELAY", "0")))      # a server that is slow to come up
    Handler.kind = kind
    ThreadingHTTPServer.daemon_threads = True
    ThreadingHTTPServer(("127.0.0.1", port), Handler).serve_forever()


def get(port, path):
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
    try:
        opener.open("http://127.0.0.1:%d%s" % (port, path), timeout=3).read()
        return True
    except OSError:
        return False


def detached():
    return {"creationflags": 0x200 | 0x08000000} if os.name == "nt" else {"start_new_session": True}


def spawn_idle():
    """A process that does nothing for 15 minutes: stands for LM Studio's app, or for a program that is not this run's."""
    return subprocess.Popen([sys.executable, "-c", "import time; time.sleep(900)"], stdin=subprocess.DEVNULL,
                            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, **detached())


def alive(pid):
    if os.name == "nt":
        import ctypes
        from ctypes import wintypes
        k32 = ctypes.WinDLL("kernel32")
        k32.OpenProcess.restype = wintypes.HANDLE
        handle = k32.OpenProcess(0x100000, False, pid)
        if not handle:
            return False
        running = k32.WaitForSingleObject(wintypes.HANDLE(handle), 0) == 0x102
        k32.CloseHandle(wintypes.HANDLE(handle))
        return running
    try:
        with open("/proc/%d/stat" % pid, "rb") as f:
            return f.read().decode("ascii", "replace").rsplit(")", 1)[1].split()[0] not in ("Z", "X")
    except OSError:
        pass
    try:
        os.kill(pid, 0)
    except OSError:
        return False
    return True


def ollama_cli(args):
    put("ollama-env", {k: os.environ.get(k) for k in ("OLLAMA_HOST", "OLLAMA_NO_CLOUD", "OLLAMA_DEBUG",
                                                       "OLLAMA_CONTEXT_LENGTH")})
    if args != ["serve"] or os.environ.get("FAKE_OLLAMA") == "fail":
        return 3
    if os.environ.get("FAKE_OLLAMA") == "slow":
        time.sleep(3)
    serve("ollama", int(os.environ["OLLAMA_HOST"].rsplit(":", 1)[1]))


def lms_cli(args):
    with open(os.path.join(D, "lms.log"), "a", encoding="utf-8") as f:
        f.write(" ".join(args) + "\n")
    port = int(os.environ["FAKE_LMS_PORT"])
    app = os.environ.get("FAKE_LMS_APP", "")        # "": a headless daemon; else LM Studio's app, with no daemon:
    survivor = os.environ.get("FAKE_SURVIVOR_PID")  # own | foreign | nopid | statusfail | swap
    if args[:2] == ["daemon", "status"]:
        state = {"status": read("daemon", "not-running")}
        if state["status"] == "running":
            if app == "statusfail":
                return 1
            state["isDaemon"] = not app
            pid = read("app-pid") if app in ("own", "swap") else survivor
            if app == "swap" and read("status-seen"):
                pid = survivor                      # a later answer names another process
            put("status-seen", True)
            if app != "nopid" and pid:
                state["pid"] = int(pid)
        print(json.dumps(state))
    elif args[:2] == ["daemon", "up"]:
        if app:
            return 1
        put("daemon", "running")
    elif args[:2] == ["daemon", "down"]:
        if app:
            print("exit LM Studio to stop it", file=sys.stderr)
            return 1
        put("daemon", "not-running")
    elif args[:2] == ["server", "status"]:
        print(json.dumps({"running": get(port, "/__up"), "port": port}))
    elif args[:2] == ["server", "start"]:
        port = int(args[args.index("--port") + 1])
        mode = os.environ.get("FAKE_LMS_START", "")
        if app:
            put("daemon", "running")                # the app opened itself
            if app in ("own", "swap"):
                put("app-pid", spawn_idle().pid)
        subprocess.Popen([sys.executable, os.path.abspath(__file__), "serve", "lmstudio", str(port)],
                         stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                         env=dict(os.environ, FAKE_SERVE_DELAY="3" if mode == "slow" else "0"), **detached())
        if mode == "slow":
            return 0                                # answers 3 s later
        for _ in range(100):
            if get(port, "/__up"):
                break
            time.sleep(0.1)
        if mode == "fail":                          # the server is up, the command says it failed
            for stream in (sys.stdout, sys.stderr):
                print(os.environ.get("FAKE_CLI_MARKER", "start failed"), file=stream)
            return 1
        return 0
    elif args[:2] == ["server", "stop"]:
        if os.environ.get("FAKE_LMS_STOP") != "ignore":
            get(port, "/__shutdown")
    elif args[:2] == ["link", "status"]:
        link = os.environ.get("FAKE_LINK", "off")
        as_json = "--json" in args
        if link in ("off", "on") and as_json:
            print(json.dumps({"enabled": link == "on"}))
        elif link == "text-off":
            if as_json:
                return 1
            print("LM Link is disabled on this device. Run `lms link enable` to enable it.")
        elif link == "offline":         # LM Studio 0.4.32, not logged in to LM Link
            print(json.dumps({"status": "offline", "issues": ["notLoggedIn"], "peers": [], "deviceIdentifier": None})
                  if as_json else "LM Link not running because you are not logged in. Use lms login to login.")
        elif link == "offline-text":
            if as_json:
                return 1
            print("LM Link not running because you are not logged in. Use lms login to login.")
        else:
            print("LM Link status: something new")
    else:
        return 2
    return 0


if __name__ == "__main__":
    if sys.argv[1] == "serve":
        serve(sys.argv[2], int(sys.argv[3]))
    elif sys.argv[1] == "spawn":
        print(spawn_idle().pid)
    elif sys.argv[1] == "alive":
        sys.exit(0 if alive(int(sys.argv[2])) else 1)
    elif sys.argv[1] == "kill":
        try:
            os.kill(int(sys.argv[2]), signal.SIGTERM)
        except OSError:
            pass
EOF
cat > "$T/fakebin/fake_ollama.py" <<'EOF'
import sys
import fake_local
sys.exit(fake_local.ollama_cli(sys.argv[1:]))
EOF
cat > "$T/fakebin/fake_lms.py" <<'EOF'
import sys
import fake_local
sys.exit(fake_local.lms_cli(sys.argv[1:]))
EOF
read -r OPORT LPORT L2PORT <<<"$($PY -c 'import socket
s = [socket.socket(), socket.socket(), socket.socket()]
for x in s: x.bind(("127.0.0.1", 0))
print(*[x.getsockname()[1] for x in s])' | tr -d '\r')"
export FAKE_LOCAL_DIR FAKE_LMS_PORT="$LPORT" ORCH_OLLAMA_BIN ORCH_LMS_BIN OLLAMA_HOST="127.0.0.1:$OPORT" FAKE_SURVIVOR_PID
FAKE_LOCAL_DIR="$(native "$LD")"
ORCH_OLLAMA_BIN="$(native "$T/fakebin/fake_ollama.py")"
ORCH_LMS_BIN="$(native "$T/fakebin/fake_lms.py")"
export ORCH_TESTING=1 ORCH_LOCAL_FREE_GB="8+4"
FAKE_PY="$(native "$T/fakebin/fake_local.py")"
lalive() { $PY "$FAKE_PY" alive "$1"; }       # a process of this machine that is running (a zombie is not)
FAKE_SURVIVOR_PID="$($PY "$FAKE_PY" spawn | tr -d '\r')"     # a program that is not a run's: nothing may end it
lget() {   # lget <port> <name>: GET /<name> of a fake server (no slash in the argument: Git Bash rewrites those)
  $PY -c 'import sys, urllib.request as u
u.build_opener(u.ProxyHandler({})).open("http://127.0.0.1:%s/%s" % (sys.argv[1], sys.argv[2]), timeout=3).read()' "$1" "$2" 2>/dev/null
}
LSERVERS=""
lserve() {   # lserve ollama|lmstudio <port>: a server that was up before the run
  $PY "$FAKE_PY" serve "$1" "$2" &
  eval "LSRV_$2=$!"
  LSERVERS="$LSERVERS $!"
  local i; for i in $(seq 1 50); do lget "$2" __up && return 0; sleep 0.2; done
  bad "the fake $1 server did not start"
}
lstop() {   # lstop <port>: shut a fake server down and reap it
  local v="LSRV_$1" pid i; pid="${!v:-}"
  lget "$1" __shutdown
  [[ -n "$pid" ]] || return 0
  for i in $(seq 1 50); do kill -0 "$pid" 2>/dev/null || break; sleep 0.1; done
  kill -0 "$pid" 2>/dev/null && kill "$pid" 2>/dev/null
  wait "$pid" 2>/dev/null
  LSERVERS="${LSERVERS/ $pid/}"
}
lreset() {
  rm -f "$LD"/*.jsonl "$LD/lms.log" "$LD"/ollama-loaded "$LD"/lm-loaded "$LD"/daemon "$LD"/ollama-env "$LD"/lm-counter \
    "$LD"/lm-load-mode "$LD"/lm-load-ctx "$LD"/lm-load-slow "$LD"/lm-input-tokens "$LD"/lm-chat-error "$LD"/ollama-ps \
    "$LD"/ollama-input-tokens "$LD"/ollama-chat-error "$LD"/app-pid "$LD"/status-seen "$LD"/ollama-version \
    "$LD"/ollama-num-ctx "$LD"/ollama-default-ctx "$LD"/lm-messages "$LD"/ollama-max-ctx "$LD"/lm-max-ctx \
    "$LD"/lm-unload-error
}
# lstate '<python expr over s: the instances the fake LM Studio holds, {model: [[id, context]]}>' 'name'
lstate() {
  $PY -c 'import json, os, sys
try:
    s = json.load(open(os.path.join(sys.argv[1], "lm-loaded"), encoding="utf-8"))
except OSError:
    s = {}
sys.exit(0 if eval(sys.argv[2], dict(globals())) else 1)' "$FAKE_LOCAL_DIR" "$1" && ok "$2" \
    || { bad "$2"; cat "$LD/lm-loaded" 2>/dev/null; }
}
# lcheck '<python expr over o (Ollama requests), l (LM Studio requests), chats, unloads, lchats>' 'name'
lcheck() {
  $PY -c 'import json, os, sys
def reqs(name):
    p = os.path.join(sys.argv[1], name)
    return [json.loads(x) for x in open(p, encoding="utf-8")] if os.path.exists(p) else []
o, l = reqs("ollama.jsonl"), reqs("lmstudio.jsonl")
chats = [r["body"] for r in o if r["path"] == "/api/chat" and r["body"]["messages"]]
unloads = [r["body"] for r in o if r["path"] == "/api/chat" and not r["body"]["messages"]]
lchats = [r["body"] for r in l if r["path"] == "/api/v1/chat"]
sys.exit(0 if eval(sys.argv[2], dict(globals())) else 1)' "$FAKE_LOCAL_DIR" "$1" && ok "$2" \
    || { bad "$2"; cat "$LD"/*.jsonl 2>/dev/null | cut -c1-600; }
}
rundir() { local d; d="$(sed -n 's/^-- files: \(.*\)output\.md.*/\1/p' <<<"$1" | tr -d '\r')"; printf '%s' "${d//\\//}"; }
printf 'CLIENT-SECRET-LINE one\nsecond line\n' > secret.log
$PY -c 'print("word " * 9000)' > big.txt
lreset

# without a model the lane is unavailable, and saying so blocks nothing
out=$($ORCH run local --task "no model" "x"); expect_rc 75 $? "no local model set → exit 75"
contains "$out" "PROFILE_OFF local" "…as PROFILE_OFF"
contains "$out" "orch local scan" "…names orch local scan"
contains "$out" "orch profile set local" "…and how to set a model"
lacks "$($ORCH quota show)" "local" "…without an availability block"
out=$($ORCH status); lacks "$out" "Local models" "status: no local models line without models"

$ORCH profile set local box --opt small=ollama:small:7b --opt medium=lmstudio:vendor/small-7b >/dev/null
$ORCH profile use local box --default >/dev/null
out=$($ORCH status)
contains "$(flat "$out")" "Local models small ollama:small:7b medium lmstudio:vendor/small-7b what runs on this machine: orch local scan" "status names the local models"
out=$($ORCH doctor)
contains "$out" "✔ Ollama (local lane) .*fake_ollama.py" "doctor: the ollama program found"
contains "$out" "✔ LM Studio lms (local) .*fake_lms.py" "doctor: the lms program found"
lcheck 'not o and not l' "status and doctor ask no server"
[[ ! -e "$LD/ollama-env" ]] && ok "status and doctor start no server" || bad "a server was started by status or doctor"

# scan: without --start nothing is started
out=$($ORCH local scan)
contains "$out" "Ollama: down" "scan: Ollama down"
contains "$out" "LM Studio: down" "scan: LM Studio down"
[[ ! -e "$LD/ollama-env" ]] && ! grep -q 'server start' "$LD/lms.log" && ok "scan without --start starts nothing" || bad "scan started a server"
out=$($ORCH local scan --start --json); expect_rc 0 $? "scan --start --json"
$PY -c 'import json, sys
d = json.loads(sys.argv[1])
b = {x["backend"]: x for x in d["backends"]}
m = {y["id"]: y for x in d["backends"] for y in x["models"]}
assert b["ollama"]["started"] and b["lmstudio"]["started"], d
fits = {k: m[k]["fit"] for k in m}
assert fits["ollama:small:7b"] == "GPU" and fits["ollama:mid:13b"] == "GPU+RAM" and fits["ollama:big:70b"] == "no", fits
assert fits["ollama:far:cloud"] == "cloud — never used" and m["ollama:far:cloud"]["cloud"], fits
s = m["ollama:small:7b"]
assert s["tools"] and s["reasoning"] and s["max_ctx"] == 40960 and s["params"] == "7B" and not s["loaded"], s
assert m["lmstudio:vendor/small-7b"]["fit"] == "GPU" and not m["lmstudio:vendor/embed"]["chat"], m
assert d["profile"]["small"] == "ollama:small:7b" and b["lmstudio"]["lm_link"] == "off", d' "$out" \
  && ok "scan: both backends, the fit estimate, the cloud model, the profile" || { bad "scan --json"; echo "$out"; }
! lget "$OPORT" __up && ! lget "$LPORT" __up && ok "scan --start stops what it started" || bad "a scanned server is still up"
grep -q 'daemon down' "$LD/lms.log" && ok "…and the LM Studio daemon it brought up" || bad "the daemon was left up"
out=$($ORCH local scan --start)
contains "$out" "ollama:far:cloud · cloud — never used" "scan text: a cloud model is never used"
contains "$out" "ollama:small:7b · 4.0 GB · 7B Q4_K_M · ctx 40960 · tools, reasoning · fits: GPU" "scan text: a model line"
contains "$out" "orch profile set local <name> --opt small=<backend>:<id>" "scan text: the commands to set the models"

# an Ollama run with the server down: started, asked once, unloaded, stopped
lreset
out=$($ORCH run local --input app.txt --model small --effort low --input app.txt --input 'secret.*' --task "ollama run" "Summarize the files"); rc=$?
expect_rc 0 $rc "run on Ollama"
contains "$out" "\[OK\] loc-.* · Local@box ollama:small:7b effort=low mode=analysis" "header: the model that ran"
contains "$out" "ANSWER-MARKER" "the answer is printed"
lacks "$out" "THINKING-TEXT" "the thinking is left out"
lcheck 'len(chats) == 1 and chats[0]["model"] == "small:7b" and chats[0]["options"]["num_ctx"] == 8192 and chats[0]["options"]["num_predict"] == 4096' "context: at least 8192, the answer budget"
lcheck 'chats[0]["truncate"] is False and chats[0]["shift"] is False and chats[0]["stream"] is False' "no truncation, no shift, no stream"
lcheck 'chats[0]["think"] is False and chats[0]["keep_alive"] == "30s"' "effort low: thinking off"
lcheck '"Summarize the files\n\n=== app.txt ===\nhello" in chats[0]["messages"][1]["content"] and "=== secret.log ===\nCLIENT-SECRET-LINE" in chats[0]["messages"][1]["content"]' "the prompt, then each input under its header"
lcheck '"Lanewise executor" not in chats[0]["messages"][0]["content"] and "STATUS:" in chats[0]["messages"][0]["content"]' "its own short system prompt, no role or rules"
lcheck 'unloads == [{"model": "small:7b", "messages": [], "keep_alive": 0}]' "the model it loaded is unloaded"
$PY -c 'import json, sys
e = json.load(open(sys.argv[1], encoding="utf-8"))
assert e["OLLAMA_NO_CLOUD"] == "1" and e["OLLAMA_HOST"] == "127.0.0.1:" + sys.argv[2] and e["OLLAMA_DEBUG"] is None, e' \
  "$LD/ollama-env" "$OPORT" && ok "ollama serve: cloud off, the loopback address" || bad "environment of ollama serve"
! lget "$OPORT" __up && ok "a server that was down is stopped again" || bad "ollama is still up"
RD="$(rundir "$out")"
$PY -c 'import json, sys
u = json.load(open(sys.argv[1] + "usage.json", encoding="utf-8"))
assert u["provider"] == "local" and u["model"] == "ollama:small:7b" and u["billing"] == "local" and u["cost_usd"] == 0, u
assert u["input_tokens"] == 123 and u["output_tokens"] == 45 and u["duration_s"] == 2 and u["load_time_s"] == 0.5 and u["tokens_per_second"] == 30, u
r = [json.loads(x) for x in open(sys.argv[2], encoding="utf-8")][-1]
assert r["provider"] == "local" and r["billing"] == "local" and r["cost_usd"] == 0 and r["model"] == "ollama:small:7b", r
assert r["usage"]["duration_s"] == 2 and r["label"] == "local@box", r' "$RD" "$ORCH_HOME/usage.jsonl" \
  && ok "usage.json and the usage log: local, \$0, tokens, times" || bad "usage of a local run"
[[ -f "${RD}response.json" ]] && ok "the raw response is kept for a run that is not private" || bad "no response.json"

# thinking per effort and per model; a bind-all OLLAMA_HOST is reached on 127.0.0.1; a server that is up stays up
lserve ollama "$OPORT"; lreset
for spec in "small:7b medium" "small:7b high" "small:7b xhigh" "gpt-oss:20b low" "plain high"; do
  set -- $spec
  OLLAMA_HOST="0.0.0.0:$OPORT" $ORCH run local --input app.txt --model "ollama:$1" --effort "$2" --task t "x" >/dev/null || bad "run $spec"
done
set --
lcheck '[c.get("think", "none") for c in chats] == ["medium", "high", "high", "low", "none"]' "effort → think; none for a model that does not reason"
lcheck 'chats[-1]["model"] == "plain:latest"' "an id without a tag means :latest"
lget "$OPORT" __up && ok "a server that was up is left up" || bad "the server that was up is gone"
[[ ! -e "$LD/ollama-env" ]] && ok "…and no second one is started" || bad "ollama serve was run"
# a model someone else loaded, with enough context: used as it is, left loaded
lreset; printf '{"small:7b": 16384}' > "$LD/ollama-loaded"
out=$($ORCH run local --input app.txt --model small --task t "x"); expect_rc 0 $? "run on an already loaded model"
lcheck 'chats[0]["options"]["num_ctx"] == 16384 and "keep_alive" not in chats[0] and not unloads' "its context is used, it is not unloaded"
# an /api/ps that cannot be read: nobody is known not to have loaded the model, so nothing is unloaded
lreset; printf '"malformed"' > "$LD/ollama-ps"
out=$($ORCH run local --input app.txt --model small --task t "x"); expect_rc 0 $? "run with an /api/ps that is not a list of models"
lcheck 'len(chats) == 1 and "keep_alive" not in chats[0] and not unloads' "…sends no keep_alive and unloads nothing"
# a model loaded by someone else, whose context the server reports as a number no float holds: still theirs
lreset; printf '{"small:7b": "__HUGE__"}' > "$LD/ollama-loaded"
out=$($ORCH run local --input app.txt --model small --task t "x"); expect_rc 0 $? "run on a loaded model whose reported context is 1e400"
lcheck 'len(chats) == 1 and chats[0]["options"]["num_ctx"] == 8192 and "keep_alive" not in chats[0] and not unloads' "…the number is ignored, the model is left loaded"
# the server's own count of the input says the context was too small
lreset; printf '20000' > "$LD/ollama-input-tokens"
out=$($ORCH run local --input app.txt --model small --task t "x"); expect_rc 1 $? "a prompt count over num_ctx → failed"
contains "$out" "the input may have been cut: the server counted 20000 input tokens in a context of 8192" "…with the numbers"
lcheck 'len(unloads) == 1' "…and the model this run loaded is unloaded"
# numbers a server should never send
lreset
out=$($ORCH run local --input app.txt --model ollama:neg:7b --task t "x"); expect_rc 75 $? "a negative model size → unavailable"
contains "$out" "does not report a usable size" "…the size counts as missing"
out=$($ORCH run local --input app.txt --model ollama:hugesize:7b --task t "x"); expect_rc 75 $? "a model size of 1e400 → unavailable, no OverflowError"
lcheck 'not chats' "…nothing is loaded"
out=$($ORCH run local --input app.txt --model ollama:bigctx:7b --task t "x"); expect_rc 0 $? "a maximum context of 1e400 counts as unknown"
lcheck 'chats[0]["options"]["num_ctx"] == 8192' "…and the run goes on"
# rules=yes sends the role and the project rules
lreset; $ORCH profile set local box --opt rules=yes >/dev/null
$ORCH run local --input app.txt --model small --task t "x" >/dev/null
lcheck '"Lanewise executor" in chats[0]["messages"][0]["content"]' "rules=yes: the role goes with the system prompt"
$ORCH profile set local box --opt rules= >/dev/null
# a cut-off answer is not DONE
printf '"length"' > "$LD/done_reason"
out=$($ORCH run local --input app.txt --model small --task t "x"); expect_rc 0 $? "a cut-off answer"
contains "$out" "\[PARTIAL\] loc-" "…is PARTIAL"
contains "$out" "cut off at max_output=4096" "…and says why"
rm -f "$LD/done_reason"
# the time limit: exit 124, what the run loaded is unloaded
lreset; printf '30' > "$LD/slow"
out=$($ORCH run local --input app.txt --model small --timeout 10s --task t "x"); expect_rc 124 $? "a run over its time → 124"
contains "$out" "\[TIMEOUT\]" "…reported as TIMEOUT"
lcheck 'len(unloads) == 1' "…and the model is unloaded"
rm -f "$LD/slow"
# interrupted (Ctrl+C) while the server works on the answer: the adapter ends the request, and cleans up within its grace
lreset; printf '100' > "$LD/slow"; t0=$SECONDS
out=$($CONSOLE -c "$(native "$LD/ollama-loaded")" $ORCH run local --input app.txt --model small --task t "x"); expect_rc 130 $? "a run stopped by Ctrl+C → 130"
[[ $((SECONDS-t0)) -lt 90 ]] && ok "…without waiting for the answer" || bad "…only after $((SECONDS-t0)) s"
lcheck 'len(chats) == 1 and len(unloads) == 1' "…and the model is unloaded"
lacks "$out" "STRAY-BREAK" "…and the stop signal reaches nothing but the adapter"
rm -f "$LD/slow"
# …and while it unloads what an earlier run left: not unloaded, so its note stays for the next run
lreset; lserve lmstudio "$LPORT"; rm -f "$LD/lm-unload-asked"; printf '100' > "$LD/lm-unload-slow"
printf '{"vendor/small-7b": [["left-1", 8192]]}' > "$LD/lm-loaded"
printf '{"loaded": {"lmstudio left-1": {"backend": "lmstudio", "url": "http://127.0.0.1:%s", "model": "vendor/small-7b", "instance": "left-1", "context": 8192, "pid": 1, "at": 1}}}' \
  "$LPORT" > "$ORCH_HOME/.local-loaded.json"
t0=$SECONDS
out=$($CONSOLE -c "$(native "$LD/lm-unload-asked")" $ORCH run local --input app.txt --model medium --task t "x"); expect_rc 130 $? "Ctrl+C while an instance of an earlier run is unloaded → 130"
grep -q "left-1" "$ORCH_HOME/.local-loaded.json" 2>/dev/null && ok "…its note stays" || bad "…its note stays"
contains "$(cat "$(rundir "$out")meta.json")" '"exit": 130' "…and the run is recorded"
rm -f "$LD/lm-unload-slow" "$LD/lm-unload-asked" "$ORCH_HOME/.local-loaded.json"; lstop "$LPORT"
# a redirect is never followed
lreset; lserve lmstudio "$LPORT"; printf '"http://127.0.0.1:%s/elsewhere"' "$LPORT" > "$LD/redirect"
out=$($ORCH run local --input app.txt --model small --task t "x"); expect_rc 1 $? "a redirecting server → failed"
lcheck 'not any(r["path"] == "/elsewhere" for r in l)' "…and the redirect is not followed"
rm -f "$LD/redirect"; lstop "$LPORT"

# LM Studio with server and daemon down: both brought up, the model loaded and unloaded, both stopped
sleep 1; lreset
out=$($ORCH run local --input app.txt --model medium --effort low --input app.txt --task "lm run" "Extract"); expect_rc 0 $? "run on LM Studio"
contains "$out" "ANSWER-MARKER" "the message output is the answer"
lacks "$out" "THINKING-TEXT" "the reasoning output is left out"
lcheck '[r["body"] for r in l if r["path"] == "/api/v1/models/load"] == [{"model": "vendor/small-7b", "context_length": 8192, "echo_load_config": True}]' "load: the context and echo_load_config"
lcheck 'lchats[0]["model"] == "inst-1" and lchats[0]["store"] is False and lchats[0]["stream"] is False and lchats[0]["context_length"] == 8192 and lchats[0]["reasoning"] == "off" and lchats[0]["max_output_tokens"] == 4096' "chat: the instance, store false, reasoning off"
lcheck '"=== app.txt ===\nhello" in lchats[0]["input"] and "STATUS:" in lchats[0]["system_prompt"]' "chat: the inputs and the system prompt"
lcheck '[r["body"] for r in l if r["path"] == "/api/v1/models/unload"] == [{"instance_id": "inst-1"}]' "the instance it loaded is unloaded"
lstate 'not s["vendor/small-7b"]' "…and the server holds no instance afterwards"
$PY -c 'import sys
log = open(sys.argv[1], encoding="utf-8").read().split("\n")
want = ["daemon up", "server start --port " + sys.argv[2], "server stop", "daemon down"]
at = [log.index(w) for w in want]
assert at == sorted(at), log' "$LD/lms.log" "$LPORT" && ok "lms: daemon up, server start … server stop, daemon down" || bad "lms commands"
! lget "$LPORT" __up && ok "the LM Studio server it started is stopped" || bad "LM Studio still up"
RD="$(rundir "$out")"
$PY -c 'import json, sys
u = json.load(open(sys.argv[1] + "usage.json", encoding="utf-8"))
assert u["model"] == "lmstudio:vendor/small-7b" and u["reasoning_tokens"] == 5 and u["tokens_per_second"] == 20 and u["load_time_s"] == 1.5, u' "$RD" \
  && ok "usage of an LM Studio run: reasoning tokens, speed, load time" || bad "LM Studio usage"
# LM Studio's app (no headless daemon) is closed by the run that opened it, by the process it saw start, and by nothing else
sleep 3     # the program that is not this run's is older than the 2 s a run allows before its own start
for mode in own foreign nopid statusfail swap; do
  lreset
  out=$(FAKE_LMS_APP=$mode $ORCH run local --input app.txt --model medium --task t "x"); expect_rc 0 $? "run with LM Studio's app opened by it ($mode)"
  RD="$(rundir "$out")"
  ! lget "$LPORT" __up && ok "$mode: the server is stopped" || { bad "$mode: the server is still up"; lget "$LPORT" __shutdown; }
  lalive "$FAKE_SURVIVOR_PID" && ok "$mode: a process that is not this run's keeps running" || bad "$mode: an unrelated process was ended"
  case $mode in
    own|swap)
      lalive "$(cat "$LD/app-pid")" && bad "$mode: the app this run opened is still running" || ok "$mode: the app this run opened is closed"
      grep -q "was closed" "${RD}log.txt" && ok "$mode: the log says so" || bad "$mode: no log line" ;;
    *) grep -q "left running" "${RD}log.txt" && ok "$mode: an app that is not shown to be this run's is left running, and the log says so" \
         || { bad "$mode: no log line"; cat "${RD}log.txt"; } ;;
  esac
  [[ -f "$LD/app-pid" ]] && $PY "$FAKE_PY" kill "$(cat "$LD/app-pid")"
done
# a start that fails after the server came up, a slow one, and a stop that does not stop the server
lreset
out=$(FAKE_LMS_START=fail $ORCH run local --input app.txt --model medium --task t "x"); expect_rc 75 $? "lms server start fails (the server did come up) → 75"
grep -q 'server stop' "$LD/lms.log" && ok "…what the run tried to start is stopped" || bad "…no server stop"
! lget "$LPORT" __up && ok "…and nothing is left running" || { bad "…the server is still up"; lget "$LPORT" __shutdown; }
lreset
out=$(FAKE_LMS_START=slow $ORCH run local --input app.txt --model medium --task t "x"); expect_rc 0 $? "a server that answers 3 s after lms server start returned → waited for"
! lget "$LPORT" __up && ok "…and stopped" || { bad "…still up"; lget "$LPORT" __shutdown; }
lreset
out=$(FAKE_LMS_STOP=ignore $ORCH run local --input app.txt --model medium --task t "x"); expect_rc 0 $? "lms server stop that leaves the server up"
RD="$(rundir "$out")"
grep -q "still answers" "${RD}log.txt" && ok "…the log says the server still answers" || bad "…no log line"
lget "$LPORT" __shutdown; sleep 1
# a server and an instance that are there already: neither touched
lserve lmstudio "$LPORT"; lreset; printf '{"vendor/small-7b": [["mine", 16384]]}' > "$LD/lm-loaded"
$ORCH run local --input app.txt --model medium --effort high --task t "x" >/dev/null; expect_rc 0 $? "run on a loaded instance"
lcheck 'lchats[0]["model"] == "mine" and lchats[0]["context_length"] == 16384 and lchats[0]["reasoning"] == "high"' "the loaded instance is used"
lcheck 'not any(r["path"].startswith("/api/v1/models/") for r in l)' "nothing is loaded or unloaded"
! grep -qE 'server (start|stop)|daemon (up|down)' "$LD/lms.log" && ok "a running LM Studio is not started or stopped" || bad "lms start/stop on a running server"
# instances: the one this run loads is its own; the ones that were there are not, whatever the load answers
lreset; printf '{"vendor/small-7b": [["mine", 4096]]}' > "$LD/lm-loaded"
$ORCH run local --input app.txt --model medium --task t "x" >/dev/null; expect_rc 0 $? "run beside an instance with too little context"
lcheck 'lchats[0]["model"] == "inst-1"' "…it loads its own"
lstate 's["vendor/small-7b"] == [["mine", 4096]]' "…and unloads only that: the other instance stays"
lreset; printf '{"vendor/small-7b": [["mine", 4096]]}' > "$LD/lm-loaded"; printf '"existing"' > "$LD/lm-load-mode"
out=$($ORCH run local --input app.txt --model medium --task t "x"); expect_rc 1 $? "a load that names an instance that was there, with too little context → failed"
contains "$out" "not the 8192 tokens of context this run needs" "…and says why"
lcheck 'not lchats' "…nothing is sent to it"
lstate 's["vendor/small-7b"] == [["mine", 4096]]' "…and that instance is not unloaded"
printf '16384' > "$LD/lm-load-ctx"
$ORCH run local --input app.txt --model medium --task t "x" >/dev/null; expect_rc 0 $? "the same load with enough context: used"
lcheck 'lchats[0]["model"] == "mine"' "…it is that instance"
lstate 's["vendor/small-7b"] == [["mine", 4096]]' "…and it is still not unloaded"
lreset; printf '2048' > "$LD/lm-load-ctx"
out=$($ORCH run local --input app.txt --model medium --task t "x"); expect_rc 1 $? "an instance loaded with less context than asked → failed"
contains "$out" "with a context of 2048, not the 8192 tokens" "…the echoed context is named"
lcheck 'not lchats' "…nothing is sent to it"
lstate 'not s["vendor/small-7b"]' "…and the instance is unloaded"
lreset; printf '3' > "$LD/lm-load-slow"
out=$(ORCH_LOCAL_LOAD_WAIT=1 $ORCH run local --input app.txt --model medium --task t "x"); expect_rc 124 $? "a load that does not answer in time → 124"
lcheck 'not lchats' "…nothing is sent"
lstate 'not s["vendor/small-7b"]' "…and the instance that appears a moment later is unloaded"
lreset; printf '6000' > "$LD/lm-input-tokens"
out=$($ORCH run local --input app.txt --model medium --task t "x"); expect_rc 1 $? "an input count that leaves no room for the answer → failed"
contains "$out" "the input may have been cut: the server counted 6000 input tokens + 4096 for the answer in a context of 8192" "…with the numbers"
lstate 'not s["vendor/small-7b"]' "…and the instance is unloaded"
lreset
out=$($ORCH run local --input app.txt --model lmstudio:vendor/neg --task t "x"); expect_rc 75 $? "LM Studio: a negative model size → unavailable"
lcheck 'not any(r["path"] == "/api/v1/models/load" for r in l)' "…nothing is loaded"
out=$($ORCH run local --input app.txt --model lmstudio:vendor/hugectx --task t "x"); expect_rc 0 $? "LM Studio: a maximum context of 1e400 counts as unknown"

# private runs: LM Link must clearly be off; the answer stays in the run folder
lreset
for link in on weird; do
  out=$(FAKE_LINK=$link $ORCH run local --input app.txt --model medium --private --task t "x"); expect_rc 2 $? "private on LM Studio, LM Link $link → refused"
done
contains "$out" "ask the operator to run \`lms link disable\`" "…with the way out: the operator"
lacks "$out" "Ollama" "…and no other lane is suggested"
lcheck 'not lchats' "…and nothing is sent"
out=$(FAKE_LINK=on $ORCH run local --input app.txt --model medium --task t "x"); expect_rc 0 $? "not private: goes on with LM Link on"
out=$(FAKE_LINK=off $ORCH run local --input app.txt --model medium --private --task t "x"); expect_rc 0 $? "private with LM Link off (JSON)"
out=$(FAKE_LINK=text-off $ORCH run local --input app.txt --model medium --private --task t "x"); expect_rc 0 $? "private with LM Link off in text"
out=$(FAKE_LINK=offline $ORCH run local --input app.txt --model medium --private --task t "x"); expect_rc 0 $? "private with LM Link offline (not logged in)"
out=$(FAKE_LINK=offline-text $ORCH run local --input app.txt --model medium --private --task t "x"); expect_rc 0 $? "private with LM Link not running, in text"
# a private run goes only to the server lms manages: another server on another port is refused, the answer never sent
lserve lmstudio "$L2PORT"; lreset
$ORCH profile set local box --opt lmstudio_url="http://127.0.0.1:$L2PORT" >/dev/null
out=$(FAKE_LINK=off $ORCH run local --input app.txt --model medium --private --task t "x"); expect_rc 2 $? "private on LM Studio at an address lms does not manage → refused"
contains "$out" "needs the server that \`lms\` manages" "…and says why"
lcheck 'not lchats and not any(r["path"] == "/api/v1/models/load" for r in l)' "…nothing is loaded or sent"
out=$(FAKE_LINK=off $ORCH run local --input app.txt --model medium --task t "x"); expect_rc 0 $? "…the same address is fine for a run that is not private"
$ORCH profile set local box --opt lmstudio_url= >/dev/null
lstop "$L2PORT"; lstop "$LPORT"
# …and a server this run starts is the one lms manages
lreset
out=$(FAKE_LINK=off $ORCH run local --input app.txt --model medium --private --task t "x"); expect_rc 0 $? "private on a server this run started"
! lget "$LPORT" __up && ok "…and stopped again" || { bad "…still up"; lget "$LPORT" __shutdown; }
# text from a CLI or a server never reaches a private run's note, output or logs
noleak() {   # noleak <marker> <orch output> <name>
  local rd; rd="$(rundir "$2")"
  if [[ -n "$rd" ]] && ! grep -rqF -- "$1" "$rd" "$ORCH_HOME" && ! grep -qF -- "$1" <<<"$2"; then ok "$3"
  else bad "$3"; grep -rF -- "$1" "$rd" "$ORCH_HOME" | cut -c1-300; fi
}
lreset
out=$(FAKE_LMS_START=fail FAKE_CLI_MARKER=CLI-ERROR-MARKER-77 FAKE_LINK=off $ORCH run local --input app.txt --model medium --private --task t "x"); expect_rc 75 $? "private: lms server start fails with a message → 75"
noleak CLI-ERROR-MARKER-77 "$out" "…the CLI's text is in no output, log or state"
! lget "$LPORT" __up && ok "…and what it started is stopped" || { bad "…still up"; lget "$LPORT" __shutdown; }
lserve lmstudio "$LPORT"; lreset; printf '"SERVER-ERROR-MARKER-77"' > "$LD/lm-chat-error"
out=$(FAKE_LINK=off $ORCH run local --input app.txt --model medium --private --task t "x"); expect_rc 1 $? "private: the server answers 500 with a message → 1"
noleak SERVER-ERROR-MARKER-77 "$out" "…the server's text is in no output, log or state"
lstate 'not s["vendor/small-7b"]' "…and the instance is unloaded"
lstop "$LPORT"
lreset; printf '"OLLAMA-ERROR-MARKER-77"' > "$LD/ollama-chat-error"
out=$($ORCH run local --input app.txt --model small --private --task t "x"); expect_rc 1 $? "private on Ollama: the server answers 500 with a message → 1"
noleak OLLAMA-ERROR-MARKER-77 "$out" "…the server's text is in no output, log or state"
lreset
# a private run never points to another lane, in orch's own messages either
$ORCH profile use local off --default >/dev/null
out=$($ORCH run local --input app.txt --model small --private --task t "x"); expect_rc 75 $? "private run with the local lane off → 75"
contains "$out" "private content goes to no other lane" "…says no other lane takes it"
lacks "$out" "another provider" "…and does not suggest another provider"
out=$($ORCH run local --input app.txt --model small --task t "x"); contains "$out" "another provider" "a run that is not private is told to take another provider"
$ORCH profile use local box --default >/dev/null
before=$(grep -c . "$ORCH_HOME/usage.jsonl")
out=$($ORCH run local --input app.txt --model small --private --input secret.log --task "private run" "Summarize"); expect_rc 0 $? "private run"
contains "$out" "STATUS: DONE" "private: the STATUS word"
contains "$out" "tokens: input 123" "private: the token counts"
contains "$out" "output.md" "private: where the answer is"
lacks "$out" "ANSWER-MARKER" "private: no answer text on stdout"
lacks "$out" "CLIENT-SECRET" "private: no input text on stdout"
RD="$(rundir "$out")"
grep -q ANSWER-MARKER "${RD}output.md" && ok "private: output.md has the answer" || bad "private output.md"
[[ "$(grep -rlE 'ANSWER-MARKER|CLIENT-SECRET' "$RD" "$ORCH_HOME" | sed 's|.*/||' | sort -u)" == "output.md" ]] \
  && ok "private: the answer and the input are in no log, state, usage log or Telegram outbox" \
  || { bad "private content outside output.md"; grep -rlE 'ANSWER-MARKER|CLIENT-SECRET' "$RD" "$ORCH_HOME"; }
[[ $(grep -c . "$ORCH_HOME/usage.jsonl") -gt $before && ! -e "${RD}response.json" && ! -e "${RD}usage_live.json" ]] \
  && ok "private: logged, with no raw response and no live state" || bad "private run files"
# a private prompt file: its first line is no title, and it is not copied into the run's folder
printf 'PROMPT-FILE-MARKER first line\nSummarize.\n' > "$T/private-prompt.txt"
out=$($ORCH run local --input app.txt --model small --private --prompt-file "$(native "$T/private-prompt.txt")"); expect_rc 0 $? "private run with a prompt file"
grep -rq "PROMPT-FILE-MARKER" .lanewise/runs "$ORCH_HOME" && bad "the prompt file is in the run folder or the usage log" \
  || ok "private: the prompt file is in no run folder, state or usage log"
tail -1 "$ORCH_HOME/usage.jsonl" | grep -q '"task": *"private run"' && ok "…its task is a neutral label" || bad "task: $(tail -1 "$ORCH_HOME/usage.jsonl")"
rm -f "$T/private-prompt.txt"
out=$(ORCH_LOCAL_FREE_GB=1 $ORCH run local --input app.txt --model small --private --task t "x"); expect_rc 75 $? "private run without memory → 75"
contains "$out" "private content goes to no other lane" "…no fallback is suggested for private content"

# refusals
lreset
out=$($ORCH run local --model small --mode write --task t "x" 2>&1); expect_rc 2 $? "write mode without --cd → refused"
contains "$out" "needs --cd" "…and says what it needs"
out=$($ORCH run local --input app.txt --model ollama:far:cloud --task t "x"); expect_rc 2 $? "a cloud model → refused"
contains "$out" "cloud model" "…and says so"
lcheck 'not chats' "…nothing is sent to it"
$ORCH profile set local box --opt ollama_url=http://models.example.invalid:11434 >/dev/null
out=$($ORCH run local --input app.txt --model small --task t "x"); expect_rc 2 $? "a profile URL off this machine → refused"
contains "$out" "not an address of this machine" "…and says so"
$ORCH profile set local box --opt ollama_url= >/dev/null
out=$(OLLAMA_HOST=models.example.invalid $ORCH run local --input app.txt --model small --task t "x"); expect_rc 2 $? "OLLAMA_HOST off this machine → refused"
lreset; $ORCH profile set local box --opt max_ctx=8192 >/dev/null
out=$($ORCH run local --input app.txt --model small --input big.txt --task t "x"); expect_rc 1 $? "input over the context limit → failed"
contains "$out" "does not fit: ≈.* tokens of prompt and files + 4096 for the answer" "…with the numbers"
lcheck 'not o' "…before any request"
$ORCH profile set local box --opt max_ctx= >/dev/null
out=$($ORCH run local --input app.txt --model small --input no-such.txt "x" 2>&1); expect_rc 2 $? "a missing input → 2"
out=$($ORCH run local --input app.txt --model small --input 'no-such-*' "x" 2>&1); expect_rc 2 $? "a glob that matches nothing → 2"
out=$($ORCH run codex --input app.txt "x" 2>&1); expect_rc 2 $? "--input with another provider → 2"
out=$($ORCH run deepseek --private "x" 2>&1); expect_rc 2 $? "--private with another provider → 2"
out=$($ORCH run local --input app.txt --model tiny --task t "x"); expect_rc 75 $? "an unknown alias → 75"
contains "$out" "PROFILE_OFF local — unknown local model 'tiny'" "…named"
out=$($ORCH run local --input app.txt --model ollama:absent --task t "x"); expect_rc 1 $? "a model that is not installed → failed"
lreset
out=$(ORCH_LOCAL_FREE_GB=1 $ORCH run local --input app.txt --model small --task t "x"); expect_rc 75 $? "not enough memory → 75"
contains "$out" "CAPACITY local — needs ≈5.4 GB, free: VRAM 0.0 GB + RAM 1.0 GB above the reserve" "…with the figures"
lcheck 'not chats' "…and the model is not loaded"
lacks "$($ORCH quota show)" "local" "…without an availability block"
# one local run at a time
$PY -B -c 'import os, sys, time
sys.path.insert(0, sys.argv[1])
import _local_servers as S
from pathlib import Path
with S.RunLock(Path(os.environ["ORCH_HOME"]) / ".local-run.lock"):
    open(sys.argv[2] + "/locked", "w").close()
    for _ in range(600):
        if os.path.exists(sys.argv[2] + "/release"): break
        time.sleep(0.1)' "$(native "$PLUGIN/adapters")" "$FAKE_LOCAL_DIR" &
LOCK_PID=$!
for i in $(seq 1 50); do [[ -e "$LD/locked" ]] && break; sleep 0.2; done
out=$($ORCH run local --input app.txt --model small --task t "x"); expect_rc 75 $? "a second local run at once → 75"
contains "$out" "another local run is in progress" "…and says so"
touch "$LD/release"; wait "$LOCK_PID"
rm -f "$LD/locked" "$LD/release"
lstop "$OPORT"
! lget "$OPORT" __up || bad "the fake ollama server is still up"
lreset
out=$(FAKE_OLLAMA=slow $ORCH run local --input app.txt --model small --task t "x"); expect_rc 0 $? "ollama serve that answers 3 s after it was started → waited for"
! lget "$OPORT" __up && ok "…and stopped again" || { bad "…still up"; lget "$OPORT" __shutdown; }
out=$(FAKE_OLLAMA=fail $ORCH run local --input app.txt --model small --task t "x"); expect_rc 75 $? "a server that cannot be started → 75"
contains "$out" "CAPACITY local — ollama serve did not come up" "…with the reason"

# the usage reports: local runs at \$0, a kind of their own
out=$($ORCH usage --session sess-test); expect_rc 0 $? "orch usage with local runs"
contains "$out" "Local@box" "usage names the local runs"
contains "$out" "Local runs are on this machine: \$0" "…and that they are free"
out=$($ORCH usage --daily --provider local); expect_rc 0 $? "orch usage --daily with a provider that has no price"
contains "$out" "^Local .*\$0.00" "daily: Local at \$0.00"
out=$($ORCH usage --daily --provider local --json)
$PY -c 'import json, sys
d = json.loads(sys.argv[1])
assert d["totals"]["cost_usd"] == 0 and all(r["paid_via"] == "local" for p in d["providers"] for r in p["rows"]), d' "$out" \
  && ok "daily --json: paid_via local" || { bad "daily json"; echo "$out"; }

# LM Link: only a clear "off" counts, in JSON and in text; the checks run against `lms` output fed to the adapter's parser
$PY -B - "$(native "$PLUGIN/adapters")" <<'PYEOF' && ok "LM Link: only a clear off counts as off (JSON and text)" || bad "LM Link parsing"
import json, sys
sys.dont_write_bytecode = True
sys.path.insert(0, sys.argv[1])
import _local_servers as S
J = json.dumps
cases = [
    (J({"enabled": True}), None, "on"), (J({"enabled": False}), None, "off"),
    (J({"status": "disabled"}), None, "off"), (J({"status": "off"}), None, "off"), (J({"status": "not enabled"}), None, "off"),
    (J({"status": "offline", "issues": ["notLoggedIn"], "peers": [], "deviceIdentifier": None}), None, "off"),
    (J({"status": "offline"}), None, "off"),
    (J({"status": "offline", "peers": [{"name": "other"}], "deviceIdentifier": None}), None, "unknown"),
    (J({"status": "offline", "peers": [], "deviceIdentifier": "abc"}), None, "unknown"),
    (J({"status": "offline", "peers": "none", "deviceIdentifier": None}), None, "unknown"),
    (J({"status": "connected"}), None, "on"), (J({"status": "something new"}), None, "unknown"),
    (None, "LM Link is disabled on this device. Run `lms link enable` to enable it.\n", "off"),
    (None, "LM Link not running because you are not logged in. Use lms login to login.\n", "off"),
    (None, "LM Link is not enabled\n", "off"),
    (None, "LM Link is disabled, but 2 devices are connected\n", "on"),
    (None, "LM Link not running; this device is online\n", "on"),
    (None, "LM Link is enabled\n", "on"), (None, "LM Link status: something new\n", "unknown"),
    (None, None, "unknown"),
]
bad = []
for out_json, out_text, want in cases:
    def fake(binary, args, timeout=60, env=None, out_json=out_json, out_text=out_text):
        text = out_json if "--json" in args else out_text
        return (0, text, "") if text is not None else (1, "", "")
    S.run_cli = fake
    lm = S.LMStudio.__new__(S.LMStudio)
    lm.binary = "lms"
    got = lm.link_state()
    if got != want:
        bad.append((out_json or out_text, got, want))
assert not bad, bad
PYEOF
# numbers from a server: finite, not negative, bounded; no OverflowError
$PY -B - "$(native "$PLUGIN/adapters")" <<'PYEOF' && ok "numbers from servers: negative, huge, not finite or bounded ones count as missing" || bad "number checks"
import json, sys
sys.dont_write_bytecode = True
sys.path.insert(0, sys.argv[1])
import _local_servers as S
huge, inf, nan = json.loads("1e400"), json.loads("-Infinity"), json.loads("NaN")
for v in (huge, inf, nan, -1, 10 ** 400, True, "7", None, [1]):
    assert S.number(v) is None and S.ctx_number(v) is None and S.size_number(v) is None, v
assert S.number(0) == 0 and S.number(2.5) == 2.5 and S.ctx_number(10 ** 7) == 10 ** 7 and S.ctx_number(10 ** 7 + 1) is None
assert S.size_number(10 * 1024 ** 4) == 10 * 1024 ** 4 and S.size_number(10 * 1024 ** 4 + 1) is None
assert S.need_gb(-5 * S.GIB, -3, "7B") == 0.0 and S.need_gb(S.GIB, 1024, "7B") > S.need_gb(S.GIB, 0, "7B")
assert S.params_billions("9" * 400 + "B") is None and S.params_billions("1e400B") is None and S.params_billions("7B") == 7
PYEOF
# a stop (its handler, on Windows run only between the main thread's waits) is never lost, wherever it lands
cat > "$T/fakebin/sleeper.py" <<'PYEOF'
import time
time.sleep(60)
PYEOF
$PY -B - "$(native "$PLUGIN/adapters")" "$(native "$T/fakebin/sleeper.py")" <<'PYEOF' && ok "a stop: ends the wait for an lms command, is not lost behind an error, and lets only cleanup's requests through" || bad "a stop at an awkward moment"
import importlib.machinery, importlib.util, signal, sys, threading, time
sys.dont_write_bytecode = True
sys.path.insert(0, sys.argv[1])
loader = importlib.machinery.SourceFileLoader("local_adapter", sys.argv[1] + "/local")
L = importlib.util.module_from_spec(importlib.util.spec_from_loader(loader.name, loader))
loader.exec_module(L)
S = L.S
bad = []


def ends(work):
    """What `work` ends with: the exit code of a SystemExit, else the exception's name."""
    try:
        work()
    except SystemExit as ex:
        return ex.code
    except Exception as ex:
        return type(ex).__name__
    return "nothing"


def failing():                      # a stop during the cleanup after an error
    with L.Shielded():
        L.on_signal(15, None)
        raise S.Failed("the run's own error")


def request():
    S.call("http://127.0.0.1:9", "/x", timeout=5)       # nothing listens there: Down, if it is sent


def cleanup():
    with L.Shielded():
        request()


main_thread = threading.get_ident()
signal.signal(signal.SIGTERM, L.on_signal)
if hasattr(signal, "pthread_kill"):
    stop = lambda: signal.pthread_kill(main_thread, signal.SIGTERM)
else:
    stop = lambda: signal.raise_signal(signal.SIGTERM)
start = time.time()
threading.Timer(2, stop).start()
got = ends(lambda: S.run_cli(sys.argv[2], []))
if got != 143 or time.time() - start > 40:
    bad.append("run_cli: %s after %.0f s" % (got, time.time() - start))
S.before_request = getattr(L, "end_if_stopped", None)
for name, work, want in (("an error in a shielded block", failing, 143), ("a request after a stop", request, 143),
                         ("a cleanup's request after a stop", cleanup, "Down")):
    got = ends(work)
    if got != want:
        bad.append("%s: %s, want %s" % (name, got, want))
print("; ".join(bad))
sys.exit(1 if bad else 0)
PYEOF
# a server started by a run stays in the adapter's own process group, so orch's group kill takes it too (POSIX)
if ! command -v cygpath >/dev/null 2>&1; then
  $PY -B - "$(native "$PLUGIN/adapters")" <<'PYEOF' && ok "a started server stays in the adapter's process group and ends when stopped" || bad "server process group"
import os, sys
sys.dont_write_bytecode = True
sys.path.insert(0, sys.argv[1])
import _local_servers as S
p = S.ServerProcess([sys.executable, "-c", "import time; time.sleep(60)"], dict(os.environ))
assert os.getpgid(p.proc.pid) == os.getpgid(0) and os.getsid(p.proc.pid) == os.getsid(0)
p.stop()
assert p.poll() is not None
PYEOF
fi
# a process is known by its id and creation time: only that one is ended, and only while it is still the same
$PY -B - "$(native "$PLUGIN/adapters")" "$FAKE_PY" <<'PYEOF' && ok "process identity: seen, ended with its tree, never ended twice" || bad "process identity"
import subprocess, sys, time
sys.dont_write_bytecode = True
sys.path.insert(0, sys.argv[1])
import _local_servers as S
pid = int(subprocess.check_output([sys.executable, sys.argv[2], "spawn"]).decode().strip())
now = time.time()
ident = S.process_identity(pid)
assert ident is not None and abs(ident.created - now) < 120, ident
assert ident.matches() and ident.kill_tree() is True
for _ in range(100):
    if not ident.matches():
        break
    time.sleep(0.1)
assert not ident.matches() and ident.kill_tree() is False
ident.close()
assert S.process_identity(pid) is None
PYEOF
# orch gives an adapter that asks for it (# orch-stop-grace) more than 5 s between SIGTERM and the group kill (POSIX)
if ! command -v cygpath >/dev/null 2>&1; then
  mkdir -p "$T/home/adapters"
  cat > "$T/home/adapters/slowstop" <<'PYEOF'
#!/usr/bin/env python3
# orch-stop-grace: 20
import os, signal, sys, time
def term(signum, frame):
    time.sleep(7)                       # longer than the default grace of 5 s
    open(os.path.join(os.environ["ORCH_RUN_DIR"], "cleaned"), "w").close()
    sys.exit(143)
signal.signal(signal.SIGTERM, term)
time.sleep(60)
PYEOF
  out=$($ORCH run slowstop --timeout 2s "x"); expect_rc 124 $? "an adapter that outlasts its time is stopped"
  RD="$(rundir "$out")"
  [[ -f "${RD}cleaned" ]] && ok "…and had its stop-grace seconds to clean up" || bad "…it was killed before its cleanup ended"
  rm -f "$T/home/adapters/slowstop"
fi

$ORCH profile use local inherit --default >/dev/null
$ORCH profile rm local box --force >/dev/null
rm -f secret.log big.txt
rm -rf "$ORCH_HOME/lead"            # the folders of this section's private runs: a private path for later sections
for port in "$OPORT" "$LPORT" "$L2PORT"; do lget "$port" __shutdown; done        # only the fake servers of this section
for p in $LSERVERS; do kill "$p" 2>/dev/null; wait "$p" 2>/dev/null; done        # …reaped
$PY "$FAKE_PY" kill "$FAKE_SURVIVOR_PID"
[[ -f "$LD/app-pid" ]] && $PY "$FAKE_PY" kill "$(cat "$LD/app-pid")"
unset ORCH_OLLAMA_BIN ORCH_LMS_BIN OLLAMA_HOST ORCH_TESTING ORCH_LOCAL_FREE_GB FAKE_LOCAL_DIR FAKE_LMS_PORT FAKE_SURVIVOR_PID FAKE_PY
