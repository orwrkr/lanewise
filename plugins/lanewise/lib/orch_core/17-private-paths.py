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
PRIVATE_SCAN_CACHE = ORCH_HOME / ".private-scan-cache.json"   # folders a scan found clean a moment ago (see below)
PRIVATE_FOLD = IS_WINDOWS or sys.platform == "darwin"       # file names that differ only in case are one name here
# dependency and build folders: a scan does not go into them for a rule that starts with `**` (unless the rule names the
# folder), nor to look for links
PRIVATE_PRUNE = {".git", "node_modules", ".venv", "venv", "__pycache__", "dist", "build", "target", ".gradle", ".tox"}
PRIVATE_COUNT_CAP = 1000          # a count stops here and says `1000+`
PRIVATE_VISIT_CAP = 300000        # directory entries one walk looks at; past it the walk is "too large to check"
PRIVATE_WALK_SECONDS = 6.0        # the hook's own timeout is 60 s
PRIVATE_LINK_VISITS = 20000       # entries looked at for links in folders no rule can match in (best effort)
PRIVATE_LINK_SECONDS = 1.0
PRIVATE_BRACE_CAP = 64            # alternatives one glob may expand to
PRIVATE_CLEAN_SECONDS = 60        # how long a scan that found nothing is trusted for the same folder and list
PRIVATE_GIT_SECONDS = 5.0         # one `git check-ignore` call (a decision makes at most two)
PRIVATE_GUARDED = ("Read", "Edit", "Write", "MultiEdit", "NotebookEdit", "NotebookRead", "LSP", "Grep", "Glob", "LS",
                   "Bash", "PowerShell", "Monitor")
PRIVATE_FILE_TOOLS = ("Read", "Edit", "Write", "MultiEdit", "NotebookEdit", "NotebookRead", "LSP")
PRIVATE_READ_TOOLS = ("Read", "NotebookRead", "LSP")
PRIVATE_SHELL_TOOLS = ("Bash", "PowerShell", "Monitor")
PRIVATE_LOCAL_HINT = "Process private files with `orch run local --private --input <paths>` or ask the operator"
PRIVATE_LEFT_OUT = "[a private file is left out: orch private list]"


class PrivateRule(object):
    """One glob of one directory: `dk` is the directory's comparison key, `prefix` the key every path under it starts
    with, `alts` the glob's alternatives (braces expanded), each as (names, regular expression over the path below the
    directory); a name is None for `**`."""
    __slots__ = ("directory", "glob", "dk", "prefix", "alts")

    def __init__(self, directory, glob):
        self.directory, self.glob = directory, glob
        self.dk = private_key(directory)
        if re.search(r"/\.\.?(/|$)", self.dk):           # written by hand: compared as every path is, `..` collapsed
            self.dk = private_key(os.path.normpath(directory))
        self.prefix = self.dk if self.dk.endswith("/") else self.dk + "/"
        fold = PRIVATE_FOLD or private_is_drive_key(self.dk)
        self.alts = []
        for g in private_glob_alternatives(glob):
            parts = [p for p in g.split("/") if p]
            names = [None if p == "**" else re.compile("^(?:%s)$" % private_part_regex(p), re.S | (re.I if fold else 0))
                     for p in parts]
            while names and names[-1] is None:
                names.pop()
            literal = {(p.lower() if fold else p) for p in parts if not re.search(r"[*?\[]", p)}
            lead = bool(parts) and parts[0] == "**"
            self.alts.append((names, private_glob_regex(g, fold), lead, literal, fold))

    def label(self):
        return "'%s' of %s" % (self.glob, self.directory)

    def match(self, rel):
        """Does the path below the directory (`/`-separated) match: the glob names it or a folder on the way to it."""
        return any(alt[1].match(rel) for alt in self.alts)

    def inside(self, segments, prune=None):
        """Could a path below the folder with these names (relative to the directory) match? A `**` fits anything; a
        glob that is used up on the way names a folder, which covers everything below it. With `prune` (the name of a
        dependency or build folder), a glob that starts with `**` and does not name that folder does not count."""
        for names, _, lead, literal, fold in self.alts:
            if prune is not None and lead and (prune.lower() if fold else prune) not in literal:
                continue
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


def private_slashes(path):
    """A path with `/` for `\\`, the Windows namespace forms (`\\\\?\\C:\\…`, `\\\\?\\UNC\\server\\share\\…`, `\\\\.\\C:\\…`)
    as the plain path, and on Windows this machine's own drive shares (`\\\\localhost\\C$\\…`, `\\\\127.0.0.1\\C$\\…`) as the
    drive (`C:/…`)."""
    s = str(path).replace("\\", "/")
    if s[:8].upper() == "//?/UNC/":
        s = "//" + s[8:]
    elif s[:4] in ("//?/", "//./"):
        s = s[4:]
    if IS_WINDOWS:
        m = re.match(r"^//(?:localhost|127\.0\.0\.1)/([A-Za-z])\$(?=/|$)", s, re.I)
        if m:
            s = m.group(1).upper() + ":" + (s[m.end():] or "/")
    return s


def private_is_unc(path):
    """Windows: is this a path on another machine (`\\\\server\\share\\…`, `//server/…`, `\\\\?\\UNC\\…`)? Looking at one
    (resolve, stat, a walk, git) opens a network connection that can take as long as the hook may run, so such a path
    is judged by its text alone, against the rules whose directory is itself on a share."""
    return IS_WINDOWS and private_slashes(path).startswith("//")


def private_key(path):
    """The comparison form of a path: slashes, `/mnt/c/…` as `c:/…` (canon_path), no trailing slash, the Windows
    namespace forms (`\\\\?\\C:\\…`, `\\\\?\\UNC\\server\\share\\…`, `\\\\.\\C:\\…`) and this machine's drive shares as the
    plain path, and lower case where the file system does not tell cases apart."""
    s = private_slashes(path)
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
        if private_is_unc(p):
            _private_origins[p] = None
            return None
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


def private_could_hold(key, rules, origin=None, prune=None):
    """Could a rule match something below the directory with this key? Yes when a rule's own directory is that folder
    or lies in it, or when the leading names of a glob fit the way down to it (a leading `**` fits any, except, with
    `prune`, into a dependency or build folder its glob does not name)."""
    for k in private_mapped_keys(key, origin):
        base = k.rstrip("/")
        for r in rules:
            if r.dk == base or r.dk.startswith(base + "/"):
                return True
            if k.startswith(r.prefix) and r.inside([s for s in k[len(r.prefix):].split("/") if s], prune):
                return True
    return False


def private_absolute(text, base):
    """A path as written → an absolute one: `~` expanded, a relative path taken from `base`, Git Bash `/c/…` as `C:/…`,
    on Windows the namespace forms and this machine's drive shares as the plain path."""
    text = os.path.expanduser(str(text)) if str(text).startswith("~") else str(text)
    if IS_WINDOWS:
        if text[:2] in ("\\\\", "//", "\\/", "/\\"):
            text = private_slashes(text)
        m = re.match(r"^/([A-Za-z])(?=/|$)", text)
        if m:
            text = m.group(1).upper() + ":" + text[2:]
    elif re.match(r"[A-Za-z]:[\\/]", text):
        text = local_path(text)
    return text if os.path.isabs(text) else os.path.join(str(base), text)


