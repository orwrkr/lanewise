# ───────────────────────── spend during a run and in the status (live cost, warnings, fallback, orch spend) ─────────────────────────

def live_usage(run_dir, provider, where=None, prof=None):
    """The executor's token usage so far during a run (headless adapters write usage_live.json; codex reads its
    rollout's token_count)."""
    if provider == "codex":
        return codex_live_usage(run_dir, where, prof)
    return read_json(Path(run_dir) / "usage_live.json", None)


def codex_live_usage(run_dir, where=None, prof=None):
    """Codex reports usage at the end of a turn: read token_count.info.total_token_usage from the run's rollout
    (thread_id). Best-effort — if the rollout is unreadable, codex gets no mid-run stop (pre/post checks remain)."""
    try:
        tid = (Path(run_dir) / "thread_id").read_text(encoding="utf-8").strip()
    except OSError:
        return None
    if not tid:
        return None
    sessions = Path(codex_home(where, prof)) / "sessions"
    if not sessions.is_dir():
        return None
    files = [p for p in sessions.rglob("rollout-*.jsonl") if tid in p.name]
    if not files:
        return None
    files.sort(key=lambda f: f.stat().st_mtime, reverse=True)
    usage = {"input_tokens": 0, "cached_input_tokens": 0, "output_tokens": 0}
    found = False
    for line in tail_lines(files[0], CODEX_TAIL_BYTES):
        try:
            ev = json.loads(line)
        except ValueError:
            continue
        if not isinstance(ev, dict) or ev.get("type") != "event_msg":
            continue
        payload = ev.get("payload")
        info = payload.get("info") if isinstance(payload, dict) else None
        u = info.get("total_token_usage") if isinstance(info, dict) else None
        if not isinstance(u, dict):
            continue
        try:
            inp = int(u.get("input_tokens") or 0)
            cache = int(u.get("cached_input_tokens") or 0)
            out = int(u.get("output_tokens") or 0)
        except (TypeError, ValueError):
            continue                                    # a malformed usage line must not crash the run
        found = True
        usage["input_tokens"] = max(inp - cache, 0)      # codex counts cache reads inside input
        usage["cached_input_tokens"] = cache
        usage["output_tokens"] = out
    return usage if found else None


def spend_high_share(scope, where, records):
    """The share of its spend limit (0.85) a scope has used, by orch's own counter as the run checks and the 💡 event
    count it (scope_spent: runs in progress included), once it is at the warning level (SPEND_WARN_PCT); else None."""
    limit = _limit_number(resolve_spend(load_spend_limits()[0], scope, where))
    if limit is None or limit <= 0:
        return None
    share = scope_spent(scope, where, records) / limit
    return share if share >= SPEND_WARN_PCT / 100.0 else None


def limit_text(limit):
    """'$10' for a whole limit, '$12.16' for one that is not: a limit must not misread when it is shown."""
    return "$%d" % round(limit) if abs(limit - round(limit)) < 0.005 else "$%.2f" % limit


def shown_api_scopes(where, cache=None, records=None):
    """([(profile, scope, spent, limit or None, account figure or '')], balance cache) of the API-billed scopes a
    directory shows in the status line and in `orch status`, in provider order; `spent` counts the runs in progress
    of every session (scope_spent). The built-in profile of a provider (DeepSeek's) is shown once it has a key, some
    spend or a cached balance: a provider nobody uses stays silent. Reads files only: no network."""
    active = active_profiles(where)
    if not any(sc for _, sc in active):
        return [], {}
    cache = balance_cache() if cache is None else cache
    if records is None:
        records, _ = spend_cache_update()
    config = load_spend_limits()[0]
    account = balance_fragments([sc for _, sc in active if sc], cache)
    secrets, out = None, []
    for prof, scope in active:
        if not scope:
            continue
        spent = scope_spent(scope, where, records, config=config)
        if not prof.explicit and scope not in account and spent <= 0:
            var = (BALANCE_PROVIDERS.get(prof.provider) or {}).get("key")
            secrets = load_secrets() if secrets is None else secrets
            if not (var and balance_secret(var, secrets)):
                continue
        out.append((prof, scope, spent, _limit_number(resolve_spend(config, scope, where)), account.get(scope, "")))
    return out, cache


CREDITS_SURPLUS_DAYS = 7      # without a Claude forecast: credits left over in the period's last week would expire
CREDITS_RESERVE_DEFAULT = 3   # USD of plan credits no run may spend (profile credits_reserve): requests still in flight
CREDITS_ASK_SHARE = 15        # % left under which orch asks for a fresh Console figure …
CREDITS_ASK_NEAR_H = 1        # … unless the last one is younger than this many hours
CREDITS_ASK_OLD_H = 6         # runs spending while the last Console figure is older than this: asked too
RUN_LIKELY_RUNS = 10          # a run's likely cost: the average of the model's last runs on the key …
RUN_LIKELY_DAYS = 30          # … within this many days
RUN_UNKNOWN_RESERVES = 2      # … and without one (nor a --max-usd) this many reserves (at least the default one)
PACE_RECENT_H = 2             # hours over which the actual pace of both expiring is measured


def credit_scopes(where):
    """The spend scopes active in a directory whose profile holds a Claude plan's API credits."""
    return [s for s in api_scopes(where) if scope_credits(s)[0] is not None]


def credits_reserve(scope):
    """USD of a plan-credit scope's credits no run may spend: the profile's credits_reserve, else
    CREDITS_RESERVE_DEFAULT, never more than the credits. It pays for the requests still in flight when the balance
    reaches zero, which the provider bills all the same (the Console then shows a negative balance)."""
    credits = scope_credits(scope)[0]
    provider, _, name = (scope or "").lower().partition("@")
    value = float(CREDITS_RESERVE_DEFAULT)
    try:
        data, err = load_profiles()
        d = provider_section(data, provider)[1].get(name) if not err else None
        raw = d.get("credits_reserve") if isinstance(d, dict) else None
        if raw not in (None, "") and not isinstance(raw, bool):
            v = float(raw)
            if 0 <= v < float("inf"):
                value = v
    except Exception:
        pass
    return min(value, credits) if credits else value


def _blocked_now(scope):
    """The entry of availability.json that blocks the scope now, or False. A plain read, without the home lock or pruning: the status
    line calls this on every update and must neither wait for a lock nor write."""
    try:
        entries = (read_json(AVAIL_FILE, {"entries": {}}) or {}).get("entries") or {}
        for k in key_chain(scope):
            e = entries.get(k)
            if isinstance(e, dict):
                until = parse_iso(e.get("until"))
                if until is None or until > now():
                    return e if e.get("status") not in ("low", "ok") else False
    except Exception:
        pass
    return False


