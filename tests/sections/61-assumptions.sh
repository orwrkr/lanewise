# needs:
echo "── the promises and the register of assumptions about outside sources"
# standalone setup (a no-op once the earlier sections have run)
ROOT_REPO="$(cd "$PLUGIN/../.." && pwd)"
AS="$(native "$TESTS/check_assumptions.py")"
out=$($PY "$AS" --root "$(native "$ROOT_REPO")" 2>&1); rc=$?
[[ $rc -eq 0 ]] && ok "dev/promises.md and dev/assumptions.md are in order" || bad "dev/promises.md or dev/assumptions.md is not in order"
printf '%s\n' "$out"

# each check can fail: a made-up register with one fault at a time
AT="$T/assumptions"; mkdir -p "$AT/dev" "$AT/plugins/lanewise/lib/orch_core" || die "cannot create the assumptions tree"
: > "$AT/plugins/lanewise/lib/orch_core/01-a.py"
as_write() {   # as_write <noticed by> <where> <checked>
  printf '1. One.\n2. Two.\n' > "$AT/dev/promises.md"
  printf '# T\n\n## S\n\n### Entry\n- **We assume**: a figure\n  on two lines.\n- **Noticed by**: %s\n- **The user sees**: its age.\n- **Where**: %s\n- **Checked**: %s\n' \
    "$1" "$2" "$3" > "$AT/dev/assumptions.md"
}
as_run() { out=$($PY "$AS" --root "$(native "$AT")" --today 2026-03-01 2>&1); rc=$?; }
as_write "its age." '`01-a.py`' "2026-02-01, live"; as_run
expect_rc 0 $rc "a register in order passes"
contains "$out" "2 promises; 1 assumptions, 0 of them with a failure that nothing notices, 0 not checked" "…and says what it counted"
as_write "nothing." '`01-a.py`' "2025-12-01, code"; as_run
expect_rc 0 $rc "an old check date does not fail"
contains "$out" "warning: Entry: not compared with its source for 90 days" "…but warns"
contains "$out" "1 of them with a failure that nothing notices" "a failure nothing notices is counted"
as_write "" '`01-a.py`' "2026-02-01, live"; as_run
expect_rc 1 $rc "an empty field fails"
contains "$out" "Entry: no Noticed by" "…and is named"
as_write "its age." '`02-gone.py`' "2026-02-01, live"; as_run
expect_rc 1 $rc "a file that is gone fails"
contains "$out" "Where names 02-gone.py, which the plugin does not have" "…and is named"
as_write "its age." '`01-a.py`' "2026-02-31, live"; as_run
expect_rc 1 $rc "a day that does not exist fails"
as_write "its age." '`01-a.py`' "2026-02-01, live"
for n in 1 2 3 4 5 6 7 8 9 10 11 12 13; do echo "$n. Promise."; done > "$AT/dev/promises.md"; as_run
expect_rc 1 $rc "a thirteenth promise fails"
contains "$out" "13 promises, over the 12" "…and says why"
