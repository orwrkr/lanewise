# ───────────────────────── private paths: files that must not reach Claude or a cloud executor ─────────────────────────
#
# ~/.lanewise/private_paths.json: {"version": 1, "paths": {"<directory>": ["<glob>", …]}}. A directory's globs apply to
# it and everything below, relative to it; `**` is any depth (as a whole path segment), `{a,b}` is an alternative, a
# glob that names a directory covers everything in it. The PreToolUse hook (`orch hook private-guard`) denies the tools
# of Claude and its subagents that would read or change such a path; `orch run` and the manual lane refuse to start an
# executor in a folder that holds one. Only `orch run local --private --input …` takes them. An unreadable or malformed
# list means everything is denied: it is never read as "nothing is private".
#
# The guard stops a well-meaning Claude from reading private files by accident, and makes a deliberate workaround an
# obvious, deliberate step. It is not a sandbox: Bash is judged on the text of the command alone, best effort.

PRIVATE_PATHS_FILE = ORCH_HOME / "private_paths.json"
PRIVATE_FOLD = IS_WINDOWS or sys.platform == "darwin"       # file names that differ only in case are one name here
PRIVATE_PRUNE = {".git", "node_modules", ".venv", "venv", "__pycache__"}    # not searched for links, unless a rule can match in them
PRIVATE_COUNT_CAP = 1000          # a count stops here and says `1000+`
PRIVATE_VISIT_CAP = 300000        # directory entries one walk looks at; past it the walk is "too large to check"
PRIVATE_WALK_SECONDS = 6.0        # the hook's own timeout is 30 s
PRIVATE_LINK_VISITS = 20000       # entries looked at for links in folders no rule can match in (best effort)
PRIVATE_LINK_SECONDS = 1.0
PRIVATE_BRACE_CAP = 64            # alternatives one glob may expand to
PRIVATE_GUARDED = ("Read", "Edit", "Write", "MultiEdit", "NotebookEdit", "NotebookRead", "Grep", "Glob", "LS",
                   "Bash", "PowerShell")
PRIVATE_FILE_TOOLS = ("Read", "Edit", "Write", "MultiEdit", "NotebookEdit", "NotebookRead")
PRIVATE_SHELL_TOOLS = ("Bash", "PowerShell")
PRIVATE_LOCAL_HINT = "Process private files with `orch run local --private --input <paths>` or ask the operator"


class PrivateRule(object):
    """One glob of one directory: `dk` is the directory's comparison key, `prefix` the key every path under it starts
    with, `alts` the glob's alternatives (braces expanded), each as (names, regular expression over the path below the
    directory); a name is None for `**`."""
    __slots__ = ("directory", "glob", "dk", "prefix", "alts")

    def __init__(self, directory, glob):
        self.directory, self.glob = directory, glob
        self.dk = private_key(directory)
        self.prefix = self.dk if self.dk.endswith("/") else self.dk + "/"
        fold = PRIVATE_FOLD or private_is_drive_key(self.dk)
        self.alts = []
        for g in private_glob_alternatives(glob):
            names = [None if p == "**" else re.compile("^(?:%s)$" % private_part_regex(p), re.S | (re.I if fold else 0))
                     for p in g.split("/") if p]
            while names and names[-1] is None:
                names.pop()
            self.alts.append((names, private_glob_regex(g, fold)))

    def label(self):
        return "'%s' of %s" % (self.glob, self.directory)

    def match(self, rel):
        """Does the path below the directory (`/`-separated) match: the glob names it or a folder on the way to it."""
        return any(rx.match(rel) for _, rx in self.alts)

    def inside(self, segments):
        """Could a path below the folder with these names (relative to the directory) match? A `**` fits anything; a
        glob that is used up on the way names a folder, which covers everything below it."""
        for names, _ in self.alts:
            for i, seg in enumerate(segments):
                if i >= len(names) or names[i] is None:
                    return True
                if not names[i].match(seg):
                    break
            else:
                return True
        return False


def private_is_drive_key(key):
    return bool(re.match(r"[a-z]:/", key))


def private_win_names(s):
    """What Windows reads as one name: no trailing dots or spaces on a name, nothing from a `:` on (`a.txt::$DATA` and
    `a.txt:stream` are `a.txt`). A drive or a `//server/share` is kept as it is."""
    prefix = ""
    m = re.match(r"^(?:[A-Za-z]:|//[^/]+/[^/]+)", s)
    if m:
        prefix, s = m.group(0), s[m.end():]
    out = []
    for part in s.split("/"):
        if part not in ("", ".", ".."):
            part = part.split(":", 1)[0].rstrip(". ") or part
        out.append(part)
    return prefix + "/".join(out)


