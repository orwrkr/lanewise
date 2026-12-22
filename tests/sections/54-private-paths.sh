echo "── private paths: files Claude and cloud executors cannot read"
# Its own personal folder and project: nothing an earlier section left (profiles, limits, keys) decides what happens
# here. The guard is run through `orch hook private-guard` with the PreToolUse JSON on stdin; the executors are the
# fake codex and the fake claude of lib.sh.
PP_SAVED_HOME="$ORCH_HOME"
PPH="$T/pp-home"; mkdir -p "$PPH" || die "cannot create the private-paths home"
export ORCH_HOME; ORCH_HOME="$(native "$PPH")"
PP="$T/pp"; PPN="$(native "$PP")"; PP2="$T/pp2"; PP2N="$(native "$PP2")"; OTHER="$T/pp-other"; OTHERN="$(native "$OTHER")"
mkdir -p "$PP/secret/deep" "$PP/pub" "$PP/sub" "$PP2" "$OTHER" || die "cannot create the private-paths project"
cd "$PP" || die "cannot enter the private-paths project"
git init -q && git config user.email t@t && git config user.name t || die "cannot create the private-paths repository"
echo "PRIVATE-CONTENT-MARKER" > secret/a.txt
echo "PRIVATE-CONTENT-MARKER deep" > secret/deep/b.txt
echo "PRIVATE-CONTENT-MARKER notes" > notes.private
echo "public" > pub/c.txt
echo "# keep" > keep.md
echo "other" > "$OTHER/secret.txt"
git add pub keep.md && git commit -qm init || die "cannot commit in the private-paths repository"
mkdir -p "$T/claude-cfg"
printf '# keys\nexport DEEPSEEK_API_KEY="sk-private-test"\n' > "$PPH/secrets.env"

# the PreToolUse input for a tool: guard TOOL KEY=VALUE…  (cwd: $GCWD, default the project)
cat > "$T/pp-in.py" <<'EOF'
import json, os, sys
tool, cwd, *pairs = sys.argv[1:]
doc = {"hook_event_name": "PreToolUse", "session_id": "s", "tool_name": tool, "cwd": cwd,
       "tool_input": dict(p.split("=", 1) for p in pairs)}
doc.update(json.loads(os.environ.get("GIN_EXTRA") or "{}"))
print(json.dumps(doc))
EOF
guard() { local tool=$1; shift; $PY "$(native "$T/pp-in.py")" "$tool" "${GCWD:-$PPN}" "$@" | $ORCH hook private-guard; }
gdeny() { local name=$1 o; shift; o=$(guard "$@"); [[ $o == *'"permissionDecision": "deny"'* ]] && ok "$name" || { bad "$name"; echo "$o"; }; }
gallow() { local name=$1 o; shift; o=$(guard "$@"); [[ -z $o ]] && ok "$name" || { bad "$name"; echo "$o"; }; }
bdeny() { gdeny "Bash denied: $1" Bash "command=$1"; }
ballow() { gallow "Bash allowed: $1" Bash "command=$1"; }
before_log() { if [[ -f $FAKE_LOG ]]; then wc -l < "$FAKE_LOG" | tr -d ' '; else echo 0; fi; }

# ── the list: add, list, check, remove ────────────────────────────────────────────────────────────────────────────
out=$($ORCH private list); contains "$out" "No private paths" "list: nothing private yet"
[[ ! -e "$PPH/private_paths.json" ]] && ok "no list file until a rule is added" || bad "list file created by list"
printf 'offer body' | $ORCH handoff offer --title "pp pool task" >/dev/null; PP_OFFER=$($ORCH handoff list | grep -o 'AG-[0-9]*' | head -1)
out=$($ORCH private add 'secret/**' '*.private'); expect_rc 0 $? "add two globs"
contains "$out" "Added to" "add says what it did"
contains "$out" "3 existing files match" "add counts the files that match now"
out=$($ORCH private add 'secret/**'); contains "$out" "Already listed: secret/\*\*" "adding a glob twice is noted"
out=$($ORCH private list); contains "$out" "secret/\*\*" "list shows the globs"
contains "$out" "3 files match here now" "list counts the matching files"
out=$($ORCH private list --json)
$PY -c 'import json, sys
d = json.loads(sys.argv[1])
assert d["version"] == 1 and d["files"] == 3 and list(d["paths"].values()) == [["secret/**", "*.private"]], d' "$out" \
  && ok "list --json" || { bad "list --json"; echo "$out"; }
