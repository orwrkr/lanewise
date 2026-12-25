# ───────────────────────── Claude subscription budget (use it or lose it) ─────────────────────────
#
# Claude Code hands the statusLine command `rate_limits` (5-hour and 7-day windows: % used, reset time). The numbers
# are account-wide: every session on the account is already in them. `orch statusline`, running in every session,
# adds them to a shared snapshot with a short history; the operator can report the same numbers (`orch budget set`).
# The pace is the higher of the window average and the last 30–60 minutes, so the projection follows every instance
# consuming right now. The week's pace is that of the last 7 days, across its reset (week_recent_pace).
# A reserve is kept for other sessions and safety (profile claude: reserve, week_reserve):
# SURPLUS — the window would expire with a lot left beyond the reserve (shared between the active sessions);
# TIGHT — it would reach the reserve before the reset. A five-hour projection (either mode) needs at least
# PROJECTION_MIN_ELAPSED minutes of the window behind it; a used share that has reached the reserve needs none.
# The week has no mode of its own for a surplus: the line only says that week_surplus % or more of it would expire
# unused (week_unused). When a plan's API credits would expire too, the two are compared (both_surplus).
# A session that wakes up after a quiet spell reports its own old figures. The windows of one reading come from one
# response, and the 5-hour window says how old it is (reading_order): a reading whose 5-hour window is older than the
# stored one (an earlier window not yet passed, or a lower share of the same one) is dropped whole. One whose 5-hour
# window is newer (a later window, or a higher share) is saved whole, even a lower week: that is a limit reset, which
# starts a new 5-hour window and lowers the week while its reset stays. Otherwise each window is dropped when it has
# already reset, or when it is lower than the stored status line reading of the same window (the same reset, not yet
# passed). The operator's report is a correction and always wins; the next status line reading replaces it.
# However long a session was idle, a reading of an account that shows 5-hour windows and has no current one is old
# (aged_reading): a response always brings one. Only a later week of it is taken.
# A free limit reset (orch promo) lowers both windows and moves neither reset time, so it looks like an old reading.
# What tells them apart: every reading of a 5-hour window was taken after it opened, so none can show a week far below
# where the week stood then (reset_in_window). From that reading on, the ones from before the reset are the old ones,
# though their shares are higher (before_reset_in_window), until the 5-hour window passes.
# Before 0.62.0 the week of an aged reading was saved: the history is read without what those left in the samples from
# before `clean_since`, the first save by 0.62.0 or later (claude_history, without_old_readings). After a limit reset
# inside the week, the pace counts from the reset once 24 hours have passed since it (week_reset_seen, week_rates).
# Paces are work rates and projections count the time ahead at the provider's usage factor (04-limit-promotions.py).
# A free limit reset the operator plans to use (orch promo reset claude --plan) ends the week for the forecast: what is
# unused by then counts as expiring (week_end). Plan credits ask whether the week is expected TIGHT at any time before
# they expire, the following weeks included, and for how long (claude_tight_stretches). In the last 12 hours of a week
# with a noticeable share unused, a reminder names the pace that would use it (week_reminder).

USAGE_SNAPSHOT = ORCH_HOME / "claude_usage.json"
SESSIONS_FILE = ORCH_HOME / "sessions.json"
BUDGET_DEFAULTS = {"surplus": 30, "week_surplus": 20, "reserve": 10, "week_reserve": 10,  # % — claude: --opt …=N|off
                   "parallel": 4}     # Claude tasks that can run at once, for the pace both expiring need (both_surplus)
WEEK_VALUE_MIN_POINTS = 10       # week points a span needs before the value of a point says anything
WEEK_VALUE_CACHE_SECONDS = 3600  # the value per point is estimated at most this often
PACE_MIN_ELAPSED = 30      # minutes into a week before its average pace is trusted
PROJECTION_MIN_ELAPSED = 60    # minutes of a five-hour window that must have passed before a projection counts
RECENT_PACE = (30, 60)     # the recent pace: the oldest sample 30–60 minutes back
ACTIVE_MIN = 15            # a session seen within this many minutes is active
HEARTBEAT_MIN_SECONDS = 60  # heartbeat writes a session's "seen" at most this often
HISTORY_KEEP_H = 6
WEEK_HISTORY_KEEP_H = 192  # hours a weekly sample is kept (the pace looks back 168 h and needs the share held then)
WEEK_HISTORY_CAP = 800     # most weekly samples kept (one per 15 min over 192 h is 768; a sample needs a change)
WEEK_HISTORY_MIN_GAP = 15  # minutes between weekly samples
WEEK_PACE_MAX_AGE = 168    # hours the weekly pace looks back, across resets: every day of the week is in it once
WEEK_PACE_MIN_GAP = 6      # hours a pace must rest on
WEEK_PROJECTION_MIN_H = 24     # hours of samples, or of the week, before a weekly projection counts
WEEK_NEW_WINDOW_H = 24     # hours: a reset time that moved by less is the same week, reported more or less exactly
FIVE_HOUR_KNOWN_H = 168    # hours: an account that showed a 5-hour window this recently has one in every response
SPEND_PACE_MAX_AGE = 72    # hours back the recent pace of a spend limit looks


def epoch_iso(v):
    try:
        return iso(dt.datetime.fromtimestamp(float(v)).astimezone())
    except (TypeError, ValueError, OverflowError, OSError):
        return None


def reading_order(old, new):
    """How the 5-hour window `new` of a status line reading compares with `old`, the stored status line reading of it:
    1 when the reading is newer (a later window, by 10 minutes or more, or a higher share of the same one), -1 when
    it is older (an earlier window or a lower share), 0 when they are equal or cannot be compared. Usage never goes
    down within one window and a later window starts only after an earlier one, so this orders the responses the
    readings came from — also after a limit reset, which starts a new 5-hour window before the old one has passed."""
    if not (isinstance(old, dict) and isinstance(new, dict)):
        return 0
    old_reset, new_reset = parse_iso(str(old.get("resets_at") or "")), parse_iso(str(new.get("resets_at") or ""))
    if not (old_reset and new_reset):
        return 0
    moved = (new_reset - old_reset).total_seconds()
    if abs(moved) >= 600:
        return 1 if moved > 0 else -1
    try:
        old_used, new_used = float(old["used"]), float(new["used"])
    except (KeyError, TypeError, ValueError):
        return 0
    return (new_used > old_used) - (new_used < old_used)


def stale_reading(old, new, t, newer=False):
    """True when the status line reading `new` is a session's old one: its window has already reset, or it is lower
    than `old`, the stored status line reading of the same window (the same reset within 10 minutes, not yet passed),
    since usage never goes down within one window. `old` is None when the stored numbers are not a status line's.
    `newer`: the reading's 5-hour window shows it is newer than the stored one (reading_order), so a lower share is
    a real drop — a limit reset — not an old figure."""
    if not isinstance(new, dict):
        return False
    new_reset = parse_iso(str(new.get("resets_at") or ""))
    if new_reset and new_reset <= t:
        return True
    if newer or not isinstance(old, dict) or not new_reset:
        return False
    old_reset = parse_iso(str(old.get("resets_at") or ""))
    if not old_reset or old_reset <= t or abs((new_reset - old_reset).total_seconds()) >= 600:
        return False
    try:
        return float(new["used"]) < float(old["used"])
    except (KeyError, TypeError, ValueError):
        return False


def window_figures(window):
    """(used %, reset time) of a stored or a new window, or None when either is missing."""
    try:
        used, reset = float(window["used"]), parse_iso(str(window.get("resets_at") or ""))
    except (AttributeError, KeyError, TypeError, ValueError):
        return None
    return (used, reset) if reset else None


def five_hour_seen(snap):
    """The reset time of the newest 5-hour window a status line reading has shown (`five_seen` in the snapshot; in one
    written before 0.62.0, that of the stored status line window), else None."""
    seen = parse_iso(str(snap.get("five_seen") or ""))
    if snap.get("source") == "statusline":      # an older orch saves a later window and leaves `five_seen` as it was
        stored = window_figures(snap.get("five_hour"))
        if stored and (seen is None or stored[1] > seen):
            seen = stored[1]
    return seen


def aged_reading(snap, windows, t):
    """True for a status line reading from before what is stored, told by its 5-hour window. The windows of one reading
    come from one response, and a response to an account that has 5-hour windows brings a current one (after any pause
    it opens a new one). So a reading without a current one is old once the account is known to have them: a window was
    shown or stored (the operator's report too) within FIVE_HOUR_KNOWN_H, a reading older than that being of a week
    that has reset since. Only a passed window later than any a reading showed is not old: a later window comes from a
    later response. A reading with a current window is old when that is earlier than the newest one a reading showed
    (five_hour_seen; never compared with the operator's estimate). An account that never shows one is judged by its
    shares alone (stale_reading)."""
    seen = five_hour_seen(snap)
    five = window_figures(windows.get("five_hour"))
    if five is not None and five[1] > t:
        return seen is not None and (five[1] - seen).total_seconds() <= -PROMO_SAME_RESET_SECONDS
    stored = window_figures(snap.get("five_hour"))
    known = max([x for x in (seen, stored[1] if stored else None) if x is not None], default=None)
    if known is None or (t - known).total_seconds() >= FIVE_HOUR_KNOWN_H * 3600:
        return False
    return five is None or seen is None or (five[1] - seen).total_seconds() < PROMO_SAME_RESET_SECONDS


def week_is_later(old, new):
    """True when the weekly window `new` is of a later week than the stored `old`, or nothing is stored. A week starts
    only after the one before it, so even an aged reading of a later week is newer than what is stored."""
    if not isinstance(new, dict):
        return False
    if not isinstance(old, dict):
        return True
    was, is_now = parse_iso(str(old.get("resets_at") or "")), parse_iso(str(new.get("resets_at") or ""))
    return bool(was and is_now) and (is_now - was).total_seconds() >= WEEK_NEW_WINDOW_H * 3600


def week_came_alone(snap):
    """True when the stored week was saved by a reading without the stored 5-hour window (none stored, or the week is
    newer than it): a reading with a current 5-hour window replaces it, whichever way its share goes."""
    if not isinstance(snap.get("seven_day"), dict):
        return False
    if not isinstance(snap.get("five_hour"), dict):
        return True
    week, five = measured_at(snap, "seven_day"), measured_at(snap, "five_hour")
    return bool(week and five and week > five)


def same_week(a, b):
    """True when two reset times (datetime or ISO) are of one week."""
    a, b = [x if isinstance(x, dt.datetime) else parse_iso(str(x or "")) for x in (a, b)]
    return bool(a and b) and abs((a - b).total_seconds()) < WEEK_NEW_WINDOW_H * 3600


def clean_since(snap):
    """When orch 0.62.0 or later first saved the snapshot: no weekly sample from then on is an old reading's. None for a
    file no such version has saved."""
    return parse_iso(str(snap.get("clean_since") or ""))


def week_is_clean(snap):
    """True when the stored week was saved by 0.62.0 or later, so it is no old reading's."""
    since, measured = clean_since(snap), measured_at(snap, "seven_day")
    return isinstance(snap.get("seven_day"), dict) and bool(since and measured and measured >= since)


def old_run_end(samples, i, base, peak, until):
    """samples[i] stands PROMO_RESET_DROP points or more above `base`, the share before it: the index of the first later
    sample that takes the rise back (nearer to `base` than to the raised ones), or None when the rise stays (the week
    ends, a share passes `peak`, the share falls well below `base`: a reset of its own, or a raised sample is from
    `until` or later: real use)."""
    low = samples[i][1]
    for j in range(i + 1, len(samples)):
        used = samples[j][1]
        if not same_week(samples[i][2], samples[j][2]) or used > peak or base - used >= PROMO_RESET_DROP:
            return None
        if abs(used - base) < low - used:
            return j
        if until is not None and samples[j][0] >= until:
            return None
        low = min(low, used)
    return None


def without_old_readings(samples, until=None):
    """`samples` ((time, used %, reset time, …) in time order) without what old status line readings left in them
    before 0.62.0: after a limit reset in a week (a fall of PROMO_RESET_DROP points or more), a jump of that much or
    more back to no more than the share held before the reset, which a later sample takes back again. Those samples and
    with them the fall after them are left out. Only samples before `until` (clean_since; None: all) are left out. Real
    use never takes a share back, so among the old samples the one case mistaken for this is real use of that size
    followed by a second reset to about the share before it."""
    out, peak, i = [], None, 0
    while i < len(samples):
        used = samples[i][1]
        if out and same_week(out[-1][2], samples[i][2]):
            base = out[-1][1]
            old = until is None or samples[i][0] < until
            if old and peak is not None and used - base >= PROMO_RESET_DROP and used <= peak:
                end = old_run_end(samples, i, base, peak, until)
                if end is not None:
                    i = end
                    continue
            if base - used >= PROMO_RESET_DROP:
                peak = base if peak is None else max(peak, base)
        else:
            peak = None
        out.append(samples[i])
        i += 1
    return out


def claude_history(snap):
    """The snapshot's week_history ([ts, used, resets_at]) as Claude's pace counts it: without what old readings left
    before clean_since (without_old_readings), the stored week taken as the latest reading. Oldest first; malformed
    entries are dropped."""
    rows = []
    for h in snap.get("week_history") or []:
        if not (isinstance(h, list) and len(h) == 3):
            continue
        ts, r = parse_iso(str(h[0])), parse_iso(str(h[2] or ""))
        try:
            u = float(h[1])
        except (TypeError, ValueError):
            continue
        if ts and r:
            rows.append((ts, u, r, h))
    week, measured = window_figures(snap.get("seven_day")), measured_at(snap, "seven_day")
    if week and measured:
        rows.append((measured, week[0], week[1], None))
    rows.sort(key=lambda s: s[0])
    return [s[3] for s in without_old_readings(rows, clean_since(snap)) if s[3] is not None]


