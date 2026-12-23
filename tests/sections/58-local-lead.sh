# needs: 53-local-lane
echo "── local lead: orch launch local, a private session (a fake claude on the fake local servers)"
# The fake servers, fake ollama / lms and their helpers (lreset, lserve, lcheck, lstate) are 53's. The fake claude here
# stands for the interactive session: it records its arguments, environment, settings file, project rules and what the
# servers held while it ran, then exits.
export FAKE_LOCAL_DIR FAKE_LMS_PORT="$LPORT" ORCH_OLLAMA_BIN ORCH_LMS_BIN OLLAMA_HOST="127.0.0.1:$OPORT"
FAKE_LOCAL_DIR="$(native "$LD")"
ORCH_OLLAMA_BIN="$(native "$T/fakebin/fake_ollama.py")"
ORCH_LMS_BIN="$(native "$T/fakebin/fake_lms.py")"
export ORCH_TESTING=1 ORCH_LOCAL_FREE_GB="8+4"
unset OLLAMA_CONTEXT_LENGTH FAKE_LINK
export ORCH_TEST_MANAGED_SETTINGS_DIRS; ORCH_TEST_MANAGED_SETTINGS_DIRS="$(native "$T/managed")"
mkdir -p "$T/managed"
FAKE_PY="$(native "$T/fakebin/fake_local.py")"
for port in "$OPORT" "$LPORT"; do lget "$port" __shutdown; done        # what an earlier section left up
for p in $LSERVERS; do kill "$p" 2>/dev/null; wait "$p" 2>/dev/null; done
LSERVERS=""
cat > "$T/fakebin/fake_lead.py" <<'EOF'
import json, os, sys, urllib.request
from pathlib import Path
sys.dont_write_bytecode = True
sys.path.insert(0, os.environ["FAKE_ADAPTERS"])
import _local_servers as S

args = sys.argv[1:]
opt = lambda n: args[args.index(n) + 1] if n in args else None
base = os.environ.get("ANTHROPIC_BASE_URL", "")
opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))


def get(path):
    try:
        return json.load(opener.open(base + path, timeout=5))
    except (OSError, ValueError):
        return {}


def text(path):
    return open(path, encoding="utf-8").read() if path and os.path.isfile(path) else None


loaded = {m["model"]: m["context_length"] for m in get("/api/ps").get("models", [])}
for m in get("/api/v1/models").get("models", []):
    loaded.update({i["id"]: i["config"]["context_length"] for i in m.get("loaded_instances", [])})
try:
    with S.RunLock(Path(os.environ["ORCH_HOME"]) / ".local-run.lock"):
        held = False
except S.Unavailable:
    held = True
state = json.loads(text(os.path.join(os.environ["CLAUDE_CONFIG_DIR"], ".claude.json")) or "{}")
with open(os.environ["FAKE_LEAD_LOG"], "w", encoding="utf-8") as f:
    json.dump({"args": args, "env": dict(os.environ), "settings": json.loads(text(opt("--settings")) or "null"),
               "rules": text(opt("--append-system-prompt-file")), "loaded": loaded, "lock_held": held,
               "onboarded": state.get("hasCompletedOnboarding"),
               "marker": os.path.exists(os.path.join(os.environ["ORCH_HOME"], ".local-loaded.json"))}, f)
EOF
cat > "$T/fakebin/fake_term_rec.py" <<'EOF'
import json, os, sys
json.dump({"args": sys.argv[1:]}, open(os.environ["FAKE_TERM_LOG"], "w", encoding="utf-8"))
EOF
export FAKE_LEAD_LOG FAKE_ADAPTERS FAKE_TERM_LOG
FAKE_LEAD_LOG="$(native "$T/lead.json")"
FAKE_ADAPTERS="$(native "$PLUGIN/adapters")"
FAKE_TERM_LOG="$(native "$T/term-rec.json")"
LL_CLAUDE="$ORCH_CLAUDE_BIN"
export ORCH_CLAUDE_BIN; ORCH_CLAUDE_BIN="$(native "$T/fakebin/fake_lead.py")"

