# ───────────────────────── limit promotions: usage factors and free limit resets (orch promo) ─────────────────────────
#
# A provider can offer that usage counts at a fraction for a while (half, say: the percentages rise half as fast, the
# cap stays 100%), and a free limit reset the person may use once before a deadline. orch learns of either only from
# the operator: `orch promo add|reset`, kept in ~/.lanewise/promotions.json under a lock of its own:
#   {"version": 1, "windows": [{provider, factor, from, until, note, added}],
#    "resets": [{provider, by, note, added, used, auto, reminded: [24, 3], planned}],
#    "daily": [{provider, at, until, note, added}]}  (times in UTC; reminded: hours; daily at: local wall clock HH:MM)
# Let f(t) be a provider's factor at time t, 1 outside every window. A rise of the used share over [a, b] is the work
# rise × (b − a) / ∫ₐᵇ f dt (promo_work), so the forecast's paces are work rates; a projection adds rate × ∫ f dt
# over the span ahead (promo_seconds), and promo_reach solves the same equation for the time a cap is reached. Every
# function that takes `provider=None` counts no promotion without one: API spend has none. With no window over a span
# each helper returns its plain value, not a recomputed one, so the forecast is then exactly what it was without them.
# A free reset clears the 5-hour and the weekly usage and leaves both reset times. The person uses it, never orch; a
# reading that shows the week fell by PROMO_RESET_DROP points under the same reset time marks the earliest one used.
# The operator may plan when to use it (`orch promo reset claude --plan WHEN`): until that moment the Claude forecast
# treats it as the end of the week (week_end), so what is unused by then counts as expiring.
# Readers here never fail and never write: the status line and the hooks take an unreadable file for an empty one,
# and only the `orch promo` commands report it (promo_load).

PROMO_FILE = ORCH_HOME / "promotions.json"
PROMO_LOCK = ORCH_HOME / ".promotions.lock"      # taken after the home lock, never before it
PROMO_PROVIDERS = ("claude", "codex")            # the subscriptions; `claude` covers its model keys (claude/opus) too
PROMO_WHERE = {"claude": "claude.ai Settings > Usage", "codex": "Codex's usage settings"}
PROMO_SOON_H = 24                # a window is announced this many hours before it starts
PROMO_RESET_DROP = 10            # points the week falls by, its reset time unchanged: a limit reset was used
PROMO_SAME_RESET_SECONDS = 600   # reset times closer than this are one window's, told more or less exactly
PROMO_REMIND_H = (3, 24)         # hours left before a free reset's deadline at which a reminder goes out, once each
_promo_parsed = {"text": None, "data": ([], [], [])}


def promo_base(provider):
    """claude/opus → claude, codex@work → codex: a promotion holds for the whole subscription."""
    return str(provider or "").strip().lower().partition("/")[0].partition("@")[0]


def promo_window_of(entry):
    """(provider, from, until, factor) of a stored window; None when it is malformed."""
    if not isinstance(entry, dict) or isinstance(entry.get("factor"), bool):
        return None
    try:
        factor = float(entry["factor"])
    except (KeyError, TypeError, ValueError):
        return None
    start, end = parse_iso(str(entry.get("from") or "")), parse_iso(str(entry.get("until") or ""))
    if not (start and end and start < end and 0 < factor < float("inf")) or entry.get("provider") not in PROMO_PROVIDERS:
        return None
    return entry["provider"], start, end, factor


def promo_reset_of(entry):
    """(provider, deadline) of a stored free reset; None when it is malformed."""
    by = parse_iso(str(entry.get("by") or "")) if isinstance(entry, dict) else None
    return (entry["provider"], by) if by and entry.get("provider") in PROMO_PROVIDERS else None


def promo_daily_clock(text):
    """'HH:MM' (two digits each) of a local time of day, or None."""
    m = re.fullmatch(r"(\d{1,2}):(\d{2})", str(text or "").strip())
    if not m:
        return None
    h, mi = int(m.group(1)), int(m.group(2))
    return "%02d:%02d" % (h, mi) if 0 <= h < 24 and 0 <= mi < 60 else None