def week_reset_seen(history, used, reset, measured):
    """When the latest limit reset of the current week showed in `history` (claude_history): the time of the first
    sample that stands PROMO_RESET_DROP points or more under the one before it (the current measurement comes last);
    None without one."""
    if reset is None or measured is None:
        return None
    rows = []
    for h in history or []:
        if not (isinstance(h, list) and len(h) == 3):
            continue
        ts = parse_iso(str(h[0]))
        try:
            u = float(h[1])
        except (TypeError, ValueError):
            continue
        if ts and ts <= measured and same_week(h[2], reset):
            rows.append((ts, u))
    rows = sorted(rows, key=lambda s: s[0]) + [(measured, float(used))]
    seen = None
    for (_, before), (ts, u) in zip(rows, rows[1:]):
        if before - u >= PROMO_RESET_DROP:
            seen = ts
    return seen


def reset_in_window(snap, windows, t):
    """{resets_at, floor, five, week} when a status line reading shows a limit reset that moved no reset time: both its
    windows are the stored ones, and its week stands PROMO_RESET_DROP points or more below `floor`, the week's share
    when this 5-hour window opened (the last week_history sample before that), which no older reading of this window can
    do. `five` and `week` are the shares before the reset. None otherwise, or when no sample says what the floor is."""
    old, new = [[window_figures(w.get(k)) for k in ("five_hour", "seven_day")] for w in (snap, windows)]
    if None in old + new:
        return None
    if any(o[1] <= t or abs((n[1] - o[1]).total_seconds()) >= PROMO_SAME_RESET_SECONDS for o, n in zip(old, new)):
        return None
    opened, floor = old[0][1] - dt.timedelta(hours=5), None
    for h in claude_history(snap):
        at, share = parse_iso(str(h[0])), window_figures({"used": h[1], "resets_at": h[2]})
        if at and share and at <= opened and abs((share[1] - old[1][1]).total_seconds()) < PROMO_SAME_RESET_SECONDS:
            floor = share[0]
    # a stored week already under the floor: the reset is behind it, and a lower reading is only an older one since
    if floor is None or old[1][0] < floor or round(floor - new[1][0], 6) < PROMO_RESET_DROP:
        return None
    return {"resets_at": iso(old[0][1]), "floor": floor, "five": old[0][0], "week": old[1][0]}


def before_reset_in_window(snap, windows):
    """True for a reading an idle session kept from before the limit reset recorded in the snapshot (reset_in_window):
    the same 5-hour window, with shares it could show between its opening and the reset."""
    seen = snap.get("limit_reset") if isinstance(snap.get("limit_reset"), dict) else {}
    five, week = window_figures(windows.get("five_hour")), window_figures(windows.get("seven_day"))
    opened = parse_iso(str(seen.get("resets_at") or ""))
    if not (five and week and opened) or abs((five[1] - opened).total_seconds()) >= PROMO_SAME_RESET_SECONDS:
        return False
    try:
        return five[0] <= float(seen["five"]) and float(seen["floor"]) <= week[0] <= float(seen["week"])
    except (KeyError, TypeError, ValueError):
        return False


@locked("home")
def save_usage(windows, source):
    """{"five_hour": {"used": %, "resets_at": iso}, "seven_day": {…}} → the snapshot shared by all sessions, plus a
    sample of the 5-hour window for the recent pace. A status line reading older than the stored one by its 5-hour
    window (reading_order) is dropped whole, one without a current 5-hour window keeps a later week only
    (aged_reading), a stale window of the rest (stale_reading) is dropped alone, and nothing is written if all are. The
    operator's reports always win, and a status line reading replaces one. A reading that shows the week fell marks a
    recorded free limit reset used (promo_mark_used)."""
    snap = read_json(USAGE_SNAPSHOT, {}, recover_corrupt=True)
    t = now()
    mine = snap.get("source") == "statusline"         # an operator's estimate is not a reading to compare with
    seen = five_hour_seen(snap)
    alone = False                                     # the stored week is one this reading replaces whole
    if source == "statusline":
        if mine and before_reset_in_window(snap, windows):
            return
        if aged_reading(snap, windows, t):
            week = windows.get("seven_day")
            if not week_is_later(snap.get("seven_day"), week):
                return
            windows = {"seven_day": week}
        shown = window_figures(windows.get("five_hour"))
        order = reading_order(snap.get("five_hour"), windows.get("five_hour")) if mine else 0
        relief = reset_in_window(snap, windows, t) if mine and order <= 0 else None
        if relief:
            order, snap["limit_reset"] = 1, relief
        alone = mine and shown is not None and shown[1] > t and week_came_alone(snap)
        if alone and order == 0:
            order = 1
        if order < 0:
            return                 # an older response: its week is as old as its 5-hour window, however it compares
        if shown:                  # the newest 5-hour window a reading has shown (aged_reading)
            seen = max(seen, shown[1]) if seen else shown[1]
        windows = {k: v for k, v in windows.items()
                   if not stale_reading(snap.get(k) if mine else None, v, t, newer=order > 0)}
        if not windows:
            return
    stale = any((t - (measured_at(snap, k) or t - dt.timedelta(days=1))).total_seconds() > 60 for k in windows)
    if all({f: snap.get(k, {}).get(f) for f in v} == v for k, v in windows.items()) \
            and snap.get("source") == source and not stale:
        return                     # the status line refreshes often: write only on a change (or once a minute)
    if source == "statusline" and mine and not alone:   # first: with its lock busy this reading waits for the next one
        promo_mark_used("claude", snap.get("seven_day"), windows.get("seven_day"), t)
    if seen:
        snap["five_seen"] = iso(seen)
    snap.setdefault("clean_since", iso(t))   # from here on no weekly sample is an old reading's (claude_history)
    # Preserve the measurement time of windows absent from this update, including old snapshots.
    for name in ("five_hour", "seven_day"):
        if isinstance(snap.get(name), dict):
            if not snap[name].get("updated"):
                snap[name]["updated"] = snap.get("updated")
    snap.update({k: dict(v, updated=iso(t)) for k, v in windows.items()}, updated=iso(t), source=source)
    five = windows.get("five_hour")
    if five:
        keep = t - dt.timedelta(hours=HISTORY_KEEP_H)
        hist = [h for h in snap.get("history") or [] if isinstance(h, list) and len(h) == 3
                and (parse_iso(str(h[0])) or keep) > keep]
        if not hist or hist[-1][1:] != [five["used"], five["resets_at"]] or stale:
            hist.append([iso(t), five["used"], five["resets_at"]])
        snap["history"] = hist[-300:]
    snap["week_history"] = week_history_update(snap.get("week_history"), windows.get("seven_day"), t)
    write_json(USAGE_SNAPSHOT, snap)


def usage_window(snap, name):
    """(used %, reset time or None) while the window is current; None once it has reset (stale numbers)."""
    w = snap.get(name) if isinstance(snap.get(name), dict) else {}
    if w.get("used") is None:
        return None
    reset = parse_iso(w.get("resets_at") or "")
    if reset and reset <= now():
        return None
    return float(w["used"]), reset


USAGE_FRESH_SECONDS = 20 * 60


def measured_at(snap, name):
    w = snap.get(name) or {}
    return parse_iso(w.get("updated") or snap.get("updated") or "")


# Nothing fetches fresh numbers: any request spends tokens and may open a new 5-hour window, and a session that has
# just started should start nothing. A measurement older than USAGE_FRESH_SECONDS shows its age instead, wherever its
# numbers appear, with what refreshes them.

def is_stale(measured):
    """True for a measurement older than USAGE_FRESH_SECONDS, or one of an unknown time (None, UNKNOWN_AGE)."""
    return not isinstance(measured, dt.datetime) or (now() - measured).total_seconds() > USAGE_FRESH_SECONDS


def measured_text(measured):
    """'3h ago', or 'at an unknown time' for a missing measurement time."""
    return human_delta(measured) if isinstance(measured, dt.datetime) else "at an unknown time"


def watch_age(measured):
    """' (measured 3h ago)' after a watched window's used share once its measurement is stale or of an unknown
    time, else ''."""
    return " (measured %s)" % measured_text(measured) if is_stale(measured) else ""


def five_absent_text(snap, stale):
    """What the Claude line says about a 5-hour window with no current numbers: 'none open now' after a fresh
    measurement; after a stale one, when the recorded window reset ('the last one reset at 09:10'), since a new one
    may have opened unseen; 'no data' when none was ever recorded."""
    if not stale:
        return "none open now"
    w = snap.get("five_hour") if isinstance(snap.get("five_hour"), dict) else {}
    reset = parse_iso(str(w.get("resets_at") or "")) if w.get("used") is not None else None
    return "the last one reset at %s" % watch_clock(reset) if reset is not None else "no data"


def window_rates(snap, used, reset, hours):
    """[(%/min, basis, minutes of samples)]: the window average and, in a five-hour window, the recent pace of all
    sessions. Empty while no estimate is computable; in a five-hour window both are unknown until
    PROJECTION_MIN_ELAPSED minutes of it have passed at the measurement."""
    if reset is None:
        return []
    t = measured_at(snap, "five_hour" if hours == 5 else "seven_day")
    if t is None:
        return []
    elapsed = (t - (reset - dt.timedelta(hours=hours))).total_seconds() / 60
    if hours == 5 and elapsed < PROJECTION_MIN_ELAPSED:
        return []
    rates = []
    if elapsed >= PACE_MIN_ELAPSED:
        spent = promo_work(used, reset - dt.timedelta(hours=hours), t, "claude")
        rates.append((spent / elapsed, "window average", elapsed))
    if hours == 5:
        lo, hi = t - dt.timedelta(minutes=RECENT_PACE[1]), t - dt.timedelta(minutes=RECENT_PACE[0])
        base = []
        for h in snap.get("history") or []:
            if not (isinstance(h, list) and len(h) == 3):
                continue
            ts, r = parse_iso(str(h[0])), parse_iso(str(h[2] or ""))
            if ts and r and abs((r - reset).total_seconds()) < 600 and lo <= ts <= hi:
                base.append((ts, float(h[1])))
        if base:
            ts0, u0 = min(base)                     # the longest baseline in the range
            mins = (t - ts0).total_seconds() / 60
            spent = promo_work(max(used - u0, 0), ts0, t, "claude")
            rates.append((spent / mins, "last %d min, all sessions" % mins, mins))
    return rates


def window_pace(snap, used, reset, hours):
    """(%/min, basis): the higher of the window average and the recent pace of all sessions; (None, None) if unknown.
    In a five-hour window both are unknown until PROJECTION_MIN_ELAPSED minutes of it have passed at the measurement."""
    rates = window_rates(snap, used, reset, hours)
    if not rates:
        return None, None
    rate, basis, _ = max(rates)
    return rate, basis


def projected_at_reset(used, reset, rate, measured, provider=None):
    """The share at the reset at this work rate, the time ahead counted at the provider's usage factor."""
    return used + rate * promo_seconds(measured, reset, provider) / 60


def window_projection(snap, name, hours):
    """The share a window reaches at its reset at the current pace — the budget's own estimate (window_pace for the
    5-hour window, week_rate for the week) through projected_at_reset, never below the used share. None when there
    is no current window, no measurement or no rate. A stale measurement still gives its projection, the one the
    mode is decided on, and the line it appears in carries the measurement's age."""
    w = usage_window(snap, name)
    if w is None:
        return None
    used, reset = w
    measured = measured_at(snap, name)
    if reset is None or measured is None:
        return None
    if hours == 5:
        rate, _ = window_pace(snap, used, reset, hours)
    elif hours == 7:
        rate, _ = week_rate(claude_history(snap), used, reset, measured, provider="claude")
        used, measured, _ = week_assumed(used, reset, measured)     # a planned free reset that has passed: from 0%
        reset = week_end(snap, reset)[0]          # a planned free reset ends the week for the forecast
    else:
        return None
    if rate is None:
        return None
    return max(used, projected_at_reset(used, reset, rate, measured, "claude"))


def week_recent_pace(history, used, reset, measured, provider=None, since=None):
    """(%/min, minutes back, minutes counted) over the last 168 hours up to the measurement, across resets, or None
    while under 6 hours can be counted. What was spent before a reset says as much about the days ahead as what came
    after it, so the first days of a week are projected from the week before. Each window counts its rise: from the
    share it held when the 168 hours began, or from 0 for one that started since. That first share is the newest older
    sample's, if its window was still open then; else the pace starts at the first sample inside (time nobody measured
    is not idle time). A lower share within one window is a limit reset: it adds nothing, and the rise counts on from
    it. The hours a window stood at 100% until its reset, or until a limit reset, are left out: nothing could be
    spent, which says nothing about the pace. Each rise counts as work (promo_work) over the time since the sample
    before it, or since the window's start. Malformed entries are skipped, never fatal. `since` counts from that time
    instead of 168 hours back."""
    if reset is None or measured is None:
        return None
    lo = since if since is not None else measured - dt.timedelta(hours=WEEK_PACE_MAX_AGE)
    older, samples = None, []
    for h in history or []:
        if not (isinstance(h, list) and len(h) == 3):
            continue
        ts, r = parse_iso(str(h[0])), parse_iso(str(h[2] or ""))
        try:
            u = float(h[1])
        except (TypeError, ValueError):
            continue
        if not (ts and r) or ts > measured:
            continue
        if ts >= lo:
            samples.append((ts, u, r))
        elif r > lo and (older is None or ts > older[0]):
            older = (ts, u, r)
    samples.sort(key=lambda s: s[0])
    if older:
        samples.insert(0, (lo, older[1], older[2]))
    samples.append((measured, float(used), reset))
    windows = []                                       # [(reset, [(time, share)])]
    for ts, u, r in samples:
        if not windows or abs((r - windows[-1][0]).total_seconds()) >= WEEK_NEW_WINDOW_H * 3600:
            windows.append((r, []))
        windows[-1][1].append((ts, u))
    spent = blocked = 0.0
    for i, (r, rows) in enumerate(windows):
        prev, full = (rows[0][1] if i == 0 else 0.0), None
        since = rows[0][0] if i == 0 else r - dt.timedelta(days=7)
        for ts, u in rows:
            spent += promo_work(max(u - prev, 0.0), since, ts, provider)
            prev, since = u, ts
            if u >= 100 and full is None:
                full = ts
            elif u < 100 and full is not None:         # a limit reset ended the time at 100%
                blocked += max((ts - full).total_seconds(), 0.0) / 60.0
                full = None
        if full is not None:
            end = min(r, windows[i + 1][1][0][0] if i + 1 < len(windows) else measured)
            blocked += max((end - full).total_seconds(), 0.0) / 60.0
    back = (measured - samples[0][0]).total_seconds() / 60.0
    counted = back - blocked
    return (spent / counted, back, counted) if counted >= WEEK_PACE_MIN_GAP * 60 else None