LL="$T/lead-proj"; mkdir -p "$LL/.claude" && cd "$LL" || die "cannot create the lead project"
git init -q && git config user.email t@t && git config user.name t
echo "hello" > app.txt; echo "LEAD-RULES-MARKER" > AGENTS.md; echo "LEAD-CLAUDE-MARKER" > CLAUDE.md
printf '{"permissions": {"deny": ["Bash(rm -rf:*)", "Edit(secret/**)", "WebFetch(domain:example.com)"]}}\n' > .claude/settings.json
git add . && git commit -qm init
LLN="$(native "$LL")"
$ORCH profile use local inherit --default >/dev/null 2>&1
$ORCH profile rm local box --force >/dev/null 2>&1
launch() { env -u CLAUDECODE $ORCH launch local "$@" </dev/null 2>&1; }
lreset_lead() { lreset; rm -f "$T/lead.json" "$T/term-rec.json"; }
not_led() { [[ ! -e "$T/lead.json" ]] && ok "$1" || bad "$1: claude was started"; }
# lchk '<python expr over r (the record), a (its arguments), e (its environment), s (its settings file)>' 'name'
lchk() {
  $PY -c 'import json, os, sys
r = json.load(open(sys.argv[1], encoding="utf-8")); a, e, s = r["args"], r["env"], r["settings"]
opt = lambda n: a[a.index(n) + 1]
same = lambda x, y: os.path.normcase(os.path.realpath(x)) == os.path.normcase(os.path.realpath(y))
plugin = os.path.dirname(os.environ["FAKE_ADAPTERS"])
sys.exit(0 if eval(sys.argv[2], dict(globals())) else 1)' "$FAKE_LEAD_LOG" "$1" && ok "$2" \
    || { bad "$2"; cut -c1-3000 "$T/lead.json" 2>/dev/null; echo; }
}

# refused up front: no model, a server that is not running, a model or a profile that cannot carry a lead
lreset_lead
out=$(launch); expect_rc 75 $? "no local model set → exit 75"
contains "$out" "no local model is set" "…and says so"
not_led "…no session"
$ORCH profile set local lead --opt small=ollama:small:7b --opt medium=lmstudio:vendor/small-7b >/dev/null
$ORCH profile use local lead --default >/dev/null
out=$(launch); expect_rc 75 $? "the server is down → exit 75"
contains "$out" "LM Studio is not running at http://127.0.0.1:$LPORT: start it" "…the default is the profile's medium, and the server is not started for it"
grep -q 'server start' "$LD/lms.log" 2>/dev/null && bad "lms server start was run" || ok "…nothing is started"
lserve lmstudio "$LPORT"
lreset_lead
out=$(launch); expect_rc 75 $? "a model whose maximum context is below what a lead needs → exit 75"
contains "$out" "lmstudio:vendor/small-7b takes a context of at most 32768, and a lead needs ≈" "…with the figures"
contains "$out" "choose a model with a larger context" "…and the way out"
not_led "…no session"
printf '131072' > "$LD/lm-max-ctx"
$ORCH profile set local lead --opt lead_ctx=32768 >/dev/null
out=$(launch); expect_rc 75 $? "lead_ctx below what a lead needs → exit 75"
contains "$out" "a lead needs ≈[0-9]* tokens of context (Claude Code's prompt and tools ≈14000, the plugin's skill and lists ≈[0-9]*, the project rules ≈[0-9]*" "…counting the prompt, the skill and the project rules"
contains "$out" "over the profile's lead_ctx=32768: raise it .*--opt lead_ctx=" "…and names the setting to change"
lcheck '[r for r in l if r["path"] == "/api/v1/models/load"] == []' "…before any model is loaded"
$ORCH profile set local lead --opt lead_ctx= >/dev/null
printf '{"apiKeyHelper": "get-key"}\n' > "$T/managed/managed-settings.json"
out=$(launch); expect_rc 75 $? "managed settings that could send requests away → exit 75"
contains "$out" "managed-settings.json (apiKeyHelper)" "…naming the file and the key"
rm -f "$T/managed/managed-settings.json"
out=$(FAKE_LINK=on launch); expect_rc 2 $? "LM Link not clearly off → refused"
contains "$out" "LM Link" "…and says why"
not_led "…no session for either"
[[ ! -e "$ORCH_HOME/lead" && ! -e "$LL/.lanewise/lead" ]] && ok "a refused launch writes nothing (no settings, rules or config folder)" \
  || bad "a refused launch wrote files: $(ls -R "$ORCH_HOME/lead" "$LL/.lanewise" 2>&1 | head -5)"

