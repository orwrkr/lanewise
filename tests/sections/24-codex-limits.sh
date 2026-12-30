echo "── Codex subscription limits"
cat > "$T/gen_rollout.py" <<'EOF'
import datetime as dt, json, sys
path = sys.argv[1]
used5 = float(sys.argv[2]); r5h = float(sys.argv[3])
used7 = float(sys.argv[4]); r7h = float(sys.argv[5])
now = dt.datetime.now(dt.timezone.utc)
def iso(t): return t.isoformat(timespec="milliseconds").replace("+00:00", "Z")
ev = json.dumps({"timestamp": iso(now), "type": "event_msg", "payload": {"type": "token_count",
    "rate_limits": {"limit_id": "codex",
        "primary": {"used_percent": used5, "window_minutes": 300, "resets_at": int((now + dt.timedelta(hours=r5h)).timestamp())},
        "secondary": {"used_percent": used7, "window_minutes": 10080, "resets_at": int((now + dt.timedelta(hours=r7h)).timestamp())},
        "credits": {"has_credits": False}, "plan_type": "plus"}}})
open(path, "w", encoding="utf-8").write(ev + "\n")
EOF
cx_status() { printf '{"workspace":{"current_dir":"%s"}}' "$(native "$REPO")" | $ORCH statusline; }

# defensive parsing: a good event, then rate_limits:null, a garbage line, swapped windows, a cut last line
rm -rf "$T/cx1"; mkdir -p "$T/cx1/sessions/2026/11/02"
export CODEX_HOME; CODEX_HOME="$(native "$T/cx1")"
$PY - "$(native "$T/cx1/sessions/2026/11/02/rollout-0001.jsonl")" <<'EOF'
import datetime as dt, json, sys
now = dt.datetime.now(dt.timezone.utc)
def iso(t): return t.isoformat(timespec="milliseconds").replace("+00:00", "Z")
def ev(t, primary, secondary):
    return json.dumps({"timestamp": iso(t), "type": "event_msg", "payload": {"type": "token_count",
        "rate_limits": {"limit_id": "codex", "primary": primary, "secondary": secondary,
        "credits": {"has_credits": False}, "plan_type": "plus"}}})
h2 = now + dt.timedelta(hours=2); d7 = now + dt.timedelta(days=7)
five = lambda used: {"used_percent": used, "window_minutes": 300, "resets_at": int(h2.timestamp())}
week = lambda used: {"used_percent": used, "window_minutes": 10080, "resets_at": int(d7.timestamp())}
lines = [
    ev(now - dt.timedelta(minutes=8), five(81.0), week(95.0)),
    json.dumps({"timestamp": iso(now - dt.timedelta(minutes=7)), "type": "event_msg",
                "payload": {"type": "token_count", "rate_limits": None}}),
    "this is not json",
    ev(now - dt.timedelta(minutes=2), week(20.0), five(30.0)),
    '{"timestamp": "' + iso(now) + '", "type": "event_msg", "payload": {"type": "token_count", "rate_limits": {"primary": {"used_percent": 99.0, "window_minutes": 300, "resets_at": ' + str(int(h2.timestamp())) + '}',
]
open(sys.argv[1], "w", encoding="utf-8").write("\n".join(lines))
EOF
out=$(cx_status); contains "$out" "Codex · 5h 30%" "codex status line: compact five-hour"
contains "$out" "week 20%" "codex status line: compact week"
out=$($ORCH status)
contains "$(flat "$out")" "Codex subscription.*5-hour window 30% " "codex: five-hour window read from the swapped secondary slot"
contains "$(flat "$out")" "week 20%" "codex: week read from the swapped primary slot"

# a rollout larger than the tail size, newest event at the end
rm -rf "$T/cx2"; mkdir -p "$T/cx2/sessions/2026/11/01"
export CODEX_HOME; CODEX_HOME="$(native "$T/cx2")"
$PY - "$(native "$T/cx2/sessions/2026/11/01/rollout-big.jsonl")" <<'EOF'
import datetime as dt, json, sys
now = dt.datetime.now(dt.timezone.utc)
def iso(t): return t.isoformat(timespec="milliseconds").replace("+00:00", "Z")
filler = "\n".join(json.dumps({"type": "noise", "i": i}) for i in range(12000)) + "\n"
ev = json.dumps({"timestamp": iso(now), "type": "event_msg", "payload": {"type": "token_count",
    "rate_limits": {"limit_id": "codex",
        "primary": {"used_percent": 50.0, "window_minutes": 300, "resets_at": int((now + dt.timedelta(hours=2)).timestamp())},
        "secondary": {"used_percent": 60.0, "window_minutes": 10080, "resets_at": int((now + dt.timedelta(days=7)).timestamp())},
        "plan_type": "plus"}}})
open(sys.argv[1], "w", encoding="utf-8").write(filler + ev + "\n")
EOF
size=$(wc -c < "$T/cx2/sessions/2026/11/01/rollout-big.jsonl")
[[ $size -gt 262144 ]] && ok "codex: rollout larger than the tail size ($size bytes)" || bad "codex: rollout too small ($size bytes)"
out=$(cx_status); contains "$out" "Codex · 5h 50%" "codex: newest event found in the tail of a large file"
contains "$out" "week 60%" "codex: week found in the tail of a large file"

# an expired window is dropped
rm -rf "$T/cx3"; mkdir -p "$T/cx3/sessions/2026/11/02"
export CODEX_HOME; CODEX_HOME="$(native "$T/cx3")"
$PY "$(native "$T/gen_rollout.py")" "$(native "$T/cx3/sessions/2026/11/02/rollout-0001.jsonl")" 50 -1 40 168
out=$(cx_status); contains "$out" "week 40%" "codex: valid week window kept"
grep -q "5h" <<<"$out" && bad "codex: expired five-hour window still shown: $out" || ok "codex: expired five-hour window dropped"

# no rollouts at all: no line, no error
rm -rf "$T/cx4"; mkdir -p "$T/cx4"
export CODEX_HOME; CODEX_HOME="$(native "$T/cx4")"
out=$(cx_status); rc=$?
[[ $rc -eq 0 ]] && ok "codex: no rollouts → statusline succeeds" || bad "codex: statusline rc=$rc"
grep -q "Codex" <<<"$out" && bad "codex: line shown with no rollouts: $out" || ok "codex: no rollouts → no line"
out=$($ORCH status); grep -q "Codex subscription" <<<"$out" && bad "codex: status shows a Codex line with no rollouts" || ok "codex: no Codex line in status"

# week over the reserve cap → TIGHT
rm -rf "$T/cx5"; mkdir -p "$T/cx5/sessions/2026/11/02"
export CODEX_HOME; CODEX_HOME="$(native "$T/cx5")"
$PY "$(native "$T/gen_rollout.py")" "$(native "$T/cx5/sessions/2026/11/02/rollout-0001.jsonl")" 10 2 95 168
out=$($ORCH status)         # no status line ran first: routing must not depend on one being configured
contains "$(flat "$out")" "Codex subscription.*5-hour window 10% " "codex: orch status reads the limits by itself"
contains "$(flat "$out")" "week 95%" "codex: week over the cap in status"
contains "$(flat "$out")" "Codex subscription — TIGHT .*treat Codex as low" "codex: week over the cap → TIGHT"

# weekly projection counts only after 24 h of the week
rm -rf "$T/cx6a" "$T/cx6b"; mkdir -p "$T/cx6a/sessions/2026/11/02" "$T/cx6b/sessions/2026/11/02"
$PY "$(native "$T/gen_rollout.py")" "$(native "$T/cx6a/sessions/2026/11/02/rollout-0001.jsonl")" 10 2 15 156
$PY "$(native "$T/gen_rollout.py")" "$(native "$T/cx6b/sessions/2026/11/02/rollout-0001.jsonl")" 10 2 15 143
export CODEX_HOME; CODEX_HOME="$(native "$T/cx6a")"
cx_status >/dev/null
out=$($ORCH status); grep -q "Codex subscription — TIGHT" <<<"$out" && bad "codex: weekly projection before 24 h raised TIGHT: $out" || ok "codex: weekly projection before 24 h is ignored"
CODEX_HOME="$(native "$T/cx6b")"
cx_status >/dev/null
out=$($ORCH status); contains "$(flat "$out")" "Codex subscription — TIGHT .*treat Codex as low" "codex: weekly projection after 24 h → TIGHT"

# the 💡 event fires once on a mode change
rm -rf "$T/cx7"; mkdir -p "$T/cx7/sessions/2026/11/02"
export CODEX_HOME; CODEX_HOME="$(native "$T/cx7")"
$PY "$(native "$T/gen_rollout.py")" "$(native "$T/cx7/sessions/2026/11/02/rollout-0001.jsonl")" 10 2 15 168
echo '{"session_id":"s-cx"}' | $ORCH statusline >/dev/null
out=$(echo '{"session_id":"s-cx"}' | $ORCH hook session-start); contains "$(flat "$out")" "Codex subscription.*5-hour window 10% " "codex: session-start shows the Codex line"
out=$(echo '{"session_id":"s-cx"}' | $ORCH hook user-prompt); grep -q "Codex subscription" <<<"$out" && bad "codex: event before a mode change: $out" || ok "codex: no event while the mode is unchanged"
$PY "$(native "$T/gen_rollout.py")" "$(native "$T/cx7/sessions/2026/11/02/rollout-0001.jsonl")" 10 2 95 168
$PY - "$(native "$ORCH_HOME/codex_usage.json")" <<'EOF' && ok "codex: cache aged past the refresh throttle" || bad "codex: could not age the cache"
import datetime as dt, json, sys
p = sys.argv[1]
d = json.load(open(p, encoding="utf-8"))
for k, v in d.items():
    if isinstance(v, dict) and "updated" in v:
        v["updated"] = (dt.datetime.now().astimezone() - dt.timedelta(minutes=5)).isoformat(timespec="seconds")
