# ───────────────────────── model families: the newest version by default ─────────────────────────
#
# Claude's aliases (opus, sonnet, haiku, fable) and DeepSeek's deepseek-flash follow the newest model by themselves.
# Codex names only versions, and so does DeepSeek Pro, so a registry slot or `orch run --model` may name a family
# instead: Codex luna, terra, sol, astra and DeepSeek deepseek-pro. orch runs the family's newest version the provider
# lists (the highest version number among its listed ids; 6.10 > 6.9), or the family's own name when the provider lists
# that itself. A full id (gpt-6.2-sol) is a pin and passes unchanged; so is a dated id (deepseek-v4.1-pro-1214), which
# is no member of the family. An effort the version does not support, or a profile's `models` that do not allow it,
# take the newest version that fits, and the run says so.
# The lists are read at most once a day, and only by commands that start processes or call the network anyway (orch run
# codex|deepseek, orch registry show|models), never by the status line or a hook: `codex debug models` (Codex answers
# from its catalog cache, $CODEX_HOME/models_cache.json, and refreshes it from OpenAI over the network with the
# account's login when it is a few minutes old) and DeepSeek's GET /models with the profile's key. ~/.lanewise/models.json
# keeps them per profile label, what each family last resolved to in a run, and the changes `orch status` has yet to
# show. Only `orch run` records a resolution: a query command never takes a run's notice.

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
DEEPSEEK_RUN_URL = "https://api.deepseek.com/anthropic"     # where DeepSeek runs go unless ORCH_DEEPSEEK_BASE_URL says
DEEPSEEK_MODELS_URL = "https://api.deepseek.com/models"


class ModelListError(Exception):
    """A model list could not be read. The text is safe to show and to store: it never contains a key."""


def model_lists_off():
    """ORCH_MODEL_LISTS=off: no list is read and none stored is used (families run the built-in table); a private
    session reads and uses none either."""
    return os.environ.get("ORCH_MODEL_LISTS", "").strip().lower() in ("off", "0", "no", "false") or private_lead()


def model_lists_off_why():
    """Why no list is read or used (model_lists_off): the private session, else ORCH_MODEL_LISTS."""
    return ("this session is private (orch launch local): it reads and uses no model list" if private_lead()
            else "model lists are off (ORCH_MODEL_LISTS)")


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
    deepseek-flash, an id of no family, a dated id)."""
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


def models_state(strict=False):
    """{lists: {label: entry}, resolved: {label/family: record}, news: [change]}; a missing or corrupt file reads
    as empty. An unreadable file raises when `strict` and reads as empty otherwise."""
    try:
        text = _read_text_retry(MODELS_FILE)
    except FileNotFoundError:
        data = {}
    except UnicodeError:
        data = {}
    except OSError:
        if strict:
            raise
        data = {}
    else:
        try:
            data = json.loads(text)
        except ValueError:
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
    codex.cmd wrapper."""
    exe, _ = find_codex()
    if exe and IS_WINDOWS and exe.lower().endswith((".cmd", ".bat")):
        native = sorted(Path(exe).parent.glob(
            "node_modules/@openai/codex/node_modules/@openai/codex-*/vendor/*/bin/codex.exe"))
        if native:
            return str(native[-1])
    return exe


def model_list_env(provider, prof, where):
    """The environment and the profile's adapter variables a run of this profile gets (worker_env: without the lead's,
    the operator's or other profiles' keys; the profile's own key under the adapter's secret name, its CODEX_HOME …)."""
    adapter = find_adapter(provider)
    directives = adapter_directives(adapter_head(adapter)) if adapter is not None else {}
    declared = directives.get("secrets", "").split()
    try:
        secret_env, remaining = profile_secret(prof, declared, where)
    except ProfileError as ex:
        raise ModelListError(str(ex))
    extra = profile_env(prof, directives)
    extra.update(secret_env)
    return worker_env(extra, secrets=fallback_secret_names(directives, remaining), where=where), extra


