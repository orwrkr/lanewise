# needs:
echo "── plan credits: runs in progress, a forecast past the reset, never below zero, the pace both expiring need"
# The forecast, the blocks, the pace and the reminders run in process on a fixed clock with hand-made snapshots and
# records; the commands (orch promo, orch profile, orch status, orch run claude-sdk with a fake Agent SDK runner, the
# hooks) run on the real clock in a home of their own. Emits OK/NO lines, turned into checks below.
cf_out=$($PY -B - "$(native "$PLUGIN/bin/orch")" "$(native "$T/c58")" "$(native "$(command -v "$PY")")" <<'CREDITS_TEST'
import datetime as dt
import importlib.machinery
import importlib.util
import io
import json
import os
import subprocess
import sys
import time
import traceback
from contextlib import redirect_stdout
from pathlib import Path
from unittest import mock

try:
    sys.stdout.reconfigure(encoding="utf-8", errors="replace")
except Exception:
    pass

ORCH, BASE, PYTHON = sys.argv[1], Path(sys.argv[2]), sys.argv[3]
HOME, PROJ = BASE / "home", BASE / "proj"
for d in (HOME, PROJ):
    d.mkdir(parents=True)
RUNNER = BASE / "fake_sdk_runner.py"
RUNNER.write_text('''import json, os, sys, time
sys.stdin.read()
emit = lambda o: print(json.dumps(o), flush=True)
if os.environ.get("FAKE_REFUSE"):
    emit({"type": "result", "subtype": "success", "is_error": True, "num_turns": 1, "duration_ms": 10,
          "result": "Credit balance is too low", "assistant_errors": ["billing_error"]})
    sys.exit(0)
for n in range(int(os.environ.get("FAKE_STEPS", "1"))):
    emit({"type": "assistant", "error": None, "message": {"id": "m%d" % n, "model": "claude-sonnet-5-5", "content": [],
          "usage": {"input_tokens": int(os.environ.get("FAKE_IN", "1000")), "output_tokens": 0}}})
    time.sleep(float(os.environ.get("FAKE_SLEEP", "0")))
emit({"type": "result", "subtype": "success", "is_error": False, "num_turns": 1, "duration_ms": 10,
      "result": "STATUS: DONE", "usage": {"input_tokens": 1000, "output_tokens": 0},
      "modelUsage": {"claude-sonnet-5-5": {"inputTokens": 1000, "outputTokens": 0}}, "assistant_errors": []})
''', encoding="utf-8")
os.environ.update(ORCH_HOME=str(HOME), ORCH_PROJECT_DIR=str(PROJ), CODEX_HOME=str(BASE / "codex"), ORCH_BALANCE="off",
                  CLAUDE_CONFIG_DIR=str(BASE / "claude"), PYTHONIOENCODING="utf-8", ORCH_AGENT_SDK_PYTHON=PYTHON,
                  ORCH_AGENT_SDK_RUNNER=str(RUNNER))
for name in ("ORCH_PROFILES", "ORCH_USAGE_LOG", "ORCH_LEAD", "ORCH_WORKER", "CLAUDE_CODE_SESSION_ID"):
    os.environ.pop(name, None)
loader = importlib.machinery.SourceFileLoader("credits_orch", ORCH)
m = importlib.util.module_from_spec(importlib.util.spec_from_loader("credits_orch", loader))
loader.exec_module(m)
real_now = m.now

M = dt.datetime(2026, 11, 18, 12, 0).astimezone()               # Wednesday noon, local: the measurement
H = lambda hours: M + dt.timedelta(hours=hours)
RW, OLD = H(48), H(-120)                                        # this week resets on Friday noon
MAIN = [(-170, 50, OLD), (-130, 56, OLD), (-100, 10, RW), (-24, 40, RW)]    # 62 points in 7 days, 56% used now
SCOPE = "claude-sdk@credits"
CFG = dict(m.BUDGET_DEFAULTS)


def flat(text):
    return " ".join(str(text).split())


def check(name, fn):
    try:
        fn()
        print("OK " + name)
    except Exception:
        print("NO " + name + " :: " + traceback.format_exc().replace("\n", " | "))


def near(got, want, eps=1e-6):
    assert got is not None and abs(got - want) < eps, (got, want)


def snapshot(samples=MAIN, used=56, reset=RW, at=M, five=None, value=None):
    snap = {"updated": m.iso(at), "source": "statusline",
            "seven_day": {"used": float(used), "resets_at": m.iso(reset), "updated": m.iso(at)},
            "week_history": [[m.iso(H(h)), float(u), m.iso(r)] for h, u, r in samples], "history": []}
    if five is not None:
        snap["five_hour"] = {"used": float(five), "resets_at": m.iso(H(2)), "updated": m.iso(at)}
    if value is not None:                     # the value of a week point and the burn of a task, as kept
        snap["week_value"] = {"at": m.iso(at), "usd": value[0], "task_usd_h": value[1]}
    m.write_json(m.USAGE_SNAPSHOT, snap)
    return snap


def clear(*paths):
    for p in paths:
        if Path(p).exists():
            Path(p).unlink()


def promo(resets=()):
    """Free resets: (deadline, planned or None)."""
    m.write_json(m.PROMO_FILE, {"version": 1, "windows": [], "resets": [
        {"provider": "claude", "by": m.promo_iso(by), "used": None, "reminded": [],
         "planned": m.promo_iso(p) if p else None} for by, p in resets]})


def rate(points_a_week):
    return lambda *a, **k: (points_a_week / 10080.0, "the last 7 d")


def record(ago_hours, cost, label=SCOPE):
    return {"label": label, "project": "", "cost": cost, "ts": H(-ago_hours).isoformat(), "sid": None}


def fixed(fn, records=(), credits=(100.0, 1)):
    """Run fn on the fixed clock, the plan credits of SCOPE as `credits` (cycle day 1: the period ends Dec 1, 00:00
    UTC, 12½ days ahead) and the spend records given."""
    with mock.patch.object(m, "now", return_value=M), \
            mock.patch.object(m, "scope_credits", lambda s: credits if s == SCOPE else (None, None)), \
            mock.patch.object(m, "credit_scopes", lambda where: [SCOPE]), \
            mock.patch.object(m, "spend_cache_update", lambda: (list(records), False)):
        return fn()


D1 = dt.datetime(2026, 12, 1, tzinfo=dt.timezone.utc).astimezone().strftime("%b %d")   # the period's end, local


# ── a planned free reset ends the week ───────────────────────────────────────────────────────────────────────────────
def planned_week():
    snapshot(five=10)
    clear(m.PROMO_FILE)
    with mock.patch.object(m, "now", return_value=M):
        assert m.week_end(m.read_json(m.USAGE_SNAPSHOT, {})) == (RW, False)
        natural = m.window_projection(m.read_json(m.USAGE_SNAPSHOT, {}), "seven_day", 7)
        promo([(H(30), H(20))])
        snap = m.read_json(m.USAGE_SNAPSHOT, {})
        assert m.promo_planned("claude") == H(20) and m.week_end(snap) == (H(20), True)
        planned = m.window_projection(snap, "seven_day", 7)
        near(planned, 56 + 62 / 168.0 * 20, 1e-6)
        assert natural > planned, (natural, planned)
        unused = m.week_unused_share(snap, CFG)
        assert unused[1] == H(20) and unused[2] and unused[0] > 30, unused
        text = flat(m.status_text([m.claude_block(PROJ)[1]], width=None))
        assert "≈%d%% by Thu 08:00" % m.pct(planned) in text, text
        assert "week end the week ends at the planned reset Thu 08:00 (a free reset, orch promo); the natural reset is " \
            "Fri 12:00" in text, text
        for line in m.status_html([m.claude_block(PROJ)[1]]).split("\n"):
            assert line.startswith("→") or len(line.replace("<b>", "").replace("</b>", "")) <= 40, line
        assert "\nweek ends at planned reset Thu 08:00\n" in m.status_html([m.claude_block(PROJ)[1]])
        assert "would expire unused at the planned free reset (Thu 08:00)" in text, text
        assert "↺ free reset planned Thu 08:00" in m.promo_marks("claude"), m.promo_marks("claude")
        assert "week 56% → ≈63% by Thu" in m.claude_status_line(PROJ, "Claude"), m.claude_status_line(PROJ, "Claude")
        promo([(H(30), H(-1))])                                 # a plan that has passed is no plan
        assert m.promo_planned("claude") is None and m.week_end(snap) == (RW, False)
        promo([(H(10), None)])
        assert m.promo_planned("claude") is None
    clear(m.PROMO_FILE)


check("a planned free reset ends the week for the forecast: projection, the unused share, the rows, the marks", planned_week)


# ── the credits forecast looks past the week's reset ────────────────────────────────────────────────────────────────
def tight_rule():
    """One rule of a TIGHT week (week_margin): by cases; then the credits' forecast against the Claude block. For a
    grid of paces, reserves, planned free resets and usage windows, the Claude block of every later moment, given a
    measurement on the forecast's line, says TIGHT exactly inside claude_tight_stretches."""
    week = dt.timedelta(days=7)
    nat = RW
    for used, projected, reserve, into_h, end_h, tight in (
            (95, 95, 10, 12, 0, True),              # the used share at the cap less the reserve: at any hour
            (50, 120, 10, 12, 0, False),            # the projection counts from the week's 24th hour
            (50, 120, 10, 24, 0, True),
            (50, 92, 10, 24, 0, True),              # 6 days left: the reserve is 8.6, the cap 91.4
            (50, 92, 10, 100, 0, False),            # 68 hours left: the reserve is 4, the cap 96
            (50, 98.5, 10, 160, 0, False),          # the reserve never under 1 point
            (50, 99, 10, 160, 0, True),
            (50, 99.5, 0, 160, 0, False),           # a reserve of 0 stays 0
            (50, 100, 0, 160, 0, True),
            (50, 97, 10, 100, 0, True),
            (50, 97, 10, 100, -48, False)):         # a planned reset 48 hours earlier: the reserve shrinks toward it
        t = nat - week + dt.timedelta(hours=into_h)
        got = m.week_margin(used, projected, reserve, nat + dt.timedelta(hours=end_h), nat, t) >= 0
        assert got == tight, (used, projected, reserve, into_h, end_h)

    def run(points, reserve, planned, window, until_h):
        """Compare over the grid of times; → the stretches."""
        per_min = points / 10080.0
        m.write_json(m.PROMO_FILE, {"version": 1, "resets": [] if planned is None else [
            {"provider": "claude", "by": m.promo_iso(H(planned + 10)), "used": None, "reminded": [],
             "planned": m.promo_iso(H(planned))}], "windows": [] if window is None else [
            {"provider": "claude", "from": m.promo_iso(H(window[0])), "until": m.promo_iso(H(window[1])),
             "factor": window[2]}]})

        def minutes(a, b):                         # the time from a to b, a window's part at its factor
            plain = (b - a).total_seconds()
            if window is not None:
                inside = max((min(b, H(window[1])) - max(a, H(window[0]))).total_seconds(), 0.0)
                plain += inside * (window[2] - 1)
            return plain / 60.0

        def line(t):                               # (the share at t, the natural reset of its week) on the forecast
            start, base, natural = M, 56.0, RW
            while t >= natural:
                start, base, natural = natural, 0.0, natural + week
            if planned is not None and start < H(planned) <= t:
                start, base = H(planned), 0.0
            return base + per_min * minutes(start, t), natural

        cfg = dict(CFG, week_reserve=reserve)
        with mock.patch.object(m, "week_rate", lambda *a, **k: (per_min, "the last 7 d")), \
                mock.patch.object(m, "budget_settings", lambda where=None: cfg):
            snapshot(samples=[])
            with mock.patch.object(m, "now", return_value=M):
                stretches, known = m.claude_tight_stretches(H(until_h), PROJ)
            assert known and all(a < b for a, b in stretches), stretches
            assert all(b < c for (_, b), (c, _) in zip(stretches, stretches[1:])), stretches
            edges = [e for s in stretches for e in s]
            t = M
            while t < H(until_h):
                if all(abs((t - e).total_seconds()) > 180 for e in edges):
                    used, natural = line(t)
                    snapshot(samples=[], used=used, reset=natural, at=t)
                    with mock.patch.object(m, "now", return_value=t):
                        block = m._claude_block(PROJ)[0] == "tight"
                    inside = any(a <= t < b for a, b in stretches)
                    assert block == inside, (points, reserve, planned, window, t, used, stretches)
                t += dt.timedelta(hours=4, minutes=7)
        return stretches

    assert run(62, 10, None, None, 300) == [], "62 points a week never come near the cap"
    got = run(95, 10, None, None, 400)             # this week ≈83%; each later one 95%: TIGHT while the reserve is 5+
    assert [(a, b) for a, b in got] == [(RW + dt.timedelta(hours=24), RW + dt.timedelta(hours=84)),
                                        (RW + dt.timedelta(hours=192), RW + dt.timedelta(hours=252))], got
    got = run(130, 10, None, None, 400)            # a week that would run out: TIGHT from its 24th hour to its end
    assert got[0] == (RW + dt.timedelta(hours=24), RW + week), got
    assert run(200, 10, None, None, 300)[0][0] == M, "TIGHT now"
    got = run(400, 10, 20, None, 200)              # TIGHT until the planned reset, then from 0%: 66% by Friday
    assert got[0] == (M, H(20)) and got[1][0] == RW + dt.timedelta(hours=24), got
    got = run(130, 10, 108, None, 400)             # planned for the next week: that week ends there, and restarts
    assert got and got[0][0] == RW + week + dt.timedelta(hours=24), got
    run(130, 10, 20, None, 300)
    run(95, 10, None, (40, 100, 0.5), 400)         # usage counts half across the reset
    run(150, 10, None, (-10, 30, 2.0), 300)
    assert run(95, 0, None, None, 300) == []       # no reserve: 95% is not TIGHT
    run(110, 3, None, None, 300)
    run(99, 25, 30, (10, 60, 0.5), 400)
    clear(m.PROMO_FILE)
    snapshot()
    with mock.patch.object(m, "now", return_value=M):
        with mock.patch.object(m, "week_rate", rate(95)):
            fresh = m.claude_tight_stretches(H(300), PROJ)
            snapshot(at=H(-2))                                    # two hours old: still this week, a lower bound
            assert m.claude_tight_stretches(H(300), PROJ) == fresh and fresh[0], "an old measurement of this week holds"
            assert m.claude_tight_stretches(RW + dt.timedelta(hours=20), PROJ) == ([], True), "the credits end before it"
            snapshot(at=H(-30), reset=H(-1))                      # its week has reset: it says nothing of this one
            assert m.claude_tight_stretches(H(300), PROJ) == ([], False), "a measurement past its reset: no forecast"
        snapshot([(-2, 1, H(165))], used=2, reset=H(165))
        assert m.claude_tight_stretches(H(300), PROJ) == ([], False), "a thin estimate: no forecast"
        clear(m.USAGE_SNAPSHOT)
        assert m.claude_tight_stretches(H(300), PROJ) == ([], False), "no week: no forecast"
        snapshot()
        with mock.patch.object(m, "profile_key", lambda *a, **k: "SOME_KEY"):
            assert m.claude_tight_stretches(H(300), PROJ) == ([], False), "Claude bills a key"


def past_reset():
    snapshot()
    records = [record(240, 10.0)]                                 # $10 ten days ago: $1 a day, 12½ days to go
    f = fixed(lambda: m.credits_forecast(SCOPE, PROJ), records)
    assert f["state"] == "surplus" and f["cause"] == "past" and f["tight_at"] is None, f
    near(f["expire"], 90 - (f["end"] - M).total_seconds() / 86400.0, 1e-3)
    text = flat(m.status_text(fixed(lambda: m.credits_blocks(PROJ), records), width=None))
    assert "🔵 Claude plan credits — SURPLUS" in text and "why no TIGHT Claude expected before " + D1 + ": after the " \
        "week's reset they have no use left" in text and "→ give Claude work to orch run claude-sdk" in text, text
    assert m.credits_tag(f) == "SURPLUS: no TIGHT Claude expected before %s, ≈$%.0f would expire" % (D1, f["expire"]), m.credits_tag(f)
    html = fixed(lambda: m.status_html(m.credits_blocks(PROJ)), records)
    assert "no TIGHT Claude before " + D1 in html, html
    with mock.patch.object(m, "week_rate", rate(95)):
        snapshot(value=(5.0, 20.0))                               # a task $20 an hour: ≈8 TIGHT hours could use it all
        f = fixed(lambda: m.credits_forecast(SCOPE, PROJ), records)
        assert f["state"] == "keep" and f["cause"] == "tight_at" and f["tight_at"] > RW, f
        near(f["need"], f["tight_h"] * 20.0)
        text = flat(m.status_text(fixed(lambda: m.credits_blocks(PROJ), records), width=None))
        assert "keep them for the TIGHT Claude week expected from" in text, text
        snapshot()                      # no burn of a task: the credits' own pace, $1 a day, prices the TIGHT hours
        f = fixed(lambda: m.credits_forecast(SCOPE, PROJ), records)
        assert f["state"] == "surplus" and f["cause"] == "beyond", f      # at their own pace the hours draw no more
        near(f["need"], f["tight_h"] / 24.0)
        for value in ((5.0, 20.0), None):         # the verdict does not change with the measurement's age in its week
            got = []
            for at in (M, H(-2), H(-20)):
                snapshot(at=at, value=value)
                f = fixed(lambda: m.credits_forecast(SCOPE, PROJ), records)
                got.append((f["state"], f["cause"], f["tight_at"], round(f["need"] or 0, 6)))
            assert len(set(got)) == 1, got
    clear(m.USAGE_SNAPSHOT)                                       # no forecast: the period's last week decides
    f = fixed(lambda: m.credits_forecast(SCOPE, PROJ), records)
    assert f["state"] == "keep" and f["cause"] is None, f
    f = fixed(lambda: m.credits_forecast(SCOPE, PROJ, past=False), records)
    assert f["state"] == "keep", "past=False asks no Claude forecast"


def assumed_reset():
    """The Dec 25 shape: 85% measured 10 hours ago, a free reset planned 3 hours ago, Claude idle since. The
    measurement is from before the reset: the forecast counts the week from 0% at the planned time, at the usual pace,
    and says the reset is assumed; a measurement after it ends the assumption."""
    clear(m.PROMO_FILE)
    snapshot(used=85, reset=H(40), at=H(-10), five=10)
    promo([(H(20), H(-3))])
    with mock.patch.object(m, "now", return_value=M), mock.patch.object(m, "week_rate", rate(95)):
        snap = m.read_json(m.USAGE_SNAPSHOT, {})
        assert m.week_assumed(85.0, H(40), H(-10)) == (0.0, H(-3), H(-3))
        assert m.claude_tight_stretches(H(40), PROJ) == ([], True), "not TIGHT before the week's end from 85%"
        near(m.window_projection(snap, "seven_day", 7), 95 / 168.0 * 43, 1e-6)
        mode, block = m.claude_block(PROJ)
        text = flat(m.status_text([block], width=None))
        assert mode != "tight", text
        assert "week 0% from 09:00 (assumed), ≈24% by Fri 04:00" in text, text
        assert "week reset assumed, not measured: a free reset counts as used at 09:00 (as planned, or as marked); the " \
            "last measurement (85%, 10h ago) is from before it" in text, text
        for line in m.status_html([block]).split("\n"):
            assert line.startswith("→") or len(line.replace("<b>", "").replace("</b>", "")) <= 40, line
        line = m.claude_status_line(PROJ, "Claude")
        assert "week 0%" in line and "↺ reset assumed 09:00" in line, line
        snapshot(used=5, reset=H(40), at=H(-1), five=10)                # measured after the reset: no assumption
        assert m.week_assumed(5.0, H(40), H(-1)) == (5.0, H(-1), None)
        assert "assumed" not in m.status_text([m.claude_block(PROJ)[1]], width=None)
        snapshot(used=85, reset=H(40), at=H(-10), five=10)              # marked used before the measurement: shown
        data = m.read_json(m.PROMO_FILE, {})
        data["resets"][0]["used"] = m.promo_iso(H(-12))
        m.write_json(m.PROMO_FILE, data)
        assert m.week_assumed(85.0, H(40), H(-10))[2] is None
        data["resets"][0].update(used=m.promo_iso(H(-5)), planned=None)     # marked used after it: 0% from then
        m.write_json(m.PROMO_FILE, data)
        assert m.week_assumed(85.0, H(40), H(-10)) == (0.0, H(-5), H(-5))
        # when a free reset counts as used: the time it is marked used, else the time planned once it has passed
        for planned, used, since, want in ((-3, None, -10, -3), (-3, None, -2, None), (5, None, -10, None),
                                           (-3, -12, -10, None), (None, -5, -10, -5), (-3, -6, -10, -6),
                                           (None, -5, -4, None), (None, None, -10, None)):
            m.write_json(m.PROMO_FILE, {"version": 1, "windows": [], "resets": [{
                "provider": "claude", "by": m.promo_iso(H(20)), "reminded": [],
                "used": m.promo_iso(H(used)) if used is not None else None,
                "planned": m.promo_iso(H(planned)) if planned is not None else None}]})
            got = m.promo_planned_passed("claude", H(since), H(40))
            assert got == (H(want) if want is not None else None), (planned, used, since, got)
        assert m.promo_planned_passed("claude", H(-10), H(-7)) is None, "not at or after the natural reset"
    clear(m.PROMO_FILE, m.USAGE_SNAPSHOT)


def planned_reserve():
    """The week reserve shrinks toward the forecast's end: 85% used, the natural reset in 48 h, a free reset planned
    in 10 h, a 10% reserve, 1.3%/h, the credits ending in 72 h. Toward the planned end the reserve is 1 point and 98%
    stays under the cap: no TIGHT Claude before the credits end, so they are SURPLUS now; the block shows the reserve
    the expiring share used."""
    clear(m.PROMO_FILE)
    snapshot(used=85, reset=H(48), five=10)
    promo([(H(30), H(10))])
    records = [record(240, 10.0)]
    with mock.patch.object(m, "week_rate", lambda *a, **k: (1.3 / 60.0, "the last 7 d")), \
            mock.patch.object(m, "next_cycle_start", lambda day: H(72)), \
            mock.patch.object(m, "cycle_start", lambda day: H(-27 * 24)):
        stretches = fixed(lambda: m.claude_tight_stretches(H(72), PROJ))
        f = fixed(lambda: m.credits_forecast(SCOPE, PROJ), records)
        unused = fixed(lambda: m.week_unused_share(m.read_json(m.USAGE_SNAPSHOT, {}), CFG))
        text = flat(fixed(lambda: m.status_text([m.claude_block(PROJ)[1]], width=None)))
    kept = m.week_reserve(10, H(10), M)
    assert kept == 1.0, kept
    assert stretches == ([], True), stretches
    assert f["state"] == "surplus" and f["cause"] == "past", f
    near(unused[0], 100 - kept - (85 + 1.3 * 10), 1e-6)
    assert "reserve " + m.week_reserve_text(10, kept) in text and "reserve 1% (10% at the start of the week)" in text, text
    clear(m.PROMO_FILE, m.USAGE_SNAPSHOT)


def watch_planned():
    """`orch watch` and the pause question count the week as the status line does. The C1 shape at a fast pace (85%
    measured 10 hours ago, 220 points a week, a free reset planned 3 hours ago) asks nothing: from 0% at the planned
    time the week ends at ≈56%. A reset planned ahead ends the week: the question, its pause and the pause's end early
    go by it."""
    cfg = dict(m.WATCH_DEFAULTS)
    pace = lambda points: (lambda *a, **k: [(points / 10080.0, "the last 7 d", 10000)])
    watch = lambda: m.watch_week(m.read_json(m.USAGE_SNAPSHOT, {}), m.usage_window(
        m.read_json(m.USAGE_SNAPSHOT, {}), "seven_day"), cfg)
    clear(m.PROMO_FILE, m.WATCH_FILE)
    snapshot(used=85, reset=H(40), at=H(-10), five=10)
    promo([(H(20), H(-3))])
    with mock.patch.object(m, "now", return_value=M), mock.patch.object(m, "week_rates", pace(220)):
        item = watch()
        assert not item["risk"] and item["used"] == 0.0 and item["reset"] == H(40), item
        assert item["used_text"] == "0% used (reset assumed 09:00)", item
        near(item["projected"], 220 / 168.0 * 43)
        near(item["projected"], m.window_projection(m.read_json(m.USAGE_SNAPSHOT, {}), "seven_day", 7))
        assert m.watch_risks(settings=cfg) == [], m.watch_risks(settings=cfg)
    snapshot(used=96, reset=H(48), five=10)
    promo([(H(30), H(10))])
    with mock.patch.object(m, "now", return_value=M), mock.patch.object(m, "week_rates", pace(50.4)):
        item = watch()                                             # 99% by the planned end, 110% by the natural one
        assert not item["risk"] and item["reset"] == H(10), item
        near(item["projected"], 99.0)
    with mock.patch.object(m, "now", return_value=M), mock.patch.object(m, "week_rates", pace(168)), \
            mock.patch.object(m, "session_id", lambda: "watch-1"):
        item = watch()
        assert item["risk"] and item["reset"] == H(10) and item["tie"] == m.iso(H(48)), item
        near(item["projected"], 106.0)
        text = flat(m.watch_question(m.watch_risks(settings=cfg)))
        assert "resets at 22:00" in text and "pause this session until 22:00" in text, text
        with redirect_stdout(io.StringIO()):
            m.watch_answer("pause")
        answer = m.read_json(m.WATCH_FILE, {})["sessions"]["watch-1"]["answer"]
        assert m.parse_iso(answer["until"]) == H(10) and not m.watch_reset_early(answer), answer
        snapshot(used=5, reset=H(48), five=10)
        assert m.watch_reset_early(answer), "the share fell: the reset was used before its planned time"
        snapshot(used=96, reset=H(48 + 168), five=10)
        assert m.watch_reset_early(answer), "a later week"
    clear(m.PROMO_FILE, m.USAGE_SNAPSHOT, m.WATCH_FILE)


check("orch watch and the pause question as the status line: a planned reset ends the week, a passed one is assumed",
      watch_planned)
check("one rule of a TIGHT week: the Claude block of a later moment says TIGHT exactly in the forecast's stretches",
      tight_rule)
check("a planned free reset that has passed since the measurement: the week from 0% then, assumed and said so",
      assumed_reset)
check("the week reserve toward a planned reset's end, in the TIGHT forecast and the block alike", planned_reserve)
check("plan credits: SURPLUS now when no TIGHT Claude is expected before they expire, else kept for it, and why", past_reset)


def tight_short():
    """The credits end in 3 days with $60 left; the week is at 97%, resets in 20 h and is TIGHT until then. Its 20
    hours can use ≈$40 at a task's $2 an hour, $36.67 more than the credits' own pace draws in them; of the $48 the
    pace would leave, the rest has no use: SURPLUS now."""
    clear(m.PROMO_FILE)
    snapshot(used=97, reset=H(20), value=(5.0, 2.0))
    records = [record(240, 40.0)]                                 # $4 a day: ≈$12 more by the end
    with mock.patch.object(m, "week_rate", lambda *a, **k: (0.2 / 60.0, "the last 7 d")), \
            mock.patch.object(m, "next_cycle_start", lambda day: H(72)), \
            mock.patch.object(m, "cycle_start", lambda day: H(-27 * 24)):
        stretches = fixed(lambda: m.claude_tight_stretches(H(72), PROJ))
        f = fixed(lambda: m.credits_forecast(SCOPE, PROJ), records)
        text = flat(m.status_text(fixed(lambda: m.credits_blocks(PROJ), records), width=None))
        html = flat(fixed(lambda: m.status_html(m.credits_blocks(PROJ)), records))
    assert stretches == ([(M, H(20))], True), stretches           # the next week, at 34 points, is not TIGHT
    assert f["state"] == "surplus" and f["cause"] == "beyond", f
    near(f["tight_h"], 20.0, 1e-6)
    near(f["need"], 40.0, 1e-6)
    near(f["expire"], 60 - 12 - (40 - 4 * 20 / 24.0), 1e-3)
    assert "why the TIGHT Claude expected from " in text and "(≈20 h of it before " in text and "can use ≈$40.00 of " \
        "them; the rest has no use" in text and "🔵 Claude plan credits — SURPLUS" in text, text
    assert m.credits_tag(f).startswith("SURPLUS: ≈$11 beyond what a TIGHT Claude can use would expire"), m.credits_tag(f)
    assert "pace $4.00/day: ≈$11.33 would expire beyond what a TIGHT Claude can use" in text, text
    assert "$4.00/day → ≈$11.33 would expire beyond what a TIGHT Claude can use" in html, html


def verdicts():
    """The credits' verdict by cases: what was spent 10 days ago (so the pace), the TIGHT hours the Claude forecast
    gives (None: no forecast) and what an hour of them can use, a block → state, cause, the money's own state, and what
    would be left over. A surplus needs $1 beyond the reserve left over; TIGHT is a pace that leaves the reserve or
    less."""
    clear(m.LIVE_RUNS_FILE, m.PROMO_FILE)
    m._live_runs_memo.update(at=None, runs=None)

    def verdict(spent, hours, use, blocked=False, last_week=False):
        stretches = ([], False) if hours is None else ([(H(1), H(1 + hours))] if hours else [], True)
        with mock.patch.object(m, "claude_tight_stretches", lambda until, where=None: stretches), \
                mock.patch.object(m, "credits_tight_use", lambda pace: use), \
                mock.patch.object(m, "_blocked_now", lambda scope: blocked):
            if last_week:
                with mock.patch.object(m, "next_cycle_start", lambda day: H(72)), \
                        mock.patch.object(m, "cycle_start", lambda day: H(-27 * 24)):
                    return fixed(lambda: m.credits_forecast(SCOPE, PROJ), [record(240, spent)])
            return fixed(lambda: m.credits_forecast(SCOPE, PROJ), [record(240, spent)])

    days = (verdict(0.0, None, None)["end"] - M).total_seconds() / 86400.0
    at = lambda over: (100 - over) / (1 + days / 10.0)         # the spend that leaves `over` at the period's end
    for row in (
            # spent, TIGHT hours, USD an hour, blocked, the last week → state, cause, gone, left over
            (10.0, 0, None, False, False, "surplus", "past", None, 90 - days),
            (10.0, None, None, False, False, "keep", None, None, 90 - days),
            (10.0, None, None, False, True, "surplus", "week", None, 87.0),
            (10.0, 8, None, False, False, "keep", "tight_at", None, 90 - days),       # nothing to price the hours by
            (10.0, 8, None, False, True, "surplus", "week", None, 87.0),
            (10.0, 8, 20.0, False, False, "keep", "tight_at", None, 90 - days),       # $160: they could use it all
            (10.0, 8, 2.0, False, False, "surplus", "beyond", None, 90 - days - (16 - 8 / 24.0)),
            (10.0, 120, 1 / 24.0, False, False, "surplus", "beyond", None, 90 - days),  # at their own pace: no more
            (10.0, 120, 0.01, False, False, "surplus", "beyond", None, 90 - days),      # under it: never less
            (at(4.01), 0, None, False, False, "surplus", "past", None, 4.01),          # $1 beyond the reserve
            (at(3.99), 0, None, False, False, "keep", None, None, 3.99),
            (at(3.01), 0, None, False, False, "keep", None, None, 3.01),
            (at(3.0) + 0.001, 0, None, False, False, "tight", None, None, None),       # the reserve or less left over
            (87.0, 0, None, False, False, "tight", None, None, 0.0),
            (96.99, 0, None, False, False, "tight", None, None, 0.0),
            (97.0, 0, None, False, False, "used", "reserve", "reserve", None),
            (99.99, 0, None, False, False, "used", "reserve", "reserve", None),
            (100.0, 0, None, False, False, "used", "exhausted", "exhausted", None),
            (130.0, 0, None, False, False, "used", "exhausted", "exhausted", None),
            (10.0, 0, None, True, False, "used", "blocked", None, None),              # a block: the money is there
            (98.0, 0, None, True, False, "used", "blocked", "reserve", None)):
        f = verdict(*row[:5])
        assert (f["state"], f["cause"], f["gone"]) == row[5:8], (row, f)
        if row[8] is not None:
            near(f["expire"], row[8], 1e-6)
        assert f["left"] >= 0 and f["expire"] >= 0, f
    f = verdict(10.0, 8, 2.0)
    near(f["need"], 16.0)
    near(f["tight_h"], 8.0)
    assert f["tight_at"] == H(1), f


def stale_burn():
    """A kept burn of a task prices the TIGHT hours only within a day of its estimate; older, the credits' own pace
    does (a day's spend / 24)."""
    snap = snapshot(value=(5.0, 20.0))
    with mock.patch.object(m, "now", return_value=M):
        near(m.credits_tight_use(24.0), 20.0)
        snap["week_value"]["at"] = m.iso(H(-25))
        m.write_json(m.USAGE_SNAPSHOT, snap)
        near(m.credits_tight_use(24.0), 1.0)
        assert m.credits_tight_use(0.0) is None
    clear(m.USAGE_SNAPSHOT)


check("plan credits: a short TIGHT stretch before they expire keeps only what it can use; the rest is SURPLUS", tight_short)
check("plan credits: the verdict by cases (used, TIGHT, SURPLUS and why, kept), a surplus $1 beyond the reserve", verdicts)
check("plan credits: a kept burn of a task older than a day does not price the TIGHT hours", stale_burn)


# ── runs in progress ────────────────────────────────────────────────────────────────────────────────────────────────
DEAD_PID = None


def dead_pid():
    global DEAD_PID
    if DEAD_PID is None:
        p = subprocess.Popen([sys.executable, "-c", "pass"])
        p.wait()
        DEAD_PID = p.pid
    return DEAD_PID


def fake_run(rid, tokens, pid=None, status=None, label=SCOPE, provider="claude-sdk", project=None, started=None,
             cap=None, adapter=None, extra=None):
    """A run folder with meta.json and usage_live.json, listed in runs_live.json; tokens of Sonnet input ($2 a 1M).
    `adapter`: (pid, started[, start ticks]) of its adapter process, recorded as orch records it (the boot's id and the
    process's start in clock ticks, its own unless given). `extra`: more meta fields."""
    run_dir = PROJ / ".lanewise" / "runs" / rid
    run_dir.mkdir(parents=True, exist_ok=True)
    meta = {"id": rid, "provider": provider, "label": label, "billing": "api", "pid": os.getpid() if pid is None else pid,
            "started": m.iso(started or real_now()), "host": m.run_host(), "platform": sys.platform,
            "cwd": str(PROJ), "model": "sonnet", "session": "s-other"}
    meta.update(m.run_where())
    if status:
        meta["status"] = status
    if adapter:
        meta.update(adapter_pid=adapter[0], adapter_started=m.iso(adapter[1]))
        ident = m.run_identity(adapter[0])
        if ident:
            meta.update(boot_id=ident["boot_id"], adapter_ticks=adapter[2] if len(adapter) > 2 else ident["ticks"])
    meta.update(extra or {})
    m.write_json(run_dir / "meta.json", meta)
    m.write_json(run_dir / "usage_live.json", {"input_tokens": tokens, "output_tokens": 0, "model": "claude-sonnet-5-5"})
    data = m.read_json(m.LIVE_RUNS_FILE, {}) or {}
    data.setdefault("runs", {})[rid] = {"dir": str(run_dir), "label": label, "provider": provider, "model": "sonnet",
                                        "project": project if project is not None else m.canon_path(PROJ),
                                        "started": meta["started"], "session": "s-other", "cap": cap}
    m.write_json(m.LIVE_RUNS_FILE, data)
    m._live_runs_memo.update(at=None, runs=None)


def live(strict=False, own=None):
    """(USD, runs, running) of the runs in progress on SCOPE, as scope_runs lists them."""
    m._live_runs_memo.update(at=None, runs=None)
    runs = m.scope_runs(SCOPE, PROJ, strict=strict, own=own)[1]
    return sum(r[4] for r in runs), len(runs), sum(r[2] == "running" for r in runs)


def pending(strict=False, own=None):
    """(USD, runs) the runs in progress on SCOPE likely still spend, as a start's check (strict) or a display reads."""
    m._live_runs_memo.update(at=None, runs=None)
    return m.live_pending(SCOPE, m.scope_runs(SCOPE, PROJ, strict=strict, own=own)[1], 3.0)


def live_runs():
    clear(m.LIVE_RUNS_FILE, m.USAGE_SNAPSHOT)
    fake_run("run-a", 1000000)                                    # alive: $2.00
    fake_run("run-b", 500000, pid=dead_pid())                    # died, not logged yet: $1.00 spent, not running
    fake_run("run-c", 9000000, status="OK")                       # over and logged: the ledger counts it
    fake_run("run-d", 9000000, label="deepseek")                  # another scope
    with mock.patch.object(m, "scope_credits", lambda s: (100.0, 1) if s == SCOPE else (None, None)):
        usd, n, running = live()
        near(usd, 3.0)
        assert (n, running) == (2, 1), (n, running)
        near(live(own=("run-a", 0.0))[0], 1.0)
    f = fixed(lambda: m.credits_forecast(SCOPE, PROJ), [record(5, 4.0)])
    near(f["spent"], 7.0)
    near(f["left"], 93.0)
    assert f["runs"] == 2 and f["running"] == 1 and f["ask"] and "runs are spending" in f["ask"], f
    text = flat(m.status_text(fixed(lambda: m.credits_blocks(PROJ), [record(5, 4.0)]), width=None))
    assert "running 2 runs, ≈$3.00 so far, counted above (1 of them stopped, not logged yet)" in text, text
    assert "spent $7.00 of $100" in text and "left $93.00 of $100" in text, text
    assert "→ read the Console's figure and type it in: orch balance claude-sdk@credits --set AMOUNT · runs are " \
        "spending and no Console figure of this period is known" in text, text
    cache = {SCOPE: {"amount": 50.0, "currency": "USD", "source": "manual", "at": H(-1).isoformat()}}
    with mock.patch.object(m, "balance_cache", lambda: cache):
        f = fixed(lambda: m.credits_forecast(SCOPE, PROJ), [record(5, 4.0), record(0.5, 2.0)])
    near(f["left"], 50 - 2 - 3)                                    # the Console's figure less the run since and the live
    assert f["ask"] is None, "a fresh figure: nothing to ask"
    with mock.patch.object(m, "balance_cache", lambda: cache):    # a run checking itself counts its own cost, listed
        f = fixed(lambda: m.credits_forecast(SCOPE, PROJ, own=("run-a", 2.5)), [record(5, 4.0)])
    near(f["left"], 50 - 1 - 2.5)                                  # or not: run-a's entry is left out, its cost given
    data = m.read_json(m.LIVE_RUNS_FILE, {})
    assert set(data["runs"]) == {"run-a", "run-b", "run-c", "run-d"}
    m.live_runs_note("run-e", {"dir": str(PROJ / "nowhere"), "label": SCOPE})
    m.live_runs_note("run-e")
    assert set(m.read_json(m.LIVE_RUNS_FILE, {})["runs"]) == {"run-a", "run-b", "run-d"}, "a write drops what is over"


def consumers():
    clear(m.SESSIONS_FILE)
    t = m.iso(real_now())
    m.write_json(m.SESSIONS_FILE, {k: {"seen": t, "since": t, "kind": "executor", "lead": None, "project": "/p"}
                                   for k in ("run:run-a", "run:run-b", "run:run-gone")})
    assert set(m.claude_consumers()) == {"run:run-a"}, "only a run in progress whose process is alive"
    clear(m.SESSIONS_FILE)


def status_line():
    m.write_json(HOME / "profiles.json", {"version": 1, "providers": {"claude-sdk": {"default": "credits", "profiles": {
        "credits": {"key": "ANTHROPIC_CREDITS_KEY", "credits": 100, "cycle_day": 1}}}}})
    with mock.patch.object(m, "scope_credits", lambda s: (100.0, 1) if s == SCOPE else (None, None)):
        items = dict((k, v) for k, _, v in m.spend_status_items(PROJ))
        shown = {s: spent for _, s, spent, _, _ in m.shown_api_scopes(PROJ)[0]}
    assert items[SCOPE].startswith("est. $3.00/$100 (1 running), ") and "Console figure?" in items[SCOPE], items
    near(shown[SCOPE], 3.0)


def sweep():
    swept = m.sweep_orphan_runs()       # run-b: dead, and quiet since its files are backdated
    assert not swept, "its files changed just now: left alone"
    old = time.time() - 600
    for name in ("meta.json", "usage_live.json"):
        os.utime(str(PROJ / ".lanewise" / "runs" / "run-b" / name), (old, old))
    swept = m.sweep_orphan_runs()
    assert [r for r, _ in swept] == ["run-b"], swept
    m._live_runs_memo.update(at=None, runs=None)
    with mock.patch.object(m, "scope_credits", lambda s: (100.0, 1) if s == SCOPE else (None, None)):
        usd, n, running = live()
    near(usd, 2.0)
    assert (n, running) == (1, 1)


def on_credits():
    """The plan credits of SCOPE on the real clock: $100, their period from 10 days ago to 10 days ahead."""
    t = real_now()
    return mock.patch.multiple(m, scope_credits=lambda s: (100.0, 1) if s == SCOPE else (None, None),
                               cycle_start=lambda day, at=None: t - dt.timedelta(days=10),
                               next_cycle_start=lambda day, at=None: t + dt.timedelta(days=10))


def log_run(rid, cost, hours=1.0, ago=0.0, label=SCOPE):
    """The ledger line of a finished run, as cmd_run writes it."""
    assert m.ledger_append({"kind": "run", "id": rid, "provider": "claude-sdk", "label": label, "billing": "api",
                            "project": m.canon_path(PROJ), "cost_usd": cost, "elapsed_s": int(hours * 3600),
                            "status": "OK"}, real_now() - dt.timedelta(hours=ago))


def wipe():
    clear(m.LIVE_RUNS_FILE, m.USAGE_FILE, m.SPEND_CACHE_FILE, m.BALANCE_FILE)
    m._live_runs_memo.update(at=None, runs=None)


def prorated():
    """A run's cost spread over its time: only the share after a moment counts. For the recent pace of both expiring,
    an estimate; no money check rests on it."""
    t = real_now()
    near(m.share_after(t - dt.timedelta(hours=4), t, t - dt.timedelta(hours=1)), 0.25)
    near(m.share_after(None, t, t - dt.timedelta(hours=1)), 1.0)
    near(m.share_after(t - dt.timedelta(hours=1), t, t - dt.timedelta(hours=2)), 1.0)
    near(m.share_after(t - dt.timedelta(hours=4), t - dt.timedelta(hours=2), t - dt.timedelta(hours=1)), 0.0)
    rec = {"kind": "run", "ts": m.iso(t), "elapsed_s": 3600}
    assert abs((m.run_began(rec) - (t - dt.timedelta(hours=1))).total_seconds()) < 1, m.run_began(rec)
    assert m.run_began({"kind": "run", "ts": m.iso(t)}) is None
    wipe()
    with on_credits():
        log_run("run-old", 4.0, hours=4)                          # four hours to now: a quarter in the last one
        log_run("run-then", 8.0, hours=1, ago=3)                  # over three hours ago: none of it
        m.ledger_append({"kind": "run", "id": "run-plain", "provider": "claude-sdk", "label": SCOPE, "billing": "api",
                         "project": m.canon_path(PROJ), "cost_usd": 1.0})          # no span recorded: whole
        fake_run("run-p", 1000000, started=t - dt.timedelta(hours=2))            # $2 over two hours so far
        near(m.recent_spend(SCOPE, PROJ, t - dt.timedelta(hours=1)), 4.0 * 0.25 + 1.0 + 1.0, 0.01)
    wipe()


def counted_once():
    """Every dollar once: a run's dollars are its usage so far while runs_live.json lists it, the ledger's once its
    line is there, at every stage of its life and in whatever order a reader finds the two. The total (scope_spent),
    what is left of the credits and what is left for a run checking itself agree at each stage."""
    run_dir = PROJ / ".lanewise" / "runs" / "run-o"
    gone = dead_pid()

    def stage(listed, alive=True, logged=None, status=None, own=None, other=0):
        """→ (the scope's spend, what is left of $100, runs in progress, of them running)."""
        wipe()
        if other:
            fake_run("run-other", other)
        fake_run("run-o", 1000000, pid=None if alive else gone, status=status)      # $2.00 so far
        if not listed:
            m.live_runs_note("run-o")
        if logged is not None:
            log_run("run-o", logged)
        with on_credits():
            f = m.credits_forecast(SCOPE, PROJ, past=False, own=own)
            total = m.scope_spent(SCOPE, PROJ, own=own)
            near(f["spent"], total)
            near(f["left"], 100.0 - total)
            return round(total, 6), f["runs"], f["running"]

    for kw, want in (
            (dict(listed=True), (2.0, 1, 1)),                                   # running
            (dict(listed=True, alive=False), (2.0, 1, 0)),                      # died, not logged yet
            (dict(listed=True, logged=2.5), (2.5, 0, 0)),                       # logged, still listed: the ledger's
            (dict(listed=True, logged=2.5, status="OK"), (2.5, 0, 0)),          # … and marked over
            (dict(listed=False, logged=2.5, status="OK"), (2.5, 0, 0)),         # over
            (dict(listed=False, logged=2.5), (2.5, 0, 0)),                      # logged and unlisted, not marked yet
            (dict(listed=True, status="KILLED", logged=2.0), (2.0, 0, 0)),      # swept
            (dict(listed=True, own=("run-o", 3.0)), (3.0, 0, 0)),               # checking itself: its own figure
            (dict(listed=False, own=("run-o", 3.0)), (3.0, 0, 0)),              # … listed or not
            (dict(listed=True, own=("run-o", 3.0), logged=3.5), (3.5, 0, 0)),   # … and not again once logged
            (dict(listed=False, own=("run-o", 3.0), logged=3.5, status="OK"), (3.5, 0, 0)),
            (dict(listed=True, other=500000), (3.0, 2, 2)),                     # another run: both
            (dict(listed=True, other=500000, own=("run-o", 3.0)), (4.0, 1, 1)),
            (dict(listed=True, other=500000, logged=2.5), (3.5, 1, 1))):
        assert stage(**kw) == want, (kw, stage(**kw), want)
    # a run of another scope, or of a project with a counter of its own, is not this counter's
    wipe()
    fake_run("run-d", 9000000, label="deepseek")
    fake_run("run-e", 1000000)
    with on_credits():
        near(m.scope_spent(SCOPE, PROJ), 2.0)
    # the sweep logs a dead run once: one the ledger already has (its orch logged it and was gone before it marked
    # it) is only marked, and two sweeps log a run one time
    wipe()
    fake_run("run-o", 1000000, pid=gone)
    old = time.time() - 600
    for name in ("meta.json", "usage_live.json"):
        os.utime(str(run_dir / name), (old, old))
    log_run("run-o", 2.0)
    assert m.sweep_orphan_runs() == [] and m.read_json(run_dir / "meta.json", {}).get("status") == "KILLED"
    assert m.USAGE_FILE.read_text(encoding="utf-8").count('"run-o"') == 1, "not logged again"
    wipe()
    fake_run("run-o", 1000000, pid=gone)
    for name in ("meta.json", "usage_live.json"):
        os.utime(str(run_dir / name), (old, old))
    assert [r for r, _ in m.sweep_orphan_runs()] == ["run-o"] and m.sweep_orphan_runs() == []
    assert m.USAGE_FILE.read_text(encoding="utf-8").count('"run-o"') == 1
    with on_credits():
        near(m.scope_spent(SCOPE, PROJ), 2.0)
    wipe()


def ledger_first():
    """A run the sweep logs gets its ledger line first and its status after it: in between it is in the list and in the
    ledger, never in neither. A line that cannot be written leaves the run as it was, for the next sweep."""
    run_dir = PROJ / ".lanewise" / "runs" / "run-o"
    wipe()
    fake_run("run-o", 1000000, pid=dead_pid())
    old = time.time() - 600
    for name in ("meta.json", "usage_live.json"):
        os.utime(str(run_dir / name), (old, old))
    before = (run_dir / "meta.json").read_bytes()
    seen = []
    real_append = m.ledger_append

    def append(rec, when=None, written=True):
        seen.append(m.read_json(run_dir / "meta.json", {}).get("status"))
        return written and real_append(rec, when)

    def no_write(path, data):
        raise OSError("disk full")

    # the ledger cannot be written, and nothing else either: the run's folder is not touched
    with mock.patch.object(m, "ledger_append", lambda rec, when=None: append(rec, when, False)), \
            mock.patch.object(m, "write_json", no_write):
        assert m.sweep_orphan_runs() == []
    assert seen == [None], "asked for the ledger line before any status: %s" % seen
    assert (run_dir / "meta.json").read_bytes() == before and not m.USAGE_FILE.exists()
    with on_credits():
        near(m.scope_spent(SCOPE, PROJ), 2.0)                   # still counted, from the list
    with mock.patch.object(m, "ledger_append", append):
        assert [r for r, _ in m.sweep_orphan_runs()] == ["run-o"]
    assert seen == [None, None], "the ledger line while the run is still unmarked: %s" % seen
    assert m.read_json(run_dir / "meta.json", {}).get("status") == "KILLED"
    assert m.USAGE_FILE.read_text(encoding="utf-8").count('"run-o"') == 1
    m._live_runs_memo.update(at=None, runs=None)
    with on_credits():
        near(m.scope_spent(SCOPE, PROJ), 2.0)
    wipe()


def console_figure():
    """A Console figure holds what the runs going when it was read had spent by then (kept with it): each of them
    counts only what it spends after it, however unevenly, in progress or logged, the run checking itself included.
    A figure dated back (--at) spreads a run's cost over its time once, when it is stored; a figure stored without
    this (an older orch) counts such runs whole: less left, never more."""
    t = real_now()
    run_dir = PROJ / ".lanewise" / "runs" / "run-o"

    def spend(tokens):
        m.write_json(run_dir / "usage_live.json", {"input_tokens": tokens, "output_tokens": 0,
                                                   "model": "claude-sonnet-5-5"})
        m._live_runs_memo.update(at=None, runs=None)

    def left(own=None):
        m._live_runs_memo.update(at=None, runs=None)
        with on_credits():
            f = m.credits_forecast(SCOPE, PROJ, past=False, own=own)
        assert f["console"], f
        return f["left"]

    for at_h, held, steps in (
            # the figure's age in hours → what it holds of the run ($2 in two hours so far), then what is left of $50
            (0.0, 2.0, ((1000000, None, 50.0), (2500000, None, 47.0), (2500000, ("run-o", 4.0), 48.0),
                        (2500000, 6.0, 46.0))),
            (1.0, 1.0, ((1000000, None, 49.0), (2500000, None, 46.0), (2500000, 6.0, 45.0))),
            (3.0, 0.0, ((1000000, None, 48.0), (2500000, 6.0, 44.0)))):         # read before the run began: all of it
        wipe()
        fake_run("run-o", 1000000, started=t - dt.timedelta(hours=2))
        with on_credits():
            m.balance_store_manual(SCOPE, 50.0, real_now() - dt.timedelta(hours=at_h))
        got = m.balance_cache()[SCOPE].get("held") or {}
        near(got.get("run-o", 0.0), held, 0.01)
        for tokens, then, want in steps:
            spend(tokens)
            if isinstance(then, float):                           # it ends: logged at this cost, unlisted
                log_run("run-o", then, hours=2)
                m.live_runs_note("run-o")
                then = None
            near(left(then), want, 0.01)
    # a run that begins after the figure counts whole; so does one going then when the figure has no `held`
    wipe()
    with on_credits():
        m.balance_store_manual(SCOPE, 50.0, real_now())
    fake_run("run-n", 1000000)
    near(left(), 48.0, 0.01)
    wipe()
    fake_run("run-o", 1000000, started=t - dt.timedelta(hours=2))
    m.write_json(m.BALANCE_FILE, {SCOPE: {"amount": 50.0, "currency": "USD", "source": "manual",
                                          "at": m.iso_precise(real_now() - dt.timedelta(hours=1))}})
    near(left(), 48.0, 0.01)
    log_run("run-o", 6.0, hours=3)
    m.live_runs_note("run-o")
    near(left(), 44.0, 0.01)
    # a figure dated back holds its share of a run that ended since
    wipe()
    log_run("run-then", 8.0, hours=4)                             # four hours to now: half of it before the figure
    with on_credits():
        m.balance_store_manual(SCOPE, 50.0, real_now() - dt.timedelta(hours=2))
    near(m.balance_cache()[SCOPE]["held"]["run-then"], 4.0, 0.01)
    near(left(), 46.0, 0.01)
    wipe()


check("runs in progress: priced from usage_live.json, a dead one counted until logged, a logged one not", live_runs)
check("a Claude executor counts as a consumer only while its run is alive", consumers)
check("the status line: the estimate counts the runs in progress and says how many run", status_line)
check("the sweep logs a dead run of runs_live.json as KILLED, and it leaves the live count", sweep)
check("a run's cost spread over its time, for the recent pace of both expiring", prorated)
check("every dollar once: a run in progress, logged, both or swept counts one time, the run checking itself too",
      counted_once)
check("the sweep writes a run's ledger line before its status; a line that cannot be written leaves the run for the "
      "next sweep", ledger_first)
check("a Console figure holds what the runs going then had spent: each counts only what it spends after it",
      console_figure)


# ── never below zero: the reserve, exhausted and blocked ────────────────────────────────────────────────────────────
def reserve_states():
    clear(m.LIVE_RUNS_FILE)
    m._live_runs_memo.update(at=None, runs=None)
    snapshot()
    f = fixed(lambda: m.credits_forecast(SCOPE, PROJ), [record(240, 97.5)])
    assert f["state"] == "used" and f["cause"] == "reserve" and f["reserve"] == 3, f
    text = flat(m.status_text(fixed(lambda: m.credits_blocks(PROJ), [record(240, 97.5)]), width=None))
    assert "🔴 Claude plan credits — TIGHT (exhausted)" in text and "left ≈$2.50 of $100, all of it the $3 reserve: no new run " \
        "until " + D1 in text and "state at the reserve: no run starts on them, running ones stop" in text, text
    assert m.credits_tag(f).startswith("at the reserve until " + D1 + ", Console figure?"), m.credits_tag(f)
    f = fixed(lambda: m.credits_forecast(SCOPE, PROJ), [record(240, 100.0)])
    assert f["cause"] == "exhausted" and m.credits_tag(f).startswith("exhausted until " + D1), f
    text = flat(m.status_text(fixed(lambda: m.credits_blocks(PROJ), [record(240, 100.0)]), width=None))
    assert "left none: exhausted until " + D1 in text and "$0.00 of $100" not in text, text
    with mock.patch.object(m, "_blocked_now", lambda scope: True):
        f = fixed(lambda: m.credits_forecast(SCOPE, PROJ), [record(240, 96.59)])
        text = flat(m.status_text(fixed(lambda: m.credits_blocks(PROJ), [record(240, 96.59)]), width=None))
    assert f["cause"] == "blocked" and f["ask"] is None and m.credits_tag(f) == "blocked until " + D1, f
    assert "🔴 Claude plan credits — TIGHT (blocked)" in text and "left none: blocked until " + D1 in text, text
    assert "3.41" not in text.replace("spent $96.59", ""), "an estimate is no money while blocked: " + text
    # who blocked them and until when: the operator's disabling leaves the money there and ends on its own day
    def blocked(status, days, source):
        until = m.iso(m.now() + dt.timedelta(days=days)) if days else None
        with mock.patch.object(m, "_blocked_now", lambda scope: {"status": status, "until": until, "source": source}):
            f = m.credits_forecast(SCOPE, PROJ)
            return m.credits_tag(f), flat(m.status_text(m.credits_blocks(PROJ), width=None))
    day = lambda n: (m.now() + dt.timedelta(days=n)).strftime("%b %d")
    tag, text = fixed(lambda: blocked("disabled", 2, "manual"), [record(240, 40.0)])
    assert tag == "disabled until " + fixed(lambda: day(2)), tag
    assert "TIGHT (disabled)" in text and "left $60.00 of $100 until " + D1 in text, text
    assert "state disabled by the operator until " + fixed(lambda: day(2)) in text and "provider (" not in text, text
    tag, text = fixed(lambda: blocked("disabled", None, "manual"), [record(240, 40.0)])
    assert tag == "disabled until cleared" and "disabled by the operator until cleared" in text, (tag, text)
    tag, text = fixed(lambda: blocked("exhausted", 2, "auto"), [record(240, 40.0)])
    assert tag == "blocked until " + fixed(lambda: day(2)) and "left none: blocked until " + fixed(lambda: day(2)) in text \
        and "state blocked by the provider" in text, (tag, text)
    tag, text = fixed(lambda: blocked("exhausted", None, "manual"), [record(240, 40.0)])
    assert tag == "blocked until " + D1 and "state reported as used up by the operator" in text, (tag, text)
    f = fixed(lambda: m.credits_forecast(SCOPE, PROJ), [record(240, 87.0)])
    assert f["state"] == "tight" and f["ask"] == "under 15% left by orch's estimate", f     # $13 at $8.70 a day


def likely():
    m.USAGE_FILE.write_text("".join(json.dumps(r) + "\n" for r in [
        {"kind": "run", "label": SCOPE, "provider": "claude-sdk", "model": "claude-sonnet-5-5", "cost_usd": c,
         "ts": m.iso(real_now() - dt.timedelta(days=d))} for c, d in ((9.0, 40), (2.0, 3), (4.0, 2), (0.0, 1))] + [
        {"kind": "run", "label": SCOPE, "provider": "claude-sdk", "model": "claude-opus-5-5", "cost_usd": 12.0,
         "ts": m.iso(real_now())}]), encoding="utf-8")
    assert m.run_likely_cost(SCOPE, "sonnet") == (3.0, "the average of its last 2 runs on sonnet"), "30 days, priced"
    assert m.run_likely_cost(SCOPE)[0] == 6.0 and m.run_likely_cost("deepseek") is None
    assert m.run_likely(SCOPE, "sonnet", 1.5, 3.0) == (1.5, "its cap --max-usd")
    assert m.run_likely(SCOPE, "sonnet", None, 3.0)[0] == 3.0
    assert m.run_likely(SCOPE, "haiku", None, 5.0) == (10.0, "no recent run on haiku to go by: 2× the reserve")
    assert m.run_likely(SCOPE, "haiku", None, 0.0)[0] == 6.0, "at least twice the default reserve"
    # runs in progress: what each likely still spends (its cap, else its model's average, less its cost so far)
    clear(m.LIVE_RUNS_FILE)
    fake_run("run-x", 500000, cap=4.0)                            # $1 of a $4 cap: $3 more
    fake_run("run-y", 1000000)                                    # $2 of sonnet's $3 average: $1 more
    fake_run("run-z", 9000000, pid=dead_pid())                    # stopped: nothing more
    with mock.patch.object(m, "scope_credits", lambda s: (100.0, 1) if s == SCOPE else (None, None)):
        assert pending() == (4.0, 2), pending()
        near(pending(own=("run-x", 0.0))[0], 1.0)
    cache = {SCOPE: {"amount": 30.0, "currency": "USD", "source": "manual", "at": H(-1).isoformat()}}
    with mock.patch.object(m, "balance_cache", lambda: cache), \
            mock.patch.object(m, "run_likely_cost", lambda scope, model=None: (3.0, "the average")):
        # left 30 − 21 live = $9; the runs in progress likely spend $4 more; a $3 run leaves $2: below the reserve
        refusal = fixed(lambda: m.credits_start(SCOPE, PROJ, (3.0, "the average")))
        assert refusal and "the 2 runs in progress likely spend ≈$4.00 more; this run likely costs ≈$3.00 (the " \
            "average), which does not fit above the $3 reserve" in refusal and "wait for the runs in progress" in \
            refusal, refusal
        assert fixed(lambda: m.credits_start(SCOPE, PROJ, (2.0, "the average"))) is None
    clear(m.USAGE_FILE, m.LIVE_RUNS_FILE)
    m._live_runs_memo.update(at=None, runs=None)


def stops():
    """Why a run stops, the widest reason first: the credits' reserve, then the scope's spend limit, then its own cap.
    Its own cost counts whatever runs_live.json says of it, and the other runs in progress count too."""
    wipe()
    figure = lambda amount: {SCOPE: {"amount": amount, "currency": "USD", "source": "manual", "at": H(-1).isoformat()}}

    def why(left, own, kill_at=None, cap=None, credits=True, listed=False, other=0):
        clear(m.LIVE_RUNS_FILE)
        m._live_runs_memo.update(at=None, runs=None)
        if listed:
            fake_run("run-me", 500000)                            # listed at $1.00: its own figure counts, not this
        if other:
            fake_run("run-other", other)
        with mock.patch.object(m, "balance_cache", lambda: figure(left)):
            return fixed(lambda: m.run_stop_reason(SCOPE, PROJ, "run-me", own, kill_at, cap, credits, H(-4)))

    for kw, want in (
            (dict(left=5.0, own=1.0), None),                                    # $4 left, the reserve is $3
            (dict(left=5.0, own=1.99), None),
            (dict(left=5.0, own=2.0), "reserve"),                               # down to it
            (dict(left=5.0, own=4.0), "reserve"),
            (dict(left=5.0, own=1.0, listed=True), None),                       # listed or not: once
            (dict(left=5.0, own=2.0, listed=True), "reserve"),
            (dict(left=5.0, own=1.0, other=500000), "reserve"),                 # another session's run spent $1 too
            (dict(left=50.0, own=1.0, cap=0.5), "cap"),
            (dict(left=50.0, own=0.4, cap=0.5), None),
            (dict(left=50.0, own=1.0, kill_at=1.0), "limit"),
            (dict(left=50.0, own=0.5, kill_at=1.0), None),
            (dict(left=50.0, own=0.5, kill_at=1.0, other=500000), "limit"),     # the scope's runs together
            (dict(left=50.0, own=1.0, kill_at=1.0, cap=0.5), "limit"),          # both reached: a rerun is refused
            (dict(left=5.0, own=4.0, kill_at=1.0, cap=0.5), "reserve"),
            (dict(left=5.0, own=4.0, cap=0.5), "reserve"),
            (dict(left=5.0, own=4.0, credits=False), None),                     # not on plan credits: no reserve
            (dict(left=5.0, own=4.0, credits=False, cap=0.5), "cap")):
        assert why(**kw) == want, (kw, why(**kw), want)
    assert set(m.RUN_STOP_WORDS) == {"reserve", "limit", "cap"}, m.RUN_STOP_WORDS
    clear(m.LIVE_RUNS_FILE)
    with mock.patch.object(m, "balance_cache", lambda: figure(5.0)):
        text = fixed(lambda: m.run_stop_text("reserve", SCOPE, PROJ, None, "run-me", 4.0))
    assert "came down to their reserve" in text and "≈$1.00 left, reserve $3, every run in progress counted" in text, text
    assert "reached its cap ($0.50, --max-usd)" in m.run_stop_text("cap", SCOPE, PROJ, 0.5), "the cap's own words"
    wipe()


def credits_fallback():
    """Plan credits with no money for a run (at the reserve, used up: by orch's count, or as the provider says, whose
    refusal blocks their key until the period ends) are exhausted for the profile's fallback, which takes over; so is
    a block set by hand. A block that passes by itself (a rate limit, a model at capacity) or lies on the whole
    provider moves nothing. A refusal names the fallback only for credits with no money, not when a run merely does
    not fit."""
    saved = (HOME / "profiles.json").read_text(encoding="utf-8") if (HOME / "profiles.json").exists() else None
    m.write_json(HOME / "profiles.json", {"version": 1, "providers": {"claude-sdk": {"default": "credits", "profiles": {
        "credits": {"key": "ANTHROPIC_CREDITS_KEY", "credits": 100, "cycle_day": 1, "fallback": "spare"},
        "spare": {"key": "ANTHROPIC_SPARE_KEY"}}}}})
    end = real_now() + dt.timedelta(days=9)
    soon = real_now() + dt.timedelta(minutes=15)
    forecast = {"state": "keep", "cause": None, "end": end, "blocked": False}

    def resolved(gone, entry=None):
        """(the profile a run gets, why it is a fallback): the money's state `gone`, an availability entry (key,
        status, until, source)."""
        clear(m.AVAIL_FILE)
        if entry:
            m.set_avail(entry[0], entry[1], entry[2], source=entry[3])
        m._exhaustion_memo.clear()
        with mock.patch.object(m, "credits_forecast", lambda *a, **k: dict(forecast, gone=gone)):
            prof = m.resolve_profile("claude-sdk", PROJ)
        return prof.name, prof.fallback_cause

    try:
        for gone, entry, want in (
                (None, None, ("credits", None)),
                ("reserve", None, ("spare", "reserve")),
                ("exhausted", None, ("spare", "exhausted")),
                (None, (SCOPE, "exhausted", None, "manual"), ("spare", "blocked")),       # set by hand
                (None, (SCOPE, "disabled", None, "manual"), ("spare", "disabled")),
                (None, (SCOPE, "exhausted", end, "auto"), ("spare", "blocked")),          # the provider: used up
                (None, (SCOPE, "exhausted", end + dt.timedelta(days=30), "auto"), ("spare", "blocked")),
                (None, (SCOPE, "exhausted", soon, "auto"), ("credits", None)),            # a rate limit
                (None, (SCOPE, "busy", soon, "auto"), ("credits", None)),                 # a model at capacity
                (None, (SCOPE, "low", None, "manual"), ("credits", None)),
                (None, ("claude-sdk", "exhausted", None, "manual"), ("credits", None)),   # the whole provider
                ("reserve", (SCOPE, "exhausted", soon, "auto"), ("spare", "reserve"))):   # a rate limit, no money
            assert resolved(gone, entry) == want, (gone, entry, resolved(gone, entry), want)
        clear(m.AVAIL_FILE)
        assert m.fallback_cause_text("credits", "reserve") == "credits is at its plan credits' reserve"

        def moved(gone, entry=None):
            """The 💡 event of the move to the fallback."""
            clear(m.AVAIL_FILE, m.SPEND_EVENTS_FILE)
            if entry:
                m.set_avail(*entry[:3], source=entry[3])
            m._exhaustion_memo.clear()
            with mock.patch.object(m, "credits_forecast", lambda *a, **k: dict(forecast, gone=gone)):
                return flat(" ".join(str(e) for e in m.fallback_event()))

        hint = "; a block: orch quota clear " + SCOPE
        for gone, entry, words, hinted in (
                ("exhausted", None, "exhausted", False), ("reserve", None, "at its plan credits' reserve", False),
                (None, (SCOPE, "exhausted", None, "manual"), "blocked", True)):
            text = moved(gone, entry)
            assert "SDK@credits is %s —" % words in text and "a fresh Console figure" in text, (gone, text)
            assert (hint in text) == hinted, (gone, text)
        clear(m.AVAIL_FILE, m.SPEND_EVENTS_FILE)
        m._exhaustion_memo.clear()
        clear(m.LIVE_RUNS_FILE)
        m._live_runs_memo.update(at=None, runs=None)
        note = "Without --profile, Claude SDK@spare (its fallback) takes over."
        for amount, likely, blocked, named in ((2.5, (1.0, "its cap"), False, True), (30.0, (40.0, "its cap"), False, False),
                                               (30.0, (1.0, "its cap"), True, False), (2.5, (1.0, "its cap"), True, True)):
            cache = {SCOPE: {"amount": amount, "currency": "USD", "source": "manual", "at": H(-1).isoformat()}}
            with mock.patch.object(m, "balance_cache", lambda: cache), \
                    mock.patch.object(m, "_blocked_now", lambda scope: blocked):
                refusal = fixed(lambda: m.credits_start(SCOPE, PROJ, likely))
            assert refusal and (note in refusal) == named, refusal
    finally:
        if saved is None:
            clear(HOME / "profiles.json")
        else:
            (HOME / "profiles.json").write_text(saved, encoding="utf-8")
        clear(m.AVAIL_FILE)
        m._exhaustion_memo.clear()


def live_fail_closed():
    """A start's check counts the runs in progress failing closed: runs_live.json that cannot be read refuses it, a
    corrupt one is moved aside and that start refused naming it, a run whose meta.json cannot be read counts at its
    likely cost. The status line's reading stays silent."""
    clear(m.LIVE_RUNS_FILE)
    m._live_runs_memo.update(at=None, runs=None)
    with mock.patch.object(m, "balance_cache", lambda: {}):
        m.LIVE_RUNS_FILE.mkdir()                                  # a file that cannot be read
        try:
            refusal = fixed(lambda: m.credits_start(SCOPE, PROJ, (1.0, "its cap")))
            assert refusal and refusal.startswith("CREDITS_RESERVE") and "cannot read " + str(m.LIVE_RUNS_FILE) in \
                refusal and "the runs in progress cannot be counted" in refusal, refusal
            m._live_runs_memo.update(at=None, runs=None)
            assert m.live_runs() == [], "the status line's reading stays silent"
        finally:
            m.LIVE_RUNS_FILE.rmdir()
        m.LIVE_RUNS_FILE.write_text("{oops", encoding="utf-8")
        backup = Path(str(m.LIVE_RUNS_FILE) + ".corrupt")
        clear(backup)
        with mock.patch.object(m, "_quiet_state", True):          # its warning on stderr: not in the test's output
            refusal = fixed(lambda: m.credits_start(SCOPE, PROJ, (1.0, "its cap")))
        assert refusal and "was corrupt" in refusal and str(backup) in refusal, refusal
        assert backup.exists() and not m.LIVE_RUNS_FILE.exists(), "moved aside"
        assert fixed(lambda: m.credits_start(SCOPE, PROJ, (1.0, "its cap"))) is None, "the next start goes on"
        clear(backup)
        m.LIVE_RUNS_FILE.write_bytes(b"\xff\xfe{")               # not UTF-8: corrupt like any other
        with mock.patch.object(m, "_quiet_state", True):
            m._live_runs_memo.update(at=None, runs=None)
            assert m.live_runs() == [], "the status line's reading stays silent"
            refusal = fixed(lambda: m.credits_start(SCOPE, PROJ, (1.0, "its cap")))
        assert refusal and "was corrupt" in refusal and str(backup) in refusal, refusal
        assert backup.exists() and backup.read_bytes() == b"\xff\xfe{" and not m.LIVE_RUNS_FILE.exists()
        clear(backup)
        m.write_json(m.LIVE_RUNS_FILE, {"version": 1, "runs": {"run-nodir": {     # a label and no folder
            "label": SCOPE, "project": m.canon_path(PROJ), "started": m.iso(real_now()), "cap": 4.0}}})
        m._live_runs_memo.update(at=None, runs=None)
        with mock.patch.object(m, "scope_credits", lambda s: (100.0, 1) if s == SCOPE else (None, None)):
            assert pending(True) == (4.0, 1), m.live_runs(strict=True)
            assert pending() == (0.0, 0) and m.live_runs() == [], "left out elsewhere"
        clear(m.LIVE_RUNS_FILE)
        fake_run("run-u", 0, cap=4.0)                              # alive, its meta.json then unreadable
        (PROJ / ".lanewise" / "runs" / "run-u" / "meta.json").write_text("{bad", encoding="utf-8")
        m._live_runs_memo.update(at=None, runs=None)
        with mock.patch.object(m, "scope_credits", lambda s: (100.0, 1) if s == SCOPE else (None, None)):
            assert pending(True) == (4.0, 1)
            assert pending() == (0.0, 0) and m.live_runs() == [], "left out elsewhere"
            assert live(strict=True) == (0.0, 1, 0), "listed, with no cost known"
        refusal = fixed(lambda: m.credits_start(SCOPE, PROJ, (95.0, "its cap")))
        assert refusal and "the 1 run in progress likely spends ≈$4.00 more" in refusal, refusal
        m.live_runs_note("run-other-end")
        assert "run-u" in m.read_json(m.LIVE_RUNS_FILE, {})["runs"], "kept while it may still spend"
    clear(m.LIVE_RUNS_FILE)
    m._live_runs_memo.update(at=None, runs=None)


def orphan_adapter():
    """POSIX: an adapter whose orch was SIGKILLed runs on in a group of its own; it counts as running, and the sweep
    stops that recorded group (only it), then logs the run once quiet."""
    if m.IS_WINDOWS or m.proc_boot_id() is None:
        return                      # the job object closes with orch and takes the tree; without /proc nothing is stopped
    clear(m.LIVE_RUNS_FILE)
    adapter = subprocess.Popen(["sleep", "120"], start_new_session=True)
    bystander = subprocess.Popen(["sleep", "120"])
    try:
        fake_run("run-orphan", 1000000, pid=dead_pid(), adapter=(adapter.pid, real_now()))
        fake_run("run-reused", 1000000, pid=dead_pid(), adapter=(bystander.pid, real_now() - dt.timedelta(hours=2),
                                                                 m.proc_start_ticks(bystander.pid) - 1))
        states = {r[0]: r[2] for r in m.live_runs()}
        assert states == {"run-orphan": "running", "run-reused": "dead"}, states     # a reused id is not the adapter
        m.sweep_orphan_runs()
        adapter.wait(timeout=20)
        assert adapter.returncode is not None and adapter.returncode < 0, adapter.returncode
        assert bystander.poll() is None, "a process that only has the recorded id is left alone"
        m._live_runs_memo.update(at=None, runs=None)
        assert {r[0]: r[2] for r in m.live_runs()}["run-orphan"] == "dead"
    finally:
        for p in (adapter, bystander):
            if p.poll() is None:
                p.kill()
                p.wait()
        clear(m.LIVE_RUNS_FILE)
        m._live_runs_memo.update(at=None, runs=None)


def alive_pid(pid):
    """True while the process runs and is no zombie."""
    try:
        os.kill(pid, 0)
    except OSError:
        return False
    try:
        return Path("/proc/%d/stat" % pid).read_text().rsplit(")", 1)[1].split()[0] != "Z"
    except (OSError, IndexError):
        return True


GROUP = '''import subprocess, sys, time
child = subprocess.Popen([sys.executable, "-c", "import signal, time; signal.signal(signal.SIGTERM, signal.SIG_IGN); "
                          "print(1, flush=True); time.sleep(120)"], stdout=subprocess.PIPE)
child.stdout.readline()
print(child.pid, flush=True)
time.sleep(120)
'''


def orphan_meta(pid, **fields):
    """meta.json of a run whose orch is gone and whose adapter is `pid`, recorded as orch records it."""
    ident = m.run_identity(pid)
    meta = dict({"pid": dead_pid(), "started": m.iso(real_now()), "adapter_pid": pid, "adapter_started": m.iso(real_now()),
                 "host": m.run_host(), "platform": sys.platform, "boot_id": ident.get("boot_id"),
                 "adapter_ticks": ident.get("ticks")}, **m.run_where())
    meta.update(fields)
    return meta


def orphan_group():
    """The adapter leads its group and dies at SIGTERM at once (no handler); a member of the group that ignores
    SIGTERM is gone after the stop too: the group gets SIGKILL after the wait whatever its leader did."""
    if m.IS_WINDOWS or m.proc_boot_id() is None:
        return
    import threading
    leader = subprocess.Popen([sys.executable, "-c", GROUP], start_new_session=True, stdout=subprocess.PIPE)
    member = None
    try:
        member = int(leader.stdout.readline())
        threading.Thread(target=leader.wait, daemon=True).start()   # reaped at once, as init reaps an orphan's
        assert m.stop_orphan_adapter(orphan_meta(leader.pid))
        for _ in range(100):
            if not alive_pid(member):
                break
            time.sleep(0.1)
        assert not alive_pid(member), "a member that ignores SIGTERM survived the stop"
    finally:
        if member and alive_pid(member):
            os.kill(member, 9)
        if leader.poll() is None:
            leader.kill()
            leader.wait()


def orphan_unrecognised():
    """Only a process recognised exactly is stopped: the boot's id and its start in clock ticks as recorded at launch.
    Another tick (a reused id) or another boot is not it, a run that recorded neither (an older orch) or a system with
    no /proc (macOS) stops nothing, and the sweep logs such a run once quiet while the process is left. A run of another
    pid namespace or WSL distro is neither judged nor stopped here. A creation time off by hours (a stepped clock) does
    not matter."""
    if m.IS_WINDOWS or m.proc_boot_id() is None:
        return
    proc = subprocess.Popen(["sleep", "120"], start_new_session=True)
    try:
        ticks = m.proc_start_ticks(proc.pid)
        assert ticks is not None and m.adapter_recognised(orphan_meta(proc.pid)), "the recorded process"
        stepped = orphan_meta(proc.pid, adapter_started=m.iso(real_now() - dt.timedelta(hours=3)))
        assert m.adapter_recognised(stepped) and m.adapter_alive(stepped), "a stepped clock changes nothing"
        for name, meta in (("another tick", orphan_meta(proc.pid, adapter_ticks=ticks + 1)),
                           ("another boot", orphan_meta(proc.pid, boot_id="00000000-0000-0000-0000-000000000000")),
                           ("nothing recorded", {k: v for k, v in orphan_meta(proc.pid).items()
                                                 if k not in ("adapter_ticks", "boot_id")}),
                           ("another pid namespace", orphan_meta(proc.pid, pid_ns="pid:[1]")),
                           ("another WSL distro", dict(orphan_meta(proc.pid), distro="Other-Distro"))):
            env = {"WSL_DISTRO_NAME": "This-Distro"} if name == "another WSL distro" else {}
            with mock.patch.dict(os.environ, env):
                assert not m.adapter_recognised(meta) and not m.stop_orphan_adapter(meta), name
        assert m.adapter_alive(orphan_meta(proc.pid, adapter_ticks=ticks + 1)) is False, "a reused id is not alive"
        recorded = orphan_meta(proc.pid)                  # ticks and boot id recorded, then no /proc to compare with
        assert recorded["adapter_ticks"] == ticks and recorded["boot_id"]
        with mock.patch.object(m, "proc_boot_id", lambda: None):
            assert not m.adapter_recognised(recorded) and not m.stop_orphan_adapter(recorded), "no /proc: never stopped"
        # the orch of a run: its pid taken by another process (another start tick, another boot) is gone
        orch_meta = {"pid": proc.pid, "pid_ticks": ticks, "boot_id": m.proc_boot_id(), "started": m.iso(real_now()),
                     "host": m.run_host(), "platform": sys.platform}
        assert m.orch_alive(orch_meta)
        assert not m.orch_alive(dict(orch_meta, pid_ticks=ticks + 1)), "a reused orch pid"
        assert not m.orch_alive(dict(orch_meta, boot_id="00000000-0000-0000-0000-000000000000")), "another boot"
        time.sleep(0.3)
        assert proc.poll() is None
        clear(m.LIVE_RUNS_FILE)
        fake_run("run-old", 1000000, pid=dead_pid(), adapter=(proc.pid, real_now()))     # an older orch: no identity
        meta = m.read_json(PROJ / ".lanewise" / "runs" / "run-old" / "meta.json", {})
        for k in ("adapter_ticks", "boot_id"):
            meta.pop(k, None)
        m.write_json(PROJ / ".lanewise" / "runs" / "run-old" / "meta.json", meta)
        fake_run("run-ns", 1000000, pid=dead_pid(), extra={"pid_ns": "pid:[1]"})    # another distro's run, dead too
        old = time.time() - 600
        for rid in ("run-old", "run-ns"):
            for name in ("meta.json", "usage_live.json"):
                os.utime(str(PROJ / ".lanewise" / "runs" / rid / name), (old, old))
        swept = [r for r, _ in m.sweep_orphan_runs()]
        assert "run-old" in swept and "run-ns" not in swept, swept
        assert not m.read_json(PROJ / ".lanewise" / "runs" / "run-ns" / "meta.json", {}).get("status"), "not judged"
        time.sleep(0.3)
        assert proc.poll() is None, "the process is left running"
    finally:
        if proc.poll() is None:
            proc.kill()
            proc.wait()
        clear(m.LIVE_RUNS_FILE)
        m._live_runs_memo.update(at=None, runs=None)


IGNORE_TERM = ("import signal, time; signal.signal(signal.SIGTERM, signal.SIG_IGN); print(1, flush=True); "
               "time.sleep(120)")


def sweep_wait():
    """The sweep stops every orphaned group at once and does not wait for an adapter's stop grace (the local adapter
    asks for 45 s): two orphans, one whose leader ignores SIGTERM, one whose member does; it returns in about 3 s and
    both groups are gone."""
    if m.IS_WINDOWS or m.proc_boot_id() is None:
        return
    import threading
    clear(m.LIVE_RUNS_FILE)
    stubborn = subprocess.Popen([sys.executable, "-c", IGNORE_TERM], start_new_session=True, stdout=subprocess.PIPE)
    leader = subprocess.Popen([sys.executable, "-c", GROUP], start_new_session=True, stdout=subprocess.PIPE)
    member = None
    try:
        stubborn.stdout.readline()
        member = int(leader.stdout.readline())
        for p in (stubborn, leader):
            threading.Thread(target=p.wait, daemon=True).start()     # reaped at once, as init reaps an orphan's
        local = str(Path(ORCH).resolve().parent.parent / "adapters" / "local")
        assert m.stop_grace(m.adapter_directives(m.adapter_head(local))) >= 30, "the local adapter's long grace"
        for rid, p in (("run-stubborn", stubborn), ("run-group", leader)):
            fake_run(rid, 1000, pid=dead_pid(), adapter=(p.pid, real_now()), extra={"adapter": local})
        t0 = time.monotonic()
        m.sweep_orphan_runs()
        took = time.monotonic() - t0
        for _ in range(50):
            if not any(alive_pid(pid) for pid in (stubborn.pid, leader.pid, member)):
                break
            time.sleep(0.1)
        assert not any(alive_pid(pid) for pid in (stubborn.pid, leader.pid, member)), "a group survived the sweep"
        assert 2.5 <= took < 20, took                            # ≈3 s, far from the adapter's 45 s grace
    finally:
        for pid in (stubborn.pid, leader.pid, member):
            if pid and alive_pid(pid):
                os.kill(pid, 9)
        clear(m.LIVE_RUNS_FILE)
        m._live_runs_memo.update(at=None, runs=None)


def zombie():
    """A process that has ended but not been collected (a zombie) is not alive: an orch run in that state counts as
    gone, so its orphaned adapter can be stopped."""
    if m.IS_WINDOWS or m.proc_boot_id() is None:
        return
    p = subprocess.Popen([sys.executable, "-c", "pass"])
    try:
        for _ in range(100):
            stat = m.proc_stat(p.pid)
            if stat and stat[0] == "Z":
                break
            time.sleep(0.05)
        assert m.proc_stat(p.pid)[0] == "Z", m.proc_stat(p.pid)
        assert m.pid_created(p.pid) == (False, None) and not m.activity_pid_alive(p.pid)
        assert not m.orch_alive({"pid": p.pid, "started": m.iso(real_now()), "host": m.run_host(),
                                 "platform": sys.platform}), "a zombie orch is gone"
    finally:
        p.wait()


check("never below zero: at the reserve, exhausted, blocked (no estimate shown as money), the Console asked", reserve_states)
check("a run's likely cost: its cap, the model's recent average on the key, else twice the reserve; what runs in "
      "progress still spend", likely)
check("a run stops at the credits' reserve, then at the spend limit, then at its own cap; its own cost once", stops)
check("plan credits with no money for a run, or blocked to their period's end: the fallback takes over; not for a rate limit",
      credits_fallback)
check("a start's check of the runs in progress fails closed: unreadable, corrupt (moved aside), an unreadable run",
      live_fail_closed)
check("an adapter whose orch is gone counts as running and the sweep stops its group, nothing else", orphan_adapter)
check("an orphaned adapter's group: a member that ignores SIGTERM is killed after the wait", orphan_group)
check("an orphaned adapter is stopped only when its boot and start ticks match, in this pid namespace and distro; "
      "else left, its run logged once quiet (another namespace's not judged)", orphan_unrecognised)
check("the sweep stops all orphaned groups within ~3 s, whatever the adapter's stop grace", sweep_wait)
check("a zombie process is not alive: a zombie orch counts as gone", zombie)


# ── both expiring: the pace ─────────────────────────────────────────────────────────────────────────────────────────
CREDITS = {}


def both(samples=MAIN, records=(), parallel=4):
    snapshot(samples, value=(5.0, 2.0))      # a week point ≈$5, a task ≈$2 an hour
    f = {"state": "surplus", "expire": 40.0, "left": 50.0, "reserve": 3.0, "end": H(120)}
    f.update(CREDITS)
    with mock.patch.object(m, "now", return_value=M), \
            mock.patch.object(m, "credit_scopes", lambda where: [SCOPE]), \
            mock.patch.object(m, "credits_forecast", lambda *a, **k: dict(f)), \
            mock.patch.object(m, "budget_settings", lambda where=None: dict(CFG, parallel=parallel)), \
            mock.patch.object(m, "scope_credits", lambda s: (100.0, 1) if s == SCOPE else (None, None)), \
            mock.patch.object(m, "spend_cache_update", lambda: (list(records), False)):
        out = m.both_surplus(PROJ)
        return out[0], flat(m.status_text([out[1]], width=None)), out[2], out[1]


def pace():
    clear(m.LIVE_RUNS_FILE, m.PROMO_FILE)
    side, text, key, block = both()
    # the week: (100 − 2.86 − 56) / 48 h ≈ 0.86%/h, a task 0.4 points an hour → ≈2.1; the credits $47 / 120 h ≈ $0.39/h
    assert side == "week" and key["side"] == "week" and key["ratio"] < 0.8 and not key["cannot"], (side, key)
    assert "pace needed ≈2 parallel Claude tasks: ≈2 on the subscription until Fri 12:00, ≈0.2 on the plan credits " \
        "until Mon 12:00 · a task ≈$2.00/h at API rates, the last 7 days" in text, text
    assert "behind the last 2 h: the week 0.7%/h of ≈0.9%/h needed; the credits $0.00/h of ≈$0.39/h needed" in text, text
    assert "→ spend the Claude week first" in text and "at most" not in text, text
    side, text, key, _ = both(MAIN + [(-2, 53, RW)], [record(1, 1.0)])
    assert key["side"] == "week" and key["ratio"] > 1 and "behind" not in text, (key, text)   # 1.5%/h, $0.50/h: on pace
    side, text, key, block = both(parallel=2)
    assert key["side"] == "week" and key["cannot"] and key["ratio"] < 0.8, key
    assert "at most 2 at once (claude profile: --opt parallel=N): both cannot be used" in text, text
    assert "→ stop drawing the plan credits (their reserve stays): give the remaining Claude work to Claude subagents, " \
        "not to orch run claude-sdk" in text, text
    CREDITS.update(expire=500.0, left=600.0)
    side, text, key, _ = both(parallel=2)
    assert side == "credits" and key["side"] == "credits" and key["cannot"] and "→ spend the plan credits first, down to their " \
        "reserve: give Claude work to orch run claude-sdk, the rest to Claude subagents" in text, (key, text)
    for line in m.status_html([block]).split("\n"):
        assert line.startswith("→") or len(line.replace("<b>", "").replace("</b>", "")) <= 40, line
    CREDITS.clear()
    snap = snapshot()                                             # no burn of a task kept: no pace, as before
    with mock.patch.object(m, "now", return_value=M), \
            mock.patch.object(m, "credit_scopes", lambda where: [SCOPE]), \
            mock.patch.object(m, "credits_forecast", lambda *a, **k: {"state": "surplus", "expire": 40.0, "left": 50.0,
                                                                         "end": H(120)}), \
            mock.patch.object(m, "spend_cache_update", lambda: ([], False)), \
            mock.patch.object(m, "week_point_value", lambda s: 5.0):
        side, block, key = m.both_surplus(PROJ)
    assert key == {"side": "week", "ratio": None, "cannot": False} and side == "week" and "pace" not in \
        m.status_text([block]), m.status_text([block])


def pace_event():
    clear(m.USAGE_SNAPSHOT)

    def event(samples, records):
        told = {k: v for k, v in (m.read_json(m.USAGE_SNAPSHOT, {}) or {}).items() if k.startswith("announced")}
        snapshot(samples, value=(5.0, 2.0), five=10)
        m.write_json(m.USAGE_SNAPSHOT, dict(m.read_json(m.USAGE_SNAPSHOT, {}), **told))
        f = {"state": "surplus", "expire": 40.0, "left": 50.0, "reserve": 3.0, "end": H(120)}
        with mock.patch.object(m, "now", return_value=M), \
                mock.patch.object(m, "credit_scopes", lambda where: [SCOPE]), \
                mock.patch.object(m, "credits_forecast", lambda *a, **k: dict(f)), \
                mock.patch.object(m, "scope_credits", lambda s: (100.0, 1) if s == SCOPE else (None, None)), \
                mock.patch.object(m, "spend_cache_update", lambda: (list(records), False)):
            return m.budget_event("pace-1")

    first = event(MAIN + [(-2, 53, RW)], [record(1, 1.0)])
    assert first is not None and "Both would expire unused" in first and "behind" not in first, first
    assert event(MAIN + [(-2, 53, RW)], [record(1, 1.0)]) is None, "once"
    behind = event(MAIN, [])
    assert behind is not None and "behind the last 2 h" in flat(behind) and "SURPLUS" in behind, behind
    assert event(MAIN, []) is None
    assert event(MAIN + [(-2, 53, RW)], [record(1, 1.0)]) is None, "back on pace: no news"
    assert event(MAIN, []) is None, "behind again within the cooldown: not again"


def pace_news():
    """When a session hears of the both-expiring block: it appears or changes side; it falls behind (under 80% of the
    pace needed, cleared at 100%) or both cannot be used, those at most once in 3 hours."""
    snap = {}

    def news(ratio, cannot=False, side="week", at=0):
        with mock.patch.object(m, "now", return_value=H(at)):
            got, value = m.both_news(snap, "s", {"side": side, "ratio": ratio, "cannot": cannot})
        snap.setdefault("announced_both", {})["s"] = value
        return got, value["behind"]

    assert news(1.2) == (True, False), "it appears"
    assert news(0.9) == (False, False), "between 80% and 100% from on pace: not behind"
    assert news(0.7) == (True, True), "under 80%: behind"
    assert news(0.9) == (False, True), "between 80% and 100% from behind: still behind, nothing new"
    assert news(1.1) == (False, False), "back at the pace: cleared quietly"
    assert news(0.5, at=1) == (False, False), "behind again within 3 h: held back"
    assert news(0.5, at=3.5) == (True, True), "after the cooldown: news"
    assert news(0.5, cannot=True, at=4) == (False, True), "both cannot be used, within the cooldown: held back"
    assert news(0.5, cannot=True, at=7) == (True, True), "and after it: news"
    assert news(0.5, cannot=True, side="credits", at=7.1) == (True, True), "another side: news at once"
    assert news(None, at=8)[1] is False, "no pace known: not behind"


def both_return():
    """The block that goes away (the credits cross the $1 threshold) is forgotten only after 3 hours away: a return on
    the same side within them is no news, on the other side it is."""
    snap = {}

    def news(side="week", at=0):
        with mock.patch.object(m, "now", return_value=H(at)):
            got, value = m.both_news(snap, "s", {"side": side, "ratio": 1.2, "cannot": False})
        snap.setdefault("announced_both", {})["s"] = value
        return got

    def gone(at):
        with mock.patch.object(m, "now", return_value=H(at)):
            snap["announced_both"]["s"] = m.both_gone(snap, "s")
        return snap["announced_both"]["s"]

    assert news(at=0), "it appears"
    assert gone(1)["gone"] == m.iso(H(1))
    assert not news(at=2), "back within 3 hours on the same side: no news"
    assert gone(3)["gone"] == m.iso(H(3)) and gone(4)["gone"] == m.iso(H(3)), "away since 3"
    assert gone(6.5) is None, "away for 3 hours: forgotten"
    assert news(at=7), "its return is news"
    gone(8)
    assert news(side="credits", at=9), "back on the other side: news"
    gone(10)
    assert news(side="credits", at=13.5), "away for 3 hours with no hook between: news"


def pace_assumed():
    """The pace after a planned reset that passed minutes after the measurement, which is still fresh: the week from 0%
    then, so it needs ≈2%/h (≈5 tasks) to its end, not the ≈0.25%/h left above 85%."""
    clear(m.LIVE_RUNS_FILE, m.PROMO_FILE)
    at, planned = H(-1 / 6.0), H(-1 / 12.0)
    snap = snapshot(used=85, at=at, value=(5.0, 2.0))
    promo([(H(30), planned)])
    hours = (RW - planned).total_seconds() / 3600
    need = (100 - m.week_reserve(CFG["week_reserve"], RW, planned)) / hours
    with mock.patch.object(m, "now", return_value=M), mock.patch.object(m, "week_rate", rate(40)):
        plan = m.both_pace(snap, dict(CFG, parallel=9), [], PROJ)
        near(plan["week"], need / (2.0 / 5.0))
        assert plan["week"] > 4 and plan["week_end"] == RW, plan
        unused = m.week_unused_share(snap, CFG)                     # fresh: what makes both_surplus reach the pace
        near(unused[0], 100 - m.week_reserve(CFG["week_reserve"], RW, planned) - 40 / 168.0 * hours)
    clear(m.PROMO_FILE, m.USAGE_SNAPSHOT)


def short_pace_reset():
    """The last hours' pace after a limit reset within them: the rises are summed (85% three hours ago, 5% after the
    reset, 15% now: 10 points in 3 hours), not the difference from before the reset (none)."""
    clear(m.PROMO_FILE)
    snap = snapshot([(-30, 40, RW), (-3, 85, RW), (-1, 5, RW)], used=15)
    with mock.patch.object(m, "now", return_value=M):
        near(m.week_short_pace(snap, 2), 10 / 3.0)
        snap = snapshot([(-30, 40, RW), (-3, 50, RW), (-1, 52, RW)], used=56)
        near(m.week_short_pace(snap, 2), 6 / 3.0)
    clear(m.USAGE_SNAPSHOT)


check("both expiring: the pace in parallel tasks, behind it, both cannot be used → stop drawing the credits", pace)
check("both expiring: the recent pace of the week sums the rises across a limit reset", short_pace_reset)
check("both expiring: after a passed planned reset the week's pace is counted from 0%", pace_assumed)
check("both expiring: a 💡 event when the pace falls behind, not on every toggle", pace_event)
check("both expiring: behind with hysteresis, both cannot be used, a cooldown of 3 hours", pace_news)
check("both expiring: a block that goes away and comes back within 3 hours on the same side is no news", both_return)


# ── the reminders before the week ends ──────────────────────────────────────────────────────────────────────────────
def reminders():
    clear(m.PROMO_FILE, m.USAGE_SNAPSHOT)
    with mock.patch.object(m, "now", return_value=M), mock.patch.object(m, "week_rate", rate(2 * 168)), \
            mock.patch.object(m, "week_value_estimate", lambda snap: 5.0), \
            mock.patch.object(m, "task_burn_estimate", lambda: 2.0):
        snap = snapshot(used=60, reset=H(10), five=10)            # no burn kept yet: the reminder estimates it
        due = m.week_reminder(snap, CFG)
        assert due[0] == 12 and abs(due[1] - 19) < 1e-6 and due[2] == H(10) and not due[3], due
        assert m.week_reminder(snap, dict(CFG, week_surplus=0)) is None, "week_surplus off: none"
        with mock.patch.dict(os.environ, {"ORCH_PROFILES": "claude=off"}):
            assert m.week_reminder(snap, m.budget_settings(PROJ)) is None, "the claude profile off: none"
            assert m.week_remind_event() == [], "the claude profile off: no event"
        m._statusline_run = True
        try:
            assert m.week_tasks(dict(snap), 19, H(10), M) is None, "the status line only reads a kept burn"
        finally:
            m._statusline_run = False
        text = m.week_reminder_text(snap, due)
        assert m.task_burn(m.read_json(m.USAGE_SNAPSHOT, {})) == (5.0, 2.0), "estimated once and kept"
        assert text == "≈19% of the week would expire unused at the reset 22:00 (in 10h): ≈5 more parallel Claude tasks " \
            "would use it", text
        block = m.status_text([m.claude_block(PROJ)[1]], width=None)
        assert "expiring        " + text in block, block
        line = m.claude_status_line(PROJ, "Claude")
        assert "⏳ ≈19% of the week unused by 22:00" in line, line
        events = m.week_remind_event()
        assert len(events) == 1 and events[0].startswith("💡 Claude week: " + text), events
        assert m.week_remind_event() == [], "once a mark"
        snapshot(used=95, reset=H(10), value=(5.0, 2.0))
        assert m.week_reminder(m.read_json(m.USAGE_SNAPSHOT, {}), CFG) is None, "little unused: no reminder"
    with mock.patch.object(m, "now", return_value=H(7)), mock.patch.object(m, "week_rate", rate(2 * 168)):
        snap = snapshot(used=66, reset=H(10), at=H(7), value=(5.0, 2.0))
        snap["week_reminded"] = {"end": m.iso(H(10)), "marks": [12]}
        m.write_json(m.USAGE_SNAPSHOT, snap)
        events = m.week_remind_event()
        assert len(events) == 1 and "in 3h" in events[0], events
        assert m.week_remind_event() == []
        snap = m.read_json(m.USAGE_SNAPSHOT, {})                  # the reset reported a second later: the same week
        snap["seven_day"]["resets_at"] = m.iso(H(10) + dt.timedelta(seconds=1))
        m.write_json(m.USAGE_SNAPSHOT, snap)
        assert m.week_remind_event() == [], "a moving reset time is the same week"
    with mock.patch.object(m, "now", return_value=M), mock.patch.object(m, "week_rate", rate(2 * 168)):
        promo([(H(30), H(3))])
        snap = snapshot(used=60, reset=H(48), value=(5.0, 2.0))
        due = m.week_reminder(snap, CFG)
        assert due[0] == 4 and due[3] and "at the planned free reset 15:00" in m.week_reminder_text(snap, due), due
        snapshot(used=60, reset=H(48), at=H(-1), value=(5.0, 2.0))
        assert m.week_reminder(m.read_json(m.USAGE_SNAPSHOT, {}), CFG) is None, "a stale measurement says nothing"
    clear(m.PROMO_FILE, m.USAGE_SNAPSHOT)


def reminder_locks():
    """The reminder's estimate (every session counter, the ledger) never runs under a lock: budget_event gets the
    value per point before it takes the home lock, and week_tasks under a lock only reads what is kept."""
    clear(m.PROMO_FILE, m.USAGE_SNAPSHOT)
    reads = []
    with mock.patch.object(m, "now", return_value=M), mock.patch.object(m, "week_rate", rate(2 * 168)), \
            mock.patch.object(m, "daily_peek", lambda: reads.append("daily") or {}), \
            mock.patch.object(m, "week_value_estimate", lambda snap: reads.append("value") or 5.0), \
            mock.patch.object(m, "task_burn_estimate", lambda: reads.append("burn") or 2.0), \
            mock.patch.object(m, "both_surplus", lambda where: None):
        snap = snapshot(used=60, reset=H(10), five=10)            # no burn kept, the reminder due
        with m.state_lock(m.ORCH_HOME / ".state.lock"):
            assert m.week_tasks(dict(snap), 19, H(10), M) is None and not reads, reads
        event = m.budget_event("lock-1")
        assert event and "≈5 more parallel Claude tasks would use it" in flat(event), event
        assert "value" in reads and "burn" in reads, reads
    clear(m.USAGE_SNAPSHOT)


def reminder_kinds():
    """The marks sent belong to one end of one kind: a reset time moved by a second keeps them; the natural reset 15
    hours after a planned free reset whose marks were sent gets its own reminders, and so does an end of an older
    record (no kind: natural) more than an hour away."""
    clear(m.PROMO_FILE, m.USAGE_SNAPSHOT)
    with mock.patch.object(m, "now", return_value=M), mock.patch.object(m, "week_rate", rate(2 * 168)):
        for seen, sent in (({"end": m.iso(H(10) + dt.timedelta(seconds=1)), "kind": "natural", "marks": [12]}, False),
                           ({"end": m.iso(H(-5)), "kind": "planned", "marks": [12, 4]}, True),
                           ({"end": m.iso(H(10)), "kind": "planned", "marks": [12]}, True),
                           ({"end": m.iso(H(8)), "marks": [12]}, True)):
            snap = snapshot(used=60, reset=H(10), five=10, value=(5.0, 2.0))
            snap["week_reminded"] = seen
            m.write_json(m.USAGE_SNAPSHOT, snap)
            events = m.week_remind_event()
            assert bool(events) == sent, (seen, events)
            if sent:
                kept = m.read_json(m.USAGE_SNAPSHOT, {})["week_reminded"]
                assert kept == {"end": m.iso(H(10)), "kind": "natural", "marks": [12]}, kept
    clear(m.USAGE_SNAPSHOT)


def reminder_burn_age():
    """The pace of the reminder is not priced with an old burn: a kept one older than a day counts as none and is
    estimated again (outside a lock), and before the hook's lock one older than the hourly estimate is refreshed."""
    clear(m.PROMO_FILE, m.USAGE_SNAPSHOT)
    with mock.patch.object(m, "now", return_value=M), mock.patch.object(m, "week_rate", rate(2 * 168)), \
            mock.patch.object(m, "week_value_estimate", lambda snap: 10.0), \
            mock.patch.object(m, "task_burn_estimate", lambda: 8.0):
        snap = snapshot(used=60, reset=H(10), five=10, value=(5.0, 2.0))
        snap["week_value"]["at"] = m.iso(H(-25))
        m.write_json(m.USAGE_SNAPSHOT, snap)
        hours = m.promo_seconds(M, H(10), "claude") / 3600.0
        near(m.week_tasks(snap, 19, H(10), M), 19 / (8.0 / 10.0 * hours))
        with m.state_lock(m.ORCH_HOME / ".state.lock"):            # under a lock: no estimate, and the old one is none
            assert m.week_tasks(dict(snap, week_value={"at": m.iso(H(-25)), "usd": 5.0, "task_usd_h": 2.0}), 19,
                                H(10), M) is None
        snap = snapshot(used=60, reset=H(10), five=10, value=(5.0, 2.0))
        snap["week_value"]["at"] = m.iso(H(-2))                     # past the hourly estimate, within the day
        m.write_json(m.USAGE_SNAPSHOT, snap)
        assert m.week_burn_ahead(PROJ) == (10.0, 8.0), m.week_burn_ahead(PROJ)
    clear(m.USAGE_SNAPSHOT)


def budget_command():
    """`orch budget` prices the reminder's parallel tasks like the hook: estimated before its lock."""
    import io
    import types
    from contextlib import redirect_stdout
    clear(m.PROMO_FILE, m.USAGE_SNAPSHOT)
    with mock.patch.object(m, "now", return_value=M), mock.patch.object(m, "week_rate", rate(2 * 168)), \
            mock.patch.object(m, "week_value_estimate", lambda snap: 5.0), \
            mock.patch.object(m, "task_burn_estimate", lambda: 2.0):
        snapshot(used=60, reset=H(10), five=10)                         # the reminder due, no burn kept
        buf = io.StringIO()
        with redirect_stdout(buf):
            assert m.cmd_budget(types.SimpleNamespace(action=None)) == 0
    assert "≈5 more parallel Claude tasks would use it" in flat(buf.getvalue()), buf.getvalue()
    clear(m.USAGE_SNAPSHOT)


check("12 h and 4 h before the week ends (a planned reset too): the reminder with the pace, in the block and line", reminders)
check("the week reminder estimates the pace before the home lock, never under a lock", reminder_locks)
check("the week reminder's marks: one end of one kind, a planned reset's marks are not the natural reset's",
      reminder_kinds)
check("the week reminder's pace: a burn kept over a day ago is none, one past the hourly estimate is refreshed",
      reminder_burn_age)
check("orch budget gives the reminder's parallel tasks, estimated before its lock", budget_command)


# ── the commands, on the real clock ─────────────────────────────────────────────────────────────────────────────────
def orch(*args, data="", env=None):
    r = subprocess.run([sys.executable, ORCH] + list(args), input=data.encode("utf-8"), stdout=subprocess.PIPE,
                       stderr=subprocess.STDOUT, cwd=str(PROJ), timeout=120, env=dict(os.environ, **(env or {})))
    return r.returncode, r.stdout.decode("utf-8", "replace").replace("\r\n", "\n")


def expect(code, needle, *args, **kw):
    rc, out = orch(*args, **kw)
    assert rc == code and flat(needle) in flat(out), (args, rc, out)
    return out


def promo_commands():
    clear(m.PROMO_FILE)
    t = real_now()
    stamp = lambda hours: (t + dt.timedelta(hours=hours)).strftime("%Y-%m-%d %H:%M")
    expect(1, "no unused free reset", "promo", "reset", "claude", "--plan", stamp(5))
    expect(0, "is planned for " + stamp(5), "promo", "reset", "claude", "--by", stamp(30), "--plan", stamp(5))
    expect(0, "available, planned for " + stamp(5), "promo", "list")
    data = json.loads(orch("promo", "list", "--json")[1])
    assert data["resets"][0]["planned"] and data["resets"][0]["state"] == "available", data
    assert any("free reset planned" in mark for mark in m.promo_marks("claude")), m.promo_marks("claude")
    expect(1, "no unused free reset", "promo", "reset", "claude", "--plan", stamp(40))       # after its deadline
    expect(1, "is after its deadline", "promo", "reset", "claude", "--by", stamp(50), "--plan", stamp(60))
    assert len(json.loads(orch("promo", "list", "--json")[1])["resets"]) == 1, "nothing recorded"
    expect(1, "already passed", "promo", "reset", "claude", "--plan", "2020-01-01 10:00")
    expect(2, "", "promo", "reset", "claude", "--plan", stamp(5), "--used")
    expect(0, "no longer planned", "promo", "reset", "claude", "--unplan")
    expect(1, "no planned free reset", "promo", "reset", "claude", "--unplan")
    expect(0, "planned for " + stamp(6), "promo", "reset", "claude", "--plan", stamp(6))
    expect(0, "marked used", "promo", "reset", "claude", "--used")
    assert m.promo_planned("claude") is None, "a used reset is no plan"
    assert m.read_json(m.PROMO_FILE, {})["resets"][0]["planned"] is None, "marked used: the plan is cleared"
    expect(1, "of the Claude week only", "promo", "reset", "codex", "--by", stamp(30), "--plan", stamp(5))
    clear(m.PROMO_FILE)


def profile_commands():
    (HOME / "secrets.env").write_text("ANTHROPIC_CREDITS_KEY=sk-ant-credits-fake\n", encoding="utf-8")
    day = str(dt.datetime.now(dt.timezone.utc).day)
    expect(0, "plan credits $100 a month from day %s, reserve $3 (default)" % day, "profile", "set", "claude-sdk",
           "credits", "--key", "ANTHROPIC_CREDITS_KEY", "--credits", "100", "--cycle-day", day)
    expect(0, "reserve $5", "profile", "set", "claude-sdk", "credits", "--credits-reserve", "5")
    expect(1, "--credits-reserve takes", "profile", "set", "claude-sdk", "credits", "--credits-reserve", "-1")
    expect(1, "belongs to plan credits", "profile", "set", "claude-sdk", "other", "--key", "K2", "--credits-reserve", "2")
    expect(1, "no field credits_reserve", "profile", "set", "deepseek", "x", "--credits-reserve", "2")
    expect(1, "parallel=N", "profile", "set", "claude", "main", "--opt", "parallel=0")
    expect(0, "parallel 6", "profile", "set", "claude", "main", "--opt", "parallel=6")
    expect(0, "", "profile", "use", "claude-sdk", "credits")
    assert m.credits_reserve(SCOPE) == 5.0
    expect(0, "reserve $3", "profile", "set", "claude-sdk", "credits", "--credits-reserve", "3")


def run_refusals():
    clear(m.USAGE_FILE, m.LIVE_RUNS_FILE, m.BALANCE_FILE)
    m.LIVE_RUNS_FILE.mkdir()                                       # the runs in progress cannot be read: no start
    try:
        expect(75, "CREDITS_RESERVE Claude SDK@credits — cannot read", "run", "claude-sdk", "--model", "sonnet",
               "--max-usd", "1", "x")
    finally:
        m.LIVE_RUNS_FILE.rmdir()
    backup = Path(str(m.LIVE_RUNS_FILE) + ".corrupt")
    for old in HOME.glob("runs_live.json.corrupt*"):
        old.unlink()
    m.LIVE_RUNS_FILE.write_bytes(b"\xff")                           # not UTF-8
    out = expect(75, "CREDITS_RESERVE Claude SDK@credits — %s was corrupt" % m.LIVE_RUNS_FILE, "run", "claude-sdk",
                 "--model", "sonnet", "--max-usd", "1", "x")
    assert "Traceback" not in out and backup.read_bytes() == b"\xff" and not m.LIVE_RUNS_FILE.exists(), out
    backup.unlink()
    expect(0, "Saved", "balance", SCOPE, "--set", "2.50")
    out = expect(75, "CREDITS_RESERVE Claude SDK@credits — ≈$2.50 of $100 left by orch's estimate, the reserve is $3: "
                 "no run starts on them until", "run", "claude-sdk", "--model", "sonnet", "x")
    assert "orch balance claude-sdk@credits --set AMOUNT" in out, out
    expect(75, "CREDITS_RESERVE Claude SDK@credits — ≈$2.50 of $100 left by orch's estimate, the reserve is $3",
           "run", "claude-sdk", "--model", "sonnet", "--max-usd", "1", "--force", "x")      # --force is no money
    expect(0, "all of it the $3 reserve", "status")
    expect(0, "", "quota", "set", SCOPE, "exhausted", "--until", "+3h")
    expect(75, "CREDITS_RESERVE Claude SDK@credits — reported as used up by the operator", "run", "claude-sdk", "--model", "sonnet",
           "--max-usd", "1", "--force", "x")
    expect(0, "", "quota", "clear", SCOPE)
    expect(0, "Saved", "balance", SCOPE, "--set", "6")
    m.USAGE_FILE.write_text(json.dumps({"kind": "run", "label": SCOPE, "provider": "claude-sdk", "billing": "api",
                                        "model": "claude-sonnet-5-5", "cost_usd": 4.0, "project": m.canon_path(PROJ),
                                        "ts": m.iso(real_now() - dt.timedelta(days=40))}) + "\n" +
                            json.dumps({"kind": "other", "ts": m.iso(real_now())}) + "\n", encoding="utf-8")
    # the $4 run is too old to count: no history, so twice the reserve, $6, which does not fit
    expect(75, "this run likely costs ≈$6.00 (no recent run on sonnet to go by: 2× the reserve)", "run", "claude-sdk",
           "--model", "sonnet", "x")
    expect(0, "STATUS", "run", "claude-sdk", "--model", "sonnet", "--max-usd", "2", "x")
    with m.USAGE_FILE.open("a", encoding="utf-8") as fh:
        fh.write(json.dumps({"kind": "run", "label": SCOPE, "provider": "claude-sdk", "billing": "other",
                             "model": "claude-sonnet-5-5", "cost_usd": 8.0, "ts": m.iso(real_now())}) + "\n")
    expect(75, "this run likely costs ≈$4.00 (the average of its last 2 runs on sonnet), which does not fit above the $3 "
           "reserve", "run", "claude-sdk", "--model", "sonnet", "x")
    expect(0, "STATUS", "run", "claude-sdk", "--model", "sonnet", "--max-usd", "1", "x")
    expect(1, "--max-usd takes a USD amount above 0", "run", "claude-sdk", "--max-usd", "0", "x")
    data = m.read_json(m.LIVE_RUNS_FILE, {})
    assert not (data.get("runs") or {}), "a finished run leaves runs_live.json: %s" % data


def run_in_progress():
    clear(m.LIVE_RUNS_FILE, m.BALANCE_FILE)
    m._live_runs_memo.update(at=None, runs=None)
    env = dict(os.environ, FAKE_IN="500000", FAKE_SLEEP="40")      # long enough for both readers below
    proc = subprocess.Popen([sys.executable, ORCH, "run", "claude-sdk", "--model", "sonnet", "x"], cwd=str(PROJ),
                            env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    try:
        seen = None
        for _ in range(200):
            m._live_runs_memo.update(at=None, runs=None)
            runs = m.live_runs()
            if runs and runs[0][4] > 0:
                seen = runs
                break
            time.sleep(0.1)
        assert seen and seen[0][2] == "running" and abs(seen[0][4] - 1.0) < 1e-6, seen
        out = expect(0, "running 1 run, ≈$1.00 so far, counted above", "status")
        assert "runs are spending and no Console figure of this period is known" in flat(out), out
        line = orch("statusline", data=json.dumps({"workspace": {"current_dir": str(PROJ)}}))[1]
        assert "(1 running)" in line, line
    finally:
        out = proc.communicate(timeout=120)[0].decode("utf-8", "replace")
    assert proc.returncode == 0, out
    assert not (m.read_json(m.LIVE_RUNS_FILE, {}).get("runs") or {}), "the run left the list at its end"


def run_stops():
    clear(m.LIVE_RUNS_FILE, m.BALANCE_FILE, m.USAGE_FILE)
    m.SPEND_POLL_SECONDS = 0.2

    def run(env, *args):
        buf = io.StringIO()
        with mock.patch.dict(os.environ, env), redirect_stdout(buf):
            rc = m.main(["run", "claude-sdk", "--model", "sonnet"] + list(args) + ["x"])
        m._live_runs_memo.update(at=None, runs=None)
        return rc, buf.getvalue()

    m.USAGE_FILE.write_text(json.dumps({"kind": "run", "label": SCOPE, "provider": "claude-sdk", "billing": "api",
                                        "model": "claude-sonnet-5-5", "cost_usd": 1.0, "project": m.canon_path(PROJ),
                                        "ts": m.iso(real_now() - dt.timedelta(days=2))}) + "\n", encoding="utf-8")
    m.balance_store_manual(SCOPE, 5.0, real_now())            # $5 left, reserve $3: a run spending $2.40 stops
    import re
    stopped, order = [], []
    real_kill = m.kill_tree

    def kill(*a):
        real_kill(*a)
        order.append("own run killed")

    def orphans(*a):
        stopped.append(a)
        order.append("orphans")

    with mock.patch.object(m, "stop_orphan_adapters", orphans), mock.patch.object(m, "kill_tree", kill):
        rc, out = run({"FAKE_IN": "400000", "FAKE_STEPS": "6", "FAKE_SLEEP": "1"})
    assert order[:2] == ["own run killed", "orphans"], order
    assert rc == 75 and "[SPEND_LIMIT]" in out and "came down to their reserve (Claude SDK@credits" in out, (rc, out)
    assert len(stopped) == 1 and stopped[0][0] == SCOPE, "the orphans after its own run: %s" % stopped
    # the figure left counts the run's cost once: the ledger has it when the message is written
    cost = [r for r in (json.loads(l) for l in m.USAGE_FILE.read_text(encoding="utf-8").splitlines() if l.strip())
            if r.get("status") == "SPEND_LIMIT"][-1]["cost_usd"]
    left = float(re.search(r"≈\$([0-9.]+) left, reserve", out).group(1))
    assert cost > 2.0 and abs(left - (5.0 - cost)) <= 0.011, (left, cost, out)
    rc, out = run({"FAKE_IN": "400000", "FAKE_STEPS": "6", "FAKE_SLEEP": "1"})
    assert rc == 75 and "CREDITS_RESERVE" in out, (rc, out)
    # with no ledger line (the log off) the message still counts the run's own cost
    m.USAGE_FILE.write_text(json.dumps({"kind": "run", "label": SCOPE, "provider": "claude-sdk", "billing": "api",
                                        "model": "claude-sonnet-5-5", "cost_usd": 1.0, "project": m.canon_path(PROJ),
                                        "ts": m.iso(real_now() - dt.timedelta(days=2))}) + "\n", encoding="utf-8")
    m.balance_store_manual(SCOPE, 5.0, real_now())
    time.sleep(1.5)                                                # the run starts after the figure, to the second
    folders = PROJ / ".lanewise" / "runs"
    before = set(os.listdir(str(folders)))
    rc, out = run({"ORCH_USAGE_LOG": "0", "FAKE_IN": "400000", "FAKE_STEPS": "6", "FAKE_SLEEP": "1"})
    new = sorted(set(os.listdir(str(folders))) - before)
    assert rc == 75 and "[SPEND_LIMIT]" in out and len(new) == 1, (rc, new, out)
    used = m.read_json(folders / new[0] / "meta.json", {})["usage"]
    cost = m.usage_cost(used, "claude-sdk", used.get("model") or "sonnet")
    left = float(re.search(r"≈\$([0-9.]+) left, reserve", out).group(1))
    assert cost > 2.0 and abs(left - (5.0 - cost)) <= 0.011, (left, cost, out)
    assert len(m.USAGE_FILE.read_text(encoding="utf-8").splitlines()) == 1, "nothing logged"
    m.balance_store_manual(SCOPE, 90.0, real_now())
    rc, out = run({"FAKE_IN": "400000", "FAKE_STEPS": "6", "FAKE_SLEEP": "1"}, "--max-usd", "1.5")
    assert rc == 75 and "[RUN_CAP]" in out and "reached its cap ($1.50, --max-usd)" in out, (rc, out)
    assert not (m.read_json(m.LIVE_RUNS_FILE, {}).get("runs") or {})
    runs_before = set(os.listdir(str(PROJ / ".lanewise" / "runs")))
    with mock.patch.object(m, "live_runs_note", side_effect=OSError("disk full")):
        rc, out = run({"FAKE_IN": "1000"}, "--max-usd", "1")
    assert rc == 75 and "could not list itself" in out and "disk full" in out and "not started" in out, (rc, out)
    assert set(os.listdir(str(PROJ / ".lanewise" / "runs"))) == runs_before, "nothing left of a run that never ran"


def run_unlogged():
    """A run whose ledger line cannot be written at its end stays listed and unmarked, counted by its whole usage, and
    the sweep logs it later, once. With the log off nothing would log it: it leaves the list and is marked."""
    wipe()
    clear(m.AVAIL_FILE)
    folders = PROJ / ".lanewise" / "runs"

    def run(env, append=None):
        before = set(os.listdir(str(folders)))
        out, err = io.StringIO(), io.StringIO()
        with mock.patch.dict(os.environ, env), redirect_stdout(out), mock.patch.object(sys, "stderr", err), \
                mock.patch.object(m, "ledger_append", append or m.ledger_append):
            rc = m.main(["run", "claude-sdk", "--model", "sonnet", "x"])
        m._live_runs_memo.update(at=None, runs=None)
        new = sorted(set(os.listdir(str(folders))) - before)
        assert rc == 0 and len(new) == 1, (rc, new, out.getvalue(), err.getvalue())
        return new[0], err.getvalue()

    def listed():
        return set(m.read_json(m.LIVE_RUNS_FILE, {}).get("runs") or {})

    # a run that ends as usual: what it costs, by its final usage (the fake's is less than its usage on the way)
    rid, _ = run({"FAKE_IN": "500000"})
    cost = json.loads(m.USAGE_FILE.read_text(encoding="utf-8").splitlines()[-1])["cost_usd"]
    assert 0 < cost < 0.5 and m.read_json(folders / rid / "meta.json", {}).get("status") and not listed(), cost
    wipe()
    rid, err = run({"FAKE_IN": "500000"}, append=lambda rec, when=None: False)
    meta = m.read_json(folders / rid / "meta.json", {})
    assert "the usage log could not be written" in err and rid in err, err
    assert not meta.get("status") and listed() == {rid}, "neither marked over nor off the list: %s" % meta
    assert not m.USAGE_FILE.exists()
    near(m.scope_spent(SCOPE, PROJ), cost)                          # its final usage, from the list
    # its orch gone and its files quiet, the sweep takes it as a run that died: found, priced, logged one time
    with mock.patch.object(m, "ORPHAN_QUIET_SECONDS", -9), mock.patch.object(m, "activity_pid_alive", lambda *a: False):
        found = [c for c in m.orphan_candidates(folders, time.time()) if c[0].name == rid]
    assert len(found) == 1, found
    fields, record, finished, swept = m.orphan_entry(*found[0])
    near(swept, cost)
    assert m.orphan_mark(found[0][0], fields, record, finished)
    assert not m.orphan_mark(found[0][0], fields, record, finished)
    assert m.read_json(folders / rid / "meta.json", {}).get("status") == "KILLED"
    assert m.USAGE_FILE.read_text(encoding="utf-8").count('"%s"' % rid) == 1
    m._live_runs_memo.update(at=None, runs=None)
    near(m.scope_spent(SCOPE, PROJ), cost)                          # … and once in the ledger
    wipe()
    rid, err = run({"FAKE_IN": "500000", "ORCH_USAGE_LOG": "0"})    # the log off: no line is due
    assert m.read_json(folders / rid / "meta.json", {}).get("status") and not listed(), "marked, off the list"
    assert "usage log" not in err, err
    wipe()


def provider_refusal():
    """The provider refuses a run for the plan credits: the profile is blocked until their period ends, as the forecast
    counts that period (credits_period), so its fallback takes over; with a cycle day, without one, and with the
    counter set to reset by month."""
    profiles, spend = HOME / "profiles.json", m.SPEND_FILE
    saved = [(p, p.read_bytes() if p.exists() else None) for p in (profiles, spend)]
    t = dt.datetime.now(dt.timezone.utc)
    ahead = (t + dt.timedelta(days=1)).day              # the cycle day comes before the calendar month ends

    def refused(cycle_day, reset=None):
        """→ (when the block ends, when the forecast's period ends, the profile a run gets next, why)."""
        fields = {"key": "ANTHROPIC_CREDITS_KEY", "credits": 100, "fallback": "spare"}
        if cycle_day:
            fields["cycle_day"] = cycle_day
        m.write_json(profiles, {"version": 1, "providers": {"claude-sdk": {"default": "credits", "profiles": {
            "credits": fields, "spare": {"key": "ANTHROPIC_SPARE_KEY"}}}}})
        clear(spend, m.AVAIL_FILE, m.USAGE_FILE, m.LIVE_RUNS_FILE, m.BALANCE_FILE, m.SPEND_CACHE_FILE)
        m._live_runs_memo.update(at=None, runs=None)
        m._exhaustion_memo.clear()
        if reset:
            expect(0, "", "spend", "limit", SCOPE, "100", "--reset", reset)
        buf = io.StringIO()
        with mock.patch.dict(os.environ, {"FAKE_REFUSE": "1"}), redirect_stdout(buf):
            rc = m.main(["run", "claude-sdk", "--model", "sonnet", "x"])
        assert rc == 75 and "[QUOTA_EXHAUSTED]" in buf.getvalue(), (rc, buf.getvalue())
        entry = (m.read_json(m.AVAIL_FILE, {}).get("entries") or {}).get(SCOPE) or {}
        assert entry.get("status") == "exhausted" and entry.get("source") == "auto", entry
        m._exhaustion_memo.clear()
        m._live_runs_memo.update(at=None, runs=None)
        prof = m.resolve_profile("claude-sdk", PROJ)
        return m.parse_iso(entry.get("until")), m.credits_forecast(SCOPE, PROJ)["end"], prof.name, prof.fallback_cause

    try:
        for cycle_day, reset in ((t.day, None), (None, None), (ahead, "month")):
            until, end, name, cause = refused(cycle_day, reset)
            assert until == end and (name, cause) == ("spare", "blocked"), (cycle_day, reset, until, end, name, cause)
            if not cycle_day or reset:
                first = m.month_start(real_now())
                assert (end.day, end.hour, end.month) == (1, 0, first.month % 12 + 1), (cycle_day, reset, end)
    finally:
        for p, data in saved:
            if data is None:
                clear(p)
            else:
                p.write_bytes(data)
        clear(m.AVAIL_FILE, m.USAGE_FILE, m.LIVE_RUNS_FILE, m.SPEND_CACHE_FILE)
        m._live_runs_memo.update(at=None, runs=None)
        m._exhaustion_memo.clear()


def other_session_stop():
    """A run on plan credits stops when another session's run brings them down to the reserve."""
    clear(m.LIVE_RUNS_FILE, m.USAGE_FILE)
    m.balance_store_manual(SCOPE, 6.0, real_now())
    fake_run("run-other", 0, cap=0.1)                             # another session's run, alive, nothing spent yet
    env = dict(os.environ, FAKE_IN="100", FAKE_STEPS="60", FAKE_SLEEP="1")
    proc = subprocess.Popen([sys.executable, ORCH, "run", "claude-sdk", "--model", "sonnet", "--max-usd", "0.5", "x"],
                            cwd=str(PROJ), env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    try:
        for _ in range(300):
            m._live_runs_memo.update(at=None, runs=None)
            if len(m.live_runs()) == 2:
                break
            time.sleep(0.1)
        assert len(m.live_runs()) == 2, m.live_runs()
        m.write_json(PROJ / ".lanewise" / "runs" / "run-other" / "usage_live.json",
                     {"input_tokens": 1750000, "output_tokens": 0, "model": "claude-sonnet-5-5"})    # $3.50: ≈$2.50 left
        out = proc.communicate(timeout=120)[0].decode("utf-8", "replace")
    finally:
        if proc.poll() is None:
            proc.kill()
            proc.wait()
    assert proc.returncode == 75 and "[SPEND_LIMIT]" in out and "came down to their reserve" in out, out
    clear(m.LIVE_RUNS_FILE)
    m._live_runs_memo.update(at=None, runs=None)


def concurrent_starts():
    """Four runs started at once on $12 with a $3 reserve, each capped at $4: two fit, the other two are refused,
    whatever the order."""
    clear(m.LIVE_RUNS_FILE, m.USAGE_FILE)
    m.balance_store_manual(SCOPE, 12.0, real_now())
    env = dict(os.environ, FAKE_IN="100", FAKE_STEPS="1", FAKE_SLEEP="45")
    procs = [subprocess.Popen([sys.executable, ORCH, "run", "claude-sdk", "--model", "sonnet", "--max-usd", "4", "x"],
                              cwd=str(PROJ), env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
             for _ in range(4)]
    outs = []
    try:
        for p in procs:
            outs.append((p.wait(timeout=180), p.stdout.read().decode("utf-8", "replace")))
    finally:
        for p in procs:
            if p.poll() is None:
                p.kill()
                p.wait()
    codes = sorted(rc for rc, _ in outs)
    assert codes == [0, 0, 75, 75], outs
    assert all("likely spend" in out and "CREDITS_RESERVE" in out for rc, out in outs if rc == 75), outs
    clear(m.LIVE_RUNS_FILE)
    m._live_runs_memo.update(at=None, runs=None)


def hook_reminder():
    clear(m.USAGE_SNAPSHOT, m.PROMO_FILE)
    t = real_now()
    m.write_json(m.USAGE_SNAPSHOT, {
        "updated": m.iso(t), "source": "statusline",
        "five_hour": {"used": 10.0, "resets_at": m.iso(t + dt.timedelta(hours=2)), "updated": m.iso(t)},
        "seven_day": {"used": 40.0, "resets_at": m.iso(t + dt.timedelta(hours=10)), "updated": m.iso(t)},
        "week_history": [[m.iso(t - dt.timedelta(hours=h)), float(u), m.iso(t + dt.timedelta(hours=r))]
                         for h, u, r in ((170, 50, -2), (130, 60, -2), (100, 5, 10), (24, 35, 10))]})
    out = expect(0, "💡 Claude week: ≈", "hook", "user-prompt", data='{"session_id": "cf-1"}')
    assert "would expire unused at the reset" in out, out
    assert "Claude week" not in orch("hook", "user-prompt", data='{"session_id": "cf-1"}')[1], "once a mark"
    clear(m.USAGE_SNAPSHOT)


check("orch promo reset --plan / --unplan / --used, and what it refuses", promo_commands)
check("orch profile set --credits-reserve, --opt parallel=N", profile_commands)
check("orch run claude-sdk: refused at the reserve and when its likely cost does not fit; --max-usd", run_refusals)
check("a run in progress: in runs_live.json, counted in orch status and the status line, gone at its end", run_in_progress)
check("a run stops when the credits reach their reserve (SPEND_LIMIT), or at its --max-usd (RUN_CAP); a run that "
      "cannot list itself does not start", run_stops)
check("a run whose ledger line cannot be written at its end stays listed and unmarked until the sweep logs it, once",
      run_unlogged)
check("the provider's refusal blocks plan credits until their period ends as the forecast counts it: the fallback "
      "takes over, with or without a cycle day or a month reset", provider_refusal)
check("a run stops when another session's run brings the credits down to their reserve", other_session_stop)
check("runs started together on plan credits: each counts the others, so only those that fit start", concurrent_starts)
check("the hook's 💡 reminder before the week ends, once", hook_reminder)
CREDITS_TEST
); cf_rc=$?
while IFS= read -r cf_line; do
  cf_line=${cf_line%$'\r'}
  case "$cf_line" in
    "OK "*) ok "${cf_line#OK }" ;;
    "NO "*) bad "${cf_line#NO }" ;;
    "") ;;
    *) printf '%s\n' "$cf_line" ;;
  esac
done <<<"$cf_out"
[[ $cf_rc -eq 0 ]] && ok "credits-forecast checks completed" || bad "credits-forecast checks aborted (rc=$cf_rc)"
