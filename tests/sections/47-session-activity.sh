# needs:
echo "── session activity: work and idle intervals (orch activity)"
AH="$ORCH_HOME/activity"
act() { CLAUDE_CODE_SESSION_ID=sess-hk $ORCH hook "$1" <<<"$2"; }
rm -rf "$AH"
act session-start '{"session_id":"sess-hk","source":"startup"}' >/dev/null
act user-prompt '{"session_id":"sess-hk","prompt":"secret operator text"}' >/dev/null
act user-prompt '{"session_id":"sess-hk","prompt":"<task-notification>\n<task-id>bq1</task-id>"}' >/dev/null
out=$(act post-tool '{"session_id":"sess-hk","tool_name":"Bash","tool_input":{"command":"until free; do sleep 30; done","description":"Wait for free memory","run_in_background":true},"tool_response":{"stdout":"","backgroundTaskId":"bq1"},"duration_ms":30}')
contains "$out" "background task bq1 counts as waiting" "post-tool: a background launch gets its class in the turn"
contains "$out" "orch activity mark bq1 work" "post-tool: the notice says how to correct the class"
$PY -c "import json,sys; json.loads(sys.argv[1])" "$out" && ok "post-tool: the notice is valid hook JSON" || bad "post-tool: invalid JSON"
out=$(CLAUDE_CODE_SESSION_ID=sess-cls $ORCH hook post-tool <<<'{"session_id":"sess-cls","tool_name":"Bash","tool_input":{"command":"python mem.py","description":"Measure memory usage","run_in_background":true},"tool_response":{"backgroundTaskId":"bq2"},"duration_ms":30}')
contains "$out" "background task bq2 counts as work" "a task that only names memory, with no waiting word, works"
CLAUDE_CODE_SESSION_ID=sess-sub $ORCH hook post-tool <<<'{"session_id":"sess-sub","agent_id":"ag1","tool_name":"Grep","tool_input":{"pattern":"x"},"duration_ms":5}' >/dev/null
CLAUDE_CODE_SESSION_ID=sess-sub $ORCH hook post-tool <<<'{"session_id":"sess-sub","tool_name":"Bash","tool_input":{"command":"ls"},"duration_ms":5}' >/dev/null
$PY - "$(native "$AH/sess-sub.jsonl")" <<'EOF' && ok "a subagent's tool call is marked as one" || bad "a subagent's call is not marked"
import json, sys
sub, main = [json.loads(l) for l in open(sys.argv[1], encoding="utf-8")]
assert sub["e"] == "tool" and sub["sub"] == 1 and sub["tool"] == "Grep", sub
assert main["e"] == "tool" and "sub" not in main, main
EOF
out=$(act post-tool '{"session_id":"sess-hk","tool_name":"Bash","tool_input":{"command":"rm -rf build","description":"Wait for 9 GB of free memory"},"duration_ms":90000}')
[[ -z "$out" ]] && ok "post-tool: a foreground command adds no notice" || bad "post-tool: noisy for a foreground command: $out"
for ev in tool-failure notification stop-failure interrupt; do
  out=$(act "$ev" '{"session_id":"sess-hk","tool_name":"Bash","tool_input":{"command":"rm -rf build"},"notification_type":"permission_prompt","error":"rate_limit"}'); rc=$?
  [[ $rc -eq 0 && -z "$out" ]] && ok "hook $ev: silent, exit 0" || bad "hook $ev: rc=$rc out=$out"
done
act stop '{"session_id":"sess-hk","background_tasks":[{"id":"bq1","type":"shell","status":"running","description":"Wait for free memory","command":"until free; do sleep 30; done"},{"id":"a7","type":"subagent","status":"running","description":"Review the diff"},{"id":"d1","type":"dream","status":"running"},{"id":"old","type":"shell","status":"completed","description":"Run tests"}],"session_crons":[{"id":"c1"}]}' >/dev/null
act session-end '{"session_id":"sess-hk","reason":"prompt_input_exit"}' >/dev/null
f="$AH/sess-hk.jsonl"
[[ -f "$f" ]] && ok "hooks write the session's activity file" || bad "no activity file: $(ls "$AH" 2>&1)"
$PY - "$(native "$f")" <<'EOF' && ok "activity lines: events, kinds, background tasks and their classes" || bad "activity lines are wrong"
import json, sys
lines = [json.loads(l) for l in open(sys.argv[1], encoding="utf-8")]
ev = [l["e"] for l in lines]
assert ev == ["start", "prompt", "prompt", "tool", "tool", "tool", "notice", "stopfail", "interrupt", "stop", "end"], ev
assert lines[0]["src"] == "startup" and lines[0].get("project"), lines[0]
assert [l["kind"] for l in lines if l["e"] == "prompt"] == ["operator", "task"]
assert lines[3]["bg"] == {"id": "bq1", "type": "shell", "cls": "wait", "by": "words", "desc": "Wait for free memory"}, lines[3]
assert lines[4]["wait"] == "Wait for 9 GB of free memory" and lines[4]["ms"] == 90000, lines[4]
assert lines[5]["tool"] == "Bash" and lines[6]["type"] == "permission_prompt" and lines[7]["err"] == "rate_limit"
stop = lines[9]
assert [(t["id"], t["cls"]) for t in stop["bg"]] == [("bq1", "wait"), ("a7", "work")], stop
assert stop["crons"] == 1 and lines[10]["why"] == "prompt_input_exit"
EOF
lacks "$(cat "$f")" "secret operator text" "activity lines hold no prompt text"
lacks "$(cat "$f")" "rm -rf" "activity lines hold no command"
lacks "$(cat "$f")" "until free" "activity lines hold no background command"
out=$(echo 'not json' | CLAUDE_CODE_SESSION_ID=sess-hk $ORCH hook notification); expect_rc 0 $? "notification hook survives garbage input"
out=$(CLAUDE_CODE_SESSION_ID=sess-perm $ORCH hook permission <<<'{"session_id":"sess-perm","tool_name":"Bash"}'); rc=$?
[[ $rc -eq 0 && -z "$out" && ! -e "$AH/sess-perm.jsonl" ]] && ok "a retired permission hook: silent, exit 0, nothing written" \
  || bad "the retired permission hook: rc=$rc out=$out"
rm -f "$AH/sess-off.jsonl" "$AH/sess-sdk.jsonl" "$AH/sess-wk.jsonl"
echo '{"session_id":"sess-off"}' | ORCH_ACTIVITY=0 $ORCH hook stop >/dev/null
echo '{"session_id":"sess-sdk"}' | CLAUDE_CODE_ENTRYPOINT=sdk-cli $ORCH hook stop >/dev/null
echo '{"session_id":"sess-wk"}' | ORCH_WORKER=dee-1 $ORCH hook stop >/dev/null
[[ ! -e "$AH/sess-off.jsonl" && ! -e "$AH/sess-sdk.jsonl" && ! -e "$AH/sess-wk.jsonl" ]] \
  && ok "no activity with ORCH_ACTIVITY=0, in a headless SDK run or inside a worker" || bad "activity recorded where it must not be"
mkdir -p "$T/act-plain"
(cd "$T/act-plain" && echo "{\"session_id\":\"sess-plain\",\"cwd\":\"$(native "$T/act-plain")\"}" | $ORCH hook stop >/dev/null)
grep -q '"e":"stop"' "$AH/sess-plain.jsonl" 2>/dev/null && ok "a Stop is recorded in a folder without a Lanewise state folder" \
  || bad "no Stop recorded outside a Lanewise project"

# the intervals of a known day, from activity lines written here (local times, so the day is the same in any zone)
$PY - "$(native "$AH")" "$(native "$f")" <<'EOF' || bad "cannot write the activity fixtures"
import datetime as dt, json, sys
proj = json.loads(open(sys.argv[2], encoding="utf-8").readline())["project"]
def t(day, h, m, s=0):
    return dt.datetime(2025, 10, day, h, m, s).astimezone().isoformat(timespec="milliseconds")
def w(name, recs):
    with open(sys.argv[1] + "/" + name + ".jsonl", "w", encoding="utf-8") as f:
        for i, r in enumerate(recs):
            if i == 0:
                r["project"] = proj
            f.write(json.dumps(r) + "\n")
memory = {"id": "b1", "type": "shell", "cls": "wait", "by": "words", "desc": "Wait for free memory"}
suite = {"id": "b2", "type": "shell", "cls": "work", "by": "words", "desc": "Run the test suite"}
w("sess-a", [
    {"t": t(7, 9, 0), "e": "start", "src": "startup", "pid": "999999999"},
    {"t": t(7, 9, 1), "e": "prompt", "kind": "operator"},
    {"t": t(7, 9, 5), "e": "perm", "tool": "Bash"},
    {"t": t(7, 9, 7), "e": "tool", "tool": "Bash", "ms": 1000},
    {"t": t(7, 9, 10), "e": "tool", "tool": "Bash", "ms": 120000, "wait": "Wait for free memory"},
    {"t": t(7, 9, 20), "e": "stop", "bg": [memory]},
    {"t": t(7, 9, 30), "e": "mark", "cls": "work"},
    {"t": t(7, 9, 40), "e": "prompt", "kind": "task"},
    {"t": t(7, 9, 45), "e": "stop", "bg": [suite]},
    {"t": t(7, 9, 50), "e": "reason", "text": "the next task from the operator"},
    {"t": t(7, 10, 0), "e": "prompt", "kind": "operator"},
    {"t": t(7, 10, 5), "e": "stop"},
    {"t": t(7, 10, 30), "e": "end", "why": "prompt_input_exit"},
    {"t": t(7, 23, 50), "e": "start", "src": "resume", "pid": "999999999"},
    {"t": t(7, 23, 55), "e": "prompt", "kind": "operator"},
    {"t": t(8, 0, 10), "e": "tool", "tool": "Read", "ms": 5},
    {"t": t(8, 0, 20), "e": "stop"},
])
w("sess-b", [
    {"t": t(7, 9, 50), "e": "start", "src": "startup"},
    {"t": t(7, 9, 50, 30), "e": "prompt", "kind": "operator"},
    {"t": t(7, 10, 10), "e": "stop", "bg": [dict(memory, id="b9")]},
    {"t": t(7, 10, 12), "e": "mark", "task": "b9", "cls": "work"},
    {"t": t(7, 10, 15), "e": "start", "src": "resume"},
    {"t": t(7, 10, 16), "e": "prompt", "kind": "limit"},
    {"t": t(7, 10, 20), "e": "stopfail", "err": "rate_limit"},
    {"t": t(7, 10, 40), "e": "end", "why": "other"},
])
EOF
out=$($ORCH activity --day 2025-10-07 --session sess-a --json); rc=$?
expect_rc 0 $rc "orch activity --json for one session"
$PY - "$out" <<'EOF' && ok "intervals: turns, waits for the operator, a permission prompt, a waiting command and task, background work" || bad "intervals of a known day are wrong"
import json, sys
d = json.loads(sys.argv[1])["days"][0]
s = d["sessions"][0]
hm = lambda x: x[11:19]
work = [(hm(x["start"]), hm(x["end"]), x["what"]) for x in s["work"]]
idle = [(hm(x["start"]), hm(x["end"]), x["waiting_for"], x.get("reason")) for x in s["idle"]]
assert work == [("09:01:00", "09:05:00", "turn"), ("09:06:59", "09:08:00", "turn"), ("09:10:00", "09:20:00", "turn"),
                ("09:30:00", "09:40:00", "background work"), ("09:40:00", "09:45:00", "turn"),
                ("09:45:00", "10:00:00", "background work"), ("10:00:00", "10:05:00", "turn"),
                ("23:55:00", "00:00:00", "turn")], work
