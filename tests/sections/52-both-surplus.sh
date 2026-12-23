# needs:
echo "── the Claude week that would expire, weighed against plan credits that would expire"
# The signal, the value of a week point, the comparison and the events run in process on a fixed clock with hand-made
# samples and a hand-made ledger; orch status, the hooks, the status line and the Telegram status run on the real clock
# in the same home. Emits OK/NO lines, turned into checks below.
bs_out=$($PY -B - "$(native "$PLUGIN/bin/orch")" "$(native "$T/both")" <<'BOTH_TEST'
import datetime as dt
import importlib.machinery
import importlib.util
import json
import os
import subprocess
import sys
import traceback
from pathlib import Path
from unittest import mock

try:
    sys.stdout.reconfigure(encoding="utf-8", errors="replace")
except Exception:
    pass

ORCH, BASE = sys.argv[1], Path(sys.argv[2])
HOME, PROJ = BASE / "home", BASE / "proj"
for d in (HOME, PROJ):
    d.mkdir(parents=True)
os.environ.update(ORCH_HOME=str(HOME), ORCH_PROJECT_DIR=str(PROJ), CODEX_HOME=str(BASE / "codex"), ORCH_BALANCE="off",
                  CLAUDE_CONFIG_DIR=str(BASE / "claude"), PYTHONIOENCODING="utf-8")
for name in ("ORCH_PROFILES", "ORCH_USAGE_LOG", "ORCH_LEAD"):
    os.environ.pop(name, None)
loader = importlib.machinery.SourceFileLoader("both_orch", ORCH)
m = importlib.util.module_from_spec(importlib.util.spec_from_loader("both_orch", loader))
loader.exec_module(m)
real_now = m.now

M = dt.datetime(2026, 11, 18, 12, 0).astimezone()               # Wednesday noon, local: the measurement
H = lambda hours: M + dt.timedelta(hours=hours)
RW = H(48)                                                      # the week resets on Friday noon
OLD = H(-120)                                                   # the reset before it
# 62 points over the last 7 days (6 of the old week, 56 of this one): 56% used → ≈74% at the reset, 23% unused
MAIN = [(-170, 50, OLD), (-130, 56, OLD), (-100, 10, RW), (-24, 40, RW)]
CFG = dict(m.BUDGET_DEFAULTS)
CREDITS = {"scopes": ["claude-sdk@credits"], "state": "surplus", "expire": 40.0, "left": 100.0}
WEEK_FIRST = ("🔵 Both would expire unused — SURPLUS\n   Claude week    ≈$117 (23% of the week)\n   plan credits   ≈$40\n"
              "   → spend the Claude week first: give Claude work to Claude subagents before orch run claude-sdk")
CREDITS_FIRST = ("🔵 Both would expire unused — SURPLUS\n   Claude week    ≈$117 (23% of the week)\n   plan credits   ≈$200\n"
                 "   → spend the plan credits first: give Claude work to orch run claude-sdk (it does not use the week)")


def flat(text):
    """A status text with its alignment and wrapping gone."""
    return " ".join(str(text).split())


def both_text():
    """(side, the block as unwrapped terminal text) of both_surplus, or None."""
    both = m.both_surplus(PROJ)
    return (both[0], m.status_text([both[1]], width=None)) if both else None


def check(name, fn, clock=True):
    try:
        if clock:
            credits = dict(CREDITS)
            with mock.patch.object(m, "now", return_value=M), \
                    mock.patch.object(m, "credit_scopes", lambda where: list(CREDITS["scopes"])), \
                    mock.patch.object(m, "credits_forecast", lambda *a, **k: dict(CREDITS)), \
                    mock.patch.object(m, "spend_cache_update", lambda: ([], False)):
                try:
                    fn()
                finally:
                    CREDITS.update(credits)
        else:
            fn()
        print("OK " + name)
    except Exception:
        print("NO " + name + " :: " + traceback.format_exc().replace("\n", " | "))


def near(got, want, eps=1e-6):
    assert got is not None and abs(got - want) < eps, (got, want)


def snapshot(samples=MAIN, used=56, reset=RW, at=M, five=None, week_at=None):
    """The status line's snapshot; what the sessions were told stays, the cached value per point does not."""
    old = m.read_json(m.USAGE_SNAPSHOT, {})
    snap = {k: old[k] for k in ("announced", "announced_both") if k in old}
    snap.update(updated=m.iso(at), source="statusline",
                seven_day={"used": float(used), "resets_at": m.iso(reset), "updated": m.iso(week_at or at)},
                week_history=[[m.iso(H(h)), float(u), m.iso(r)] for h, u, r in samples], history=[])
    if five is not None:
        snap["five_hour"] = {"used": float(five), "resets_at": m.iso(H(2)), "updated": m.iso(at)}
    m.write_json(m.USAGE_SNAPSHOT, snap)
    return snap


def run_record(when, cost, provider="claude", billing="subscription"):
    return {"kind": "run", "id": "%s-%s-%s" % (provider, billing, when.isoformat()), "project": "/work/p",
            "provider": provider, "label": provider, "billing": billing, "model": "claude-opus-5-5",
            "usage": {"input_tokens": 10, "output_tokens": 10}, "cost_usd": cost, "ts": when.isoformat()}


def ledger(records=()):
    m.USAGE_FILE.write_text("".join(json.dumps(r) + "\n" for r in records), encoding="utf-8")


def usage():
    """$310 of subscription use on Nov 12–18, one day of it a session still running; the rest must not count."""
    ledger([run_record(H(-168), 1000.0),                                     # Nov 11: before the 7 days
            run_record(H(-144), 100.0), run_record(H(-72), 100.0), run_record(H(0), 50.0),
            run_record(H(-48), 500.0, billing="api"), run_record(H(-47), 500.0, provider="claude-sdk", billing="api"),
            run_record(H(-46), 500.0, provider="codex")])
    day = H(-24).date().isoformat()
    m.write_json(m.session_tokens_path("live-session-1"), {
        "session": "live-session-1", "project": "/work/p", "paid_via": "subscription", "accounts": {"claude": "claude"},
        "daily": {day: {"claude-opus-5-5": {"in": 5, "cr": 0, "cw": 0, "out": 5, "cost": 60.0}}}})


def no_usage():
    ledger()
    path = m.session_tokens_path("live-session-1")
    if path.exists():
        path.unlink()


def promo(factor=None):
    if factor is None:
        if m.PROMO_FILE.exists():
            m.PROMO_FILE.unlink()
        return
    m.write_json(m.PROMO_FILE, {"version": 1, "resets": [], "windows": [
        {"provider": "claude", "factor": factor, "from": m.promo_iso(H(-24)), "until": m.promo_iso(H(100))}]})


# ── the week that would expire ──────────────────────────────────────────────────────────────────────────────────────
def signal():
    unused, reset = m.week_unused(snapshot(), CFG)
    near(unused, 100 - 10 * 48 / 168.0 - (56 + 62 / 168.0 * 48), 1e-4)
    assert reset == RW, reset
    assert m.week_unused(snapshot(), dict(CFG, week_surplus=23)) and not m.week_unused(snapshot(), dict(CFG, week_surplus=24))
    assert not m.week_unused(snapshot(), dict(CFG, week_surplus=0)), "off"
    assert not m.week_unused(snapshot([(-2, 1, H(165))], used=2, reset=H(165)), CFG), "a thin estimate"
    assert not m.week_unused(snapshot(week_at=H(-1)), CFG), "a stale weekly measurement"


def line():
    text = "\n   " + "expiring".ljust(16) + "week ≈23% would expire unused at the reset (Fri 12:00)"
    snapshot(five=10)
    mode, with_signal = m.claude_budget()
    assert mode == "surplus" and text in with_signal, (mode, with_signal)
    with mock.patch.object(m, "budget_settings", lambda where=None: dict(CFG, week_surplus=0)):
        assert m.claude_budget() == (mode, with_signal.replace(text, "")), "the signal changes nothing else"
    snapshot(five=95)
    mode, tight = m.claude_budget()
    assert mode == "tight" and text in tight, (mode, tight)
    snapshot()
    mode, no_five = m.claude_budget()
    assert mode == "unknown" and "56% now, ≈74% by Fri 12:00" in no_five and text in no_five, (mode, no_five)


check("the week signal: the share unused beyond the week reserve, from the threshold up; not when thin, stale or off", signal)
check("the Claude block names the week that would expire and its reset; the 5-hour window still decides the mode", line)


# ── the value of a week point ───────────────────────────────────────────────────────────────────────────────────────
def value():
    usage()
    near(m.week_value_estimate(snapshot()), 310 / 62.0)
    assert not m.DAILY_FILE.exists(), "the estimate writes no daily store"
    promo(0.5)                                                  # the last day's 16 points were 32 points of work
    near(m.week_value_estimate(snapshot()), 310 / 78.0)
    promo()
    with mock.patch.dict(os.environ, ORCH_USAGE_LOG="0"):
        assert m.week_value_estimate(snapshot()) is None


def value_spans():
    usage()
    near(m.week_value_estimate(snapshot([(-50, 30, RW)])), 110 / 26.0)     # samples begin on Monday: from Tuesday on
    near(m.week_value_estimate(snapshot([(-2, 30, RW)], used=32)), 210 / 32.0)     # hardly any: the current week


def value_none():
    usage()
    assert m.week_value_estimate(snapshot([(-30, 2, RW)], used=8)) is None, "under 10 points"
    no_usage()
    assert m.week_value_estimate(snapshot()) is None, "no estimate"


def value_cache():
    usage()
    snapshot()
    near(m.week_point_value(m.read_json(m.USAGE_SNAPSHOT, {})), 5.0)
    ledger([run_record(H(0), 9999.0)])
    near(m.week_point_value(m.read_json(m.USAGE_SNAPSHOT, {})), 5.0)
    m.save_usage({"seven_day": {"used": 56.0, "resets_at": m.iso(RW)}}, "statusline")
    near(m.read_json(m.USAGE_SNAPSHOT, {})["week_value"]["usd"], 5.0)        # a status line reading keeps it
    with mock.patch.object(m, "now", return_value=H(1.01)):
        assert m.week_point_value(m.read_json(m.USAGE_SNAPSHOT, {})) > 100


check("a week point's value: the subscription's use of 7 days per point consumed, as work; runs and live sessions", value)
check("a week point's value: from the first whole day of late samples, else the current week", value_spans)
check("a week point's value: none under 10 points or without an estimate", value_none)
check("a week point's value is kept in the snapshot for an hour", value_cache)


# ── the comparison ──────────────────────────────────────────────────────────────────────────────────────────────────
def verdict():
    usage()
    snapshot()
    assert both_text() == ("week", WEEK_FIRST), both_text()
    CREDITS.update(expire=200.0, left=200.0)
    snapshot()
    assert both_text() == ("credits", CREDITS_FIRST), both_text()


def shares():
    no_usage()
    snapshot()
    side, text = both_text()
    assert side == "credits" and text == (
        "🔵 Both would expire unused — SURPLUS\n   Claude week    ≈23% of the week\n"
        "   plan credits   ≈$40 (40% of the credits left)\n   compared       the shares: no value per week point\n"
        "   → spend the plan credits first: give Claude work to orch run claude-sdk (it does not use the week)"), (side, text)
    CREDITS.update(expire=10.0)
    side, text = both_text()
    assert side == "week" and "≈$10 (10% of the credits left" in text and "spend the Claude week first" in text, text


def one_side():
    usage()
    for state in ("keep", "tight", "used"):
        CREDITS["state"] = state
        snapshot()
        assert m.both_surplus(PROJ) is None, state
    CREDITS.update(state="surplus", scopes=[])
    assert m.both_surplus(PROJ) is None, "no plan credits"
    CREDITS["scopes"] = ["claude-sdk@credits"]
    snapshot(used=80)
    assert m.both_surplus(PROJ) is None, "the week does not expire"
    snapshot(week_at=H(-1))
    assert m.both_surplus(PROJ) is None, "a stale week"
    snapshot()
    with mock.patch.object(m, "profile_key", lambda *a, **k: "SOME_KEY"):
        assert m.both_surplus(PROJ) is None, "Claude bills a key"


def advice():
    usage()
    snapshot(five=95)
    text = both_text()[1]
    assert text.endswith("before orch run claude-sdk (once the 5-hour window is no longer TIGHT)"), text
    snapshot()
    with mock.patch.dict(os.environ, ORCH_LEAD="deepseek"):
        text = both_text()[1]
    assert text.endswith("give Claude work to orch run claude before orch run claude-sdk"), text


def status_line_alone():
    usage()
    snapshot(five=10)
    seen = []
    with mock.patch.object(m, "week_value_estimate", lambda snap: seen.append(1)):
        shown = m.claude_status_line(PROJ, "Claude")
        with mock.patch.object(m, "budget_settings", lambda where=None: dict(CFG, week_surplus=0)):
            off = m.claude_status_line(PROJ, "Claude")
    assert shown == off and "expire" not in shown and not seen, (shown, off, seen)


check("both would expire: the bigger loss goes first, both ways", verdict)
check("both would expire, no value per point: the unused shares are compared", shares)
check("no verdict when only one side would expire", one_side)
check("the advice keeps the 5-hour cap, and names orch run claude under another lead", advice)
check("the status line is unchanged and estimates nothing", status_line_alone)


# ── the hook event ──────────────────────────────────────────────────────────────────────────────────────────────────
def events():
    usage()
    snapshot(five=10)
    first = m.budget_event("s1")
    assert first.startswith("💡 🔵 Claude subscription — SURPLUS\n") and len(first.blocks) == 2, first
    assert flat(first).endswith(flat("💡 " + WEEK_FIRST)), first
    assert m.budget_event("s1") is None, "once"
    CREDITS.update(expire=200.0, left=200.0)
    assert flat(m.budget_event("s1")) == flat("💡 " + CREDITS_FIRST), "a change of side, without the unchanged mode"
    assert m.budget_event("s1") is None
    snapshot(five=10, week_at=H(-1))                            # an old weekly measurement: nothing learned
    assert m.budget_event("s1") is None
    snapshot(five=10)
    assert m.budget_event("s1") is None, "and nothing to repeat after it"
    CREDITS["state"] = "keep"
    assert m.budget_event("s1") is None
    CREDITS["state"] = "surplus"
    assert m.budget_event("s1") is None, "back on the same side within 3 hours: no news"
    CREDITS["state"] = "keep"
    assert m.budget_event("s1") is None
    snap = m.read_json(m.USAGE_SNAPSHOT, {})                     # away for longer than the cooldown
    snap["announced_both"]["s1"]["gone"] = m.iso(H(-3.5))
    m.write_json(m.USAGE_SNAPSHOT, snap)
    CREDITS["state"] = "surplus"
    assert flat(m.budget_event("s1")) == flat("💡 " + CREDITS_FIRST), "it appeared again"
    assert m.budget_event("s2", announce=False) is None
    assert m.budget_event("s2") is None, "recorded at session start"


check("a 💡 event when the verdict appears or changes side, once each", events)


# ── the programs, on the real clock ─────────────────────────────────────────────────────────────────────────────────
def orch(*args, data=""):
    r = subprocess.run([sys.executable, ORCH] + list(args), input=data.encode("utf-8"), stdout=subprocess.PIPE,
                       stderr=subprocess.STDOUT, cwd=str(PROJ), timeout=120)
    return r.returncode, r.stdout.decode("utf-8", "replace").replace("\r\n", "\n")


def expect(code, needle, *args, **kw):
    rc, out = orch(*args, **kw)
    assert rc == code and flat(needle) in flat(out), (args, rc, out)
    return out


def programs():
    for path in (m.USAGE_SNAPSHOT, m.PROMO_FILE, m.session_tokens_path("live-session-1")):
        if path.exists():
            path.unlink()
    t = real_now()
    at = lambda hours: t + dt.timedelta(hours=hours)
    (HOME / "secrets.env").write_text("ANTHROPIC_CREDITS_KEY=sk-ant-credits-fake\n", encoding="utf-8")
    tomorrow = (dt.datetime.now(dt.timezone.utc) + dt.timedelta(days=1)).day
    expect(0, "", "profile", "set", "claude-sdk", "credits", "--key", "ANTHROPIC_CREDITS_KEY", "--credits", "100",
           "--cycle-day", str(tomorrow))
    expect(0, "", "profile", "use", "claude-sdk", "credits")
    ledger([run_record(at(-30), 310.0)])
    m.write_json(m.USAGE_SNAPSHOT, {
        "updated": m.iso(t), "source": "statusline",
        "five_hour": {"used": 10.0, "resets_at": m.iso(at(2)), "updated": m.iso(t)},
        "seven_day": {"used": 56.0, "resets_at": m.iso(at(48)), "updated": m.iso(t)},
        "week_history": [[m.iso(at(h)), float(u), m.iso(at(r))] for h, u, r in
                         ((-170, 50, -120), (-130, 56, -120), (-100, 10, 48), (-24, 40, 48))]})
    line = WEEK_FIRST.replace("≈$40", "≈$100")
    status = expect(0, line, "status")
    blocks = status.split("\n\n")
    both = [n for n, b in enumerate(blocks) if b.startswith("🔵 Both would expire unused — SURPLUS")]
    assert both and blocks[both[0] - 1].startswith("🔵 Claude plan credits — SURPLUS · Claude SDK@credits"), status
    assert "week ≈23% would expire unused at the reset (" in status, status
    near(m.read_json(m.USAGE_SNAPSHOT, {})["week_value"]["usd"], 5.0)        # rate × minutes: not exactly 62 points
    phone = m.telegram_status_text(PROJ)
    assert ("<b>🔵 Both would expire unused — SURPLUS</b>\nClaude week: ≈$117 (23% of the week)\nplan credits: ≈$100\n"
            "→ spend the Claude week first") in phone, phone
    expect(0, line, "hook", "session-start", data='{"session_id": "bs-1"}')
    assert "Both would expire" not in expect(0, "", "hook", "user-prompt", data='{"session_id": "bs-1"}')
    expect(0, "💡 " + line, "hook", "user-prompt", data='{"session_id": "bs-2"}')
    snap = m.read_json(m.USAGE_SNAPSHOT, {})
    del snap["week_value"]
    m.write_json(m.USAGE_SNAPSHOT, snap)
    shown = expect(0, "week 56%", "statusline", data="{}")
    assert "expire unused" not in shown and "week_value" not in m.read_json(m.USAGE_SNAPSHOT, {}), shown
    expect(0, "week surplus ≥ 20%", "budget")
    expect(1, "week_surplus=off", "profile", "set", "claude", "main", "--opt", "week_surplus=200")
    expect(0, "", "profile", "set", "claude", "main", "--opt", "week_surplus=off")
    expect(0, "", "profile", "use", "claude", "main")
    out = expect(0, "Claude plan credits", "status")
    assert "Both would expire" not in out and "expire unused at the reset" not in out, out


check("orch status, the session start, the Telegram status, the hook and --opt week_surplus", programs, clock=False)
BOTH_TEST
); bs_rc=$?
while IFS= read -r bs_line; do
  bs_line=${bs_line%$'\r'}
  case "$bs_line" in
    "OK "*) ok "${bs_line#OK }" ;;
    "NO "*) bad "${bs_line#NO }" ;;
    "") ;;
    *) printf '%s\n' "$bs_line" ;;
  esac
done <<<"$bs_out"
[[ $bs_rc -eq 0 ]] && ok "both-surplus checks completed" || bad "both-surplus checks aborted (rc=$bs_rc)"
