echo "── Claude budget (a stale status line reading is not saved)"
# standalone setup (a no-op once the earlier sections have run): the status line helper of the previous section
sl() { printf '{"model":{"display_name":"Opus 5.5"},"rate_limits":{"five_hour":{"used_percentage":%s,"resets_at":%s}%s}}' \
         "$1" "$2" "${3:-}" | $ORCH statusline; }
usage_assert() { $PY - "$(native "$ORCH_HOME/claude_usage.json")" "$1" <<'EOF' && ok "$2" || bad "$2"
import json, sys
s = json.load(open(sys.argv[1], encoding="utf-8"))
assert eval(sys.argv[2], {"s": s}), s
EOF
}
usage_age() { $PY - "$(native "$ORCH_HOME/claude_usage.json")" <<'EOF'
import datetime as dt, json, sys
p = sys.argv[1]
s = json.load(open(p, encoding="utf-8"))
hour_ago = (dt.datetime.now().astimezone() - dt.timedelta(hours=1)).isoformat(timespec="seconds")
s["updated"] = "2020-01-01T00:00:00+00:00"
for k in ("five_hour", "seven_day"):
    s[k]["updated"] = s["updated"]
for k in ("history", "week_history"):
    for h in s.get(k, []):
        h[0] = hour_ago
json.dump(s, open(p, "w", encoding="utf-8"))
EOF
}
usage_len() { $PY - "$(native "$ORCH_HOME/claude_usage.json")" "$1" <<'EOF' | tr -d '\r'
import json, sys
print(len(json.load(open(sys.argv[1], encoding="utf-8"))[sys.argv[2]]))
EOF
}
slw() { sl "$1" "$2" ",\"seven_day\":{\"used_percentage\":$3,\"resets_at\":$4}"; }   # slw FIVE_USED FIVE_RESET WEEK_USED WEEK_RESET
now=$($PY -c "import time; print(int(time.time()))")
R5=$((now + 7200)); RW=$((now + 259200))
$ORCH budget clear >/dev/null
slw 40 $R5 50 $RW >/dev/null                      # the stored numbers are a status line's
usage_age; h5=$(usage_len history); hw=$(usage_len week_history)
slw 30 $R5 45 $RW >/dev/null
usage_assert 's["five_hour"]["used"] == 40 and s["seven_day"]["used"] == 50' "stale: lower readings of both windows leave the stored usage alone"
usage_assert 's["updated"].startswith("2020") and s["five_hour"]["updated"].startswith("2020") and s["seven_day"]["updated"].startswith("2020")' "stale: the measurement times stay (all windows dropped, nothing written)"
usage_assert 'len(s["history"]) == '"$h5"' and len(s["week_history"]) == '"$hw"'' "stale: no history sample"
slw 30 $R5 60 $RW >/dev/null
usage_assert 's["five_hour"]["used"] == 40 and s["seven_day"]["used"] == 50 and s["updated"].startswith("2020") and len(s["week_history"]) == '"$hw"'' "stale: a lower 5-hour window drops the whole reading, its higher week too (one older response)"
slw 40 $R5 45 $RW >/dev/null
usage_assert 's["seven_day"]["used"] == 50 and s["seven_day"]["updated"].startswith("2020")' "stale: a lower week beside an equal 5-hour window is dropped"
slw 40 $R5 60 $RW >/dev/null
usage_assert 's["five_hour"]["used"] == 40 and s["seven_day"]["used"] == 60 and not s["seven_day"]["updated"].startswith("2020")' "stale: the higher week beside an equal 5-hour window is saved"
usage_age
slw 55 $R5 70 $RW >/dev/null
usage_assert 's["five_hour"]["used"] == 55 and s["seven_day"]["used"] == 70 and not s["five_hour"]["updated"].startswith("2020") and not s["seven_day"]["updated"].startswith("2020")' "a higher reading is saved"
usage_age; h5=$(usage_len history)
slw 1 $((now - 60)) 1 $((now - 60)) >/dev/null
usage_assert 's["five_hour"]["used"] == 55 and s["seven_day"]["used"] == 70 and s["updated"].startswith("2020") and len(s["history"]) == '"$h5"'' "stale: a reading of a window that has already reset is not saved"
slw 5 $((R5 + 18000)) 1 $((RW + 604800)) >/dev/null
usage_assert 's["five_hour"]["used"] == 5 and s["seven_day"]["used"] == 1 and not s["five_hour"]["updated"].startswith("2020") and len(s["history"]) == '"$h5"' + 1' "a lower reading for a new reset (a new window) is saved, with a sample"
usage_age
$ORCH budget set --used 2 --resets +7h --week 0.5 --week-resets +240h >/dev/null
usage_assert 's["five_hour"]["used"] == 2 and s["seven_day"]["used"] == 0.5 and s["source"] == "operator"' "a lower orch budget set is saved: the operator's report is a correction"
slw 1 $((now + 25200)) 0.2 $((now + 864000)) >/dev/null
usage_assert 's["five_hour"]["used"] == 1 and s["seven_day"]["used"] == 0.2 and s["source"] == "statusline"' "a status line reading replaces the operator's estimate, even a lower one"
$PY - "$(native "$ORCH_HOME/claude_usage.json")" <<'EOF'
import datetime as dt, json, sys
p = sys.argv[1]
t = dt.datetime.now().astimezone()
gone = (t - dt.timedelta(minutes=1)).isoformat(timespec="seconds")      # both windows have just reset
s = {"updated": "2020-01-01T00:00:00+00:00", "source": "statusline",
     "five_hour": {"used": 60.0, "resets_at": gone, "updated": "2020-01-01T00:00:00+00:00"},
     "seven_day": {"used": 70.0, "resets_at": gone, "updated": "2020-01-01T00:00:00+00:00"}}
