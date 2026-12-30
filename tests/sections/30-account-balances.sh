echo "── provider account balances (a fake DeepSeek balance server on localhost)"
BDIR="$T/bal-home"; BH="$(native "$BDIR")"
BA="$(native "$T/bal-a")"; BB="$(native "$T/bal-b")"; BC="$(native "$T/bal-c")"
BD="$(native "$T/bal-d")"; BE="$(native "$T/bal-e")"; BF="$(native "$T/bal-f")"
BANS="$(native "$T/bal.answers")"; BLOG="$(native "$T/bal.log")"; BPORT="$T/bal.port"
mkdir -p "$BDIR" "$T/bal-a" "$T/bal-b" "$T/bal-c" "$T/bal-d" "$T/bal-e" "$T/bal-f"
printf 'DEEPSEEK_API_KEY_CLIENT=sk-fake-client\nDEEPSEEK_API_KEY_WORK=sk-fake-work\nDEEPSEEK_API_KEY_BAD=sk-fake-bad\nCODEX_API_KEY_WORK=sk-fake-codex\n' > "$BDIR/secrets.env"
printf '{"usd_per_1m_tokens": {"deepseek-v4-pro": {"input": 1.0, "cache_read": 0.0, "output": 0.0}}}' > "$BDIR/prices.json"
# the server answers by the key it receives; a missing key is a 401. answers: {key: {total, currency, status, raw, sleep}}
cat > "$T/bal_server.py" <<'EOF' || die "cannot write the fake balance server"
import json, os, sys, threading, time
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
            answers = json.load(open(answers_file, encoding="utf-8"))
        except (OSError, ValueError):
            answers = {}
        a = answers.get(key)
        if self.path != "/user/balance" or a is None:
            self.send_response(401); self.end_headers(); self.wfile.write(b'{"error":"invalid key"}')
            return
        time.sleep(a.get("sleep", 0))
        body = a["raw"] if "raw" in a else json.dumps({"is_available": True, "balance_infos": [
            {"currency": a.get("currency", "USD"), "total_balance": a["total"],
             "granted_balance": "0.00", "topped_up_balance": a["total"]}]})
        self.send_response(a.get("status", 200))
        self.send_header("Content-Type", "application/json")
        self.end_headers()
        self.wfile.write(body.encode("utf-8"))


server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
open(port_file, "w").write(str(server.server_address[1]))
timer = threading.Timer(900, lambda: os._exit(0)); timer.daemon = True; timer.start()   # never outlives a forgotten run
server.serve_forever()
EOF
bal_answers() { printf '%s' "$1" > "$T/bal.answers"; }   # JSON, see above
bal_start() {
  rm -f "$BPORT"
  $PY "$(native "$T/bal_server.py")" "$(native "$BPORT")" "$BANS" "$BLOG" >/dev/null 2>&1 &
  BSRV=$!
  for _ in $(seq 1 60); do [[ -s "$BPORT" ]] && break; sleep 0.25; done
  [[ -s "$BPORT" ]] || { bad "the fake balance server did not start"; return 1; }
  BURL="http://127.0.0.1:$(cat "$BPORT")/user/balance"
}
bal_stop() {
  $PY -c 'import sys, urllib.request; urllib.request.urlopen("http://127.0.0.1:%s/quit" % sys.argv[1], timeout=5).read()' "$(cat "$BPORT")" >/dev/null 2>&1
  wait "$BSRV" 2>/dev/null
}
bal() { ORCH_HOME="$BH" ORCH_PROJECT_DIR="${BWHERE:-$BA}" ORCH_BALANCE="${BAL_MODE:-on}" ORCH_DEEPSEEK_BALANCE_URL="${BURL:-}" NO_PROXY=127.0.0.1 no_proxy=127.0.0.1 $ORCH "$@"; }
bal_count() { echo $(( $(wc -l < "$T/bal.log") )); }          # requests the server has seen
bal_ms() { $PY -c 'import time; print(int(time.time() * 1000))'; }
bal_cache_get() { $PY - "$BH/balances.json" "$1" "$2" <<'EOF'
import json, sys
e = json.load(open(sys.argv[1], encoding="utf-8")).get(sys.argv[2], {})
v = e.get(sys.argv[3])
print(v.get("message") if isinstance(v, dict) else "" if v is None else v)
EOF
}
bal_marker_age() { $PY - "$BH/.balance-refresh" "$1" <<'EOF'
import os, sys, time
path, secs = sys.argv[1], int(sys.argv[2])
if os.path.exists(path):
    t = time.time() - secs
    os.utime(path, (t, t))
EOF
}
bal_age() { $PY - "$BH/balances.json" "$1" "$2" <<'EOF'
import datetime as dt, json, sys
path, scope, secs = sys.argv[1], sys.argv[2], int(sys.argv[3])
d = json.load(open(path, encoding="utf-8"))
t = (dt.datetime.now().astimezone() - dt.timedelta(seconds=secs)).isoformat(timespec="seconds")
d[scope]["at"] = t
if "error" in d[scope]:
    d[scope]["error"]["at"] = t
json.dump(d, open(path, "w", encoding="utf-8"))
EOF
}
: > "$T/bal.log"
bal_answers '{"sk-fake-client": {"total": "8.42"}, "sk-fake-work": {"total": "110.00", "currency": "CNY"}}'
bal_start || die "no fake balance server"
bal profile set deepseek client --key DEEPSEEK_API_KEY_CLIENT --default >/dev/null
bal profile set deepseek work --key DEEPSEEK_API_KEY_WORK >/dev/null
bal profile set deepseek bad --key DEEPSEEK_API_KEY_BAD >/dev/null
bal profile set codex work --key CODEX_API_KEY_WORK >/dev/null
bal profile use deepseek work --path "$BB" >/dev/null
bal profile use deepseek bad --path "$BC" >/dev/null

