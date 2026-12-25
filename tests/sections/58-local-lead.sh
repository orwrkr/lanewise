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
note_path = os.path.join(os.environ["ORCH_HOME"], ".local-loaded.json")
notes = lambda: sorted((json.loads(text(note_path) or "{}").get("loaded") or {}))
rec = {"args": args, "env": dict(os.environ), "settings": json.loads(text(opt("--settings")) or "null"),
       "rules": text(opt("--append-system-prompt-file")), "loaded": loaded, "lock_held": held,
       "onboarded": state.get("hasCompletedOnboarding"), "note": json.loads(text(note_path) or "null"),
       "tmp_there": os.path.isdir(os.environ.get("CLAUDE_CODE_TMPDIR") or ""), "pid": os.getpid()}
# FAKE_LEAD_SWEEP: a local run meanwhile notes the instance it loads, unloads it and forgets it; the next one sweeps what
# an earlier run left loaded; another run's instance is still noted when the session ends
if os.environ.get("FAKE_LEAD_SWEEP"):
    import importlib.machinery, importlib.util
    loader = importlib.machinery.SourceFileLoader("fake_local_adapter", os.path.join(os.environ["FAKE_ADAPTERS"], "local"))
    adapter = importlib.util.module_from_spec(importlib.util.spec_from_loader("fake_local_adapter", loader))
    loader.exec_module(adapter)
    adapter.remember_loaded(base, "vendor/small-7b", "run-inst", 32768)
    rec["notes_during_run"] = notes()
    adapter.forget_loaded("lmstudio", "run-inst")
    rec["notes_after_run"] = notes()
    adapter.sweep_left_loaded()
    rec["after_sweep"] = {i["id"]: i["config"]["context_length"] for m in get("/api/v1/models").get("models", [])
                          for i in m.get("loaded_instances", [])}
    adapter.remember_loaded(base, "vendor/small-7b", "other-inst", 4096)
# FAKE_LEAD_EXIT=<file>: a stop signal (SIGTERM, SIGHUP) ends the session after FAKE_LEAD_EXIT_DELAY seconds, recording
# what the server held then
if os.environ.get("FAKE_LEAD_EXIT"):
    import signal, time

    def on_stop(signum, frame):
        time.sleep(float(os.environ.get("FAKE_LEAD_EXIT_DELAY") or 0))
        held_now = {i["id"]: i["config"]["context_length"] for m in get("/api/v1/models").get("models", [])
                    for i in m.get("loaded_instances", [])}
        with open(os.environ["FAKE_LEAD_EXIT"], "w", encoding="utf-8") as f:
            json.dump({"signal": signum, "loaded": held_now}, f)
        os._exit(0)
    for name in ("SIGTERM", "SIGHUP"):
        if hasattr(signal, name):
            signal.signal(getattr(signal, name), on_stop)
with open(os.environ["FAKE_LEAD_LOG"], "w", encoding="utf-8") as f:
    json.dump(rec, f)
# FAKE_LEAD_HOLD=<file>: the session runs until that file is there (a minute at most)
if os.environ.get("FAKE_LEAD_HOLD"):
    import time
    for _ in range(600):
        if os.path.exists(os.environ["FAKE_LEAD_HOLD"]):
            break
        time.sleep(0.1)
# FAKE_LEAD_WRITE=name=content: the session changes the fake server's state (a model reloaded meanwhile)
if os.environ.get("FAKE_LEAD_WRITE"):
    name, _, content = os.environ["FAKE_LEAD_WRITE"].partition("=")
    with open(os.path.join(os.environ["FAKE_LOCAL_DIR"], name), "w", encoding="utf-8") as f:
        f.write(content)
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
printf '{"permissions": {"deny": ["Bash(rm -rf:*)", "Edit(secret/**)", "WebFetch(domain:example.com)", "Read(/anchored/**)", "Read(//abs/kept)", "Read(~/home-kept)"]}}\n' > .claude/settings.json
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

# the lead's own user settings (its config folder, loaded by --setting-sources user) may not reach away or add models
LCFG="$ORCH_HOME/lead/local-$($PY -c 'import sys; print(sys.platform)')"
mkdir -p "$LCFG"
printf '{"env": {"HTTPS_PROXY": "http://proxy.example.invalid"}, "hooks": {"Stop": []}}\n' > "$LCFG/settings.json"
lreset_lead; printf '131072' > "$LD/lm-max-ctx"
out=$(launch); expect_rc 75 $? "the lead's user settings with env and hooks → exit 75"
contains "$out" "settings.json (env, hooks)" "…naming the file and the keys"
printf '{"availableModels": ["far:cloud"]}\n' > "$LCFG/settings.json"
out=$(launch); expect_rc 75 $? "…and with an availableModels list that would add a model"
not_led "…no session"
lcheck '[r for r in l if r["path"] == "/api/v1/models/load"] == []' "…refused before any model is loaded"
printf '{"permissions": {"defaultMode": "acceptEdits", "additionalDirectories": ["/path/to/x"], "allow": ["Bash(*)", "Bash(git status:*)", "Edit", "Write(//**)", "WebFetch(domain:*)", "mcp__srv", "mcp__srv__tool", "Read(src/**)", "Edit(//c/**)", "Write(C:/**)", "Edit(~/**)", "Edit(//c/src/**)"]}, "enabledPlugins": {"x@y": true}, "extraKnownMarketplaces": {"y": {}}}\n' > "$LCFG/settings.local.json"
rm -f "$LCFG/settings.json"
out=$(launch); expect_rc 75 $? "the lead's user settings that let the model act unasked or outside the project → exit 75"
contains "$out" "settings.local.json (enabledPlugins, extraKnownMarketplaces, permissions.defaultMode, permissions.additionalDirectories, permissions.allow: Bash(\*), permissions.allow: Edit, permissions.allow: Write(//\*\*), permissions.allow: WebFetch(domain:\*), permissions.allow: mcp__srv, permissions.allow: Edit(//c/\*\*), permissions.allow: Write(C:/\*\*), permissions.allow: Edit(~/\*\*))" "…naming the file and each key: the mode, the folders, the plugins, every allow rule of a whole tool or server, a path rule of a drive root (//c/, C:/) or the home folder"
lacks "$out" "git status" "…and not a specific allow rule (a command)"
lacks "$out" "mcp__srv__tool" "…(one MCP tool)"
lacks "$out" "src/**" "…(a path, also one under a drive root)"
printf '{"permissions": {"allow": ["Monitor", "Read", "Grep(*)", "Read(//c/**)", "Monitor(tail -f x.log:*)", "Read(src/**)"]}}\n' > "$LCFG/settings.local.json"
out=$(launch); expect_rc 75 $? "an allow rule of the whole Monitor (it runs commands), Read or Grep tool → exit 75"
contains "$out" "(permissions.allow: Monitor, permissions.allow: Read, permissions.allow: Grep(\*), permissions.allow: Read(//c/\*\*))" "…naming each, and no specific rule"
rm -f "$LCFG/settings.local.json"
mkdir -p "$LCFG/agents" "$LCFG/skills/s" "$LCFG/plugins" "$LCFG/commands" "$T/linked-skill"
printf 'x\n' > "$LCFG/skills/s/SKILL.md"
printf '{"version": 2, "plugins": {"x@y": [{"scope": "user"}]}}\n' > "$LCFG/plugins/installed_plugins.json"
printf 'x\n' > "$T/linked-skill/SKILL.md"
ln -s "$T/linked-skill" "$LCFG/commands/x" 2>/dev/null
out=$(launch); expect_rc 75 $? "a config folder with a user skill and an installed plugin → exit 75"
contains "$out" "skills (files or links)" "…naming the folder of user additions"
contains "$out" "installed_plugins.json (plugins: x@y)" "…and the installed plugin"
if [[ -L "$LCFG/commands/x" ]]; then
  contains "$out" "commands (files or links)" "…and a folder that holds only a link to a folder elsewhere (a linked skill folder)"
