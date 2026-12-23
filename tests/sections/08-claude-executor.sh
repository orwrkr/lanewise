echo "── claude executor, a non-Claude lead (orch launch)"
# standalone setup (a no-op once the earlier sections have run)
[[ -f "$T/home/secrets.env" ]] || printf '# keys\r\nexport DEEPSEEK_API_KEY="sk-from-file"\r\n' > "$T/home/secrets.env"
mkdir -p "$T/claude-cfg"
out=$(FAKE_CLAUDE=ok FAKE_MODEL_ID=claude-sonnet-5-5 ORCH_LEAD_ENV=ANTHROPIC_BASE_URL,ANTHROPIC_AUTH_TOKEN \
      ANTHROPIC_BASE_URL=https://api.deepseek.com/anthropic ANTHROPIC_AUTH_TOKEN=lead-token CLAUDECODE=1 \
      $ORCH run claude --model sonnet --effort high --mode write --task "Claude lane" "fix it"); rc=$?
expect_rc 0 $rc "claude executor run"
contains "$out" "Prompt was: fix it" "claude executor result returned"
check 'e["ANTHROPIC_BASE_URL"] is None and e["ANTHROPIC_AUTH_TOKEN"] is None and e["CLAUDECODE"] is None' "lead endpoint/token and session vars stripped"
check 'e["CLAUDE_CONFIG_DIR"] == os.environ["CLAUDE_CONFIG_DIR"]' "claude executor keeps your Claude config (the login)"
check 'json.loads(a[a.index("--settings") + 1]) == {"disableAllHooks": True} and a[a.index("--setting-sources") + 1] == "user"' "claude executor: no hooks, no project settings"
check '"--strict-mcp-config" in a and a[a.index("--permission-mode") + 1] == "dontAsk" and e["CLAUDE_CODE_DISABLE_AUTO_MEMORY"] == "1"' "claude executor: no MCP, dontAsk, no auto-memory"
check 'a[a.index("--model") + 1] == "sonnet" and a[a.index("--effort") + 1] == "high" and r["role"] and e["ORCH_WORKER"].startswith("cla-")' "alias, effort, role, ORCH_WORKER"
$PY - "$ORCH_HOME/usage.jsonl" <<'EOF' && ok "usage log: the model id the API reported for the alias" || bad "claude run ledger"
import json, sys
r = [json.loads(l) for l in open(sys.argv[1], encoding="utf-8") if '"Claude lane"' in l][-1]
assert r["provider"] == "claude" and r["model"] == "claude-sonnet-5-5", r
EOF
out=$(FAKE_CLAUDE=limit $ORCH run claude "x"); expect_rc 75 $? "Claude usage limit → exit 75"
out=$($ORCH quota show); contains "$out" "claude .*exhausted until .*15:00" "reset time from 'resets 3pm'"
$ORCH quota clear claude >/dev/null
$ORCH profile use claude off >/dev/null
out=$(FAKE_CLAUDE=ok $ORCH run claude "x"); expect_rc 75 $? "claude off → refused"
contains "$out" "PROFILE_OFF claude" "Claude switched off by its profile"
$ORCH profile use claude inherit >/dev/null
out=$(FAKE_CLAUDE=ok ORCH_PROFILES=claude=off $ORCH run claude "x"); expect_rc 75 $? "session choice ORCH_PROFILES=claude=off"
out=$(ORCH_PROFILES=claude=off $ORCH profile show 2>&1); contains "$out" "Claude *OFF (session)" "profile show names the session choice"
FAKE_CODEX=ok ORCH_LEAD_ENV=ANTHROPIC_AUTH_TOKEN ANTHROPIC_AUTH_TOKEN=lead-token $ORCH run codex "x" >/dev/null
contains "$(cat "$FAKE_ENV_LOG")" "lead=none" "workers never get the lead's token"
out=$(CLAUDECODE=1 $ORCH launch deepseek 2>&1); expect_rc 1 $? "launch refused inside a Claude Code session"
contains "$out" "from a terminal" "launch explains where to run it"
out=$($ORCH launch codex --dry-run 2>&1); expect_rc 1 $? "a provider without orch-launch cannot lead"
# the adapter names the key's variable in `secrets` instead of printing the key (code scanning: no clear-text secret)
out=$(DEEPSEEK_API_KEY=sk-launch-env-fake-key $PY "$(native "$PLUGIN/adapters/deepseek")" --launch-env 2>&1); rc=$?
expect_rc 0 $rc "the deepseek adapter prints its --launch-env JSON"
lacks "$out" "sk-launch-env-fake-key" "…without the key anywhere in it"
$PY - "$out" <<'EOF' && ok "…naming DEEPSEEK_API_KEY in secrets, not the token in set" || { bad "…secrets field"; echo "$out"; }
import json, sys
spec = json.loads(sys.argv[1])
assert spec["secrets"] == {"ANTHROPIC_AUTH_TOKEN": "DEEPSEEK_API_KEY"}, spec
assert "ANTHROPIC_AUTH_TOKEN" not in spec["set"], spec["set"]
EOF
# an adapter that names a variable its environment does not hold: refused, with the variable's name and no value
mkdir -p "$T/home/adapters"
cat > "$T/home/adapters/keylesslead" <<'EOF'
#!/usr/bin/env python3
# orch-launch: env
import json
print(json.dumps({"set": {"ANTHROPIC_BASE_URL": "https://keyless.invalid/anthropic"},
                  "secrets": {"ANTHROPIC_AUTH_TOKEN": "KEYLESSLEAD_KEY"}}))