assert idle == [("09:00:00", "09:01:00", "waiting for the operator", None),
                ("09:05:00", "09:06:59", "permission prompt", None),
                ("09:08:00", "09:10:00", "waiting command", None),
                ("09:20:00", "09:30:00", "waiting task", None),
                ("10:05:00", "10:30:00", "waiting for the operator", "the next task from the operator"),
                ("23:50:00", "23:55:00", "waiting for the operator", None)], idle
tot = s["totals"]
assert tot["work"] + tot["idle"] + tot["not_running"] == 86400, tot
assert tot["work"] == 4 * 60 + 61 + 10 * 60 + 10 * 60 + 5 * 60 + 15 * 60 + 5 * 60 + 5 * 60, tot
assert [(hm(x["start"]), hm(x["end"])) for x in s["not_running"]] == [("00:00:00", "09:00:00"), ("10:30:00", "23:50:00")]
EOF
out=$($ORCH activity --day 2025-10-08 --session sess-a --json)
$PY - "$out" <<'EOF' && ok "a turn across midnight is split; no SessionEnd and no live process: the run ends at its last event" || bad "midnight split or crash end is wrong"
import json, sys
s = json.loads(sys.argv[1])["days"][0]["sessions"][0]
assert [(x["start"][11:19], x["end"][11:19]) for x in s["work"]] == [("00:00:00", "00:20:00")], s["work"]
assert s["idle"] == [] and s["totals"]["work"] + s["totals"]["not_running"] == 86400, s
EOF
out=$($ORCH activity --day 2025-10-07 --session sess-b --json)
$PY - "$out" <<'EOF' && ok "a mark overrides a task's class; a resume after a crash; a limit error is idle" || bad "marks, resume or limit wait are wrong"
import json, sys
s = json.loads(sys.argv[1])["days"][0]["sessions"][0]
work = [(x["start"][11:19], x["end"][11:19], x["what"]) for x in s["work"]]
idle = [(x["start"][11:19], x["end"][11:19], x["waiting_for"]) for x in s["idle"]]
assert work == [("09:50:30", "10:10:00", "turn"), ("10:10:00", "10:12:00", "background work"),
                ("10:16:00", "10:20:00", "turn")], work
assert idle == [("09:50:00", "09:50:30", "waiting for the operator"), ("10:15:00", "10:16:00", "limit or its reset"),
                ("10:20:00", "10:40:00", "limit or its reset")], idle
EOF
out=$(cd "$REPO" && $ORCH activity --day 2025-10-07 --totals); rc=$?
expect_rc 0 $rc "orch activity --totals for this project"
contains "$out" "All 2 sessions: work 1h 06m" "two parallel sessions: work while at least one works"
contains "$out" "Check: 55m 01s + 44m 59s + 22h 20m = 24h 00m ✓" "a session's day adds up to 24 hours"
lacks "$out" "09:01:00" "--totals prints no intervals"
out=$(cd "$REPO" && $ORCH activity --day 2025-10-07)
contains "$out" "09:05:00–09:06:59    1m 59s  permission prompt: Bash" "the report lists idle intervals with what the session waited for"
contains "$out" "reason: the next task from the operator" "the report shows a recorded reason"
contains "$out" "background work: b2 Run the test suite" "the report names the background work"
out=$($ORCH activity --day 2025-10-07 --under "$(native "$T")" --totals)
contains "$out" "All 2 sessions" "--under finds the sessions of every project in the folder"
out=$($ORCH activity --day 2025-10-07 --project "$(native "$T/act-plain")")
contains "$out" "no session ran" "another project has its own sessions"

# a session with no activity lines: estimated from its transcript alone
TCFG="$T/claude-cfg/projects/$(native "$REPO" | sed 's/[^A-Za-z0-9]/-/g')"; mkdir -p "$TCFG"
$PY - "$(native "$TCFG/sess-tr.jsonl")" "$(native "$REPO")" <<'EOF' || bad "cannot write the transcript fixture"
import datetime as dt, json, sys
def z(h, m, s=0):
    return dt.datetime(2025, 10, 7, h, m, s).astimezone().astimezone(dt.timezone.utc).isoformat(timespec="milliseconds").replace("+00:00", "Z")
cwd = sys.argv[2]
rows = [
    {"type": "attachment", "timestamp": z(11, 0), "cwd": cwd, "attachment": {"type": "hook_success", "hookName": "SessionStart:startup"}},
    {"type": "ai-title", "aiTitle": "A test session"},
    {"type": "user", "timestamp": z(11, 1), "origin": {"kind": "human"}, "message": {"content": "do it"}},
    {"type": "assistant", "timestamp": z(11, 2), "message": {"content": [{"type": "tool_use", "id": "u1", "name": "Bash",
        "input": {"command": "gh run watch", "description": "Watch the CI run", "run_in_background": True}}]}},
    {"type": "user", "timestamp": z(11, 2, 1), "message": {"content": [{"type": "tool_result", "tool_use_id": "u1",
        "content": "Command running in background with ID: bx1. Output is being written to: x"}]}},
    {"type": "assistant", "timestamp": z(11, 3), "message": {"content": [{"type": "tool_use", "id": "u2", "name": "AskUserQuestion", "input": {}}]}},
    {"type": "user", "timestamp": z(11, 8), "message": {"content": [{"type": "tool_result", "tool_use_id": "u2", "content": "answered"}]}},
    {"type": "system", "subtype": "turn_duration", "timestamp": z(11, 10), "durationMs": 540000},
    {"type": "user", "timestamp": z(11, 20), "origin": {"kind": "task-notification"},
     "message": {"content": "<task-notification>\n<task-id>bx1</task-id>\n</task-notification>"}},
    {"type": "system", "subtype": "turn_duration", "timestamp": z(11, 25), "durationMs": 300000},
    {"type": "user", "timestamp": z(11, 40), "origin": {"kind": "human"}, "message": {"content": "next"}},
    {"type": "assistant", "timestamp": z(11, 41), "message": {"content": [{"type": "tool_use", "id": "u3", "name": "Bash",
        "input": {"command": "rm -rf x", "description": "Remove the build"}}]}},
    {"type": "user", "timestamp": z(11, 50), "message": {"content": [{"type": "tool_result", "tool_use_id": "u3", "content": "ok"}]}},
    {"type": "system", "subtype": "turn_duration", "timestamp": z(11, 52), "durationMs": 720000},
]
open(sys.argv[1], "w", encoding="utf-8").write("".join(json.dumps(r) + "\n" for r in rows))
EOF
out=$($ORCH activity --day 2025-10-07 --session sess-tr --json)
$PY - "$out" <<'EOF' && ok "transcript alone: turns, a question dialog while CI works is work, background CI as work, a long command undecided" || bad "the transcript estimate is wrong"
import json, sys
s = json.loads(sys.argv[1])["days"][0]["sessions"][0]
hm = lambda x: (x["start"][11:19], x["end"][11:19])
assert s["estimated"] and s["estimated_until"] is None and s["title"] == "A test session", s
assert [hm(x) + (x["what"],) for x in s["work"]] == [
    ("11:01:00", "11:03:00", "turn"), ("11:03:00", "11:08:00", "background work"), ("11:08:00", "11:10:00", "turn"),
    ("11:10:00", "11:20:00", "background work"),
    ("11:20:00", "11:25:00", "turn"), ("11:40:00", "11:41:00", "turn"), ("11:50:00", "11:52:00", "turn")], s["work"]
assert [hm(x) + (x["waiting_for"],) for x in s["idle"]] == [
    ("11:00:00", "11:01:00", "waiting for the operator"), ("11:25:00", "11:40:00", "waiting for the operator")], s["idle"]
assert [hm(x) for x in s["undecided"]] == [("11:41:00", "11:50:00")], s["undecided"]
t = s["totals"]
assert t["work"] + t["idle"] + t["undecided"] + t["not_running"] == 86400, t
EOF
out=$($ORCH activity --day 2025-10-07 --session sess-tr)
contains "$out" "(estimated from its transcript)" "the report marks an estimated session"
contains "$out" "Undecided: 9m 00s" "the report lists the undecided time apart"
# activity lines that begin mid-session: the transcript covers the time before them
$PY - "$(native "$TCFG/sess-mix.jsonl")" "$(native "$AH/sess-mix.jsonl")" <<'EOF' || bad "cannot write the mixed fixture"
import datetime as dt, json, sys
def at(h, m):
    return dt.datetime(2025, 10, 7, h, m).astimezone()
z = lambda h, m: at(h, m).astimezone(dt.timezone.utc).isoformat(timespec="milliseconds").replace("+00:00", "Z")
rows = [{"type": "user", "timestamp": z(13, 0), "origin": {"kind": "human"}, "message": {"content": "go"}},
        {"type": "system", "subtype": "turn_duration", "timestamp": z(13, 10), "durationMs": 600000},
        {"type": "user", "timestamp": z(13, 30), "origin": {"kind": "human"}, "message": {"content": "more"}}]
open(sys.argv[1], "w", encoding="utf-8").write("".join(json.dumps(r) + "\n" for r in rows))
lines = [{"t": at(13, 30).isoformat(), "e": "prompt", "kind": "operator"}, {"t": at(13, 40).isoformat(), "e": "stop"},
         {"t": at(13, 45).isoformat(), "e": "end", "why": "other"}]
open(sys.argv[2], "w", encoding="utf-8").write("".join(json.dumps(r) + "\n" for r in lines))
EOF
out=$($ORCH activity --day 2025-10-07 --session sess-mix)
contains "$out" "(estimated from its transcript until 13:30:00)" "activity lines from mid-session: the time before is estimated"
contains "$out" "13:10:00–13:30:00   20m 00s  waiting for the operator" "the estimate and the lines join into one day"

