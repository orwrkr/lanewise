# needs:
echo "── Telegram: digest, waits, changes and a pinned status (a fake Bot API on localhost)"
TGH="$T/tg-home"; TH="$(native "$TGH")"
TP="$(native "$T/tg-proj")"; TQ="$(native "$T/tg-other")"; TR="$(native "$T/tg-third")"
TCH1="$(native "$T/tg-chan-1")"; TCH2="$(native "$T/tg-chan-2")"
TANS="$(native "$T/tg.answers")"; TLOG="$(native "$T/tg.log")"; TPORT="$T/tg.port"
mkdir -p "$TGH" "$T/tg-proj" "$T/tg-other" "$T/tg-third" "$T/tg-chan-1" "$T/tg-chan-2"
# made-up tokens: one in secrets.env, one in the environment; neither is real
TG_TOK="123456789:AAfakeSelfTestTokenNeverRealAbCdEf_123"
TG_ENV_TOK="234567891:BBfakeSelfTestTokenFromTheEnvironmentXy"
printf 'TG_TOKEN_A=%s\nOTHER_SECRET=sk-fake-other-secret-value\n' "$TG_TOK" > "$TGH/secrets.env"
# the server logs each call {method, token, body, ua}; answers: {method: [answer, …] (used once each) or answer}
# answer: {"status": N, "description": "… {token} …"} (an error) — a method with no answer succeeds
cat > "$T/tg_server.py" <<'EOF' || die "cannot write the fake Bot API"
import json, os, sys, threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
port_file, answers_file, log_file = sys.argv[1:4]
lock = threading.Lock()
counter = [100]


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        if self.path == "/quit":
            self.send_response(200); self.end_headers(); self.wfile.write(b"bye")
            threading.Thread(target=self.server.shutdown, daemon=True).start()
            return
        self.send_response(404); self.end_headers()

    def do_POST(self):
        body = self.rfile.read(int(self.headers.get("Content-Length") or 0))
        parts = self.path.strip("/").split("/")
        token = parts[0][3:] if parts and parts[0].startswith("bot") else ""
        method = parts[1] if len(parts) > 1 else ""
        with lock:
            try:
                answers = json.load(open(answers_file, encoding="utf-8"))
            except (OSError, ValueError):
                answers = {}
            a = answers.get(method)
            if isinstance(a, list):
                a = a.pop(0) if a else None
                json.dump(answers, open(answers_file, "w", encoding="utf-8"))
            counter[0] += 1
            mid = counter[0]
            try:
                parsed = json.loads(body.decode("utf-8") or "{}")
            except ValueError:
                parsed = {"raw": body.decode("utf-8", "replace")}
            with open(log_file, "a", encoding="utf-8") as f:
                f.write(json.dumps({"method": method, "token": token, "body": parsed,
                                    "ua": self.headers.get("User-Agent")}, ensure_ascii=False) + "\n")
        if a is None:
            status, out = 200, {"ok": True, "result": {"message_id": mid} if method == "sendMessage" else True}
        else:
            status = a.get("status", 400)
            out = {"ok": False, "error_code": status, "description": a.get("description", "").replace("{token}", token)}
            if "parameters" in a:
                out["parameters"] = a["parameters"]
        data = json.dumps(out).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.end_headers()
        self.wfile.write(data)


server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
open(port_file, "w").write(str(server.server_address[1]))
timer = threading.Timer(900, lambda: os._exit(0)); timer.daemon = True; timer.start()   # never outlives a forgotten run
server.serve_forever()
EOF
tg_answers() { printf '%s' "$1" > "$T/tg.answers"; }
tg_start() {
  rm -f "$TPORT"; : > "$T/tg.log"; tg_answers '{}'
  $PY "$(native "$T/tg_server.py")" "$(native "$TPORT")" "$TANS" "$TLOG" >/dev/null 2>&1 &
  TSRV=$!
  for _ in $(seq 1 60); do [[ -s "$TPORT" ]] && break; sleep 0.25; done
  [[ -s "$TPORT" ]] || { bad "the fake Bot API did not start"; return 1; }
  TGURL="http://127.0.0.1:$(cat "$TPORT")"
}
tg_stop() {
  $PY -c 'import sys, urllib.request; urllib.request.urlopen("http://127.0.0.1:%s/quit" % sys.argv[1], timeout=5).read()' "$(cat "$TPORT")" >/dev/null 2>&1
  wait "$TSRV" 2>/dev/null
}
tg_count() { echo $(( $(wc -l < "$T/tg.log") )); }
# orch telegram ACTION … for the test project (or TGDIR), sending on, to the fake server
tg() { local act=$1; shift
  ORCH_HOME="$TH" ORCH_PROJECT_DIR="$TP" ORCH_TELEGRAM="${TG_MODE:-on}" ORCH_TELEGRAM_API="${TGURL:-}" \
    NO_PROXY=127.0.0.1 no_proxy=127.0.0.1 $ORCH telegram "$act" --dir "${TGDIR:-$TP}" "$@"; }
tg_last() { $PY - "$TLOG" "$1" <<'EOF'
import json, sys
lines = [json.loads(l) for l in open(sys.argv[1], encoding="utf-8")]
print(eval(sys.argv[2], {"r": lines[-1] if lines else {}, "all": lines}))
EOF
}

tg_start || die "no fake Bot API"

# ── settings: setup, set, on, off, remove, status; validation
out=$(tg status); rc=$?
expect_rc 0 $rc "telegram status before setup"
contains "$out" "not set up (off)" "status: a project without settings is off"
out=$(tg setup --key TG_TOKEN_A 2>&1); rc=$?
expect_rc 1 $rc "setup without a chat and no channel folder fails"
contains "$out" "Pass --chat ID" "setup without a chat says how to give one"
printf '{"dmPolicy": "allowlist", "allowFrom": []}' > "$T/tg-chan-1/access.json"
out=$(tg setup --key TG_TOKEN_A --channel-dir "$TCH1" 2>&1); rc=$?
expect_rc 1 $rc "setup: access.json with no allowed user gives no chat"
printf '{"dmPolicy": "allowlist", "allowFrom": ["111", "222"]}' > "$T/tg-chan-1/access.json"
out=$(tg setup --key TG_TOKEN_A --channel-dir "$TCH1" 2>&1); rc=$?
expect_rc 1 $rc "setup: access.json with two allowed users gives no chat"
contains "$out" "allows 2 users, not exactly one" "setup: says why the chat is not taken"
printf '{"dmPolicy": "allowlist", "allowFrom": ["4242"], "groups": {}}' > "$T/tg-chan-1/access.json"
out=$(tg setup --key TG_TOKEN_A --channel-dir "$TCH1" --label proj 2>&1); rc=$?
expect_rc 0 $rc "setup takes the chat from access.json with one allowed user"
contains "$out" "chat 4242 from " "setup: says where the chat came from"
contains "$out" "bot token from TG_TOKEN_A (found in secrets.env)" "setup: the variable is found in secrets.env"
out=$(TELEGRAM_STATE_DIR="$TCH1" TGDIR="$TQ" tg setup --key TG_TOKEN_B 2>&1); rc=$?
expect_rc 0 $rc "setup reads TELEGRAM_STATE_DIR's access.json"
contains "$out" "NOT found: add a line TG_TOKEN_B=" "setup: a missing variable says how to add it"
out=$(TG_TOKEN_B="$TG_ENV_TOK" TGDIR="$TQ" tg setup --key TG_TOKEN_B --chat -1001234 2>&1)
contains "$out" "found in environment" "setup: the variable is found in the environment"
contains "$out" "chat -1001234" "setup: --chat wins over access.json"
lacks "$out" "$TG_ENV_TOK" "setup: the environment's token is never printed"
out=$(tg setup --key "$TG_TOK" --chat 1 2>&1); rc=$?
expect_rc 1 $rc "setup refuses a token in place of a variable name"
lacks "$out" "AAfakeSelf" "the refusal does not echo the token"
for bad in digest_max=100 digest_max=5000 pinned_min=0 pinned_min=121 waiting=often status=line,bogus chat=abc \
           digest=maybe "label=$(printf 'x%.0s' $(seq 1 50))" nosuch=1 key=1bad; do
  out=$(tg set "$bad" 2>&1); rc=$?
  [[ $rc -ne 0 ]] && ok "set refuses ${bad:0:20}" || bad "set accepted $bad"
done
out=$(tg set noequals 2>&1); rc=$?
[[ $rc -ne 0 ]] && ok "set refuses a pair without =" || bad "set accepted a pair without ="
out=$(tg set digest_max=1200 waiting=question,idle status=line,ask pinned_min=7); rc=$?
expect_rc 0 $rc "set takes several fields at once"
out=$(tg status)
contains "$out" "digest: on, up to 1200 characters" "status: digest_max as set"
contains "$out" "waiting: question,idle → question, idle" "status: the effective waiting modes"
contains "$out" "status: line,ask → line, ask" "status: the effective status modes"
out=$(tg set digest_max= waiting= status= pinned_min=); out=$(tg status)
contains "$out" "digest: on, up to 3500 characters" "set: an empty value restores the default"
contains "$out" "waiting: auto → question, permission" "status: auto waits for questions and permission prompts without the channel"
out=$(TELEGRAM_STATE_DIR="$TCH1" tg status)
contains "$out" "waiting: auto → question, permission" "status: the state directory alone does not establish a live channel"
contains "$out" "Channel in this session:" "status: reports whether the channel runs here"
contains "$out" "TELEGRAM_STATE_DIR=" "status: names the channel plugin's state folder"
contains "$out" "policy allowlist, 1 allowed" "status: the channel's policy and allowlist count"
contains "$out" "Bot pollers" "status: lists the bot pollers (a real process list here: it must not crash)"
contains "$out" "status: change,pinned → change, pinned (pinned at most every 5 min)" "status: the default status modes"
out=$(tg off); out=$(tg status); contains "$out" ": off" "off turns the messages off"
out=$(tg on); out=$(tg status); contains "$out" ": on" "on turns them back on"
out=$(tg status --json); rc=$?
$PY -c 'import json, sys; d = json.loads(sys.argv[1]); assert "channel_live" in d and d["enabled"] and d["key_variable"] == "TG_TOKEN_A" and d["key_found"] == "secrets.env" and d["chat"] == "4242" and d["label"] == "proj", d' "$out" \
  && ok "status --json: settings, the variable and where it is found" || bad "status --json: $out"
