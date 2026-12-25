# needs: 53-local-lane
echo "── local lane: agent runs (a fake claude on the fake local servers)"
# The fake servers, fake ollama / lms and their helpers (lreset, lserve, lcheck, lstate) are 53's. The fake claude here
# records what an agent run gave it: arguments, environment, system prompt, and what it saw while it ran.
export FAKE_LOCAL_DIR FAKE_LMS_PORT="$LPORT" ORCH_OLLAMA_BIN ORCH_LMS_BIN OLLAMA_HOST="127.0.0.1:$OPORT" FAKE_SURVIVOR_PID
FAKE_LOCAL_DIR="$(native "$LD")"
ORCH_OLLAMA_BIN="$(native "$T/fakebin/fake_ollama.py")"
ORCH_LMS_BIN="$(native "$T/fakebin/fake_lms.py")"
export ORCH_TESTING=1 ORCH_LOCAL_FREE_GB="8+4"
unset OLLAMA_CONTEXT_LENGTH
# managed Claude Code settings: this folder stands for the machine's (test-only override; empty: none)
export ORCH_TEST_MANAGED_SETTINGS_DIRS; ORCH_TEST_MANAGED_SETTINGS_DIRS="$(native "$T/managed")"
mkdir -p "$T/managed"
FAKE_PY="$(native "$T/fakebin/fake_local.py")"
FAKE_SURVIVOR_PID=""
cat > "$T/fakebin/fake_agent.py" <<'EOF'
import json, os, sys, time, urllib.request
from pathlib import Path
sys.dont_write_bytecode = True
sys.path.insert(0, os.environ["FAKE_ADAPTERS"])
import _local_servers as S

args = sys.argv[1:]
prompt = sys.stdin.read()
base = os.environ.get("ANTHROPIC_BASE_URL", "")
opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))


def get(path):
    try:
        return json.load(opener.open(base + path, timeout=5))
    except (OSError, ValueError):
        return {}


loaded = {m["model"]: m["context_length"] for m in get("/api/ps").get("models", [])}
for m in get("/api/v1/models").get("models", []):
    loaded.update({i["id"]: i["config"]["context_length"] for i in m.get("loaded_instances", [])})
try:
    with S.RunLock(Path(os.environ["ORCH_HOME"]) / ".local-run.lock"):
        held = False
except S.Unavailable:
    held = True
system = open(args[args.index("--append-system-prompt-file") + 1], encoding="utf-8").read()
with open(os.environ["FAKE_AGENT_LOG"], "w", encoding="utf-8") as f:
    json.dump({"args": args, "env": dict(os.environ), "system": system, "prompt": prompt, "cwd": os.getcwd(),
               "loaded": loaded, "lock_held": held, "config_there": os.path.isdir(os.environ["CLAUDE_CONFIG_DIR"]),
               "tmp_there": os.path.isdir(os.environ.get("CLAUDE_CODE_TMPDIR") or "/nonexistent"),
               "marker": os.path.exists(os.path.join(os.environ["ORCH_HOME"], ".local-loaded.json"))}, f)

mode = os.environ.get("FAKE_AGENT", "ok")
mark = os.environ.get("FAKE_AGENT_MARK", "AGENT-MARKER")
emit = lambda o: print(json.dumps(o), flush=True)
say = lambda content, **u: emit({"type": "assistant", "message": {"id": "m%d" % len(content), "model": "local-model",
                                                                 "content": content, "usage": u}})


def result(text, error=False, **more):
    emit(dict({"type": "result", "subtype": "success", "is_error": error, "num_turns": 3, "duration_ms": 4000,
               "result": text, "usage": {"input_tokens": 900, "cache_creation_input_tokens": 0,
                                         "cache_read_input_tokens": 100, "output_tokens": 0}}, **more))


emit({"type": "system", "subtype": "init"})
if mode == "sleep":
    time.sleep(120)
elif mode == "noresult":
    sys.exit(3)
elif mode == "as-text":
    result(json.dumps({"name": "Read", "arguments": {"file_path": "app.txt"}}))
elif mode == "as-fenced-text":
    result('I will list the files.\n```json\n{"tool": "Bash", "input": {"command": "ls"}}\n```')
elif mode == "500":
    result("API Error: 500 the chat template failed: System message must be at the beginning. " + mark, True,
           api_error_status=500)
    sys.exit(1)
elif mode == "down":
    result("API Error: Connection error.", True)
    sys.exit(1)
elif mode == "reload":          # the server dropped the model during the run and loaded it again with its default
    with open(os.path.join(os.environ["FAKE_LOCAL_DIR"], "ollama-loaded"), "w", encoding="utf-8") as f:
        json.dump({"small:7b": 4096}, f)
    result("\nSTATUS: DONE\nAGENT-ANSWER")
elif mode == "long":            # a request that fills the context
    say([{"type": "tool_use", "name": "Read", "input": {"file_path": "app.txt"}}], input_tokens=29000,
        cache_read_input_tokens=1000, output_tokens=10)
    result("STATUS: DONE\nAGENT-ANSWER")
elif mode == "example":         # a report that shows a tool call as an example is not one
    say([{"type": "tool_use", "name": "Read", "input": {"file_path": "app.txt"}}])
    result('STATUS: DONE\nThe log holds {"name": "Read", "arguments": {}} on line 3.')
else:
    say([{"type": "tool_use", "name": "Read", "input": {"file_path": mark + ".txt"}}], input_tokens=500, output_tokens=0)
    emit({"type": "user", "message": {"content": [{"type": "tool_result", "is_error": True, "content": mark}]}})
    say([{"type": "text", "text": "thinking about " + mark},
         {"type": "tool_use", "name": "Edit", "input": {"old_string": mark, "new_string": mark + "2"}},
         {"type": "tool_use", "name": mark, "input": {}}])
    print("not an event " + mark, flush=True)
    print("a warning " + mark, file=sys.stderr, flush=True)
    if "Write" in args[args.index("--tools") + 1].split(","):
        Path("agent-wrote.txt").write_text("written\n", encoding="utf-8")
    result("STATUS: DONE\nAGENT-ANSWER " + mark)
