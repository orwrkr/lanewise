# ───────────────────────── private paths: files that must not reach Claude or a cloud executor ─────────────────────────
#
# ~/.lanewise/private_paths.json: {"version": 1, "paths": {"<directory>": ["<glob>", …]}}. A directory's globs apply to
# it and everything below, relative to it; `**` is any depth, a glob that names a directory covers everything in it. The
# PreToolUse hook (`orch hook private-guard`) denies the tools of Claude and its subagents that would read or change
# such a path; `orch run` and the manual lane refuse to start an executor in a folder that holds one. Only
# `orch run local --private --input …` takes them. An unreadable or malformed list means everything is denied: it is
# never read as "nothing is private".

PRIVATE_PATHS_FILE = ORCH_HOME / "private_paths.json"
PRIVATE_FOLD = IS_WINDOWS or sys.platform == "darwin"       # file names that differ only in case are one name here
PRIVATE_PRUNE = {".git", "node_modules", ".venv", "venv", "__pycache__"}    # not walked, unless a rule covers them
PRIVATE_COUNT_CAP = 1000          # a count stops here and says `1000+`
PRIVATE_VISIT_CAP = 300000        # directory entries one walk looks at; past it the walk is "too large to check"
PRIVATE_WALK_SECONDS = 6.0        # the hook's own timeout is 10 s
PRIVATE_GUARDED = ("Read", "Edit", "Write", "MultiEdit", "NotebookEdit", "NotebookRead", "Grep", "Glob", "LS",
                   "Bash", "PowerShell")
PRIVATE_FILE_TOOLS = ("Read", "Edit", "Write", "MultiEdit", "NotebookEdit", "NotebookRead")
PRIVATE_SHELL_TOOLS = ("Bash", "PowerShell")
PRIVATE_LOCAL_HINT = "Process private files with `orch run local --private --input <paths>` or ask the operator"


class PrivateRule(object):
    """One glob of one directory: `dk` is the directory's comparison key, `prefix` the key every path under it starts
    with, `rx` the glob as a regular expression over the path below the directory."""
    __slots__ = ("directory", "glob", "dk", "prefix", "rx")

    def __init__(self, directory, glob):
        self.directory, self.glob = directory, glob
        self.dk = private_key(directory)
        self.prefix = self.dk if self.dk.endswith("/") else self.dk + "/"
        self.rx = private_glob_regex(glob, PRIVATE_FOLD or private_is_drive_key(self.dk))

    def label(self):
        return "'%s' of %s" % (self.glob, self.directory)


def private_is_drive_key(key):
    return bool(re.match(r"[a-z]:/", key))


def private_key(path):
    """The comparison form of a path: slashes, `/mnt/c/…` as `c:/…` (canon_path), no trailing slash, and lower case
    where the file system does not tell cases apart."""
    s = str(path).replace("\\", "/")
    if s.startswith("//?/"):
        s = s[4:]
    key = canon_path(s)
    return key.lower() if PRIVATE_FOLD or private_is_drive_key(key) else key


def private_lowering(key):
    """Does a name appended to this key have to be lowered to compare like the key?"""
    return PRIVATE_FOLD or private_is_drive_key(key)


def private_join_key(key, name, lower):
    return (key if key.endswith("/") else key + "/") + (name.lower() if lower else name)


# ── globs ────────────────────────────────────────────────────────────────────────────────────────────────────────────

def private_norm_glob(glob):
    """A glob as stored: `/` between names, no leading `./`, no trailing `/`; the empty glob and `.` are `**`.
    ValueError for one that is not relative to its directory."""
    g = str(glob).strip().replace("\\", "/")
    if not g:
        raise ValueError("empty glob")
    if "\0" in g:
        raise ValueError("a glob cannot hold a NUL character")
    if g.startswith(("/", "~")) or re.match(r"[A-Za-z]:", g):
        raise ValueError("%r is not relative: a glob is relative to its directory (use --path DIR for another one)" % glob)
    parts = [p for p in g.split("/") if p not in ("", ".")]
    if ".." in parts:
        raise ValueError("%r leaves its directory (..)" % glob)
    return "/".join(parts) or "**"


def private_covers_all(glob):
    """Would this glob (normalized) cover the whole directory?"""
    parts = glob.split("/")
    while parts and parts[-1] == "**":
        parts.pop()
    return parts in ([], ["*"], ["**", "*"])


