# ───────────────────────── Codex subscription limits (read from its session logs) ─────────────────────────
#
# Codex writes session logs to $CODEX_HOME/sessions/YYYY/MM/DD/rollout-*.jsonl; a token_count event carries
# `rate_limits` (5-hour and weekly windows by window_minutes). The format is undocumented — parse defensively:
# anything unexpected means "no data", never an error. `orch statusline` caches the newest windows per account in
# ~/.lanewise/codex_usage.json, keyed by the effective CODEX_HOME (so a profile with --home has its own entry);
# `orch run codex` refreshes right after finishing. An old figure is asked of Codex itself (15-codex-limits-query.py).
# A window whose reset has passed counts as absent.

CODEX_USAGE_FILE = ORCH_HOME / "codex_usage.json"
CODEX_TAIL_BYTES = 256 * 1024
CODEX_MODEL_BYTES = (2 * 1024 * 1024, 16 * 1024 * 1024)   # how far back the model of a long session is looked for
CODEX_REFRESH_SECONDS = 60
CODEX_WINDOWS = ((300, "five_hour"), (10080, "seven_day"))
CODEX_RESET_DROP = 5            # points the week falls by before its own reset: an early limit reset
CODEX_RESET_KEEP = 86400        # seconds a reset stays in the entry, is shown and is announced
CODEX_RESET_TOLD_CAP = 30       # sessions whose told reset is remembered (like `announced`)
CODEX_DAILY_GRACE_H = 3         # hours after an expected daily reset it is still awaited and ends the week
CODEX_DAILY_SEEN_H = 6          # hours before an expected daily reset a fall in week_history shows the reset
CODEX_WEEK_SURPLUS_H = 24       # hours before the week's end week_surplus can make Codex SURPLUS
CODEX_UNSTARTED_SLACK = 90      # seconds the reset of a 5-hour window not begun may lie off the measurement + 5 hours


def codex_home(where=None, prof=None):
    """Effective CODEX_HOME: the profile's --home (account) or the environment / the default ~/.codex.
    A resolved `prof` (the run's own profile) is used when given, so `--profile` is honoured."""
    home = os.environ.get("CODEX_HOME")
    try:
        p = prof if prof is not None else resolve_profile("codex", where or project_dir())
        if p.name != "off" and p.data.get("home"):
            home = local_path(str(p.data["home"]))
    except ProfileError:
        pass
    return str(Path(home).expanduser()) if home else str(Path.home() / ".codex")


def codex_rollouts(home, days=3, per_day=3):
    """Newest rollout files: the latest date directories first, a bounded few only."""
    sessions = Path(home) / "sessions"
    if not sessions.is_dir():
        return []
    day_dirs = []
    for y in sessions.iterdir():
        if not y.is_dir() or not y.name.isdigit():
            continue
        for m in y.iterdir():
            if not m.is_dir() or not m.name.isdigit():
                continue
            for d in m.iterdir():
                if d.is_dir() and d.name.isdigit():
                    day_dirs.append(d)
    day_dirs.sort(key=lambda d: (d.parent.parent.name, d.parent.name, d.name), reverse=True)
    out = []
    for d in day_dirs[:days]:
        try:
            found = sorted(d.glob("rollout-*.jsonl"), key=lambda f: f.stat().st_mtime, reverse=True)
        except OSError:
            continue
        out.extend(found[:per_day])
    return out


def tail_lines(path, max_bytes):
    """The last `max_bytes` of a file, as lines, with the first partial line dropped."""
    try:
        size = path.stat().st_size
        start = max(0, size - max_bytes)
        with path.open("rb") as f:
            f.seek(start)
            data = f.read()
    except OSError:
        return []
    if start > 0:
        nl = data.find(b"\n")
        if nl != -1:
            data = data[nl + 1:]
    return data.decode("utf-8", "replace").splitlines()


def codex_event_limits(line):
    """(measured, {window_minutes: {used, resets_at}}, plan_type) of one rollout line, or None."""
    try:
        ev = json.loads(line)
    except ValueError:
        return None
    if not isinstance(ev, dict) or ev.get("type") != "event_msg":
        return None
    measured = parse_iso(str(ev.get("timestamp") or "").replace("Z", "+00:00"))
    payload = ev.get("payload")
    if not isinstance(payload, dict) or payload.get("type") != "token_count":
        return None
    rl = payload.get("rate_limits")
    if not isinstance(rl, dict) or measured is None:
        return None
    windows = {}
    for name in ("primary", "secondary"):
        w = rl.get(name)
        if not isinstance(w, dict):
            continue
        wm = w.get("window_minutes")
        used = w.get("used_percent")
        if used is None:
            used = w.get("used")
        resets = epoch_iso(w.get("resets_at"))
        if not isinstance(wm, (int, float)) or not isinstance(used, (int, float)) or resets is None:
            continue
        windows[int(wm)] = {"used": float(used), "resets_at": resets}
    if not windows:
        return None
    return measured, windows, rl.get("plan_type")


