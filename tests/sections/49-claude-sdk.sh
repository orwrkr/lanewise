echo "── claude-sdk executor (Agent SDK on an API key) and a Claude plan's API credits"
# a fake runner in place of adapters/_agent_sdk_runner.py: records the spec and env, answers in stream-json
cat > "$T/fakebin/fake_sdk_runner.py" <<'EOF'
import json, os, sys
spec = json.load(open(sys.argv[1], encoding="utf-8"))
prompt = sys.stdin.read()
env = {k: os.environ.get(k) for k in ("ANTHROPIC_API_KEY", "ANTHROPIC_BASE_URL", "ANTHROPIC_AUTH_TOKEN",
                                      "CLAUDE_CONFIG_DIR", "CLAUDECODE", "CLAUDE_CODE_DISABLE_AUTO_MEMORY",
                                      "ORCH_CREDITS_USD", "ORCH_CREDITS_CYCLE_DAY", "CLAUDE_CODE_OAUTH_TOKEN")}
json.dump({"spec": spec, "env": env}, open(os.environ["FAKE_SDK_LOG"], "w", encoding="utf-8"), ensure_ascii=False)
emit = lambda o: print(json.dumps(o, ensure_ascii=False), flush=True)
mode = os.environ.get("FAKE_SDK", "ok")
if mode not in ("multi", "short"):
    emit({"type": "assistant", "error": None, "message": {"id": "m1", "model": "claude-sonnet-5-5", "content": [
        {"type": "tool_use", "id": "t1", "name": "Read", "input": {"file_path": "app.txt"}}],
        "usage": {"input_tokens": 1000, "cache_creation_input_tokens": 0, "cache_read_input_tokens": 0, "output_tokens": 50}}})
if mode == "multi":             # two models with cache reads and writes (an Opus run with Haiku background calls)
    import time
    for mid, model, i, cw, cr, o in (("ma", "claude-opus-5-5", 1000, 100000, 2000000, 10000),
                                      ("mb", "claude-haiku-5-5", 5000, 20000, 100000, 2000)):
        emit({"type": "assistant", "error": None, "message": {"id": mid, "model": model, "content": [],
              "usage": {"input_tokens": i, "cache_creation_input_tokens": cw, "cache_read_input_tokens": cr,
                        "output_tokens": o}}})
    live = os.path.join(os.environ["ORCH_RUN_DIR"], "usage_live.json")
    for _ in range(100):        # the adapter writes usage_live.json as it reads the events: wait for both models
        try:
            if len(json.load(open(live, encoding="utf-8")).get("models", {})) == 2:
                break
        except (OSError, ValueError):
            pass
        time.sleep(0.1)
    open(os.environ["FAKE_SDK_LIVE"], "w", encoding="utf-8").write(open(live, encoding="utf-8").read())
    emit({"type": "result", "subtype": "success", "is_error": False, "num_turns": 2, "duration_ms": 1200,
          "result": "STATUS: DONE\nmulti", "total_cost_usd": 1.2,
          "usage": {"input_tokens": 6000, "cache_creation_input_tokens": 120000, "cache_read_input_tokens": 2100000,
                    "output_tokens": 12000},
          "modelUsage": {"claude-opus-5-5": {"inputTokens": 1000, "outputTokens": 10000,
                                              "cacheReadInputTokens": 2000000, "cacheCreationInputTokens": 100000},
                         "claude-haiku-5-5": {"inputTokens": 5000, "outputTokens": 2000,
                                               "cacheReadInputTokens": 100000, "cacheCreationInputTokens": 20000}},
          "assistant_errors": []})
elif mode == "short":           # a short run: the model asked for has fewer tokens in total than the other one
    import time
    used = (("claude-haiku-5-5", 1208, 4), ("claude-sonnet-5-6", 7011, 16))
    for model, i, o in used:
        emit({"type": "assistant", "error": None, "message": {"id": model, "model": model, "content": [],
              "usage": {"input_tokens": i, "output_tokens": o}}})
    live = os.path.join(os.environ["ORCH_RUN_DIR"], "usage_live.json")
    for _ in range(100):
        try:
            if len(json.load(open(live, encoding="utf-8")).get("models", {})) == 2:
                break
        except (OSError, ValueError):
            pass
        time.sleep(0.1)
    open(os.environ["FAKE_SDK_LIVE"], "w", encoding="utf-8").write(open(live, encoding="utf-8").read())
    emit({"type": "result", "subtype": "success", "is_error": False, "num_turns": 1, "duration_ms": 10,
          "result": "STATUS: DONE", "usage": {"input_tokens": 8219, "output_tokens": 20},
          "modelUsage": {m: {"inputTokens": i, "outputTokens": o} for m, i, o in used}, "assistant_errors": []})
elif mode == "ok":
    emit({"type": "result", "subtype": "success", "is_error": False, "num_turns": 2, "duration_ms": 1200,
          "result": "STATUS: DONE\nPrompt was: " + prompt.strip(), "total_cost_usd": 0.01,
          "usage": {"input_tokens": 1000, "cache_creation_input_tokens": 0, "cache_read_input_tokens": 2000,
                    "output_tokens": 50},
          "modelUsage": {"claude-sonnet-5-5": {"inputTokens": 1000, "outputTokens": 50}}, "assistant_errors": []})
elif mode == "credits":
    emit({"type": "result", "subtype": "success", "is_error": True, "num_turns": 1, "duration_ms": 10,
          "result": "Credit balance too low · Add funds", "assistant_errors": ["billing_error"]})
elif mode == "credits-errors":  # the refusal only in the result's own error list
    emit({"type": "result", "subtype": "error_during_execution", "is_error": True, "num_turns": 1, "duration_ms": 10,
          "result": None, "errors": ["billing_error"], "assistant_errors": []})
elif mode == "429":
    emit({"type": "result", "subtype": "success", "is_error": True, "api_error_status": 429,
          "result": "API Error: 429 rate_limit_error", "assistant_errors": ["rate_limit"]})
EOF
export FAKE_SDK_LOG; FAKE_SDK_LOG="$(native "$T/sdk.json")"
sdkcheck() {
  $PY -c 'import json, sys
r = json.load(open(sys.argv[1], encoding="utf-8")); s = r["spec"]; e = r["env"]
sys.exit(0 if eval(sys.argv[2]) else 1)' "$FAKE_SDK_LOG" "$1" && ok "$2" || { bad "$2"; cat "$T/sdk.json"; echo; }
}
SDKRUN="env ORCH_AGENT_SDK_PYTHON=$(native "$(command -v "$PY")") ORCH_AGENT_SDK_RUNNER=$(native "$T/fakebin/fake_sdk_runner.py")"
DAY=$($PY -c 'import datetime; print(datetime.datetime.now(datetime.timezone.utc).day)')   # credit periods begin at 00:00 UTC

