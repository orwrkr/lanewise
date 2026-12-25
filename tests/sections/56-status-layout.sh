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


def flat(text):
    return " ".join(text.split())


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
    kept = m.project_root, m.PROFILES_FILE
    try:                        # a model copies the path into its tool calls: a lower-cased one is asked about
        m.project_root, m.PROFILES_FILE = (lambda w: "C:\\Users\\Me\\Proj"), m.Path(m.__file__)
        m_err, m.load_profiles = m.load_profiles, lambda *a, **k: (None, "unreadable")
        try:
            title = m.status_text([m.profiles_block("x")]).split("\n")[0]
        finally:
            m.load_profiles = m_err
    finally:
        m.project_root, m.PROFILES_FILE = kept
    assert title.startswith("Executor profiles for C:/Users/Me/Proj ("), title


def markers():
    want = {"SURPLUS": "🔵", "TIGHT": "🟡", "OK": "🟢"}
    for verdict, mark in want.items():
        b = m.status_block("Codex subscription", verdict, short="Codex")
        assert m.status_heading(b) == "%s Codex subscription — %s" % (mark, verdict), m.status_heading(b)
        assert m.status_html([b]) == "<b>%s Codex — %s</b>" % (mark, verdict), m.status_html([b])
    assert "EXHAUSTED" not in m.STATUS_MARKS, "no verdict word the routing rules do not know"
    b = m.status_block("Codex subscription", short="Codex")
    m.status_tight(b, exhausted=True)
    assert b["verdict"] == "TIGHT" and m.status_heading(b) == "🔴 Codex subscription — TIGHT (exhausted)", b
    assert m.status_html([b]) == "<b>🔴 Codex — TIGHT (exhausted)</b>", m.status_html([b])
    plain = m.status_block("Availability restrictions")
    assert m.status_heading(plain) == "Availability restrictions", "no verdict: no marker, no verdict word"
    assert m.status_text([sample(), plain]).count("\n\n") == 1, "a blank line between blocks"


def brief():
    full, short = m.status_text([sample()]), m.status_text([sample()], brief=True)
    kept = m.status_block("x")
    m.status_row(kept, "week", "87% now", note="reserve 10%", keep_note=True)
    m.status_advice(kept, "spend it", note="the long note · orch guide budget", keep_note="orch guide budget")
    assert m.status_text([kept], brief=True).split("\n")[1:] == ["   week   87% now · reserve 10%",
                                                                 "   → spend it · orch guide budget"], kept
    assert "the long note" in m.status_text([kept]), "the full note in the full text"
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
    raw = '<pre><code class="language-py">x &lt; 1</code></pre>\n<a href="https://x.test/?a=1&amp;b=2">a &amp; b</a> <s>c</s>'
    assert m.status_plain(raw) == "x < 1\na & b c", "the plain form has no tag at all: " + m.status_plain(raw)


def trimmed():
    # a change past 4096 characters whose cut lands inside a multi-line <pre> (a Markdown table or code block)
    blk = m.status_block("Claude subscription", "OK", short="Claude")
    m.status_row(blk, "5-hour window", "12% used", phone="5h window: 12%")
    md = "```py\n" + "\n".join("line %d < x & y" % i for i in range(800)) + "\n```"
    msg, plain = m.telegram_status_message("work", m.status_html([blk]) + "\n" + m.telegram_html(md))
    assert len(msg) <= m.TELEGRAM_MAX_CHARS and msg.endswith("</code></pre>\n…"), msg[-80:]
    assert msg.count("<pre") == msg.count("</pre>") and msg.count("<code") == msg.count("</code>"), "tags closed"
    assert "<" not in plain.replace("< x", "") and "line 1 < x & y" in plain, plain[:200]
    short, _ = m.telegram_status_message("work", m.status_html([blk]))
    assert not short.endswith("…"), "a short status is not cut"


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
            assert re.search(r"(?<![\d.$])" + re.escape(fact), text), (fact, text)     # "6%", not "16%"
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
    assert "DeepSeek@personal\ntop-up ≈$0.48 left of $5.78\naccount $0.47\n" in out, "no age of a fresh figure: " + out
    old = ([(fake, scope, 5.78, 5.78, "")], {scope: {"amount": 0.47, "currency": "USD",
                                                     "at": m.iso(NOW - dt.timedelta(hours=3))}})
    with mock.patch.object(m, "active_profiles", lambda where: [(fake, scope)]), \
            mock.patch.object(m, "shown_api_scopes", lambda where: old), \
            mock.patch.object(m, "resolve_reset", lambda *a: "manual"), \
            mock.patch.object(m, "counter_cover", lambda *a: "manual, since Dec 14"), \
            mock.patch.object(m, "has_session_budget", lambda p: False):
        full = m.api_keys_block(PROJ)
    text, out = m.status_text([full]), m.status_html([full])
    assert full["verdict"] == "TIGHT" and text.startswith("🔴 API keys — TIGHT (exhausted)\n"), text
    assert "→ DeepSeek@personal is at its limit: " in text and "account $0.47 (3h ago)" in text, text
    assert out.startswith("<b>🔴 API keys — TIGHT (exhausted)</b>") and "account $0.47 (3h ago)" in out, out