def private_candidates(text, base):
    """[(key, absolute path)] for a path: as written (`..` collapsed) and as the file system resolves it (symlinks
    followed). A path is private when any of them is. A path on another machine is taken as written only."""
    p = private_absolute(text, base)
    out = [(private_key(os.path.normpath(p)), os.path.normpath(p))]
    if private_is_unc(p):
        return out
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
    any of `rules` makes private is a hit; with links="deep" (before an executor starts) so is a link to a folder
    elsewhere that holds a private path (looked at one link deep). `truncated` says the walk where a rule can match
    stopped at the cap or the time limit before it was done. For a rule that starts with `**`, the dependency and
    build folders (PRIVATE_PRUNE) are not walked unless the rule names them.

    A folder on another machine (private_is_unc) is not walked: it is one hit when a rule covers it or could match
    below it, judged by the text alone."""
    hits = []
    if not rules:
        return hits, False
    if private_is_unc(start):
        key = private_key(os.path.normpath(str(start)))
        for r in rules:
            if private_rule_for_key(key, [r]) or private_could_hold(key, [r]):
                return [(str(start), r, True)], False
        return hits, False
    start = os.path.realpath(str(start))
    key = private_key(start)
    origin = private_origin(start)
    related = private_related(key, origin, rules)
    lower = private_lowering(key)
    visited, deadline = 0, time.monotonic() + PRIVATE_WALK_SECONDS
    link_visits, link_deadline = 0, None
    first = private_rule_for_key(key, related, origin)
    lexical, linked, behind = [], [], set()
    name = os.path.basename(start)
    if first or private_could_hold(key, related, origin, name if name in PRIVATE_PRUNE else None):
        lexical.append((start, key, origin, first))
    elif links and name not in PRIVATE_PRUNE:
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
                if not rule and links == "deep":
                    target = os.path.realpath(e.path)
                    tkey = private_key(target)
                    if tkey not in behind and not private_near(tkey, key) and os.path.isdir(target):
                        behind.add(tkey)
                        found, cut = private_scan(target, rules, limit=1, links=False)
                        if not found and (cut or time.monotonic() > deadline):
                            return hits, True
                        rule = found[0][1] if found else None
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
                elif rule or private_could_hold(ekey, related, porigin,
                                                e.name if e.name in PRIVATE_PRUNE else None):
                    lexical.append((e.path, ekey, porigin, rule))
                elif links and e.name not in PRIVATE_PRUNE:
                    linked.append((e.path, ekey))
            elif rule and (accept is None or accept(e.path, False)):
                hits.append((e.path, rule, False))
                if len(hits) >= limit:
                    return hits, False
    return hits, False


# ── the hook's tools ─────────────────────────────────────────────────────────────────────────────────────────────────

PRIVATE_LIST_DENIAL = ("Lanewise private paths: the private path list, the guard's and the launcher's caches and the "
                       "Lanewise folder itself are changed by the operator (`orch private add`), not from a guarded call.")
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
    (`.hook-python-*`), the interpreter path they name, the launcher's code cache (`.pycache/orch_core.*.bin` and its
    folder), the guard's own scan cache, and the personal folder as a whole; each also under the name its links resolve
    to. Reading the folder's other files is not touched."""
    out = {}

    def add(path, kind):
        keys = {private_key(path)}
        if not private_is_unc(path):
            try:
                keys.add(private_key(Path(str(path)).resolve()))
            except (OSError, RuntimeError, ValueError):
                pass
        for k in keys:
            out.setdefault(k, kind)
    add(ORCH_HOME, "home")
    add(PRIVATE_PATHS_FILE, "list")
    add(PRIVATE_SCAN_CACHE, "cache")
    add(ORCH_HOME / ".pycache", "cache")
    for folder, prefix in ((ORCH_HOME, ".hook-python-"), (ORCH_HOME / ".pycache", "orch_core.")):
        try:
            names = os.listdir(str(folder))
        except OSError:
            names = []
        for n in names:
            if n.startswith(prefix):
                add(folder / n, "cache")
                if prefix == ".hook-python-":
                    line = private_first_line(folder / n)
                    if line and "\0" not in line:
                        add(line, "interpreter")
    return out


# programs that only look at the personal folder (`ls ~/.lanewise` is not a threat to the list); and the programs that
# change a file they are given (the cached interpreter is not to be replaced)
PRIVATE_HOME_HARMLESS = {"ls", "ll", "la", "dir", "stat", "du", "df", "tree", "cd", "pushd", "chdir", "set-location", "sl",
                         "push-location", "echo", "test", "[", "pwd", "wc", "file", "realpath", "readlink",
                         "basename", "dirname", "get-childitem", "gci", "get-item", "gi", "resolve-path", "test-path"}
PRIVATE_INTERPRETER_WRITERS = {"cp", "mv", "rm", "ln", "install", "chmod", "chown", "chgrp", "truncate", "tee", "dd",
                               "rsync", "sed", "perl", "ed", "copy", "move", "del", "erase", "ren", "rename",
                               "copy-item", "move-item", "remove-item", "set-content", "out-file", "add-content",
                               "new-item", "rename-item", "set-itemproperty", "icacls", "takeown", "attrib"}


def private_protected_kind(key, protected):
    """What `private_protected` says of a path key; a file named like the interpreter cache in the personal folder is the
    cache even when it is not there yet."""
    kind = protected.get(key)
    if kind is None and ("/.hook-python-" in key or "/orch_core." in key):
        parent, _, name = key.rpartition("/")
        if name.startswith(".hook-python-") and protected.get(parent) == "home":
            return "cache"
        if name.startswith("orch_core.") and parent.endswith("/.pycache") and \
                protected.get(parent.rpartition("/")[0]) == "home":
            return "cache"
    return kind


def private_protected_denial(cands, protected, actual, written):
    """PRIVATE_LIST_DENIAL when a path (its candidates) is one of the protected ones and this command may not touch it.
    `written`: the path is the target of a `>` or `>>`."""
    for key, _ in cands:
        kind = private_protected_kind(key, protected)
        if kind is None:
            continue
        if kind == "home" and actual in PRIVATE_HOME_HARMLESS:
            continue
        if kind == "interpreter" and actual not in PRIVATE_INTERPRETER_WRITERS and not written:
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
    """Could a Grep over `root` with this `glob` read the file? True whenever it cannot be told. As in ripgrep the last
    pattern that matches decides, and its globs tell cases apart on every system."""
    name = os.path.basename(file_path)
    if glob:
        try:
            rel = os.path.relpath(file_path, root).replace("\\", "/")
        except ValueError:
            return True
        patterns = [p for p in re.split(r"[\s,]+(?![^{]*})", str(glob).strip()) if p]
        included = all(p.startswith("!") for p in patterns)
        for p in patterns:
            out = p.startswith("!")
            if any(private_glob_match(a, rel, name, out) for a in private_braces(p[1:] if out else p)):
                included = not out
        return included
    return True


def private_glob_match(pattern, rel, name, excludes=False):
    """Does a pattern of a Grep's glob match? In doubt (the case differs, a glob this cannot read) one that includes
    files does, and one that `excludes` them does not."""
    anchored = pattern.startswith("/")
    pattern, fold = pattern.strip("/"), PRIVATE_FOLD and not excludes
    try:
        if "/" not in pattern and not anchored:
            return bool(private_glob_regex(private_norm_glob(pattern), fold).match(name))
        return bool(private_glob_regex(private_norm_glob(pattern), fold).match(rel))
    except (ValueError, re.error):
        return not excludes