else
  ok "a linked folder among the user additions: skipped, no symbolic links here"
fi
lacks "$out" "agents (files" "…an empty agents folder is no addition"
not_led "…no session"
rm -rf "$ORCH_HOME/lead"
# what the operator approved, and what Claude Code's first run leaves, is accepted (checked by the launch below)
mkdir -p "$LCFG/agents" "$LCFG/plugins" "$LCFG/tmp/999999999"
printf '{"permissions": {"defaultMode": "plan", "allow": ["Bash(git status:*)", "mcp__srv__tool", "Read(src/**)"]}}\n' > "$LCFG/settings.json"
printf '{"version": 2, "plugins": {}}\n' > "$LCFG/plugins/installed_plugins.json"
printf 'x\n' > "$LCFG/tmp/999999999/left.txt"

# LM Studio: the model loaded with lead_ctx, the session isolated, the instance unloaded when it ends
lreset_lead; printf '131072' > "$LD/lm-max-ctx"
cp "$ORCH_HOME/secrets.env" "$T/secrets.lead.bak" 2>/dev/null || : > "$T/secrets.lead.bak"
printf 'LEAD_FILE_VAR=from-the-file\n' >> "$ORCH_HOME/secrets.env"
out=$(ANTHROPIC_API_KEY=sk-parent-key ANTHROPIC_AUTH_TOKEN=parent-token ANTHROPIC_BASE_URL=https://api.example.invalid \
  CLAUDE_CODE_OAUTH_TOKEN=parent-oauth GITHUB_TOKEN=ghp-parent LEAD_FILE_VAR=from-the-file AWS_SECRET_ACCESS_KEY=x \
  MYSQL_PWD=x PGPASSWORD=x GITHUB_PAT=x SOMEAPIKEY=x SSH_AUTH_SOCK=/path/to/agent.sock \
  DATABASE_URL=postgres://me:pw@db.example.invalid/x LEAD_PLAIN_VAR=kept \
  NPM_AUTH=x GPG_PASSPHRASE=x VAULT_SECRETS=x OTEL_EXPORTER_OTLP_HEADERS=x REPO_URL=https://tok123@git.example.invalid/r \
  OTEL_EXPORTER_OTLP_TRACES_HEADERS=x OTEL_EXPORTER_OTLP_METRICS_HEADERS=x OTEL_EXPORTER_OTLP_LOGS_HEADERS=x \
  DOCS_URL=https://docs.example.invalid/a@b FAKE_LEAD_SWEEP=1 \
  HTTPS_PROXY=http://proxy.example.invalid:8080 https_proxy=http://proxy.example.invalid:8080 \
  http_proxy=http://proxy.example.invalid:8080 all_proxy=socks5://proxy.example.invalid:1080 \
  launch -- --resume); expect_rc 0 $? "orch launch local on LM Studio (with user settings of specific allow rules and plan mode, an empty agents folder and plugin record)"
cp "$T/secrets.lead.bak" "$ORCH_HOME/secrets.env"
lsettings() { $PY -c 'import json, sys; a = json.load(open(sys.argv[1], encoding="utf-8"))["args"]; print(a[a.index("--settings") + 1])' "$FAKE_LEAD_LOG"; }
LEAD_SETTINGS_1="$(lsettings)"
contains "$out" "Lead: Local@lead · lmstudio:vendor/small-7b — a private session: every model request of this session goes to http://127.0.0.1:$LPORT, on this machine" "it says the lead is local and the session private"
contains "$out" "Claude: none — no Claude or cloud model; the orch-\* subagents are denied" "…that no Claude model is used"
contains "$out" "Dropped for this session: .*ANTHROPIC_API_KEY.*GITHUB_TOKEN.*LEAD_FILE_VAR" "…and which variables it dropped"
lacks "$out" "sk-parent-key" "…never printing a value"
lchk 'opt("--model") == "inst-1" and "--strict-mcp-config" in a and opt("--setting-sources") == "user" and same(opt("--plugin-dir"), plugin) and a[-1] == "--resume"' "claude: the loaded instance, no MCP servers, user settings only, the plugin, the operator's arguments last"
lchk '"LEAD-RULES-MARKER" in r["rules"] and "LEAD-CLAUDE-MARKER" in r["rules"]' "the project rules in the appended system prompt"
lchk 's["permissions"]["deny"][:2] == ["WebFetch", "WebSearch"] and all(("Agent(lanewise:%s)" % f[:-3]) in s["permissions"]["deny"] and ("Agent(%s)" % f[:-3]) in s["permissions"]["deny"] for f in os.listdir(os.path.join(plugin, "agents")) if f.startswith("orch-"))' "settings: no web tools, no orch-* subagents by their scoped and bare names"
lchk 'all({"%s(orch run claude:*)" % t, "%s(orch run claude-sdk:*)" % t, "%s(orch run codex:*)" % t, "%s(orch run deepseek:*)" % t, "%s(orch handoff new:*)" % t, "%s(orch handoff offer:*)" % t, "%s(orch handoff take:*)" % t, "%s(orch launch deepseek:*)" % t, "%s(codex:*)" % t, "%s(claude:*)" % t} <= set(s["permissions"]["deny"]) for t in ("Bash", "PowerShell"))' "settings: the commands of other lanes and leads denied, in Bash and PowerShell"
lchk 'not any("orch handoff:" in x or "orch handoff list" in x or "orch handoff show" in x or "orch handoff done" in x for x in s["permissions"]["deny"])' "…but not orch handoff list, show or done"
lchk 'all({"%s(orch run * %s *)" % (t, p) for p in ("claude", "claude-sdk", "codex", "deepseek")} | {"%s(orch run * %s)" % (t, p) for p in ("claude", "claude-sdk", "codex", "deepseek")} | {"%s(orch launch * deepseek*)" % t} <= set(s["permissions"]["deny"]) for t in ("Bash", "PowerShell"))' "…also with options before the provider (orch run --task t claude …)"
lchk '{"Bash(rm -rf:*)", "Edit(secret/**)", "WebFetch(domain:example.com)", "Read(//abs/kept)", "Read(~/home-kept)"} <= set(s["permissions"]["deny"])' "settings: every deny rule of the project's own, not only Read and Bash"
lchk 'sys.path.insert(0, os.environ["FAKE_ADAPTERS"]) or __import__("_claude_headless").rule_path(os.path.realpath(".")) + "/anchored/**" in [x[5:-1] for x in s["permissions"]["deny"] if x.startswith("Read(")] and "Read(/anchored/**)" in s["permissions"]["deny"]' "…a /path rule made absolute at the project's root (in a --settings file it would be read from the settings' folder), and kept as it is"
lchk 'any(x.startswith("Edit(//") and x.endswith("/lead/**)") for x in s["permissions"]["deny"]) and not any(x.startswith("Write(") for x in s["permissions"]["deny"])' "settings: no Edit in the lead's folder (settings, rules, config folder), and no Write rule, which matches nothing"
lchk 'sum(x.startswith("Read(//") and x.endswith("/.lanewise/secrets.env)") for x in s["permissions"]["deny"]) >= 1 and any(x.startswith("Read(//") and x.endswith("/" + os.path.basename(os.environ["ORCH_HOME"]) + "/secrets.env)") for x in s["permissions"]["deny"]) and {"Read(//**/secrets.env)", "Bash(*secrets.env*)", "PowerShell(*secrets.env*)"} <= set(s["permissions"]["deny"])' "settings: no Read of secrets.env, the personal folder's, the project's or any other, and no command that names one"
lchk 'all(s["env"][k] == e[k] for k in ("ANTHROPIC_BASE_URL", "ANTHROPIC_AUTH_TOKEN", "ANTHROPIC_MODEL", "ANTHROPIC_DEFAULT_HAIKU_MODEL", "CLAUDE_CODE_SUBAGENT_MODEL", "HTTPS_PROXY", "HTTP_PROXY", "NO_PROXY", "DISABLE_TELEMETRY", "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC")) and s["env"]["ALL_PROXY"] == "" and s["env"]["ORCH_LEAD_PRIVATE"] == "1" and s["env"]["ORCH_LEAD"] == "local@lead" and s["env"]["ORCH_LEAD_MODEL"] == "lmstudio:vendor/small-7b"' "settings: the endpoint, models, proxies, traffic switches and private marks pinned in env, above any user settings"
lchk 's["availableModels"] == ["inst-1"] and s["availableModelsMatch"] == "exact"' "settings: availableModels is the launched model alone (no /model or subagent model beside it), matched exactly"
lchk 'same(os.path.dirname(opt("--settings")), os.path.dirname(opt("--append-system-prompt-file"))) and same(os.path.dirname(os.path.dirname(os.path.dirname(opt("--settings")))), os.path.join(os.environ["ORCH_HOME"], "lead", "launch")) and not os.path.exists(os.path.join(".lanewise", "lead"))' "settings and rules in the lead's folder in ~/.lanewise (launch/<project>/<their hash>), not in the project"
lchk 'all(same(e[k], os.path.join(os.environ["ORCH_HOME"], "lead", "local-" + sys.platform, "tmp", os.path.basename(e["CLAUDE_CODE_TMPDIR"]))) for k in ("CLAUDE_CODE_TMPDIR", "TMPDIR", "TMP", "TEMP")) and r["tmp_there"]' "the session's temporary folder is in the lead's config folder, made for it"
[[ ! -e "$LCFG/tmp/999999999" ]] && ok "…and the folder an ended launcher left there is emptied" || bad "the temporary folder of an ended launcher was kept"
$PY - "$(native "$PLUGIN/adapters")" "$(native "$T/tmp-own")" <<'EOF' && ok "…and so is the launcher's own, which an earlier launcher with its pid may have left" \
  || bad "the launcher's own temporary folder kept an earlier launcher's files"