def private_key(path):
    """The comparison form of a path: slashes, `/mnt/c/…` as `c:/…` (canon_path), no trailing slash, the Windows
    namespace forms (`\\\\?\\C:\\…`, `\\\\?\\UNC\\server\\share\\…`, `\\\\.\\C:\\…`) as the plain path, and lower case where
    the file system does not tell cases apart."""
    s = str(path).replace("\\", "/")
    if s[:8].upper() == "//?/UNC/":
        s = "//" + s[8:]
    elif s[:4] in ("//?/", "//./"):
        s = s[4:]
    if IS_WINDOWS:
        s = private_win_names(s)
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


def private_expand_braces(text):
    """`a{b,c}d` → ['abd', 'acd'], nested braces too; a brace pair with no comma is literal."""
    m = re.search(r"\{([^{}]*,[^{}]*)\}", text)
    if not m:
        return [text]
    out = []
    for alt in m.group(1).split(","):
        out += private_expand_braces(text[:m.start()] + alt + text[m.end():])
        if len(out) > PRIVATE_BRACE_CAP:
            raise ValueError("%r expands to more than %d alternatives" % (text, PRIVATE_BRACE_CAP))
    return out


def private_glob_alternatives(glob):
    """The normalized alternatives of a stored glob: its `{a,b}` braces expanded."""
    return list(dict.fromkeys(private_norm_glob(g) for g in private_expand_braces(private_norm_glob(glob))))


def private_covers_all(glob):
    """Would this glob (normalized, braces and all) cover the whole directory?"""
    for g in private_glob_alternatives(glob):
        parts = g.split("/")
        while parts and parts[-1] == "**":
            parts.pop()
        if parts in ([], ["*"], ["**", "*"]):
            return True
    return False


def private_glued_stars(glob):
    """The names of a glob that have `**` glued to other characters (`**.key`): there it is no more than `*`."""
    return [p for g in private_glob_alternatives(glob) for p in g.split("/") if "**" in p and p != "**"]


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
    """One normalized glob alternative → a compiled regular expression over the path below its directory. The glob
    matches the path or any directory on the way to it: naming a directory covers everything in it."""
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
        key = private_key(directory)
        if not (key.startswith("/") or private_is_drive_key(key)):
            return "the directory %r is not an absolute path (a relative one would match nothing)" % directory
        if not isinstance(globs, list):
            return "the globs of %s are not a list" % directory
        for g in globs:
            if not isinstance(g, str):
                return "a glob of %s is not text" % directory
            try:
                PrivateRule(directory, private_norm_glob(g))
            except (ValueError, re.error) as ex:
                return "a glob of %s is invalid: %s" % (directory, ex)
    return None


def private_list_present():
    """Does the list file (or a link of that name) exist? False only when the file system says there is no such file;
    any other failure (no permission to look, a folder that is a file) raises: it is not "no list"."""
    try:
        os.lstat(str(PRIVATE_PATHS_FILE))
    except FileNotFoundError:
        return False
    return True