def promo_daily_of(entry):
    """(provider, at 'HH:MM', until, added) of a stored daily reset; None when it is malformed."""
    if not isinstance(entry, dict) or entry.get("provider") not in PROMO_PROVIDERS:
        return None
    at = promo_daily_clock(entry.get("at"))
    until, added = parse_iso(str(entry.get("until") or "")), parse_iso(str(entry.get("added") or ""))
    if at is None or until is None or added is None:
        return None
    return entry["provider"], at, until, added


def promo_data():
    """([(provider, from, until, factor)] by start, [(provider, deadline, entry)] by deadline, [(provider, at,
    until, added, entry)] of daily resets) as stored now. A read without a lock that never fails: no file, an
    unreadable one or an odd entry is no promotion. The file is read each time (once in a status line run) and parsed
    only when its text changed."""
    try:
        text = _read_text_retry(PROMO_FILE)
    except (OSError, ValueError):
        return [], [], []
    if text != _promo_parsed["text"]:
        try:
            raw = json.loads(text)
        except (ValueError, RecursionError):
            raw = None
        raw = raw if isinstance(raw, dict) else {}
        lists = [raw.get(k) if isinstance(raw.get(k), list) else [] for k in ("windows", "resets", "daily")]
        windows = []
        for w in sorted((w for w in map(promo_window_of, lists[0]) if w), key=lambda w: w[1]):
            if not any(o[0] == w[0] and o[2] > w[1] for o in windows):     # an overlap edited in by hand: the first counts
                windows.append(w)
        resets = [r + (e,) for r, e in ((promo_reset_of(e), e) for e in lists[1]) if r]
        daily = [d + (e,) for d, e in ((promo_daily_of(e), e) for e in lists[2]) if d]
        _promo_parsed["data"] = windows, sorted(resets, key=lambda r: r[1]), daily
        _promo_parsed["text"] = text
    return _promo_parsed["data"]


def promo_daily(provider):
    """The stored daily reset record of the provider ({provider, at, until, note, added}), else None. At most one is
    stored per provider: the last one in the file stands."""
    base, out = promo_base(provider), None
    for p, _, _, _, e in promo_data()[2]:
        if p == base:
            out = e
    return out


def promo_windows(provider):
    """[(from, until, factor)] of a provider's usage windows by start; they never overlap (`orch promo add`)."""
    if not provider:
        return []
    base = promo_base(provider)
    return [w[1:] for w in promo_data()[0] if w[0] == base]


# ───────────── the arithmetic of the forecast ─────────────

def promo_seconds(a, b, provider=None, windows=None):
    """∫ f dt from a to b in seconds, f being the provider's usage factor: b − a when no window lies between them.
    `windows`: the provider's windows (promo_windows) when the caller has read them, for many calls in a row."""
    plain, counted = (b - a).total_seconds(), 0.0
    for start, end, factor in promo_windows(provider) if windows is None else windows:
        inside = (min(b, end) - max(a, start)).total_seconds()
        if inside > 0:
            plain -= inside
            counted += factor * inside
    return plain + counted


def promo_work(rise, a, b, provider=None):
    """The work behind a rise of the used share between a and b: rise × (b − a) / ∫ f dt, in points at factor 1."""
    span = (b - a).total_seconds()
    if span <= 0:                      # no time to spread it over: the factor at that moment
        return rise / next((f for start, end, f in promo_windows(provider) if start <= b < end), 1.0)
    counted = promo_seconds(a, b, provider)
    return rise if counted == span else rise * span / counted


def promo_reach(start, minutes, provider=None):
    """When ∫ f dt from `start` reaches `minutes`: the time a cap that far away at the current work rate is reached."""
    plain = start + dt.timedelta(minutes=minutes)
    left, t = minutes * 60.0, start
    for lo, hi, factor in promo_windows(provider):
        if hi <= t:
            continue
        before = max((lo - t).total_seconds(), 0.0)
        if left <= before:
            break
        left, t = left - before, max(t, lo)
        inside = (hi - t).total_seconds()
        if left <= inside * factor:
            return t + dt.timedelta(seconds=left / factor)
        left, t = left - inside * factor, hi
    return plain if t == start else t + dt.timedelta(seconds=left)