import importlib.machinery, importlib.util, os, sys
from pathlib import Path
sys.path.insert(0, sys.argv[1])
loader = importlib.machinery.SourceFileLoader("lead_tmp_own", os.path.join(sys.argv[1], "local"))
m = importlib.util.module_from_spec(importlib.util.spec_from_loader("lead_tmp_own", loader))
loader.exec_module(m)
cfg = Path(sys.argv[2])
own = cfg / "tmp" / str(os.getpid())
(own / "sub").mkdir(parents=True)
(own / "sub" / "left.txt").write_text("x")
os.environ["ORCH_LAUNCH_PID"] = str(os.getpid())
got = m.lead_tmp(cfg, True)
assert got == own and got.is_dir() and not list(got.iterdir()), list(got.iterdir())
EOF
rm -rf "$T/tmp-own"
lchk 'not [n for n in os.listdir(os.path.dirname(os.path.dirname(opt("--settings")))) if n.startswith(".rules-")]' "…and the rules orch built for the launch beside them are gone"
lchk 's["statusLine"]["command"].endswith("statusline") and "bin/orch" in s["statusLine"]["command"]' "settings: orch's status line"
lchk '{k for k in e if k.startswith("ANTHROPIC_")} == {"ANTHROPIC_BASE_URL", "ANTHROPIC_AUTH_TOKEN", "ANTHROPIC_MODEL", "ANTHROPIC_DEFAULT_OPUS_MODEL", "ANTHROPIC_DEFAULT_SONNET_MODEL", "ANTHROPIC_DEFAULT_HAIKU_MODEL", "ANTHROPIC_DEFAULT_FABLE_MODEL", "ANTHROPIC_SMALL_FAST_MODEL"} and e["ANTHROPIC_AUTH_TOKEN"] == "local"' "no ANTHROPIC_* of yours: no key, token or endpoint"
lchk 'e["ANTHROPIC_BASE_URL"] == "http://127.0.0.1:%s" % os.environ["FAKE_LMS_PORT"] and {e[k] for k in e if k.endswith("_MODEL") and k.startswith(("ANTHROPIC_", "CLAUDE_"))} == {"inst-1"}' "every model (main, background, subagents) is the local one"
lchk 'not {"CLAUDE_CODE_OAUTH_TOKEN", "GITHUB_TOKEN", "LEAD_FILE_VAR", "AWS_SECRET_ACCESS_KEY"} & set(e)' "no cloud credential: no OAuth token, no key variable, nothing from secrets.env"
lchk 'not {"MYSQL_PWD", "PGPASSWORD", "GITHUB_PAT", "SOMEAPIKEY", "SSH_AUTH_SOCK", "DATABASE_URL"} & set(e) and e.get("LEAD_PLAIN_VAR") == "kept"' "no password, PAT, APIKEY, SSH agent or URL with a password either; other variables kept"
lchk 'not {"NPM_AUTH", "GPG_PASSPHRASE", "VAULT_SECRETS", "OTEL_EXPORTER_OTLP_HEADERS", "OTEL_EXPORTER_OTLP_TRACES_HEADERS", "OTEL_EXPORTER_OTLP_METRICS_HEADERS", "OTEL_EXPORTER_OTLP_LOGS_HEADERS", "REPO_URL"} & set(e) and e.get("DOCS_URL") == "https://docs.example.invalid/a@b"' "…nor an AUTH or SECRETS part, a PASSPHRASE, the OpenTelemetry headers (all four) or a URL with a token as its user name; an @ in a URL's path is kept"
lchk 'e["HTTPS_PROXY"] == e["HTTP_PROXY"] == "http://127.0.0.1:9" and e["NO_PROXY"] == "127.0.0.1,localhost,::1" and "ALL_PROXY" not in e' "a dead proxy for everything but loopback"
lchk 'os.name == "nt" or (e.get("https_proxy") == e.get("http_proxy") == "http://127.0.0.1:9" and e.get("no_proxy") == "127.0.0.1,localhost,::1" and "all_proxy" not in e)' "…the lower-case proxy variables too, inherited or not (POSIX)"
lchk 'all(e.get(k) == "1" for k in ("CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC", "DISABLE_TELEMETRY", "DISABLE_ERROR_REPORTING", "DISABLE_AUTOUPDATER", "DISABLE_FEEDBACK_COMMAND", "CLAUDE_CODE_DISABLE_FEEDBACK_SURVEY", "CLAUDE_CODE_DISABLE_OFFICIAL_MARKETPLACE_AUTOINSTALL", "CLAUDE_CODE_DISABLE_AUTO_MEMORY")) and e["ORCH_TELEGRAM"] == e["ORCH_BALANCE"] == "off"' "Claude Code's own traffic (all eight switches), Telegram and balance checks off"
lchk 'e["ORCH_LEAD"] == "local@lead" and e["ORCH_LEAD_PRIVATE"] == "1" and e["ORCH_LEAD_MODEL"] == "lmstudio:vendor/small-7b" and "ORCH_WORKER" not in e and "ANTHROPIC_BASE_URL" in e["ORCH_LEAD_ENV"].split(",")' "the session is marked a private lead, not a worker"
lchk 'same(e["CLAUDE_CONFIG_DIR"], os.path.join(os.environ["ORCH_HOME"], "lead", "local-" + sys.platform)) and r["onboarded"] is True and e["CLAUDE_CODE_MAX_CONTEXT_TOKENS"] == "65536"' "its own config folder, set up; the window is lead_ctx"
lchk 'r["loaded"] == {"inst-1": 65536} and not r["lock_held"]' "loaded with lead_ctx before the session; no run lock held while it runs"
lchk 'list(r["note"]["loaded"]) == ["lmstudio inst-1"] and r["note"]["loaded"]["lmstudio inst-1"]["holder"][0] > 0 and r["after_sweep"] == {"inst-1": 65536}' "…the loaded-instance note names the launcher that holds it, and a local run's sweep meanwhile leaves it loaded"
lchk 'r["notes_during_run"] == ["lmstudio inst-1", "lmstudio run-inst"] and r["notes_after_run"] == ["lmstudio inst-1"]' "…a local run meanwhile notes its own instance beside the lead's, and forgets only its own"
$PY -c 'import json, sys; sys.exit(0 if list(json.load(open(sys.argv[1], encoding="utf-8"))["loaded"]) == ["lmstudio other-inst"] else 1)' "$(native "$ORCH_HOME/.local-loaded.json")" 2>/dev/null \
  && ok "…the release drops the lead's entry once the instance is unloaded, and only that one" || { bad "the notes after the release"; cat "$ORCH_HOME/.local-loaded.json" 2>&1; echo; }