def credits_forecast(scope, where, records=None, spent=None, past=True, own=None, strict=False):
    """The period of a plan-credit scope at the current pace: {limit, spent, left, end, pace (USD a day, counted from the
    first use in the period, not from its start), expire (USD left over at the end), reserve, live, runs, running,
    progress, state, cause, gone, tight_at, blocked, console, ask}. What the runs in progress of every session have
    spent so far counts as spent (scope_runs, each run once: `live` USD, `runs` of them, `running` alive, `progress`
    the runs themselves). State and cause:
      used — blocked (credits_block: the provider refuses, or the operator said so) · exhausted (nothing left) · reserve (only the reserve is left: no run
             starts, running ones stop); `gone` is the money's own part of it, exhausted or reserve, whatever blocks;
      tight — at this pace they come down to the reserve before the period ends;
      surplus — past (the Claude week is not expected TIGHT before they expire, so after its reset they have no use
             left) · beyond (TIGHT Claude stretches are expected before they expire, and can use `need` USD: in their
             hours the credits go at the burn of a Claude task instead of their own pace, and what would still be left
             over has no use) · week (without a Claude forecast, or without a burn to price the stretches: some would
             expire within the period's last week);
      keep — tight_at (a TIGHT Claude week is expected then, and could use what is left) · None.
    A surplus needs $1 beyond the reserve left over; `expire` is then what would be left unused. `tight_h`: the hours
    of TIGHT Claude expected before the end, `need`: what they could use (credits_tight_use). `ask`: why a fresh
    Console figure is wanted, or None.
    With a Console figure of this period, what is left is that figure less what orch's runs spent after it: each run
    recorded since, and each in progress, less what the figure already held of it (figure_held, kept with the figure).
    `spent`, when the caller has it, is the ledger's spend of the scope (runs in progress are added here); the records
    are still read, from the cache, for the first use. `past=False` skips the Claude forecast (a check during a run
    needs only what is left). `own`: (run id, cost so far) of a run checking itself (scope_runs). `strict`: for a check
    that decides a start, the runs in progress are read failing closed (LiveRunsError); one whose spend cannot be read
    is in `progress` as 'unknown', with no cost (the start counts it at its likely cost: live_pending)."""
    config = load_spend_limits()[0]
    credits = scope_credits(scope)[0]
    limit = _limit_number(resolve_spend(config, scope, where))
    limit = credits if limit is None else min(limit, credits)
    t = now()
    counter = counter_start(config, scope, where)
    start = counter or t
    period, end = credits_period(scope, where, config)
    reserve = credits_reserve(scope)
    # every run once: the ledger's records, the runs in progress it does not have yet, the caller's own cost
    records, progress, mine = scope_runs(scope, where, records, own, strict, config)
    if spent is None:
        spent = _spend_from(config, scope, where, records, counter)
    live = sum(r[4] for r in progress) + mine
    spent += live
    figure = balance_cache().get(scope)
    console = manual_balance(figure)
    if console and period <= console[1] <= t:           # the Console's figure of this period, less orch's runs since
        held = figure.get("held") if isinstance(figure.get("held"), dict) else {}

        def since(rid, cost):       # a run already going when the figure was read: less what the figure held of it
            had = held.get(rid)
            return max(cost - (had if isinstance(had, (int, float)) and not isinstance(had, bool) else 0.0), 0.0)

        after = sum(since(r.get("id"), float(r.get("cost") or 0))
                    for r, _ in _scope_records(config, scope, where, records, console[1]))
        after += sum(since(r[0], r[4]) for r in progress) + (since(own[0], mine) if mine else 0.0)
        left = min(max(console[0] - after, 0.0), limit)
        spent = max(credits - left, 0.0)
    else:
        console = None                                  # an entry of an earlier period says nothing about this one
        left = max(limit - spent, 0.0)
    # the pace counts from the first use in the period: credits are often first used mid-period and in bursts. That is
    # the earlier of the first spend record at or after the period's start and the Console figure's time (what was
    # spent before it is known, when is not); with neither, the period's start
    first = console[1] if console else None
    if counter is not None:
        recorded = first_spend_at(scope, where, start, records)
        if recorded is not None and (first is None or recorded < first):
            first = recorded
    first = max(first, start) if first is not None else start
    elapsed = max((t - first).total_seconds() / 86400.0, 1.0)     # a day at least: one burst has no pace of its own yet
    remaining = max((end - t).total_seconds() / 86400.0, 0.0)
    pace = spent / elapsed
    expire = max(left - pace * remaining, 0.0)
    blocked = _blocked_now(scope)
    gone = "exhausted" if left <= 0 else "reserve" if left <= reserve else None
    tight_at, cause, tight_h, need = None, None, None, None
    if blocked or gone:
        state, cause = "used", "blocked" if blocked else gone
    elif expire <= reserve:
        state = "tight"
    else:
        state = "keep"
        if expire - reserve >= 1:
            stretches, known = claude_tight_stretches(end, where) if past else ([], False)
            if known and stretches:
                tight_at = stretches[0][0]
                tight_h = sum((b - a).total_seconds() for a, b in stretches) / 3600.0
                use = credits_tight_use(pace)
                need = tight_h * use if use else None
            if known and not stretches:
                state, cause = "surplus", "past"
            elif need is not None:
                # in the TIGHT hours the credits go at a task's burn instead of their own pace, where that is more
                spare = expire - max(need - pace * tight_h / 24.0, 0.0)
                if spare - reserve >= 1:
                    state, cause, expire = "surplus", "beyond", spare
                else:
                    cause = "tight_at"
            elif remaining <= CREDITS_SURPLUS_DAYS:
                state, cause = "surplus", "week"
            elif known:
                cause = "tight_at"
    f = {"limit": limit, "spent": spent, "left": left, "end": end, "pace": pace, "expire": expire, "state": state,
         "cause": cause, "gone": gone, "tight_at": tight_at, "tight_h": tight_h, "need": need, "reserve": reserve,
         "live": live, "runs": sum(r[2] != "unknown" for r in progress),
         "running": sum(r[2] == "running" for r in progress),
         "progress": progress, "blocked": blocked, "console": console}
    f["ask"] = credits_ask(f, t)
    return f


TASK_BURN_KEPT_MAX_H = 24     # a kept burn of a task older than this does not price the TIGHT hours


def credits_tight_use(pace):
    """USD an hour the plan credits could take while Claude is TIGHT: the burn of one Claude task (task_burn, as
    week_point_value last kept it: a read) when kept within TASK_BURN_KEPT_MAX_H hours, else their own pace so far
    (USD a day / 24); None without either."""
    snap = read_json(USAGE_SNAPSHOT, {}, recover_corrupt=True)
    kept = snap.get("week_value") if isinstance(snap, dict) and isinstance(snap.get("week_value"), dict) else {}
    at = parse_iso(str(kept.get("at") or ""))
    if at is not None and (now() - at).total_seconds() <= TASK_BURN_KEPT_MAX_H * 3600:
        usd_task = task_burn(snap)[1]
        if usd_task:
            return usd_task
    return pace / 24.0 if pace > 0 else None


def credits_ask(f, t=None):
    """Why orch wants a fresh figure from the Console, which it cannot read itself, or None: under CREDITS_ASK_SHARE %
    left by its estimate (unless the last figure is under CREDITS_ASK_NEAR_H old), or runs spending while the last
    figure is older than CREDITS_ASK_OLD_H or there is none for this period. Not while the provider blocks them."""
    if f.get("blocked"):
        return None
    t = t or now()
    console = f.get("console")
    age = (t - console[1]).total_seconds() / 3600.0 if console else None
    if f["left"] < f["limit"] * CREDITS_ASK_SHARE / 100.0 and (age is None or age > CREDITS_ASK_NEAR_H):
        return "under %d%% left by orch's estimate" % CREDITS_ASK_SHARE
    if f.get("running") and (age is None or age > CREDITS_ASK_OLD_H):
        return "runs are spending and %s" % ("no Console figure of this period is known" if console is None else
                                             "the last Console figure was read %s" % human_delta(console[1]))
    return None