# nothing is fetched without being asked: spend and status are quiet while ORCH_BALANCE is off
out=$(BAL_MODE=off bal balance); contains "$out" "Balance checks are off" "ORCH_BALANCE=off: orch balance fetches nothing"
BAL_MODE=off bal status >/dev/null; BAL_MODE=off bal spend >/dev/null
[[ $(bal_count) -eq 0 ]] && ok "ORCH_BALANCE=off: status and spend make no request" || bad "a request was made with ORCH_BALANCE=off"

# orch balance: every key profile, each with its own figure; a 401 names the variable; no API → says so
out=$(bal balance); rc=$?
expect_rc 1 $rc "orch balance exits 1 when a fetch failed"
contains "$out" "DeepSeek@client .*DEEPSEEK_API_KEY_CLIENT .*\$8.42" "balance: the client key's own amount"
contains "$out" "DeepSeek@work .*DEEPSEEK_API_KEY_WORK .*¥110.00" "balance: the work key's own amount, in the currency the provider reports"
contains "$out" "DeepSeek@bad .*rejected the key (HTTP 401): check DEEPSEEK_API_KEY_BAD" "balance: a 401 says the key was rejected and names the variable"
lacks "$out" "sk-fake" "balance: no key value in the output"
contains "$out" "Account balances: the provider's own figure for the account a key belongs to, shared by all its keys" "balance: the heading says it is the account's balance"
contains "$out" "our estimate of orch's own runs" "balance: the heading says orch spend is an estimate of orch's runs"
grep -qE "^scope +key variable +account balance +checked" <<<"$out" && ok "balance: the column is called account balance" || bad "balance: column header: $out"
lacks "$out" "API key balances" "balance: no heading that calls the figure a key's"
contains "$out" "Codex@work .*no balance API: see \`orch spend\`" "balance: a provider without a balance API says so"
# the built-in key and a profile holding the same variable are one account: one row, one request
bal profile set deepseek main --key DEEPSEEK_API_KEY >/dev/null
out=$(DEEPSEEK_API_KEY=sk-fake-main bal balance)
contains "$out" "DeepSeek@main .*DEEPSEEK_API_KEY " "balance: a profile on the standard variable has its row"
grep -qE '^DeepSeek +DEEPSEEK_API_KEY ' <<<"$out" && bad "balance: the same key listed twice: $out" || ok "balance: one row for one key"
bal profile rm deepseek main >/dev/null
out=$(DEEPSEEK_API_KEY=sk-fake-main bal balance)
contains "$out" "DeepSeek  *DEEPSEEK_API_KEY " "balance: the built-in key is listed when no profile holds it"
out=$(bal balance)
grep -q "sk-fake-codex" "$T/bal.log" && bad "a key of a provider without a balance API was sent somewhere" || ok "balance: the key of a provider without a balance API is never used"
grep -q "/user/balance sk-fake-client" "$T/bal.log" && grep -q "/user/balance sk-fake-work" "$T/bal.log" \
  && ok "balance: each scope asks with its own key" || bad "the server did not see both keys"
[[ "$(bal_cache_get deepseek@client amount)" == "8.42" && "$(bal_cache_get deepseek@work amount)" == "110.0" ]] \
  && ok "the cache holds a separate amount per scope" || bad "the cache amounts are wrong"
[[ "$(bal_cache_get deepseek@work currency)" == "CNY" ]] && ok "the cache keeps the provider's currency (no conversion)" || bad "currency not kept"
contains "$(bal_cache_get deepseek@bad error)" "DEEPSEEK_API_KEY_BAD" "the cache holds the last error of a scope with no figure"
[[ -z "$(bal_cache_get deepseek@bad amount)" ]] && ok "a failed first fetch stores no amount" || bad "an amount appeared for a rejected key"
out=$(bal balance deepseek@client --json); rc=$?
$PY -c 'import json, sys; d = json.loads(sys.argv[1]); assert len(d) == 1 and d[0]["scope"] == "deepseek@client" and d[0]["amount"] == 8.42 and d[0]["supported"]' "$out" \
  && ok "balance --json is valid and carries the amount" || bad "balance --json: $out"
lacks "$out" "sk-fake" "balance --json holds no key"
out=$(bal balance --json 2>/dev/null)
$PY -c 'import json, sys; d = json.loads(sys.argv[1]); assert {r["scope"] for r in d} == {"deepseek@client", "deepseek@work", "deepseek@bad", "codex@work"}; assert [r for r in d if r["scope"] == "codex@work"][0]["note"].startswith("no balance API")' "$out" \
  && ok "balance --json lists every key profile" || bad "balance --json list: $out"
lacks "$out" "sk-fake" "balance --json (all scopes) holds no key"
out=$(bal balance nope@nope 2>&1); rc=$?
[[ $rc -ne 0 ]] && ok "an unknown scope is refused" || bad "unknown scope accepted"
out=$(ORCH_WORKER=run-x bal balance 2>&1); rc=$?
[[ $rc -ne 0 ]] && ok "a worker may not run orch balance" || bad "balance ran inside a worker"