json.dump(d, open(p, "w", encoding="utf-8"))
EOF
echo '{"session_id":"s-cx"}' | $ORCH statusline >/dev/null
out=$(echo '{"session_id":"s-cx"}' | $ORCH hook user-prompt); contains "$out" "💡 🟡 Codex subscription — TIGHT" "codex: a mode change → 💡 event"
contains "$out" "→ treat Codex as low" "codex: the event names TIGHT"
out=$(echo '{"session_id":"s-cx"}' | $ORCH hook user-prompt); grep -q "Codex subscription" <<<"$out" && bad "codex: event repeated" || ok "codex: a mode change is announced once"

# the cache is keyed per account (CODEX_HOME)
rm -rf "$T/cx8a" "$T/cx8b"; mkdir -p "$T/cx8a/sessions/2026/11/02" "$T/cx8b/sessions/2026/11/02"
$PY "$(native "$T/gen_rollout.py")" "$(native "$T/cx8a/sessions/2026/11/02/rollout-0001.jsonl")" 81 2 20 168
$PY "$(native "$T/gen_rollout.py")" "$(native "$T/cx8b/sessions/2026/11/02/rollout-0001.jsonl")" 30 2 40 168
export CODEX_HOME; CODEX_HOME="$(native "$T/cx8a")"; cxA=$(cx_status)
CODEX_HOME="$(native "$T/cx8b")"; cxB=$(cx_status)
contains "$cxA" "Codex · 5h 81%" "codex: account A numbers"
contains "$cxB" "Codex · 5h 30%" "codex: account B numbers"
$PY - "$(native "$ORCH_HOME/codex_usage.json")" "$(native "$T/cx8a")" "$(native "$T/cx8b")" <<'EOF' && ok "codex: cache keyed per account" || bad "codex: cache not per account"
import json, sys
d = {k.replace("\\", "/"): v for k, v in json.load(open(sys.argv[1], encoding="utf-8")).items()}
a, b = sys.argv[2], sys.argv[3]
assert isinstance(d.get(a), dict) and isinstance(d.get(b), dict), list(d)
assert d[a]["five_hour"]["used"] == 81.0 and d[b]["five_hour"]["used"] == 30.0, d
EOF

# the model comes from a turn_context event in the same file as the limits; a known id is shown by its display name
cat > "$T/gen_rollout_tc.py" <<'EOF'
import datetime as dt, json, sys
path = sys.argv[1]; model = sys.argv[2]
used5 = float(sys.argv[3]); r5h = float(sys.argv[4])
used7 = float(sys.argv[5]); r7h = float(sys.argv[6])
now = dt.datetime.now(dt.timezone.utc)
def iso(t): return t.isoformat(timespec="milliseconds").replace("+00:00", "Z")
tc = json.dumps({"timestamp": iso(now - dt.timedelta(minutes=3)), "type": "turn_context",
                 "payload": {"model": model, "effort": "medium"}})
ev = json.dumps({"timestamp": iso(now), "type": "event_msg", "payload": {"type": "token_count",
    "rate_limits": {"limit_id": "codex",
        "primary": {"used_percent": used5, "window_minutes": 300, "resets_at": int((now + dt.timedelta(hours=r5h)).timestamp())},
        "secondary": {"used_percent": used7, "window_minutes": 10080, "resets_at": int((now + dt.timedelta(hours=r7h)).timestamp())},
        "credits": {"has_credits": False}, "plan_type": "plus"}}})
open(path, "w", encoding="utf-8").write(tc + "\n" + ev + "\n")
EOF
rm -rf "$T/cxmk" "$T/cxmu"; mkdir -p "$T/cxmk/sessions/2026/11/02" "$T/cxmu/sessions/2026/11/02"
export CODEX_HOME; CODEX_HOME="$(native "$T/cxmk")"
$PY "$(native "$T/gen_rollout_tc.py")" "$(native "$T/cxmk/sessions/2026/11/02/rollout-0001.jsonl")" gpt-6.1-sol 30 2 20 168
out=$(cx_status); contains "$out" "GPT-6.1 Sol · 5h 30%" "codex: a known model is shown by its display name"
CODEX_HOME="$(native "$T/cxmu")"
$PY "$(native "$T/gen_rollout_tc.py")" "$(native "$T/cxmu/sessions/2026/11/02/rollout-0001.jsonl")" my-custom-model-7b 30 2 20 168
out=$(cx_status); contains "$out" "my-custom-model-7b · 5h 30%" "codex: an unknown model id is shown as-is"

# a turn_context scrolled out of the tail keeps the last seen model
rm -rf "$T/cxr"; mkdir -p "$T/cxr/sessions/2026/11/02"
export CODEX_HOME; CODEX_HOME="$(native "$T/cxr")"
f="$(native "$T/cxr/sessions/2026/11/02/rollout-0001.jsonl")"
$PY "$(native "$T/gen_rollout_tc.py")" "$f" gpt-6.1-sol 30 2 20 168
out=$(cx_status); contains "$out" "GPT-6.1 Sol · 5h 30%" "codex: model seen while the turn_context is still in the tail"
$PY - "$(native "$ORCH_HOME/codex_usage.json")" <<'EOF' && ok "codex: cache aged for the retention re-scan" || bad "codex: could not age the cache"
import datetime as dt, json, sys
p = sys.argv[1]
d = json.load(open(p, encoding="utf-8"))
for k, v in d.items():
    if isinstance(v, dict) and "updated" in v:
        v["updated"] = (dt.datetime.now().astimezone() - dt.timedelta(minutes=5)).isoformat(timespec="seconds")
json.dump(d, open(p, "w", encoding="utf-8"))
EOF
$PY - "$f" <<'EOF'
import datetime as dt, json, sys
now = dt.datetime.now(dt.timezone.utc)
def iso(t): return t.isoformat(timespec="milliseconds").replace("+00:00", "Z")
filler = "\n".join(json.dumps({"type": "noise", "i": i}) for i in range(12000)) + "\n"
ev = json.dumps({"timestamp": iso(now), "type": "event_msg", "payload": {"type": "token_count",
    "rate_limits": {"limit_id": "codex",
        "primary": {"used_percent": 40.0, "window_minutes": 300, "resets_at": int((now + dt.timedelta(hours=2)).timestamp())},
        "secondary": {"used_percent": 25.0, "window_minutes": 10080, "resets_at": int((now + dt.timedelta(days=7)).timestamp())},
        "plan_type": "plus"}}})
open(sys.argv[1], "a", encoding="utf-8").write(filler + ev + "\n")
EOF
out=$(cx_status); contains "$out" "GPT-6.1 Sol · 5h 40%" "codex: model retained after the turn_context scrolled out of the tail"

# a newer session on another model, its turn_context already out of the tail: its own model, not the last seen one
cat > "$T/long_rollout.py" <<'EOF'
import sys
path = sys.argv[1]
tc, ev = open(path, encoding="utf-8").read().splitlines()
filler = "\n".join('{"type": "noise", "i": %d}' % i for i in range(int(sys.argv[2])))
open(path, "w", encoding="utf-8").write(tc + "\n" + filler + "\n" + ev + "\n")
EOF
for n in 12000 100000; do                    # about 0.3 MB and 2.7 MB after the turn_context
  rm -rf "$T/cxl"; mkdir -p "$T/cxl/sessions/2026/11/02"; CODEX_HOME="$(native "$T/cxl")"
  rm -f "$ORCH_HOME/codex_usage.json"
  $PY "$(native "$T/gen_rollout_tc.py")" "$(native "$T/cxl/sessions/2026/11/02/rollout-0001.jsonl")" gpt-6.1-sol 30 2 20 168
  cx_status >/dev/null
  $PY - "$(native "$ORCH_HOME/codex_usage.json")" <<'EOF' || bad "codex: could not age the cache before the long session"
import json, sys
p = sys.argv[1]
d = json.load(open(p, encoding="utf-8"))
d.pop("scanning", None)
for v in d.values():
    if isinstance(v, dict) and "updated" in v:
        assert v["model"] == "gpt-6.1-sol", v
        v["updated"] = "2026-01-01T00:00:00+00:00"
json.dump(d, open(p, "w", encoding="utf-8"))
EOF
  f="$(native "$T/cxl/sessions/2026/11/02/rollout-0002.jsonl")"
  $PY "$(native "$T/gen_rollout_tc.py")" "$f" gpt-6.1-terra 40 2 25 168
  $PY "$(native "$T/long_rollout.py")" "$f" "$n"
  out=$(cx_status); contains "$out" "GPT-6.1 Terra · 5h 40%" "codex: a long session shows its own model, not the one seen before it ($n lines)"
done

# Codex's internal auto-review step writes turn_context events too: its model is not the one the operator works with
cat > "$T/gen_rollout_ar.py" <<'EOF'
import datetime as dt, json, sys
path = sys.argv[1]; models = sys.argv[2:]          # the turn_context models, in file order
now = dt.datetime.now(dt.timezone.utc)
def iso(t): return t.isoformat(timespec="milliseconds").replace("+00:00", "Z")
lines = [json.dumps({"timestamp": iso(now - dt.timedelta(minutes=10 - i)), "type": "turn_context",
                     "payload": {"model": m, "effort": "medium"}}) for i, m in enumerate(models)]