def credits_block(f):
    """(word, state, until) of a block on plan credits, `f["blocked"]` being its entry (_blocked_now): 'disabled' is the
    operator's own choice, which leaves the money there; an entry orch wrote is the provider's refusal. `until` is the
    entry's own end, None for a disabling that has none (it is cleared by hand), else the end of the period."""
    entry = f["blocked"] if isinstance(f.get("blocked"), dict) else {}
    until = parse_iso(str(entry.get("until") or ""))
    if entry.get("status") == "disabled":
        return "disabled", "disabled by the operator", until
    by_hand = entry.get("source") == "manual"
    return "blocked", "reported as used up by the operator" if by_hand else "blocked by the provider", until or f["end"]


def credits_day(until):
    """'until Jan 18', with the time instead of the date within 24 hours; 'until cleared' without an end."""
    if until is None:
        return "until cleared"
    until = until.astimezone()
    soon = dt.timedelta(0) <= until - now() < dt.timedelta(hours=24)
    return "until " + until.strftime("%H:%M" if soon else "%b %d")


CREDITS_USED_WORDS = {"blocked": "blocked", "exhausted": "exhausted", "reserve": "at the reserve"}


def credits_tag(f):
    """The short state of plan credits for the status line and Telegram."""
    until = f["end"].strftime("%b %d")
    ask = ", Console figure?" if f.get("ask") else ""
    if f["state"] == "used":
        cause = f.get("cause") or ("blocked" if f.get("blocked") else "exhausted")
        if cause == "blocked":
            word, _, ends = credits_block(f)
            return word + " " + credits_day(ends) + ask
        return CREDITS_USED_WORDS.get(cause, cause) + " until " + until + ask
    if f["state"] == "surplus":
        if f.get("cause") == "past":
            return "SURPLUS: no TIGHT Claude expected before %s, ≈$%.0f would expire%s" % (until, f["expire"], ask)
        if f.get("cause") == "beyond":
            return "SURPLUS: ≈$%.0f beyond what a TIGHT Claude can use would expire %s%s" % (f["expire"], until, ask)
        return "SURPLUS: ≈$%.0f would expire %s%s" % (f["expire"], until, ask)
    if f["state"] == "tight":
        return "TIGHT: run out before %s%s" % (until, ask)
    return "until " + until + ask


def cents_down(x):
    """Round down to the cent, as the provider's Console shows what is left (never more money than there is)."""
    import math
    return math.floor(x * 100 + 1e-9) / 100.0


def credits_shown_spent(f, spent):
    """What a plan-credit scope shows beside its limit, from its forecast `f`: with a Console figure that applies, the
    limit less what is left (rounded down as `orch status` prints it, so the two add up to the limit to the cent), as
    the Console reads; else orch's own counter, `spent`."""
    if f and f.get("console"):
        return max(f["limit"] - cents_down(f["left"]), 0.0)
    return spent


def credits_runs_text(f):
    """'2 runs, ≈$3.20 so far, counted above' of the runs in progress on the credits (one may have died unlogged)."""
    n = f.get("runs") or 0
    dead = n - (f.get("running") or 0)
    return "%d run%s, ≈$%.2f so far, counted above%s" % (
        n, "" if n == 1 else "s", f.get("live") or 0.0, " (%d of them stopped, not logged yet)" % dead if dead else "")


CREDITS_VERDICTS = {"used": "TIGHT", "tight": "TIGHT", "surplus": "SURPLUS", "keep": "OK"}    # used: (exhausted)


def credits_blocks(where):
    """'Claude plan credits' blocks, one per scope: what is left (none while exhausted or blocked: an estimate is no
    money then), until when, the runs in progress, the pace and the state the routing rule reads (SURPLUS → spend
    them; else only while Claude is TIGHT), and a request for the Console's figure when orch needs one."""
    out = []
    records = None
    scopes = credit_scopes(where)
    for scope in scopes:
        try:
            if records is None:
                records, _ = spend_cache_update()
            f = credits_forecast(scope, where, records)
        except Exception as e:            # one unreadable scope must not cost orch status or SessionStart the rest
            block = quietly(credits_plain_block, scope, where, records, e)
            if block:
                out.append(block)
            continue
        cause = f.get("cause")
        block = status_block("Claude plan credits", CREDITS_VERDICTS[f["state"]],
                             short="Plan credits", tag=scope_name(scope))
        end = f["end"].astimezone()     # a date, as the phone shows it: a period's end is days away
        until = "%s (%s)" % (end.strftime("%b %d %H:%M"), human_delta(end))
        note = scope_name(scope) if len(scopes) > 1 else None
        reserve = limit_text(f.get("reserve") or 0.0)
        if f["state"] == "used" and cause == "reserve":
            status_row(block, "left", "≈$%.2f of %s, all of it the %s reserve: no new run until %s" % (
                cents_down(f["left"]), limit_text(f["limit"]), reserve, until),
                phone="only the reserve, until %s" % end.strftime("%b %d"), phone_note=note)
        elif f["state"] == "used" and (cause != "blocked" or credits_block(f)[0] != "disabled"):
            ends = credits_block(f)[2].astimezone() if cause == "blocked" else end
            word = "blocked" if cause == "blocked" else "exhausted"
            status_row(block, "left", "none: %s until %s (%s)" % (word, ends.strftime("%b %d %H:%M"), human_delta(ends)),
                       phone="none: %s %s" % (word, credits_day(ends)), phone_note=note)
        else:
            left = "$%.2f of %s" % (cents_down(f["left"]), limit_text(f["limit"]))
            status_row(block, "left", "%s until %s" % (left, until),
                       phone="%s left, until %s" % (left, end.strftime("%b %d")), phone_note=note)
        if f.get("runs"):
            status_row(block, "running", credits_runs_text(f), phone="%d run%s, ≈$%.2f so far" % (
                f["runs"], "" if f["runs"] == 1 else "s", f.get("live") or 0.0))
        if f.get("console"):
            status_row(block, "console", "%s at %s; left is that less orch's runs since" % (
                money(f["console"][0], "USD"), manual_at_text(f["console"][1])), detail=True, phone=False)
        pace = "$%.2f/day" % f["pace"]
        if f["state"] == "used":
            word, state, ends = credits_block(f) if cause == "blocked" else (True, None, None)
            status_tight(block, exhausted=word)
            if word == "disabled":
                state += (" until %s (%s)" % (ends.astimezone().strftime("%b %d %H:%M"), human_delta(ends))
                          if ends else " until cleared") + ": orch quota show"
            elif state:
                state += " (orch quota show)"
            else:
                state = "at the reserve: no run starts on them, running ones stop" if cause == "reserve" else \
                    "used up by orch's estimate"
            status_row(block, "state", state, phone="disabled " + credits_day(ends) if word == "disabled" else
                       {"blocked": "blocked", "reserve": "at the reserve"}.get(cause, "used up"))
            status_advice(block, "Claude work goes to the subscription or other providers",
                          phone="use the subscription or other providers")
        elif f["state"] == "tight":
            status_row(block, "pace", pace + ": runs out before then", phone=pace + " → run out before then")
            status_advice(block, "only while Claude is TIGHT")
        elif f["state"] == "surplus":
            # beyond: what would be left over once the TIGHT stretches have had their share too
            expire = "≈$%.2f would expire%s" % (cents_down(f["expire"]), " beyond what a TIGHT Claude can use"
                                                 if cause == "beyond" else "")
            status_row(block, "pace", "%s: %s" % (pace, expire), phone="%s → %s" % (pace, expire))
            if cause == "past":
                status_row(block, "why", "no TIGHT Claude expected before %s: after the week's reset they have no use "
                                         "left" % end.strftime("%b %d"),
                           phone="no TIGHT Claude before %s" % end.strftime("%b %d"))
            elif cause == "beyond":
                status_row(block, "why", "the TIGHT Claude expected from %s (≈%d h of it before %s) can use ≈$%.2f "
                                         "of them; the rest has no use" % (
                                             status_when(f["tight_at"]), max(1, round(f["tight_h"])),
                                             end.strftime("%b %d"), f["need"]),
                           phone="a TIGHT Claude can use ≈$%.0f of them" % f["need"])
            status_advice(block, "give Claude work to orch run claude-sdk")
        else:
            over = "≈$%.2f would be left over" % cents_down(f["expire"])
            status_row(block, "pace", "%s: %s" % (pace, over), phone="%s → %s" % (pace, over))
            if cause == "tight_at" and f.get("tight_at"):
                status_advice(block, "keep them for the TIGHT Claude week expected from %s" % status_when(f["tight_at"]),
                              phone="keep for a TIGHT Claude week")
            else:
                surplus_from = f["end"] - dt.timedelta(days=CREDITS_SURPLUS_DAYS)
                status_advice(block, "keep them for a TIGHT Claude week%s" % (
                    " (SURPLUS from %s if it stays so)" % surplus_from.strftime("%b %d") if surplus_from > now() else ""),
                    phone="keep for a TIGHT Claude week")
        high = spend_high_share(scope, where, records) if f["state"] != "used" else None
        if high:    # the spend limit's 80% warning, as the API keys block gives it; the verdict stays the forecast's
            status_advice(block, "%s is at %.0f%% of its limit: orch spend" % (scope_name(scope), high * 100),
                          phone="%.0f%% of the limit spent" % (high * 100))
        if f.get("ask"):
            status_advice(block, "read the Console's figure and type it in: orch balance %s --set AMOUNT" % scope,
                          note=f["ask"], phone="Console figure? orch balance … --set")
        quietly(credits_detail_rows, block, scope, where, f, records)
        quietly(credits_fallback_rows, block, scope, where)
        block["items"].sort(key=lambda i: i["kind"] == "advice")      # the advice last, after the details
        out.append(block)
    return out