# LM Studio: the model loaded with lead_ctx, the session isolated, the instance unloaded when it ends
lreset_lead; printf '131072' > "$LD/lm-max-ctx"
cp "$ORCH_HOME/secrets.env" "$T/secrets.lead.bak" 2>/dev/null || : > "$T/secrets.lead.bak"
printf 'LEAD_FILE_VAR=from-the-file\n' >> "$ORCH_HOME/secrets.env"
out=$(ANTHROPIC_API_KEY=sk-parent-key ANTHROPIC_AUTH_TOKEN=parent-token ANTHROPIC_BASE_URL=https://api.example.invalid \
  CLAUDE_CODE_OAUTH_TOKEN=parent-oauth GITHUB_TOKEN=ghp-parent LEAD_FILE_VAR=from-the-file AWS_SECRET_ACCESS_KEY=x \
  MYSQL_PWD=x PGPASSWORD=x GITHUB_PAT=x SOMEAPIKEY=x SSH_AUTH_SOCK=/path/to/agent.sock \
  DATABASE_URL=postgres://me:pw@db.example.invalid/x LEAD_PLAIN_VAR=kept \
  HTTPS_PROXY=http://proxy.example.invalid:8080 https_proxy=http://proxy.example.invalid:8080 \
  http_proxy=http://proxy.example.invalid:8080 all_proxy=socks5://proxy.example.invalid:1080 \
  launch -- --resume); expect_rc 0 $? "orch launch local on LM Studio"