def codex_work_model(model):
    """The model id, or None for no model or for Codex's internal auto-review step (`codex-auto-review`), which
    runs between the operator's own turns and is not the model they work with."""
    m = str(model).strip() if model else ""
    return None if not m or "auto-review" in m.lower() else m


def codex_event_model(line):
    """The model of a `turn_context` event (the last turn), or None; the internal auto-review model is ignored,
    so the last real model of the tail stays."""
    try:
        ev = json.loads(line)
    except ValueError:
        return None
    if not isinstance(ev, dict) or ev.get("type") != "turn_context":
        return None
    payload = ev.get("payload")
    if not isinstance(payload, dict):
        return None
    return codex_work_model(payload.get("model"))


def codex_model_further_back(path):
    """The last turn's model of a rollout whose tail no longer holds its turn_context (Codex writes one per turn, and a
    long turn fills megabytes after it), or None when it is out of reach too."""
    for size in CODEX_MODEL_BYTES:
        for line in reversed(tail_lines(path, size)):
            model = codex_event_model(line) if '"turn_context"' in line else None
            if model:
                return model
    return None


def scan_codex_limits(home):
    """The newest windows seen in the newest rollout tails, plus the last turn's model; or None when nothing is
    readable. The model comes from the same file that gave the limits; only the tail of each file is read, and more of
    that one file when its tail names no model: the last known model may be another session's."""
    try:
        best = None
        model = None
        for f in codex_rollouts(home):
            file_model = None
            for line in tail_lines(f, CODEX_TAIL_BYTES):
                m = codex_event_model(line)
                if m:
                    file_model = m
                ev = codex_event_limits(line)
                if ev and (best is None or ev[0] > best[0]):
                    best = (ev[0], ev[1], ev[2], f)
            if best is not None and best[3] == f:
                model = file_model
        if best is None:
            return None
        return best[0], best[1], best[2], model or codex_model_further_back(best[3])
    except OSError:
        return None


def codex_windows(measured, windows, plan_type, asked=False):
    """Cache entry {five_hour: {…}, seven_day: {…}, plan_type} with each window's own measurement time. `asked`: the
    figures are Codex's answer to a question, not a run's log; the windows say so (codex_unstarted)."""
    out = {}
    for wm, name in CODEX_WINDOWS:
        w = windows.get(wm)
        if w and parse_iso(w["resets_at"]) > now():
            out[name] = {"used": w["used"], "resets_at": w["resets_at"], "measured": iso(measured)}
            if asked:
                out[name]["asked"] = True
    if plan_type:
        out["plan_type"] = str(plan_type)
    return out


def read_codex_cache(home):
    """(whole cache, this account's entry)."""
    snap = read_json(CODEX_USAGE_FILE, {}, recover_corrupt=True)
    if not isinstance(snap, dict):
        snap = {}
    return snap, snap.get(home) if isinstance(snap.get(home), dict) else {}


def codex_scanned_recently(snap, home, entry):
    """True within the throttle of the last finished scan, or of a scan that was started: a scan that finds nothing
    updates no entry, and a run killed mid-scan none at all."""
    started = snap.get("scanning") if isinstance(snap.get("scanning"), dict) else {}
    t = now()
    for stamp in (entry.get("updated"), started.get(home)):
        when = parse_iso(stamp) if isinstance(stamp, str) else None
        if when and (t - when).total_seconds() < CODEX_REFRESH_SECONDS:
            return True
    return False


def refresh_codex(where=None, force=False, prof=None):
    """Update the cached Codex windows; one scan a minute per account (unless forced), by all sessions together, however
    the scan ends. The scan runs outside the lock. Returns the (possibly empty) entry. A busy lock raises StateError."""
    home = codex_home(where, prof)
    snap, entry = read_codex_cache(home)
    if not force and codex_scanned_recently(snap, home, entry):
        return entry
    if not (Path(home) / "sessions").is_dir():
        return entry                     # no rollouts at all: this check is the whole scan, nothing to throttle
    with state_lock(ORCH_HOME / ".state.lock"):
        snap, entry = read_codex_cache(home)
        if not force and codex_scanned_recently(snap, home, entry):
            return entry
        started = snap.get("scanning") if isinstance(snap.get("scanning"), dict) else {}
        started[home] = iso(now())
        snap["scanning"] = started
        write_json(CODEX_USAGE_FILE, snap)
    scanned = scan_codex_limits(home)
    if scanned is None:
        return entry
    return codex_store(home, *scanned)