def week_exhausted():
    # a week at 100% with a fresh 5-hour window: TIGHT (exhausted), and the status line still reads the week as tight
    reset = NOW + dt.timedelta(hours=2)
    data = {"updated": m.iso(NOW), "source": "test",
            "five_hour": {"used": 40.0, "resets_at": m.iso(reset), "updated": m.iso(NOW)},
            "seven_day": {"used": 100.0, "resets_at": m.iso(NOW + dt.timedelta(days=2)), "updated": m.iso(NOW)}}
    m.write_json(m.USAGE_SNAPSHOT, data)
    mode, block = m.claude_block(PROJ)
    text, line = m.status_text([block]), m.claude_budget(PROJ)[1]
    assert mode == "tight" and block["exhausted"], (mode, text)
    assert "the week is used up" in flat(text) and "weekly limit is tight (" in flat(text), text
    assert "projected from" in flat(line), line
    assert m.short_mode(mode, line, week_shown=True) == "tight: week", line
    assert m.status_html([block]).startswith("<b>🔴 Claude — TIGHT (exhausted)</b>"), m.status_html([block])
    data["week_history"] = [[m.iso(NOW - dt.timedelta(hours=1)), 90.0, m.iso(NOW + dt.timedelta(days=2))]]
    m.write_json(m.USAGE_SNAPSHOT, data)
    mode, block = m.claude_block(PROJ)
    text, line = m.status_text([block]), m.claude_budget(PROJ)[1]
    assert "the week is used up" in flat(text) and "weekly limit is tight (" in flat(text), text
    assert "projected from" in flat(line) and m.short_mode(mode, line, week_shown=True) == "tight: week", line


def week_not_binding():
    # no weekly reserve and a week shown at 100% that is not the tight limit: why and the status line name the same one
    reset = NOW + dt.timedelta(hours=4)
    m.write_json(m.USAGE_SNAPSHOT, {"updated": m.iso(NOW), "source": "test",
        "five_hour": {"used": 95.0, "resets_at": m.iso(reset), "updated": m.iso(NOW)},
        "seven_day": {"used": 99.6, "resets_at": m.iso(NOW + dt.timedelta(minutes=5)), "updated": m.iso(NOW)}})
    with mock.patch.object(m, "budget_settings", lambda where=None: dict(m.BUDGET_DEFAULTS, week_reserve=0)):
        mode, block = m.claude_block(PROJ)
        text, line = m.status_text([block]), m.claude_budget(PROJ)[1]
    assert mode == "tight" and m.short_mode(mode, line) == "tight: 5h", (mode, line)
    assert "why at the current pace" in flat(text) and "the week is used up" not in flat(text), text


def rounded_full():
    # 99.5% shows as 100%: the exhausted marker and the why match the figure on the row
    reset = NOW + dt.timedelta(hours=2)
    m.write_json(m.USAGE_SNAPSHOT, {"updated": m.iso(NOW), "source": "test",
        "five_hour": {"used": 99.5, "resets_at": m.iso(reset), "updated": m.iso(NOW)}})
    mode, block = m.claude_block(PROJ)
    text = m.status_text([block])
    assert "100% now" in flat(text) and "why the 5-hour window is used up" in flat(text), text
    assert text.startswith("🔴 Claude subscription — TIGHT (exhausted)"), text
    assert m.short_mode(mode, m.claude_budget(PROJ)[1]) == "tight: 5h", m.claude_budget(PROJ)[1]