def close_job(job):
    """Windows: close a job handle of win_job (kill-on-close: whatever is left in it goes too)."""
    if job:
        try:
            import ctypes
            ctypes.WinDLL("kernel32").CloseHandle(ctypes.c_void_p(job))
        except Exception:
            pass


def codex_reasoning_levels(item):
    """The efforts a catalog entry lists (supported_reasoning_levels: [{effort, description}] or names), None without."""
    levels = item.get("supported_reasoning_levels")
    if not isinstance(levels, list):
        return None
    out = [str(x.get("effort") if isinstance(x, dict) else x).lower() for x in levels]
    return [x for x in out if x and x != "none"] or None


def codex_model_list(prof, where=None):
    """(ids, {id: efforts}) of `codex debug models`: the entries listed for the picker (visibility absent or "list"), run
    in the environment a run of the profile gets. The command takes no --profile (Codex refuses it there), so a
    profile's config layer does not apply to the list. Its process tree is stopped on a timeout, and anything it leaves
    behind when it ends, as `orch run` stops an adapter's."""
    import subprocess
    import threading
    exe = codex_exe()
    if not exe:
        raise ModelListError("the codex CLI is not found")
    env = model_list_env("codex", prof, where or project_dir())[0]
    detach = ({"creationflags": subprocess.CREATE_NEW_PROCESS_GROUP | 0x4} if IS_WINDOWS     # | CREATE_SUSPENDED
              else {"start_new_session": True})
    try:
        proc = subprocess.Popen(exe_command(exe) + ["debug", "models"], env=env, stdin=subprocess.DEVNULL,
                                stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, **detach)
    except OSError as ex:
        raise ModelListError("cannot run codex (%s)" % type(ex).__name__)
    job = win_job(proc) if IS_WINDOWS else None
    chunks = []
    reader = threading.Thread(target=lambda: chunks.append(proc.stdout.read()), daemon=True)
    reader.start()
    try:
        try:
            rc = proc.wait(timeout=MODEL_LIST_TIMEOUT)
        except subprocess.TimeoutExpired:
            raise ModelListError("codex debug models did not answer within %d s" % MODEL_LIST_TIMEOUT)
        reader.join(2)
    finally:
        kill_tree(proc, job, grace=1)        # the whole tree, also a helper that outlived codex
        close_job(job)
        reader.join(2)
        if not reader.is_alive():
            try:
                proc.stdout.close()
            except Exception:
                pass
    if rc:
        raise ModelListError("codex debug models failed (exit %d)" % rc)
    try:
        data = json.loads(b"".join(c for c in chunks if c).decode("utf-8", "replace"))
    except ValueError:
        raise ModelListError("codex debug models printed no JSON")
    models = data.get("models") if isinstance(data, dict) else data
    if not isinstance(models, list):
        raise ModelListError("codex debug models printed no model list")
    ids, efforts = [], {}
    for m in models:
        if not (isinstance(m, dict) and m.get("slug")):
            continue
        if str(m.get("visibility") or "list").lower() != "list":       # hide, none, …: not for the picker
            continue
        ids.append(str(m["slug"]))
        levels = codex_reasoning_levels(m)
        if levels:
            efforts[str(m["slug"])] = levels
    return ids, efforts


def loopback_host(host):
    host = (host or "").strip("[]").lower()
    return host == "localhost" or host == "::1" or bool(re.fullmatch(r"127(?:\.\d{1,3}){3}", host))