def private_part_regex(part):
    out, i, n = [], 0, len(part)
    while i < n:
        c = part[i]
        i += 1
        if c == "*":
            while i < n and part[i] == "*":
                i += 1
            out.append("[^/]*")
        elif c == "?":
            out.append("[^/]")
        elif c == "[":
            j = i
            if j < n and part[j] in "!^":
                j += 1
            if j < n and part[j] == "]":
                j += 1
            while j < n and part[j] != "]":
                j += 1
            if j >= n:
                out.append(re.escape("["))
                continue
            body = part[i:j]
            neg = body[:1] in ("!", "^")
            body = re.sub(r"([\[\]^\\])", r"\\\1", body[1:] if neg else body)
            out.append("[%s%s]" % ("^" if neg else "", body))
            i = j + 1
        else:
            out.append(re.escape(c))
    return "".join(out)


def private_glob_regex(glob, ignorecase):
    """A normalized glob → a compiled regular expression over the path below its directory. The glob matches the path
    or any directory on the way to it: naming a directory covers everything in it."""
    parts = [p for p in glob.split("/") if p]
    while parts and parts[-1] == "**":
        parts.pop()
    if not parts:
        body = ".+"
        tail = ""
    else:
        rx, last = "", len(parts) - 1
        for i, part in enumerate(parts):
            if part == "**":
                if not rx.endswith("(?:[^/]+/)*"):
                    rx += "(?:[^/]+/)*"
            else:
                rx += private_part_regex(part) + ("" if i == last else "/")
        body, tail = rx, "(?:/.*)?"
    return re.compile("^(?:%s)%s$" % (body, tail), re.S | (re.I if ignorecase else 0))


# ── the list ─────────────────────────────────────────────────────────────────────────────────────────────────────────

def private_validate(data):
    """None for a well-formed list, else what is wrong with it."""
    if not isinstance(data, dict):
        return "expected an object with version and paths fields"
    if type(data.get("version")) is not int or data["version"] != 1:
        return "unsupported version %r (this orch reads version 1)" % (data.get("version"),)
    paths = data.get("paths")
    if not isinstance(paths, dict):
        return "paths must be an object of directory → list of globs"
    for directory, globs in paths.items():
        if not isinstance(directory, str) or not directory.strip() or "\0" in directory:
            return "a directory name is empty or not text"
        if not isinstance(globs, list):
            return "the globs of %s are not a list" % directory
        for g in globs:
            if not isinstance(g, str):
                return "a glob of %s is not text" % directory
            try:
                private_glob_regex(private_norm_glob(g), False)
            except (ValueError, re.error) as ex:
                return "a glob of %s is invalid: %s" % (directory, ex)
    return None


def private_read():
    """(data, error): a missing file is an empty list; a file that cannot be read or is malformed is an error, never
    an empty list."""
    empty = {"version": 1, "paths": {}}
    try:
        text = _read_text_retry(PRIVATE_PATHS_FILE, encoding="utf-8-sig")
    except FileNotFoundError:
        return empty, None
    except (OSError, UnicodeDecodeError) as ex:
        return None, "%s is unreadable: %s" % (PRIVATE_PATHS_FILE, ex)
    try:
        data = json.loads(text)
    except ValueError as ex:
        return None, "%s is not valid JSON: %s" % (PRIVATE_PATHS_FILE, ex)
    problem = private_validate(data)
    if problem:
        return None, "%s: %s" % (PRIVATE_PATHS_FILE, problem)
    return data, None


def private_rules(data=None):
    """([PrivateRule …], error). With no argument the list is read from the file."""
    if data is None:
        data, err = private_read()
        if err:
            return [], err
    try:
        return [PrivateRule(d, private_norm_glob(g)) for d, globs in data["paths"].items() for g in globs], None
    except (ValueError, re.error) as ex:
        return [], "%s: %s" % (PRIVATE_PATHS_FILE, ex)


def private_save(mutate):
    """Change the list under the home lock: read again and validate inside it, never overwrite a list that cannot be
    read, and write atomically. `mutate(paths)` edits the {directory: [glob]} dict and returns what the caller wants."""
    with state_lock(ORCH_HOME / ".state.lock"):
        data, err = private_read()
        if err:
            raise SystemExit("orch: %s\nFix or delete the file first; until then every read of a private path is denied." % err)
        result = mutate(data["paths"])
        data["paths"] = {d: g for d, g in data["paths"].items() if g}
        problem = private_validate(data)
        if problem:
            raise SystemExit("orch: not saved: %s" % problem)
        write_json(PRIVATE_PATHS_FILE, data)
        return result


# ── matching ─────────────────────────────────────────────────────────────────────────────────────────────────────────

_private_origins = {}


