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
if mode != "multi":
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
contains "$out" "Claude plan credits (Claude SDK@credits): \$99\.99 of \$100 left" "status: what is left is rounded down, never up"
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
contains "$out" "Claude plan credits (Claude SDK@credits): \$9[78]\.[0-9][0-9] of \$100 left until" "status: credits left in this period (earlier spend not counted)"
contains "$out" "keep them for a TIGHT Claude week" "status: a long period ahead → keep them"
contains "$out" "credit period" "API keys line names the credit period"
out=$(printf '%s' '{"session_id":"sess-sdk","workspace":{"current_dir":"'"$(native "$REPO")"'"}}' | $ORCH statusline)
contains "$out" "Claude SDK@credits.*until" "status line shows the credits and their end"
# a cycle day of tomorrow: the period ends within a day and most of it would expire → SURPLUS
TOMORROW=$($PY -c 'import datetime; print((datetime.datetime.now(datetime.timezone.utc) + datetime.timedelta(days=1)).day)')
$ORCH profile set claude-sdk credits --cycle-day "$TOMORROW" >/dev/null
out=$($ORCH status); contains "$out" "SURPLUS: give Claude work to orch run claude-sdk" "status: credits that would expire → SURPLUS"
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
  contains "$out" "Claude plan credits (Claude SDK@credits): \$9[78]\.[0-9][0-9] of \$100 left until" "status under TZ=$_tz: spend before 00:00 UTC of the cycle day is not counted"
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
contains "$out" "Claude plan credits (Claude SDK@credits): \$89\.77 of \$100 left (Console \$92\.77 at [0-9][0-9]:[0-9][0-9], less orch's runs since) until" "status: the Console's figure less the run recorded after it"
contains "$out" "Claude SDK@credits .*Console \$92\.77 (entered" "status: the API keys line shows the typed-in figure, not \"no balance API\""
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
contains "$out" "Claude plan credits (Claude SDK@credits): \$94\.9[0-9] of \$100 left until" "status: the earlier period's figure is ignored (orch's own estimate)"
lacks "$(grep "Claude plan credits" <<<"$out")" "Console" "…and the credits line does not claim it"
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
$ORCH profile use claude-sdk inherit >/dev/null
