# ───────────────────────── model families: the newest version by default ─────────────────────────
#
# Claude's aliases (opus, sonnet, haiku, fable) and DeepSeek's deepseek-flash follow the newest model by themselves.
# Codex names only versions, and so does DeepSeek Pro, so a registry slot or `orch run --model` may name a family
# instead: Codex luna, terra, sol, astra and DeepSeek deepseek-pro. orch runs the family's newest version the provider
# lists (the highest version number among its listed, non-hidden ids; 6.10 > 6.9), or the family's own name when the
# provider lists that itself. A full id (gpt-6.2-sol) is a pin and passes unchanged.
# The lists are read at most once a day, and only by commands that start processes or call the network anyway (orch run
# codex|deepseek, orch registry show|models), never by the status line or a hook: `codex debug models` (Codex answers
# from its catalog cache, $CODEX_HOME/models_cache.json, and refreshes it from OpenAI over the network with the
# account's login when it is a few minutes old) and DeepSeek's GET /models with the profile's key. ~/.lanewise/models.json
# keeps them per profile label, what each family last resolved to, and the changes `orch status` has yet to show.

MODELS_FILE = ORCH_HOME / "models.json"
MODEL_LIST_MAX_AGE = 86400        # seconds a list read is used before the next read
MODEL_LIST_RETRY = 3600           # seconds after a failed read before another try
MODEL_LIST_TIMEOUT = 20           # seconds `codex debug models` gets (a process start plus Codex's own refresh)
MODEL_VERSION = r"(\d+(?:\.\d+)*)"
MODEL_FAMILIES = {                # provider → family → the pattern of its versioned ids
    "codex": {fam: re.compile(r"gpt-%s-%s" % (MODEL_VERSION, fam)) for fam in ("luna", "terra", "sol", "astra")},
    "deepseek": {"deepseek-pro": re.compile(r"deepseek-v%s-pro" % MODEL_VERSION)},
}
# The newest version of each family this plugin knows (checked 2026-12-23): what a family runs before any list is read.
MODEL_FAMILY_KNOWN = {
    "codex": {"luna": "gpt-6-luna", "terra": "gpt-6.1-terra", "sol": "gpt-6.2-sol", "astra": "gpt-6.3-astra"},
    "deepseek": {"deepseek-pro": "deepseek-v4-pro"},
}
MODEL_MOVING_ALIASES = "Claude's opus, sonnet, haiku and fable (Claude Code's aliases) and DeepSeek's deepseek-flash"


class ModelListError(Exception):
    """A model list could not be read. The text is safe to show and to store: it never contains a key."""


def model_lists_off():
    """ORCH_MODEL_LISTS=off: no list is ever read (families resolve from the cache or the built-in table); a private
    session reads none either."""
    return os.environ.get("ORCH_MODEL_LISTS", "").strip().lower() in ("off", "0", "no", "false") or private_lead()


def split_variant(model):
    """'deepseek-pro[1m]' → ('deepseek-pro', '[1m]'); a model without a bracketed variant → (model, '')."""
    m = re.match(r"^(.*?)(\[[^\]]*\])?$", str(model or "").strip())
    return m.group(1), m.group(2) or ""


def family_version(provider, family, model):
    """The version of a family member as a tuple of numbers (gpt-6.10-sol → (6, 10)), None for anything else."""
    pattern = MODEL_FAMILIES.get(provider, {}).get(family)
    m = pattern.fullmatch(split_variant(model)[0].lower()) if pattern else None
    return tuple(int(x) for x in m.group(1).split(".")) if m else None


def model_family(model, provider=None):
    """(provider, family) of a family name or one of its versioned ids; None for anything else (a moving alias such as
    deepseek-flash, an id of no family)."""
    base = split_variant(model)[0].lower()
    for prov, families in MODEL_FAMILIES.items():
        if provider and prov != provider:
            continue
        for fam in families:
            if base == fam or family_version(prov, fam, base):
                return prov, fam
    return None


def is_family(provider, model):
    """Whether `model` names a family of this provider (sol, deepseek-pro), not a version."""
    return bool(model) and split_variant(model)[0].lower() in MODEL_FAMILIES.get((provider or "").lower(), {})


def models_state():
    """{lists: {label: entry}, resolved: {label/family: record}, news: [change]}; an unreadable file reads as empty."""
    try:
        data = read_json(MODELS_FILE, {})
    except Exception:
        data = {}
    if not isinstance(data, dict):
        data = {}
    for name, kind in (("lists", dict), ("resolved", dict), ("news", list)):
        if not isinstance(data.get(name), kind):
            data[name] = kind()
    return data