lacks "$out" "AAfakeSelf" "status --json holds no token"
lacks "$(tg status)" "AAfakeSelf" "status holds no token"
out=$(TGDIR="$TR" tg remove 2>&1); rc=$?
[[ $rc -ne 0 ]] && ok "remove refuses a project without settings" || bad "remove of nothing succeeded"
out=$(TGDIR="$TQ" tg remove); out=$(TGDIR="$TQ" tg status)
contains "$out" "not set up" "remove deletes the project's settings"

# ── workers never message the user; ORCH_TELEGRAM=off sends nothing
for act in "setup --key TG_TOKEN_A" set on off remove test "send hi" flush; do
  out=$(ORCH_WORKER=run-x tg $act 2>&1); rc=$?
  [[ $rc -eq 75 ]] && ok "a worker is refused: telegram ${act%% *} (rc=75)" || bad "worker telegram $act: rc=$rc $out"
done
out=$(ORCH_WORKER=run-x tg status); rc=$?
expect_rc 0 $rc "a worker may read telegram status"
out=$(TG_MODE=off tg test 2>&1); rc=$?
expect_rc 1 $rc "ORCH_TELEGRAM=off: test sends nothing"
[[ $(tg_count) -eq 0 ]] && ok "ORCH_TELEGRAM=off: no request reached the server" || bad "a request was made with ORCH_TELEGRAM=off"

# ── synchronous sends: test, send, send --status
out=$(tg test); rc=$?
expect_rc 0 $rc "test sends one message"
[[ "$(tg_last 'r["method"], r["body"]["chat_id"], r["body"]["text"].startswith("proj: "), r["body"].get("parse_mode"), r["body"]["link_preview_options"], r["ua"]')" \
   == "('sendMessage', '4242', True, 'HTML', {'is_disabled': True}, 'orch')" ]] \
  && ok "sendMessage: the chat, the label prefix, HTML, no link previews, User-Agent orch" \
  || bad "sendMessage body: $(tail -1 "$T/tg.log")"
[[ "$(tg_last 'r["token"] == "'"$TG_TOK"'"')" == "True" ]] && ok "the token from secrets.env is the one used" || bad "wrong token used"
out=$(tg send '**bold**'); rc=$?
[[ $rc -eq 0 && "$(tg_last 'r["body"]["text"], r["body"].get("parse_mode")')" == "('proj: <b>bold</b>', 'HTML')" ]] \
  && ok "send converts Markdown to HTML" || bad "send HTML: $(tail -1 "$T/tg.log")"
long=$($PY -c 'print("y" * 5000)')
out=$(tg send "$long"); rc=$?
expect_rc 0 $rc "send of a long text"
[[ "$(tg_last 'len(r["body"]["text"]), r["body"]["text"].endswith("…")')" == "(4096, True)" ]] \
  && ok "a long text is cut at 4096 characters with …" || bad "cut: $(tg_last 'len(r["body"]["text"])')"
out=$(tg send "token $TG_TOK and sk-fake-other-secret-value and 987654321:ZZzzZZzzZZzzZZzzZZzzZZzzZZzzZZzz9 and sk-abcdefghijklmnopqrstuvwx end")
[[ "$(tg_last '"AAfakeSelf" not in r["body"]["text"] and "other-secret" not in r["body"]["text"] and "ZZzz" not in r["body"]["text"] and "sk-abcdef" not in r["body"]["text"] and r["body"]["text"].endswith("end")')" == "True" ]] \
  && ok "secrets, bot tokens and sk- keys are masked before sending" || bad "masking: $(tail -1 "$T/tg.log")"
tg_answers '{"sendMessage": [{"status": 400, "description": "Bad Request: chat not found for bot{token}"}]}'
out=$(tg send hello 2>&1); rc=$?
expect_rc 1 $rc "a refused send fails"
contains "$out" "chat not found" "the error says what Telegram answered"
lacks "$out" "AAfakeSelf" "the error text is scrubbed of the token"
out=$(tg status); contains "$out" "last send: FAILED" "status: the last failed send"
lacks "$out" "AAfakeSelf" "status after an error holds no token"
out=$(tg send --status 2>&1); rc=$?
[[ $rc -ne 0 ]] && ok "send --status is refused without ask" || bad "send --status without ask: rc=$rc"
contains "$out" "status=<modes>,ask" "the refusal says how to allow it"
tg set status=change,pinned,ask >/dev/null
out=$(tg send --status); rc=$?
expect_rc 0 $rc "send --status with ask"
[[ "$(tg_last 'r["body"]["text"].startswith("proj: ")')" == "True" ]] && ok "the status text is sent with the label" || bad "send --status body"
tg set status= >/dev/null
out=$(tg flush); rc=$?
expect_rc 0 $rc "flush with an empty outbox"
contains "$out" "0 sent" "flush reports what it did"
out=$(tg flush --quiet); rc=$?
[[ $rc -eq 0 && -z "$out" ]] && ok "flush --quiet prints nothing" || bad "flush --quiet: rc=$rc out=$out"

