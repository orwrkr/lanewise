echo "── local lane: models on this machine (fake Ollama and LM Studio on localhost)"
# No real server, model or download: ORCH_OLLAMA_BIN and ORCH_LMS_BIN name fakes, the servers are a small HTTP server
# on two free localhost ports, and ORCH_LOCAL_FREE_GB (read only with ORCH_TESTING) stands for the free memory.
LD="$T/local"; mkdir -p "$LD"
cat > "$T/fakebin/fake_local.py" <<'EOF'
import json, os, subprocess, sys, threading, time, urllib.request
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


def model(name, gib, params, caps, **more):
    return dict({"name": name, "model": name, "size": int(gib * GIB), "capabilities": caps,
                 "details": {"family": "llama", "parameter_size": params, "quantization_level": "Q4_K_M"}}, **more)


THINKS = ["completion", "tools", "thinking"]
TAGS = [model("small:7b", 4, "7B", THINKS), model("mid:13b", 9, "13B", ["completion"]),
        model("big:70b", 40, "70B", ["completion"]), model("gpt-oss:20b", 4, "20B", THINKS),
        model("plain:latest", 4, "7B", ["completion"]),
        model("far:cloud", 0, "70B", ["completion"], remote_model="far", remote_host="https://ollama.invalid")]
LM = [{"key": "vendor/small-7b", "type": "llm", "architecture": "llama", "size_bytes": 4 * GIB, "params_string": "7B",
       "quantization": {"name": "Q4_K_M"}, "max_context_length": 32768,
       "capabilities": {"vision": False, "trained_for_tool_use": True,
                        "reasoning": {"allowed_options": ["off", "low", "medium", "high"], "default": "medium"}}},
      {"key": "vendor/embed", "type": "embedding", "size_bytes": GIB, "max_context_length": 2048}]
ANSWER = "STATUS: DONE\nANSWER-MARKER"


class Handler(BaseHTTPRequestHandler):
    kind = ""

    def log_message(self, *args):
        pass

    def reply(self, value, status=200, headers=()):
        data = json.dumps(value).encode("utf-8")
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
            return self.reply({"version": "0.40.0"})
        if self.path == "/api/tags":
            return self.reply({"models": TAGS})
        if self.path == "/api/ps":
            return self.reply({"models": [{"model": m, "context_length": c} for m, c in loaded.items()]})
        if self.path == "/api/show":
            hit = [m for m in TAGS if m["name"] == body["model"]][0]
            return self.reply(dict({k: hit[k] for k in ("capabilities", "details")},
                                   model_info={"llama.context_length": 40960}))
        if self.path == "/api/chat" and not body["messages"]:
            loaded.pop(body["model"], None)
            put("ollama-loaded", loaded)
            return self.reply({"done": True})
        if self.path == "/api/chat":
            loaded[body["model"]] = body["options"]["num_ctx"]
            put("ollama-loaded", loaded)
            time.sleep(read("slow", 0))
            return self.reply({"message": {"content": "<think>THINKING-TEXT</think>\n" + ANSWER,
                                           "thinking": "THINKING-TEXT"},
                               "done_reason": read("done_reason", "stop"), "prompt_eval_count": 123, "eval_count": 45,
                               "total_duration": 2000000000, "load_duration": 500000000, "eval_duration": 1500000000})
        self.reply({"error": "no such endpoint"}, 404)

    def lmstudio(self, method, body):
        loaded = read("lm-loaded", {})
        if self.path == "/api/v1/models":
            return self.reply({"models": [dict(m, loaded_instances=[
                {"id": i, "config": {"context_length": c}} for i, c in loaded.get(m["key"], [])]) for m in LM]})
        if self.path == "/api/v1/models/load":
            return self.reply({"instance_id": "inst-1", "load_time_seconds": 1.5, "status": "loaded",
                               "load_config": {"context_length": body["context_length"]}})
        if self.path == "/api/v1/models/unload":
            return self.reply({"instance_id": body["instance_id"]})
        if self.path == "/api/v1/chat":
            return self.reply({"output": [{"type": "reasoning", "content": "THINKING-TEXT"},
                                          {"type": "message", "content": ANSWER}],
                               "stats": {"input_tokens": 100, "total_output_tokens": 30, "reasoning_output_tokens": 5,
                                         "tokens_per_second": 20.0, "time_to_first_token_seconds": 0.5}})
        self.reply({"error": "no such endpoint"}, 404)


def serve(kind, port):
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


def ollama_cli(args):
    put("ollama-env", {k: os.environ.get(k) for k in ("OLLAMA_HOST", "OLLAMA_NO_CLOUD", "OLLAMA_DEBUG")})
    if args != ["serve"] or os.environ.get("FAKE_OLLAMA") == "fail":
        return 3
    serve("ollama", int(os.environ["OLLAMA_HOST"].rsplit(":", 1)[1]))