def private_origin(path):
    """(top key, main key) when `path` lies in a linked git worktree: its top and the key of the main working tree it
    belongs to. The rules of the main tree apply to a worktree's files at the same relative paths. None otherwise."""
    p = str(path)
    if p not in _private_origins:
        origin = None
        try:
            top, common = git_walk(Path(p))
            if common is not None:
                main = common.parent if common.name == ".git" else top
                if private_key(main) != private_key(top):
                    origin = (private_key(top), private_key(main))
        except (OSError, RuntimeError, ValueError):
            origin = None
        _private_origins[p] = origin
    return _private_origins[p]


def private_rule_for_key(key, rules, origin=None):
    """The first rule that covers the path with this key, or None. `origin` is the linked-worktree origin of the path."""
    for r in rules:
        if key.startswith(r.prefix) and r.rx.match(key[len(r.prefix):]):
            return r
    if origin:
        top, main = origin
        tp = top if top.endswith("/") else top + "/"
        if key.startswith(tp):
            rel = key[len(tp):]
            for r in rules:
                if r.dk == main and r.rx.match(rel):
                    return r
    return None


def private_absolute(text, base):
    """A path as written → an absolute one: `~` expanded, a relative path taken from `base`, Git Bash `/c/…` as `C:/…`."""
    text = os.path.expanduser(str(text)) if str(text).startswith("~") else str(text)
    if IS_WINDOWS:
        m = re.match(r"^/([A-Za-z])(?=/|$)", text)
        if m:
            text = m.group(1).upper() + ":" + text[2:]
    elif re.match(r"[A-Za-z]:[\\/]", text):
        text = local_path(text)
    return text if os.path.isabs(text) else os.path.join(str(base), text)


def private_candidates(text, base):
    """[(key, absolute path)] for a path: as written (`..` collapsed) and as the file system resolves it (symlinks
    followed). A path is private when any of them is."""
    p = private_absolute(text, base)
    out = [(private_key(os.path.normpath(p)), os.path.normpath(p))]
    try:
        real = str(Path(p).resolve())
    except (OSError, RuntimeError, ValueError):
        real = None
    if real:
        k = private_key(real)
        if k != out[0][0]:
            out.append((k, real))
    return out


def private_match(text, rules, base):
    """The rule that makes this path private, or None."""
    if not rules:
        return None
    for key, path in private_candidates(text, base):
        rule = private_rule_for_key(key, rules, private_origin(path))
        if rule:
            return rule
    return None


def private_near(a, b):
    return a == b or a.startswith(b.rstrip("/") + "/")


def private_related(key, origin, rules):
    """The rules that can touch anything at or below the path with this key: of a directory it lies in or that lies in
    it, of the main tree of the worktree it is in, or of a project whose conventional worktree folder (<project>.wt)
    it overlaps. A search elsewhere is allowed at once."""
    out = []
    for r in rules:
        wt = r.dk + ".wt"
        if (private_near(key, r.dk) or private_near(r.dk, key) or (origin and origin[1] == r.dk)
                or private_near(key, wt) or private_near(wt, key)):
            out.append(r)
    return out


def private_scan(start, rules, limit=1, count=False, accept=None):
    """(hits, truncated): the private entries under the directory `start`, at most `limit` of them. A hit is
    (path, rule, is_directory). Without `count`, a directory a rule covers is one hit (when `accept` is given its files
    are judged one by one); with it every file of such a directory is a hit, and an empty one counts once. `accept(path,
    is_directory)` narrows what counts. A directory a rule does not cover is skipped when it is a Git or dependency
    folder. The walk is bounded: `truncated` says it stopped at the cap or the time limit before it was done."""
    start = os.path.realpath(str(start))
    key = private_key(start)
    origin = private_origin(start)
    rules = private_related(key, origin, rules)
    hits = []
    if not rules:
        return hits, False
    lower = private_lowering(key)
    visited, deadline = 0, time.monotonic() + PRIVATE_WALK_SECONDS
    first = private_rule_for_key(key, rules, origin)
    stack = [(start, key, origin, first)]
    while stack:
        path, pkey, porigin, covered = stack.pop()
        try:
            with os.scandir(path) as it:
                entries = list(it)
        except OSError:
            continue
        if covered and count and not entries:
            hits.append((path, covered, True))
            if len(hits) >= limit:
                return hits, False
        if path != start and any(e.name == ".git" for e in entries):
            porigin = private_origin(path)
        for e in entries:
            visited += 1
            if visited > PRIVATE_VISIT_CAP or (visited % 256 == 0 and time.monotonic() > deadline):
                return hits, True
            ekey = private_join_key(pkey, e.name, lower)
            try:
                is_dir = e.is_dir(follow_symlinks=False)
                is_link = e.is_symlink()
            except OSError:
                continue
            rule = covered or private_rule_for_key(ekey, rules, porigin)
            if not rule and is_link:             # a link whose target is private
                try:
                    rule = private_rule_for_key(private_key(os.path.realpath(e.path)), rules, None)
                except (OSError, ValueError):
                    rule = None
            if is_dir:
                if not rule and e.name in PRIVATE_PRUNE:
                    continue
                if rule and not count and accept is None:
                    hits.append((e.path, rule, True))
                    if len(hits) >= limit:
                        return hits, False
                    continue
                stack.append((e.path, ekey, porigin, rule))
            elif rule and (accept is None or accept(e.path, False)):
                hits.append((e.path, rule, False))
                if len(hits) >= limit:
                    return hits, False
    return hits, False