# ── hooks and the flusher, in one process with a patched Popen and a replaced process lister
TG_OUT=$($PY - "$(native "$PLUGIN/bin/orch")" "$TH" "$TP" "$TQ" "$TGURL" "$TLOG" "$TANS" "$TG_TOK" <<'TELEGRAM_TEST'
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

orch, home, proj, other, url, log, answers, token = sys.argv[1:9]
os.environ.update(ORCH_HOME=home, ORCH_PROJECT_DIR=proj, ORCH_TELEGRAM_API=url, NO_PROXY="127.0.0.1",
                  no_proxy="127.0.0.1")
for k in ("ORCH_TELEGRAM", "ORCH_WORKER", "TELEGRAM_STATE_DIR", "CLAUDECODE", "CLAUDE_PROJECT_DIR",
          "CLAUDE_CODE_ENTRYPOINT", "ORCH_SESSION_ID"):
    os.environ.pop(k, None)
loader = importlib.machinery.SourceFileLoader("telegram_orch", orch)
m = importlib.util.module_from_spec(importlib.util.spec_from_loader(loader.name, loader))
loader.exec_module(m)
KEY = m.telegram_project()[0]
SF = Path(home) / "telegram_state.json"


def report(cond, name):
    print(("ok|" if cond else "bad|") + name, flush=True)


report("python" in " ".join(m.telegram_claude_cmdline(os.getpid()) or []).lower(), "real process command line")
for source, expected in [
    ("**b** *i* ~~s~~", "<b>b</b> <i>i</i> <s>s</s>"),
    ("`**not bold** <tag>`", "<code>**not bold** &lt;tag&gt;</code>"),
    ("```python\na < b & c\n```", '<pre><code class="language-python">a &lt; b &amp; c\n</code></pre>'),
    ("```\nx & y", "<pre>x &amp; y</pre>"),
    ("# Heading\n  - one\n* two", "<b>Heading</b>\n  • one\n• two"),
    ('[site](https://example.org/a?x=1&y="z") [local](ftp://example.org)',
     '<a href="https://example.org/a?x=1&amp;y=&quot;z&quot;">site</a> [local](ftp://example.org)'),
    ("| A | B |\n|---|---|\n| x | y |", "<pre>| A | B |\n|---|---|\n| x | y |</pre>"),
    ("snake_case_name __init__ a < b && c > d ** …", "snake_case_name __init__ a &lt; b &amp;&amp; c &gt; d ** …"),
    ("word*part*word * x* *x *", "word*part*word * x* *x *"),
]:
    report(m.telegram_html(source) == expected, "HTML converter: %s" % source.splitlines()[0])
cases = [(["--channels", "plugin:telegram@claude-plugins-official"], True),
         (["--channels=plugin:telegram@x"], True),
         (["--channels", "plugin:discord@x,plugin:telegram@y"], True),
         (["--channels", "plugin:discord@x", "--resume", "abc"], False),
         (["--resume", "abc"], False),
         (["--dangerously-load-development-channels", "plugin:telegram@x"], True), (None, None)]
with mock.patch.dict(os.environ, {"CLAUDE_PID": "123", "TELEGRAM_STATE_DIR": other}):
    for args, expected in cases:
        m.TELEGRAM_CHANNEL_LIVE = m.TELEGRAM_CHANNEL_UNSET
        with mock.patch.object(m, "telegram_claude_cmdline", return_value=args):
            report(m.telegram_channel_live() is expected, "channel launch flags: %s" % args)
    for live in (True, False, None):
        with mock.patch.object(m, "telegram_channel_live", return_value=live):
            report(m.telegram_waiting_modes({"waiting": "auto"}) ==
                   (["question"] if live is True else ["question", "permission"]), "auto waiting: %s" % live)
with mock.patch.dict(os.environ, {}, clear=True):
    m.TELEGRAM_CHANNEL_LIVE = m.TELEGRAM_CHANNEL_UNSET
    report(m.telegram_channel_live() is None, "channel unknown without CLAUDE_PID")
m.TELEGRAM_CHANNEL_LIVE = m.TELEGRAM_CHANNEL_UNSET


def requests():
    try:
        return [json.loads(l) for l in open(log, encoding="utf-8")]
    except OSError:
        return []


def clear_log():
    open(log, "w").close()


def set_answers(d):
    json.dump(d, open(answers, "w", encoding="utf-8"))


def state():
    return json.loads(SF.read_text(encoding="utf-8")) if SF.exists() else {}


def outbox():
    return state().get("outbox", [])


def edit_state(fn):
    s = state()
    s.setdefault("outbox", [])
    fn(s)
    SF.write_text(json.dumps(s), encoding="utf-8")


def clear_outbox():
    edit_state(lambda s: s.update(outbox=[]))


def settings(**fields):
    p = Path(home) / "telegram.json"
    d = json.loads(p.read_text(encoding="utf-8"))
    e = d["projects"][KEY]
    for k, v in fields.items():
        if v is None:
            e.pop(k, None)
        else:
            e[k] = v
    p.write_text(json.dumps(d), encoding="utf-8")


# the hooks' own events are stubbed (a test sets the ones it needs): an earlier section may leave a one-time
# announcement (a Codex mode change, say) that would otherwise land in whichever check runs first
QUIET = {"budget_event": lambda sid, announce=True: None, "codex_event": lambda sid, announce=True: None,
         "watch_event": lambda sid, ev: None, "spend_event": lambda announce=True: [],
         "fallback_event": lambda announce=True: []}


def hook(event, payload, env=None, patches=None):
    spawns = []
    patches = dict(QUIET, **(patches or {}))

    class FakePopen:
        def __init__(self, args, **kwargs):
            spawns.append(list(args))
    saved = {k: os.environ.get(k) for k in (env or {})}
    for k, v in (env or {}).items():
        if v is None:
            os.environ.pop(k, None)
        else:
            os.environ[k] = v
    sys.stdin = io.StringIO(json.dumps(payload))
    out = io.StringIO()
    try:
        with contextlib.ExitStack() as stack:
            stack.enter_context(mock.patch.object(subprocess, "Popen", FakePopen))
            for name, fn in patches.items():
                stack.enter_context(mock.patch.object(m, name, fn))
            stack.enter_context(contextlib.redirect_stdout(out))
            rc = m.cmd_hook(SimpleNamespace(event=event, throttle=60))
    finally:
        sys.stdin = sys.__stdin__
        for k, v in saved.items():
            if v is None:
                os.environ.pop(k, None)
            else:
                os.environ[k] = v
    return rc, out.getvalue(), spawns


def stop(msg="Done: the tests pass.", sid="s-tg", **kw):
    return hook("stop", {"session_id": sid, "last_assistant_message": msg, "transcript_path": ""}, **kw)


def kinds():
    return [e["kind"] for e in outbox()]


# ── Stop: the digest and one flusher
clear_outbox()
rc, out, sp = stop()
ob = outbox()
report(rc == 0 and out == "" and kinds() == ["digest", "pinned"] and ob[0]["text"] == "Done: the tests pass.",
       "stop: the digest and the pinned status are queued, the hook prints nothing")
report(len(sp) == 1 and sp[0][-4:] == ["telegram", "flush", "--quiet", "--wait"], "stop: one detached waiting flusher is started")
report(all(token not in json.dumps(e) for e in ob) and "token" not in json.dumps(ob), "the outbox holds no token")
rc, out, sp = stop("Second turn.")
report(kinds() == ["digest", "pinned", "digest"], "a second stop adds its digest; the pinned status stays one entry")

# a reply through the channel's tool: that turn's digest is skipped, the next one is not
clear_outbox()
rc, out, sp = hook("post-tool", {"session_id": "s-tg", "tool_name": "mcp__plugin_telegram_telegram__reply",
                                 "tool_input": {"chat_id": "4242", "text": "hi"}, "tool_response": "sent"})
report(rc == 0 and out == "" and sp == [] and outbox() == [], "post-tool: a reply call is recorded, nothing queued")
stop()
report(kinds() == ["pinned"], "stop after a reply call: no digest")
stop()
report(kinds() == ["pinned", "digest"], "the next stop has its digest again (the mark was consumed)")
clear_outbox()
hook("post-tool", {"session_id": "s-other", "tool_name": "mcp__plugin_telegram_telegram__reply"})
stop()
report("digest" in kinds(), "another session's reply call does not skip this session's digest")

# digest_max
clear_outbox()
settings(digest_max=200)
stop("z" * 1000)
d = [e for e in outbox() if e["kind"] == "digest"][0]["text"]
report(len(d) <= 200 and d.endswith("… (the rest is in the terminal)"), "the digest is cut to digest_max")
clear_outbox()
stop("z" * 160 + token + "z" * 800)          # the token straddles the cut
d = [e for e in outbox() if e["kind"] == "digest"][0]["text"]
report(not any(c.isdigit() for c in d) and d.startswith("z" * 160 + "…"),
       "the digest is masked before it is cut: no part of a secret across the cut is queued")
settings(digest_max=None, digest=False)
clear_outbox()
stop()
report(kinds() == ["pinned"], "digest=off: no digest")
settings(digest=None)

# off for the project, not configured, sending off: nothing queued, no flusher
clear_outbox()
settings(enabled=False)
rc, out, sp = stop()
report(rc == 0 and out == "" and outbox() == [] and sp == [], "Telegram off for the project: nothing queued")
settings(enabled=True)
rc, out, sp = stop(env={"ORCH_PROJECT_DIR": other})
report(outbox() == [] and sp == [], "a project without settings: nothing queued")
rc, out, sp = stop(env={"ORCH_TELEGRAM": "off"})
report(outbox() == [] and sp == [], "ORCH_TELEGRAM=off: nothing queued")

# a flusher already running: queued, no second one
locker = subprocess.Popen([sys.executable, "-c", r'''
import os, sys, time
f = open(sys.argv[1], "a+b"); f.seek(0, 2)
if f.tell() == 0:
    f.write(b"\0"); f.flush()
if os.name == "nt":
    import msvcrt; f.seek(0); msvcrt.locking(f.fileno(), msvcrt.LK_NBLCK, 1)
else:
    import fcntl; fcntl.flock(f.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
print("locked", flush=True)
time.sleep(60)
''', str(m.TELEGRAM_FLUSH_LOCK)], stdout=subprocess.PIPE)
try:
    locker.stdout.readline()
    rc, out, sp = stop()
    report(kinds() == ["digest", "pinned"] and sp == [], "a running flusher: the entry is queued, no second flusher")
    report(m.telegram_flush() is None, "a second flusher exits at once while one runs")
finally:
    locker.kill()
    locker.wait()

# ── the flusher against the fake Bot API
clear_log()
with mock.patch.object(m, "telegram_status_text", lambda where, sid=None, transcript=None: "STATUS-A"):
    r = m.telegram_flush()
reqs = requests()
report(r is not None and [q["method"] for q in reqs] == ["sendMessage", "sendMessage", "pinChatMessage"],
       "flush: the digest, then the pinned status is sent and pinned")
report(reqs[0]["body"]["text"] == "proj: Done: the tests pass." and reqs[0]["body"]["chat_id"] == "4242"
       and reqs[0]["body"].get("parse_mode") == "HTML", "flush: the digest uses HTML")
report(reqs[1]["body"]["text"] == "proj: STATUS-A" and reqs[1]["body"].get("disable_notification") is True
       and reqs[1]["body"].get("parse_mode") == "HTML"
       and reqs[2]["body"]["chat_id"] == "4242" and reqs[2]["body"]["disable_notification"] is True,
       "flush: the status message is silent and pinned without a notification")
pinned = state()["projects"][KEY]["pinned"]
report(outbox() == [] and pinned["id"] == reqs[2]["body"]["message_id"] and state()["projects"][KEY]["last"]["ok"],
       "flush: the outbox is empty, the pinned message's ID and the result are recorded")

# the status line under the digest
settings(status="line")
clear_outbox(); clear_log()
stop("Turn with a line.")
line_block = m.status_block("Claude subscription", "OK", short="Claude")
m.status_row(line_block, "5-hour window", "12% used, resets 18:00 (in 2h)", phone="5h window: 12%, resets 18:00")
m.status_row(line_block, "note", "a < b & c", phone="a < b & c")
with mock.patch.object(m, "telegram_claude_block", lambda where: line_block):
    m.telegram_flush()
reqs = requests()
report(len(reqs) == 1 and reqs[0]["body"]["text"] == "proj: Turn with a line.\n\n<b>🟢 Claude — OK</b>\n"
       "5h window: 12%, resets 18:00\na &lt; b &amp; c" and reqs[0]["body"].get("parse_mode") == "HTML",
       "status=line: the Claude block under the digest, escaped, no pinned status")
# the longest digest with a block of five rows under it: Telegram counts the text without tags, in UTF-16 units
settings(status="line", digest_max=4000)
clear_outbox(); clear_log()
stop("y" * 5000)
for n in range(3):
    m.status_row(line_block, "row%d" % n, "x", phone="🎁 a row of the Claude block with an emoji, number %d" % n)
with mock.patch.object(m, "telegram_claude_block", lambda where: line_block):
    m.telegram_flush()
reqs = requests()
sent = reqs[0]["body"]["text"] if reqs else ""
seen = m.status_plain(sent)
report(len(reqs) == 1 and m.telegram_len(seen) <= 4096 and seen.startswith("proj: yyy")
       and seen.endswith("\n\n🟢 Claude — OK\n5h window: 12%, resets 18:00\na < b & c\n"
                         "🎁 a row of the Claude block with an emoji, number 0\n"
                         "🎁 a row of the Claude block with an emoji, number 1\n"
                         "🎁 a row of the Claude block with an emoji, number 2"),
       "status=line with digest_max=4000: the digest is cut to leave room for the block, within 4096 (%d)"
       % m.telegram_len(seen))
settings(status=None, digest_max=None)

# waiting: a question dialog, a permission prompt (auto: only without the channel), an idle session
clear_outbox()
q = {"questions": [{"question": "Which database?", "header": "DB", "multiSelect": False,
                    "options": [{"label": "Postgres", "description": "x"}, {"label": "SQLite", "description": "y"}]}]}
rc, out, sp = hook("pre-tool", {"session_id": "s-tg", "tool_name": "AskUserQuestion", "tool_input": q})
w = outbox()
report(rc == 0 and out == "" and len(w) == 1 and w[0]["kind"] == "waiting" and "Which database?" in w[0]["text"]
       and "Postgres" in w[0]["text"] and "SQLite" in w[0]["text"] and "Answer in the terminal" in w[0]["text"]
       and len(sp) == 1, "pre-tool AskUserQuestion: the question and its options are queued, the hook is silent")
clear_outbox()
hook("pre-tool", {"session_id": "s-tg", "tool_name": "Bash", "tool_input": {"command": "ls"}})
report(outbox() == [], "pre-tool for another tool: nothing")
perm = {"session_id": "s-tg", "notification_type": "permission_prompt", "message": "Claude needs your permission to use Bash"}
rc, out, sp = hook("notification", perm)
report(rc == 0 and out == "" and [e["text"] for e in outbox()] == ["🔐 Claude needs your permission to use Bash\nAnswer in the terminal."],
       "waiting=auto without the channel: a permission prompt is queued")
clear_outbox()
with mock.patch.object(m, "telegram_channel_live", return_value=True):
    hook("notification", perm, env={"TELEGRAM_STATE_DIR": other})
report(outbox() == [], "waiting=auto with a live channel: permission is relayed by the channel")
idle = {"session_id": "s-idle", "notification_type": "idle_prompt", "message": "Claude is waiting for your input"}
hook("notification", idle)
report(outbox() == [], "waiting=auto: an idle prompt is not sent")
settings(waiting="idle")
hook("notification", idle)
report([e["kind"] for e in outbox()] == ["waiting"] and "waiting for your input" in outbox()[0]["text"],
       "waiting=idle: an idle prompt is queued")
clear_outbox()
hook("notification", perm)
report(outbox() == [], "waiting=idle: a permission prompt is not")
act = Path(home) / "activity" / "s-idle.jsonl"
report(not act.exists() or "idle_prompt" not in act.read_text(encoding="utf-8"),
       "an idle prompt leaves no activity line")
settings(waiting="none")
hook("pre-tool", {"session_id": "s-tg", "tool_name": "AskUserQuestion", "tool_input": q})
report(outbox() == [], "waiting=none: no question is sent")
settings(waiting=None)

# changes: the strings the hook already has, queued once, never computed again
calls = []


def budget_once(sid, announce=True):
    calls.append(sid)
    return "💡 Claude: test budget change" if announce else None


question = "⚠ Lanewise: the 5-hour window may run out before it resets. Ask the user (one question with these options)"
patches = {"budget_event": budget_once, "watch_event": lambda sid, ev: question}
clear_outbox()
rc, out_on, sp = hook("user-prompt", {"session_id": "s-tg", "prompt": "go"}, patches=patches)
ch = [e for e in outbox() if e["kind"] == "change"]
report(len(calls) == 1, "user-prompt: the budget event is computed once")
report(len(ch) == 1 and "💡 Claude: test budget change" in ch[0]["text"] and question in ch[0]["text"]
       and "answer in the session." in ch[0]["text"] and "pinned" in kinds(),
       "user-prompt: the events become one change entry, with the pinned status; the question says where to answer")
clear_outbox()
rc, out_off, sp = hook("user-prompt", {"session_id": "s-tg", "prompt": "go"}, patches=patches,
                       env={"ORCH_TELEGRAM": "off"})
report(out_on == out_off and "test budget change" in out_on and outbox() == [],
       "user-prompt: the hook's own output is the same with Telegram on and off")
with mock.patch.object(m, "telegram_channel_live", return_value=True):
    rc, out, sp = hook("user-prompt", {"session_id": "s-tg"}, patches=patches, env={"TELEGRAM_STATE_DIR": other})
report("answer in the session or in this chat." in [e for e in outbox() if e["kind"] == "change"][0]["text"],
       "with the channel configured the question may be answered in the chat")
clear_outbox()
with mock.patch.object(m, "telegram_channel_live", return_value=False):
    hook("user-prompt", {"session_id": "s-tg"}, patches=patches, env={"TELEGRAM_STATE_DIR": other})
report("answer in the session." in [e for e in outbox() if e["kind"] == "change"][0]["text"],
       "a state directory without a live channel does not offer a chat answer")
clear_outbox()
pause = "⏸ Lanewise: this session is paused until 18:00 (the limit). Finish nothing new"
hook("user-prompt", {"session_id": "s-tg"}, patches={"watch_event": lambda sid, ev: pause})
report(kinds() == ["pinned"], "the pause reminder repeated at each prompt is no message: it refreshes the pinned status")
clear_outbox()
calls[:] = []
notice = "Lanewise activity: background task b1 counts as work"
rc, out, sp = hook("post-tool", {"session_id": "s-tg", "tool_name": "Bash"},
                   patches={"budget_event": budget_once, "activity_record": lambda e, d, s: notice})
ch = [e for e in outbox() if e["kind"] == "change"]
report(len(calls) == 1 and notice in out and len(ch) == 1 and "test budget change" in ch[0]["text"]
       and notice not in ch[0]["text"], "post-tool: the change is queued once, without the activity notice")
settings(status="pinned")
clear_outbox()
hook("user-prompt", {"session_id": "s-tg"}, patches=patches)
report(kinds() == ["pinned"], "status without change: only the pinned status follows a change")
settings(status=None)

# ── the pinned status: throttled, edited, unchanged, gone, not modified
def flush_with(text):
    with mock.patch.object(m, "telegram_status_text", lambda where, sid=None, transcript=None: text):
        return m.telegram_flush()


def backdate_pinned(minutes=10):
    def fn(s):
        s["projects"][KEY]["pinned"]["at"] = (dt.datetime.now().astimezone() - dt.timedelta(minutes=minutes)).isoformat()
    edit_state(fn)


settings(status="pinned", digest=False)
clear_outbox(); clear_log()
backdate_pinned(0)          # the last pin is now, however long the checks above took
rc, out, sp = stop()
report(kinds() == ["pinned"] and len(sp) == 1, "a throttled pinned status starts a waiting flusher")
r = flush_with("STATUS-B")
report(requests() == [] and kinds() == ["pinned"] and r["waiting"] == 1,
       "a changed status within pinned_min is not sent yet and stays queued")
clock = [dt.datetime.now().astimezone()]
def tick(seconds):
    clock[0] += dt.timedelta(seconds=seconds)
    if len(requests()) == 0:
        with mock.patch.object(m, "telegram_spawn_flusher"):
            m.telegram_enqueue(KEY, {}, [m.telegram_entry("waiting", KEY, proj, "Waiting")])
with mock.patch.object(m, "now", side_effect=lambda: clock[0]), mock.patch.object(time, "sleep", side_effect=tick), \
     mock.patch.object(m, "telegram_status_text", return_value="STATUS-WAIT"):
    r = m.telegram_flush(wait=True)
report([q["method"] for q in requests()] == ["sendMessage", "editMessageText"] and r["waiting"] == 0,
       "waiting flusher sends a new notice promptly and the pinned update when due")
clear_log(); backdate_pinned(0); stop()
clock[0] = dt.datetime.now().astimezone()
def disable(seconds):
    clock[0] += dt.timedelta(seconds=seconds)
    settings(enabled=False)
with mock.patch.object(m, "now", side_effect=lambda: clock[0]), mock.patch.object(time, "sleep", side_effect=disable):
    r = m.telegram_flush(wait=True)
report(r["dropped"] == 1 and not outbox(), "waiting flusher drops an entry when its project is off")
settings(enabled=True)
backdate_pinned(0); stop()
backdate_pinned()
r = flush_with("STATUS-B")
reqs = requests()
report([q["method"] for q in reqs] == ["editMessageText"] and reqs[0]["body"]["message_id"] == pinned["id"]
       and reqs[0]["body"]["text"] == "proj: STATUS-B" and outbox() == [],
       "a later flush edits the pinned message in place")
backdate_pinned()
clear_log()
stop()
flush_with("STATUS-B")
report(requests() == [] and outbox() == [], "an unchanged status makes no call")
backdate_pinned()
clear_log()
set_answers({"editMessageText": [{"status": 400, "description": "Bad Request: message to edit not found"}]})
stop()
flush_with("STATUS-C")
reqs = requests()
new_id = state()["projects"][KEY]["pinned"]["id"]
report([q["method"] for q in reqs] == ["editMessageText", "sendMessage", "pinChatMessage"] and new_id != pinned["id"]
       and reqs[2]["body"]["message_id"] == new_id, "a pinned message that is gone: a new one is sent and pinned")
backdate_pinned()
clear_log()
set_answers({"editMessageText": [{"status": 400, "description": "Bad Request: message is not modified: specified new message content and reply markup are exactly the same"}]})
stop()
flush_with("STATUS-D")
reqs = requests()
report([q["method"] for q in reqs] == ["editMessageText"] and outbox() == []
       and state()["projects"][KEY]["last"]["ok"], "\"message is not modified\" counts as success")
backdate_pinned()
clear_log()
set_answers({"editMessageText": [{"status": 400, "description": "Bad Request: can't parse entities: unclosed start tag"}]})
stop()
flush_with('<b>🔵 Claude — SURPLUS</b>\n<pre><code class="language-py">a &lt; b')
reqs = requests()
report([q["method"] for q in reqs] == ["editMessageText", "editMessageText"]
       and reqs[0]["body"].get("parse_mode") == "HTML" and "parse_mode" not in reqs[1]["body"]
       and reqs[1]["body"]["text"] == "proj: 🔵 Claude — SURPLUS\na < b" and outbox() == [],
       "a pinned status Telegram cannot parse is edited once more as plain text, without any tag")


# ── a long turn: a tool call queues the pinned status once it is due, and not again before pinned_min
set_answers({})
def tool(minutes, env=None, **payload):
    """A tool call `minutes` after the start of the turn → the flushers it started."""
    t = turn + dt.timedelta(minutes=minutes)
    with mock.patch.object(m, "now", lambda: t):
        rc, out, sp = hook("post-tool", dict({"session_id": "s-tg", "tool_name": "Bash", "transcript_path": "/tr.jsonl"},
                                             **payload), env=env)
    assert rc == 0 and out == "", (rc, out)
    return [s for s in sp if s[-4:] == ["telegram", "flush", "--quiet", "--wait"]]


def flush_at(minutes, text):
    t = turn + dt.timedelta(minutes=minutes)
    with mock.patch.object(m, "now", lambda: t):
        return flush_with(text)


def new_turn():
    global turn
    turn = dt.datetime.now().astimezone()
    def fn(s):
        s["outbox"] = []
        s["projects"][KEY].pop("midturn", None)
        s["projects"][KEY]["pinned"].update(at=turn.isoformat(), sent=turn.isoformat(), text="proj: STATUS-T0")
    edit_state(fn)
    clear_log()


new_turn()
before = SF.read_bytes()
report(tool(1) == [] and tool(4) == [] and SF.read_bytes() == before,
       "long turn: before pinned_min a tool call queues nothing and writes nothing")
sp = tool(6)
ob = outbox()
report(kinds() == ["pinned"] and len(sp) == 1 and ob[0]["sid"] == "s-tg" and ob[0]["transcript"] == "/tr.jsonl",
       "long turn: once the pinned message is due a tool call queues it and starts one flusher")
before = SF.read_bytes()
report(tool(7) == [] and tool(10.9) == [] and SF.read_bytes() == before,
       "long turn: nothing is queued or started while a pinned entry waits")
# the flusher was killed: after pinned_min a tool call starts another one for the entry that waits
with mock.patch.object(m, "telegram_flusher_running", lambda: True):
    sp = tool(11.1)
report(sp == [] and [e["id"] for e in outbox()] == [ob[0]["id"]], "a waiting pinned entry: no second flusher while one runs")
starts = [len(tool(16.2 + n / 10.0)) for n in range(40)]
report(starts == [1] + [0] * 39 and outbox() == ob,
       "a waiting pinned entry no flusher is left for: one is started, with no second entry and not at every tool call")
new_turn()
tool(6)
flush_at(6, "STATUS-T1")
report([q["method"] for q in requests()] == ["editMessageText"] and requests()[0]["body"]["text"] == "proj: STATUS-T1",
       "long turn: only the pinned message is edited, no message of its own")
report(tool(8) == [] and len(tool(12)) == 1, "long turn: the next one comes pinned_min after the last")
flush_at(12, "STATUS-T1")
clear_log()
starts = [len(tool(12 + n / 10.0)) for n in range(1, 40)]
report(sum(starts) == 0 and outbox() == [], "long turn: an unchanged status starts no flusher at every tool call")
report(len(tool(18)) == 1, "long turn: an unchanged status is asked for again after pinned_min")
set_answers({"editMessageText": [{"status": 403, "description": "Forbidden"}]})
flush_at(18, "STATUS-T2")
report(outbox() == [] and sum(len(tool(18 + n / 10.0)) for n in range(1, 40)) == 0,
       "long turn: a status that failed to send starts no flusher at every tool call")
set_answers({})
new_turn()
held = []
real_due = m.telegram_midturn_due
def raced(state, key, cfg, t):
    """Another session queues the status between the read without the lock and the one under it."""
    held.append(m.os.path.normcase(str((m.ORCH_HOME / ".state.lock").resolve())) in m._held_locks)
    due = real_due(state, key, cfg, t)
    if len(held) == 1:
        edit_state(lambda s: s["projects"][KEY].update(midturn=t.isoformat()))
    return due
with mock.patch.object(m, "telegram_midturn_due", raced):
    sp = tool(6)
report(held == [False, True] and sp == [] and outbox() == [],
       "long turn: due without the lock, checked again under it: a second session queues nothing")
new_turn()
busy = subprocess.Popen([sys.executable, "-c", r'''
import os, sys, time
f = open(sys.argv[1], "a+b"); f.seek(0, 2)
if f.tell() == 0:
    f.write(b"\0"); f.flush()
if os.name == "nt":
    import msvcrt; f.seek(0); msvcrt.locking(f.fileno(), msvcrt.LK_NBLCK, 1)
else:
    import fcntl; fcntl.flock(f.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
print("locked", flush=True)
time.sleep(60)
''', str(m.ORCH_HOME / ".state.lock")], stdout=subprocess.PIPE)
try:
    busy.stdout.readline()
    with mock.patch.object(m, "QUIET_LOCK_WAIT", 0.1), mock.patch.object(m, "LOCK_WAIT", 0.1):
        sp = tool(6)
finally:
    busy.kill()
    busy.wait()
report(sp == [] and outbox() == [], "long turn: a busy lock is skipped silently")
report(tool(6, env={"ORCH_TELEGRAM": "off"}) == [] and tool(6, env={"ORCH_WORKER": "run-x"}) == []
       and tool(6, env={"ORCH_LEAD_PRIVATE": "1", "ORCH_LEAD": "local"}) == [] and outbox() == [],
       "long turn: nothing with ORCH_TELEGRAM=off, in a worker or in a private session")
settings(status="change")
report(tool(6) == [] and outbox() == [], "long turn: nothing without `pinned` among the status modes")
settings(status="pinned", enabled=False)
report(tool(6) == [] and outbox() == [], "long turn: nothing with Telegram off for the project")
settings(enabled=True)
report(len(tool(6)) == 1 and kinds() == ["pinned"], "long turn: and with both on again it is queued")
clear_outbox()

# the end of a turn is not held back by a refresh during it, once
def stop_at(minutes):
    with mock.patch.object(m, "now", lambda: turn + dt.timedelta(minutes=minutes)):
        stop()


def change_at(minutes):
    with mock.patch.object(m, "now", lambda: turn + dt.timedelta(minutes=minutes)):
        hook("user-prompt", {"session_id": "s-tg", "prompt": "x"},
             patches={"budget_event": lambda sid, announce=True: "💡 changed"})


sent = lambda: [q["body"]["text"].split("STATUS-")[-1] for q in requests()]
settings(status="pinned", digest=False)
new_turn()
tool(6); flush_at(6, "STATUS-MID")
change_at(7); flush_at(7, "STATUS-EVENT")
report(sent() == ["MID"] and kinds() == ["pinned"], "a change after a refresh during the turn keeps to pinned_min")
stop_at(7.5); flush_at(7.5, "STATUS-END")
report(sent() == ["MID", "END"] and outbox() == [] and "midturn" not in state()["projects"][KEY]["pinned"],
       "the end of a turn does not wait after a refresh during the turn, also when a change waits already")
stop_at(8); flush_at(8, "STATUS-END2")
report(sent() == ["MID", "END"] and kinds() == ["pinned"], "the next end of a turn keeps to pinned_min again")
flush_at(12.6, "STATUS-END3")
report(sent() == ["MID", "END", "END3"] and outbox() == [], "and goes out once it is due")
new_turn()
tool(6); stop_at(6.1); flush_at(6.2, "STATUS-BOTH")
stop_at(7); flush_at(7, "STATUS-LATE")
report(sent() == ["BOTH"] and kinds() == ["pinned"], "a refresh the end of the turn was merged into counts as the turn's end")

# a request merged into the entry that is being sent is sent again
def during(minutes, action, texts, wait=False):
    """A flush whose first status is built while `action` happens: the texts are the statuses built in turn."""
    built = []
    def text(where, sid=None, transcript=None):
        built.append(sid)
        if len(built) == 1:
            action()
        return texts[len(built) - 1]
    clock = [turn + dt.timedelta(minutes=minutes)]
    def tick(seconds):
        clock[0] += dt.timedelta(seconds=seconds)
    with mock.patch.object(m, "now", lambda: clock[0]), mock.patch.object(time, "sleep", tick), \
            mock.patch.object(m, "telegram_status_text", text):
        m.telegram_flush(wait=wait)
    return built, (clock[0] - turn).total_seconds() / 60.0


new_turn()
tool(6)
built, _ = during(6, lambda: stop(sid="s-tg"), ["STATUS-MID", "STATUS-END"])
report(sent() == ["MID", "END"] and outbox() == [], "a turn that ends while its refresh is being sent: its status follows at once")
new_turn()
stop_at(6)
built, ended = during(6, lambda: stop(sid="s-two"), ["STATUS-ONE", "STATUS-TWO"], wait=True)
report(sent() == ["ONE", "TWO"] and built == ["s-tg", "s-two"] and outbox() == [] and 11 <= ended < 11.2,
       "a second end of a turn during the send: the flusher sends it too, after pinned_min (at %.1f)" % ended)
new_turn()
stop_at(6)
built, _ = during(6, lambda: None, ["STATUS-ONE", "STATUS-NEVER"], wait=True)
report(sent() == ["ONE"] and len(built) == 1 and outbox() == [], "an entry nothing was merged into goes once")
new_turn()
stop_at(6)
built, _ = during(6, lambda: stop(sid="s-two"), ["STATUS-T0", "STATUS-NEW"])
report(sent() == ["NEW"] and outbox() == [], "merged while an unchanged status was compared: built and sent again")
new_turn()
set_answers({"editMessageText": [{"status": 403, "description": "Forbidden"}]})
stop_at(6)
built, _ = during(6, lambda: stop(sid="s-two"), ["STATUS-ONE", "STATUS-TWO"], wait=True)
report(sent() == ["ONE", "TWO"] and outbox() == [], "merged while the send is refused: the new request is tried on its own")
new_turn()
set_answers({"editMessageText": {"status": 403, "description": "Forbidden"}})
stop_at(6)
built, _ = during(6, lambda: stop(sid="s-two"), ["STATUS-ONE", "STATUS-TWO", "STATUS-NEVER"], wait=True)
report(sent() == ["ONE", "TWO"] and outbox() == [], "refused again: dropped")
set_answers({})

# the clock was set back: a last update in the future does not stop the refreshes
new_turn()
report(len(tool(-60)) == 1 and kinds() == ["pinned"], "clock set back: a tool call queues the pinned status")
flush_at(-60, "STATUS-BACK")
report(sent() == ["BACK"] and state()["projects"][KEY]["pinned"]["at"] < turn.isoformat(), "clock set back: and it is sent")
report(tool(-57) == [] and tool(-54.5) != [], "clock set back: pinned_min counts from the new time")
clear_outbox()
edit_state(lambda s: s["projects"][KEY].pop("midturn", None))


# a day-old pinned status: the next change goes into a new message, pinned, and the old one is unpinned
def backdate_sent(hours, drop=False):
    def fn(s):
        p = s["projects"][KEY]["pinned"]
        p["at"] = (dt.datetime.now().astimezone() - dt.timedelta(minutes=10)).isoformat()
        if drop:
            p.pop("sent", None)
            p["at"] = (dt.datetime.now().astimezone() - dt.timedelta(hours=hours)).isoformat()
        else:
            p["sent"] = (dt.datetime.now().astimezone() - dt.timedelta(hours=hours)).isoformat()
    edit_state(fn)


old_id = state()["projects"][KEY]["pinned"]["id"]
backdate_sent(23)
clear_log()
stop()
flush_with("STATUS-E")
reqs = requests()
report([q["method"] for q in reqs] == ["editMessageText"] and state()["projects"][KEY]["pinned"]["id"] == old_id
       and state()["projects"][KEY]["pinned"].get("sent"), "a pinned message under a day old is still edited in place")
backdate_sent(25)
clear_log()
stop()
flush_with("STATUS-F")
reqs = requests()
p = state()["projects"][KEY]["pinned"]
report([q["method"] for q in reqs] == ["sendMessage", "pinChatMessage", "unpinChatMessage"]
       and p["id"] != old_id and reqs[1]["body"]["message_id"] == p["id"]
       and reqs[1]["body"]["disable_notification"] is True and reqs[2]["body"]["message_id"] == old_id
       and p.get("sent") and outbox() == [], "a day-old pinned status: a new message is sent and pinned, the old one unpinned")
old_id = p["id"]
backdate_sent(25, drop=True)
clear_log()
stop()
flush_with("STATUS-G")
reqs = requests()
report([q["method"] for q in reqs] == ["sendMessage", "pinChatMessage", "unpinChatMessage"]
       and reqs[2]["body"]["message_id"] == old_id, "a pinned record from before 0.49.1 (no sent) goes by its last edit")
old_id = state()["projects"][KEY]["pinned"]["id"]
backdate_sent(25)
clear_log()
set_answers({"pinChatMessage": [{"status": 400, "description": "Bad Request: not enough rights to pin a message"}]})
stop()
flush_with("STATUS-H")
reqs = requests()
report([q["method"] for q in reqs] == ["sendMessage", "pinChatMessage"]
       and "not pinned" in (state()["projects"][KEY].get("last_error") or {}).get("message", ""),
       "a new status that cannot be pinned leaves the old pin in place")
settings(status=None, digest=None)

# ── failures: scrubbed, retried, dropped
clear_outbox(); clear_log()
settings(status="none")
set_answers({"sendMessage": [{"status": 400, "description": "Bad Request: can't parse entities: invalid tag"}]})
stop("**bold** <tag>")
r = m.telegram_flush()
reqs = requests()
report(r["sent"] == 1 and outbox() == [] and len(reqs) == 2
       and reqs[0]["body"].get("parse_mode") == "HTML" and reqs[0]["body"]["text"] == "proj: <b>bold</b> &lt;tag&gt;"
       and "parse_mode" not in reqs[1]["body"] and reqs[1]["body"]["text"] == "proj: **bold** <tag>",
       "entity parse failure retries the masked raw digest and counts it as sent")
set_answers({"sendMessage": [{"status": 500, "description": "chat not found for bot{token}"}]})
clear_outbox(); clear_log()
settings(status="none")
stop()
r = m.telegram_flush()
ob = outbox()
err = state()["projects"][KEY]["last_error"]["message"]
report(r["failed"] == 1 and len(ob) == 1 and ob[0]["attempts"] == 1 and "chat not found" in err
       and token not in SF.read_text(encoding="utf-8"), "a failed send stays queued; its error is kept without the token")
r = m.telegram_flush()
report(r["sent"] == 1 and outbox() == [] and "last_error" not in state()["projects"][KEY],
       "the next flush retries it, and its success clears the old error")

# The waiting flusher retries on its own and keeps accepting new messages between attempts.
def retry_case(answers_list, wait=True, enqueue=False):
    clear_outbox(); clear_log()
    set_answers({"sendMessage": answers_list})
    stop()
    clock = [dt.datetime.now().astimezone()]
    start = clock[0]
    calls = []
    original_send = m.telegram_send
    def send(*args, **kwargs):
        calls.append((clock[0] - start).total_seconds())
        return original_send(*args, **kwargs)
    def tick(seconds):
        clock[0] += dt.timedelta(seconds=seconds)
        if enqueue and len(calls) == 1:
            with mock.patch.object(m, "telegram_spawn_flusher"):
                m.telegram_enqueue(KEY, {}, [m.telegram_entry("waiting", KEY, proj, "New notice")])
    with mock.patch.object(m, "now", side_effect=lambda: clock[0]), mock.patch.object(time, "sleep", side_effect=tick), \
         mock.patch.object(m, "telegram_send", side_effect=send):
        result = m.telegram_flush(wait=wait)
    return result, calls

failure = {"status": 500, "description": "temporary failure"}
r, calls = retry_case([failure])
report(calls == [0, 15] and r["sent"] == 1 and not outbox() and state()["projects"][KEY]["last"]["ok"],
       "waiting flusher retries a failed digest after 15 seconds")
r, calls = retry_case([failure] * 4)
report(calls == [0, 15, 45, 105, 225] and r["sent"] == 1 and not outbox(),
       "waiting flusher uses increasing retry delays")
r, calls = retry_case([failure] * 5)
report(len(calls) == 5 and r["dropped"] == 1 and not outbox()
       and "5 attempts" in state()["projects"][KEY]["last_error"]["message"],
       "waiting flusher drops after five failures and keeps the error")
r, calls = retry_case([{"status": 403, "description": "bot was blocked by the user"}])
report(calls == [0] and r["dropped"] == 1 and not outbox()
       and "bot was blocked by the user" in state()["projects"][KEY]["last_error"]["message"],
       "waiting flusher drops a permanent refusal at once")
r, calls = retry_case([{"status": 429, "description": "too many requests", "parameters": {"retry_after": 7}}])
report(calls == [0, 7] and r["sent"] == 1 and not outbox(), "waiting flusher respects retry_after")
r, calls = retry_case([failure], wait=False)
report(calls == [0] and r["failed"] == 1 and len(outbox()) == 1 and outbox()[0]["attempts"] == 1,
       "ordinary flush returns after one failure")
r, calls = retry_case([failure], enqueue=True)
report(calls == [0, 5, 15] and r["sent"] == 2 and not outbox(),
       "waiting flusher sends a new entry before the retry is due")
saved_url = os.environ["ORCH_TELEGRAM_API"]
os.environ["ORCH_TELEGRAM_API"] = "no-scheme.invalid"
try:
    m.telegram_call(token, "getMe", {})
    msg = "no error"
except m.TelegramError as ex:
    msg = str(ex)
except Exception as ex:
    msg = "raised %s: %s" % (type(ex).__name__, ex)
os.environ["ORCH_TELEGRAM_API"] = saved_url
report(msg.startswith("the Telegram API address is not a usable URL") and token not in msg,
       "a malformed API address: a Telegram error that never carries the token")
set_answers({"sendMessage": [{"status": 500, "description": "Internal"}] * 5})
stop()
for i in range(4):
    m.telegram_flush()
report(len(outbox()) == 1 and outbox()[0]["attempts"] == 4, "four failures: still queued")
m.telegram_flush()
report(outbox() == [] and "dropped after 5 attempts" in state()["projects"][KEY]["last_error"]["message"],
       "the fifth failure drops it and keeps the error")
set_answers({})
clear_log()
stop()
edit_state(lambda s: s["outbox"][0].update(t=(dt.datetime.now().astimezone() - dt.timedelta(hours=2)).isoformat()))
m.telegram_flush()
report(requests() == [] and outbox() == [] and "not sent within an hour" in state()["projects"][KEY]["last_error"]["message"],
       "an entry older than an hour is dropped unsent")
stop()
settings(enabled=False)
m.telegram_flush()
report(requests() == [] and outbox() == [], "a project turned off: its queued entries are dropped unsent")
settings(enabled=True)
stop()
settings(key="TG_NOT_SET_ANYWHERE")
m.telegram_flush()
report(requests() == [] and outbox() == [] and "TG_NOT_SET_ANYWHERE" in state()["projects"][KEY]["last_error"]["message"],
       "a missing token variable drops the entries and says which variable")
settings(key="TG_TOKEN_A")
SF.write_text("{not json", encoding="utf-8")
with contextlib.redirect_stderr(io.StringIO()):
    s = m.telegram_state()
report(s["outbox"] == [] and Path(str(SF) + ".corrupt").exists(),
       "a corrupt outbox file is kept aside as .corrupt and the outbox starts empty")
stop()
os.environ["ORCH_TELEGRAM"] = "off"
r = m.telegram_flush()
os.environ.pop("ORCH_TELEGRAM")
report(r.get("off") and requests() == [] and len(outbox()) == 1, "ORCH_TELEGRAM=off: the flusher sends nothing")
m.telegram_flush()
clear_outbox()
settings(status=None)

# ── bot pollers, with the process lister replaced
procs = [(10, 1, "/usr/lib/systemd"), (500, 10, "claude"),
         (600, 500, "bun run --cwd /home/me/.claude/plugins/cache/claude-plugins-official/telegram/0.0.7 --shell=bun --silent start"),
         (601, 600, "bun server.ts"),
         (700, 650, "/home/me/.bun/bin/bun server.ts"),
         (800, 500, "bun run --cwd /home/me/.claude/plugins/cache/claude-plugins-official/discord/0.0.1 start"),
         (801, 800, "bun server.ts"),
         (900, 899, "node /srv/app/server.ts")]
with mock.patch.object(m, "telegram_process_list", lambda: procs):
    found, error = m.telegram_pollers(601)
    lines = "\n".join(m.telegram_poller_lines(found, error))
by = {p["pid"]: p for p in found or []}
report(error is None and sorted(by) == [601, 700], "pollers: the telegram server.ts processes, not discord's or another server")
report(by[601]["parent_alive"] and by[601]["bot_pid"] and "PID 601 — parent 600 running · this project's bot.pid" in lines,
       "pollers: a live parent and the bot.pid match")
report(not by[700]["parent_alive"] and "PID 700 — parent 650 gone" in lines and "probably left by a closed session" in lines
       and (("taskkill /PID 700 /F" if m.IS_WINDOWS else "kill 700") in lines), "pollers: a parent gone names the poller and how to stop it")


def broken():
    raise RuntimeError("no ps here")


with mock.patch.object(m, "telegram_process_list", broken):
    found, error = m.telegram_pollers(None)
    lines = m.telegram_poller_lines(found, error)
report(found is None and "cannot list the processes (no ps here)" in lines[1], "pollers: a failing lister is a line, not a crash")
with mock.patch.object(m, "telegram_process_list", broken):
    out = io.StringIO()
    with contextlib.redirect_stdout(out):
        rc = m.cmd_telegram(SimpleNamespace(action="status", dir=proj, json=False, channel_dir=None))
report(rc == 0 and "cannot list the processes" in out.getvalue(), "status survives a failing lister")
print("end|")
TELEGRAM_TEST
)
_tg_rc=$?
grep -q '^end|' <<< "$TG_OUT" && [[ $_tg_rc -eq 0 ]] && ok "the hook and flusher checks all ran" \
  || { bad "the hook and flusher checks stopped early (rc=$_tg_rc)"; echo "$TG_OUT" | tail -20; }