EOF
export FAKE_AGENT_LOG FAKE_ADAPTERS
FAKE_AGENT_LOG="$(native "$T/agent.json")"
FAKE_ADAPTERS="$(native "$PLUGIN/adapters")"
LA_CLAUDE="$ORCH_CLAUDE_BIN"
export ORCH_CLAUDE_BIN; ORCH_CLAUDE_BIN="$(native "$T/fakebin/fake_agent.py")"

LP="$T/agent-proj"; mkdir -p "$LP" && cd "$LP" || die "cannot create the agent project"
git init -q && git config user.email t@t && git config user.name t
echo "hello" > app.txt; echo "AGENT-RULES-MARKER" > AGENTS.md
git add . && git commit -qm init
LPN="$(native "$LP")"
$ORCH profile set local box --opt small=ollama:small:7b --opt medium=lmstudio:vendor/small-7b >/dev/null
$ORCH profile use local box --default >/dev/null
areset() { lreset; rm -f "$T/agent.json"; }
# acheck '<python expr over r (the record), a (its arguments), e (its environment)>' 'name'
acheck() {
  $PY -c 'import json, os, sys
r = json.load(open(sys.argv[1], encoding="utf-8")); a, e = r["args"], r["env"]
opt = lambda n: a[a.index(n) + 1]
allowed = a[a.index("--allowedTools") + 1:]
same = lambda x, y: os.path.normcase(os.path.realpath(x)) == os.path.normcase(os.path.realpath(y))
sys.exit(0 if eval(sys.argv[2], dict(globals())) else 1)' "$FAKE_AGENT_LOG" "$1" && ok "$2" \
    || { bad "$2"; cut -c1-3000 "$T/agent.json" 2>/dev/null; echo; }
}
not_run() { [[ ! -e "$T/agent.json" ]] && ok "$1" || bad "$1: claude was started"; }

# which runs are agent runs
areset
out=$($ORCH run local --model small --input app.txt --task t "x"); expect_rc 0 $? "analysis with --input → one request"
not_run "…no claude"
lcheck 'len(chats) == 1' "…the text goes to /api/chat"
out=$($ORCH run local --model small --mode write --task t "x" 2>&1); expect_rc 2 $? "write without --cd → refused"
contains "$out" "orch run local --mode write needs --cd <folder>" "…and says what it needs"
out=$($ORCH run local --model small --mode write --cd "$LPN" --input app.txt --task t "x" 2>&1); expect_rc 2 $? "write with --input → refused"
contains "$out" "an agent run reads files itself" "…and says why"
not_run "…no claude for a refused run"
out=$($ORCH run --help); contains "$out" "analysis without --input, is an agent" "run --help says which local runs are agent runs"

# analysis without --input on LM Studio, the server down: started, the model loaded with agent_ctx first, all cleaned up
areset
out=$(ANTHROPIC_API_KEY=sk-parent-key ANTHROPIC_AUTH_TOKEN=parent-token ANTHROPIC_CUSTOM_HEADERS=x:y \
  ANTHROPIC_BASE_URL=https://api.example.invalid CLAUDE_CODE_OAUTH_TOKEN=parent-oauth CLAUDECODE=1 \
  CLAUDE_CODE_MESSAGING_TOKEN=m https_proxy=http://proxy.example.invalid:8080 ALL_PROXY=http://proxy.example.invalid:8080 \
  $ORCH run local --model medium --task "read only" "Look at app.txt"); expect_rc 0 $? "an analysis agent run on LM Studio"