def deepseek_list_url(prof):
    """(url, None), or (None, why no list is read): ORCH_DEEPSEEK_MODELS_URL (https; http only for a loopback address),
    else DeepSeek's own, but only while runs go to DeepSeek: a key the runs send elsewhere (ORCH_DEEPSEEK_BASE_URL, a
    profile's base_url) goes nowhere else."""
    from urllib.parse import urlsplit
    url = (os.environ.get("ORCH_DEEPSEEK_MODELS_URL") or "").strip()
    if url:
        try:
            parts = urlsplit(url)
            host = parts.hostname
            ok = bool(host) and (parts.scheme == "https" or (parts.scheme == "http" and loopback_host(host)))
        except ValueError:
            ok = False
        return (url, None) if ok else (None, "ORCH_DEEPSEEK_MODELS_URL must be an https address (http only for a "
                                             "loopback one)")
    adapter = find_adapter("deepseek")
    directives = adapter_directives(adapter_head(adapter)) if adapter is not None else {}
    base = profile_env(prof, directives).get("ORCH_DEEPSEEK_BASE_URL") or os.environ.get("ORCH_DEEPSEEK_BASE_URL")
    if base and base.strip().rstrip("/") != DEEPSEEK_RUN_URL:
        return None, ("runs go to another endpoint (ORCH_DEEPSEEK_BASE_URL), so the key is not sent to DeepSeek's list; "
                      "ORCH_DEEPSEEK_MODELS_URL names one")
    return DEEPSEEK_MODELS_URL, None


def deepseek_model_list(prof, where):
    """(ids, {}) of DeepSeek's GET /models, asked with the key a run of this profile uses, where runs send it."""
    url, why = deepseek_list_url(prof)
    if not url:
        raise ModelListError(why)
    var = (prof.data.get("key") if prof.explicit else None) or "DEEPSEEK_API_KEY"
    key = balance_secret(str(var), load_secrets(where))
    if not key:
        raise ModelListError("no DeepSeek key (%s)" % var)
    try:
        data = balance_get(url, key, "DeepSeek")
    except BalanceError as ex:
        raise ModelListError(str(ex))
    items = data.get("data")
    if not isinstance(items, list):
        raise ModelListError("DeepSeek sent no model list")
    return [str(m["id"]) for m in items if isinstance(m, dict) and m.get("id")], {}


MODEL_LIST_SOURCES = {"codex": "codex debug models", "deepseek": "DeepSeek GET /models"}


def model_list_withheld(provider, prof):
    """Why this profile's list is not read at all (no request, no stored list used), else None."""
    return deepseek_list_url(prof)[1] if provider == "deepseek" else None


def refresh_model_list(provider, prof, where=None, force=False):
    """Read the provider's model list for this profile when it is due (or forced) → (entry, error of this attempt or
    None). Never raises and never blocks longer than the provider's timeout; a failure keeps the cached list. A list
    that must not be read (model_list_withheld) is dropped, so the families run the versions this plugin knows."""
    provider = (provider or "").lower()
    label = prof.label
    try:
        if provider not in MODEL_FAMILIES or model_lists_off() or os.environ.get("ORCH_WORKER"):
            return model_list_entry(models_state(), label), None
        withheld = model_list_withheld(provider, prof)
        with state_lock(ORCH_HOME / ".state.lock"):
            state = models_state(strict=True)
            entry = model_list_entry(state, label)
            if withheld:
                if entry.get("models") is not None or entry.get("error") != withheld:
                    entry = {"provider": provider, "error": withheld, "error_at": iso(now())}
                    state["lists"][label] = entry
                    write_json(MODELS_FILE, state)
                return entry, withheld
            if not force and not model_list_due(entry):
                return entry, None
            entry["tried_at"] = iso(now())          # runs started together do not all read it
            state["lists"][label] = entry
            write_json(MODELS_FILE, state)
    except Exception as ex:
        return {}, "the model list state is busy or unreadable (%s)" % type(ex).__name__
    error, got = None, None
    try:
        got = codex_model_list(prof, where) if provider == "codex" else deepseek_model_list(prof, where or project_dir())
    except ModelListError as ex:
        error = str(ex)
    except Exception as ex:
        error = "the model list could not be read (%s)" % type(ex).__name__
    try:
        with state_lock(ORCH_HOME / ".state.lock"):
            state = models_state(strict=True)
            entry = model_list_entry(state, label)
            if got is not None:
                entry.update(provider=provider, models=got[0], read_at=iso(now()), source=MODEL_LIST_SOURCES[provider])
                if got[1]:
                    entry["efforts"] = got[1]
                else:
                    entry.pop("efforts", None)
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