EOF
out=$(env -u CLAUDECODE -u KEYLESSLEAD_KEY $ORCH launch keylesslead --dry-run 2>&1); rc=$?
expect_rc 1 $rc "an adapter whose secret variable is unset cannot launch"
contains "$out" "names KEYLESSLEAD_KEY for ANTHROPIC_AUTH_TOKEN, but it is not set" "…and the message names the variable"
# an unusable --launch-env output that quotes a secret is printed with the value masked
cat > "$T/home/adapters/nojsonlead" <<'EOF'
#!/usr/bin/env python3
# orch-launch: env
# orch-secrets: DEEPSEEK_API_KEY
import json, os
print(json.dumps("not a spec: " + os.environ.get("DEEPSEEK_API_KEY", "")))
EOF
out=$(env -u CLAUDECODE $ORCH launch nojsonlead --dry-run 2>&1); rc=$?
expect_rc 1 $rc "an unusable --launch-env output is reported"
contains "$out" "not a spec" "…with the adapter's output"
lacks "$out" "sk-from-file" "…and the secret in it is masked"
# an adapter written to the old contract (the token in `set`, no `secrets`) still launches
cat > "$T/home/adapters/oldlead" <<'EOF'
#!/usr/bin/env python3
# orch-launch: env
import json
print(json.dumps({"set": {"ANTHROPIC_BASE_URL": "https://oldlead.invalid/anthropic",
                          "ANTHROPIC_AUTH_TOKEN": "sk-old-contract-token"}, "unset": []}))
EOF
out=$(env -u CLAUDECODE FAKE_CLAUDE=ok $ORCH launch oldlead --no-claude </dev/null 2>&1); rc=$?
expect_rc 0 $rc "an adapter on the old contract still launches"
check 'e["ANTHROPIC_AUTH_TOKEN"] == "sk-old-contract-token" and e["ORCH_LEAD_ENV"] == "ANTHROPIC_AUTH_TOKEN,ANTHROPIC_BASE_URL"' "…with its token from set, listed in ORCH_LEAD_ENV"
rm -f "$T/home/adapters/keylesslead" "$T/home/adapters/nojsonlead" "$T/home/adapters/oldlead"   # later sections list adapters
out=$(ANTHROPIC_API_KEY=sk-ant-parent $ORCH launch deepseek --no-claude --use codex=alt --dry-run -- --resume 2>&1); rc=$?
expect_rc 0 $rc "launch --dry-run"
contains "$out" "Claude: off" "--no-claude: no Claude model in the session"
contains "$out" "Dropped for this session: ANTHROPIC_API_KEY" "your Anthropic key is not sent to DeepSeek"
contains "$out" "ANTHROPIC_AUTH_TOKEN=sk-f…" "DeepSeek key as the session's token"
grep -q "sk-from-file" <<<"$out" && bad "dry run printed the key" || ok "dry run masks the key"
contains "$out" "Command: .*--model deepseek-flash --resume" "claude arguments after --, default lead model Flash"
contains "$out" "ORCH_PROFILES=codex=alt,claude=off" "session-wide choices go to the session"
out=$(env -u CLAUDECODE FAKE_CLAUDE=ok ANTHROPIC_API_KEY=sk-ant-parent $ORCH launch deepseek --model deepseek-flash -- --resume \
      </dev/null 2>&1); rc=$?