def codex_entry_measured(entry):
    """When the newest window of a cache entry was measured, or None. A time in the future (a clock set back) is none."""
    times = [parse_iso(str(w.get("measured") or "")) for w in (entry.get(name) for _, name in CODEX_WINDOWS)
             if isinstance(w, dict)]
    return max([t for t in times if t and t <= now() + dt.timedelta(minutes=1)], default=None)


def codex_reset_of(entry, t=None):
    """The early limit reset recorded in a cached account entry while it is younger than 24 hours, else None."""
    reset = entry.get("reset") if isinstance(entry, dict) else None
    if not isinstance(reset, dict):
        return None
    at = parse_iso(str(reset.get("at") or ""))
    t = t or now()
    if at is None or at > t + dt.timedelta(minutes=1) or (t - at).total_seconds() >= CODEX_RESET_KEEP:
        return None
    return reset


def codex_told_key(session, home):
    """The `resets_told` key of a session on one Codex account: sessions of different accounts never share a key."""
    return "%s\n%s" % (canon_path(home), session or "-")


def codex_avail_home(key):
    """The Codex home (`codex_home`) of the account an availability key belongs to, or None when the key is not
    Codex's: `codex` is the built-in default profile, `codex@<profile>` that profile's, model keys included."""
    head = norm_key(key).split("/")[0]
    provider, _, name = head.partition("@")
    if provider != "codex":
        return None
    if not name:
        prof = Profile("codex", "default", {}, "built-in", False)
    else:
        data, err = load_profiles()
        if err:
            return None
        profiles = provider_section(data, "codex")[1]
        if name == "default" and not isinstance(profiles.get(name), dict):
            prof = Profile("codex", "default", {}, "built-in", False)
        else:
            d = profiles.get(name)
            if not isinstance(d, dict):
                return None
            prof = Profile("codex", name, d, "profiles", True)
    return codex_home(None, prof)


def codex_lift_exhausted(home, measured):
    """Remove the automatic exhausted availability entries of the Codex account at `home` that were set before
    `measured`; returns their keys. Never raises: a busy or unreadable file lifts nothing."""
    try:
        target = canon_path(home)
        with state_lock(ORCH_HOME / ".state.lock"):
            try:
                data = load_avail(strict=True)
            except StateError:
                return []
            entries = data.get("entries")
            if not isinstance(entries, dict):
                return []
            lifted = []
            for key in sorted(entries):
                row = entries.get(key)
                if not isinstance(row, dict) or row.get("status") != "exhausted" or row.get("source") != "auto":
                    continue
                set_at = parse_iso(str(row.get("set_at") or ""))
                if set_at is None or set_at >= measured:
                    continue
                key_home = codex_avail_home(key)
                if key_home is not None and canon_path(key_home) == target:
                    lifted.append(key)
            if lifted:
                for key in lifted:
                    del entries[key]
                write_json(AVAIL_FILE, data)
            return lifted
    except Exception:
        return []


def codex_record_lifted(home, reset, lifted):
    """Keep the keys the reset lifted in its stored record (when it is still the entry's reset). Returns the entry."""
    try:
        with state_lock(ORCH_HOME / ".state.lock"):
            snap, entry = read_codex_cache(home)
            current = entry.get("reset") if isinstance(entry, dict) else None
            if not isinstance(current, dict) or current.get("at") != reset.get("at"):
                return None
            current["lifted"] = lifted
            snap[home] = entry
            write_json(CODEX_USAGE_FILE, snap)
            return entry
    except Exception:
        return None