contains "$out" "\[OK\] loc-.* · Local@box lmstudio:vendor/small-7b effort=(default) mode=analysis" "header: the model on this machine"
contains "$out" "AGENT-ANSWER" "the answer is printed"
acheck 'a[0] == "-p" and "--bare" in a and opt("--setting-sources") == "user" and "--strict-mcp-config" in a and "--no-session-persistence" in a and opt("--permission-mode") == "dontAsk" and opt("--output-format") == "stream-json"' "claude -p --bare, isolated, dontAsk"
acheck 'opt("--tools") == "Read,Grep,Glob,Bash" and opt("--model") == "inst-1"' "analysis tools; the instance it loaded"
acheck '"Bash(git diff:*)" in allowed and not any(x.startswith(("Edit", "Write")) for x in allowed) and "Read(**/.env)" in a' "rules: git reads only, secrets denied"
acheck '"Lanewise executor" in r["system"] and "AGENT-RULES-MARKER" in r["system"] and r["prompt"] == "Look at app.txt"' "role and project rules in the appended system prompt"
acheck 'same(r["cwd"], sys.argv[1].replace("agent.json", "agent-proj"))' "it runs in the project folder"
acheck '{k for k in e if k.startswith("ANTHROPIC_")} == {"ANTHROPIC_BASE_URL", "ANTHROPIC_AUTH_TOKEN", "ANTHROPIC_MODEL", "ANTHROPIC_DEFAULT_OPUS_MODEL", "ANTHROPIC_DEFAULT_SONNET_MODEL", "ANTHROPIC_DEFAULT_HAIKU_MODEL", "ANTHROPIC_DEFAULT_FABLE_MODEL", "ANTHROPIC_SMALL_FAST_MODEL"}' "no ANTHROPIC_* of the parent: no key, no headers"
acheck '{k for k in e if k.startswith("CLAUDE")} - {"CLAUDE_CODE_GIT_BASH_PATH"} == {"CLAUDE_CONFIG_DIR", "CLAUDE_CODE_SUBAGENT_MODEL", "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC", "CLAUDE_CODE_DISABLE_FEEDBACK_SURVEY", "CLAUDE_CODE_DISABLE_OFFICIAL_MARKETPLACE_AUTOINSTALL", "CLAUDE_CODE_DISABLE_AUTO_MEMORY", "CLAUDE_STREAM_IDLE_TIMEOUT_MS", "CLAUDE_CODE_MAX_RETRIES", "CLAUDE_CODE_MAX_CONTEXT_TOKENS", "CLAUDE_CODE_MAX_OUTPUT_TOKENS", "CLAUDE_CODE_FILE_READ_MAX_OUTPUT_TOKENS"}' "no CLAUDE* of the parent: no OAuth token, session or messaging"
acheck 'e["ANTHROPIC_BASE_URL"] == "http://127.0.0.1:%s" % os.environ["FAKE_LMS_PORT"] and e["ANTHROPIC_AUTH_TOKEN"] == "local" and {e[k] for k in e if k.endswith("_MODEL") and k.startswith(("ANTHROPIC_", "CLAUDE_"))} == {"inst-1"}' "loopback base URL, every model variable the local one"
acheck 'all(e[k] == "1" for k in ("CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC", "DISABLE_TELEMETRY", "DISABLE_ERROR_REPORTING", "DISABLE_AUTOUPDATER", "DISABLE_FEEDBACK_COMMAND"))' "Claude Code own traffic off"
acheck 'e["CLAUDE_CODE_MAX_RETRIES"] == "2" and "CLAUDE_CODE_TMPDIR" not in e' "two retries of a failing request; the temporary folder as usual"
acheck 'e["HTTP_PROXY"] == e["HTTPS_PROXY"] == "http://127.0.0.1:9" and e["NO_PROXY"] == "127.0.0.1,localhost,::1" and {e[k] for k in e if k.lower() in ("http_proxy", "https_proxy", "all_proxy", "no_proxy")} == {"http://127.0.0.1:9", "127.0.0.1,localhost,::1"}' "a dead proxy for everything but loopback"
acheck 'e["API_TIMEOUT_MS"] == "900000" and e["CLAUDE_CODE_MAX_CONTEXT_TOKENS"] == "32768" and e["CLAUDE_CODE_MAX_OUTPUT_TOKENS"] == "4096" and e["CLAUDE_CODE_FILE_READ_MAX_OUTPUT_TOKENS"] == "8192" and e["BASH_MAX_OUTPUT_LENGTH"] == "20480"' "the turn timeout, the window and the output limits"
acheck 'same(e["CLAUDE_CONFIG_DIR"], os.path.join(os.environ["ORCH_HOME"], "workers", "local-" + sys.platform)) and r["config_there"]' "its own config folder under the personal one"
acheck 'r["loaded"] == {"inst-1": 32768} and r["lock_held"]' "the model is loaded with agent_ctx before claude starts, the run lock held"
acheck 'r["marker"]' "the instance it loaded is noted in the personal folder while it runs"
[[ ! -e "$ORCH_HOME/.local-loaded.json" ]] && ok "…and the note is gone once it is unloaded" || bad "the loaded-instance note is left"
lcheck '[r["body"] for r in l if r["path"] == "/api/v1/models/load"] == [{"model": "vendor/small-7b", "context_length": 32768, "echo_load_config": True}] and not lchats' "load: agent_ctx; no single request"
lcheck '[r["body"] for r in l if r["path"] == "/api/v1/models/unload"] == [{"instance_id": "inst-1"}]' "the instance it loaded is unloaded"
! lget "$LPORT" __up && grep -q 'daemon down' "$LD/lms.log" && ok "the server and daemon it started are stopped" || { bad "LM Studio still up"; lget "$LPORT" __shutdown; }
RD="$(rundir "$out")"
grep -q '→ Read AGENT-MARKER.txt' "${RD}log.txt" && ok "the log shows the tool calls" || bad "no tool lines"
$PY -c 'import json, sys
u = json.load(open(sys.argv[1] + "usage.json", encoding="utf-8"))
assert u["provider"] == "local" and u["model"] == "lmstudio:vendor/small-7b" and u["billing"] == "local" and u["cost_usd"] == 0, u
assert u["input_tokens"] == 900 and u["cached_input_tokens"] == 100 and u["output_tokens"] == 0 and u["duration_s"] == 4 and u["load_time_s"] == 1.5, u
r = [json.loads(x) for x in open(sys.argv[2], encoding="utf-8")][-1]
assert r["provider"] == "local" and r["billing"] == "local" and r["cost_usd"] == 0 and r["model"] == "lmstudio:vendor/small-7b" and r["status"] == "OK", r' \
  "$RD" "$ORCH_HOME/usage.jsonl" && ok "usage.json and the usage log: local, \$0, the tokens as the server gave them" || bad "usage of an agent run"

# a write run on Ollama, the server down: started with OLLAMA_CONTEXT_LENGTH, the model loaded with no options
areset
out=$($ORCH run local --model small --mode write --cd "$LPN" --allow 'Bash(npm test:*)' --task t "fix it"); expect_rc 0 $? "a write agent run on Ollama"
[[ -f "$LP/agent-wrote.txt" ]] && ok "…it works in --cd" || bad "nothing written in --cd"
rm -f "$LP/agent-wrote.txt"
acheck 'opt("--tools") == "Read,Grep,Glob,Edit,Write,Bash" and opt("--model") == "small:7b" and e["ANTHROPIC_MODEL"] == "small:7b"' "write tools; the Ollama model"
acheck '"Edit(/**)" in allowed and "Write(/**)" in allowed and "Bash(npm test:*)" in allowed' "rules: edits inside --cd, the --allow rule"
acheck 'e["ANTHROPIC_BASE_URL"] == "http://" + os.environ["OLLAMA_HOST"] and r["loaded"] == {"small:7b": 32768} and r["lock_held"]' "loaded with agent_ctx before claude starts"
$PY -c 'import json, sys
e = json.load(open(sys.argv[1], encoding="utf-8"))
assert e["OLLAMA_CONTEXT_LENGTH"] == "32768" and e["OLLAMA_NO_CLOUD"] == "1", e' "$LD/ollama-env" \
  && ok "ollama serve gets OLLAMA_CONTEXT_LENGTH=agent_ctx" || bad "environment of ollama serve"
lcheck '[r["body"] for r in o if r["path"] == "/api/generate"] == [{"model": "small:7b", "stream": False, "keep_alive": "10m"}]' "preload: no options, so the context requests will get"
lcheck 'unloads == [{"model": "small:7b", "messages": [], "keep_alive": 0}] and not chats' "the model it loaded is unloaded"
! lget "$OPORT" __up && ok "the server it started is stopped" || { bad "ollama still up"; lget "$OPORT" __shutdown; }