def fallback_non_api():
    # a login profile moved to its fallback has no spend scope: it is not an API key, and the status line, which has no
    # other place for it, still says so
    login = mock.MagicMock(label="codex@backup", provider="codex", fallback_from="work", fallback_cause="disabled",
                           data={})
    fake = mock.MagicMock(label="deepseek@personal", provider="deepseek", fallback_from=None, data={})
    shown = ([(fake, "deepseek@personal", 1.0, 10.0, "")], {})
    with mock.patch.object(m, "active_profiles", lambda where: [(fake, "deepseek@personal"), (login, None)]), \
            mock.patch.object(m, "shown_api_scopes", lambda where: shown), \
            mock.patch.object(m, "resolve_reset", lambda *a: "manual"), \
            mock.patch.object(m, "counter_cover", lambda *a: "manual, since Dec 14"), \
            mock.patch.object(m, "has_session_budget", lambda p: False), \
            mock.patch.object(m, "scope_credits", lambda s: (None, None)), \
            mock.patch.object(m, "resolve_profile", lambda *a, **k: login):
        block = m.api_keys_block(PROJ)
        items = m.spend_status_items(PROJ)
    text = m.status_text([block])
    assert "Codex@backup" not in text and "fallback for Codex@work" not in text, text
    assert [label for label, _, _ in items] == ["deepseek@personal", "codex@backup"], items
    assert items[1][1:] == ("Codex@backup", "fallback: Codex@work disabled"), items


def spend_logged(usd):
    """The ledger holds one run of Claude SDK@credits that cost `usd`, or nothing for 0: orch's own counter, as the
    runs check it (scope_spent), counts it for real."""
    for path in (m.USAGE_FILE, m.SPEND_CACHE_FILE):
        if path.exists():
            path.unlink()
    if usd:
        assert m.ledger_append({"kind": "run", "id": "run-spent", "provider": "claude-sdk", "label": "claude-sdk@credits",
                                "billing": "api", "project": m.canon_path(PROJ), "cost_usd": usd, "status": "OK"})


def credits_warning():
    # the 80% warning follows orch's own counter against the spend limit, as the runs and the 💡 events do
    def blocks(f, spent):
        spend_logged(spent)
        with mock.patch.object(m, "credit_scopes", lambda where: ["claude-sdk@credits"]), \
                mock.patch.object(m, "credits_forecast", lambda *a, **k: dict(f)), \
                mock.patch.object(m, "active_profiles", lambda where: []), \
                mock.patch.object(m, "resolve_spend", lambda *a, **k: {"limit": 100.0}), \
                mock.patch.object(m, "counter_cover", lambda *a: "credit period Dec 27 – Jan 27"):
            return m.credits_blocks(PROJ)
    console_85 = dict(CREDITS, left=15.0, spent=85.0, state="keep", expire=10.0, pace=1.0, console=(15.0, NOW))
    text = m.status_text(blocks(console_85, 0.0))
    assert "of its limit: orch spend" not in text, "a Console figure alone is not the spend warning: " + text
    console_50 = dict(CREDITS, left=50.0, spent=50.0, state="keep", expire=10.0, pace=1.0, console=(50.0, NOW))
    text = flat(m.status_text(blocks(console_50, 85.0)))
    spend_logged(0)
    assert "Claude SDK@credits is at 85% of its limit: orch spend" in text, text