cp "$T/secrets.lead.bak" "$ORCH_HOME/secrets.env"
contains "$out" "Lead: Local@lead · lmstudio:vendor/small-7b — a private session: every model request of this session goes to http://127.0.0.1:$LPORT, on this machine" "it says the lead is local and the session private"
contains "$out" "Claude: none — no Claude or cloud model; the orch-\* subagents are denied" "…that no Claude model is used"
contains "$out" "Dropped for this session: .*ANTHROPIC_API_KEY.*GITHUB_TOKEN.*LEAD_FILE_VAR" "…and which variables it dropped"
lacks "$out" "sk-parent-key" "…never printing a value"
lchk 'opt("--model") == "inst-1" and "--strict-mcp-config" in a and opt("--setting-sources") == "user" and same(opt("--plugin-dir"), plugin) and a[-1] == "--resume"' "claude: the loaded instance, no MCP servers, user settings only, the plugin, the operator's arguments last"
lchk '"LEAD-RULES-MARKER" in r["rules"] and "LEAD-CLAUDE-MARKER" in r["rules"]' "the project rules in the appended system prompt"
lchk 's["permissions"]["deny"][:2] == ["WebFetch", "WebSearch"] and all(("Agent(lanewise:%s)" % f[:-3]) in s["permissions"]["deny"] and ("Agent(%s)" % f[:-3]) in s["permissions"]["deny"] for f in os.listdir(os.path.join(plugin, "agents")) if f.startswith("orch-"))' "settings: no web tools, no orch-* subagents by their scoped and bare names"
lchk '{"Bash(orch run claude:*)", "Bash(orch run claude-sdk:*)", "Bash(orch run codex:*)", "Bash(orch run deepseek:*)", "Bash(orch handoff:*)", "Bash(orch launch deepseek:*)", "Bash(codex:*)", "Bash(claude:*)"} <= set(s["permissions"]["deny"])' "settings: the commands of other lanes and leads denied"
lchk '{"Bash(rm -rf:*)", "Edit(secret/**)", "WebFetch(domain:example.com)"} <= set(s["permissions"]["deny"])' "settings: every deny rule of the project's own, not only Read and Bash"
lchk 'any(x.startswith("Edit(//") and x.endswith("/lead/**)") for x in s["permissions"]["deny"]) and {"Write" + x[4:] for x in s["permissions"]["deny"] if x.startswith("Edit(//")} == {x for x in s["permissions"]["deny"] if x.startswith("Write(//")} and {"Edit" + x[5:] for x in s["permissions"]["deny"] if x.startswith("Write(//")} <= set(s["permissions"]["deny"])' "settings: no Edit or Write in the lead's folder (settings, rules, config folder)"
lchk 'same(os.path.dirname(opt("--settings")), os.path.dirname(opt("--append-system-prompt-file"))) and same(os.path.dirname(os.path.dirname(opt("--settings"))), os.path.join(os.environ["ORCH_HOME"], "lead", "launch")) and not os.path.exists(os.path.join(".lanewise", "lead"))' "settings and rules in the lead's folder in ~/.lanewise, not in the project"
lchk 's["statusLine"]["command"].endswith("statusline") and "bin/orch" in s["statusLine"]["command"]' "settings: orch's status line"
lchk '{k for k in e if k.startswith("ANTHROPIC_")} == {"ANTHROPIC_BASE_URL", "ANTHROPIC_AUTH_TOKEN", "ANTHROPIC_MODEL", "ANTHROPIC_DEFAULT_OPUS_MODEL", "ANTHROPIC_DEFAULT_SONNET_MODEL", "ANTHROPIC_DEFAULT_HAIKU_MODEL", "ANTHROPIC_DEFAULT_FABLE_MODEL", "ANTHROPIC_SMALL_FAST_MODEL"} and e["ANTHROPIC_AUTH_TOKEN"] == "local"' "no ANTHROPIC_* of yours: no key, token or endpoint"
lchk 'e["ANTHROPIC_BASE_URL"] == "http://127.0.0.1:%s" % os.environ["FAKE_LMS_PORT"] and {e[k] for k in e if k.endswith("_MODEL") and k.startswith(("ANTHROPIC_", "CLAUDE_"))} == {"inst-1"}' "every model (main, background, subagents) is the local one"
lchk 'not {"CLAUDE_CODE_OAUTH_TOKEN", "GITHUB_TOKEN", "LEAD_FILE_VAR", "AWS_SECRET_ACCESS_KEY"} & set(e)' "no cloud credential: no OAuth token, no key variable, nothing from secrets.env"
lchk 'not {"MYSQL_PWD", "PGPASSWORD", "GITHUB_PAT", "SOMEAPIKEY", "SSH_AUTH_SOCK", "DATABASE_URL"} & set(e) and e.get("LEAD_PLAIN_VAR") == "kept"' "no password, PAT, APIKEY, SSH agent or URL with a password either; other variables kept"
lchk 'e["HTTPS_PROXY"] == e["HTTP_PROXY"] == "http://127.0.0.1:9" and e["NO_PROXY"] == "127.0.0.1,localhost,::1" and "ALL_PROXY" not in e' "a dead proxy for everything but loopback"
lchk 'os.name == "nt" or (e.get("https_proxy") == e.get("http_proxy") == "http://127.0.0.1:9" and e.get("no_proxy") == "127.0.0.1,localhost,::1" and "all_proxy" not in e)' "…the lower-case proxy variables too, inherited or not (POSIX)"
lchk 'all(e.get(k) == "1" for k in ("CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC", "DISABLE_TELEMETRY", "DISABLE_ERROR_REPORTING", "DISABLE_AUTOUPDATER", "DISABLE_FEEDBACK_COMMAND", "CLAUDE_CODE_DISABLE_FEEDBACK_SURVEY", "CLAUDE_CODE_DISABLE_OFFICIAL_MARKETPLACE_AUTOINSTALL", "CLAUDE_CODE_DISABLE_AUTO_MEMORY")) and e["ORCH_TELEGRAM"] == e["ORCH_BALANCE"] == "off"' "Claude Code's own traffic (all eight switches), Telegram and balance checks off"
lchk 'e["ORCH_LEAD"] == "local@lead" and e["ORCH_LEAD_PRIVATE"] == "1" and e["ORCH_LEAD_MODEL"] == "lmstudio:vendor/small-7b" and "ORCH_WORKER" not in e and "ANTHROPIC_BASE_URL" in e["ORCH_LEAD_ENV"].split(",")' "the session is marked a private lead, not a worker"
lchk 'same(e["CLAUDE_CONFIG_DIR"], os.path.join(os.environ["ORCH_HOME"], "lead", "local-" + sys.platform)) and r["onboarded"] is True and e["CLAUDE_CODE_MAX_CONTEXT_TOKENS"] == "65536"' "its own config folder, set up; the window is lead_ctx"
lchk 'r["loaded"] == {"inst-1": 65536} and not r["lock_held"] and not r["marker"]' "loaded with lead_ctx before the session; no run lock or loaded-instance note held while it runs"
lcheck '[r["body"] for r in l if r["path"] == "/api/v1/models/load"] == [{"model": "vendor/small-7b", "context_length": 65536, "echo_load_config": True}]' "load: lead_ctx"
lstate 's.get("vendor/small-7b") == []' "the instance the launch loaded is unloaded when the session ends"
lget "$LPORT" __up && ok "the server, up before, is left up" || bad "the LM Studio server was stopped"
# an instance someone else loaded with enough context: used as it is, left loaded
lreset_lead; printf '131072' > "$LD/lm-max-ctx"
printf '{"vendor/small-7b": [["vendor/small-7b", 131072]]}' > "$LD/lm-loaded"
out=$(launch); expect_rc 0 $? "orch launch local with the model already loaded"
lchk 'opt("--model") == "vendor/small-7b"' "…the instance that was there"
lstate 's.get("vendor/small-7b") == [["vendor/small-7b", 131072]]' "…and it stays loaded"
# --dry-run and --window: the checks, no load, no file written
lreset_lead; printf '131072' > "$LD/lm-max-ctx"
rm -rf "$ORCH_HOME/lead/launch"
out=$(launch --dry-run); expect_rc 0 $? "orch launch local --dry-run"
contains "$out" "Command: .*--model vendor/small-7b --strict-mcp-config" "…prints the command"
contains "$out" "ORCH_LEAD_PRIVATE=1" "…and the environment"
lcheck '[r for r in l if r["path"] == "/api/v1/models/load"] == []' "…and loads nothing"
not_led "…no session"
[[ ! -e "$ORCH_HOME/lead/launch" && ! -e "$LL/.lanewise/lead" ]] && ok "…and writes no settings or rules file" \
  || bad "a dry run wrote files: $(ls -R "$ORCH_HOME/lead/launch" 2>&1 | head -5)"