lines.append(json.dumps({"timestamp": iso(now), "type": "event_msg", "payload": {"type": "token_count",
    "rate_limits": {"limit_id": "codex",
        "primary": {"used_percent": 30.0, "window_minutes": 300, "resets_at": int((now + dt.timedelta(hours=2)).timestamp())},
        "secondary": {"used_percent": 20.0, "window_minutes": 10080, "resets_at": int((now + dt.timedelta(days=7)).timestamp())},
        "plan_type": "plus"}}}))
open(path, "w", encoding="utf-8").write("\n".join(lines) + "\n")
EOF
ar_home() { rm -rf "$T/$1"; mkdir -p "$T/$1/sessions/2026/11/02"; export CODEX_HOME; CODEX_HOME="$(native "$T/$1")"; }
ar_roll() { local h=$1; shift; $PY "$(native "$T/gen_rollout_ar.py")" "$(native "$T/$h/sessions/2026/11/02/rollout-0001.jsonl")" "$@"; }
ar_home cxar1; ar_roll cxar1 codex-auto-review
out=$(cx_status); contains "$out" "^Codex · 5h 30%" "codex: only the auto-review model in the rollout → just Codex"
lacks "$out" "auto-review" "codex: the auto-review model is not shown"
ar_home cxar2; ar_roll cxar2 gpt-6.1-sol codex-auto-review
out=$(cx_status); contains "$out" "GPT-6.1 Sol · 5h 30%" "codex: an auto-review turn after the real one keeps the real model"
lacks "$out" "auto-review" "codex: nothing of the auto-review turn shows after a real model"
ar_home cxar3; ar_roll cxar3 codex-auto-review my-custom-model-7b codex-auto-review
out=$(cx_status); contains "$out" "my-custom-model-7b · 5h 30%" "codex: the last real model is shown between auto-review turns"
ar_home cxar4; ar_roll cxar4 gpt-6.1-sol codex-auto-review gpt-6.1-terra
out=$(cx_status); contains "$out" "GPT-6.1 Terra · 5h 30%" "codex: a real model after an auto-review turn is shown"
# an entry saved by an older version holds the internal model: it is no model, on show and on every re-scan
rm -f "$ORCH_HOME/codex_usage.json"          # the seeding below touches every entry of the cache
ar_home cxar5; ar_roll cxar5 codex-auto-review
cx_status >/dev/null
$PY - "$(native "$ORCH_HOME/codex_usage.json")" <<'EOF' && ok "codex: stored entry set to the auto-review model" || bad "codex: could not seed the stored entry"
import json, sys
p = sys.argv[1]
d = json.load(open(p, encoding="utf-8"))
for k, v in d.items():
    if isinstance(v, dict) and "updated" in v:
        v["model"] = "codex-auto-review"
json.dump(d, open(p, "w", encoding="utf-8"))
EOF
out=$(cx_status); contains "$out" "^Codex · 5h 30%" "codex: a stored auto-review model is shown as no model"
lacks "$out" "auto-review" "codex: nothing of the stored auto-review model shows"
$PY - "$(native "$ORCH_HOME/codex_usage.json")" <<'EOF'
import datetime as dt, json, sys
p = sys.argv[1]
d = json.load(open(p, encoding="utf-8"))
for k, v in d.items():
    if isinstance(v, dict) and "updated" in v:
        v["updated"] = (dt.datetime.now().astimezone() - dt.timedelta(minutes=5)).isoformat(timespec="seconds")
json.dump(d, open(p, "w", encoding="utf-8"))
EOF
out=$(cx_status); contains "$out" "^Codex · 5h 30%" "codex: a re-scan with no real model leaves no model"
lacks "$(cat "$ORCH_HOME/codex_usage.json")" "auto-review" "codex: a re-scan drops the stored auto-review model"

# a missing week (only the five-hour window) leaves the week part out
rm -rf "$T/cxmw"; mkdir -p "$T/cxmw/sessions/2026/11/02"
export CODEX_HOME; CODEX_HOME="$(native "$T/cxmw")"
$PY "$(native "$T/gen_rollout.py")" "$(native "$T/cxmw/sessions/2026/11/02/rollout-0001.jsonl")" 30 2 40 -1
out=$(cx_status); contains "$out" "Codex · 5h 30%" "codex: five-hour shown without a week"
grep -q "week" <<<"$out" && bad "codex: week shown when missing: $out" || ok "codex: no week part when the week window is missing"

# the same compact mode texts as Claude, from the codex windows
rm -rf "$T/cxmo1" "$T/cxmo2" "$T/cxmo3"; mkdir -p "$T/cxmo1/sessions/2026/11/02" "$T/cxmo2/sessions/2026/11/02" "$T/cxmo3/sessions/2026/11/02"
$PY "$(native "$T/gen_rollout.py")" "$(native "$T/cxmo1/sessions/2026/11/02/rollout-0001.jsonl")" 10 2 95 168
$PY "$(native "$T/gen_rollout.py")" "$(native "$T/cxmo2/sessions/2026/11/02/rollout-0001.jsonl")" 95 2 20 168
$PY "$(native "$T/gen_rollout.py")" "$(native "$T/cxmo3/sessions/2026/11/02/rollout-0001.jsonl")" 10 2 15 143
export CODEX_HOME; CODEX_HOME="$(native "$T/cxmo1")"; out=$(cx_status)
contains "$out" "week 95%" "codex: over-reserve week in the line"
contains "$out" "tight: week over reserve" "codex: over-reserve mode text"
CODEX_HOME="$(native "$T/cxmo2")"; out=$(cx_status)
contains "$out" "tight: 5h" "codex: five-hour-tight mode text"
CODEX_HOME="$(native "$T/cxmo3")"; out=$(cx_status)
contains "$out" "→ ≈101% by [^ ]* · tight: week" "codex: the week's projection beside the window, not repeated in the mode text"

# a few minutes into a window its average is no projection: it needs 60 minutes of the window behind it, while a used
# share at the reserve is TIGHT at once
cx_early() {     # NAME USED_5H MINUTES_INTO_THE_WINDOW
  rm -rf "$T/$1"; mkdir -p "$T/$1/sessions/2026/11/02"
  export CODEX_HOME; CODEX_HOME="$(native "$T/$1")"
  $PY "$(native "$T/gen_rollout.py")" "$(native "$T/$1/sessions/2026/11/02/rollout-0001.jsonl")" "$2"       "$($PY -c "print((300 - $3) / 60)")" 2 168
}
cx_early cxe1 15 5
out=$($ORCH status); contains "$(flat "$out")" "Codex subscription.*5-hour window 15% used" "codex: 15% used 5 min after a reset is in the line"
lacks "$out" "TIGHT" "codex: 15% used 5 min after a reset is not TIGHT"
out=$(cx_status); contains "$out" "Codex · 5h 15%" "codex: 15% used 5 min after a reset in the compact text"
lacks "$out" "tight" "codex: 15% used 5 min after a reset has no mode in the compact text"
cx_early cxe2 50 55
out=$($ORCH status); lacks "$out" "TIGHT" "codex: 50% used 55 min in is still too early to project"
cx_early cxe3 50 65
out=$($ORCH status); contains "$(flat "$out")" "Codex subscription — TIGHT .*treat Codex as low" "codex: 50% used 65 min in projects past the reserve → TIGHT"
out=$(cx_status); contains "$out" "tight: 5h" "codex: the projection past the reserve in the compact text"
cx_early cxe4 80 120
out=$($ORCH status); contains "$(flat "$out")" "Codex subscription — TIGHT .*treat Codex as low" "codex: 80% used two hours in → TIGHT"
out=$(cx_status); contains "$out" "tight: 5h" "codex: 80% used two hours in, compact text"
cx_early cxe5 95 10
out=$($ORCH status); contains "$(flat "$out")" "Codex subscription — TIGHT .*treat Codex as low" "codex: 95% used 10 min in → TIGHT at once"
out=$(cx_status); contains "$out" "tight: 5h" "codex: 95% used 10 min in, compact text"

# a measurement older than the freshness constant is marked stale on the codex line too
rm -rf "$T/cxs"; mkdir -p "$T/cxs/sessions/2026/11/02"
export CODEX_HOME; CODEX_HOME="$(native "$T/cxs")"
$PY "$(native "$T/gen_rollout.py")" "$(native "$T/cxs/sessions/2026/11/02/rollout-0001.jsonl")" 30 2 20 168
cx_status >/dev/null
$PY - "$(native "$ORCH_HOME/codex_usage.json")" <<'EOF' && ok "codex: measurement aged for the stale check" || bad "codex: could not age the measurement"
import datetime as dt, json, sys
p = sys.argv[1]
d = json.load(open(p, encoding="utf-8"))
for k, v in d.items():
    if isinstance(v, dict):
        for w in ("five_hour", "seven_day"):
            if isinstance(v.get(w), dict) and "measured" in v[w]:
                v[w]["measured"] = (dt.datetime.now().astimezone() - dt.timedelta(minutes=25)).isoformat(timespec="seconds")
json.dump(d, open(p, "w", encoding="utf-8"))
EOF
out=$(cx_status); contains "$out" "stale:" "codex: a stale measurement is marked"
contains "$out" "5h 30% → ≈5[0-9]% by [0-9][0-9]:[0-9][0-9] · .*stale: 2[0-9]m" "codex: a stale measurement keeps its projection beside the window, with its age"
out=$($ORCH status); contains "$(flat "$out")" "measured [^,]*, [2-5][0-9]m ago · stale: the next Codex run refreshes it" "codex: the budget line says how old a stale measurement is and what refreshes it"

