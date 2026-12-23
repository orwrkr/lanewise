# needs:
echo "── plan credits: runs in progress, a forecast past the reset, never below zero, the pace both expiring need"
# The forecast, the blocks, the pace and the reminders run in process on a fixed clock with hand-made snapshots and
# records; the commands (orch promo, orch profile, orch status, orch run claude-sdk with a fake Agent SDK runner, the
# hooks) run on the real clock in a home of their own. Emits OK/NO lines, turned into checks below.
cf_out=$($PY -B - "$(native "$PLUGIN/bin/orch")" "$(native "$T/c58")" "$(native "$(command -v "$PY")")" <<'CREDITS_TEST'
import datetime as dt
import importlib.machinery
import importlib.util
import json
import os
import subprocess
import sys
import time
import traceback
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
def tight_before():
    clear(m.PROMO_FILE)
    snapshot()
    with mock.patch.object(m, "now", return_value=M):
        assert m.claude_tight_before(H(300), PROJ) == (None, True), "62 points a week never reach the cap"
        with mock.patch.object(m, "week_rate", rate(95)):
            hit, known = m.claude_tight_before(H(300), PROJ)     # this week ≈83%; the next one reaches 90% on day 6.6
            assert known and abs((hit - (RW + dt.timedelta(days=7 * 90 / 95.0))).total_seconds()) < 60, hit
            assert m.claude_tight_before(RW + dt.timedelta(days=6), PROJ) == (None, True), "the credits end before it"
        snapshot(used=90)
        with mock.patch.object(m, "week_rate", rate(0.2 * 168)):
            hit, known = m.claude_tight_before(H(300), PROJ)      # 90% now, the cap 97.1% is reached this week
            assert known and H(30) < hit < RW, hit
            promo([(H(30), H(10))])                               # used at 92%: then from 0 until Friday
            assert m.claude_tight_before(H(300), PROJ) == (None, True)
        clear(m.PROMO_FILE)
        snapshot([(-2, 1, H(165))], used=2, reset=H(165))
        assert m.claude_tight_before(H(300), PROJ) == (None, False), "a thin estimate: no forecast"
        clear(m.USAGE_SNAPSHOT)
        assert m.claude_tight_before(H(300), PROJ) == (None, False), "no week: no forecast"
        snapshot()
        with mock.patch.object(m, "profile_key", lambda *a, **k: "SOME_KEY"):
            assert m.claude_tight_before(H(300), PROJ) == (None, False), "Claude bills a key"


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
        f = fixed(lambda: m.credits_forecast(SCOPE, PROJ), records)
        assert f["state"] == "keep" and f["cause"] == "tight_at" and f["tight_at"] > RW, f
        text = flat(m.status_text(fixed(lambda: m.credits_blocks(PROJ), records), width=None))
        assert "keep them for the TIGHT Claude week expected from" in text, text
    clear(m.USAGE_SNAPSHOT)                                       # no forecast: the period's last week decides
    f = fixed(lambda: m.credits_forecast(SCOPE, PROJ), records)
    assert f["state"] == "keep" and f["cause"] is None, f
    f = fixed(lambda: m.credits_forecast(SCOPE, PROJ, past=False), records)
    assert f["state"] == "keep", "past=False asks no Claude forecast"


check("the Claude week expected TIGHT before a moment: this week, after a planned reset, the weeks after", tight_before)
check("plan credits: SURPLUS now when no TIGHT Claude is expected before they expire, else kept for it, and why", past_reset)


# ── runs in progress ────────────────────────────────────────────────────────────────────────────────────────────────
DEAD_PID = None


def dead_pid():
    global DEAD_PID
    if DEAD_PID is None:
        p = subprocess.Popen([sys.executable, "-c", "pass"])
        p.wait()
        DEAD_PID = p.pid
    return DEAD_PID


def fake_run(rid, tokens, pid=None, status=None, label=SCOPE, provider="claude-sdk", project=None):
    """A run folder with meta.json and usage_live.json, listed in runs_live.json; tokens of Sonnet input ($2 a 1M)."""
    run_dir = PROJ / ".lanewise" / "runs" / rid
    run_dir.mkdir(parents=True, exist_ok=True)
    meta = {"id": rid, "provider": provider, "label": label, "billing": "api", "pid": os.getpid() if pid is None else pid,
            "started": m.iso(real_now()), "host": m.run_host(), "platform": sys.platform,
            "cwd": str(PROJ), "model": "sonnet", "session": "s-other"}
    if status:
        meta["status"] = status
    m.write_json(run_dir / "meta.json", meta)
    m.write_json(run_dir / "usage_live.json", {"input_tokens": tokens, "output_tokens": 0, "model": "claude-sonnet-5-5"})
    data = m.read_json(m.LIVE_RUNS_FILE, {}) or {}
    data.setdefault("runs", {})[rid] = {"dir": str(run_dir), "label": label, "provider": provider, "model": "sonnet",
                                        "project": project if project is not None else m.canon_path(PROJ),
                                        "started": meta["started"], "session": "s-other"}
    m.write_json(m.LIVE_RUNS_FILE, data)
    m._live_runs_memo.update(at=None, runs=None)


def live_runs():
    clear(m.LIVE_RUNS_FILE, m.USAGE_SNAPSHOT)
    fake_run("run-a", 1000000)                                    # alive: $2.00
    fake_run("run-b", 500000, pid=dead_pid())                    # died, not logged yet: $1.00 spent, not running
    fake_run("run-c", 9000000, status="OK")                       # over and logged: the ledger counts it
    fake_run("run-d", 9000000, label="deepseek")                  # another scope
    with mock.patch.object(m, "scope_credits", lambda s: (100.0, 1) if s == SCOPE else (None, None)):
        usd, n, running = m.live_spend(SCOPE, PROJ)
        near(usd, 3.0)
        assert (n, running) == (2, 1), (n, running)
        near(m.live_spend(SCOPE, PROJ, exclude="run-a")[0], 1.0)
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
        usd, n, running = m.live_spend(SCOPE, PROJ)
    near(usd, 2.0)
    assert (n, running) == (1, 1)


check("runs in progress: priced from usage_live.json, a dead one counted until logged, a logged one not", live_runs)
check("a Claude executor counts as a consumer only while its run is alive", consumers)
check("the status line: the estimate counts the runs in progress and says how many run", status_line)
check("the sweep logs a dead run of runs_live.json as KILLED, and it leaves the live count", sweep)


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
    clear(m.USAGE_FILE)


check("never below zero: at the reserve, exhausted, blocked (no estimate shown as money), the Console asked", reserve_states)
check("a run's likely cost: the model's recent average on the key", likely)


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
    assert side == "week" and key == "week behind", (side, key)
    assert "pace needed ≈2 parallel Claude tasks: ≈2 on the subscription until Fri 12:00, ≈0.2 on the plan credits " \
        "until Mon 12:00 · a task ≈$2.00/h at API rates, the last 7 days" in text, text
    assert "behind the last 2 h: the week 0.7%/h of ≈0.9%/h needed; the credits $0.00/h of ≈$0.39/h needed" in text, text
    assert "→ spend the Claude week first" in text and "at most" not in text, text
    side, text, key, _ = both(MAIN + [(-2, 53, RW)], [record(1, 1.0)])
    assert key == "week" and "behind" not in text, (key, text)      # 1.5%/h and $0.50/h: on pace
    side, text, key, block = both(parallel=2)
    assert key == "week behind cannot", key
    assert "at most 2 at once (claude profile: --opt parallel=N): both cannot be used" in text, text
    assert "→ stop drawing the plan credits (their reserve stays): give the remaining Claude work to Claude subagents, " \
        "not to orch run claude-sdk" in text, text
    CREDITS.update(expire=500.0, left=600.0)
    side, text, key, _ = both(parallel=2)
    assert side == "credits" and key == "credits behind cannot" and "→ spend the plan credits first, down to their " \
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
    assert key == side == "week" and "pace" not in m.status_text([block]), m.status_text([block])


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


check("both expiring: the pace in parallel tasks, behind it, both cannot be used → stop drawing the credits", pace)
check("both expiring: a 💡 event when the pace falls behind", pace_event)


# ── the reminders before the week ends ──────────────────────────────────────────────────────────────────────────────
def reminders():
    clear(m.PROMO_FILE, m.USAGE_SNAPSHOT)
    with mock.patch.object(m, "now", return_value=M), mock.patch.object(m, "week_rate", rate(2 * 168)):
        snap = snapshot(used=60, reset=H(10), value=(5.0, 2.0), five=10)
        due = m.week_reminder(snap, CFG)
        assert due[0] == 12 and abs(due[1] - 19) < 1e-6 and due[2] == H(10) and not due[3], due
        text = m.week_reminder_text(snap, due)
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
    with mock.patch.object(m, "now", return_value=M), mock.patch.object(m, "week_rate", rate(2 * 168)):
        promo([(H(30), H(3))])
        snap = snapshot(used=60, reset=H(48), value=(5.0, 2.0))
        due = m.week_reminder(snap, CFG)
        assert due[0] == 4 and due[3] and "at the planned free reset 15:00" in m.week_reminder_text(snap, due), due
        snapshot(used=60, reset=H(48), at=H(-1), value=(5.0, 2.0))
        assert m.week_reminder(m.read_json(m.USAGE_SNAPSHOT, {}), CFG) is None, "a stale measurement says nothing"
    clear(m.PROMO_FILE, m.USAGE_SNAPSHOT)


check("12 h and 4 h before the week ends (a planned reset too): the reminder with the pace, in the block and line", reminders)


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
    expect(0, "free reset planned", "statusline", data="{}") if m.read_json(m.USAGE_SNAPSHOT, {}) else None
    expect(1, "no unused free reset", "promo", "reset", "claude", "--plan", stamp(40))       # after its deadline
    expect(1, "already passed", "promo", "reset", "claude", "--plan", "2020-01-01 10:00")
    expect(2, "", "promo", "reset", "claude", "--plan", stamp(5), "--used")
    expect(0, "no longer planned", "promo", "reset", "claude", "--unplan")
    expect(1, "no planned free reset", "promo", "reset", "claude", "--unplan")
    expect(0, "planned for " + stamp(6), "promo", "reset", "claude", "--plan", stamp(6))
    expect(0, "marked used", "promo", "reset", "claude", "--used")
    assert m.promo_planned("claude") is None, "a used reset is no plan"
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
    expect(0, "Saved", "balance", SCOPE, "--set", "2.50")
    out = expect(75, "CREDITS_RESERVE Claude SDK@credits — ≈$2.50 of $100 left by orch's estimate, the reserve is $3: "
                 "no run starts on them until", "run", "claude-sdk", "--model", "sonnet", "x")
    assert "orch balance claude-sdk@credits --set AMOUNT" in out, out
    expect(0, "all of it the $3 reserve", "status")
    expect(0, "Saved", "balance", SCOPE, "--set", "6")
    m.USAGE_FILE.write_text(json.dumps({"kind": "run", "label": SCOPE, "provider": "claude-sdk", "billing": "api",
                                        "model": "claude-sonnet-5-5", "cost_usd": 4.0, "project": m.canon_path(PROJ),
                                        "ts": m.iso(real_now() - dt.timedelta(days=40))}) + "\n" +
                            json.dumps({"kind": "other", "ts": m.iso(real_now())}) + "\n", encoding="utf-8")
    expect(0, "STATUS", "run", "claude-sdk", "--model", "sonnet", "x")          # the $4 run is too old to count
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
    import io
    from contextlib import redirect_stdout

    def run(env, *args):
        buf = io.StringIO()
        with mock.patch.dict(os.environ, env), redirect_stdout(buf):
            rc = m.main(["run", "claude-sdk", "--model", "sonnet"] + list(args) + ["x"])
        m._live_runs_memo.update(at=None, runs=None)
        return rc, buf.getvalue()

    m.balance_store_manual(SCOPE, 5.0, real_now())            # $5 left, reserve $3: a run spending $2.40 stops
    rc, out = run({"FAKE_IN": "400000", "FAKE_STEPS": "6", "FAKE_SLEEP": "1"})
    assert rc == 75 and "[SPEND_LIMIT]" in out and "came down to their reserve (Claude SDK@credits" in out, (rc, out)
    rc, out = run({"FAKE_IN": "400000", "FAKE_STEPS": "6", "FAKE_SLEEP": "1"})
    assert rc == 75 and "CREDITS_RESERVE" in out, (rc, out)
    m.balance_store_manual(SCOPE, 90.0, real_now())
    rc, out = run({"FAKE_IN": "400000", "FAKE_STEPS": "6", "FAKE_SLEEP": "1"}, "--max-usd", "1.5")
    assert rc == 75 and "reached its cap ($1.50, --max-usd)" in out, (rc, out)
    assert not (m.read_json(m.LIVE_RUNS_FILE, {}).get("runs") or {})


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
check("a run stops when the credits reach their reserve, or at its --max-usd", run_stops)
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
