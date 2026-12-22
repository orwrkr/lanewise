echo "── orch registry update (a three-way merge of the built-in's changes into a copy)"
# A copy of the plugin in a temporary folder, with its own personal folder: editing its registry and version is a
# newer built-in. The folder is a git checkout only from the tag checks on.
RU="$T/regup"; RU_CO="$RU/checkout"; RU_PLUGIN="$RU_CO/plugins/lanewise"; RU_HOME="$(native "$RU/home")"
RU_COPY="$RU/home/providers.yaml"; RU_BASE="$RU/home/providers.base.yaml"; RU_BUILTIN="$RU_PLUGIN/registry/providers.yaml"
mkdir -p "$RU_PLUGIN" "$RU/home"
cp -R "$PLUGIN/bin" "$PLUGIN/lib" "$PLUGIN/registry" "$PLUGIN/.claude-plugin" "$RU_PLUGIN/"
ru() { ORCH_HOME="$RU_HOME" $PY "$RU_PLUGIN/bin/orch" "$@"; }
RU_OLD=$($PY -c 'import json, sys; print(json.load(open(sys.argv[1], encoding="utf-8"))["version"])' "$(native "$PLUGIN/.claude-plugin/plugin.json")")
ru_sub() {      # ru_sub FILE REGEX REPLACEMENT — replace the first match, which must exist
  $PY - "$(native "$1")" "$2" "$3" <<'EOF' || bad "ru_sub: no match for $2"
import re, sys
p, pattern, new = sys.argv[1:]
text = open(p, "rb").read().decode("utf-8")
text, n = re.subn(pattern, new, text, count=1, flags=re.M)
assert n == 1, pattern
open(p, "wb").write(text.encode("utf-8"))
EOF
}
ru_model() { ru_sub "$1" '^        model: .*$' "        model: $2"; }      # the first slot's model
ru_version() { ru_sub "$RU_PLUGIN/.claude-plugin/plugin.json" '"version": "[^"]*"' "\"version\": \"$1\""; }
ru_reset() {    # the built-in of now, and a fresh copy of it with its base, as `registry init` makes them
  cp "$PLUGIN/registry/providers.yaml" "$RU_BUILTIN"
  cp "$PLUGIN/.claude-plugin/plugin.json" "$RU_PLUGIN/.claude-plugin/plugin.json"
  rm -f "$RU/home"/providers*
  ru registry init >/dev/null
}
ru_base_ok() {  # ru_base_ok NAME — the stored base is the built-in now, and the copy's marker names it
  if cmp -s "$RU_BASE" "$RU_BUILTIN" && $PY - "$(native "$RU_COPY")" "$(native "$RU_BASE")" <<'EOF'
import hashlib, sys
marker = open(sys.argv[1], encoding="utf-8").readline().strip()
sys.exit(0 if marker.endswith(" sha256:" + hashlib.sha256(open(sys.argv[2], "rb").read()).hexdigest()[:16]) else 1)
EOF
  then ok "$1"; else bad "$1"; fi
}
ru_save() { cp "$RU_COPY" "$RU/copy.before"; cp "$RU_BASE" "$RU/base.before"; }
ru_unwritten() {  # ru_unwritten NAME — copy and base as ru_save left them, and no backup
  if cmp -s "$RU_COPY" "$RU/copy.before" && cmp -s "$RU_BASE" "$RU/base.before" && ! ls "$RU/home" | grep -qF '.bak-'
  then ok "$1"; else bad "$1"; ls "$RU/home"; fi
}

out=$(ru registry update); rc=$?
expect_rc 0 $rc "update with no copy"
contains "$out" "No personal or project copy: the built-in registry is in effect." "no copy in effect: update says so"
ru_reset
ru_base_ok "registry init stores the base beside the copy, matching the marker"
rm -f "$RU_BASE"; ru registry diff --accept >/dev/null
ru_base_ok "diff --accept stores the base, matching the marker"
ru_save; out=$(ru registry update); rc=$?
expect_rc 0 $rc "update of a current copy"
contains "$out" "is current" "a current copy: update says so"
ru_unwritten "a current copy: nothing written"
rm -f "$RU_BASE"; out=$(ru registry update --dry-run)
[ ! -e "$RU_BASE" ] && ok "a current copy without its base, dry run: nothing written" || bad "dry run wrote the base"
out=$(ru registry update); rc=$?
expect_rc 0 $rc "update of a current copy made before bases were stored"
contains "$out" "its base is stored beside it now" "…says it stores the base"
ru_base_ok "…and the stored base matches the marker"
mv "$RU_COPY" "$RU/copy.aside"
out=$(ru registry path); lacks "$out" "providers.base.yaml" "the stored base alone is not read as a registry"
contains "$out" "registry/providers.yaml" "with only the base beside it, the built-in registry is in effect"
mv "$RU/copy.aside" "$RU_COPY"
out=$(ru registry init --dry-run 2>&1); rc=$?
expect_rc 2 $rc "--dry-run with another action is refused"
out=$(ru registry update --project 2>&1); rc=$?
expect_rc 2 $rc "update --project is refused"

