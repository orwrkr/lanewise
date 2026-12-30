# ───────────────────────── Telegram: what needs the user, on the phone (orch telegram) ─────────────────────────
#
# Off by default. Anthropic's Telegram channel plugin runs one bot per session and sends only what the model passes to
# its reply tool; Lanewise adds its own outbound messages through the same or another bot, per project
# (~/.lanewise/telegram.json, keyed like the heartbeat entries): a turn digest at Stop, "the session waits for you"
# (a question dialog, a permission prompt, an idle session), the changes the hooks already detect, and a pinned status
# message edited in place. The settings hold the NAME of the variable with the bot token (environment, then the
# secrets files), or the channel plugin's own folder whose .env holds it; the token is never stored, printed or
# logged, and every error text is scrubbed of it.
# Hooks never wait on the network: they append to the outbox in ~/.lanewise/telegram_state.json and start one
# detached `orch telegram flush --quiet --wait` when none runs. The flusher holds .telegram-flush.lock for its life (the
# OS drops it when the process dies); with --wait it stays while a pinned update is held back by pinned_min. It reads the outbox under the home lock, sends with the lock released, and records
# the outcome under the lock again. It releases its own lock while it still holds the home lock and has found nothing
# left to send, and a hook checks that lock while it holds the home lock: so what a hook queues is either seen by the
# running flusher or starts a new one. A waiting flusher retries failures and drops them after
# TELEGRAM_ATTEMPTS attempts or TELEGRAM_MAX_AGE seconds; the last error stays for `orch telegram status`.
# The pinned status is queued at Stop, with an event, and during a turn by a tool call once pinned_min minutes passed
# (telegram_midturn); the project's `midturn` in the state is when a tool call last did so.

TELEGRAM_FILE = ORCH_HOME / "telegram.json"
TELEGRAM_STATE_FILE = ORCH_HOME / "telegram_state.json"
TELEGRAM_FLUSH_LOCK = ORCH_HOME / ".telegram-flush.lock"
TELEGRAM_API = "https://api.telegram.org"
TELEGRAM_TIMEOUT = 10             # seconds a Bot API call may take
TELEGRAM_MAX_CHARS = 4096         # Telegram's limit for one message
TELEGRAM_ATTEMPTS = 5             # a failing entry is dropped after this many attempts …
TELEGRAM_RETRY_DELAYS = (15, 30, 60, 120)
TELEGRAM_MAX_AGE = 3600           # … or once it is this many seconds old (a pinned status is rebuilt: no age)
TELEGRAM_OUTBOX_CAP = 200         # the oldest entries go first past this
TELEGRAM_REPLIED_DAYS = 7         # a session's reply mark is forgotten after this
TELEGRAM_PINNED_RENEW = 86400     # a pinned status message this many seconds old is replaced by a new one
TELEGRAM_FLUSH_POLL = 5           # seconds between checks while a pinned update is throttled
TELEGRAM_CHANNEL_UNSET = object()
TELEGRAM_CHANNEL_LIVE = TELEGRAM_CHANNEL_UNSET
TELEGRAM_FIELDS = ("enabled", "key", "channel_dir", "chat", "label", "digest", "digest_max", "waiting", "status",
                   "pinned_min")
TELEGRAM_DEFAULTS = {"enabled": False, "key": None, "channel_dir": None, "chat": None, "label": None, "digest": True,
                     "digest_max": 3500, "waiting": "auto", "status": "change,pinned", "pinned_min": 5}
TELEGRAM_WAITING = ("question", "permission", "idle")
TELEGRAM_STATUS = ("line", "change", "pinned", "ask")
TELEGRAM_KINDS = ("digest", "waiting", "change", "pinned", "text")
TELEGRAM_REPLY_TOOL = re.compile(r"^mcp__.*telegram.*__reply$")
TELEGRAM_ONLY_EVENTS = ("pre-tool",)          # hook events that do nothing but queue for Telegram
TELEGRAM_PERMISSION_TYPES = ("permission_prompt", "worker_permission_prompt")
TELEGRAM_DIGEST_MORE = "… (the rest is in the terminal)"
TELEGRAM_BOT_TOKEN_RE = re.compile(r"(?<![0-9])[0-9]{6,12}:[A-Za-z0-9_-]{30,}")
TELEGRAM_SK_RE = re.compile(r"(?<![A-Za-z0-9])sk-[A-Za-z0-9_-]{16,}")


class TelegramError(Exception):
    """A Bot API call failed. The text is safe to show and to store: it never contains the token."""
    def __init__(self, message, description="", status=None, retry_after=None):
        Exception.__init__(self, message)
        self.description = description or ""
        self.status = status
        self.retry_after = retry_after


def telegram_off():
    """ORCH_TELEGRAM=off|0|no|false: nothing is sent and nothing is queued (the self-test sets it). Never from a private
    session (orch launch local), which sets it off too."""
    return (os.environ.get("ORCH_TELEGRAM") or "").strip().lower() in ("off", "0", "no", "false") or private_lead()


def telegram_project(where=None):
    """(key, root) of a directory's project: the key heartbeat entries use, and the main working tree."""
    root = project_root(Path(where).resolve() if where else project_dir())
    return canon_path(root), root


def telegram_settings():
    """The settings file; StateError when it cannot be read (the CLI reports it, hooks stay silent)."""
    data = read_json(TELEGRAM_FILE, {})
    projects = data.get("projects", {})
    if not isinstance(projects, dict) or any(not isinstance(v, dict) for v in projects.values()):
        raise StateError("cannot read %s: invalid projects" % TELEGRAM_FILE)
    data["projects"] = projects
    return data


def telegram_save(data):
    data["_readme"] = ("Lanewise Telegram settings per project: orch telegram setup|set|on|off|remove|status. "
                       "`key` is the NAME of the variable holding the bot token, or `channel_dir` the channel "
                       "plugin's folder whose .env holds it; never the token.")
    data.setdefault("version", 1)
    write_json(TELEGRAM_FILE, data)


def telegram_state():
    """{outbox: [entry], projects: {key: {last, last_error, pinned, midturn}}, replied: {sid: time}}; a corrupt file is
    preserved as .corrupt and starts empty (it holds only queued messages and send results)."""
    data = read_json(TELEGRAM_STATE_FILE, {}, recover_corrupt=True)
    out = data if isinstance(data, dict) else {}
    out["outbox"] = [e for e in out.get("outbox") or [] if isinstance(e, dict) and e.get("id")] \
        if isinstance(out.get("outbox"), list) else []
    for k in ("projects", "replied"):
        out[k] = out[k] if isinstance(out.get(k), dict) else {}
    return out


def telegram_effective(entry, root):
    """The project's settings with the defaults filled in; the label defaults to the project folder's name."""
    cfg = dict(TELEGRAM_DEFAULTS)
    cfg.update({k: v for k, v in (entry or {}).items() if k in TELEGRAM_FIELDS and v is not None})
    if not cfg.get("label"):
        cfg["label"] = Path(str(root)).name or "Claude Code"
    return cfg