def private_read():
    """(data, error): a missing file is an empty list; a file that cannot be read or is malformed is an error, never
    an empty list."""
    empty = {"version": 1, "paths": {}}
    try:
        text = _read_text_retry(PRIVATE_PATHS_FILE, encoding="utf-8-sig")
    except FileNotFoundError:
        try:                    # a link of that name that leads nowhere is not "no list"
            os.lstat(str(PRIVATE_PATHS_FILE))
        except FileNotFoundError:
            return empty, None
        except OSError as ex:
            return None, "%s is unreadable: %s" % (PRIVATE_PATHS_FILE, ex)
        return None, "%s is a link to nothing" % PRIVATE_PATHS_FILE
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
    belongs to. The rules that apply to the main tree apply to a worktree's files at the same relative paths. None
    otherwise."""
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


def private_mapped_keys(key, origin):
    """[key], and for a path in a linked worktree also the key of the same place in the main working tree: a rule that
    covers the one covers the other, wherever its directory lies (the main tree, below it or above it)."""
    out = [key]
    if origin:
        top, main = origin
        tp = top if top.endswith("/") else top + "/"
        mp = main if main.endswith("/") else main + "/"
        if key == top:
            out.append(main)
        elif key.startswith(tp):
            out.append(mp + key[len(tp):])
    return out


def private_rule_for_key(key, rules, origin=None):
    """The first rule that covers the path with this key, or None. `origin` is the linked-worktree origin of the path."""
    for k in private_mapped_keys(key, origin):
        for r in rules:
            if k.startswith(r.prefix) and r.match(k[len(r.prefix):]):
                return r
    return None


def private_could_hold(key, rules, origin=None):
    """Could a rule match something below the directory with this key? Yes when a rule's own directory is that folder
    or lies in it, or when the leading names of a glob fit the way down to it (a leading `**` fits any)."""
    for k in private_mapped_keys(key, origin):
        base = k.rstrip("/")
        for r in rules:
            if r.dk == base or r.dk.startswith(base + "/"):
                return True
            if k.startswith(r.prefix) and r.inside([s for s in k[len(r.prefix):].split("/") if s]):
                return True
    return False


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


def private_match_candidates(cands, rules):
    for key, path in cands:
        rule = private_rule_for_key(key, rules, private_origin(path))
        if rule:
            return rule
    return None


def private_match(text, rules, base):
    """The rule that makes this path private, or None."""
    if not rules:
        return None
    return private_match_candidates(private_candidates(text, base), rules)


def private_near(a, b):
    return a == b or a.startswith(b.rstrip("/") + "/")


def private_related(key, origin, rules):
    """The rules that can touch anything at or below the path with this key: of a directory it lies in or that lies in
    it (for a path in a linked worktree, as the same place in its main tree), or of a project whose conventional
    worktree folder (<project>.wt, next to the project or to a folder above it) it overlaps. A search elsewhere is
    allowed at once."""
    keys = private_mapped_keys(key, origin)
    out = []
    for r in rules:
        if any(private_near(k, r.dk) or private_near(r.dk, k) for k in keys):
            out.append(r)
            continue
        a = r.dk
        while a:
            if private_near(key, a + ".wt") or private_near(a + ".wt", key):
                out.append(r)
                break
            parent = a.rsplit("/", 1)[0]
            a = parent if parent != a else ""
    return out


def private_is_link(entry):
    """A symbolic link or, on Windows, a junction (or another reparse point) that leads somewhere else."""
    try:
        if entry.is_symlink():
            return True
        if IS_WINDOWS and getattr(entry.stat(follow_symlinks=False), "st_file_attributes", 0) & 0x400:
            return os.path.normcase(os.path.realpath(entry.path)) != os.path.normcase(os.path.abspath(entry.path))
    except OSError:
        return False
    return False


def private_scan(start, rules, limit=1, count=False, accept=None, links=True):
    """(hits, truncated): the private entries under the directory `start`, at most `limit` of them. A hit is
    (path, rule, is_directory). Without `count`, a directory a rule covers is one hit (when `accept` is given its files
    are judged one by one); with it every file of such a directory is a hit, and an empty one counts once. `accept(path,
    is_directory)` narrows what counts.

    The walk goes down only where a rule can match (a folder no rule's glob can reach is not walked, `node_modules`
    and `.git` included when a rule reaches into them). With `links` it also looks, best effort and within a small
    budget, for symbolic links and Windows junctions in the other folders (never following one): a link whose target
    any of `rules` makes private is a hit. `truncated` says the walk where a rule can match stopped at the cap or the
    time limit before it was done."""
    hits = []
    if not rules:
        return hits, False
    start = os.path.realpath(str(start))
    key = private_key(start)
    origin = private_origin(start)
    related = private_related(key, origin, rules)
    lower = private_lowering(key)
    visited, deadline = 0, time.monotonic() + PRIVATE_WALK_SECONDS
    link_visits, link_deadline = 0, None
    first = private_rule_for_key(key, related, origin)
    lexical, linked = [], []
    if first or private_could_hold(key, related, origin):
        lexical.append((start, key, origin, first))
    elif links:
        linked.append((start, key))
    while lexical or linked:
        if lexical:
            path, pkey, porigin, covered = lexical.pop()
            lex = True
        else:
            path, pkey = linked.pop()
            porigin, covered, lex = None, None, False
            if link_deadline is None:
                link_deadline = time.monotonic() + PRIVATE_LINK_SECONDS
        try:
            with os.scandir(path) as it:
                entries = list(it)
        except OSError:
            continue
        if lex:
            if covered and count and not entries:
                hits.append((path, covered, True))
                if len(hits) >= limit:
                    return hits, False
            if path != start and any(e.name == ".git" for e in entries):
                porigin = private_origin(path)
        for e in entries:
            if lex:
                visited += 1
                if visited > PRIVATE_VISIT_CAP or (visited % 256 == 0 and time.monotonic() > deadline):
                    return hits, True
            else:
                link_visits += 1
                if link_visits > PRIVATE_LINK_VISITS or (link_visits % 256 == 0 and time.monotonic() > link_deadline):
                    return hits, False
            ekey = private_join_key(pkey, e.name, lower)
            try:
                is_link = private_is_link(e)
                is_dir = not is_link and e.is_dir(follow_symlinks=False)
            except OSError:
                continue
            if is_link:                          # never followed; its own name, and where it leads, are judged
                rule = (covered or private_rule_for_key(ekey, related, porigin)) if lex else None
                if not rule and links:
                    rule = private_match(e.path, rules, path)
                if rule and (accept is None or accept(e.path, False)):
                    hits.append((e.path, rule, False))
                    if len(hits) >= limit:
                        return hits, False
                continue
            if not lex:
                if is_dir and e.name not in PRIVATE_PRUNE:
                    linked.append((e.path, ekey))
                continue
            rule = covered or private_rule_for_key(ekey, related, porigin)
            if is_dir:
                if rule and not count and accept is None:
                    hits.append((e.path, rule, True))
                    if len(hits) >= limit:
                        return hits, False
                elif rule or private_could_hold(ekey, related, porigin):
                    lexical.append((e.path, ekey, porigin, rule))
                elif links and e.name not in PRIVATE_PRUNE:
                    linked.append((e.path, ekey))
            elif rule and (accept is None or accept(e.path, False)):
                hits.append((e.path, rule, False))
                if len(hits) >= limit:
                    return hits, False
    return hits, False


# ── the hook's tools ─────────────────────────────────────────────────────────────────────────────────────────────────

PRIVATE_LIST_DENIAL = ("Lanewise private paths: the private path list, the guard's interpreter cache and the Lanewise "
                       "folder itself are changed by the operator (`orch private add`), not from a guarded call.")
PRIVATE_REMOVE_DENIAL = ("Lanewise private paths: only the operator removes private paths: they run `orch private "
                         "remove` in their own terminal or with `!`.")


def private_denial(rule, what):
    return ("Lanewise private paths: %s is private (rule %s). Claude and its subagents cannot read or change private "
            "paths. %s; do not work around this denial." % (what, rule.label(), PRIVATE_LOCAL_HINT))


def private_first_line(path):
    try:
        with open(str(path), encoding="utf-8", errors="replace") as f:
            return f.readline(4096).strip()
    except OSError:
        return ""


def private_protected():
    """{comparison key: kind} of what a guarded call must not touch: the list file, the hook's interpreter cache files
    (`.hook-python-*`), the interpreter path they name, and the personal folder as a whole; each also under the name its
    links resolve to. Reading the folder's other files is not touched."""
    out = {}

    def add(path, kind):
        keys = {private_key(path)}
        try:
            keys.add(private_key(Path(str(path)).resolve()))
        except (OSError, RuntimeError, ValueError):
            pass
        for k in keys:
            out.setdefault(k, kind)
    add(ORCH_HOME, "home")
    add(PRIVATE_PATHS_FILE, "list")
    try:
        names = os.listdir(str(ORCH_HOME))
    except OSError:
        names = []
    for n in names:
        if n.startswith(".hook-python-"):
            add(ORCH_HOME / n, "cache")
            line = private_first_line(ORCH_HOME / n)
            if line and "\0" not in line:
                add(line, "interpreter")
    return out