def week_recent_basis(mins):
    """'the last 8 h' / 'the last 6h 30m' / 'the last 2d 12h' from the minutes between the base sample and the
    measurement. From 24 hours on the coarse scale is days and hours, minutes dropped ('the last 3 d' at a whole
    number of days)."""
    total = int(round(mins))
    h, m = divmod(total, 60)
    if total >= 24 * 60:
        d, h = divmod(h, 24)
        if h == 0:
            return "the last %d d" % d
        return "the last %dd %dh" % (d, h)
    if m == 0:
        return "the last %d h" % h
    if h:
        return "the last %dh %dm" % (h, m)
    return "the last %d min" % max(total, 1)


def week_consumption(history, used, reset, measured, start, provider=None, from_first=False):
    """Points consumed in the current window since `start`: the first sample's figure counts as used since the window
    start, every later rise adds the difference, a drop adds nothing, and the current measurement comes last. Samples
    of another window or from before `start` do not count. None when the history has no sample of this window in it.
    With a provider each rise counts as work (promo_work). `from_first` (a start at a limit reset): the first sample
    is where the count starts, not part of it."""
    rows = []
    for h in history or []:
        if not (isinstance(h, list) and len(h) == 3):
            continue
        ts, r = parse_iso(str(h[0])), parse_iso(str(h[2] or ""))
        try:
            u = float(h[1])
        except (TypeError, ValueError):
            continue
        if not (ts and r) or abs((r - reset).total_seconds()) >= WEEK_NEW_WINDOW_H * 3600:
            continue
        if start <= ts <= measured:
            rows.append((ts, u))
    if not rows:
        return None
    rows.sort(key=lambda s: s[0])
    rows.append((measured, float(used)))
    spent = 0.0 if from_first else promo_work(rows[0][1], start, rows[0][0], provider)
    for (t0, u0), (t1, u1) in zip(rows, rows[1:]):
        spent += promo_work(max(u1 - u0, 0.0), t0, t1, provider)
    return spent


def week_rates(history, used, reset, measured, window_minutes=10080, provider=None):
    """[(%/min, basis, minutes of samples)] of the week: the pace of the last 7 days from week_history when there is
    one, then the window average when it is computable — the recent pace first, so a caller that wants the one current
    estimate (week_rate) takes it and not the higher of the two. The average counts consumption: the rises within the
    current window since its start (a drop adds nothing) over the minutes since the window start; without a sample of
    this window it is the current figure over the elapsed time. With a provider both are work rates: what they were
    measured on counts at its usage factor (promo_work).
    After a limit reset of Claude's week (week_reset_seen) both count from the reset, once WEEK_PROJECTION_MIN_H hours
    have passed since it, as many as a week's first projection needs (a day with its night, so that the burst a reset
    is often used for does not set the pace). Until then only the pace of the last 7 days counts, mostly the one from
    before it."""
    out = []
    since = week_reset_seen(history, used, reset, measured) if provider == "claude" else None
    minutes = (measured - since).total_seconds() / 60.0 if since is not None else 0.0
    anew = minutes >= WEEK_PROJECTION_MIN_H * 60
    recent = week_recent_pace(history, used, reset, measured, provider, since=since if anew else None)
    if recent is not None:
        out.append((recent[0], week_recent_basis(recent[1]) + (" since the limit reset" if anew else ""), recent[2]))
    if anew:
        spent = week_consumption(history, used, reset, measured, since, provider, from_first=True)
        out.append((spent / minutes, "the average since the limit reset", minutes))
    if since is not None or reset is None or measured is None:
        return out                 # too soon after a reset for its own average; the one across it no longer holds
    start = reset - dt.timedelta(minutes=window_minutes)
    elapsed = (measured - start).total_seconds() / 60.0
    if elapsed >= PACE_MIN_ELAPSED:
        spent = week_consumption(history, used, reset, measured, start, provider)
        if spent is None:
            spent = promo_work(float(used), start, measured, provider)
        out.append((spent / elapsed, "the week's average", elapsed))
    return out


def week_thin(rates, reset, measured, window_minutes=10080):
    """True while the week's first estimate is too thin for a projection: under 24 hours of samples behind it, in the
    first 24 hours of the week (a new installation, or a long break before this week)."""
    if not rates or reset is None or measured is None:
        return True
    elapsed = (measured - (reset - dt.timedelta(minutes=window_minutes))).total_seconds() / 60.0
    return max(rates[0][2], elapsed) < WEEK_PROJECTION_MIN_H * 60


def week_rate(history, used, reset, measured, window_minutes=10080, provider=None):
    """(%/min, basis) of the week: the pace of the last 7 days from week_history when there is one, else the window
    average; (None, None) when neither is computable or the estimate is too thin (week_thin). The recent pace is used
    when it is available, not the higher of the two — the weekly alarm must not stay on because of an old burst."""
    rates = week_rates(history, used, reset, measured, window_minutes, provider)
    return (None, None) if week_thin(rates, reset, measured, window_minutes) else (rates[0][0], rates[0][1])


def week_reserve(reserve, reset, measured, window_minutes=10080):
    """The effective weekly reserve: reserve × (time left / window), floored at 1 point (0 stays 0). The
    margin for what may still come shrinks as the window runs out; a reserve set to 0 stays 0."""
    if reserve <= 0:
        return 0.0
    if reset is None or measured is None:
        return float(reserve)
    remaining = (reset - measured).total_seconds() / 60.0
    if remaining <= 0 or window_minutes <= 0:
        return float(reserve)
    return float(min(reserve, max(1.0, reserve * remaining / window_minutes)))


def week_margin(used, projected, reserve, end, natural, t):
    """Points by which the Claude week is TIGHT at `t` (0 or more: TIGHT; less: not). The one rule of it, for the Claude
    block and for the forecast of the plan credits (claude_tight_stretches): the used share, and from
    WEEK_PROJECTION_MIN_H hours into the week (the 7 days before `natural`, its natural reset) the share projected
    for the forecast's end, against the cap less the week reserve as it has shrunk by `t` toward that end (`end`:
    week_end)."""
    late = t is not None and natural is not None and \
        (t - natural).total_seconds() >= (WEEK_PROJECTION_MIN_H - 168) * 3600
    return (max(used, projected) if late else used) - (100 - week_reserve(reserve, end, t))


def week_reserve_text(reserve, effective):
    """'10%' when the effective reserve rounds to the flat one, '2% (10% at the start of the week)' otherwise."""
    if pct(effective) == pct(reserve):
        return "%d%%" % pct(reserve)
    return "%d%% (%d%% at the start of the week)" % (pct(effective), pct(reserve))


def week_end(snap, reset=None):
    """(end, planned) of the current Claude week for the forecast: a free limit reset the operator plans to use before
    the natural reset (orch promo reset claude --plan) ends it then, else the natural reset; (None, False) without a
    current week. After a planned reset the share starts from 0 while the natural reset time stays."""
    if reset is None:
        week = usage_window(snap, "seven_day")
        reset = week[1] if week else None
    if reset is None:
        return None, False
    planned = promo_planned("claude")
    if planned is not None and planned < reset:
        return planned, True
    return reset, False


def week_assumed(used, reset, measured):
    """(used share, from when, assumed reset or None) the forecast starts the current Claude week from: the measurement,
    or, when a free reset counts as used after it (promo_planned_passed: marked used, or planned for a time that has
    passed), 0% at that time: the measurement before it no longer says where the week stands, until one after it
    arrives. The pace stays the one measured (week_rate)."""
    if measured is None:
        return used, measured, None
    assumed = promo_planned_passed("claude", measured, reset)
    return (0.0, assumed, assumed) if assumed is not None else (used, measured, None)


def week_unused_share(snap, cfg, fresh=True):
    """(share %, end, planned) of the week that would be unused beyond the week reserve at its end (week_end) at the
    current pace; None without a projection (a thin estimate) or, with `fresh`, on a stale measurement."""
    week = usage_window(snap, "seven_day")
    if not week or week[1] is None:
        return None
    used, reset = week
    measured = measured_at(snap, "seven_day")
    if measured is None or (fresh and is_stale(measured)):
        return None
    rate, _ = week_rate(claude_history(snap), used, reset, measured, provider="claude")
    if rate is None:
        return None
    end, planned = week_end(snap, reset)
    used, measured, _ = week_assumed(used, reset, measured)
    projected = max(used, projected_at_reset(used, end, rate, measured, "claude"))
    return 100 - week_reserve(cfg["week_reserve"], end, measured) - projected, end, planned


def week_unused(snap, cfg):
    """(share %, end) of the week that would expire unused beyond the week reserve at its end, when that is
    week_surplus or more; else None, as with week_surplus off, a thin estimate or a stale measurement."""
    threshold = cfg.get("week_surplus", 0)
    if threshold <= 0:
        return None
    unused = week_unused_share(snap, cfg)
    return (unused[0], unused[1]) if unused and unused[0] >= threshold else None


WEEK_AHEAD_MAX = 60       # weeks the forecast past the reset looks ahead at most


def claude_tight_stretches(until, where=None):
    """([(from, to)], known): the stretches from now to `until` in which the Claude week is expected TIGHT, by the rule
    the Claude block goes by (week_margin), applied along the forecast's line: the share grows at the usual pace
    (week_rate: the last 7 days, a work rate, so a promotion's factor counts ahead) from where the week stands, and
    starts from 0 again at each natural reset and at a planned free reset (promo_planned), which ends its week's count
    there (week_end). So the Claude block of any later moment, given a measurement on that line, says TIGHT exactly
    inside these stretches: a week that would run out is TIGHT from its 24th hour, not from the hour it runs out.
    A measurement holds until its week's reset, however old: the used share only grows within a week, so an
    old one is a lower bound, and the current week's span starts now from it — unless a free reset was used
    since it (week_assumed): then from 0% at that time. `known` is False without a forecast —
    Claude bills a key, no current week (none measured, or its reset has passed), a thin estimate —, and the caller
    keeps its own rule then."""
    if profile_key("claude", where, follow=False):
        return [], False
    snap = read_json(USAGE_SNAPSHOT, {}, recover_corrupt=True)
    week = usage_window(snap, "seven_day")          # None once the measured week's reset has passed
    measured = measured_at(snap, "seven_day")
    if not week or week[1] is None or measured is None:
        return [], False
    used, reset = week
    rate, _ = week_rate(claude_history(snap), used, reset, measured, provider="claude")
    if rate is None:
        return [], False
    reserve = budget_settings(where)["week_reserve"]
    planned = promo_planned("claude")
    used, measured, assumed = week_assumed(used, reset, measured)   # a free reset used since it: 0% from then
    t_now, week, out = now(), dt.timedelta(days=7), []
    windows = promo_windows("claude")
    # the share measured then is where it stands now at least; from an assumed reset the pace counts from its time
    start, base, natural = (measured if assumed else max(measured, t_now)), float(used), reset
    for _ in range(WEEK_AHEAD_MAX):
        if start >= until:
            break
        stop = planned if planned is not None and start < planned < natural else natural

        def share(t):                   # the forecast's line in this span: the share at `t` at the usual pace
            return base + rate * promo_seconds(start, t, windows=windows) / 60

        lo, hi = max(start, t_now), min(stop, until)
        marks = [natural - dt.timedelta(hours=168 - WEEK_PROJECTION_MIN_H)] + [e for w in windows for e in w[:2]]
        if reserve > 1:
            marks.append(stop - week / reserve)         # from here the reserve stays at its floor of 1 point
        cuts = sorted({c for c in marks if lo < c < hi} | {lo, hi}) if lo < hi else []
        for a, b in zip(cuts, cuts[1:]):
            # between two marks the margin runs straight, at a mark it may jump: its ends from two points inside
            m1, m2 = (week_margin(share(p), share(stop), reserve, stop, natural, p)
                      for p in (a + (b - a) / 3, a + (b - a) * 2 / 3))
            at_a, at_b = 2 * m1 - m2, 2 * m2 - m1
            if max(at_a, at_b) < 0:
                continue
            if min(at_a, at_b) < 0:
                cross = a + (b - a) * (at_a / (at_a - at_b))
                a, b = (cross, b) if at_a < 0 else (a, cross)
            if out and out[-1][1] == a:
                out[-1] = (out[-1][0], b)
            elif a < b:
                out.append((a, b))
        start, base = stop, 0.0
        if stop == natural:
            natural += week
    return out, True


TASK_BURN_DAYS = 7          # days of Claude runs a task's burn is measured over
TASK_BURN_MIN_HOURS = 1.0   # hours of runs it needs


def task_burn_estimate():
    """USD at API rates one Claude task spends in an hour: the Claude runs (orch run claude, orch run claude-sdk)
    finished in the last 7 days, their cost over their running time; None with under an hour of them. A task of the
    subscription and one on plan credits run the same models, so one figure serves both."""
    cutoff = now() - dt.timedelta(days=TASK_BURN_DAYS)
    cost = seconds = 0.0
    for line in tail_lines(USAGE_FILE, 4 << 20):
        try:
            rec = json.loads(line)
        except ValueError:
            continue
        if not isinstance(rec, dict) or rec.get("kind") != "run" or rec.get("provider") not in ("claude", "claude-sdk"):
            continue
        ts = parse_iso(str(rec.get("ts") or ""))
        usd, secs = rec.get("cost_usd"), rec.get("elapsed_s")
        if ts is None or ts < cutoff or isinstance(usd, bool) or isinstance(secs, bool):
            continue
        if not (isinstance(usd, (int, float)) and isinstance(secs, (int, float)) and usd > 0 and secs >= 60):
            continue
        cost += float(usd)
        seconds += float(secs)
    return cost / (seconds / 3600.0) if seconds >= TASK_BURN_MIN_HOURS * 3600 else None


def task_burn(snap, max_age_h=None):
    """(USD per week point, USD per task-hour) as week_point_value last kept them in the snapshot, each or None:
    a read, never an estimate (the status line uses it). With `max_age_h`, a value kept longer ago than that (or at an
    unknown time) counts as none."""
    kept = snap.get("week_value") if isinstance(snap.get("week_value"), dict) else {}
    if max_age_h is not None:
        at = parse_iso(str(kept.get("at") or ""))
        if at is None or not 0 <= (now() - at).total_seconds() <= max_age_h * 3600:
            return None, None
    out = []
    for k in ("usd", "task_usd_h"):
        v = kept.get(k)
        out.append(float(v) if isinstance(v, (int, float)) and not isinstance(v, bool) and v > 0 else None)
    return tuple(out)