# the amount reaches status, spend show and the status line, per project
out=$(bal status); contains "$(flat "$out")" "DeepSeek@client .*account \$8.42" "status: the account balance of the project's scope"
contains "$(flat "$out")" "spend and limit: our estimate of orch's runs; account: the provider's figure for all its keys" "status: the block says where each number comes from"
contains "$(flat "$out")" "DeepSeek@client top-up ≈\$10.00 left of \$10 (\$0.00 spent, 0%) .*account \$8.42 (" "status: the estimate sits next to the account balance"
lacks "$out" "API key balance" "status: nothing calls the figure a key's balance"
BWHERE="$BB"; out=$(bal status); contains "$(flat "$out")" "DeepSeek@work .*account ¥110.00" "status: another project, another key, its own amount"; BWHERE=""
BWHERE="$BC"; out=$(bal status); contains "$(flat "$out")" "last fetch failed: DeepSeek rejected the key (HTTP 401): check DEEPSEEK_API_KEY_BAD" "status: a rejected key shows the failure and the variable"
lacks "$out" "sk-fake" "status holds no key"; BWHERE=""
out=$(bal spend)
contains "$out" "account" "spend show: an account column"
contains "$out" "\`spent\` is our estimate of orch's own runs" "spend show: the header says spent is an estimate of orch's runs"
contains "$out" "\`account\` is the provider's figure for the whole account.*which can include spending outside orch" "spend show: the header says account is the provider's figure and can include outside spending"
grep -qE "^scope +spent +limit +account " <<<"$out" && ok "spend show: the column is called account" || bad "spend show: column header: $out"
contains "$out" "DeepSeek@client .*\$8.42" "spend show: the account balance of the scope"
sl_bal() { printf '{"session_id":"s-bal","workspace":{"current_dir":"%s"}}' "${1:-$BA}" | ORCH_HOME="$BH" $ORCH statusline; }
out=$(sl_bal); contains "$out" "DeepSeek@client (est. \$0.00/\$10, account \$8.42)" "status line: estimate, limit and account figure for the active scope"
out=$(sl_bal "$BB"); contains "$out" "DeepSeek@work (est. \$0.00/\$10, account ¥110.00)" "status line: the other project shows its own key's account figure"
lacks "$(sl_bal)" "ago)" "status line: no age while the figure is fresh"
lacks "$(sl_bal)" "balance" "status line: the figure is called account, not balance"

# an active key scope the provider was never asked about: the status line shows our part only, orch status says so
bal profile set deepseek fresh --key DEEPSEEK_API_KEY_FRESH >/dev/null
bal profile use deepseek fresh --path "$BD" >/dev/null
out=$(sl_bal "$BD"); contains "$out" "^DeepSeek@fresh (est. \$0.00/\$10)\$" "status line: a scope with no balance fetched shows only our part"
BWHERE="$BD"; out=$(BAL_MODE=off bal status); BWHERE=""
contains "$(flat "$out")" "DeepSeek@fresh top-up ≈\$10.00 left of \$10 (\$0.00 spent, 0%) .*account balance not fetched yet" "status: a key scope with no balance still has its entry"
# a provider with no balance API: our part, and orch status says so
bal profile use codex work --path "$BE" >/dev/null
out=$(sl_bal "$BE"); contains "$out" "^Codex@work (est. \$0.00/\$10)\$" "status line: a provider with no balance API shows only our part"
contains "$out" "^  DeepSeek@client (est. " "status line: the next scope is on its own indented line"
lacks "$out" "Codex@work (est. \$0.00/\$10, account" "status line: and no account figure follows it"
BWHERE="$BE"; out=$(BAL_MODE=off bal status); BWHERE=""
contains "$(flat "$out")" "Codex@work top-up ≈\$10.00 left of \$10 (\$0.00 spent, 0%) .*no balance API" "status: a provider with no balance API says so"
# two keys of one account: each scope shows the account's figure, the same one
printf 'DEEPSEEK_API_KEY_TWIN=sk-fake-twin\n' >> "$BDIR/secrets.env"
bal profile set deepseek twin --key DEEPSEEK_API_KEY_TWIN >/dev/null
bal profile use deepseek twin --path "$BF" >/dev/null
bal_answers '{"sk-fake-client": {"total": "8.42"}, "sk-fake-twin": {"total": "8.42"}, "sk-fake-work": {"total": "110.00", "currency": "CNY"}}'
bal balance deepseek@twin >/dev/null
out=$(sl_bal "$BF"); contains "$out" "DeepSeek@twin (est. \$0.00/\$10, account \$8.42)" "status line: a second key of the account shows the same figure"
out=$(sl_bal); contains "$out" "DeepSeek@client (est. \$0.00/\$10, account \$8.42)" "status line: and the first key still shows it"
BWHERE="$BF"; out=$(BAL_MODE=off bal status); BWHERE=""
contains "$(flat "$out")" "DeepSeek@twin top-up ≈\$10.00 left of \$10 (\$0.00 spent, 0%) .*account \$8.42" "status: the second key's entry carries the account figure"
# next to the token-based estimate the status line says which is which
bal spend reset deepseek@client >/dev/null
$PY - "$BH/usage.jsonl" <<'EOF'
import datetime as dt, json, sys
rec = {"kind": "run", "provider": "deepseek", "label": "deepseek@client", "model": "deepseek-v4-pro", "billing": "api",
       "project": "bal-a", "usage": {"input_tokens": 8500000, "cached_input_tokens": 0, "output_tokens": 0},
       "ts": dt.datetime.now().astimezone().isoformat(timespec="microseconds")}
open(sys.argv[1], "a", encoding="utf-8").write(json.dumps(rec) + "\n")
EOF
out=$(sl_bal); contains "$out" "DeepSeek@client (est. \$8.50/\$10, account \$8.42)" "status line: the estimate is marked est., the account figure is the provider's"
out=$(bal status); contains "$(flat "$out")" "top-up ≈\$1.50 left of \$10 (\$8.50 spent, 85%) .*account \$8.42" "status: the estimate beside the account figure"
contains "$(flat "$out")" "API keys — TIGHT .*→ DeepSeek@client is at 85% of its limit: orch spend" "status: the warning at 80% is the block's verdict and advice"