# an Ollama server that is already up: the context is checked, never assumed
lserve ollama "$OPORT"
areset
out=$($ORCH run local --model small --task t "x"); expect_rc 75 $? "a running Ollama whose default context is below agent_ctx → 75"
contains "$out" "CAPACITY local — the context cannot be guaranteed: requests to the Ollama server at .* get a context of 4096 for ollama:small:7b, below agent_ctx=32768" "…with the figures and why"
contains "$out" "OLLAMA_CONTEXT_LENGTH" "…and the way out"
not_run "…claude is not started"
lcheck 'len(unloads) == 1' "…and what it loaded is unloaded"
areset; printf '32768' > "$LD/ollama-default-ctx"
out=$($ORCH run local --model small --task t "x"); expect_rc 0 $? "a running Ollama whose default context is agent_ctx"
[[ ! -e "$LD/ollama-env" ]] && ok "…no second server is started" || bad "ollama serve was run"
lget "$OPORT" __up && ok "…and the running one is left up" || bad "the server is gone"
areset; printf '65536' > "$LD/ollama-default-ctx"
out=$($ORCH run local --model small --task t "x"); expect_rc 0 $? "a default context far above what the memory check covered, the RAM reserve still free → runs"
grep -qF "ollama:small:7b was loaded with a context of 65536, more than the 32768 the memory check covered; the RAM reserve is still free" "$(rundir "$out")log.txt" && ok "…and says so in its log" || bad "no note of the larger context in the log"
areset; printf '65536' > "$LD/ollama-default-ctx"
out=$(ORCH_LOCAL_FREE_GB=20+0 $ORCH run local --model small --task t "x"); expect_rc 75 $? "…the same with the RAM reserve reached after the load → 75"
contains "$out" "loaded ollama:small:7b with a context of 65536, more than the 32768 the memory check covered, and the RAM reserve is no longer free" "…with the figures"
contains "$out" "set agent_ctx=65536 only if it fits" "…and the way out"
lcheck 'len(unloads) == 1' "…and what it loaded is unloaded"
not_run "…claude is not started"
areset; printf '65536' > "$LD/ollama-num-ctx"
out=$(ORCH_LOCAL_FREE_GB=9 $ORCH run local --model small --task t "x"); expect_rc 75 $? "a Modelfile num_ctx above agent_ctx: memory is checked for it"
contains "$out" "needs ≈11.0 GB" "…for 65536 tokens, not 32768"
lcheck 'not any(r["path"] == "/api/generate" for r in o)' "…nothing is loaded"
areset; printf '65536' > "$LD/ollama-num-ctx"
out=$($ORCH run local --model small --task t "x"); expect_rc 0 $? "…and it runs when that fits"
areset; printf '32768' > "$LD/ollama-num-ctx"
out=$($ORCH run local --model small --task t "x"); expect_rc 0 $? "a Modelfile num_ctx of agent_ctx guarantees it"
areset; printf '8192' > "$LD/ollama-num-ctx"
out=$($ORCH run local --model small --task t "x"); expect_rc 75 $? "a Modelfile num_ctx below agent_ctx → 75"
contains "$out" "sets num_ctx 8192 in its Modelfile" "…and says why"
lcheck 'not any(r["path"] == "/api/generate" for r in o)' "…nothing is loaded"
areset; printf '"0.13.5"' > "$LD/ollama-version"
out=$($ORCH run local --model small --task t "x"); expect_rc 75 $? "an Ollama older than 0.14 → 75"
contains "$out" "Ollama 0.13.5 at .* has no Anthropic-compatible endpoint: an agent run or a lead needs 0.14 or newer" "…and says what it needs"
not_run "…claude is not started"
areset; printf '{"small:7b": 65536}' > "$LD/ollama-loaded"
out=$($ORCH run local --model small --task t "x"); expect_rc 0 $? "a model someone else loaded with enough context"
lcheck 'not any(r["path"] == "/api/generate" for r in o) and not unloads' "…is used as it is: not reloaded, not unloaded"
acheck 'r["loaded"] == {"small:7b": 65536}' "…and claude gets it"
areset; printf '{"small:7b": 65536}' > "$LD/ollama-loaded"
out=$(FAKE_AGENT=reload $ORCH run local --model small --task t "x"); expect_rc 0 $? "…loaded again with less during the run"
contains "$out" "\[PARTIAL\]" "…is reported PARTIAL, not DONE"
contains "$out" "the Ollama server loaded the model again during the run, with a context of 4096, below agent_ctx=32768" "…with the figures"
areset; printf '{"small:7b": 8192}' > "$LD/ollama-loaded"
out=$($ORCH run local --model small --task t "x"); expect_rc 75 $? "a model someone else loaded with too little context → 75"
contains "$out" "is already loaded with a context of 8192, below agent_ctx=32768, and a model this run did not load is not reloaded" "…and says why"
lcheck 'not any(r["path"] == "/api/generate" for r in o) and not unloads' "…nothing is loaded or unloaded"
not_run "…claude is not started"
lstop "$OPORT"

# LM Studio: an instance that is there, an endpoint that is not, a load with too little context
lserve lmstudio "$LPORT"
areset; printf '{"vendor/small-7b": [["mine", 40000]]}' > "$LD/lm-loaded"
out=$($ORCH run local --model medium --task t "x"); expect_rc 0 $? "a loaded instance with enough context"
acheck 'e["ANTHROPIC_MODEL"] == "mine"' "…is used"
lcheck 'not any(r["path"].startswith("/api/v1/models/") for r in l)' "…nothing is loaded or unloaded"
areset; printf '"old"' > "$LD/lm-messages"
out=$($ORCH run local --model medium --task t "x"); expect_rc 75 $? "an LM Studio without /v1/messages → 75"
contains "$out" "does not serve /v1/messages: an agent run or a lead needs LM Studio 0.4.1 or newer" "…and says what it needs"
lcheck 'not any(r["path"] == "/api/v1/models/load" for r in l)' "…nothing is loaded"
not_run "…claude is not started"
areset; printf '2048' > "$LD/lm-load-ctx"
out=$($ORCH run local --model medium --task t "x"); expect_rc 75 $? "a load with less context than agent_ctx → 75"
contains "$out" "CAPACITY local — LM Studio loaded the model with a context of 2048, not the 32768 tokens of context this run needs" "…and says why"
lstate 'not s["vendor/small-7b"]' "…the instance is unloaded"
not_run "…claude is not started"
[[ ! -e "$ORCH_HOME/.local-loaded.json" ]] && ok "…and its note is gone" || bad "the loaded-instance note is left"