# programs that only look at the personal folder (`ls ~/.lanewise` is not a threat to the list); and the programs that
# change a file they are given (the cached interpreter is not to be replaced)
PRIVATE_HOME_HARMLESS = {"ls", "ll", "la", "dir", "stat", "du", "df", "tree", "cd", "pushd", "chdir", "set-location", "sl",
                         "echo", "test", "[", "pwd", "wc", "file", "realpath", "readlink", "basename", "dirname",
                         "get-childitem", "gci", "get-item", "gi", "resolve-path", "test-path"}
PRIVATE_INTERPRETER_WRITERS = {"cp", "mv", "rm", "ln", "install", "chmod", "chown", "chgrp", "truncate", "tee", "dd",
                               "rsync", "sed", "perl", "ed", "copy", "move", "del", "erase", "ren", "rename",
                               "copy-item", "move-item", "remove-item", "set-content", "out-file", "add-content",
                               "new-item", "rename-item", "set-itemproperty", "icacls", "takeown", "attrib"}


def private_protected_kind(key, protected):
    """What `private_protected` says of a path key; a file named like the interpreter cache in the personal folder is the
    cache even when it is not there yet."""
    kind = protected.get(key)
    if kind is None and "/.hook-python-" in key:
        parent, _, name = key.rpartition("/")
        if name.startswith(".hook-python-") and protected.get(parent) == "home":
            return "cache"
    return kind