out=$(CLAUDECODE=1 ORCH_TERMINAL="$(native "$T/fakebin/fake_term_rec.py") -e" $ORCH launch local --window </dev/null 2>&1)
expect_rc 0 $? "orch launch local --window inside a Claude Code session"
contains "$out" "Opened a terminal window in .*: Local@lead leads there" "…names the profile"
$PY -c 'import json, os, sys
a = json.load(open(os.environ["FAKE_TERM_LOG"], encoding="utf-8"))["args"]
sys.exit(0 if a[3:] == ["launch", "local", "--hold"] else 1)' && ok "…the window runs the same launch with --hold" \
  || { bad "the window's command"; cat "$T/term-rec.json"; echo; }
lcheck '[r for r in l if r["path"] == "/api/v1/models/load"] == []' "…and the check before the window loads nothing"

# Ollama: a model without tool use or room in memory is refused; the context checked; a model it loaded unloaded
lserve ollama "$OPORT"
lreset_lead; printf '131072' > "$LD/ollama-max-ctx"
out=$(launch --model ollama:mid:13b); expect_rc 75 $? "a model that does not fit in memory with lead_ctx → exit 75"
contains "$out" "needs ≈16.8 GB" "…with the figures"
contains "$out" "does not report tool use, which a lead needs" "…and a model without tool use is named"
out=$(launch --model small --dry-run); expect_rc 0 $? "--dry-run on Ollama: the checks that need no load pass"
contains "$out" "not checked without a load: whether the Ollama server at .* gives ollama:small:7b a context of at least lead_ctx=65536" "…and it says the server's default context is left to the launch"
lcheck '[r for r in o if r["path"] in ("/api/generate", "/api/chat")] == []' "…loading nothing"
printf '{"small:7b": 4096}' > "$LD/ollama-loaded"
out=$(launch --model small --dry-run); expect_rc 75 $? "--dry-run on Ollama with the model already loaded with less than lead_ctx → exit 75"
contains "$out" "already loaded with a context of 4096, below lead_ctx=65536" "…as the launch itself would refuse"
rm -f "$LD/ollama-loaded"
lreset_lead; printf '131072' > "$LD/ollama-max-ctx"
out=$(launch --model small); expect_rc 75 $? "a running Ollama whose default context is below lead_ctx → exit 75"
contains "$out" "get a context of 4096 for ollama:small:7b, below lead_ctx=65536" "…naming lead_ctx"
lcheck 'len(unloads) == 1' "…and what it loaded is unloaded"
not_led "…no session"
lreset_lead; printf '131072' > "$LD/ollama-max-ctx"; printf '65536' > "$LD/ollama-default-ctx"
out=$(launch --model small); expect_rc 0 $? "orch launch local on Ollama"
contains "$out" "Lead: Local@lead · ollama:small:7b — a private session" "…the Ollama model leads"
lchk 'opt("--model") == "small:7b" and e["ANTHROPIC_BASE_URL"] == "http://" + os.environ["OLLAMA_HOST"] and r["loaded"] == {"small:7b": 65536}' "…loaded before the session, with lead_ctx"
lcheck 'unloads == [{"model": "small:7b", "messages": [], "keep_alive": 0}]' "…and unloaded when the session ends"