# an instance a stopped run left loaded (on Windows a stop ends the adapter at once): the next local run unloads it
areset; printf '{"vendor/small-7b": [["inst-9", 32768], ["theirs", 32768]]}' > "$LD/lm-loaded"
printf '{"url": "http://127.0.0.1:%s", "model": "vendor/small-7b", "instance": "inst-9", "context": 32768}' "$LPORT" > "$ORCH_HOME/.local-loaded.json"
out=$($ORCH run local --model medium --task t "x"); expect_rc 0 $? "a run after one that left an instance loaded"
lstate '[i[0] for i in s["vendor/small-7b"]] == ["theirs"]' "…unloads the noted instance only"
[[ ! -e "$ORCH_HOME/.local-loaded.json" ]] && ok "…and drops the note" || bad "the note is left"
areset; printf '{"vendor/small-7b": [["inst-9", 40000]]}' > "$LD/lm-loaded"
printf '{"url": "http://127.0.0.1:%s", "model": "vendor/small-7b", "instance": "inst-9", "context": 32768}' "$LPORT" > "$ORCH_HOME/.local-loaded.json"
out=$($ORCH run local --model medium --task t "x"); expect_rc 0 $? "a noted instance id that is loaded with another context"
lstate 's["vendor/small-7b"] == [["inst-9", 40000]]' "…is someone else's: left loaded"
[[ ! -e "$ORCH_HOME/.local-loaded.json" ]] && ok "…and the note is dropped" || bad "the note is left"

areset; printf '{"vendor/small-7b": [["inst-9", 32768]]}' > "$LD/lm-loaded"
printf '{"url": "http://127.0.0.1:%s", "model": "vendor/small-7b", "instance": "inst-9", "context": null}' "$LPORT" > "$ORCH_HOME/.local-loaded.json"
out=$($ORCH run local --model medium --task t "x"); expect_rc 0 $? "a note without a context (the load reported none)"
lstate 'not s["vendor/small-7b"]' "…the instance is unloaded by its id"
# a load that does not answer in time and an unload that fails: the instance is noted until a run unloads it
areset; printf '2' > "$LD/lm-load-slow"; printf '1' > "$LD/lm-unload-error"
out=$(ORCH_LOCAL_LOAD_WAIT=0.5 $ORCH run local --model medium --task t "x"); expect_rc 124 $? "a load that does not answer, and its instance cannot be unloaded"
grep -qF '"instance": "inst-1"' "$ORCH_HOME/.local-loaded.json" && ok "…the instance is noted" || bad "no note of the instance left loaded"
rm -f "$LD/lm-load-slow" "$LD/lm-unload-error"
out=$($ORCH run local --model medium --task t "x"); expect_rc 0 $? "…the next run"
lstate 'not s["vendor/small-7b"]' "…unloads it"
[[ ! -e "$ORCH_HOME/.local-loaded.json" ]] && ok "…and drops the note" || bad "the note is left"

# the profile's fields
for bad_opt in agent_ctx=100 agent_tools=Foo agent_tools=WebFetch agent_full_prompt=maybe agent_turn_timeout=0 \
    agent_turn_timeout=299 agent_turn_timeout=1801; do
  $ORCH profile set local box --opt "$bad_opt" >/dev/null 2>&1; expect_rc 1 $? "profile: $bad_opt is refused"
done
out=$($ORCH profile set local box --opt agent_turn_timeout=60 2>&1); contains "$out" "300–1800" "…the turn timeout's range is named"
$ORCH profile set local box --opt agent_ctx=16384 --opt agent_turn_timeout=600 --opt agent_tools=bash,read >/dev/null; expect_rc 0 $? "profile: agent fields"
areset
out=$($ORCH run local --model medium --task t "x"); expect_rc 0 $? "a run with agent_ctx, agent_turn_timeout and agent_tools"
acheck 'opt("--tools") == "Read,Bash"' "agent_tools narrows the mode's tools"
acheck 'e["CLAUDE_CODE_MAX_CONTEXT_TOKENS"] == "16384" and e["API_TIMEOUT_MS"] == "600000" and e["CLAUDE_STREAM_IDLE_TIMEOUT_MS"] == "600000" and r["loaded"] == {"inst-1": 16384}' "agent_ctx is loaded and named; the turn timeout"
$ORCH profile set local box --opt agent_ctx= --opt agent_turn_timeout= --opt agent_tools=Bash,Read,Edit >/dev/null
areset
out=$($ORCH run local --model medium --task t "x"); expect_rc 2 $? "a tool the mode does not have → refused"
contains "$out" "agent_tools names Edit, which a run in analysis mode does not have (Read,Grep,Glob,Bash)" "…named"
not_run "…claude is not started"
lcheck 'not l' "…and no server is asked"
out=$($ORCH run local --model medium --mode write --cd "$LPN" --task t "x"); expect_rc 0 $? "…the same list in write mode"
rm -f "$LP/agent-wrote.txt"
acheck 'opt("--tools") == "Read,Edit,Bash"' "…is what the run has"
$ORCH profile set local box --opt agent_tools= --opt agent_full_prompt=yes >/dev/null
areset
out=$($ORCH run local --model medium --task t "x"); expect_rc 0 $? "agent_full_prompt=yes"
acheck '"--bare" not in a and opt("--setting-sources") == "user"' "…drops --bare, still no project settings"
$ORCH profile set local box --opt agent_full_prompt= >/dev/null
areset
out=$($ORCH run local --model medium --allow 'WebFetch(domain:example.com)' --task t "x"); expect_rc 2 $? "a web tool → refused"
contains "$out" "reaches no network" "…and says so"
not_run "…claude is not started"
for rule in Bash 'Bash(*)' 'Bash(:*)' 'Bash(*/*)' 'Bash(./*)' 'Bash(* / *)' 'Bash(/usr/bin/*)'; do
  out=$($ORCH run local --model medium --allow "$rule" --task t "x"); expect_rc 2 $? "analysis with --allow '$rule' → refused"
  contains "$out" "allows every command, and an analysis run changes nothing: name the commands" "…and says to name them"