# parallel calls and a subagent during a permission prompt, a late notification, a note during a prompt, a subagent's
# prompt while the session waits, a limit failure with background work
$PY - "$(native "$AH")" "$(native "$f")" <<'EOF' || bad "cannot write the prompt fixture"
import datetime as dt, json, sys
proj = json.loads(open(sys.argv[2], encoding="utf-8").readline())["project"]
t = lambda h, m, s=0: dt.datetime(2025, 10, 9, h, m, s).astimezone().isoformat(timespec="milliseconds")
suite = {"id": "b3", "type": "shell", "cls": "work", "by": "words", "desc": "Run the test suite"}
recs = [
    {"t": t(11, 0), "e": "start", "src": "startup", "project": proj},
    {"t": t(11, 0, 10), "e": "prompt", "kind": "operator"},
    {"t": t(11, 1, 6), "e": "notice", "type": "permission_prompt"},
    {"t": t(11, 1, 20), "e": "tool", "tool": "Bash", "ms": 40000},
    {"t": t(11, 1, 40), "e": "tool", "tool": "Grep", "ms": 50000, "sub": 1},
    {"t": t(11, 2, 30), "e": "reason", "text": "the operator was away"},
    {"t": t(11, 3), "e": "tool", "tool": "Bash", "ms": 2000},
    {"t": t(11, 5), "e": "stop"},
    {"t": t(11, 5, 2), "e": "notice", "type": "permission_prompt"},
    {"t": t(11, 6), "e": "tool", "tool": "Bash", "ms": 1000},
    {"t": t(11, 7), "e": "stop"},
    {"t": t(11, 8, 6), "e": "notice", "type": "worker_permission_prompt"},
    {"t": t(11, 8, 30), "e": "tool", "tool": "Bash", "ms": 1000, "sub": 1},
    {"t": t(11, 9), "e": "tool", "tool": "Read", "ms": 5, "sub": 1},
    {"t": t(11, 10), "e": "prompt", "kind": "operator"},
    {"t": t(11, 12), "e": "stopfail", "err": "rate_limit", "bg": [suite]},
    {"t": t(11, 20), "e": "end", "why": "other"},
]
open(sys.argv[1] + "/sess-c.jsonl", "w", encoding="utf-8").write("".join(json.dumps(r) + "\n" for r in recs))
EOF
out=$($ORCH activity --day 2025-10-09 --session sess-c --json)
$PY - "$out" <<'EOF' && ok "permission prompts: calls begun before them work, a call after them ends them, nothing overlaps" || bad "permission prompt accounting is wrong"
import json, sys
s = json.loads(sys.argv[1])["days"][0]["sessions"][0]
hm = lambda x: (x["start"][11:19], x["end"][11:19])
work = [hm(x) + (x["what"],) for x in s["work"]]
idle = [hm(x) + (x["waiting_for"], x.get("reason")) for x in s["idle"]]
assert work == [("11:00:10", "11:01:20", "turn"), ("11:01:20", "11:01:40", "background work"),
                ("11:02:58", "11:05:00", "turn"), ("11:05:59", "11:07:00", "turn"), ("11:10:00", "11:12:00", "turn"),
                ("11:12:00", "11:20:00", "background work")], work
assert idle == [("11:00:00", "11:00:10", "waiting for the operator", None),
                ("11:01:40", "11:02:58", "permission prompt", "the operator was away"),
                ("11:05:00", "11:05:59", "permission prompt", None),
                ("11:07:00", "11:08:00", "waiting for the operator", None),
                ("11:08:00", "11:08:29", "permission prompt", None),
                ("11:08:29", "11:10:00", "waiting for the operator", None)], idle
spans = sorted((x["start"], x["end"]) for x in s["work"] + s["idle"])
assert all(a[1] <= b[0] for a, b in zip(spans, spans[1:])), spans
t = s["totals"]
assert t["work"] + t["idle"] + t["not_running"] == 86400, t
EOF
out=$(env -u CLAUDE_CODE_SESSION_ID $ORCH activity --session sess-arg note "given before the subcommand"); expect_rc 0 $? "orch activity --session ID note"
grep -q "given before the subcommand" "$AH/sess-arg.jsonl" 2>/dev/null && ok "--session before note names the session written" \
  || bad "--session before the subcommand was lost: $(ls "$AH")"
# a session that has waited since yesterday with no line written today is still in today's report
$PY - "$(native "$AH/sess-live.jsonl")" <<'EOF' || bad "cannot write the live fixture"
import datetime as dt, json, os, sys, time
y = dt.datetime.combine(dt.date.today() - dt.timedelta(days=1), dt.time(23, 0)).astimezone()
recs = [{"t": y.isoformat(), "e": "start", "src": "startup", "project": "/x"},
        {"t": (y + dt.timedelta(seconds=10)).isoformat(), "e": "prompt", "kind": "operator"},
        {"t": (y + dt.timedelta(minutes=1)).isoformat(), "e": "stop"}]
open(sys.argv[1], "w", encoding="utf-8").write("".join(json.dumps(r) + "\n" for r in recs))
m = (y + dt.timedelta(minutes=1)).timestamp()
os.utime(sys.argv[1], (m, m))
EOF
out=$(CLAUDE_CODE_SESSION_ID=sess-live $ORCH activity --session sess-live --json)
$PY - "$out" <<'EOF' && ok "a live session waiting since yesterday shows today, its wait running until now" || bad "a live session from yesterday is missing"
import json, sys
s = json.loads(sys.argv[1])["days"][0]["sessions"][0]
assert s["idle"][0]["start"][11:19] == "00:00:00" and s["idle"][0]["waiting_for"] == "waiting for the operator", s
EOF
# a stop request that failed leaves its task running (transcript)
$PY - "$(native "$TCFG/sess-ts.jsonl")" "$(native "$REPO")" <<'EOF' || bad "cannot write the stop fixture"
import datetime as dt, json, sys
z = lambda h, m, s=0: dt.datetime(2025, 10, 9, h, m, s).astimezone().astimezone(dt.timezone.utc).isoformat(timespec="milliseconds").replace("+00:00", "Z")
rows = [
    {"type": "attachment", "timestamp": z(12, 0), "cwd": sys.argv[2], "attachment": {"type": "hook_success", "hookName": "SessionStart:startup"}},
    {"type": "user", "timestamp": z(12, 1), "origin": {"kind": "human"}, "message": {"content": "go"}},
    {"type": "assistant", "timestamp": z(12, 2), "message": {"content": [{"type": "tool_use", "id": "u1", "name": "Bash",
        "input": {"command": "make test", "description": "Run the test suite", "run_in_background": True}}]}},
    {"type": "user", "timestamp": z(12, 2, 1), "message": {"content": [{"type": "tool_result", "tool_use_id": "u1",
        "content": "Command running in background with ID: bs1."}]}},
    {"type": "assistant", "timestamp": z(12, 3), "message": {"content": [{"type": "tool_use", "id": "u2", "name": "TaskStop", "input": {"task_id": "bs1"}}]}},
    {"type": "user", "timestamp": z(12, 3, 1), "message": {"content": [{"type": "tool_result", "tool_use_id": "u2", "is_error": True, "content": "could not stop"}]}},
    {"type": "system", "subtype": "turn_duration", "timestamp": z(12, 5), "durationMs": 240000},
    {"type": "user", "timestamp": z(12, 30), "origin": {"kind": "task-notification"}, "message": {"content": "<task-notification>\n<task-id>bs1</task-id>"}},
    {"type": "system", "subtype": "turn_duration", "timestamp": z(12, 31), "durationMs": 60000},
]
open(sys.argv[1], "w", encoding="utf-8").write("".join(json.dumps(r) + "\n" for r in rows))
EOF
out=$($ORCH activity --day 2025-10-09 --session sess-ts --json)
$PY - "$out" <<'EOF' && ok "transcript: a failed TaskStop leaves the background work running" || bad "a failed TaskStop ended the task"
import json, sys
s = json.loads(sys.argv[1])["days"][0]["sessions"][0]
assert [(x["start"][11:19], x["end"][11:19], x["what"]) for x in s["work"]] == [
    ("12:01:00", "12:05:00", "turn"), ("12:05:00", "12:30:00", "background work"), ("12:30:00", "12:31:00", "turn")], s["work"]
EOF
out=$(cd "$REPO" && $ORCH activity --day 2025-10-07 --json)
$PY - "$out" <<'EOF' && ok "all sessions: undecided time is kept apart from work" || bad "the union counts undecided time as work"
import json, sys
u = json.loads(sys.argv[1])["days"][0]["all_sessions"]
assert u["undecided"] == 540 and u["work"] + u["undecided"] + u["idle"] + u["not_running"] == 86400, u
EOF
contains "$(cd "$REPO" && $ORCH activity --day 2025-10-07 --totals)" "· undecided 9m 00s ·" "the joint line names the undecided time"
if ! command -v cygpath >/dev/null 2>&1; then      # TZ selects the zone on POSIX only
  TZ=Europe/Berlin $PY - "$(native "$AH/sess-dst.jsonl")" <<'EOF' || bad "cannot write the clock-change fixture"
import datetime as dt, json, sys
t = lambda d, h, m: dt.datetime(2025, 10, d, h, m).astimezone().isoformat()
recs = [{"t": t(26, 22, 0), "e": "start", "src": "startup", "project": "/x"}, {"t": t(26, 22, 1), "e": "prompt", "kind": "operator"},
        {"t": t(26, 23, 30), "e": "stop"}, {"t": t(27, 0, 30), "e": "end", "why": "other"}]
open(sys.argv[1], "w", encoding="utf-8").write("".join(json.dumps(r) + "\n" for r in recs))
EOF
  out=$(TZ=Europe/Berlin $ORCH activity --day 2025-10-26 --session sess-dst)
  contains "$out" "23:30:00–24:00:00" "a day the clocks go back: its last hour reads 23:30, its end 24:00"
  contains "$out" "= 25h 00m ✓" "a day the clocks go back adds up to 25 hours"
fi

# reasons and marks from the command line; retention
out=$(CLAUDE_CODE_SESSION_ID=sess-cli $ORCH activity note "waiting for free memory"); expect_rc 0 $? "orch activity note"
CLAUDE_CODE_SESSION_ID=sess-cli $ORCH activity mark bq7 wait >/dev/null; expect_rc 0 $? "orch activity mark TASK wait"
CLAUDE_CODE_SESSION_ID=sess-cli $ORCH activity mark work >/dev/null; expect_rc 0 $? "orch activity mark work (no task)"
$PY - "$(native "$AH/sess-cli.jsonl")" <<'EOF' && ok "note and mark lines" || bad "note or mark lines are wrong"
import json, sys
lines = [json.loads(l) for l in open(sys.argv[1], encoding="utf-8")]
assert [(l["e"], l.get("text"), l.get("task"), l.get("cls")) for l in lines] == [
    ("reason", "waiting for free memory", None, None), ("mark", None, "bq7", "wait"), ("mark", None, None, "work")], lines