def credits_detail_rows(block, scope, where, f, records):
    """The spend against the period's credits (as the status line shows it), the reserve and a session budget, if the
    profile has one."""
    spent = credits_shown_spent(f, f["spent"])
    status_row(block, "spent", "$%.2f of %s (%s)%s" % (
        spent, limit_text(f["limit"]), counter_cover(load_spend_limits()[0], scope, where),
        ", from the Console's figure" if f.get("console") else ""), detail=True, phone=False)
    if f.get("reserve") is not None:
        status_row(block, "reserve", "%s: no run starts below it, running ones stop at it (profile credits_reserve)" %
                   limit_text(f["reserve"]), detail=True, phone=False)
    for prof, label in active_profiles(where):
        if label == scope and has_session_budget(prof):
            status_row(block, "session", session_budget_text(prof), detail=True, phone=False)


def credits_fallback_rows(block, scope, where):
    """While the credits' profile stands in for another (a fallback), say for which and why, and the configured
    profile's session budget, as the API keys block does for a key."""
    for prof, label in active_profiles(where):
        if label != scope or not prof.fallback_from:
            continue
        status_row(block, "fallback", "for %s (%s)" % (scope_name("%s@%s" % (prof.provider, prof.fallback_from)),
                                                       fallback_cause_words(prof.fallback_cause)),
                   phone="fallback for %s" % scope_name("%s@%s" % (prof.provider, prof.fallback_from)))
        configured = resolve_profile(prof.provider, where, follow=False)
        if has_session_budget(configured):
            status_row(block, scope_name(configured.label), "session: " + session_budget_text(configured),
                       phone=False)


def credits_plain_block(scope, where, records, error):
    """A plan-credit scope whose forecast failed: still shown, with orch's own figures and no verdict."""
    config = load_spend_limits()[0]
    credits = scope_credits(scope)[0]
    limit = _limit_number(resolve_spend(config, scope, where))
    limit = credits if limit is None else min(limit, credits)
    block = status_block("Claude plan credits", short="Plan credits", tag=scope_name(scope))
    spent = current_spend(scope, where, records) if records is not None else current_spend(scope, where)
    status_row(block, "spent", "$%.2f of %s (%s)" % (spent, limit_text(limit), counter_cover(config, scope, where)),
               phone="$%.2f of %s spent" % (spent, limit_text(limit)))
    status_row(block, "forecast", "unavailable (%s)" % (str(error) or type(error).__name__),
               phone="forecast unavailable")
    quietly(credits_fallback_rows, block, scope, where)
    return block


def parse_run_cap(text):
    """`orch run --max-usd`: a positive USD amount, or None when not given."""
    import math
    if text is None:
        return None
    try:
        v = float(str(text).lstrip("$"))
        if not math.isfinite(v) or v <= 0:
            raise ValueError
    except ValueError:
        raise SystemExit("orch: --max-usd takes a USD amount above 0, got %r" % text)
    return v


def run_likely_cost(scope, model=None):
    """(USD, basis) the next run on `scope` likely costs: the average of its last RUN_LIKELY_RUNS finished runs within
    RUN_LIKELY_DAYS days, of the model asked for when one is (matched in the logged model id: sonnet → claude-sonnet-…);
    None without one."""
    cutoff, want, costs = now() - dt.timedelta(days=RUN_LIKELY_DAYS), str(model or "").lower(), []
    for line in reversed(tail_lines(USAGE_FILE, 2 << 20)):
        try:
            rec = json.loads(line)
        except ValueError:
            continue
        if not isinstance(rec, dict) or rec.get("kind") != "run" or rec.get("label") != scope:
            continue
        ts, cost = parse_iso(str(rec.get("ts") or "")), rec.get("cost_usd")
        if ts is None or ts < cutoff or isinstance(cost, bool) or not isinstance(cost, (int, float)) or cost <= 0:
            continue
        if want and want not in str(rec.get("model") or "").lower():
            continue
        costs.append(float(cost))
        if len(costs) >= RUN_LIKELY_RUNS:
            break
    if not costs:
        return None
    return sum(costs) / len(costs), "the average of its last %d run%s%s" % (
        len(costs), "" if len(costs) == 1 else "s", " on %s" % model if model else "")