while IFS='|' read -r _kind _name; do
  [[ -n "$_kind" && "$_kind" != end ]] || continue
  [[ "$_kind" == ok ]] && ok "$_name" || bad "$_name"
done <<< "$TG_OUT"

# ── the channel plugin's own bot as the token source
CHAN="$T/chan"; CH="$(native "$CHAN")"; CHANE="$T/chan-empty"; CHE="$(native "$CHANE")"
CHTOK="345678912:CCfakeSelfTokenOfTheChannelBotZz"
PROJTOK="456789123:DDfakeSelfTokenFromProjectSecretsZz"
DUPTOK="567891234:EEfakeSelfTokenProjectValueWinsZz"
mkdir -p "$CHAN" "$CHANE"
printf 'TELEGRAM_BOT_TOKEN=%s\nOTHER=not-a-token\n' "$CHTOK" > "$CHAN/.env"
printf '{"dmPolicy": "allowlist", "allowFrom": ["4242"], "groups": {}}' > "$CHAN/access.json"
tg_json() { $PY - "$TH/telegram.json" "$(native "$TP")" "$1" <<'EOF'
import json, os, sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
proj = sys.argv[2]
e = next(v for v in d["projects"].values()
         if os.path.normcase(os.path.abspath(str(v.get("dir") or ""))) == os.path.normcase(os.path.abspath(proj)))
print(eval(sys.argv[3], {"e": e, "os": os}))
EOF
}
tg_state() { $PY - "$TH/telegram.json" "$TH/telegram_state.json" "$(native "$TP")" "$1" <<'EOF'
import json, os, sys
tfile, sfile, proj, expr = sys.argv[1:5]
d = json.load(open(tfile, encoding="utf-8"))
np = os.path.normcase(os.path.abspath(proj))
key = next(k for k, v in d["projects"].items()
           if os.path.normcase(os.path.abspath(str(v.get("dir") or ""))) == np)
try:
    s = json.load(open(sfile, encoding="utf-8"))
except (OSError, ValueError):
    s = {}
print(eval(expr, {"p": s.get("projects", {}).get(key, {}), "s": s, "key": key}))
EOF
}
tg_queue() { $PY - "$TH/telegram.json" "$TH/telegram_state.json" "$(native "$TP")" "$1" <<'EOF'
import datetime, json, os, sys
tfile, sfile, proj, text = sys.argv[1:5]
d = json.load(open(tfile, encoding="utf-8"))
np = os.path.normcase(os.path.abspath(proj))
key = next(k for k, v in d["projects"].items()
           if os.path.normcase(os.path.abspath(str(v.get("dir") or ""))) == np)
try:
    s = json.load(open(sfile, encoding="utf-8"))
except (OSError, ValueError):
    s = {}
s.setdefault("outbox", []).append({"id": "queued-%d" % len(s["outbox"]),
                                   "t": datetime.datetime.now().astimezone().isoformat(), "project": key,
                                   "dir": proj, "kind": "digest", "attempts": 0, "text": text})
s.setdefault("projects", {}).setdefault(key, {})
json.dump(s, open(sfile, "w", encoding="utf-8"))
EOF
}