def private_files_under(directory, cap=2000):
    """Up to `cap` file paths under a directory (links not followed)."""
    out = []
    for root, _dirs, files in os.walk(str(directory)):
        out += [os.path.join(root, f) for f in files]
        if len(out) >= cap:
            break
    return out


# ── the hook's tools ─────────────────────────────────────────────────────────────────────────────────────────────────

PRIVATE_LIST_DENIAL = ("Lanewise private paths: the private path list is changed with `orch private add|remove`, by "
                       "the operator's decision, not by editing the file.")


def private_list_key():
    return private_key(PRIVATE_PATHS_FILE)


def private_denial(rule, what):
    return ("Lanewise private paths: %s is private (rule %s). Claude and its subagents cannot read or change private "
            "paths. %s; do not work around this denial." % (what, rule.label(), PRIVATE_LOCAL_HINT))


# ripgrep's file types (`type` of Grep) as extensions; a type not listed here could match anything
RG_TYPES = {
    "js": ("js", "jsx", "mjs", "cjs"), "ts": ("ts", "tsx", "mts", "cts"), "py": ("py", "pyi"), "rust": ("rs",),
    "rs": ("rs",), "go": ("go",), "java": ("java",), "c": ("c", "h"), "cpp": ("cpp", "cc", "cxx", "hpp", "hh", "h"),
    "cs": ("cs",), "md": ("md", "markdown"), "markdown": ("md", "markdown"), "json": ("json",),
    "yaml": ("yaml", "yml"), "toml": ("toml",), "html": ("html", "htm"), "css": ("css", "scss", "sass", "less"),
    "sh": ("sh", "bash", "zsh"), "txt": ("txt",), "xml": ("xml",), "sql": ("sql",), "php": ("php",), "rb": ("rb",),
    "ruby": ("rb",), "swift": ("swift",), "kotlin": ("kt", "kts"), "lua": ("lua",), "pdf": ("pdf",),
    "csv": ("csv",), "log": ("log",), "ini": ("ini",),
}


def private_braces(pattern):
    m = re.search(r"\{([^{}]*)\}", pattern)
    if not m:
        return [pattern]
    out = []
    for alt in m.group(1).split(","):
        out += private_braces(pattern[:m.start()] + alt + pattern[m.end():])
    return out


def private_grep_includes(file_path, root, glob, type_):
    """Could a Grep over `root` with this `glob` and `type` read the file? True whenever it cannot be told."""
    name = os.path.basename(file_path)
    if type_:
        exts = RG_TYPES.get(str(type_).lower())
        if exts is not None and name.rsplit(".", 1)[-1].lower() not in exts:
            return False
    if glob:
        try:
            rel = os.path.relpath(file_path, root).replace("\\", "/")
        except ValueError:
            return True
        patterns = [p for p in re.split(r"[\s,]+(?![^{]*})", str(glob).strip()) if p]
        positive = [p for p in patterns if not p.startswith("!")]
        for p in patterns:
            if p.startswith("!") and any(private_glob_match(a, rel, name) for a in private_braces(p[1:])):
                return False
        if positive and not any(private_glob_match(a, rel, name) for p in positive for a in private_braces(p)):
            return False
    return True


def private_glob_match(pattern, rel, name):
    anchored = pattern.startswith("/")
    pattern = pattern.strip("/")
    try:
        if "/" not in pattern and not anchored:
            return bool(private_glob_regex(private_norm_glob(pattern), PRIVATE_FOLD).match(name))
        return bool(private_glob_regex(private_norm_glob(pattern), PRIVATE_FOLD).match(rel))
    except (ValueError, re.error):
        return True