json.dump(s, open(p, "w", encoding="utf-8"))
EOF
slw 5 $((now + 18000)) 3 $((now + 604800)) >/dev/null
usage_assert 's["five_hour"]["used"] == 5 and s["seven_day"]["used"] == 3 and not s["five_hour"]["updated"].startswith("2020")' "after the stored windows have reset, lower readings of the next ones are saved"
# A limit reset: Claude starts a new 5-hour window before the old one has passed and lowers the week, its reset unchanged
R5=$((now + 18000)); R5N=$((R5 + 7800)); RW=$((now + 604800))
slw 30 $R5 90 $RW >/dev/null
usage_age; hw=$(usage_len week_history)
slw 0 $R5N 2 $RW >/dev/null
usage_assert 's["five_hour"]["used"] == 0 and s["seven_day"]["used"] == 2 and not s["seven_day"]["updated"].startswith("2020")' "limit reset: a new 5-hour window vouches for the lower week of the same reading"
usage_assert 'len(s["week_history"]) == '"$hw"' + 1 and s["week_history"][-1][1] == 2' "limit reset: the lower week is a sample of the history"
usage_age
slw 30 $R5 90 $RW >/dev/null
usage_assert 's["five_hour"]["used"] == 0 and s["seven_day"]["used"] == 2 and s["updated"].startswith("2020")' "limit reset: a session idle since before it (the earlier 5-hour window) changes nothing, its higher week neither"
slw 0 $R5N 1 $RW >/dev/null
usage_assert 's["seven_day"]["used"] == 2' "limit reset: a lower week beside an equal 5-hour window is still a stale one"
slw 4 $R5N 0.5 $RW >/dev/null
usage_assert 's["five_hour"]["used"] == 4 and s["seven_day"]["used"] == 0.5' "limit reset of the week alone: a higher 5-hour share vouches for the lower week"
$ORCH budget clear >/dev/null


# ── an idle session's week from before a limit reset: no 5-hour window, a passed one, one that cannot be compared ───
slo() { printf '{"model":{"display_name":"Opus 5.5"},"rate_limits":{"seven_day":{"used_percentage":%s,"resets_at":%s}%s}}' \
          "$1" "$2" "${3:-}" | $ORCH statusline; }                       # slo WEEK_USED WEEK_RESET [MORE_WINDOWS]