def telegram_claude_cmdline(pid):
    """Read a process's launch arguments, or None when unavailable. Never raises."""
    try:
        if IS_WINDOWS:
            import ctypes
            from ctypes import wintypes
            kernel = ctypes.WinDLL("kernel32", use_last_error=True)
            ntdll = ctypes.WinDLL("ntdll")
            shell = ctypes.WinDLL("shell32", use_last_error=True)
            kernel.OpenProcess.argtypes = [wintypes.DWORD, wintypes.BOOL, wintypes.DWORD]
            kernel.OpenProcess.restype = wintypes.HANDLE
            kernel.CloseHandle.argtypes = [wintypes.HANDLE]
            kernel.LocalFree.argtypes = [ctypes.c_void_p]
            kernel.LocalFree.restype = ctypes.c_void_p
            ntdll.NtQueryInformationProcess.argtypes = [wintypes.HANDLE, wintypes.ULONG, ctypes.c_void_p,
                                                        wintypes.ULONG, ctypes.POINTER(wintypes.ULONG)]
            ntdll.NtQueryInformationProcess.restype = ctypes.c_long
            shell.CommandLineToArgvW.argtypes = [wintypes.LPCWSTR, ctypes.POINTER(ctypes.c_int)]
            shell.CommandLineToArgvW.restype = ctypes.POINTER(wintypes.LPWSTR)
            handle = kernel.OpenProcess(0x1000, False, pid)
            if not handle:
                return None
            try:
                size = 1024
                while size <= 1024 * 1024:
                    buf = ctypes.create_string_buffer(size)
                    needed = wintypes.ULONG()
                    status = ntdll.NtQueryInformationProcess(handle, 60, buf, size, ctypes.byref(needed))
                    if status & 0xffffffff == 0xc0000004:
                        size = max(size * 2, needed.value)
                        continue
                    if status != 0:
                        return None
                    class UnicodeString(ctypes.Structure):
                        _fields_ = [("Length", wintypes.USHORT), ("MaximumLength", wintypes.USHORT),
                                    ("Buffer", ctypes.c_void_p)]
                    value = UnicodeString.from_buffer(buf)
                    command = ctypes.wstring_at(value.Buffer, value.Length // 2)
                    count = ctypes.c_int()
                    argv = shell.CommandLineToArgvW(command, ctypes.byref(count))
                    if not argv:
                        return None
                    try:
                        return [argv[i] for i in range(count.value)]
                    finally:
                        kernel.LocalFree(argv)
                return None
            finally:
                kernel.CloseHandle(handle)
        if sys.platform.startswith("linux"):
            data = Path("/proc/%d/cmdline" % pid).read_bytes()
            return [os.fsdecode(x) for x in data.split(b"\0") if x] if data else None
        import shlex
        import subprocess
        command = subprocess.check_output(["ps", "-o", "command=", "-p", str(pid)],
                                          timeout=2, stderr=subprocess.DEVNULL).decode(errors="replace").strip()
        if not command:
            return None
        try:
            return shlex.split(command)
        except ValueError:
            return command.split()
    except Exception:
        return None


def telegram_channel_live():
    """Whether this Claude Code process was launched with a Telegram channel, or None if unknown."""
    global TELEGRAM_CHANNEL_LIVE
    if TELEGRAM_CHANNEL_LIVE is TELEGRAM_CHANNEL_UNSET:
        try:
            pid = int(os.environ.get("CLAUDE_PID", ""))
            args = telegram_claude_cmdline(pid)
        except (ValueError, TypeError):
            args = None
        result = None if args is None else False
        active = False
        for arg in args or []:
            name, sep, value = arg.partition("=")
            if name in ("--channels", "--dangerously-load-development-channels"):
                active = True
                values = [value] if sep else []
            elif arg.startswith("-"):
                active, values = False, []
            else:
                values = [arg] if active else []
            if any("telegram" in item.lower() for v in values for item in v.split(",")):
                result = True
                break
        TELEGRAM_CHANNEL_LIVE = result
    return TELEGRAM_CHANNEL_LIVE


def telegram_waiting_modes(cfg):
    """`auto` includes permission unless the channel is live in this session."""
    w = str(cfg.get("waiting") or "auto")
    if w == "auto":
        return ["question"] + ([] if telegram_channel_live() is True else ["permission"])
    return [] if w == "none" else [x for x in TELEGRAM_WAITING if x in w.split(",")]


def telegram_status_modes(cfg):
    s = str(cfg.get("status") if cfg.get("status") is not None else TELEGRAM_DEFAULTS["status"])
    return [] if s == "none" else [x for x in TELEGRAM_STATUS if x in s.split(",")]


def telegram_list_value(field, raw, allowed, extra):
    v = raw.lower().replace(" ", "")
    if v in extra:
        return v
    items = [x for x in v.split(",") if x]
    bad = [x for x in items if x not in allowed]
    if bad or not items:
        raise SystemExit("orch: %s takes %s, or a comma list of %s" % (field, " or ".join(extra), ", ".join(allowed)))
    return ",".join(x for x in allowed if x in items)


def parse_telegram_value(field, raw):
    """CLI text → stored value; '' restores the default (None). Refuses what the settings cannot hold."""
    if field not in TELEGRAM_FIELDS:
        raise SystemExit("orch: unknown Telegram setting %r (settings: %s)" % (field, ", ".join(TELEGRAM_FIELDS)))
    raw = raw.strip()
    if raw == "":
        return None
    if field in ("enabled", "digest"):
        v = raw.lower()
        if v in ("on", "yes", "true", "1"):
            return True
        if v in ("off", "no", "false", "0"):
            return False
        raise SystemExit("orch: %s=on|off" % field)
    if field == "key":
        if not VAR_RE.fullmatch(raw):
            raise SystemExit("orch: key takes the NAME of the variable holding the bot token (e.g. TG_TOKEN_WORK), "
                             "not the token itself: %s" % key_line_hint("NAME"))
        return raw
    if field == "channel_dir":
        path = Path(local_path(raw)).expanduser().resolve()
        if not path.is_dir():
            raise SystemExit("orch: channel_dir takes the channel plugin's state folder, which must exist: %s" % path)
        return str(path)
    if field == "chat":
        if not re.fullmatch(r"-?[0-9]{1,20}", raw):
            raise SystemExit("orch: chat takes the numeric chat ID (your Telegram user ID for a private chat)")
        return raw
    if field == "label":
        label = " ".join(raw.split())
        if len(label) > 40:
            raise SystemExit("orch: label is a short prefix: at most 40 characters")
        return label
    if field in ("digest_max", "pinned_min"):
        lo, hi = (200, 4000) if field == "digest_max" else (1, 120)
        if not raw.isdigit() or not lo <= int(raw) <= hi:
            raise SystemExit("orch: %s must be a whole number %d–%d%s" % (
                field, lo, hi, " (characters)" if field == "digest_max" else " (minutes)"))
        return int(raw)
    if field == "waiting":
        return telegram_list_value(field, raw, TELEGRAM_WAITING, ("auto", "none"))
    return telegram_list_value(field, raw, TELEGRAM_STATUS, ("none",))


def telegram_has_bot(entry):
    """A project is configured with a bot when it names the token's variable or the channel plugin's folder."""
    entry = entry or {}
    return bool(entry.get("key") or entry.get("channel_dir"))


def telegram_token(cfg, root):
    """The bot token: the variable `key` (the environment first, then the secrets files), or the channel plugin's
    `TELEGRAM_BOT_TOKEN` from the .env in `channel_dir` (never the process environment). Never shown."""
    var = cfg.get("key")
    if var:
        return os.environ.get(var) or load_secrets(root).get(var)
    channel = cfg.get("channel_dir")
    if channel:
        try:
            return parse_env_text(Path(channel, ".env").read_text(encoding="utf-8-sig")).get("TELEGRAM_BOT_TOKEN")
        except (OSError, UnicodeDecodeError):
            return None
    return None


def telegram_bot_where(cfg, root):
    """'environment', 'secrets.env', 'project secrets.env', "the channel plugin's .env", or None. Never a value."""
    var = cfg.get("key")
    if var:
        origin = key_origin(var, root)
        if origin is None:
            return None
        if origin == "environment":
            return "environment"
        return "secrets.env" if origin == str(SECRETS_FILE) else "project secrets.env"
    if cfg.get("channel_dir"):
        return "the channel plugin's .env" if telegram_token(cfg, root) else None
    return None


def telegram_bot_text(cfg, root):
    """Where the bot token comes from — never its value; says what is missing when it is not found."""
    var = cfg.get("key")
    if var:
        where = telegram_bot_where(cfg, root)
        if where:
            return "bot token from %s (found in %s)" % (var, where)
        return "bot token from %s — NOT found: %s (or set it in the environment)" % (var, key_line_hint(var, root))
    channel = cfg.get("channel_dir")
    if channel:
        if telegram_token(cfg, root):
            return "bot token: the channel plugin's bot (its .env in %s)" % channel
        return ("bot token: the channel plugin's bot (%s) — NOT found: no TELEGRAM_BOT_TOKEN line in its .env; "
                "set the bot up there with /telegram:configure" % channel)
    return "bot token: none set"


def telegram_mask(text, token=None, root=None):
    """Every value of the secrets files (the project's too) and the bot token (8 characters or more), any bot token and
    sk-… key → '…'."""
    values = {v for v in load_secrets(root).values() if len(v) >= 8}
    if token and len(token) >= 8:
        values.add(token)
    for v in sorted(values, key=len, reverse=True):
        text = text.replace(v, "…")
    return TELEGRAM_SK_RE.sub("…", TELEGRAM_BOT_TOKEN_RE.sub("…", text))


def telegram_scrub(text, token):
    text = str(text)
    if token:
        text = text.replace(token, "…")
    return TELEGRAM_BOT_TOKEN_RE.sub("…", text)


def telegram_len(text):
    """The length Telegram counts: UTF-16 code units (an emoji is two)."""
    return len(text) + sum(1 for c in text if c > "\uffff")


def telegram_cut(text, limit, more="…"):
    """Plain text cut to at most `limit` UTF-16 units, `more` at its end."""
    if telegram_len(text) <= limit:
        return text
    room, end = limit - telegram_len(more), 0
    for c in text:
        room -= telegram_len(c)
        if room < 0:
            break
        end += 1
    return text[:end].rstrip() + more


def telegram_text(label, body, token=None, root=None):
    """What is sent: '<label>: <body>', secrets masked, at most 4096 characters as Telegram counts."""
    body = telegram_mask(str(body), token, root)
    return telegram_cut("%s: %s" % (label, body) if label else body, TELEGRAM_MAX_CHARS)


def telegram_html(text):
    """Convert a conservative subset of Markdown to Telegram's supported HTML."""
    import html

    def inline(line):
        # A match cannot cross a code span; unsupported or ambiguous syntax stays literal.
        pattern = re.compile(r'`([^`\n]+)`|\[([^\]\n]+)\]\((https?://[^\s()]+)\)|'
                             r'\*\*([^*`\n]+)\*\*|~~([^~`\n]+)~~|'
                             r'(?<![\w*])\*([^*`\s](?:[^*`\n]*?[^*`\s])?)\*(?![\w*])')
        parts = []
        pos = 0
        for match in pattern.finditer(line):
            parts.append(html.escape(line[pos:match.start()], quote=False))
            code, label, url, bold, strike, italic = match.groups()
            if code is not None:
                parts.append('<code>' + html.escape(code, quote=False) + '</code>')
            elif label is not None:
                parts.append('<a href="' + html.escape(url, quote=True) + '">' +
                             html.escape(label, quote=False) + '</a>')
            else:
                tag, value = (('b', bold) if bold is not None else ('s', strike) if strike is not None
                              else ('i', italic))
                parts.append('<%s>%s</%s>' % (tag, html.escape(value, quote=False), tag))
            pos = match.end()
        parts.append(html.escape(line[pos:], quote=False))
        return ''.join(parts)

    lines = text.splitlines(keepends=True)
    out = []
    i = 0
    while i < len(lines):
        line = lines[i]
        fence = re.match(r'^```([^\r\n]*)', line)
        if fence:
            language = fence.group(1).strip()
            i += 1
            block = []
            while i < len(lines) and not lines[i].startswith('```'):
                block.append(lines[i])
                i += 1
            if i < len(lines):
                i += 1
            code = html.escape(''.join(block), quote=False)
            if language and re.fullmatch(r'[A-Za-z0-9_+-]+', language):
                code = '<code class="language-%s">%s</code>' % (language, code)
            out.append('<pre>' + code + '</pre>')
            if i < len(lines):
                out.append('\n')
            continue
        if line.startswith('|'):
            block = []
            while i < len(lines) and lines[i].startswith('|'):
                block.append(lines[i])
                i += 1
            out.append('<pre>' + html.escape(''.join(block).rstrip('\r\n'), quote=False) + '</pre>')
            if i < len(lines):
                out.append('\n')
            continue
        ending = '\n' if line.endswith('\n') else ''
        content = line.rstrip('\r\n')
        heading = re.match(r'^#{1,6} (.*)$', content)
        if heading:
            out.append('<b>' + inline(heading.group(1)) + '</b>' + ending)
        else:
            content = re.sub(r'^(\s*)[-*] ', r'\1• ', content)
            out.append(inline(content) + ending)
        i += 1
    return ''.join(out)


def telegram_description(raw):
    try:
        data = json.loads(raw.decode("utf-8", "replace"))
    except (ValueError, AttributeError):
        return ""
    return str(data.get("description") or "") if isinstance(data, dict) else ""


def telegram_retry_after(data):
    params = data.get("parameters") if isinstance(data, dict) else None
    value = params.get("retry_after") if isinstance(params, dict) else None
    return min(value, 120) if type(value) is int and value >= 0 else None


def telegram_call(token, method, payload):
    """POST `payload` as JSON to <base>/bot<token>/<method> → the answer's `result`. Every failure is a TelegramError
    with the token scrubbed out; a redirect is never followed (it would carry the token on)."""
    import socket
    import urllib.error
    import urllib.request

    class NoRedirect(urllib.request.HTTPRedirectHandler):
        def redirect_request(self, *args, **kwargs):
            return None
    base = (os.environ.get("ORCH_TELEGRAM_API") or TELEGRAM_API).rstrip("/")
    try:            # a malformed address raises with the whole URL, token included, in its message: never shown
        req = urllib.request.Request("%s/bot%s/%s" % (base, token, method),
                                     data=json.dumps(payload, ensure_ascii=False).encode("utf-8"), method="POST",
                                     headers={"Content-Type": "application/json", "Accept": "application/json",
                                              "User-Agent": "orch"})
    except ValueError:
        raise TelegramError("the Telegram API address is not a usable URL (ORCH_TELEGRAM_API)")
    try:
        with urllib.request.build_opener(NoRedirect).open(req, timeout=TELEGRAM_TIMEOUT) as r:
            raw = r.read(65536)
    except urllib.error.HTTPError as ex:
        try:
            raw = ex.read(65536)
            desc = telegram_description(raw)
            retry_after = telegram_retry_after(json.loads(raw.decode("utf-8", "replace")))
        except Exception:
            desc = ""
            retry_after = None
        desc = telegram_scrub(desc, token)
        raise TelegramError("Telegram answered HTTP %d%s" % (ex.code, (": " + desc) if desc else ""),
                            desc, ex.code, retry_after)
    except urllib.error.URLError as ex:
        if isinstance(ex.reason, (socket.timeout, TimeoutError)):
            raise TelegramError("Telegram did not answer within %d s" % TELEGRAM_TIMEOUT)
        raise TelegramError("cannot reach Telegram (%s)" % type(ex.reason).__name__)
    except (socket.timeout, TimeoutError):
        raise TelegramError("Telegram did not answer within %d s" % TELEGRAM_TIMEOUT)
    except Exception as ex:
        raise TelegramError("no usable answer from Telegram (%s)" % type(ex).__name__)
    try:
        data = json.loads(raw.decode("utf-8"))
    except ValueError:
        raise TelegramError("Telegram sent an answer that is not JSON")
    if not isinstance(data, dict):
        raise TelegramError("Telegram sent an unexpected answer")
    if not data.get("ok"):
        desc = telegram_scrub(str(data.get("description") or ""), token)
        raise TelegramError("Telegram refused %s: %s" % (method, desc or "error %s" % data.get("error_code")),
                            desc, data.get("error_code"), telegram_retry_after(data))
    return data.get("result")


def telegram_markdown(text, label=None):
    """`text` as Telegram HTML, its '<label>: ' prefix escaped and left unformatted."""
    import html as html_module
    prefix = "%s: " % label if label else ""
    if prefix and text.startswith(prefix):
        return html_module.escape(prefix, quote=False) + telegram_html(text[len(prefix):])
    return telegram_html(text)


def telegram_post(token, method, payload, plain):
    """telegram_call; a payload whose HTML Telegram cannot parse is sent once more as the `plain` text."""
    try:
        return telegram_call(token, method, payload)
    except TelegramError as ex:
        if not ("parse_mode" in payload and ex.status == 400 and re.search(r"pars\w*\s+entit", ex.description, re.I)):
            raise
        payload = dict(payload, text=plain)
        del payload["parse_mode"]
        return telegram_call(token, method, payload)


def telegram_send(token, chat, text, silent=False, html=False, label=None, formatted=None):
    """sendMessage with optional HTML, link previews off → the new message's ID. `formatted`: HTML that is ready
    (a status), `text` then being its plain form."""
    if formatted is None and html:
        formatted = telegram_markdown(text, label)
    payload = {"chat_id": chat, "text": text if formatted is None else formatted,
               "link_preview_options": {"is_disabled": True}}
    if formatted is not None:
        payload["parse_mode"] = "HTML"
    if silent:
        payload["disable_notification"] = True
    result = telegram_post(token, "sendMessage", payload, text)
    return result.get("message_id") if isinstance(result, dict) else None


# ───────────── the status text: what the status line shows, from saved state ─────────────

def telegram_claude_block(where):
    """The Claude subscription's block with its offers; None where the lead bills an API key."""
    if session_paid_via(where) == "api":
        return None
    mode, block = claude_block(where)
    return block if mode == "api" else promo_block("claude", block)


def telegram_codex_block(where):
    """The Codex subscription's block with its offers; None where Codex is off or bills to a key."""
    _, block = codex_block(where)
    return promo_block("codex", block) if block or codex_reserve(where) is not None else None


def telegram_status_text(where, sid=None, transcript=None):
    """The status as Telegram HTML, from the blocks `orch status` renders: Claude (with the pause), the plan credits,
    Codex, the API keys, the work and idle time of the day (when it is on: it may take seconds, so this runs in the
    flusher or a command, never in a hook), this session's tokens, and which to spend first when both the Claude week
    and the plan credits would expire."""
    blocks = [quietly(telegram_claude_block, where)]
    pause = quietly(watch_pause_line, sid)
    if pause:
        blocks.append(status_block(pause))
    blocks += quietly(credits_blocks, where) or []
    blocks.append(quietly(telegram_codex_block, where))
    blocks.append(quietly(api_keys_block, where))
    blocks.append(quietly(status_day_block, where))
    counters = session_counters(sid, transcript, where)
    if counters:
        session = status_block("Session in/out")
        for _, name, tokens in counters:
            status_row(session, "", "%s %s" % (name, tokens))
        blocks.append(session)
    both = quietly(both_surplus, where)
    if both:
        blocks.append(both[1])
    return status_html(blocks, lambda text: telegram_mask(text, root=where)) or "no status data yet"


def telegram_status_message(label, markup, token=None, root=None, limit=TELEGRAM_MAX_CHARS):
    """(HTML, plain text) of a status message: '<label>: ' before it, secrets masked, lines dropped from the end
    past Telegram's limit (in UTF-16 units, as Telegram counts), the last line cut where it alone is too long; a tag
    left open by the cut (a <pre> over several lines) is closed."""
    import html
    lines = telegram_mask(str(markup), token, root).split("\n")
    if label:
        lines[0] = "%s: %s" % (html.escape(label, quote=False), lines[0])
    text = "\n".join(lines)
    if telegram_len(text) > limit:
        budget = limit - 20                              # room for closing tags and the trailing …
        while len(lines) > 1 and telegram_len("\n".join(lines)) > budget:
            lines.pop()
        if telegram_len(lines[-1]) > budget:
            lines[-1] = telegram_html_cut(lines[-1], budget)
        text = telegram_close_tags("\n".join(lines)) + "\n…"
    return text, status_plain(text)


def telegram_html_cut(line, limit):
    """`line` cut to at most `limit` UTF-16 units, leaving no tag or entity incomplete."""
    if telegram_len(line) <= limit:
        return line
    cut, used = 0, 0
    for m in re.finditer(r"<[^>]*>|&[a-zA-Z]+;|&#\d+;|.", line, re.S):
        n = telegram_len(m.group(0))
        if used + n > limit:
            break
        used += n
        cut = m.end()
    return line[:cut]


def telegram_close_tags(markup):
    """`markup` with the tags it leaves open closed, innermost first. Our own HTML only: a literal < is escaped."""
    stack = []
    for m in re.finditer(r"<(/?)([a-z]+)[^>]*>", markup):
        if not m.group(1):
            stack.append(m.group(2))
        elif m.group(2) in stack:
            del stack[len(stack) - 1 - stack[::-1].index(m.group(2)):]
    return markup + "".join("</%s>" % tag for tag in reversed(stack))


# ───────────── queueing (hooks) ─────────────

def telegram_entry(kind, key, root, text=None, sid=None, transcript=None):
    e = {"id": "%x-%s" % (time.time_ns(), os.urandom(3).hex()), "t": iso(now()), "project": key, "dir": str(root),
         "kind": kind, "attempts": 0}
    if text is not None:
        e["text"] = text
    if sid:
        e["sid"] = str(sid)
    if transcript:
        e["transcript"] = str(transcript)
    return e


def telegram_flusher_running():
    """True while a flusher holds its lock. Called with the home lock held (see the head of this part)."""
    try:
        with state_lock(TELEGRAM_FLUSH_LOCK, wait=0):
            return False
    except StateError:
        return True


def telegram_spawn_flusher():
    """Start `orch telegram flush --quiet --wait` detached. Never raises."""
    if telegram_off() or os.environ.get("ORCH_WORKER"):
        return
    try:
        import subprocess
        kw = {"stdin": subprocess.DEVNULL, "stdout": subprocess.DEVNULL, "stderr": subprocess.DEVNULL, "close_fds": True}
        if IS_WINDOWS:
            kw["creationflags"] = 0x00000008 | 0x00000200 | 0x08000000   # DETACHED_PROCESS | NEW_PROCESS_GROUP | NO_WINDOW
        else:
            kw["start_new_session"] = True
        subprocess.Popen([sys.executable, str(Path(__file__).resolve()), "telegram", "flush", "--quiet", "--wait"],
                         **kw)
    except Exception:
        pass


def telegram_pinned_due(pinned, cfg, t=None):
    """A pinned status may be sent: none yet, another chat, or the last update is pinned_min minutes old (or in the
    future: the clock was set back)."""
    if not isinstance(pinned, dict) or not pinned.get("id") or str(pinned.get("chat")) != str(cfg.get("chat")):
        return True
    at = parse_iso(str(pinned.get("at") or ""))
    return at is None or not 0 <= ((t or now()) - at).total_seconds() < int(cfg.get("pinned_min") or 5) * 60


def telegram_stop_passes(e, pinned):
    """The status of a turn's end does not wait for pinned_min when the last update was a tool call's (midturn): the
    refresh during the turn must not hold it back. Once: the update it makes is no tool call's."""
    return bool(e.get("stop") and isinstance(pinned, dict) and pinned.get("midturn"))


def telegram_enqueue(key, cfg, entries, sid=None, mark_reply=False, stop=False, digest=None):
    """Add entries to the outbox under the home lock and start a flusher when one is needed and none runs.
    `mark_reply`: the session called the channel's reply tool; `stop`: a Stop consumes that mark, and `digest` is
    queued only when there was none. A pinned entry replaces the project's queued one. The hook's cost: one small
    file write and, at most, one Popen."""
    spawn = False
    with state_lock(ORCH_HOME / ".state.lock"):
        state = telegram_state()
        t = now()
        replied = state["replied"]
        for k in list(replied):
            at = parse_iso(str(replied[k] or ""))
            if at is None or (t - at).total_seconds() > TELEGRAM_REPLIED_DAYS * 86400:
                del replied[k]
        if mark_reply and sid:
            replied[str(sid)] = iso(t)
        if stop:
            if replied.pop(str(sid or ""), None) is None and digest is not None:
                entries = [digest] + list(entries)
        due = False
        for e in entries:
            if e["kind"] == "pinned":
                old = [x for x in state["outbox"] if x.get("kind") == "pinned" and x.get("project") == key]
                if old:                   # `rev`: a flusher that is sending it now must send it again (telegram_apply)
                    old[0].update({k: e[k] for k in ("sid", "transcript", "dir", "stop") if e.get(k)},
                                  rev=int(old[0].get("rev") or 0) + 1)
                    old[0].pop("midturn", None)
                else:
                    state["outbox"].append(e)
                due = True
            else:
                state["outbox"].append(e)
                due = True
        state["outbox"] = state["outbox"][-TELEGRAM_OUTBOX_CAP:]
        if not entries and not mark_reply and not stop:
            return
        write_json(TELEGRAM_STATE_FILE, state)
        spawn = due and not telegram_flusher_running()
    if spawn:
        telegram_spawn_flusher()


def telegram_midturn_due(state, key, cfg, t):
    """What a tool call may do for the pinned status: "queue" it (none of the project's waits and the pinned message is
    due), "wake" a flusher for the one that waits, or None. Either at most every pinned_min minutes, by the time kept
    when a tool call last did so: a status that comes out unchanged, or fails to send, leaves the pinned message due and
    must not start a flusher at every call."""
    proj = state["projects"].get(key) or {}
    last = parse_iso(str(proj.get("midturn") or ""))
    if last is not None and 0 <= (t - last).total_seconds() < int(cfg.get("pinned_min") or 5) * 60:
        return None
    if any(e.get("kind") == "pinned" and e.get("project") == key for e in state["outbox"]):
        return "wake"
    return "queue" if telegram_pinned_due(proj.get("pinned"), cfg, t) else None


def telegram_midturn(key, root, cfg, sid, transcript):
    """A tool call during a turn: queue the pinned status when it is due, so a long turn does not leave it at what was
    known when the prompt was sent; for one that waits with no flusher left to send it (it was killed, or the computer
    restarted), start one. Decided from a read without the lock; the lock is taken only when there is something to do,
    and the decision made again under it. A busy lock raises: the next tool call tries again."""
    if "pinned" not in telegram_status_modes(cfg) or not telegram_midturn_due(telegram_state(), key, cfg, now()):
        return
    with state_lock(ORCH_HOME / ".state.lock", wait=QUIET_LOCK_WAIT):
        state, t = telegram_state(), now()
        todo = telegram_midturn_due(state, key, cfg, t)
        if not todo:
            return
        if todo == "queue":
            entry = telegram_entry("pinned", key, root, sid=sid, transcript=transcript)
            state["outbox"].append(dict(entry, midturn=True))
            state["outbox"] = state["outbox"][-TELEGRAM_OUTBOX_CAP:]
        state["projects"][key] = dict(state["projects"].get(key) or {}, midturn=iso(t))
        write_json(TELEGRAM_STATE_FILE, state)
        spawn = not telegram_flusher_running()
    if spawn:
        telegram_spawn_flusher()


def telegram_hook_config():
    """(key, root, cfg) of the hook's project when Telegram is on and configured there, else None. Silent."""
    if telegram_off() or os.environ.get("ORCH_WORKER") or not TELEGRAM_FILE.exists():
        return None
    key, root = telegram_project()
    entry = telegram_settings()["projects"].get(key)
    if not entry or not entry.get("enabled") or not telegram_has_bot(entry) or not entry.get("chat"):
        return None
    return key, root, telegram_effective(entry, root)


def telegram_question_text(data):
    inp = data.get("tool_input") if isinstance(data.get("tool_input"), dict) else {}
    qs = [q for q in inp.get("questions") or [] if isinstance(q, dict)]
    lines = ["❓ The session asks you:"]
    for i, q in enumerate(qs):
        text = str(q.get("question") or q.get("header") or "").strip()
        lines.append(("%d. %s" % (i + 1, text)) if len(qs) > 1 else text)
        for opt in q.get("options") or []:
            label = opt.get("label") if isinstance(opt, dict) else opt
            if label:
                lines.append("   – %s" % label)
    lines.append("Answer in the terminal.")
    return "\n".join(lines)


def telegram_hook(event, data, sid):
    """Right after the activity line: a reply-tool mark and the pinned status of a long turn (post-tool), the turn
    digest and the pinned status (stop), a question dialog (pre-tool), a permission prompt or an idle session
    (notification). Never raises, prints nothing."""
    try:
        if not isinstance(data, dict):
            return
        name = str(data.get("tool_name") or "")
        if event == "pre-tool":
            if name != "AskUserQuestion":
                return
        elif event not in ("post-tool", "stop", "notification"):
            return
        conf = telegram_hook_config()
        if conf is None:
            return
        key, root, cfg = conf
        if event == "post-tool":
            if TELEGRAM_REPLY_TOOL.match(name):
                telegram_enqueue(key, cfg, [], sid=sid, mark_reply=True)
            else:                      # not with a reply, which mostly ends the turn: Stop then queues the status itself
                telegram_midturn(key, root, cfg, sid, data.get("transcript_path"))
            return
        if event == "stop":
            msg = data.get("last_assistant_message")
            digest = None
            if cfg["digest"] and isinstance(msg, str) and msg.strip():
                text = telegram_cut(telegram_mask(msg.strip(), root=root), int(cfg["digest_max"]), TELEGRAM_DIGEST_MORE)
                digest = telegram_entry("digest", key, root, text, sid=sid)
            pinned = []
            if "pinned" in telegram_status_modes(cfg):
                entry = telegram_entry("pinned", key, root, sid=sid, transcript=data.get("transcript_path"))
                pinned = [dict(entry, stop=True)]
            telegram_enqueue(key, cfg, pinned, sid=sid, stop=True, digest=digest)
            return
        waiting = telegram_waiting_modes(cfg)
        text = None
        if event == "pre-tool" and "question" in waiting:
            text = telegram_question_text(data)
        elif event == "notification":
            kind = str(data.get("notification_type") or "")
            if kind in TELEGRAM_PERMISSION_TYPES and "permission" in waiting:
                text = "🔐 %s\nAnswer in the terminal." % (str(data.get("message") or "").strip()
                                                         or "Claude needs your permission")
            elif kind == "idle_prompt" and "idle" in waiting:
                text = "⏳ The session is waiting for your input."
        if text:
            telegram_enqueue(key, cfg, [telegram_entry("waiting", key, root, text, sid=sid)])
    except Exception:
        pass


def telegram_changes(sid, events, watch=None, transcript=None):
    """The user-prompt and post-tool hooks' own event strings (computed once, never again here) as one `change`
    entry, and the pinned status with it. The pause reminder repeated at each prompt is no message of its own: it
    only refreshes the pinned status, which shows the pause; the watch question says where to answer. Never raises,
    prints nothing."""
    try:
        if not events:
            return
        conf = telegram_hook_config()
        if conf is None:
            return
        key, root, cfg = conf
        modes = telegram_status_modes(cfg)
        items, markup, blocks_seen, paused = [], [], False, False

        def mask(text):
            return telegram_mask(text, root=root)

        for e in events:
            if not e:
                continue
            if e.startswith("⏸ Lanewise: this session is paused"):
                paused = True
                continue
            blocks = getattr(e, "blocks", None)          # an event of status blocks: short lines for the phone
            suffix = ""
            if e is watch and e.startswith("⚠"):
                suffix = "\nThe session will ask you: answer in the session%s." % (
                    " or in this chat" if telegram_channel_live() is True else "")
            items.append(e + suffix)
            if blocks:
                blocks_seen = True
                markup.append(status_html(blocks, mask) + telegram_html(suffix))
            else:
                markup.append(telegram_html(mask(e + suffix)))
        add = []
        if items and "change" in modes:
            entry = telegram_entry("change", key, root, "\n".join(items), sid=sid)
            if blocks_seen:
                entry["html"] = "\n".join(markup)
            add.append(entry)
        if (items or paused) and "pinned" in modes:
            add.append(telegram_entry("pinned", key, root, sid=sid, transcript=transcript))
        if add:
            telegram_enqueue(key, cfg, add)
    except Exception:
        pass


# ───────────── a second session on the same bot (SessionStart) ─────────────

def telegram_channel_key():
    """The canonical TELEGRAM_STATE_DIR of this environment (the channel plugin's state folder), or None."""
    # Heartbeats track the folder even without --channels: the plugin can still poll the bot and swallow messages.
    v = os.environ.get("TELEGRAM_STATE_DIR")
    if not v:
        return None
    try:
        return canon_path(Path(local_path(v)).expanduser().resolve())
    except Exception:
        return canon_path(v)


def telegram_session_warning(sid):
    """One line when another live session records the same channel state folder as this one."""
    mine = telegram_channel_key()
    if not mine:
        return None
    data = read_json(SESSIONS_FILE, {}, recover_corrupt=True)
    t = now()
    for k, v in (data.items() if isinstance(data, dict) else []):
        if k == sid or not isinstance(v, dict) or v.get("telegram") != mine:
            continue
        if session_live(k, v, t):
            return ("⚠ Telegram: another live session uses this project's bot (%s); one bot serves one session — close "
                    "one or give it its own bot (orch guide telegram)." % (mine.rstrip("/").rsplit("/", 1)[-1] or mine))
    return None


# ───────────── the flusher ─────────────

def telegram_plan(state, settings, attempted, report, t):
    """Under the home lock: drop what can no longer go (a project off or misconfigured, an entry too old) and pick
    what to send now → ([(entry, cfg, token, pinned state)], changed)."""
    todo, keep, changed = [], [], False
    tokens = {}
    for e in state["outbox"]:
        key = e.get("project")
        entry = settings["projects"].get(key) if key else None
        proj = state["projects"].setdefault(key, {}) if key else {}
        root = (entry or {}).get("dir") or e.get("dir") or key
        cfg = telegram_effective(entry, root) if entry else None
        reason = None
        if not entry or not entry.get("enabled") or e.get("kind") not in TELEGRAM_KINDS:
            reason = ""                                   # off or removed: dropped quietly
        elif not telegram_has_bot(entry) or not entry.get("chat"):
            reason = "Telegram is not configured for this project (orch telegram setup)"
        else:
            if key not in tokens:
                tokens[key] = telegram_token(cfg, root)
            if not tokens[key]:
                reason = telegram_bot_text(cfg, root)
        age = (t - (parse_iso(str(e.get("t") or "")) or t)).total_seconds()
        if reason is None and e.get("kind") != "pinned" and age > TELEGRAM_MAX_AGE:
            reason = "not sent within an hour%s" % ((": " + e["error"]) if e.get("error") else "")
        if reason is not None:
            changed = True
            report["dropped"] += 1
            if reason and key:
                proj["last_error"] = {"at": iso(t), "message": "%s entry dropped: %s" % (e.get("kind"), reason)}
            continue
        keep.append(e)
        if e["id"] in attempted and (attempted[e["id"]] is None or t < attempted[e["id"]]):
            if attempted[e["id"]] is not None:
                report["waiting"] += 1
            continue
        if e["kind"] == "pinned" and not telegram_pinned_due(proj.get("pinned"), cfg, t) \
                and not telegram_stop_passes(e, proj.get("pinned")):
            report["waiting"] += 1                        # throttled: a later flush sends it
            continue
        attempted[e["id"]] = None
        todo.append((dict(e), cfg, tokens[key], dict(proj.get("pinned") or {})))
    state["outbox"] = keep
    for k in [k for k, v in state["projects"].items() if not v]:
        del state["projects"][k]
    return todo, changed


def telegram_deliver(e, cfg, token, pinned):
    """Send one entry (network, no lock held) → {result: sent|failed|unchanged, error?, pinned?, warning?}."""
    chat, label = str(cfg["chat"]), cfg["label"]
    where = Path(local_path(str(e.get("dir")))) if e.get("dir") else None
    try:
        if e["kind"] != "pinned":
            body = str(e.get("text") or "")
            if e.get("html"):                            # a change made of status blocks
                markup, plain = telegram_status_message(label, e["html"], token, where)
                telegram_send(token, chat, plain, formatted=markup)
                return {"result": "sent"}
            line = None
            if e["kind"] == "digest" and "line" in telegram_status_modes(cfg):
                block = quietly(telegram_claude_block, where)
                if block:
                    line = status_html([block], lambda t: telegram_mask(t, token, where))
            text = telegram_text(label, body, token, where)
            if line is None:
                telegram_send(token, chat, text, html=True, label=label)
            else:
                # the block's room comes off the digest: the two together must stay within Telegram's limit. The digest
                # keeps its label and a few characters at least, so a block longer than the rest is cut itself
                room = TELEGRAM_MAX_CHARS - telegram_len(label) - 10 - 2                  # 2: the blank line
                if telegram_len(status_plain(line)) > room:
                    line = telegram_status_message("", line, token, where, limit=room)[0]
                tail = "\n\n" + status_plain(line)
                text = telegram_cut(text, TELEGRAM_MAX_CHARS - telegram_len(tail))
                markup = telegram_markdown(text, label) + "\n\n" + line
                telegram_send(token, chat, text + tail, formatted=markup)
            return {"result": "sent"}
        text, plain = telegram_status_message(label, telegram_status_text(where, e.get("sid"), e.get("transcript")),
                                              token, where)
        same_chat = pinned.get("id") and str(pinned.get("chat")) == chat
        if same_chat and pinned.get("text") == text:
            return {"result": "unchanged"}
        t = now()
        stamp = {"chat": chat, "text": text, "at": iso(t)}
        # The message the status lives in was posted at `sent` (before 0.49.1 only `at`, its last edit, was kept).
        # Once it is a day old a change goes into a new message, so the status does not sink far up the chat.
        sent = parse_iso(str(pinned.get("sent") or pinned.get("at") or ""))
        renew = same_chat and (sent is None or (t - sent).total_seconds() >= TELEGRAM_PINNED_RENEW)
        if same_chat and not renew:
            kept = dict(stamp, id=pinned["id"], sent=pinned.get("sent") or pinned.get("at") or iso(t))
            try:
                telegram_post(token, "editMessageText", {"chat_id": chat, "message_id": pinned["id"], "text": text,
                                                         "parse_mode": "HTML",
                                                         "link_preview_options": {"is_disabled": True}}, plain)
                return {"result": "sent", "pinned": kept}
            except TelegramError as ex:
                d = ex.description.lower()
                if "message is not modified" in d:
                    return {"result": "sent", "pinned": kept}
                if not ("message to edit not found" in d or "message can't be edited" in d
                        or "message_id_invalid" in d):
                    raise                                 # gone: a new one below, nothing to unpin
        mid = telegram_send(token, chat, plain, silent=True, formatted=text)
        out = {"result": "sent", "pinned": dict(stamp, id=mid, sent=iso(t))}
        try:
            telegram_call(token, "pinChatMessage", {"chat_id": chat, "message_id": mid, "disable_notification": True})
        except TelegramError as ex:
            out["warning"] = "the status was sent but not pinned: %s" % ex
            return out
        if renew:                                         # the day-old one: unpinned, left in the history
            try:
                telegram_call(token, "unpinChatMessage", {"chat_id": chat, "message_id": pinned["id"]})
            except TelegramError:
                pass
        return out
    except TelegramError as ex:
        return {"result": "failed", "error": telegram_scrub(str(ex), token), "status": ex.status,
                "retry_after": ex.retry_after}
    except Exception as ex:
        return {"result": "failed", "error": "could not build the message (%s)" % type(ex).__name__}


def telegram_apply(state, results, report, t):
    """Under the home lock: record what the sends did; a failed entry stays for the next flush until its limit. An
    entry another request was merged into while it was being sent (`rev`) stays in any case: what went out, or was
    refused, was built before that request."""
    by_id = {e["id"]: e for e in state["outbox"]}
    gone = set()
    for e, out in results:
        key = e.get("project")
        proj = state["projects"].setdefault(key, {})
        cur = by_id.get(e["id"])
        r = out["result"]
        again = cur is not None and cur.get("rev") != e.get("rev")
        if r in ("sent", "unchanged"):
            if again:
                cur["attempts"] = 0
                cur.pop("error", None)
            else:
                gone.add(e["id"])
            if r == "sent":
                report["sent"] += 1
                proj["last"] = {"at": iso(t), "ok": True, "kind": e["kind"]}
                proj.pop("last_error", None)          # an older failure is over
            if out.get("pinned"):
                proj["pinned"] = dict(out["pinned"], midturn=True) if e.get("midturn") else out["pinned"]
            if out.get("warning"):
                proj["last_error"] = {"at": iso(t), "message": out["warning"]}
            continue
        report["failed"] += 1
        proj["last"] = {"at": iso(t), "ok": False, "kind": e["kind"], "error": out.get("error")}
        proj["last_error"] = {"at": iso(t), "message": out.get("error")}
        if cur is not None:
            cur["attempts"] = int(cur.get("attempts") or 0) + 1
            cur["error"] = out.get("error")
            refused = out.get("status") in (400, 401, 403, 404)     # a retry cannot help
            if again and (cur["attempts"] >= TELEGRAM_ATTEMPTS or refused):
                cur["attempts"] = 0
            elif cur["attempts"] >= TELEGRAM_ATTEMPTS or refused:
                gone.add(e["id"])
                report["dropped"] += 1
                why = "refused, not retried" if refused else "after %d attempts" % cur["attempts"]
                proj["last_error"] = {"at": iso(t), "message": "%s entry dropped %s: %s" % (
                    e["kind"], why, out.get("error"))}
    state["outbox"] = [e for e in state["outbox"] if e["id"] not in gone]


def telegram_flush(wait=False):
    """Send the outbox; one flusher at a time (→ None when another runs). Returns {sent, failed, dropped, waiting}."""
    from contextlib import ExitStack
    if telegram_off():
        return {"sent": 0, "failed": 0, "dropped": 0, "waiting": 0, "off": True}
    stack = ExitStack()
    try:
        stack.enter_context(state_lock(TELEGRAM_FLUSH_LOCK, wait=0))
    except StateError:
        return None
    report = {"sent": 0, "failed": 0, "dropped": 0, "waiting": 0}
    attempted = {}
    try:
        while True:
            with state_lock(ORCH_HOME / ".state.lock"):
                t = now()
                settings = telegram_settings()
                state = telegram_state()
                report["waiting"] = 0
                todo, changed = telegram_plan(state, settings, attempted, report, t)
                if changed:
                    write_json(TELEGRAM_STATE_FILE, state)
                if not todo and not (wait and report["waiting"]):
                    stack.close()      # still under the home lock: a hook queueing after this starts a new flusher
                    return report
            if not todo:
                import time
                deadlines = [attempted[e["id"]] for e in state["outbox"]
                             if e["id"] in attempted and attempted[e["id"]] is not None]
                pause = min([TELEGRAM_FLUSH_POLL] + [max(0, (due - t).total_seconds()) for due in deadlines])
                time.sleep(pause)
                continue
            results = [(e, telegram_deliver(e, cfg, token, pinned)) for e, cfg, token, pinned in todo]
            with state_lock(ORCH_HOME / ".state.lock"):
                state = telegram_state()
                t = now()
                telegram_apply(state, results, report, t)
                remaining = {e["id"]: e for e in state["outbox"]}
                for e, out in results:
                    if out["result"] != "failed" and e["id"] in remaining:
                        attempted.pop(e["id"], None)          # changed while it was sent: planned again
                if wait:
                    for e, out in results:
                        cur = remaining.get(e["id"])
                        if out["result"] == "failed" and cur is not None:
                            delay = TELEGRAM_RETRY_DELAYS[max(0, min(cur["attempts"], len(TELEGRAM_RETRY_DELAYS)) - 1)]
                            if out.get("status") == 429 and out.get("retry_after") is not None:
                                delay = out["retry_after"]
                            attempted[e["id"]] = t + dt.timedelta(seconds=delay)
                write_json(TELEGRAM_STATE_FILE, state)
    finally:
        stack.close()


# ───────────── the channel plugin and its pollers ─────────────

def telegram_channel_info(channel_dir=None, source="--channel-dir"):
    """The channel plugin's state folder for this project (--channel-dir or the settings' channel_dir, as `source`
    names it, else TELEGRAM_STATE_DIR): its access policy, how many users it allows, bot.pid. Never reads its .env."""
    raw, source = (channel_dir, source) if channel_dir else (os.environ.get("TELEGRAM_STATE_DIR"),
                                                             "TELEGRAM_STATE_DIR")
    if not raw:
        return None
    d = Path(local_path(raw)).expanduser()
    info = {"dir": str(d), "source": source, "exists": d.is_dir(), "policy": None, "allowed": None,
            "allow_from": [], "access_error": None, "bot_pid": None, "bot_pid_running": None}
    access = d / "access.json"
    if access.exists():
        try:
            a = json.loads(access.read_text(encoding="utf-8"))
            allow = a.get("allowFrom") if isinstance(a, dict) else None
            info["policy"] = a.get("dmPolicy") if isinstance(a, dict) else None
            info["allow_from"] = [str(x) for x in allow] if isinstance(allow, list) else []
            info["allowed"] = len(info["allow_from"])
        except (OSError, ValueError) as ex:
            info["access_error"] = "cannot read %s (%s)" % (access, type(ex).__name__)
    try:
        info["bot_pid"] = int((d / "bot.pid").read_text(encoding="utf-8").strip())
        info["bot_pid_running"] = activity_pid_alive(info["bot_pid"])
    except (OSError, ValueError):
        pass
    return info


def telegram_process_list():
    """[(pid, parent pid, command line)] of every process: one PowerShell CIM query on Windows, `ps` elsewhere.
    Replaced in the self-test."""
    import subprocess
    if IS_WINDOWS:
        script = ("[Console]::OutputEncoding = [Text.Encoding]::UTF8; Get-CimInstance Win32_Process | "
                  "Select-Object ProcessId,ParentProcessId,CommandLine | ConvertTo-Json -Compress")
        r = subprocess.run(["powershell.exe", "-NoProfile", "-NonInteractive", "-Command", script],
                           stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=60,
                           creationflags=0x08000000)
        if r.returncode != 0:
            raise RuntimeError("PowerShell exited with %d" % r.returncode)
        data = json.loads(r.stdout.decode("utf-8", "replace") or "[]")
        data = [data] if isinstance(data, dict) else data
        return [(int(p.get("ProcessId") or 0), int(p.get("ParentProcessId") or 0), str(p.get("CommandLine") or ""))
                for p in data if isinstance(p, dict)]
    r = subprocess.run(["ps", "-eo", "pid=,ppid=,args="], stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                       stderr=subprocess.DEVNULL, timeout=30)
    if r.returncode != 0:
        raise RuntimeError("ps exited with %d" % r.returncode)
    out = []
    for line in r.stdout.decode("utf-8", "replace").splitlines():
        parts = line.split(None, 2)
        if len(parts) >= 2 and parts[0].isdigit() and parts[1].isdigit():
            out.append((int(parts[0]), int(parts[1]), parts[2] if len(parts) > 2 else ""))
    return out


def telegram_pollers(bot_pid=None):
    """([{pid, ppid, parent_alive, bot_pid, folder_known}], error): the processes running the Telegram plugin's
    server.ts — its own command line or its parent's names a telegram folder; a bare `bun server.ts` whose parent is
    gone counts too, its folder unknown. A parent that is gone (or init) means a session that closed or crashed."""
    try:
        procs = telegram_process_list()
    except Exception as ex:
        return None, "cannot list the processes (%s)" % (str(ex) or type(ex).__name__)
    by_pid = {p[0]: p for p in procs}
    out = []
    for pid, ppid, cmd in procs:
        if not re.search(r"server\.ts\b", cmd):
            continue
        parent = by_pid.get(ppid)
        known = "telegram" in cmd.lower() or bool(parent and "telegram" in parent[2].lower())
        bare = re.search(r"\bbun(?:\.exe)?[\"']?\s+(?:\S+\s+)*server\.ts\b", cmd, re.I)
        if not known and not (bare and parent is None):
            continue
        out.append({"pid": pid, "ppid": ppid, "parent_alive": parent is not None and ppid > 1,
                    "bot_pid": bot_pid is not None and pid == bot_pid, "folder_known": known})
    return out, None


def telegram_poller_lines(pollers, error):
    lines = ["Bot pollers (processes running the Telegram plugin's server.ts):"]
    if error:
        return lines + ["  " + error]
    if not pollers:
        return lines + ["  none running"]
    for p in pollers:
        text = "  PID %d — parent %d %s" % (p["pid"], p["ppid"], "running" if p["parent_alive"] else "gone")
        if p["bot_pid"]:
            text += " · this project's bot.pid"
        if not p["folder_known"]:
            text += " · its plugin folder is unknown"
        if not p["parent_alive"]:
            text += (": probably left by a closed session, and it may hold a bot token (another poller then gets "
                     "409 Conflict). Stop it: %s" % (("taskkill /PID %d /F" if IS_WINDOWS else "kill %d") % p["pid"]))
        lines.append(text)
    return lines


# ───────────── the command ─────────────

def telegram_refuse_worker(a):
    if os.environ.get("ORCH_WORKER") and a.action != "status":
        if not getattr(a, "quiet", False):
            print("orch: you are an executor (ORCH_WORKER) — executors never message the user; only the orchestrator "
                  "uses orch telegram %s" % a.action, file=sys.stderr)
        return True
    return False


def telegram_record_send(key, kind, error=None):
    """The last synchronous send's result, for `status`. A busy lock costs only this record."""
    try:
        with state_lock(ORCH_HOME / ".state.lock"):
            state = telegram_state()
            proj = state["projects"].setdefault(key, {})
            t = iso(now())
            proj["last"] = {"at": t, "ok": error is None, "kind": kind}
            if error:
                proj["last"]["error"] = error
                proj["last_error"] = {"at": t, "message": error}
            else:
                proj.pop("last_error", None)
            write_json(TELEGRAM_STATE_FILE, state)
    except StateError:
        pass


def telegram_chat_from_channel(channel_dir):
    """(chat, where it came from) from the channel plugin's access.json when it allows exactly one user, else
    (None, why not)."""
    info = telegram_channel_info(channel_dir)
    if info is None:
        return None, "no --chat, no --channel-dir and no TELEGRAM_STATE_DIR to read the channel's access.json from"
    path = Path(info["dir"]) / "access.json"
    if info["access_error"]:
        return None, info["access_error"]
    if info["allowed"] is None:
        return None, "%s does not exist or allows nobody" % path
    if info["allowed"] != 1:
        return None, "%s allows %d users, not exactly one" % (path, info["allowed"])
    chat = info["allow_from"][0]
    if not re.fullmatch(r"-?[0-9]{1,20}", chat):
        return None, "%s holds an allowed ID that is not numeric" % path
    return chat, "from %s (%s, its one allowed user)" % (path, info["source"])


def cmd_telegram_setup(a, key, root):
    var = parse_telegram_value("key", a.key or "")
    channel_dir = None
    if var is None:                     # no --key: the bot of the channel plugin's own folder
        raw = getattr(a, "channel_dir", None) or os.environ.get("TELEGRAM_STATE_DIR")
        if not raw:
            raise SystemExit("orch: setup needs --key VAR (a variable holding the bot token) or the channel plugin's "
                             "folder (--channel-dir PATH, or TELEGRAM_STATE_DIR in this session) to use its bot")
        channel_dir = parse_telegram_value("channel_dir", raw)
    label = parse_telegram_value("label", a.label) if a.label is not None else None
    note = None
    with state_lock(ORCH_HOME / ".state.lock"):
        data = telegram_settings()
        entry = dict(data["projects"].get(key) or {})
        if a.chat:
            chat = parse_telegram_value("chat", a.chat)
        else:
            chat, why = telegram_chat_from_channel(getattr(a, "channel_dir", None))
            if chat:
                note = "chat %s %s" % (chat, why)
            elif entry.get("chat"):
                chat, note = entry["chat"], "chat %s kept from the settings (%s)" % (entry["chat"], why)
            else:
                raise SystemExit("orch: no chat ID: %s. Pass --chat ID: your numeric Telegram user ID (the channel "
                                 "plugin lists it in access.json, allowFrom), or point --channel-dir at that "
                                 "plugin's state folder" % why)
        entry.update({"enabled": True, "chat": chat, "dir": str(root)})
        if channel_dir is None:
            entry["key"] = var
            entry.pop("channel_dir", None)
        else:
            entry["channel_dir"] = channel_dir
            entry.pop("key", None)
        if label is not None:
            entry["label"] = label
        data["projects"][key] = entry
        telegram_save(data)
    cfg = telegram_effective(entry, root)
    print("Telegram for %s: on — %s, chat %s, label %r." % (root, telegram_bot_text(cfg, root), chat, cfg["label"]))
    if note:
        print("  " + note)
    print("  Messages: digest %s, waiting %s, status %s. Check it: orch telegram test" % (
        "on" if cfg["digest"] else "off", ", ".join(telegram_waiting_modes(cfg)) or "none",
        ", ".join(telegram_status_modes(cfg)) or "none"))
    return 0


def cmd_telegram_change(a, key, root):
    with state_lock(ORCH_HOME / ".state.lock"):
        data = telegram_settings()
        entry = data["projects"].get(key)
        if not entry:
            raise SystemExit("orch: Telegram is not set up for %s: orch telegram setup [--key VAR] first" % root)
        if a.action == "remove":
            del data["projects"][key]
            telegram_save(data)
            state = telegram_state()
            state["outbox"] = [e for e in state["outbox"] if e.get("project") != key]
            state["projects"].pop(key, None)
            write_json(TELEGRAM_STATE_FILE, state)
            print("Telegram settings for %s removed (and its queued messages)." % root)
            return 0
        if a.action in ("on", "off"):
            if a.action == "on" and not (telegram_has_bot(entry) and entry.get("chat")):
                raise SystemExit("orch: set the bot (--key VAR, or the channel plugin's folder) and chat first "
                                 "(orch telegram setup [--key VAR])")
            entry["enabled"] = a.action == "on"
        else:
            if not getattr(a, "pairs", None):
                raise SystemExit("orch: orch telegram set FIELD=VALUE … (fields: %s; an empty value restores the "
                                 "default)" % ", ".join(TELEGRAM_FIELDS))
            changes = {}
            for pair in a.pairs:
                field, sep, value = pair.partition("=")
                if not sep:
                    raise SystemExit("orch: %r is not FIELD=VALUE" % pair)
                changes[field.strip()] = parse_telegram_value(field.strip(), value)
            for field, value in changes.items():      # one token source: setting it clears the other
                if value is None:
                    entry.pop(field, None)
                else:
                    entry[field] = value
                    if field == "key":
                        entry.pop("channel_dir", None)
                    elif field == "channel_dir":
                        entry.pop("key", None)
            if entry.get("enabled") and not (telegram_has_bot(entry) and entry.get("chat")):
                raise SystemExit("orch: Telegram on needs the bot (--key VAR, or the channel plugin's folder) and chat")
        entry["dir"] = str(root)
        telegram_save(data)
    cfg = telegram_effective(entry, root)
    print("Telegram for %s: %s." % (root, "on" if cfg["enabled"] else "off"))
    return 0


def telegram_status_data(key, root, channel_dir):
    data = telegram_settings()
    entry = data["projects"].get(key)
    state = telegram_state() if TELEGRAM_STATE_FILE.exists() else {"outbox": [], "projects": {}, "replied": {}}
    proj = state["projects"].get(key) or {}
    out = {"project": key, "configured": bool(entry), "enabled": False, "channel_live": telegram_channel_live()}
    stored_channel = None
    if entry:
        cfg = telegram_effective(entry, root)
        stored_channel = cfg["channel_dir"]
        source = "key" if cfg["key"] else "channel" if cfg["channel_dir"] else None
        out.update({"enabled": bool(cfg["enabled"]), "key_variable": cfg["key"],
                    "key_found": telegram_bot_where(cfg, root) if cfg["key"] else None, "chat": cfg["chat"],
                    "label": cfg["label"], "token_source": source, "channel_dir": cfg["channel_dir"],
                    "token_found": telegram_bot_where(cfg, root), "digest": cfg["digest"],
                    "digest_max": cfg["digest_max"], "waiting": cfg["waiting"],
                    "waiting_effective": telegram_waiting_modes(cfg), "status": cfg["status"],
                    "status_effective": telegram_status_modes(cfg), "pinned_min": cfg["pinned_min"]})
    out.update({"outbox": len([e for e in state["outbox"] if e.get("project") == key]),
                "last": proj.get("last"), "last_error": proj.get("last_error"),
                "pinned_message_id": (proj.get("pinned") or {}).get("id"),
                "pinned_at": (proj.get("pinned") or {}).get("at"),
                "sending_off": telegram_off()})
    info = telegram_channel_info(channel_dir) if channel_dir else telegram_channel_info(stored_channel, "channel_dir")
    if info:
        info.pop("allow_from", None)
    out["channel"] = info
    pollers, error = telegram_pollers(info.get("bot_pid") if info else None)
    out["pollers"] = pollers
    out["pollers_error"] = error
    return out


def telegram_when(at):
    t = parse_iso(str(at or ""))
    return "%s (%s)" % (t.strftime("%d.%m %H:%M"), human_delta(t)) if t else "?"


def cmd_telegram_status(a, key, root):
    d = telegram_status_data(key, root, getattr(a, "channel_dir", None))
    if getattr(a, "json", False):
        print(json.dumps(d, ensure_ascii=False, indent=2))
        return 0
    if not d["configured"]:
        print("Telegram for %s: not set up (off). Set it up: orch telegram setup [--key VAR] [--chat ID]" % root)
    else:
        print("Telegram for %s: %s%s" % (root, "on" if d["enabled"] else "off",
                                         " (sending is off here: ORCH_TELEGRAM)" if d["sending_off"] else ""))
        print("  %s" % telegram_bot_text({"key": d["key_variable"], "channel_dir": d.get("channel_dir")}, root))
        print("  chat %s · label %r" % (d["chat"] or "not set", d["label"]))
        print("  digest: %s · waiting: %s → %s · status: %s → %s%s" % (
            "on, up to %d characters" % d["digest_max"] if d["digest"] else "off",
            d["waiting"], ", ".join(d["waiting_effective"]) or "none",
            d["status"], ", ".join(d["status_effective"]) or "none",
            " (pinned at most every %d min)" % d["pinned_min"] if "pinned" in d["status_effective"] else ""))
        print("  outbox: %d waiting" % d["outbox"])
        last = d["last"]
        if last:
            print("  last send: %s %s, %s" % ("ok" if last.get("ok") else "FAILED", telegram_when(last.get("at")),
                                             last.get("kind")) + ("" if last.get("ok") else ": %s" % last.get("error")))
        if d["last_error"] and (not last or last.get("ok")):
            print("  last error: %s — %s" % (telegram_when(d["last_error"].get("at")), d["last_error"].get("message")))
        if d["pinned_message_id"]:
            print("  pinned status message: %s (updated %s)" % (d["pinned_message_id"], telegram_when(d["pinned_at"])))
    live = d["channel_live"]
    print("Channel in this session: " + (
        "on (Claude Code was started with --channels naming Telegram: it relays permission prompts)" if live is True
        else "off (Claude Code was started without the Telegram channel: nothing sent from the chat reaches this "
             "session)" if live is False
        else "unknown (not run from a Claude Code session, or its launch command is unreadable)"))
    c = d["channel"]
    if c is None:
        print("Channel plugin: TELEGRAM_STATE_DIR is not set here (pass --channel-dir PATH to inspect one)")
    else:
        parts = ["%s=%s" % (c["source"], c["dir"])]
        if not c["exists"]:
            parts.append("the folder does not exist")
        elif c["access_error"]:
            parts.append(c["access_error"])
        elif c["allowed"] is not None:
            parts.append("policy %s, %d allowed" % (c["policy"] or "?", c["allowed"]))
        else:
            parts.append("no access.json")
        if c["bot_pid"] is not None:
            parts.append("bot.pid %d (%s)" % (c["bot_pid"], "running" if c["bot_pid_running"] else "not running"))
        print("Channel plugin: " + " · ".join(parts))
    for line in telegram_poller_lines(d["pollers"], d["pollers_error"]):
        print(line)
    return 0


def telegram_send_now(key, root, kind, body_fn, status=False):
    """A synchronous send for test/send: → exit code, the result printed. `status`: body_fn gives the status HTML."""
    if telegram_off():
        print("orch: sending to Telegram is off (%s)" % ("a private session: orch launch local" if private_lead() else
                                                         "ORCH_TELEGRAM=%s" % os.environ.get("ORCH_TELEGRAM")),
              file=sys.stderr)
        return 1
    entry = telegram_settings()["projects"].get(key)
    if not entry:
        raise SystemExit("orch: Telegram is not set up for %s: orch telegram setup [--key VAR]" % root)
    cfg = telegram_effective(entry, root)
    if not cfg["enabled"]:
        raise SystemExit("orch: Telegram is off for %s (orch telegram on)" % root)
    if not telegram_has_bot(cfg) or not cfg["chat"]:
        raise SystemExit("orch: Telegram needs the bot (--key VAR, or the channel plugin's folder) and chat "
                         "(orch telegram setup [--key VAR])")
    token = telegram_token(cfg, root)
    if not token:
        raise SystemExit("orch: %s" % telegram_bot_text(cfg, root))
    try:
        if status:
            markup, plain = telegram_status_message(cfg["label"], body_fn(cfg), token, root)
            telegram_send(token, str(cfg["chat"]), plain, formatted=markup)
        else:
            telegram_send(token, str(cfg["chat"]), telegram_text(cfg["label"], body_fn(cfg), token, root),
                          html=True, label=cfg["label"])
    except TelegramError as ex:
        error = telegram_scrub(str(ex), token)
        telegram_record_send(key, kind, error)
        print("orch: Telegram: not sent — %s" % error, file=sys.stderr)
        return 1
    telegram_record_send(key, kind)
    print("Sent to Telegram chat %s." % cfg["chat"])
    return 0


def cmd_telegram(a):
    if telegram_refuse_worker(a):
        return EXIT_QUOTA
    if a.action == "flush":
        try:
            report = telegram_flush(wait=getattr(a, "wait", False))
        except Exception:
            if getattr(a, "quiet", False):
                return 0
            raise
        if not getattr(a, "quiet", False):
            if report is None:
                print("Another flusher is sending; it sends what is queued before it exits.")
            elif report.get("off"):
                print("Sending to Telegram is off (ORCH_TELEGRAM).")
            else:
                print("Telegram: %(sent)d sent, %(failed)d failed (retried by the next flush), %(dropped)d dropped, "
                      "%(waiting)d waiting for the pinned status's interval." % report)
        return 0
    key, root = telegram_project(getattr(a, "dir", None))
    if a.action == "setup":
        return cmd_telegram_setup(a, key, root)
    if a.action in ("set", "on", "off", "remove"):
        return cmd_telegram_change(a, key, root)
    if a.action == "status":
        return cmd_telegram_status(a, key, root)
    if a.action == "test":
        return telegram_send_now(key, root, "text", lambda cfg: "Lanewise test message: messages from %s reach you "
                                                                 "here." % cfg["label"])
    if a.action == "send":
        if getattr(a, "status", False):
            entry = telegram_settings()["projects"].get(key)
            if entry and "ask" not in telegram_status_modes(telegram_effective(entry, root)):
                raise SystemExit("orch: the status on request is off for this project: orch telegram set "
                                 "status=<modes>,ask turns it on")
            sid = session_id()
            return telegram_send_now(key, root, "status", lambda cfg: telegram_status_text(root, sid), status=True)
        text = " ".join(getattr(a, "text", None) or []).strip()
        if not text:
            raise SystemExit("orch: orch telegram send TEXT… (or --status)")
        return telegram_send_now(key, root, "text", lambda cfg: text)
    return 1
