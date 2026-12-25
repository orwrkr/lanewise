echo "── newest models: a family runs the newest version the provider lists (fake codex catalog, fake DeepSeek /models)"
# Its own personal folder, with model lists on: the fake codex prints FAKE_CODEX_MODELS for `codex debug models`, and a
# fake DeepSeek server on localhost answers GET /models.
NDIR="$T/nm-home"; NH="$(native "$NDIR")"; NLOG="$(native "$T/nm.log")"; NPORT="$T/nm.port"
NANS="$(native "$T/nm.answers")"; NCAT="$T/nm-catalog.json"
mkdir -p "$NDIR"
printf 'DEEPSEEK_API_KEY=sk-fake-models\n' > "$NDIR/secrets.env"
: > "$T/nm.log"; : >> "$T/fake.log"         # counted below: present even when this section runs alone
cat > "$T/nm_server.py" <<'EOF' || die "cannot write the fake models server"
import json, os, sys, threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
port_file, answers_file, log_file = sys.argv[1:4]


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        if self.path == "/quit":
            self.send_response(200); self.end_headers(); self.wfile.write(b"bye")
            threading.Thread(target=self.server.shutdown, daemon=True).start()
            return
        key = self.headers.get("Authorization", "").replace("Bearer ", "", 1)
        with open(log_file, "a", encoding="utf-8") as f:
            f.write("%s %s\n" % (self.path, key))
        try:
            ids = json.load(open(answers_file, encoding="utf-8"))
        except (OSError, ValueError):
            ids = None
        if self.path != "/models" or key != "sk-fake-models" or ids is None:
            self.send_response(401); self.end_headers(); self.wfile.write(b'{"error":"invalid key"}')
            return
        body = json.dumps({"object": "list", "data": [{"id": i, "object": "model", "owned_by": "deepseek"} for i in ids]})
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.end_headers()
        self.wfile.write(body.encode("utf-8"))


server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
open(port_file, "w").write(str(server.server_address[1]))
timer = threading.Timer(900, lambda: os._exit(0)); timer.daemon = True; timer.start()   # never outlives a forgotten run
server.serve_forever()
EOF
rm -f "$NPORT"
$PY "$(native "$T/nm_server.py")" "$(native "$NPORT")" "$NANS" "$NLOG" >/dev/null 2>&1 &
NSRV=$!
for _ in $(seq 1 60); do [[ -s "$NPORT" ]] && break; sleep 0.25; done
[[ -s "$NPORT" ]] || bad "the fake models server did not start"
NURL="http://127.0.0.1:$(cat "$NPORT")/models"
nm() { ORCH_HOME="$NH" ORCH_MODEL_LISTS=on ORCH_DEEPSEEK_MODELS_URL="$NURL" FAKE_CODEX_MODELS="$(native "$NCAT")" \
       NO_PROXY=127.0.0.1 no_proxy=127.0.0.1 $ORCH "$@"; }
nm_catalog() {    # nm_catalog SLUG[:VISIBILITY][@EFFORT,…] … — the catalog `codex debug models` prints (as the real
  # one: visibility "list" or "hide", supported_reasoning_levels as [{effort, description}]); :absent leaves it out
  $PY - "$(native "$NCAT")" "$@" <<'EOF'
import json, sys
models = []
for i, s in enumerate(sys.argv[2:]):
    s, _, eff = s.partition("@")
    slug, _, vis = s.partition(":")
    m = {"slug": slug, "priority": i}
    if vis != "absent":
        m["visibility"] = vis or "list"
    if eff:
        m["supported_reasoning_levels"] = [{"effort": e, "description": e} for e in eff.split(",")]
    models.append(m)
json.dump({"models": models}, open(sys.argv[1], "w", encoding="utf-8"))
EOF
}
nm_ds() { printf '%s' "$1" > "$T/nm.answers"; }      # a JSON list of the ids DeepSeek's /models answers
nm_codex_reads() { grep -c "^ARGS: debug models" "$FAKE_LOG"; }
nm_ds_reads() { grep -c "^/models " "$T/nm.log"; }
nm_age() {        # nm_age LABEL SECONDS — the stored list of LABEL read (and last tried) that long ago
  $PY - "$NDIR/models.json" "$1" "$2" <<'EOF'
import datetime as dt, json, sys
path, label, secs = sys.argv[1], sys.argv[2], int(sys.argv[3])
data = json.load(open(path, encoding="utf-8"))
t = (dt.datetime.now().astimezone() - dt.timedelta(seconds=secs)).isoformat(timespec="seconds")
e = data["lists"][label]
for k in ("read_at", "tried_at", "error_at"):
    if e.get(k):
        e[k] = t
json.dump(data, open(path, "w", encoding="utf-8"))
EOF
}
nm_last_run() { $PY -c 'import json, sys; r = [json.loads(l) for l in open(sys.argv[1], encoding="utf-8") if l.strip()]; r = [x for x in r if x.get("kind") == "run"][-1]; print(r.get("model"), r.get("cost_usd"), r.get("price_from"), r.get("status"))' "$NDIR/usage.jsonl"; }
nm_exec_model() { grep "^ARGS: exec" "$FAKE_LOG" | tail -n 1 | sed -n 's/.* -m \([^ ]*\).*/\1/p'; }

# ── resolution: the highest version listed, numerically; only ids listed for the picker (visibility absent or "list")
nm_catalog gpt-6.2-sol gpt-6.9-sol gpt-6.10-sol gpt-7-sol:hide gpt-8-sol:none gpt-6.1-terra:absent gpt-6-luna \
  gpt-6.3-astra gpt-5.6-luna
nm_ds '["deepseek-flash", "deepseek-v4-pro", "deepseek-v4.1-pro", "deepseek-v4.1-pro-1214", "deepseek-v4-flash"]'
cx0=$(nm_codex_reads); ds0=$(nm_ds_reads)
out=$(nm registry models); rc=$?
expect_rc 0 $rc "registry models"
contains "$out" "  sol    gpt-6.10-sol" "sol: 6.10 is newer than 6.9 (numeric order); gpt-7-sol (hide) and gpt-8-sol (none) are not listed"
lacks "$out" "was gpt-6.2-sol" "registry models records nothing: the move is the next run's to say"
contains "$out" "terra  gpt-6.1-terra" "terra: the newest terra listed (an entry without visibility counts as listed)"
contains "$out" "deepseek-pro  deepseek-v4.1-pro" "deepseek-pro: the newest deepseek-v<N>-pro DeepSeek lists; the dated deepseek-v4.1-pro-1214 is no member"
contains "$out" "Codex — list from codex debug models, read " "the output says where the list came from and when"
contains "$out" "Moving by themselves: Claude's opus, sonnet, haiku and fable" "the moving aliases are named"
[[ $(nm_codex_reads) -eq $((cx0 + 1)) && $(nm_ds_reads) -eq $((ds0 + 1)) ]] && ok "each list read once" || bad "lists read $(nm_codex_reads)/$(nm_ds_reads) times"
contains "$(cat "$T/nm.log")" "/models sk-fake-models" "DeepSeek is asked with the profile's key"

# ── cache age: read at most once a day; --refresh reads now
out=$(nm registry models)
[[ $(nm_codex_reads) -eq $((cx0 + 1)) && $(nm_ds_reads) -eq $((ds0 + 1)) ]] && ok "a list less than a day old is not read again" || bad "read again within the day"
out=$(nm registry models --refresh)
[[ $(nm_codex_reads) -eq $((cx0 + 2)) && $(nm_ds_reads) -eq $((ds0 + 2)) ]] && ok "--refresh reads both lists now" || bad "--refresh did not read"
out=$(nm registry show 2>&1)
[[ $(nm_codex_reads) -eq $((cx0 + 2)) ]] && ok "registry show reads no list that is fresh" || bad "registry show read a fresh list"
contains "$out" "codex/sol-high      sol→gpt-6.10-sol" "registry show: a family slot shows the version it runs"
contains "$out" "model a→b: family a runs as its newest version b (codex: listed " "registry show: the brief says what a→b means and where the versions come from"
out=$(nm registry show --json)
contains "$out" '"resolved_model": "deepseek-v4.1-pro"' "registry show --json: resolved_model on a family slot"
nm_age codex $((2 * 86400))
nm registry show >/dev/null
[[ $(nm_codex_reads) -eq $((cx0 + 3)) ]] && ok "registry show reads a list a day old" || bad "registry show did not read a stale list"
out=$(nm registry models --dry-run 2>&1); expect_rc 2 $? "--dry-run is not for registry models"
out=$(nm registry show --refresh 2>&1); expect_rc 2 $? "--refresh belongs to registry models"