def model_list_entry(state, label):
    entry = state["lists"].get(label)
    return entry if isinstance(entry, dict) else {}


def model_list_due(entry, t=None):
    """A list is read again once it is a day old; after a failed read, an hour after it."""
    t = t or now()
    read, tried = parse_iso(entry.get("read_at")), parse_iso(entry.get("tried_at"))
    if read and (t - read).total_seconds() < MODEL_LIST_MAX_AGE:
        return False
    if tried and (read is None or tried > read) and (t - tried).total_seconds() < MODEL_LIST_RETRY:
        return False
    return True


def codex_exe():
    """The codex binary as adapters/codex runs it: on Windows the native codex.exe inside the npm package, not the
    codex.cmd wrapper (a timeout would stop only the wrapper)."""
    exe, _ = find_codex()
    if exe and IS_WINDOWS and exe.lower().endswith((".cmd", ".bat")):
        native = sorted(Path(exe).parent.glob(
            "node_modules/@openai/codex/node_modules/@openai/codex-*/vendor/*/bin/codex.exe"))
        if native:
            return str(native[-1])
    return exe


def codex_model_list(prof):
    """The listed (not hidden) model ids of `codex debug models`, run with the profile's CODEX_HOME."""
    import subprocess
    exe = codex_exe()
    if not exe:
        raise ModelListError("the codex CLI is not found")
    env = {k: v for k, v in os.environ.items() if not (k == "CLAUDECODE" or k.startswith("CLAUDE_"))}
    adapter = find_adapter("codex")
    if adapter is not None:
        env.update(profile_env(prof, adapter_directives(adapter_head(adapter))))
    try:
        r = subprocess.run(exe_command(exe) + ["debug", "models"], env=env, stdin=subprocess.DEVNULL,
                           stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=MODEL_LIST_TIMEOUT)
    except subprocess.TimeoutExpired:
        raise ModelListError("codex debug models did not answer within %d s" % MODEL_LIST_TIMEOUT)
    except OSError as ex:
        raise ModelListError("cannot run codex (%s)" % type(ex).__name__)
    if r.returncode:
        raise ModelListError("codex debug models failed (exit %d)" % r.returncode)
    try:
        data = json.loads(r.stdout.decode("utf-8", "replace"))
    except ValueError:
        raise ModelListError("codex debug models printed no JSON")
    models = data.get("models") if isinstance(data, dict) else data
    if not isinstance(models, list):
        raise ModelListError("codex debug models printed no model list")
    return [str(m["slug"]) for m in models if isinstance(m, dict) and m.get("slug")
            and str(m.get("visibility") or "list").lower() != "hide"]


def deepseek_model_list(prof, where):
    """The model ids of DeepSeek's GET /models, asked with the key a run of this profile uses (only to DeepSeek, as a
    run sends it). ORCH_DEEPSEEK_MODELS_URL replaces the URL."""
    var = (prof.data.get("key") if prof.explicit else None) or "DEEPSEEK_API_KEY"
    key = balance_secret(str(var), load_secrets(where))
    if not key:
        raise ModelListError("no DeepSeek key (%s)" % var)
    url = os.environ.get("ORCH_DEEPSEEK_MODELS_URL") or "https://api.deepseek.com/models"
    try:
        data = balance_get(url, key, "DeepSeek")
    except BalanceError as ex:
        raise ModelListError(str(ex))
    items = data.get("data")
    if not isinstance(items, list):
        raise ModelListError("DeepSeek sent no model list")
    return [str(m["id"]) for m in items if isinstance(m, dict) and m.get("id")]


MODEL_LIST_SOURCES = {"codex": "codex debug models", "deepseek": "DeepSeek GET /models"}