def private_git_ignored(root, paths):
    """{key} of the paths that git ignores in the repository holding `root`, from one `git check-ignore --stdin` call,
    or None when git cannot tell (no repository, a path outside it, no git, a timeout): then nothing counts as ignored.
    A tracked file is never ignored."""
    import subprocess
    if not paths:
        return set()
    if private_is_unc(root):
        return None
    env = {k: v for k, v in os.environ.items() if k not in ("GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE")}
    try:
        r = subprocess.run(["git", "-C", str(root), "check-ignore", "--stdin", "-z"],
                           input="".join(str(p) + "\0" for p in paths).encode("utf-8", "surrogateescape"),
                           stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, env=env, timeout=PRIVATE_GIT_SECONDS,
                           **({"creationflags": 0x08000000} if IS_WINDOWS else {}))     # CREATE_NO_WINDOW
    except (OSError, ValueError, subprocess.SubprocessError):
        return None
    if r.returncode not in (0, 1):
        return None
    return {private_key(os.path.normpath(p)) for p in r.stdout.decode("utf-8", "surrogateescape").split("\0") if p}


class PrivateScans(object):
    """The scans of one guard decision. Each (folder, way of reading) is walked once per decision; a scan that found
    nothing is trusted for PRIVATE_CLEAN_SECONDS across decisions (PRIVATE_SCAN_CACHE, keyed by the folder, the whole
    list and the folder's mtime, so a changed list is never read as clean); in `git` mode a hit that git ignores does
    not count (Claude Code's Grep and ripgrep skip those files)."""

    def __init__(self, rules, persist=True):
        import hashlib
        self.rules, self.persist, self.memo, self.cache, self.fresh = rules, persist, {}, None, {}
        self.any_hit = False
        self.list_hash = hashlib.sha256(json.dumps([[r.directory, r.glob] for r in rules]).encode("utf-8")).hexdigest()

    def _cache_key(self, key, mode, links, tag):
        import hashlib
        return hashlib.sha256(json.dumps([self.list_hash, key, mode, bool(links), tag]).encode("utf-8")).hexdigest()

    def _load(self):
        if self.cache is None:
            try:
                with open(str(PRIVATE_SCAN_CACHE), encoding="utf-8") as f:
                    data = json.load(f)
                self.cache = data if isinstance(data, dict) else {}
            except (OSError, ValueError):
                self.cache = {}
        return self.cache

    def _clean_before(self, ck, mtime):
        entry = self._load().get(ck)
        return (isinstance(entry, list) and len(entry) == 2 and entry[1] == mtime
                and isinstance(entry[0], (int, float)) and time.time() < entry[0])

    def flush(self):
        """Remember the clean scans of this decision; any failure (a busy lock, a folder that cannot be written) only
        means the next decision scans again."""
        if not self.fresh or not self.persist:
            return
        try:
            with state_lock(ORCH_HOME / ".state.lock", wait=0.2):
                self.cache = None
                data = dict(self._load())
                now = time.time()
                data = {k: v for k, v in data.items() if isinstance(v, list) and len(v) == 2
                        and isinstance(v[0], (int, float)) and v[0] > now}
                data.update(self.fresh)
                if len(data) > 256:
                    data = dict(sorted(data.items(), key=lambda kv: kv[1][0])[-256:])
                write_json(PRIVATE_SCAN_CACHE, data, compact=True)
        except Exception:
            pass

    def reach(self, root, mode="all", links=True, accept=None, tag=""):
        """(rule, too large): the rule of the first private path under the folder `root` that this way of reading
        reaches, or None; `too large` when the folder could not be checked in time."""
        root = str(root)
        unc = private_is_unc(root)
        key = private_key(os.path.normpath(root) if unc else os.path.realpath(root))
        memo = (key, mode, bool(links), tag)
        if memo in self.memo:
            return self.memo[memo]
        mtime = ck = None
        if self.persist and not unc:
            try:
                mtime = os.stat(root).st_mtime_ns
                ck = self._cache_key(key, mode, links, tag)
            except OSError:
                mtime = None
            if mtime is not None and self._clean_before(ck, mtime):
                self.memo[memo] = (None, False)
                return None, False
        self.any_hit = False
        if mode == "git" and not unc:
            result = self._git(root, links, accept)
        else:
            hits, truncated = private_scan(root, self.rules, limit=1, accept=accept, links=links)
            result = (hits[0][1] if hits else None, bool(truncated and not hits))
        # only a scan that found nothing at all is remembered: what git ignores can change without the folder's mtime
        if result == (None, False) and not self.any_hit and mtime is not None:
            self.fresh[ck] = [time.time() + PRIVATE_CLEAN_SECONDS, mtime]
        self.memo[memo] = result
        return result

    def _git(self, root, links, accept):
        """`reach` for a reader that skips what git ignores: at most two `git check-ignore` calls, the second only for a
        covered folder that git does not ignore as a whole."""
        hits, truncated = private_scan(root, self.rules, limit=PRIVATE_COUNT_CAP, accept=accept, links=links)
        if not hits:
            return None, bool(truncated)
        self.any_hit = True
        if truncated or len(hits) >= PRIVATE_COUNT_CAP:
            return None, True
        ignored = private_git_ignored(root, [h[0] for h in hits])
        if ignored is None:
            return hits[0][1], False
        folders = []
        for path, rule, is_dir in hits:
            if private_key(os.path.normpath(path)) in ignored:
                continue
            if not is_dir:
                return rule, False
            folders.append((path, rule))
        inner = []
        for path, rule in folders:
            sub, cut = private_scan(path, self.rules, limit=PRIVATE_COUNT_CAP, count=True, links=links)
            if cut or len(sub) >= PRIVATE_COUNT_CAP:
                return rule, False
            inner += [h for h in sub if not h[2]]           # an empty folder is nothing git would take
        if inner:
            ignored = private_git_ignored(root, [h[0] for h in inner])
            if ignored is None:
                return inner[0][1], False
            for path, rule, _ in inner:
                if private_key(os.path.normpath(path)) not in ignored:
                    return rule, False
        return None, False


def private_grep_decision(ti, cwd, rules, scans):
    text = ti.get("path") or cwd
    rule = private_match(text, rules, cwd)
    if rule:
        return private_denial(rule, "the searched path")
    path = private_absolute(text, cwd)
    if not private_is_unc(path):
        if not os.path.isdir(path):
            return None
        path = os.path.realpath(path)       # the walk and the glob's relative paths start from the same place
    glob = ti.get("glob")
    # Claude Code's Grep is ripgrep: it does not follow links (links=False) and skips what git ignores (mode git)
    rule, too_large = scans.reach(path, "git", links=False, tag=str(glob or ""),
                                  accept=(lambda p, d: private_grep_includes(p, path, glob)) if glob else None)
    if rule:
        return private_denial(rule, "something under the searched path") + \
            " Narrow `path` or `glob` to leave it out."
    if too_large:
        return ("Lanewise private paths: the searched tree is too large to check for private paths (rules apply "
                "here). Narrow `path`.")
    return None


# a command that reads a whole tree (or the files it is given: it matters when it is given a folder): the programs, and
# which of them search the current directory when given no path. `find` and `fd` read only with their exec options.
PRIVATE_READERS = {"grep", "egrep", "fgrep", "zgrep", "rg", "ag", "ack", "tar", "zip", "cp", "rsync", "xargs",
                   "select-string", "sls", "findstr", "git grep", "bsdtar", "7z", "7za",
                   "get-content", "gc", "cat", "type", "diff", "cmp", "less", "more", "head", "tail", "sed", "awk",
                   "sort", "strings", "xxd", "od", "base64",
                   "copy-item", "cpi", "copy", "robocopy", "xcopy", "compress-archive", "scp"}