# an old figure is asked of Codex itself (codex app-server, which runs no model): a week that was reset early shows
cat > "$T/cx_old.py" <<'EOF'
import datetime as dt, json              # a log written 3 days ago, its week still open
now = dt.datetime.now(dt.timezone.utc); then = now - dt.timedelta(days=3)
print(json.dumps({"timestamp": then.isoformat(timespec="milliseconds").replace("+00:00", "Z"), "type": "event_msg",
    "payload": {"type": "token_count", "rate_limits": {"plan_type": "plus",
        "primary": {"used_percent": 0.0, "window_minutes": 300, "resets_at": int((then + dt.timedelta(hours=5)).timestamp())},
        "secondary": {"used_percent": 95.0, "window_minutes": 10080, "resets_at": int((now + dt.timedelta(hours=10)).timestamp())}}}}))
EOF
cxq_home() {
  rm -rf "$T/cxq" "$T/cxqh"; mkdir -p "$T/cxq/sessions/2026/11/02" "$T/cxqh"
  export CODEX_HOME; CODEX_HOME="$(native "$T/cxq")"
  $PY "$(native "$T/cx_old.py")" > "$T/cxq/sessions/2026/11/02/rollout-0001.jsonl"; : > "$FAKE_LOG"
}
cxq() { ORCH_HOME="$(native "$T/cxqh")" ORCH_CODEX_LIMITS="${CXQ:-on}" $ORCH "$@"; }
cxq_asked() { grep -c "^ARGS: app-server" "$FAKE_LOG"; }
cxq_home
out=$(CXQ=off cxq status); contains "$out" "week *95% now" "codex limits: ORCH_CODEX_LIMITS=off shows the old figure"
[[ "$(cxq_asked)" == 0 ]] && ok "…and asks nothing" || bad "ORCH_CODEX_LIMITS=off: Codex was asked"
out=$(FAKE_CODEX_LIMITS=2,4,3,160 cxq status)
contains "$out" "week *3% " "codex limits: orch status asks when the figure is old and shows the week that was reset early"
lacks "$out" "stale: the next Codex" "…as a fresh figure"
contains "$out" "Codex subscription — OK" "…so Codex is no longer TIGHT"
[[ "$(cxq_asked)" == 1 ]] && ok "…with one question" || bad "codex limits: $(cxq_asked) questions"
out=$(FAKE_CODEX_LIMITS=50,4,60,160 cxq status); contains "$out" "week *3% " "codex limits: a fresh figure is not asked about again"
$PY - "$(native "$T/cxqh/codex_usage.json")" <<'EOF'
import json, sys
p = sys.argv[1]; d = json.load(open(p, encoding="utf-8"))
for v in d.values():
    if isinstance(v, dict) and "updated" in v:
        v["updated"] = "2026-01-01T00:00:00+00:00"
json.dump(d, open(p, "w", encoding="utf-8"))
EOF
out=$(CXQ=off cxq status); contains "$out" "week *3% " "codex limits: a later scan of the older logs does not bring the old figure back"
$PY "$(native "$T/gen_rollout.py")" "$(native "$T/cxq/sessions/2026/11/02/rollout-0002.jsonl")" 12 4 7 160
$PY - "$(native "$T/cxqh/codex_usage.json")" <<'EOF'
import json, sys
p = sys.argv[1]; d = json.load(open(p, encoding="utf-8"))
for v in d.values():
    if isinstance(v, dict) and "updated" in v:
        v["updated"] = "2026-01-01T00:00:00+00:00"
json.dump(d, open(p, "w", encoding="utf-8"))
EOF
out=$(CXQ=off cxq status); contains "$out" "week *7% " "codex limits: a run's newer log replaces the answer"
out=$(FAKE_CODEX_LIMITS=20,4,9,160 cxq quota refresh); rc=$?
[[ $rc == 0 ]] && contains "$out" "week *9% " "orch quota refresh asks at once and shows the answer"
cxq_home
out=$(FAKE_CODEX_LIMITS=fail cxq status); contains "$out" "week *95% now" "codex limits: no answer keeps the known figure, with its age"
contains "$(flat "$out")" "3d ago · stale" "…with its age"
FAKE_CODEX_LIMITS=2,4,3,160 cxq status >/dev/null
[[ "$(cxq_asked)" == 1 ]] && ok "codex limits: after a failed question the next waits" || bad "codex limits: asked $(cxq_asked) times after a failure"
FAKE_CODEX_LIMITS=fail cxq quota refresh >/dev/null 2>"$T/cxq.err"; rc=$?
[[ $rc == 1 ]] && grep -q "did not give its limits" "$T/cxq.err" && ok "orch quota refresh says that Codex did not answer" || bad "quota refresh on a failure: rc=$rc $(cat "$T/cxq.err")"
cxq_home
FAKE_CODEX_LIMITS=2,4,3,160 ORCH_WORKER=1 cxq quota refresh --quiet; rc=$?
[[ $rc == 0 && "$(cxq_asked)" == 0 ]] && ok "codex limits: an executor asks nothing" || bad "an executor asked Codex (rc=$rc)"
cx_status_q() { printf '{"workspace":{"current_dir":"%s"}}' "$(native "$REPO")" | cxq statusline; }
FAKE_CODEX_LIMITS=2,4,3,160 cx_status_q >/dev/null
[[ "$(cxq_asked)" == 0 ]] && ok "codex limits: the status line never asks" || bad "the status line asked Codex"
# a prompt starts the question detached and goes on; the figure is there a moment later
printf '{"session_id":"cxq-1","cwd":"%s"}' "$(native "$REPO")" | FAKE_CODEX_LIMITS=2,4,3,160 cxq hook user-prompt >/dev/null
for _ in $(seq 60); do grep -q '"used": 3.0' "$T/cxqh/codex_usage.json" 2>/dev/null && break; sleep 0.5; done
grep -q '"used": 3.0' "$T/cxqh/codex_usage.json" && ok "codex limits: a prompt with an old figure asks in the background" || bad "the hook brought no figure"
# while Codex takes its time the shared lock is free: hooks wait for it 1.5 s only and would lose their events
cxq_home
FAKE_CODEX_LIMITS=hang cxq quota refresh --quiet & cxq_pid=$!
for _ in $(seq 60); do [[ "$(cxq_asked)" == 1 ]] && break; sleep 0.25; done
$PY - "$(native "$PLUGIN/bin/orch")" "$(native "$T/cxqh")" <<'EOF' && ok "codex limits: no lock is held while Codex answers" || bad "codex limits: the lock is held during the question"
import importlib.machinery, importlib.util, os, sys
os.environ["ORCH_HOME"] = sys.argv[2]
loader = importlib.machinery.SourceFileLoader("cx_lock", sys.argv[1])
m = importlib.util.module_from_spec(importlib.util.spec_from_loader("cx_lock", loader)); loader.exec_module(m)
with m.state_lock(m.ORCH_HOME / ".state.lock", wait=1):
    pass
EOF
[[ "$(cxq_asked)" == 1 ]] && ok "…and it was being asked" || bad "codex limits: the hanging question was not asked"
wait "$cxq_pid"; expect_rc 0 $? "codex limits: --quiet exits 0 without an answer"
# a profile with its own Codex config layer: app-server takes no --profile, so nothing is asked
cxq_home; cxq profile set codex layered --codex-profile other >/dev/null && cxq profile use codex layered --default >/dev/null
FAKE_CODEX_LIMITS=2,4,3,160 cxq status >/dev/null
[[ "$(cxq_asked)" == 0 ]] && ok "codex limits: a profile with --codex-profile is not asked about" || bad "codex limits: asked for a --codex-profile"
# Codex that hangs is stopped on the timeout
$PY - "$(native "$PLUGIN/bin/orch")" "$(native "$T/cxqh2")" <<'EOF' && ok "codex limits: a hanging Codex is stopped on the timeout" || bad "codex limits: the timeout"
import importlib.machinery, importlib.util, os, sys, time
os.environ.update(ORCH_HOME=sys.argv[2], ORCH_CODEX_LIMITS="on", FAKE_CODEX_LIMITS="hang")
loader = importlib.machinery.SourceFileLoader("cx_orch", sys.argv[1])
m = importlib.util.module_from_spec(importlib.util.spec_from_loader("cx_orch", loader)); loader.exec_module(m)
m.CODEX_ASK_TIMEOUT = 3
t = time.time()
assert m.codex_ask_limits(m.resolve_profile("codex", m.project_dir()), m.project_dir()) is None
assert time.time() - t < 15, time.time() - t
EOF

# Codex profile off → no line even with data
rm -rf "$T/cxoff"; mkdir -p "$T/cxoff/sessions/2026/11/02"
export CODEX_HOME; CODEX_HOME="$(native "$T/cxoff")"
$PY "$(native "$T/gen_rollout.py")" "$(native "$T/cxoff/sessions/2026/11/02/rollout-0001.jsonl")" 81 2 20 168
out=$(cx_status); contains "$out" "Codex · 5h 81%" "codex: data present before switching off"
$ORCH profile use codex off >/dev/null
out=$(cx_status); grep -q "Codex" <<<"$out" && bad "codex: line shown while the profile is off: $out" || ok "codex: profile off → no line"
out=$($ORCH status); grep -q "Codex subscription" <<<"$out" && bad "codex: status line while the profile is off" || ok "codex: profile off → no Codex status line"
rm -f "$ORCH_HOME/profiles.json"