def refresh_model_list(provider, prof, where=None, force=False):
    """Read the provider's model list for this profile when it is due (or forced) → (entry, error of this attempt or
    None). Never raises and never blocks longer than the provider's timeout; a failure keeps the cached list."""
    provider = (provider or "").lower()
    label = prof.label
    try:
        if provider not in MODEL_FAMILIES or model_lists_off() or os.environ.get("ORCH_WORKER"):
            return model_list_entry(models_state(), label), None
        with state_lock(ORCH_HOME / ".state.lock"):
            state = models_state()
            entry = model_list_entry(state, label)
            if not force and not model_list_due(entry):
                return entry, None
            entry["tried_at"] = iso(now())          # runs started together do not all read it
            state["lists"][label] = entry
            write_json(MODELS_FILE, state)
    except Exception as ex:
        return {}, "the model list state is busy or unreadable (%s)" % type(ex).__name__
    error, models = None, None
    try:
        models = codex_model_list(prof) if provider == "codex" else deepseek_model_list(prof, where or project_dir())
    except ModelListError as ex:
        error = str(ex)
    except Exception as ex:
        error = "the model list could not be read (%s)" % type(ex).__name__
    try:
        with state_lock(ORCH_HOME / ".state.lock"):
            state = models_state()
            entry = model_list_entry(state, label)
            if models is not None:
                entry.update(provider=provider, models=models, read_at=iso(now()), source=MODEL_LIST_SOURCES[provider])
                entry.pop("error", None)
                entry.pop("error_at", None)
            else:
                entry.update(provider=provider, error=error, error_at=iso(now()))
            state["lists"][label] = entry
            write_json(MODELS_FILE, state)
    except Exception:
        pass
    return entry, error


def family_newer(provider, family, model, previous):
    """Whether `model` is news against `previous`: a higher version, or the provider's own name for the family."""
    if model == previous:
        return False
    if split_variant(model)[0].lower() == family:
        return True
    new, old = family_version(provider, family, model), family_version(provider, family, previous)
    return bool(new and (old is None or new > old))


def model_record(provider, label, family, model):
    """Note what a family resolved to → (previous, model) when that is news (family_newer), else None. Writes only
    when the family resolves to something else than last time."""
    key = "%s/%s" % (label, family)
    known = MODEL_FAMILY_KNOWN[provider][family]
    rec = models_state()["resolved"].get(key)
    if (rec.get("model") if isinstance(rec, dict) else None) == model or (not isinstance(rec, dict) and model == known):
        return None
    with state_lock(ORCH_HOME / ".state.lock"):
        state = models_state()
        rec = state["resolved"].get(key) if isinstance(state["resolved"].get(key), dict) else {}
        previous = rec.get("model") or known
        if previous == model:
            return None
        t = iso(now())
        state["resolved"][key] = {"model": model, "was": previous, "changed_at": t}
        news = family_newer(provider, family, model, previous)
        if news:
            state["news"] = [n for n in state["news"] if not (isinstance(n, dict) and n.get("key") == key)]
            state["news"].append({"key": key, "model": model, "was": previous, "at": t})
        write_json(MODELS_FILE, state)
    return (previous, model) if news else None


def resolve_model(provider, label, model, record=True, state=None):
    """What a run of `model` on this profile label runs → {model, requested, family, how, read_at, changed}. how:
    'pinned' (not a family: passes unchanged), 'list' (the newest version listed), 'provider' (the provider lists the
    family's name itself), 'known' (no list: the newest version this plugin knows, unchecked). changed: (previous,
    model) when the family moved to a newer version than last time. A [variant] suffix is kept."""
    provider = (provider or "").lower()
    out = {"model": model, "requested": model, "family": None, "how": "pinned", "read_at": None, "changed": None}
    if not is_family(provider, model):
        return out
    base, variant = split_variant(model)
    family = base.lower()
    entry = model_list_entry(state or models_state(), label)
    listed = entry.get("models") if isinstance(entry.get("models"), list) else None
    got, how = None, "known"
    if listed is not None:
        if family in {str(s).lower() for s in listed}:
            got, how = family, "provider"
        else:
            versions = [(family_version(provider, family, str(s)), str(s)) for s in listed]
            versions = [v for v in versions if v[0]]
            if versions:
                got, how = max(versions)[1], "list"
    if got is None:
        got = MODEL_FAMILY_KNOWN[provider][family]
    out.update(model=got + variant, family=family, how=how, read_at=entry.get("read_at") if how != "known" else None,
               error=entry.get("error"))
    if record:
        try:
            out["changed"] = model_record(provider, label, family, got)
        except Exception:
            pass
    return out


def model_run_notes(provider, label, info):
    """The lines `orch run` prints about a family it resolved: a move to a newer version, or an unchecked resolution."""
    if not info or not info.get("family"):
        return []
    out = []
    who = "%s %s" % (scope_name(label), info["family"])
    if info.get("changed"):
        was, new = info["changed"]
        out.append("orch: %s now runs %s (was %s): %s (orch registry models)" % (
            who, new, was, "the provider's own name for it" if new.lower() == info["family"]
            else "the newest version the provider lists"))
    if info["how"] == "known":
        why = ("model lists are off (ORCH_MODEL_LISTS)" if model_lists_off() else
               "no model list from %s%s" % (scope_name(label), ": " + info["error"] if info.get("error") else ""))
        out.append("orch: %s → %s, unchecked: %s" % (who, info["model"], why))
    return out