# inside the private session: only the local lane, the status says what it is
pl() { env ORCH_LEAD=local@lead ORCH_LEAD_PRIVATE=1 ORCH_LEAD_MODEL=lmstudio:vendor/small-7b \
           ORCH_LEAD_ENV=ANTHROPIC_BASE_URL ANTHROPIC_BASE_URL="http://127.0.0.1:$LPORT" "$@"; }
rm -f "$T/fake.log"
out=$(pl $ORCH run codex --task t "x" 2>&1); expect_rc 75 $? "orch run codex from a private session → exit 75"
contains "$out" "PRIVATE_LEAD orch run codex — this session is private (orch launch local)" "…with the reason"
[[ ! -e "$T/fake.log" ]] && ok "…codex is not started" || bad "codex was started from a private session"
out=$(pl $ORCH run claude --task t "x" 2>&1); expect_rc 75 $? "orch run claude from a private session → exit 75"
out=$(pl $ORCH handoff new --title t 2>&1); expect_rc 75 $? "orch handoff new from a private session → exit 75"
contains "$out" "PRIVATE_LEAD orch handoff new (a manual agent works in the cloud)" "…a manual agent is cloud"
out=$(pl $ORCH launch deepseek --dry-run 2>&1); expect_rc 75 $? "orch launch deepseek from a private session → exit 75"
lreset_lead
out=$(pl $ORCH run local --model small --input app.txt --task t "x" 2>&1); expect_rc 0 $? "orch run local from a private session runs"
lacks "$out" "PRIVATE_LEAD" "…unrefused"
# every local run from a private session gets the private checks, --private or not
lreset_lead
out=$(FAKE_LINK=on $ORCH run local --model medium --input app.txt --task t "x" 2>&1); expect_rc 0 $? "outside a private session LM Link on only warns a run that is not --private"
out=$(FAKE_LINK=on pl $ORCH run local --model medium --input app.txt --task t "x" 2>&1); rc=$?
[[ $rc -ne 0 ]] && ok "orch run local from a private session with LM Link on → refused without --private (rc=$rc)" \
  || bad "orch run local from a private session ran with LM Link on"