# ── an early reset: the week falls before its own reset time, detected from the fall, shown once, lifts automatic blocks
res_out=$($PY -B - "$(native "$PLUGIN/bin/orch")" "$(native "$T/cxres")" <<'CODEX_RESET_TEST'
import contextlib, datetime as dt, importlib.machinery, importlib.util, json, os, sys, traceback
from pathlib import Path
from unittest import mock

orch, base = sys.argv[1], Path(sys.argv[2])
try:
    sys.stdout.reconfigure(encoding="utf-8", errors="replace")
except Exception:
    pass
home, proj, cxA, cxB = base / "home", base / "proj", base / "codexA", base / "codexB"
for d in (home, proj, cxA, cxB):
    d.mkdir(parents=True, exist_ok=True)
os.environ.update(ORCH_HOME=str(home), ORCH_PROJECT_DIR=str(proj), CODEX_HOME=str(cxA), ORCH_CODEX_LIMITS="off",
                  ORCH_BALANCE="off", ORCH_TELEGRAM="off")
for var in ("ORCH_PROFILES", "ORCH_WORKER", "ORCH_LEAD", "ORCH_LEAD_PRIVATE"):
    os.environ.pop(var, None)
loader = importlib.machinery.SourceFileLoader("cx_reset", orch)
m = importlib.util.module_from_spec(importlib.util.spec_from_loader("cx_reset", loader))
loader.exec_module(m)
LOCAL = dt.datetime.now().astimezone().tzinfo
BASE_T = dt.datetime(2026, 12, 28, 12, 0, tzinfo=LOCAL)
clock = [BASE_T]
m.now = lambda: clock[0]

def check(name, fn):
    try:
        fn()
        print("OK " + name)
    except Exception:
        print("NO " + name + " :: " + traceback.format_exc().replace("\n", " | "))

def fresh_home(name):
    d = base / name
    d.mkdir(parents=True, exist_ok=True)
    return str(d)

def store(home_path, at, five, week, five_reset, week_reset, **kw):
    return m.codex_store(home_path, at, {
        300: {"used": float(five), "resets_at": m.iso(five_reset)},
        10080: {"used": float(week), "resets_at": m.iso(week_reset)}}, "plus", None, **kw)

def two_stores(home_path, old_week, new_week, old_five=10.0, new_five=10.0, old_reset_in=None, new_reset_in=None):
    t0 = BASE_T
    clock[0] = t0
    old_reset = t0 + (old_reset_in if old_reset_in is not None else dt.timedelta(days=7))
    store(home_path, t0, old_five, old_week, t0 + dt.timedelta(hours=2), old_reset)
    t1 = t0 + dt.timedelta(minutes=10)
    clock[0] = t1
    new_reset = t1 + (new_reset_in if new_reset_in is not None else dt.timedelta(days=7))
    entry = store(home_path, t1, new_five, new_week, t1 + dt.timedelta(hours=2), new_reset)
    return t0, t1, entry


def drop_four():
    h = fresh_home("cx_drop4")
    _, _, e = two_stores(h, 45, 41)
    assert "reset" not in e, e


def drop_five():
    h = fresh_home("cx_drop5")
    t0, t1, e = two_stores(h, 45, 40)
    r = e.get("reset")
    assert isinstance(r, dict), e
    assert r.get("at") == m.iso(t1) and r.get("after") == m.iso(t0), r
    assert float(r.get("from")) == 45.0 and float(r.get("to")) == 40.0, r


def unstarted_window():
    """Codex, asked, says 0% with a reset 5 hours from then: no request has begun the window, so no reset time is shown.
    The same figures in a run's log are a window that run has just begun."""
    h = fresh_home("cx_unstarted")

    def shown(used, five_reset_in, later=0, asked=True):
        clock[0] = BASE_T
        store(h, BASE_T, used, 20, BASE_T + dt.timedelta(seconds=five_reset_in), BASE_T + dt.timedelta(days=5),
              asked=asked)
        clock[0] = BASE_T + dt.timedelta(minutes=later)
        with mock.patch.object(m, "codex_home", lambda *a, **k: h):
            mode, block = m.codex_block()
            entry = m.codex_state()[2]
            return mode, m.status_text([block], width=None), m.status_html([block]), m.codex_status_part(), \
                m.codex_projections(entry)

    five = 5 * 3600
    for off, later in ((0, 0), (90, 0), (-90, 0), (0, 15)):
        mode, text, phone, line, proj = shown(0, five + off, later)
        assert mode == "normal" and "\n   5-hour window   0% used, not started: 5 hours from the first request\n" in text, text
        assert "\n5h window: not started\n" in phone and "5h 0% not started · week 20%" in line, (phone, line)
        assert "five_hour" not in proj and "17:0" not in text + phone + line, (proj, text)
        assert "\n   week            20%" in text and "\nWeek: 20%" in phone, text
    # begun: its reset is fixed, so it lies less than 5 hours from a later measurement; or something is used
    for used, reset_in, asked in ((0, five - 91, True), (0, five - 1800, True), (0, five + 91, True), (1, five, True),
                                  (0, five, False)):
        mode, text, phone, line, _ = shown(used, reset_in, asked=asked)
        assert "not started" not in text + phone + line, (used, reset_in, text)
        assert "%d%% used, resets " % used in text and "5h %d%% until " % used in line, (text, line)
    # the mark is the answer's own: an older log does not take it away, a later log's figures do not have it
    clock[0] = BASE_T + dt.timedelta(minutes=30)
    later, reset, week = clock[0], clock[0] + dt.timedelta(hours=5), BASE_T + dt.timedelta(days=5)
    with mock.patch.object(m, "codex_ask_limits", lambda prof, where: (
            {300: {"used": 0.0, "resets_at": m.iso(reset)}, 10080: {"used": 20.0, "resets_at": m.iso(week)}}, "plus")):
        assert m.codex_ask_and_store(h, None)
    assert m.codex_unstarted(m.read_codex_cache(h)[1]), "Codex's own answer"
    assert m.codex_unstarted(store(h, BASE_T + dt.timedelta(minutes=5), 3, 20, reset, week)), "an older log changes nothing"
    clock[0] = later + dt.timedelta(minutes=1)
    assert not m.codex_unstarted(store(h, clock[0], 0, 20, clock[0] + dt.timedelta(hours=5), week)), "a run began it"


def natural_reset():
    h = fresh_home("cx_natural")
    _, _, e = two_stores(h, 90, 0, old_reset_in=dt.timedelta(minutes=5))
    assert "reset" not in e, e


def out_of_order():
    h = fresh_home("cx_ooo")
    t0, t1, e = two_stores(h, 45, 40)
    r = e.get("reset")
    assert r, e
    older = t0 - dt.timedelta(minutes=5)
    clock[0] = t1
    e2 = store(h, older, 50, 95, older + dt.timedelta(hours=2), t1 + dt.timedelta(days=7))
    assert float(e2["seven_day"]["used"]) == 40.0, e2
    assert e2.get("reset", {}).get("at") == r["at"], e2
    h2 = fresh_home("cx_ooo2")
    clock[0] = t0
    store(h2, t0, 10, 45, t0 + dt.timedelta(hours=2), t0 + dt.timedelta(days=7))
    e3 = store(h2, t0 - dt.timedelta(minutes=5), 50, 95, t0 + dt.timedelta(hours=1), t0 + dt.timedelta(days=7))
    assert "reset" not in e3, e3


def no_week_keeps_reset():
    h = fresh_home("cx_noweek")
    _, t1, e = two_stores(h, 45, 40)
    r = e.get("reset")
    assert r, e
    clock[0] = t1 + dt.timedelta(minutes=5)
    e2 = m.codex_store(h, clock[0], {300: {"used": 20.0, "resets_at": m.iso(clock[0] + dt.timedelta(hours=2))}},
                       "plus", None)
    assert "seven_day" not in e2, e2
    assert e2.get("reset", {}).get("at") == r["at"], e2


def carry_and_expire():
    h = fresh_home("cx_carry")
    _, t1, e = two_stores(h, 45, 40)
    r = e.get("reset")
    assert r, e
    clock[0] = t1 + dt.timedelta(minutes=20)
    e2 = store(h, clock[0], 12, 42, clock[0] + dt.timedelta(hours=2), clock[0] + dt.timedelta(days=7))
    assert e2.get("reset", {}).get("at") == r["at"], e2
    clock[0] = t1 + dt.timedelta(hours=24, minutes=1)
    e3 = store(h, clock[0], 12, 43, clock[0] + dt.timedelta(hours=2), clock[0] + dt.timedelta(days=7))
    assert "reset" not in e3, e3
    assert m.codex_reset_of(e, t=clock[0]) is None


def sessions_told_once():
    h = fresh_home("cx_ev_sessions")
    os.environ["CODEX_HOME"] = h
    t0 = BASE_T
    t1 = t0 + dt.timedelta(minutes=10)
    clock[0] = t0
    store(h, t0, 10, 45, t0 + dt.timedelta(hours=2), t0 + dt.timedelta(days=7))
    assert m.codex_event("s1", announce=False) is None
    assert m.codex_event("s2", announce=False) is None
    clock[0] = t1
    store(h, t1, 10, 0, t1 + dt.timedelta(hours=2), t1 + dt.timedelta(days=7))
    clock[0] = t1
    e1 = m.codex_event("s1")
    assert e1 is not None and "the week went back from 45% to 0%" in e1, repr(e1)
    assert m.codex_event("s1") is None
    e2 = m.codex_event("s2")
    assert e2 is not None and "the week went back from 45% to 0%" in e2, repr(e2)
    assert m.codex_event("s2") is None
    assert m.codex_event("s3", announce=False) is None          # starts later: no event, told already
    assert m.codex_event("s3") is None
    mode, block = m.codex_block()
    assert "the week went back from 45% to 0%" in m.status_text([block], width=None), mode
    snap = json.loads(m.CODEX_USAGE_FILE.read_text(encoding="utf-8"))
    assert isinstance(snap.get("resets_told"), dict) and len(snap["resets_told"]) == 3, snap.get("resets_told")
    assert "cx_ev_sessions" in json.dumps(snap["resets_told"]), snap["resets_told"]


def mode_and_reset_one_event():
    h = fresh_home("cx_ev_mode")
    os.environ["CODEX_HOME"] = h
    t0 = BASE_T
    t1 = t0 + dt.timedelta(minutes=10)
    clock[0] = t0
    store(h, t0, 10, 95, t0 + dt.timedelta(hours=2), t0 + dt.timedelta(days=7))     # TIGHT
    assert m.codex_event("s4", announce=False) is None
    clock[0] = t1
    store(h, t1, 0, 0, t1 + dt.timedelta(hours=2), t1 + dt.timedelta(days=7))       # reset to OK
    clock[0] = t1
    e = m.codex_event("s4")
    assert isinstance(e, m.EventText) and len(e.blocks) == 1, repr(e)
    assert "the week went back from 95% to 0%" in e and "Codex subscription — OK" in e, str(e)
    assert str(e).count("Codex subscription") == 1, str(e)
    assert m.codex_event("s4") is None


def accounts_isolated():
    hA, hB = fresh_home("cx_acc_a"), fresh_home("cx_acc_b")
    t0 = BASE_T
    t1 = t0 + dt.timedelta(minutes=10)
    for h in (hA, hB):
        os.environ["CODEX_HOME"] = h
        clock[0] = t0
        store(h, t0, 10, 45, t0 + dt.timedelta(hours=2), t0 + dt.timedelta(days=7))
    clock[0] = t1
    for h in (hA, hB):
        os.environ["CODEX_HOME"] = h
        store(h, t1, 10, 0, t1 + dt.timedelta(hours=2), t1 + dt.timedelta(days=7))
    clock[0] = t1
    os.environ["CODEX_HOME"] = hA
    assert m.codex_event("same") is not None
    assert m.codex_event("same") is None
    os.environ["CODEX_HOME"] = hB
    assert m.codex_event("same") is not None, "another account's reset was taken as told"
    assert m.codex_event("same") is None
    os.environ["CODEX_HOME"] = hA
    assert m.codex_event("same") is None
    snap = json.loads(m.CODEX_USAGE_FILE.read_text(encoding="utf-8"))
    told = snap.get("resets_told") if isinstance(snap.get("resets_told"), dict) else {}
    same_keys = [k for k in told if k.endswith("\nsame")]
    assert len(same_keys) == 2 and len(set(same_keys)) == 2, told


def block_rows():
    h = fresh_home("cx_rows")
    os.environ["CODEX_HOME"] = h
    t0, t1, _ = two_stores(h, 45, 0)
    clock[0] = t1
    mode, block = m.codex_block()
    assert mode == "normal", mode
    text = m.status_text([block], width=None)
    local0, local1 = t0.astimezone(), t1.astimezone()
    span = ((local0.strftime("%H:%M"), local1.strftime("%H:%M")) if local0.date() == local1.date()
            else (m.watch_clock(local0), m.watch_clock(local1)))
    want = "the week went back from 45%% to 0%%, seen %s (between %s and %s)" % (
        m.watch_clock(t1), span[0], span[1])
    assert want in text, (want, text)
    phone = "limits reset: week 45%% → 0%%, seen %s" % local1.strftime("%H:%M")
    assert phone in m.status_html([block]), (phone, m.status_html([block]))
    part = m.codex_status_part()
    assert part and "reset" not in part and "went back" not in part, part


def availability_lifting():
    m.write_json(m.PROFILES_FILE, {"providers": {"codex": {"profiles": {"work": {"home": str(cxB)}}}},
                                   "projects": {}, "project_rules": {}})
    os.environ["CODEX_HOME"] = str(cxA)
    t0 = BASE_T
    t1 = t0 + dt.timedelta(minutes=10)
    before = t1 - dt.timedelta(minutes=5)
    row = lambda status, source, at: {"status": status, "until": None, "note": None,
                                      "set_at": m.iso(at), "source": source}
    m.write_json(m.AVAIL_FILE, {"entries": {
        "codex": row("exhausted", "auto", before),
        "codex/astra": row("exhausted", "auto", before),
        "codex/sol": row("exhausted", "manual", before),
        "codex/busy": row("busy", "auto", before),
        "codex/disabled": row("disabled", "auto", before),
        "codex/low": row("low", "auto", before),
        "codex/late": row("exhausted", "auto", t1),
        "codex@work": row("exhausted", "auto", before),
        "codex@work/sol": row("exhausted", "auto", before),
        "deepseek": row("exhausted", "auto", before),
    }})
    clock[0] = t0
    store(str(cxA), t0, 50, 95, t0 + dt.timedelta(hours=2), t0 + dt.timedelta(days=7))
    clock[0] = t1
    e = m.codex_store(str(cxA), t1, {
        300: {"used": 10.0, "resets_at": m.iso(t1 + dt.timedelta(hours=2))},
        10080: {"used": 20.0, "resets_at": m.iso(t1 + dt.timedelta(days=7))}}, "plus", None)
    left = json.loads(m.AVAIL_FILE.read_text(encoding="utf-8"))["entries"]
    assert "codex" not in left and "codex/astra" not in left, sorted(left)
    for keep in ("codex/sol", "codex/busy", "codex/disabled", "codex/low", "codex/late", "codex@work",
                 "codex@work/sol", "deepseek"):
        assert keep in left, (keep, sorted(left))
    assert sorted(e["reset"].get("lifted") or []) == ["codex", "codex/astra"], e.get("reset")
    clock[0] = t1
    _, block = m.codex_block()
    text = m.status_text([block], width=None)
    assert 'the recorded "exhausted" of codex' in text and "codex, codex/astra" in text, text
    ev = m.codex_event("lift-session")
    assert ev is not None and "lifted" in ev and "codex, codex/astra" in ev, repr(ev)


def no_lift_when_window_high():
    h = fresh_home("cx_high")
    os.environ["CODEX_HOME"] = h
    t0 = BASE_T
    t1 = t0 + dt.timedelta(minutes=10)
    before = t1 - dt.timedelta(minutes=5)
    m.write_json(m.AVAIL_FILE, {"entries": {"codex": {
        "status": "exhausted", "until": None, "note": None, "set_at": m.iso(before), "source": "auto"}}})
    clock[0] = t0
    store(h, t0, 50, 100, t0 + dt.timedelta(hours=2), t0 + dt.timedelta(days=7))
    clock[0] = t1
    e = store(h, t1, 50, 95, t1 + dt.timedelta(hours=2), t1 + dt.timedelta(days=7))
    assert e.get("reset") and not e["reset"].get("lifted"), e
    left = json.loads(m.AVAIL_FILE.read_text(encoding="utf-8"))["entries"]
    assert "codex" in left, left


def lift_failure_keeps_measurement():
    h = fresh_home("cx_bad")
    os.environ["CODEX_HOME"] = h
    m.AVAIL_FILE.write_text("not json", encoding="utf-8")
    t0 = BASE_T
    t1 = t0 + dt.timedelta(minutes=10)
    clock[0] = t0
    store(h, t0, 50, 95, t0 + dt.timedelta(hours=2), t0 + dt.timedelta(days=7))
    clock[0] = t1
    e = store(h, t1, 10, 20, t1 + dt.timedelta(hours=2), t1 + dt.timedelta(days=7))
    assert "reset" in e and float(e["seven_day"]["used"]) == 20.0, e
    snap = json.loads(m.CODEX_USAGE_FILE.read_text(encoding="utf-8"))
    assert snap[h]["reset"]["at"] == m.iso(t1), snap[h]


check("codex reset: a drop of 4 points before the reset time gives none", drop_four)
check("codex reset: a drop of 5 points records from, to, at and after", drop_five)
check("codex 5-hour window not begun: said so, with no reset time or projection; a begun one keeps its reset", unstarted_window)
check("codex reset: the natural weekly reset gives none", natural_reset)
check("codex reset: an out-of-order older reading never creates one and keeps the record", out_of_order)
check("codex reset: a reading without the week keeps the record", no_week_keeps_reset)
check("codex reset: carried over by later stores, dropped after 24 hours", carry_and_expire)
check("codex reset: two sessions told once each, a later session sees the row without an event", sessions_told_once)
check("codex reset: a mode change and a reset together make one event", mode_and_reset_one_event)
check("codex reset: accounts (homes) do not tell each other's reset", accounts_isolated)
check("codex reset: the reset row and phone line, not in the compact status line", block_rows)
check("codex reset: automatic exhausted blocks of this account are lifted, manual and other accounts stay",
      availability_lifting)
check("codex reset: nothing is lifted while a window stands at 90% or more", no_lift_when_window_high)
check("codex reset: a failed lift keeps the measurement", lift_failure_keeps_measurement)

# ── a daily reset the operator recorded (orch promo daily codex): the week's end, the missed row and SURPLUS ──
DAILY_RESET = dt.datetime(2027, 1, 3, 0, 0, tzinfo=LOCAL)
DAILY_UNTIL = dt.datetime(2027, 1, 4, 9, 0, tzinfo=LOCAL)

def daily_rec(at="02:00", added=None, until=None, note=None):
    return {"provider": "codex", "at": at, "until": m.promo_iso(until or DAILY_UNTIL), "note": note,
            "added": m.promo_iso(added)}

def hist(*rows):
    return [[m.iso(ts), float(u), m.iso(r)] for ts, u, r in rows]

def write_daily(rec):
    if rec is None:
        with contextlib.suppress(FileNotFoundError):
            m.PROMO_FILE.unlink()
        return
    m.write_json(m.PROMO_FILE, {"version": 1, "windows": [], "resets": [], "daily": [rec]})

def daily_entry(home_path, used, reset, measured, history, five=10.0, five_h=2.0):
    entry = {"five_hour": {"used": float(five), "resets_at": m.iso(measured + dt.timedelta(hours=five_h)),
                           "measured": m.iso(measured)},
             "seven_day": {"used": float(used), "resets_at": m.iso(reset), "measured": m.iso(measured)},
             "week_history": history, "updated": m.iso(measured)}
    m.write_json(m.CODEX_USAGE_FILE, {home_path: entry})
    os.environ["CODEX_HOME"] = home_path
    return entry

def surplus_setup(name, t0, week_used=8.0, five=10.0, measured=None):
    h = fresh_home(name)
    clock[0] = t0
    write_daily(daily_rec(added=t0 - dt.timedelta(hours=13)))
    meas = measured or t0
    hst = hist((meas - dt.timedelta(hours=24), week_used - 8, DAILY_RESET),
               (meas - dt.timedelta(hours=12), week_used - 4, DAILY_RESET),
               (meas, week_used, DAILY_RESET))
    daily_entry(h, week_used, DAILY_RESET, meas, hst, five=five)
    return h


def daily_end_pure():
    t = dt.datetime(2026, 12, 28, 3, 0, tzinfo=LOCAL)
    added = t - dt.timedelta(hours=15)
    rec = daily_rec(added=added)
    P = dt.datetime(2026, 12, 28, 2, 0, tzinfo=LOCAL)
    nextd = dt.datetime(2026, 12, 29, 2, 0, tzinfo=LOCAL)
    # the reset was seen: a fall at or after P - 6 h
    h = hist((P - dt.timedelta(hours=2), 45, DAILY_RESET), (P + dt.timedelta(minutes=10), 0, DAILY_RESET))
    assert m.codex_daily_week_end(rec, h, t, t, DAILY_RESET) == (nextd, "daily", False)
    # … or the week stood under CODEX_RESET_DROP at P (nothing to see)
    h2 = hist((P - dt.timedelta(hours=2), 2, DAILY_RESET), (P + dt.timedelta(minutes=10), 1, DAILY_RESET))
    assert m.codex_daily_week_end(rec, h2, t, t, DAILY_RESET) == (nextd, "daily", False)
    # not seen, P less than 3 hours ago: still expected, end P + 3 h
    h3 = hist((P - dt.timedelta(hours=2), 20, DAILY_RESET), (P + dt.timedelta(minutes=50), 22, DAILY_RESET))
    assert m.codex_daily_week_end(rec, h3, t, t, DAILY_RESET) == (
        P + dt.timedelta(hours=3), "daily", False)
    # not seen, a measurement 3 h or more after P: missed, the natural reset until a fall is seen again
    t4 = P + dt.timedelta(hours=4)
    assert m.codex_daily_week_end(rec, h3, t4, t4, DAILY_RESET) == (DAILY_RESET, "natural", True)
    h4 = h3 + [[m.iso(P + dt.timedelta(hours=3.5)), 0.0, m.iso(DAILY_RESET)]]
    assert m.codex_daily_week_end(rec, h4, t4, t4, DAILY_RESET) == (nextd, "daily", False)
    # not seen and no measurement since P: nobody knows, the next daily moment
    assert m.codex_daily_week_end(rec, h3, P - dt.timedelta(minutes=30), t4, DAILY_RESET) == (
        nextd, "daily", False)
    # the next daily moment after the natural reset, or at/after until, does not end the week
    assert m.codex_daily_week_end(rec, h, t, t, nextd) == (nextd, "natural", False)
    short = daily_rec(added=added, until=P + dt.timedelta(hours=5))
    assert m.codex_daily_week_end(short, h, t, t, DAILY_RESET) == (DAILY_RESET, "natural", False)
    assert m.codex_daily_week_end(daily_rec(added=added, until=t), h, t, t, DAILY_RESET) is None
    # before the first expected moment after the record was added: the next daily moment
    t0 = dt.datetime(2026, 12, 28, 1, 0, tzinfo=LOCAL)
    assert m.codex_daily_week_end(rec, [], t0, t0, DAILY_RESET) == (
        dt.datetime(2026, 12, 28, 2, 0, tzinfo=LOCAL), "daily", False)


def daily_block_and_compact():
    h = fresh_home("cx_daily_block")
    t0 = dt.datetime(2026, 12, 28, 1, 0, tzinfo=LOCAL)
    clock[0] = t0
    write_daily(daily_rec(added=t0 - dt.timedelta(hours=13)))
    hst = hist((t0 - dt.timedelta(hours=24), 60, DAILY_RESET),
               (t0 - dt.timedelta(hours=12), 72, DAILY_RESET), (t0, 85, DAILY_RESET))
    entry = daily_entry(h, 85, DAILY_RESET, t0, hst)
    cfg = {"reserve": 10, "week_reserve": 10, "week_surplus": 20}
    with mock.patch.object(m, "codex_reserve", lambda where=None: dict(cfg)):
        assert m.codex_week_end(entry, DAILY_RESET) == (t0 + dt.timedelta(hours=1), "daily")
        mode, block = m.codex_block()
        text = " ".join(m.status_text([block], width=None).split())
        part = m.codex_status_part()
    assert mode == "normal", (mode, text)
    assert "week 85% now, ≈86% by 02:00" in text, text
    assert "a reset is expected daily about 02:00, until Jan 4" in text, text
    assert "week 85% → ≈86% by 02:00" in part and "surplus" not in part, part
    # missed: the natural reset ends the week and the block names the reset not seen
    t1 = dt.datetime(2026, 12, 28, 6, 0, tzinfo=LOCAL)
    clock[0] = t1
    miss_reset = dt.datetime(2026, 12, 29, 0, 0, tzinfo=LOCAL)
    hst2 = hist((t0 - dt.timedelta(hours=2), 79, miss_reset), (t0 + dt.timedelta(hours=3), 79.5, miss_reset))
    daily_entry(h, 80, miss_reset, t1, hst2)
    with mock.patch.object(m, "codex_reserve", lambda where=None: dict(cfg)):
        mode, block = m.codex_block()
        text = " ".join(m.status_text([block], width=None).split())
    assert mode == "normal" and "reset expected daily about 02:00, not seen this time" in text, text
    assert "a reset is expected daily about 02:00" not in text, text


def surplus_mode():
    t0 = dt.datetime(2026, 12, 28, 1, 0, tzinfo=LOCAL)
    surplus_setup("cx_surplus", t0)
    cfg = {"reserve": 10, "week_reserve": 10, "week_surplus": 20}
    rate = 8.0 / (24 * 60)
    with mock.patch.object(m, "codex_reserve", lambda where=None: dict(cfg)), \
            mock.patch.object(m, "preferred_api_profiles", lambda where=None: []):
        mode, block = m.codex_block()
        text = " ".join(m.status_text([block], width=None).split())
        compact = m.codex_status_part()
        phone = m.status_html([block])
    spare = m.codex_week_surplus(cfg, 8.0, t0 + dt.timedelta(hours=1), t0, rate)
    assert mode == "surplus" and block["verdict"] == "SURPLUS", (mode, text)
    assert 90.5 < spare < 91.0, spare
    assert ("→ until 02:00 give Codex the work that waits for it, reviews first: ≈91% of the week would expire"
            in text), text
    assert "give Codex the work that waits for it: ≈91% of the week would expire" in phone, phone
    assert compact.endswith(" · surplus: Codex first"), compact


def surplus_off_and_tight():
    t0 = dt.datetime(2026, 12, 28, 1, 0, tzinfo=LOCAL)
    surplus_setup("cx_surplus_off", t0)
    off = {"reserve": 10, "week_reserve": 10, "week_surplus": 0}
    with mock.patch.object(m, "codex_reserve", lambda where=None: dict(off)):
        mode, block = m.codex_block()
        text = " ".join(m.status_text([block], width=None).split())
        compact = m.codex_status_part()
    assert mode == "normal" and block["verdict"] == "OK", (mode, text)
    assert "give Codex the work" not in text and "surplus" not in (compact or ""), (text, compact)
    assert m.codex_week_surplus(off, 8.0, t0 + dt.timedelta(hours=1), t0, 8.0 / (24 * 60)) is None
    assert m.parse_profile_value("week_surplus", "25") == 25
    assert m.parse_profile_value("week_surplus", "off") == "off"
    assert "week_surplus" in m.profile_fields("codex")
    # a warm 5-hour window that is TIGHT keeps the block TIGHT
    surplus_setup("cx_surplus_tight", t0, five=95.0)
    on = {"reserve": 10, "week_reserve": 10, "week_surplus": 20}
    with mock.patch.object(m, "codex_reserve", lambda where=None: dict(on)):
        mode, block = m.codex_block()
        text = " ".join(m.status_text([block], width=None).split())
        compact = m.codex_status_part()
    assert mode == "tight" and block["verdict"] == "TIGHT", (mode, text)
    assert "give Codex the work" not in text, text
    assert "tight: 5h" in (compact or "") and "surplus" not in (compact or ""), compact


def surplus_none_stale_or_no_record():
    t0 = dt.datetime(2026, 12, 28, 1, 0, tzinfo=LOCAL)
    meas = t0 - dt.timedelta(minutes=30)
    surplus_setup("cx_surplus_stale", t0, measured=meas)
    cfg = {"reserve": 10, "week_reserve": 10, "week_surplus": 20}
    with mock.patch.object(m, "codex_reserve", lambda where=None: dict(cfg)):
        mode, block = m.codex_block()
    assert mode == "normal" and "give Codex the work" not in m.status_text([block])
    assert m.codex_week_surplus(cfg, 8.0, t0 + dt.timedelta(hours=1), meas, 8.0 / (24 * 60)) is None
    # no record and a week end over 24 h away: the outputs keep the natural reset and no daily row
    write_daily(None)
    h = fresh_home("cx_daily_none")
    clock[0] = t0
    hst = hist((t0 - dt.timedelta(hours=24), 68, DAILY_RESET),
               (t0 - dt.timedelta(hours=12), 69, DAILY_RESET), (t0, 70, DAILY_RESET))
    daily_entry(h, 70, DAILY_RESET, t0, hst)
    with mock.patch.object(m, "codex_reserve", lambda where=None: dict(cfg)):
        mode, block = m.codex_block()
        text = m.status_text([block], width=None)
        part = m.codex_status_part()
    assert mode == "normal" and "daily" not in text and "surplus" not in text, text
    assert m.status_when(DAILY_RESET) in text and m.reset_day(DAILY_RESET) in part, (text, part)
    # an expired daily record behaves as with no record at all
    write_daily(daily_rec(added=t0 - dt.timedelta(hours=13), until=t0 - dt.timedelta(minutes=5)))
    with mock.patch.object(m, "codex_reserve", lambda where=None: dict(cfg)):
        mode2, block2 = m.codex_block()
        assert mode2 == mode and m.status_text([block2], width=None) == text
        assert m.codex_status_part() == part


def daily_event_surplus():
    t0 = dt.datetime(2026, 12, 28, 1, 0, tzinfo=LOCAL)
    surplus_setup("cx_surplus_ev", t0)
    on = {"reserve": 10, "week_reserve": 10, "week_surplus": 20}
    off = {"reserve": 10, "week_reserve": 10, "week_surplus": 0}
    with mock.patch.object(m, "codex_reserve", lambda where=None: dict(off)), \
            mock.patch.object(m, "preferred_api_profiles", lambda where=None: []):
        assert m.codex_event("s-sur", announce=False) is None
    with mock.patch.object(m, "codex_reserve", lambda where=None: dict(on)), \
            mock.patch.object(m, "preferred_api_profiles", lambda where=None: []):
        e = m.codex_event("s-sur")
        assert e is not None and "🔵 Codex subscription — SURPLUS" in e and "give Codex the work" in e, repr(e)
        assert m.codex_event("s-sur") is None
    with mock.patch.object(m, "codex_reserve", lambda where=None: dict(off)), \
            mock.patch.object(m, "preferred_api_profiles", lambda where=None: []):
        e2 = m.codex_event("s-sur")
        assert e2 is not None and "🟢 Codex subscription — OK" in e2, repr(e2)
        assert m.codex_event("s-sur") is None


check("codex daily: the week's end in its four cases, the seen reset, until and a new record", daily_end_pure)
check("codex daily: the changed end in the block and compact line, the daily detail, the missed row",
      daily_block_and_compact)
check("codex daily: SURPLUS on a week ending within 24 h with a fresh pace", surplus_mode)
check("codex daily: week_surplus off, --opt accepted for codex, TIGHT wins", surplus_off_and_tight)
check("codex daily: a stale measurement gives no SURPLUS; no or expired record changes nothing",
      surplus_none_stale_or_no_record)
check("codex daily: the 💡 event on a change to and from SURPLUS", daily_event_surplus)
CODEX_RESET_TEST
); res_rc=$?
while IFS= read -r res_line; do
  res_line=${res_line%$'\r'}
  case "$res_line" in
    "OK "*) ok "${res_line#OK }" ;;
    "NO "*) bad "${res_line#NO }" ;;
    "") ;;
    *) printf '%s\n' "$res_line" ;;
  esac