def run_likely(scope, model, cap, reserve):
    """(USD, basis) a run on plan credits likely costs: its cap (--max-usd), else the model's recent average on the key
    (run_likely_cost), else RUN_UNKNOWN_RESERVES times the reserve (at least the default reserve): a run with no
    history may cost anything, and the reserve must hold all the same."""
    if cap is not None:
        return cap, "its cap --max-usd"
    got = run_likely_cost(scope, model)
    if got:
        return got
    return (RUN_UNKNOWN_RESERVES * max(reserve or 0.0, CREDITS_RESERVE_DEFAULT),
            "no recent run%s to go by: %d× the reserve" % (" on %s" % model if model else "", RUN_UNKNOWN_RESERVES))


def live_pending(scope, progress, reserve):
    """(USD, runs) the runs in progress on `scope` (credits_forecast's `progress`) likely still spend: for each one
    running, or unknown (a start's check: its meta.json cannot be read), what it likely costs (run_likely: its cap,
    else its model's average) less what it has spent so far, never below 0."""
    memo, total, n = {}, 0.0, 0
    for _, entry, state, _, cost in progress:
        if state in ("running", "unknown"):
            cap = entry.get("cap")
            cap = float(cap) if isinstance(cap, (int, float)) and not isinstance(cap, bool) and cap > 0 else None
            key = (entry.get("model") or None, cap)
            if key not in memo:
                memo[key] = run_likely(scope, key[0], cap, reserve)[0]
            total += max(memo[key] - cost, 0.0)
            n += 1
    return total, n


def credits_start(scope, where, likely=None):
    """The refusal of a new run on plan credits, or None: they are used (exhausted, blocked or down to the reserve:
    exit 75, as for an exhausted balance), or the run's likely cost ((USD, basis): run_likely) does not fit above the
    reserve beside what the runs in progress of every session likely still spend (live_pending). The runs in progress
    are read failing closed: runs_live.json that cannot be read, or is corrupt (moved aside then), refuses the start.
    Only a refusal for credits with no money left for a run (`gone`) names the profile's fallback: resolution moves
    to it then (_profile_exhaustion), not for a run that does not fit, nor for every block."""
    try:
        f = credits_forecast(scope, where, past=False, strict=True)
    except LiveRunsError as ex:
        return ("CREDITS_RESERVE %s — %s: the runs in progress cannot be counted, so no run starts on the plan credits. "
                "Retry; if it stays so, fix or remove that file." % (scope_name(scope), ex))
    pending, n = live_pending(scope, f["progress"], f["reserve"])
    running = " (%s)" % credits_runs_text(f).replace(", counted above", "") if f.get("runs") else ""
    left = "≈$%.2f of %s left by orch's estimate%s" % (cents_down(f["left"]), limit_text(f["limit"]), running)
    way = "until %s, or after a fresh Console figure (orch balance %s --set AMOUNT)" % (
        f["end"].astimezone().strftime("%b %d %H:%M"), scope)
    if f["state"] == "used":
        if f.get("cause") == "blocked":
            why = "%s (orch quota show)" % credits_block(f)[1]
        else:
            why = "%s, the reserve is %s: no run starts on them %s" % (left, limit_text(f["reserve"]), way)
        return "CREDITS_RESERVE %s — %s.%s" % (scope_name(scope), why, scope_fallback_note(scope) if f["gone"] else "")
    if likely and f["left"] - pending - likely[0] < f["reserve"]:
        others = ("; the %d run%s in progress likely spend%s ≈$%.2f more" % (n, "" if n == 1 else "s",
                                                                          "s" if n == 1 else "", pending)) if n else ""
        return ("CREDITS_RESERVE %s — %s%s; this run likely costs ≈$%.2f (%s), which does not fit above the %s "
                "reserve. Give it a smaller --max-usd%s, or the work to the subscription or another provider." % (
                    scope_name(scope), left, others, likely[0], likely[1], limit_text(f["reserve"]),
                    ", wait for the runs in progress" if n else ""))
    return None


RUN_STOP_WORDS = {"cap": "its cost reached --max-usd", "limit": "spend limit reached",
                  "reserve": "the plan credits reached their reserve"}


def run_stop_reason(scope, where, run_id, own, kill_at, cap, credits, started=None):
    """Why a run must stop now, or None, the widest reason first: `reserve` (what is left of the plan credits, every
    run in progress counted, came down to their reserve: no run may start on them, so a rerun would be refused),
    `limit` (the scope's spend with every run in progress of every session counted reached the stop threshold), `cap`
    (its own cost reached --max-usd: the key still has money). `own` is the run's own cost so far, counted here
    whatever runs_live.json says of the run (scope_runs). `started` is not used (the caller still passes it). At the
    reserve, the caller stops its own run first and then the adapters of runs whose `orch` is gone
    (stop_orphan_adapters): nothing else would stop them."""
    mine = (run_id, own)
    if scope and credits:
        f = credits_forecast(scope, where, past=False, own=mine)
        if f["left"] <= f["reserve"]:
            return "reserve"
    if scope and kill_at is not None and scope_spent(scope, where, own=mine) >= kill_at:
        return "limit"
    if cap is not None and own >= cap:
        return "cap"
    return None


def run_stop_text(why, scope, where, cap=None, run_id=None, own=0.0):
    """What `orch run` says after a spend check stopped the run, at its end. `own`, its cost: counted as its own unless
    the ledger has the run by now (scope_runs), so once either way."""
    if why == "cap":
        return "The run's cost reached its cap ($%.2f, --max-usd) and it was stopped." % cap
    if why == "reserve":
        f = credits_forecast(scope, where, past=False, own=(run_id, own))
        return ("The plan credits came down to their reserve (%s: ≈$%.2f left, reserve %s, every run in progress "
                "counted) and the run was stopped; no run starts on them until %s or a fresh Console figure (orch "
                "balance %s --set AMOUNT). Claude work goes to the subscription or other providers." % (
                    scope_name(scope), cents_down(f["left"]), limit_text(f["reserve"]),
                    f["end"].astimezone().strftime("%b %d %H:%M"), scope))
    config = load_spend_limits()[0]
    return "Spend limit reached (%s; %s) — %s." % (scope_name(scope), counter_cover(config, scope, where),
                                                   _way_out(config, scope, where))