rm -f "$ORCH_HOME/.local-loaded.json"
lcheck '[r["body"] for r in l if r["path"] == "/api/v1/models/load"] == [{"model": "vendor/small-7b", "context_length": 65536, "echo_load_config": True}]' "load: lead_ctx"
lstate 's.get("vendor/small-7b") == []' "the instance the launch loaded is unloaded when the session ends"
lget "$LPORT" __up && ok "the server, up before, is left up" || bad "the LM Studio server was stopped"
# an instance someone else loaded with enough context: used as it is, left loaded
lreset_lead; printf '131072' > "$LD/lm-max-ctx"
printf '{"vendor/small-7b": [["vendor/small-7b", 131072]]}' > "$LD/lm-loaded"
out=$(launch); expect_rc 0 $? "orch launch local with the model already loaded"
lchk 'opt("--model") == "vendor/small-7b"' "…the instance that was there"
lstate 's.get("vendor/small-7b") == [["vendor/small-7b", 131072]]' "…and it stays loaded"
$PY - "$(lsettings)" "$LEAD_SETTINGS_1" <<'EOF' && ok "a launch on another model instance gets a settings folder of its own: the first session's files are left as they were" \
  || bad "a launch on another model rewrote the settings of the first ($(lsettings) vs $LEAD_SETTINGS_1)"
import json, os, sys
now, first = sys.argv[1:]
assert os.path.dirname(now) != os.path.dirname(first) and os.path.dirname(os.path.dirname(now)) == os.path.dirname(os.path.dirname(first))
assert json.load(open(first, encoding="utf-8"))["availableModels"] == ["inst-1"]
assert json.load(open(now, encoding="utf-8"))["availableModels"] == ["vendor/small-7b"]
EOF
# what a launch loaded is released only as it left it, also when the session never starts or the spec follows other output
# (the project's launch folders hold, besides: a folder written 40 days ago, one with a file written now, the rules files
# of an ended launcher two days ago and now, and of a running process two days ago)
ALIVE=$$; [[ -r "/proc/$$/winpid" ]] && ALIVE="$(cat "/proc/$$/winpid")"
$PY - "$LEAD_SETTINGS_1" "$ALIVE" <<'EOF'
import os, sys, time
d, alive = os.path.dirname(os.path.dirname(sys.argv[1])), sys.argv[2]
now = time.time()
old, day2 = now - 40 * 86400, now - 2 * 86400


def put(path, when):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    open(path, "w").write("x")
    os.utime(path, (when, when))


put(os.path.join(d, "old0old0old0old0", "settings.json"), old)
put(os.path.join(d, "old0old0old0old0", "rules.md"), old)
put(os.path.join(d, "mix0mix0mix0mix0", "settings.json"), old)
put(os.path.join(d, "mix0mix0mix0mix0", "rules.md"), now)
for sub in ("old0old0old0old0", "mix0mix0mix0mix0"):
    os.utime(os.path.join(d, sub), (old, old))
put(os.path.join(d, ".rules-999999999.md"), day2)
put(os.path.join(d, ".rules-999999998.md"), now)
put(os.path.join(d, ".rules-%s.md" % alive), day2)
EOF
lreset_lead; printf '131072' > "$LD/lm-max-ctx"
out=$(FAKE_LEAD_WRITE='lm-loaded={"vendor/small-7b": [["inst-1", 4096]]}' launch)
expect_rc 0 $? "a session in which the launched LM Studio instance was reloaded with another context"
lstate 's.get("vendor/small-7b") == [["inst-1", 4096]]' "…leaves it loaded: it is no longer as the launch left it"
[[ "$(lsettings)" == "$LEAD_SETTINGS_1" ]] && ok "a launch on the same model and context shares the settings folder of the first" \
  || bad "the same launch got another settings folder: $(lsettings) vs $LEAD_SETTINGS_1"
$PY - "$LEAD_SETTINGS_1" "$ALIVE" <<'EOF' && ok "a launch removes the project's launch folders written more than 30 days ago and the old rules files of ended launchers, and keeps the rest" \
  || bad "the launch folders a launch pruned"
import os, shutil, sys
d, alive = os.path.dirname(os.path.dirname(sys.argv[1])), sys.argv[2]
there = sorted(os.listdir(d))
gone = ["old0old0old0old0", ".rules-999999999.md"]
kept = ["mix0mix0mix0mix0", ".rules-999999998.md", ".rules-%s.md" % alive, os.path.basename(os.path.dirname(sys.argv[1]))]
ok = not set(gone) & set(there) and set(kept) <= set(there) and os.path.isfile(sys.argv[1])
shutil.rmtree(os.path.join(d, "mix0mix0mix0mix0"), ignore_errors=True)
for n in kept[1:3]:
    if os.path.exists(os.path.join(d, n)):
        os.unlink(os.path.join(d, n))
sys.exit(0 if ok else print(there) or 1)
EOF
lreset_lead; printf '131072' > "$LD/lm-max-ctx"
out=$(ORCH_CLAUDE_BIN="$(native "$T/no-such-dir/claude")" launch); rc=$?
[[ $rc -ne 0 ]] && ok "a session that cannot start → an error (rc=$rc)" || bad "a launch whose claude cannot start returned 0"
contains "$out" "orch: cannot start .*no-such-dir" "…saying what could not start"
lstate 's.get("vendor/small-7b") == []' "…and the instance the launch loaded is unloaded"
mkdir -p "$ORCH_HOME/adapters"
{ head -n 18 "$PLUGIN/adapters/local"; cat <<'EOF'
import json, os, subprocess, sys, tempfile
if "--launch-env" in sys.argv and os.environ.get("FAKE_CTX_LOG"):    # where orch built the rules; the shared temp
    ctx = os.environ.get("ORCH_CONTEXT_FILE") or ""
    json.dump({"context": ctx, "there": os.path.isfile(ctx),
               "shared": [n for n in os.listdir(tempfile.gettempdir()) if n.startswith("orch-lead-")]},
              open(os.environ["FAKE_CTX_LOG"], "w", encoding="utf-8"))
r = subprocess.run([sys.executable, os.path.join(os.environ["FAKE_ADAPTERS"], "local")] + sys.argv[1:],
                   stdout=subprocess.PIPE)
out = r.stdout.decode("utf-8")
if "--launch-env" in sys.argv:
    out = os.environ.get("FAKE_NOISE", "") + ("" if os.environ.get("FAKE_NOISE_ONLY") else out)
sys.stdout.write(out)
sys.exit(r.returncode)
EOF
} > "$ORCH_HOME/adapters/local"
lreset_lead; printf '131072' > "$LD/lm-max-ctx"
mkdir -p "$T/shared-tmp"
out=$(TMPDIR="$T/shared-tmp" TMP="$(native "$T/shared-tmp")" TEMP="$(native "$T/shared-tmp")" \
  FAKE_CTX_LOG="$(native "$T/ctx-rec.json")" FAKE_NOISE=$'a line before the spec\n' launch)
expect_rc 0 $? "a launch spec printed after another line still starts the session"
$PY - "$(native "$T/ctx-rec.json")" "$(native "$ORCH_HOME/lead/launch")" <<'EOF' && ok "orch builds the launch's rules in the lead's folder, not in the shared temporary folder (no orch-lead-* there)" \
  || { bad "where the launch's rules were built"; cat "$T/ctx-rec.json"; echo; }