done <<<"$res_out"
[[ $res_rc -eq 0 ]] && ok "codex reset checks completed" || bad "codex reset checks aborted (rc=$res_rc)"

# ── the post-tool hook asks Codex when the figure is old and nothing when it is fresh
cxq_home
printf '{"session_id":"cxq-pt","cwd":"%s"}' "$(native "$REPO")" | FAKE_CODEX_LIMITS=10,4,3,160 cxq hook post-tool >/dev/null
for _ in $(seq 60); do grep -q '"used": 3.0' "$T/cxqh/codex_usage.json" 2>/dev/null && break; sleep 0.5; done
grep -q '"used": 3.0' "$T/cxqh/codex_usage.json" && ok "codex reset: a post-tool hook with an old figure asks Codex in the background" || bad "post-tool hook brought no figure"
[[ "$(cxq_asked)" == 1 ]] && ok "codex reset: the post-tool hook asks once" || bad "post-tool asked Codex $(cxq_asked) times"
pt_asked=$(cxq_asked)
printf '{"session_id":"cxq-pt","cwd":"%s"}' "$(native "$REPO")" | FAKE_CODEX_LIMITS=50,4,60,160 cxq hook post-tool >/dev/null
sleep 1.5
[[ "$(cxq_asked)" == "$pt_asked" ]] && ok "codex reset: a post-tool hook with a fresh figure asks nothing" || bad "post-tool asked with a fresh figure"
grep -q '"used": 3.0' "$T/cxqh/codex_usage.json" && ok "codex reset: the fresh figure stays after a post-tool hook" || bad "the fresh figure was replaced"