def tasks_text(n):
    """'≈3' for a number of parallel tasks, '≈0.4' under 1.5."""
    return "≈%d" % int(round(n)) if n >= 1.5 else "≈%.1f" % n


_week_burn_given = {"burn": None}     # (USD per point, USD per task-hour) budget_event estimated before its lock


def week_tasks(snap, share, end, measured=None):
    """Parallel Claude tasks that would spend `share` points of the week by `end` (the time ahead counted at the
    promotion's factor), from the value of a point and the burn of a task: as week_point_value kept them, else as
    budget_event estimated them before its lock (week_burn_ahead), else estimated here — never in the status line,
    and never while a lock is held (the estimate reads every session counter and the ledger); None without them. A
    kept value older than TASK_BURN_KEPT_MAX_H hours counts as none, as it does for the plan credits."""
    usd_point, usd_task = task_burn(snap, TASK_BURN_KEPT_MAX_H)
    if not (usd_point and usd_task) and _week_burn_given["burn"]:
        usd_point, usd_task = _week_burn_given["burn"]
    if not (usd_point and usd_task) and not _statusline_run and not _held_locks:
        quietly(week_point_value, snap)          # estimated here at most hourly and kept
        usd_point, usd_task = task_burn(snap, TASK_BURN_KEPT_MAX_H)
    measured = measured or now()
    hours = promo_seconds(measured, end, "claude") / 3600.0 if end > measured else 0
    if not (usd_point and usd_task and hours > 0):
        return None
    return max(share, 0.0) / (usd_task / usd_point * hours)


def week_short_pace(snap, hours):
    """%/h of the week (a work rate) from the newest sample of the current window that is at least `hours` older than
    the measurement up to it: the actual pace of the last hours, or longer when nothing changed since. The rises
    between the samples are summed, as week_consumption does: a lower share is a limit reset, which adds nothing, and
    the rise counts on from it. None without such a sample or measurement."""
    week, measured = usage_window(snap, "seven_day"), measured_at(snap, "seven_day")
    if not week or week[1] is None or measured is None:
        return None
    used, reset = week
    rows = []
    for h in claude_history(snap):
        ts, r = parse_iso(str(h[0])), parse_iso(str(h[2] or ""))
        try:
            u = float(h[1])
        except (TypeError, ValueError):
            continue
        if ts and r and abs((r - reset).total_seconds()) < WEEK_NEW_WINDOW_H * 3600 and ts <= measured:
            rows.append((ts, u))
    older = [s for s in rows if s[0] <= measured - dt.timedelta(hours=hours)]
    if not older:
        return None
    base = max(older, key=lambda s: s[0])
    rows = sorted([s for s in rows if s[0] > base[0]], key=lambda s: s[0])
    rows = [base] + rows + [(measured, float(used))]
    span = (measured - base[0]).total_seconds() / 3600.0
    if span <= 0:
        return None
    return sum(promo_work(max(u1 - u0, 0.0), t0, t1, "claude") for (t0, u0), (t1, u1) in zip(rows, rows[1:])) / span


WEEK_REMIND_H = (4, 12)    # hours before the week's end at which a reminder goes out, once each
WEEK_REMIND_SHARE = 5      # % of the week unused beyond its reserve that a reminder is worth
WEEK_REMIND_SAME_S = 3600  # seconds an end of the same kind may move and still be the end the marks were sent for


def week_reminder(snap, cfg, t=None):
    """(hours mark, share, end, planned) while the week ends within 12 hours with WEEK_REMIND_SHARE % or more of it
    unused beyond its reserve at the current pace (a fresh measurement), else None; never with week_surplus off (the
    claude profile's --opt week_surplus=off, or the profile off)."""
    if cfg.get("week_surplus", 0) <= 0:
        return None
    unused = quietly(week_unused_share, snap, cfg)
    if not unused or unused[0] < WEEK_REMIND_SHARE:
        return None
    share, end, planned = unused
    left = (end - (t or now())).total_seconds() / 3600.0
    if not 0 < left <= max(WEEK_REMIND_H):
        return None
    return next(h for h in WEEK_REMIND_H if left <= h), share, end, planned


def week_reminder_text(snap, due):
    """'≈9% of the week would expire unused at the reset Fri 12:00 (in 3h 40m): ≈2 more parallel Claude tasks
    would use it' for the Claude block, the event and the phone."""
    _, share, end, planned = due
    tasks = week_tasks(snap, share, end, measured_at(snap, "seven_day"))
    return "≈%d%% of the week would expire unused at the %s %s (%s)%s" % (
        pct(share), "planned free reset" if planned else "reset", status_when(end), human_delta(end),
        ": %s more parallel Claude tasks would use it" % tasks_text(tasks) if tasks else "")


def week_remind_event():
    """The 💡 reminder 12 and 4 hours before the Claude week ends (its natural reset or a planned free reset) while a
    noticeable share would expire unused, once per mark and week on this machine (`week_reminded` in the snapshot)."""
    snap = read_json(USAGE_SNAPSHOT, {}, recover_corrupt=True)
    cfg = budget_settings()
    due = week_reminder(snap, cfg)
    if not due or profile_key("claude", None, follow=False):
        return []

    kind = "planned" if due[3] else "natural"

    def sent(s):
        # the marks sent for this week's end: the same kind of end (a planned free reset or the natural reset), at a
        # time reported a little differently (within WEEK_REMIND_SAME_S), is the same end
        seen = s.get("week_reminded") if isinstance(s.get("week_reminded"), dict) else {}
        end = parse_iso(str(seen.get("end") or ""))
        same = end is not None and (seen.get("kind") or "natural") == kind and \
            abs((end - due[2]).total_seconds()) < WEEK_REMIND_SAME_S
        return seen.get("marks") if same and isinstance(seen.get("marks"), list) else []

    if due[0] in sent(snap):
        return []
    with state_lock(ORCH_HOME / ".state.lock"):
        snap = read_json(USAGE_SNAPSHOT, {}, recover_corrupt=True)
        marks = sent(snap)
        if due[0] in marks or not snap:
            return []
        snap["week_reminded"] = {"end": iso(due[2]), "kind": kind, "marks": marks + [due[0]]}
        write_json(USAGE_SNAPSHOT, snap)
    return ["💡 Claude week: %s. Claude subagents before API-billed executors until then (orch guide budget)."
            % week_reminder_text(snap, due)]


def claude_subscription_cost(store, first, last):
    """The API-rate USD of the Claude subscription's use on the local days first…last, as `orch usage --daily`
    estimates it: this machine's sessions and runs, API-key use left out."""
    leaves = daily_leaves(store, set(day_list(first, last)))
    return sum(r["cost"] for r in leaves if r["provider"] == "claude" and r["paid_via"] == "subscription")


def daily_peek():
    """The daily totals with what a report folds into them first, in memory only: nothing is written."""
    store = daily_read()
    daily_fold_runs(store)
    daily_merge_items(store, daily_session_items(daily_session_paths(include_all=True)))
    return store


def week_value_estimate(snap):
    """USD at API rates of one point of the week: the subscription's estimated use over a span, divided by the week
    points (as work at the promotion's factor) the span consumed. The span is the last 7 local days (from the first
    whole day of the samples when they begin later), else the current week. None without WEEK_VALUE_MIN_POINTS points
    or without an estimate."""
    week = usage_window(snap, "seven_day")
    measured = measured_at(snap, "seven_day")
    if not week or week[1] is None or measured is None or os.environ.get("ORCH_USAGE_LOG", "1") == "0":
        return None
    (used, reset), history = week, claude_history(snap)
    today = measured.astimezone().date()

    def consumed_since(day):
        lo = day_start(day.isoformat())
        return week_recent_pace(history, used, reset, measured, "claude", since=lo) if lo < measured else None

    spans = []                                                          # [(points, first day)]
    first = today - dt.timedelta(days=6)
    recent = consumed_since(first)
    if recent and recent[1] < (measured - day_start(first.isoformat())).total_seconds() / 60 - 1:
        first = (measured - dt.timedelta(minutes=recent[1])).astimezone().date() + dt.timedelta(days=1)
        recent = consumed_since(first)
    if recent:
        spans.append((recent[0] * recent[2], first))
    start = reset - dt.timedelta(days=7)
    points = week_consumption(history, used, reset, measured, start, "claude")
    if points is None:
        points = promo_work(used, start, measured, "claude")
    spans.append((points, start.astimezone().date()))
    store = None
    for points, first in spans:
        if points < WEEK_VALUE_MIN_POINTS - 1e-9:
            continue
        store = daily_peek() if store is None else store
        cost = claude_subscription_cost(store, first, today)
        if cost > 0:
            return cost / points
    return None


def week_point_value(snap):
    """week_value_estimate, computed at most once per WEEK_VALUE_CACHE_SECONDS and kept in the snapshot (a missing
    estimate too), with the burn of a Claude task (task_burn_estimate); `snap` gets them as well. Reads session
    counters and the usage log: never for the status line."""
    kept = snap.get("week_value") if isinstance(snap.get("week_value"), dict) else {}
    at = parse_iso(str(kept.get("at") or ""))
    if at is not None and 0 <= (now() - at).total_seconds() < WEEK_VALUE_CACHE_SECONDS:
        return kept["usd"] if isinstance(kept.get("usd"), (int, float)) else None
    usd = quietly(week_value_estimate, snap)
    value = {"at": iso(now()), "usd": usd, "task_usd_h": quietly(task_burn_estimate)}     # the burn of a task too
    snap["week_value"] = value
    try:
        with state_lock(ORCH_HOME / ".state.lock", wait=QUIET_LOCK_WAIT):
            stored = read_json(USAGE_SNAPSHOT, {}, recover_corrupt=True)
            if stored:
                stored["week_value"] = value
                write_json(USAGE_SNAPSHOT, stored)
    except (StateError, OSError):
        pass
    return usd


def week_history_update(hist, week, t):
    """Retained week_history ([ts, used, resets_at]), plus a sample when `week` is a new measurement (used or
    reset changed) and at least WEEK_HISTORY_MIN_GAP minutes have passed. Malformed entries are dropped; the
    series is kept for WEEK_HISTORY_KEEP_H hours and capped at WEEK_HISTORY_CAP entries. The newest older sample
    stays while its window was still open at that cutoff: after a quiet spell it says where the pace starts from."""
    keep = t - dt.timedelta(hours=WEEK_HISTORY_KEEP_H)
    dated = [(parse_iso(str(h[0])), h) for h in hist or [] if isinstance(h, list) and len(h) == 3]
    out = [h for ts, h in dated if ts and ts > keep]
    older = [h for ts, h in dated if ts and ts <= keep and (parse_iso(str(h[2] or "")) or keep) > keep]
    out = older[-1:] + out
    if week and week.get("resets_at"):
        last = out[-1] if out else None
        last_ts = parse_iso(str(last[0])) if last else None
        changed = not last or last[1:] != [week["used"], week["resets_at"]]
        gap_ok = not last_ts or (t - last_ts).total_seconds() >= WEEK_HISTORY_MIN_GAP * 60
        if changed and gap_ok:
            out.append([iso(t), week["used"], week["resets_at"]])
    return out[-WEEK_HISTORY_CAP:]


def budget_settings(where=None):
    """The BUDGET_DEFAULTS settings (%) from the claude profile, else their defaults; Claude off → no surplus."""
    out = dict(BUDGET_DEFAULTS)
    try:
        prof = resolve_profile("claude", where or project_dir())
    except ProfileError as ex:
        if str(PROFILES_FILE) in str(ex):
            warn_state(PROFILES_FILE, str(ex))
        return out
    if prof.name == "off":
        out["surplus"] = out["week_surplus"] = 0
        return out
    for k in out:
        v = str(prof.data.get(k, out[k])).lower()
        out[k] = 0 if v in ("off", "no", "false") else int(v) if v.isdigit() else out[k]
    return out


@locked("home")
def heartbeat(key, where=None, kind="session", telegram=False):
    """Mark a session (or a running Claude executor) as a Claude consumer; at most once a minute. `telegram`: the
    canonical TELEGRAM_STATE_DIR of a hook's environment (None for none), written at once when it changes; False (any
    other caller) keeps the recorded one."""
    if not key:
        return
    data = read_json(SESSIONS_FILE, {}, recover_corrupt=True)
    data = data if isinstance(data, dict) else {}
    t = now()
    e = data.get(key) if isinstance(data.get(key), dict) else {}
    seen, lead = parse_iso(e.get("seen") or ""), os.environ.get("ORCH_LEAD") or None
    tg = e.get("telegram") if telegram is False else telegram
    if seen and (t - seen).total_seconds() < HEARTBEAT_MIN_SECONDS and e.get("lead") == lead \
            and e.get("telegram") == tg:
        return
    data = {k: v for k, v in data.items() if isinstance(v, dict) and parse_iso(v.get("seen") or "")
            and (t - parse_iso(v["seen"])).total_seconds() < 86400}
    project = e.get("project")
    if where is not None or not project:
        project = canon_path(project_root(Path(where) if where else project_dir()))
    data[key] = {"seen": iso(t), "since": e.get("since") or iso(t), "kind": kind, "lead": lead, "project": project}
    if tg:
        data[key]["telegram"] = tg
    write_json(SESSIONS_FILE, data)


@locked("home")
def forget(key):
    data = read_json(SESSIONS_FILE, {}, recover_corrupt=True)
    if isinstance(data, dict) and data.pop(key, None) is not None:
        write_json(SESSIONS_FILE, data)


def heartbeat_session(key, where=None):
    """Keep a session orch already knows as a Claude consumer active while its `orch run` lasts (any provider).
    Never creates an entry: a run from an unknown or headless session must not invent a consumer. A busy home lock
    skips this beat (the next poll retries) and any error is swallowed — a run must never slow down or fail for it."""
    if not key:
        return
    try:
        with state_lock(ORCH_HOME / ".state.lock", wait=0.0):
            data = read_json(SESSIONS_FILE, {}, recover_corrupt=True)
            entry = data.get(key) if isinstance(data, dict) else None
            if isinstance(entry, dict) and entry.get("kind") == "session":
                heartbeat(key, where)      # the home lock is held here: heartbeat's own lock is reentrant
    except Exception:
        pass