def private_protected_denial(cands, protected, actual, command, piece):
    """PRIVATE_LIST_DENIAL when a path (its candidates) is one of the protected ones and this command may not touch it."""
    for key, _ in cands:
        kind = private_protected_kind(key, protected)
        if kind is None:
            continue
        if kind == "home" and actual in PRIVATE_HOME_HARMLESS:
            continue
        if kind == "interpreter" and actual not in PRIVATE_INTERPRETER_WRITERS and not re.search(
                r">>?\s*['\"]?" + re.escape(piece), command):
            continue
        return PRIVATE_LIST_DENIAL
    return None


# Claude Code's Grep tool description says its `glob` is split on spaces and on commas outside braces, one pattern
# each; the guard splits the same way, so a pattern that excludes a private file really does leave it out. The `type`
# of Grep is not used to narrow anything: ripgrep's type table is long and changes, so a private file under `path`
# counts as reachable whatever `type` is.

def private_braces(pattern):
    m = re.search(r"\{([^{}]*)\}", pattern)
    if not m:
        return [pattern]
    out = []
    for alt in m.group(1).split(","):
        out += private_braces(pattern[:m.start()] + alt + pattern[m.end():])
    return out


def private_grep_includes(file_path, root, glob):
    """Could a Grep over `root` with this `glob` read the file? True whenever it cannot be told."""
    name = os.path.basename(file_path)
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
    glob = ti.get("glob")
    # ripgrep does not follow links, so a link to a private path is not reached by a search (links=False)
    hits, truncated = private_scan(path, rules, limit=1, links=False,
                                   accept=(lambda p, d: private_grep_includes(p, path, glob)) if glob else None)
    if hits:
        return private_denial(hits[0][1], "something under the searched path") + \
            " Narrow `path` or `glob` to leave it out."
    if truncated:
        return ("Lanewise private paths: the searched tree is too large to check for private paths (rules apply "
                "here). Narrow `path`.")
    return None


# a command that reads a whole tree (or the files it is given: it matters when it is given a folder): the programs, and
# which of them search the current directory when given no path
PRIVATE_READERS = {"grep", "egrep", "fgrep", "zgrep", "rg", "ag", "ack", "find", "tar", "zip", "cp", "rsync", "xargs",
                   "select-string", "sls", "findstr", "git grep", "fd", "bsdtar", "7z",
                   "get-content", "gc", "cat", "type", "diff", "cmp", "less", "more", "head", "tail", "sed", "awk",
                   "sort", "strings", "xxd", "od", "base64"}
PRIVATE_IMPLICIT_ROOT = {"rg", "ag", "ack", "find", "git grep", "fd", "select-string", "sls", "findstr"}
PRIVATE_GREPS = {"grep", "egrep", "fgrep", "zgrep"}
# the programs that list a tree; a pipeline from one of them into a reader reads the tree
PRIVATE_LISTERS_ALWAYS = {"find", "fd", "tree", "git ls-files"}
PRIVATE_LISTERS_RECURSIVE = {"get-childitem", "gci", "ls", "dir"}
# what takes the names a lister prints as the files to read (a program that only reads the names as text is not one)
PRIVATE_PIPE_SINKS = {"foreach-object", "%", "foreach", "xargs", "get-content", "gc", "cat", "type", "select-string", "sls",
                      "copy-item", "cp", "copy"}
PRIVATE_WRAPPERS = {"sudo", "env", "time", "nice", "nohup", "exec", "command", "builtin", "xargs", "stdbuf", "timeout"}
# the options of a wrapper that take the next word as their value
PRIVATE_WRAPPER_VALUES = {"env": ("-u", "-C", "-S", "--unset", "--chdir", "--split-string"),
                          "sudo": ("-u", "-g", "-C", "-h", "-p", "-r", "-t", "-U", "-D"),
                          "nice": ("-n", "--adjustment"), "timeout": ("-s", "-k", "--signal", "--kill-after"),
                          "stdbuf": ("-i", "-o", "-e"), "time": ("-f", "-o"),
                          "xargs": ("-n", "-P", "-L", "-s", "-d", "-E", "-a", "-l")}
