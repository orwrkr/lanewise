# ───────────────────────── status blocks: one model, three renderers ─────────────────────────
#
# What `orch status`, the SessionStart text, the hook events and the Telegram status say is built once, as blocks by
# source (the Claude subscription, plan credits, Codex, API keys, …), and rendered as terminal text, brief text or
# Telegram HTML, so a figure reads the same wherever it appears. A block is {title, short (on the phone), verdict, tag,
# heading, items}; the heading carries the verdict with its marker. The items, in order:
#   row     label, value (a text, or a list of facts), note (secondary), detail (left out of the brief text),
#           keep_note (True: the note shows in the brief text too; a text: the brief text's shorter note), phone (None:
#           "label: value"; False: not on the phone; a text or a list: those lines), phone_note (the phone's
#           secondary line, in italics)
#   advice  text (after "→ "), note, keep_note, phone (as in a row)
#   raw     a preformatted line (never wrapped)
#   foot    a footnote: the full text only

STATUS_MARKS = {"SURPLUS": "🔵", "OK": "🟢", "TIGHT": "🟡", "BLOCKED": "🔴"}
STATUS_WIDTH = 100             # terminal columns at most; continuation lines are indented under the value
STATUS_INDENT = "   "


def status_block(title, verdict=None, short=None, tag=None, heading=None):
    return {"title": title, "short": short or title, "verdict": verdict, "tag": tag, "heading": heading, "items": [],
            "exhausted": False}


def status_tight(block, exhausted=False):
    """A TIGHT block; `exhausted` (a limit or the money used up) marks it red, 'TIGHT (exhausted)', and the verdict
    word stays TIGHT, the word the routing rules read. A word instead of True names the state: 'blocked' →
    'TIGHT (blocked)'."""
    block["verdict"] = "TIGHT"
    block["exhausted"] = exhausted if isinstance(exhausted, str) and exhausted else bool(exhausted)


def status_used_up(five, week):
    """(why, phone) naming the subscription windows shown at 100%: 'the 5-hour window is used up'; None when neither
    is. `five`, `week`: a window whose first item is its used share, or None."""
    full = [(name, short) for name, short, w in (("the 5-hour window", "5h window", five), ("the week", "week", week))
            if w and pct(w[0]) >= 100]
    if not full:
        return None
    why = "%s %s used up" % (" and ".join(n for n, _ in full), "are" if len(full) > 1 else "is")
    phone = " and ".join(s for _, s in full) + " used up"
    return why, phone[0].upper() + phone[1:]


def status_width():
    """The width the terminal text wraps at: the terminal's own when stdout is one (at most STATUS_WIDTH), else
    STATUS_WIDTH (hook text, pipes)."""
    try:
        if sys.stdout.isatty():
            import shutil
            return max(40, min(STATUS_WIDTH, shutil.get_terminal_size((STATUS_WIDTH, 24)).columns - 1))
    except Exception:
        pass
    return STATUS_WIDTH


def status_row(block, label, value, note=None, detail=False, keep_note=False, phone=None, phone_note=None):
    block["items"].append({"kind": "row", "label": label, "value": value, "note": note, "detail": detail,
                           "keep_note": keep_note, "phone": phone, "phone_note": phone_note})


def status_advice(block, text, note=None, phone=None, keep_note=False):
    block["items"].append({"kind": "advice", "text": text, "note": note, "phone": phone, "keep_note": keep_note})


def status_note(item, brief):
    """The note an item shows: all of it in the full text; in the brief text only a kept one, or its shorter form."""
    if not item.get("note") or (brief and not item.get("keep_note")):
        return None
    return item["keep_note"] if brief and isinstance(item["keep_note"], str) else item["note"]


def status_raw(block, text, detail=False, phone=None):
    block["items"].append({"kind": "raw", "text": text, "detail": detail, "phone": phone})


def status_foot(block, text):
    block["items"].append({"kind": "foot", "text": text})


def status_heading(block, short=False):
    """'🔵 Claude subscription — SURPLUS', '🔴 … — TIGHT (exhausted)' (or '(blocked)'); no marker and no verdict word
    where there is none."""
    if block["heading"]:
        return block["heading"]
    title, verdict = block["short" if short else "title"], block["verdict"]
    if not verdict:
        return title
    if verdict == "TIGHT" and block.get("exhausted"):
        word = block["exhausted"] if isinstance(block["exhausted"], str) else "exhausted"
        return "🔴 %s — TIGHT (%s)" % (title, word)
    return "%s %s — %s" % (STATUS_MARKS[verdict], title, verdict)


def status_when(t):
    """'03:00' today, 'Wed 06:00' within the next six days, else 'Dec 27 03:00' (local): a reset, the same in every
    renderer."""
    t = t.astimezone()
    days = (t.date() - now().astimezone().date()).days
    if days == 0:
        return t.strftime("%H:%M")
    return t.strftime("%a %H:%M" if 0 < days < 7 else "%b %d %H:%M")