import json, os, sys
r = json.load(open(sys.argv[1], encoding="utf-8"))
real = lambda p: os.path.normcase(os.path.realpath(p))
assert r["there"] and real(r["context"]).startswith(real(sys.argv[2]) + os.sep) and r["shared"] == [], r
assert not os.path.exists(r["context"]), "the rules file was left"
EOF
[[ -z "$(ls -A "$T/shared-tmp")" ]] && ok "…and nothing of it is left in the shared temporary folder" || bad "the shared temporary folder holds: $(ls -A "$T/shared-tmp")"
lstate 's.get("vendor/small-7b") == []' "…and what the launch loaded is released after it"
lreset_lead; printf '131072' > "$LD/lm-max-ctx"
out=$(FAKE_NOISE='not a spec' FAKE_NOISE_ONLY=1 launch); rc=$?
[[ $rc -ne 0 ]] && ok "--launch-env that prints no spec → an error (rc=$rc)" || bad "a launch without a spec returned 0"
contains "$out" "printed no launch spec: a model it loaded may still be loaded" "…saying a model may still be loaded"
not_led "…no session"
rm -f "$ORCH_HOME/adapters/local"
# --dry-run and --window: the checks, no load, no file written
lreset_lead; printf '131072' > "$LD/lm-max-ctx"
rm -rf "$ORCH_HOME/lead/launch"
out=$(launch --dry-run); expect_rc 0 $? "orch launch local --dry-run"
contains "$out" "Command: .*--model vendor/small-7b --strict-mcp-config" "…prints the command"
contains "$out" "ORCH_LEAD_PRIVATE=1" "…and the environment"
contains "$out" "files are written at launch, once every check has passed: a dry run writes neither" "…saying its settings and rules files are written at launch"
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
contains "$out" "warning: Ollama lists cloud models (far:cloud)" "…warning that Ollama lists cloud models"
lchk 'opt("--model") == "small:7b" and e["ANTHROPIC_BASE_URL"] == "http://" + os.environ["OLLAMA_HOST"] and r["loaded"] == {"small:7b": 65536}' "…loaded before the session, with lead_ctx"
[[ "$(dirname "$(lsettings)")" != "$(dirname "$LEAD_SETTINGS_1")" ]] && ok "…in a settings folder of its own" \
  || bad "the Ollama launch used the LM Studio launch's settings folder"
lcheck 'unloads == [{"model": "small:7b", "messages": [], "keep_alive": 0}]' "…and unloaded when the session ends"
lreset_lead; printf '131072' > "$LD/ollama-max-ctx"; printf '65536' > "$LD/ollama-default-ctx"
out=$(FAKE_LEAD_WRITE='ollama-loaded={"small:7b": 4096}' launch --model small)
expect_rc 0 $? "an Ollama session whose model was reloaded with another context"
contains "$out" "small:7b is loaded with a context of 4096 now" "…says so"
lcheck 'unloads == []' "…and leaves it loaded"

# POSIX: a launcher ended by SIGTERM (or SIGHUP: its terminal closed) still unloads the model it loaded
if [[ "$($PY -c 'import os; print(os.name)')" == posix ]]; then
  # held_launch [delay]: a launch whose session runs until a stop signal, which it takes `delay` seconds to obey; sets
  # LPID (the launcher) and LEADPID (the session)
  held_launch() {
    lreset_lead; printf '131072' > "$LD/lm-max-ctx"; rm -f "$T/lead-go" "$T/lead-exit.json"
    FAKE_LEAD_HOLD="$(native "$T/lead-go")" FAKE_LEAD_EXIT="$(native "$T/lead-exit.json")" FAKE_LEAD_EXIT_DELAY="${1:-0}" \
      env -u CLAUDECODE $ORCH launch local </dev/null >"$T/launch-term.out" 2>&1 &
    LPID=$!
    for _i in $(seq 1 300); do [[ -s "$T/lead.json" ]] && break; sleep 0.1; done
    LEADPID=$($PY -c 'import json, sys; print(json.load(open(sys.argv[1], encoding="utf-8"))["pid"])' "$FAKE_LEAD_LOG")
  }
  # lead_exit '<python expr over x (what the session recorded as it ended)>' 'name'
  lead_exit() {
    $PY -c 'import json, sys; x = json.load(open(sys.argv[1], encoding="utf-8")); sys.exit(0 if eval(sys.argv[2]) else 1)' \
      "$(native "$T/lead-exit.json")" "$1" 2>/dev/null && ok "$2" || { bad "$2"; cat "$T/lead-exit.json" 2>&1; echo; }
  }
  end_lead() {
    touch "$T/lead-go"
    for _i in $(seq 1 100); do kill -0 "$LEADPID" 2>/dev/null || break; sleep 0.1; done
    kill "$LEADPID" 2>/dev/null
  }
  held_launch
  lstate 's.get("vendor/small-7b") == [["inst-1", 65536]]' "a session held open: the instance its launch loaded is loaded"
  kill -TERM "$LPID"; wait "$LPID"; rc=$?
  [[ $rc -eq 143 ]] && ok "SIGTERM ends the launcher (rc=$rc)" || { bad "the launcher after SIGTERM: rc=$rc"; cat "$T/launch-term.out"; }
  lead_exit 'x["signal"] == 15 and x["loaded"] == {"inst-1": 65536}' "…which ends the session first (SIGTERM), while its model is still loaded"
  kill -0 "$LEADPID" 2>/dev/null && bad "the session still runs after its launcher's SIGTERM" || ok "…the session is gone"
  lstate 's.get("vendor/small-7b") == []' "…then the instance is unloaded"
  [[ ! -e "$ORCH_HOME/.local-loaded.json" ]] && ok "…and its note dropped once it is unloaded" || bad "the loaded-instance note was left after a SIGTERM"
  end_lead
  # a closed terminal: the launcher and the session both get SIGHUP; the session takes 3 s to end
  held_launch 3
  kill -HUP "$LPID" "$LEADPID"; wait "$LPID"; rc=$?
  [[ $rc -eq 129 ]] && ok "SIGHUP ends the launcher (rc=$rc)" || { bad "the launcher after SIGHUP: rc=$rc"; cat "$T/launch-term.out"; }
  lead_exit 'x["signal"] == 1 and x["loaded"] == {"inst-1": 65536}' "…which waits for the session to end by its own hangup before it unloads the model"
  lstate 's.get("vendor/small-7b") == []' "…then unloads it"
  end_lead
  unset -f held_launch lead_exit end_lead
else
  ok "a launcher ended by SIGTERM: skipped, POSIX only"
fi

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
out=$(pl $ORCH run local --model small --input app.txt --task priv-run-marker "priv-prompt-marker" 2>&1)
expect_rc 0 $? "orch run local from a private session runs"
lacks "$out" "PRIVATE_LEAD" "…unrefused"
grep -l "priv-prompt-marker" "$ORCH_HOME"/lead/runs/loc-*/prompt.md >/dev/null 2>&1 \
  && ok "…its run folder kept in the local lead's folder, without --private" || bad "no run folder in ~/.lanewise/lead/runs"
grep -rl "priv-prompt-marker" "$LL/.lanewise" >/dev/null 2>&1 && bad "the private session's run left its prompt in the project" \
  || ok "…none in the project"
$PY - "$(native "$ORCH_HOME/usage.jsonl")" <<'EOF' && ok "…and the usage log keeps a neutral task, not its own" || bad "the usage log kept the private run's task"
import json, sys
text = open(sys.argv[1], encoding="utf-8").read()
runs = [json.loads(l) for l in text.splitlines() if '"kind": "run"' in l or '"kind":"run"' in l]
assert "priv-run-marker" not in text and "priv-prompt-marker" not in text
assert runs and runs[-1]["provider"] == "local" and runs[-1]["task"] == "private session", runs[-1:]
EOF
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
out=$(pl $ORCH run local --model medium --task t "x" 2>&1)
lchk 'os.path.normcase(os.path.realpath(e["CLAUDE_CONFIG_DIR"])).startswith(os.path.normcase(os.path.realpath(os.path.join(os.environ["ORCH_HOME"], "lead", "runs"))))' "a local agent run from a private session keeps its Claude Code folder (transcripts) in its run folder, without --private"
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