PRIVATE_SHELLS = {"sh", "bash", "dash", "zsh", "ksh", "python", "python3", "py"}      # `sh path/to/orch …`
PRIVATE_CD = {"cd", "pushd", "chdir", "set-location", "sl"}


def private_shell_tokens(text, depth=0):
    """[(token, starts a command)] of a shell command line read as plain text: quotes dropped, `;|&<>()`{}` and
    newlines separating, `\\ ` an escaped space, a `#` that starts a word ending the line, and the inside of every
    quoted string or `-c` argument read again. A token's flag is False inside a command, True when it starts one, and
    "|" when it starts one that is fed by a pipe. Nothing is expanded or run."""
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
        elif c == "#" and not in_tok:        # a comment: not part of the command
            while i < n and text[i] not in "\r\n":
                i += 1
        elif c in ";|&(`\n\r":
            pipe = c == "|" and not (i < n and text[i] == "|")
            if c == "|" and i < n and text[i] in "|&":
                i += 1
            flush(True)
            start = "|" if pipe else True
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


def private_prog_name(word):
    return re.sub(r"\.(exe|cmd|bat|ps1|com)$", "", os.path.basename(word.replace("\\", "/")).lower())


def private_program_chain(words):
    """[(index, name)]: the program a simple command runs and the wrappers before it (`env -u X`, `sudo`, `xargs`, …),
    outermost first; `VAR=value` words in front are skipped. `sh path/to/orch` counts `orch` as the program."""
    out, i, n = [], 0, len(words)
    while i < n:
        w = words[i]
        if re.match(r"^[A-Za-z_]\w*=", w):
            i += 1
            continue
        name = private_prog_name(w)
        out.append((i, name))
        if name not in PRIVATE_WRAPPERS:
            break
        i += 1
        values = PRIVATE_WRAPPER_VALUES.get(name, ())
        while i < n and words[i].startswith("-") and words[i] != "--":
            i += 2 if words[i] in values else 1
        if i < n and words[i] == "--":
            i += 1
        if name == "timeout" and i < n:
            i += 1                                  # the duration
    if out and out[-1][1] in PRIVATE_SHELLS:
        j = out[-1][0] + 1
        while j < n and words[j].startswith("-"):
            j += 1
        if j < n and private_prog_name(words[j]) == "orch":
            out.append((j, "orch"))
    return out


def private_git_sub(words, chain):
    """The git subcommand of a command that runs git (`git -C dir grep` → grep), or None."""
    for i, name in chain:
        if name == "git":
            j = i + 1
            while j < len(words):
                w = words[j]
                if w in ("-C", "-c", "--git-dir", "--work-tree", "--namespace", "--exec-path"):
                    j += 2
                elif w.startswith("-"):
                    j += 1
                else:
                    return w.lower()
    return None


def private_programs(words, chain):
    """The programs a command runs: its first word, what follows a wrapper (sudo, xargs, …), and `git grep`,
    `git ls-files`."""
    programs = {name for _, name in chain}
    sub = private_git_sub(words, chain)
    if sub in ("grep", "ls-files"):
        programs.add("git " + sub)
    return programs


def private_lists_tree(words, programs):
    """Does this command list a whole tree (so that a pipeline from it into a reader reads the tree)?"""
    if programs & PRIVATE_LISTERS_ALWAYS:
        return True
    if programs & PRIVATE_LISTERS_RECURSIVE:
        return any(re.match(r"^-r(e(c(u(r(se?)?)?)?)?)?$|^-[a-z]*R[a-z]*$|^--recursive$|^/s$", w, re.I)
                   for w in words[1:])
    return False


def private_exempt_words(words, orch_at):
    """Indexes of the words of a command that are not read as paths. Only for a command whose program is `orch`, and
    only its own operands: the values of `--input` and `--prompt-file` in `orch run local --private` (the one way to
    process private files is to name them; orch itself refuses either for any other run), and everything after `orch private check` and `orch private add` (globs and paths to
    judge, not files to read)."""
    out = set()
    if orch_at is None:
        return out
    rest = [w.lower() for w in words[orch_at + 1:]]
    if rest[:2] == ["run", "local"] and "--private" in rest:
        for j in range(orch_at + 1, len(words)):
            if words[j] in ("--input", "--prompt-file") and j + 1 < len(words):
                out.add(j + 1)
            elif words[j].startswith(("--input=", "--prompt-file=")):
                out.add(j)
    elif rest[:2] in (["private", "check"], ["private", "add"]):
        out.update(range(orch_at + 3, len(words)))
    return out