def telegram_cuts():
    # Telegram counts UTF-16 units: emoji lines near the limit are cut, not sent over it
    two = "\n".join(["🎁" * 1400, "🎁" * 1400])
    assert len(two) < m.TELEGRAM_MAX_CHARS and m.telegram_len(two) > m.TELEGRAM_MAX_CHARS
    msg, plain = m.telegram_status_message("w", two)
    assert m.telegram_len(msg) <= m.TELEGRAM_MAX_CHARS and msg.endswith("\n…"), m.telegram_len(msg)
    # a single over-long line is cut too, closing a tag it leaves open and keeping tags and entities whole
    msg, plain = m.telegram_status_message("w", "<b>" + "a &amp; " * 1000 + "</b>")
    assert m.telegram_len(msg) <= m.TELEGRAM_MAX_CHARS and msg.endswith("</b>\n…"), msg[-40:]
    assert "&amp" not in msg.replace("&amp;", "") and "&lt" not in msg, "no partial entity"
    msg, plain = m.telegram_status_message("w", "x" * 5000)
    assert m.telegram_len(msg) <= m.TELEGRAM_MAX_CHARS and msg.startswith("w: xxx") and msg.endswith("…"), msg[-20:]
    assert m.telegram_status_message("w", "short")[0] == "w: short"
    # a block appended under a digest is cut to the digest's remaining room too
    blk = m.status_block("Claude subscription", "OK", short="Claude")
    m.status_row(blk, "x", "y", phone="🎁" * 3000)
    sent = []
    with mock.patch.object(m, "telegram_claude_block", lambda where: blk), \
            mock.patch.object(m, "telegram_send", lambda tok, chat, text, **kw: sent.append(text) or 1), \
            mock.patch.object(m, "telegram_mask", lambda t, *a, **k: t):
        out = m.telegram_deliver({"kind": "digest", "text": "y" * 3000, "dir": str(PROJ)},
                                 {"chat": "1", "label": "proj", "status": "line"}, "tok", {})
    assert out["result"] == "sent" and sent, out
    assert m.telegram_len(sent[0]) <= m.TELEGRAM_MAX_CHARS, m.telegram_len(sent[0])
    # …with emoji in the label and the digest too, and a message without a block
    del sent[:]
    with mock.patch.object(m, "telegram_claude_block", lambda where: blk), \
            mock.patch.object(m, "telegram_send", lambda tok, chat, text, **kw: sent.append(text) or 1), \
            mock.patch.object(m, "telegram_mask", lambda t, *a, **k: t):
        for status in ("line", "none"):
            out = m.telegram_deliver({"kind": "digest", "text": "🎁" * 3000, "dir": str(PROJ)},
                                     {"chat": "1", "label": "🎁" * 30, "status": status}, "tok", {})
            assert out["result"] == "sent", out
    assert [m.telegram_len(t) <= m.TELEGRAM_MAX_CHARS for t in sent] == [True, True], [m.telegram_len(t) for t in sent]
    assert sent[0].startswith("🎁" * 30 + ": 🎁") and "Claude" in sent[0], sent[0][:80]
    assert m.telegram_cut("ab🎁cd", 5) == "ab🎁…" and m.telegram_cut("ab🎁cd", 4) == "ab…", "no half of an emoji"


def exhausted():
    # the 100% cases from real numbers: the verdict word stays TIGHT, the heading says exhausted, why says what
    m.write_json(m.USAGE_SNAPSHOT, {})          # a reading of its own, not one compared with the window before
    m.save_usage({"five_hour": {"used": 100.0, "resets_at": m.iso(NOW + dt.timedelta(hours=1))},
                  "seven_day": {"used": 60.0, "resets_at": m.iso(NOW + dt.timedelta(days=2))}}, "statusline")
    mode, claude = m.claude_block(PROJ)
    text = m.status_text([claude])
    assert mode == "tight" and claude["verdict"] == "TIGHT", (mode, text)
    assert text.startswith("🔴 Claude subscription — TIGHT (exhausted)\n"), text
    assert "\n   why " in text and "why the 5-hour window is used up" in flat(text), text
    assert "TIGHT (exhausted)" in m.claude_budget(PROJ)[1] and "EXHAUSTED" not in text, "orch budget says the same"
    out = m.status_html([claude])
    assert out.startswith("<b>🔴 Claude — TIGHT (exhausted)</b>\n") and "\n5h window used up\n" in out, out
    e = m.budget_event("layout-full")
    assert e is not None and e.startswith("💡 🔴 Claude subscription — TIGHT (exhausted)\n"), e
    entry = {"five_hour": {"used": 40.0, "resets_at": m.iso(NOW + dt.timedelta(hours=2)), "measured": m.iso(NOW)},
             "seven_day": {"used": 100.0, "resets_at": m.iso(NOW + dt.timedelta(days=3)), "measured": m.iso(NOW)}}
    with mock.patch.object(m, "refresh_codex", lambda *a, **k: None), \
            mock.patch.object(m, "codex_state", lambda where=None: ({"reserve": 10, "week_reserve": 10}, "h", entry)):
        mode, codex = m.codex_block(PROJ)
    text = m.status_text([codex])
    assert mode == "tight" and codex["verdict"] == "TIGHT", (mode, text)
    assert text.startswith("🔴 Codex subscription — TIGHT (exhausted)") and "why the week is used up" in flat(text), text
    assert m.status_html([codex]).startswith("<b>🔴 Codex — TIGHT (exhausted)</b>"), m.status_html([codex])
    used = dict(CREDITS, left=0.0, spent=100.0, state="used")
    with mock.patch.object(m, "credit_scopes", lambda where: ["claude-sdk@credits"]), \
            mock.patch.object(m, "credits_forecast", lambda *a, **k: dict(used)):
        credits = m.credits_blocks(PROJ)
    text = m.status_text(credits)
    assert credits[0]["verdict"] == "TIGHT" and text.startswith("🔴 Claude plan credits — TIGHT (exhausted)"), text
    assert "state used up" in flat(text), text