contains "$out" "LM Link may serve this on another device" "…saying why"
lcheck 'len(lchats) == 1' "…and sends the model nothing (the one request is the run outside it)"
printf '{"apiKeyHelper": "get-key"}\n' > "$T/managed/managed-settings.json"
rm -f "$T/lead.json"
out=$(pl $ORCH run local --model medium --task t "x" 2>&1); expect_rc 75 $? "a local agent run from a private session with risky managed settings → exit 75, without --private"
contains "$out" "A private agent run (and any from a private session) does not start" "…as for a private run"
not_led "…no Claude Code started"
rm -f "$T/managed/managed-settings.json"
out=$(pl $ORCH status)
contains "$out" "Lead: Local@lead · lmstudio:vendor/small-7b (orch launch) — private" "status: the lead is local and the session private"
contains "$(flat "$out")" "nothing of this session leaves the machine: only orch run local" "…and what that means"
lacks "$out" "Claude subscription" "…no Claude block"
lacks "$out" "API keys" "…no API keys block"
out=$(printf '{"session_id":"s-private","cwd":"%s"}' "$LLN" | pl $ORCH hook session-start)
contains "$out" "(orch launch) — private" "session-start: the lead is told it is local and private"
contains "$out" "only \`orch run local\` runs" "…and which lane it has"
lacks "$out" "Claude subscription" "…no Claude block"
out=$(printf '{"session_id":"s-private","model":{"display_name":"inst-1"},"workspace":{"current_dir":"%s"}}' "$LLN" | pl $ORCH statusline)
contains "$out" "Private · Local@lead · inst-1" "status line: private, the local lead and its model"
out=$(pl env -u ORCH_TELEGRAM $ORCH telegram send "x" 2>&1); rc=$?
[[ $rc -ne 0 ]] && ok "telegram send from a private session is refused (rc=$rc)" || bad "telegram send from a private session: rc=0"
contains "$out" "sending to Telegram is off (a private session" "…as a private session"

# token accounting is the session's own fact: a Claude session's stale counter folded from inside a private session
# keeps provider claude, and a private session's counter keeps provider local when anyone folds it
LDAY="$(date +%Y-%m-%d)"
$PY - "$(native "$ORCH_HOME/session_tokens")" "$LLN" "$LDAY" <<'EOF'
import json, os, sys, time
folder, project, day = sys.argv[1:]
os.makedirs(folder, exist_ok=True)
old = time.time() - 10 * 86400                 # older than any other stale counter: the first of the batch
for sid, extra, model in (("lead-cloud-1", {"accounts": {"claude": "claude"}}, "claude-opus-5-5"),
                          ("lead-local-1", {"accounts": {"local": "local@lead"}, "provider": "local"}, "deepseek-r1:7b")):
    path = os.path.join(folder, sid + ".json")
    with open(path, "w", encoding="utf-8", newline="\n") as f:
        json.dump(dict(extra, format=4, session=sid, project=project, paid_via="subscription",
                       daily={day: {model: {"in": 70, "cr": 0, "cw": 0, "out": 7, "cost": 0.0}}}), f)
    os.utime(path, (old, old))