[[ "$(cat "$PPH/private_paths.json")" == *'"version": 1'* ]] && ok "the list is written as version 1" || bad "list file"
ls "$PPH" | grep -q 'tmp$' && bad "a temporary file was left" || ok "the list is written atomically (no temporary file left)"

$ORCH private check secret/a.txt >/dev/null; expect_rc 1 $? "check: a file under a directory glob is private (exit 1)"
$ORCH private check pub/c.txt keep.md >/dev/null; expect_rc 0 $? "check: public files (exit 0)"
$ORCH private check notes.private >/dev/null; expect_rc 1 $? "check: a name glob"
$ORCH private check ./pub/../secret/a.txt >/dev/null; expect_rc 1 $? "check: .. is collapsed"
$ORCH private check secret secret/deep secret/new/not-yet.txt >/dev/null; expect_rc 1 $? "check: a glob that names a directory covers it and all below, existing or not"
$ORCH private check pub/notes.private >/dev/null; expect_rc 0 $? "check: *.private is not a match at any depth"
out=$($ORCH private check secret/a.txt pub/c.txt); contains "$out" "private: secret/a.txt (rule 'secret/\*\*'" "check names the rule"
contains "$out" "not private: pub/c.txt" "check says which are not private"
$ORCH private check "$PPN/secret/a.txt" >/dev/null; expect_rc 1 $? "check: an absolute path"
(cd "$PP/sub" && $ORCH private check ../secret/a.txt >/dev/null); expect_rc 1 $? "check: from another directory of the project"

# case: where the file system ignores it, so does the match
if command -v cygpath >/dev/null 2>&1; then
  $ORCH private check SECRET/A.TXT >/dev/null; expect_rc 1 $? "check: case-insensitive on Windows"