done
out=$($ORCH run local --model medium --private --allow=--dangerously-skip-permissions --task t "x"); expect_rc 2 $? "an --allow value that is an option of Claude Code → refused"
contains "$out" "is not a permission rule" "…and says so, also for a private run"
not_run "…claude is not started"
lcheck 'not l' "…and no server is asked"
out=$($ORCH run local --model medium --allow 'Bash(./run-*.sh:*)' --allow 'Bash(npm*)' --allow 'Bash(/usr/bin/wc:*)' --task t "x"); expect_rc 0 $? "a rule that names its command is not refused"

# the size check counts Claude Code's own prompt and tools
$ORCH profile set local box --opt agent_ctx=8192 --opt max_output=1024 --opt agent_full_prompt=yes >/dev/null
areset
out=$($ORCH run local --model medium --task t "x"); expect_rc 1 $? "the full prompt does not fit agent_ctx=8192 → failed"
contains "$out" "Claude Code's own prompt and tools (≈14000 of them)" "…and says what takes the room"
not_run "…claude is not started"
$ORCH profile set local box --opt agent_full_prompt= >/dev/null
out=$($ORCH run local --model medium --task t "x"); expect_rc 0 $? "…--bare does"
$ORCH profile set local box --opt agent_ctx=40960 --opt max_output= >/dev/null
areset
out=$($ORCH run local --model medium --task t "x"); expect_rc 75 $? "agent_ctx above the model's maximum → 75"
contains "$out" "takes a context of at most 32768, below agent_ctx=40960" "…and says why"
$ORCH profile set local box --opt agent_ctx= >/dev/null

# failures
areset
out=$(FAKE_AGENT=as-text $ORCH run local --model medium --task t "x"); expect_rc 1 $? "a tool call written as text → failed"
contains "$out" "the model wrote a Read call as text instead of calling the tool" "…and says what happened"
contains "$out" "fewer agent_tools, agent_full_prompt off" "…and what to try"
out=$(FAKE_AGENT=as-fenced-text $ORCH run local --model medium --task t "x"); expect_rc 1 $? "…also in a code block after a sentence"
contains "$out" "wrote a Bash call as text" "…named"
out=$(FAKE_AGENT=example $ORCH run local --model medium --task t "x"); expect_rc 0 $? "a report that quotes a call is a report"
out=$(FAKE_AGENT=500 $ORCH run local --model medium --task t "x"); expect_rc 1 $? "the server answers 500 → failed"
contains "$out" "the server answered 500, often a chat template that rejects the request" "…and says what it means"
out=$(FAKE_AGENT=down $ORCH run local --model medium --task t "x"); expect_rc 75 $? "a refused connection → 75"
contains "$out" "CAPACITY local — the model server at .* refused the connection or is overloaded" "…as CAPACITY"
lacks "$($ORCH quota show)" "local" "…without an availability block"
out=$(FAKE_AGENT=long $ORCH run local --model medium --task t "x"); expect_rc 0 $? "a request that reached the context"
contains "$out" "STATUS: PARTIAL" "…is reported PARTIAL, not DONE"
contains "$out" "a request reached the model's context: 30000 input tokens + 4096 for the answer, in a context of 32768" "…with the figures"
grep -q "a request reached the model's context" "$(rundir "$out")note.txt" && ok "…also in note.txt" || bad "no note.txt"
out=$(FAKE_AGENT=noresult $ORCH run local --model medium --task t "x"); expect_rc 1 $? "claude ends without a result → failed"
contains "$out" "without a result (exit code 3)" "…and says so"
lstate 'not s["vendor/small-7b"]' "no failure leaves an instance loaded"
areset
out=$(FAKE_AGENT=sleep $ORCH run local --model medium --timeout 15s --task t "x"); expect_rc 124 $? "an agent run over its time → 124"
contains "$out" "\[TIMEOUT\]" "…reported as TIMEOUT"
lcheck '[r["body"] for r in l if r["path"] == "/api/v1/models/unload"] == [{"instance_id": "inst-1"}]' "…claude is ended and the model unloaded"
areset; rm -f "$T/agent.json"
out=$(FAKE_AGENT=sleep $CONSOLE -c "$FAKE_AGENT_LOG" $ORCH run local --model medium --task t "x"); expect_rc 130 $? "an agent run stopped by Ctrl+C → 130"
lstate 'not s["vendor/small-7b"]' "…the adapter unloads the model before it ends"

# private: nothing the model read or wrote leaves the run folder
areset
out=$(FAKE_AGENT_MARK=PRIVATE-AGENT-55 $ORCH run local --model medium --private --mode write --cd "$LPN" --task t "do it"); expect_rc 0 $? "a private agent run"
rm -f "$LP/agent-wrote.txt"
contains "$out" "STATUS: DONE" "private: the STATUS word"
contains "$out" "tokens: input" "private: the token counts"
lacks "$out" "PRIVATE-AGENT-55" "private: nothing of the model's on stdout"
RD="$(rundir "$out")"
grep -q '^→ Read$' <(tr -d '\r' < "${RD}log.txt") && grep -q '^→ Edit$' <(tr -d '\r' < "${RD}log.txt") \
  && grep -q '^→ (another tool)$' <(tr -d '\r' < "${RD}log.txt") && ok "private: the log names the tools only" || { bad "private log"; cat "${RD}log.txt"; }
[[ "$(grep -rl PRIVATE-AGENT-55 "$RD" | sed 's|.*/||' | sort | tr '\n' ' ')" == "output.md stderr.txt stream.jsonl " ]] \
  && ok "private: the marker is in output.md, stream.jsonl and stderr.txt only" || { bad "private run files"; grep -rl PRIVATE-AGENT-55 "$RD"; }
