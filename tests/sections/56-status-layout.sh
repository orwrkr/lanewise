# needs:
echo "── a readable status: blocks by source, verdicts in headings, one model and three renderers"
# The block model and its renderers run in process on hand-made blocks; the Claude, plan credits and API keys blocks are
# built by the real code in a home of their own (the credits' forecast is fixed). Emits OK/NO lines, turned into checks.
sl_out=$($PY -B - "$(native "$PLUGIN/bin/orch")" "$(native "$T/status-layout")" <<'STATUS_LAYOUT_TEST'
import datetime as dt
import importlib.machinery
import importlib.util
import json
import os
import re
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
for name in ("ORCH_PROFILES", "ORCH_USAGE_LOG", "ORCH_LEAD", "ORCH_LEAD_KEY"):
    os.environ.pop(name, None)
loader = importlib.machinery.SourceFileLoader("layout_orch", ORCH)
m = importlib.util.module_from_spec(importlib.util.spec_from_loader("layout_orch", loader))
loader.exec_module(m)


def check(name, fn):
    try:
        fn()
        print("OK " + name)
    except Exception:
        print("NO " + name + " :: " + traceback.format_exc().replace("\n", " | "))


def sample():
    b = m.status_block("Claude subscription", "SURPLUS", short="Claude")
    m.status_row(b, "5-hour window", "6% now, ≈30% by 03:00 (in 3h 56m)", phone="5h window: 6% → ≈30% by 03:00")
    m.status_row(b, "week", "87% now, ≈94% by Wed 06:00", note="reserve 10%", phone="Week: 87% → ≈94% by Wed 06:00")
    m.status_row(b, "sessions", "3 active", detail=True, phone=False)
    m.status_advice(b, "≈60% of the window would expire: give subtasks to Claude subagents until 03:00",
                    note="beyond the reserve at the current pace (window average) · orch guide budget",
                    phone="give subtasks to Claude: ≈60% of the window would expire")
    m.status_row(b, "offer", "usage counts ×0.5 until Jan 4 03:00", phone="🎁 usage ×0.5 until Jan 4")
    m.status_foot(b, "a footnote of the full text only")
    return b


def aligned():
    lines = m.status_text([sample()]).split("\n")
    assert lines[0] == "🔵 Claude subscription — SURPLUS", lines
    labels = ("5-hour window", "week", "sessions", "offer")
    rows = [l for l in lines if l.strip().split("  ")[0] in labels]
    assert len(rows) == 4, lines
    starts = {l.index(v) for l, v in zip(rows, ("6% now", "87% now", "3 active", "usage counts"))}
    assert starts == {3 + len("5-hour window") + 3}, (starts, lines)
    assert all(l.startswith("   ") for l in lines[1:]), lines
    assert "   week            87% now, ≈94% by Wed 06:00 · reserve 10%" in lines, lines
    assert "   → ≈60% of the window would expire: give subtasks to Claude subagents until 03:00 · beyond the" in lines, lines
    assert lines[-1] == "   a footnote of the full text only", lines


def wrapped():
    b = m.status_block("API keys")
    long = " ".join("word%02d" % i for i in range(40))
    m.status_row(b, "DeepSeek@work", long)
    m.status_row(b, "x", "short")
    lines = m.status_text([b]).split("\n")
    assert len(lines) > 4 and all(len(l) <= m.STATUS_WIDTH for l in lines), lines
    col = 3 + len("DeepSeek@work") + 3
    assert lines[1][col:].startswith("word00") and lines[2].startswith(" " * col) and lines[2][col] != " ", lines
    assert " ".join(" ".join(l.split()) for l in lines[1:-1]) == "DeepSeek@work " + long, lines
    assert m.status_text([b], width=None).split("\n")[1].endswith("word39"), "unwrapped: one line per row"
    path = m.status_block("Executor profiles for /" + "x" * 120, heading="Executor profiles for /" + "x" * 120)
    assert m.status_text([path]).count("\n") == 0, "a heading given whole is never wrapped"


def markers():
    want = {"SURPLUS": "🔵", "TIGHT": "🟡", "EXHAUSTED": "🔴", "OK": "🟢"}
    for verdict, mark in want.items():
        b = m.status_block("Codex subscription", verdict, short="Codex")
        assert m.status_heading(b) == "%s Codex subscription — %s" % (mark, verdict), m.status_heading(b)
        assert m.status_html([b]) == "<b>%s Codex — %s</b>" % (mark, verdict), m.status_html([b])
    plain = m.status_block("Availability restrictions")
    assert m.status_heading(plain) == "Availability restrictions", "no verdict: no marker, no verdict word"
    assert m.status_text([sample(), plain]).count("\n\n") == 1, "a blank line between blocks"


def brief():
    full, short = m.status_text([sample()]), m.status_text([sample()], brief=True)
    for gone in ("3 active", "reserve 10%", "orch guide budget", "footnote"):
        assert gone in full and gone not in short, (gone, short)
    for kept in ("🔵 Claude subscription — SURPLUS", "6% now", "87% now", "→ ≈60% of the window would expire", "usage counts"):
        assert kept in short, (kept, short)
    b = m.status_block("API keys")
    m.status_row(b, "DeepSeek@work", ["month $5.30 of $6 limit (88%)", "account $0.47 (1m ago)"])
    assert m.status_text([b], brief=True).split("\n")[1].endswith("month $5.30 of $6 limit (88%) · account $0.47 (1m ago)")
    assert m.status_text([b]).count("\n") == 2, "the full text: one fact per line"


def html():
    b = m.status_block("Executor profiles <x> & y")
    m.status_row(b, "DeepSeek", "rules: never <main> & keep \"docs\"", phone_note="note <i>")
    m.status_advice(b, "use a < b & c")
    out = m.status_html([b])
    assert out == ("<b>Executor profiles &lt;x&gt; &amp; y</b>\nDeepSeek: rules: never &lt;main&gt; &amp; keep \"docs\"\n"
                   "<i>note &lt;i&gt;</i>\n→ use a &lt; b &amp; c"), out
    assert m.status_plain(out) == ("Executor profiles <x> & y\nDeepSeek: rules: never <main> & keep \"docs\"\nnote <i>\n"
                                   "→ use a < b & c"), m.status_plain(out)
    assert m.status_html([b], lambda t: t.replace("main", "***")).count("***") == 1, "masked before escaping"
    msg, plain = m.telegram_status_message("work", m.status_html([sample()]))
    assert msg.startswith("work: <b>🔵 Claude — SURPLUS</b>") and plain.startswith("work: 🔵 Claude — SURPLUS"), msg


def phone():
    out = m.status_html([sample()])
    assert out.split("\n") == ["<b>🔵 Claude — SURPLUS</b>", "5h window: 6% → ≈30% by 03:00", "Week: 87% → ≈94% by Wed 06:00",
                               "→ give subtasks to Claude: ≈60% of the window would expire", "🎁 usage ×0.5 until Jan 4"], out


NOW = m.now()


CREDITS = {"limit": 100.0, "spent": 79.64, "left": 20.36, "end": NOW + dt.timedelta(days=4, hours=3), "pace": 75.94,
           "expire": 0.0, "state": "tight", "blocked": False, "console": None}


def real_blocks():
    reset = NOW + dt.timedelta(hours=3, minutes=56)
    m.save_usage({"five_hour": {"used": 6.0, "resets_at": m.iso(reset)},
                  "seven_day": {"used": 60.0, "resets_at": m.iso(NOW + dt.timedelta(days=2))}}, "statusline")
    mode, claude = m.claude_block(PROJ)
    with mock.patch.object(m, "credit_scopes", lambda where: ["claude-sdk@credits"]), \
            mock.patch.object(m, "credits_forecast", lambda *a, **k: dict(CREDITS)):
        credits = m.credits_blocks(PROJ)
    return mode, claude, credits


def renderers():
    mode, claude, credits = real_blocks()
    assert mode == "surplus" and claude["verdict"] == "SURPLUS", (mode, m.status_text([claude]))
    assert len(credits) == 1 and credits[0]["verdict"] == "TIGHT", credits
    blocks = [claude] + credits
    full, short, out = m.status_text(blocks), m.status_text(blocks, brief=True), m.status_html(blocks)
    for text in (full, short, out):         # the same facts, the same numbers, in every renderer
        for fact in ("6%", "60%", "$20.36 of $100", "$75.94/day", "→ only while Claude is TIGHT"):
            assert fact in text, (fact, text)
        projected = re.search(r"≈(\d+)% by", m.status_text([claude])).group(1)
        assert "≈%s%% by" % projected in text, (projected, text)
    assert full.startswith("🔵 Claude subscription — SURPLUS\n") and "\n\n🟡 Claude plan credits — TIGHT" in full, full
    assert out.startswith("<b>🔵 Claude — SURPLUS</b>\n") and "\n\n<b>🟡 Plan credits — TIGHT</b>\n" in out, out
    for line in out.split("\n"):
        assert "  " not in line and not line.startswith(" "), "never aligned by spaces on the phone: %r" % line
        if line and not line.startswith("→"):
            assert len(re.sub(r"<[^>]+>", "", line)) <= 40, "a phone line over 40 characters: %r" % line


def keys():
    (HOME / "secrets.env").write_text("DEEPSEEK_API_KEY_P=sk-fake-p\n", encoding="utf-8")
    scope = "deepseek@personal"
    fake = mock.MagicMock(label=scope, provider="deepseek", fallback_from=None, data={})
    shown = ([(fake, scope, 5.30, 5.78, "")], {scope: {"amount": 0.47, "currency": "USD", "at": m.iso(NOW)}})
    credit = mock.MagicMock(label="claude-sdk@credits", provider="claude-sdk", fallback_from=None, data={})
    with mock.patch.object(m, "active_profiles", lambda where: [(fake, scope), (credit, "claude-sdk@credits")]), \
            mock.patch.object(m, "shown_api_scopes", lambda where: shown), \
            mock.patch.object(m, "resolve_reset", lambda *a: "manual"), \
            mock.patch.object(m, "counter_cover", lambda *a: "manual, since Dec 14"), \
            mock.patch.object(m, "has_session_budget", lambda p: False), \
            mock.patch.object(m, "scope_credits", lambda s: (100.0, 27) if s.startswith("claude-sdk") else (None, None)):
        block = m.api_keys_block(PROJ)
    rows = [i for i in block["items"] if i["kind"] == "row"]
    assert len(rows) == 1 and rows[0]["label"] == "DeepSeek@personal", "one entry per key; plan credits not repeated"
    text = m.status_text([block])
    assert block["verdict"] == "TIGHT" and text.startswith("🟡 API keys — TIGHT"), text
    assert "top-up ≈$0.48 left of $5.78 ($5.30 spent, 92%) · manual, since Dec 14" in text, text
    assert "account $0.47 (just now)" in text and "→ DeepSeek@personal is at 92% of its limit: orch spend" in text, text
    assert "API spend" not in text and "est." not in text, "the spend is said once, labelled"
    out = m.status_html([block])
    assert "DeepSeek@personal\ntop-up ≈$0.48 left of $5.78\naccount $0.47 (just now)" in out, out


def event():
    m.save_usage({"five_hour": {"used": 6.0, "resets_at": m.iso(NOW + dt.timedelta(hours=3, minutes=56))},
                  "seven_day": {"used": 60.0, "resets_at": m.iso(NOW + dt.timedelta(days=2))}}, "statusline")
    e = m.budget_event("layout-1")
    assert e is not None and len(e.blocks) == 1, e
    assert e.startswith("💡 🔵 Claude subscription — SURPLUS\n"), e
    assert "Codex" not in e and "API keys" not in e and "plan credits" not in e, "only the block that changed: " + e
    assert "→ until " in e and "sessions" not in e, "the brief form: the lines that matter and the advice"
    assert m.budget_event("layout-1") is None, "announced once"
    assert m.status_html(e.blocks).startswith("<b>🔵 Claude — SURPLUS</b>"), "the event's blocks render for the phone"


check("terminal: rows aligned within a block, the advice after →, secondary details after ·", aligned)
check("terminal: wrapped at 100 columns, continuation lines under the value; a whole heading stays on one line", wrapped)
check("a marker and a verdict word per verdict, none without one; a blank line between blocks", markers)
check("brief: the verdict lines and advice, without the details, notes and footnotes", brief)
check("Telegram HTML: headings bold, notes italic, every text escaped (< and &), and its plain form", html)
check("Telegram HTML: the phone's own short lines", phone)
check("the same facts and numbers in the terminal, brief and Telegram renderers; phone lines short", renderers)
check("API keys: one entry per key, its parts labelled; plan credits left to their own block", keys)
check("a hook event shows only the block that changed, brief, and renders for Telegram", event)
STATUS_LAYOUT_TEST
); sl_rc=$?
while IFS= read -r sl_line; do
  sl_line=${sl_line%$'\r'}
  case "$sl_line" in
    "OK "*) ok "${sl_line#OK }" ;;
    "NO "*) bad "${sl_line#NO }" ;;
    "") ;;
    *) printf '%s\n' "$sl_line" ;;
  esac
done <<<"$sl_out"
[[ $sl_rc -eq 0 ]] && ok "status-layout checks completed" || bad "status-layout checks aborted (rc=$sl_rc)"