def both_pace(snap, cfg, sides, where):
    """The pace that would use both before each expires, in parallel Claude tasks at the recent burn of one
    (task_burn: USD at API rates per task-hour, and per week point): {tasks, week, credits, week_end, credits_end,
    behind [texts], ratio (the actual pace over the needed one, the lower of the two), cannot, usd_task}. The week needs all its room above the reserve by its end (week_end), the
    credits all they hold above their reserve by theirs; the actual pace of the last PACE_RECENT_H hours is behind
    when it is below either. None without the value of a point or the burn of a task."""
    usd_point, usd_task = task_burn(snap)
    week = usage_window(snap, "seven_day")
    measured = measured_at(snap, "seven_day")
    if not (usd_point and usd_task and week and week[1] and measured):
        return None
    used, reset = week
    end, _ = week_end(snap, reset)
    used, measured, assumed = week_assumed(used, reset, measured)   # a planned free reset that has passed: from 0%
    hours = promo_seconds(measured, end, "claude") / 3600.0
    if hours <= 0:
        return None
    need_week = max(100 - week_reserve(cfg["week_reserve"], end, measured) - used, 0.0) / hours     # %/h, as work
    tasks_week = need_week / (usd_task / usd_point)
    t, tasks_credits, need_credits, recent_credits, ends = now(), 0.0, 0.0, 0.0, []
    for scope, f in sides:
        left_h = (f["end"] - t).total_seconds() / 3600.0
        if left_h <= 0:
            continue
        need = max(f["left"] - (f.get("reserve") or 0.0), 0.0) / left_h                          # USD/h
        need_credits += need
        tasks_credits += need / usd_task
        recent_credits += recent_spend(scope, where, t - dt.timedelta(hours=PACE_RECENT_H)) / PACE_RECENT_H
        ends.append(f["end"])
    behind, ratios = [], []
    # every sample is from before an assumed reset: what the week did since is not known
    recent_week = week_short_pace(snap, PACE_RECENT_H) if assumed is None else None
    if recent_week is not None and need_week > 0:
        ratios.append(recent_week / need_week)
        if recent_week < need_week:
            behind.append("the week %.1f%%/h of ≈%.1f%%/h needed" % (recent_week, need_week))
    if need_credits > 0:
        ratios.append(recent_credits / need_credits)
        if recent_credits < need_credits:
            behind.append("the credits $%.2f/h of ≈$%.2f/h needed" % (recent_credits, need_credits))
    total = tasks_week + tasks_credits
    return {"tasks": total, "week": tasks_week, "credits": tasks_credits, "week_end": end,
            "credits_end": min(ends) if ends else None, "behind": behind, "ratio": min(ratios) if ratios else None,
            "cannot": total > cfg["parallel"], "usd_task": usd_task}


def both_surplus(where):
    """(side, block, key) when the Claude week and a plan's API credits would both expire unused: `week` or `credits`,
    the one with more to lose and so to spend first; else None. The week's loss is its unused share at the API-rate
    value of a point (week_point_value), the credits' is dollars; without a value per point the unused share of the
    week is compared with the expiring share of the credits left. The two are only compared, never added. With the
    burn of a task known, the block also names the pace that would use both (both_pace), says when the last hours
    ran behind it, and once both cannot be used (more parallel tasks than the claude profile's `parallel`) tells to
    stop drawing the credits when the week weighs more. `key`: {side, ratio, cannot}, what budget_event announces
    from (the side, and a move into behind the pace or both cannot be used)."""
    if profile_key("claude", where, follow=False):
        return None
    snap = read_json(USAGE_SNAPSHOT, {}, recover_corrupt=True)
    cfg = budget_settings(where)
    week = week_unused(snap, cfg)
    if not week:
        return None
    records, expire, left, sides = None, 0.0, 0.0, []
    for scope in credit_scopes(where):
        try:
            if records is None:
                records, _ = spend_cache_update()
            f = credits_forecast(scope, where, records)
        except Exception:
            continue
        if f["state"] == "surplus":
            expire += cents_down(f["expire"])
            left += f["left"]
            sides.append((scope, f))
    if expire <= 0 or left <= 0:
        return None
    unused, value = week[0], week_point_value(snap)
    block = status_block("Both would expire unused", "SURPLUS")
    if value:
        worth = unused * value
        side = "week" if worth >= expire else "credits"
        status_row(block, "Claude week", "≈$%.0f (%d%% of the week)" % (worth, pct(unused)))
        status_row(block, "plan credits", "≈$%.0f" % expire)
    else:
        share = 100.0 * expire / left
        side = "week" if unused >= share else "credits"
        status_row(block, "Claude week", "≈%d%% of the week" % pct(unused))
        status_row(block, "plan credits", "≈$%.0f (%d%% of the credits left)" % (expire, pct(share)))
        status_row(block, "compared", "the shares: no value per week point", phone=False)
    plan = quietly(both_pace, snap, cfg, sides, where)
    if plan:
        status_row(block, "pace needed", "%s parallel Claude tasks: %s on the subscription until %s%s" % (
            tasks_text(plan["tasks"]), tasks_text(plan["week"]), status_when(plan["week_end"]),
            ", %s on the plan credits until %s" % (tasks_text(plan["credits"]), status_when(plan["credits_end"]))
            if plan["credits_end"] else ""), note="a task ≈$%.2f/h at API rates, the last 7 days" % plan["usd_task"],
            phone="pace: %s parallel tasks" % tasks_text(plan["tasks"]))
        if plan["behind"]:
            status_row(block, "behind", "the last %d h: %s" % (PACE_RECENT_H, "; ".join(plan["behind"])),
                       phone="behind the pace needed")
        if plan["cannot"]:
            status_row(block, "at most", "%d at once (claude profile: --opt parallel=N): both cannot be used" %
                       cfg["parallel"], phone="both cannot be used")
    claude = "orch run claude" if os.environ.get("ORCH_LEAD") else "Claude subagents"
    cannot = bool(plan and plan["cannot"])
    if side == "week" and cannot:
        advice = ("stop drawing the plan credits (their reserve stays): give the remaining Claude work to %s, not to "
                  "orch run claude-sdk" % claude)
    elif side == "week":
        advice = "spend the Claude week first: give Claude work to %s before orch run claude-sdk" % claude
    elif cannot:
        advice = ("spend the plan credits first, down to their reserve: give Claude work to orch run claude-sdk, the "
                  "rest to %s" % claude)
    else:
        advice = "spend the plan credits first: give Claude work to orch run claude-sdk (it does not use the week)"
    if side == "week" and claude_budget(where)[0] == "tight":    # the week has room, so it is the 5-hour window
        advice += " (once the 5-hour window is no longer TIGHT)"
    status_advice(block, advice)
    return side, block, {"side": side, "ratio": plan["ratio"] if plan else None, "cannot": cannot}


def credits_available(where):
    """True when a plan-credit scope active in the directory still has credits and is not blocked."""
    try:
        return any(credits_forecast(s, where, past=False)["state"] != "used" for s in credit_scopes(where))
    except Exception:
        return False


def spend_status_items(where):
    """For the status line, each API-billed scope active in the directory, always: [(lowercase label, display name,
    text)] where the text is our own estimate and limit and, where one is cached, the provider's figure for the account —
    'est. $1.47/$10, account $15.09, 3h ago' (the age once the figure is older than 30 minutes; 'est. $1.47' alone when
    the limit is off, and no account part before a balance was ever fetched). A provider whose active profile is a
    fallback also says so: 'fallback: DeepSeek@client at its limit; est. $0.99/$12', a login's (Codex@backup, not
    API-billed) that alone: 'fallback: Codex@work disabled'. The estimate counts the runs in progress of every session
    and says how many are running ('est. $3.10/$10 (2 running)'). The session part puts each text in parentheses after
    the counter of the same account. Reads files only: no network."""
    active = active_profiles(where)
    notes = {prof.label: "fallback: %s %s" % (scope_name("%s@%s" % (prof.provider, prof.fallback_from)),
                                              fallback_cause_words(prof.fallback_cause))
             for prof, _ in active if prof.fallback_from}
    rows = {prof.label: (spent, limit, acct) for prof, _, spent, limit, acct in shown_api_scopes(where)[0]}
    items = []
    for prof, _ in active:
        label = prof.label
        if label not in rows and label not in notes:
            continue
        text = []
        if label in rows:
            spent, limit, acct = rows[label]
            forecast = quietly(credits_forecast, label, where) if scope_credits(label)[0] is not None else None
            running = forecast.get("running") if forecast else sum(
                r[2] == "running" for r in (quietly(scope_runs, label, where) or ((), ()))[1])
            est = "est. $%.2f" % credits_shown_spent(forecast, spent)     # plan credits: as the Console reads them
            if limit is not None:
                est += "/" + limit_text(limit)
            if running:
                est += " (%d running)" % running
            text = [est] + ([acct] if acct else [])
            tag = quietly(credits_tag, forecast) if forecast else None
            if tag:
                text.append(tag)
        money_text = ", ".join(text)
        if label in notes:
            money_text = notes[label] + ("; " + money_text if money_text else "")
        items.append((label.lower(), scope_name(label), money_text))
    return items