def codex_store(home, measured, windows, plan_type, model, asked=False):
    """Save a measurement of an account's windows, from its logs or, `asked`, from Codex itself
    (15-codex-limits-query.py). Whichever was measured later stays: the logs of a resting Codex are older than its
    answer. A week that fell CODEX_RESET_DROP points or more before its own reset time is kept as `reset` for 24 hours.
    Returns the entry."""
    detected = False
    with state_lock(ORCH_HOME / ".state.lock"):
        snap, entry = read_codex_cache(home)
        old_model = codex_work_model(entry.get("model"))      # an entry saved with the auto-review model: none
        old_week_history, old_week = entry.get("week_history"), entry.get("seven_day")
        old_reset = entry.get("reset")
        newest = codex_entry_measured(entry)
        latched = bool(newest and newest > measured)
        if latched:
            entry = {k: entry[k] for k in ("five_hour", "seven_day", "plan_type") if k in entry}
            measured = newest
        else:
            entry = codex_windows(measured, windows, plan_type, asked)
        before = parse_iso(str(old_week.get("measured") or "")) if isinstance(old_week, dict) else None
        if before and before < measured:      # a week that fell marks a free limit reset used (04-limit-promotions.py)
            promo_mark_used("codex", old_week, entry.get("seven_day"), measured)
        t = now()
        reset = old_reset
        new_week = entry.get("seven_day")
        if not latched and isinstance(old_week, dict) and isinstance(new_week, dict) and before and before < measured \
                and (newest is None or measured > newest):
            old_reset_at = parse_iso(str(old_week.get("resets_at") or ""))
            try:
                drop = float(old_week["used"]) - float(new_week["used"])
            except (KeyError, TypeError, ValueError):
                drop = -1
            if old_reset_at and old_reset_at > measured and drop >= CODEX_RESET_DROP:
                reset = {"at": iso(measured), "after": iso(before),
                         "from": old_week["used"], "to": new_week["used"]}
                detected = True
        current = codex_reset_of({"reset": reset}, t)
        if current is not None:
            entry["reset"] = current          # carried over while younger than 24 hours (a week-less reading too)
        else:
            detected = False
        if model:
            entry["model"] = model
        elif old_model:
            entry["model"] = old_model       # no turn_context within reach: keep the last seen model
        entry["week_history"] = week_history_update(old_week_history, entry.get("seven_day"), measured)
        entry["updated"] = iso(t)
        snap[home] = entry
        # drop accounts untouched for over a day (but keep the 💡 announcement state)
        announced = snap.get("announced")
        resets_told = snap.get("resets_told")
        started = snap.get("scanning") if isinstance(snap.get("scanning"), dict) else {}
        started = {k: v for k, v in started.items() if k != home and isinstance(v, str) and parse_iso(v)
                   and (t - parse_iso(v)).total_seconds() < 86400}
        asked = snap.get("asked") if isinstance(snap.get("asked"), dict) else {}      # when Codex was last asked
        asked = {k: v for k, v in asked.items() if isinstance(v, str) and parse_iso(v)
                 and (t - parse_iso(v)).total_seconds() < 86400}
        snap = {k: v for k, v in snap.items() if k not in ("scanning", "asked", "resets_told")
                and isinstance(v, dict) and (k == home or (
                    parse_iso(v.get("updated") or "") and (t - parse_iso(v["updated"])).total_seconds() < 86400))}
        if isinstance(announced, dict):
            snap["announced"] = announced
        if isinstance(resets_told, dict):
            snap["resets_told"] = resets_told
        if started:
            snap["scanning"] = started
        if asked:
            snap["asked"] = asked
        write_json(CODEX_USAGE_FILE, snap)
    if detected:
        try:
            five, week = entry.get("five_hour"), entry.get("seven_day")
            below = all(isinstance(w, dict) and isinstance(w.get("used"), (int, float))
                        and not isinstance(w.get("used"), bool) and float(w["used"]) < 90 for w in (five, week))
            if below:
                lifted = codex_lift_exhausted(home, measured)
                if lifted:
                    updated = codex_record_lifted(home, entry["reset"], lifted)
                    if updated is not None:
                        entry = updated
        except Exception:
            pass                             # lifting never costs the measurement that was just saved
    return entry


def codex_reserve(where=None):
    """reserve / week_reserve / week_surplus (%) from the codex profile, else 10/10/20; None when Codex is off for the
    project. `off` (or no/false) turns week_surplus off (0)."""
    out = {"reserve": 10, "week_reserve": 10, "week_surplus": 20}
    try:
        prof = resolve_profile("codex", where or project_dir())
    except ProfileError as ex:
        if str(PROFILES_FILE) in str(ex):
            warn_state(PROFILES_FILE, str(ex))
        return out
    if prof.name == "off":
        return None
    if prof.explicit and prof.data.get("key"):
        return None          # API-billed: no subscription limits to show
    for k in out:
        v = str(prof.data.get(k, out[k])).lower()
        out[k] = 0 if v in ("off", "no", "false") else int(v) if v.isdigit() else out[k]
    return out


# ───────────── the week's end: a daily reset the operator recorded (orch promo daily codex) ─────────────

def codex_daily_moment(day, hhmm):
    """The local wall-clock moment at `hhmm` ('HH:MM') on local date `day`. Built naive and localized by astimezone(),
    so the wall-clock time stays right on days with a clock change."""
    hh, mm = promo_daily_clock(hhmm).split(":")
    return dt.datetime.combine(day, dt.time(int(hh), int(mm))).astimezone()