# ───────────── what is shown ─────────────

def promo_clock(t):
    """'10:59' for a time today, else 'Jan 4 03:00' (local)."""
    t = t.astimezone()
    return t.strftime("%H:%M") if t.date() == now().astimezone().date() else "%s %d %s" % (
        t.strftime("%b"), t.day, t.strftime("%H:%M"))


def promo_resets(provider):
    """[(deadline, entry)] of the provider's free limit resets still to be used, the earliest deadline first."""
    base, t = promo_base(provider), now()
    return [(by, e) for p, by, e in promo_data()[1] if p == base and not e.get("used") and by > t]


def promo_planned(provider):
    """When the operator plans to use a free limit reset of the provider (`orch promo reset --plan`): the earliest
    planned moment still ahead of an unused reset, not after its deadline; else None."""
    t, out = now(), None
    for by, e in promo_resets(provider):
        planned = parse_iso(str(e.get("planned") or ""))
        if planned is not None and t < planned <= by and (out is None or planned < out):
            out = planned
    return out


def promo_planned_passed(provider, since, until=None):
    """The latest moment after `since` (a measurement taken before it), up to now and before `until` (the natural
    reset), at which a free limit reset of the provider counts as used: the time it is marked used (`--used`, or the
    week seen to drop), else, while it is not, the time its use was planned for (`orch promo reset --plan`). The
    forecast counts the week from 0% then. A reset used at or before `since` is left out: the measurement already
    shows it. None without one."""
    base, t, out = promo_base(provider), now(), None
    for p, _, e in promo_data()[1]:
        moment = parse_iso(str(e.get("used") or e.get("planned") or ""))
        if p == base and moment is not None and since < moment <= t and (until is None or moment < until) \
                and (out is None or moment > out):
            out = moment
    return out


def promo_shown_windows(provider):
    """[(from, until, factor, in force)] of the windows in force or starting within PROMO_SOON_H hours."""
    t = now()
    return [(lo, hi, f, lo <= t) for lo, hi, f in promo_windows(provider)
            if hi > t and lo <= t + dt.timedelta(hours=PROMO_SOON_H)]


def promo_offers(provider):
    """[(text, where to use it or None, the phone's line)] of the provider's offers now."""
    out = []
    for lo, hi, f, on in promo_shown_windows(provider):
        span = "%suntil %s" % ("" if on else "from %s " % promo_clock(lo), promo_clock(hi))
        out.append(("usage counts ×%g %s" % (f, span), None, "🎁 usage ×%g %s" % (f, span)))
    for by, e in promo_resets(provider):
        planned = parse_iso(str(e.get("planned") or ""))
        plan = " (planned for %s)" % promo_clock(planned) if planned is not None and now() < planned <= by else ""
        out.append(("free limit reset available until %s%s" % (promo_clock(by), plan), PROMO_WHERE[promo_base(provider)],
                    "🎁 free reset until %s%s" % (promo_clock(by), plan)))
    return out


def promo_text(provider):
    """'usage counts ×0.5 until Jan 4 03:00; free limit reset available until Dec 25 10:59 (claude.ai Settings > Usage)'
    — the provider's offers now, or ''."""
    return "; ".join(text + (" (%s)" % where if where else "") for text, where, _ in promo_offers(provider))


def promo_block(provider, block):
    """A subscription's status block with the provider's offers as its last rows; a block for the offers alone when
    there is none; `block` as it is without offers."""
    offers = promo_offers(provider)
    if not offers:
        return block
    if block is None:
        block = status_block("%s subscription" % display_name(provider), short=display_name(provider))
        status_row(block, "limits", "not measured yet")
    for n, (text, where, phone) in enumerate(offers):
        status_row(block, "" if n else "offer", text, note=where, keep_note=True, phone=phone)
    return block


def promo_marks(provider):
    """The offers in the status line, as short as they stay clear: ['×0.5', '↺ free reset by Fri']."""
    marks = ["×%g" % f + ("" if on else " from " + promo_clock(lo)) for lo, _, f, on in promo_shown_windows(provider)]
    planned = promo_planned(provider)
    if planned is not None:
        return marks + ["↺ free reset planned %s" % status_when(planned)]
    return marks + ["↺ free reset by %s" % reset_day(by) for by, _ in promo_resets(provider)[:1]]