# a merge: the built-in changes a slot's model, the operator added a never_auto entry and a comment
ru_reset
ru_sub "$RU_COPY" '^  never_auto:.*$' '\g<0>\n    - codex/my-own          # mine'
ru_sub "$RU_COPY" '^routing:.*$' '# my own note\n\g<0>'
ru_model "$RU_BUILTIN" "Newer Model"
ru_save
out=$(ru status --brief); contains "$out" "orch registry update (what it changes: orch registry update --dry-run)" "the stale note points to update"
out=$(ru registry update --dry-run); rc=$?
expect_rc 0 $rc "update --dry-run"
contains "$out" "^+        model: Newer Model$" "--dry-run shows the diff"
contains "$out" "dry run, nothing written" "--dry-run says it wrote nothing"
ru_unwritten "--dry-run writes nothing"
out=$(ru registry update); rc=$?
expect_rc 0 $rc "update merges"
contains "$out" "1 line changed besides the marker" "update counts the changed lines"
contains "$out" "providers.yaml.bak-$RU_OLD" "update names the backup"
contains "$out" "orch registry show" "update says how to check"
copy=$(cat "$RU_COPY")
contains "$copy" "model: Newer Model" "the built-in change is merged"
contains "$copy" "codex/my-own          # mine" "the personal never_auto entry is kept"
contains "$copy" "# my own note" "the personal comment is kept"
ru_base_ok "update renews the marker and the base"
cmp -s "$RU/home/providers.yaml.bak-$RU_OLD" "$RU/copy.before" && ok "the backup is the copy as it was" || bad "backup differs or is missing"
cp "$RU/home/providers.yaml.bak-$RU_OLD" "$RU/first.bak"
ru_model "$RU_BUILTIN" "Newest Model"; ru_version 99.0.0
cp "$RU_COPY" "$RU/copy.before"
out=$(ru registry update); rc=$?
expect_rc 0 $rc "a second update"
cmp -s "$RU/home/providers.yaml.bak-$RU_OLD-2" "$RU/copy.before" && ok "the second backup of a version is -2" || { bad "no -2 backup"; ls "$RU/home"; }
cmp -s "$RU/home/providers.yaml.bak-$RU_OLD" "$RU/first.bak" && ok "the first backup is not overwritten" || bad "the first backup was overwritten"
contains "$(head -n 1 "$RU_COPY")" "# orchestra-registry-base: 99.0.0 sha256:" "the marker names the new version"

# a conflict: the same line changed both ways
ru_conflict() {
  ru_reset
  ru_model "$RU_COPY" "My Model"
  ru_model "$RU_BUILTIN" "Their Model"
  ru_sub "$RU_BUILTIN" '^  codex_timeout: .*$' '  codex_timeout: 99m'
  ru_save
}
ru_conflict
out=$(ru registry update); rc=$?
expect_rc 1 $rc "update with a conflict"
contains "$out" "<<<<<<< your copy" "the hunk is shown with the copy's label"
contains "$out" "||||||| base $RU_OLD" "the hunk is shown with the base's label"
contains "$out" ">>>>>>> built-in $RU_OLD" "the hunk is shown with the built-in's label"
contains "$out" "model: My Model" "the hunk shows the copy's line"
contains "$out" "model: Their Model" "the hunk shows the built-in's line"
contains "$out" "effort: low" "the hunk comes with context"
contains "$out" "orch registry update --prefer mine" "a conflict says how to keep one's own lines"
contains "$out" "orch registry update --prefer builtin" "a conflict says how to take the built-in ones"
contains "$out" "orch registry diff --accept" "a conflict says how to go on by hand"
ru_unwritten "a conflict writes nothing"
out=$(ru registry update --dry-run); rc=$?
expect_rc 1 $rc "update --dry-run with a conflict"
out=$(ru registry update --prefer mine --dry-run); rc=$?
contains "$out" "1 conflict would be resolved with --prefer mine" "--dry-run with --prefer says what it would resolve"
ru_unwritten "--dry-run with --prefer writes nothing"
out=$(ru registry update --prefer mine); rc=$?
expect_rc 0 $rc "update --prefer mine"
contains "$out" "1 conflict resolved with --prefer mine" "--prefer mine: the summary counts the conflict"
copy=$(cat "$RU_COPY")
contains "$copy" "model: My Model" "--prefer mine keeps the copy's line"
lacks "$copy" "Their Model" "--prefer mine drops the built-in's conflicting line"
contains "$copy" "codex_timeout: 99m" "--prefer mine still merges the other built-in changes"
ru_conflict
out=$(ru registry update --prefer builtin); rc=$?
expect_rc 0 $rc "update --prefer builtin"
copy=$(cat "$RU_COPY")
contains "$copy" "model: Their Model" "--prefer builtin takes the built-in's line"
lacks "$copy" "My Model" "--prefer builtin drops the copy's conflicting line"