PRIVATE_IMPLICIT_ROOT = {"rg", "ag", "ack", "find", "git grep", "fd", "select-string", "sls", "findstr"}
PRIVATE_GREPS = {"grep", "egrep", "fgrep", "zgrep"}
# ripgrep's options that make it read what git ignores (and, conservatively, hidden files), and those that make it
# follow links, also among other short ones (`-un`); a short option that takes a value ends the cluster (`-tlua`)
PRIVATE_RG_ALL = re.compile(r"^--no-ignore|^--unrestricted$|^--hidden$|^-[^-ABCEMTdefgjmrt]*[u.]")
PRIVATE_RG_LINKS = re.compile(r"^--follow$|^-[^-ABCEMTdefgjmrt]*L")
# how the programs that search the current directory when given no path read their words: the short options that take
# a value, and which of those give the pattern (without one, the first operand is the pattern, not a path)
PRIVATE_SEARCH_OPTIONS = {"grep": ("ABCDdefm", "ef"), "egrep": ("ABCDdefm", "ef"), "fgrep": ("ABCDdefm", "ef"),
                          "zgrep": ("ABCDdefm", "ef"), "git grep": ("ABCefm", "ef"), "rg": ("ABCEMTdefgjmrt", "ef"),
                          "ag": ("ABCGgmpW", "g"), "ack": ("ABCm", ""), "fd": ("dEtSecjo", "")}
# their long options that take the next word as the value (when it is not given with `=`)
PRIVATE_SEARCH_LONG = set(("--regexp --file --after-context --before-context --context --max-count --max-depth --threads "
                           "--label --binary-files --devices --directories --include --exclude --exclude-from --exclude-dir "
                           "--group-separator --glob --iglob --type --type-not --type-add --type-clear --max-filesize "
                           "--max-columns --encoding --engine --replace --sort --sortr --colors --path-separator --pre "
                           "--pre-glob --ignore-file --context-separator --field-context-separator --field-match-separator "
                           "--dfa-size-limit --regex-size-limit --hostname-bin --hyperlink-format --generate --after --before "
                           "--depth --file-search-regex --ignore --ignore-dir --pager --path-to-ignore --width --workers "
                           "--match --output --min-depth --exact-depth --extension --size --changed-within "
                           "--changed-before --owner --max-results --base-directory --search-path --format").split())
# the programs that list a tree; a pipeline from one of them into a reader reads the tree
PRIVATE_LISTERS_ALWAYS = {"find", "fd", "tree", "git ls-files"}
PRIVATE_LISTERS_RECURSIVE = {"get-childitem", "gci", "ls", "dir"}
# what takes the names a lister prints as the files to read (a program that only reads the names as text is not one)
PRIVATE_PIPE_SINKS = {"foreach-object", "%", "foreach", "xargs", "get-content", "gc", "cat", "type", "select-string", "sls",
                      "copy-item", "cp", "copy"}
# programs that show names, not content: naming a private path to them is allowed (names are not protected), unless
# what they print goes on to a program that reads the files it names
PRIVATE_NAME_ONLY = {"ls", "ll", "la", "dir", "get-childitem", "gci", "find", "fd", "du", "stat", "tree", "test", "[",
                     "realpath", "basename", "dirname"}
# programs that move, rename or delete what they are given (the removers only when recursive): a folder that holds
# private paths, or is the directory of a rule or above one, is not taken away from under its rules
PRIVATE_MOVERS = {"mv", "move", "move-item", "mi", "ren", "rename", "rename-item", "rni"}
PRIVATE_REMOVERS = {"rm", "remove-item", "ri", "del", "erase", "rd", "rmdir"}
PRIVATE_WRAPPERS = {"sudo", "env", "time", "nice", "nohup", "exec", "command", "builtin", "xargs", "stdbuf", "timeout"}
# the options of a wrapper that take the next word as their value
PRIVATE_WRAPPER_VALUES = {"env": ("-u", "-C", "-S", "--unset", "--chdir", "--split-string"),
                          "sudo": ("-u", "-g", "-C", "-h", "-p", "-r", "-t", "-U", "-D"),
                          "nice": ("-n", "--adjustment"), "timeout": ("-s", "-k", "--signal", "--kill-after"),
                          "stdbuf": ("-i", "-o", "-e"), "time": ("-f", "-o"),
                          "xargs": ("-n", "-P", "-L", "-s", "-d", "-E", "-a", "-l")}
PRIVATE_SHELLS = {"sh", "bash", "dash", "zsh", "ksh", "python", "python3", "py"}      # `sh path/to/orch …`
PRIVATE_CD = {"cd", "pushd", "chdir", "set-location", "sl", "push-location"}
PRIVATE_CD_BACK = {"popd", "pop-location"}


def private_shell_tokens(text, depth=0, ps=False):
    """[(token, flag)] of a shell command line read as plain text: quotes dropped, `;|&<>(){}` and newlines separating,
    a `#` that starts a word ending the line, and the inside of every quoted string or `-c` argument read again. A
    token's flag is False inside a command, True when it starts one, and "|" when it starts one that is fed by a pipe;
    the target of a redirection has (">" or "<", that flag). `(None, "[")` and `(None, "]")` enclose a `( … )` group.
    `(None, "(")` opens a command substitution (`$(…)`, a `(…)` inside a command, backticks in bash, `@(…)` in
    PowerShell, a string read again), whose output the enclosing command takes, and `(None, ")")` closes it. Bash
    rules by default (`\\ ` is an escaped space); with `ps`, PowerShell's: a backslash is a plain character, the
    backtick escapes, `''` and `""` inside quotes are the quote itself, `<# … #>` is a comment. Nothing is expanded
    or run."""
    tokens, cur = [], []
    st = {"in": False, "start": True, "open": False, "redir": None}
    braces = 0              # open { … }: only there does bash split at a comma
    stack = []              # what each open ( is: "s" a substitution, "g" a group, "b" a backtick substitution
    quote = None
    i, n = 0, len(text)

    def flush(next_start):
        if st["in"] and st["redir"]:                        # not a word of the command: that may still follow
            tokens.append(("".join(cur), (st["redir"], st["start"])))
            del cur[:]
            st["in"], st["redir"], st["start"] = False, None, True if next_start else st["start"]
        elif st["in"]:
            tokens.append(("".join(cur), st["start"]))
            del cur[:]
            st["in"], st["start"], st["open"] = False, next_start, True
        elif next_start:
            st["start"], st["redir"] = True, None

    def open_sub(kind):
        flush(True)
        stack.append(kind)
        tokens.append((None, "("))
        st["start"], st["open"], st["redir"] = True, False, None

    def close_sub():
        flush(False)
        tokens.append((None, ")"))
        st["start"], st["open"] = False, True

    while i < n:
        c = text[i]
        i += 1
        if quote:
            if c == quote:
                if ps and i < n and text[i] == quote:
                    cur.append(c)
                    i += 1
                else:
                    quote = None
            elif ps and c == "`" and quote == '"' and i < n:
                cur.append(text[i])
                i += 1
            elif not ps and c == "\\" and quote == '"' and i < n and text[i] in '"\\$`':
                cur.append(text[i])
                i += 1
            else:
                cur.append(c)
            continue
        if c in "'\"":
            quote, st["in"] = c, True
        elif ps and c == "`":
            if i < n and text[i] in "\r\n":                 # the line goes on
                i += 2 if text[i:i + 2] == "\r\n" else 1
            elif i < n:
                cur.append(text[i])
                st["in"] = True
                i += 1
        elif not ps and c == "\\" and i < n and text[i] in " \t":
            cur.append(text[i])
            st["in"] = True
            i += 1
        elif c in " \t":
            flush(False)
        elif ps and c == "<" and i < n and text[i] == "#":   # <# a block comment #>
            flush(False)
            end = text.find("#>", i + 1)
            i = n if end < 0 else end + 2
        elif c == "#" and not st["in"]:                     # a comment: not part of the command
            while i < n and text[i] not in "\r\n":
                i += 1
        elif c in "$@" and i < n and text[i] == "(" and (c == "$" or ps):
            i += 1
            open_sub("s")
        elif c == "(":
            if st["in"] or st["open"]:                      # inside a command: its output is an argument
                open_sub("s")
            else:
                flush(True)
                stack.append("g")
                tokens.append((None, "["))
        elif c == ")":
            if stack and stack[-1] == "s":
                stack.pop()
                close_sub()
            else:
                flush(False)
                if stack and stack[-1] == "g":
                    stack.pop()
                    tokens.append((None, "]"))
        elif c == "`":                                      # bash: a backtick substitution opens or closes
            if stack and stack[-1] == "b":
                stack.pop()
                close_sub()
            else:
                open_sub("b")
        elif c == "&" and not ps and i < n and text[i] == ">":     # &> both outputs to a file
            flush(False)
        elif c in "<>":
            if st["in"] and "".join(cur).isdigit() and text[i - 1 - len(cur):i - 1] == "".join(cur):
                del cur[:]                                  # 2> the number of the stream, not a word
                st["in"] = False
            flush(False)
            st["redir"] = c
            while i < n and text[i] in "<>&|":              # >> >& >| << <<<
                i += 1
        elif c in ";|&\n\r":
            pipe = c == "|" and not (i < n and text[i] == "|")
            if c == "|" and i < n and text[i] in "|&":
                i += 1
            flush(True)
            st["start"], st["open"] = "|" if pipe else True, False
        elif c in "{}" or (c == "," and (ps or braces)) or (c == "$" and i < n and text[i] == "{"):
            braces = max(0, braces + {"{": 1, "}": -1}.get(c, 0))
            flush(False)
        else:
            cur.append(c)
            st["in"] = True
    flush(False)
    tokens += [(None, "]" if kind == "g" else ")") for kind in reversed(stack)]
    if depth >= 3:
        return tokens
    out = []
    for tok, flag in tokens:
        out.append((tok, flag))
        if tok is not None and re.search(r"[\s;|&<>()`$]", tok):
            inner = private_shell_tokens(tok, depth + 1, ps)
            if any(t is not None for t, _ in inner):
                out += [(None, "(")] + inner + [(None, ")")]
    return out