def credits_extra():
    # 85% spent with credits left over: the 80% warning, the verdict the forecast's; a fallback says for which
    keep = dict(CREDITS, left=15.0, spent=85.0, state="keep", expire=10.0, pace=1.0)
    configured = mock.MagicMock(label="claude-sdk@main", provider="claude-sdk", data={})
    fb = mock.MagicMock(label="claude-sdk@credits", provider="claude-sdk", fallback_from="main", fallback_cause="limit",
                        data={})
    spend_logged(85.0)
    with mock.patch.object(m, "credit_scopes", lambda where: ["claude-sdk@credits"]), \
            mock.patch.object(m, "credits_forecast", lambda *a, **k: dict(keep)), \
            mock.patch.object(m, "active_profiles", lambda where: [(fb, "claude-sdk@credits")]), \
            mock.patch.object(m, "resolve_profile", lambda *a, **k: configured), \
            mock.patch.object(m, "has_session_budget", lambda p: p is configured), \
            mock.patch.object(m, "session_budget_text", lambda p, *a: "soft 20%"), \
            mock.patch.object(m, "resolve_spend", lambda *a, **k: {"limit": 100.0}):
        credits = m.credits_blocks(PROJ)
    spend_logged(0)
    text, short = m.status_text(credits), m.status_text(credits, brief=True)
    assert credits[0]["verdict"] == "OK" and text.startswith("🟢 Claude plan credits — OK"), text
    for t in (text, short):
        assert "→ Claude SDK@credits is at 85% of its limit: orch spend" in flat(t), t
        assert "fallback for Claude SDK@main (at its limit)" in flat(t), t
    assert "Claude SDK@main session: soft 20%" in flat(text), text
    assert text.split("\n")[-1].startswith("   → "), "the advice last: " + text

    def broken(*a, **k):
        raise ValueError("bad cycle day")
    with mock.patch.object(m, "credit_scopes", lambda where: ["claude-sdk@credits"]), \
            mock.patch.object(m, "credits_forecast", broken), \
            mock.patch.object(m, "scope_credits", lambda s: (100.0, 27)), \
            mock.patch.object(m, "counter_cover", lambda *a: "credit period Dec 27 – Jan 27"):
        credits = m.credits_blocks(PROJ)
    text = m.status_text(credits)
    assert len(credits) == 1 and credits[0]["verdict"] is None, "a failed forecast: the scope without a verdict"
    assert text.startswith("Claude plan credits · Claude SDK@credits") and "spent $0.00 of $100" in flat(text), text
    assert "forecast unavailable (bad cycle day)" in flat(text), text
    out = m.status_html(credits)
    assert "forecast unavailable" in out, "the phone says the forecast failed: " + out