def promo_question_text(risks):
    """What the pause question adds while a free reset would lift a Claude limit at risk, with a space before; or ''."""
    ready = promo_resets("claude") if any(r.get("kind") in ("five_hour", "week") for r in risks) else []
    if not ready:
        return ""
    return (" A free limit reset is available until %s: it clears the 5-hour and the weekly usage (their reset times "
            "stay). The person uses it in %s; after that, work can simply continue." % (
                promo_clock(ready[0][0]), PROMO_WHERE["claude"]))


# ───────────── the file: changes under its lock ─────────────

def promo_load():
    """The whole file for a command that shows or changes it; StateError when it cannot be read or an entry in it is
    malformed: a change must not drop what it does not understand."""
    data = read_json(PROMO_FILE, {}, object_required=True)
    for key, valid in (("windows", promo_window_of), ("resets", promo_reset_of), ("daily", promo_daily_of)):
        entries = data.setdefault(key, [])
        if not isinstance(entries, list) or not all(valid(e) for e in entries):
            raise StateError("cannot read %s: a malformed entry in `%s`; fix it or remove the file" % (PROMO_FILE, key))
    return data


def promo_save(data):
    data["version"] = 1
    write_json(PROMO_FILE, data)


def promo_iso(t):
    return iso(t.astimezone(dt.timezone.utc))


def promo_week_fell(old, new, at):
    """True when the weekly window `new`, read at `at`, stands PROMO_RESET_DROP points or more under `old`, the reading
    before it, while the reset time is the same and still ahead: a limit reset, not the scheduled one."""
    if not (isinstance(old, dict) and isinstance(new, dict)):
        return False
    was, is_now = parse_iso(str(old.get("resets_at") or "")), parse_iso(str(new.get("resets_at") or ""))
    if not (was and is_now) or was <= at or abs((is_now - was).total_seconds()) >= PROMO_SAME_RESET_SECONDS:
        return False
    try:
        return round(float(old["used"]) - float(new["used"]), 6) >= PROMO_RESET_DROP
    except (KeyError, TypeError, ValueError):
        return False


def promo_mark_used(provider, old, new, at):
    """Mark the earliest free reset whose deadline had not passed at `at` as used then, when the week fell (see
    promo_week_fell). The caller saves the reading after this: a busy lock raises StateError, the reading waits for the
    next update, and the drop is seen again. An unreadable file holds no reset, so it never keeps a reading from being
    saved."""
    def usable(entries):
        return [(by, e) for p, by, e in entries if p == provider and not e.get("used") and by >= at]

    if not promo_week_fell(old, new, at) or not usable(promo_data()[1]):
        return False
    with state_lock(PROMO_LOCK):
        try:
            data = promo_load()
        except StateError:
            return False
        ready = usable([promo_reset_of(e) + (e,) for e in data["resets"]])
        if not ready:
            return False
        min(ready, key=lambda r: r[0])[1].update(used=promo_iso(at), auto=True, planned=None)
        promo_save(data)
    return True


# ───────────── the reminder before a free reset expires (a hook event) ─────────────

def promo_reminder_due(by, entry, t):
    """The hours mark (24 or 3) whose reminder is due for a free reset now, or None."""
    left = (by - t).total_seconds() / 3600.0
    if entry.get("used") or left <= 0:
        return None
    mark = next((h for h in PROMO_REMIND_H if left <= h), None)
    sent = entry.get("reminded") if isinstance(entry.get("reminded"), list) else []
    return mark if mark is not None and mark not in sent else None


def promo_week_text(provider):
    """'the week is 84% used now and resets at Dec 27 09:00' for a reminder, with the age of an old measurement."""
    week = measured = None
    try:
        if provider == "claude":
            snap = read_json(USAGE_SNAPSHOT, {})
            week, measured = usage_window(snap, "seven_day"), measured_at(snap, "seven_day")
        else:
            entry = codex_state()[2]
            week = codex_window(entry, "seven_day") if entry else None
            measured = week[2] if week else None
    except Exception:
        week = None
    if not week:
        return "there is no current figure for the week"
    return "the week is %d%% used now%s%s" % (pct(week[0]), watch_age(measured),
                                              " and resets at %s" % promo_clock(week[1]) if week[1] else "")