def private_grep_decision(ti, cwd, rules):
    text = ti.get("path") or cwd
    rule = private_match(text, rules, cwd)
    if rule:
        return private_denial(rule, "the searched path")
    path = private_absolute(text, cwd)
    if not os.path.isdir(path):
        return None
    glob, type_ = ti.get("glob"), ti.get("type")
    filtered = bool(glob or type_)
    hits, truncated = private_scan(path, rules, limit=1,
                                   accept=(lambda p, d: private_grep_includes(p, path, glob, type_)) if filtered else None)
    if hits:
        return private_denial(hits[0][1], "something under the searched path") + \
            " Narrow `path` or `glob` to leave it out."
    if truncated:
        return ("Lanewise private paths: the searched tree is too large to check for private paths (rules apply "
                "here). Narrow `path`.")
    return None


# a command that reads a whole tree: the programs, and which of them search the current directory when given no path
PRIVATE_READERS = {"grep", "egrep", "fgrep", "zgrep", "rg", "ag", "ack", "find", "tar", "zip", "cp", "rsync", "xargs",
                   "select-string", "sls", "findstr", "git grep", "fd", "bsdtar", "7z"}
PRIVATE_IMPLICIT_ROOT = {"rg", "ag", "ack", "find", "git grep", "fd", "select-string", "sls", "findstr"}
PRIVATE_GREPS = {"grep", "egrep", "fgrep", "zgrep"}
PRIVATE_WRAPPERS = {"sudo", "env", "time", "nice", "nohup", "exec", "command", "builtin", "xargs", "stdbuf", "timeout"}
PRIVATE_CD = {"cd", "pushd", "chdir", "set-location", "sl"}


def private_shell_tokens(text, depth=0):
    """[(token, starts a command)] of a shell command line read as plain text: quotes dropped, `;|&<>()`{}` and
    newlines separating, `\\ ` an escaped space, and the inside of every quoted string or `-c` argument read again.
    Nothing is expanded or run."""
    tokens, cur, in_tok, start, quote = [], [], False, True, None
    i, n = 0, len(text)

    def flush(next_start):
        nonlocal cur, in_tok, start
        if in_tok:
            tokens.append(("".join(cur), start))
            cur, in_tok = [], False
            start = next_start
        elif next_start:
            start = True

    while i < n:
        c = text[i]
        i += 1
        if quote:
            if c == quote:
                quote = None
            elif c == "\\" and quote == '"' and i < n and text[i] in '"\\$`':
                cur.append(text[i])
                i += 1
            else:
                cur.append(c)
            continue
        if c in "'\"":
            quote, in_tok = c, True
        elif c == "\\" and i < n and text[i] in " \t":
            cur.append(text[i])
            in_tok = True
            i += 1
        elif c in " \t":
            flush(False)
        elif c in ";|&(`\n\r":
            flush(True)
            start = True
        elif c in "<>){}$," and not (c == "$" and i < n and text[i] not in "({"):
            flush(False)
        else:
            cur.append(c)
            in_tok = True
    flush(False)
    if depth < 3:
        for tok, _ in list(tokens):
            if re.search(r"[\s;|&<>()`$]", tok):
                tokens += private_shell_tokens(tok, depth + 1)
    return tokens


def private_token_pieces(tok):
    """The parts of a token that may be a path: itself, each part split at `=`, `:` and `,` (a drive letter kept), and
    each without a leading $VAR."""
    m = re.match(r"^[A-Za-z]:(?=[/\\])", tok)
    head = m.group(0) if m else ""
    parts = re.split(r"[=:,]", tok[len(head):])
    pieces = [tok] + [(head if i == 0 else "") + p for i, p in enumerate(parts) if p]
    pieces += [re.sub(r"^\$\{?[\w:]+\}?", "", p) for p in list(pieces) if p.startswith("$")]
    return [p for p in dict.fromkeys(pieces) if p and len(p) < 2048 and "\0" not in p]


def private_programs(words):
    """The programs a command runs: its first word, what follows a wrapper (sudo, xargs, …), and `git grep`."""
    programs, expect = set(), True
    lowered = [w.lower() for w in words]
    for w in lowered:
        name = re.sub(r"\.(exe|cmd|bat|ps1)$", "", os.path.basename(w.replace("\\", "/")))
        if expect and not w.startswith("-") and "=" not in w:
            programs.add(name)
            expect = name in PRIVATE_WRAPPERS
        elif not w.startswith("-"):
            expect = False
    if "git" in programs and "grep" in lowered:
        programs.add("git grep")
    return programs


def private_exempt_words(words):
    """Indexes of the words of a command that are not read as paths: the values of `--input` in
    `orch run local --private` (the one way to process private files is to name them), and everything after
    `orch private check`."""
    out, lowered = set(), [w.lower() for w in words]
    for i, w in enumerate(lowered):
        if re.sub(r"\.(cmd|exe)$", "", os.path.basename(w.replace("\\", "/"))) != "orch":
            continue
        if lowered[i + 1:i + 3] == ["run", "local"] and "--private" in lowered:
            for j, x in enumerate(words):
                if x == "--input" and j + 1 < len(words):
                    out.add(j + 1)
                elif x.startswith("--input="):
                    out.add(j)
        elif lowered[i + 1:i + 3] == ["private", "check"]:
            out.update(range(i + 3, len(words)))
    return out