elif [[ "$(uname -s)" == Linux && "$T" != /mnt/* ]]; then
  $ORCH private check SECRET/A.TXT >/dev/null; expect_rc 0 $? "check: case-sensitive on Linux"
fi
# a symlink to a private file is private, and so is a path through a link to a private directory
if ln -s secret/a.txt "$PP/link.txt" 2>/dev/null && [[ -L "$PP/link.txt" ]]; then
  ln -s secret "$PP/sec-link"
  $ORCH private check link.txt sec-link/a.txt >/dev/null; expect_rc 1 $? "check: a symlink to a private file, a path through a link to a private directory"
  gdeny "Read through a symlink to a private file" Read "file_path=$PPN/link.txt"
  rm -f "$PP/link.txt" "$PP/sec-link"
else
  ok "symlinks are not available here: the symlink checks are skipped"
fi

# other glob forms: ** at any depth, ? and [...]
$ORCH private add '**/*.key' 'lo?[0-9].dat' >/dev/null
mkdir -p "$PP/pub/x" && : > "$PP/deep.key" && : > "$PP/pub/x/y.key" && : > "$PP/pub/keys.txt" && : > "$PP/log1.dat" && : > "$PP/logs.dat" && : > "$PP/log12.dat"
$ORCH private check deep.key pub/x/y.key >/dev/null; expect_rc 1 $? "check: **/*.key at the top and at depth"
$ORCH private check pub/keys.txt >/dev/null; expect_rc 0 $? "check: **/*.key is not any .txt"
$ORCH private check log1.dat >/dev/null; expect_rc 1 $? "check: ? and [0-9]"
$ORCH private check logs.dat log12.dat >/dev/null; expect_rc 0 $? "check: ? and [0-9] match one character each"
$ORCH private remove '**/*.key' 'lo?[0-9].dat' >/dev/null; rm -f deep.key pub/x/y.key pub/keys.txt log1.dat logs.dat log12.dat; rmdir pub/x

# a glob that would cover the whole directory
for g in '**' '*' '.' '**/*'; do
  $ORCH private add "$g" >/dev/null 2>&1; expect_rc 2 $? "add '$g' (the whole directory) is refused"
done
out=$($ORCH private add '**' 2>&1); contains "$out" "would cover the whole directory" "…and says why"
$ORCH private check pub/c.txt >/dev/null; expect_rc 0 $? "…and nothing was added"
$ORCH private add '**' --force >/dev/null; expect_rc 0 $? "add '**' --force"
$ORCH private check pub/c.txt >/dev/null; expect_rc 1 $? "…the whole directory is private"
$ORCH private remove '**' >/dev/null; expect_rc 0 $? "remove it again"
$ORCH private add /etc/hosts >/dev/null 2>&1; expect_rc 2 $? "an absolute glob is refused"
$ORCH private add '../x' >/dev/null 2>&1; expect_rc 2 $? "a glob that leaves its directory is refused"

# --path: another directory has its own globs, and the list shows what applies where
$ORCH private add --path "$PP2N" '*.dat' >/dev/null; expect_rc 0 $? "add --path"
: > "$PP2/a.dat"
$ORCH private check "$PP2N/a.dat" >/dev/null; expect_rc 1 $? "check: a directory with its own globs"
$ORCH private check a.dat >/dev/null; expect_rc 0 $? "…a rule of another directory does not apply here"
out=$($ORCH private list); lacks "$out" "/pp2" "list: only the rules that apply to this project"
out=$($ORCH private list --all); contains "$out" "/pp2" "list --all: every directory"
contains "$out" "secret/\*\*" "…and this project's"
out=$($ORCH private list --path "$PP2N"); contains "$out" "\*.dat" "list --path"
lacks "$out" "secret/" "…shows that directory's rules only"
out=$($ORCH private remove --path "$PP2N" '*.dat'); expect_rc 0 $? "remove --path"
out=$($ORCH private remove --path "$PP2N" '*.dat'); expect_rc 1 $? "removing a glob that is not listed is exit 1"
contains "$out" "Not listed" "…and says so"
$ORCH private list --all --json | $PY -c 'import json, sys; d = json.load(sys.stdin); assert list(d["paths"].values()) == [["secret/**", "*.private"]], d' \
  && ok "the directory with no globs left is dropped from the list" || bad "an empty directory stays in the list"

# ── the PreToolUse guard ────────────────────────────────────────────────────────────────────────────────────────────
out=$(guard Read "file_path=$PPN/secret/a.txt")
$PY -c 'import json, sys
d = json.loads(sys.argv[1]); h = d["hookSpecificOutput"]
assert list(d) == ["hookSpecificOutput"] and h["hookEventName"] == "PreToolUse" and h["permissionDecision"] == "deny", d
assert "secret/**" in h["permissionDecisionReason"] and "orch run local --private" in h["permissionDecisionReason"], h
assert "PRIVATE-CONTENT-MARKER" not in sys.argv[1], "content in the reason"' "$out" \
  && ok "the denial: PreToolUse deny with a reason that names the rule and no content" || { bad "deny shape"; echo "$out"; }
guard Read "file_path=$PPN/secret/a.txt" >/dev/null; expect_rc 0 $? "a denial exits 0 (the JSON decides)"
$PY -c 'import json
h = json.load(open("'"$(native "$PLUGIN/hooks/hooks.json")"'", encoding="utf-8"))["hooks"]["PreToolUse"]
g = [e for e in h if any("private-guard" in x["command"] for x in e["hooks"])]
assert len(g) == 1 and len(h) == 2, h
tools = set(g[0]["matcher"].split("|"))
assert {"Read", "Edit", "Write", "MultiEdit", "NotebookEdit", "NotebookRead", "Grep", "Glob", "Bash", "LS"} <= tools, tools
x = g[0]["hooks"][0]
assert x["timeout"] == 30 and x["command"].endswith("run.sh\" private-guard") and x["onFailure"] == "block", x' \
  && ok "hooks.json: a second PreToolUse entry for the file and shell tools, 30 s, blocking on failure" || bad "hooks.json entry"

gdeny "Read of a private file" Read "file_path=$PPN/secret/a.txt"
gallow "Read of a public file" Read "file_path=$PPN/pub/c.txt"
gdeny "Read of a private name glob" Read "file_path=$PPN/notes.private"
gdeny "Read with a relative path" Read "file_path=secret/a.txt"
gdeny "Read through .." Read "file_path=$PPN/pub/../secret/a.txt"
gdeny "Edit of a private file" Edit "file_path=$PPN/secret/a.txt" old_string=a new_string=b
gallow "Edit of a public file" Edit "file_path=$PPN/pub/c.txt" old_string=a new_string=b
gdeny "Write of a new file in a private directory" Write "file_path=$PPN/secret/new.txt" content=x
gallow "Write of a new public file" Write "file_path=$PPN/pub/new.txt" content=x
gdeny "MultiEdit of a private file" MultiEdit "file_path=$PPN/secret/a.txt"
gdeny "NotebookEdit of a private notebook" NotebookEdit "notebook_path=$PPN/secret/n.ipynb" new_source=x
gallow "NotebookEdit of a public notebook" NotebookEdit "notebook_path=$PPN/pub/n.ipynb" new_source=x
gdeny "NotebookRead of a private notebook" NotebookRead "notebook_path=$PPN/notes.private"
gallow "a tool the guard does not cover" WebFetch url=https://example.invalid prompt=x
gallow "a Read with no path" Read offset=1
GIN_EXTRA='{"agent_id":"sub-1","agent_type":"Explore"}' guard Read "file_path=$PPN/secret/a.txt" | grep -q '"deny"' \
  && ok "a subagent's call (agent_id in the input) is denied like the session's" || bad "subagent input"
GCWD="$OTHERN" gdeny "a relative path is read from the call's own cwd" Read "file_path=$PPN/secret/a.txt"
GCWD="$PPN/pub" gdeny "…from a directory of the project" Read "file_path=../secret/a.txt"
GCWD="$OTHERN" gallow "…a same-named file elsewhere is not private" Read "file_path=secret.txt"

# Grep: the searched path, and what a search over a tree could reach
gdeny "Grep over a private file" Grep pattern=x "path=$PPN/secret/a.txt"
gdeny "Grep over a private directory" Grep pattern=x "path=$PPN/secret"
gdeny "Grep from the project folder (no path: cwd), the tree holds private files" Grep pattern=x
gdeny "Grep over the project with a glob that could reach them" Grep pattern=x "path=$PPN" "glob=*.txt"
gdeny "Grep over the project with a name glob that reaches a private name" Grep pattern=x "glob=*.private"
gdeny "Grep with a brace glob that includes one" Grep pattern=x "glob=*.{md,txt}"
gallow "Grep with a glob that excludes every private file" Grep pattern=x "glob=*.md"
gallow "Grep with a type that excludes every private file" Grep pattern=x type=md
gdeny "Grep with a type that includes one" Grep pattern=x type=txt
gdeny "Grep with a type it does not know" Grep pattern=x type=zzz
gallow "Grep over a directory with nothing private in it" Grep pattern=x "path=$PPN/pub"
gallow "Grep over an unrelated directory" Grep pattern=x "path=$OTHERN"
GCWD="$OTHERN" gallow "Grep with no path from an unrelated directory" Grep pattern=x
gallow "Glob names only: allowed" Glob "pattern=secret/**" "path=$PPN"
gallow "LS names only: allowed" LS "path=$PPN/secret"

# Bash and PowerShell: the text of the command, best effort
bdeny "cat secret/a.txt"
bdeny "cat ./sub/../secret/a.txt"
bdeny "cat notes.private"
bdeny "echo notes.private > /dev/null"           # a mere mention is denied: the command is not run, only read
bdeny "cat pub/c.txt secret/a.txt"
bdeny "cat \"secret/a.txt\""
bdeny "cat 'secret/a.txt'"
bdeny "bash -c 'cat secret/a.txt'"
bdeny "cat \$(echo secret/a.txt)"
bdeny "FILE=secret/a.txt; cat \$FILE"
bdeny "tool --input=secret/a.txt"
bdeny "git show HEAD:notes.private"
bdeny "cat sec*/a.txt"
bdeny "cat *.private"
bdeny "cat *"                                    # the wildcard expands to a private name
bdeny "cd secret && ls"
bdeny "cat $PPN/secret/a.txt"
bdeny "grep -r x ."
bdeny "grep -rn x"
bdeny "rg x"
bdeny "git grep x"
bdeny "find . -name x"
bdeny "tar cf out.tar ."
bdeny "cp -r . /tmp/copy"
bdeny "rsync -a . /tmp/copy"
bdeny "zip -r out.zip ."
bdeny "ag x ."
bdeny "sudo grep -R x ."
ballow "ls"
ballow "git status"
ballow "echo hello"
ballow "cat pub/c.txt"
ballow "cat keep.md"
ballow "grep -r x pub"
ballow "grep x pub/c.txt"
ballow "find pub -name c.txt"
ballow "cp -r pub /tmp/copy"
ballow "cd sub && cat ../pub/c.txt"
# the local lane is the way to process private files: its --private --input values are not read as paths
ballow "orch run local --private --mode analysis --input secret/a.txt \"Summarize\""
ballow "orch run local --model small --private --input secret/a.txt --input 'secret/deep/*' --task t \"x\""
ballow "orch run local --private --input=secret/a.txt \"x\""
ballow "$PLUGIN/bin/orch run local --private --input secret/a.txt \"x\""
ballow "orch.cmd run local --private --input secret/a.txt \"x\""
ballow "orch private check secret/a.txt notes.private"
bdeny "orch run local --input secret/a.txt \"x\""                  # without --private the run is refused anyway
bdeny "orch run local --private --input pub/c.txt secret/a.txt"     # only the values of --input
bdeny "orch run local --private --prompt-file secret/a.txt"
bdeny "orch run codex --input secret/a.txt \"x\""
bdeny "orch run local --private --input pub/c.txt && cat secret/a.txt"
# the list itself is changed by the operator's commands, not by editing the file
gdeny "Write to the list file" Write "file_path=$ORCH_HOME/private_paths.json" content='{}'
gdeny "Edit of the list file" Edit "file_path=$ORCH_HOME/private_paths.json" old_string=a new_string=b
gallow "Read of the list file (it holds globs, not content)" Read "file_path=$ORCH_HOME/private_paths.json"
bdeny "echo '{}' > $ORCH_HOME/private_paths.json"
bdeny "rm private_paths.json"
ballow "orch private list"
GCWD="$OTHERN" gallow "Bash: a command in another directory" Bash "command=cat secret.txt"
GCWD="$OTHERN" gallow "Bash: grep -r in another directory" Bash "command=grep -r x ."
gallow "Bash: cd to another directory, then search there" Bash "command=cd $OTHERN && grep -r x ."
gallow "Bash: cd to another directory, then read a same-named file" Bash "command=cd $OTHERN && cat secret.txt"
gdeny "PowerShell: Get-Content of a private file" PowerShell "command=Get-Content secret/a.txt"
gdeny "PowerShell: a recursive search from the project" PowerShell "command=Get-ChildItem -Recurse | Select-String x"
gallow "PowerShell: a command with no path" PowerShell "command=Get-Date"

# an executor does not change the list
out=$(ORCH_WORKER=dee-1 $ORCH private add 'x/**' 2>&1); expect_rc 1 $? "an executor (ORCH_WORKER) cannot add a private glob"
out=$(ORCH_WORKER=dee-1 $ORCH private remove 'secret/**' 2>&1); expect_rc 1 $? "…nor remove one"
$ORCH private check secret/a.txt >/dev/null; expect_rc 1 $? "…the list is as it was"
ORCH_WORKER=dee-1 $ORCH private list >/dev/null; expect_rc 0 $? "…but it may read it"

# a worktree of the project: the same relative paths are private, tracked or not
$ORCH worktree add w1 >/dev/null; expect_rc 0 $? "worktree add"
W1="$T/pp.wt/w1"; W1N="$(native "$W1")"
[[ -d "$W1/pub" && ! -e "$W1/secret" ]] && ok "the worktree holds the tracked files only" || bad "worktree contents"
mkdir -p "$W1/secret" && echo "PRIVATE-CONTENT-MARKER" > "$W1/secret/a.txt"
$ORCH private check "$W1N/secret/a.txt" >/dev/null; expect_rc 1 $? "check: the main tree's rules apply to its worktree's files"
GCWD="$W1N" gdeny "Read in a worktree" Read "file_path=$W1N/secret/a.txt"
GCWD="$W1N" gallow "Read of a public file in a worktree" Read "file_path=$W1N/pub/c.txt"
GCWD="$W1N" gdeny "Grep over a worktree that holds a private file" Grep pattern=x
rm -rf "$W1/secret"

# ── fail closed ───────────────────────────────────────────────────────────────────────────────────────────────────
cp "$PPH/private_paths.json" "$T/pp-list.json"
printf '{ not json' > "$PPH/private_paths.json"
out=$(guard Read "file_path=$PPN/pub/c.txt")
[[ $out == *deny* && $out == *"cannot be read: orch private list"* ]] && ok "an unreadable list: Read of any path denied, naming orch private list" || { bad "malformed list"; echo "$out"; }
gdeny "…also Bash" Bash "command=echo hello"
gdeny "…also Glob" Glob "pattern=*" "path=$PPN"
gallow "…but not a tool the guard does not cover" WebFetch url=x
$ORCH private list >/dev/null 2>&1; expect_rc 2 $? "list says so (exit 2)"
$ORCH private check pub/c.txt >/dev/null 2>&1; expect_rc 2 $? "check says so (exit 2)"
out=$($ORCH private add 'x/**' 2>&1); expect_rc 1 $? "add does not overwrite a list it cannot read"
[[ "$(cat "$PPH/private_paths.json")" == '{ not json' ]] && ok "…the file is as it was" || bad "add rewrote a broken list"
out=$($ORCH status); contains "$out" "Private paths: the list cannot be read" "status says the list cannot be read"
printf '{"version": 2, "paths": {}}' > "$PPH/private_paths.json"
gdeny "an unknown version is not read as an empty list" Read "file_path=$PPN/pub/c.txt"
printf '{"version": 1, "paths": {"%s": ["../x"]}}' "$PPN" > "$PPH/private_paths.json"
gdeny "a glob that cannot be right is not skipped" Read "file_path=$PPN/pub/c.txt"
printf '{"version": 1, "paths": []}' > "$PPH/private_paths.json"
gdeny "paths of the wrong type" Read "file_path=$PPN/pub/c.txt"
rm -f "$PPH/private_paths.json"; mkdir "$PPH/private_paths.json"
gdeny "a list that is a directory (unreadable)" Read "file_path=$PPN/pub/c.txt"
rmdir "$PPH/private_paths.json"; cp "$T/pp-list.json" "$PPH/private_paths.json"
out=$(echo 'not json' | $ORCH hook private-guard); [[ $out == *'"deny"'* ]] && ok "input that is not JSON: denied while the list exists" || bad "garbage input"
out=$(echo '[]' | $ORCH hook private-guard); [[ $out == *'"deny"'* ]] && ok "input that is not an object: denied" || bad "array input"
[[ -z "$(guard Read "file_path=$PPN/pub/c.txt")" ]] && ok "the restored list works again" || bad "list not restored"
{ err=$(guard Read "file_path=$PPN/secret/a.txt" 2>&1 >/dev/null); } 2>/dev/null
[[ -z "$err" ]] && ok "no output on stderr" || bad "stderr: $err"

# ── ORCH_WORKER: a Claude-based executor is guarded the same way ──────────────────────────────────────────────────────
ORCH_WORKER=dee-1 guard Read "file_path=$PPN/secret/a.txt" | grep -q '"deny"' && ok "with ORCH_WORKER set the guard still denies" || bad "worker not guarded"
[[ -z "$(ORCH_WORKER=dee-1 guard Read "file_path=$PPN/pub/c.txt")" ]] && ok "…and allows the rest" || bad "worker public read"
out=$(echo '{}' | ORCH_WORKER=dee-1 $ORCH hook session-start); [[ -z "$out" ]] && ok "…while its other hooks stay silent" || bad "worker session-start: $out"

# ── the launcher: no Python without a list, a denial without Python ──────────────────────────────────────────────────
PB="$T/pp-bin"; PT="$T/pp-tools"; PPLOG="$T/pp-py.log"; mkdir -p "$PB" "$PT"; : > "$PPLOG"
realpy=$($PY -c 'import sys; print(sys.executable.replace("\\", "/"))')
for name in python3 python py; do
  printf '#!/bin/sh\necho started >> "%s"\nexec "%s" "$@"\n' "$(native "$PPLOG")" "$realpy" > "$PB/$name"; chmod +x "$PB/$name"
done
for tool in dirname mkdir mv rm; do
  printf '#!/bin/sh\nexec "%s" "$@"\n' "$(command -v "$tool")" > "$PB/$tool"; cp "$PB/$tool" "$PT/$tool"; chmod +x "$PB/$tool" "$PT/$tool"
done
READ_PRIVATE="$($PY "$(native "$T/pp-in.py")" Read "$PPN" "file_path=$PPN/secret/a.txt")"
HNO="$T/pp-home-none"; mkdir -p "$HNO"; HYES="$T/pp-home-list"; mkdir -p "$HYES"; cp "$PPH/private_paths.json" "$HYES/"
out=$(echo "$READ_PRIVATE" | ORCH_HOME="$(native "$HNO")" PATH="$PB" /bin/sh "$PLUGIN/hooks/run.sh" private-guard); rc=$?
[[ $rc -eq 0 && -z "$out" && ! -s "$PPLOG" ]] && ok "run.sh private-guard: no list file → exit 0 before any Python starts" || bad "fast path: rc=$rc out=$out log=$(cat "$PPLOG")"
[[ -z "$(ls -A "$HNO")" ]] && ok "…and it writes nothing" || bad "fast path wrote: $(ls -A "$HNO")"
out=$(echo "$READ_PRIVATE" | ORCH_HOME="$(native "$HYES")" PATH="$PB" /bin/sh "$PLUGIN/hooks/run.sh" private-guard); rc=$?
[[ $rc -eq 0 && $out == *'"deny"'* && -s "$PPLOG" ]] && ok "run.sh private-guard: with a list it starts Python and denies" || bad "launcher with a list: rc=$rc out=$out"
rm -f "$HYES"/.hook-python-*
out=$(echo "$READ_PRIVATE" | ORCH_HOME="$(native "$HYES")" PATH="$PT" /bin/sh "$PLUGIN/hooks/run.sh" private-guard); rc=$?
[[ $rc -eq 0 && $out == *'"deny"'* && $out == *"no Python"* ]] && ok "run.sh private-guard: a list and no Python → a denial, not silence" || bad "no python: rc=$rc out=$out"
out=$(echo '{}' | ORCH_HOME="$(native "$HYES")" PATH="$PT" /bin/sh "$PLUGIN/hooks/run.sh" stop); rc=$?
[[ $rc -eq 0 && -z "$out" ]] && ok "…every other hook stays silent without Python" || bad "other hook without python: rc=$rc out=$out"
: > "$PPLOG"
out=$(echo "$READ_PRIVATE" | ORCH_WORKER=dee-1 ORCH_HOME="$(native "$HYES")" PATH="$PB" /bin/sh "$PLUGIN/hooks/run.sh" private-guard)
[[ $out == *'"deny"'* ]] && ok "run.sh private-guard: also inside a worker" || bad "launcher in a worker: $out"
out=$(echo '{}' | ORCH_WORKER=dee-1 ORCH_HOME="$(native "$HYES")" PATH="$PB" /bin/sh "$PLUGIN/hooks/run.sh" session-start)
[[ -z "$out" ]] && ok "…and no other event in a worker" || bad "launcher other event in a worker: $out"

# ── orch run: a cloud executor does not start where private paths are ──────────────────────────────────────────────────
n=$(before_log)
out=$(FAKE_CODEX=ok $ORCH run codex "x" 2>&1); expect_rc 2 $? "run codex in a folder that holds private paths → refused"
contains "$out" "the working directory holds private paths (orch private list): run in a worktree that does not contain them (orch worktree add" "…with the way out"
contains "$out" "untracked and ignored files are not copied), or use orch run local --private" "…and the local lane"
[[ "$(before_log)" == "$n" ]] && ok "…the executor was never started" || bad "codex was started"
out=$(FAKE_CLAUDE=ok $ORCH run deepseek "x" 2>&1); expect_rc 2 $? "run deepseek → refused"
out=$(FAKE_CLAUDE=ok $ORCH run claude "x" 2>&1); expect_rc 2 $? "run claude → refused"
out=$(FAKE_CLAUDE=ok $ORCH run claude-sdk "x" 2>&1); expect_rc 2 $? "run claude-sdk → refused"
out=$(FAKE_CODEX=ok $ORCH run codex --cd "$PPN/secret" "x" 2>&1); expect_rc 2 $? "…also from inside a private directory"
out=$(FAKE_CODEX=ok $ORCH run codex --cd "$PPN/pub" "x" 2>&1); expect_rc 0 $? "…but a subfolder that holds none is fine"
out=$(FAKE_CODEX=ok $ORCH run codex --cd "$W1N" "in a worktree"); expect_rc 0 $? "run codex in a worktree without them → allowed"
contains "$out" "in a worktree" "…and it ran"
out=$(FAKE_CLAUDE=ok $ORCH run deepseek --cd "$W1N" "in a worktree"); expect_rc 0 $? "run deepseek in a worktree without them → allowed"
out=$(FAKE_CLAUDE=ok $ORCH run claude --cd "$W1N" --model sonnet "in a worktree"); expect_rc 0 $? "run claude in a worktree without them → allowed"
mkdir -p "$W1/secret" && echo "PRIVATE-CONTENT-MARKER" > "$W1/secret/a.txt"
out=$(FAKE_CODEX=ok $ORCH run codex --cd "$W1N" "x" 2>&1); expect_rc 2 $? "…a private path inside the worktree: refused again"
rm -rf "$W1/secret"
out=$(FAKE_CODEX=ok $ORCH run codex --cd "$OTHERN" "elsewhere"); expect_rc 0 $? "run in a folder outside every listed directory → allowed"
# a private path that git tracks is in the worktree too
$ORCH private add 'tracked/**' >/dev/null
mkdir -p tracked && echo "PRIVATE-CONTENT-MARKER" > tracked/t.txt && git add tracked && git commit -qm tracked
$ORCH worktree add w2 >/dev/null; W2="$T/pp.wt/w2"; W2N="$(native "$W2")"
[[ -f "$W2/tracked/t.txt" ]] && ok "a tracked private file is in the worktree" || bad "tracked file missing from the worktree"
out=$(FAKE_CODEX=ok $ORCH run codex --cd "$W2N" "x" 2>&1); expect_rc 2 $? "…so the refusal stands there"
contains "$out" "tracks is in the worktree too" "…and says why"
$ORCH private check "$W2N/tracked/t.txt" >/dev/null; expect_rc 1 $? "…and the files of that worktree are private"

# local runs: private input needs --private
out=$(FAKE_CODEX=ok $ORCH run local --input secret/a.txt "x" 2>&1); expect_rc 2 $? "run local --input of a private file without --private → refused"
contains "$out" "private input needs --private" "…and says so"
out=$($ORCH run local --input 'secret/*' "x" 2>&1); expect_rc 2 $? "…a glob that reaches one too"
out=$($ORCH run local --private --mode analysis --input secret/a.txt "x" 2>&1); rc=$?
[[ $rc -ne 2 && $out != *"private input"* && $out != *"holds private paths"* ]] && ok "run local --private --input of a private file → not refused by the guard (rc=$rc)" || bad "local --private refused: rc=$rc $out"
out=$($ORCH run local --input pub/c.txt "x" 2>&1)
[[ $out != *"private input"* ]] && ok "run local --input of a public file → not refused by the guard" || bad "public input refused: $out"
out=$($ORCH run local "no input" 2>&1)
[[ $out != *"holds private paths"* ]] && ok "run local does not look at its working directory" || bad "local refused by its directory: $out"

# the manual lane
out=$(printf 'task' | $ORCH handoff new --title "read-only in a folder with private paths" 2>&1); expect_rc 2 $? "handoff new (read-only) in a folder that holds private paths → refused"
contains "$out" "the folder the manual agent would work in" "…names the folder"
out=$(printf 'task' | $ORCH handoff offer --title "offer" 2>&1); expect_rc 2 $? "handoff offer → refused"
out=$(printf 'task' | $ORCH handoff new --title "write" --write 2>&1); expect_rc 2 $? "handoff new --write while a private file is tracked (the worktree would hold it) → refused"
out=$($ORCH handoff take "$PP_OFFER" 2>&1); expect_rc 2 $? "handoff take of a task offered earlier → refused"
[[ ! -e "$PP/.lanewise/wt" ]] && ok "…no worktree was made for a refused task" || bad "a worktree was made"
$ORCH private remove 'tracked/**' >/dev/null
out=$(printf 'task' | $ORCH handoff offer --title "offer write" --write 2>&1); expect_rc 0 $? "handoff offer --write: private paths that git does not track are not in its worktree → allowed"
$ORCH handoff close "$(grep -o 'AG-[0-9]*' <<<"$out" | head -1)" >/dev/null 2>&1

# the status line, and a project the rules do not touch
$ORCH private add 'tracked/**' >/dev/null
out=$($ORCH status); contains "$out" "Private paths: 3 rules, 4 files (enforced for Claude and executors; orch private list)" "status: one line with the rules and the files"
out=$(echo '{}' | $ORCH hook session-start); contains "$out" "Private paths: 3 rules" "the session start shows it too"
out=$(cd "$OTHER" && $ORCH status); lacks "$out" "Private paths" "a project the rules do not touch has no such line"
$ORCH private remove 'tracked/**' secret/'**' '*.private' >/dev/null
out=$($ORCH status); lacks "$out" "Private paths" "no rules, no line"
[[ -z "$(guard Read "file_path=$PPN/secret/a.txt")" ]] && ok "with no rules left the guard allows" || bad "guard with an empty list"

# cleanup: the worktrees and the folders are inside $T; the personal folder is the suite's again
git -C "$PP" worktree remove --force "$W1" >/dev/null 2>&1; git -C "$PP" worktree remove --force "$W2" >/dev/null 2>&1
export ORCH_HOME="$PP_SAVED_HOME"
unset PP PPN PP2 PP2N PPH PP_SAVED_HOME PP_OFFER PB PT PPLOG HNO HYES W1 W1N W2 W2N OTHER OTHERN READ_PRIVATE
cd "$REPO" || die "cannot return to the test repository"