expect_rc 0 $rc "launch starts claude with DeepSeek as the lead"
check 'e["ANTHROPIC_BASE_URL"] == "https://api.deepseek.com/anthropic" and e["ANTHROPIC_AUTH_TOKEN"] == "sk-from-file" and e["ANTHROPIC_API_KEY"] is None' "lead: DeepSeek endpoint and token, no Anthropic key"
check 'e["ANTHROPIC_MODEL"] == e["CLAUDE_CODE_SUBAGENT_MODEL"] == "deepseek-flash" and a == ["--model", "deepseek-flash", "--resume"]' "lead model for the main thread and the subagents"
check 'e["ANTHROPIC_DEFAULT_HAIKU_MODEL"] == "deepseek-flash" and e["CLAUDE_CONFIG_DIR"] == os.environ["CLAUDE_CONFIG_DIR"]' "background calls on DeepSeek; your config and plugins"
check 'e["ORCH_LEAD"] == "deepseek" and "ANTHROPIC_AUTH_TOKEN" in e["ORCH_LEAD_ENV"] and e["ORCH_WORKER"] is None' "lead marked, not a worker"
# Flash's args above are exactly ["--model", "deepseek-flash", "--resume"]: no no-vision note. Pro gets one.
out=$(env -u CLAUDECODE FAKE_CLAUDE=ok ANTHROPIC_API_KEY=sk-ant-parent $ORCH launch deepseek --model deepseek-v4-pro -- --resume \
      </dev/null 2>&1); rc=$?
expect_rc 0 $rc "launch with Pro as the lead model"
check 'a[:2] == ["--model", "deepseek-v4-pro"] and a[2] == "--append-system-prompt" and "[Unsupported Image]" in a[3] and a[-1] == "--resume"' "lead on Pro is told it cannot see images, and the operator's args still pass through"
$ORCH profile use deepseek off >/dev/null
out=$($ORCH launch deepseek --dry-run 2>&1); expect_rc 1 $? "no launch while the lead's profile is off"
$ORCH profile use deepseek inherit >/dev/null
rm -f "$ORCH_HOME/profiles.json"
# --window: the same launch in a new terminal, allowed inside a session. A fake terminal logs what it was given and
# runs it. The project's own profile picks the key, which the window reads for itself.
cat > "$T/fakebin/fake_term.py" <<'PYEOF'
import json, os, subprocess, sys
log = os.environ["FAKE_TERM_LOG"]
rec = {"args": sys.argv[1:], "cwd": os.getcwd(), "env": dict(os.environ)}
if os.environ.get("FAKE_TERM") == "broken":
    sys.exit(3)