[[ -z "$(grep -rlF PRIVATE-AGENT-55 "$ORCH_HOME" | grep -vF "/lead/runs/")" ]] && ok "private: nothing in the personal folder outside the run's own: no usage log, state or config" || { bad "private content in the home"; grep -rlF PRIVATE-AGENT-55 "$ORCH_HOME"; }
acheck 'e["CLAUDE_CONFIG_DIR"].replace("\\", "/").split("/")[-3:-2] == ["runs"] and os.path.basename(e["CLAUDE_CONFIG_DIR"]) == "claude-config"' "private: its config folder is in the run folder"
[[ ! -e "${RD}claude-config" ]] && ok "…and removed after the run" || bad "the private config folder is left"
acheck 'same(e["CLAUDE_CODE_TMPDIR"], os.path.join(os.path.dirname(e["CLAUDE_CONFIG_DIR"]), "tmp")) and e["TMPDIR"] == e["TMP"] == e["TEMP"] == e["CLAUDE_CODE_TMPDIR"] and r["tmp_there"]' "private: temporary files in the run folder"
[[ ! -e "${RD}tmp" ]] && ok "…removed after the run" || bad "the private temporary folder is left"
out=$(FAKE_AGENT=500 FAKE_AGENT_MARK=PRIVATE-AGENT-56 $ORCH run local --model medium --private --task t "x"); expect_rc 1 $? "a private run that fails"
contains "$out" "the server answered 500" "…says why"
lacks "$out" "PRIVATE-AGENT-56" "…without the server's text"
RD="$(rundir "$out")"
! grep -qF PRIVATE-AGENT-56 "${RD}log.txt" "${RD}note.txt" && [[ -z "$(grep -rlF PRIVATE-AGENT-56 "$ORCH_HOME" | grep -vF "/lead/runs/")" ]] \
  && ok "…nor in the log, the note or the personal folder outside the run's own" || bad "the error text leaked"
areset
out=$(FAKE_LINK=on $ORCH run local --model medium --private --task t "x"); expect_rc 2 $? "private with LM Link on → refused"
not_run "…claude is not started"
lstop "$LPORT"

# managed Claude Code settings outrank the run's isolation: a private run does not start where they can send requests away
areset
printf '{"env": {"HTTPS_PROXY": "http://proxy.example.invalid:8080"}, "permissions": {"deny": ["Read(./.env)"]}}' > "$T/managed/managed-settings.json"
out=$($ORCH run local --model medium --private --task t "x"); expect_rc 75 $? "private, managed settings that set env → 75"
contains "$out" "CAPACITY local — Claude Code's managed settings, which outrank what this run sets, may send requests off this machine: .*managed-settings.json (env)" "…naming the file and the key"
lacks "$out" "proxy.example.invalid" "…never the value"
not_run "…claude is not started"
lcheck 'not l and not o' "…and no server is asked"
out=$($ORCH run local --model medium --task t "x"); expect_rc 0 $? "…a run that is not private goes on"
grep -q "warning: Claude Code's managed settings" "$(rundir "$out")log.txt" && ok "…with a warning in its log" || bad "no warning in the log"
printf '{"env": {"DISABLE_TELEMETRY": "1", "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC": "1"}}' > "$T/managed/managed-settings.json"
areset
out=$($ORCH run local --model medium --private --task t "x"); expect_rc 0 $? "an env that only switches traffic off → a private run goes on"
rm -f "$T/managed/managed-settings.json"; mkdir -p "$T/managed/managed-settings.d"
printf '{"apiKeyHelper": "x"}' > "$T/managed/managed-settings.d/20-key.json"
printf '{"hooks": {"Stop": []}}' > "$T/managed/managed-settings.d/.hidden.json"
out=$($ORCH run local --model medium --private --task t "x"); expect_rc 75 $? "a drop-in file with apiKeyHelper → 75"
contains "$out" "20-key.json (apiKeyHelper)" "…named"
lacks "$out" "hidden" "…a hidden file is not read"
rm -rf "$T/managed/managed-settings.d"; printf '{not json' > "$T/managed/managed-settings.json"
out=$($ORCH run local --model medium --private --task t "x"); expect_rc 75 $? "a managed file that cannot be read counts → 75"
contains "$out" "managed-settings.json (unreadable)" "…as unreadable"
rm -f "$T/managed/managed-settings.json"
printf '{"mcpServers": {"s": {"type": "http", "url": "https://mcp.example.invalid"}}}' > "$T/managed/managed-mcp.json"
out=$($ORCH run local --model medium --private --task t "x"); expect_rc 75 $? "managed MCP servers → 75"
contains "$out" "managed-mcp.json (managedMcpServers)" "…named"
rm -f "$T/managed/managed-mcp.json"
printf '{"permissions": {"allow": ["Bash"], "additionalDirectories": ["/srv/other"], "defaultMode": "bypassPermissions"}}' > "$T/managed/managed-settings.json"
out=$($ORCH run local --model medium --private --task t "x"); expect_rc 75 $? "managed permissions that allow more than the run does → 75"
contains "$out" "managed-settings.json (permissions.defaultMode, permissions.additionalDirectories, permissions.allow)" "…named"
printf '{"permissions": {"deny": ["Bash"], "ask": ["Read"], "allow": [], "defaultMode": "plan"}}' > "$T/managed/managed-settings.json"
out=$($ORCH run local --model medium --private --task t "x"); expect_rc 0 $? "…permissions that only take away do not refuse it"
rm -f "$T/managed/managed-settings.json"

# the deadline: only a process it ended is a timeout (adapters/local's run_claude, with H.run stood in for)
$PY -B - "$(native "$PLUGIN/adapters/local")" <<'PYEOF' && ok "a run that ends just before the deadline fires is not a TIMEOUT; one that runs past it is" || bad "run_claude's deadline"
import importlib.machinery, importlib.util, subprocess, sys, time
from pathlib import Path
loader = importlib.machinery.SourceFileLoader("local_adapter", sys.argv[1])
L = importlib.util.module_from_spec(importlib.util.spec_from_loader("local_adapter", loader))
loader.exec_module(L)


def ended(cmd, env, model, on_start=None, **kw):
    proc = subprocess.Popen([sys.executable, "-c", "pass"])
    proc.wait()
    on_start(proc)
    time.sleep(1.0)                 # the deadline passes after the process ended, before the run returns
    return {"type": "result"}, 0