def claude_consumers():
    """Active Claude consumers orch knows of: Claude-led sessions seen within ACTIVE_MIN minutes, and
    Claude executor runs in progress whose process is alive (runs_live.json: the entry of a run that died is not one)
    (a session led by another model does not spend Claude)."""
    data = read_json(SESSIONS_FILE, {}, recover_corrupt=True)
    t, out = now(), {}
    for k, v in (data.items() if isinstance(data, dict) else []):
        seen = parse_iso(v.get("seen") or "") if isinstance(v, dict) else None
        if not seen:
            continue
        age = (t - seen).total_seconds()
        if v.get("kind") == "executor":
            if live_run_running(str(k)[4:] if str(k).startswith("run:") else k):   # its run in progress, alive
                out[k] = v
        elif not v.get("lead") and age < ACTIVE_MIN * 60:
            out[k] = v
    return out


_claude_budget_active = False


def claude_budget(where=None):
    """(mode, text): claude_block with its block as unwrapped terminal text, or None without one."""
    mode, block = claude_block(where)
    return mode, status_text([block], width=None) if block else None


def claude_block(where=None):
    # SURPLUS routing resolves API profiles, whose soft budgets ask about Claude again.
    # TIGHT returns before that routing step, so a recursive query is necessarily not TIGHT.
    global _claude_budget_active
    if _claude_budget_active:
        return "normal", None
    _claude_budget_active = True
    try:
        return _claude_block(where)
    finally:
        _claude_budget_active = False


def _claude_block(where=None):
    """(mode, status block): projections stay anchored to measurements; either limit can make Claude tight."""
    kvar = profile_key("claude", where, follow=False)
    if kvar:
        block = status_block("Claude")
        status_row(block, "billing", "bills to the profile key (%s) instead of the subscription — no budget mode "
                                     "(SURPLUS/TIGHT off)" % kvar, phone="bills to the key %s" % kvar)
        return "api", block
    snap = read_json(USAGE_SNAPSHOT, {}, recover_corrupt=True)
    five, week = usage_window(snap, "five_hour"), usage_window(snap, "seven_day")
    five_projection = window_projection(snap, "five_hour", 5)
    week_projection = window_projection(snap, "seven_day", 7)
    cfg = budget_settings(where)
    weekly = None
    week_tight = False
    week_reserve_txt = "%d%%" % cfg["week_reserve"]
    end, planned = week_end(snap)
    assumed = since_reset = None
    if week:
        wu, wr = week
        wm = measured_at(snap, "seven_day")
        history = claude_history(snap)
        wrate, wbasis = week_rate(history, wu, wr, wm, provider="claude")
        since_reset = week_reset_seen(history, wu, wr, wm)
        fu, fm, assumed = week_assumed(wu, wr, wm)      # where the forecast starts: 0% after a passed planned reset
        weekly = max(fu, projected_at_reset(fu, end, wrate, fm, "claude")) if wrate is not None else fu
        projection = ("%d%% projected from %s" % (pct(weekly), wbasis)) if wrate is not None else "projection unavailable"
        eff = week_reserve(cfg["week_reserve"], end, fm)     # toward the forecast's end, as week_unused_share
        week_reserve_txt = week_reserve_text(cfg["week_reserve"], eff)
        week_tight = week_margin(fu, weekly, cfg["week_reserve"], end, wr, fm) >= 0
    spare_week = week_unused(snap, cfg)
    remind = week_reminder(snap, cfg)            # the last 12 hours of a week with a noticeable share unused
    block = status_block("Claude subscription", short="Claude")
    reserve = "%d%%" % cfg["reserve"]
    shared_reserve = bool(week) and reserve == week_reserve_txt     # said once, beside the week

    def week_row():
        used, reset = week
        when = status_when(end) if end else None
        if assumed is not None:
            tail = (", ≈%d%% by %s" % (pct(week_projection), when or "the reset") if week_projection is not None
                    else ", resets " + when if when else "")
            value = "0%% from %s (assumed)%s" % (status_when(assumed), tail)
            short = "Week: 0%% (assumed)%s" % tail.replace(", ≈", " → ≈")
        elif week_projection is not None:
            value = "%d%% now, ≈%d%% by %s" % (pct(used), pct(week_projection), when or "the reset")
            short = "Week: %d%% → ≈%d%%%s" % (pct(used), pct(week_projection), " by " + when if when else "")
        else:
            value = "%d%% used%s" % (pct(used), ", resets " + when if when else "")
            short = "Week: %d%%%s" % (pct(used), ", resets " + when if when else "")
        status_row(block, "week", value, note="reserve " + week_reserve_txt, keep_note=True, phone=short)
        if since_reset is not None and assumed is None:       # what the week's pace rests on after a limit reset
            seen = status_when(since_reset)
            after = "%d h after it" % WEEK_PROJECTION_MIN_H
            if (measured_at(snap, "seven_day") - since_reset).total_seconds() >= WEEK_PROJECTION_MIN_H * 3600:
                basis = "counted from the limit reset seen %s; what was spent before it does not count" % seen
                phone = "pace from the reset %s" % seen
            elif wrate is not None:
                basis = "that of %s, across the limit reset seen %s, until %s" % (wbasis, seen, after)
                phone = "pace of %s until %s" % (wbasis, after)
            else:
                basis = "not yet known after the limit reset seen %s: counted from it %s" % (seen, after)
                phone = "no pace until %s" % after
            status_row(block, "week pace", basis, phone=phone)
        if assumed is not None:
            status_row(block, "week reset", "assumed, not measured: a free reset counts as used at %s (as planned, or "
                       "as marked); the last measurement (%d%%, %s) is from before it, and the next one after it replaces this" % (
                           status_when(assumed), pct(used), measured_text(measured_at(snap, "seven_day"))),
                       phone="reset assumed at %s" % status_when(assumed))
        if planned:
            status_row(block, "week end", "the week ends at the planned reset %s (a free reset, orch promo); the "
                       "natural reset is %s" % (status_when(end), status_when(reset)),
                       phone="week ends at planned reset %s" % status_when(end))

    def expiring_row():
        if remind:
            text = week_reminder_text(snap, remind)
            status_row(block, "expiring", text, phone=text)
        elif spare_week:
            status_row(block, "expiring", "week ≈%d%% would expire unused at the %s (%s)" % (
                pct(spare_week[0]), "planned free reset" if planned else "reset", status_when(spare_week[1])),
                phone="≈%d%% of the week would expire unused" % pct(spare_week[0]))

    def stale_row(measured):
        how = ("the next Claude reply or orch budget set refreshes it" if snap.get("source") == "operator"
               else "the next Claude reply refreshes it")
        status_row(block, "measured", measured_text(measured), note="stale: " + how, keep_note=True, phone=[],
                   phone_note="measured " + measured_text(measured))

    def tight(why, short):
        """The verdict, the reason and the advice of a tight Claude; a window at 100% is TIGHT (exhausted), and the
        reason says which. A tight week keeps its own reason beside that: the status line reads the binding limit
        from it (short_mode). A week that is not the tight one (no weekly reserve) is not named used up."""
        full = status_used_up(five, week if week_tight else None)
        status_tight(block, exhausted=bool(full))
        if full:
            why, short = ("%s; %s" % (why, full[0]) if week_tight else full[0]), full[1]
        status_row(block, "why", why, phone=short)
        status_advice(block, "treat Claude as low (conserve it; offload to %sCodex / DeepSeek)" % (
            "Claude plan credits (orch run claude-sdk), then " if credits_available(where or project_dir()) else ""),
            phone="treat Claude as low")
        return "tight", block

    def weekly_why():
        return ("weekly limit is tight (%s, %d%% used%s, reserve %s)" % (
            projection, pct(fu), " since the assumed reset" if assumed is not None else "", week_reserve_txt),
                "the weekly limit is tight")

    if not five or five[1] is None:
        if not week:
            return "unknown", None
        shown = oldest_measured([measured_at(snap, "seven_day")] + ([measured_at(snap, "five_hour")] if five else []))
        opened = (("%d%% used, reset time unknown" % pct(five[0])) if five
                  else five_absent_text(snap, is_stale(measured_at(snap, "seven_day"))))
        status_row(block, "5-hour window", opened, note=None if shared_reserve else "reserve " + reserve,
                   keep_note=True, phone="5h window: " + opened)
        week_row()
        expiring_row()
        if is_stale(shown):
            stale_row(shown)
        # no mode without a 5-hour window, but the week's numbers and their age are still worth showing
        return tight(*weekly_why()) if week_tight else ("unknown", block)
    used, reset = five
    measured = measured_at(snap, "five_hour")
    stale = is_stale(measured)          # the 5-hour measurement: SURPLUS needs it fresh
    shown = oldest_measured([measured] + ([measured_at(snap, "seven_day")] if week else []))
    users = claude_consumers()
    sessions = sum(1 for v in users.values() if v.get("kind") != "executor")
    runs = len(users) - sessions
    at = status_when(reset)
    if five_projection is not None:
        value = "%d%% now, ≈%d%% by %s (%s)" % (pct(used), pct(five_projection), at, human_delta(reset))
        short = "5h window: %d%% → ≈%d%% by %s" % (pct(used), pct(five_projection), at)
    else:
        value = "%d%% used, resets %s (%s)" % (pct(used), at, human_delta(reset))
        short = "5h window: %d%%, resets %s" % (pct(used), at)
    status_row(block, "5-hour window", value, note=None if shared_reserve else "reserve " + reserve, keep_note=True,
               phone=short)
    if week:
        week_row()
    if users:
        status_row(block, "sessions", "%d active%s" % (sessions, ", %d Claude executor run%s" % (
            runs, "" if runs == 1 else "s") if runs else ""), detail=True, phone=False)
    if snap.get("source") == "operator":
        status_row(block, "source", "reported by the operator")
    expiring_row()
    if is_stale(shown):                 # the age of the older window shown, which may be the week's
        stale_row(shown)
    if week_tight:
        return tight(*weekly_why())
    rate, basis = window_pace(snap, used, reset, 5)
    cap = 100 - cfg["reserve"]
    projected = projected_at_reset(used, reset, rate, measured, "claude") if rate is not None else used
    if used >= cap or (projected >= cap and rate is not None and rate > 0):
        hit = promo_reach(measured, max(cap - used, 0) / rate, "claude") if rate else None
        if hit and hit > now():
            when = "it reaches the reserve ≈%s, before the reset" % hit.astimezone().strftime("%H:%M")
            short = "it reaches the reserve ≈%s" % hit.astimezone().strftime("%H:%M")
        else:
            when, short = "the reserve is already reached or projected to be reached", "the reserve is reached"
        return tight("at the current pace (%s) %s" % (basis or "used share", when), short)
    block["verdict"] = "OK"
    spare = cap - projected
    if rate is None or stale or cfg["surplus"] <= 0 or spare < cfg["surplus"]:
        return "normal", block
    block["verdict"] = "SURPLUS"
    if sessions > 1:
        status_row(block, "share", "≈%d%% for each of the %d sessions" % (pct(spare / sessions), sessions), phone=False)
    status_advice(block, "until %s give subtasks to Claude subagents, not to API-billed executors: ≈%d%% of the window "
                         "would expire" % (at, pct(spare)),
                  note="unused beyond the reserve at the current pace (%s); API-billed: DeepSeek, API-key profiles · "
                       "orch guide budget" % basis,
                  keep_note="API-billed: DeepSeek, API-key profiles · orch guide budget",
                  phone="give subtasks to Claude: ≈%d%% of the window would expire" % pct(spare))
    exceptions = preferred_api_profiles(where)
    if exceptions:
        status_advice(block, "except the task types preferred for " + " and ".join(
            "%s (%s)" % (name, ", ".join(types)) for name, types in exceptions), phone=False)
    return "surplus", block


def budget_event(session, announce=True):
    """The hook events of the budget, each once per change: this session's mode changed (surplus / tight / normal),
    and the side to spend first, when both the Claude week and the plan credits would expire, appeared or changed
    (both_surplus). announce=False only records them (SessionStart already prints both in the status)."""
    where = project_dir()
    both = quietly(both_surplus, where)              # before the home lock: it may estimate the value per point
    burn = quietly(week_burn_ahead, where)           # so may the week reminder in the Claude block
    return _budget_event(session, announce, both, burn)


def week_burn_ahead(where=None):
    """(USD per week point, USD per task-hour) for the week reminder while it is due, estimated (week_point_value)
    when not kept, for a caller that is about to take a lock, under which week_tasks does not estimate; None when no
    reminder is due or without them."""
    if profile_key("claude", where, follow=False):
        return None
    snap = read_json(USAGE_SNAPSHOT, {}, recover_corrupt=True)
    if not week_reminder(snap, budget_settings(where)):
        return None
    quietly(week_point_value, snap)     # estimated again once the kept value is WEEK_VALUE_CACHE_SECONDS old
    burn = task_burn(snap, TASK_BURN_KEPT_MAX_H)
    return burn if all(burn) else None


def budget_changed(snap, field, session, value):
    """Record `value` as what this session was last told under `field`; False when it already was."""
    seen = snap.get(field) if isinstance(snap.get(field), dict) else {}
    key = session or "-"
    if seen.get(key) == value:
        return False
    seen.pop(key, None)
    seen[key] = value
    snap[field] = dict(list(seen.items())[-30:])
    return True


BOTH_BEHIND_ON = 0.8      # behind the pace both expiring need: below this share of it …
BOTH_BEHIND_OFF = 1.0     # … and no longer once back at it
BOTH_COOLDOWN_H = 3       # hours before a session hears again that it fell behind, or that both cannot be used