def lms_cli(args):
    with open(os.path.join(D, "lms.log"), "a", encoding="utf-8") as f:
        f.write(" ".join(args) + "\n")
    port = int(os.environ["FAKE_LMS_PORT"])
    if args[:2] == ["daemon", "status"]:
        print(json.dumps({"status": read("daemon", "not-running")}))
    elif args[:2] in (["daemon", "up"], ["daemon", "down"]):
        put("daemon", "running" if args[1] == "up" else "not-running")
    elif args[:2] == ["server", "status"]:
        print(json.dumps({"running": get(port, "/__up"), "port": port}))
    elif args[:2] == ["server", "start"]:
        port = int(args[args.index("--port") + 1])
        detach = {"creationflags": 0x200} if os.name == "nt" else {"start_new_session": True}
        subprocess.Popen([sys.executable, os.path.abspath(__file__), "serve", "lmstudio", str(port)],
                         stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, **detach)
        for _ in range(100):
            if get(port, "/__up"):
                return 0
            time.sleep(0.1)
        return 1
    elif args[:2] == ["server", "stop"]:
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


if __name__ == "__main__" and sys.argv[1] == "serve":
    serve(sys.argv[2], int(sys.argv[3]))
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
read -r OPORT LPORT <<<"$($PY -c 'import socket
s = [socket.socket(), socket.socket()]
for x in s: x.bind(("127.0.0.1", 0))
print(*[x.getsockname()[1] for x in s])' | tr -d '\r')"
export FAKE_LOCAL_DIR FAKE_LMS_PORT="$LPORT" ORCH_OLLAMA_BIN ORCH_LMS_BIN OLLAMA_HOST="127.0.0.1:$OPORT"
FAKE_LOCAL_DIR="$(native "$LD")"
ORCH_OLLAMA_BIN="$(native "$T/fakebin/fake_ollama.py")"
ORCH_LMS_BIN="$(native "$T/fakebin/fake_lms.py")"
export ORCH_TESTING=1 ORCH_LOCAL_FREE_GB="8+4"
lget() {   # lget <port> <name>: GET /<name> of a fake server (no slash in the argument: Git Bash rewrites those)
  $PY -c 'import sys, urllib.request as u
u.build_opener(u.ProxyHandler({})).open("http://127.0.0.1:%s/%s" % (sys.argv[1], sys.argv[2]), timeout=3).read()' "$1" "$2" 2>/dev/null
}
LSERVERS=""
lserve() {   # lserve ollama|lmstudio <port>: a server that was up before the run
  $PY "$(native "$T/fakebin/fake_local.py")" serve "$1" "$2" &
  LSERVERS="$LSERVERS $!"
  local i; for i in $(seq 1 50); do lget "$2" __up && return 0; sleep 0.2; done
  bad "the fake $1 server did not start"
}
lreset() { rm -f "$LD"/*.jsonl "$LD/lms.log" "$LD"/ollama-loaded "$LD"/lm-loaded "$LD"/daemon "$LD"/ollama-env; }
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
out=$($ORCH status); lacks "$out" "Local models:" "status: no local models line without models"

$ORCH profile set local box --opt small=ollama:small:7b --opt medium=lmstudio:vendor/small-7b >/dev/null
$ORCH profile use local box --default >/dev/null
out=$($ORCH status)
contains "$out" "Local models: small=ollama:small:7b, medium=lmstudio:vendor/small-7b (orch local scan)" "status names the local models"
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
out=$($ORCH run local --model small --effort low --input app.txt --input 'secret.*' --task "ollama run" "Summarize the files"); rc=$?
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
  OLLAMA_HOST="0.0.0.0:$OPORT" $ORCH run local --model "ollama:$1" --effort "$2" --task t "x" >/dev/null || bad "run $spec"
done
set --
lcheck '[c.get("think", "none") for c in chats] == ["medium", "high", "high", "low", "none"]' "effort → think; none for a model that does not reason"
lcheck 'chats[-1]["model"] == "plain:latest"' "an id without a tag means :latest"
lget "$OPORT" __up && ok "a server that was up is left up" || bad "the server that was up is gone"
[[ ! -e "$LD/ollama-env" ]] && ok "…and no second one is started" || bad "ollama serve was run"
# a model someone else loaded, with enough context: used as it is, left loaded
lreset; printf '{"small:7b": 16384}' > "$LD/ollama-loaded"
out=$($ORCH run local --model small --task t "x"); expect_rc 0 $? "run on an already loaded model"
lcheck 'chats[0]["options"]["num_ctx"] == 16384 and "keep_alive" not in chats[0] and not unloads' "its context is used, it is not unloaded"
# rules=yes sends the role and the project rules
lreset; $ORCH profile set local box --opt rules=yes >/dev/null
$ORCH run local --model small --task t "x" >/dev/null
lcheck '"Lanewise executor" in chats[0]["messages"][0]["content"]' "rules=yes: the role goes with the system prompt"
$ORCH profile set local box --opt rules= >/dev/null
# a cut-off answer is not DONE
printf '"length"' > "$LD/done_reason"
out=$($ORCH run local --model small --task t "x"); expect_rc 0 $? "a cut-off answer"
contains "$out" "\[PARTIAL\] loc-" "…is PARTIAL"
contains "$out" "cut off at max_output=4096" "…and says why"
rm -f "$LD/done_reason"
# the time limit: exit 124, what the run loaded is unloaded
lreset; printf '30' > "$LD/slow"
out=$($ORCH run local --model small --timeout 10s --task t "x"); expect_rc 124 $? "a run over its time → 124"
contains "$out" "\[TIMEOUT\]" "…reported as TIMEOUT"
lcheck 'len(unloads) == 1' "…and the model is unloaded"
rm -f "$LD/slow"
# a redirect is never followed
lreset; lserve lmstudio "$LPORT"; printf '"http://127.0.0.1:%s/elsewhere"' "$LPORT" > "$LD/redirect"
out=$($ORCH run local --model small --task t "x"); expect_rc 1 $? "a redirecting server → failed"
lcheck 'not any(r["path"] == "/elsewhere" for r in l)' "…and the redirect is not followed"
rm -f "$LD/redirect"; lget "$LPORT" __shutdown

# LM Studio with server and daemon down: both brought up, the model loaded and unloaded, both stopped
sleep 1; lreset
out=$($ORCH run local --model medium --effort low --input app.txt --task "lm run" "Extract"); expect_rc 0 $? "run on LM Studio"
contains "$out" "ANSWER-MARKER" "the message output is the answer"
lacks "$out" "THINKING-TEXT" "the reasoning output is left out"
lcheck '[r["body"] for r in l if r["path"] == "/api/v1/models/load"] == [{"model": "vendor/small-7b", "context_length": 8192, "echo_load_config": True}]' "load: the context and echo_load_config"
lcheck 'lchats[0]["model"] == "inst-1" and lchats[0]["store"] is False and lchats[0]["stream"] is False and lchats[0]["context_length"] == 8192 and lchats[0]["reasoning"] == "off" and lchats[0]["max_output_tokens"] == 4096' "chat: the instance, store false, reasoning off"
lcheck '"=== app.txt ===\nhello" in lchats[0]["input"] and "STATUS:" in lchats[0]["system_prompt"]' "chat: the inputs and the system prompt"
lcheck '[r["body"] for r in l if r["path"] == "/api/v1/models/unload"] == [{"instance_id": "inst-1"}]' "the instance it loaded is unloaded"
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
# a server and an instance that are there already: neither touched
lserve lmstudio "$LPORT"; lreset; printf '{"vendor/small-7b": [["mine", 16384]]}' > "$LD/lm-loaded"
$ORCH run local --model medium --effort high --task t "x" >/dev/null; expect_rc 0 $? "run on a loaded instance"
lcheck 'lchats[0]["model"] == "mine" and lchats[0]["context_length"] == 16384 and lchats[0]["reasoning"] == "high"' "the loaded instance is used"
lcheck 'not any(r["path"].startswith("/api/v1/models/") for r in l)' "nothing is loaded or unloaded"
! grep -qE 'server (start|stop)|daemon (up|down)' "$LD/lms.log" && ok "a running LM Studio is not started or stopped" || bad "lms start/stop on a running server"

# private runs: LM Link must clearly be off; the answer stays in the run folder
lreset
for link in on weird; do
  out=$(FAKE_LINK=$link $ORCH run local --model medium --private --task t "x"); expect_rc 2 $? "private on LM Studio, LM Link $link → refused"
done
contains "$out" "lms link disable" "…with the way out"
lcheck 'not lchats' "…and nothing is sent"
out=$(FAKE_LINK=on $ORCH run local --model medium --task t "x"); expect_rc 0 $? "not private: goes on with LM Link on"
out=$(FAKE_LINK=text-off $ORCH run local --model medium --private --task t "x"); expect_rc 0 $? "private with LM Link off in text"
out=$(FAKE_LINK=offline $ORCH run local --model medium --private --task t "x"); expect_rc 0 $? "private with LM Link offline (not logged in)"
out=$(FAKE_LINK=offline-text $ORCH run local --model medium --private --task t "x"); expect_rc 0 $? "private with LM Link not running, in text"
lget "$LPORT" __shutdown
before=$(grep -c . "$ORCH_HOME/usage.jsonl")
out=$($ORCH run local --model small --private --input secret.log --task "private run" "Summarize"); expect_rc 0 $? "private run"
contains "$out" "STATUS: DONE" "private: the STATUS word"
contains "$out" "tokens: input 123" "private: the token counts"
contains "$out" "output.md" "private: where the answer is"
lacks "$out" "ANSWER-MARKER" "private: no answer text on stdout"
lacks "$out" "CLIENT-SECRET" "private: no input text on stdout"
RD="$(rundir "$out")"
grep -q ANSWER-MARKER "${RD}output.md" && ok "private: output.md has the answer" || bad "private output.md"
[[ "$(grep -rlE 'ANSWER-MARKER|CLIENT-SECRET' "$RD" "$ORCH_HOME" | sed 's|.*/||')" == "output.md" ]] \
  && ok "private: the answer and the input are in no log, state, usage log or Telegram outbox" \
  || { bad "private content outside output.md"; grep -rlE 'ANSWER-MARKER|CLIENT-SECRET' "$RD" "$ORCH_HOME"; }
[[ $(grep -c . "$ORCH_HOME/usage.jsonl") -gt $before && ! -e "${RD}response.json" && ! -e "${RD}usage_live.json" ]] \
  && ok "private: logged, with no raw response and no live state" || bad "private run files"
out=$(ORCH_LOCAL_FREE_GB=1 $ORCH run local --model small --private --task t "x"); expect_rc 75 $? "private run without memory → 75"
contains "$out" "private content goes to no other lane" "…no fallback is suggested for private content"

# refusals
lreset
out=$($ORCH run local --model small --mode write --task t "x"); expect_rc 2 $? "write mode → refused"
contains "$out" "writes no files" "…and says so"
out=$($ORCH run local --model ollama:far:cloud --task t "x"); expect_rc 2 $? "a cloud model → refused"
contains "$out" "cloud model" "…and says so"
lcheck 'not chats' "…nothing is sent to it"
$ORCH profile set local box --opt ollama_url=http://models.example.invalid:11434 >/dev/null
out=$($ORCH run local --model small --task t "x"); expect_rc 2 $? "a profile URL off this machine → refused"
contains "$out" "not an address of this machine" "…and says so"
$ORCH profile set local box --opt ollama_url= >/dev/null
out=$(OLLAMA_HOST=models.example.invalid $ORCH run local --model small --task t "x"); expect_rc 2 $? "OLLAMA_HOST off this machine → refused"
lreset; $ORCH profile set local box --opt max_ctx=8192 >/dev/null
out=$($ORCH run local --model small --input big.txt --task t "x"); expect_rc 1 $? "input over the context limit → failed"
contains "$out" "does not fit: ≈.* tokens of prompt and files + 4096 for the answer" "…with the numbers"
lcheck 'not o' "…before any request"
$ORCH profile set local box --opt max_ctx= >/dev/null
out=$($ORCH run local --model small --input no-such.txt "x" 2>&1); expect_rc 2 $? "a missing input → 2"
out=$($ORCH run local --model small --input 'no-such-*' "x" 2>&1); expect_rc 2 $? "a glob that matches nothing → 2"
out=$($ORCH run codex --input app.txt "x" 2>&1); expect_rc 2 $? "--input with another provider → 2"
out=$($ORCH run deepseek --private "x" 2>&1); expect_rc 2 $? "--private with another provider → 2"
out=$($ORCH run local --model tiny --task t "x"); expect_rc 75 $? "an unknown alias → 75"
contains "$out" "PROFILE_OFF local — unknown local model 'tiny'" "…named"
out=$($ORCH run local --model ollama:absent --task t "x"); expect_rc 1 $? "a model that is not installed → failed"
lreset
out=$(ORCH_LOCAL_FREE_GB=1 $ORCH run local --model small --task t "x"); expect_rc 75 $? "not enough memory → 75"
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
out=$($ORCH run local --model small --task t "x"); expect_rc 75 $? "a second local run at once → 75"
contains "$out" "another local run is in progress" "…and says so"
touch "$LD/release"; wait "$LOCK_PID"
rm -f "$LD/locked" "$LD/release"
lget "$OPORT" __shutdown
sleep 1
! lget "$OPORT" __up || bad "the fake ollama server is still up"
out=$(FAKE_OLLAMA=fail $ORCH run local --model small --task t "x"); expect_rc 75 $? "a server that cannot be started → 75"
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

$ORCH profile use local inherit --default >/dev/null
$ORCH profile rm local box --force >/dev/null
rm -f secret.log big.txt
for p in $LSERVERS; do kill "$p" 2>/dev/null; wait "$p" 2>/dev/null; done     # only the servers started above
unset ORCH_OLLAMA_BIN ORCH_LMS_BIN OLLAMA_HOST ORCH_TESTING ORCH_LOCAL_FREE_GB FAKE_LOCAL_DIR FAKE_LMS_PORT