def private_bash_decision(command, cwd, rules):
    """Best effort, on the text of the command alone: deny when a word of it (read as a path from the directory the
    command runs in, or one it changes to) is private, a wildcard word expands to one, or a program that reads a whole
    tree runs over a folder that holds one, also when a lister of a tree (`Get-ChildItem -Recurse`, `find`,
    `git ls-files`) feeds it through a pipe. A mere mention of a private path is denied too. Also denied: a word that
    is the list, the hook's interpreter cache or the personal folder itself, and `orch private remove`."""
    import glob as globmod
    from itertools import islice
    commands, piped = [], []
    for tok, starts in private_shell_tokens(command):
        if starts or not commands:
            commands.append([])
            piped.append(starts == "|")
        commands[-1].append(tok)
    protected = private_protected()
    where = str(cwd)            # where the command being read runs: cd moves it, for the commands after it
    pipe_roots = []             # the roots of the tree listers earlier in this pipeline
    for k, words in enumerate(commands):
        if not piped[k]:
            pipe_roots = []
        chain = private_program_chain(words)
        actual = chain[-1][1] if chain else ""
        orch_at = next((i for i, name in chain if name == "orch"), None)
        if orch_at is not None:
            operands = [w.lower() for w in words[orch_at + 1:] if not w.startswith("-")]
            if operands[:2] == ["private", "remove"]:
                return PRIVATE_REMOVE_DENIAL
        bases = [where]
        for i, w in enumerate(words[:-1]):      # git -C DIR: that command's words are found there too
            if w == "-C" and os.path.isdir(private_absolute(words[i + 1], where)):
                bases.append(private_absolute(words[i + 1], where))
        dirs, existing = [], False
        exempt = private_exempt_words(words, orch_at)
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
                            for f in found:
                                cands = private_candidates(f, base)
                                if private_protected_denial(cands, protected, actual, command, piece):
                                    return PRIVATE_LIST_DENIAL
                                rule = private_match_candidates(cands, rules)
                                if rule:
                                    break
                        if rule:
                            return private_denial(rule, "a path this command names")
                        continue
                    if not (pathlike or os.path.lexists(absolute)):
                        continue
                    cands = private_candidates(piece, base)
                    if private_protected_denial(cands, protected, actual, command, piece):
                        return PRIVATE_LIST_DENIAL
                    rule = private_match_candidates(cands, rules)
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
        programs = private_programs(words, chain)
        readers = programs & PRIVATE_READERS
        feeds = bool(piped[k] and pipe_roots and programs & PRIVATE_PIPE_SINKS)
        recursive = any(re.match(r"^-[a-z]*r|^--(dereference-)?recursive$", w, re.I) for w in words[1:])
        roots = list(dirs)
        if not existing and (readers & PRIVATE_IMPLICIT_ROOT or (readers & PRIVATE_GREPS and recursive)):
            roots = [where]             # no path named: it searches where it runs
        if feeds:
            roots += [r for r in pipe_roots if r not in roots]
        if private_lists_tree(words, programs):
            pipe_roots += [r for r in (dirs or [where]) if r not in pipe_roots]
        if not readers and not feeds:
            continue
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
        cands = private_candidates(target, cwd)
        if tool != "Read" and tool != "NotebookRead":
            protected = private_protected()
            if any(private_protected_kind(k, protected) in ("list", "cache", "interpreter") for k, _ in cands):
                return PRIVATE_LIST_DENIAL
        rule = private_match_candidates(cands, rules)
        return private_denial(rule, "this path") if rule else None
    if tool == "Grep":
        return private_grep_decision(ti, cwd, rules)
    if tool in PRIVATE_SHELL_TOOLS:
        command = ti.get("command")
        if not isinstance(command, str) or not command:
            return None
        return private_bash_decision(command, cwd, rules)
    return None          # Glob and LS list names only: names are not protected


def private_guard_main():
    """`orch hook private-guard`: deny a tool call that would read or change a private path. Unlike every other hook it
    fails closed: an unreadable list or an error in the check denies the guarded tools, so a crash never opens the
    files. It prints only the denial, and never to stderr."""
    try:
        try:
            present = private_list_present()
        except OSError:
            present = True              # not "no list": private_read says what is wrong, and the guarded tools are denied
        if not present:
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