# no key: the SDK never runs on a claude.ai login
out=$($SDKRUN $ORCH run claude-sdk --task "sdk no key" "x"); expect_rc 1 $? "claude-sdk without a key profile → refused"
contains "$out" "runs only on an API key" "…and the answer says it needs a key profile"
# the key of plan credits: a claude-sdk profile with credits and a cycle day
printf 'ANTHROPIC_CREDITS_KEY=sk-ant-credits-fake\n' >> "$T/home/secrets.env"
out=$($ORCH profile set claude-sdk credits --key ANTHROPIC_CREDITS_KEY --credits 100 --cycle-day "$DAY" 2>&1)
contains "$out" "plan credits \$100 a month from day $DAY" "profile with plan credits"
out=$($ORCH profile set claude-sdk bad --cycle-day 3 2>&1); expect_rc 1 $? "--cycle-day without --credits → refused"
out=$($ORCH profile set claude x --credits 5 2>&1); expect_rc 1 $? "--credits is not a field of claude profiles"
out=$($ORCH profile set claude-sdk bad2 --key K --credits zero 2>&1); expect_rc 1 $? "--credits must be an amount"
$ORCH profile use claude-sdk credits >/dev/null
rm -f "$T/agents-sdk.bak"; [[ -f "$REPO/AGENTS.md" ]] && cp "$REPO/AGENTS.md" "$T/agents-sdk.bak"
printf 'SDK-RULES-MARKER\n' >> "$REPO/AGENTS.md"
out=$(ANTHROPIC_BASE_URL=https://gateway.invalid ANTHROPIC_AUTH_TOKEN=tok CLAUDECODE=1 CLAUDE_CODE_OAUTH_TOKEN=oauth \
      $SDKRUN $ORCH run claude-sdk --model sonnet --effort high --mode write --task "sdk lane" "fix it"); rc=$?
expect_rc 0 $rc "claude-sdk run on the credits key"
sdkcheck '"SDK-RULES-MARKER" in open(s["system_file"], encoding="utf-8").read()' "the project rules reach the run's system file"
if [[ -f "$T/agents-sdk.bak" ]]; then cp "$T/agents-sdk.bak" "$REPO/AGENTS.md"; else rm -f "$REPO/AGENTS.md"; fi
contains "$out" "Prompt was: fix it" "…its result returned"
sdkcheck 'e["ANTHROPIC_API_KEY"] == "sk-ant-credits-fake" and e["ANTHROPIC_BASE_URL"] is None and e["ANTHROPIC_AUTH_TOKEN"] is None' "only the profile's key, no gateway or token"
sdkcheck 'e["CLAUDECODE"] is None and e["CLAUDE_CODE_OAUTH_TOKEN"] is None and e["CLAUDE_CODE_DISABLE_AUTO_MEMORY"] == "1"' "no session variables, no OAuth token, no auto-memory"
sdkcheck 'e["CLAUDE_CONFIG_DIR"].replace("\\", "/").endswith("/agent-sdk/config")' "a Claude config folder of its own (no claude.ai login)"
sdkcheck 'e["ORCH_CREDITS_USD"] == "100" and e["ORCH_CREDITS_CYCLE_DAY"] == "'"$DAY"'"' "the profile's credits reach the adapter"
sdkcheck 's["model"] == "sonnet" and s["effort"] == "high" and "Edit" in s["tools"] and "Edit(/**)" in s["allowed"]' "model, effort and write tools in the spec"
sdkcheck '"Read(**/.env)" in s["disallowed"] and "Lanewise executor" in open(s["system_file"], encoding="utf-8").read() and s["client_app"].startswith("lanewise/")' "deny rules, the role (in the run's system file) and the client app"
sdkcheck '"append" not in s and s["system_file"].replace("\\", "/").endswith("/system.md")' "the spec hands over the path of system.md, never the text (a long rule set must not reach the command line)"
sdkcheck '"no-session-persistence" in s["extra_args"] and json.loads(s["extra_args"]["settings"]) == {"disableAllHooks": True}' "no session files, no hooks"
$PY - "$ORCH_HOME/usage.jsonl" <<'EOF' && ok "usage log: claude-sdk@credits, API-billed, priced at Claude rates" || bad "claude-sdk ledger"
import json, sys
r = [json.loads(l) for l in open(sys.argv[1], encoding="utf-8") if '"sdk lane"' in l][-1]
assert r["provider"] == "claude-sdk" and r["label"] == "claude-sdk@credits" and r["billing"] == "api", r
assert r["model"] == "claude-sonnet-5-5" and r["cost_usd"] > 0, r
EOF
out=$($ORCH status)
contains "$(flat "$out")" "Claude plan credits — [A-Z]* · Claude SDK@credits left \$99\.99 of \$100 until" "status: what is left is rounded down, never up"
# the credits counter starts on the cycle day at 00:00 UTC: spend from before it does not count
$PY - "$ORCH_HOME/usage.jsonl" <<'EOF'
import datetime, json, sys
base = [json.loads(l) for l in open(sys.argv[1], encoding="utf-8") if '"sdk lane"' in l][-1]
t = datetime.datetime.now().astimezone()
old = (t.astimezone(datetime.timezone.utc).replace(hour=0, minute=0, second=0, microsecond=0)
       - datetime.timedelta(hours=1)).isoformat()
with open(sys.argv[1], "a", encoding="utf-8") as f:
    f.write(json.dumps(dict(base, id="sdk-old", ts=old, cost_usd=40.0, task="before the period")) + "\n")
    f.write(json.dumps(dict(base, id="sdk-new", ts=t.isoformat(), cost_usd=2.0, task="in the period")) + "\n")