def promo_event():
    """The 💡 reminders due now: a free limit reset not used yet with 24 hours, then 3 hours left, each once on this
    machine (`reminded` in its entry). One read when nothing is due; the mark is written before the text is returned."""
    t = now()
    if not any(promo_reminder_due(by, e, t) for _, by, e in promo_data()[1]):
        return []
    due = []
    with state_lock(PROMO_LOCK):
        data = promo_load()
        for entry in data["resets"]:
            provider, by = promo_reset_of(entry)
            mark = promo_reminder_due(by, entry, t)
            if mark is None:
                continue
            sent = entry.get("reminded") if isinstance(entry.get("reminded"), list) else []
            entry["reminded"] = sent + [mark]
            due.append((provider, by))
        if due:
            promo_save(data)
    return ["💡 %s: the free limit reset expires %s, at %s. It clears the 5-hour and the weekly usage (their reset times "
            "stay); %s. Tell the user: use it in %s when the week's share is high and its natural reset is still far, "
            "or at once if a limit blocks work; not shortly before the natural weekly reset, which zeroes the week "
            "anyway." % (display_name(provider), human_delta(by), promo_clock(by), promo_week_text(provider),
                         PROMO_WHERE[provider]) for provider, by in due]


# ───────────── the command ─────────────

def promo_provider(name):
    base = promo_base(name)
    if base not in PROMO_PROVIDERS:
        raise SystemExit("orch: promotions are for a subscription's limits: %s, got %r" % (
            " or ".join(PROMO_PROVIDERS), name))
    if base != str(name).strip().lower():
        raise SystemExit("orch: a promotion covers the whole subscription, its models and accounts too: use %s, not %s"
                         % (base, name))
    return base


def promo_when(text, option):
    """A time as `orch quota set --until` takes it, or an ISO time with an offset (2026-12-21T11:00-08:00, …Z), or now."""
    s = str(text).strip()
    if s.lower() == "now":
        return now()
    try:
        t = parse_until(s[:-1] + "+00:00" if re.match(r"\d{4}-.*[Zz]$", s) else s)
    except (ValueError, OverflowError):
        raise SystemExit("orch: cannot parse time %r" % text)
    if t is None:
        raise SystemExit("orch: %s needs a time (2026-12-21T11:00-08:00, 2026-12-21 22:00, +3h)" % option)
    return t


def promo_stamp(t):
    return t.astimezone().strftime("%Y-%m-%d %H:%M")


def promo_rows(data):
    """([window rows], [reset rows], [daily rows]) for the list and --json, newest first; a window's index is counted
    per provider."""
    t, count, windows, resets, daily = now(), {}, [], [], []
    for e in sorted(data["windows"], key=lambda e: promo_window_of(e)[1], reverse=True):
        provider, lo, hi, factor = promo_window_of(e)
        count[provider] = count.get(provider, 0) + 1
        windows.append({"provider": provider, "index": count[provider], "factor": factor, "from": iso(lo.astimezone()),
                        "until": iso(hi.astimezone()), "note": e.get("note"),
                        "state": "ended" if hi <= t else "in force" if lo <= t else "upcoming", "entry": e})
    for e in sorted(data["resets"], key=lambda e: promo_reset_of(e)[1], reverse=True):
        provider, by = promo_reset_of(e)
        used = parse_iso(str(e.get("used") or ""))
        planned = parse_iso(str(e.get("planned") or ""))
        resets.append({"provider": provider, "by": iso(by.astimezone()), "note": e.get("note"),
                       "used": iso(used.astimezone()) if used else None, "auto": bool(e.get("auto")),
                       "planned": iso(planned.astimezone()) if planned else None,
                       "state": "used" if e.get("used") else "expired" if by <= t else "available"})
    for e in sorted(data.get("daily") or [], key=lambda e: promo_daily_of(e)[3], reverse=True):
        provider, at, until, added = promo_daily_of(e)
        daily.append({"provider": provider, "at": at, "until": iso(until.astimezone()), "note": e.get("note"),
                      "added": iso(added.astimezone()), "state": "ended" if until <= t else "in force"})
    return windows, resets, daily