def codex_daily_week_end(record, history, measured, t, reset):
    """(end, kind, missed) of the week for a stored daily reset record, else None. A small pure function of the record,
    week_history, the latest measurement time, now and the natural reset: the week ends at the natural reset, or at the
    next expected daily moment when that comes first and lies before the record's `until` (kind 'daily'). Around the
    last expected moment P after the record was `added`: seen (a fall in week_history at a sample at or after P - 6 h,
    or the week under CODEX_RESET_DROP at P) means the end is the next daily moment; not seen and P less than 3 hours
    ago means still expected at P + 3 h; not seen, with a measurement taken 3 hours or more after P, means missed: the
    end is the natural reset and `missed` is True; not seen and nobody measured since P: the end is the next daily
    moment."""
    parsed = promo_daily_of(record)
    if parsed is None or reset is None:
        return None
    _, at, until, added = parsed
    if until <= t:
        return None

    def at_day(day):
        return codex_daily_moment(day, at)

    today = t.astimezone().date()
    P = None
    for back in range(0, 10):                  # the last expected moment after `added` and at or before `t`
        m = at_day(today - dt.timedelta(days=back))
        if added < m <= t:
            P = m
            break

    def next_moment(after):
        day = after.astimezone().date() + dt.timedelta(days=1)
        m = at_day(day)
        for _ in range(3):                     # a clock change never skips a day; stay defensive
            if m > t and m > added:
                break
            day += dt.timedelta(days=1)
            m = at_day(day)
        return m

    def daily_or_natural(candidate):
        return (candidate, "daily", False) if candidate < reset and candidate < until else (reset, "natural", False)

    if P is None:                              # the record is new: no daily reset was due yet
        day = today
        moment = at_day(day)
        while moment <= t or moment <= added:
            day += dt.timedelta(days=1)
            moment = at_day(day)
        return daily_or_natural(moment)

    rows = []
    for h in history or []:
        if not (isinstance(h, list) and len(h) == 3):
            continue
        ts = parse_iso(str(h[0]))
        try:
            u = float(h[1])
        except (TypeError, ValueError):
            continue
        if ts:
            rows.append((ts, u))
    rows.sort(key=lambda r: r[0])
    fell = any(prev - u >= CODEX_RESET_DROP and ts >= P - dt.timedelta(hours=CODEX_DAILY_SEEN_H)
               for (_, prev), (ts, u) in zip(rows, rows[1:]))
    at_p = [u for ts, u in rows if ts <= P]
    under = bool(at_p) and at_p[-1] < CODEX_RESET_DROP
    if fell or under:
        return daily_or_natural(next_moment(P))
    if (t - P).total_seconds() < CODEX_DAILY_GRACE_H * 3600:
        return daily_or_natural(P + dt.timedelta(hours=CODEX_DAILY_GRACE_H))
    if measured is not None and (measured - P).total_seconds() >= CODEX_DAILY_GRACE_H * 3600:
        return reset, "natural", True
    return daily_or_natural(next_moment(P))


def codex_week_state(entry, reset, daily=None, t=None):
    """(end, kind, missed) of the week from the codex cache entry and the stored daily record; `daily` (or None for no
    record) and `t` may be given for a pure call."""
    if reset is None:
        return None, "natural", False
    if daily is None:
        daily = promo_daily("codex")
    if not daily or not isinstance(entry, dict):
        return reset, "natural", False
    t = t or now()
    state = codex_daily_week_end(daily, entry.get("week_history"), codex_entry_measured(entry), t, reset)
    return state if state else (reset, "natural", False)


def codex_week_end(entry, reset):
    """(end, kind) of the Codex week, the one rule of every view: the natural reset, or the next expected daily reset
    when that comes first and lies before the daily record's `until` ('daily')."""
    end, kind, _ = codex_week_state(entry, reset)
    return end, kind


def codex_week_surplus(cfg, used, end, measured, rate, t=None):
    """Share (%) of the Codex week that would be left beyond the week reserve at its end at the current pace, when the
    week ends within 24 hours, the measurement is fresh, there is a pace and week_surplus is on and met; else None."""
    threshold = cfg.get("week_surplus", 0)
    t = t or now()
    if threshold <= 0 or rate is None or measured is None or end is None or is_stale(measured):
        return None
    left = (end - t).total_seconds()
    if not 0 < left <= CODEX_WEEK_SURPLUS_H * 3600:
        return None
    projected = max(used, projected_at_reset(used, end, rate, measured, "codex"))
    spare = 100 - week_reserve(cfg["week_reserve"], end, measured) - projected
    return spare if spare >= threshold else None