# ── orch quota wait codex: 0 on a drop, 124 at the timeout, 1 after 6 failed readings, refusals at once
cxq_home
FAKE_CODEX_LIMITS=10,4,45,160 cxq quota refresh >/dev/null; expect_rc 0 $? "codex wait: seeded the week at 45%"
out=$(ORCH_CODEX_WAIT_STEP=1 FAKE_CODEX_LIMITS=10,4,0,160 cxq quota wait codex --every 5 --timeout +1m); rc=$?
expect_rc 0 $rc "codex wait: an early reset ends it with 0"
contains "$out" "Codex limits were reset: week 45% → 0%, 5-hour window 10% (seen [0-9][0-9]:[0-9][0-9])" "codex wait: the one reset line"
[[ "$(printf '%s\n' "$out" | grep -c .)" == 1 ]] && ok "codex wait: exactly one line on success" || bad "codex wait printed $(printf '%s\n' "$out" | grep -c .) lines"
cxq_home
FAKE_CODEX_LIMITS=10,4,45,160 cxq quota refresh >/dev/null
out=$(ORCH_CODEX_WAIT_STEP=1 FAKE_CODEX_LIMITS=10,4,45,160 cxq quota wait codex --every 5 --timeout +0m); rc=$?
expect_rc 124 $rc "codex wait: the timeout ends it with 124"
contains "$out" "TIMEOUT" "codex wait: the timeout line"
[[ "$(printf '%s\n' "$out" | grep -c .)" == 1 ]] && ok "codex wait: exactly one line at the timeout" || bad "codex wait: timeout printed several lines"
cxq_home
ORCH_CODEX_WAIT_STEP=0 FAKE_CODEX_LIMITS=fail cxq quota wait codex --every 5 --timeout +1m >"$T/cxw.out" 2>"$T/cxw.err"; rc=$?
expect_rc 1 $rc "codex wait: 6 failed readings end it with 1"
grep -q "did not give its limits 6 times in a row" "$T/cxw.err" && ok "codex wait: the failure line is on stderr" || bad "codex wait: stderr was $(cat "$T/cxw.err")"
[[ ! -s "$T/cxw.out" ]] && ok "codex wait: nothing on stdout on failure" || bad "codex wait: stdout on failure $(cat "$T/cxw.out")"
[[ "$(grep -c . "$T/cxw.err")" == 1 ]] && ok "codex wait: exactly one failure line" || bad "codex wait: failure printed several lines"
[[ "$(cxq_asked)" == 6 ]] && ok "codex wait: gives up after exactly 6 failed readings" || bad "codex wait asked $(cxq_asked) times"
cxq_home
out=$(CXQ=off cxq quota wait codex --timeout +0m); rc=$?
expect_rc 1 $rc "codex wait: ORCH_CODEX_LIMITS=off refuses at once with 1"
contains "$out" "not asked for its limits here" "codex wait: the refusal names ORCH_CODEX_LIMITS=off"
out=$(ORCH_WORKER=1 FAKE_CODEX_LIMITS=10,4,0,160 cxq quota wait codex --timeout +0m); rc=$?
expect_rc 1 $rc "codex wait: an executor refuses at once with 1"
out=$(ORCH_LEAD=1 ORCH_LEAD_PRIVATE=1 FAKE_CODEX_LIMITS=10,4,0,160 cxq quota wait codex --timeout +0m); rc=$?
expect_rc 1 $rc "codex wait: a private session refuses at once with 1"
[[ "$(cxq_asked)" == 0 ]] && ok "codex wait: a refused wait asks nothing" || bad "codex wait asked Codex while refusing"
cxq profile use codex off >/dev/null
out=$(FAKE_CODEX_LIMITS=10,4,0,160 cxq quota wait codex --timeout +0m); rc=$?
expect_rc 1 $rc "codex wait: a profile off refuses at once with 1"
rm -f "$T/cxqh/profiles.json"
cxq profile set codex apikey --key CODEX_API_KEY >/dev/null; cxq profile use codex apikey >/dev/null
out=$(FAKE_CODEX_LIMITS=10,4,0,160 cxq quota wait codex --timeout +0m); rc=$?
expect_rc 1 $rc "codex wait: an API-key profile refuses at once with 1"
contains "$out" "bills to an API key" "codex wait: the refusal names the API key"
rm -f "$T/cxqh/profiles.json"
cxq profile set codex layered --codex-profile other >/dev/null; cxq profile use codex layered >/dev/null
out=$(FAKE_CODEX_LIMITS=10,4,0,160 cxq quota wait codex --timeout +0m); rc=$?
expect_rc 1 $rc "codex wait: a profile with --codex-profile refuses at once with 1"
contains "$out" "codex-profile" "codex wait: the refusal names --codex-profile"
rm -f "$T/cxqh/profiles.json" "$ORCH_HOME/profiles.json"