out=$(tg setup --channel-dir "$CH" 2>&1); rc=$?
expect_rc 0 $rc "setup without --key takes the channel plugin's bot"
contains "$out" "bot token: the channel plugin's bot (its .env in " "setup: the channel plugin's bot is the source"
lacks "$out" "$CHTOK" "setup: the channel's token is never printed"
[[ "$(tg_json 'os.path.isabs(e.get("channel_dir", "")) and "key" not in e and e.get("chat") == "4242"')" == "True" ]] \
  && ok "setup: the entry holds the absolute channel_dir and no key" || bad "setup entry: $(tg_json 'e')"
: > "$T/tg.log"
out=$(tg test); rc=$?
expect_rc 0 $rc "test sends with the channel plugin's bot"
[[ "$(tg_last 'r["token"] == "'"$CHTOK"'"')" == "True" ]] && ok "the channel .env's token is the one used" \
  || bad "channel token: $(tail -1 "$T/tg.log")"
out=$(tg status); rc=$?
expect_rc 0 $rc "status with a channel bot"
contains "$out" "bot token: the channel plugin's bot (its .env in " "status: the channel plugin's bot is the source"
contains "$out" "policy allowlist, 1 allowed" "status: inspects the entry's channel folder"
contains "$out" "Channel plugin: channel_dir=" "status: the folder is labelled as the setting it came from"
lacks "$out" "Channel plugin: --channel-dir=" "status: a stored folder is not labelled as an argument"
out=$(tg status --channel-dir "$CH")
contains "$out" "Channel plugin: --channel-dir=" "status --channel-dir: the argument's label"
lacks "$out" "$CHTOK" "status holds no token"
out=$(tg status --json)
$PY -c 'import json, sys; d = json.loads(sys.argv[1]); assert d["token_source"] == "channel" and d["channel_dir"] and d["token_found"] == "the channel plugin\x27s .env" and d["key_variable"] is None, d' "$out" \
  && ok "status --json: the channel plugin's bot and no variable" || bad "status --json: $out"