def status_wrap(text, first, rest, width):
    """`text` after the prefix `first`, wrapped at `width` columns with the continuation lines after `rest`; a text
    with line breaks keeps them. Without a width, one line per line of the text."""
    out = []
    for para in str(text).split("\n"):
        head = first if not out else rest
        if not width:
            out.append(head + para)
            continue
        import textwrap           # here: the status line renders unwrapped text and needs no more modules
        out += textwrap.wrap(para, width=width, initial_indent=head, subsequent_indent=rest, break_long_words=False,
                             break_on_hyphens=False) or [head.rstrip()]
    return out


def status_block_lines(block, brief=False, width=-1, prefix=""):
    """The lines of one block in the terminal: the heading, then the items indented, the row labels aligned. Width -1:
    status_width(); None: unwrapped."""
    if width == -1:
        width = status_width()
    heading = status_heading(block) + (" · %s" % block["tag"] if block["tag"] else "")
    # a heading given whole (it names a path) stays on one line
    lines = status_wrap(heading, prefix, STATUS_INDENT, None if block["heading"] else width)
    items = [i for i in block["items"] if not (brief and (i.get("detail") or i["kind"] == "foot"))]
    pad = max([len(i["label"]) for i in items if i["kind"] == "row"] or [0])
    pad = pad + 3 if pad else 0
    for i in items:
        if i["kind"] == "row":
            values = i["value"] if isinstance(i["value"], list) else [i["value"]]
            if brief and values:
                values = [" · ".join(values)]
            note = status_note(i, brief)
            for n, value in enumerate(values):
                if note and n == len(values) - 1:
                    value = "%s · %s" % (value, note)
                label = i["label"] if n == 0 else ""
                lines += status_wrap(value, STATUS_INDENT + label.ljust(pad), STATUS_INDENT + " " * pad, width)
        elif i["kind"] == "advice":
            note = status_note(i, brief)
            text = i["text"] + (" · %s" % note if note else "")
            lines += status_wrap(text, STATUS_INDENT + "→ ", STATUS_INDENT + "  ", width)
        elif i["kind"] == "raw":
            lines += [STATUS_INDENT + line for line in str(i["text"]).split("\n")]
        else:
            lines += status_wrap(i["text"], STATUS_INDENT, STATUS_INDENT, width)
    return lines


def status_text(blocks, brief=False, width=-1, prefix=""):
    """The blocks as terminal text, a blank line between them; `brief`: what matters, for the session start and the
    hook events."""
    if width == -1:
        width = status_width()
    return "\n\n".join("\n".join(status_block_lines(b, brief, width, prefix)) for b in blocks if b)


def status_phone_lines(item):
    """[(line, italic)] of one item on the phone."""
    phone = item.get("phone")
    if phone is False or item["kind"] == "foot":
        return []
    if item["kind"] == "raw":
        return [(item["text"].strip(), False)]
    if phone is None:
        if item["kind"] == "advice":
            phone = item["text"]
        else:
            values = item["value"] if isinstance(item["value"], list) else [item["value"]]
            phone = list(values)
            if item["label"]:
                phone[0] = "%s: %s" % (item["label"], phone[0])
    lines = [phone] if isinstance(phone, str) else list(phone)
    if item["kind"] == "advice":
        return [("→ " + line, False) for line in lines]
    out = [(line, False) for line in lines]
    if item["phone_note"]:
        out.append((item["phone_note"], True))
    return out


def status_html(blocks, clean=None):
    """The blocks as Telegram HTML: bold headings with the marker, short lines for a phone, secondary details in
    italics, nothing aligned by spaces. `clean` masks each text before it is escaped."""
    import html

    def esc(text):
        return html.escape(clean(str(text)) if clean else str(text), quote=False)

    out = []
    for block in blocks:
        if not block:
            continue
        lines = ["<b>%s</b>" % esc(status_heading(block, short=True))]
        for item in block["items"]:
            for text, italic in status_phone_lines(item):
                lines += [("<i>%s</i>" if italic else "%s") % esc(part) for part in str(text).split("\n")]
        out.append("\n".join(lines))
    return "\n\n".join(out)


def status_plain(markup):
    """The text of Telegram HTML without its tags and escapes: what is sent when Telegram refuses the HTML. Every tag
    goes (a literal < is always escaped, so a '<' starts a tag), then the escapes."""
    import html
    return html.unescape(re.sub(r"<[^>]*>", "", markup))


class EventText(str):
    """A hook event made of status blocks: as a string, what the session reads; `blocks` for Telegram."""

    def __new__(cls, blocks, prefix):
        self = str.__new__(cls, "\n".join(status_text([b], brief=True, prefix=prefix) for b in blocks))
        self.blocks = blocks
        return self