def private_bash_decision(command, cwd, rules):
    """Best effort, on the text of the command alone: deny when a word of it (read as a path from the directory the
    command runs in, or one it changes to) is private, a wildcard word expands to one, or a program that reads a whole
    tree runs over a folder that holds one. A mere mention of a private path is denied too."""
    import glob as globmod
    from itertools import islice
    commands = []
    for tok, starts in private_shell_tokens(command):
        if starts or not commands:
            commands.append([])
        commands[-1].append(tok)
    where = str(cwd)            # where the command being read runs: cd moves it, for the commands after it
    for words in commands:
        bases = [where]
        for i, w in enumerate(words[:-1]):      # git -C DIR: that command's words are found there too
            if w == "-C" and os.path.isdir(private_absolute(words[i + 1], where)):
                bases.append(private_absolute(words[i + 1], where))
        dirs, existing = [], False
        exempt = private_exempt_words(words)
        for index, tok in enumerate(words):
            if index in exempt:
                continue
            for piece in private_token_pieces(tok):
                wild = re.search(r"[*?\[]", piece)
                pathlike = bool(re.search(r"[/\\]|^[.~]", piece)) or piece.startswith("$")
                for base in bases:
                    absolute = private_absolute(piece, base)
                    if wild:
                        sep = max(piece.rfind("/", 0, wild.start()), piece.rfind("\\", 0, wild.start()))
                        rule = private_match(piece[:sep] or "/", rules, base) if sep >= 0 else None
                        if not rule:
                            try:
                                found = list(islice(globmod.iglob(absolute), 2000))
                            except (OSError, ValueError, re.error):
                                found = []
                            rule = next((r for r in (private_match(f, rules, base) for f in found) if r), None)
                        if rule:
                            return private_denial(rule, "a path this command names")
                        continue
                    if not (pathlike or os.path.lexists(absolute)):
                        continue
                    rule = private_match(piece, rules, base)
                    if rule:
                        return private_denial(rule, "a path this command names")
                    if os.path.lexists(absolute):
                        existing = True
                        if os.path.isdir(absolute) and absolute not in dirs:
                            dirs.append(absolute)
        if words[0].lower() in PRIVATE_CD and len(words) > 1:
            target = private_absolute(os.path.expanduser(words[1]), where)
            if os.path.isdir(target):
                where = target
            continue
        programs = private_programs(words)
        readers = programs & PRIVATE_READERS
        if not readers:
            continue
        recursive = any(re.match(r"^-[a-z]*r|^--(dereference-)?recursive$", w, re.I) for w in words[1:])
        roots = dirs
        if not existing and (readers & PRIVATE_IMPLICIT_ROOT or (readers & PRIVATE_GREPS and recursive)):
            roots = [where]             # no path named: it searches where it runs
        for root in roots:
            hits, truncated = private_scan(root, rules, limit=1)
            if hits:
                return private_denial(hits[0][1], "a folder this command searches or copies holds a path that") + \
                    " Name the files you may read instead."
            if truncated:
                return ("Lanewise private paths: a folder this command searches is too large to check for private "
                        "paths. Name the files you may read instead.")
    return None


def private_guard_decision(raw):
    """The reason to deny this PreToolUse call, or None to allow it. Raises on an internal error (the caller denies)."""
    rules, err = private_rules()
    if err is None and not rules:
        return None
    try:
        data = json.loads(raw) if raw.strip() else None
    except ValueError:
        data = None
    if not isinstance(data, dict):
        return "Lanewise private paths: the hook input could not be read, so the call cannot be checked (orch private list)."
    tool = data.get("tool_name")
    if tool not in PRIVATE_GUARDED:
        return None
    if err is not None:
        return "Lanewise private paths: the private path list cannot be read: orch private list"
    ti = data.get("tool_input")
    ti = ti if isinstance(ti, dict) else {}
    cwd = data.get("cwd") if isinstance(data.get("cwd"), str) and data.get("cwd") else os.getcwd()
    if tool in PRIVATE_FILE_TOOLS:
        target = ti.get("file_path") or ti.get("notebook_path") or ti.get("path")
        if not isinstance(target, str) or not target:
            return None
        if tool != "Read" and tool != "NotebookRead" and any(k == private_list_key() for k, _ in
                                                               private_candidates(target, cwd)):
            return PRIVATE_LIST_DENIAL
        rule = private_match(target, rules, cwd)
        return private_denial(rule, "this path") if rule else None
    if tool == "Grep":
        return private_grep_decision(ti, cwd, rules)
    if tool in PRIVATE_SHELL_TOOLS:
        command = ti.get("command")
        if not isinstance(command, str) or not command:
            return None
        if "private_paths.json" in command.lower():
            return PRIVATE_LIST_DENIAL
        return private_bash_decision(command, cwd, rules)
    return None          # Glob and LS list names only: names are not protected