def model_record(provider, label, family, model, ran=None):
    """Note what a family's newest version is → (previous, model) when that is news (family_newer), else None. `ran`
    is the version the run took (default: model): only the newest one itself goes into the pending `news` of
    `orch status`. Writes only when it is something else than last time. Called by `orch run` alone."""
    key = "%s/%s" % (label, family)
    known = MODEL_FAMILY_KNOWN[provider][family]
    rec = models_state(strict=True)["resolved"].get(key)
    if (rec.get("model") if isinstance(rec, dict) else None) == model or (not isinstance(rec, dict) and model == known):
        return None
    with state_lock(ORCH_HOME / ".state.lock"):
        state = models_state(strict=True)
        rec = state["resolved"].get(key) if isinstance(state["resolved"].get(key), dict) else {}
        previous = rec.get("model") or known
        if previous == model:
            return None
        t = iso(now())
        state["resolved"][key] = {"model": model, "was": previous, "changed_at": t}
        news = family_newer(provider, family, model, previous)
        state["news"] = [n for n in state["news"] if not (isinstance(n, dict) and n.get("key") == key)]
        if news and (ran is None or split_variant(ran)[0].lower() == str(model).lower()):
            state["news"].append({"key": key, "model": model, "was": previous, "at": t})
        write_json(MODELS_FILE, state)
    return (previous, model) if news else None


def family_members(provider, family, listed):
    """The ids of `listed` that belong to the family, newest first: its own name, then its versions by number."""
    found = []
    for s in listed:
        s = str(s)
        if s.lower() == family:
            found.append(((1,), s))
        else:
            v = family_version(provider, family, s)
            if v:
                found.append(((0,) + v, s))
    return [s for _, s in sorted(found, reverse=True)]


def effort_supported(efforts, model, effort):
    """Whether a listed version supports the effort; a version the list gives no efforts for is taken to."""
    levels = efforts.get(model) if isinstance(efforts, dict) else None
    return not isinstance(levels, list) or str(effort).lower() in [str(x).lower() for x in levels]


def resolve_model(provider, label, model, record=True, state=None, effort=None, allow=None, entry=None):
    """What a run of `model` on this profile label runs → {model, requested, family, how, newest, note, read_at,
    changed}. how: 'pinned' (not a family: passes unchanged), 'list' (a listed version), 'provider' (the provider lists
    the family's name itself), 'unlisted' (the list has no member of the family) or 'known' (no list): those two run the
    newest version this plugin knows, unchecked. newest: the family's newest; the run takes the newest that the profile's
    `models` (allow) allow, else the newest version they name, and of those the newest that supports `effort` when the
    list gives efforts; note says why it is not the newest. changed: (previous, newest) when the family's newest moved
    up since the last run (recorded only with record=True: `orch run`). A [variant] suffix is kept."""
    provider = (provider or "").lower()
    out = {"model": model, "requested": model, "family": None, "how": "pinned", "read_at": None, "changed": None,
           "newest": None, "note": None}
    if not is_family(provider, model):
        return out
    base, variant = split_variant(model)
    family = base.lower()
    if entry is None:
        entry = model_list_entry(state or models_state(), label)
    listed = None if model_lists_off() or not isinstance(entry.get("models"), list) else entry["models"]
    members = family_members(provider, family, listed) if listed is not None else []
    if members:
        how = "provider" if members[0].lower() == family else "list"
    else:
        how = "unlisted" if listed is not None else "known"
        members = [MODEL_FAMILY_KNOWN[provider][family]]
    head, cands, why = members[0], members, []
    if allow:
        # a profile may name a version with the slot's variant (deepseek-v4-pro[1m]) or without it
        fits = [m for m in cands if model_allowed(m + variant, allow) or model_allowed(m, allow)]
        if not fits:            # the profile names versions none of which is listed: the newest of them, with its own
            pins = sorted(((family_version(provider, family, str(x)),) + split_variant(str(x)) for x in allow
                           if family_version(provider, family, str(x))), reverse=True)  # variant if the slot has none
            fits = [pins[0][1]] if pins else []
            if pins and not variant:
                variant = pins[0][2]
        if fits and fits[0] != cands[0]:
            why.append("the profile does not allow %s" % cands[0])
        cands = fits or cands   # none allowed: the profile refuses it (orch run)
    efforts = entry.get("efforts") if listed is not None else None
    if effort and isinstance(efforts, dict):
        fits = [m for m in cands if effort_supported(efforts, m, effort)]
        if fits and fits[0] != cands[0]:
            why.append("%s does not support effort %s" % (cands[0], effort))
            cands = fits
        elif not fits:
            why.append("no listed version supports effort %s" % effort)
    got = cands[0]
    out.update(model=got + variant, family=family, how=how, newest=head, note="; ".join(why) or None,
               read_at=entry.get("read_at") if how in ("list", "provider") else None, error=entry.get("error"))
    if record and how in ("list", "provider") and not model_lists_off():   # a list in use: the built-in version is
        try:                                                               # no move to note (nor is a list withheld)
            out["changed"] = model_record(provider, label, family, head, ran=got)
        except Exception:
            pass
    return out