def promo_show(as_json):
    windows, resets, daily = promo_rows(promo_load())
    if as_json:
        print(json.dumps({"windows": [{k: v for k, v in w.items() if k != "entry"} for w in windows],
                          "resets": resets, "daily": daily}, indent=2, ensure_ascii=False))
        return 0
    if not windows and not resets and not daily:
        print("No limit promotions recorded. An offer: orch promo add claude --factor 0.5 --from WHEN --until WHEN; "
              "a free limit reset: orch promo reset claude --by WHEN; a daily reset: orch promo daily codex --at HH:MM "
              "--until WHEN")
        return 0
    if windows:
        print("Usage windows (what a unit of usage counts as):")
        for w in windows:
            print("  %-7s [%d] ×%-5g %s → %s  %s%s" % (
                w["provider"], w["index"], w["factor"], promo_stamp(parse_iso(w["from"])),
                promo_stamp(parse_iso(w["until"])), w["state"], " · " + w["note"] if w["note"] else ""))
    if resets:
        print("Free limit resets:")
        for r in resets:
            state = r["state"]
            if state == "used" and r["used"]:
                state += " %s%s" % (promo_stamp(parse_iso(r["used"])), " (seen in the usage)" if r["auto"] else "")
            elif state == "available" and r["planned"]:
                state += ", planned for %s" % promo_stamp(parse_iso(r["planned"]))
            print("  %-7s until %s  %s%s" % (r["provider"], promo_stamp(parse_iso(r["by"])), state,
                                            " · " + r["note"] if r["note"] else ""))
    if daily:
        print("Daily resets (the limits reset every day for a while):")
        for d in daily:
            print("  %-7s daily about %s until %s%s" % (
                d["provider"], d["at"], promo_stamp(parse_iso(d["until"])), " · " + d["note"] if d["note"] else ""))
    return 0


def promo_add(a):
    provider = promo_provider(a.provider)
    if not 0 < a.factor < float("inf"):          # NaN fails both comparisons
        raise SystemExit("orch: --factor is what a unit of usage counts as, above 0 (0.5 = half), got %g" % a.factor)
    start, end = promo_when(a.start, "--from"), promo_when(a.until, "--until")
    entry = {"provider": provider, "factor": a.factor, "from": promo_iso(start), "until": promo_iso(end),
             "note": a.note, "added": promo_iso(now())}
    if promo_window_of(entry) is None:
        raise SystemExit("orch: --until (%s) must be after --from (%s)" % (promo_stamp(end), promo_stamp(start)))
    _, start, end, _ = promo_window_of(entry)
    with state_lock(PROMO_LOCK):
        data = promo_load()
        for other in map(promo_window_of, data["windows"]):
            if other[0] == provider and start < other[2] and end > other[1]:
                raise SystemExit("orch: it overlaps the %s window ×%g, %s → %s (orch promo remove %s --index N)" % (
                    provider, other[3], promo_stamp(other[1]), promo_stamp(other[2]), provider))
        data["windows"].append(entry)
        promo_save(data)
    print("%s usage counts ×%g from %s until %s." % (display_name(provider), a.factor, promo_stamp(start),
                                                    promo_stamp(end)))
    return 0


def promo_remove(a):
    provider = promo_provider(a.provider)
    with state_lock(PROMO_LOCK):
        data = promo_load()
        rows = [w for w in promo_rows(data)[0] if w["provider"] == provider]
        if not rows:
            raise SystemExit("orch: no usage window of %s is recorded" % provider)
        if not a.all:
            if a.index is None and len(rows) > 1:
                raise SystemExit("orch: %s has %d usage windows: --index N (as orch promo list shows them) or --all" % (
                    provider, len(rows)))
            rows = [w for w in rows if w["index"] == (1 if a.index is None else a.index)]
            if not rows:
                raise SystemExit("orch: %s has no usage window %d (orch promo list)" % (provider, a.index))
        data["windows"] = [e for e in data["windows"] if not any(e is w["entry"] for w in rows)]
        promo_save(data)
    for w in rows:
        print("Removed: %s ×%g, %s → %s." % (provider, w["factor"], promo_stamp(parse_iso(w["from"])),
                                            promo_stamp(parse_iso(w["until"]))))
    return 0