# the status line never touches the network: the server sees no request, a sleeping server cannot slow it, a stopped one changes nothing
before=$(bal_count)
sl_bal >/dev/null; sl_bal "$BB" >/dev/null
[[ $(bal_count) -eq $before ]] && ok "the status line makes no request" || bad "the status line made a request"
bal_age deepseek@client 10800
# the server would answer after 20 s and the bound is 15 s: a fetch could not pass, while a loaded machine's slow start
# (7 s and more seen) does; nothing is in flight afterwards, so bal_stop does not wait for the sleep
bal_answers '{"sk-fake-client": {"total": "1.00", "sleep": 20}, "sk-fake-work": {"total": "110.00", "currency": "CNY"}}'
t0=$(bal_ms); out=$(sl_bal); t1=$(bal_ms)
contains "$out" "DeepSeek@client (est. .*account \$8.42, 3h ago)" "status line: an old figure says how old it is"
[[ $((t1 - t0)) -lt 15000 ]] && ok "the status line does not wait for a slow provider ($((t1 - t0)) ms)" || bad "the status line took $((t1 - t0)) ms"
[[ $(bal_count) -eq $before ]] && ok "an old figure makes the status line fetch nothing" || bad "the status line fetched an old figure"
bal_stop
out=$(sl_bal); contains "$out" "account \$8.42, 3h ago)" "status line: with the server stopped the cached amount still shows"

# a stale cache triggers a fetch from orch status and spend show, a fresh one does not
bal_answers '{"sk-fake-client": {"total": "7.00"}, "sk-fake-work": {"total": "110.00", "currency": "CNY"}}'
bal_start || die "the fake balance server did not restart"
: > "$T/bal.log"
out=$(bal status); contains "$out" "\$7.00" "status: a stale figure (3h) is fetched again"
[[ $(bal_count) -eq 1 ]] && ok "status asks only for the stale scope of the project" || bad "status made $(bal_count) requests"
bal status >/dev/null; bal spend >/dev/null
[[ $(bal_count) -eq 1 ]] && ok "a fresh figure is not fetched again by status or spend show" || bad "fresh figure fetched again: $(bal_count) requests"
bal_age deepseek@client 700
bal_answers '{"sk-fake-client": {"total": "6.50"}, "sk-fake-work": {"total": "110.00", "currency": "CNY"}}'
out=$(bal spend); contains "$out" "DeepSeek@client .*\$6.50" "spend show: a figure older than 10 minutes is fetched again"
[[ $(bal_count) -eq 2 ]] && ok "spend show made one request" || bad "spend show made $(bal_count) requests in total"

# the end of a run reads the account balance behind its key
bal_answers '{"sk-fake-client": {"total": "6.25"}, "sk-fake-work": {"total": "110.00", "currency": "CNY"}}'
out=$(FAKE_CLAUDE=ok bal run deepseek --model deepseek-v4-pro "x"); rc=$?
expect_rc 0 $rc "run on a key profile with a balance server"
[[ "$(bal_cache_get deepseek@client amount)" == "6.25" ]] && ok "the end of a run refreshes the balance of its scope" || bad "run did not refresh the balance"
lacks "$out" "sk-fake" "run output holds no key"

# SessionStart: a stale balance is fetched by a detached process the hook does not wait for; a worker starts nothing
bal_age deepseek@client 3600
bal_answers '{"sk-fake-client": {"total": "5.75", "sleep": 4}, "sk-fake-work": {"total": "110.00", "currency": "CNY"}}'
: > "$T/bal.log"
old_at=$(bal_cache_get deepseek@client at)
out=$(printf '{"session_id":"s-bal"}' | bal hook session-start); rc=$?
expect_rc 0 $rc "SessionStart hook with a stale balance"
[[ "$(bal_cache_get deepseek@client at)" == "$old_at" ]] && ok "the hook did not wait for the fetch" || bad "the hook waited for the fetch"
for _ in $(seq 1 60); do [[ "$(bal_cache_get deepseek@client amount)" == "5.75" ]] && break; sleep 0.5; done
[[ "$(bal_cache_get deepseek@client amount)" == "5.75" ]] && ok "the detached fetch stores the balance after the hook is gone" || bad "no detached fetch happened"
bal_age deepseek@client 3600
before=$(bal_count)
out=$(printf '{"session_id":"s-bal"}' | ORCH_WORKER=run-x bal hook session-start); rc=$?
sleep 2
[[ $rc -eq 0 && $(bal_count) -eq $before ]] && ok "a worker's hook starts no fetch" || bad "a worker's hook fetched (rc=$rc, $(( $(bal_count) - before )) requests)"
[[ -z "$out" ]] && ok "a worker's hook is silent" || bad "a worker's hook printed: $out"
bal_marker_age 3600   # past BALANCE_SPAWN_GAP_SECONDS: the marker from the fetch above must not swallow this one
out=$(printf '{"session_id":"s-bal"}' | bal hook session-start)
for _ in $(seq 1 60); do [[ $(bal_count) -gt $before ]] && break; sleep 0.5; done
[[ $(bal_count) -gt $before ]] && ok "the same hook outside a worker does start the fetch" || bad "no fetch outside a worker"
sleep 5   # let the detached fetch (it sleeps 4 s on the server) land before the next scenario