lacks "$out" "$CHTOK" "status --json holds no token"

out=$(TELEGRAM_STATE_DIR="$CH" tg setup 2>&1); rc=$?
expect_rc 0 $rc "setup reads the bot from TELEGRAM_STATE_DIR's folder"
[[ "$(tg_json 'os.path.isabs(e.get("channel_dir", "")) and os.path.basename(e["channel_dir"]) == "chan" and "key" not in e')" == "True" ]] \
  && ok "setup with TELEGRAM_STATE_DIR stores that folder as channel_dir" || bad "state-dir entry: $(tg_json 'e')"

out=$(tg setup 2>&1); rc=$?
[[ $rc -ne 0 ]] && ok "setup without --key, --channel-dir or TELEGRAM_STATE_DIR refuses" || bad "setup without a bot source: rc=$rc"
contains "$out" "--key VAR" "the refusal names the variable way"
contains "$out" "channel plugin's folder" "the refusal names the channel folder way"
out=$(tg setup --channel-dir "$(native "$T/no-such-chan")" 2>&1); rc=$?
[[ $rc -ne 0 ]] && ok "setup refuses a channel folder that does not exist" || bad "a missing channel folder was accepted"
contains "$out" "must exist" "the refusal says the folder must exist"

# one token source at a time
tg setup --channel-dir "$CH" >/dev/null
tg set key=TG_TOKEN_A >/dev/null
[[ "$(tg_json 'e.get("key") == "TG_TOKEN_A" and "channel_dir" not in e')" == "True" ]] \
  && ok "set key=… clears channel_dir" || bad "set key: $(tg_json 'e')"