def promo_plan(a, provider, by):
    """--plan WHEN / --unplan: when the operator means to use a free reset of Claude (the earliest unused one, or the
    one --by names; --by with --plan records it first if it is new). Until then the Claude forecast ends the week there;
    marking the reset used ends the plan."""
    if provider != "claude":
        raise SystemExit("orch: a planned free reset counts in the forecast of the Claude week only: orch promo reset "
                         "claude --plan WHEN")
    planned = parse_iso(promo_iso(promo_when(a.plan, "--plan"))) if a.plan is not None else None
    if planned is not None and planned <= now():
        raise SystemExit("orch: the planned moment %s has already passed" % promo_stamp(planned))
    if planned is not None and by is not None and planned > by:
        raise SystemExit("orch: the planned moment %s is after its deadline %s: a free reset is used by then" % (
            promo_stamp(planned), promo_stamp(by)))
    with state_lock(PROMO_LOCK):
        data = promo_load()
        unused = sorted(((promo_reset_of(e)[1], e) for e in data["resets"]
                         if e["provider"] == provider and not e.get("used") and promo_reset_of(e)[1] > now()),
                        key=lambda r: r[0])
        if a.unplan:
            picked = [r for r in unused if r[1].get("planned") and by in (None, r[0])]
            if not picked:
                raise SystemExit("orch: no planned free reset of %s is recorded (orch promo list)" % provider)
            for _, e in picked:
                e["planned"] = None
            promo_save(data)
            print("%s: the free limit reset is no longer planned; the week ends at its natural reset again." % (
                display_name(provider)))
            return 0
        picked = [r for r in unused if by in (None, r[0]) and planned <= r[0]]
        if not picked and by is not None and by > now() and not any(d == by for d, _ in unused):
            entry = {"provider": provider, "by": promo_iso(by), "note": a.note, "added": promo_iso(now()),
                     "used": None, "reminded": []}
            data["resets"].append(entry)
            picked = [(by, entry)]
        if not picked:
            raise SystemExit("orch: no unused free reset of %s has a deadline at or after %s%s (orch promo list; "
                             "record one: orch promo reset %s --by WHEN)" % (
                                 provider, promo_stamp(planned), " that is %s" % promo_stamp(by) if by else "", provider))
        picked[0][1]["planned"] = promo_iso(planned)
        promo_save(data)
    print("%s: the free limit reset (until %s) is planned for %s. Until then the forecast ends the week there: what is "
          "unused by then counts as expiring. Clear it: orch promo reset %s --unplan; once used: --used." % (
              display_name(provider), promo_stamp(picked[0][0]), promo_stamp(planned), provider))
    return 0