def private_guard_main():
    """`orch hook private-guard`: deny a tool call that would read or change a private path. Unlike every other hook it
    fails closed: an unreadable list or an error in the check denies the guarded tools, so a crash never opens the
    files. It prints only the denial, and never to stderr."""
    try:
        if not PRIVATE_PATHS_FILE.exists():
            return 0
        raw = sys.stdin.read() if not sys.stdin.isatty() else ""
        reason = private_guard_decision(raw)
    except Exception:
        reason = "Lanewise private paths: the check failed with an internal error, so the call is denied (orch private list)."
    if reason:
        print(json.dumps({"hookSpecificOutput": {"hookEventName": "PreToolUse", "permissionDecision": "deny",
                                                 "permissionDecisionReason": reason}}, ensure_ascii=False))
    return 0


# ── orch run, the manual lane, the status line ───────────────────────────────────────────────────────────────────────

def private_run_refusal(cwd):
    """Why an executor must not start in `cwd`, or None: its folder holds private paths (or the list cannot be read)."""
    rules, err = private_rules()
    if err:
        return "the private path list cannot be read (orch private list): no executor starts until it is fixed"
    if not rules:
        return None
    hits, truncated = private_scan(cwd, rules, limit=1)
    if hits:
        return ("the working directory holds private paths (orch private list): run in a worktree that does not "
                "contain them (orch worktree add — untracked and ignored files are not copied), or use orch run local "
                "--private. A private path that git tracks is in the worktree too: then only orch run local --private "
                "can work on it")
    if truncated:
        return ("the working directory is too large to check for private paths (orch private list): run in a worktree "
                "or a smaller folder")
    return None


def private_input_refusal(inputs, cwd):
    """For a local run without --private: the first input that is private, as a message, else None."""
    rules, err = private_rules()
    if err:
        return "the private path list cannot be read (orch private list): no input can be checked"
    for path in inputs:
        rule = private_match(path, rules, cwd)
        if rule:
            return "private input needs --private: %s is private (rule %s)" % (path, rule.label())
    return None


