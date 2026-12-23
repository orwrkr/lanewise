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
nm_catalog() {    # nm_catalog SLUG[:hide] … — the catalog `codex debug models` prints
  $PY - "$(native "$NCAT")" "$@" <<'EOF'
import json, sys
models = [{"slug": s.split(":")[0], "visibility": "hide" if s.endswith(":hide") else "list", "priority": i}
          for i, s in enumerate(sys.argv[2:])]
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

# ── resolution: the highest version listed, numerically; hidden ids ignored
nm_catalog gpt-6.2-sol gpt-6.9-sol gpt-6.10-sol gpt-7-sol:hide gpt-6.1-terra gpt-6-luna gpt-6.3-astra gpt-5.6-luna
nm_ds '["deepseek-flash", "deepseek-v4-pro", "deepseek-v5-pro", "deepseek-v4-flash"]'
cx0=$(nm_codex_reads); ds0=$(nm_ds_reads)
out=$(nm registry models); rc=$?
expect_rc 0 $rc "registry models"
contains "$out" "sol    gpt-6.10-sol   was gpt-6.2-sol" "sol: 6.10 is newer than 6.9 (numeric order), the hidden gpt-7-sol is ignored, and it replaced the known gpt-6.2-sol"
contains "$out" "terra  gpt-6.1-terra" "terra: the newest terra listed"
contains "$out" "deepseek-pro  deepseek-v5-pro" "deepseek-pro: the newest deepseek-v<N>-pro DeepSeek lists"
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
contains "$out" '"resolved_model": "deepseek-v5-pro"' "registry show --json: resolved_model on a family slot"
nm_age codex $((2 * 86400))
nm registry show >/dev/null
[[ $(nm_codex_reads) -eq $((cx0 + 3)) ]] && ok "registry show reads a list a day old" || bad "registry show did not read a stale list"
out=$(nm registry models --dry-run 2>&1); expect_rc 2 $? "--dry-run is not for registry models"
out=$(nm registry show --refresh 2>&1); expect_rc 2 $? "--refresh belongs to registry models"

# ── shown once: orch status
out=$(nm status)
contains "$(flat "$out")" "Newer models in use (orch registry models) Codex sol now gpt-6.10-sol (was gpt-6.2-sol)" "status shows a family that moved to a newer version"
contains "$(flat "$out")" "DeepSeek deepseek-pro now deepseek-v5-pro (was deepseek-v4-pro)" "…for each provider"
out=$(nm status)
lacks "$out" "Newer models in use" "…once"

# ── orch run: the resolved version runs; a newer one is said once
out=$(FAKE_CODEX=ok nm run codex --model sol "x"); rc=$?
expect_rc 0 $rc "run codex --model sol"
[[ $(nm_exec_model) == gpt-6.10-sol ]] && ok "the family runs as its newest version (-m gpt-6.10-sol)" || bad "ran $(nm_exec_model)"
lacks "$out" "now runs" "no notice when the version did not change since last time"
contains "$(nm_last_run)" "gpt-6.10-sol" "the usage log records the resolved version"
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
nm quota clear deepseek/deepseek-v4-pro >/dev/null

# ── profiles: a family in `models` allows its versions; a version there does not allow a newer one
nm profile set codex fam --models sol >/dev/null
out=$(FAKE_CODEX=ok nm run codex --profile fam --model gpt-6.2-sol "x"); expect_rc 0 $? "profile models: sol allows gpt-6.2-sol"
nm profile set codex pin --models gpt-6.2-sol >/dev/null
out=$(FAKE_CODEX=ok nm run codex --profile pin --model sol "x"); rc=$?
expect_rc 75 $rc "profile models: gpt-6.2-sol does not allow sol, which resolves to gpt-6.11-sol"
contains "$out" "PROFILE_DENIED codex@pin — model gpt-6.11-sol not allowed" "…and says which version was refused"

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
assert m.price_for("deepseek-v5-pro", "deepseek") == m.price_for("deepseek-v4-pro", "deepseek")
assert m.price_assumed_from("deepseek-v5-pro[1m]", "deepseek") == "deepseek-v4-pro"
assert m.price_for("no-such-model", "deepseek")["input"] == 3.0          # no family: the default, as before
assert m.usage_cost({"input_tokens": 1000000, "output_tokens": 0}, "codex", "gpt-6.11-sol") == own["input"] > 0
print("PRICES-OK")
EOF
)
contains "$price_out" "PRICES-OK" "prices: a newer version is priced like its family's newest priced one"
out=$(FAKE_CLAUDE=ok nm run deepseek --model deepseek-pro "x"); rc=$?
expect_rc 0 $rc "run deepseek --model deepseek-pro"
check 'a[a.index("--model") + 1] == "deepseek-v5-pro" and r["no_vision"]' "deepseek-pro runs as deepseek-v5-pro, told it cannot see images"
contains "$out" "price assumed from deepseek-v4-pro" "the run's estimate says its price is assumed"
run_rec=$(nm_last_run)
$PY -c 'import sys; m, cost, src, st = sys.argv[1].split(" "); sys.exit(0 if m == "deepseek-v5-pro" and float(cost) > 0 and src == "deepseek-v4-pro" else 1)' "$run_rec" \
  && ok "the usage log: the resolved version, a cost above zero, and the id its price came from" || bad "ledger: $run_rec"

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
$PY - "$(native "$NU/home/providers.yaml")" <<'EOF'
import re, sys
p = sys.argv[1]
text = open(p, "rb").read().decode("utf-8")
text, n = re.subn(r"(- id: codex/sol-high\n        model: )gpt-6\.2-sol", r"\g<1>gpt-6.1-sol", text)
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

$PY -c 'import sys, urllib.request; urllib.request.urlopen("http://127.0.0.1:%s/quit" % sys.argv[1], timeout=5).read()' "$(cat "$NPORT")" >/dev/null 2>&1
wait "$NSRV" 2>/dev/null