# a private session leaves numbers only outside ~/.lanewise/lead: no title or task in the usage log's snapshot, no
# description, waiting command's words or note in its activity file
PTR="$T/privtr"; mkdir -p "$PTR/s-priv-end/subagents"
$PY - "$(native "$PTR")" <<'EOF'
import json, os, sys
d = sys.argv[1]
u = {"input_tokens": 10, "output_tokens": 2}
line = lambda ev: json.dumps(ev, separators=(",", ":")) + "\n"          # compact, as Claude Code writes it
with open(os.path.join(d, "s-priv-end.jsonl"), "w", encoding="utf-8") as f:
    f.write(line({"type": "ai-title", "aiTitle": "priv-title-marker"}))
    f.write(line({"type": "assistant", "timestamp": "2026-12-20T10:00:00Z",
                  "message": {"id": "m1", "model": "inst-1", "usage": u}}))
with open(os.path.join(d, "s-priv-end", "subagents", "agent-a1.jsonl"), "w", encoding="utf-8") as f:
    f.write(line({"type": "assistant", "isSidechain": True, "agentId": "a1", "timestamp": "2026-12-20T10:01:00Z",
                  "message": {"id": "m2", "model": "inst-1", "usage": u}}))
with open(os.path.join(d, "s-priv-end", "subagents", "agent-a1.meta.json"), "w", encoding="utf-8") as f:
    json.dump({"agentType": "Explore", "description": "priv-task-marker"}, f)
EOF
printf '{"session_id":"s-priv-end","transcript_path":"%s","cwd":"%s"}' "$(native "$PTR/s-priv-end.jsonl")" "$LLN" \
  | pl $ORCH hook session-end >/dev/null 2>&1
$PY - "$(native "$ORCH_HOME/usage.jsonl")" <<'EOF' && ok "a private session's usage snapshot: numbers only, a neutral title and task" \
  || bad "a private session's usage snapshot kept its title or a subagent's task"
import json, sys
recs = [json.loads(l) for l in open(sys.argv[1], encoding="utf-8") if l.strip()]
snap = [r for r in recs if r.get("kind") == "session" and r.get("session") == "s-priv-end"]
assert snap, "no snapshot"
r, text = snap[-1], json.dumps(snap[-1])
assert "priv-title-marker" not in text and "priv-task-marker" not in text, text
assert r["title"] == "private session", text
assert any(x.get("who") == "subagent" and x.get("task") == "private session" for x in r["rows"]), text
assert sum(x["calls"] for x in r["rows"]) == 2, text
EOF
for j in '{"session_id":"s-priv-act","cwd":"%s","tool_name":"Bash","tool_input":{"command":"sleep 1","description":"priv-bg-marker","run_in_background":true},"tool_response":"Command running in background with ID: b77"}' \
         '{"session_id":"s-priv-act","cwd":"%s","tool_name":"Bash","tool_input":{"command":"sleep 99","description":"Wait for free memory priv-wait-marker"},"duration_ms":90000}'; do
  printf "$j" "$LLN" | pl $ORCH hook post-tool >/dev/null 2>&1
done
printf '{"session_id":"s-priv-act","cwd":"%s","background_tasks":[{"id":"b77","type":"shell","status":"running","description":"priv-stop-marker"}]}' "$LLN" \
  | pl $ORCH hook stop >/dev/null 2>&1
pl env CLAUDE_CODE_SESSION_ID=s-priv-act $ORCH activity note "priv-note-marker" >/dev/null 2>&1
act="$(cat "$ORCH_HOME/activity/s-priv-act.jsonl" 2>/dev/null)"
contains "$act" '"bg":{"id":"b77","type":"shell","cls":"work"' "a private session's activity: a background task's time and class are kept"
contains "$act" '"wait":"command"' "…a waiting command is kept as one"
lacks "$act" "priv-" "…without the words of a task, a command, a wait or a note"
contains "$act" '"text":"private session"' "…a note kept as a neutral one"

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

# a large transcript's reading state (its title, its events' descriptions) is never kept for a private session's
# transcript, nor for any transcript read from inside one
$PY -B - "$(native "$PLUGIN/bin/orch")" "$(native "$ORCH_HOME/lead/local-x/projects/big")" "$(native "$T/bigtr")" <<'EOF' \
  && ok "activity: no reading state kept outside ~/.lanewise/lead for a private session's large transcript, nor from inside one" \
  || bad "activity kept the reading state of a private transcript"
import importlib.machinery, importlib.util, json, os, sys
loader = importlib.machinery.SourceFileLoader("act_cache", sys.argv[1])
m = importlib.util.module_from_spec(importlib.util.spec_from_loader("act_cache", loader))
loader.exec_module(m)
inside, outside = sys.argv[2], sys.argv[3]
body = json.dumps({"type": "ai-title", "aiTitle": "big-title-marker"}) + "\n" + "".join(
    json.dumps({"type": "user", "timestamp": "2026-12-20T10:%02d:00Z" % (i % 60), "message": {"content": "x" * 900}}) + "\n"
    for i in range(1300))
for d, sid in ((inside, "s-big-priv"), (outside, "s-big-open")):
    os.makedirs(d, exist_ok=True)
    with open(os.path.join(d, sid + ".jsonl"), "w", encoding="utf-8") as f:
        f.write(body)
    assert os.path.getsize(os.path.join(d, sid + ".jsonl")) >= m.ACTIVITY_TR_CACHE_BYTES
kept = lambda sid: (m.ACTIVITY_TR_DIR / (sid + ".json")).exists()
for k in ("ORCH_LEAD", "ORCH_LEAD_PRIVATE", "ORCH_ACTIVITY"):
    os.environ.pop(k, None)
m.activity_transcript(os.path.join(inside, "s-big-priv.jsonl"))
m.activity_transcript(os.path.join(outside, "s-big-open.jsonl"))
assert not kept("s-big-priv"), "a private session's transcript"
assert kept("s-big-open"), "the control: an ordinary transcript's state is kept"
(m.ACTIVITY_TR_DIR / "s-big-open.json").unlink()
os.environ.update(ORCH_LEAD="local@lead", ORCH_LEAD_PRIVATE="1")
m.activity_transcript(os.path.join(outside, "s-big-open.jsonl"))
assert not kept("s-big-open"), "a transcript read from inside a private session"
EOF
rm -rf "$ORCH_HOME/lead/local-x/projects/big" "$T/bigtr"

# a private session's run killed together with its orch: the sweep finds it in ~/.lanewise/lead/runs, listed in
# runs_live.json or not
$PY -B - "$(native "$PLUGIN/bin/orch")" "$LLN" <<'EOF' && ok "a private session's killed run is logged by the sweep from the lead's folder, with its neutral task" \
  || bad "the sweep missed a private session's killed run"
import datetime, importlib.machinery, importlib.util, json, os, subprocess, sys, time
loader = importlib.machinery.SourceFileLoader("lead_sweep", sys.argv[1])
m = importlib.util.module_from_spec(importlib.util.spec_from_loader("lead_sweep", loader))
loader.exec_module(m)
p = subprocess.Popen([sys.executable, "-c", ""])
p.wait()                                    # a process that has run and ended
d = m.ORCH_HOME / "lead" / "runs" / "loc-killed-1"
d.mkdir(parents=True)
now = time.time()
started = datetime.datetime.fromtimestamp(now - 900).astimezone().isoformat(timespec="seconds")
json.dump({"id": "loc-killed-1", "provider": "local", "profile": None, "model": "small", "effort": None,
           "mode": "analysis", "task": "private session", "session": "s-private", "cwd": sys.argv[2],
           "started": started, "label": "local@lead", "billing": "local", "pid": p.pid, "host": m.run_host(),
           "platform": sys.platform}, open(str(d / "meta.json"), "w", encoding="utf-8"))