EOF
out=$($ORCH status)
contains "$(flat "$out")" "Claude plan credits — [A-Z]* · Claude SDK@credits left \$9[78]\.[0-9][0-9] of \$100 until" "status: credits left in this period (earlier spend not counted)"
contains "$out" "keep them for a TIGHT Claude week" "status: a long period ahead → keep them"
contains "$(flat "$out")" "spent \$[0-9.]* of \$100 (credit period" "the credits block names the credit period"
out=$(printf '%s' '{"session_id":"sess-sdk","workspace":{"current_dir":"'"$(native "$REPO")"'"}}' | $ORCH statusline)
contains "$out" "Claude SDK@credits.*until" "status line shows the credits and their end"
# a cycle day of tomorrow: the period ends within a day and most of it would expire → SURPLUS
TOMORROW=$($PY -c 'import datetime; print((datetime.datetime.now(datetime.timezone.utc) + datetime.timedelta(days=1)).day)')
$ORCH profile set claude-sdk credits --cycle-day "$TOMORROW" >/dev/null
out=$($ORCH status); contains "$(flat "$out")" "🔵 Claude plan credits — SURPLUS .*→ give Claude work to orch run claude-sdk" "status: credits that would expire → SURPLUS"
$ORCH profile set claude-sdk credits --cycle-day "$DAY" >/dev/null
# the period runs from 00:00 UTC to 00:00 UTC, whatever the time zone; what is shown stays in local time
cycle_check() {   # TZ, the zone's UTC offset in hours, what 00:00 UTC on Dec 27 reads there
  TZ="$1" $PY - "$(native "$PLUGIN/bin/orch")" "$2" "$3" <<'EOF'
import datetime as dt, importlib.machinery, importlib.util, sys, time
orch, hours, local = sys.argv[1], int(sys.argv[2]), sys.argv[3]
if hasattr(time, "tzset"):
    time.tzset()
loader = importlib.machinery.SourceFileLoader("cycle_orch", orch)
spec = importlib.util.spec_from_loader(loader.name, loader)
m = importlib.util.module_from_spec(spec)
loader.exec_module(m)
utc = dt.timezone.utc
U = lambda *a: dt.datetime(*a, tzinfo=utc)
cases = [(27, U(2026, 12, 26, 22), U(2026, 11, 27), U(2026, 12, 27)),      # still the old period in UTC
         (27, U(2026, 12, 26, 23, 59), U(2026, 11, 27), U(2026, 12, 27)),
         (27, U(2026, 12, 27, 0), U(2026, 12, 27), U(2027, 1, 27)),        # the very moment the credits renew
         (27, U(2026, 12, 27, 2), U(2026, 12, 27), U(2027, 1, 27)),
         (31, U(2026, 1, 15, 12), U(2025, 12, 31), U(2026, 1, 31)),
         (31, U(2026, 2, 10, 12), U(2026, 1, 31), U(2026, 2, 28)),         # a shorter month: its last day
         (1, U(2026, 3, 1, 0), U(2026, 3, 1), U(2026, 4, 1))]
for day, t, start, nxt in cases:
    for when in (t, t.astimezone()):                                       # the same instant, in either zone
        s, n = m.cycle_start(day, when), m.next_cycle_start(day, when)
        assert s.tzinfo is not None and n.tzinfo is not None, (day, t)
        assert s.astimezone(utc) == start and n.astimezone(utc) == nxt, (day, t, s, n, start, nxt)
s = m.cycle_start(27, U(2026, 12, 27, 2))
if s.utcoffset() == dt.timedelta(hours=hours):                             # the zone is known on this machine
    assert s.strftime("%b %d %H:%M") == local, (s, local)
EOF
}
cycle_check Etc/GMT-3 3 "Dec 27 03:00" && ok "credit period: 00:00 UTC to 00:00 UTC, shown in local time (GMT+3: Dec 27 03:00)" || bad "credit period under TZ=Etc/GMT-3"
cycle_check America/Los_Angeles -8 "Dec 26 16:00" && ok "credit period: the same instants west of UTC (GMT-8: Dec 26 16:00)" || bad "credit period under TZ=America/Los_Angeles"
for _tz in Etc/GMT-3 America/Los_Angeles; do
  out=$(TZ=$_tz $ORCH status)
  contains "$(flat "$out")" "Claude plan credits — [A-Z]* · Claude SDK@credits left \$9[78]\.[0-9][0-9] of \$100 until" "status under TZ=$_tz: spend before 00:00 UTC of the cycle day is not counted"
done
# the Console's figure, typed in: what is left starts from it and subtracts orch's own runs recorded after it
out=$($ORCH balance claude-sdk@credits --set 92.77 2>&1); expect_rc 0 $? "orch balance SCOPE --set stores the Console's figure"
contains "$out" "Saved Claude SDK@credits: Console \$92\.77 at [0-9][0-9]:[0-9][0-9]" "…and says what it saved"
contains "$out" "Left by orch's estimate now: \$92\.77 of \$100" "…and what is left by orch's estimate now"
$PY - "$ORCH_HOME/balances.json" <<'EOF' && ok "balances.json: amount, USD, time and source manual" || bad "manual entry in balances.json"
import datetime, json, sys
e = json.load(open(sys.argv[1], encoding="utf-8"))["claude-sdk@credits"]
assert e["amount"] == 92.77 and e["currency"] == "USD" and e["source"] == "manual", e
assert abs((datetime.datetime.now().astimezone() - datetime.datetime.fromisoformat(e["at"])).total_seconds()) < 120, e
EOF
$PY - "$ORCH_HOME/usage.jsonl" <<'EOF'
import datetime, json, sys
base = [json.loads(l) for l in open(sys.argv[1], encoding="utf-8") if '"sdk lane"' in l][-1]
t = datetime.datetime.now().astimezone()
open(sys.argv[1], "a", encoding="utf-8").write(json.dumps(dict(base, id="sdk-after", ts=t.isoformat(timespec="microseconds"),
                                                              cost_usd=3.0, task="after the Console figure")) + "\n")
EOF
out=$($ORCH status)
contains "$(flat "$out")" "Claude plan credits — [A-Z]* · Claude SDK@credits left \$89\.77 of \$100 until .* console \$92\.77 at [0-9][0-9]:[0-9][0-9]; left is that less orch's runs since" "status: the Console's figure less the run recorded after it"
lacks "$out" "no balance API" "status: the credits show the typed-in figure, not \"no balance API\""
# what the credits show as spent agrees with the Console: the limit less what is left (orch's own counter is $5.0x)
contains "$(flat "$out")" "spent \$10\.23 of \$100 (credit period [A-Z][a-z][a-z] [0-9]* – [A-Z][a-z][a-z] [0-9]*), from the Console's figure" "status: the credits block shows the spend as the Console reads it, and says where it comes from"
SDKSL=$(printf '%s' '{"session_id":"sess-sdk","workspace":{"current_dir":"'"$(native "$REPO")"'"}}' | $ORCH statusline)
contains "$SDKSL" "Claude SDK@credits.*est\. \$10\.23/\$100" "status line: est. is the limit less what is left, not orch's counter"
lacks "$SDKSL" "Console" "status line: no Console part"
$PY - "$out" "$SDKSL" <<'EOF' && ok "spent shown plus the left figure of orch status is the limit to the cent" || bad "spent plus left is not the limit"
import re, sys
left = float(re.search(r"\n +left +\$([0-9.]+) of \$100 until", sys.argv[1]).group(1))
spent = float(re.search(r"est\. \$([0-9.]+)/\$100", sys.argv[2]).group(1))
assert round(left + spent, 2) == 100.0, (left, spent)
EOF
out=$(ORCH_BALANCE=on $ORCH balance 2>&1); contains "$out" "Claude SDK@credits .*ANTHROPIC_CREDITS_KEY .*\$92\.77 .*typed in from the Console" "orch balance lists the typed-in figure as such"
out=$(ORCH_BALANCE=on $ORCH balance --json 2>/dev/null)
$PY -c 'import json, sys; r = [x for x in json.loads(sys.argv[1]) if x["scope"] == "claude-sdk@credits"][0]; assert r["amount"] == 92.77 and r["currency"] == "USD" and r["source"] == "manual" and r["supported"] is False, r' "$out" \
  && ok "orch balance --json: amount, source manual" || bad "orch balance --json: $out"