def model_run_notes(provider, label, info):
    """The lines `orch run` prints about a family it resolved: a move to a newer version, a version other than the
    newest, a family the list does not name, an unchecked resolution."""
    if not info or not info.get("family"):
        return []
    out = []
    who = "%s %s" % (scope_name(label), info["family"])
    ran = split_variant(info["model"])[0]
    if info.get("changed"):
        was, new = info["changed"]
        why = "the provider's own name for it" if new.lower() == info["family"] else "the newest version the provider lists"
        if ran == new:
            out.append("orch: %s now runs %s (was %s): %s (orch registry models)" % (who, new, was, why))
        else:
            out.append("orch: %s: its newest is now %s (was %s): %s (orch registry models)" % (who, new, was, why))
    if info.get("note"):
        out.append("orch: %s → %s%s: %s" % (who, info["model"], ", not the newest " + info["newest"]
                                            if info.get("newest") and ran != info["newest"] else "", info["note"]))
    if info["how"] == "unlisted":
        out.append("orch: warning: %s lists no %s model: %s → %s, the newest this plugin knows, unchecked (orch "
                   "registry models)" % (scope_name(label), info["family"], who, info["model"]))
    elif info["how"] == "known":
        why = (model_lists_off_why() if model_lists_off() else
               "no model list from %s%s" % (scope_name(label), ": " + info["error"] if info.get("error") else ""))
        out.append("orch: %s → %s, unchecked: %s" % (who, info["model"], why))
    return out


def resolve_cached(provider, label, model, allow=None, effort=None, prof=None, entry=None):
    """A family resolved from what is stored, recording nothing (availability checks, launches); else `model`. A list
    withheld from the profile (`prof`, else the built-in one: model_list_withheld) is not used: the version this plugin
    knows, as with lists off."""
    try:
        if entry is None and is_family(provider, model) and model_list_withheld(
                (provider or "").lower(), prof or Profile((provider or "").lower(), "default", {}, "built-in", False)):
            entry = {}
        return resolve_model(provider, label, model, record=False, allow=allow, effort=effort, entry=entry)["model"]
    except Exception:
        return model


def model_news_take():
    """The families that moved to a newer version since `orch status` last showed it; taken (shown once)."""
    if not models_state()["news"]:
        return []
    with state_lock(ORCH_HOME / ".state.lock"):
        state = models_state(strict=True)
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


def model_profile(provider, where, name=None):
    """The profile a run of this provider would use here (`name`: --profile); None when it is off or profiles are
    unreadable."""
    try:
        prof = resolve_profile(provider, where, name)
    except Exception:
        return None
    return None if prof.name == "off" else prof