def promo_reset(a):
    """Record a free limit reset, mark one used, plan or unplan its use, or drop one; --by picks among several."""
    provider = promo_provider(a.provider)
    if a.at is not None and not a.used:
        raise SystemExit("orch: --at goes with --used")
    plan = getattr(a, "plan", None) is not None or getattr(a, "unplan", False)
    if plan and (a.used or a.remove or (getattr(a, "plan", None) is not None and a.unplan)):
        raise SystemExit("orch: --plan and --unplan go alone (with --by to name the reset)")
    by = parse_iso(promo_iso(promo_when(a.by, "--by"))) if a.by is not None else None
    if plan:
        return promo_plan(a, provider, by)
    if by is None and not (a.used or a.remove):
        raise SystemExit("orch: orch promo reset %s --by WHEN (its deadline), or --used, --plan WHEN, --unplan or "
                         "--remove" % provider)
    with state_lock(PROMO_LOCK):
        data = promo_load()
        known = sorted(((promo_reset_of(e)[1], e) for e in data["resets"] if e["provider"] == provider),
                       key=lambda r: r[0])
        unused = [r for r in known if not r[1].get("used")]
        if not (a.used or a.remove):
            if by <= now():
                raise SystemExit("orch: the deadline %s has already passed" % promo_stamp(by))
            if any(d == by for d, _ in unused):
                raise SystemExit("orch: a free reset of %s until %s is already recorded" % (provider, promo_stamp(by)))
            data["resets"].append({"provider": provider, "by": promo_iso(by), "note": a.note,
                                   "added": promo_iso(now()), "used": None, "reminded": []})
            message = "%s: a free limit reset is available until %s (%s)." % (
                display_name(provider), promo_stamp(by), PROMO_WHERE[provider])
        elif a.used:
            at = parse_balance_at(a.at)
            picked = [r for r in unused if r[0] >= at and by in (None, r[0])]
            if not picked:
                raise SystemExit("orch: no unused free reset of %s has a deadline after %s%s" % (
                    provider, promo_stamp(at), " that is %s" % promo_stamp(by) if by else ""))
            picked[0][1].update(used=promo_iso(at), auto=False, planned=None)      # used: no longer a plan
            message = "%s: the free limit reset (until %s) is marked used at %s." % (
                display_name(provider), promo_stamp(picked[0][0]), promo_stamp(at))
        else:
            picked = [r for r in (unused or known) if by is None or r[0] == by]
            picked = picked or [r for r in known if r[0] == by]
            if not picked:
                raise SystemExit("orch: no such free reset of %s is recorded (orch promo list)" % provider)
            if len(picked) > 1:
                raise SystemExit("orch: %s has %d free resets: name one with --by WHEN (its deadline)" % (
                    provider, len(picked)))
            data["resets"] = [e for e in data["resets"] if e is not picked[0][1]]
            message = "%s: the free limit reset until %s is removed." % (display_name(provider),
                                                                         promo_stamp(picked[0][0]))
        promo_save(data)
    print(message)
    return 0


def promo_daily_cmd(a):
    """orch promo daily codex --at HH:MM --until WHEN [--note TEXT] | --remove: record (or drop) that the provider's
    limits reset every day for a while. Only the operator records it; orch never guesses it."""
    provider = promo_provider(a.provider)
    if provider != "codex":
        raise SystemExit("orch: a daily reset is recorded for Codex only for now (not %s): use `orch promo daily codex "
                         "--at HH:MM --until WHEN`" % provider)
    if a.remove:
        with state_lock(PROMO_LOCK):
            data = promo_load()
            kept = [e for e in data["daily"] if isinstance(e, dict) and e.get("provider") != provider]
            if len(kept) == len(data["daily"]):
                raise SystemExit("orch: no daily reset of %s is recorded (orch promo list)" % provider)
            data["daily"] = kept
            promo_save(data)
        print("%s: the daily reset is removed; the week ends at its natural reset again." % display_name(provider))
        return 0
    if not a.at or not a.until:
        raise SystemExit("orch: orch promo daily %s --at HH:MM --until WHEN (or --remove)" % provider)
    at = promo_daily_clock(a.at)
    if at is None:
        raise SystemExit("orch: --at is the earliest local time the reset is expected (HH:MM, about 02:00), got %r"
                         % a.at)
    until = promo_when(a.until, "--until")
    if until <= now():
        raise SystemExit("orch: the daily reset's --until (%s) must lie ahead" % promo_stamp(until))
    entry = {"provider": provider, "at": at, "until": promo_iso(until), "note": a.note, "added": promo_iso(now())}
    with state_lock(PROMO_LOCK):
        data = promo_load()
        data["daily"] = [e for e in data["daily"] if isinstance(e, dict) and e.get("provider") != provider] + [entry]
        promo_save(data)
    print("%s: the limits are expected to reset daily about %s, until %s. Clear it: orch promo daily %s --remove." % (
        display_name(provider), at, promo_stamp(until), provider))
    return 0


def cmd_promo(a):
    """orch promo [list] | add | remove | reset | daily: usage factor windows, free limit resets and daily resets of
    the subscriptions."""
    if a.action == "add":
        return promo_add(a)
    if a.action == "remove":
        return promo_remove(a)
    if a.action == "reset":
        return promo_reset(a)
    if a.action == "daily":
        return promo_daily_cmd(a)
    return promo_show(a.json)