EOF
CLAUDE_CODE_SESSION_ID=sess-cli $ORCH activity mark bq7 maybe >/dev/null 2>&1; expect_rc 2 $? "mark refuses a class other than wait, work or operator"
CLAUDE_CODE_SESSION_ID=sess-cli $ORCH activity note >/dev/null 2>&1; expect_rc 2 $? "note refuses an empty reason"
env -u CLAUDE_CODE_SESSION_ID $ORCH activity note "x" >/dev/null 2>&1; expect_rc 2 $? "note outside a session asks for --session"
$ORCH activity --since 2025-10-08 --until 2025-10-07 >/dev/null 2>&1; expect_rc 2 $? "--since after --until is refused"
touch "$AH/sess-keep.jsonl"
$PY -c "import os, sys, time; t = time.time() - 61 * 86400; os.utime(sys.argv[1], (t, t))" "$(native "$AH/sess-a.jsonl")"
echo '{"session_id":"sess-x"}' | $ORCH hook session-end >/dev/null
[[ ! -e "$AH/sess-a.jsonl" && -e "$AH/sess-keep.jsonl" ]] && ok "SessionEnd removes activity files older than 60 days" \
  || bad "retention: $(ls "$AH")"

# a large transcript is read once: a later report reads only the lines added since, and equals a whole reading
$PY - "$(native "$TCFG/sess-big.jsonl")" "$(native "$REPO")" <<'EOF' || bad "cannot write the large transcript"
import datetime as dt, json, sys
z = lambda h, m: dt.datetime(2025, 10, 10, h, m).astimezone().astimezone(dt.timezone.utc).isoformat(timespec="milliseconds").replace("+00:00", "Z")
rows = [{"type": "attachment", "timestamp": z(9, 0), "cwd": sys.argv[2], "attachment": {"type": "hook_success", "hookName": "SessionStart:startup"}},
        {"type": "user", "timestamp": z(9, 1), "origin": {"kind": "human"}, "message": {"content": "go"}}]
rows += [{"type": "progress", "data": "x" * 2000}] * 600          # 1.2 MB: a transcript this large is kept
rows += [{"type": "system", "subtype": "turn_duration", "timestamp": z(9, 20)}]
open(sys.argv[1], "w", encoding="utf-8").write("".join(json.dumps(r) + "\n" for r in rows))
EOF
works() { $PY -c "import json,sys; print(' '.join(x['start'][11:16] + '-' + x['end'][11:16] for x in json.loads(sys.argv[1])['days'][0]['sessions'][0]['work']))" "$1"; }
out=$($ORCH activity --day 2025-10-10 --session sess-big --json)
[[ -f "$AH/transcripts/sess-big.json" && "$(works "$out")" == "09:01-09:20" ]] && ok "a large transcript's reading is kept" \
  || bad "no kept reading or a wrong one: $(works "$out"); $(ls "$AH/transcripts" 2>&1)"
z() { $PY -c "import datetime as dt,sys; print(dt.datetime(2025, 10, 10, int(sys.argv[1]), int(sys.argv[2])).astimezone().astimezone(dt.timezone.utc).isoformat(timespec='milliseconds').replace('+00:00', 'Z'))" "$1" "$2"; }
printf '{"type": "user", "timestamp": "%s", "origin": {"kind": "human"}, "message": {"content": "more"}}\n{"type": "system", "subtype": "turn_dur' \
  "$(z 9 40)" >> "$TCFG/sess-big.jsonl"
out=$($ORCH activity --day 2025-10-10 --session sess-big --json)
fresh=$(ORCH_ACTIVITY=0 $ORCH activity --day 2025-10-10 --session sess-big --json)
[[ "$out" == "$fresh" && "$(works "$out")" == "09:01-09:20" ]] && ok "a line still being written is left for later" \
  || bad "a half-written line: kept $(works "$out"); whole $(works "$fresh")"
printf 'ation", "timestamp": "%s"}\n' "$(z 9 50)" >> "$TCFG/sess-big.jsonl"
out=$($ORCH activity --day 2025-10-10 --session sess-big --json)
fresh=$(ORCH_ACTIVITY=0 $ORCH activity --day 2025-10-10 --session sess-big --json)
[[ "$(works "$out")" == "09:01-09:20 09:40-09:50" && "$out" == "$fresh" ]] \
  && ok "the line finished later is read, and the kept reading equals a whole one" || bad "kept: $(works "$out"); whole: $(works "$fresh")"
head -n 2 "$TCFG/sess-big.jsonl" > "$T/big-head" && mv "$T/big-head" "$TCFG/sess-big.jsonl"
$PY -c "import sys; open(sys.argv[1], 'a').write('x' * (1 << 20) + '\n')" "$(native "$TCFG/sess-big.jsonl")"
printf '{"type": "system", "subtype": "turn_duration", "timestamp": "%s"}\n' "$(z 9 5)" >> "$TCFG/sess-big.jsonl"
out=$($ORCH activity --day 2025-10-10 --session sess-big --json)
[[ "$(works "$out")" == "09:01-09:05" ]] && ok "a transcript that did not only grow is read again from its start" \
  || bad "a rewritten transcript: $(works "$out")"
touch "$AH/transcripts/sess-old.json"
$PY -c "import os, sys, time; t = time.time() - 61 * 86400; os.utime(sys.argv[1], (t, t))" "$(native "$AH/transcripts/sess-old.json")"
echo '{"session_id":"sess-x"}' | $ORCH hook session-end >/dev/null
[[ ! -e "$AH/transcripts/sess-old.json" && -e "$AH/transcripts/sess-big.json" ]] \
  && ok "SessionEnd removes a kept reading not updated for 60 days" || bad "kept readings: $(ls "$AH/transcripts")"

# orch usage --daily: the session time of the days it covers
mkdir -p "$T/act-usage" "$T/act-none"
(cd "$T/act-usage" && echo "{\"session_id\":\"sess-u0\",\"cwd\":\"$(native "$T/act-usage")\"}" | $ORCH hook stop >/dev/null)
YDAY=$($PY -c "import datetime as dt; print(dt.date.today() - dt.timedelta(days=1))")
$PY - "$(native "$AH")" <<'EOF' || bad "cannot write the usage fixtures"
import datetime as dt, json, os, sys
d = sys.argv[1]
first = lambda name: json.loads(open(os.path.join(d, name + ".jsonl"), encoding="utf-8").readline())["project"]
proj, other = first("sess-u0"), first("sess-plain")
os.remove(os.path.join(d, "sess-u0.jsonl"))
y = dt.date.today() - dt.timedelta(days=1)
t = lambda h, m: dt.datetime.combine(y, dt.time(h, m)).astimezone().isoformat()
def w(name, project, recs):
    recs[0]["project"] = project
    open(os.path.join(d, name + ".jsonl"), "w", encoding="utf-8").write("".join(json.dumps(r) + "\n" for r in recs))
w("sess-u1", proj, [{"t": t(10, 0), "e": "start", "src": "startup"}, {"t": t(10, 0), "e": "prompt", "kind": "operator"},
                    {"t": t(10, 30), "e": "stop"}, {"t": t(11, 0), "e": "prompt", "kind": "operator"},
                    {"t": t(11, 10), "e": "stop"}, {"t": t(11, 15), "e": "end", "why": "other"}])
w("sess-u2", proj, [{"t": t(10, 20), "e": "start", "src": "startup"}, {"t": t(10, 20), "e": "prompt", "kind": "operator"},
                    {"t": t(10, 50), "e": "stop"}, {"t": t(10, 50), "e": "end", "why": "other"}])
w("sess-u3", other, [{"t": t(12, 0), "e": "start", "src": "startup"}, {"t": t(12, 0), "e": "prompt", "kind": "operator"},
                     {"t": t(12, 5), "e": "stop"}, {"t": t(12, 5), "e": "end", "why": "other"}])
EOF
daily() { $ORCH usage --daily --since "$YDAY" --until "$YDAY" "$@"; }
out=$(daily --project "$(native "$T/act-usage")" --json)
$PY - "$out" <<'EOF' && ok "usage --daily --json: the sessions' work and idle time, all sessions together, per day and project" \
  || bad "usage --daily: wrong session time"
import datetime as dt, json, sys
a = json.loads(sys.argv[1])["activity"]
y = dt.date.today() - dt.timedelta(days=1)
day = round((dt.datetime.combine(y + dt.timedelta(days=1), dt.time()).astimezone()
             - dt.datetime.combine(y, dt.time()).astimezone()).total_seconds())
assert (a["sessions"], a["work"], a["idle"], a["undecided"], a["estimated"]) == (2, 4200, 2100, 0, False), a
assert a["idle_by"] == {"waiting for the operator": 2100}, a
assert a["all_sessions"] == {"work": 3600, "undecided": 0, "idle": 900, "not_running": day - 4500, "asleep": 0}, a
assert [(d["day"], d["sessions"], d["work"], d["idle"], d["idle_by"]) for d in a["days"]] == [
    (str(y), 2, 4200, 2100, {"waiting for the operator": 2100})], a
assert [(p["sessions"], p["work"], p["idle"]) for p in a["projects"]] == [(2, 4200, 2100)], a
EOF
out=$(daily --project "$(native "$T/act-usage")" --by day)
contains "$out" "Session time (orch activity), 2 sessions: work 1h 10m · idle 35m 00s (each session's own, added up)" \
  "usage --daily: the sessions' work and idle time added up"
contains "$out" "  Together: work 1h 00m (at least one working) · idle 15m 00s (running, none working) · not running" \
  "usage --daily: all sessions together"
contains "$out" "  Idle by what was awaited: waiting for the operator 35m 00s" "usage --daily: the idle time by what was awaited"
contains "$out" "  Session time, 2 sessions: work 1h 10m · idle 35m 00s (added up); together: work 1h 00m" \
  "usage --daily --by day: each day's session time"
out=$(daily --under "$(native "$T")")
contains "$out" "act-usage" "usage --daily --under: the session time per project"
contains "$out" "work 5m 00s · idle 0s · 1 session" "usage --daily --under: a second project's line"
out=$(daily --project "$(native "$T/act-none")")
contains "$out" "Session time (orch activity): no session ran on these days." "usage --daily: a project with no session says so"
out=$(daily --project "$(native "$T/act-usage")" --provider claude --json)
$PY -c "import json, sys; assert json.loads(sys.argv[1])['activity'] is None" "$out" \
  && ok "usage --daily: a provider filter leaves the session time out (it is not per provider)" || bad "session time with a filter"