p = subprocess.run(sys.argv[2:], stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
rec.update(rc=p.returncode, out=p.stdout.decode("utf-8", "replace"))
json.dump(rec, open(log + ".tmp", "w", encoding="utf-8"))
os.replace(log + ".tmp", log)
PYEOF
export FAKE_TERM_LOG; FAKE_TERM_LOG="$(native "$T/term.json")"
term() { rm -f "$T/term.json"; CLAUDECODE=1 CLAUDE_CODE_SESSION_ID=parent CLAUDE_CODE_MESSAGING_TOKEN=secret \
         ORCH_TERMINAL="$(native "$T/fakebin/fake_term.py") -e" $ORCH launch deepseek --window "$@" 2>&1; }
term_done() { local i; for i in $(seq 1 100); do [[ -f "$T/term.json" ]] && return 0; sleep 0.2; done; return 1; }
term_check() { $PY -c '
import json, os, sys
t = json.load(open(os.environ["FAKE_TERM_LOG"], encoding="utf-8")); a, e = t["args"], t["env"]
sys.exit(0 if eval(sys.argv[1]) else 1)' "$1" && ok "$2" || { bad "$2"; cut -c1-1500 "$T/term.json"; echo; }; }
cp "$T/home/secrets.env" "$T/secrets.before"
printf 'DEEPSEEK_API_KEY_WORK=sk-work-window\n' >> "$T/home/secrets.env"
$ORCH profile set deepseek work --key DEEPSEEK_API_KEY_WORK >/dev/null
$ORCH profile use deepseek work >/dev/null
out=$(FAKE_CLAUDE=ok term --no-claude -- --resume "a b"); rc=$?
expect_rc 0 $rc "launch --window inside a Claude Code session"
contains "$out" "Opened a terminal window in .*: DeepSeek@work leads there" "--window names the folder and the project's profile"
term_done && ok "the window ran its launch" || bad "the window never finished"
term_check 'a[0] == "-e" and a[3:] == ["launch", "deepseek", "--hold", "--no-claude", "--", "--resume", "a b"] and t["rc"] == 0' "the window runs the same launch with --hold"
term_check 'not [k for k in e if k.startswith(("CLAUDE_", "ORCH_LEAD")) and k not in ("CLAUDE_CONFIG_DIR", "CLAUDE_CODE_GIT_BASH_PATH") or k in ("CLAUDECODE", "TERM_PROGRAM")] and e["CLAUDE_CONFIG_DIR"]' "the session's own variables stay out of the window, your config dir goes in"
term_check '"sk-work-window" not in " ".join(a) and "sk-work-window" not in "".join(e.values())' "no key on the window's command line or in its environment"
check 'e["ANTHROPIC_AUTH_TOKEN"] == "sk-work-window" and e["ORCH_LEAD"] == "deepseek@work" and e["ORCH_PROFILES"] == "claude=off" and a[-2:] == ["--resume", "a b"]' "the lead in the window runs on the project's key"
contains "$out" "every model request of the new window's session goes to" "--window speaks of the new session, not of this one"
out=$(FAKE_CLAUDE=ok ORCH_LEAD=deepseek ORCH_LEAD_MODEL=deepseek-flash ORCH_LEAD_ENV=ANTHROPIC_AUTH_TOKEN,ANTHROPIC_BASE_URL \
      ANTHROPIC_AUTH_TOKEN=lead-token ANTHROPIC_BASE_URL=https://api.deepseek.com/anthropic term); expect_rc 0 $? "--window from a DeepSeek-led session"
term_done || bad "the window of a DeepSeek-led session never finished"
term_check 'not [k for k in e if k.startswith(("ANTHROPIC_", "ORCH_LEAD"))]' "a lead's endpoint, token and marks stay out of the window"
check 'e["ANTHROPIC_AUTH_TOKEN"] == "sk-work-window"' "…and the lead there still runs on the project's key"
out=$(FAKE_TERM=broken term); expect_rc 1 $? "a terminal that fails at once is reported"
contains "$out" "the terminal exited with code 3" "…with its exit code"
$ORCH profile use deepseek off >/dev/null
out=$(term); expect_rc 1 $? "--window refuses while DeepSeek is off for the project"
contains "$out" "PROFILE_OFF deepseek" "…with the reason in this session"
[[ -f "$T/term.json" ]] && bad "a refused launch opened a window" || ok "a refused launch opens no window"
out=$(env -u CLAUDECODE $ORCH launch deepseek --hold </dev/null 2>&1); expect_rc 1 $? "--hold keeps the launch's exit code"
contains "$out" "PROFILE_OFF deepseek" "--hold prints the reason"
contains "$out" "Press Enter to close this window" "--hold waits before the window closes"
rm -f "$ORCH_HOME/profiles.json"; mv "$T/secrets.before" "$T/home/secrets.env"
if ! command -v cygpath >/dev/null 2>&1 && [[ "$(uname)" != Darwin ]]; then      # WSL's terminal does not inherit the environment
  printf '#!/bin/sh\ntouch "$FAKE_TERM_LOG"\n' > "$T/fakebin/wt.exe"; chmod +x "$T/fakebin/wt.exe"
  rm -f "$T/term.json"
  out=$(CLAUDECODE=1 WSL_DISTRO_NAME=D DEEPSEEK_API_KEY=sk-shell-only $ORCH launch deepseek --window 2>&1); expect_rc 1 $? "WSL: a key set only in the shell is refused"
  contains "$out" "DEEPSEEK_API_KEY is set in this shell only" "…and the message says where to put it"
  lacks "$out" "sk-shell-only" "…without the key"
  [[ -f "$T/term.json" ]] && bad "WSL: a window opened without its key" || ok "WSL: no window without its key"
  rm -f "$T/fakebin/wt.exe"
  out=$(env -u DISPLAY -u WAYLAND_DISPLAY -u WSL_DISTRO_NAME CLAUDECODE=1 $ORCH launch deepseek --window --no-claude 2>&1); expect_rc 1 $? "no terminal to open"
  contains "$out" "outside any Claude Code session: cd .* && orch launch deepseek --no-claude" "…gives the command to run by hand"
  out=$(env -u DISPLAY -u WAYLAND_DISPLAY -u WSL_DISTRO_NAME $ORCH launch deepseek --window --dry-run 2>&1); expect_rc 0 $? "--window --dry-run without a terminal"
  contains "$out" "Window: none" "…says there is none"
fi
out=$(ORCH_WORKER=x term); expect_rc 1 $? "an executor opens no lead window"
$PY - "$PLUGIN/bin/orch" <<'PYEOF' && ok "terminals of WSL, macOS and Linux: quoting, ORCH_TERMINAL, none at all" || bad "window_command"
import importlib.machinery, importlib.util, os, re, shlex, sys
from unittest import mock
sys.dont_write_bytecode = True
loader = importlib.machinery.SourceFileLoader("orch_window", sys.argv[1])
m = importlib.util.module_from_spec(importlib.util.spec_from_loader(loader.name, loader)); loader.exec_module(m)
args = ["/usr/bin/python3", "/plug in/orch", "launch", "deepseek", "--hold", "--", "say \"hi\"; it's \\ ok"]
base = {"PATH": "/a dir:/c", "ORCH_HOME": "/h", "DEEPSEEK_API_KEY": "sk-never", "ANTHROPIC_AUTH_TOKEN": "sk-never",
        "ORCH_X_TOKEN": "sk-never", "ORCH_LEAD": "deepseek", "ORCH_DEEPSEEK_BASE_URL": "https://h/x"}
plain = ["env", "PATH=/a dir:/c", "ORCH_DEEPSEEK_BASE_URL=https://h/x", "ORCH_HOME=/h"] + args

def command(platform, found, **env):
    with mock.patch.dict(os.environ, dict(base, **env), clear=True), mock.patch.object(m, "IS_WINDOWS", platform == "win32"), \
            mock.patch.object(sys, "platform", platform), \
            mock.patch("shutil.which", lambda name, *a, **k: "/bin/" + name if name in found else None):
        return m.window_command(args, "/my proj")

cmd, _, inherits = command("linux", ("wt.exe",), WSL_DISTRO_NAME="D")
assert not inherits
assert cmd[:8] == ["/bin/wt.exe", "-w", "new", "wsl.exe", "-d", "D", "--cd", "/my proj"], cmd
assert [x.replace("\\;", ";") for x in cmd[9:]] == plain and not [x for x in cmd if ";" in x.replace("\\;", "")], cmd
cmd, _, inherits = command("darwin", ("osascript",))
assert not inherits
script = re.sub(r"\\(.)", r"\1", cmd[2].split('do script "', 1)[1][:-1])      # as AppleScript reads the string
assert shlex.split(script) == ["cd", "/my proj", "&&"] + plain, script
cmd, _, inherits = command("linux", ("x-terminal-emulator",), DISPLAY=":0")
assert inherits
assert cmd == ["x-terminal-emulator", "-e"] + plain, cmd
assert command("linux", ("x-terminal-emulator",)) is None            # no display
cmd, _, _ = command("linux", (), ORCH_TERMINAL="kitty --title 'my lead' --")
assert cmd == ["kitty", "--title", "my lead", "--"] + args, cmd
cmd, options, _ = command("win32", ())
assert cmd == args and options == {"creationflags": 0x10}, (cmd, options)
PYEOF
out=$(ORCH_LEAD=deepseek ORCH_LEAD_MODEL=deepseek-v4-pro ORCH_PROFILES=claude=off $ORCH status)
contains "$(flat "$out")" "Lead: DeepSeek · DeepSeek V4 Pro .*Claude off" "status tells a non-Claude lead who it is"
out=$(echo '{}' | ORCH_LEAD=deepseek ORCH_LEAD_MODEL=deepseek-v4-pro $ORCH hook session-start)
contains "$out" "orch guide lead" "session-start points a non-Claude lead to its guide"
out=$($ORCH guide lead); contains "$out" "orch run claude" "orch guide lead"