# refusals: nothing is written
ru_reset
cp "$RU_BUILTIN" "$RU_COPY"; ru_model "$RU_BUILTIN" "Newer Model"; ru_save
out=$(ru registry update 2>&1); rc=$?
expect_rc 1 $rc "update of a copy without a marker"
contains "$out" "it has no marker line" "a copy without a marker: the reason"
contains "$out" "orch registry diff --accept" "a copy without a marker: the way on"
ru_unwritten "a copy without a marker: nothing written"
ru_reset
ru_model "$RU_BUILTIN" "Newer Model"; printf 'x\n' > "$RU_BASE"; ru_save
out=$(ru registry update 2>&1); rc=$?
expect_rc 1 $rc "update with a base that does not match and no tag"
contains "$out" "there is no base for version $RU_OLD" "no base: the reason"
contains "$out" "a three-way merge is not possible" "no base: no merge"
ru_unwritten "no base: nothing written"
ru_reset
printf '  \tbroken: x\n' >> "$RU_COPY"; ru_model "$RU_BUILTIN" "Newer Model"; ru_save
out=$(ru registry update 2>&1); rc=$?
expect_rc 1 $rc "update whose merge does not parse"
contains "$out" "the merged registry does not parse (line [0-9]*: a tab in the indentation)" "a merge that does not parse: the reason"
ru_unwritten "a merge that does not parse: nothing written"

# the base from the git tag of the copy's version, when the stored one is missing or does not match
ru_reset
ru_git() { git -C "$RU_CO" -c user.email=t@t -c user.name=t -c core.autocrlf=false -c commit.gpgsign=false -c tag.gpgsign=false "$@"; }
ru_git init -q && ru_git add . >/dev/null && ru_git commit -qm old --no-verify && ru_git tag "v$RU_OLD" || bad "cannot make the tagged checkout"
ru_model "$RU_BUILTIN" "Newer Model"; rm -f "$RU_BASE"
out=$(ru registry update 2>&1); rc=$?
expect_rc 0 $rc "update with no stored base in a git checkout"
contains "$(cat "$RU_COPY")" "model: Newer Model" "the base from the tag merges"
ru_base_ok "a base from the tag: the new base is stored"
ru_reset; ru_model "$RU_BUILTIN" "Their Model"; printf 'x\n' > "$RU_BASE"
out=$(ru registry update 2>&1); rc=$?
expect_rc 0 $rc "update with a stored base that does not match, in a git checkout"
contains "$(cat "$RU_COPY")" "model: Their Model" "a stored base that does not match falls back to the tag"

# a project copy: update works on it, with its base beside it
ru_reset
ru registry init --project >/dev/null
cmp -s "$REPO/.lanewise/providers.base.yaml" "$RU_BUILTIN" && ok "init --project stores the base beside the project copy" || bad "no base beside the project copy"
ru_model "$RU_BUILTIN" "Project Model"; cp "$RU_COPY" "$RU/copy.before"
out=$(ru registry update); rc=$?
expect_rc 0 $rc "update of a project copy"
contains "$(cat "$REPO/.lanewise/providers.yaml")" "model: Project Model" "update merges into the project copy"
cmp -s "$RU_COPY" "$RU/copy.before" && ok "the personal copy is left alone when the project copy is in effect" || bad "the personal copy changed"
rm -f "$REPO/.lanewise"/providers*
rm -rf "$RU"