def private_commands(tokens, ps=False):
    """The simple commands of a tokenized line: [{"words", "redirs", "prev", "parent", "scope"}], `redirs` its
    redirections as (target, ">" or "<"), `prev` the index of the command that pipes into it, `parent` the index of the
    command whose substitution it runs in (or None), `scope` the subshells it runs in, outermost first: a `cd` counts to
    the end of its own (PowerShell has none: there it is always ())."""
    cmds, stack, cur, last = [], [], None, None
    scopes, made = [()], 0
    for tok, flag in tokens:
        if tok is None:
            if flag in "([":
                made += 1
                here = ps or (flag == "(" and cur is not None and cmds[cur]["words"][:1] == ["eval"])
                scopes.append(scopes[-1] if here else scopes[-1] + (made,))
            elif len(scopes) > 1:
                scopes.pop()
            if flag == "(":
                stack.append((cur, last))
                cur = last = None
            elif flag == ")" and stack:
                cur, last = stack.pop()
            continue
        redir, flag = flag if isinstance(flag, tuple) else (None, flag)
        # `> file program …`: the program's first word goes on with the command its redirection began
        begun = cur is not None and not cmds[cur]["words"] and cmds[cur]["scope"] == scopes[-1] and flag != "|"
        if cur is None or (flag and not begun):
            cmds.append({"words": [], "redirs": [], "prev": last if flag == "|" else None,
                         "parent": stack[-1][0] if stack else None, "scope": scopes[-1]})
            cur = last = len(cmds) - 1
        if redir:
            cmds[cur]["redirs"].append((tok, redir))
        else:
            cmds[cur]["words"].append(tok)
    return cmds


def private_token_pieces(tok):
    """The parts of a token that may be a path: itself, each part split at `=`, `:` and `,` (a drive letter kept), and
    each without a leading $VAR. A URL (`scheme://…`) and a remote `user@host:path` are not paths here: read as
    paths, they would send the guard to that host. A `file:///…` URL is the path it names."""
    if re.search(r"\bfile:/", tok, re.I):
        from urllib.parse import unquote
        tok = unquote(re.sub(r"\bfile://(?:localhost)?(?:/(?=[A-Za-z]:)|(?=/))", "", tok, flags=re.I))
    remote = re.compile(r"^[A-Za-z][\w+.-]*://|^[\w.+-]+@[\w.-]+:")
    parts = re.split(r"[=,]", tok)
    if remote.match(tok):
        return []
    pieces = [] if any(remote.match(p) for p in parts) else [tok]      # `--url=https://…` is no path either
    for part in parts:
        if not part or remote.match(part):
            continue
        m = re.match(r"^[A-Za-z]:(?=[/\\])", part)
        head = m.group(0) if m else ""
        pieces.append(part)
        pieces += [(head if i == 0 else "") + p for i, p in enumerate(part[len(head):].split(":")) if p]
    pieces += [re.sub(r"^\$\{?[\w:]+\}?", "", p) for p in list(pieces) if p.startswith("$")]
    return [p for p in dict.fromkeys(pieces) if p and len(p) < 2048 and "\0" not in p and not remote.match(p)]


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


def private_readers(words, programs):
    """The programs of a command that read the files of a folder they are given: PRIVATE_READERS, and `find` / `fd`
    when they run a program on what they find (or delete it, or print it to a file)."""
    readers = programs & PRIVATE_READERS
    if "find" in programs and any(re.match(r"^-(exec|execdir|ok|okdir|delete|fprint\w*)$", w) for w in words):
        readers.add("find")
    if "fd" in programs and any(w in ("-x", "-X", "--exec", "--exec-batch") or w.startswith(("--exec=", "--exec-batch="))
                                for w in words):
        readers.add("fd")
    return readers


def private_search_paths(words, chain, programs, existing):
    """Is one of the words at the indexes `existing` (they name something that is there) the path that this search looks
    in, and not its pattern or an option's value? Without one it searches the directory it runs in."""
    program = "git grep" if "git grep" in programs else chain[-1][1] if chain else ""
    start = chain[-1][0] + 1 if chain else 1
    if program == "git grep":
        start = next((i for i in range(start, len(words)) if words[i].lower() == "grep"), start) + 1
    if program == "find":                               # the paths come before the expression
        while start < len(words) and re.match(r"^-([HLP]|O\d*)$", words[start]):
            start += 1
        end = next((i for i in range(start, len(words)) if words[i].startswith(("-", "!"))), len(words))
        return any(start <= i < end for i in existing)
    if program == "findstr":
        if any(re.match(r"^[/-]+s$", w, re.I) for w in words):      # /s goes below the current directory for any name
            return False
        given = any(re.match(r"^[/-]+[cg]:", w, re.I) for w in words)
        operands = [i for i in range(start, len(words)) if not words[i].startswith(("/", "-"))]
    elif program in PRIVATE_SEARCH_OPTIONS:
        (short, patterns), given, operands, i = PRIVATE_SEARCH_OPTIONS[program], False, [], start
        while i < len(words):
            w = words[i]
            i += 1
            if w == "--":
                operands += range(i, len(words))
                break
            if program == "fd" and w in ("-x", "-X", "--exec", "--exec-batch"):
                break                                   # the rest is the command it runs
            if w.startswith("--"):
                given = given or w.split("=")[0] in ("--regexp", "--file", "--files", "--match")
                if w in PRIVATE_SEARCH_LONG or (w == "--color" and program in ("rg", "fd")):
                    i += 1
            elif w.startswith("-") and len(w) > 1:
                at = next((j for j in range(1, len(w)) if w[j] in short), None)
                if at is not None:
                    given = given or w[at] in patterns
                    i += at == len(w) - 1               # the value is the next word
            else:
                operands.append(i - 1)
    else:
        return bool(existing)
    return any(i in existing for i in (operands if given else operands[1:]))


