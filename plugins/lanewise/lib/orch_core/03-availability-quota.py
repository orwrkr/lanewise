# ───────────────────────── availability (quota) ─────────────────────────

AVAIL_FILE = ORCH_HOME / "availability.json"
STATUSES = ("ok", "low", "exhausted", "disabled", "away", "busy")


@locked("home")
def load_avail(prune=True, strict=False):
    try:
        data = read_json(AVAIL_FILE, {"entries": {}})
        if not isinstance(data.get("entries", {}), dict) or any(not isinstance(v, dict) for v in data.get("entries", {}).values()):
            raise StateError("cannot read %s: invalid entries" % AVAIL_FILE)
    except StateError as ex:
        if strict:
            raise
        warn_state(AVAIL_FILE, str(ex))
        return {"entries": {}}
    entries = data.setdefault("entries", {})
    if prune:
        changed = False
        for k in list(entries):
            until = parse_iso(entries[k].get("until"))
            if until and until <= now():
                del entries[k]
                changed = True
        if changed:
            write_json(AVAIL_FILE, data)
    return data


def norm_key(key):
    return key.strip().lower().replace(":", "/")


def key_chain(key):
    """codex/gpt-5.6-sol -> [codex/gpt-5.6-sol, codex/sol, codex]: a versioned model is also blocked by its family;
    deepseek@work/deepseek-flash -> [deepseek@work/deepseek-flash, deepseek/deepseek-flash, deepseek@work, deepseek];
    a [variant] is also blocked without it: deepseek/deepseek-v4-pro[1m] -> [deepseek/deepseek-v4-pro[1m],
    deepseek/deepseek-v4-pro, deepseek/deepseek-pro, deepseek]"""
    parts = norm_key(key).split("/")
    head, _, prof = parts[0].partition("@")
    out = []

    def add(*keys):
        for k in keys:
            if k not in out:
                out.append(k)
    for i in range(len(parts) - 1, -1, -1):
        tail = "".join("/" + x for x in parts[1:i + 1])
        if prof:
            add(head + "@" + prof + tail)
        add(head + tail)
        if i == 1 and len(parts) == 2:
            base, variant = split_variant(parts[1])
            if variant and base:
                if prof:
                    add(head + "@" + prof + "/" + base)
                add(head + "/" + base)
            fam = model_family(parts[1], head)
            if fam and fam[1] != base:
                if prof:
                    add(head + "@" + prof + "/" + fam[1])
                add(head + "/" + fam[1])
    return out


def availability(key, prof=None):
    """Return (available: bool, entry or None, matched_key): the worst restriction along the key chain (an unavailable
    entry anywhere wins over a `low` one), the most specific of its kind. A family (codex/sol) is also checked as the
    version it resolves to now (from what is stored, nothing is read), under `prof` when given (the profile a run here
    would use: its label, such as codex@work, and the versions its `models` allow), as the run resolves it."""
    entries = load_avail()["entries"]
    keys = key_chain(key)
    parts = norm_key(key).split("/")
    provider = parts[0].partition("@")[0]
    if len(parts) == 2 and is_family(provider, parts[1]):
        at = prof.label if prof is not None else parts[0]
        allow = (prof.data.get("models") or None) if prof is not None else None
        resolved = resolve_cached(provider, at, parts[1], allow, prof=prof, entry={} if prof is None else None)
        if resolved != parts[1] or at != parts[0]:
            keys = key_chain(at + "/" + resolved) + [k for k in keys if k not in key_chain(at + "/" + resolved)]
    found = [(k, entries[k]) for k in keys if entries.get(k)]
    for k, e in found:
        if e.get("status") != "low":
            return (False, e, k)
    if found:
        return (True, found[0][1], found[0][0])
    return (True, None, None)


@locked("home")
def set_avail(key, status, until=None, note=None, source="manual"):
    key = norm_key(key)
    data = load_avail(strict=True)
    if status == "ok":
        data["entries"].pop(key, None)
    else:
        data["entries"][key] = {
            "status": status, "until": iso(until), "note": note,
            "set_at": iso(now()), "source": source,
        }
    write_json(AVAIL_FILE, data)


def describe_entry(k, e):
    until = parse_iso(e.get("until"))
    when = ("until %s (%s)" % (until.strftime("%d.%m %H:%M"), human_delta(until))) if until else \
        "until cleared manually"
    note = (" — " + e["note"]) if e.get("note") else ""
    return "%-28s %-9s %s%s" % (k, e.get("status"), when, note)


def availability_status(entry):
    return "CAPACITY" if entry.get("status") == "busy" else "QUOTA_EXHAUSTED"


@locked("home")
def cmd_quota(a):
    if a.action == "show":
        data = load_avail()
        if a.json:
            print(json.dumps(data, ensure_ascii=False, indent=2))
            return 0
        if not data["entries"]:
            print("All executors available (no restrictions).")
        for k, e in sorted(data["entries"].items()):
            print(describe_entry(k, e))
        return 0
    if a.action == "set":
        if a.status not in STATUSES:
            raise SystemExit("orch: status must be one of %s" % ", ".join(STATUSES))
        until = parse_until(a.until) if a.until else None
        set_avail(a.key, a.status, until, a.note)
        if a.status == "ok":
            print("%s: restriction cleared" % norm_key(a.key))
        else:
            print(describe_entry(norm_key(a.key), load_avail()["entries"][norm_key(a.key)]))
        return 0
    if a.action == "clear":
        key = norm_key(a.key)
        data = load_avail(strict=True)
        # a bare provider also clears its profile entries (deepseek → deepseek@work), not its model entries
        gone = [k for k in data["entries"] if k == key or ("/" not in key and "@" not in key and "/" not in k
                                                             and k.startswith(key + "@"))]
        for k in gone:
            del data["entries"][k]
        write_json(AVAIL_FILE, data)
        print("\n".join("%s: restriction cleared" % k for k in gone) or "%s: was not restricted" % key)
        return 0
    if a.action == "check":
        parts = norm_key(a.key).split("/")
        prof = None           # a family: as it resolves under the profile a run here would use (codex@work), its models
        head, _, name = parts[0].partition("@")
        if len(parts) == 2 and is_family(head, parts[1]):
            prof = model_profile(head, project_dir(), name or None)
        ok, e, k = availability(a.key, prof)
        if e is None:
            print("%s: available" % norm_key(a.key))
            return 0
        print(("%s: available (LOW) — " if ok else "%s: UNAVAILABLE — ") % norm_key(a.key) + describe_entry(k, e))
        return 0 if ok else EXIT_QUOTA
    return 1