def both_news(snap, session, info):
    """(news, what to record) of the both-expiring block for a session from both_surplus's {side, ratio, cannot}: news
    when it appears or changes side, and on a move into behind the pace (under BOTH_BEHIND_ON of the pace needed,
    cleared at BOTH_BEHIND_OFF) or into both cannot be used, the last two at most once per BOTH_COOLDOWN_H hours. A
    move held back by the cooldown is not recorded, so it is news once the cooldown is over if it still holds. A block
    that went away (both_gone) and returns within BOTH_COOLDOWN_H hours on the same side is no news either."""
    seen = snap.get("announced_both") if isinstance(snap.get("announced_both"), dict) else {}
    prev = seen.get(session or "-")
    prev = prev if isinstance(prev, dict) else {}
    ratio, t = info.get("ratio"), now()
    gone = parse_iso(str(prev.get("gone") or ""))
    if gone is not None and not 0 <= (t - gone).total_seconds() < BOTH_COOLDOWN_H * 3600:
        prev = {}                       # away for the cooldown: forgotten, its return is news
    was = bool(prev.get("behind"))
    behind = ratio is not None and (ratio < BOTH_BEHIND_ON or (was and ratio < BOTH_BEHIND_OFF))
    cannot = bool(info.get("cannot"))
    last = parse_iso(str(prev.get("warned") or ""))
    cooled = last is None or not 0 <= (t - last).total_seconds() < BOTH_COOLDOWN_H * 3600
    rise = (behind and not was) or (cannot and not prev.get("cannot"))
    if rise and not cooled:
        behind, cannot = behind and was, cannot and bool(prev.get("cannot"))
    news = prev.get("side") != info.get("side") or (rise and cooled)
    value = {"side": info.get("side"), "behind": behind, "cannot": cannot,
             "warned": iso(t) if rise and cooled else prev.get("warned")}
    return news, value


def both_gone(snap, session):
    """What to record for a session once the both-expiring block is gone on current numbers: the last record marked
    `gone` with the time, so a return within BOTH_COOLDOWN_H hours is judged against it (both_news); None, to forget
    it, once it has stayed away that long; the record as it is while nothing changes."""
    seen = snap.get("announced_both") if isinstance(snap.get("announced_both"), dict) else {}
    prev = seen.get(session or "-")
    if not isinstance(prev, dict):
        return prev
    t = now()
    gone = parse_iso(str(prev.get("gone") or ""))
    if gone is None:
        return dict(prev, gone=iso(t))
    return None if not 0 <= (t - gone).total_seconds() < BOTH_COOLDOWN_H * 3600 else prev


@locked("home")
def _budget_event(session, announce, both, burn=None):
    _week_burn_given["burn"] = burn
    try:
        mode, block = claude_block()
    finally:
        _week_burn_given["burn"] = None
    if mode == "api":
        return None
    snap = read_json(USAGE_SNAPSHOT, {}, recover_corrupt=True)
    events, changed = [], False
    if mode != "unknown" and budget_changed(snap, "announced", session, mode):
        events.append(block)
        changed = True
    if both:
        news, value = both_news(snap, session, both[2])
        if news:
            events.append(both[1])     # it appeared, changed side, fell behind the pace, or both can no longer be used
        changed = budget_changed(snap, "announced_both", session, value) or changed
    elif (snap.get("announced_both") or {}).get(session or "-") and not is_stale(measured_at(snap, "seven_day")):
        # gone on current numbers: its return is news again once it has stayed away for the cooldown (both_gone); an
        # old measurement says nothing either way
        changed = budget_changed(snap, "announced_both", session, both_gone(snap, session)) or changed
    if not changed:
        return None
    write_json(USAGE_SNAPSHOT, snap)
    return EventText(events, "💡 ") if announce and events else None


def cmd_budget(a):
    """orch budget [show|set|clear]: the Claude subscription budget used for routing (surplus / tight). The pace of
    the week reminder is estimated before the home lock is taken (week_burn_ahead), as budget_event does: under the
    lock week_tasks only reads what is kept."""
    if a.action == "set":
        if a.used is None or not a.resets:
            raise SystemExit("orch: orch budget set --used PERCENT --resets TIME [--week PERCENT [--week-resets TIME]]")
        windows = {"five_hour": {"used": float(a.used), "resets_at": iso(parse_until(a.resets))}}
        if a.week is not None:
            windows["seven_day"] = {"used": float(a.week),
                                    "resets_at": iso(parse_until(a.week_resets)) if a.week_resets else None}
        save_usage(windows, "operator")
    elif a.action == "clear":
        with state_lock(ORCH_HOME / ".state.lock"):
            if USAGE_SNAPSHOT.exists():
                USAGE_SNAPSHOT.unlink()
        print("Claude budget snapshot cleared.")
        return 0
    burn = quietly(week_burn_ahead, None)
    return _budget_show(burn)


@locked("home")
def _budget_show(burn):
    _week_burn_given["burn"] = burn
    try:
        mode, block = claude_block()
    finally:
        _week_burn_given["burn"] = None
    if mode != "api":
        block = promo_block("claude", block)
    if mode == "unknown":
        print(status_text([block]) if block else
              "No current Claude subscription numbers. Add `orch statusline` as the Claude Code status line "
              "(orch guide budget), or report them: orch budget set --used 40 --resets 18:00")
        return 0
    print(status_text([block]))
    if mode == "api":
        return 0
    users = claude_consumers()
    if users:
        print("Active Claude consumers known to orch (sessions seen within %d min, Claude executor runs):" % ACTIVE_MIN)
        for k, v in sorted(users.items(), key=lambda kv: kv[1].get("since") or ""):
            print("  %-14s %-8s %s · since %s · seen %s%s" % (
                k[:14], "run" if v.get("kind") == "executor" else "session", v.get("project") or "?",
                short_time(v.get("since")), human_delta(parse_iso(v["seen"])), " (this session)" if k == session_id() else ""))
    cfg = budget_settings()
    print("Thresholds: surplus ≥ %d%% beyond a reserve of %d%% of the window, week reserve %d%%, week surplus ≥ %d%% "
          "(profile claude: --opt surplus=N|off, week_surplus=N|off, reserve=N, week_reserve=N)." % (
              cfg["surplus"], cfg["reserve"], cfg["week_reserve"], cfg["week_surplus"]))
    return 0


# ───────────────────────── watching the limits: the pause question ─────────────────────────
#
# The budget mode spends a surplus and conserves under a squeeze; this watcher answers a different question: will the
# orchestrator lose its own capacity before the limit resets? It reads the same snapshot and the same pace/projection
# (window_rates / week_rates / projected_at_reset) — no second model of usage. A five-hour window is at risk when its
# projection reaches 100% at the reset. A window of a day or more — the week, a monthly spend limit, a prepaid balance,
# a manual spend counter — is at risk when it runs out before the reset and either in under watch_horizon_h or with
# under watch_low % left; only non-Claude spend/balance limits use the low test without a pace. The early rule (the week
# and a monthly spend limit; not a balance or a manual counter): both pace estimates run out before the reset and the
# lower one at least watch_early_share % of the window length before it, on at least watch_early_min_data_h hours of
# samples. A non-Claude lead watches its spend limit and account balance, using the spend pace, instead of Claude's
# windows. The question and `orch watch` quote a window's projection at its reset as the status line shows it (the same
# pace and rounding) and name that pace; the early rule adds when the other estimate runs out. The answer is per
# session (`orch watch answer`): pause until the reset, continue (ask again after watch_ask_again_min minutes or
# watch_ask_again_step points), or continue without asking in this session. Hooks ask,
# at most once per 15 minutes while no answer comes; PostToolUse checks at most once per 2 minutes (a marker file).
# Its only state is watch.json next to the snapshot; a hook swallows its failures as the hook entry point does.

WATCH_FILE = ORCH_HOME / "watch.json"
WATCH_MARKERS = ORCH_HOME / ".watch-post-tool"
WATCH_SPEND_FILE = ORCH_HOME / ".watch-spend.json"
WATCH_DEFAULTS = {"watch": "on", "watch_early": "on", "watch_horizon_h": 2, "watch_low": 5,
                  "watch_early_share": 15, "watch_early_min_data_h": 24,
                  "watch_ask_again_min": 60, "watch_ask_again_step": 10}    # profile claude: --opt watch=off, …
WATCH_RANGES = {"watch_horizon_h": (0.1, 24), "watch_low": (0, 50), "watch_early_share": (1, 50),
                "watch_early_min_data_h": (0, 168), "watch_ask_again_min": (1, 1440),
                "watch_ask_again_step": (1, 100)}
WATCH_REPEAT_MIN = 15          # minutes before an unanswered question is repeated
WATCH_POST_TOOL_SECONDS = 120  # PostToolUse checks the limits at most this often (the marker file)
WATCH_STATE_DAYS = 7           # a session that has not been seen for this long loses its answer
WATCH_WEEK_MINUTES = 7 * 24 * 60


def watch_settings(where=None):
    """watch / watch_early (on|off) and the watcher thresholds from the claude profile, else WATCH_DEFAULTS."""
    out = dict(WATCH_DEFAULTS)
    try:
        prof = resolve_profile("claude", where or project_dir())
    except ProfileError as ex:
        if str(PROFILES_FILE) in str(ex):
            warn_state(PROFILES_FILE, str(ex))
        return out
    for k in WATCH_DEFAULTS:
        raw = prof.data.get(k)
        if raw is None:
            continue
        if k in ("watch", "watch_early"):
            out[k] = "off" if str(raw).lower() in ("off", "no", "false", "0") else "on"
            continue
        try:
            value = float(raw)
        except (TypeError, ValueError):
            continue
        if value == value and value not in (float("inf"), float("-inf")):
            out[k] = value
    return out


def watch_clock(t):
    """A local time for a question: HH:MM today, 'Mon DD HH:MM' otherwise (as `orch status` shows a week reset)."""
    if t is None:
        return "?"
    t = t.astimezone()
    return t.strftime("%H:%M") if t.date() == now().date() else t.strftime("%b %d %H:%M")


def watch_exhaust(used, cap, rate, anchor, provider=None):
    """When `cap` is reached at `rate` from `anchor` (measured/now) — at `anchor` when it is already reached. A
    subscription's rate is a work rate: the time is counted at the provider's usage factor (promo_reach)."""
    if used >= cap:
        return anchor or now()
    if rate is None or rate <= 0 or anchor is None:
        return None
    return promo_reach(anchor, (cap - used) / rate, provider)


def watch_five(snap, five, cfg):
    """The Claude 5-hour window as a watched limit: at risk when the projection at its reset reaches 100%."""
    used, reset = five
    used = float(used)
    measured = measured_at(snap, "five_hour")
    rates = window_rates(snap, used, reset, 5)
    rate, basis, _ = max(rates) if rates else (None, None, None)
    known = measured and reset
    projected = projected_at_reset(used, reset, rate, measured, "claude") if rate is not None and known else None
    risk = used >= 100 or (projected is not None and projected >= 100)
    cons = min(rates, key=lambda r: r[0]) if rates else None
    cons_projected = projected_at_reset(used, reset, cons[0], measured, "claude") if cons and known else None
    cons_risk = used >= 100 or (cons_projected is not None and cons_projected >= 100)
    exhaust = watch_exhaust(used, 100.0, rate, measured, "claude")
    return {"key": "five_hour", "kind": "five_hour", "name": "Claude 5-hour window", "daily": False,
            "used": used, "used_text": "%d%% used%s" % (pct(used), watch_age(measured)), "projected": projected,
            "rate": rate, "basis": basis, "exhaust_at": exhaust, "reset": reset, "tie": iso(reset),
            "conservative_rate": cons[0] if cons else None, "conservative_projected": cons_projected,
            "conservative_risk": cons_risk, "risk": risk, "early": False, "levels": []}


def watch_early(used, reset, measured, rates, cfg, window_minutes, provider=None):
    """The early rule for a window with a reset: both estimates run out before it, the lower one at least
    watch_early_share % of the window length before it, on watch_early_min_data_h hours of samples. The time to the
    reset counts at the provider's usage factor, the share of the window by the clock."""
    if cfg["watch_early"] != "on" or reset is None or measured is None or len(rates) < 2 or used >= 100:
        return None
    levels = []
    minutes_to_reset = promo_seconds(measured, reset, provider) / 60.0
    for rate, basis, span in rates:
        if rate is None or rate <= 0 or span < cfg["watch_early_min_data_h"] * 60:
            return None
        if used + rate * minutes_to_reset < 100:
            return None
        levels.append((rate, basis, promo_reach(measured, (100 - used) / rate, provider), span))
    cons = min(levels, key=lambda l: l[0])
    if (reset - cons[2]).total_seconds() / 60.0 < cfg["watch_early_share"] / 100.0 * window_minutes:
        return None
    return {"early": True, "risk": True, "levels": [(l[0], l[1], l[2]) for l in levels],
            "conservative_rate": cons[0], "conservative_projected": used + cons[0] * minutes_to_reset}


def watch_week(snap, week, cfg):
    """The Claude weekly limit as a watched limit (a window of a day or more: the regular and the early rule), counted
    as the status line counts it (window_projection): a planned free reset ahead ends the week (week_end), and once one
    has passed since the measurement the week runs from 0% then, assumed (week_assumed). `tie`, which tells one week
    from the next, stays the natural reset."""
    used, natural = week
    used = float(used)
    measured = measured_at(snap, "seven_day")
    rates = week_rates(claude_history(snap), used, natural, measured, provider="claude")
    rate, basis = (rates[0][0], rates[0][1]) if rates else (None, None)     # a thin estimate warns too
    thin = week_thin(rates, natural, measured)        # judged on the measurement as it is, as week_rate does
    reset = week_end(snap, natural)[0]
    used, measured, assumed = week_assumed(used, natural, measured)
    known = measured and reset
    projected = projected_at_reset(used, reset, rate, measured, "claude") if rate is not None and known else None
    remaining = max(100.0 - used, 0.0)
    low = used >= 100 or remaining <= cfg["watch_low"]
    exhaust = watch_exhaust(used, 100.0, rate, measured, "claude")
    horizon = exhaust is not None and exhaust <= now() + dt.timedelta(hours=cfg["watch_horizon_h"])
    before_reset = projected is not None and projected >= 100
    risk = before_reset and (low or horizon)
    age = " (reset assumed %s)" % watch_clock(assumed) if assumed else watch_age(measured)
    item = {"key": "week", "kind": "week", "name": "Claude weekly limit", "daily": True,
            "used": used, "used_text": "%d%% used%s" % (pct(used), age), "projected": projected,
            "rate": rate, "basis": basis, "exhaust_at": exhaust, "reset": reset, "tie": iso(natural),
            "conservative_rate": rate, "conservative_projected": projected,
            "conservative_risk": risk, "risk": risk, "early": False, "levels": [],
            "thin": thin}                        # the status line shows no projection, so neither do we
    early = watch_early(used, reset, measured, rates, cfg, WATCH_WEEK_MINUTES, "claude")
    if early:
        item.update(early)
    return item


