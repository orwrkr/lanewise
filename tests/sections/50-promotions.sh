# needs:
echo "── limit promotions (a usage factor window) and the free limit reset"
# The arithmetic and the events run in process on a fixed clock with hand-made histories; the command, `orch status`,
# the status line and the hooks run as programs in a home of their own. Emits OK/NO lines, turned into checks below.
pm_out=$($PY -B - "$(native "$PLUGIN/bin/orch")" "$(native "$T/promotions")" <<'PROMOTIONS_TEST'
import contextlib
import datetime as dt
import importlib.machinery
import importlib.util
import io
import json
import os
import subprocess
import sys
import traceback
from pathlib import Path
from types import SimpleNamespace
from unittest import mock

try:
    sys.stdout.reconfigure(encoding="utf-8", errors="replace")
except Exception:
    pass

ORCH, BASE = sys.argv[1], Path(sys.argv[2])
HOME, PROJ, CX = BASE / "home", BASE / "proj", BASE / "codex"
for d in (HOME, PROJ, CX / "sessions"):
    d.mkdir(parents=True)
os.environ.update(ORCH_HOME=str(HOME), ORCH_PROJECT_DIR=str(PROJ), CODEX_HOME=str(CX), ORCH_BALANCE="off",
                  CLAUDE_CONFIG_DIR=str(BASE / "claude"), PYTHONIOENCODING="utf-8")
os.environ.pop("ORCH_PROFILES", None)
loader = importlib.machinery.SourceFileLoader("promo_orch", ORCH)
m = importlib.util.module_from_spec(importlib.util.spec_from_loader("promo_orch", loader))
loader.exec_module(m)
real_now = m.now

M = dt.datetime(2026, 11, 18, 12, 0, tzinfo=dt.timezone.utc)      # the measurement every hand-made case is told from
H = lambda hours: M + dt.timedelta(hours=hours)
CFG = dict(m.WATCH_DEFAULTS)


def check(name, fn):
    try:
        with mock.patch.object(m, "now", return_value=M):
            fn()
        print("OK " + name)
    except Exception:
        print("NO " + name + " :: " + traceback.format_exc().replace("\n", " | "))


def near(got, want, eps=1e-6):
    assert got is not None and abs(got - want) < eps, (got, want)


def promos(windows=(), resets=()):
    """The file: windows as (provider, factor, from, until), resets as (provider, deadline[, more fields])."""
    if not windows and not resets:
        with contextlib.suppress(FileNotFoundError):
            m.PROMO_FILE.unlink()
        return
    m.write_json(m.PROMO_FILE, {"version": 1, "windows": [
        {"provider": p, "factor": f, "from": m.promo_iso(a), "until": m.promo_iso(b)} for p, f, a, b in windows],
        "resets": [dict({"provider": r[0], "by": m.promo_iso(r[1]), "used": None}, **(r[2] if len(r) > 2 else {}))
                   for r in resets]})


def stored():
    return json.loads(m.PROMO_FILE.read_text(encoding="utf-8"))


def used_marks():
    return [r.get("used") for r in stored()["resets"]]


def win(used, reset, at=M):
    return {"used": float(used), "resets_at": m.iso(reset), "updated": m.iso(at)}


def snapshot(five=None, week=None, week_history=None, history=None):
    snap = {"updated": m.iso(M), "source": "statusline"}
    if five:
        snap["five_hour"] = win(*five)
    if week:
        snap["seven_day"] = win(*week)
    snap["week_history"] = [[m.iso(H(h)), float(u), m.iso(r)] for h, u, r in week_history or []]
    snap["history"] = [[m.iso(H(h)), float(u), m.iso(r)] for h, u, r in history or []]
    m.write_json(m.USAGE_SNAPSHOT, snap)
    return snap


# ── ∫ f dt, the work behind a rise, the time a cap is reached ───────────────────────────────────────────────────────
def integral():
    promos([("claude", 0.5, H(0), H(10)), ("claude", 2, H(20), H(24)), ("codex", 0.1, H(-100), H(100))])
    hours = lambda a, b, p="claude": m.promo_seconds(H(a), H(b), p) / 3600
    near(hours(2, 6), 2)                   # inside
    near(hours(-4, 4), 4 + 2)              # across the start
    near(hours(6, 14), 2 + 4)              # across the end
    near(hours(-2, 12), 2 + 5 + 2)         # around it
    near(hours(-5, 30), 5 + 5 + 10 + 8 + 6)       # two windows
    assert m.promo_seconds(H(11), H(19), "claude") == 8 * 3600.0           # between them: the plain span, exactly
    assert hours(10, 20) == 10.0 and hours(-3, 0) == 3.0                   # touching a window is not in it
    near(hours(0, 10, "codex"), 1)
    near(hours(0, 10, "claude/opus"), 5)   # a model key of the subscription
    assert hours(0, 10, None) == 10.0 and hours(0, 10, "deepseek") == 10.0


def work():
    promos([("claude", 0.5, H(0), H(10))])
    near(m.promo_work(10, H(2), H(6), "claude"), 20)            # wholly at half: twice the work
    near(m.promo_work(10, H(-4), H(4), "claude"), 10 * 8 / 6.0)
    assert m.promo_work(0.1 + 0.2, H(-9), H(-1), "claude") == 0.1 + 0.2
    near(m.promo_work(3, H(5), H(5), "claude"), 6)              # no span: the factor at that moment


def reach():
    promos([("claude", 0.5, H(10), H(20)), ("claude", 2, H(30), H(31))])
    at = lambda hours, start=0: (m.promo_reach(H(start), hours * 60.0, "claude") - M).total_seconds() / 3600
    assert at(9) == 9 and at(10) == 10     # before the window
    near(at(12), 14)                       # 10 plain, 2 at half
    near(at(17), 22)                       # 10 + 5, then 2 plain
    near(at(26), 30.5)                     # 10 + 5 + 10, then 1 at double
    near(at(30), 34)                       # past every window
    near(at(1, 15), 17)                    # started inside one
    for need in (3, 12, 17, 26, 30):       # the inverse of the integral
        near(m.promo_seconds(M, H(at(need)), "claude"), need * 3600, 1e-3)
    assert m.promo_reach(M, 720.0) == H(12)


check("the integral of the factor: inside, across the edges, around and over several windows", integral)
check("a rise under a half-counted window is twice the work", work)
check("the time a cap is reached solves the same equation", reach)

# ── the week: 84% used, 48 h left, a half-counted window since 24 h ago ─────────────────────────────────────────────
# 60 points in 76 h before it and 14 in the 24 h since: 60 + 28 = 88 points of work in 100 h, not 74.
RW = H(48)
WEEK = [(-100, 10, RW), (-24, 70, RW)]
HIST = [[m.iso(H(h)), float(u), m.iso(r)] for h, u, r in WEEK]


def projection(used=84):
    return m.window_projection(snapshot(week=(used, RW), week_history=WEEK), "seven_day", 7)


def week_projects():
    promos()
    near(projection(), 84 + 0.74 * 48)
    promos([("claude", 0.5, H(-24), H(100))])
    near(projection(), 84 + 0.88 * 24)
    rates = m.week_rates(HIST, 84, RW, M, provider="claude")
    near(rates[0][0] * 60, 0.88)
    near(rates[1][0] * 60, (10 + 60 + 28) / 120.0)              # the week's average is a work rate too
    assert [r[1] for r in rates] == ["the last 4d 4h", "the week's average"], rates


def week_after_the_window():
    promos([("claude", 0.5, H(-24), H(24))])                    # it ends a day before the reset
    near(projection(), 84 + 0.88 * (12 + 24))
    promos([("claude", 0.5, H(-24), H(0))])                     # it has just ended: the halved rate is not projected on
    near(projection(), 84 + 0.88 * 48)
    promos([("claude", 0.5, H(0), H(100))])                     # it has just begun: the old rate, half of it counted
    near(projection(), 84 + 0.74 * 24)


def week_across_a_reset():
    # 10 h into a week, the window since 20 h ago: the last week's 90 → 96 and this week's first 5 points are both at half.
    last, new = H(-10), H(158)
    hist = [[m.iso(H(h)), float(u), m.iso(r)] for h, u, r in ((-168, 0, last), (-20, 90, last), (-12, 96, last), (-2, 5, new))]
    promos([("claude", 0.5, H(-20), H(300))])
    near(m.week_recent_pace(hist, 7, new, M, "claude")[0] * 60, (90 + 12 + 10 + 4) / 168.0)
    near(m.week_recent_pace(hist, 7, new, M)[0] * 60, (90 + 6 + 5 + 2) / 168.0)


def week_mode():
    hist = [(-100, 10, RW), (-24, 60, RW)]                      # 70% used: 98.8% without the window, 86.8% with it
    promos()
    snapshot(week=(70, RW), week_history=hist)
    assert m.claude_budget()[0] == "tight" and "99% projected" in m.claude_budget()[1], m.claude_budget()
    promos([("claude", 0.5, H(-24), H(100))])
    mode, line = m.claude_budget()
    assert mode != "tight" and "70% now, ≈87% by " in line, (mode, line)


def week_exhaustion():
    snap = snapshot(week=(84, RW), week_history=WEEK)
    hours = lambda: (m.watch_week(snap, (84.0, RW), CFG)["exhaust_at"] - M).total_seconds() / 3600
    promos()
    near(hours(), 16 / 0.74, 1e-3)
    promos([("claude", 0.5, H(-24), H(100))])
    near(hours(), 2 * 16 / 0.88, 1e-3)
    promos([("claude", 0.5, H(-24), H(24))])
    near(hours(), 24 + (16 - 0.88 * 12) / 0.88, 1e-3)


def early_rule():
    reset = H(120)
    rates = [(1 / 60.0, "a", 3000), (0.8 / 60, "b", 3000)]      # 50% used: out in 50 h and 62.5 h
    early = m.watch_early(50, reset, M, rates, CFG, 10080, "claude")
    promos()
    early = m.watch_early(50, reset, M, rates, CFG, 10080, "claude")
    assert early and early["levels"][1][2] == H(62.5), early
    promos([("claude", 0.5, H(0), H(40))])                      # 20 h' worth in 40 h: out 20 h later
    early = m.watch_early(50, reset, M, rates, CFG, 10080, "claude")
    near((early["levels"][1][2] - M).total_seconds() / 3600, 82.5, 1e-3)
    promos([("claude", 0.5, H(0), H(120))])                     # 60 h' worth to the reset: the slower pace ends at 98%
    assert m.watch_early(50, reset, M, rates, CFG, 10080, "claude") is None
    assert m.watch_early(50, reset, M, rates, CFG, 10080), "a spend limit has no promotion"


def five_hours():
    reset, half = H(2), [("claude", 0.5, H(-1), H(10)), ("codex", 0.5, H(-1), H(10))]
    promos()
    snap = snapshot(five=(60, reset))
    near(m.window_projection(snap, "five_hour", 5), 100)
    assert m.watch_five(snap, (60.0, reset), CFG)["risk"]
    assert m.codex_projected(60.0, reset, M, 300) == 60.0 * 300 / 180
    promos(half)                                                # 60 in 2 h plain and 1 h at half: 72 of work in 3 h
    near(m.window_projection(snap, "five_hour", 5), 60 + 24 * 1)
    item = m.watch_five(snap, (60.0, reset), CFG)
    assert not item["risk"], item
    near(m.codex_projected(60.0, reset, M, 300), 84)
    snap = snapshot(five=(60, reset), history=[(-0.75, 48, reset)])      # 12 points in 45 min at half: 32 an hour
    near(m.window_rates(snap, 60.0, reset, 5)[1][0] * 60, 32)


def codex_week():
    entry = {"seven_day": {"used": 84.0, "resets_at": m.iso(RW), "measured": m.iso(M)}, "week_history": HIST}
    promos()
    near(m.codex_projections(entry)["seven_day"], 84 + 0.74 * 48)
    promos([("codex", 0.5, H(-24), H(100))])
    near(m.codex_projections(entry)["seven_day"], 84 + 0.88 * 24)
    promos([("claude", 0.5, H(-24), H(100))])
    near(m.codex_projections(entry)["seven_day"], 84 + 0.74 * 48)       # Claude's offer is not Codex's


def identical_without_a_window():
    entry = {"five_hour": {"used": 37.3, "resets_at": m.iso(H(2.2)), "measured": m.iso(M)},
             "seven_day": {"used": 71.7, "resets_at": m.iso(RW), "measured": m.iso(M)}, "week_history": HIST}

    def figures():
        snap = snapshot(five=(37.3, H(2.2)), week=(71.7, RW), week_history=WEEK, history=[(-0.8, 31.1, H(2.2))])
        return (m.window_projection(snap, "five_hour", 5), m.window_projection(snap, "seven_day", 7),
                m.watch_limits(settings=CFG), m.claude_budget(), m.codex_projections(entry),
                m.week_rates(HIST, 71.7, RW, M), m.claude_status_line(PROJ, "Claude"))
    promos()
    plain = figures()
    assert plain[0] == 37.3 + max(m.window_rates(snapshot(five=(37.3, H(2.2)), history=[(-0.8, 31.1, H(2.2))]), 37.3,
                                                 H(2.2), 5))[0] * (H(2.2) - M).total_seconds() / 60
    promos([("claude", 0.5, H(-400), H(-130)), ("claude", 0.5, H(80), H(200)), ("codex", 3, H(48), H(90))])
    assert figures() == plain, (figures(), plain)


check("the week under a half-counted window projects lower, by the expected amount", week_projects)
check("a window that ends before the reset, or has ended, raises the projection accordingly", week_after_the_window)
check("the pace across a weekly reset counts both weeks' rises as work", week_across_a_reset)
check("TIGHT follows the factor: 99% projected becomes 87%", week_mode)
check("the week's exhaustion time follows the factor", week_exhaustion)
check("the early rule follows the factor, a spend limit has none", early_rule)
check("the 5-hour window, Claude's and Codex's: average, recent pace, risk", five_hours)
check("Codex's week uses Codex's windows only", codex_week)
check("no window over the span: every figure is exactly what it was", identical_without_a_window)


# ── a free reset is marked used by a reading ────────────────────────────────────────────────────────────────────────
R5 = H(2)                                  # the 5-hour window opened 3 h ago


def read(five, week, at=0.0, five_reset=None, week_reset=None):
    with mock.patch.object(m, "now", return_value=H(at)):
        m.save_usage({"five_hour": {"used": float(five), "resets_at": m.iso(five_reset or R5)},
                      "seven_day": {"used": float(week), "resets_at": m.iso(week_reset or RW)}}, "statusline")
    snap = m.read_json(m.USAGE_SNAPSHOT, {})
    return snap["five_hour"]["used"], snap["seven_day"]["used"]


def before(resets, week=84):
    promos(resets=resets)
    snapshot(five=(82, R5), week=(week, RW), week_history=[(-30, 60, RW), (-4, 78, RW), (-1, week, RW)])


def both_reset_times_stay():
    before([("claude", H(40)), ("claude", H(20)), ("claude", H(-1))])
    assert read(1, 0.5, 0.1) == (1, 0.5)                        # the 5-hour window and the week, both cleared
    assert used_marks() == [None, m.promo_iso(H(0.1)), None], stored()   # the earliest still open, at the reading's time
    assert stored()["resets"][1]["auto"] is True
    assert read(82, 84, 0.2) == (1, 0.5)                        # an idle session's figures from before the reset
    assert read(40, 80, 0.2) == (1, 0.5)
    assert read(5, 2, 0.3) == (5, 2)                            # the work goes on
    assert read(1, 0.5, 0.4) == (5, 2)                          # an idle session's figures from after it
    assert read(83, 12, 1.5) == (83, 12)
    assert used_marks()[0] is None, stored()


def an_old_reading_is_no_reset():
    before([("claude", H(40))])
    assert read(20, 79, 0.1) == (82, 84)                        # a share this 5-hour window did show
    assert read(20, 70, 0.1) == (82, 84)                        # under the 78 it opened at, by less than 10
    assert used_marks() == [None]


def a_new_five_hour_window():
    before([("claude", H(40))])
    assert read(0, 75, 0.1, five_reset=H(5)) == (0, 75)
    assert used_marks() == [None], "a drop of 9 points"
    assert read(1, 65, 0.2, five_reset=H(5)) == (1, 65)
    assert used_marks() == [m.promo_iso(H(0.2))]


def scheduled_reset():
    before([("claude", H(400))])
    assert read(2, 1, 49, five_reset=H(53), week_reset=H(216)) == (2, 1)
    assert used_marks() == [None], "a scheduled weekly reset"
    before([("claude", H(400))])                                # an early one that starts a new week is not it either
    assert read(2, 1, 1, five_reset=H(6), week_reset=H(169)) == (2, 1)
    assert used_marks() == [None]


def not_past_the_deadline():
    before([("claude", H(0.05)), ("codex", H(40)), ("claude", H(40), {"used": m.promo_iso(H(-9))})])
    assert read(1, 0, 0.1) == (1, 0)
    assert used_marks() == [None, None, m.promo_iso(H(-9))], stored()


def a_busy_lock_waits():
    before([("claude", H(40))])
    lock = m.state_lock

    def busy(path, wait=None):
        if Path(path) == m.PROMO_LOCK:
            raise m.StateError("busy")
        return lock(path, wait)
    with mock.patch.object(m, "state_lock", busy):
        assert m.quietly(read, 1, 0, 0.1) is None
    assert m.read_json(m.USAGE_SNAPSHOT, {})["seven_day"]["used"] == 84, "the reading waits for the next update"
    assert read(1, 0, 0.2) == (1, 0) and used_marks() == [m.promo_iso(H(0.2))]


def an_unreadable_file_stops_nothing():
    before([("claude", H(40))])
    m.PROMO_FILE.write_text("{not json", encoding="utf-8")
    assert read(1, 0, 0.1) == (1, 0)
    assert m.PROMO_FILE.read_text(encoding="utf-8") == "{not json", "never rewritten"


def codex_reading():
    def scan(used, at, reset=RW):
        with mock.patch.object(m, "scan_codex_limits", return_value=(
                H(at), {10080: {"used": float(used), "resets_at": m.iso(reset)}}, "plus", None)):
            return m.refresh_codex(force=True)
    promos(resets=[("codex", H(40)), ("claude", H(40))])
    scan(84, 0)
    scan(80, 0.1)
    assert used_marks() == [None, None]
    scan(3, 0.2, RW + dt.timedelta(seconds=7))                  # Codex tells its reset a few seconds off
    assert used_marks() == [m.promo_iso(H(0.2)), None], stored()
    promos(resets=[("codex", H(400))])
    scan(84, 0.3)
    scan(1, 0.4, H(200))
    assert used_marks() == [None], "a new week"


check("a free reset that moves no reset time is seen, marked used, and old readings stay out", both_reset_times_stay)
check("an idle session's old reading is no reset", an_old_reading_is_no_reset)
check("10 points down beside a newer 5-hour window mark it used, 9 do not", a_new_five_hour_window)
check("a scheduled weekly reset, or a new week, marks nothing", scheduled_reset)
check("a passed deadline, another provider and a used reset stay as they are", not_past_the_deadline)
check("a busy lock leaves the reading for the next update", a_busy_lock_waits)
check("an unreadable file does not keep a reading from being saved", an_unreadable_file_stops_nothing)
check("a Codex reading marks Codex's free reset used", codex_reading)


# ── what is shown ───────────────────────────────────────────────────────────────────────────────────────────────────
def texts():
    promos()
    assert m.promo_text("claude") == "" and m.promo_marks("claude") == [] and m.promo_block("claude", None) is None
    promos([("claude", 0.5, H(-1), H(400))], [("claude", H(60)), ("claude", H(-1))])
    assert m.promo_text("claude") == ("usage counts ×0.5 until %s; free limit reset available until %s "
                                      "(claude.ai Settings > Usage)" % (m.promo_clock(H(400)), m.promo_clock(H(60))))
    assert m.promo_marks("claude") == ["×0.5", "↺ free reset by " + m.reset_day(H(60))]
    assert m.promo_text("codex") == ""
    promos([("claude", 0.5, H(23), H(400))])
    assert m.promo_text("claude").startswith("usage counts ×0.5 from "), m.promo_text("claude")
    promos([("claude", 0.5, H(25), H(400)), ("claude", 0.5, H(-9), H(0))])
    assert m.promo_text("claude") == "", "neither one that starts in 25 hours nor one that has ended"
    day = dt.datetime(2027, 1, 4, 3, 0).astimezone()
    assert m.promo_clock(day) == "Jan 4 03:00"


def telegram_status():
    promos([("claude", 0.5, H(-1), H(400))], [("claude", H(60))])
    snapshot(week=(84, RW), week_history=WEEK)
    text = m.telegram_status_text(PROJ)
    assert text.startswith("<b>") and "\nWeek: 84% → ≈" in text, text
    assert "\n🎁 usage ×0.5 until " in text and "\n🎁 free reset until " in text, text


def question():
    promos(resets=[("claude", H(60))])
    snap = snapshot(five=(90, H(2)), week=(30, RW))
    text = m.watch_question([m.watch_five(snap, (90.0, H(2)), CFG)])
    assert ("offer A free limit reset is available until %s: it clears the 5-hour and the weekly usage (their reset "
            "times stay). The person uses it in claude.ai Settings > Usage; after that, work can simply continue. → Ask "
            "the user" % m.promo_clock(H(60))) in " ".join(text.split()), text
    assert [a in text for a in ("answer pause`", "answer continue`", "answer continue-session`")] == [True] * 3
    promos(resets=[("claude", H(60), {"used": m.promo_iso(H(-1))}), ("claude", H(-2)), ("codex", H(60))])
    assert "free limit reset" not in m.watch_question([m.watch_five(snap, (90.0, H(2)), CFG)])
    promos(resets=[("claude", H(60))])
    spend = m.watch_spend("deepseek", 100, 96, H(-100), H(100), [], CFG)
    assert "free limit reset" not in m.watch_question([spend]), "it lifts no spend limit"


check("the texts and the marks: in force, soon, ended, a reset with its deadline", texts)
check("the Telegram status has the marks and the offer in words", telegram_status)
check("the pause question names an available free reset and keeps its three answers", question)


# ── the reminders: 24 hours and 3 hours before the deadline, once each ──────────────────────────────────────────────
def hook(event, at):
    """The hook in process at a moment: (its output, the events queued for Telegram)."""
    queued, out = [], io.StringIO()
    with mock.patch.object(m, "now", return_value=H(at)), contextlib.redirect_stdout(out), \
            mock.patch.object(m, "hook_input", return_value={"session_id": "pm-1"}), \
            mock.patch.object(m, "telegram_changes", lambda sid, events, *a: queued.extend(events)):
        assert m.cmd_hook(SimpleNamespace(event=event, throttle=0)) == 0
    return out.getvalue(), [e for e in queued if "free limit reset expires" in e]


def reminders():
    promos(resets=[("claude", H(30))])
    snapshot(week=(84, RW), week_history=WEEK)
    assert hook("user-prompt", 5.9) == ("", []) or not hook("user-prompt", 5.9)[1]
    out, sent = hook("user-prompt", 6.1)
    assert len(sent) == 1 and sent[0] in out and sent[0].startswith("💡 Claude: the free limit reset expires in 23h"), out
    for part in ("at %s." % m.promo_clock(H(30)), "clears the 5-hour and the weekly usage", "the week is 84% used now",
                 "resets at %s" % m.promo_clock(RW), "claude.ai Settings > Usage", "at once if a limit blocks work",
                 "not shortly before the natural weekly reset"):
        assert part in sent[0], (part, sent[0])
    assert not hook("user-prompt", 6.2)[1] and not hook("post-tool", 20)[1], "once at 24 hours"
    out, sent = hook("post-tool", 27.5)
    assert len(sent) == 1 and "expires in 2h 30m" in json.loads(out)["hookSpecificOutput"]["additionalContext"], out
    assert not hook("user-prompt", 28)[1] and not hook("post-tool", 29.9)[1], "once at 3 hours"
    assert not hook("user-prompt", 31)[1], "not past the deadline"


def reminder_edges():
    promos(resets=[("claude", H(2)), ("codex", H(20), {"used": m.promo_iso(H(-1))})])
    assert len(m.promo_event()) == 1 and m.promo_event() == [], "recorded late: one reminder; none for a used one"
    promos(resets=[("claude", H(2))])
    with mock.patch.object(m, "state_lock", side_effect=m.StateError("busy")):
        assert m.quietly(m.promo_event) is None
    assert len(m.promo_event()) == 1, "a busy lock: the next hook gives it"
    m.PROMO_FILE.write_text("[1", encoding="utf-8")
    assert m.promo_event() == [] and m.promo_windows("claude") == [] and m.promo_text("claude") == ""


check("the reminder: at 24 and 3 hours, once each, in the hook's output and for Telegram", reminders)
check("the reminder: late, used, a busy lock, an unreadable file", reminder_edges)


# ── the command, orch status, the status line and the hooks as programs (the real clock) ────────────────────────────
def orch(*args, data=""):
    r = subprocess.run([sys.executable, ORCH] + list(args), input=data, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                       encoding="utf-8", errors="replace", cwd=str(PROJ), timeout=120)
    return r.returncode, r.stdout + r.stderr


def cli(name, fn):
    try:
        fn()
        print("OK " + name)
    except Exception:
        print("NO " + name + " :: " + traceback.format_exc().replace("\n", " | "))


def flat(text):
    """A status text with its alignment and wrapping gone."""
    return " ".join(str(text).split())


def expect(code, needle, *args, **kw):
    rc, out = orch(*args, **kw)
    assert rc == code and flat(needle) in flat(out) and "Traceback" not in out, (args, rc, out)
    return out


ahead = lambda hours: m.iso(real_now() + dt.timedelta(hours=hours))


def add_list_remove():
    promos()
    expect(0, "No limit promotions recorded", "promo")
    assert not m.PROMO_FILE.exists()
    expect(0, "Claude usage counts ×0.5 from ", "promo", "add", "claude", "--factor", "0.5", "--from",
           "2036-12-21T11:00-08:00", "--until", "2037-01-03T16:00-08:00", "--note", "holiday")     # far ahead: never ended
    entry = stored()["windows"][0]
    assert (entry["from"], entry["until"]) == ("2036-12-21T19:00:00+00:00", "2037-01-04T00:00:00+00:00"), entry
    expect(1, "it overlaps the claude window ×0.5", "promo", "add", "claude", "--factor", "0.25", "--from",
           "2037-01-03T23:00Z", "--until", "2037-02-01T00:00Z")
    expect(0, "Codex usage counts ×2", "promo", "add", "codex", "--factor", "2", "--from", "2036-12-22T00:00Z",
           "--until", "2036-12-23T00:00Z")                     # another provider's may
    expect(0, "Claude", "promo", "add", "claude", "--factor", "0.8", "--from", "2037-01-04T00:00Z", "--until",
           "2037-02-01T00:00Z")                                # it touches the first: no overlap
    expect(0, "Claude usage counts ×0.5", "promo", "add", "claude", "--factor", "0.5", "--from", "2025-01-01",
           "--until", "2025-01-02")
    out = expect(0, " · holiday", "promo", "list")
    assert out.index("×0.8") < out.index("holiday") < out.index("ended"), out          # newest first, ended ones marked
    rows = json.loads(expect(0, "windows", "promo", "--json"))["windows"]
    assert [(r["index"], r["factor"]) for r in rows if r["provider"] == "claude"] == [(1, 0.8), (2, 0.5), (3, 0.5)], rows
    assert rows[-1]["state"] == "ended" and json.loads(orch("promo", "list", "--json")[1])["windows"] == rows
    expect(1, "--index N", "promo", "remove", "claude")
    expect(1, "no usage window 9", "promo", "remove", "claude", "--index", "9")
    expect(0, "Removed: claude ×0.5, 2025-01-01", "promo", "remove", "claude", "--index", "3")
    expect(0, "Removed: codex", "promo", "remove", "codex")
    expect(0, "Removed: claude", "promo", "remove", "claude", "--all")
    assert stored()["windows"] == []
    expect(1, "no usage window", "promo", "remove", "claude", "--all")


def refused():
    promos()
    times = ["--from", "2026-12-21", "--until", "2026-12-22"]
    for bad in ("0", "-1", "nan", "inf"):
        expect(1, "--factor", "promo", "add", "claude", "--factor=" + bad, *times)
    assert orch("promo", "add", "claude", "--factor", "half", *times)[0] == 2
    expect(1, "use claude, not claude/opus", "promo", "add", "claude/opus", "--factor", "0.5", *times)
    expect(1, "claude or codex", "promo", "add", "deepseek", "--factor", "0.5", *times)
    expect(1, "must be after", "promo", "add", "claude", "--factor", "0.5", "--from", "2026-12-22", "--until", "2026-12-21")
    expect(1, "cannot parse time", "promo", "add", "claude", "--factor", "0.5", "--from", "soon", "--until", "2026-12-21")
    expect(1, "already passed", "promo", "reset", "claude", "--by", "2025-01-01")
    expect(1, "--by WHEN", "promo", "reset", "claude")
    assert not m.PROMO_FILE.exists()


def resets():
    promos()
    first, second = ahead(50), ahead(90)
    expect(0, "a free limit reset is available until ", "promo", "reset", "claude", "--by", second)
    expect(0, "claude.ai Settings > Usage", "promo", "reset", "claude", "--by", first, "--note", "gift")
    expect(1, "already recorded", "promo", "reset", "claude", "--by", first)
    expect(0, "is marked used at", "promo", "reset", "claude", "--used")
    assert [bool(r["used"]) for r in stored()["resets"]] == [False, True], stored()        # the earliest deadline
    out = expect(0, "· gift", "promo")
    assert "available" in out and "used " in out, out
    expect(0, "is removed", "promo", "reset", "claude", "--remove")                        # the only unused one
    assert [r["note"] for r in stored()["resets"]] == ["gift"]
    expect(1, "no unused free reset", "promo", "reset", "claude", "--used")
    expect(1, "--at goes with --used", "promo", "reset", "claude", "--by", second, "--at", "10:00")


def daily_resets():
    promos()
    until1, until2 = "2037-01-04T09:00Z", "2037-02-01T09:00Z"
    expect(0, "reset daily about 02:00, until ", "promo", "daily", "codex", "--at", "02:00", "--until", until1,
           "--note", "holiday")
    data = stored()
    assert len(data["daily"]) == 1, data
    d = data["daily"][0]
    assert (d["provider"], d["at"], d["until"], d["note"]) == (
        "codex", "02:00", "2037-01-04T09:00:00+00:00", "holiday"), d
    assert d.get("added"), d
    stamp = m.promo_stamp(m.parse_iso(d["until"]))
    expect(0, "codex  daily about 02:00 until %s · holiday" % stamp, "promo", "list")
    rows = json.loads(expect(0, "daily", "promo", "--json"))["daily"]
    assert len(rows) == 1 and rows[0]["provider"] == "codex" and rows[0]["at"] == "02:00" \
        and rows[0]["until"] == m.iso(m.parse_iso(d["until"]).astimezone()) and rows[0]["note"] == "holiday", rows
    expect(0, "reset daily about 03:30, until ", "promo", "daily", "codex", "--at", "3:30", "--until", until2)
    data = stored()
    assert len(data["daily"]) == 1 and data["daily"][0]["at"] == "03:30" and data["daily"][0]["note"] is None, data
    expect(0, "daily about 03:30", "promo", "list")
    expect(0, "usage counts", "promo", "add", "claude", "--factor", "0.5", "--from", "2036-12-21T11:00-08:00",
           "--until", "2037-01-03T16:00-08:00")
    assert len(stored()["daily"]) == 1 and stored()["daily"][0]["at"] == "03:30", stored()
    expect(0, "Removed: claude", "promo", "remove", "claude", "--all")
    assert len(stored()["daily"]) == 1, "another command keeps the daily record when it saves"
    expect(1, "Codex only for now", "promo", "daily", "claude", "--at", "02:00", "--until", until1)
    expect(1, "Codex only for now", "promo", "daily", "claude", "--remove")
    expect(1, "HH:MM", "promo", "daily", "codex", "--at", "25:00", "--until", until1)
    expect(1, "HH:MM", "promo", "daily", "codex", "--at", "soon", "--until", until1)
    expect(1, "must lie ahead", "promo", "daily", "codex", "--at", "02:00", "--until", "2020-01-01")
    expect(1, "--at HH:MM --until WHEN", "promo", "daily", "codex", "--at", "02:00")
    assert len(stored()["daily"]) == 1, "the refused commands changed nothing"
    expect(0, "daily reset is removed", "promo", "daily", "codex", "--remove")
    assert stored()["daily"] == [], stored()
    expect(1, "no daily reset", "promo", "daily", "codex", "--remove")
    out = expect(0, "No limit promotions", "promo")
    assert "daily about" not in out, out


def daily_old_file():
    with contextlib.suppress(FileNotFoundError):
        m.PROMO_FILE.unlink()
    m.write_json(m.PROMO_FILE, {"version": 1, "windows": [], "resets": []})     # a file from before daily
    assert m.promo_daily("codex") is None
    expect(0, "No limit promotions recorded", "promo")
    rows = json.loads(expect(0, "daily", "promo", "--json"))
    assert rows["daily"] == [] and rows["windows"] == [] and rows["resets"] == [], rows
    expect(0, "Claude", "promo", "reset", "claude", "--by", ahead(30))
    assert stored().get("daily") == [], stored()
    expect(0, "daily about 02:00", "promo", "daily", "codex", "--at", "02:00", "--until", ahead(30))
    assert len(stored()["daily"]) == 1, stored()


def unreadable():
    for text in ("{not json", "[]", '{"windows": [{"provider": "claude"}]}', '{"resets": 5}',
                 '{"daily": 5}', '{"daily": [{"provider": "codex"}]}'):
        m.PROMO_FILE.write_text(text, encoding="utf-8")
        for args in (["promo"], ["promo", "reset", "claude", "--by", ahead(9)], ["promo", "remove", "claude", "--all"]):
            expect(1, "cannot read", *args)
        assert m.PROMO_FILE.read_text(encoding="utf-8") == text, "an unreadable file is left as it is"
        expect(0, "Claude subscription", "status")
        expect(0, "week 40%", "statusline", data=LINE)
        assert "Traceback" not in expect(0, "", "hook", "user-prompt", data='{"session_id": "pm-2"}')


LINE = json.dumps({"session_id": "pm-2", "model": {"display_name": "Opus 5.6"}, "rate_limits": {
    "five_hour": {"used_percentage": 20, "resets_at": int(real_now().timestamp()) + 9000},
    "seven_day": {"used_percentage": 40, "resets_at": int(real_now().timestamp()) + 300000}}})


def shown():
    m.write_json(m.USAGE_SNAPSHOT, {})
    promos([("claude", 0.5, real_now() - dt.timedelta(hours=1), real_now() + dt.timedelta(hours=300))],
           [("claude", real_now() + dt.timedelta(hours=60)), ("codex", real_now() + dt.timedelta(hours=60))])
    expect(0, "Claude subscription limits not measured yet offer usage counts ×0.5 until ", "status")
    out = expect(0, " · ×0.5 · ↺ free reset by ", "statusline", data=LINE)
    before = m.PROMO_FILE.read_bytes()
    assert out.startswith("Claude Opus 5.6 · 5h 20%") and "week 40%" in out, out
    out = expect(0, "free limit reset available until ", "hook", "session-start", data='{"session_id": "pm-3"}')
    block = flat(next(b for b in out.split("\n\n") if "Claude subscription" in b.split("\n")[0]))
    assert "5-hour window 20% " in block and "offer usage counts ×0.5 until " in block, block
    assert "free limit reset available until " in block and " · claude.ai Settings > Usage" in block, block
    assert "Codex subscription limits not measured yet offer free limit reset" in flat(out), out
    expect(0, "offer usage counts ×0.5", "budget")
    assert m.PROMO_FILE.read_bytes() == before, "showing changes nothing"
    promos()
    out = orch("status")[1] + orch("statusline", data=LINE)[1]
    assert "usage counts" not in out and "×" not in out and "free reset" not in out, out


cli("orch promo add, list, remove: UTC in the file, newest first, an overlap refused", add_list_remove)
cli("orch promo refuses a bad factor, provider, time and a passed deadline", refused)
cli("orch promo reset: several deadlines, --used, --remove", resets)
cli("orch promo daily: record, replace, list, --json, refuse Claude and bad times, remove", daily_resets)
cli("orch promo daily: an old file without the key, other commands keeping it", daily_old_file)
cli("orch status, the session start, orch budget and the status line show the offers", shown)
cli("an unreadable file: an error in orch promo, no promotion elsewhere", unreadable)
PROMOTIONS_TEST
); pm_rc=$?
while IFS= read -r pm_line; do
  pm_line=${pm_line%$'\r'}
  case "$pm_line" in
    "OK "*) ok "${pm_line#OK }" ;;
    "NO "*) bad "${pm_line#NO }" ;;
    "") ;;
    *) printf '%s\n' "$pm_line" ;;
  esac
done <<<"$pm_out"
[[ $pm_rc -eq 0 ]] && ok "promotion checks completed" || bad "promotion checks aborted (rc=$pm_rc)"