def private_widen(cwd, rules):
    """The folder to scan for an executor that works in `cwd`: the outermost directory of a rule that holds it (for a
    linked worktree, the same place in the worktree), else `cwd` itself. The executor reads the whole rule directory,
    not only its own subfolder."""
    real = Path(os.path.realpath(str(cwd)))
    origin = private_origin(real)
    targets = set()
    for r in rules:
        targets.add(r.dk)
        if origin:
            top, main = origin
            mp = main.rstrip("/")
            if r.dk == mp or r.dk.startswith(mp + "/"):
                targets.add(top.rstrip("/") + r.dk[len(mp):])
    best = None
    for p in (real,) + tuple(real.parents):
        if private_key(p) in targets:
            best = p                    # the parents go outward: the last one is the outermost
    return best or real


def private_run_refusal(cwd):
    """Why an executor must not start in `cwd`, or None: its folder, or the folder of the rule that holds it, holds
    private paths (or the list cannot be read)."""
    rules, err = private_rules()
    if err:
        return "the private path list cannot be read (orch private list): no executor starts until it is fixed"
    if not rules:
        return None
    hits, truncated = private_scan(private_widen(cwd, rules), rules, limit=1)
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


def private_prompt_refusal(path, provider, private):
    """For `--prompt-file`: why the file must not be read, or None. A private one goes only to `orch run local
    --private`; any other executor sends its prompt to its provider."""
    rules, err = private_rules()
    if err:
        return "the private path list cannot be read (orch private list): the prompt file cannot be checked"
    rule = private_match(path, rules, os.getcwd())
    if not rule:
        return None
    if provider == "local":
        return None if private else "private input needs --private: the prompt file %s is private (rule %s)" % (
            path, rule.label())
    return ("the prompt file %s is private (rule %s): a private file goes only to orch run local --private, never to "
            "%s" % (path, rule.label(), provider))


def private_manual_refusal(writes=False, base=None):
    """Why a manual agent must not be given a task, or None: the project folder holds private paths. The manual agent
    is not sandboxed and reads what is in its folder; a task that changes files gets a worktree inside the project
    (`.lanewise/wt`), which reaches the private paths in the folder above it, tracked or not."""
    rules, err = private_rules()
    if err:
        return "the private path list cannot be read (orch private list): no manual task is handed out until it is fixed"
    if not rules:
        return None
    hits, truncated = private_scan(project_dir(), rules, limit=1)
    if not hits and not truncated:
        return None
    where = "the project folder, which holds private paths" if hits else "the project folder, too large to check for private paths"
    return ("the folder the manual agent would work in is %s (orch private list): a manual agent reads what is in "
            "its folder%s. Process them with orch run local --private, or hand out the task from a project that does "
            "not hold them" % (where, ", and the worktree of a task that changes files sits inside the project" if writes else ""))


def private_status_line(where):
    """'Private paths: 3 rules, 12 files (enforced …; orch private list)' for a project that has private paths, else
    None. The count stops at PRIVATE_COUNT_CAP."""
    try:
        if not private_list_present():
            return None
    except OSError:
        pass                            # not "no list": the next lines say what is wrong
    rules, err = private_rules()
    if err:
        return ("Private paths: the list cannot be read, so Read, Edit, Write, Grep and Bash are denied until it is "
                "fixed (orch private list)")
    key = private_key(where)
    related = private_related(key, private_origin(where), rules)
    if not related:
        return None
    hits, truncated = private_scan(where, rules, limit=PRIVATE_COUNT_CAP, count=True)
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
        for g in globs:
            private_glob_alternatives(g)
    except ValueError as ex:
        print("orch: %s" % ex, file=sys.stderr)
        return 2
    if a.action == "add":
        whole = [g for g in globs if private_covers_all(g)]
        if whole and not a.force:
            print("orch: %s would cover the whole directory %s: name what is private, or pass --force" % (
                ", ".join(repr(g) for g in whole), directory), file=sys.stderr)
            return 2
        for g in globs:
            glued = private_glued_stars(g)
            if glued:
                print("orch: warning: in %r, `**` is glued to other characters (%s): it crosses folders only as a whole "
                      "path segment (secret/**/*.key, not secret/**.key); there it means no more than `*`" % (
                          g, ", ".join(glued)), file=sys.stderr)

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