EOF
pl $PY -B - "$(native "$PLUGIN/bin/orch")" "$(native "$ORCH_HOME/daily_usage.json")" "$LDAY" <<'EOF' \
  && ok "a Claude session's counter folded from inside a private session stays claude; a private session's stays local, at \$0" \
  || bad "the fold from inside a private session filed another session's tokens under the wrong provider"
import importlib.machinery, importlib.util, json, sys
loader = importlib.machinery.SourceFileLoader("lead_fold", sys.argv[1])
m = importlib.util.module_from_spec(importlib.util.spec_from_loader("lead_fold", loader))
loader.exec_module(m)
assert m.private_lead()
if m.DAILY_MARKER.exists():
    m.DAILY_MARKER.unlink()
m.daily_maintenance()
store = json.load(open(sys.argv[2], encoding="utf-8"))
cloud = store["sessions"]["lead-cloud-1"]["days"][sys.argv[3]]
local = store["sessions"]["lead-local-1"]["days"][sys.argv[3]]
assert list(cloud) == ["claude|claude-opus-5-5|claude|subscription"], cloud
assert list(local) == ["local|deepseek-r1:7b|local@lead|local"] and not local["local|deepseek-r1:7b|local@lead|local"].get("cost"), local
EOF

# the local lead's folder is a private path for every other session, list or not; the private sessions keep access
mv "$ORCH_HOME/private_paths.json" "$T/private_paths.lead.bak" 2>/dev/null
LCONV="$(native "$ORCH_HOME/lead/local-x/projects/p/conv.jsonl")"
guard_in() { printf '{"tool_name":"%s","tool_input":{"%s":"%s"},"cwd":"%s"}' "$1" "$2" "${3//\\/\\\\}" "${LLN//\\/\\\\}"; }
out=$(guard_in Read file_path "$LCONV" | $ORCH hook private-guard)
contains "$out" '"permissionDecision": "deny"' "the guard denies another session a Read of the local lead's conversations, with no private path list"
contains "$out" "the local lead's folder" "…naming the built-in rule"
out=$(guard_in Bash command "cat $LCONV" | $ORCH hook private-guard)
contains "$out" '"permissionDecision": "deny"' "…and a command that reads them"
out=$(guard_in Read file_path "$LCONV" | sh "$PLUGIN/hooks/run.sh" private-guard)
contains "$out" '"permissionDecision": "deny"' "…also through the hook launcher, whose quick exit sees the folder"
out=$(guard_in Read file_path "$LCONV" | pl $ORCH hook private-guard)
[[ -z "$out" ]] && ok "…but not the private session itself" || bad "the guard denied the private session its own folder: $out"
out=$(guard_in Read file_path "$LLN/app.txt" | $ORCH hook private-guard)
[[ -z "$out" ]] && ok "…and nothing else is denied" || bad "the guard denied another path: $out"
mv "$T/private_paths.lead.bak" "$ORCH_HOME/private_paths.json" 2>/dev/null
unset -f guard_in

# cleanup: only what this section started
cd "$REPO" || die "cannot return to the test repository"
for port in "$OPORT" "$LPORT"; do lget "$port" __shutdown; done
for p in $LSERVERS; do kill "$p" 2>/dev/null; wait "$p" 2>/dev/null; done
LSERVERS=""
$ORCH profile use local inherit --default >/dev/null
$ORCH profile rm local lead --force >/dev/null
export ORCH_CLAUDE_BIN="$LL_CLAUDE"
unset -f launch lreset_lead not_led lchk pl
unset ORCH_OLLAMA_BIN ORCH_LMS_BIN OLLAMA_HOST ORCH_TESTING ORCH_LOCAL_FREE_GB FAKE_LOCAL_DIR FAKE_LMS_PORT \
  FAKE_PY FAKE_LEAD_LOG FAKE_ADAPTERS FAKE_TERM_LOG LL_CLAUDE LL LLN ORCH_TEST_MANAGED_SETTINGS_DIRS