def private_tracked_hit(base):
    """True when a file git tracks at `base` (default HEAD) in the project is private, so a worktree of it would hold it;
    None when it cannot be told."""
    import subprocess
    rules, err = private_rules()
    if err:
        return None
    if not rules:
        return False
    proj = project_dir()
    top = git(["rev-parse", "--show-toplevel"], proj)
    if top is None or top.returncode != 0:
        return None
    try:
        r = subprocess.run(["git", "ls-tree", "-r", "--name-only", "-z", "--full-tree", base or "HEAD"],
                           cwd=top.stdout.strip(), stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    except OSError:
        return None
    if r.returncode != 0:
        return None
    key = private_key(top.stdout.strip())
    lower = private_lowering(key)
    return any(private_rule_for_key(private_join_key(key, n, lower), rules) for n in
               r.stdout.decode("utf-8", "replace").split("\0") if n)


def private_manual_refusal(writes, base=None):
    """Why a manual agent must not be given a task, or None: the folder it would work in holds private paths."""
    rules, err = private_rules()
    if err:
        return "the private path list cannot be read (orch private list): no manual task is handed out until it is fixed"
    if not rules:
        return None
    where = ("a worktree of tracked files, and some of them are private" if writes else
             "the project folder, which holds private paths")
    if writes:
        tracked = private_tracked_hit(base)
        if tracked is None:
            return "the files a worktree would hold cannot be checked for private paths (orch private list)"
        if not tracked:
            return None
    else:
        hits, truncated = private_scan(project_dir(), rules, limit=1)
        if not hits and not truncated:
            return None
        if not hits:
            where = "the project folder, too large to check for private paths"
    return ("the folder the manual agent would work in is %s (orch private list): a manual agent reads what is in "
            "its folder. Process them with orch run local --private, or hand out the task from a project that does "
            "not hold them" % where)


def private_status_line(where):
    """'Private paths: 3 rules, 12 files (enforced …; orch private list)' for a project that has private paths, else
    None. The count stops at PRIVATE_COUNT_CAP."""
    if not PRIVATE_PATHS_FILE.exists():
        return None
    rules, err = private_rules()
    if err:
        return ("Private paths: the list cannot be read, so Read, Edit, Write, Grep and Bash are denied until it is "
                "fixed (orch private list)")
    key = private_key(where)
    related = private_related(key, private_origin(where), rules)
    if not related:
        return None
    hits, truncated = private_scan(where, related, limit=PRIVATE_COUNT_CAP, count=True)
    files = private_count(hits, truncated)
    return "Private paths: %d rule%s, %s file%s (enforced for Claude and executors; orch private list)" % (
        len(related), "" if len(related) == 1 else "s", files, "" if files == 1 else "s")


# ── orch private ─────────────────────────────────────────────────────────────────────────────────────────────────────

def private_count(hits, truncated):
    """How many files a count found: a number, or '1000+' when it stopped at its limit."""
    return "%d+" % PRIVATE_COUNT_CAP if len(hits) >= PRIVATE_COUNT_CAP or truncated else len(hits)


def cmd_private(a):
    if a.action in ("add", "remove") and os.environ.get("ORCH_WORKER"):
        raise SystemExit("orch: you are an executor (ORCH_WORKER) — only the orchestrator's operator changes the "
                         "private path list")
    if a.action == "check":
        rules, err = private_rules()
        if err:
            print("orch: %s" % err, file=sys.stderr)
            return 2
        found = False
        for text in a.paths:
            rule = private_match(text, rules, os.getcwd())
            found = found or bool(rule)
            print("private: %s (rule %s)" % (text, rule.label()) if rule else "not private: %s" % text)
        return 1 if found else 0
    real = Path(a.path).resolve() if a.path else project_dir()      # where the files are; its key names the directory
    directory = canon_path(real)
    if a.action == "list":
        data, err = private_read()
        if err:
            print("orch: %s" % err, file=sys.stderr)
            return 2
        shown, files = dict(data["paths"]), None
        if not a.all:
            near = {r.directory for r in private_related(private_key(real), private_origin(real), private_rules(data)[0])}
            shown = {d: g for d, g in shown.items() if d in near}
            if shown:
                hits, truncated = private_scan(real, private_rules({"version": 1, "paths": shown})[0],
                                               limit=PRIVATE_COUNT_CAP, count=True)
                files = private_count(hits, truncated)
        if a.json:
            print(json.dumps({"version": 1, "paths": shown, "files": files}, ensure_ascii=False, indent=2))
            return 0
        if not shown:
            print("No private paths%s. Add some: orch private add <glob>" % ("" if a.all else " apply to %s" % directory))
            return 0
        for d, globs in sorted(shown.items()):
            print(d)
            for g in globs:
                print("  " + g)
        if files is not None:
            print("%s file%s match here now. Claude, its subagents and cloud executors are denied them; only "
                  "orch run local --private --input … reads them." % (files, "" if files == 1 else "s"))
        return 0
    try:
        globs = [private_norm_glob(g) for g in a.globs]
    except ValueError as ex:
        print("orch: %s" % ex, file=sys.stderr)
        return 2
    if a.action == "add":
        whole = [g for g in globs if private_covers_all(g)]
        if whole and not a.force:
            print("orch: %s would cover the whole directory %s: name what is private, or pass --force" % (
                ", ".join(repr(g) for g in whole), directory), file=sys.stderr)
            return 2

        def add(paths):
            have = paths.setdefault(directory, [])
            new = [g for g in dict.fromkeys(globs) if g not in have]
            have.extend(new)
            return new, [g for g in dict.fromkeys(globs) if g not in new]
        new, known = private_save(add)
        if new:
            hits, truncated = private_scan(real, private_rules({"version": 1, "paths": {directory: new}})[0],
                                           limit=PRIVATE_COUNT_CAP, count=True)
            n = private_count(hits, truncated)
            print("Added to %s: %s (%s existing file%s match). Claude, its subagents and cloud executors can no "
                  "longer read them; only orch run local --private --input … can." % (
                      directory, ", ".join(new), n, "" if n == 1 else "s"))
        if known:
            print("Already listed: %s" % ", ".join(known))
        return 0

    def remove(paths):
        have = paths.get(directory, [])
        gone = [g for g in dict.fromkeys(globs) if g in have]
        paths[directory] = [g for g in have if g not in gone]
        return gone, [g for g in dict.fromkeys(globs) if g not in gone]
    gone, missing = private_save(remove)
    if gone:
        print("Removed from %s: %s" % (directory, ", ".join(gone)))
    if missing:
        print("Not listed for %s: %s" % (directory, ", ".join(missing)))
    return 0 if gone else 1