def watch_phone():
    risks = [{"name": "Claude 5-hour window", "key": "five_hour", "kind": "five_hour", "used_text": "82% used",
              "reset": NOW + dt.timedelta(hours=2), "rate": 1.0, "basis": "window average", "projected": 137,
              "used": 82, "exhaust_at": NOW + dt.timedelta(hours=1)}]
    q = m.watch_question(risks)
    arrows = [l for l in m.status_html(q.blocks).split("\n") if l.startswith("→ ")]
    assert len(arrows) == 3 and arrows[0].startswith("→ pause until "), arrows
    assert arrows[1:] == ["→ continue, ask again later", "→ continue, don't ask again in this session"], arrows
    assert "orch watch answer continue-session" in q, "the session still gets the commands"


def width():
    with mock.patch.object(sys.stdout, "isatty", lambda: True), \
            mock.patch("shutil.get_terminal_size", lambda *a: os.terminal_size((61, 24))):
        assert m.status_width() == 60, m.status_width()
        lines = m.status_text([sample()]).split("\n")
        assert max(len(l) for l in lines) <= 60 and len(lines) > len(m.status_text([sample()], width=100).split("\n")), lines
    with mock.patch.object(sys.stdout, "isatty", lambda: True), \
            mock.patch("shutil.get_terminal_size", lambda *a: os.terminal_size((300, 24))):
        assert m.status_width() == m.STATUS_WIDTH, "at most 100 columns"
    with mock.patch.object(sys.stdout, "isatty", lambda: False):
        assert m.status_width() == m.STATUS_WIDTH, "not a terminal: 100 columns"


def event():
    m.save_usage({"five_hour": {"used": 6.0, "resets_at": m.iso(NOW + dt.timedelta(hours=3, minutes=56))},
                  "seven_day": {"used": 60.0, "resets_at": m.iso(NOW + dt.timedelta(days=2))}}, "statusline")
    e = m.budget_event("layout-1")
    assert e is not None and len(e.blocks) == 1, e
    assert e.startswith("💡 🔵 Claude subscription — SURPLUS\n"), e
    assert "Codex" not in e and "API keys" not in e and "plan credits" not in e, "only the block that changed: " + e
    assert "→ until " in e and "sessions" not in e, "the brief form: the lines that matter and the advice"
    assert "· API-billed: DeepSeek, API-key profiles · orch guide budget" in e, "the SURPLUS advice keeps its note: " + e
    assert "unused beyond the reserve" not in e and "· reserve 10%" in e, "the reserve kept, the long note not: " + e
    assert m.budget_event("layout-1") is None, "announced once"
    assert m.status_html(e.blocks).startswith("<b>🔵 Claude — SURPLUS</b>"), "the event's blocks render for the phone"


check("terminal: rows aligned within a block, the advice after →, secondary details after ·", aligned)
check("terminal: wrapped at 100 columns, continuation lines under the value; a whole heading stays on one line", wrapped)
check("a marker and a verdict word per verdict, none without one; a blank line between blocks", markers)
check("brief: the verdict lines and advice, without the details, notes and footnotes", brief)
check("Telegram HTML: headings bold, notes italic, every text escaped (< and &), and its plain form", html)
check("Telegram HTML: the phone's own short lines", phone)
check("the same facts and numbers in the terminal, brief and Telegram renderers; phone lines short", renderers)
check("API keys: one entry per key, its parts labelled; plan credits left to their own block; the limit reached", keys)
check("100% from real numbers (Claude, Codex, plan credits): TIGHT (exhausted), red, why says what", exhausted)
check("an exhausted week keeps the status line's weekly wording", week_exhausted)
check("a week shown at 100% that is not the tight limit does not replace the 5-hour reason", week_not_binding)
check("99.5% shows as 100%: the exhausted marker and the why match", rounded_full)
check("a login profile moved to its fallback: not in the API keys block, still in the status line", fallback_non_api)
check("plan credits: the 80% warning follows orch's spend counter and limit, not the Console figure", credits_warning)
check("Telegram: UTF-16 limits, a single over-long line, and a block under a digest all stay within 4096",
      telegram_cuts)
check("plan credits: the 80% warning, a fallback's note and session, plain figures when the forecast fails", credits_extra)
check("Telegram: a status cut to 4096 closes its tags; the plain form has none", trimmed)
check("the limit-watch question on the phone: all three answers", watch_phone)
check("terminal: the terminal's width when stdout is one, at most 100 columns", width)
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