tg setup --channel-dir "$CH" >/dev/null
tg setup --key TG_TOKEN_A >/dev/null
[[ "$(tg_json 'e.get("key") == "TG_TOKEN_A" and "channel_dir" not in e')" == "True" ]] \
  && ok "setup --key after a channel setup clears channel_dir" || bad "setup --key: $(tg_json 'e')"
tg set channel_dir="$CH" >/dev/null
[[ "$(tg_json 'e.get("channel_dir") and "key" not in e')" == "True" ]] \
  && ok "set channel_dir=… clears key" || bad "set channel_dir: $(tg_json 'e')"

# a channel folder without .env: no token, and the process environment's TELEGRAM_BOT_TOKEN is not used
tg setup --channel-dir "$CHE" --chat 4242 >/dev/null
out=$(tg status)
contains "$out" "NOT found: no TELEGRAM_BOT_TOKEN line in its .env" "status: a channel folder without .env says NOT found"
: > "$T/tg.log"
out=$(TELEGRAM_BOT_TOKEN="$CHTOK" tg test 2>&1); rc=$?
expect_rc 1 $rc "a missing channel token stops test even with TELEGRAM_BOT_TOKEN in the environment"
contains "$out" "channel plugin's bot" "test says which bot has no token"
[[ $(tg_count) -eq 0 ]] && ok "no request with a missing channel token" || bad "a request was sent with a missing token"
tg_queue "queued while the channel bot has no token"
: > "$T/tg.log"
out=$(TELEGRAM_BOT_TOKEN="$CHTOK" tg flush 2>&1); rc=$?
expect_rc 0 $rc "flush with a missing channel token does not crash"
[[ $(tg_count) -eq 0 ]] && ok "the flusher sends nothing with a missing channel token" || bad "flush sent a request"
err=$(tg_state 'p.get("last_error", {}).get("message", "")')
contains "$err" "channel plugin's bot" "the drop reason names the channel plugin's bot"
contains "$err" "NOT found" "the drop reason says the token was not found"
lacks "$err" "$CHTOK" "the drop reason holds no token"