week_is() { usage_assert 's["seven_day"]["used"] == '"$1" "$2"; }
usage_reset() { $PY -c 'import datetime as dt, json, sys
s = json.load(open(sys.argv[1], encoding="utf-8"))
print(int(dt.datetime.fromisoformat(s[sys.argv[2]]["resets_at"]).timestamp()))' \
                  "$(native "$ORCH_HOME/claude_usage.json")" "$1" | tr -d '\r'; }
usage_write() { $PY - "$(native "$ORCH_HOME/claude_usage.json")" "$1" <<'EOF'
import datetime as dt, json, sys
def at(minutes):
    return (dt.datetime.now().astimezone() + dt.timedelta(minutes=minutes)).isoformat(timespec="seconds")
def win(used, reset, measured=0):                                        # reset and measured: minutes from now
    return {"used": float(used), "resets_at": at(reset), "updated": at(measured)}
s = eval(sys.argv[2], {"at": at, "win": win})
s.setdefault("source", "statusline")
s.setdefault("updated", at(0))
json.dump(s, open(sys.argv[1], "w", encoding="utf-8"))
EOF
}
now=$($PY -c "import time; print(int(time.time()))")
R5=$((now + 17000)); RW=$((now + 259200))
$ORCH budget clear >/dev/null
slw 0 $R5 1 $RW >/dev/null                        # the first reading after the limit reset
slo 39 $RW >/dev/null; slo 56 $RW >/dev/null
week_is 1 "old week: a reading without a 5-hour window does not replace the one after a limit reset"
slo 56 $RW ',"five_hour":{"used_percentage":90}' >/dev/null
slo 56 $RW ',"five_hour":{"used_percentage":null,"resets_at":'"$R5"'}' >/dev/null
week_is 1 "old week: nor one whose 5-hour window cannot be compared"
slw 90 $((now - 60)) 56 $RW >/dev/null
week_is 1 "old week: nor one whose 5-hour window has passed"
for pair in 2:2 3:3 5:4; do                       # true readings and idle sessions' old ones, mixed
  usage_age; slo 39 $RW >/dev/null                 # (aged: a weekly sample is taken 15 minutes apart at most)
  usage_age; slw ${pair%:*} $R5 ${pair#*:} $RW >/dev/null
  usage_age; slo 56 $RW >/dev/null
  week_is ${pair#*:} "old week: true readings (${pair#*:}%) stand between idle sessions' old ones"
done
usage_assert 'not [h for h in s["week_history"] if h[1] > 10]' "old week: no old share reaches the history"
$ORCH budget set --used 5 --resets +4h --week 6 --week-resets +72h >/dev/null
slo 56 $RW >/dev/null
week_is 6 "old week: an idle session's reading does not replace the operator's correction either"
$ORCH budget clear >/dev/null
$ORCH budget set --used 5 --resets +4h --week 6 --week-resets +72h >/dev/null
slo 56 $(usage_reset seven_day) >/dev/null
week_is 6 "old week: nor a correction reported when no status line reading came before it"
slw 90 $((now - 60)) 56 $(usage_reset seven_day) >/dev/null
week_is 6 "old week: nor with a passed 5-hour window"
slo 8 $(usage_reset seven_day) >/dev/null; slo 9 $(usage_reset seven_day) >/dev/null
week_is 9 "never lost: after orch budget set, an account that never showed a 5-hour window is read at once"
# the 5-hour window passed, its reset time unmoved by a free reset: the idle session's higher share of it is old too
usage_write '{"five_hour": win(30, -1, -2), "seven_day": win(4, 4000, -2), "five_seen": at(-1)}'
gone=$(usage_reset five_hour)
rw=$(usage_reset seven_day)
slw 90 $gone 56 $rw >/dev/null
week_is 4 "old week: a passed 5-hour window with a higher share than the stored one does not bring its week back"
# never lost: the first response after a long pause, a week that really resets, a second reset, a cleared snapshot
usage_write '{"five_hour": win(80, -4000, -4200), "seven_day": win(30, 4000, -4200), "five_seen": at(-4000)}'
rw=$(usage_reset seven_day)
slw 1 $((now + 18000)) 31 $rw >/dev/null
usage_assert 's["five_hour"]["used"] == 1 and s["seven_day"]["used"] == 31' "never lost: the first response after a long pause is saved whole"
slo 0 $((rw + 604800)) >/dev/null
week_is 0 "never lost: a later week is saved even from a reading without a 5-hour window"
$ORCH budget clear >/dev/null
slw 20 $R5 30 $RW >/dev/null
slw 0 $((R5 + 900)) 0 $RW >/dev/null
week_is 0 "never lost: a second limit reset"
slo 30 $RW >/dev/null
week_is 0 "never lost: and the old week from before it stays out"
$ORCH budget clear >/dev/null
slo 56 $RW >/dev/null                             # nothing is stored: an idle session's reading is all there is
week_is 56 "never lost: with nothing stored, a reading without a 5-hour window is taken"
slw 0 $R5 4 $RW >/dev/null
week_is 4 "never lost: the next reading with a current window replaces a week that came without one, lower or not"
usage_assert '[h[1] for h in s["week_history"]] == [4]' "old week: the week of an unknown age leaves no sample that would look like a limit reset"
$ORCH budget clear >/dev/null
slo 10 $RW >/dev/null; slo 12 $RW >/dev/null
week_is 12 "never lost: an account without a 5-hour window in its data is read as before"
usage_write '{"five_hour": win(80, -12000, -12000), "seven_day": win(10, 4000, -60), "five_seen": at(-12000)}'
rw=$(usage_reset seven_day)
slo 12 $rw >/dev/null
week_is 12 "never lost: a 5-hour window last shown over a week ago no longer marks readings as old"
usage_write '{"five_hour": win(3, 120, -5), "seven_day": win(10, 4000, -5), "five_seen": at(-12000), "updated": at(-5)}'
rw=$(usage_reset seven_day)
slo 56 $rw >/dev/null
week_is 10 "old week: a later 5-hour window saved by an older orch counts beside the one 0.62.0 had recorded"
# a week stored by such a reading before 0.62.0: the true one replaces it at once and marks no free reset used
$ORCH promo reset claude --by +48h >/dev/null
usage_write '{"five_hour": win(2, 280, -10), "seven_day": win(39, 4000)}'
r5=$(usage_reset five_hour)
rw=$(usage_reset seven_day)
slw 2 $r5 3 $rw >/dev/null
week_is 3 "old week stored before 0.62.0: the next reading of the same 5-hour share replaces it"
out=$($ORCH promo); contains "$out" "available" "old week stored before 0.62.0: its fall marks no free reset used"
rm -f "$ORCH_HOME/promotions.json"
$ORCH budget clear >/dev/null

# ── the history healed, and the week's pace after a limit reset ─────────────────────────────────────────────────────
HEAL="$T/heal-home"; mkdir -p "$HEAL" || die "cannot create the healing folder"
ORCH_HOME="$(native "$HEAL")" $PY -B - "$(native "$PLUGIN/bin/orch")" <<'EOF' > "$T/heal.out" 2>&1
import datetime as dt, importlib.machinery, importlib.util, sys, traceback
from unittest import mock
loader = importlib.machinery.SourceFileLoader("heal", sys.argv[1])
m = importlib.util.module_from_spec(importlib.util.spec_from_loader("heal", loader))
loader.exec_module(m)
M = m.now().replace(microsecond=0)
H = lambda hours: M + dt.timedelta(hours=hours)
RW = H(96)                                                             # the week began 72 h ago
hist = lambda rows: [[m.iso(H(h)), float(u), m.iso(RW)] for h, u in rows]


def snapshot(rows, used):
    at = m.iso(H(-0.2))
    return {"updated": at, "source": "statusline", "week_history": hist(rows),
            "five_hour": {"used": 2.0, "resets_at": m.iso(H(4)), "updated": at},
            "seven_day": {"used": float(used), "resets_at": m.iso(RW), "updated": at}}


def healed_rows(rows, used):
    return m.healed_week_history(hist(rows), {"used": float(used), "resets_at": m.iso(RW)}, M)


def reading(five=None, week=None, at=M):               # (share, reset) of each window, a status line's at `at`
    names = (("five_hour", five), ("seven_day", week))
    with mock.patch.object(m, "now", return_value=at):
        m.save_usage({k: {"used": float(w[0]), "resets_at": m.iso(w[1])} for k, w in names if w}, "statusline")
    return m.read_json(m.USAGE_SNAPSHOT, {})
# 60% used, a limit reset 7 h ago, then true readings (1, 2, 3, 3) among idle sessions' old 39 and 56
SEEN = [(-50, 40), (-30, 60), (-7, 1), (-6, 39), (-5.5, 2), (-5, 39), (-4.6, 3), (-4, 56), (-3.6, 3), (-3, 56),
        (-2, 39), (-1.5, 56), (-1, 39)]
LONG = [(-50, 40), (-40, 60), (-30, 1), (-20, 56), (-19, 3), (-2, 5)]  # the reset 30 h ago


def check(name, fn):
    try:
        fn()
        print("OK " + name)
    except Exception:
        print("BAD " + name)
        traceback.print_exc()


def near(a, b):
    assert abs(a - b) < 1e-6, (a, b)


# Every kind of reading against every kind of stored numbers (5-hour window 20%, week 30%). A row: what the 5-hour window
# of the reading is, then what becomes of it with a week of 25, 30, 35, 56 and, a week later, 2%:
# S saved whole, W its week alone saved, . dropped.
WEEKS = [(25, RW), (30, RW), (35, RW), (56, RW), (2, RW + dt.timedelta(days=7))]
NONE, PASSED, EARLIER = None, (90, H(-1)), (90, H(1.5))
LOWER, SAME, HIGHER, LATER = (10, H(2)), (20, H(2)), (30, H(2)), (0, H(3))
OPEN = {"five_hour": (20, 2), "seven_day": (30, 96)}
CASES = [
    ("a 5-hour window, open", "statusline", OPEN, None, [
        (NONE, "....W"), (PASSED, "....."), (EARLIER, "....."), (LOWER, "....S"), (SAME, ".SSSS"), (HIGHER, "SSSSS"),
        (LATER, "SSSSS")]),
    ("a 5-hour window, passed", "statusline", dict(OPEN, five_hour=(20, -1)), None, [
        (NONE, "....W"), (PASSED, "....W"), ((90, H(-3)), "....."), ((90, H(-0.5)), "WWWWW"), (LATER, "SSSSS")]),
    ("no 5-hour window", "statusline", {"seven_day": (30, 96)}, None, [
        (NONE, ".WWWW"), (SAME, "SSSSS")]),
    ("a 5-hour window last shown over a week ago", "statusline", dict(OPEN, five_hour=(20, -170)), None, [
        (NONE, ".WWWW"), (SAME, "SSSSS")]),
    ("the operator's report, windows shown before it", "operator", dict(OPEN, five_hour=(20, 4)), 2, [
        (NONE, "....W"), (PASSED, "....."), (EARLIER, "....."), (LOWER, "SSSSS"), (SAME, "SSSSS"), (LATER, "SSSSS")]),
    ("the operator's report, no window ever shown", "operator", dict(OPEN, five_hour=(20, 4)), None, [
        (NONE, "WWW.W"), (PASSED, "WWW.W"), (EARLIER, "SSSSS"), (SAME, "SSSSS"), (LATER, "SSSSS")]),
    ("the operator's report, its window passed, none ever shown", "operator", dict(OPEN, five_hour=(20, -1)), None, [
        (NONE, "WWWWW"), (SAME, "SSSSS")])]


def table():
    wrong, stored_at = [], m.iso(H(-0.2))
    for name, source, stored, seen, rows in CASES:
        for five, expected in rows:
            got = ""
            for week in WEEKS:
                snap = {k: {"used": float(u), "resets_at": m.iso(H(r)), "updated": stored_at}
                        for k, (u, r) in stored.items()}
                snap.update(updated=stored_at, source=source, week_history=[], **(
                    {"five_seen": m.iso(H(seen))} if seen else {}))
                m.write_json(m.USAGE_SNAPSHOT, snap)
                after = reading(five, week)
                saved = [after.get(k, {}).get("updated") == m.iso(M) for k in ("five_hour", "seven_day")]
                got += {(True, True): "S", (False, True): "W", (False, False): "."}.get(tuple(saved), "?")
            if got != expected:
                wrong.append((name, five, "expected", expected, "got", got))
    assert not wrong, wrong


def after_a_report():
    """The operator's report on a fresh snapshot: an account without 5-hour windows is read from its next reading on, and
    the window the operator named is never taken for one a reading showed."""
    m.USAGE_SNAPSHOT.unlink()
    with mock.patch.object(m, "now", return_value=M):
        m.save_usage({"five_hour": {"used": 20.0, "resets_at": m.iso(H(4))},
                      "seven_day": {"used": 30.0, "resets_at": m.iso(RW)}}, "operator")
    for hours, week in ((0.1, 31), (1, 33), (3, 38), (5, 39), (30, 52), (31, 53)):
        after = reading(None, (week, RW), H(hours))
        assert after["seven_day"]["used"] == week and "five_seen" not in after, (hours, week, after)
        assert m.five_hour_seen(after) is None, after
        if week == 31:
            kept = m.USAGE_SNAPSHOT.read_text(encoding="utf-8")
    m.USAGE_SNAPSHOT.write_text(kept, encoding="utf-8")            # and one with them: its first window counts at once
    after = reading((2, H(3)), (29, RW), H(0.2))
    assert (after["five_hour"]["used"], after["seven_day"]["used"]) == (2, 29), after
    assert reading(None, (56, RW), H(0.3))["seven_day"]["used"] == 29


def report(five, week=None, at=M):                     # orch budget set at `at`
    with mock.patch.object(m, "now", return_value=at):
        m.save_usage({k: {"used": float(w[0]), "resets_at": m.iso(w[1])}
                      for k, w in (("five_hour", five), ("seven_day", week)) if w}, "operator")


def shares(snap):
    return snap["five_hour"]["used"], snap["seven_day"]["used"]


def each_source():
    """A window keeps its own source, whoever saved the other one."""
    m.USAGE_SNAPSHOT.unlink()                          # a report without --week: the week is still a reading's
    reading((40, H(2)), (60, RW), H(-0.5))
    report((50, H(2)), at=H(-0.4))
    assert shares(reading((30, H(2)), (55, RW))) == (50, 60)
    assert shares(reading((41, H(2)), (61, RW))) == (41, 61)
    m.USAGE_SNAPSHOT.unlink()                          # the operator's week, kept by a reading without one, never fell
    m.write_json(m.PROMO_FILE, {"version": 1, "windows": [], "resets": [{"provider": "claude", "by": m.iso(H(48))}]})
    try:
        report((20, H(4)), (80, RW), H(-0.5))
        reading((25, H(4)), None, H(-0.4))
        assert shares(reading((30, H(4)), (50, RW))) == (30, 50)
        assert not m.read_json(m.PROMO_FILE, {})["resets"][0].get("used"), m.read_json(m.PROMO_FILE, {})
        assert shares(reading((31, H(4)), (5, RW), H(0.1))) == (31, 5)         # a reading's week that falls does
        assert m.read_json(m.PROMO_FILE, {})["resets"][0].get("used")
    finally:
        m.PROMO_FILE.unlink()
    before = snapshot([], 31)                          # an older orch: the operator's window kept beside a reading's week
    before["five_hour"]["updated"] = m.iso(H(-0.3))
    m.write_json(m.USAGE_SNAPSHOT, before)
    after = reading(None, (32, RW))
    assert after["seven_day"]["used"] == 32 and m.five_hour_seen(after) is None, after


def before_a_free_reset():
    """A free reset moves no reset time. A session's reading from before it, with shares no reading had shown."""
    for told in (False, True):                         # `told`: the operator reports the reset first
        m.write_json(m.USAGE_SNAPSHOT, dict(snapshot([(-20, 50), (-2, 55), (-0.9, 60)], 60), five_hour={
            "used": 30.0, "resets_at": m.iso(H(4)), "updated": m.iso(H(-0.2))}))
        if told:
            report((0, H(4)), (0, RW))
        assert shares(reading((1, H(4)), (2, RW), H(0.1))) == (1, 2)
        for five, week in ((60, 62), (30, 60), (5, 55)):
            after = reading((five, H(4)), (week, RW), H(0.5))
            assert shares(after) == (1, 2) and not [h for h in after["week_history"][3:] if h[1] > 2], after
        assert shares(reading((70, H(4)), (9, RW), H(1))) == (70, 9)
    old = dict(snapshot([(-20, 50), (-2, 55), (-1, 2)], 2),                    # recorded by an older orch: no heal by it
               limit_reset={"resets_at": m.iso(H(4)), "floor": 55.0, "five": 30.0, "week": 60.0})
    m.write_json(m.USAGE_SNAPSHOT, old)
    after = reading((60, H(4)), (62, RW))
    assert shares(after) == (2, 2) and "week_history_healed" not in after, after


def two_resets():
    """Two limit resets, each with a new 5-hour window, and idle sessions' readings from before either of them."""
    m.USAGE_SNAPSHOT.unlink()
    old = [((80, H(1)), (60, RW))]
    for i, (start, first, last) in enumerate(((0, 0, 12), (3, 1, 4))):
        for week in range(first, last + 1, 2):
            at, true = H(start + 0.1 * (week + 1)), (week, H(start + 5))
            if not i and week == first:
                reading(*old[0], at=H(-0.1))
            assert reading(true, (week, RW), at)["seven_day"]["used"] == week
            for five, was in old:
                for shown in (five, None):             # with its 5-hour window as it was, and without it
                    after = reading(shown, was, at + dt.timedelta(minutes=2))
                    assert after["seven_day"]["used"] == week and after["five_hour"]["used"] == week, (at, was, after)
        old.append(((12, H(5)), (12, RW)))
    after = reading(None, (60, RW), H(30))             # all 5-hour windows have passed
    assert after["seven_day"]["used"] == 3, after
    assert reading((0, H(35)), (3, RW), H(30.1))["five_hour"]["used"] == 0


def healed():
    history = healed_rows(SEEN, 4)
    near(m.week_consumption(history, 4, RW, M, H(-72), "claude"), 63)    # 40, 20 up to the reset, 3 since
    near(m.week_recent_pace(history, 4, RW, M, "claude")[0] * 60, 23 / 50.0)
    kept = [h[1] for h in history]
    assert kept == [40, 60, 1, 2, 3, 3], kept
    # the last reading taken as it stands: the current one still old, nothing has taken it back yet
    assert [h[1] for h in healed_rows(SEEN[:4], 39)] == [40, 60, 1, 39]


def kept():
    for name, rows, now_used in (
            ("a second reset after a gradual rise", [(-60, 30), (-40, 0), (-30, 5), (-20, 9), (-10, 17)], 2),
            ("a jump that stays", [(-60, 60), (-40, 1), (-10, 30), (-5, 35)], 40),
            ("a jump past the share before the reset", [(-60, 20), (-40, 1), (-10, 50), (-5, 2)], 3),
            ("no reset before a jump", [(-60, 20), (-40, 50), (-10, 21)], 22),
            ("a jump, then a second reset", [(-30, 60), (-20, 1), (-10, 15), (-5, 0), (-1, 2)], 3)):
        got = [h[1] for h in healed_rows(rows, now_used)]
        assert got == [u for _, u in rows], (name, got)


def mixed():
    rows = [(-30, 60), (-20, 1), (-15, 39), (-12, 2), (-10, 15), (-5, 0), (-1, 2)]     # then a jump and a second reset
    assert [h[1] for h in healed_rows(rows, 3)] == [60, 1, 2, 15, 0, 2]
    assert [h[1] for h in healed_rows([(-30, 60), (-20, 1), (-10, 56), (-1, 40)], 42)] == [60, 1, 40]
    assert healed_rows([], 3) == [] and m.healed_week_history([["x", 1, None], None], {"used": 3, "resets_at": m.iso(RW)}, M) == []


def once():
    """The first reading with a current 5-hour window heals the stored history; no later one touches it."""
    m.write_json(m.USAGE_SNAPSHOT, snapshot(SEEN, 39))
    after = reading(None, (56, RW))
    assert "week_history_healed" not in after and len(after["week_history"]) == len(SEEN), after
    after = reading((2, H(4)), (4, RW))
    assert [h[1] for h in after["week_history"]] == [40, 60, 1, 2, 3, 3, 4] and after["week_history_healed"], after
    for hours, five, week in ((1, (9, H(4)), 30), (2, (0, H(7)), 4)):       # real use, then a second reset
        after = reading(five, (week, RW), H(hours))
    assert [h[1] for h in after["week_history"]] == [40, 60, 1, 2, 3, 3, 4, 30, 4], after


def before_threshold():
    rates = m.week_rates(healed_rows(SEEN, 4), 4, RW, M, provider="claude")
    assert [r[1] for r in rates] == ["the last 2d 2h"], rates          # the pace across the reset, no average yet
    near(rates[0][0] * 60, 23 / 50.0)
    assert m.week_reset_seen(healed_rows(SEEN, 4), 4, RW, M) == H(-7)
    edge = [(-50, 40), (-30, 60), (-23.9, 1)]
    assert [r[1] for r in m.week_rates(hist(edge), 4, RW, M, provider="claude")] == ["the last 2d 2h"]


def after_threshold():
    history = healed_rows(LONG, 7)
    rates = m.week_rates(history, 7, RW, M, provider="claude")
    assert [r[1] for r in rates] == ["the last 1d 6h since the limit reset", "the average since the limit reset"], rates
    near(rates[0][0] * 60, 6 / 30.0)
    near(rates[1][0] * 60, 6 / 30.0)
    near(m.week_rate(history, 7, RW, M, provider="claude")[0] * 60, 6 / 30.0)
    m.write_json(m.PROMO_FILE, {"version": 1, "resets": [], "windows": [
        {"provider": "claude", "factor": 0.5, "from": m.iso(H(-100)), "until": m.iso(H(100))}]})
    try:                                                               # usage counted half: twice the work
        rates = m.week_rates(history, 7, RW, M, provider="claude")
        near(rates[0][0] * 60, 12 / 30.0)
        near(rates[1][0] * 60, 12 / 30.0)
    finally:
        m.PROMO_FILE.unlink()


def codex():
    rates = m.week_rates(hist(LONG), 7, RW, M, provider="codex")
    assert [r[1] for r in rates] == ["the last 2d 2h", "the week's average"], rates
    near(m.week_consumption(hist(LONG), 7, RW, M, H(-72), "codex"), 40 + 20 + 55 + 2 + 2)


def day_totals(store):
    return tuple(sum(by.get("claude", {}).get("seven_day", 0) for by in store[key].values())
                 for key in ("limits", "limit_returns"))


def fold():
    return m.daily_update(lambda s: m.daily_fold_limits(s))[0]


def daily_store(**inflated):                           # one an earlier version folded
    m.write_json(m.DAILY_FILE, dict({"version": 1, "runs": {}, "run_ids": {}, "sessions": {}, "balances": {},
                                     "limit_tails": {}, "limits": {}, "limit_returns": {}, "limits_repaired": 1},
                                    **inflated))


# the daily totals count the days after the first sample's: (-100, 40) keeps every rise on such a day at any hour
def ledger():
    m.write_json(m.USAGE_SNAPSHOT, snapshot([(-100, 40)] + SEEN, 39))
    day = m.day_str(M)
    daily_store(limits={day: {"claude": {"seven_day": 190}}}, limit_returns={day: {"claude": {"seven_day": 170}}})
    reading((3, H(4)), (4, RW))
    for _ in range(2):
        store = fold()
        assert day_totals(store) == (23, 59), (store["limits"], store["limit_returns"])


def ledger_stored_old_week():
    """The stored week is an old reading (39) at the first fold; the true one (2) comes later."""
    m.write_json(m.USAGE_SNAPSHOT, snapshot([(-100, 40), (-30, 60), (-7, 1), (-2, 39)], 39))
    daily_store()
    assert day_totals(fold()) == (58, 59)              # nothing has taken it back yet
    reading((3, H(4)), (2, RW))
    for _ in range(2):
        store = fold()
        assert day_totals(store) == (21, 59), (store["limits"], store["limit_returns"])


def block(rows, used):
    m.write_json(m.USAGE_SNAPSHOT, {"updated": m.iso(M), "source": "statusline", "week_history": healed_rows(rows, used),
                                    "seven_day": {"used": float(used), "resets_at": m.iso(RW), "updated": m.iso(M)}})
    return " ".join(m.claude_budget()[1].split())


def named():
    text = block(SEEN, 4)
    assert "week pace that of the last 2d 2h, across the limit reset seen" in text and "until 24 h after it" in text, text
    assert "≈48% by" in text, text                                     # 4 + 23/50 %/h over 96 h
    text = block(LONG, 7)
    assert "week pace counted from the limit reset seen" in text and "≈26% by" in text, text
    text = block([(-30, 60), (-2, 5)], 7)
    assert "week pace not yet known after the limit reset seen" not in text, text
    assert "week pace" not in block([(-50, 40), (-30, 60)], 62)
    text = block([(-3, 60), (-2, 1)], 2)               # 3 h of samples: no pace across the reset either
    assert "week pace not yet known after the limit reset seen" in text and "counted from it 24 h after it" in text, text


check("newer or older: every 5-hour window and week of a reading against every kind of stored numbers", table)
check("newer or older: after the operator's report, readings with and without 5-hour windows", after_a_report)
check("newer or older: each stored window has its own source, for the readings and for a free reset's mark", each_source)
check("newer or older: a reading from before a free reset, whatever its shares, and no heal by it", before_a_free_reset)
check("newer or older: two limit resets, with idle sessions from before each", two_resets)
check("healed: the old readings and the falls after them count in no pace", healed)
check("healed: genuine rises and resets are left as they are", kept)
check("healed: an old reading before a real jump and a second reset, or before true use close to it", mixed)
check("healed: once, by the first reading with a current 5-hour window; real use saved since is never judged", once)
check("after a reset: under 24 h since it, the pace of the last 7 days and no average", before_threshold)
check("after a reset: from 24 h on, pace and average from the reset, a promotion's factor as ever", after_threshold)
check("after a reset: Codex's pace and consumption as before", codex)
check("healed: the daily limit points, folded again once", ledger)
check("healed: a stored week that is still old waits for a true one before the daily totals are folded again",
      ledger_stored_old_week)
check("after a reset: the status names what the pace rests on", named)
EOF
while IFS= read -r line; do
  line=${line%$'\r'}
  case "$line" in
    "OK "*) ok "${line#OK }" ;;
    "BAD "*) bad "${line#BAD }"; cat "$T/heal.out" ;;
  esac
done < "$T/heal.out"
[[ $(grep -c '^OK \|^BAD ' "$T/heal.out") -eq 15 ]] || { bad "the healing checks did not all run"; cat "$T/heal.out"; }
