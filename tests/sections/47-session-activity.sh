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
$PY - "$out" <<'EOF' && ok "transcript alone: turns, a question dialog, background CI as work, a long command undecided" || bad "the transcript estimate is wrong"
import json, sys
s = json.loads(sys.argv[1])["days"][0]["sessions"][0]
hm = lambda x: (x["start"][11:19], x["end"][11:19])
assert s["estimated"] and s["estimated_until"] is None and s["title"] == "A test session", s
assert [hm(x) + (x["what"],) for x in s["work"]] == [
    ("11:01:00", "11:03:00", "turn"), ("11:08:00", "11:10:00", "turn"), ("11:10:00", "11:20:00", "background work"),
    ("11:20:00", "11:25:00", "turn"), ("11:40:00", "11:41:00", "turn"), ("11:50:00", "11:52:00", "turn")], s["work"]
assert [hm(x) + (x["waiting_for"],) for x in s["idle"]] == [
    ("11:00:00", "11:01:00", "waiting for the operator"), ("11:03:00", "11:08:00", "question dialog"),
    ("11:25:00", "11:40:00", "waiting for the operator")], s["idle"]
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
CLAUDE_CODE_SESSION_ID=sess-cli $ORCH activity mark bq7 maybe >/dev/null 2>&1; expect_rc 2 $? "mark refuses a class other than wait or work"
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
assert a["all_sessions"] == {"work": 3600, "undecided": 0, "idle": 900, "not_running": day - 4500}, a
assert [(d["day"], d["sessions"], d["work"], d["idle"]) for d in a["days"]] == [(str(y), 2, 4200, 2100)], a
assert [(p["sessions"], p["work"], p["idle"]) for p in a["projects"]] == [(2, 4200, 2100)], a
EOF
out=$(daily --project "$(native "$T/act-usage")" --by day)
contains "$out" "Session time (orch activity), 2 sessions: work 1h 10m · idle 35m 00s (each session's own, added up)" \
  "usage --daily: the sessions' work and idle time added up"
contains "$out" "  Together: work 1h 00m (at least one working) · idle 15m 00s (running, none working) · not running" \
  "usage --daily: all sessions together"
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