# a fetch (the store of its results, a failed one too) never overwrites or drops a manual entry
$PY - "$(native "$PLUGIN/bin/orch")" <<'EOF' && ok "a fetch keeps the manual entry, its result or its failure" || bad "a fetch changed the manual entry"
import datetime as dt, importlib.machinery, importlib.util, json, sys
loader = importlib.machinery.SourceFileLoader("manual_orch", sys.argv[1])
spec = importlib.util.spec_from_loader(loader.name, loader)
m = importlib.util.module_from_spec(spec)
loader.exec_module(m)
before = json.loads(m.BALANCE_FILE.read_text(encoding="utf-8"))["claude-sdk@credits"]
m.balance_store({"claude-sdk@credits": ({"amount": 1.0, "currency": "USD"}, None)})
m.balance_store({"claude-sdk@credits": (None, "it failed")})
after = json.loads(m.BALANCE_FILE.read_text(encoding="utf-8"))["claude-sdk@credits"]
assert after == before, (before, after)
# --at: HH:MM is today (local), a time later than now is yesterday; never the future
now = m.now()
later = (now + dt.timedelta(minutes=30)).strftime("%H:%M")
at = m.parse_balance_at(later)
assert at <= now and now - at < dt.timedelta(hours=25), (later, at)
at = m.parse_balance_at((now - dt.timedelta(minutes=30)).strftime("%H:%M"))
assert dt.timedelta(minutes=29) < now - at < dt.timedelta(hours=24) + dt.timedelta(minutes=2), at
assert abs(m.parse_balance_at(None) - now) < dt.timedelta(seconds=30)
iso = (now - dt.timedelta(hours=5)).isoformat(timespec="minutes")
assert abs(m.parse_balance_at(iso) - (now - dt.timedelta(hours=5))) < dt.timedelta(minutes=1)
for bad_at in ("25:00", "12:61", "tomorrow", (now + dt.timedelta(hours=1)).isoformat()):
    try:
        m.parse_balance_at(bad_at)
    except SystemExit:
        continue
    raise AssertionError("accepted " + bad_at)
EOF
HM=$($PY -c 'import datetime; print(datetime.datetime.now().strftime("%H:%M"))')
out=$($ORCH balance claude-sdk@credits --set 90 --at "$HM" 2>&1); expect_rc 0 $? "--at HH:MM (this minute) is accepted"
contains "$out" "Saved Claude SDK@credits: Console \$90\.00 at $HM" "…and shown as that time"
# an entry of an earlier period says nothing about this one
PREV=$($PY -c 'import datetime as d; t = d.datetime.now(d.timezone.utc).replace(hour=0, minute=0, second=0, microsecond=0) - d.timedelta(hours=1); print(t.astimezone().isoformat(timespec="minutes"))')
out=$($ORCH balance claude-sdk@credits --set 50 --at "$PREV" 2>&1); expect_rc 0 $? "an entry from the previous credit period is stored"
contains "$out" "earlier credit period, so orch ignores it" "…and the answer says orch ignores it"
out=$($ORCH status)
contains "$(flat "$out")" "Claude plan credits — [A-Z]* · Claude SDK@credits left \$94\.9[0-9] of \$100 until" "status: the earlier period's figure is ignored (orch's own estimate)"
lacks "$(awk '/Claude plan credits/,/^$/' <<<"$out")" "Console" "…and the credits block does not claim it"
contains "$(flat "$out")" "spent \$5\.0[0-9] of \$100 (credit period [A-Z][a-z][a-z] [0-9]* – [A-Z][a-z][a-z] [0-9]*)" "without an applying figure the credits block shows orch's own counter, with no mention of the Console"
SDKSL=$(printf '%s' '{"session_id":"sess-sdk","workspace":{"current_dir":"'"$(native "$REPO")"'"}}' | $ORCH statusline)
contains "$SDKSL" "Claude SDK@credits.*est\. \$5\.0[0-9]/\$100" "…and so does the status line"
# refusals
out=$($ORCH balance claude-sdk@credits other@x --set 1 2>&1); expect_rc 1 $? "--set with two scopes → refused"
contains "$out" "exactly one scope" "…says it takes one scope"
out=$($ORCH balance --set 1 2>&1); expect_rc 1 $? "--set without a scope → refused"
out=$($ORCH balance claude-sdk@nope --set 1 2>&1); expect_rc 1 $? "--set on an unknown scope → refused"
contains "$out" "no API key for claude-sdk@nope" "…names the scope"
out=$($ORCH balance deepseek@client --set 5 2>&1); expect_rc 1 $? "--set on a provider with a balance API → refused"
contains "$out" "deepseek@client has a balance API: orch balance fetches it" "…and says orch fetches it"
out=$($ORCH balance claude-sdk@credits --set=-5 2>&1); expect_rc 1 $? "--set with a negative amount → refused"
for _v in nan inf -inf abc; do
  out=$($ORCH balance claude-sdk@credits --set="$_v" 2>&1); expect_rc 1 $? "--set $_v → refused"
done
out=$($ORCH balance claude-sdk@credits --set 1 --at "$($PY -c 'import datetime as d; print((d.datetime.now() + d.timedelta(hours=2)).isoformat(timespec="minutes"))')" 2>&1)
expect_rc 1 $? "--at in the future → refused"
contains "$out" "in the future" "…says so"
out=$($ORCH balance claude-sdk@credits --at 10:00 2>&1); expect_rc 1 $? "--at without --set → refused"
out=$(ORCH_WORKER=run-x $ORCH balance claude-sdk@credits --set 1 2>&1); expect_rc 1 $? "an executor (ORCH_WORKER) may not --set"
$PY - "$ORCH_HOME/balances.json" <<'EOF' && ok "refusals left the entry as it was (the figure entered last)" || bad "a refusal changed balances.json"
import json, sys
e = json.load(open(sys.argv[1], encoding="utf-8"))["claude-sdk@credits"]
assert e["amount"] == 50 and e["source"] == "manual", e
EOF
$PY - "$ORCH_HOME/balances.json" <<'EOF'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
d.pop("claude-sdk@credits", None)
json.dump(d, open(sys.argv[1], "w", encoding="utf-8"))
EOF
# the pace counts from the first use in the period, not from its start: a period of 25½ days (it began Mar 1, 00:00 UTC),
# credits $100, and one burst of $30 → tight when the burst was an hour ago, a slow $1.50/day when it was 20 days ago
$PY - "$(native "$PLUGIN/bin/orch")" "$(native "$REPO")" <<'EOF' && ok "credits pace: from the first use in the period (1 day at least), the earlier of the first record and the Console figure" || bad "credits pace from the first use"
import datetime as dt, importlib.machinery, importlib.util, sys
loader = importlib.machinery.SourceFileLoader("pace_orch", sys.argv[1])
spec = importlib.util.spec_from_loader(loader.name, loader)
m = importlib.util.module_from_spec(spec)
loader.exec_module(m)
SCOPE, WHERE = "claude-sdk@credits", sys.argv[2]
T = dt.datetime(2026, 3, 26, 12, tzinfo=dt.timezone.utc).astimezone()
m.now = lambda: T
m.scope_credits = lambda s: (100.0, 1) if s == SCOPE else (None, None)
cache = {}
m.balance_cache = lambda: cache
def rec(ago, cost):
    return {"label": SCOPE, "project": "", "cost": cost, "ts": (T - ago).isoformat(), "sid": None}
def forecast(records):
    return m.credits_forecast(SCOPE, WHERE, records)