@locked("home")
def spend_event(announce=True):
    """💡 events when a scope crosses 80% / 100% of its limit, its runs in progress counted as the status counts
    them — once per month for a month counter, once per baseline for a manual one. announce=False only records the threshold (SessionStart already shows the status)."""
    state = read_json(SPEND_EVENTS_FILE, {}, recover_corrupt=True)
    if not isinstance(state, dict):
        state = {}
    announced = state.get("announced") if isinstance(state.get("announced"), dict) else {}
    config = load_spend_limits()[0]
    where = project_dir()
    events, changed = [], False
    for scope in api_scopes(where):
        eff = resolve_spend(config, scope, where)
        limit = _limit_number(eff)
        if limit is None or limit <= 0:
            continue
        spent = scope_spent(scope, where, config=config)
        kind = resolve_reset(config, scope, where)
        era = ((get_baseline(config, scope, where) or "none") if kind == "manual" else
               iso(counter_start(config, scope, where)) if kind == "cycle" else month_key())
        cur = announced.get(scope)
        level = cur.get("level") if isinstance(cur, dict) and cur.get("era") == era else None
        if spent >= limit and level != "100":
            announced[scope] = {"era": era, "level": "100"}
            changed = True
            events.append("💡 %s is at its spend limit ($%.2f/$%.2f, %s, mode %s) — %s" %
                          (scope_name(scope), spent, limit, counter_cover(config, scope, where), eff.get("mode"),
                           _way_out(config, scope, where)))
        elif spent >= limit * 0.8 and level not in ("80", "100"):
            announced[scope] = {"era": era, "level": "80"}
            changed = True
            events.append("💡 %s reached 80%% of its spend limit ($%.2f/$%.2f, %s) — orch spend" %
                          (scope_name(scope), spent, limit, counter_cover(config, scope, where)))
    if changed:                                          # this runs on every tool call: no write without news
        state["announced"] = announced
        write_json(SPEND_EVENTS_FILE, state)
    return events if announce else []


def fallback_expired(entry, cutoff):
    """A per-session fallback entry outlives its session only this long (an unreadable `at` counts as expired);
    a project-wide entry, one without `session`, never expires."""
    if not isinstance(entry, dict) or "session" not in entry:
        return False
    at = parse_iso(str(entry.get("at") or ""))
    return at is None or at < cutoff


@locked("home")
def fallback_forget(sid):
    """Drop the fallback state of an ended session, and every per-session entry older than SESSION_STATE_DAYS:
    a session that ends (or dies) while its provider is on a fallback must not leave an entry for every hook to read.
    Writes only when something was removed; the rest of spend_events.json stays as it was."""
    state = read_json(SPEND_EVENTS_FILE, {}, recover_corrupt=True)
    if not isinstance(state, dict):
        return
    seen = state.get("fallback")
    if not isinstance(seen, dict):
        return
    cutoff = now() - dt.timedelta(days=SESSION_STATE_DAYS)
    kept = {key: entry for key, entry in seen.items()
            if not fallback_expired(entry, cutoff)
            and not (sid and isinstance(entry, dict) and entry.get("session") == sid)}
    if len(kept) != len(seen):
        state["fallback"] = kept
        write_json(SPEND_EVENTS_FILE, state)


@locked("home")
def fallback_event(announce=True):
    """💡 events when a provider moves from its exhausted profile to the profile's `fallback` in this project, and when
    it returns — once each way (the last move is kept in spend_events.json). A per-session entry also keeps its
    `session` and `at`, so `fallback_forget` can drop it when the session ends, and any per-session entry older than
    SESSION_STATE_DAYS is dropped whenever this state is written. announce=False only records the state
    (SessionStart already shows it in the profiles)."""
    where = project_dir()
    data, err = load_profiles()
    if err:
        return []
    state = read_json(SPEND_EVENTS_FILE, {}, recover_corrupt=True)
    if not isinstance(state, dict):
        state = {}
    seen = state.get("fallback") if isinstance(state.get("fallback"), dict) else {}
    canon = canon_path(project_root(where))
    sid = session_id()
    config = None
    events, changed = [], False
    for provider in managed_providers(data):
        key = "%s|%s" % (canon, provider)
        try:
            configured = resolve_profile(provider, where, data=data, follow=False)
            prof = resolve_profile(provider, where, data=data)
        except ProfileError:
            continue
        per_session = bool(has_session_budget(configured) and sid)
        if per_session:
            key += "|" + sid
        was = seen.get(key) if isinstance(seen.get(key), dict) else None
        shown = display_name(provider)
        if prof.fallback_from:
            moved = {"from": prof.fallback_from, "to": prof.name}
            if was and all(was.get(k) == v for k, v in moved.items()):     # `at`/`session` never decide this
                continue
            if prof.fallback_cause in ("floor", "session-hard", "session-soft"):
                fig = session_budget_figure(configured) or {}
                moved.update(cause=prof.fallback_cause, baseline_at=fig.get("baseline_at"), amount=fig.get("amount"))
                if per_session:
                    moved.update(session=sid, at=iso_precise(now()))
                seen[key], changed = moved, True
                events.append("💡 %s moved to %s: %s (%s)" % (shown, prof.name,
                              fallback_cause_text(prof.fallback_from, prof.fallback_cause),
                              session_budget_text(configured, settings=False)))
                continue
            if per_session:
                moved.update(session=sid, at=iso_precise(now()))
            seen[key], changed = moved, True
            label = provider + "@" + prof.fallback_from
            if prof.fallback_cause == "limit":
                if config is None:
                    config = load_spend_limits()[0]
                way = _way_out(config, label, where)
            elif quietly(scope_credits, label) and scope_credits(label)[0] is not None:
                # plan credits no run may start on: a fresh Console figure or the next period; a block is cleared
                way = "a fresh Console figure: orch balance %s --set AMOUNT, or its next credit period%s" % (
                    label, "; a block: orch quota clear " + label if prof.fallback_cause in ("blocked", "disabled")
                    else "")
            else:
                way = "orch quota clear " + label
            events.append("💡 %s is %s — %s in this project moved to its fallback %s: that profile's key, limits and "
                          "routing apply instead. It returns by itself when %s is usable again (%s)" % (
                              scope_name(label), fallback_cause_words(prof.fallback_cause), shown,
                              scope_name(provider + "@" + prof.name), scope_name(label), way))
        elif was:
            del seen[key]
            changed = True
            if prof.name == was.get("from"):         # still bound to the configured profile: it is usable again
                if was.get("cause") in ("floor", "session-hard", "session-soft"):
                    fig = session_budget_figure(prof) or {}
                    topped_up = fig.get("baseline_at") != was.get("baseline_at") or (
                        fig.get("amount") is not None and was.get("amount") is not None
                        and round(fig["amount"] - was["amount"], 8) >= 0.01)
                    reason = "topped up" if topped_up else (
                        "Claude is TIGHT" if was["cause"] == "session-soft" and claude_budget(where)[0] == "tight"
                        else "budget clear")
                    events.append("💡 %s returned to %s: %s (%s)" % (
                                  shown, prof.name, reason, session_budget_text(prof, settings=False)))
                    continue
                events.append("💡 %s is usable again — %s in this project is back on it (it was on its fallback %s)"
                              % (scope_name(provider + "@" + prof.name), shown,
                                 scope_name(provider + "@" + str(was.get("to")))))
    if changed:
        cutoff = now() - dt.timedelta(days=SESSION_STATE_DAYS)
        state["fallback"] = {key: entry for key, entry in seen.items() if not fallback_expired(entry, cutoff)}
        write_json(SPEND_EVENTS_FILE, state)
    return events if announce else []