def running(cmd, env, model, on_start=None, **kw):
    proc = subprocess.Popen([sys.executable, "-c", "import time; time.sleep(60)"])
    on_start(proc)
    return None, proc.wait()


L.H.run = ended
assert not L.run_claude(Path("."), False, [], {}, "m", lambda: 0.3)[3]
L.H.run = running
assert L.run_claude(Path("."), False, [], {}, "m", lambda: 0.5)[3]


class Late(object):                 # ends between two looks at it
    pid, looks, killed = 0, 0, False

    def poll(self):
        self.looks += 1
        return None if self.looks == 1 else 0

    def kill(self):
        self.killed = True


def raced(cmd, env, model, on_start=None, **kw):
    on_start(late)
    time.sleep(1.0)
    return {"type": "result"}, 0


late, L.H.run, L.S.process_identity = Late(), raced, lambda pid: None
assert L.run_claude(Path("."), False, [], {}, "m", lambda: 0.3)[3] == late.killed
PYEOF
$PY -B - "$(native "$PLUGIN/adapters/local")" "$(native "$T")" <<'PYEOF' && ok "a cut report is made PARTIAL wherever orch reads its STATUS; a note that cannot be read is kept, and not overwritten" || bad "mark_partial, or the note of a loaded instance"
import importlib.machinery, importlib.util, os, sys
from pathlib import Path
os.environ["ORCH_HOME"] = os.path.join(sys.argv[2], "la-home")
os.makedirs(os.environ["ORCH_HOME"])
loader = importlib.machinery.SourceFileLoader("local_adapter", sys.argv[1])
L = importlib.util.module_from_spec(importlib.util.spec_from_loader("local_adapter", loader))
loader.exec_module(L)
for text, wanted in (("STATUS: DONE\nx", "STATUS: PARTIAL\nx"), ("\n  STATUS: DONE\nx", "\n  STATUS: PARTIAL\nx"),
                     ("The report:\nSTATUS: DONE", "STATUS: PARTIAL\nThe report:\nSTATUS: PARTIAL"),
                     ("The report:\nSTATUS: BLOCKED", "STATUS: BLOCKED\nThe report:\nSTATUS: BLOCKED"),
                     ("no status", "STATUS: PARTIAL\nno status"), ("STATUS: BLOCKED\nwhy", "STATUS: BLOCKED\nwhy")):
    assert L.mark_partial(text) == wanted, (text, L.mark_partial(text))


def held(self, *a, **k):
    raise PermissionError("held by another program")


L.remember_loaded("http://127.0.0.1:1", "m", "first", 8192)
real, Path.read_text = Path.read_text, held
try:
    L.sweep_left_loaded()
finally:
    Path.read_text = real
assert '"first"' in L.left_file().read_text(encoding="utf-8")
L.remember_loaded("http://127.0.0.1:1", "m", "second", 8192)
assert '"first"' in L.left_file().read_text(encoding="utf-8")
PYEOF

# private paths: the local lane is the one that runs where they are, and then as a private run
mkdir -p secret; echo "SECRET-55" > secret/a.txt
$ORCH private add 'secret/**' >/dev/null
areset
out=$($ORCH run codex "x" 2>&1); expect_rc 2 $? "a cloud executor is refused where private paths are"
out=$($ORCH run local --model medium --mode write --cd "$LPN" --task t "x" 2>&1); expect_rc 0 $? "a local write run is allowed there"
rm -f agent-wrote.txt
contains "$out" "the run is treated as --private" "…as a private run, since the agent can read them"
lacks "$out" "AGENT-ANSWER" "…so the answer is not shown"
contains "$out" "STATUS: DONE" "…only its STATUS word"
out=$($ORCH run local --model medium --task t "x" 2>&1); expect_rc 0 $? "a local analysis agent run too"
lacks "$out" "AGENT-ANSWER" "…its answer not shown"
out=$($ORCH run local --model medium --private --mode write --cd "$LPN" --task t "x" 2>&1); expect_rc 0 $? "with --private"
rm -f agent-wrote.txt
lacks "$out" "is treated as --private" "…nothing to add"
$ORCH private remove 'secret/**' >/dev/null
out=$($ORCH run local --model medium --task t "x"); contains "$out" "AGENT-ANSWER" "without the rule the answer is shown again"
# no private path in the folder, but the prompt names one elsewhere: the agent may be allowed to read it
mkdir -p "$T/elsewhere-55/secret" && echo "SECRET-55B" > "$T/elsewhere-55/secret/b.txt"
(cd "$T/elsewhere-55" && $ORCH private add 'secret/**' >/dev/null)
out=$($ORCH run local --model medium --task t "summarize $(native "$T/elsewhere-55")/secret/b.txt" 2>&1); expect_rc 0 $? "a local agent run whose prompt names a private path elsewhere"
contains "$out" "the run is treated as --private" "…is a private run"
lacks "$out" "AGENT-ANSWER" "…its answer not shown"
out=$($ORCH run local --model medium --input app.txt --task t "compare with $(native "$T/elsewhere-55")/secret/b.txt" 2>&1)
lacks "$out" "is treated as --private" "a single request opens no file, so its prompt does not make it private"
(cd "$T/elsewhere-55" && $ORCH private remove 'secret/**' >/dev/null)

# cleanup: only what this section and 53 started
cd "$REPO" || die "cannot return to the test repository"
$ORCH profile use local inherit --default >/dev/null
$ORCH profile rm local box --force >/dev/null
rm -rf "$ORCH_HOME/lead"            # the folders of this section's private runs: a private path for later sections
for port in "$OPORT" "$LPORT"; do lget "$port" __shutdown; done
for p in $LSERVERS; do kill "$p" 2>/dev/null; wait "$p" 2>/dev/null; done
export ORCH_CLAUDE_BIN="$LA_CLAUDE"
unset ORCH_OLLAMA_BIN ORCH_LMS_BIN OLLAMA_HOST ORCH_TESTING ORCH_LOCAL_FREE_GB FAKE_LOCAL_DIR FAKE_LMS_PORT FAKE_SURVIVOR_PID \
  FAKE_PY FAKE_AGENT_LOG FAKE_ADAPTERS LA_CLAUDE LP LPN ORCH_TEST_MANAGED_SETTINGS_DIRS