day, hour = dt.timedelta(days=1), dt.timedelta(hours=1)
assert m.cycle_start(1, T).astimezone(dt.timezone.utc) == dt.datetime(2026, 3, 1, tzinfo=dt.timezone.utc)
f = forecast([rec(hour, 30.0)])                      # one burst an hour ago: the day's minimum applies
assert abs(f["pace"] - 30.0) < 1e-9 and f["state"] == "tight" and abs(f["left"] - 70.0) < 1e-9, f
f = forecast([rec(20 * day, 30.0)])                  # the same $30 twenty days ago
assert abs(f["pace"] - 1.5) < 1e-9 and f["state"] != "tight" and abs(f["expire"] - (70 - 1.5 * 5.5)) < 1e-6, f
f = forecast([rec(hour, 10.0), rec(5 * day, 2.0), rec(3 * day, 18.0)])      # the earliest record of the period counts
assert abs(f["pace"] - 30.0 / 5.0) < 1e-6, f
f = forecast([rec(30 * day, 40.0), rec(2 * day, 4.0)])      # before the period's start: neither spent nor the start of the pace
assert abs(f["pace"] - 2.0) < 1e-9 and abs(f["spent"] - 4.0) < 1e-9, f
f = forecast([])                                     # nothing yet: the period's start, spent 0
assert f["pace"] == 0 and f["state"] != "tight", f
# a Console figure counts from its time; spending before it is known, its timing is not
cache[SCOPE] = {"amount": 70.0, "currency": "USD", "source": "manual", "at": (T - 10 * day).isoformat()}
f = forecast([])
assert abs(f["spent"] - 30.0) < 1e-9 and abs(f["pace"] - 3.0) < 1e-9 and f["console"], f          # $30 in 10 days, not 25½
f = forecast([rec(20 * day, 5.0)])                   # a record from before the figure is earlier still
assert abs(f["pace"] - 30.0 / 20.0) < 1e-6, f
f = forecast([rec(hour, 5.0)])                       # a run after the figure: its spend is subtracted, the figure's time counts
assert abs(f["left"] - 65.0) < 1e-9 and abs(f["pace"] - 3.5) < 1e-9, f
cache[SCOPE] = {"amount": 70.0, "currency": "USD", "source": "manual", "at": (T - 12 * hour).isoformat()}
f = forecast([])
assert abs(f["pace"] - 30.0) < 1e-9 and f["state"] == "tight", f                       # a day at least
cache[SCOPE] = {"amount": 70.0, "currency": "USD", "source": "manual", "at": (T - 30 * day).isoformat()}
f = forecast([])                                     # a figure of the previous period says nothing about this one
assert f["console"] is None and f["pace"] == 0, f
# the status line passes `spent` and no records: the first use is still read (from the spend cache)
cache.clear()
m.spend_cache_update = lambda: ([rec(20 * day, 30.0)], False)
f = m.credits_forecast(SCOPE, WHERE, None, 30.0)
assert abs(f["pace"] - 1.5) < 1e-9, f
EOF
# out of credits → exit 75, blocked until the next period starts
out=$(FAKE_SDK=credits $SDKRUN $ORCH run claude-sdk "x"); expect_rc 75 $? "plan credits used up → exit 75"
NEXT=$($PY -c '
import calendar, datetime, sys
d = int(sys.argv[1]); t = datetime.datetime.now(datetime.timezone.utc)
y, m = (t.year + 1, 1) if t.month == 12 else (t.year, t.month + 1)
print(datetime.datetime(y, m, min(d, calendar.monthrange(y, m)[1]), tzinfo=datetime.timezone.utc).astimezone().strftime("%d.%m"))' "$DAY")
out=$($ORCH quota show); contains "$out" "claude-sdk@credits .*exhausted until .*$NEXT" "…blocked until the next credit period"
$ORCH quota clear claude-sdk@credits >/dev/null
out=$(FAKE_SDK=credits-errors $SDKRUN $ORCH run claude-sdk "x"); expect_rc 75 $? "…also when only the result's error list says billing_error"
$ORCH quota clear claude-sdk@credits >/dev/null
# plan credits without a cycle day count by calendar month: used up → blocked until the 1st
printf 'ANTHROPIC_CREDITS_KEY2=sk-ant-credits2-fake\n' >> "$T/home/secrets.env"
$ORCH profile set claude-sdk monthly --key ANTHROPIC_CREDITS_KEY2 --credits 50 >/dev/null
out=$(FAKE_SDK=credits $SDKRUN $ORCH run claude-sdk --profile monthly "x"); expect_rc 75 $? "credits without a cycle day used up → exit 75"
FIRST=$($PY -c 'import datetime; t = datetime.date.today(); print("01.%02d" % (1 if t.month == 12 else t.month + 1))')
out=$($ORCH quota show); contains "$out" "claude-sdk@monthly .*exhausted until $FIRST" "…blocked until the 1st of next month"
$ORCH quota clear claude-sdk@monthly >/dev/null
out=$($ORCH profile set claude-sdk twin --key ANTHROPIC_CREDITS_KEY2 --credits 50 2>&1); expect_rc 1 $? "two credit profiles on one key → refused"
contains "$out" "use the same key ANTHROPIC_CREDITS_KEY2" "…each would count the whole amount"
$ORCH profile rm claude-sdk monthly --force >/dev/null
out=$(FAKE_SDK=429 $SDKRUN $ORCH run claude-sdk "x"); expect_rc 75 $? "API rate limit → exit 75"
$ORCH quota clear claude-sdk@credits >/dev/null
# the credits key never serves Claude Code: not a claude profile, not orch run claude, not the session's apiKeyHelper
out=$($ORCH profile set claude work --key ANTHROPIC_CREDITS_KEY 2>&1); expect_rc 1 $? "a claude profile on the credits key → refused"
contains "$out" "do not pay for Claude Code" "…and the reason is given"
$PY - "$ORCH_HOME/profiles.json" <<'EOF'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
d["providers"].setdefault("claude", {}).setdefault("profiles", {})["hand"] = {"key": "ANTHROPIC_CREDITS_KEY"}
json.dump(d, open(sys.argv[1], "w", encoding="utf-8"))
EOF
out=$(FAKE_CLAUDE=ok $ORCH run claude --profile hand "x"); expect_rc 75 $? "hand-edited claude profile on the credits key → orch run claude refused"
contains "$out" "PROFILE_DENIED claude@hand" "…as PROFILE_DENIED"
out=$($ORCH profile set codex unrelated --models gpt-6.1-terra 2>&1); expect_rc 0 $? "…a hand-edited conflict does not block unrelated profile changes"
$ORCH profile rm codex unrelated --force >/dev/null
out=$($ORCH key claude@hand 2>&1); expect_rc 1 $? "…and the apiKeyHelper prints no key"
lacks "$out" "sk-ant-credits-fake" "…the key appears nowhere"
$ORCH profile rm claude hand --force >/dev/null
# a paid key in the claude executor whose organization has no credits for Claude Code → exit 75, top-up block
printf 'ANTHROPIC_PAID_KEY=sk-ant-paid-fake\n' >> "$T/home/secrets.env"
mkdir -p "$T/claude-cfg"                     # the claude adapter's login folder (standalone run)
$ORCH profile set claude paid --key ANTHROPIC_PAID_KEY >/dev/null
out=$(FAKE_CLAUDE=credit $ORCH run claude --profile paid "x"); expect_rc 75 $? "claude on a key without Claude Code credits → exit 75"
contains "$out" "never do" "…the message says plan credits do not pay for Claude Code"
out=$($ORCH quota show); contains "$out" "claude@paid .*exhausted" "…blocked until a top-up"
$ORCH quota clear claude@paid >/dev/null
$ORCH profile rm claude paid --force >/dev/null
# a run that used two models, with cache reads and writes: the ledger keeps them per model and prices cache writes at
# the cache-write rate (opus input 4, cache read 0.20, cache write 5, output 20; haiku 0.10, 0.01, 0.125, 0.50 per 1M)
export FAKE_SDK_LIVE; FAKE_SDK_LIVE="$(native "$T/sdk_live.json")"
rm -f "$T/sdk_live.json"
out=$(FAKE_SDK=multi $SDKRUN $ORCH run claude-sdk --profile credits --model opus --task "sdk multi" "x"); expect_rc 0 $? "claude-sdk run with two models"
$PY - "$ORCH_HOME/usage.jsonl" "$T/sdk_live.json" <<'EOF' && ok "two models: usage.json and usage_live.json keep cache reads and writes per model; the cost uses the cache-write rate" || bad "multi-model usage"
import json, sys
r = [json.loads(l) for l in open(sys.argv[1], encoding="utf-8") if '"sdk multi"' in l][-1]
u = r["usage"]
assert (u["input_tokens"], u["cached_input_tokens"], u["output_tokens"], u["cache_write_tokens"]) == \
    (126000, 2100000, 12000, 120000), u
assert r["model"] == "claude-opus-5-5", r
assert u["models"] == {
    "claude-opus-5-5": {"input_tokens": 101000, "cached_input_tokens": 2000000, "output_tokens": 10000,
                        "cache_write_tokens": 100000},
    "claude-haiku-5-5": {"input_tokens": 25000, "cached_input_tokens": 100000, "output_tokens": 2000,
                         "cache_write_tokens": 20000}}, u["models"]
opus = 1000 * 4.0 + 100000 * 5.0 + 2000000 * 0.20 + 10000 * 20.0
haiku = 5000 * 0.10 + 20000 * 0.125 + 100000 * 0.01 + 2000 * 0.50
assert abs(r["cost_usd"] - (opus + haiku) / 1e6) < 1e-9, (r["cost_usd"], (opus + haiku) / 1e6)     # 1.109
live = json.load(open(sys.argv[2], encoding="utf-8"))
assert live["models"] == u["models"] and live["cache_write_tokens"] == 120000, live
assert live["input_tokens"] == 126000 and live["cached_input_tokens"] == 2100000 and live["model"] == "claude-opus-5-5", live
EOF
# the main model of a run: the family of the requested model, else the most tokens in total (a short run's background
# model may write more output); the same in usage.json (write_usage) and usage_live.json (write_live, through run())
mkdir -p "$T/mainmodel"
$PY -B - "$(native "$PLUGIN/adapters")" "$(native "$T/mainmodel")" <<'EOF' && ok "a run's main model: the requested family, else the most tokens in total, live and final" || bad "main model of a run"
import json, os, sys
from pathlib import Path
sys.path.insert(0, sys.argv[1])
import _claude_headless as H
d = Path(sys.argv[2])
HAIKU, SONNET = "claude-haiku-5-5", "claude-sonnet-5-6"
USED = ((HAIKU, 1208, 0, 16), (SONNET, 7011, 5072, 4))
result = {"usage": {"input_tokens": 8219, "cache_read_input_tokens": 5072, "output_tokens": 20},
          "modelUsage": {m: {"inputTokens": i, "cacheReadInputTokens": cr, "outputTokens": o} for m, i, cr, o in USED}}
events = [{"type": "assistant", "message": {"id": m, "model": m, "content": [], "usage":
           {"input_tokens": i, "cache_read_input_tokens": cr, "output_tokens": o}}} for m, i, cr, o in USED]
(d / "stream.py").write_text("".join("print(%r)\n" % json.dumps(e) for e in events), encoding="utf-8")
(d / "prompt").write_text("x", encoding="utf-8")
os.environ.update({"ORCH_RUN_DIR": str(d), "ORCH_PROMPT_FILE": str(d / "prompt"), "ORCH_CWD": str(d)})
def read(name):
    return json.loads((d / name).read_text(encoding="utf-8"))["model"]
for requested, want in (("sonnet", SONNET), (SONNET, SONNET), ("haiku", HAIKU), ("claude-sonnet-5-6[1m]", SONNET),
                        ("deepseek-v4-pro", SONNET), ("", SONNET), (None, SONNET), ("opus", SONNET)):
    H.write_usage(d, result, requested)
    assert read("usage.json") == want, (requested, read("usage.json"))
    H.run([sys.executable, str(d / "stream.py")], dict(os.environ), requested)
    assert read("usage_live.json") == want, (requested, read("usage_live.json"))
# several models of the requested family: the most tokens in total among them
many = {"claude-opus-5-5": {"input_tokens": 10, "output_tokens": 9},
        "claude-opus-5-6": {"input_tokens": 100, "output_tokens": 1}, SONNET: {"input_tokens": 1000}}
assert H.main_model(many, "opus") == "claude-opus-5-6"
EOF
# the adapter hands the requested model on to the live usage
out=$(FAKE_SDK=short $SDKRUN $ORCH run claude-sdk --model haiku --task "sdk short" "x"); expect_rc 0 $? "claude-sdk short run with a background model"
$PY - "$ORCH_HOME/usage.jsonl" "$T/sdk_live.json" <<'EOF' && ok "…logged under the requested model, live and final" || bad "short run: main model"
import json, sys
r = [json.loads(l) for l in open(sys.argv[1], encoding="utf-8") if '"sdk short"' in l][-1]
live = json.load(open(sys.argv[2], encoding="utf-8"))
assert r["model"] == "claude-haiku-5-5" and live["model"] == "claude-haiku-5-5", (r["model"], live)
EOF
# the real runner turns SDK messages into the stream the adapter reads (a fake claude_agent_sdk package)
mkdir -p "$T/fakesdk/claude_agent_sdk"
cat > "$T/fakesdk/claude_agent_sdk/__init__.py" <<'EOF'
import json, os
from dataclasses import dataclass, field
@dataclass
class TextBlock:
    text: str
@dataclass
class ToolUseBlock:
    id: str
    name: str
    input: dict
@dataclass
class ToolResultBlock:
    tool_use_id: str
    content: object = None
    is_error: object = None
@dataclass
class AssistantMessage:
    content: list
    model: str
    error: object = None
    usage: object = None
    message_id: object = None
@dataclass
class UserMessage:
    content: object
@dataclass
class ResultMessage:
    subtype: str
    duration_ms: int
    duration_api_ms: int
    is_error: bool
    num_turns: int
    session_id: str
    total_cost_usd: object = None
    usage: object = None
    result: object = None
    model_usage: object = None
    permission_denials: object = None
    api_error_status: object = None
    errors: object = None
class ClaudeAgentOptions:
    def __init__(self, **kw):
        self.kw = kw
async def query(prompt, options):
    json.dump({"prompt": prompt, "options": options.kw}, open(os.environ["FAKE_SDK_OPTS"], "w", encoding="utf-8"))
    yield AssistantMessage([TextBlock("looking"), ToolUseBlock("t1", "Read", {"file_path": "a"})], "claude-haiku-5-5",
                           usage={"input_tokens": 10, "output_tokens": 2}, message_id="m1")
    yield UserMessage([ToolResultBlock("t1", "denied", True)])
    yield AssistantMessage([], "claude-haiku-5-5", error="billing_error")
    yield ResultMessage("success", 5, 4, True, 1, "s1", result="Credit balance too low", usage={"input_tokens": 10},
                        model_usage={"claude-haiku-5-5": {"inputTokens": 10, "outputTokens": 2}})
EOF
printf 'ROLE\n\nPROJECT-RULES\n' > "$T/sdk-system.md"
SDKSYS="$(native "$T/sdk-system.md")"
printf '{"cwd": ".", "model": "haiku", "effort": "low", "tools": ["Read"], "allowed": [], "disallowed": ["Read(**/.env)"], "system_file": "%s", "extra_args": {"no-session-persistence": null}, "client_app": "lanewise/test"}' "$(printf '%s' "$SDKSYS" | sed 's/\\/\\\\/g')" > "$T/sdkspec.json"
export FAKE_SDK_OPTS; FAKE_SDK_OPTS="$(native "$T/sdkopts.json")"
out=$(printf 'the prompt' | PYTHONPATH="$(native "$T/fakesdk")" $PY "$(native "$PLUGIN/adapters/_agent_sdk_runner.py")" "$(native "$T/sdkspec.json")"); rc=$?
expect_rc 0 $rc "the runner drives query() to a result"
$PY - "$out" "$T/sdkopts.json" "$SDKSYS" <<'EOF' && ok "…as stream-json events, with the options the adapter asked for" || { bad "runner events"; echo "$out"; }
import json, sys
ev = [json.loads(l) for l in sys.argv[1].splitlines() if l.strip()]
assert [e["type"] for e in ev] == ["assistant", "user", "assistant", "result"], ev
assert ev[0]["message"]["content"][1] == {"type": "tool_use", "id": "t1", "name": "Read", "input": {"file_path": "a"}}
assert ev[0]["message"]["usage"]["input_tokens"] == 10 and ev[0]["message"]["id"] == "m1"
assert ev[1]["message"]["content"][0]["is_error"] is True
assert ev[3]["assistant_errors"] == ["billing_error"] and ev[3]["modelUsage"]["claude-haiku-5-5"]["outputTokens"] == 2
o = json.load(open(sys.argv[2], encoding="utf-8"))
k = o["options"]
assert o["prompt"] == "the prompt" and k["setting_sources"] == [] and k["permission_mode"] == "dontAsk", k
assert k["strict_mcp_config"] is True and k["system_prompt"] == {"type": "preset", "preset": "claude_code"}, k   # no "append"
assert k["extra_args"] == {"no-session-persistence": None, "append-system-prompt-file": sys.argv[3]}, k["extra_args"]
sysfile = open(k["extra_args"]["append-system-prompt-file"], encoding="utf-8").read()
assert "ROLE" in sysfile and "PROJECT-RULES" in sysfile, sysfile
assert k["client_app"] == "lanewise/test" and k["disallowed_tools"] == ["Read(**/.env)"], k
assert k["max_buffer_size"] == 64 * 1024 * 1024, k          # an image over ~750 KB overflowed the SDK's 1 MiB default
EOF
out=$(printf 'x' | PYTHONPATH="" $PY "$(native "$PLUGIN/adapters/_agent_sdk_runner.py")" "$(native "$T/sdkspec.json")" 2>&1); expect_rc 3 $? "the runner without the SDK package → exit 3"
contains "$out" "orch agent-sdk install" "…and it names the install command"
out=$($ORCH agent-sdk 2>&1); expect_rc 1 $? "orch agent-sdk: not installed here"
contains "$out" "orch agent-sdk install" "…and it says how to install"
out=$($ORCH doctor 2>&1)
contains "$out" "· Agent SDK (claude-sdk) *optional, for a Claude plan's API credits: orch agent-sdk install" "orch doctor: the Agent SDK, optional and not installed"
mkdir -p "$ORCH_HOME/agent-sdk/venv/Scripts" "$ORCH_HOME/agent-sdk/venv/bin"
printf '' > "$ORCH_HOME/agent-sdk/venv/Scripts/python.exe"; printf '' > "$ORCH_HOME/agent-sdk/venv/bin/python"
out=$($ORCH doctor 2>&1)
contains "$out" "✘ Agent SDK (claude-sdk) .*does not load claude-agent-sdk" "orch doctor: an environment that does not load the SDK is a problem"
rm -rf "$ORCH_HOME/agent-sdk/venv"
# runs killed together with `orch run`: no status in meta.json, the process gone, nothing written for 5 minutes →
# logged once as KILLED with the usage of usage_live.json, at the time of its last write
DEADPID=$($PY -c 'import os; print(os.getpid())')           # a process that has run and ended
$PY -c 'import os, time; print(os.getpid(), flush=True); time.sleep(300)' > "$T/alive.pid" &
ALIVEJOB=$!
for _i in $(seq 1 100); do [[ -s "$T/alive.pid" ]] && break; sleep 0.1; done
ALIVEPID=$(cat "$T/alive.pid")
mkdir -p "$T/other"
$PY - "$REPO/.lanewise/runs" "$(native "$T/other")" "$DEADPID" "$ALIVEPID" "$T/orphans.json" "$ORCH_HOME/usage.jsonl" <<'EOF'
import datetime, json, os, platform, sys, time
runs, other, dead, alive, out, ledger = sys.argv[1:7]
dead, alive = int(dead), int(alive)
now = time.time()
usage = {"input_tokens": 2000000, "cached_input_tokens": 0, "output_tokens": 100000, "model": "claude-sonnet-5-5"}
expect = {}
here = {"host": platform.node(), "platform": sys.platform}     # what `orch run` records beside the pid
def make(base, rid, pid, age, begun=None, extra=None):
    d = os.path.join(base, rid)
    os.makedirs(d)
    # `begun`: when the run started, if not before its files (a live process must not look newer than its run)
    started = datetime.datetime.fromtimestamp(begun or now - age - 120).astimezone().isoformat(timespec="seconds")
    meta = {"id": rid, "provider": "claude-sdk", "profile": "credits", "model": "sonnet", "effort": "high",
            "mode": "write", "task": "orphan " + rid, "session": "sess-orphan", "cwd": os.path.dirname(os.path.dirname(base)),
            "started": started, "label": "claude-sdk@credits", "billing": "api"}
    if pid is not None:
        meta["pid"] = pid
    meta.update(extra or {})
    json.dump(meta, open(os.path.join(d, "meta.json"), "w", encoding="utf-8"))
    json.dump(usage, open(os.path.join(d, "usage_live.json"), "w", encoding="utf-8"))
    open(os.path.join(d, "log.txt"), "w", encoding="utf-8").write("working\n")
    for name in ("usage_live.json", "log.txt"):
        os.utime(os.path.join(d, name), (now - age, now - age))
    expect[rid] = now - age
make(runs, "orph-dead", dead, 600, extra=here)    # the process is gone and the files are 10 minutes old → logged
make(runs, "orph-fresh", dead, 60)            # the files changed a minute ago → left alone
# a pid of another platform or machine (a project folder shared by WSL and Windows) is not ours to look up: left alone
make(runs, "orph-otherplat", dead, 600, extra=dict(here, platform="other-os"))
make(runs, "orph-otherhost", dead, 600, extra=dict(here, host="another-host.invalid"))
make(runs, "orph-alive", alive, 600, begun=now)   # the process runs → left alone
make(runs, "orph-nopid", None, 7 * 3600)      # an older orch (no pid): dead after 6 hours of quiet → logged
make(os.path.join(other, ".lanewise", "runs"), "orph-other", dead, 600)    # another project, known from the ledger
with open(ledger, "a", encoding="utf-8") as f:
    f.write(json.dumps({"kind": "run", "id": "known-other", "project": "other", "project_path": other,
                        "provider": "claude-sdk", "status": "OK", "cost_usd": 0,
                        "ts": datetime.datetime.now().astimezone().isoformat(timespec="microseconds")}) + "\n")
json.dump(expect, open(out, "w", encoding="utf-8"))
EOF
out=$($ORCH status)
contains "$out" "Logged 3 runs killed together with orch run (status KILLED): " "status logs the killed runs and says so"
killed_check() {   # <expected count of KILLED records>
  $PY - "$ORCH_HOME/usage.jsonl" "$T/orphans.json" "$1" "$REPO/.lanewise/runs" "$(native "$T/other")/.lanewise/runs" <<'EOF'
import datetime, json, os, sys
recs = [json.loads(l) for l in open(sys.argv[1], encoding="utf-8")]
expect = json.load(open(sys.argv[2], encoding="utf-8"))
killed = [r for r in recs if r.get("status") == "KILLED"]
assert len(killed) == int(sys.argv[3]), [r.get("id") for r in killed]
by = {r["id"]: r for r in killed}
assert set(by) == {"orph-dead", "orph-nopid", "orph-other"}, sorted(by)
for rid, r in by.items():
    assert r["kind"] == "run" and r["provider"] == "claude-sdk" and r["label"] == "claude-sdk@credits", r
    assert r["billing"] == "api" and r["model"] == "claude-sonnet-5-5" and r["task"] == "orphan " + rid, r
    assert r["usage"]["input_tokens"] == 2000000 and r["cost_usd"] > 0, r
    ts = datetime.datetime.fromisoformat(r["ts"]).timestamp()
    assert abs(ts - expect[rid]) < 2, (rid, r["ts"], expect[rid])           # the files' time, not now
    assert r["elapsed_s"] >= 100, r
for base, rid in ((sys.argv[4], "orph-dead"), (sys.argv[4], "orph-nopid"), (sys.argv[5], "orph-other")):
    meta = json.load(open(os.path.join(base, rid, "meta.json"), encoding="utf-8"))
    assert meta["status"] == "KILLED" and meta["usage"]["output_tokens"] == 100000 and meta["finished"], meta
    assert meta["elapsed_s"] >= 100, meta
for rid in ("orph-fresh", "orph-alive", "orph-otherplat", "orph-otherhost"):
    meta = json.load(open(os.path.join(sys.argv[4], rid, "meta.json"), encoding="utf-8"))
    assert "status" not in meta, meta
EOF
}
killed_check 3 && ok "usage log: KILLED records with the usage, the cost and the files' time; fresh and live runs untouched; another project found" || bad "killed runs in the usage log"
$PY - "$REPO/.lanewise/runs" <<'EOF' && ok "a dead-pid, quiet run of another platform or host is not logged and keeps no status" || bad "a run of another platform or host was swept"
import json, os, sys
for rid in ("orph-otherplat", "orph-otherhost"):
    meta = json.load(open(os.path.join(sys.argv[1], rid, "meta.json"), encoding="utf-8"))
    assert "status" not in meta and "finished" not in meta, meta
EOF
$PY - "$REPO/.lanewise/runs" <<'EOF' && ok "meta.json of a run records the host and the platform beside the pid" || bad "host and platform in meta.json"
import json, os, platform, sys
metas = [json.load(open(os.path.join(sys.argv[1], d, "meta.json"), encoding="utf-8")) for d in os.listdir(sys.argv[1])
         if not d.startswith("orph-")]
mine = [m for m in metas if m.get("task") == "sdk lane"]
assert mine and mine[0].get("platform") == sys.platform and mine[0].get("host") == platform.node(), metas
EOF
out=$($ORCH status)
lacks "$out" "killed together with orch run" "a second orch status logs nothing more"
killed_check 3 && ok "…and the usage log still holds each run once" || bad "a killed run was logged twice"
# two sweeps at the same time: one record per run
$PY - "$REPO/.lanewise/runs/orph-late" "$DEADPID" <<'EOF'
import datetime, json, os, sys, time
d = sys.argv[1]; os.makedirs(d)
t = time.time() - 700
json.dump({"id": "orph-late", "provider": "claude-sdk", "model": "sonnet", "mode": "write", "task": "late", "cwd": os.path.dirname(os.path.dirname(os.path.dirname(d))),
           "started": datetime.datetime.fromtimestamp(t - 60).astimezone().isoformat(timespec="seconds"), "pid": int(sys.argv[2]),
           "label": "claude-sdk@credits", "billing": "api"}, open(os.path.join(d, "meta.json"), "w", encoding="utf-8"))
json.dump({"input_tokens": 10, "output_tokens": 1, "model": "claude-sonnet-5-5"}, open(os.path.join(d, "usage_live.json"), "w", encoding="utf-8"))
os.utime(os.path.join(d, "usage_live.json"), (t, t))
EOF
$ORCH status >/dev/null 2>&1 & S1=$!
$ORCH status >/dev/null 2>&1 & S2=$!
wait $S1 $S2
[[ $(grep -c '"id": "orph-late"' "$ORCH_HOME/usage.jsonl") == 1 ]] && ok "two sweeps at once log a run once" || bad "a run killed together with orch run was logged $(grep -c '"id": "orph-late"' "$ORCH_HOME/usage.jsonl") times"
kill "$ALIVEJOB" 2>/dev/null; wait "$ALIVEJOB" 2>/dev/null
# a ledger record from before the Console's figure is already in it: the typed-in figure is not reduced by it
out=$($ORCH balance claude-sdk@credits --set 92.77 2>&1); expect_rc 0 $? "balance figure typed in after the killed runs"
out=$($ORCH status)
contains "$(flat "$out")" "Claude plan credits — [A-Z]* · Claude SDK@credits left \$92\.77 of \$100 until .* console \$92\.77 at" "a killed run logged at its last write, before the figure, is not subtracted from it"
$PY - "$ORCH_HOME/balances.json" <<'EOF'
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
d.pop("claude-sdk@credits", None)
json.dump(d, open(sys.argv[1], "w", encoding="utf-8"))
EOF
$ORCH profile use claude-sdk inherit >/dev/null