# orch spend shows every key, so it refreshes every stale key, not only this directory's
: > "$T/bal.log"
for _scope in deepseek@client deepseek@work deepseek@bad deepseek@twin; do bal_age "$_scope" 0; done
bal_age deepseek@work 7200                      # this directory (bal-a) uses client, not work
out=$(bal spend)
contains "$out" "DeepSeek@client .*\$5.75" "spend show: this directory's fresh key is shown"
[[ "$(bal_cache_get deepseek@work amount)" == "110.0" ]] && ok "spend show refreshes the inactive key's figure" || bad "the inactive key was not refreshed"
grep -q "/user/balance sk-fake-work" "$T/bal.log" && ok "spend show fetches the stale key this directory does not use" || bad "spend show did not fetch the inactive key"
[[ $(bal_count) -eq 1 ]] && ok "spend show asks only for the stale key" || bad "spend show made $(bal_count) requests"

# UserPromptSubmit: a prompt refreshes every stale key with a balance API in the background, at most once per gap
BAL_HOOK_OUT=$($PY - "$(native "$PLUGIN/bin/orch")" "$BH" "$BA" <<'BALANCE_HOOK_TEST'
import contextlib
import datetime as dt
import importlib.machinery
import importlib.util
import io
import json
import os
import subprocess
import sys
import time
from pathlib import Path
from types import SimpleNamespace
from unittest import mock

orch, home, here = sys.argv[1:4]
home, here = Path(home), Path(here)
os.environ.update(ORCH_HOME=str(home), ORCH_PROJECT_DIR=str(here), ORCH_BALANCE="on",
                  NO_PROXY="127.0.0.1", no_proxy="127.0.0.1")
for key in ("ORCH_WORKER", "CLAUDECODE", "CLAUDE_CODE_SESSION_ID", "CLAUDE_PROJECT_DIR", "ORCH_SESSION_ID"):
    os.environ.pop(key, None)
loader = importlib.machinery.SourceFileLoader("balance_hook_orch", orch)
spec = importlib.util.spec_from_loader(loader.name, loader)
m = importlib.util.module_from_spec(spec)
loader.exec_module(m)
marker = m.BALANCE_REFRESH_MARKER
cache_path = home / "balances.json"
now = dt.datetime.now().astimezone()
fresh = (now - dt.timedelta(seconds=30)).isoformat(timespec="seconds")
old = (now - dt.timedelta(hours=2)).isoformat(timespec="seconds")
scopes = [t["scope"] for t in m.balance_targets() if t["provider"] in m.BALANCE_PROVIDERS]


def cache_set(scope, at):
    try:
        data = json.loads(cache_path.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        data = {}
    entry = data.get(scope) if isinstance(data.get(scope), dict) else {}
    entry.update(at=at, amount=1.0, currency="USD")
    entry.pop("error", None)
    data[scope] = entry
    cache_path.write_text(json.dumps(data), encoding="utf-8")


def backdate_marker():
    if marker.exists():
        t = time.time() - m.BALANCE_SPAWN_GAP_SECONDS - 60
        os.utime(str(marker), (t, t))


def hook(spawns, raising=False):
    """The UserPromptSubmit hook as Claude Code runs it: the event and a JSON line on stdin."""
    class FakePopen:
        def __init__(self, args, **kwargs):
            spawns.append(args)
    sys.stdin = io.StringIO(json.dumps({"session_id": "s-bal"}))
    out = io.StringIO()
    patcher = (mock.patch.object(subprocess, "Popen", side_effect=RuntimeError("no process")) if raising
               else mock.patch.object(subprocess, "Popen", FakePopen))
    with patcher, contextlib.redirect_stdout(out):
        rc = m.cmd_hook(SimpleNamespace(event="user-prompt"))
    sys.stdin = sys.__stdin__
    return rc, out.getvalue()


def report(cond, name):
    print(("ok|" if cond else "bad|") + name)


if marker.exists():
    marker.unlink()
spawns = []
for scope in scopes:
    cache_set(scope, fresh)
rc, out = hook(spawns)
report(rc == 0 and spawns == [] and out == "", "a user prompt with every key fresh fetches nothing and stays silent")

cache_set("deepseek@work", old)                 # a key this directory does not use
active = [t["scope"] for t in m.balance_active_targets(here)]
spawns[:] = []
rc, out = hook(spawns)
report("deepseek@work" not in active and len(spawns) == 1 and out == "",
       "a stale key the directory does not use starts one detached fetch")

hook(spawns)
report(len(spawns) == 1, "a second prompt within the spawn gap starts no second fetch")

backdate_marker()
hook(spawns)
report(len(spawns) == 2, "after the spawn gap one fetch starts again")

backdate_marker()
spawns[:] = []
os.environ["ORCH_BALANCE"] = "off"
rc, out = hook(spawns)
os.environ["ORCH_BALANCE"] = "on"
report(rc == 0 and spawns == [], "ORCH_BALANCE=off: a user prompt starts nothing")

backdate_marker()
os.environ["ORCH_WORKER"] = "run-x"
rc, out = hook(spawns)
os.environ.pop("ORCH_WORKER")
report(rc == 0 and spawns == [] and out == "", "ORCH_WORKER: a user prompt starts nothing and stays silent")

backdate_marker()
rc, out = hook(spawns, raising=True)
report(rc == 0 and out == "", "a failing spawn still leaves the user-prompt hook silent with exit 0")

spawns[:] = []
hook(spawns)
report(len(spawns) == 1, "a failed spawn gives the gap back: the next prompt starts a fetch")
BALANCE_HOOK_TEST
)
_bal_hook_rc=$?
_bal_reports=$(grep -c -E '^(ok|bad)\|' <<< "$BAL_HOOK_OUT")
# a crash before or between the reports must fail here, not pass by printing fewer of them
[[ $_bal_hook_rc -eq 0 && $_bal_reports -eq 8 ]] && ok "the user-prompt hook checks all ran" \
  || bad "the user-prompt hook checks: rc=$_bal_hook_rc, $_bal_reports of 8 reports"
while IFS='|' read -r _kind _name; do
  [[ -n "$_kind" ]] || continue
  [[ "$_kind" == ok ]] && ok "$_name" || bad "$_name"
done <<< "$BAL_HOOK_OUT"

# failures keep the last amount and break nothing: HTTP 500, malformed JSON, a timeout, a refused connection
bal_answers '{"sk-fake-client": {"total": "4.00"}, "sk-fake-work": {"total": "110.00", "currency": "CNY"}}'
bal balance deepseek@client >/dev/null
bal_answers '{"sk-fake-client": {"total": "1.00", "status": 500}}'
out=$(bal balance deepseek@client); rc=$?
expect_rc 1 $rc "an HTTP 500 fails the fetch"
contains "$out" "answered HTTP 500" "an HTTP 500 is named"
[[ "$(bal_cache_get deepseek@client amount)" == "4.0" ]] && ok "HTTP 500: the last amount is kept" || bad "HTTP 500 lost the amount"
bal_answers '{"sk-fake-client": {"raw": "<html>not json"}}'
out=$(bal balance deepseek@client); rc=$?
expect_rc 1 $rc "malformed JSON fails the fetch"
contains "$out" "not JSON" "malformed JSON is named"
[[ "$(bal_cache_get deepseek@client amount)" == "4.0" ]] && ok "malformed JSON: the last amount is kept" || bad "malformed JSON lost the amount"
bal_answers '{"sk-fake-client": {"raw": "{\"balance_infos\": []}"}}'
out=$(bal balance deepseek@client); rc=$?
expect_rc 1 $rc "a balance with no figure fails the fetch"
[[ "$(bal_cache_get deepseek@client amount)" == "4.0" ]] && ok "an empty balance list: the last amount is kept" || bad "an empty list lost the amount"
# the server answers after 20 s: the 5 s timeout plus orch's own start (seconds on a slow disk) stays well short of it
bal_answers '{"sk-fake-client": {"total": "1.00", "sleep": 20}}'
t0=$(bal_ms); out=$(bal balance deepseek@client); rc=$?; t1=$(bal_ms)
contains "$out" "did not answer within 5 s" "a slow provider times out after 5 s"
[[ $((t1 - t0)) -lt 14000 ]] && ok "the timeout bounds the fetch ($((t1 - t0)) ms)" || bad "the fetch took $((t1 - t0)) ms"
[[ "$(bal_cache_get deepseek@client amount)" == "4.0" ]] && ok "a timeout: the last amount is kept" || bad "a timeout lost the amount"
bal_answers '{"sk-fake-client": {"total": "1.00"}}'
bal_stop
out=$(bal balance deepseek@client); rc=$?
expect_rc 1 $rc "a refused connection fails the fetch"
contains "$out" "cannot reach DeepSeek" "a refused connection is named"
[[ "$(bal_cache_get deepseek@client amount)" == "4.0" ]] && ok "a refused connection: the last amount is kept" || bad "a refused connection lost the amount"
[[ -n "$(bal_cache_get deepseek@client error)" ]] && ok "the failure is recorded beside the amount" || bad "no error recorded"
bal_age deepseek@client 7200
out=$(bal status); rc=$?
expect_rc 0 $rc "status with the provider down"
contains "$(flat "$out")" "account \$4.00 (" "status keeps showing the last amount with the provider down"
contains "$(flat "$out")" "last fetch failed: " "status keeps the failed fetch visible beside the last amount"
out=$(bal spend); rc=$?
expect_rc 0 $rc "spend show with the provider down"
out=$(FAKE_CLAUDE=ok bal run deepseek --model deepseek-v4-pro "x"); rc=$?
expect_rc 0 $rc "a run with the provider down still succeeds"
out=$(printf '{"session_id":"s-bal"}' | bal hook session-start); rc=$?
expect_rc 0 $rc "SessionStart hook with the provider down"
sleep 2
out=$(sl_bal); contains "$out" "account \$4.00" "status line with the provider down"

# a figure typed in for a provider with no balance API: stored apart from fetched ones, listed as such, never overwritten
out=$(bal balance deepseek@client --set 5 2>&1); rc=$?
expect_rc 1 $rc "--set on a provider with a balance API → refused"
contains "$out" "deepseek@client has a balance API: orch balance fetches it" "…and says orch fetches it"
out=$(bal balance codex@work --set 12.5 2>&1); rc=$?
expect_rc 0 $rc "--set on a scope whose provider has no balance API"
bal balance >/dev/null 2>&1                       # a fetch of every key (the server is stopped: they fail)
out=$(bal balance --json 2>/dev/null)
$PY -c 'import json, sys; r = [x for x in json.loads(sys.argv[1]) if x["scope"] == "codex@work"][0]; assert r["amount"] == 12.5 and r["currency"] == "USD" and r["source"] == "manual", r' "$out" \
  && ok "balance --json lists the typed-in figure as manual, and a fetch left it" || bad "typed-in figure: $out"
[[ "$(bal_cache_get codex@work source)" == "manual" && -z "$(bal_cache_get deepseek@client source)" ]] \
  && ok "only the typed-in entry carries source manual" || bad "source marker wrong"
out=$(bal balance); contains "$out" "Codex@work .*\$12.50 .*typed in from the Console" "balance: the listing shows the typed-in figure as such"

# a key is never written outside secrets.env
leaks=$(grep -rl "sk-fake" "$BDIR" 2>/dev/null | grep -v "secrets.env$")
[[ -z "$leaks" ]] && ok "no key value in any file under ORCH_HOME except secrets.env" || bad "a key is stored in: $leaks"

# spent outside orch (orch status set outside_orch=on): what the account lacks beyond our count of a top-up
OUT_OUT=$($PY -B - "$(native "$PLUGIN/bin/orch")" "$(native "$T/outside")" <<'OUTSIDE_TEST'
import datetime as dt, importlib.machinery, importlib.util, json, os, sys, traceback
from pathlib import Path
from unittest import mock

try:
    sys.stdout.reconfigure(encoding="utf-8", errors="replace")
except Exception:
    pass
orch, base = sys.argv[1], Path(sys.argv[2])
home, proj, other = base / "home", base / "proj", base / "other"
for d in (home, proj, other):
    d.mkdir(parents=True)
os.environ.update(ORCH_HOME=str(home), ORCH_PROJECT_DIR=str(proj), ORCH_BALANCE="off", DEEPSEEK_API_KEY="sk-fake-outside")
for k in ("ORCH_WORKER", "ORCH_PROFILES", "ORCH_LEAD", "ORCH_LEAD_PRIVATE", "ORCH_USAGE_LOG"):
    os.environ.pop(k, None)
loader = importlib.machinery.SourceFileLoader("outside_orch", orch)
m = importlib.util.module_from_spec(importlib.util.spec_from_loader("outside_orch", loader))
loader.exec_module(m)
NOW = dt.datetime.now().astimezone()
ago = lambda **kw: (NOW - dt.timedelta(**kw)).isoformat()


def show(limit=20, spent=5.0, account=10.66, at=None, currency="USD", reset="manual", start=None, option=True,
         elsewhere=0.0, own_limit=False, entry=None, defaults=None, project=None, records=None, live=(), sessions=None):
    """(terminal, phone) of the API keys block with these figures."""
    scope = {"limit": limit, "reset": reset}
    limits = {"version": 1, "defaults": defaults or {}, "global": {"deepseek": scope} if scope["limit"] else {}, "projects": {},
              "baselines": {"global": {"deepseek": start or ago(hours=5)}}}
    if project is not None:
        limits["projects"][m.canon_path(proj)] = {"deepseek": {"limit": project, "reset": "manual"}}
        limits["baselines"][m.canon_path(proj)] = {"deepseek": ago(hours=5)}
    (home / "sessions.json").write_text(json.dumps(sessions or {}), encoding="utf-8")
    if own_limit:
        limits["projects"][m.canon_path(other)] = {"deepseek": {"limit": 50, "reset": "manual"}}
    (home / "spend_limits.json").write_text(json.dumps(limits), encoding="utf-8")
    rec = {"deepseek": entry or {"amount": account, "currency": currency, "at": at or ago(minutes=5)}}
    (home / "balances.json").write_text(json.dumps(rec), encoding="utf-8")
    (home / "status.json").write_text(json.dumps({"version": 1, "outside_orch": option}), encoding="utf-8")
    records = [{"id": "r1", "label": "deepseek", "project": m.canon_path(proj), "ts": ago(hours=1), "cost": spent},
               {"id": "r2", "label": "deepseek", "project": m.canon_path(other), "ts": ago(hours=1), "cost": elsewhere}] + \
        [dict({"label": "deepseek", "project": m.canon_path(proj)}, **r) for r in records or []]
    runs = [(rid, {"label": "deepseek", "project": str(proj), "started": began}, "running", None, cost)
            for rid, began, cost in live]
    with mock.patch.object(m, "spend_cache_update", lambda: (records, None)), \
            mock.patch.object(m, "live_runs", lambda strict=False: runs), \
            mock.patch.object(m, "now", lambda: NOW):              # a slow machine must not change a live run's share
        block = m.api_keys_block(proj)
    return m.status_text([block], width=None), m.status_html([block])


def check(name, fn):
    try:
        fn()
        print("ok|" + name)
    except Exception:
        print("bad|" + name + " :: " + traceback.format_exc().replace("\n", " / ").replace("|", "/"))


def nothing(**kw):
    text, phone = show(**kw)
    assert "API keys" in text and "spent outside" not in text + phone, (kw, text)


def shown():
    text, phone = show()
    lines = [l.strip() for l in text.split("\n")]
    i = [n for n, l in enumerate(lines) if l.startswith("account $10.66")][0]
    assert lines[i + 1] == "≈$4.34 spent outside orch", text
    assert "\naccount $10.66\n≈$4.34 spent outside orch" in phone, phone
    failed = {"amount": 10.66, "currency": "USD", "at": ago(minutes=5), "error": {"message": "no answer", "at": ago(minutes=1)}}
    text = " ".join(show(entry=failed)[0].split())
    assert "ago) ≈$4.34 spent outside orch last fetch failed: no answer" in text, text


def thresholds():
    nothing(limit=10, spent=1.0, account=8.91)                   # $0.09
    assert "≈$0.10 spent" in show(limit=10, spent=1.0, account=8.90)[0]
    nothing(limit=20, spent=10.0, account=9.51)                  # $0.49, under 5% of $10
    assert "≈$0.50 spent" in show(limit=20, spent=10.0, account=9.50)[0]
    nothing(account=15.0)                                         # none
    nothing(account=18.0)                                         # the account holds more than our count leaves


def other_cases():
    nothing(at=ago(hours=6))                                      # the figure is older than the counter
    nothing(reset="month")
    nothing(limit="off")
    nothing(currency="CNY")
    nothing(entry={"error": {"message": "no answer", "at": ago(minutes=1)}})


def says(usd, **kw):
    text, _ = show(**kw)
    assert "≈$%.2f spent outside orch" % usd in text, (usd, kw, text)


def led():
    """What a running lead session spends reaches the ledger at its end: until then the gap may be its own."""
    entry = lambda lead, **kw: {"s1": {"seen": ago(**kw), "since": ago(hours=3), "kind": "session", "lead": lead, "project": "p"}}
    nothing(sessions=entry("deepseek", minutes=2))
    says(4.34, sessions=entry("deepseek@work", minutes=2))         # another key's
    says(4.34, sessions=entry(None, minutes=2))                    # led by Claude
    says(4.34, sessions=entry("deepseek", minutes=20))             # crashed: not seen lately, no process known
    act = home / "activity"
    act.mkdir(exist_ok=True)
    (act / "s1.jsonl").write_text(json.dumps({"t": ago(hours=2), "e": "start"}) + "\n", encoding="utf-8")
    pid = {"pid": 4242, "pid_t": None}
    for alive in (True, False):                                    # quiet for hours: its process decides
        with mock.patch.object(m, "activity_read", lambda path: ([], pid)), \
                mock.patch.object(m, "activity_pid_alive", lambda *a: alive):
            (nothing if alive else lambda **kw: says(4.34, **kw))(sessions=entry("deepseek", hours=2))
    (act / "s1.jsonl").unlink()
    for lead, hidden in (("DeepSeek", True), ("deepseek@work", False)):
        with mock.patch.dict(os.environ, {"ORCH_LEAD": lead}):
            assert m.scope_leads("deepseek") is hidden, lead


def measured():
    """The account is compared with what orch had spent when it was read, 5 minutes ago."""
    run = lambda began, ended, cost: {"id": "r3", "ts": ago(minutes=ended), "from": ago(minutes=began), "cost": cost}
    says(4.34, records=[run(4, 1, 3.0)])                           # a run after the reading does not shrink the gap
    says(3.34, records=[run(20, 6, 1.0)])                          # one before it is orch's
    says(3.34, records=[run(20, 1, 1.0)])                          # one across it counts whole: never too much outside
    nothing(records=[run(20, 1, 4.34)])
    says(3.34, records=[{"sid": "lead", "ts": ago(minutes=1), "cost": 1.0}])     # a lead session: its start is not known
    says(4.34, live=[("r4", ago(minutes=4), 3.0)])                 # in progress, begun after the reading
    says(3.34, live=[("r4", ago(minutes=10), 2.0)])                # its share before the reading: half
    says(3.34, live=[("r4", "", 1.0)])                             # no start known: whole
    says(3.34, live=[("r3", ago(minutes=10), 1.0)], records=[run(10, 1, 1.0)])    # ended meanwhile: once
    says(4.34, records=[{"id": "r5", "ts": ago(hours=6), "cost": 3.0}])           # before the counter's start


def own_limit_only():
    nothing(limit=None, spent=1.0, account=4.0)                    # the built-in default, $10
    nothing(limit=None, spent=1.0, account=4.0, defaults={"limit": 20, "reset": "manual"})
    says(5.0, limit=10, spent=1.0, account=4.0)                    # the same figure, set for the key
    says(5.0, limit=None, project=10, spent=1.0, account=4.0)      # or for the key in this project
    nothing(limit=20, project=10, spent=1.0, account=4.0)          # a project's share of an account with a limit


def off():
    with mock.patch.object(m, "api_key_outside_fact", side_effect=AssertionError("asked while off")):
        a = show(option=False)
        (home / "status.json").unlink()
        with mock.patch.object(Path, "write_text", lambda *a, **k: 0), \
                mock.patch.object(m, "spend_cache_update", lambda: ([{"id": "r1", "label": "deepseek",
                                  "project": m.canon_path(proj), "ts": ago(hours=1), "cost": 5.0}], None)):
            block = m.api_keys_block(proj)
    assert a == (m.status_text([block], width=None), m.status_html([block])) and "outside" not in "".join(a), a


def other_counter():
    text, _ = show(own_limit=True, elsewhere=1.0)
    assert "≈$3.34 spent outside orch" in text, "another project's own counter is orch's spending too: " + text
    nothing(own_limit=True, elsewhere=4.34)


check("outside orch: the gap between our count and the account, after the account, in the terminal and on the phone", shown)
check("outside orch: nothing under $0.10 or under 5% of our own spent, nor when the account holds more", thresholds)
check("outside orch: nothing for an account older than the counter, a monthly counter, no limit, another currency", other_cases)
check("outside orch: what orch spent on another project's own counter is not outside", other_counter)
check("outside orch: nothing while a session led by the key runs; a crashed lead does not silence it", led)
check("outside orch: compared at the time of the account's figure; a run across it counts whole", measured)
check("outside orch: only with a limit set for the key itself, not the default one", own_limit_only)
check("outside orch off: the API keys block stays as it is", off)
print("end|")
OUTSIDE_TEST
)
_out_rc=$?
[[ $_out_rc -eq 0 ]] && grep -q '^end|' <<< "$OUT_OUT" && ok "the outside-orch checks all ran" \
  || { bad "the outside-orch checks stopped early (rc=$_out_rc)"; tail -20 <<< "$OUT_OUT"; }
while IFS='|' read -r _kind _name; do
  [[ -n "$_kind" && "${_kind%$'\r'}" != end ]] || continue
  [[ "$_kind" == ok ]] && ok "${_name%$'\r'}" || bad "${_name%$'\r'}"
done <<< "$OUT_OUT"