open(str(d / "log.txt"), "w", encoding="utf-8").write("working\n")
os.utime(str(d / "log.txt"), (now - 600, now - 600))
assert "loc-killed-1" not in json.dumps(m.read_json(m.LIVE_RUNS_FILE, {}))
for k in ("ORCH_LEAD", "ORCH_LEAD_PRIVATE"):
    os.environ.pop(k, None)
swept = m.sweep_orphan_runs()
assert "loc-killed-1" in [r for r, _ in swept], swept
recs = [json.loads(x) for x in open(str(m.ORCH_HOME / "usage.jsonl"), encoding="utf-8") if '"loc-killed-1"' in x]
assert len(recs) == 1 and recs[0]["status"] == "KILLED" and recs[0]["task"] == "private session", recs
EOF

# a project reached through a link: its `/path` deny rules are forwarded as they are, and made absolute at the path
# given and at the real one
ln -s "$LL" "$T/lead-link" 2>/dev/null
if [[ -L "$T/lead-link" ]]; then
  $PY - "$(native "$PLUGIN/adapters")" "$(native "$T/lead-link")" <<'EOF' && ok "a project through a link: a /path deny rule kept, and anchored at the linked root and the real one" \
    || bad "the /path deny rule of a linked project"
import os, sys
sys.path.insert(0, sys.argv[1])
import _claude_headless as H
os.environ["ORCH_CWD"] = sys.argv[2]
deny = H.settings_deny(print, kinds=None)
link, real = H.rule_path(os.path.abspath(sys.argv[2])), H.rule_path(os.path.realpath(sys.argv[2]))
assert link != real, (link, real)
assert {"Read(/anchored/**)", "Read(%s/anchored/**)" % link, "Read(%s/anchored/**)" % real} <= set(deny), deny
EOF
  rm -f "$T/lead-link"
else
  ok "a project through a link: skipped, no symbolic links here"
fi

# the local lead's folder is a private path for every other session, list or not; the private sessions keep access
mv "$ORCH_HOME/private_paths.json" "$T/private_paths.lead.bak" 2>/dev/null
LCONV="$(native "$ORCH_HOME/lead/local-x/projects/p/conv.jsonl")"
mkdir -p "$ORCH_HOME/lead/local-x/projects/p" && printf '{}\n' > "$ORCH_HOME/lead/local-x/projects/p/conv.jsonl"
ORD="$(native "$REPO")"
# the call's cwd says nothing of `lead`: what the tool names is what the guard must see
guard_in() { printf '{"tool_name":"%s","tool_input":{"%s":"%s"},"cwd":"%s"}' "$1" "$2" "${3//\\/\\\\}" "${ORD//\\/\\\\}"; }
out=$(guard_in Read file_path "$LCONV" | $ORCH hook private-guard)
contains "$out" '"permissionDecision": "deny"' "the guard denies another session a Read of the local lead's conversations, with no private path list"
contains "$out" "the local lead's folder" "…naming the built-in rule"
out=$(guard_in Bash command "cat $LCONV" | $ORCH hook private-guard)
contains "$out" '"permissionDecision": "deny"' "…and a command that reads them"
LGLOB="$(native "$ORCH_HOME")/l?ad/local-x/projects/p/conv.jsonl"
out=$(guard_in Bash command "cat $LGLOB" | $ORCH hook private-guard)
contains "$out" '"permissionDecision": "deny"' "…also named through a wildcard (l?ad), which the guard expands"
out=$(guard_in Read file_path "$LCONV" | sh "$PLUGIN/hooks/run.sh" private-guard quick)
contains "$out" '"permissionDecision": "deny"' "…also through the hook launcher, whose quick exit sees the folder"
out=$(guard_in Read file_path "$LCONV" | pl $ORCH hook private-guard)
[[ -z "$out" ]] && ok "…but not the private session itself" || bad "the guard denied the private session its own folder: $out"
out=$(guard_in Read file_path "$LCONV" | pl sh "$PLUGIN/hooks/run.sh" private-guard quick)
[[ -z "$out" ]] && ok "…nor through the launcher, with both of its marks" || bad "the launcher denied the private session its own folder: $out"
out=$(guard_in Read file_path "$LCONV" | env -u ORCH_LEAD ORCH_LEAD_PRIVATE=1 sh "$PLUGIN/hooks/run.sh" private-guard quick)
contains "$out" '"permissionDecision": "deny"' "…but ORCH_LEAD_PRIVATE=1 alone (no ORCH_LEAD) is no private session for the launcher either"
out=$(guard_in Read file_path "$LLN/app.txt" | $ORCH hook private-guard)
[[ -z "$out" ]] && ok "…and nothing else is denied" || bad "the guard denied another path: $out"
# the launcher, with the lead's folder and no list: a reading tool (Read, NotebookRead, LSP: `private-guard quick`)
# whose input says neither `lead` nor /proc/ passes with no Python; every other tool goes to Python unread, and so does
# a Read of the folder (a recording interpreter stands in the launcher's cache)
REC_CACHE="$ORCH_HOME/.hook-python-$(sh -c 'printf %s "${OSTYPE:-posix}"')"
rm -f "$T/hook-python.bak"; [[ -f "$REC_CACHE" ]] && cp "$REC_CACHE" "$T/hook-python.bak"
REALPY="$(command -v "$PY")"
printf '#!/bin/sh\necho call >> "%s"\nexec "%s" "$@"\n' "$T/python-rec.log" "$REALPY" > "$T/fakebin/python-rec"
chmod +x "$T/fakebin/python-rec"
printf '%s\n' "$(native "$T/fakebin/python-rec")" > "$REC_CACHE"
rm -f "$T/python-rec.log"
out=$(guard_in Read file_path "$ORD/README.md" | sh "$PLUGIN/hooks/run.sh" private-guard quick)
[[ -z "$out" && ! -e "$T/python-rec.log" ]] && ok "the launcher lets a Read of an ordinary path pass with no Python started" \
  || bad "a Read of an ordinary path: '$out', $(cat "$T/python-rec.log" 2>/dev/null | wc -l) interpreter calls"
out=$(guard_in Read file_path "$LCONV" | sh "$PLUGIN/hooks/run.sh" private-guard quick)
contains "$out" '"permissionDecision": "deny"' "…a Read of the lead's folder is denied"
[[ -s "$T/python-rec.log" ]] && ok "…by Python, given the input the launcher read" || bad "the Read of the lead's folder did not reach Python"
rm -f "$T/python-rec.log"
out=$(guard_in Read file_path "/proc/1/root/x" | sh "$PLUGIN/hooks/run.sh" private-guard quick)
[[ -s "$T/python-rec.log" ]] && ok "…a Read through /proc/ goes to Python too" || bad "a Read through /proc/ took the quick exit"
rm -f "$T/python-rec.log"
out=$(guard_in Edit file_path "$ORD/README.md" | sh "$PLUGIN/hooks/run.sh" private-guard)
[[ -z "$out" && -s "$T/python-rec.log" ]] && ok "…an Edit of an ordinary path goes to Python (its input is not read in shell)" \
  || bad "an Edit of an ordinary path: '$out', no Python call"