# a project's own secrets file
mkdir -p "$TP/.lanewise"
PLAIN="plain-project-secret-42"      # not token-shaped: only the project file's values mask it
printf 'TG_PROJ_TOKEN=%s\nTG_DUP=%s\nTG_PLAIN=%s\n' "$PROJTOK" "$DUPTOK" "$PLAIN" > "$TP/.lanewise/secrets.env"
printf 'TG_DUP=global-value-not-used\n' >> "$TGH/secrets.env"
out=$(tg setup --key TG_PROJ_TOKEN --chat 4242 2>&1); rc=$?
expect_rc 0 $rc "setup with a key only in the project's secrets.env"
contains "$out" "found in project secrets.env" "setup: the project's secrets.env is the source"
: > "$T/tg.log"
out=$(tg test); rc=$?
expect_rc 0 $rc "test sends with a key only in the project's secrets.env"
[[ "$(tg_last 'r["token"] == "'"$PROJTOK"'"')" == "True" ]] && ok "the project secrets.env's value is used" \
  || bad "project token: $(tail -1 "$T/tg.log")"
out=$(tg status)
contains "$out" "found in project secrets.env" "status: the key was found in the project secrets.env"
lacks "$out" "$PROJTOK" "status holds no project token"
out=$(tg setup --key TG_DUP --chat 4242 2>&1)
: > "$T/tg.log"
tg test >/dev/null
[[ "$(tg_last 'r["token"] == "'"$DUPTOK"'"')" == "True" ]] \
  && ok "the project file's value wins over the global file's" || bad "duplicate name: $(tail -1 "$T/tg.log")"
tg send "value $PLAIN end" >/dev/null
[[ "$(tg_last '"plain-project-secret" not in r["body"]["text"] and r["body"]["text"].endswith("end")')" == "True" ]] \
  && ok "a project secrets.env value is masked in a message" || bad "project value masked: $(tail -1 "$T/tg.log")"
out=$($PY - "$(native "$PLUGIN/bin/orch")" "$TH" "$(native "$TP")" "$PLAIN" <<'EOF'
import importlib.machinery, importlib.util, os, sys
orch, home, proj, token = sys.argv[1:5]
os.environ.update(ORCH_HOME=home, ORCH_PROJECT_DIR=proj)
loader = importlib.machinery.SourceFileLoader("tg_mask", orch)
m = importlib.util.module_from_spec(importlib.util.spec_from_loader("tg_mask", loader)); loader.exec_module(m)
_, root = m.telegram_project()
print("masked" if token not in m.telegram_mask("before " + token + " after", root=root) else "leaked")
EOF
)
[[ "$out" == "masked" ]] && ok "a project secrets.env value is masked for a digest" || bad "project digest mask: $out"
# orch run from the folder that holds the personal folder: its ".lanewise/secrets.env" is the global file, not a project's
HH="$T/home-as-project"; mkdir -p "$HH/.lanewise"
out=$($PY - "$(native "$PLUGIN/bin/orch")" "$(native "$HH/.lanewise")" "$(native "$HH")" <<'EOF'
import importlib.machinery, importlib.util, os, sys
orch, home, proj = sys.argv[1:4]
os.environ.update(ORCH_HOME=home, ORCH_PROJECT_DIR=proj)
loader = importlib.machinery.SourceFileLoader("tg_home", orch)
m = importlib.util.module_from_spec(importlib.util.spec_from_loader("tg_home", loader)); loader.exec_module(m)
hint = m.key_line_hint("X")
print("one" if m.project_keys_file() is None and "this project only" not in hint
      and m.key_files_text() == str(m.SECRETS_FILE) else "two: " + hint)
EOF
)
[[ "$out" == "one" ]] && ok "from the home folder the global secrets.env is not also a project's" || bad "home folder: $out"

# ── orch doctor: the project's secrets.env, its mode and whether git would publish it
DP="$T/doc-proj"; DPN="$(native "$DP")"
mkdir -p "$DP/.lanewise"
( cd "$DP" && git init -q ) || die "cannot initialize the doctor project"
printf 'DEEPSEEK_API_KEY=sk-doctor-project-only\n' > "$DP/.lanewise/secrets.env"
out=$(DEEPSEEK_API_KEY= ORCH_HOME="$TH" ORCH_PROJECT_DIR="$DPN" $ORCH doctor </dev/null 2>&1)
contains "$out" "project secrets.env" "doctor: names the project's secrets.env"
contains "$out" "is not ignored by git" "doctor: warns that the project secrets.env is not ignored"
contains "$out" "DEEPSEEK_API_KEY.*set: .*secrets.env" "doctor: a key only in the project secrets.env is found"
printf '.lanewise/secrets.env\n' >> "$DP/.git/info/exclude"
out=$(DEEPSEEK_API_KEY= ORCH_HOME="$TH" ORCH_PROJECT_DIR="$DPN" $ORCH doctor </dev/null 2>&1)
lacks "$out" "is not ignored by git" "doctor: no warning once the project file is ignored"
contains "$out" "ignored by git" "doctor: the ignored project file is a plain ok row"

tg setup --key TG_TOKEN_A --chat 4242 >/dev/null
rm -f "$TP/.lanewise/secrets.env"

# ── SessionStart: another live session on the same bot
tg_ss() { printf '{"session_id":"%s"}' "$1" | ORCH_HOME="$TH" ORCH_PROJECT_DIR="$TP" TELEGRAM_STATE_DIR="$2" $ORCH hook session-start; }
out=$(tg_ss tg-s1 "$TCH1"); lacks "$out" "another live session" "SessionStart: one session on a bot, no warning"
out=$(tg_ss tg-s2 "$TCH1")
contains "$out" "⚠ Telegram: another live session uses this project's bot (tg-chan-1); one bot serves one session" \
  "SessionStart: a second live session on the same bot is warned"
out=$(tg_ss tg-s3 "$TCH2"); lacks "$out" "another live session" "SessionStart: a session on another bot, no warning"
out=$(printf '{"session_id":"tg-s4"}' | ORCH_HOME="$TH" ORCH_PROJECT_DIR="$TP" $ORCH hook session-start)
lacks "$out" "Telegram" "SessionStart: a session without the channel plugin, no warning"

tg_stop
leaks=$(grep -rlE "AAfakeSelf|BBfakeSelf|CCfakeSelf|DDfakeSelf|EEfakeSelf" "$TGH" 2>/dev/null | grep -v "secrets.env$")
[[ -z "$leaks" ]] && ok "no token in any file under the home except secrets.env" || bad "a token is stored in: $leaks"