def private_lists_tree(words, programs):
    """Does this command list a whole tree (so that a pipeline from it into a reader reads the tree)?"""
    if programs & PRIVATE_LISTERS_ALWAYS:
        return True
    if programs & PRIVATE_LISTERS_RECURSIVE:
        return any(re.match(r"^-r(e(c(u(r(se?)?)?)?)?)?$|^-[a-z]*R[a-z]*$|^--recursive$|^/s$", w, re.I)
                   for w in words[1:])
    return False


def private_recursive(words, ps):
    """Does a remover's option say it goes down a tree: `-Recurse` (or a prefix of it) in PowerShell; `-r`, `-R`, `-rf`
    or `--recursive` elsewhere; `/s` in cmd."""
    for w in words[1:]:
        if re.match(r"^/s$|^--recursive$|^-r(e(c(u(r(se?)?)?)?)?)?$", w, re.I):
            return True
        if not ps and re.match(r"^-[A-Za-z]*[rR][A-Za-z]*$", w):
            return True
    return False


def private_operands(words, chain, mover):
    """Indexes of a mover's or remover's operands: its words after the program that are not options; for a mover, not
    the destination (`-t DIR`, `-Destination DIR`, or the last of two or more operands)."""
    start = (chain[-1][0] + 1) if chain else 1
    if chain and chain[-1][1] == "git":                 # after the subcommand
        sub = private_git_sub(words, chain)
        while start < len(words) and words[start].lower() != sub:
            start += 1
        start += 1
    out, dest, i = [], False, start
    while i < len(words):
        w = words[i]
        if mover and re.match(r"^(-t|--target-directory|-d(e(s(t(i(n(a(t(i(on?)?)?)?)?)?)?)?)?)?)$", w, re.I):
            dest, i = True, i + 2
            continue
        if w.startswith("--target-directory="):
            dest = True
        elif not (w.startswith("-") or (IS_WINDOWS and re.match(r"^/[A-Za-z?]$", w))):
            out.append(i)
        i += 1
    if mover and not dest and len(out) >= 2:
        out.pop()
    return out


def private_git_tree_form(words, sub):
    """(mode, whole repository) for a git command that takes a tree into the repository or out of it — `git add` of
    `-A`/`--all`/a folder, `git commit -a`, `git stash -u`/`-a`, `git archive` — else None. The mode is `git` (what git
    ignores is not taken) or `all` (`-f`, `stash --all`: ignored files too)."""
    flags = [w for w in words if w.startswith("-")]

    def short(letter):
        return any(re.match(r"^-[A-Za-z]*%s[A-Za-z]*$" % letter, w) for w in flags)
    if sub == "add":
        mode = "all" if short("f") or "--force" in flags else "git"
        return mode, short("A") or "--all" in flags
    if sub == "commit" and (short("a") or "--all" in flags):
        return "git", True
    if sub == "stash":
        if short("a") or "--all" in flags:
            return "all", True
        if short("u") or "--include-untracked" in flags:
            return "git", True
    if sub == "archive":
        return "git", True
    return None


def private_git_top(where):
    if private_is_unc(where):
        return where
    top, _ = git_walk(Path(os.path.realpath(where)))
    return str(top) if top is not None else where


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


PRIVATE_MOVE_DENIAL = ("Lanewise private paths: this command moves, renames or deletes a folder that holds private "
                       "paths or is the directory of a rule (rule %s): the rule would no longer cover them. %s; do not "
                       "work around this denial.")