def spend_rates(lead, where, config, start, records=None):
    """[(USD/min, basis, minutes of samples)] of the lead's spend: the recent pace over the longest span within the
    last 72 hours that is at least 6 hours old (like the week's base sample), then the counter's average."""
    out = []
    if records is None:
        records, _ = spend_cache_update()
    key = counter_key(config, lead, spend_where(where))[0]
    t = now()

    def spent_until(when):
        total = 0.0
        for r in records:
            if r.get("label") != lead:
                continue
            if counter_key(config, r.get("label"), r.get("project") or "")[0] != key:
                continue
            ts = parse_iso(str(r.get("ts") or ""))
            if ts is not None and ts <= when:
                total += float(r.get("cost") or 0)
        return total

    spent = current_spend(lead, where, records)
    if start is not None:
        base = max(start, t - dt.timedelta(hours=SPEND_PACE_MAX_AGE))
        mins = (t - base).total_seconds() / 60.0
        if mins >= WEEK_PACE_MIN_GAP * 60:
            recent = max(spent - spent_until(base), 0.0)
            out.append((recent / mins, week_recent_basis(mins), mins))
        elapsed = (t - start).total_seconds() / 60.0
        if elapsed >= PACE_MIN_ELAPSED:
            basis = "the month's average" if resolve_reset(config, lead, where) == "month" else "the counter's average"
            out.append((spent / elapsed, basis, elapsed))
    return out


def watch_spend_data(lead, where, config, start, cached=False):
    """Hook projections use the spend code's cached records, aggregated at most once per two minutes.
    No history scan or aggregate calculation holds the home lock; existing spend hooks refresh the ledger cache."""
    if not cached:
        records, _ = spend_cache_update()
        return current_spend(lead, where, records), spend_rates(lead, where, config, start, records)
    key = json.dumps([lead, spend_where(where), config, iso(start)], sort_keys=True)
    data = read_json(WATCH_SPEND_FILE, {}, recover_corrupt=False)
    t = now()

    def fresh(value):
        """A usable aggregate: recent, with a numeric spend and a list of rates; any other shape is stale."""
        if not isinstance(value, dict):
            return False
        at = parse_iso(str(value.get("at") or ""))
        spent = value.get("spent")
        return (at is not None and 0 <= (t - at).total_seconds() < WATCH_POST_TOOL_SECONDS
                and isinstance(spent, (int, float)) and not isinstance(spent, bool)
                and isinstance(value.get("rates"), list))

    entry = data.get(key) if isinstance(data, dict) else None
    if fresh(entry):
        return entry["spent"], entry["rates"]
    cache = read_json(SPEND_CACHE_FILE, {}, recover_corrupt=False)
    records = cache.get("records") if isinstance(cache, dict) else None
    if not isinstance(records, list):
        return 0.0, []              # the normal spend hooks populate this cache; retry at the next hook
    spent = current_spend(lead, where, records)
    rates = spend_rates(lead, where, config, start, records)
    try:
        with state_lock(ORCH_HOME / ".watch-spend.lock", wait=QUIET_LOCK_WAIT):
            data = read_json(WATCH_SPEND_FILE, {}, recover_corrupt=False)
            data = {k: v for k, v in (data.items() if isinstance(data, dict) else []) if fresh(v)}
            if key not in data:
                data[key] = {"at": iso(t), "spent": spent, "rates": rates}
                write_json(WATCH_SPEND_FILE, data)
            return data[key]["spent"], data[key]["rates"]
    except StateError:
        return spent, rates


def watch_spend(lead, limit, spent, start, reset, rates, cfg):
    """A non-Claude lead's spend limit as a watched limit (a window of a day or more)."""
    used = 100.0 * spent / limit if limit > 0 else 0.0
    rate, basis = (rates[0][0], rates[0][1]) if rates else (None, None)
    remaining = max(limit - spent, 0.0)
    low = spent >= limit or 100.0 * remaining / limit <= cfg["watch_low"]
    exhaust = watch_exhaust(spent, limit, rate, now())
    horizon = exhaust is not None and exhaust <= now() + dt.timedelta(hours=cfg["watch_horizon_h"])
    projected = used + rate * (reset - now()).total_seconds() / 60.0 / limit * 100.0 \
        if rate is not None and reset is not None else None
    before_reset = True if reset is None else (spent >= limit or (projected is not None and projected >= 100))
    pace = rate if rate is not None and rate > 0 else None
    risk = low if pace is None else (before_reset and (low or horizon))
    item = {"key": "spend:" + lead, "kind": "spend", "name": "%s spend limit" % scope_name(lead), "daily": True,
            "used": used, "used_text": "%d%% used (%s of %s)" % (pct(used), money(spent, "USD"), money(limit, "USD")),
            "projected": projected, "rate": rate, "basis": basis, "exhaust_at": exhaust, "reset": reset,
            "tie": iso(reset) if reset else iso(start), "conservative_rate": rate,
            "conservative_projected": projected, "conservative_risk": risk, "risk": risk, "early": False, "levels": []}
    window_minutes = (reset - start).total_seconds() / 60.0 if reset is not None and start is not None else 0.0
    pct_rates = [(rate / limit * 100.0, basis, span) for rate, basis, span in rates]    # %/min, as watch_early wants
    early = watch_early(used, reset, now(), pct_rates, cfg, window_minutes) if window_minutes > 0 else None
    if early:
        item.update(early)
    return item


def watch_balance(lead, amount, currency, spent, limit, start, reset, rates, cfg):
    """A non-Claude lead's account balance as a watched limit: the balance is spent at the lead's spend pace, and the
    period-start figure (the balance plus what was spent since) is its scale. No early rule (a top-up changes it)."""
    denom = max(limit or 0.0, amount + spent)
    remaining = 100.0 * max(amount, 0.0) / denom if denom > 0 else 0.0
    used = max(100.0 - remaining, 0.0)
    rate, basis = (rates[0][0], rates[0][1]) if rates else (None, None)
    low = amount <= 0 or remaining <= cfg["watch_low"]
    exhaust = watch_exhaust(0.0, amount, rate, now()) if amount > 0 else now()
    horizon = exhaust is not None and exhaust <= now() + dt.timedelta(hours=cfg["watch_horizon_h"])
    projected = None               # a top-up has no scheduled time, regardless of the spend counter's reset
    pace = rate if rate is not None and rate > 0 else None
    risk = low if pace is None else (low or horizon)
    return {"key": "balance:" + lead, "kind": "balance", "name": "%s account balance" % scope_name(lead), "daily": True,
            "used": used, "used_text": "%s left (%d%%)" % (money(amount, currency), pct(remaining)),
            "projected": projected, "rate": rate, "basis": basis, "exhaust_at": exhaust, "reset": None,
            "tie": iso(start), "conservative_rate": rate,
            "conservative_projected": projected, "conservative_risk": risk, "risk": risk, "early": False, "levels": []}


def watch_limits(where=None, settings=None, cached=False):
    """Every limit the orchestrator's own capacity depends on, projected: Claude's 5-hour and weekly windows for a
    Claude-led session, the lead's spend limit and account balance for a session led by another model. A missing or
    unreadable figure is no limit (no risk), never an error."""
    cfg = settings or watch_settings(where)
    where = where if where is not None else project_dir()
    out = []
    lead = (os.environ.get("ORCH_LEAD") or "").strip()
    if not lead:
        try:
            snap = read_json(USAGE_SNAPSHOT, {}, recover_corrupt=not cached)
        except StateError:
            return out
        try:
            five = usage_window(snap, "five_hour")
            if five:
                out.append(watch_five(snap, five, cfg))
        except (TypeError, ValueError):
            pass
        try:
            week = usage_window(snap, "seven_day")
            if week:
                out.append(watch_week(snap, week, cfg))
        except (TypeError, ValueError):
            pass
        # Carry the already-read sibling into the question; hooks must not read the snapshot twice.
        for item in out:
            other_key = "week" if item["key"] == "five_hour" else "five_hour"
            other = next((w for w in out if w["key"] == other_key), None)
            item["other_window"] = {"key": other_key,
                                    "name": "the weekly limit" if other_key == "week" else "the 5-hour window",
                                    "used_text": other["used_text"] if other and other.get("reset") else None,
                                    "reset": other.get("reset") if other else None}
        return out
    try:
        config, err = load_spend_limits()
    except (StateError, OSError):
        return out
    if err:
        return out
    try:
        limit = _limit_number(resolve_spend(config, lead, where))
        start = counter_start(config, lead, where)
        reset = None
        if resolve_reset(config, lead, where) == "month":
            t = now().astimezone()
            reset = dt.datetime(t.year + (1 if t.month == 12 else 0), 1 if t.month == 12 else t.month + 1, 1).astimezone()
        spent, rates = watch_spend_data(lead, where, config, start, cached)
    except (StateError, OSError, TypeError, ValueError):
        return out
    if limit is not None and limit > 0:
        out.append(watch_spend(lead, limit, spent, start, reset, rates, cfg))
    try:
        known = balance_known(balance_cache().get(lead))
    except (StateError, OSError):
        known = None
    if known:
        amount, currency = known
        out.append(watch_balance(lead, amount, currency, spent, limit, start, reset, rates, cfg))
    return out


def watch_risk_list(limits):
    """The limits at risk, the one that runs out first first — the order both `orch watch` and the hooks use."""
    risks = [l for l in limits if l.get("risk")]
    risks.sort(key=lambda l: (l.get("exhaust_at") is None,
                              l["exhaust_at"].timestamp() if l.get("exhaust_at") else 0,
                              l.get("reset") is None, l["reset"].timestamp() if l.get("reset") else 0, l["key"]))
    return risks


def watch_risks(where=None, settings=None, cached=False):
    """The limits at risk now, the one that runs out first first."""
    return watch_risk_list(watch_limits(where, settings, cached))


def watch_pause_target(risks):
    """An unscheduled top-up keeps the pause open; otherwise use the earliest reset."""
    without_reset = next((r for r in risks if not r.get("reset")), None)
    if without_reset is not None:
        return without_reset
    with_reset = [r for r in risks if r.get("reset")]
    return min(with_reset, key=lambda r: r["reset"]) if with_reset else None


def watch_pace_rows(l):
    """[(label, value)] of how a question puts a limit's pace: the share it reaches by the reset, then when it is
    exhausted. The projection is the figure the status line shows for the window (projection_part on the same pace:
    rounded, never below the used share), so the two read alike, and the basis names the pace. Without a reset, or on a
    thin estimate (the status line then shows none), there is no projection; without a pace only the exhaustion time, as
    of a limit already reached."""
    exhaust = ("exhausted around %s" % watch_clock(l["exhaust_at"])) if l.get("exhaust_at") is not None else ""
    if l.get("rate") is None or not l.get("basis"):
        return [("runs out", "at this pace, " + exhaust)] if exhaust else []
    if l.get("projected") is not None and l.get("reset") and not l.get("thin"):
        share = projection_part(l["projected"], l["used"], "the reset").replace(" → ", "", 1)
        rows = [("projected", "%s at this pace (%s)" % (share, l["basis"]))]
        return rows + ([("runs out", exhaust)] if exhaust else [])
    return [("runs out", "at this pace (%s), %s" % (l["basis"], exhaust))] if exhaust else []


def watch_question(risks):
    """The question a hook asks, as a block: the limit that runs out first, real numbers and times, the three answers."""
    primary = risks[0]
    name = primary["name"]
    early = primary.get("early")
    heading = "Lanewise: the %s may run out%s" % (
        name, " well before it resets" if early else " before it resets" if primary.get("reset") else "")
    block = status_block(name, heading=heading)
    status_row(block, "now", primary["used_text"])
    for label, value in watch_pace_rows(primary):
        status_row(block, label, value)
    if early:
        for _, basis, at in primary.get("levels") or []:     # the other estimate, the one the status line does not show
            if basis != primary.get("basis"):
                status_row(block, "", "at %s around %s" % (basis, watch_clock(at)))
    if primary.get("reset"):
        status_row(block, "resets", "at %s" % watch_clock(primary["reset"]))
    others = [r["name"] for r in risks[1:]]
    if others:
        status_row(block, "also at risk", ", ".join(others))
    risk_keys = {r["key"] for r in risks}
    shown = set()
    for risk in risks:
        other = risk.get("other_window")
        if not other or other["key"] in risk_keys or other["key"] in shown:
            continue
        shown.add(other["key"])
        status_row(block, other["name"],
                   "%s, resets at %s" % (other["used_text"], watch_clock(other["reset"])) if other.get("reset") else
                   "none open now" if other["key"] == "five_hour" else "no current data")
    offer = promo_question_text(risks).strip()
    if offer:
        status_row(block, "offer", offer)
    target = watch_pause_target(risks)
    if target is not None and target.get("reset"):
        until = "until %s" % watch_clock(target["reset"])
    else:
        until = "until the balance is topped up" if target and target.get("kind") == "balance" else "until you continue"
    status_advice(block, "Ask the user (one question with these options), then record the answer:",
                  phone=["pause %s" % until, "continue, ask again later",
                         "continue, don't ask again in this session"])
    for option in ("pause this session %s → `orch watch answer pause`" % until,
                   "continue, ask again later → `orch watch answer continue`",
                   "continue, don't ask again in this session → `orch watch answer continue-session`"):
        status_raw(block, "  " + option, phone=False)     # commands: never wrapped
    return EventText([block], "⚠ ")


def watch_state(recover=True):
    """The per-session answers ({sessions: {sid: {at, asked, answer}}}); a corrupt file is preserved as .corrupt."""
    try:
        data = read_json(WATCH_FILE, {}, recover_corrupt=recover)
    except StateError:
        if recover:
            raise
        data = {}
    if not isinstance(data, dict):
        data = {}
    if not isinstance(data.get("sessions"), dict):
        data["sessions"] = {}
    return data