# ── orch run: the resolved version runs, and says the move once; registry show/models took no notice of it
out=$(nm status)
lacks "$out" "Newer models in use" "registry show and models record no move: status has none to show yet"
out=$(FAKE_CODEX=ok nm run codex --model sol "x"); rc=$?
expect_rc 0 $rc "run codex --model sol"
[[ $(nm_exec_model) == gpt-6.10-sol ]] && ok "the family runs as its newest version (-m gpt-6.10-sol)" || bad "ran $(nm_exec_model)"
contains "$out" "orch: Codex sol now runs gpt-6.10-sol (was gpt-6.2-sol): the newest version the provider lists" "registry show, then run: the run still says the family moved"
contains "$(nm_last_run)" "gpt-6.10-sol" "the usage log records the resolved version"
out=$(FAKE_CODEX=ok nm run codex --model sol "x")
lacks "$out" "now runs" "no notice when the version did not change since the last run"
contains "$(flat "$(nm status)")" "Newer models in use (orch registry models) Codex sol now gpt-6.10-sol (was gpt-6.2-sol)" "status shows a move a run recorded"
lacks "$(nm status)" "Newer models in use" "…once"
contains "$(nm registry models)" "sol    gpt-6.10-sol   was gpt-6.2-sol" "registry models shows the version the run replaced"
nm_catalog gpt-6.2-sol gpt-6.10-sol gpt-6.11-sol gpt-6.1-terra gpt-6-luna gpt-6.3-astra
nm_age codex $((2 * 86400))
cx1=$(nm_codex_reads)
out=$(FAKE_CODEX=ok nm run codex --model sol "x"); rc=$?
expect_rc 0 $rc "run after a newer Sol appeared"
[[ $(nm_codex_reads) -eq $((cx1 + 1)) ]] && ok "orch run reads a list a day old first" || bad "orch run did not read the stale list"
contains "$out" "orch: Codex sol now runs gpt-6.11-sol (was gpt-6.10-sol): the newest version the provider lists" "orch run says once that the family moved"
[[ $(nm_exec_model) == gpt-6.11-sol ]] && ok "…and runs the new version" || bad "ran $(nm_exec_model)"
out=$(FAKE_CODEX=ok nm run codex --model sol "x")
lacks "$out" "now runs" "…and only once"
contains "$(flat "$(nm status)")" "Codex sol now gpt-6.11-sol (was gpt-6.10-sol)" "status shows the move once too"
out=$(FAKE_CODEX=ok nm run codex --model gpt-6.2-sol "x"); rc=$?
expect_rc 0 $rc "a pinned version runs"
[[ $(nm_exec_model) == gpt-6.2-sol ]] && ok "a full id is a pin: it passes unchanged" || bad "pinned run ran $(nm_exec_model)"

# ── the provider's own name for a family passes through
nm_catalog gpt-6.11-sol terra gpt-6.1-terra gpt-6-luna gpt-6.3-astra
out=$(nm registry models --refresh)
contains "$out" "terra  terra          the provider's own name" "a family name the provider lists itself is passed through"
out=$(FAKE_CODEX=ok nm run codex --model terra "x")
[[ $(nm_exec_model) == terra ]] && ok "…and run as is" || bad "ran $(nm_exec_model)"

# ── a failed read keeps the cached list, and is retried only an hour later
rm -f "$NCAT"
nm_age codex $((2 * 86400))
cx2=$(nm_codex_reads)
out=$(FAKE_CODEX=ok nm run codex --model sol "x"); rc=$?
expect_rc 0 $rc "a run whose list read fails"
[[ $(nm_exec_model) == gpt-6.11-sol ]] && ok "a failed read: the family resolves from the cached list" || bad "ran $(nm_exec_model)"
out=$(FAKE_CODEX=ok nm run codex --model sol "x")
[[ $(nm_codex_reads) -eq $((cx2 + 1)) ]] && ok "a failed read is not retried at once" || bad "retried $(( $(nm_codex_reads) - cx2 )) times"
contains "$(nm registry models)" "the last read failed: codex debug models failed (exit 1)" "registry models names the failed read"

# ── hooks and the status line never read a list
nm_age codex $((2 * 86400))
cx3=$(nm_codex_reads)
echo '{}' | nm hook session-start >/dev/null
echo '{}' | nm hook user-prompt >/dev/null
echo '{}' | nm statusline >/dev/null
[[ $(nm_codex_reads) -eq $cx3 ]] && ok "hooks and the status line read no model list" || bad "a hook read a model list"

# ── no list at all: the newest version this plugin knows, said to be unchecked
NE="$(native "$T/nm-empty")"; mkdir -p "$T/nm-empty"
out=$(ORCH_HOME="$NE" ORCH_MODEL_LISTS=on ORCH_DEEPSEEK_MODELS_URL="$NURL" FAKE_CODEX_MODELS="$(native "$T/no-such-catalog.json")" $ORCH registry models)
contains "$out" "sol    gpt-6.2-sol    unchecked" "no list: a family is the newest version the plugin knows, unchecked"
contains "$out" "no list (no DeepSeek key (DEEPSEEK_API_KEY))" "…and says why there is none"
out=$(ORCH_HOME="$NE" ORCH_MODEL_LISTS=on FAKE_CODEX_MODELS="$(native "$T/no-such-catalog.json")" FAKE_CODEX=ok $ORCH run codex --model astra "x")
contains "$out" "orch: Codex astra → gpt-6.3-astra, unchecked: no model list from Codex: codex debug models failed" "orch run says a resolution is unchecked"
out=$(ORCH_HOME="$NE" $ORCH registry models)
contains "$out" "no list (model lists are off: ORCH_MODEL_LISTS)" "ORCH_MODEL_LISTS=off: no list is read, and it says so"
# a list stored before is not used either: the families run the versions the plugin knows, marked unchecked
cxo=$(nm_codex_reads)
out=$(ORCH_HOME="$NH" ORCH_MODEL_LISTS=off $ORCH registry models --refresh)
contains "$out" "sol    gpt-6.2-sol    unchecked" "ORCH_MODEL_LISTS=off: a stored list is ignored too"
out=$(ORCH_HOME="$NH" ORCH_MODEL_LISTS=off FAKE_CODEX=ok $ORCH run codex --model sol "x")
[[ $(nm_exec_model) == gpt-6.2-sol ]] && ok "…a run of sol runs the known gpt-6.2-sol" || bad "ran $(nm_exec_model)"
contains "$out" "orch: Codex sol → gpt-6.2-sol, unchecked: model lists are off (ORCH_MODEL_LISTS)" "…and says it is unchecked"
[[ $(nm_codex_reads) -eq $cxo ]] && ok "…and reads no list" || bad "a list was read with lists off"
out=$(FAKE_CODEX=ok nm run codex --model sol "x")
[[ $(nm_exec_model) == gpt-6.11-sol ]] && ok "lists on again: sol runs the stored list's gpt-6.11-sol" || bad "ran $(nm_exec_model)"
lacks "$out" "now runs" "…without a notice: the run with lists off recorded nothing"
# a private session reads and uses no list either, and says that is why
out=$(ORCH_HOME="$NH" ORCH_MODEL_LISTS=on ORCH_LEAD=local@lead ORCH_LEAD_PRIVATE=1 $ORCH registry models 2>&1)
contains "$out" "no list (this session is private: orch launch local)" "registry models in a private session names it as the reason"
lacks "$out" "ORCH_MODEL_LISTS" "…not ORCH_MODEL_LISTS"