# transcripts: /exit ends a run, other local commands keep it; the permission decision of a call; a wait while
# background work runs is work
$PY - "$(native "$TCFG")" "$(native "$REPO")" "$(native "$AH")" <<'EOF' || bad "cannot write the local-command and permission fixtures"
import datetime as dt, json, sys
z = lambda h, m, s=0: dt.datetime(2025, 10, 12, h, m, s).astimezone().astimezone(dt.timezone.utc).isoformat(timespec="milliseconds").replace("+00:00", "Z")
cwd = sys.argv[2]
start = lambda h, m, src: {"type": "attachment", "timestamp": z(h, m), "cwd": cwd, "attachment": {"type": "hook_success", "hookName": "SessionStart:" + src}}
human = lambda h, m: {"type": "user", "timestamp": z(h, m), "origin": {"kind": "human"}, "message": {"content": "go"}}
local = lambda h, m, name: {"type": "user", "timestamp": z(h, m), "message": {"content": "<command-name>/%s</command-name>\n            <command-message>%s</command-message>\n            <command-args></command-args>" % (name, name)}}
done = lambda h, m: {"type": "system", "subtype": "turn_duration", "timestamp": z(h, m), "durationMs": 1}
def call(i, h, m, h2, m2, desc, source=None, bg=False):
    use = {"type": "assistant", "timestamp": z(h, m), "message": {"content": [{"type": "tool_use", "id": "c%d" % i, "name": "Bash",
           "input": dict({"command": "x", "description": desc}, **({"run_in_background": True} if bg else {}))}]}}
    res = {"type": "user", "timestamp": z(h2, m2), "message": {"content": [{"type": "tool_result", "tool_use_id": "c%d" % i,
           "content": "Command running in background with ID: bp%d." % i if bg else "ok"}]}}
    if source:
        res["permissionDecision"] = {"decision": "accept", "source": source}
    return [use, res]
def w(name, rows):
    open(sys.argv[1] + "/" + name + ".jsonl", "w", encoding="utf-8").write("".join(json.dumps(r) + "\n" for r in rows))
w("sess-exit", [start(14, 0, "startup"), human(14, 1), done(14, 5), start(14, 10, "compact"), local(14, 20, "model"),
                local(14, 50, "exit"), {"type": "user", "timestamp": z(14, 50), "message": {"content": "<local-command-stdout>Bye!</local-command-stdout>"}},
                start(15, 0, "resume"), human(15, 1), done(15, 2)])
w("sess-pd", [start(16, 0, "startup"), human(16, 1)]
    + call(1, 16, 2, 16, 10, "Run the test suite", "config")
    + call(2, 16, 11, 16, 30, "Remove the build", "user_temporary")
    + call(3, 16, 31, 16, 31, "Run the CI suite", "config", bg=True)
    + call(4, 16, 32, 16, 40, "Delete the cache", "user_temporary")
    + [{"type": "attachment", "timestamp": z(16, 41), "attachment": {"type": "queued_command", "origin": {"kind": "task-notification"}, "prompt": "<task-notification><task-id>bp3</task-id></task-notification>"}}]
    + call(5, 16, 42, 16, 50, "Move the logs", "user_temporary")
    + call(6, 16, 51, 16, 56, "Something long")
    + [done(17, 0)])
# hook lines that lost their SessionEnd: the transcript's /exit ends the run
w("sess-hx", [start(22, 0, "startup"), human(22, 1), done(22, 5), local(22, 40, "exit")])
t = lambda h, m, s=0: dt.datetime(2025, 10, 12, h, m, s).astimezone().isoformat(timespec="milliseconds")
open(sys.argv[3] + "/sess-hx.jsonl", "w", encoding="utf-8").write("".join(json.dumps(r) + "\n" for r in [
    {"t": t(22, 0), "e": "start", "src": "startup", "pid": "999999999"}, {"t": t(22, 1), "e": "prompt", "kind": "operator"},
    {"t": t(22, 5), "e": "stop"}]))