out=$(guard_in Edit file_path "$LCONV" | sh "$PLUGIN/hooks/run.sh" private-guard)
contains "$out" '"permissionDecision": "deny"' "…and an Edit of the lead's folder is denied"
rm -f "$T/python-rec.log"
out=$(guard_in Bash command ls | sh "$PLUGIN/hooks/run.sh" private-guard)
[[ -z "$out" && -s "$T/python-rec.log" ]] && ok "…and a Bash command still goes to Python" || bad "a Bash command: '$out', no Python call"
rm -f "$REC_CACHE"
SHBIN="$(command -v sh)"
out=$(guard_in Bash command ls | env PATH="$T/no-such-bin" "$SHBIN" "$PLUGIN/hooks/run.sh" private-guard)
contains "$out" "cannot be checked against the local lead's folder" "with no Python 3.8+ and no list, the launcher's denial names the lead's folder"
[[ -f "$T/hook-python.bak" ]] && cp "$T/hook-python.bak" "$REC_CACHE"
# a personal folder reached through a link: the lead's folder is private by its real path too
ln -s "$ORCH_HOME" "$T/home-link" 2>/dev/null
if [[ -L "$T/home-link" ]]; then
  out=$(guard_in Read file_path "$LCONV" | ORCH_HOME="$(native "$T/home-link")" $ORCH hook private-guard)
  contains "$out" '"permissionDecision": "deny"' "with ORCH_HOME a link, the guard denies the lead's folder by its real path"
  rm -f "$T/home-link"
else
  ok "with ORCH_HOME a link: skipped, no symbolic links here"
fi
# with no list, orch run, the manual lane and orch private check keep the lead's folder private too
$ORCH private check "$LCONV" >/dev/null; expect_rc 1 $? "orch private check: a conversation of the lead is private with no list"
out=$($ORCH run local --model small --input "$LCONV" "x" 2>&1); expect_rc 2 $? "orch run local --input of one without --private → refused"
contains "$out" "private input needs --private" "…and says so"
out=$(FAKE_CODEX=ok $ORCH run codex --cd "$ORCH_HOME" "x" 2>&1); expect_rc 2 $? "orch run codex in a folder that holds the lead's → refused"
contains "$out" "the working directory holds private paths" "…and says so"
out=$(FAKE_CODEX=ok $ORCH run codex --prompt-file "$LCONV" 2>&1); expect_rc 2 $? "orch run codex --prompt-file of one → refused"
mkdir -p "$T/lead-rev"
$PY - "$(native "$PLUGIN")" "$(native "$T/lead-rev")" "$LCONV" "$LLN" <<'EOF' >"$T/lead-rev.out" 2>&1
import contextlib, importlib.machinery, importlib.util, json, os, stat, subprocess, sys, time
from pathlib import Path
plugin, top, conv, proj = Path(sys.argv[1]), Path(sys.argv[2]), sys.argv[3], sys.argv[4]
sys.dont_write_bytecode = True
sys.stdout.reconfigure(encoding="utf-8")
sys.path.insert(0, str(plugin / "adapters"))


def load(name, path):
    loader = importlib.machinery.SourceFileLoader(name, str(path))
    mod = importlib.util.module_from_spec(importlib.util.spec_from_loader(name, loader))
    loader.exec_module(mod)
    return mod


def check(name, passed):
    print("%s\t%s" % ("PASS" if passed else "FAIL", name))


m = load("orch_lead_rev", plugin / "bin/orch")
check("a cloud executor's prompt that names a conversation of the lead is refused", m.private_prompt_text_refusal("read %s" % conv, proj))
check("…one that names a file of the project is not", not m.private_prompt_text_refusal("read app.txt", proj))
cwd = top / "importer"
cwd.mkdir()
(cwd / "CLAUDE.md").write_text("RULES\n@%s\n" % conv.replace("\\", "/"), encoding="utf-8")
left = []
m.build_context(cwd, [], top / "context.md", m.private_context_filter(cwd, left))
check("an @import of one is left out of a cloud executor's instructions", left and "RULES" in (top / "context.md").read_text(encoding="utf-8"))
os.environ["ORCH_PROJECT_DIR"] = str(m.ORCH_HOME)
check("the manual lane is refused in a folder that holds the lead's", m.private_manual_refusal())
os.environ["ORCH_PROJECT_DIR"] = proj
os.environ.update(ORCH_LEAD="local", ORCH_LEAD_PRIVATE="1")
check("…a private session itself is kept from none of it", not m.private_input_refusal([conv], proj))
del os.environ["ORCH_LEAD"], os.environ["ORCH_LEAD_PRIVATE"]

os.environ["ORCH_HOME"] = str(top / "home")             # the adapter's: a personal folder of its own
(top / "home").mkdir()
real_context = m.build_context


def broken(*args):
    args[2].write_text("half", encoding="utf-8")
    raise PermissionError(13, "no access", "CLAUDE.md")


m.build_context, home, m.ORCH_HOME = broken, m.ORCH_HOME, top / "home"
try:
    m.private_lead_files(proj)
    said = ""
except SystemExit as ex:
    said = str(ex)
except OSError:
    said = "OSError"
check("project rules that cannot be read: said as such, and nothing of the launch is left", "project's rules" in said and not (top / "home/lead").exists())
m.build_context, m.ORCH_HOME = real_context, home

a = load("local_lead_rev", plugin / "adapters/local")
released = []
a.unload_noted = lambda mark, why: released.append(mark["instance"]) or True
os.environ["ORCH_LAUNCH_RELEASE"] = json.dumps({"backend": "lmstudio", "url": "http://127.0.0.1:9", "model": "v/m",
                                                "instance": "inst-1", "context": 65536})
code = ("import pathlib, sys; sys.path.insert(0, sys.argv[1]); import _local_servers as S\n"
        "with S.RunLock(pathlib.Path(sys.argv[2])):\n    print('held', flush=True); sys.stdin.read()\n")
other = subprocess.Popen([sys.executable, "-c", code, str(plugin / "adapters"), str(top / "home/.local-run.lock")],
                         stdin=subprocess.PIPE, stdout=subprocess.PIPE)
other.stdout.readline()
rc = a.launch_release()
check("a session that ends beside another local run unloads nothing and notes the instance for the next one",
      rc == 75 and not released and list(a.read_notes()) == ["lmstudio inst-1"])
other.stdin.close()
other.wait()
check("…with no other run it unloads it", a.launch_release() == 0 and released == ["inst-1"])


def link(target, at):
    at.parent.mkdir(parents=True, exist_ok=True)
    if os.name == "nt":
        subprocess.run(["cmd", "/c", "mklink", "/J", str(at), str(target)], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    else:
        os.symlink(str(target), str(at))


kept = top / "elsewhere"
(kept / "docs").mkdir(parents=True)
(kept / "docs/a.txt").write_text("x")
old = time.time() - 40 * 86400
for p in (kept / "docs/a.txt", kept / "docs"):
    os.utime(str(p), (old, old))
config = top / "home/lead/local-x"
link(kept, config / "tmp")
os.environ["ORCH_LAUNCH_PID"] = "999999999"
tmp = a.lead_tmp(config, True)
check("a link in the place of the session's tmp folder is removed, never what it leads to",
      (kept / "docs/a.txt").is_file() and tmp.is_dir() and not a.linked(os.lstat(str(config / "tmp"))))
link(kept, config / "tmp/999999999x")
a.lead_tmp(config, True)
check("…and so is one inside it", (kept / "docs/a.txt").is_file() and not os.path.lexists(str(config / "tmp/999999999x")))
link(kept, top / "home/lead/launch/p")
a.prune_launches(top / "home/lead/launch/p/0000000000000000")
check("old folders behind a link in the place of a project's launch folder are kept", (kept / "docs/a.txt").is_file())
a.change_notes = lambda change: False
os.environ["ORCH_LAUNCH_PID"] = str(os.getpid())
check("a loaded instance that cannot be noted as the session's is told to the launch", a.hold_loaded("http://127.0.0.1:9", "v/m", "inst-1", 65536) is False)
EOF
n=0
while IFS= read -r line; do
  case "$line" in PASS$'\t'*) n=$((n+1)); ok "${line#PASS$'\t'}" ;; "[local]"*) ;; *) bad "${line#FAIL$'\t'}" ;; esac
done < "$T/lead-rev.out"
[[ $n -eq 12 ]] || bad "the in-process checks passed: $n of 12"
rm -rf "$T/lead-rev" "$T/lead-rev.out"; unset n line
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