# ── DeepSeek's list goes only where runs send the key, from an https address (http only on loopback)
NN="$(native "$T/nm-endpoint")"; mkdir -p "$T/nm-endpoint"
printf 'DEEPSEEK_API_KEY=sk-fake-models\n' > "$T/nm-endpoint/secrets.env"
dsn=$(nm_ds_reads)
out=$(ORCH_HOME="$NN" ORCH_MODEL_LISTS=on ORCH_DEEPSEEK_BASE_URL=https://gateway.invalid/anthropic $ORCH registry models)
contains "$out" "no list (runs go to another endpoint (ORCH_DEEPSEEK_BASE_URL)" "runs on another endpoint: DeepSeek's list is not read"
contains "$out" "deepseek-pro  deepseek-v4-pro  unchecked" "…and the family stays on its known version, unchecked"
out=$(ORCH_HOME="$NN" ORCH_MODEL_LISTS=on ORCH_DEEPSEEK_MODELS_URL=http://models.invalid/models $ORCH registry models)
contains "$out" "ORCH_DEEPSEEK_MODELS_URL must be an https address (http only for a loopback one)" "a plain-http list address off loopback is refused"
out=$(ORCH_HOME="$NN" ORCH_MODEL_LISTS=on ORCH_DEEPSEEK_MODELS_URL=https:// $ORCH registry models)
contains "$out" "ORCH_DEEPSEEK_MODELS_URL must be an https address (http only for a loopback one)" "an https list address without a host is refused too"
[[ $(nm_ds_reads) -eq $dsn ]] && ok "…neither sends a request" || bad "a withheld list was read"
out=$(ORCH_HOME="$NN" ORCH_MODEL_LISTS=on ORCH_DEEPSEEK_BASE_URL=https://gateway.invalid/anthropic ORCH_DEEPSEEK_MODELS_URL="$NURL" NO_PROXY=127.0.0.1 no_proxy=127.0.0.1 $ORCH registry models)
contains "$out" "deepseek-pro  deepseek-v4.1-pro" "another endpoint with its own ORCH_DEEPSEEK_MODELS_URL: that list is read"

# ── quota keys: a version's block holds when a family resolves to it; a family's block holds for every version
nm_catalog gpt-6.11-sol gpt-6.2-sol gpt-6.1-terra gpt-6-luna gpt-6.3-astra
nm registry models --refresh >/dev/null
nm quota set codex/gpt-6.11-sol exhausted >/dev/null
out=$(FAKE_CODEX=ok nm run codex --model sol "x"); rc=$?
expect_rc 75 $rc "a block on codex/gpt-6.11-sol stops a run of sol, which resolves to it"
contains "$out" "QUOTA_EXHAUSTED codex/gpt-6.11-sol" "…named by the version"
out=$(nm quota check codex/sol); expect_rc 75 $? "quota check codex/sol sees the block on the version it resolves to"
out=$(FAKE_CODEX=ok nm run codex --model gpt-6.2-sol "x"); expect_rc 0 $? "another Sol version is not blocked by it"
nm quota clear codex/gpt-6.11-sol >/dev/null
nm quota set codex/sol exhausted >/dev/null
out=$(FAKE_CODEX=ok nm run codex --model gpt-6.2-sol "x"); rc=$?
expect_rc 75 $rc "a block on the family codex/sol stops a pinned Sol version too"
out=$(nm quota check codex/gpt-6.11-sol); expect_rc 75 $? "quota check of a version sees its family's block"
out=$(FAKE_CODEX=ok nm run codex --model terra "x"); expect_rc 0 $? "…and no other family"
nm quota clear codex/sol >/dev/null
nm quota set deepseek/deepseek-v4-pro exhausted >/dev/null
out=$(nm quota check deepseek/deepseek-flash); expect_rc 0 $? "a block on one DeepSeek Pro version leaves Flash"
# a [variant] is blocked by the version and the family without it
out=$(nm quota check "deepseek/deepseek-v4-pro[1m]"); expect_rc 75 $? "a block on deepseek/deepseek-v4-pro stops deepseek-v4-pro[1m]"
out=$(FAKE_CLAUDE=ok nm run deepseek --model "deepseek-v4-pro[1m]" "x"); expect_rc 75 $? "…a run of it too"
nm quota clear deepseek/deepseek-v4-pro >/dev/null
nm quota set codex/sol exhausted >/dev/null
out=$(nm quota check "codex/gpt-6.2-sol[1m]"); expect_rc 75 $? "a block on the family codex/sol stops gpt-6.2-sol[1m]"
nm quota clear codex/sol >/dev/null
# the worst restriction along the chain: a low on the family does not hide the provider's exhaustion
nm quota set codex/sol low >/dev/null; nm quota set codex exhausted >/dev/null
out=$(nm quota check codex/gpt-6.11-sol); rc=$?
expect_rc 75 $rc "codex/sol low and codex exhausted: a Sol version is unavailable"
contains "$out" "UNAVAILABLE — codex " "…named by the exhausted key"
nm quota clear codex/sol >/dev/null; nm quota clear codex >/dev/null
# quota check of a family resolves it under the profile this project is bound to
nm profile set codex alt >/dev/null; nm profile use codex alt >/dev/null
nm_catalog gpt-6.12-sol gpt-6.11-sol gpt-6.1-terra gpt-6-luna gpt-6.3-astra
nm registry models --refresh >/dev/null             # codex@alt's list has gpt-6.12-sol; codex's still ends at 6.11
nm quota set codex/gpt-6.12-sol exhausted >/dev/null
out=$(nm quota check codex/sol); rc=$?
expect_rc 75 $rc "quota check codex/sol: sol resolves under the bound profile codex@alt, to the blocked gpt-6.12-sol"
nm quota clear codex/gpt-6.12-sol >/dev/null
nm profile use codex inherit >/dev/null; nm profile rm codex alt --force >/dev/null
nm_catalog gpt-6.11-sol gpt-6.2-sol gpt-6.1-terra gpt-6-luna gpt-6.3-astra

# ── profiles: a family in `models` allows its versions; versions there take the newest of them a family slot asks for
nm profile set codex fam --models sol >/dev/null
out=$(FAKE_CODEX=ok nm run codex --profile fam --model gpt-6.2-sol "x"); expect_rc 0 $? "profile models: sol allows gpt-6.2-sol"
nm profile set codex pin --models gpt-6.1-sol,gpt-6.2-sol >/dev/null
out=$(FAKE_CODEX=ok nm run codex --profile pin --model sol "x"); rc=$?
expect_rc 0 $rc "profile models [gpt-6.1-sol, gpt-6.2-sol] and the family sol (newest gpt-6.11-sol): runs"
[[ $(nm_exec_model) == gpt-6.2-sol ]] && ok "…the newest version the profile allows (-m gpt-6.2-sol)" || bad "ran $(nm_exec_model)"
contains "$out" "→ gpt-6.2-sol, not the newest gpt-6.11-sol: the profile does not allow gpt-6.11-sol" "…and says why it is not the newest"
nm profile set codex other --models gpt-6.1-terra >/dev/null
out=$(FAKE_CODEX=ok nm run codex --profile other --model sol "x"); rc=$?
expect_rc 75 $rc "a profile that allows no Sol version refuses sol"
contains "$out" "not allowed (allowed: gpt-6.1-terra)" "…naming the versions it allows"
nm profile set codex oldpin --models gpt-6.9-sol >/dev/null
out=$(FAKE_CODEX=ok nm run codex --profile oldpin --model sol "x"); rc=$?
expect_rc 0 $rc "profile models [gpt-6.9-sol] (none of them listed) and the family sol: runs"
[[ $(nm_exec_model) == gpt-6.9-sol ]] && ok "…the newest version the profile names (-m gpt-6.9-sol)" || bad "ran $(nm_exec_model)"
contains "$out" "→ gpt-6.9-sol, not the newest gpt-6.11-sol: the profile does not allow gpt-6.11-sol" "…and says why it is not the newest"
nm profile rm codex oldpin --force >/dev/null
# quota check resolves a family as the run does: under the bound profile, with the versions its `models` allow
nm profile use codex pin >/dev/null
nm registry models --refresh >/dev/null             # codex@pin's list: gpt-6.11-sol, gpt-6.2-sol
nm quota set codex/gpt-6.2-sol exhausted >/dev/null
out=$(FAKE_CODEX=ok nm run codex --model sol "x"); expect_rc 75 $? "profile pin: a run of sol resolves to the allowed gpt-6.2-sol, which is blocked"
out=$(nm quota check codex/sol); expect_rc 75 $? "…and quota check codex/sol says so too (the profile's models, not the newest gpt-6.11-sol)"
out=$(nm quota check codex@pin/sol); expect_rc 75 $? "…as does quota check codex@pin/sol"
nm quota clear codex/gpt-6.2-sol >/dev/null
nm quota set codex/gpt-6.11-sol exhausted >/dev/null
out=$(FAKE_CODEX=ok nm run codex --model sol "x"); expect_rc 0 $? "profile pin: a block on gpt-6.11-sol does not stop a run of sol"
out=$(nm quota check codex/sol); expect_rc 0 $? "…and quota check codex/sol says it is available"
nm quota clear codex/gpt-6.11-sol >/dev/null
nm profile use codex inherit >/dev/null

# ── effort: a family runs its newest version that supports the effort asked for, and says so
nm_catalog gpt-6.11-sol@low,medium,high gpt-6.10-sol@low,medium,high,xhigh gpt-6.2-sol gpt-6.1-terra gpt-6-luna gpt-6.3-astra
nm registry models --refresh >/dev/null
out=$(FAKE_CODEX=ok nm run codex --model sol --effort xhigh "x")
[[ $(nm_exec_model) == gpt-6.10-sol ]] && ok "effort xhigh: the newest Sol that supports it (gpt-6.10-sol)" || bad "ran $(nm_exec_model)"
contains "$out" "orch: Codex sol → gpt-6.10-sol, not the newest gpt-6.11-sol: gpt-6.11-sol does not support effort xhigh" "…and the run says why"
out=$(FAKE_CODEX=ok nm run codex --model sol --effort high "x")
[[ $(nm_exec_model) == gpt-6.11-sol ]] && ok "effort high: the newest Sol" || bad "ran $(nm_exec_model)"
lacks "$out" "not the newest" "…without a note"
out=$(nm registry show 2>&1)
contains "$out" "codex/sol-xhigh *sol→gpt-6.10-sol" "registry show: the xhigh slot shows the version that supports xhigh"
contains "$out" "codex/sol-high *sol→gpt-6.11-sol" "…the high slot the newest"
# a profile's max_effort lowers the slot's effort, in registry show as in the run
nm profile set codex capped --max-effort high >/dev/null; nm profile use codex capped >/dev/null
nm registry models --refresh >/dev/null
out=$(nm registry show 2>&1)
contains "$out" "codex/sol-xhigh *sol→gpt-6.11-sol" "registry show: max_effort high runs the xhigh slot at high, so the newest Sol"
out=$(FAKE_CODEX=ok nm run codex --model sol --effort xhigh "x")
[[ $(nm_exec_model) == gpt-6.11-sol ]] && ok "…as the run does" || bad "ran $(nm_exec_model)"
nm profile use codex inherit >/dev/null; nm profile rm codex capped --force >/dev/null
# quota check names no effort: it resolves the family at the newest allowed version, not a slot's own effort
nm quota set codex/gpt-6.11-sol exhausted >/dev/null
out=$(FAKE_CODEX=ok nm run codex --model sol --effort xhigh "x"); expect_rc 0 $? "a block on gpt-6.11-sol does not stop the xhigh run, which resolves to gpt-6.10-sol"
out=$(nm quota check codex/sol); expect_rc 75 $? "quota check codex/sol (no effort) resolves at the newest gpt-6.11-sol, which is blocked"
nm quota clear codex/gpt-6.11-sol >/dev/null

# ── a list without a member of the family: "not listed", a warning, not "no model list"
nm_catalog gpt-6.11-sol gpt-6.2-sol gpt-6.1-terra gpt-6-luna
out=$(nm registry models --refresh)
contains "$out" "astra  gpt-6.3-astra  not listed: Codex lists no astra model, unchecked" "registry models: a family the list lacks is 'not listed'"
contains "$out" "warning: the list has no astra model" "…with a warning"
out=$(FAKE_CODEX=ok nm run codex --model astra "x")
contains "$out" "orch: warning: Codex lists no astra model: Codex astra → gpt-6.3-astra, the newest this plugin knows, unchecked" "orch run warns, and does not say there is no list"
lacks "$out" "no model list" "…not 'no model list'"
nm_catalog gpt-6.11-sol gpt-6.2-sol gpt-6.1-terra gpt-6-luna gpt-6.3-astra
nm registry models --refresh >/dev/null

# ── the list read gets the environment a run of the profile gets: no lead, operator or other profiles' keys
printf 'NM_CX_KEY=sk-cx-profile\n' >> "$NDIR/secrets.env"
nm profile set codex keyed --key NM_CX_KEY >/dev/null; nm profile set deepseek other --key NM_OTHER_KEY >/dev/null
nm profile use codex keyed >/dev/null
NENV="$(native "$T/nm-env.json")"; rm -f "$T/nm-env.json"
FAKE_CODEX_MODELS_ENV="$NENV" ORCH_LEAD_ENV=NM_LEAD_TOKEN NM_LEAD_TOKEN=sk-lead OPENAI_API_KEY=sk-openai CODEX_API_KEY=sk-env \
  ANTHROPIC_API_KEY=sk-ant ANTHROPIC_AUTH_TOKEN=sk-ant-token NM_OTHER_KEY=sk-other NM_CX_KEY=sk-cx-env CLAUDE_CODE_X=1 \
  nm registry models --refresh >/dev/null
envck=$($PY - "$NENV" <<'EOF'
import json, sys
e = json.load(open(sys.argv[1], encoding="utf-8"))
leaked = [k for k in ("NM_LEAD_TOKEN", "OPENAI_API_KEY", "ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "NM_OTHER_KEY", "NM_CX_KEY",
                      "CLAUDE_CODE_X") if k in e]
print("ENV-OK" if not leaked and e.get("CODEX_API_KEY") == "sk-cx-env" else "ENV-BAD %r %r" % (leaked, e.get("CODEX_API_KEY")))
EOF
)
contains "$envck" "ENV-OK" "codex debug models: the profile's key as CODEX_API_KEY, as a run gets it; no lead, operator or other key"
rm -f "$T/nm-env.json"
FAKE_CODEX_MODELS_ENV="$NENV" nm registry models --refresh >/dev/null
envck=$($PY -c 'import json, sys; print(json.load(open(sys.argv[1], encoding="utf-8")).get("CODEX_API_KEY"))' "$NENV")
[[ $envck == sk-cx-profile ]] && ok "…the profile's key from secrets.env" || bad "CODEX_API_KEY=$envck"
nm profile use codex inherit >/dev/null
rm -f "$T/nm-env.json"
FAKE_CODEX_MODELS_ENV="$NENV" CODEX_API_KEY=sk-env OPENAI_API_KEY=sk-openai nm registry models --refresh >/dev/null
envck=$($PY -c 'import json, sys; e = json.load(open(sys.argv[1], encoding="utf-8")); print(e.get("CODEX_API_KEY"), e.get("OPENAI_API_KEY"))' "$NENV")
[[ $envck == "None None" ]] && ok "the built-in profile: no operator CODEX_API_KEY or OPENAI_API_KEY reaches the list read" || bad "env: $envck"
nm profile rm codex keyed --force >/dev/null; nm profile rm deepseek other --force >/dev/null

# ── an off or unreadable profile: no list read, no key sent; the output says why
nm profile use codex off >/dev/null
cxp=$(nm_codex_reads)
out=$(nm registry models --refresh)
contains "$out" "Codex — off here" "a provider whose profile is off: registry models says so"
[[ $(nm_codex_reads) -eq $cxp ]] && ok "…and reads no list for it" || bad "read a list for an off profile"
nm quota set codex/gpt-6.11-sol exhausted >/dev/null
out=$(nm quota check codex/sol); expect_rc 0 $? "an off profile: quota check codex/sol uses the version this plugin knows, not a stored list"
nm quota clear codex/gpt-6.11-sol >/dev/null
nm profile use codex inherit >/dev/null
cp "$NDIR/profiles.json" "$T/nm-profiles.bak"
printf '{not json' > "$NDIR/profiles.json"
cxp=$(nm_codex_reads); dsp=$(nm_ds_reads)
out=$(nm registry models --refresh 2>&1)
contains "$out" "Codex — PROFILE_ERROR: " "unreadable profiles: registry models shows the profile error"
contains "$out" "DeepSeek — PROFILE_ERROR: " "…for each provider"
out=$(nm registry show 2>&1)
contains "$out" "codex: PROFILE_ERROR" "…registry show too"
[[ $(nm_codex_reads) -eq $cxp && $(nm_ds_reads) -eq $dsp ]] && ok "…no list is read and no key sent" || bad "a list was read with profiles unreadable"
nm quota set codex/gpt-6.11-sol exhausted >/dev/null
out=$(nm quota check codex/sol); expect_rc 0 $? "unreadable profiles: quota check codex/sol uses the version this plugin knows, not a stored list"
nm quota set codex/sol exhausted >/dev/null
out=$(nm quota check codex/sol); expect_rc 75 $? "…and still sees a block on the family itself"
nm quota clear codex/sol >/dev/null; nm quota clear codex/gpt-6.11-sol >/dev/null
cp "$T/nm-profiles.bak" "$NDIR/profiles.json"

# ── the list read's timeout stops codex's whole process tree
hang_out=$($PY - "$(native "$PLUGIN/bin/orch")" "$NH" "$(native "$T/nm-hang")" <<'EOF'
import importlib.machinery, importlib.util, os, subprocess, sys, time
os.environ["ORCH_HOME"] = sys.argv[2]
os.environ["FAKE_CODEX_MODELS_HANG"] = sys.argv[3]
loader = importlib.machinery.SourceFileLoader("nm_orch", sys.argv[1])
m = importlib.util.module_from_spec(importlib.util.spec_from_loader("nm_orch", loader)); loader.exec_module(m)
m.MODEL_LIST_TIMEOUT = 4
# independent of how fast processes start: the 4 s count only once codex's child runs (it writes NAME.started); a
# slow machine gets up to two minutes for that
seen, real_wait = [], subprocess.Popen.wait
def wait(self, timeout=None):
    if timeout is not None and not seen:
        bound = time.time() + 120
        while not os.path.exists(sys.argv[3] + ".started") and time.time() < bound:
            time.sleep(0.05)
        seen.append(time.time())
    return real_wait(self, timeout)
subprocess.Popen.wait = wait
try:
    m.codex_model_list(m.Profile("codex", "default", {}, "built-in", False), os.getcwd())
    print("HANG-BAD no error")
except m.ModelListError as ex:
    took = time.time() - seen[0]
    time.sleep(max(0.0, seen[0] + 13 - time.time()))      # the child would write its file 10 s after it started
    started, late = os.path.exists(sys.argv[3] + ".started"), os.path.exists(sys.argv[3])
    print("HANG-OK" if "did not answer within 4 s" in str(ex) and took < 9.5 and started and not late
          else "HANG-BAD %r %.1f started=%s late=%s" % (str(ex), took, started, late))
EOF
)
contains "$hang_out" "HANG-OK" "a codex debug models that hangs: stopped at the timeout with the child it started"

# ── prices: a version not priced yet borrows its family's newest priced version, never $0 or the default
price_out=$($PY - "$(native "$PLUGIN/bin/orch")" "$NH" <<'EOF'
import importlib.machinery, importlib.util, os, sys
os.environ["ORCH_HOME"] = sys.argv[2]
loader = importlib.machinery.SourceFileLoader("nm_orch", sys.argv[1])
m = importlib.util.module_from_spec(importlib.util.spec_from_loader("nm_orch", loader)); loader.exec_module(m)
own = m.price_for("gpt-6.2-sol", "codex")
assert m.price_for("gpt-6.11-sol", "codex") == own, m.price_for("gpt-6.11-sol", "codex")
assert m.price_assumed_from("gpt-6.11-sol", "codex") == "gpt-6.2-sol"
assert m.price_assumed_from("gpt-6.2-sol", "codex") is None
assert m.price_assumed_from("gpt-6.2-sol-20261201", "codex") is None       # a dated id keeps its own price
assert m.price_for("deepseek-v4.1-pro", "deepseek") == m.price_for("deepseek-v4-pro", "deepseek")
assert m.price_assumed_from("deepseek-v4.1-pro[1m]", "deepseek") == "deepseek-v4-pro"
assert m.price_assumed_from("deepseek-v4.1-pro-1214", "deepseek") is None   # a dated id is no family member
assert m.price_for("no-such-model", "deepseek")["input"] == 3.0          # no family: the default, as before
assert m.usage_cost({"input_tokens": 1000000, "output_tokens": 0}, "codex", "gpt-6.11-sol") == own["input"] > 0
# a family's own name (the provider's moving alias) gets its family's newest price, not the default's
assert m.price_entry("terra", "codex") == m.price_entry("gpt-6.1-terra", "codex")
assert m.price_assumed_from("terra", "codex") == "gpt-6.1-terra"
assert m.price_entry("deepseek-pro", "deepseek") == m.price_entry("deepseek-v4-pro", "deepseek")
assert m.price_assumed_from("deepseek-pro", "deepseek") == "deepseek-v4-pro"
# a newer major version: each rate the higher of the family's newest price and the default
v5, v4, dflt = m.price_entry("deepseek-v5-pro", "deepseek"), m.price_entry("deepseek-v4-pro", "deepseek"), m.load_prices()["default"]
assert v5["input"] == max(v4["input"], dflt["input"]) and v5["output"] == max(v4["output"], dflt["output"]), v5
assert m.price_assumed_from("deepseek-v5-pro", "deepseek") == "deepseek-v4-pro or the default rate, the higher"
# …without the family's off-peak discount once a rate is the default's: off-peak, the default's figures still
import datetime as dt
sat, peak = dt.datetime(2026, 12, 26, 12, tzinfo=dt.timezone.utc), dt.datetime(2026, 12, 28, 2, tzinfo=dt.timezone.utc)
for when in (sat, peak):
    got, want = m.price_for("deepseek-v5-pro", "deepseek", when), m.price_for("no-such-model", "deepseek", when)
    assert (got["input"], got["output"]) == (want["input"], want["output"]) == (dflt["input"], dflt["output"]), (when, got)
assert "off_peak_multiplier" not in v5, v5
assert m.price_for("deepseek-v4.1-pro", "deepseek", sat)["input"] == v4["input"] * v4["off_peak_multiplier"]   # same major: its discount
# made-up price lists: the order exact → family → prefix (at a boundary) → default; only active entries lend
import datetime as dt
from unittest import mock
table = {"default": {"input": 3.0, "cache_read": 0.3, "output": 15.0},
         "usd_per_1m_tokens": {"gpt-6.1": {"input": 7.0, "cache_read": 0.7, "output": 35.0},
                               "gpt-6.2-sol": {"input": 2.0, "cache_read": 0.1, "output": 10.0},
                               "gpt-5.6-sol": {"input": 4.0, "cache_read": 0.4, "output": 20.0},
                               "gpt-6.3-astra": {"input": 8.0, "cache_read": 0.4, "output": 40.0},
                               "gpt-6-luna": [{"from": "2026-01-01", "to": "2026-02-01", "input": 0.5, "output": 1.0}],
                               "gpt-5-luna": {"input": 0.2, "cache_read": 0.02, "output": 1.0}}}
when = dt.datetime(2026, 12, 1, tzinfo=dt.timezone.utc)
with mock.patch.object(m, "load_prices", return_value=table):
    def look(model):
        return m.price_lookup(model, "codex", when)
    assert look("gpt-6.10-sol") == (table["usd_per_1m_tokens"]["gpt-6.2-sol"], "gpt-6.2-sol")   # family before prefix
    assert look("gpt-6.1-codex")[0]["input"] == 7.0                       # a prefix at a boundary
    assert look("gpt-6.10-codex") == (table["default"], None)             # gpt-6.1 does not prefix gpt-6.10-…
    assert m.price_prefix("gpt-6.1-sol", "gpt-6.1") and not m.price_prefix("gpt-6.10-sol", "gpt-6.1")
    assert look("gpt-5.9-sol") == (table["usd_per_1m_tokens"]["gpt-5.6-sol"], "gpt-5.6-sol")   # the same major only
    r, src = look("gpt-7-sol")                                            # newer major: the higher of the two
    assert (r["input"], r["output"], src) == (3.0, 15.0, "gpt-6.2-sol or the default rate, the higher"), (r, src)
    r, src = look("gpt-7-astra")
    assert (r["input"], r["output"]) == (8.0, 40.0), r                    # the family's price is the higher there
    assert look("gpt-4-sol") == (table["default"], None)                  # an older major borrows nothing
    r, src = look("gpt-6.5-luna")                                         # gpt-6-luna's entry ended: not lent
    assert (r["input"], src) == (3.0, "gpt-5-luna or the default rate, the higher"), (r, src)
    r, src = look("luna")          # the family's own name is its newest version known: gpt-6, a newer major than gpt-5
    assert (r["input"], src) == (3.0, "gpt-5-luna or the default rate, the higher"), (r, src)
    assert look("sol") == (table["usd_per_1m_tokens"]["gpt-6.2-sol"], "gpt-6.2-sol")
    assert all(m.price_for(x, "codex", when)["input"] > 0 for x in ("gpt-6.10-sol", "gpt-7-sol", "gpt-6.5-luna", "gpt-4-sol"))
print("PRICES-OK")
EOF
)
contains "$price_out" "PRICES-OK" "prices: a newer version is priced like its family's newest priced one"
out=$(FAKE_CLAUDE=ok nm run deepseek --model deepseek-pro "x"); rc=$?
expect_rc 0 $rc "run deepseek --model deepseek-pro"
check 'a[a.index("--model") + 1] == "deepseek-v4.1-pro" and r["no_vision"]' "deepseek-pro runs as deepseek-v4.1-pro, told it cannot see images"
contains "$out" "price assumed from deepseek-v4-pro" "the run's estimate says its price is assumed"
run_rec=$(nm_last_run)
$PY -c 'import sys; m, cost, src, st = sys.argv[1].split(" "); sys.exit(0 if m == "deepseek-v4.1-pro" and float(cost) > 0 and src == "deepseek-v4-pro" else 1)' "$run_rec" \
  && ok "the usage log: the resolved version, a cost above zero, and the id its price came from" || bad "ledger: $run_rec"
# every DeepSeek Pro id, dated or preview, is told it cannot see images
out=$(FAKE_CLAUDE=ok nm run deepseek --model deepseek-v4.1-pro-1214 "x"); rc=$?
expect_rc 0 $rc "a dated DeepSeek Pro id runs as pinned"
check 'a[a.index("--model") + 1] == "deepseek-v4.1-pro-1214" and r["no_vision"] and not r["pdf_pages"]' "…and is told it cannot see images"
out=$(FAKE_CLAUDE=ok nm run deepseek --model deepseek-v4.1-pro-preview "x"); rc=$?
expect_rc 0 $rc "a preview DeepSeek Pro id runs as pinned"
check 'a[a.index("--model") + 1] == "deepseek-v4.1-pro-preview" and r["no_vision"] and not r["pdf_pages"]' "…and is told it cannot see images"
out=$(FAKE_CLAUDE=ok nm run deepseek --model deepseek-v4.1-pro-2026-12-14 "x")
check 'a[a.index("--model") + 1] == "deepseek-v4.1-pro-2026-12-14" and r["no_vision"]' "a date with dashes: told it cannot see images too"
# a list withheld from the profile (runs go to another endpoint) is not used from storage either: launch and quota check
# take the version this plugin knows; a run records nothing, so the next run with the list says no move
nmw() { ORCH_HOME="$NH" ORCH_MODEL_LISTS=on ORCH_DEEPSEEK_BASE_URL=https://gateway.invalid/anthropic $ORCH "$@"; }
out=$(nm launch deepseek --model deepseek-pro --dry-run 2>&1)
contains "$out" "Command: .*--model deepseek-v4.1-pro" "launch deepseek --model deepseek-pro: the stored list's newest"
out=$(nmw launch deepseek --model deepseek-pro --dry-run 2>&1)
contains "$out" "Command: .*--model deepseek-v4-pro" "…runs on another endpoint: the version this plugin knows, not the stored list's"
nm quota set deepseek/deepseek-v4-pro exhausted >/dev/null
out=$(nm quota check deepseek/deepseek-pro); expect_rc 0 $? "quota check deepseek/deepseek-pro: the stored list's deepseek-v4.1-pro is not blocked"
out=$(nmw quota check deepseek/deepseek-pro); expect_rc 75 $? "…on another endpoint it is deepseek-v4-pro, which is"
nm quota clear deepseek/deepseek-v4-pro >/dev/null
out=$(FAKE_CLAUDE=ok nmw run deepseek --model deepseek-pro "x"); rc=$?
expect_rc 0 $rc "run deepseek-pro on another endpoint"
check 'a[a.index("--model") + 1] == "deepseek-v4-pro"' "…runs the known deepseek-v4-pro"
out=$(FAKE_CLAUDE=ok nm run deepseek --model deepseek-pro "x")
check 'a[a.index("--model") + 1] == "deepseek-v4.1-pro"' "back on DeepSeek: the list's deepseek-v4.1-pro"
lacks "$out" "now runs" "…without a notice: the run with the list withheld recorded nothing"

# ── a [variant] and a profile's versions: the variant once, the pin's own when the slot has none
var_out=$($PY - "$(native "$PLUGIN/bin/orch")" "$NH" <<'EOF'
import importlib.machinery, importlib.util, os, sys
os.environ["ORCH_HOME"] = sys.argv[2]
os.environ["ORCH_MODEL_LISTS"] = "on"
loader = importlib.machinery.SourceFileLoader("nm_orch", sys.argv[1])
m = importlib.util.module_from_spec(importlib.util.spec_from_loader("nm_orch", loader)); loader.exec_module(m)
entry = {"models": ["deepseek-v4.1-pro", "deepseek-v4-pro"]}
def run(slot, allow):
    return m.resolve_model("deepseek", "deepseek", slot, entry=entry, allow=allow)["model"]
cases = [("deepseek-pro[1m]", ["deepseek-v4-pro[1m]"], "deepseek-v4-pro[1m]"),   # a variant pin under its slot: once
         ("deepseek-pro[1m]", ["deepseek-v4-pro"], "deepseek-v4-pro[1m]"),       # a plain pin under a [1m] slot
         ("deepseek-pro[1m]", ["deepseek-v3-pro"], "deepseek-v3-pro[1m]"),       # …one the list lacks
         ("deepseek-pro", ["deepseek-v4-pro[1m]"], "deepseek-v4-pro[1m]"),       # a variant pin under a plain slot
         ("deepseek-pro", ["deepseek-v3-pro[1m]"], "deepseek-v3-pro[1m]")]
bad = [(s, a, run(s, a), w) for s, a, w in cases if run(s, a) != w or not m.model_allowed(run(s, a), a)]
print("VARIANT-OK" if not bad else "VARIANT-BAD %r" % bad)
EOF
)
contains "$var_out" "VARIANT-OK" "a profile's version with or without a [variant]: the variant appears once"

# ── orch registry update: brings the families to a copy that holds the old versions, keeps a version you set
NU="$T/nm-regup"; NU_PLUGIN="$NU/checkout/plugins/lanewise"; NU_HOME="$(native "$NU/home")"
mkdir -p "$NU_PLUGIN" "$NU/home"
cp -R "$PLUGIN/bin" "$PLUGIN/lib" "$PLUGIN/registry" "$PLUGIN/.claude-plugin" "$NU_PLUGIN/"
nu() { ORCH_HOME="$NU_HOME" $PY "$NU_PLUGIN/bin/orch" "$@"; }
$PY - "$(native "$NU_PLUGIN/registry/providers.yaml")" "$(native "$NU_PLUGIN/.claude-plugin/plugin.json")" <<'EOF'
import re, sys
reg, meta = sys.argv[1:]
text = open(reg, "rb").read().decode("utf-8")
for fam, ver in (("luna", "gpt-6-luna"), ("terra", "gpt-6.1-terra"), ("sol", "gpt-6.2-sol"), ("astra", "gpt-6.3-astra"),
                 ("deepseek-pro", "deepseek-v4-pro")):
    text, n = re.subn(r"^(        model: )%s\b" % re.escape(fam), r"\g<1>" + ver, text, flags=re.M)
    assert n, fam
open(reg, "wb").write(text.encode("utf-8"))
m = open(meta, "rb").read().decode("utf-8")
open(meta, "wb").write(re.sub(r'"version": "[^"]*"', '"version": "0.59.9"', m, count=1).encode("utf-8"))
EOF
nu registry init >/dev/null
NU2_HOME="$(native "$NU/home2")"; mkdir -p "$NU/home2"
nu2() { ORCH_HOME="$NU2_HOME" $PY "$NU_PLUGIN/bin/orch" "$@"; }
nu2 registry init >/dev/null
$PY - "$(native "$NU/home/providers.yaml")" "$(native "$NU/home2/providers.yaml")" <<'EOF'
import re, sys
for p, effort in ((sys.argv[1], "high"), (sys.argv[2], "xhigh")):    # the second also changes the effort next to it
    text = open(p, "rb").read().decode("utf-8")
    text, n = re.subn(r"(- id: codex/sol-high\n        model: )gpt-6\.2-sol(\n        effort: )high",
                      r"\g<1>gpt-6.1-sol\g<2>" + effort, text)
    assert n == 1
    open(p, "wb").write(text.encode("utf-8"))
EOF
cp "$PLUGIN/registry/providers.yaml" "$NU_PLUGIN/registry/providers.yaml"
cp "$PLUGIN/.claude-plugin/plugin.json" "$NU_PLUGIN/.claude-plugin/plugin.json"
out=$(nu registry update); rc=$?
expect_rc 0 $rc "registry update of a copy with the old versions and one pinned slot"
contains "$out" "kept your model gpt-6.1-sol where the built-in registry now names the family sol" "the version you set stays, and the update says so"
upd=$($PY - "$(native "$NU/home/providers.yaml")" <<'EOF'
import re, sys
text = open(sys.argv[1], encoding="utf-8").read()
slots = {b.partition("\n")[0].strip(): b for b in re.split(r"\n\s*- id: ", text)[1:]}
def model(sid):
    return re.search(r"^\s+model:\s*(\S+)", slots[sid], re.M).group(1)
want = {"codex/sol-high": "gpt-6.1-sol", "codex/sol-xhigh": "sol", "codex/luna-low": "luna", "codex/terra-high": "terra",
        "codex/astra-high": "astra", "deepseek/pro-high": "deepseek-pro", "deepseek/flash-high": "deepseek-flash"}
bad = {k: model(k) for k, v in want.items() if model(k) != v}
print("UPDATE-OK" if not bad and "<<<<<<<" not in text else "UPDATE-BAD %r" % bad)
EOF
)
contains "$upd" "UPDATE-OK" "the copy now names the families, except the slot you pinned"
out=$(nu2 registry update); rc=$?
expect_rc 1 $rc "registry update: your effort changed next to the pinned model is no pin"
contains "$out" "nothing written: 1 conflict between your edits" "…the hunk stays a conflict, counted and reported"
lacks "$out" "kept your model" "…and no pin is claimed"

# ── a model list larger than 64 KiB is read and cached (not called "not JSON")
big=$($PY -c 'import json; print(json.dumps(["deepseek-extra-%04d" % i for i in range(4000)]))')
nm_ds "$big"
out=$(nm registry models --refresh)
contains "$out" "DeepSeek — list from DeepSeek GET /models, read" "a model list larger than 64 KiB is read and cached"
max_out=$(NO_PROXY=127.0.0.1 no_proxy=127.0.0.1 $PY - "$(native "$PLUGIN/bin/orch")" "$NH" "$NURL" <<'EOF'
import importlib.machinery, importlib.util, os, sys
os.environ["ORCH_HOME"] = sys.argv[2]
loader = importlib.machinery.SourceFileLoader("nm_orch", sys.argv[1])
m = importlib.util.module_from_spec(importlib.util.spec_from_loader("nm_orch", loader)); loader.exec_module(m)
m.BALANCE_ANSWER_MAX = 65536
try:
    print("MAX-BAD read %d entries" % len(m.balance_get(sys.argv[3], "sk-fake-models", "DeepSeek")["data"]))
except m.BalanceError as ex:
    print("MAX-OK" if "DeepSeek sent an answer over" in str(ex) else "MAX-BAD %s" % ex)
EOF
)
contains "$max_out" "MAX-OK" "…but an answer without end is not: past the limit it is an error, not memory"

# ── an unreadable models.json: a record or a list read skips the write and keeps the file
mkdir -p "$T/nm-f3"
unread_out=$($PY - "$(native "$PLUGIN/bin/orch")" "$(native "$T/nm-f3")" <<'EOF'
import importlib.machinery, importlib.util, json, os, sys
os.environ["ORCH_HOME"] = sys.argv[2]
os.environ["ORCH_MODEL_LISTS"] = "on"
loader = importlib.machinery.SourceFileLoader("nm_orch", sys.argv[1])
m = importlib.util.module_from_spec(importlib.util.spec_from_loader("nm_orch", loader)); loader.exec_module(m)
os.makedirs(sys.argv[2], exist_ok=True)
before = {"lists": {"codex": {"provider": "codex", "models": ["gpt-6.11-sol"], "read_at": "2026-12-01T00:00:00+00:00"}},
          "resolved": {"codex/sol": {"model": "gpt-6.11-sol", "was": "gpt-6.2-sol"}},
          "news": [{"key": "codex/terra", "model": "gpt-6.1-terra", "was": "gpt-6-sol"}]}
path = m.MODELS_FILE
path.write_text(json.dumps(before), encoding="utf-8")
real = m._read_text_retry
def fail(p, encoding="utf-8"):
    if str(p) == str(path):
        raise PermissionError("denied")
    return real(p, encoding)
m._read_text_retry = fail
try:
    m.model_record("codex", "codex", {"family": "sol", "model": "gpt-6.10-sol", "newest": "gpt-6.10-sol", "how": "list"})
    recorded = True
except Exception:
    recorded = False
after = json.loads(path.read_text(encoding="utf-8"))
ok1 = (not recorded) and after == before
m.codex_model_list = lambda *a, **k: (["gpt-6.11-sol"], {})
entry, err = m.refresh_model_list("codex", m.Profile("codex", "codex", {}, "built-in", False), sys.argv[2], force=True)
after2 = json.loads(path.read_text(encoding="utf-8"))
ok2 = bool(err) and "unreadable" in err and after2 == before
print("UNREADABLE-OK" if ok1 and ok2 else "UNREADABLE-BAD %s %s %r %r" % (ok1, ok2, err, after2))
# a busy lock: the stored list still serves, except one withheld from the profile (its runs go to another endpoint)
m._read_text_retry = real
before["lists"]["deepseek"] = {"provider": "deepseek", "models": ["deepseek-v4.1-pro"], "read_at": "2026-12-01T00:00:00+00:00"}
path.write_text(json.dumps(before), encoding="utf-8")
def busy(*a, **k):
    raise m.StateError("shared state busy")
m.state_lock = busy
stored = m.refresh_model_list("codex", m.Profile("codex", "default", {}, "built-in", False), sys.argv[2])
os.environ["ORCH_DEEPSEEK_BASE_URL"] = "https://gateway.invalid/anthropic"
withheld = m.refresh_model_list("deepseek", m.Profile("deepseek", "default", {}, "built-in", False), sys.argv[2])
print("BUSY-OK" if stored[0].get("models") == ["gpt-6.11-sol"] and "busy" in stored[1] and not withheld[0].get("models")
      and "another endpoint" in withheld[1] else "BUSY-BAD %r %r" % (stored, withheld))
EOF
)
contains "$unread_out" "BUSY-OK" "a busy lock: the stored list is used, a withheld one is not"
contains "$unread_out" "UNREADABLE-OK" "an unreadable models.json: a record or a list read skips the write and keeps the file"

# ── a move is recorded and announced only when a run starts and takes the newest, never for a refused run
# (quota block after resolution, a profile pinned to an older version, an effort-limited resolution)
mk_nhome() { mkdir -p "$T/$1"; }
nhome() { local h=$1; shift; ORCH_HOME="$(native "$T/$h")" ORCH_MODEL_LISTS=on FAKE_CODEX_MODELS="$(native "$NCAT")" $ORCH "$@"; }
mk_nhome nm-f1
nm_catalog gpt-6.11-sol gpt-6.2-sol
nhome nm-f1 quota set codex/gpt-6.11-sol exhausted >/dev/null
out=$(FAKE_CODEX=ok nhome nm-f1 run codex --model sol "x"); rc=$?
expect_rc 75 $rc "a run blocked on the resolved version does not start"
lacks "$out" "now runs" "…and announces no move"
lacks "$out" "its newest is now" "…not even its newest"
lacks "$(nhome nm-f1 status)" "Newer models in use" "…records none: status has no move to show"
nhome nm-f1 quota clear codex/gpt-6.11-sol >/dev/null
out=$(FAKE_CODEX=ok nhome nm-f1 run codex --model sol "x"); rc=$?
expect_rc 0 $rc "the next run, unblocked, starts"
contains "$out" "orch: Codex sol now runs gpt-6.11-sol (was gpt-6.2-sol): the newest version the provider lists" "…and the move is still announced"
contains "$(flat "$(nhome nm-f1 status)")" "Codex sol now gpt-6.11-sol (was gpt-6.2-sol)" "…and status shows it once"
mk_nhome nm-f2
nm_catalog gpt-6.11-sol
nhome nm-f2 profile set codex pin61 --models gpt-6.1-sol >/dev/null
out=$(FAKE_CODEX=ok nhome nm-f2 run codex --profile pin61 --model sol "x"); rc=$?
expect_rc 0 $rc "a profile pinned to gpt-6.1-sol runs sol as gpt-6.1-sol"
[[ $(nm_exec_model) == gpt-6.1-sol ]] && ok "…the pinned version" || bad "ran $(nm_exec_model)"
lacks "$(nhome nm-f2 status)" "Newer models in use" "a run that does not take the newest records no move for status"
nhome nm-f2 profile use codex pin61 >/dev/null
out=$(nhome nm-f2 registry models)
lacks "$out" "was gpt-6.2-sol" "registry models shows no 'was' beside the version the profile actually runs"
contains "$out" "gpt-6.1-sol.*the profile does not allow gpt-6.11-sol" "…and says why it is not the newest"
nhome nm-f2 profile set codex pin62 --models gpt-6.2-sol >/dev/null
out=$(FAKE_CODEX=ok nhome nm-f2 run codex --profile pin62 --model sol "x"); rc=$?
expect_rc 0 $rc "a profile pinned to gpt-6.2-sol runs sol as gpt-6.2-sol"
nhome nm-f2 profile use codex pin62 >/dev/null
lacks "$(nhome nm-f2 registry models)" "was gpt-6.2-sol" "…and 'was' never equals the version it runs"
lacks "$(nhome nm-f2 status)" "Newer models in use" "…and status has no move"
mk_nhome nm-f3b
nm_catalog gpt-6.11-sol@low,medium,high gpt-6.10-sol@low,medium,high,xhigh
out=$(FAKE_CODEX=ok nhome nm-f3b run codex --model sol --effort xhigh "x"); rc=$?
expect_rc 0 $rc "an effort-limited run takes gpt-6.10-sol"
contains "$out" "→ gpt-6.10-sol, not the newest gpt-6.11-sol: gpt-6.11-sol does not support effort xhigh" "…and says the newest is gpt-6.11-sol"
lacks "$(nhome nm-f3b status)" "Newer models in use" "an effort-limited run that takes an older version records no move for status"
out=$(FAKE_CODEX=ok nhome nm-f3b run codex --model sol --effort high "x")
contains "$out" "orch: Codex sol now runs gpt-6.11-sol (was gpt-6.2-sol)" "the first run that takes the newest announces the move, also after one held to an older version"
contains "$(flat "$(nhome nm-f3b status)")" "Codex sol now gpt-6.11-sol (was gpt-6.2-sol)" "…and status shows it"
# the move is recorded after the run: whatever happens there (here a Ctrl-C while it waits for the lock), the run is logged
mk_nhome nm-f6
ctrl_out=$(ORCH_HOME="$(native "$T/nm-f6")" ORCH_MODEL_LISTS=on FAKE_CODEX_MODELS="$(native "$NCAT")" FAKE_CODEX=ok $PY - "$(native "$PLUGIN/bin/orch")" <<'EOF'
import importlib.machinery, importlib.util, json, sys
loader = importlib.machinery.SourceFileLoader("nm_orch", sys.argv[1])
m = importlib.util.module_from_spec(importlib.util.spec_from_loader("nm_orch", loader)); loader.exec_module(m)
def interrupted(*a, **k):
    raise KeyboardInterrupt
m.model_record = interrupted
sys.argv[1:] = ["run", "codex", "--model", "sol", "x"]
try:
    m.main()
except (KeyboardInterrupt, SystemExit):
    pass
try:
    runs = [json.loads(l) for l in (m.ORCH_HOME / "usage.jsonl").read_text(encoding="utf-8").splitlines()]
except OSError:
    runs = []
runs = [r for r in runs if r.get("kind") == "run"]
print("CTRL-OK" if [(r["model"], r["status"]) for r in runs] == [("gpt-6.11-sol", "OK")] else "CTRL-BAD %r" % runs)
EOF
)
contains "$ctrl_out" "CTRL-OK" "a run whose move cannot be recorded is still watched to its end and logged"
# a list that moves the family back drops a pending move; a family the list drops is no downgrade
mk_nhome nm-f4
nm_catalog gpt-6.11-sol
FAKE_CODEX=ok nhome nm-f4 run codex --model sol "x" >/dev/null
nm_catalog gpt-6.10-sol
nhome nm-f4 registry models --refresh >/dev/null
out=$(FAKE_CODEX=ok nhome nm-f4 run codex --model sol "x"); rc=$?
expect_rc 0 $rc "a list that ends at gpt-6.10-sol runs it"
[[ $(nm_exec_model) == gpt-6.10-sol ]] && ok "…gpt-6.10-sol" || bad "ran $(nm_exec_model)"
lacks "$(nhome nm-f4 status)" "Newer models in use" "a list that moves the family back drops the pending move notice"
mk_nhome nm-f5
nm_catalog gpt-6.11-sol gpt-6.2-sol
FAKE_CODEX=ok nhome nm-f5 run codex --model sol "x" >/dev/null
nm_catalog gpt-6.1-terra
nhome nm-f5 registry models --refresh >/dev/null
out=$(FAKE_CODEX=ok nhome nm-f5 run codex --model sol "x"); rc=$?
expect_rc 0 $rc "a list with no Sol model: the run warns"
contains "$out" "lists no sol model" "…warns"
lacks "$(nhome nm-f5 registry models)" "was gpt-6.11-sol" "a family the list drops is not shown as a downgrade with a 'was'"
nm_catalog gpt-6.11-sol gpt-6.2-sol
nhome nm-f5 registry models --refresh >/dev/null
out=$(FAKE_CODEX=ok nhome nm-f5 run codex --model sol "x"); rc=$?
expect_rc 0 $rc "a family listed again runs its newest"
[[ $(nm_exec_model) == gpt-6.11-sol ]] && ok "…gpt-6.11-sol" || bad "ran $(nm_exec_model)"
lacks "$out" "now runs" "when the family is listed again, a version that ran before is no news"
contains "$(nhome nm-f5 registry models)" "sol.*gpt-6.11-sol" "registry models shows it again"

$PY -c 'import sys, urllib.request; urllib.request.urlopen("http://127.0.0.1:%s/quit" % sys.argv[1], timeout=5).read()' "$(cat "$NPORT")" >/dev/null 2>&1
wait "$NSRV" 2>/dev/null