EOF
acts() { $ORCH activity --day 2025-10-12 --session "$1" --json; }
same() { if [[ "$1" == "$2" ]]; then ok "$3"; else bad "$3"; printf '  got:  %s\n  want: %s\n' "$1" "$2"; fi; }
spans() { $PY -c "
import json, sys
s = json.loads(sys.argv[1])['days'][0]['sessions'][0]
k = {'work': 'what', 'idle': 'waiting_for', 'undecided': None}
print(' | '.join(c + ': ' + ', '.join(x['start'][11:16] + '-' + x['end'][11:16] + ('' if not k[c] else ' ' + x[k[c]]) for x in s[c]) for c in k))
" "$1"; }
out=$(spans "$(acts sess-exit)")
same "$out" "work: 14:01-14:05 turn, 15:01-15:02 turn | idle: 14:00-14:01 waiting for the operator, 14:05-14:50 waiting for the operator, 15:00-15:01 waiting for the operator | undecided: " \
  "transcript: a compaction and /model keep the run going, /exit ends it"
out=$(spans "$(acts sess-pd)")
same "$out" "work: 16:01-16:11 turn, 16:30-16:32 turn, 16:32-16:40 background work, 16:40-16:42 turn, 16:50-16:51 turn, 16:56-17:00 turn | idle: 16:00-16:01 waiting for the operator, 16:11-16:30 permission prompt, 16:42-16:50 permission prompt | undecided: 16:51-16:56" \
  "transcript: a call with no prompt works, one the operator allowed waits for them (work while background CI runs), one with no decision is undecided"
out=$(spans "$(acts sess-hx)")
same "$out" "work: 22:01-22:05 turn | idle: 22:00-22:01 waiting for the operator, 22:05-22:40 waiting for the operator | undecided: " \
  "hook lines without their SessionEnd: the transcript's /exit ends the run"

# a mark without a task holds for the tasks running then, across turns, until the next mark; a permission prompt
# while background work runs is work; with no task running, a mark switches only the wait open then
$PY - "$(native "$AH")" "$(native "$f")" <<'EOF' || bad "cannot write the mark fixtures"
import datetime as dt, json, sys
proj = json.loads(open(sys.argv[2], encoding="utf-8").readline())["project"]
t = lambda h, m, s=0: dt.datetime(2025, 10, 12, h, m, s).astimezone().isoformat(timespec="milliseconds")
then_suite = {"id": "bw1", "type": "shell", "cls": "wait", "by": "words", "desc": "Wait for 9 GB of free memory, then run the suite"}
def w(name, recs):
    recs[0]["project"] = proj
    open(sys.argv[1] + "/" + name + ".jsonl", "w", encoding="utf-8").write("".join(json.dumps(r) + "\n" for r in recs))
w("sess-st", [
    {"t": t(18, 0), "e": "start", "src": "startup"}, {"t": t(18, 1), "e": "prompt", "kind": "operator"},
    {"t": t(18, 2), "e": "tool", "tool": "Bash", "ms": 100, "bg": then_suite},
    {"t": t(18, 3), "e": "stop", "bg": [then_suite]},
    {"t": t(18, 10), "e": "mark", "cls": "work"},
    {"t": t(18, 20), "e": "prompt", "kind": "operator"}, {"t": t(18, 25), "e": "stop", "bg": [then_suite]},
    {"t": t(18, 30), "e": "prompt", "kind": "operator"},
    {"t": t(18, 31, 6), "e": "notice", "type": "permission_prompt"},
    {"t": t(18, 33), "e": "tool", "tool": "Bash", "ms": 1000},
    {"t": t(18, 35), "e": "stop", "bg": [then_suite]},
    {"t": t(18, 40), "e": "mark", "cls": "wait"},
    {"t": t(18, 50), "e": "end", "why": "other"}])
w("sess-nm", [
    {"t": t(19, 0), "e": "start", "src": "startup"}, {"t": t(19, 1), "e": "prompt", "kind": "operator"},
    {"t": t(19, 2), "e": "stop"}, {"t": t(19, 5), "e": "mark", "cls": "work"},
    {"t": t(19, 10), "e": "prompt", "kind": "operator"}, {"t": t(19, 12), "e": "stop"},
    {"t": t(19, 20), "e": "end", "why": "other"}])
EOF
out=$(spans "$(acts sess-st)")
same "$out" "work: 18:01-18:03 turn, 18:10-18:20 background work, 18:20-18:25 turn, 18:25-18:30 background work, 18:30-18:31 turn, 18:31-18:32 background work, 18:32-18:35 turn, 18:35-18:40 background work | idle: 18:00-18:01 waiting for the operator, 18:03-18:10 waiting task, 18:40-18:50 waiting task | undecided: " \
  "a mark without a task lasts across turns while its task runs; a permission prompt during background work is work"
contains "$($ORCH activity --day 2025-10-12 --session sess-st)" "bw1 Wait for 9 GB of free memory, then run the suite (marked as work)" \
  "the report names a task the mark switched"
out=$(spans "$(acts sess-nm)")
same "$out" "work: 19:01-19:02 turn, 19:05-19:10 background work, 19:10-19:12 turn | idle: 19:00-19:01 waiting for the operator, 19:02-19:05 waiting for the operator, 19:12-19:20 waiting for the operator | undecided: " \
  "with no task running, a mark switches the wait open then, until the next turn"

# the operator's corrections of past spans
$PY - "$(native "$AH")" "$(native "$f")" <<'EOF' || bad "cannot write the fix fixture"
import datetime as dt, json, sys
proj = json.loads(open(sys.argv[2], encoding="utf-8").readline())["project"]
t = lambda h, m: dt.datetime(2025, 10, 12, h, m).astimezone().isoformat(timespec="milliseconds")
recs = [{"t": t(20, 0), "e": "start", "src": "startup", "project": proj}, {"t": t(20, 1), "e": "prompt", "kind": "operator"},
        {"t": t(20, 5), "e": "stop"}, {"t": t(20, 30), "e": "end", "why": "other"},
        {"t": t(21, 0), "e": "start", "src": "resume"}, {"t": t(21, 1), "e": "prompt", "kind": "operator"},
        {"t": t(21, 2), "e": "stop"}, {"t": t(21, 10), "e": "end", "why": "other"}]
open(sys.argv[1] + "/sess-fx.jsonl", "w", encoding="utf-8").write("".join(json.dumps(r) + "\n" for r in recs))
EOF
fix() { $ORCH activity fix --session "$1" --day 2025-10-12 "${@:2}"; }
out=$(fix sess-fx 20:10-20:20 work --reason "reading the output"); expect_rc 0 $? "orch activity fix"
contains "$out" "Session sess-fx, 2025-10-12 20:10:00–20:20:00: 10m 00s counts as work, marked as the operator's time (was idle 10m 00s)." \
  "fix says what it changed"
out=$(fix sess-fx "20:25:00–21:05" work); expect_rc 0 $? "fix over a span the session partly did not run (the report's dash)"
contains "$out" "10m 00s of running time counts as work" "fix counts only the time the session ran"
fix sess-fx 20:15-20:18 idle >/dev/null; expect_rc 0 $? "a later fix over an earlier one"
out=$(acts sess-fx)
$PY - "$out" <<'EOF' && ok "fixes: the operator's time is work, marked as theirs; the later fix wins; not running stays" || bad "fixes are applied wrong"
import json, sys
s = json.loads(sys.argv[1])["days"][0]["sessions"][0]
hm = lambda x: (x["start"][11:16], x["end"][11:16])
work = [hm(x) + (x["what"], x.get("operator", False), x.get("reason")) for x in s["work"]]
idle = [hm(x) + (x["waiting_for"], x.get("operator", False)) for x in s["idle"]]
assert work == [("20:01", "20:05", "turn", False, None), ("20:10", "20:15", "the operator's time", True, "reading the output"),
                ("20:18", "20:20", "the operator's time", True, "reading the output"),
                ("20:25", "20:30", "the operator's time", True, None), ("21:00", "21:05", "the operator's time", True, None)], work
assert idle == [("20:00", "20:01", "waiting for the operator", False), ("20:05", "20:10", "waiting for the operator", False),
                ("20:15", "20:18", "idle by the operator's word", True), ("20:20", "20:25", "waiting for the operator", False),
                ("21:05", "21:10", "waiting for the operator", False)], idle
assert [hm(x) for x in s["not_running"]][1] == ("20:30", "21:00"), s["not_running"]
t = s["totals"]
assert t["work"] + t["idle"] + t["not_running"] == 86400, t
EOF
contains "$($ORCH activity --day 2025-10-12 --session sess-fx)" "20:10:00–20:15:00    5m 00s  the operator's time — reason: reading the output" \
  "the report marks the operator's time"
fix sess-fx 22:00-22:30 work >/dev/null 2>&1; expect_rc 2 $? "fix refuses a span the session did not run"
fix sess-fx 20:10 work >/dev/null 2>&1; expect_rc 2 $? "fix refuses a span without its end"
fix sess-fx 20:10-20:70 work >/dev/null 2>&1; expect_rc 2 $? "fix refuses a time that does not exist"
fix sess-fx 20:10-20:20 busy >/dev/null 2>&1; expect_rc 2 $? "fix refuses a class other than work or idle"
fix sess-nobody 20:10-20:20 work >/dev/null 2>&1; expect_rc 2 $? "fix refuses an unknown session"
fix sess- 20:10-20:20 work >/dev/null 2>&1; expect_rc 2 $? "fix refuses a prefix that names several sessions"
$ORCH activity fix --session sess-fx --day "$(date -d tomorrow +%F 2>/dev/null || $PY -c 'import datetime; print(datetime.date.today() + datetime.timedelta(days=1))')" 10:00-11:00 work >/dev/null 2>&1
expect_rc 2 $? "fix refuses a span still ahead"
env -u CLAUDE_CODE_SESSION_ID -u ORCH_SESSION_ID $ORCH activity fix --day 2025-10-12 20:10-20:20 work >/dev/null 2>&1
expect_rc 2 $? "fix outside a session asks for --session"
# a session with no activity lines: the fix is its only line, and it keeps its own project and estimate
fix sess-pd 16:11-16:20 work >/dev/null; expect_rc 0 $? "fix of a session estimated from its transcript"
$PY - "$(native "$AH/sess-pd.jsonl")" <<'EOF' && ok "a fix line of a session with no lines names no project" || bad "the fix line took this folder's project"
import json, sys
lines = [json.loads(l) for l in open(sys.argv[1], encoding="utf-8")]
assert len(lines) == 1 and lines[0]["e"] == "fix" and "project" not in lines[0] and "pid" not in lines[0], lines
EOF
out=$($ORCH activity --day 2025-10-12 --session sess-pd)
contains "$out" "(estimated from its transcript)" "a session whose only line is a fix is still estimated from its transcript"
contains "$out" "16:11:00–16:20:00    9m 00s  the operator's time" "the fix applies over the transcript's estimate"
contains "$(cd "$REPO" && $ORCH activity --day 2025-10-12 --totals)" "Session sess-pd" "the fixed session stays in its project's report"

# the computer's sleep, from the system log in its three forms: not running, whatever the session did
# (yesterday's earlier fixtures go: their lines inside the sleep spans below would show the computer awake then)
rm -f "$AH/sess-u1.jsonl" "$AH/sess-u2.jsonl" "$AH/sess-live.jsonl"
SL="$T/sleep"; mkdir -p "$SL"; : > "$SL/none.txt"
$PY - "$(native "$AH")" "$(native "$f")" "$(native "$SL")" <<'EOF' || bad "cannot write the sleep fixtures"
import datetime as dt, json, sys
proj = json.loads(open(sys.argv[2], encoding="utf-8").readline())["project"]
y = dt.date.today() - dt.timedelta(days=1)
at = lambda h, m, s=0: dt.datetime.combine(y, dt.time(h, m, s)).astimezone()
t = lambda h, m: at(h, m).isoformat(timespec="milliseconds")
suite = {"id": "b5", "type": "shell", "cls": "work", "by": "words", "desc": "Run the test suite"}
recs = [{"t": t(9, 0), "e": "start", "src": "startup", "project": proj}, {"t": t(9, 1), "e": "prompt", "kind": "operator"},
        {"t": t(9, 5), "e": "stop", "bg": [suite]}, {"t": t(12, 0), "e": "prompt", "kind": "operator"},
        {"t": t(12, 10), "e": "stop"}, {"t": t(12, 30), "e": "end", "why": "other"}]
open(sys.argv[1] + "/sess-sl.jsonl", "w", encoding="utf-8").write("".join(json.dumps(r) + "\n" for r in recs))
utc = lambda h, m, s=0: at(h, m, s).astimezone(dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.1234567Z")
def ev(provider, eid, when, data=""):
    return ("<Event xmlns='http://schemas.microsoft.com/win/2004/08/events/event'><System><Provider Name='%s' Guid='{0}'/>"
            "<EventID>%s</EventID><Level>4</Level><TimeCreated SystemTime='%s'/><Computer>host</Computer></System>"
            "<EventData>%s</EventData></Event>" % (provider, eid, when, data))
kp, pt = "Microsoft-Windows-Kernel-Power", "Microsoft-Windows-Power-Troubleshooter"
win = [ev(kp, 507, utc(5, 0)),                                     # an exit with no entry: nothing
       ev(kp, 506, utc(10, 0), "<Data Name='Reason'>12</Data>"), ev(kp, 507, utc(11, 0)),
       ev(kp, 506, utc(21, 0)), ev(kp, 506, utc(21, 10)), ev(kp, 507, utc(21, 20)),   # the first entry lost its exit
       ev(kp, 506, utc(23, 30)), ev(kp, 507, utc(23, 30)),         # Windows' empty standby at the wake
       ev(pt, 1, utc(23, 30, 10), "<Data Name='SleepTime'>%s</Data><Data Name='WakeTime'>%s</Data>" % (utc(22, 30), utc(23, 30))),
       ev("Microsoft-Windows-Kernel-General", 1, utc(15, 0))]      # another provider's event 1: nothing
open(sys.argv[3] + "/win.xml", "w", encoding="utf-8").write("\r\n".join(win) + "\r\n")
z = lambda h, m: at(h, m).strftime("%Y-%m-%dT%H:%M:%S.123456%z")
open(sys.argv[3] + "/journal.txt", "w", encoding="utf-8").write("\n".join([
    "%s host systemd-sleep[812]: Entering sleep state 'suspend'..." % z(10, 0),
    "%s host systemd-logind[640]: The system will suspend now!" % z(10, 0),
    "%s host systemd-sleep[812]: System returned from sleep state." % z(11, 0),
    "%s host systemd-sleep[901]: Suspending system..." % z(22, 30),
    "%s host systemd-sleep[901]: System resumed." % z(23, 30)]) + "\n")
p = lambda h, m: at(h, m).strftime("%Y-%m-%d %H:%M:%S %z")
open(sys.argv[3] + "/pmset.txt", "w", encoding="utf-8").write("\n".join([
    "%s Sleep               \tEntering Sleep state due to 'Idle Sleep':TCPKeepAlive=active Using AC (Charge:100%%) 3600 secs" % p(10, 0),
    "%s Assertions          \tPID 123(app) Created PreventUserIdleSystemSleep" % p(10, 30),
    "%s Wake                \tDarkWake to FullWake from Deep Idle [CDNVA] : due to UserActivity Assertion" % p(11, 0),
    "%s Sleep               \tEntering Sleep state due to 'Clamshell Sleep' Using Batt (Charge:80%%) 3600 secs" % p(22, 30),
    "%s DarkWake            \tDarkWake from Deep Idle [CDN] : due to NUB.SPMI0.SW3 Using BATT" % p(23, 30)]) + "\n")
EOF
slept() { ORCH_SLEEP="$(native "$SL/$1")" $ORCH activity --day "$YDAY" --session sess-sl --json; }
asleep() { $PY -c "
import json, sys
s = json.loads(sys.argv[1])['days'][0]['sessions'][0]
print(' '.join(x['start'][11:16] + '-' + x['end'][11:16] for x in s['not_running'] if x.get('asleep')), s['totals']['asleep'])
" "$1"; }
rm -f "$AH/sleep.json"
out=$(slept win.xml)
same "$(spans "$out")" "work: 09:01-09:05 turn, 09:05-10:00 background work, 11:00-12:00 background work, 12:00-12:10 turn | idle: 09:00-09:01 waiting for the operator, 12:10-12:30 waiting for the operator | undecided: " \
  "Windows: a modern standby cuts the background work out (no process runs while the computer sleeps)"
same "$(asleep "$out")" "10:00-11:00 21:10-21:20 22:30-23:30 7800" \
  "Windows: standby spans and a hibernation are asleep; an entry without its exit and an exit without its entry are not"
$PY -c "
import datetime as dt, json, sys
t = json.loads(sys.argv[1])['days'][0]['sessions'][0]['totals']
y = dt.date.today() - dt.timedelta(days=1)
day = round((dt.datetime.combine(y + dt.timedelta(days=1), dt.time()).astimezone() - dt.datetime.combine(y, dt.time()).astimezone()).total_seconds())
assert t['idle_by'] == {'waiting for the operator': 1260} and t['work'] + t['idle'] + t['not_running'] + t['ahead'] == day, t
" "$out" && ok "the session's totals: the idle time by what was awaited, the day still adds up" || bad "idle by kind or the day's sum is wrong"
out=$(ORCH_SLEEP="$(native "$SL/win.xml")" $ORCH activity --day "$YDAY" --session sess-sl)
contains "$out" "Idle: 21m 00s — waiting for the operator 21m 00s" "the report sums the idle time by what was awaited"
contains "$out" "Not running: 21h 30m — computer asleep 2h 10m" "the report gives the computer's sleep within the time not running"
contains "$out" "10:00:00–11:00:00    1h 00m  computer asleep" "the report marks a span the computer slept"
same "$(asleep "$(slept none.txt)")" "10:00-11:00 21:10-21:20 22:30-23:30 7800" "the kept spans outlive the log's rotation"
same "$(asleep "$(ORCH_SLEEP=0 $ORCH activity --day "$YDAY" --session sess-sl --json)")" " 0" "ORCH_SLEEP=0: no sleep is read or kept"
rm -f "$AH/sleep.json"
same "$(asleep "$(slept journal.txt)")" "10:00-11:00 22:30-23:30 7200" "systemd's journal: both forms of its sleep records"
rm -f "$AH/sleep.json"
same "$(asleep "$(slept pmset.txt)")" "10:00-11:00 22:30-23:30 7200" "macOS's pmset log: Sleep, then Wake or DarkWake"
out=$(ORCH_SLEEP="$(native "$SL/pmset.txt")" $ORCH usage --daily --since "$YDAY" --until "$YDAY" --project "$(native "$REPO")" --json)
$PY -c "
import json, sys
a = json.loads(sys.argv[1])['activity']
assert a['all_sessions']['asleep'] == 7200 and a['days'][0]['all_sessions']['asleep'] == 7200, a
" "$out" && ok "usage --daily: the computer's sleep within the time no session ran" || bad "usage --daily: the sleep is missing"
contains "$(ORCH_SLEEP="$(native "$SL/pmset.txt")" $ORCH usage --daily --since "$YDAY" --until "$YDAY" --project "$(native "$REPO")")" \
  "(computer asleep 2h 00m)" "usage --daily names the computer's sleep"

# a mark without a task never changes a monitor: a script never runs inside one, and a monitor outlives it
$PY - "$(native "$AH")" "$(native "$f")" <<'EOF' || bad "cannot write the monitor fixture"
import datetime as dt, json, sys
proj = json.loads(open(sys.argv[2], encoding="utf-8").readline())["project"]
t = lambda h, m: dt.datetime(2025, 10, 12, h, m).astimezone().isoformat(timespec="milliseconds")
mon = {"id": "m1", "type": "monitor", "cls": "wait", "by": "default", "desc": "live updates for an artifact"}
job = {"id": "bw2", "type": "shell", "cls": "wait", "by": "words", "desc": "Wait for free memory, then run the suite"}
recs = [{"t": t(17, 0), "e": "start", "src": "startup", "project": proj}, {"t": t(17, 1), "e": "prompt", "kind": "operator"},
        {"t": t(17, 2), "e": "tool", "tool": "Bash", "ms": 100, "bg": job}, {"t": t(17, 3), "e": "stop", "bg": [mon, job]},
        {"t": t(17, 10), "e": "mark", "cls": "work"}, {"t": t(17, 20), "e": "taskend", "task": "bw2"},
        {"t": t(17, 40), "e": "prompt", "kind": "operator"}, {"t": t(17, 45), "e": "stop", "bg": [mon]},
        {"t": t(17, 50), "e": "mark", "cls": "work"},
        {"t": t(17, 55), "e": "prompt", "kind": "operator"}, {"t": t(17, 56), "e": "stop", "bg": [mon]},
        {"t": t(18, 0), "e": "end", "why": "other"}]
open(sys.argv[1] + "/sess-mo.jsonl", "w", encoding="utf-8").write("".join(json.dumps(r) + "\n" for r in recs))
EOF
same "$(spans "$(acts sess-mo)")" "work: 17:01-17:03 turn, 17:10-17:20 background work, 17:40-17:45 turn, 17:50-17:55 background work, 17:55-17:56 turn | idle: 17:00-17:01 waiting for the operator, 17:03-17:10 waiting task, 17:20-17:40 waiting for the operator, 17:45-17:50 waiting for the operator, 17:56-18:00 waiting for the operator | undecided: " \
  "a mark without a task leaves a monitor alone: it waits once the script's task ends; with only a monitor, the wait open then switches"
out=$($ORCH activity --day 2025-10-12 --session sess-mo)
contains "$out" "background work: bw2 Wait for free memory, then run the suite (marked as work)" "the work is named by the script's own task"
lacks "$out" "m1 live updates for an artifact (marked as" "the monitor is never named as marked"
out=$(CLAUDE_CODE_SESSION_ID=sess-cli $ORCH activity mark work)
contains "$out" "the background shell tasks running now (not monitors)" "mark without a task says it skips monitors"

# what an idle stretch waited for: the waiting task started last; a monitor only when its words name a wait (or a mark
# says so); the operator when the task's words or a mark name them; the cause changes when a task ends
$PY - "$(native "$AH")" "$(native "$f")" <<'EOF' || bad "cannot write the cause fixtures"
import datetime as dt, json, sys
proj = json.loads(open(sys.argv[2], encoding="utf-8").readline())["project"]
t = lambda h, m: dt.datetime(2025, 10, 12, h, m).astimezone().isoformat(timespec="milliseconds")
task = lambda tid, ttype, cls, desc: {"id": tid, "type": ttype, "cls": cls, "by": "words", "desc": desc}
live = dict(task("m1", "monitor", "wait", "live updates for an artifact"), by="default")
mem = task("bm1", "shell", "wait", "Wait for 8 GB of free memory, then run the suite")
reset = task("m2", "monitor", "wait", "Wait for the Claude limit reset")
mem2 = task("bm2", "shell", "wait", "Wait for free memory")
result = task("m3", "monitor", "wait", "Wait for the operator's RESULT.md of the manual task")
export = task("bx", "shell", "work", "Run the export script")
poll = task("bp", "shell", "wait", "Poll the staging server")
def w(name, recs):
    recs[0]["project"] = proj
    open(sys.argv[1] + "/" + name + ".jsonl", "w", encoding="utf-8").write("".join(json.dumps(r) + "\n" for r in recs))
w("sess-c1", [
    {"t": t(8, 0), "e": "start", "src": "startup"}, {"t": t(8, 1), "e": "prompt", "kind": "operator"},
    {"t": t(8, 2), "e": "tool", "tool": "Bash", "ms": 100, "bg": mem}, {"t": t(8, 3), "e": "stop", "bg": [live, mem]},
    {"t": t(8, 20), "e": "taskend", "task": "bm1"},
    {"t": t(8, 30), "e": "prompt", "kind": "operator"}, {"t": t(8, 32), "e": "stop", "bg": [live]},
    {"t": t(8, 40), "e": "end", "why": "other"}])
w("sess-c2", [
    {"t": t(9, 0), "e": "start", "src": "startup"}, {"t": t(9, 1), "e": "prompt", "kind": "operator"},
    {"t": t(9, 2), "e": "stop", "bg": [reset]},
    {"t": t(9, 10), "e": "prompt", "kind": "operator"}, {"t": t(9, 11), "e": "tool", "tool": "Bash", "ms": 100, "bg": mem2},
    {"t": t(9, 12), "e": "stopfail", "err": "rate_limit", "bg": [reset, mem2]},
    {"t": t(9, 20), "e": "taskend", "task": "bm2"}, {"t": t(9, 30), "e": "end", "why": "other"}])
w("sess-c3", [
    {"t": t(10, 0), "e": "start", "src": "startup"}, {"t": t(10, 1), "e": "prompt", "kind": "operator"},
    {"t": t(10, 2), "e": "stop", "bg": [result]},
    {"t": t(10, 10), "e": "prompt", "kind": "peer"}, {"t": t(10, 11), "e": "tool", "tool": "Bash", "ms": 100, "bg": export},
    {"t": t(10, 12), "e": "stop", "bg": [result, export]}, {"t": t(10, 15), "e": "mark", "cls": "operator"},
    {"t": t(10, 25), "e": "taskend", "task": "bx"},
    {"t": t(10, 30), "e": "prompt", "kind": "operator"}, {"t": t(10, 31), "e": "stop"},
    {"t": t(10, 35), "e": "end", "why": "other"}])
w("sess-c4", [
    {"t": t(11, 0), "e": "start", "src": "startup"}, {"t": t(11, 1), "e": "prompt", "kind": "operator"},
    {"t": t(11, 2), "e": "stop", "bg": [poll, live]}, {"t": t(11, 5), "e": "mark", "task": "bp", "cls": "operator"},
    {"t": t(11, 10), "e": "taskend", "task": "bp"}, {"t": t(11, 12), "e": "mark", "cls": "work"},
    {"t": t(11, 15), "e": "mark", "cls": "operator"}, {"t": t(11, 20), "e": "end", "why": "other"}])
w("sess-c5", [
    {"t": t(12, 0), "e": "start", "src": "startup"}, {"t": t(12, 1), "e": "prompt", "kind": "operator"},
    {"t": t(12, 2), "e": "tool", "tool": "SendMessage", "ms": 200}, {"t": t(12, 3), "e": "stop"},
    {"t": t(12, 10), "e": "prompt", "kind": "peer"}, {"t": t(12, 11), "e": "tool", "tool": "SendMessage", "ms": 200, "sub": 1},
    {"t": t(12, 12), "e": "stop"},
    {"t": t(12, 20), "e": "prompt", "kind": "peer"}, {"t": t(12, 25), "e": "stop"},
    {"t": t(12, 30), "e": "end", "why": "other"}])
EOF
details() { $PY -c "
import json, sys
print(' | '.join(str(x.get('detail')) for x in json.loads(sys.argv[1])['days'][0]['sessions'][0]['idle']))
" "$1"; }
out=$(acts sess-c1)
same "$(spans "$out")" "work: 08:01-08:03 turn, 08:30-08:32 turn | idle: 08:00-08:01 waiting for the operator, 08:03-08:20 waiting task, 08:20-08:30 waiting for the operator, 08:32-08:40 waiting for the operator | undecided: " \
  "a monitor that names no wait gives no cause: the shell task that waits does, and when it ends the wait is the operator's"
same "$(details "$out")" "None | bm1 Wait for 8 GB of free memory, then run the suite | None | None" "the wait is named by the waiting task, not the monitor"
out=$(acts sess-c2)
same "$(spans "$out")" "work: 09:01-09:02 turn, 09:10-09:12 turn | idle: 09:00-09:01 waiting for the operator, 09:02-09:10 waiting task, 09:12-09:20 waiting task, 09:20-09:30 waiting task | undecided: " \
  "a monitor whose words name a wait gives the cause; a waiting task comes before a limit the hooks saw"
same "$(details "$out")" "None | m2 Wait for the Claude limit reset | bm2 Wait for free memory | m2 Wait for the Claude limit reset" \
  "the task started last gives the cause; when it ends, the one before"
out=$(acts sess-c3)
same "$(spans "$out")" "work: 10:01-10:02 turn, 10:10-10:12 turn, 10:12-10:15 background work, 10:30-10:31 turn | idle: 10:00-10:01 waiting for the operator, 10:02-10:10 waiting for the operator, 10:15-10:25 waiting for the operator, 10:25-10:30 waiting for the operator, 10:31-10:35 waiting for the operator | undecided: " \
  "a task whose words name the operator, or a mark operator, makes the wait the operator's (a later peer message does not relabel it)"
same "$(details "$out")" "None | via m3 Wait for the operator's RESULT.md of the manual task | via bx Run the export script (marked as waiting for the operator) | via m3 Wait for the operator's RESULT.md of the manual task | None" \
  "a wait on the operator names the task it comes through"
out=$(acts sess-c4)
same "$(spans "$out")" "work: 11:01-11:02 turn, 11:12-11:15 background work | idle: 11:00-11:01 waiting for the operator, 11:02-11:10 waiting for the operator, 11:10-11:12 waiting for the operator, 11:15-11:20 waiting for the operator | undecided: " \
  "mark TASK operator holds for the task's life; mark operator with no shell task marks the wait open then"
same "$(details "$out")" "None | via bp Poll the staging server | None | marked as waiting for the operator" \
  "a task marked operator and a wait marked operator are named so"
same "$(spans "$(acts sess-c5)")" "work: 12:01-12:03 turn, 12:10-12:12 turn, 12:20-12:25 turn | idle: 12:00-12:01 waiting for the operator, 12:03-12:10 message from another session, 12:12-12:20 waiting for the operator, 12:25-12:30 waiting for the operator | undecided: " \
  "another session's message is what a wait awaited only after a turn that sent one (a subagent's send does not count)"
out=$(CLAUDE_CODE_SESSION_ID=sess-cli $ORCH activity mark bq7 operator)
contains "$out" "Background task bq7 counts as waiting for the operator." "orch activity mark TASK operator"
out=$(CLAUDE_CODE_SESSION_ID=sess-cli $ORCH activity mark operator)
contains "$out" "count as waiting for the operator until they end or the next mark" "orch activity mark operator (no task)"
out=$(CLAUDE_CODE_SESSION_ID=sess-cls $ORCH hook post-tool <<<'{"session_id":"sess-cls","tool_name":"Monitor","tool_input":{"command":"until [ -f RESULT.md ]; do sleep 30; done","description":"Wait for the operator'"'"'s RESULT.md"},"tool_response":{"taskId":"mq1"},"duration_ms":30}')
contains "$out" "background task mq1 counts as waiting for the operator" "post-tool: a monitor that waits for the operator is told so"
out=$(CLAUDE_CODE_SESSION_ID=sess-cls $ORCH hook post-tool <<<'{"session_id":"sess-cls","tool_name":"Bash","tool_input":{"command":"sleep 600","description":"Wait for free memory","run_in_background":true},"tool_response":{"backgroundTaskId":"bq3"},"duration_ms":30}')
contains "$out" "(\`operator\` if it waits for the operator)" "post-tool: the notice names the operator mark"

# Modern standby lets processes run: within a sleep span, the stretches where any session's lines follow within
# 10 minutes are awake; the rest stays asleep
rm -f "$AH/sleep.json"
$PY - "$(native "$AH")" "$(native "$f")" <<'EOF' || bad "cannot write the standby fixture"
import datetime as dt, json, sys
proj = json.loads(open(sys.argv[2], encoding="utf-8").readline())["project"]
y = dt.date.today() - dt.timedelta(days=1)
t = lambda h, m: dt.datetime.combine(y, dt.time(h, m)).astimezone().isoformat(timespec="milliseconds")
recs = [{"t": t(10, 20), "e": "start", "src": "startup", "project": proj}, {"t": t(10, 25), "e": "prompt", "kind": "operator"},
        {"t": t(10, 30), "e": "stop"}, {"t": t(10, 31), "e": "end", "why": "other"}]
open(sys.argv[1] + "/sess-aw.jsonl", "w", encoding="utf-8").write("".join(json.dumps(r) + "\n" for r in recs))
EOF
out=$(slept win.xml)
same "$(spans "$out")" "work: 09:01-09:05 turn, 09:05-10:00 background work, 10:20-10:31 background work, 11:00-12:00 background work, 12:00-12:10 turn | idle: 09:00-09:01 waiting for the operator, 12:10-12:30 waiting for the operator | undecided: " \
  "modern standby: another session's lines inside it show the computer awake, so this one's background work ran"
same "$(asleep "$out")" "10:00-10:20 10:31-11:00 21:10-21:20 22:30-23:30 7140" \
  "modern standby: only the stretches without lines within 10 minutes stay asleep; spans without lines stay whole"
rm -f "$AH/sess-aw.jsonl" "$AH/sleep.json"

# the operator's fix over a span cut as sleep: their word that the computer was awake wins
out=$(ORCH_SLEEP="$(native "$SL/win.xml")" $ORCH activity fix --session sess-sl --day "$YDAY" 10:00-10:30 work --reason "the suite ran on")
expect_rc 0 $? "orch activity fix over a span cut as sleep"
contains "$out" "10:00:00–10:30:00: 30m 00s counts as work, marked as the operator's time (was computer asleep 30m 00s)." \
  "fix: the whole span counts, and the message says it was cut as sleep"
out=$(slept win.xml)
same "$(spans "$out")" "work: 09:01-09:05 turn, 09:05-10:00 background work, 10:00-10:30 the operator's time, 11:00-12:00 background work, 12:00-12:10 turn | idle: 09:00-09:01 waiting for the operator, 12:10-12:30 waiting for the operator | undecided: " \
  "fix over sleep: the span is running time with the operator's class"
same "$(asleep "$out")" "10:30-11:00 21:10-21:20 22:30-23:30 6000" "fix over sleep: the rest of the span stays asleep"

# a background shell that is only `orch quota wait …` waits, whatever its description names; a compound command does not
out=$(CLAUDE_CODE_SESSION_ID=sess-cls $ORCH hook post-tool <<<'{"session_id":"sess-cls","tool_name":"Bash","tool_input":{"command":"orch quota wait codex --timeout +24h","description":"Codex review once the limits are back","run_in_background":true},"tool_response":{"backgroundTaskId":"bq4"},"duration_ms":30}')
contains "$out" "background task bq4 counts as waiting (the session is idle) while the session waits (by its command)" \
  "orch quota wait in the background counts as waiting, by its command"
contains "$out" "orch activity mark bq4 work" "…and the notice says how to correct it"
$PY -B - "$(native "$PLUGIN/bin/orch")" "$(native "$T/quota-wait")" <<'EOF' && ok "orch quota wait: a path, .cmd and arguments wait; a compound command, another command and a monitor go by their words; a mark overrides" || bad "orch quota wait is classed wrong"
import datetime as dt, importlib.machinery, importlib.util, json, os, sys
from pathlib import Path
base = Path(sys.argv[2]); base.mkdir(parents=True)
os.environ["ORCH_HOME"] = str(base / "home")
loader = importlib.machinery.SourceFileLoader("wait_orch", sys.argv[1])
m = importlib.util.module_from_spec(importlib.util.spec_from_loader("wait_orch", loader))
loader.exec_module(m)
desc = "Codex review once the limits are back"
drive = "C" + ":"
cls = lambda command, ttype="shell", d=desc: m.activity_task_class(ttype, d, command)
for command in ("orch quota wait codex", "orch quota wait", "  orch quota wait codex --every 20 --timeout +24h \n",
                "/opt/x/bin/orch quota wait codex", "~/.local/bin/orch quota wait codex", '"/path with space/orch" quota wait codex',
                "orch.cmd quota wait codex", "%s\\tools\\orch.cmd quota wait codex" % drive, "& '%s\\my tools\\orch.cmd' quota wait codex" % drive,
                "orch quota wait codex > wait.log 2>&1"):
    assert cls(command) == ("wait", "command"), command
    assert cls(command, d="Run the tests") == ("wait", "command"), command
for command in ("orch quota wait codex && orch run codex x", "orch quota wait codex; pytest", "orch quota wait codex | tee log",
                "orch quota wait codex\norch run codex x", "orch quota wait codex & pytest", "orch quota wait codex || pytest",
                "orch quota wait $(pytest)", "orch quota wait `pytest`", "pytest; /bin/orch quota wait codex", "cd x && orch quota wait codex",
                "orch quota waiting", "orch quota refresh", "orch run codex x", "myorch quota wait codex", "echo orch quota wait codex", ""):
    assert cls(command) == ("work", "words"), command
assert cls("orch quota wait codex", "monitor") == ("work", "words") and cls("orch quota wait codex", "subagent")[0] == "work"

# the transcript alone, and the report: a wait on a limit even where its words name the operator; the mark wins
z = lambda mi: dt.datetime(2025, 10, 10, 9, mi).astimezone().astimezone(dt.timezone.utc).isoformat().replace("+00:00", "Z")
rows = [{"type": "user", "timestamp": z(0), "cwd": str(base), "origin": {"kind": "human"}, "message": {"content": "go"}},
        {"type": "assistant", "timestamp": z(1), "message": {"content": [{"type": "tool_use", "id": "u1", "name": "Bash", "input": {
            "command": "orch quota wait codex", "description": "Codex review of the operator's file", "run_in_background": True}}]}},
        {"type": "user", "timestamp": z(1), "message": {"content": [{"type": "tool_result", "tool_use_id": "u1",
            "content": "Command running in background with ID: bw9"}]}},
        {"type": "system", "subtype": "turn_duration", "timestamp": z(2)},
        {"type": "user", "timestamp": z(30), "origin": {"kind": "human"}, "message": {"content": "more"}},
        {"type": "system", "subtype": "turn_duration", "timestamp": z(31)}]
tr = base / "s.jsonl"
tr.write_text("".join(json.dumps(r) + "\n" for r in rows), encoding="utf-8")
events, _ = m.activity_transcript(tr)
wait = [iv for iv in m.activity_intervals(events) if iv["cls"] == "idle"][0]
assert wait["kind"] == "task" and "bw9 Codex review" in wait["detail"] and (wait["e"] - wait["s"]).total_seconds() == 28 * 60, wait
mark = {"e": "mark", "task": "bw9", "cls": "work", "_t": events[0]["_t"], "_i": 99}
assert not [iv for iv in m.activity_intervals(sorted(events + [mark], key=lambda r: r["_t"])) if iv["cls"] == "idle"], "a mark overrides it"
EOF