def codex_window(entry, name):
    """(used %, reset time, measured time) while the window is current; None once it has reset or has no data."""
    w = entry.get(name) if isinstance(entry.get(name), dict) else {}
    if w.get("used") is None:
        return None
    reset = parse_iso(w.get("resets_at") or "")
    if reset and reset <= now():
        return None
    return float(w["used"]), reset, parse_iso(w.get("measured") or "")


def codex_unstarted(entry):
    """True when no request has begun the 5-hour window of a cache entry: asked for its limits, Codex reports it as 0%
    with a reset 5 hours from that moment, which moves with every question and is no reset time. The same figures from
    a run's log are a window that run has just begun."""
    five = codex_window(entry, "five_hour")
    if not five or five[0] != 0 or five[1] is None or five[2] is None or not entry["five_hour"].get("asked"):
        return False
    return abs((five[1] - five[2]).total_seconds() - 5 * 3600) <= CODEX_UNSTARTED_SLACK


def codex_projected(used, reset, measured, window_minutes):
    """Projected used % at the reset, from the window average; None when it cannot be computed or when fewer
    than PROJECTION_MIN_ELAPSED minutes of the window have passed at the measurement (too early to tell). With a usage
    factor window in it, the share so far is the work behind it and the time ahead counts at its factor."""
    if reset is None or measured is None:
        return None
    start = reset - dt.timedelta(minutes=window_minutes)
    elapsed = (measured - start).total_seconds() / 60.0
    if elapsed < PROJECTION_MIN_ELAPSED:
        return None
    if any(lo < reset and hi > start for lo, hi, _ in promo_windows("codex")):
        rate = promo_work(used, start, measured, "codex") / elapsed
        return projected_at_reset(used, reset, rate, measured, "codex")
    return used * window_minutes / elapsed


def codex_projections(entry):
    """{window: share at its reset} from the Codex budget's own estimates (codex_projected for the 5-hour window,
    week_rate for the week), never below the used share. A window without one is absent: too little data, no rate,
    no measurement time or a 5-hour window not begun. A stale measurement still gives its projection, the one the mode
    is decided on; the line carries its age."""
    out = {}
    for name, hours in (("five_hour", 5), ("seven_day", 7)):
        w = codex_window(entry, name)
        if not w:
            continue
        used, reset, m = w
        if m is None:
            continue
        if hours == 5:
            proj = None if codex_unstarted(entry) else codex_projected(used, reset, m, 300)
        else:
            rate, _ = week_rate(entry.get("week_history"), used, reset, m, provider="codex")
            end, _ = codex_week_end(entry, reset)
            proj = projected_at_reset(used, end, rate, m, "codex") if rate is not None and end is not None else None
        if proj is not None:
            out[name] = max(used, proj)
    return out


def codex_state(where=None):
    """(cfg, home, entry) of the Codex budget for a directory; (None, None, None) when Codex is off."""
    cfg = codex_reserve(where)
    if cfg is None:
        return None, None, None
    home = codex_home(where)
    snap = read_json(CODEX_USAGE_FILE, {}, recover_corrupt=True)
    entry = snap.get(home) if isinstance(snap, dict) else None
    if not isinstance(entry, dict):
        entry = None
    return cfg, home, entry


def codex_budget(where=None):
    """(mode, text): codex_block with its block as unwrapped terminal text, or None without one."""
    mode, block = codex_block(where)
    return mode, status_text([block], width=None) if block else None


def codex_reset_row(block, reset):
    """The reset rows of the Codex block: what the week went back from and to and when it was seen, then the keys
    whose automatic "exhausted" block it lifted. Never in the compact status line."""
    at = parse_iso(str(reset.get("at") or ""))
    if at is None:
        return
    try:
        was, now_used = float(reset.get("from")), float(reset.get("to"))
    except (TypeError, ValueError):
        return
    local_at = at.astimezone()
    value = "the week went back from %d%% to %d%%, seen %s" % (pct(was), pct(now_used), watch_clock(at))
    after = parse_iso(str(reset.get("after") or ""))
    if after is not None:
        local_after = after.astimezone()
        start, end = ((local_after.strftime("%H:%M"), local_at.strftime("%H:%M"))
                      if local_after.date() == local_at.date() else (watch_clock(local_after), watch_clock(local_at)))
        value += " (between %s and %s)" % (start, end)
    status_row(block, "reset", value,
               phone="limits reset: week %d%% → %d%%, seen %s" % (pct(was), pct(now_used), local_at.strftime("%H:%M")))
    lifted = reset.get("lifted")
    if isinstance(lifted, list) and lifted:
        status_row(block, "lifted", 'the recorded "exhausted" of codex: %s' % ", ".join(str(k) for k in lifted))