def resolve_cached(provider, label, model):
    """A family resolved from what is stored, recording nothing (availability checks, launches); else `model`."""
    try:
        return resolve_model(provider, label, model, record=False)["model"]
    except Exception:
        return model


def model_news_take():
    """The families that moved to a newer version since `orch status` last showed it; taken (shown once)."""
    if not models_state()["news"]:
        return []
    with state_lock(ORCH_HOME / ".state.lock"):
        state = models_state()
        news = [n for n in state["news"] if isinstance(n, dict) and n.get("key") and n.get("model")]
        if state["news"]:
            state["news"] = []
            write_json(MODELS_FILE, state)
    return news


def model_news_block():
    """The status block of newer models in use, each shown once; None without news."""
    news = model_news_take()
    if not news:
        return None
    block = status_block("Newer models in use (orch registry models)")
    for n in news:
        label, _, family = str(n["key"]).rpartition("/")
        status_row(block, "%s %s" % (scope_name(label), family), "now %s (was %s)" % (n["model"], n.get("was") or "?"))
    return block


def model_profile(provider, where):
    """The profile a run of this provider would use here; the built-in one when profiles cannot be read."""
    try:
        return resolve_profile(provider, where)
    except Exception:
        return SimpleNamespace(provider=provider, name="default", label=provider, explicit=False, data={})


def model_families_view(providers=None, refresh=True, force=False, where=None):
    """{provider: {label, entry, error, families: {family: resolution}}} for the providers with families (those of
    `providers` when given), each list read first when due (or forced)."""
    where = where or project_dir()
    out = {}
    for provider in MODEL_FAMILIES:
        if providers is not None and provider not in providers:
            continue
        prof = model_profile(provider, where)
        if getattr(prof, "name", None) == "off":
            out[provider] = {"label": prof.label, "off": True, "families": {}}
            continue
        entry, error = refresh_model_list(provider, prof, where, force) if refresh else (
            model_list_entry(models_state(), prof.label), None)
        state = models_state()
        fams = {f: resolve_model(provider, prof.label, f, state=state) for f in MODEL_FAMILIES[provider]}
        rec = models_state()["resolved"]          # as the resolutions above left it
        for f, info in fams.items():
            r = rec.get("%s/%s" % (prof.label, f))
            if isinstance(r, dict) and r.get("model") == split_variant(info["model"])[0] and r.get("was"):
                info["was"], info["changed_at"] = r["was"], r.get("changed_at")
        out[provider] = {"label": prof.label, "entry": entry, "error": error, "families": fams}
    return out


def model_list_text(provider, view):
    """'list from codex debug models, read 24.12 10:05 (2h ago)' / 'no list (why): unchecked'."""
    entry = view.get("entry") or {}
    read = parse_iso(entry.get("read_at"))
    failed = view.get("error") or entry.get("error")
    if read:
        text = "list from %s, read %s (%s)" % (entry.get("source") or MODEL_LIST_SOURCES[provider],
                                             read.strftime("%Y-%m-%d %H:%M"), human_delta(read))
        return text + ("; the last read failed: %s" % failed if failed else "")
    if model_lists_off():
        return "no list (model lists are off: ORCH_MODEL_LISTS): unchecked, the newest versions this plugin knows"
    return "no list%s: unchecked, the newest versions this plugin knows" % (" (%s)" % failed if failed else "")


def cmd_registry_models(a):
    view = model_families_view(refresh=True, force=a.refresh)
    print("Model families: a slot or --model naming a family runs its newest version; a full id (gpt-6.2-sol) pins it.")
    for provider, v in view.items():
        if v.get("off"):
            print("%s — off here (profile %s)" % (scope_name(v["label"]), v["label"]))
            continue
        print("%s — %s" % (scope_name(v["label"]), model_list_text(provider, v)))
        width = max(len(f) for f in v["families"])
        mwidth = max(len(i["model"]) for i in v["families"].values())
        for family, info in v["families"].items():
            note = ("the provider's own name" if info["how"] == "provider" else "unchecked" if info["how"] == "known"
                    else "")
            if info.get("was"):
                when = parse_iso(info.get("changed_at"))
                note = (note + "; " if note else "") + "was %s%s" % (
                    info["was"], " until " + when.strftime("%Y-%m-%d %H:%M") if when else "")
            print(("  %s  %s  %s" % (family.ljust(width), info["model"].ljust(mwidth), note)).rstrip())
    print("Moving by themselves: %s." % MODEL_MOVING_ALIASES)
    return 0