def model_families_view(providers=None, refresh=True, force=False, where=None):
    """{provider: {provider, label, entry, error, allow, profile, families: {family: resolution}}} for the providers
    with families (those of `providers` when given), each list read first when due (or forced). Nothing is recorded:
    the move to a newer version is the next run's to say. A provider whose profile is off gets {off}, one whose profiles
    cannot be read {profile_error}: no list is read for either."""
    where = where or project_dir()
    out = {}
    for provider in MODEL_FAMILIES:
        if providers is not None and provider not in providers:
            continue
        try:
            prof = resolve_profile(provider, where)
        except Exception as ex:
            out[provider] = {"provider": provider, "label": provider, "families": {},
                             "profile_error": str(ex) or type(ex).__name__}
            continue
        if prof.name == "off":
            out[provider] = {"provider": provider, "label": prof.label, "off": True, "families": {}}
            continue
        entry, error = refresh_model_list(provider, prof, where, force) if refresh else (
            model_list_entry(models_state(), prof.label), None)
        allow = prof.data.get("models") or None
        fams = {f: resolve_model(provider, prof.label, f, record=False, entry=entry, allow=allow)
                for f in MODEL_FAMILIES[provider]}
        rec = models_state()["resolved"]          # what the last runs recorded
        for f, info in fams.items():
            r = rec.get("%s/%s" % (prof.label, f))
            ran = split_variant(info["model"])[0]
            if isinstance(r, dict) and r.get("model") == info["newest"] and ran == info["newest"] and r.get("was"):
                info["was"], info["changed_at"] = r["was"], r.get("changed_at")
        out[provider] = {"provider": provider, "label": prof.label, "entry": entry, "error": error, "allow": allow,
                         "families": fams, "profile": prof}
    return out


def model_list_text(provider, view):
    """'list from codex debug models, read 24.12 10:05 (2h ago)' / 'no list (why): unchecked'."""
    if private_lead():
        return "no list (this session is private: orch launch local): unchecked, the newest versions this plugin knows"
    if model_lists_off():
        return "no list (model lists are off: ORCH_MODEL_LISTS): unchecked, the newest versions this plugin knows"
    entry = view.get("entry") or {}
    read = parse_iso(entry.get("read_at"))
    failed = view.get("error") or entry.get("error")
    if read and isinstance(entry.get("models"), list):
        text = "list from %s, read %s (%s)" % (entry.get("source") or MODEL_LIST_SOURCES[provider],
                                             read.strftime("%Y-%m-%d %H:%M"), human_delta(read))
        return text + ("; the last read failed: %s" % failed if failed else "")
    return "no list%s: unchecked, the newest versions this plugin knows" % (" (%s)" % failed if failed else "")


def cmd_registry_models(a):
    view = model_families_view(refresh=True, force=a.refresh)
    print("Model families: a slot or --model naming a family runs its newest version; a full id (gpt-6.2-sol) pins it.")
    for provider, v in view.items():
        if v.get("profile_error"):
            print("%s — PROFILE_ERROR: %s: no list read" % (scope_name(provider), v["profile_error"]))
            continue
        if v.get("off"):
            print("%s — off here (profile %s)" % (scope_name(v["label"]), v["label"]))
            continue
        print("%s — %s" % (scope_name(v["label"]), model_list_text(provider, v)))
        width = max(len(f) for f in v["families"])
        mwidth = max(len(i["model"]) for i in v["families"].values())
        for family, info in v["families"].items():
            note = {"provider": "the provider's own name", "known": "unchecked",
                    "unlisted": "not listed: %s lists no %s model, unchecked" % (scope_name(v["label"]), family)
                    }.get(info["how"], "")
            if info.get("note"):
                note = (note + "; " if note else "") + info["note"]
            if info.get("was"):
                when = parse_iso(info.get("changed_at"))
                note = (note + "; " if note else "") + "was %s%s" % (
                    info["was"], " until " + when.strftime("%Y-%m-%d %H:%M") if when else "")
            print(("  %s  %s  %s" % (family.ljust(width), info["model"].ljust(mwidth), note)).rstrip())
        missing = [f for f, i in v["families"].items() if i["how"] == "unlisted"]
        if missing:
            print("  warning: the list has no %s model: %s run%s the newest version this plugin knows" % (
                " or ".join(missing), ", ".join(missing), "s" if len(missing) == 1 else ""))
    print("Moving by themselves: %s." % MODEL_MOVING_ALIASES)
    return 0