def codex_block(where=None):
    """(mode, status block) of the Codex subscription: TIGHT when a window's used share or its projection reaches its
    reserve (a weekly projection counts only after 24 h). No current data → no block and no mode."""
    try:
        refresh_codex(where)     # at most once a minute; routing must not depend on a status line being configured
    except Exception:
        pass
    cfg, _, entry = codex_state(where)
    if cfg is None or not entry:
        return "unknown", None
    five = codex_window(entry, "five_hour")
    week = codex_window(entry, "seven_day")
    if not five and not week:
        return "unknown", None
    tight = False
    measured = oldest_measured([w[2] for w in (five, week) if w])   # the older of the windows shown
    model = codex_work_model(entry.get("model"))
    block = status_block("Codex subscription", short="Codex", tag=display_name(model) if model else None)
    projections = codex_projections(entry)
    week_info = None
    daily = promo_daily("codex")
    daily_hm = promo_daily_of(daily)[1] if daily else None

    def row(label, short_label, used, reset, projection, countdown, note=None):
        when = status_when(reset) if reset else None
        if projection is not None and when:
            value = "%d%% now, ≈%d%% by %s" % (pct(used), pct(projection), when)
            short = "%s: %d%% → ≈%d%% by %s" % (short_label, pct(used), pct(projection), when)
        else:
            value = "%d%% used%s" % (pct(used), ", resets " + when if when else "")
            short = "%s: %d%%%s" % (short_label, pct(used), ", resets " + when if when else "")
        if countdown and when:
            value += " (%s)" % human_delta(reset)
        status_row(block, label, value, note=note, keep_note=bool(note), phone=short)

    if five:
        used, reset, m = five
        cap = 100 - cfg["reserve"]
        proj = codex_projected(used, reset, m, 300)
        if used >= cap or (proj is not None and proj >= cap):
            tight = True
        if codex_unstarted(entry):
            status_row(block, "5-hour window", "0% used, not started: 5 hours from the first request",
                       phone="5h window: not started")
        else:
            row("5-hour window", "5h window", used, reset, projections.get("five_hour"), True)
    if week:
        used, reset, m = week
        end, kind = codex_week_end(entry, reset)
        cap = 100 - week_reserve(cfg["week_reserve"], end, m)
        rate, _ = week_rate(entry.get("week_history"), used, reset, m, provider="codex")
        weekly = max(used, projected_at_reset(used, end, rate, m, "codex")) if rate is not None and end else used
        elapsed = (m - (reset - dt.timedelta(minutes=10080))).total_seconds() if m and reset else 0
        if used >= cap or (elapsed >= 86400 and weekly >= cap):
            tight = True
        note = None
        if kind == "daily" and end and daily_hm:
            until = promo_daily_of(daily)[2].astimezone()
            note = "a reset is expected daily about %s, until %s %d" % (daily_hm, until.strftime("%b"), until.day)
        row("week", "Week", used, end, projections.get("seven_day"), False, note=note)
        week_info = {"used": used, "end": end, "measured": m, "rate": rate}
    reset = codex_reset_of(entry)
    if reset:
        codex_reset_row(block, reset)
    if daily and daily_hm:
        _, _, missed = codex_week_state(entry, week[1] if week else None)
        if missed:
            status_row(block, "reset", "expected daily about %s, not seen this time" % daily_hm)
    if is_stale(measured):     # an old measurement says how old and what refreshes it (nothing is fetched)
        age = ("%s, %s" % (watch_clock(measured), human_delta(measured)) if isinstance(measured, dt.datetime)
               else "at an unknown time")
        status_row(block, "measured", age, note="stale: the next Codex run refreshes it", keep_note=True, phone=[],
                   phone_note="measured " + measured_text(measured))
    else:
        status_row(block, "measured", measured.astimezone().strftime("%H:%M"), detail=True, phone=False)
    block["verdict"] = "OK"
    if tight:
        full = status_used_up(five, week)
        status_tight(block, exhausted=bool(full))
        if full:
            status_row(block, "why", full[0], phone=full[1])
        status_advice(block, "treat Codex as low; offload to other providers", phone="treat Codex as low")
        return "tight", block
    if week_info:
        spare = codex_week_surplus(cfg, week_info["used"], week_info["end"], week_info["measured"],
                                   week_info["rate"])
        if spare is not None:
            block["verdict"] = "SURPLUS"
            when = status_when(week_info["end"]) or "the reset"
            status_advice(block,
                          "until %s give Codex the work that waits for it, reviews first: ≈%d%% of the week "
                          "would expire" % (when, pct(spare)),
                          phone="give Codex the work that waits for it: ≈%d%% of the week would expire" % pct(spare))
            return "surplus", block
    return "normal", block