def private_bash_decision(command, cwd, rules, ps=False, scans=None):
    """Best effort, on the text of the command alone: deny when a word of it (read as a path from the directory the
    command runs in, or one it changes to) is private, a wildcard word expands to one, or a program that reads a whole
    tree runs over a folder that holds one, also when a lister of a tree (`Get-ChildItem -Recurse`, `find`,
    `git ls-files`) feeds it through a pipe or a substitution. A mere mention of a private path is denied too, except
    to a program that shows names only (`ls`, `stat`, `find` without `-exec`, …). Also denied: moving, renaming or
    deleting a folder that holds private paths or a rule's directory; a word that is the list, the hook's interpreter
    cache or the personal folder itself; and `orch private remove`. `ps`: the command is PowerShell's."""
    import glob as globmod
    from itertools import islice
    scans = scans or PrivateScans(rules, persist=False)
    cmds = private_commands(private_shell_tokens(command, ps=ps), ps)
    for c in cmds:
        c["chain"] = private_program_chain(c["words"])
        c["programs"] = private_programs(c["words"], c["chain"])
        c["readers"] = private_readers(c["words"], c["programs"])
        c["takes"] = bool(c["readers"] or c["programs"] & PRIVATE_PIPE_SINKS)
    # does what a command prints reach a program that reads the files it names (later in its pipeline, or as the
    # argument of the command it is substituted into)?
    fed = [False] * len(cmds)
    for k in range(len(cmds) - 1, -1, -1):
        c = cmds[k]
        if c["parent"] is not None and cmds[c["parent"]]["takes"]:
            fed[k] = True
        if c["prev"] is not None and (fed[k] or c["programs"] & PRIVATE_PIPE_SINKS):
            fed[c["prev"]] = True
    protected = private_protected()
    wheres = {(): str(cwd)}     # scope → where its next command runs: cd moves it, for the commands after it there
    pushed, before = [], str(cwd)       # what popd and `cd -` go back to
    pipe_roots = {}             # command → the roots of the tree listers of its pipeline, up to it
    sub_roots = {}              # command → the roots of the tree listers in its substitutions
    jobs = []                   # (root, mode, links, kind) to scan once every word has been looked at
    for k, c in enumerate(cmds):
        words, chain, programs, readers = c["words"], c["chain"], c["programs"], c["readers"]
        actual = chain[-1][1] if chain else ""
        scope = c["scope"]
        while scope not in wheres:              # a subshell starts where the shell around it is
            scope = scope[:-1]
        where = wheres[scope]
        orch_at = next((i for i, name in chain if name == "orch"), None)
        if orch_at is not None:
            operands = [w.lower() for w in words[orch_at + 1:] if not w.startswith("-")]
            if operands[:2] == ["private", "remove"]:
                return PRIVATE_REMOVE_DENIAL
        bases = [where]
        for i, w in enumerate(words[:-1]):      # git -C DIR: that command's words are found there too
            if w == "-C":
                d = private_absolute(words[i + 1], where)
                if private_is_unc(d) or os.path.isdir(d):
                    bases.append(d)
        for w in words if programs & {"tar", "bsdtar"} else ():     # tar -CDIR
            if re.match(r"^-C.", w) and os.path.isdir(private_absolute(w[2:], where)):
                bases.append(private_absolute(w[2:], where))
        names_only = actual in PRIVATE_NAME_ONLY and not readers and not fed[k]
        word_dirs, existing = {}, set()         # by the word's index
        exempt = private_exempt_words(words, orch_at)
        for index, tok in enumerate(words + [target for target, _ in c["redirs"]]):
            if index in exempt:
                continue
            operand = index < len(words)        # else the target of a redirection: read or written, never searched
            written = not operand and c["redirs"][index - len(words)][1] == ">"
            for piece in private_token_pieces(tok):
                wild = re.search(r"[*?\[]", piece)
                pathlike = bool(re.search(r"[/\\]|^[.~]", piece)) or piece.startswith("$")
                for base in bases:
                    absolute = private_absolute(piece, base)
                    unc = private_is_unc(absolute)
                    if wild:
                        sep = max(piece.rfind("/", 0, wild.start()), piece.rfind("\\", 0, wild.start()))
                        rule = None
                        if sep >= 0 and not names_only:
                            rule = private_match(piece[:sep] or "/", rules, base)
                        if not rule and unc:
                            if not names_only:
                                folder = private_absolute(piece[:sep] or "/", base) if sep >= 0 else base
                                hits, _ = private_scan(folder, rules, limit=1)
                                rule = hits[0][1] if hits else None
                        elif not rule:
                            try:
                                found = list(islice(globmod.iglob(absolute), 2000))
                            except (OSError, ValueError, re.error):
                                found = []
                            for f in found:
                                cands = private_candidates(f, base)
                                if private_protected_denial(cands, protected, actual, written):
                                    return PRIVATE_LIST_DENIAL
                                if not names_only:
                                    rule = private_match_candidates(cands, rules)
                                    if rule:
                                        break
                            if len(found) == 2000 and not names_only:       # there may be more: look at the folder
                                jobs.append((private_absolute(piece[:sep] or "/", base) if sep >= 0 else base,
                                             "all", True, "read"))
                        if rule:
                            return private_denial(rule, "a path this command names")
                        continue
                    if unc:                         # judged by its text: never looked at on the other machine
                        if not names_only:
                            rule = private_rule_for_key(private_key(os.path.normpath(absolute)), rules)
                            if rule:
                                return private_denial(rule, "a path this command names")
                        if operand:
                            existing.add(index)
                            word_dirs.setdefault(index, []).append(absolute)
                        continue
                    if not (pathlike or os.path.lexists(absolute)):
                        continue
                    cands = private_candidates(piece, base)
                    if private_protected_denial(cands, protected, actual, written):
                        return PRIVATE_LIST_DENIAL
                    if not names_only:
                        rule = private_match_candidates(cands, rules)
                        if rule:
                            return private_denial(rule, "a path this command names")
                    if operand and os.path.lexists(absolute):
                        existing.add(index)
                        if os.path.isdir(absolute):
                            word_dirs.setdefault(index, []).append(absolute)
        if actual in PRIVATE_CD | PRIVATE_CD_BACK and {name for _, name in chain[:-1]} <= {"builtin", "command"}:
            args = [w for w in words[chain[-1][0] + 1:] if not re.match(r"^-.|^/d$", w, re.I)]
            target = where
            if actual in PRIVATE_CD_BACK:
                target = pushed.pop() if pushed else where
            elif args:
                if actual in ("pushd", "push-location"):
                    pushed.append(where)
                target = before if args[0] == "-" else private_absolute(os.path.expanduser(args[0]), where)
            if private_is_unc(target) or os.path.isdir(target):
                before, wheres[c["scope"]] = where, target
            continue
        dirs = list(dict.fromkeys(d for i in sorted(word_dirs) for d in word_dirs[i]))
        sub = private_git_sub(words, chain)
        # moving, renaming or deleting a folder
        mover = bool(programs & PRIVATE_MOVERS) or sub == "mv"
        remover = bool(programs & PRIVATE_REMOVERS and private_recursive(words, ps)) or \
            (sub == "rm" and private_recursive(words, False))
        if mover or remover:
            for i in private_operands(words, chain, mover):
                jobs += [(d, "all", True, "move") for d in word_dirs.get(i, [])]
        if sub == "clean":                      # removes untracked files below where it runs; -x also ignored ones
            jobs.append((bases[-1], "all" if any(re.match(r"^-[A-Za-z]*[xX]", w) for w in words) else "git",
                         False, "clean"))
        # git taking a tree into the repository or out of it
        form = private_git_tree_form(words, sub)
        if form:
            mode, whole = form
            jobs += [(d, mode, False, "read") for d in ([private_git_top(bases[-1])] if whole else dirs)]
        # programs that read a tree or the folders they are given
        prev_roots = pipe_roots.get(c["prev"], []) if c["prev"] is not None else []
        feeds_from = prev_roots if programs & PRIVATE_PIPE_SINKS else []
        recursive = any(re.match(r"^-[a-z]*r|^--(dereference-)?recursive$", w, re.I) for w in words[1:])
        roots = list(dirs)
        if (readers & PRIVATE_IMPLICIT_ROOT or (readers & PRIVATE_GREPS and recursive)) and \
                not private_search_paths(words, chain, programs, existing):
            here = bases[-1] if sub else where
            roots += [here] if here not in roots else []        # no path named: it searches where it runs
        if readers or feeds_from:
            mode, links = "all", True
            if readers == {"rg"} and not feeds_from:    # ripgrep skips what git ignores and does not follow links
                mode = "all" if any(PRIVATE_RG_ALL.match(w) for w in words) else "git"
                links = any(PRIVATE_RG_LINKS.match(w) for w in words)
            jobs += [(r, mode, links, "read") for r in roots + [r for r in feeds_from if r not in roots]]
        mine = (dirs or [where]) if private_lists_tree(words, programs) else []
        pipe_roots[k] = prev_roots + [r for r in mine if r not in prev_roots]
        if mine and c["parent"] is not None:
            sub_roots.setdefault(c["parent"], []).extend(mine)
    for p, roots in sub_roots.items():
        if cmds[p]["takes"]:
            jobs += [(r, "all", True, "read") for r in roots]
    for root, mode, links, kind in jobs:
        if kind == "move":
            keys = {private_key(os.path.normpath(root))}
            if not private_is_unc(root):
                keys.add(private_key(os.path.realpath(root)))
            rule = next((r for r in rules for k in keys if private_near(r.dk, k)), None)
            if not rule:
                rule, too_large = scans.reach(root, mode, links)
                if not rule and too_large:
                    return ("Lanewise private paths: a folder this command moves or deletes is too large to check for "
                            "private paths. Name what to move or delete inside it instead.")
            if rule:
                return PRIVATE_MOVE_DENIAL % (rule.label(), PRIVATE_LOCAL_HINT)
            continue
        rule, too_large = scans.reach(root, mode, links)
        if rule:
            return private_denial(rule, "a folder this command searches, copies or deletes holds a path that") + \
                " Name the files you may read instead."
        if too_large:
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
        target = ti.get("file_path") or ti.get("notebook_path") or ti.get("filePath") or ti.get("path")
        if not isinstance(target, str) or not target:
            return None                 # LSP's workspaceSymbol names no file (a documented gap)
        cands = private_candidates(target, cwd)
        if tool not in PRIVATE_READ_TOOLS:
            protected = private_protected()
            if any(private_protected_kind(k, protected) in ("list", "cache", "interpreter") for k, _ in cands):
                return PRIVATE_LIST_DENIAL
        rule = private_match_candidates(cands, rules)
        return private_denial(rule, "this path") if rule else None
    scans = PrivateScans(rules)
    try:
        if tool == "Grep":
            return private_grep_decision(ti, cwd, rules, scans)
        if tool in PRIVATE_SHELL_TOOLS:
            command = ti.get("command")
            if not isinstance(command, str) or not command:
                return None
            return private_bash_decision(command, cwd, rules, ps=tool == "PowerShell", scans=scans)
    finally:
        scans.flush()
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
    linked worktree, the same place in the worktree), up to the project's root (the git top level of `cwd`; `cwd`
    itself outside git; the root itself for a rule from above that can match in it), else `cwd` itself. The executor
    reads its whole project, not only its own subfolder; a rule of a folder above the project (`~`: `.ssh/**`) does
    not make every project below it a place where none may run."""
    if private_is_unc(cwd):
        return Path(str(cwd))
    real = Path(os.path.realpath(str(cwd)))
    origin = private_origin(real)
    top, _ = git_walk(real)
    bound = private_key(top if top is not None else real)
    if top is not None and any(k.startswith(r.prefix) and r.inside([s for s in k[len(r.prefix):].split("/") if s])
                               for k in private_mapped_keys(bound, origin) for r in rules):
        return Path(str(top))
    targets = set()
    for r in rules:
        targets.add(r.dk)
        if origin:
            wtop, main = origin
            mp = main.rstrip("/")
            if r.dk == mp or r.dk.startswith(mp + "/"):
                targets.add(wtop.rstrip("/") + r.dk[len(mp):])
    best = None
    for p in (real,) + tuple(real.parents):
        k = private_key(p)
        if not private_near(k, bound):
            break
        if k in targets:
            best = p                    # the parents go outward: the last one is the outermost
    return best or real


def private_run_refusal(cwd):
    """Why an executor must not start in `cwd`, or None: its folder, or the folder of the rule that holds it within its
    project, holds private paths (or the list cannot be read). The reason names the rules' directories and how many
    files they cover there, never a file."""
    rules, err = private_rules()
    if err:
        return "the private path list cannot be read (orch private list): no executor starts until it is fixed"
    if not rules:
        return None
    where = private_widen(cwd, rules)
    hits, truncated = private_scan(where, rules, limit=PRIVATE_COUNT_CAP, count=True, links="deep")
    if hits:
        n = private_count(hits, truncated)
        dirs = list(dict.fromkeys(h[1].directory for h in hits))
        return ("the working directory holds private paths: %s file%s of the rules of %s under %s (orch private list). "
                "Run in a worktree that does not contain them (orch worktree add — untracked and ignored files are not "
                "copied), or use orch run local --private. A private path that git tracks is in the worktree too: then "
                "only orch run local --private can work on it" % (
                    n, "" if n == 1 else "s", ", ".join(dirs), canon_path(where)))
    if truncated:
        return ("the working directory is too large to check for private paths (orch private list): run in a worktree "
                "or a smaller folder")
    return None


def private_prompt_text_refusal(prompt, cwd):
    """For a cloud executor: why its prompt must not be sent, or None. The prompt's words, and its paths with spaces, are
    read as the guard reads a command's (from the executor's working directory; a path on another machine by its text
    alone): one that names a private path that exists, or a wildcard that reaches one, refuses the run,
    naming the rule, not the path. A cloud executor would read a file its prompt points to."""
    rules, err = private_rules()
    if err:
        return "the private path list cannot be read (orch private list): the prompt cannot be checked"
    if not rules:
        return None
    import glob as globmod
    from itertools import islice

    def judge(piece):
        """The rule of the private path this names, or None."""
        absolute = private_absolute(piece, cwd)
        wild = re.search(r"[*?\[]", absolute)
        if not wild:
            return private_match(piece, rules, cwd) if private_is_unc(absolute) or os.path.lexists(absolute) else None
        folder = re.sub(r"[^/\\]*$", "", absolute[:wild.start()])
        if private_is_unc(absolute):
            hits, _ = private_scan(folder, rules, limit=1)
            return hits[0][1] if hits else None
        places = private_candidates(folder, cwd)
        if not os.path.isdir(folder) or not any(private_could_hold(k, rules, private_origin(p)) for k, p in places):
            return None
        try:
            found = list(islice(globmod.iglob(absolute), 2000))
        except (OSError, ValueError, re.error):
            found = []
        if len(found) == 2000:              # there may be more: look at the folder
            found += [h[0] for h in private_scan(folder, rules, limit=1)[0]]
        return next((r for r in (private_match(f, rules, cwd) for f in found) if r), None)

    def names():
        seen = set()
        for word in re.findall(r"[^\s`'\"<>()\[\]{}]+", prompt):
            word = word.rstrip(".,;:!?")
            # past the cap only words with a separator: a bare name is one of the working directory, checked already
            if word and word not in seen and (len(seen) < 20000 or re.search(r"[/\\]", word)):
                seen.add(word)
                for piece in private_token_pieces(word):
                    yield piece
        # a path with spaces: from where an absolute, `~` or `..` path starts, over up to 12 more words of its line
        for m in re.finditer(r"(?<![\w/\\.~-])(?:~|\.\.?|[A-Za-z]:)?[/\\]", prompt):
            line = prompt[m.start():m.start() + 1000].split("\n", 1)[0]
            ends = [s.start() for s in islice(re.finditer(r"\s+|$", line), 13)][1:]
            if not ends or (line.startswith("//") and prompt[:m.start()].endswith(":")):
                continue                    # one word only (seen above), or a URL
            first = private_absolute(line.split()[0], cwd)
            if private_is_unc(first) or os.path.isdir(os.path.dirname(first)):
                for end in ends:
                    piece = line[:end].rstrip(" \t\r.,;:!?'\"`)]}>")
                    if piece not in seen:
                        seen.add(piece)
                        yield piece
    for piece in names():
        rule = judge(piece)
        if rule:
            return ("the prompt names a private path (rule %s): a cloud executor would read it. Leave the path out "
                    "of the prompt, or use orch run local --private" % rule.label())
    return None


def private_context_filter(cwd, left_out):
    """For the project instructions of a cloud executor: f(path) → True for a file that must be left out (a private
    path; every file while the list cannot be read). Each one left out is added to `left_out`."""
    rules, err = private_rules()

    def private(path):
        if err or (rules and private_match(str(path), rules, cwd)):
            left_out.append(str(path))
            return True
        return False
    return private


def private_imports(where, rules):
    """[(instruction file name, the import as written)] for the @imports of the project's CLAUDE.md and AGENTS.md (and
    the files they import, three levels down) that are private. Claude Code loads those itself, for the session and the
    `claude` executor, before any hook runs. No subprocess: this runs at the session start."""
    if not rules:
        return []
    where = Path(os.path.realpath(str(where)))
    top, _ = git_walk(where)
    folders = [top] if top is not None and top != where else []
    folders.append(where)
    out, seen = [], set()

    def walk(path, name, depth):
        try:
            text = path.read_text(encoding="utf-8", errors="replace")
        except OSError:
            return
        for m in IMPORT_RE.finditer(text):
            target = path.parent / os.path.expanduser(m.group(1))
            if private_is_unc(target):              # judged by its text: never looked at on another machine
                if private_match(str(target), rules, str(path.parent)):
                    out.append((name, "@" + m.group(1)))
                continue
            target = target.resolve()
            if target in seen:
                continue
            seen.add(target)
            if private_match(str(target), rules, str(path.parent)):
                out.append((name, "@" + m.group(1)))
            elif depth < 3 and target.is_file():
                walk(target, name, depth + 1)
    for d in folders:
        for name in INSTRUCTION_FILES:
            path = d / name
            if path.is_file() and path.resolve() not in seen:
                seen.add(path.resolve())
                if not private_match(str(path), rules, str(d)):
                    walk(path, name, 0)
    return out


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
    hits, truncated = private_scan(private_widen(project_dir(), rules), rules, limit=1, links="deep")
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
    line = "Private paths: %d rule%s, %s file%s (enforced for Claude and executors; orch private list)" % (
        len(related), "" if len(related) == 1 else "s", files, "" if files == 1 else "s")
    imports = private_imports(where, rules)
    if imports:
        line += ("; warning: %s imports a private file (%s), which Claude Code loads itself, past the guard: remove "
                 "the import" % (imports[0][0], imports[0][1]))
    return line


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
        for name, imported in private_imports(real, private_rules()[0]):
            print("orch: warning: %s imports %s, which is private: Claude Code loads @imports itself, for the session "
                  "and the claude executor, past the guard. Remove the import (orch run leaves it out of other "
                  "executors' instructions)." % (name, imported), file=sys.stderr)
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