def parse_limit(value):
    """USD amount (float) or None for 'off'; exits on a bad value (negative, NaN or infinity)."""
    import math
    if value == "off":
        return None
    try:
        v = float(value)
        if not math.isfinite(v) or v < 0:
            raise ValueError
        return v
    except (TypeError, ValueError):
        raise SystemExit("orch: limit is a USD amount or 'off', got %r" % value)


def _scope_entry(data, scope, where, project):
    """The dict to mutate for a scope: defaults / global / this project's entry (created on demand)."""
    if scope == "default":
        return data.setdefault("defaults", dict(DEFAULT_SPEND))
    if project:
        return _project_entry(data, spend_where(where), create=True).setdefault(scope, {})
    return data.setdefault("global", {}).setdefault(scope, {})


def cmd_spend(a):
    """The balance fetch of `show` runs before the home lock is taken (a network call never holds it)."""
    if getattr(a, "action", None) in (None, "show"):
        balance_refresh_stale(project_dir(), all_keys=True)      # the table shows every key, not just this project's
    return _cmd_spend(a)


@locked("home")
def _cmd_spend(a):
    """orch spend [show] | limit SCOPE USD|off [--project [PATH]] [--reset month|manual]
       | mode SCOPE stop|evaluate|continue [--lead] [--overrun PCT] [--project [PATH]]
       | reset SCOPE [--limit USD] [--project [PATH]]."""
    data, err = load_spend_limits()
    where = project_dir()
    action = getattr(a, "action", None)
    if action in (None, "show"):
        records, _ = spend_cache_update()
        canon = spend_where(where)
        labels = set((data.get("global") or {}).keys())
        labels |= set((_project_settings(data, canon) or {}).keys())
        labels |= set(api_scopes(where))
        labels |= {r.get("label") for r in records if r.get("label")}
        labels.discard("default")
        balances = balance_cache()
        print("Spend limits for API-billed executors (USD). `spent` is our estimate of orch's own runs (tokens × "
              "prices), runs in progress included. `account` is the provider's figure for the whole account (orch "
              "balance), which can include spending outside orch.")
        print("%-18s %-11s %-11s %-18s %-10s %-10s %-24s %s" % ("scope", "spent", "limit", "account", "mode", "lead",
                                                                  "counter", ""))
        if err:
            print("  (%s — defaults shown)" % err)
        for scope in sorted(labels):
            eff = resolve_spend(data, scope, where)
            limit = _limit_number(eff)
            spent = scope_spent(scope, where, records, config=data)
            shown_limit = "off" if limit is None else "%.2f" % limit
            ratio = ("%.0f%%" % (spent / limit * 100)) if limit and limit > 0 else "—"
            print("%-18s $%-10.2f $%-10s %-18s %-10s %-10s %-24s %s" % (
                scope_name(scope), spent, shown_limit, balance_cell(balances.get(scope)), eff.get("mode"),
                eff.get("lead_mode"), counter_cover(data, scope, where), ratio))
        for prov in sorted({s.split("@")[0].lower() for s in labels}):
            w = price_staleness(prov)
            if w:
                print("  ⚠ " + w)
        return 0
    if err:
        raise SystemExit("orch: %s — fix or remove it before changing limits" % err)
    scope = (a.scope or "").strip().lower()
    if scope != "default" and not valid_scope(scope):
        raise SystemExit("orch: scope is 'default', a provider, or <provider>@<profile>, got %r" % scope)
    proj_arg = getattr(a, "project", None)
    project = proj_arg is not None
    if project and isinstance(proj_arg, str) and proj_arg != ".":
        where = Path(proj_arg).resolve()          # --project PATH: another project's own counter
    where_ = "project " + canon_path(project_root(where)) if project else "global"
    if action == "limit":
        value = parse_limit(a.value)
        entry = _scope_entry(data, scope, where, project)
        entry["limit"] = "off" if value is None else value       # null would mean "unset": back to the default limit
        if getattr(a, "reset", None) in ("month", "manual"):
            entry["reset"] = a.reset
        save_spend_limits(data)
        print("%s limit %s: %s" % (scope_name(scope), where_, "off" if value is None else "$%.2f" % value))
    elif action == "mode":
        if a.value not in ("stop", "evaluate", "continue"):
            raise SystemExit("orch: mode is stop, evaluate or continue, got %r" % a.value)
        field = "lead_mode" if getattr(a, "lead", False) else "mode"
        entry = _scope_entry(data, scope, where, project)
        entry[field] = a.value
        overrun = getattr(a, "overrun", None)
        if overrun is not None:
            try:
                overrun = float(overrun)
                if overrun < 0:
                    raise ValueError
            except ValueError:
                raise SystemExit("orch: --overrun is a percentage, got %r" % a.overrun)
            entry["overrun"] = overrun
        save_spend_limits(data)
        print("%s %s %s: %s" % (scope_name(scope), where_, "lead mode" if field == "lead_mode" else "executor mode", a.value))
    elif action == "reset":
        canon = spend_where(where)
        if project and counter_key(data, scope, canon)[0] != canon and getattr(a, "limit", None) is None:
            raise SystemExit("orch: %s has no %s limit of its own — set one first: orch spend limit %s N --project"
                             % (where_, scope_name(scope), scope))
        owner = canon if project else counter_key(data, scope, canon)[0]
        spent = current_spend(scope, where)
        old_limit = _limit_number(resolve_spend(data, scope, where))
        kind = resolve_reset(data, scope, where)
        if getattr(a, "limit", None) is not None:
            new = parse_limit(a.limit)
            _scope_entry(data, scope, where, project)["limit"] = "off" if new is None else new
        _baseline_section(data, owner)[scope] = iso_precise(now())
        save_spend_limits(data)
        new_limit = _limit_number(resolve_spend(data, scope, where))
        old = "off" if old_limit is None else "$%.2f" % old_limit
        new = "off" if new_limit is None else "$%.2f" % new_limit
        owner_desc = "global" if owner == "global" else "project " + canon_path(project_root(where))
        print("%s reset: $%.2f spent, limit %s → %s, %s counter (%s)" %
              (scope_name(scope), spent, old, new, kind, owner_desc))
    return 0