def codex_short_mode(cfg, entry, week_shown=False, where=None):
    """The compact Codex mode text: 'tight: week' while the week's projection stands beside the window (week_shown),
    else 'tight: week N% projected'; 'tight: week over reserve', 'tight: 5h', 'surplus: Codex first' ('surplus' where a
    key profile's `prefer for` holds), or None. Mirrors codex_budget: a weekly cap is checked first, then the
    five-hour window, then the week's surplus."""
    five = codex_window(entry, "five_hour")
    week = codex_window(entry, "seven_day")
    week_info = None
    if week:
        used, reset, m = week
        end, _ = codex_week_end(entry, reset)
        cap = 100 - week_reserve(cfg["week_reserve"], end, m)
        if used >= cap:
            return "tight: week over reserve"
        rate, _ = week_rate(entry.get("week_history"), used, reset, m, provider="codex")
        weekly = max(used, projected_at_reset(used, end, rate, m, "codex")) if rate is not None and end else used
        elapsed = (m - (reset - dt.timedelta(minutes=10080))).total_seconds() if m and reset else 0
        if elapsed >= 86400 and rate is not None and weekly >= cap:
            return "tight: week" if week_shown else "tight: week %d%% projected" % pct(weekly)
        week_info = (used, end, m, rate)
    if five:
        used, reset, m = five
        cap = 100 - cfg["reserve"]
        proj = codex_projected(used, reset, m, 300)
        if used >= cap or (proj is not None and proj >= cap):
            return "tight: 5h"
    if week_info and codex_week_surplus(cfg, *week_info) is not None:
        return "surplus" if preferred_api_profiles(where) else "surplus: Codex first"
    return None


def codex_status_part(where=None):
    """Compact Codex limits part of the second status line ('GPT-6.1 Terra · 5h 81% → ≈90% by 18:28 · week 95%'),
    built by the same provider_line helper as Claude; or None with no data."""
    cfg, _, entry = codex_state(where)
    if cfg is None or not entry:
        return None
    five = codex_window(entry, "five_hour")
    week = codex_window(entry, "seven_day")
    measured = oldest_measured([w[2] for w in (five, week) if w])     # the older of the windows shown
    projections = codex_projections(entry)
    m = codex_work_model(entry.get("model"))
    name = (display_name(m) if m else None) or m or "Codex"   # a known id → display name, an unknown id as-is, no model → Codex
    end = codex_week_end(entry, week[1])[0] if week and week[1] else (week[1] if week else None)
    return provider_line(
        name,
        (five[0], five[1]) if five else None,
        (week[0], end) if week else None,
        codex_short_mode(cfg, entry, week_shown="seven_day" in projections, where=where),
        measured,
        five_projection=projections.get("five_hour"),
        week_projection=projections.get("seven_day"),
        offers=promo_marks("codex"),
        five_unstarted=codex_unstarted(entry),
    )


@locked("home")
def codex_event(session, announce=True):
    """A hook event when this session's Codex budget mode changes (surplus / tight / normal) or a limit reset younger
    than 24 hours was not yet told to it; mode and reset together make one event. announce=False only records them."""
    mode, block = codex_block()
    if mode == "unknown":
        return None
    snap = read_json(CODEX_USAGE_FILE, {}, recover_corrupt=True)
    if not isinstance(snap, dict):
        snap = {}
    seen = snap.get("announced") if isinstance(snap.get("announced"), dict) else {}
    key = session or "-"
    home = codex_home()
    entry = snap.get(home) if isinstance(snap.get(home), dict) else {}
    reset = codex_reset_of(entry)
    reset_at = reset.get("at") if reset else None
    told = snap.get("resets_told") if isinstance(snap.get("resets_told"), dict) else {}
    told_key = codex_told_key(session, home)
    mode_changed = seen.get(key) != mode
    reset_new = bool(reset_at and told.get(told_key) != reset_at)
    if not mode_changed and not reset_new:
        return None
    t = now()
    told = {k: v for k, v in told.items() if isinstance(k, str) and isinstance(v, str) and parse_iso(v)
            and -60 <= (t - parse_iso(v)).total_seconds() < CODEX_RESET_KEEP}
    if mode_changed:
        seen.pop(key, None)
        seen[key] = mode
        snap["announced"] = dict(list(seen.items())[-30:])
    if reset_at:
        told.pop(told_key, None)
        told[told_key] = reset_at
    if told:
        snap["resets_told"] = dict(list(told.items())[-CODEX_RESET_TOLD_CAP:])
    else:
        snap.pop("resets_told", None)
    write_json(CODEX_USAGE_FILE, snap)
    return EventText([block], "💡 ") if announce else None