def watch_prune(state):
    """Drop quiet sessions; a recent sessions.json heartbeat preserves even an old standing answer. Always called
    under the home lock, so a corrupt sessions.json is recovered here: it then counts as no recorded activity."""
    cutoff = now() - dt.timedelta(days=WATCH_STATE_DAYS)
    active = read_json(SESSIONS_FILE, {}, recover_corrupt=True)
    active = active if isinstance(active, dict) else {}

    def activity(key, entry):
        seen = active.get(key)
        seen = parse_iso(str(seen.get("seen") or "")) if isinstance(seen, dict) else None
        return max(seen or cutoff, parse_iso(str(entry.get("at") or "")) or cutoff)

    sessions = {k: v for k, v in state["sessions"].items()
                if isinstance(v, dict) and activity(k, v) > cutoff}
    state["sessions"] = sessions


def watch_save(state, key, entry):
    watch_prune(state)
    state["sessions"][key] = entry
    write_json(WATCH_FILE, state)


def watch_reask(entry, risks, cfg):
    """(counted risks, ask due) under this session's 'continue': a five-hour window counts only while its lower pace
    estimate agrees, every window of a day or more keeps its rule; ask after the minutes or the points of growth."""
    answer = entry.get("answer") if isinstance(entry.get("answer"), dict) else {}
    at = parse_iso(str(answer.get("at") or ""))
    stored = [l for l in answer.get("limits") or [] if isinstance(l, dict)]
    counted, grew, new = [], False, False
    for r in risks:
        match = next((l for l in stored if l.get("key") == r["key"] and l.get("tie") == r.get("tie")), None)
        if match is None:
            new = True
            counted.append(r)
            continue
        if not r.get("daily") and not r.get("conservative_risk"):
            continue
        counted.append(r)
        try:
            if r["used"] - float(match.get("used") or 0) >= cfg["watch_ask_again_step"]:
                grew = True
        except (TypeError, ValueError):
            pass
    if not counted:
        return [], False
    due = new or grew or (at is not None and (now() - at).total_seconds() >= cfg["watch_ask_again_min"] * 60)
    return counted, due


def watch_record(key, expected, ended=False):
    """Commit a due event only if the session entry still matches the unlocked decision."""
    try:
        with state_lock(ORCH_HOME / ".state.lock", wait=QUIET_LOCK_WAIT):
            state = watch_state()
            entry = state["sessions"].get(key)
            entry = entry if isinstance(entry, dict) else {}
            if entry != expected:
                return False
            entry["at"] = iso(now())
            entry["asked"] = None if ended else entry["at"]
            if ended:
                entry["answer"] = None
            watch_save(state, key, entry)
            return True
    except (StateError, OSError):
        return False


def watch_post_tool_due(key):
    """One cheap mtime per session; touching a marker also removes markers quiet for a day."""
    import hashlib
    marker = WATCH_MARKERS / hashlib.sha256(key.encode("utf-8")).hexdigest()
    stamp = time.time()
    try:
        if stamp - marker.stat().st_mtime < WATCH_POST_TOOL_SECONDS:
            return False
    except OSError:
        pass
    try:
        WATCH_MARKERS.mkdir(exist_ok=True)
        marker.touch()
        for old in WATCH_MARKERS.iterdir():
            try:
                if old.is_file() and stamp - old.stat().st_mtime > 86400:
                    old.unlink()
            except OSError:
                pass
    except OSError:
        pass
    return True


def watch_reset_early(answer):
    """True when the Claude window a pause waits for was reset before its time (a limit reset): the snapshot now holds
    a lower share of it than at the pause, or a later window. The pause then ends as it would at the reset."""
    try:
        snap = read_json(USAGE_SNAPSHOT, {}, recover_corrupt=True)
    except StateError:
        return False
    until = parse_iso(str(answer.get("until") or ""))
    for l in answer.get("limits") or []:
        if not isinstance(l, dict) or until is None or (l.get("until") or l.get("tie")) != answer.get("until"):
            continue
        natural = parse_iso(str(l.get("tie") or "")) or until      # the window's own reset, maybe after `until`
        w = usage_window(snap, {"five_hour": "five_hour", "week": "seven_day"}.get(l.get("key"), ""))
        try:
            paused_at = float(l.get("used"))
        except (TypeError, ValueError):
            continue
        if w and w[1] is not None and (w[0] < paused_at or (w[1] - natural).total_seconds() >= 600):
            return True
    return False


def watch_event(session, event):
    """A hook event for this session: the pause reminder or its end, or the one question when a limit may run out
    before it resets. None when there is nothing to say (the usual case)."""
    if os.environ.get("ORCH_WORKER"):
        return None
    cfg = watch_settings()
    if cfg["watch"] != "on":
        return None
    state = watch_state(recover=False)
    key = session or "-"
    entry = state["sessions"].get(key) if isinstance(state["sessions"].get(key), dict) else {}
    t = now()
    answer = entry.get("answer") if isinstance(entry.get("answer"), dict) else None
    if answer and answer.get("kind") == "pause":
        until = parse_iso(str(answer.get("until") or ""))
        if until is None or (t < until and not watch_reset_early(answer)):
            if event != "user-prompt":
                return None
            source = answer.get("source") or "the limit"
            if until is None:
                duration = "until the balance is topped up" if answer.get("balance") else "until you continue"
                return ("⏸ Lanewise: this session is paused %s (%s). Finish nothing new; answer briefly; if the user "
                        "says to continue, run `orch watch answer continue`." % (duration, source))
            return ("⏸ Lanewise: this session is paused until %s (%s). Finish nothing new; answer briefly; if the user "
                    "says to continue, run `orch watch answer continue`." % (watch_clock(until), source))
        if watch_record(key, entry, ended=True):
            return "▶ Lanewise: the pause is over (the limit reset); continue where you stopped."
        return None
    if answer and answer.get("kind") == "continue-session":
        return None
    if event == "post-tool":       # tool calls come fast: the limits are checked at most once per 2 minutes
        if not watch_post_tool_due(key):
            return None
    risks = watch_risks(settings=cfg, cached=True)
    if not risks:
        return None
    counted = risks
    if answer and answer.get("kind") == "continue":
        counted, due = watch_reask(entry, risks, cfg)
        if not counted or not due:
            return None
    asked = parse_iso(str(entry.get("asked") or ""))
    if asked is not None and (t - asked).total_seconds() < WATCH_REPEAT_MIN * 60:
        return None
    return watch_question(counted) if watch_record(key, entry) else None


@locked("home")
def watch_forget(session):
    """SessionEnd: the session's answer must not outlive it."""
    state = watch_state()
    if state["sessions"].pop(session or "-", None) is not None:
        write_json(WATCH_FILE, state)


def watch_pause_line(sid):
    """'⏸ paused until 16:50' while this session's pause lasts — a read of watch.json only (the status line)."""
    if not sid:
        return None
    data = read_json(WATCH_FILE, {}, recover_corrupt=False)
    sessions = data.get("sessions") if isinstance(data, dict) else None
    entry = sessions.get(sid) if isinstance(sessions, dict) else None
    answer = entry.get("answer") if isinstance(entry, dict) and isinstance(entry.get("answer"), dict) else None
    if not answer or answer.get("kind") != "pause":
        return None
    until = parse_iso(str(answer.get("until") or ""))
    if until is None:
        return "⏸ paused until the balance is topped up" if answer.get("balance") else "⏸ paused"
    return "⏸ paused until %s" % watch_clock(until) if until > now() else None


def watch_limit_line(l):
    """One limit for `orch watch`: used, reset, projection, time to exhaustion, risk."""
    text = "%s: %s" % (l["name"], l["used_text"])
    if l.get("reset"):
        text += ", resets at %s" % watch_clock(l["reset"])
    parts = ["EARLY"] if l.get("early") else []
    if l.get("rate") is None:
        parts.append("projection unavailable")
    else:
        parts.append("at this pace (%s)" % l.get("basis"))
        if l.get("projected") is not None and not l.get("thin"):     # the status line's figure: the same pace, rounding
            parts.append("projected %d%% at the reset" % pct(max(float(l["projected"]), float(l["used"]))))
        if l.get("exhaust_at") is not None:
            parts.append("exhausted around %s" % watch_clock(l["exhaust_at"]))
        parts += ["at %s around %s" % (basis, watch_clock(at)) for _, basis, at in l.get("levels") or []
                  if basis != l.get("basis")]
    return text + "; " + ", ".join(parts) + " — " + ("RISK" if l.get("risk") else "no risk") + "."


def watch_answer_line(answer, entry, cfg):
    if not isinstance(answer, dict):
        asked = parse_iso(str(entry.get("asked") or "")) if isinstance(entry, dict) else None
        return "no answer" + (" (asked %s)" % human_delta(asked) if asked else "")
    kind = answer.get("kind")
    if kind == "pause":
        until = parse_iso(str(answer.get("until") or ""))
        source = answer.get("source") or "the limit"
        return ("paused until %s (%s)" % (watch_clock(until), source)) if until else (
            "paused until the balance is topped up (%s)" % source if answer.get("balance") else "paused (%s)" % source)
    if kind == "continue-session":
        return "continue, not asked again in this session"
    return "continue: ask again after %g min or %g points" % (cfg["watch_ask_again_min"], cfg["watch_ask_again_step"])


def watch_settings_line(cfg):
    return ("watch %s, early %s, horizon %g h, low %g%% left, early share %g%% of the window after %g h of samples, "
            "ask again after %g min or %g points." % (
                cfg["watch"], cfg["watch_early"], cfg["watch_horizon_h"], cfg["watch_low"],
                cfg["watch_early_share"], cfg["watch_early_min_data_h"],
                cfg["watch_ask_again_min"], cfg["watch_ask_again_step"]))


def watch_object(l):
    """One limit as JSON: datetimes as ISO strings, the projection as a percentage of the limit."""
    return {"key": l["key"], "kind": l["kind"], "name": l["name"], "daily": bool(l.get("daily")),
            "used_percent": round(l["used"], 1) if l.get("used") is not None else None,
            "used_text": l.get("used_text"), "projected_percent_at_reset":
                round(l["projected"], 1) if l.get("projected") is not None else None,
            "rate_per_minute": l.get("rate"), "basis": l.get("basis"),
            "exhausted_at": iso(l.get("exhaust_at")), "resets_at": iso(l.get("reset")),
            "risk": bool(l.get("risk")), "early": bool(l.get("early")),
            "conservative_risk": bool(l.get("conservative_risk")),
            "levels": [{"basis": b, "exhausted_at": iso(e)} for _, b, e in l.get("levels") or []]}


def watch_show(as_json=False):
    """`orch watch`: every current limit with its projection, the risks, this session's answer and the thresholds."""
    cfg = watch_settings()
    limits = watch_limits(settings=cfg)
    risks = watch_risk_list(limits)
    sid = session_id()
    state = watch_state()
    entry = state["sessions"].get(sid or "-") if isinstance(state["sessions"].get(sid or "-"), dict) else {}
    answer = entry.get("answer") if isinstance(entry.get("answer"), dict) else None
    if as_json:
        print(json.dumps({"session": sid, "settings": dict(cfg), "limits": [watch_object(l) for l in limits],
                          "risks": [l["key"] for l in risks], "answer": answer if isinstance(answer, dict) else None},
                         indent=2, ensure_ascii=False))
        return 0
    print("The orchestrator's own limits%s:" % (" — session %s" % sid if sid else ""))
    if not limits:
        print("  No figures to watch: no current Claude subscription numbers%s." % (
              " and no lead spend or balance" if os.environ.get("ORCH_LEAD") else ""))
    for l in limits:
        print("  " + watch_limit_line(l))
    print("At risk now: " + (", ".join("the " + l["name"] for l in risks) + "." if risks else "nothing."))
    print("This session: " + watch_answer_line(answer, entry, cfg))
    print("Settings: " + watch_settings_line(cfg))
    if cfg["watch"] != "on":
        print("The watcher is off: hooks do not ask (profile claude: --opt watch=on).")
    return 0


@locked("home")
def watch_answer(kind):
    """Record this session's answer: pause until the reset, continue (ask again later), or stop asking here."""
    sid = session_id()
    if not sid:
        raise SystemExit("orch: no session id (CLAUDE_CODE_SESSION_ID) — run this in the session that was asked")
    cfg = watch_settings()
    if cfg["watch"] != "on":
        raise SystemExit("orch: the limit watch is off (profile claude: --opt watch=on)")
    state = watch_state()
    entry = state["sessions"].get(sid) if isinstance(state["sessions"].get(sid), dict) else {}
    risks = watch_risks(settings=cfg)
    t = now()
    limits = [{"key": r["key"], "kind": r["kind"], "tie": r["tie"], "until": iso(r.get("reset")),
               "used": round(r["used"], 1)} for r in risks]
    if kind == "continue-session":
        answer = {"kind": kind, "at": iso(t)}
    elif kind == "continue":
        answer = {"kind": kind, "at": iso(t), "limits": limits}
    else:
        target = watch_pause_target(risks)
        source = target or (risks[0] if risks else None)
        answer = {"kind": "pause", "at": iso(t), "until": iso(target["reset"]) if target else None,
                  "source": (source or {}).get("name") or "the limit", "limits": limits,
                  "balance": bool(source and source.get("kind") == "balance")}
    entry["answer"] = answer
    entry["asked"] = None
    entry["at"] = iso(t)
    watch_save(state, sid, entry)
    if kind == "pause":
        until = parse_iso(str(answer.get("until") or ""))
        duration = watch_clock(until) if until else "the balance is topped up" if answer.get("balance") else "you continue"
        print("Paused this session until %s (%s)." % (duration, answer["source"]))
    elif kind == "continue-session":
        print("Continue: this session will not be asked again.")
    else:
        print("Continue: ask again after %g minutes or %g points." % (
            cfg["watch_ask_again_min"], cfg["watch_ask_again_step"]))
    if not risks:
        print("No limit is at risk now; the answer is recorded.")
    return 0


def cmd_watch(a):
    """orch watch [--json] | orch watch answer pause|continue|continue-session."""
    if a.action == "answer":
        if not a.answer:
            raise SystemExit("orch: orch watch answer pause|continue|continue-session")
        return watch_answer(a.answer)
    return watch_show(a.json)


