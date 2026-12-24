# ───────────────────────── registry ─────────────────────────

REGISTRY_BUILTIN = PLUGIN_ROOT / "registry" / "providers.yaml"
REGISTRY_MARKER_PREFIX = "# orchestra-registry-base:"      # kept from the plugin's old name: personal copies carry it
REGISTRY_MARKER_RE = re.compile(r"^# orchestra-registry-base:\s*(\S+)\s+sha256:([0-9a-f]{16})\s*$")
REGISTRY_BASE_NAME = "providers.base.yaml"    # beside a copy: the built-in it records; never read as a registry
PLUGIN_NAME = "lanewise"
LEGACY_PLUGIN_NAMES = ("partitura", "orchestra")            # before 0.36.0 and 0.34.0, newest first
LEGACY_AGENT_RE = re.compile(r"^(\s*agent:\s*[\"']?)(?:partitura|orchestra):".encode(), re.M)


def current_agent(name):
    """A subagent type under the plugin's current name. A personal registry made before 0.36.0 still says
    `partitura:orch-…` (before 0.36.0) or `orchestra:orch-…` (before 0.34.0); Claude Code no longer has either
    prefix, so either one means the new one."""
    if isinstance(name, str):
        for old in LEGACY_PLUGIN_NAMES:
            prefix = old + ":"
            if name.startswith(prefix):
                return PLUGIN_NAME + ":" + name[len(prefix):]
    return name


def registry_current_agents(data):
    """Every slot's agent under the plugin's current name (current_agent), in place; returns data."""
    providers = data.get("providers") if isinstance(data, dict) else None
    for prov in providers.values() if isinstance(providers, dict) else []:
        slots = prov.get("slots") if isinstance(prov, dict) else None
        for s in slots if isinstance(slots, list) else []:
            if isinstance(s, dict) and "agent" in s:
                s["agent"] = current_agent(s["agent"])
    return data


def registry_path():
    for p in (project_dir() / state_dir_name() / "providers.yaml", ORCH_HOME / "providers.yaml",
              PLUGIN_ROOT / "registry" / "providers.yaml"):
        if p.exists():
            return p
    return PLUGIN_ROOT / "registry" / "providers.yaml"


def plugin_version():
    """The plugin version from .claude-plugin/plugin.json (for the registry marker), or '?' when unreadable."""
    try:
        data = json.loads((PLUGIN_ROOT / ".claude-plugin" / "plugin.json").read_text(encoding="utf-8"))
        return str(data.get("version") or "?")
    except Exception:
        return "?"


def registry_hash(data):
    """The first 16 hex of the SHA-256, as a copy's marker records the built-in registry."""
    import hashlib
    return hashlib.sha256(data).hexdigest()[:16]


def registry_builtin():
    """(text, hash) of the built-in registry."""
    data = REGISTRY_BUILTIN.read_bytes()
    return data.decode("utf-8"), registry_hash(data)


def registry_body(text):
    """The registry's lines without the marker line: what a copy really adds or changes."""
    return [line for line in text.splitlines() if not line.startswith(REGISTRY_MARKER_PREFIX)]


def registry_marker(text):
    """(version, hash) recorded in the copy's marker line, or None."""
    for line in text.splitlines():
        m = REGISTRY_MARKER_RE.match(line)
        if m:
            return m.group(1), m.group(2)
    return None


def registry_copy_state():
    """(is_copy, stale, version) for the registry in effect: whether it is a personal/project copy, whether that
    copy has gone stale against the built-in registry, and the version recorded in its marker (None without one).
    Never raises: any error reads as "no copy, not stale"."""
    try:
        cur = registry_path()
        if cur == REGISTRY_BUILTIN:
            return False, False, None
        text = cur.read_text(encoding="utf-8")
        builtin_text, digest = registry_builtin()
        marker = registry_marker(text)
        if marker is not None:
            return True, marker[1] != digest, marker[0]
        return True, registry_body(text) != registry_body(builtin_text), None
    except Exception:
        return False, False, None


def registry_stale_note():
    """The one-line warning for status and doctor when the copy in effect lags the built-in registry, else None.
    Never raises."""
    _, stale, version = registry_copy_state()
    if not stale:
        return None
    if version is None:                  # no marker: no base to merge from (registry_update_copy)
        return ("the built-in registry differs from this copy, which does not say what it was made from: "
                "orch registry diff, then orch registry diff --accept")
    return ("the built-in registry has changed since this copy was made (%s): orch registry update "
            "(what it changes: orch registry update --dry-run)" % version)


def registry_marker_line():
    version, digest = plugin_version(), registry_builtin()[1]
    return "# orchestra-registry-base: %s sha256:%s" % (version, digest)


def registry_write(path, text):
    """Write atomically and LF-only (the repository and its registry are LF, also on Windows). A symlinked copy stays
    a symlink: the file it points to is replaced."""
    path = Path(os.path.realpath(str(path)))
    tmp = path.parent / ("%s.%d.%x.tmp" % (path.name, os.getpid(), time.time_ns()))
    try:
        with open(str(tmp), "x", encoding="utf-8", newline="\n") as f:
            f.write(text)
        if not IS_WINDOWS and path.exists():
            os.chmod(str(tmp), path.stat().st_mode & 0o7777)
        for attempt in range(8):
            try:
                os.replace(str(tmp), str(path))
                break
            except PermissionError:          # a reader has the file open (Windows)
                if attempt == 7:
                    raise
                time.sleep(0.01 * (2 ** attempt))
    finally:
        if tmp.exists():
            tmp.unlink()


def registry_save(path, body):
    """Write a copy that records the built-in registry of now: the marker line and `body` into `path`, the built-in
    itself into providers.base.yaml beside it, which `orch registry update` merges from."""
    registry_write(path, registry_marker_line() + "\n" + body)
    registry_write(path.parent / REGISTRY_BASE_NAME, registry_builtin()[0])


def registry_at_tag(version):
    """The built-in registry's bytes at tag v<version> of the git checkout the plugin is in, or None."""
    import subprocess
    env = {k: v for k, v in os.environ.items() if k not in ("GIT_DIR", "GIT_WORK_TREE")}    # set inside a git hook
    try:
        r = subprocess.run(["git", "show", "v%s:./%s" % (version, REGISTRY_BUILTIN.name)],
                           cwd=str(REGISTRY_BUILTIN.parent), capture_output=True, env=env)
    except OSError:
        return None
    return r.stdout if r.returncode == 0 else None


def registry_base(cur, version, digest):
    """The text of the built-in registry a copy records, checked against its marker's hash: the stored base beside
    the copy, else the built-in at the version's git tag. None when neither matches."""
    try:
        data = (cur.parent / REGISTRY_BASE_NAME).read_bytes()
    except OSError:
        data = None
    if data is None or registry_hash(data) != digest:
        data = registry_at_tag(version)
    if data is None or registry_hash(data) != digest:
        return None
    return data.decode("utf-8")


class RegistryMergeError(Exception):
    pass


def registry_merge(ours, base, theirs, labels, prefer=None):
    """(number of conflicts, merged text) of `git merge-file` on three lists of lines. `prefer` (mine, builtin)
    resolves the conflicting hunks that way; the count is then 0."""
    import subprocess
    import tempfile
    args = ["git", "merge-file", "-p", "--diff3"]
    if prefer:
        args.append("--ours" if prefer == "mine" else "--theirs")
    for label in labels:
        args += ["-L", label]
    with tempfile.TemporaryDirectory() as tmp:
        for name, lines in (("ours", ours), ("base", base), ("theirs", theirs)):
            Path(tmp, name).write_bytes("".join(line + "\n" for line in lines).encode("utf-8"))
        try:
            r = subprocess.run(args + ["ours", "base", "theirs"], cwd=tmp, capture_output=True)
        except OSError as e:
            raise RegistryMergeError("cannot run git (%s): orch registry update merges with `git merge-file`" % e)
    if not 0 <= r.returncode <= 127:         # the number of conflicts; an error is negative, seen as a large number
        raise RegistryMergeError("git merge-file failed (exit %d): %s"
                                 % (r.returncode, r.stderr.decode("utf-8", "replace").strip()))
    return r.returncode, r.stdout.decode("utf-8")


REGISTRY_MODEL_LINE = re.compile(r"^(\s*model:\s*)([^\s#]+)(.*)$")


def registry_pin_hunk(ours, base, theirs):
    """A conflicting hunk resolved line by line → (lines, [(your model, family)]), or None when it cannot be. Only a hunk
    whose one change is a `model:` line both sides changed, where the built-in moved a slot from a version to its
    family (model: gpt-6.2-sol → model: sol) and your copy names another model there: yours is kept, as a version is a
    pin, the way to opt one slot out of the newest version. Any other line changed in the hunk, on either side (an
    `effort:` next to it), leaves the hunk a conflict."""
    if base is None or not len(ours) == len(base) == len(theirs):
        return None
    out, pins = [], []
    for o, b, t in zip(ours, base, theirs):
        if o == b == t:
            out.append(o)
            continue
        mo, mb, mt = (REGISTRY_MODEL_LINE.match(x) for x in (o, b, t))
        if not (mo and mb and mt) or o == b or t == b or o == t:
            return None
        fam = model_family(mt.group(2))
        if not fam or mt.group(2).lower() != fam[1] or model_family(mb.group(2)) != fam:
            return None
        out.append(o)
        pins.append((mo.group(2), fam[1]))
    return (out, pins) if pins else None


def registry_resolve(merged, prefer=None):
    """The conflicting hunks of a diff3 merge resolved → (text, the number not resolved by a pin, pins kept). A hunk
    that is only pins (registry_pin_hunk) keeps your lines; any other takes `prefer`'s side (mine, builtin), or stays
    as a conflict without one."""
    lines, out, pins, left, i = merged.split("\n"), [], [], 0, 0
    while i < len(lines):
        if not lines[i].startswith("<<<<<<< your copy"):
            out.append(lines[i])
            i += 1
            continue
        parts, j = {"ours": [], "base": None, "theirs": []}, i + 1
        side = "ours"
        while j < len(lines) and not lines[j].startswith(">>>>>>> built-in "):
            if lines[j].startswith("||||||| ") and side == "ours":
                side, parts["base"] = "base", []
            elif lines[j] == "=======" and side in ("ours", "base"):
                side = "theirs"
            else:
                parts[side].append(lines[j])
            j += 1
        if j >= len(lines):                   # no end marker: left as it is
            out.extend(lines[i:])
            left += 1
            break
        done = registry_pin_hunk(parts["ours"], parts["base"], parts["theirs"])
        if done is not None:
            out.extend(done[0])
            pins.extend(done[1])
        else:
            left += 1
            out.extend((parts["ours"] if prefer == "mine" else parts["theirs"]) if prefer else lines[i:j + 1])
        i = j + 1
    return "\n".join(out), left, pins


def registry_pins_text(pins):
    return "kept your model%s %s where the built-in registry now names the famil%s %s (a version pins a slot; the " \
           "family name follows the newest)" % ("" if len(pins) == 1 else "s", ", ".join(p[0] for p in pins),
                                                "y" if len({p[1] for p in pins}) == 1 else "ies",
                                                ", ".join(sorted({p[1] for p in pins})))


def registry_conflicts(merged, context=3):
    """Each conflicting hunk of a merge with a few lines around it, as [(line number of its start, lines)]."""
    lines, hunks, start = merged.split("\n"), [], None
    for i, line in enumerate(lines):
        if line.startswith("<<<<<<< your copy"):
            start = i
        elif start is not None and line.startswith(">>>>>>> built-in "):
            hunks.append((start + 1, lines[max(start - context, 0):i + 1 + context]))
            start = None
    return hunks


def registry_backup_path(cur, version):
    """The first free <copy>.bak-<version>, then -2, -3, …"""
    stem = "%s.bak-%s" % (cur.name, re.sub(r"[^A-Za-z0-9._+-]", "_", version))
    path, n = cur.parent / stem, 2
    while os.path.lexists(str(path)):
        path, n = cur.parent / ("%s-%d" % (stem, n)), n + 1
    return path


def registry_update_copy(cur, dry_run, prefer):
    """Merge what the built-in registry changed since the copy's base into the copy (three-way)."""
    import difflib
    builtin_text, digest = registry_builtin()
    try:
        raw = cur.read_bytes()
        text = raw.decode("utf-8-sig")
    except (OSError, UnicodeDecodeError) as e:
        print("cannot read %s: %s" % (cur, e), file=sys.stderr)
        return 1
    marker = registry_marker(text)
    if marker is not None and marker[1] == digest:
        base = cur.parent / REGISTRY_BASE_NAME
        try:
            stored = registry_hash(base.read_bytes()) == digest
        except OSError:
            stored = False
        if not stored and not dry_run:     # a copy made before 0.52.0: keep its base for the next update
            registry_write(base, builtin_text)
        print("%s is current: it records the built-in registry in use (%s, sha256:%s)%s." % (
            cur, marker[0], digest, "" if stored or dry_run else "; its base is stored beside it now"))
        return 0
    base = registry_base(cur, *marker) if marker else None
    if base is None:
        why = ("there is no base for version %s (neither %s beside the copy nor the tag v%s matches its marker)"
               % (marker[0], REGISTRY_BASE_NAME, marker[0]) if marker else
               "it has no marker line naming the built-in registry it was made from")
        print("cannot update %s: %s, so a three-way merge is not possible.\nMerge by hand with `orch registry diff`, "
              "then `orch registry diff --accept`, which stores the base for next time." % (cur, why), file=sys.stderr)
        return 1
    old, version = marker[0], plugin_version()
    ours = registry_body(text)
    sides = (ours, registry_body(base), registry_body(builtin_text),
             ("your copy", "base " + old, "built-in " + version))
    try:
        conflicts, merged = registry_merge(*sides)
    except RegistryMergeError as e:
        print("nothing written: %s" % e, file=sys.stderr)
        return 1
    pins = []
    if conflicts:          # your version where the built-in moved to a family is kept; the rest as `prefer` says
        merged, conflicts, pins = registry_resolve(merged, prefer)
    counted = "%d conflict%s" % (conflicts, "" if conflicts == 1 else "s")
    if conflicts and not prefer:
        print("nothing written: %s between your edits in %s and the built-in registry's changes." % (counted, cur))
        for n, (line, hunk) in enumerate(registry_conflicts(merged), 1):
            print("\n--- conflict %d, at line %d of the merge ---" % (n, line))
            print("\n".join(hunk))
        print("\nGo on with one of:\n"
              "  orch registry update --prefer mine      keep your lines in the conflicting hunks\n"
              "  orch registry update --prefer builtin   take the built-in ones there\n"
              "  edit %s by hand, then: orch registry diff --accept" % cur)
        return 1
    new_text = registry_marker_line() + "\n" + merged
    try:
        registry_parse(new_text)
    except Exception as e:
        print("nothing written: the merged registry does not parse (%s). Merge by hand with `orch registry diff`, "
              "then `orch registry diff --accept`." % (str(e) or e.__class__.__name__), file=sys.stderr)
        return 1
    matcher = difflib.SequenceMatcher(None, ours, registry_body(new_text), autojunk=False)
    changed = sum(max(i2 - i1, j2 - j1) for tag, i1, i2, j1, j2 in matcher.get_opcodes() if tag != "equal")
    summary = "%d line%s changed besides the marker" % (changed, "" if changed == 1 else "s")
    backup = registry_backup_path(cur, old)
    if dry_run:
        print("\n".join(difflib.unified_diff(text.splitlines(), new_text.splitlines(), fromfile=str(cur),
                                             tofile="%s (merged)" % cur, lineterm="")))
        if conflicts:
            print("%s would be resolved with --prefer %s" % (counted, prefer))
        if pins:
            print(registry_pins_text(pins))
        print("dry run, nothing written. It would write %s (%s), the backup %s and the base %s"
              % (cur, summary, backup, cur.parent / REGISTRY_BASE_NAME))
        return 0
    with open(str(backup), "xb") as f:
        f.write(raw)
    registry_save(cur, merged)
    print("updated: %s (built-in %s → %s)" % (cur, old, version))
    print("backup: %s" % backup)
    print(summary)
    if conflicts:
        print("%s resolved with --prefer %s" % (counted, prefer))
    if pins:
        print(registry_pins_text(pins))
    print("check it: orch registry show")
    return 0


def registry_update(a):
    cur = registry_path()
    if cur == REGISTRY_BUILTIN:
        print("No personal or project copy: the built-in registry is in effect.")
        return 0
    if a.dry_run:
        return registry_update_copy(cur, True, a.prefer)
    with state_lock(cur.parent / ".state.lock"):
        return registry_update_copy(cur, False, a.prefer)


def registry_diff(a):
    if registry_path() == REGISTRY_BUILTIN:
        print("No personal or project copy: the built-in registry is in effect.")
        return 0
    import difflib
    cur = registry_path()
    builtin_text, digest = registry_builtin()
    if a.accept:
        with state_lock(cur.parent / ".state.lock"):
            body = registry_body(cur.read_text(encoding="utf-8"))
            registry_save(cur, "\n".join(body) + "\n" if body else "")
        print("accepted: %s now records %s sha256:%s" % (cur, plugin_version(), digest))
        return 0
    copy_text = cur.read_text(encoding="utf-8")
    lines = list(difflib.unified_diff(registry_body(builtin_text), registry_body(copy_text),
                                      fromfile=str(REGISTRY_BUILTIN), tofile=str(cur), lineterm=""))
    if lines:
        print("\n".join(lines))
    print("This copy overrides the whole built-in registry. Merge the built-in one's changes into it: orch registry "
          "update; or take over what you need by hand, then record it as current: orch registry diff --accept")
    return 0


class RegistryParseError(Exception):
    pass


REGISTRY_KEY_RE = re.compile(r"""^("[^"]*"|'[^']*'|[A-Za-z0-9_@][^:#]*?)\s*:(?:\s+(.*))?$""")
REGISTRY_SECTIONS = ("version", "policy", "operator", "difficulty", "providers", "routing")
REGISTRY_PROVIDER_FIELDS = ("lane", "billing", "quota_key", "efforts", "invoke", "invoke_when_not_lead", "notes",
                            "slots")
REGISTRY_SLOT_FIELDS = ("id", "model", "effort", "cost", "max_difficulty", "good_for", "agent")
REGISTRY_LEGEND = "slots: id  model  effort  c<cost> d<max_difficulty>  good_for  [agent=…]  [other fields as key=value]"
REGISTRY_FOOTER = ("A provider's notes: orch registry show <provider> · "
                   "the whole file: orch registry show --full")


def registry_strip_comment(s):
    """(text, comment) of one line: a ` #` outside quotes starts the comment. A quote opens only where a token
    begins, so the apostrophe of `operator's` is text."""
    quote = None
    for i, ch in enumerate(s):
        if quote:
            if ch == quote:
                quote = None
        elif ch in "'\"" and (i == 0 or s[i - 1] in " \t[,"):
            quote = ch
        elif ch == "#" and (i == 0 or s[i - 1] in " \t"):
            return s[:i].rstrip(), s[i + 1:].strip()
    return s.rstrip(), ""


def registry_scalar(s):
    s = s.strip()
    if len(s) >= 2 and s[0] == s[-1] and s[0] in "'\"":
        return s[1:-1]
    if re.match(r"^-?\d+$", s):
        return int(s)
    if s in ("true", "false"):
        return s == "true"
    return s


def registry_flow_items(s):
    """The items of a flow list's inside (`a, b, c`): split at commas outside quotes and brackets."""
    items, cur, depth, quote = [], "", 0, None
    for ch in s:
        if quote:
            cur += ch
            if ch == quote:
                quote = None
        elif ch in "'\"" and not cur.strip():
            quote = ch
            cur += ch
        elif ch in "[{":
            depth += 1
            cur += ch
        elif ch in "]}":
            depth -= 1
            cur += ch
        elif ch == "," and depth == 0:
            items.append(cur)
            cur = ""
        else:
            cur += ch
    items.append(cur)
    return [registry_scalar(x) for x in items if x.strip()]


def registry_parse(text):
    """(data, route_comments) for the subset of YAML the registry uses: maps nested by indentation, `- ` lists (of
    scalars or of maps), flow lists `[a, b]` that may span lines, folded scalars (`key: >`), plain and quoted
    scalars (digits become ints, true/false booleans) and comments. Unknown keys are kept. route_comments holds the
    trailing comment of each `routing` line, {route name: comment}. Raises RegistryParseError on anything else."""
    rows = []                                    # None for a blank line, else [indent, text, line number, comment-only]
    for n, raw in enumerate(text.lstrip("\ufeff").splitlines(), 1):
        body = raw.strip()
        if not body:
            rows.append(None)
            continue
        lead = raw[:len(raw) - len(raw.lstrip())]
        if "\t" in lead:
            raise RegistryParseError("line %d: a tab in the indentation" % n)
        rows.append([len(lead), body, n, body.startswith("#")])
    count, route_comments, pos = len(rows), {}, [0]

    def peek():
        while pos[0] < count and (rows[pos[0]] is None or rows[pos[0]][3]):
            pos[0] += 1
        return rows[pos[0]] if pos[0] < count else None

    def is_item(row):
        return row[1] == "-" or row[1].startswith("- ")

    def flow_list(first, lineno):
        buf = first
        while buf.count("[") > buf.count("]"):
            if pos[0] >= count:
                raise RegistryParseError("line %d: a list that is never closed" % lineno)
            row = rows[pos[0]]
            pos[0] += 1
            if row is not None and not row[3]:
                buf += " " + registry_strip_comment(row[1])[0]
        if not buf.endswith("]"):
            raise RegistryParseError("line %d: text after a closing bracket" % lineno)
        return registry_flow_items(buf[1:-1])

    def folded(indent, style):
        parts = []
        while pos[0] < count:
            row = rows[pos[0]]
            if row is None:
                parts.append("")
            elif row[0] <= indent:
                break
            else:
                parts.append(row[1])
            pos[0] += 1
        while parts and parts[-1] == "":
            parts.pop()
        if style == "|":
            return "\n".join(parts)
        paragraphs, cur = [], []
        for part in parts:
            if part:
                cur.append(part)
            elif cur:
                paragraphs.append(" ".join(cur))
                cur = []
        if cur:
            paragraphs.append(" ".join(cur))
        return "\n".join(paragraphs)

    def value(text, indent, lineno):
        if text.startswith("["):
            return flow_list(text, lineno)
        if re.match(r"^[>|][+-]?$", text):
            return folded(indent, text[0])
        return registry_scalar(text)

    def block(indent, path):
        return block_list(indent, path) if is_item(peek()) else block_map(indent, path)

    def block_map(indent, path):
        out = {}
        while True:
            row = peek()
            if row is None or row[0] < indent:
                return out
            if row[0] > indent:
                raise RegistryParseError("line %d: unexpected indentation" % row[2])
            if is_item(row):
                raise RegistryParseError("line %d: a list item where a key is expected" % row[2])
            text, comment = registry_strip_comment(row[1])
            m = REGISTRY_KEY_RE.match(text)
            if not m:
                raise RegistryParseError("line %d: not a `key: value` line" % row[2])
            key, rest = registry_scalar(m.group(1)), (m.group(2) or "").strip()
            pos[0] += 1
            if path == ("routing",) and comment:
                route_comments[key] = comment
            if rest:
                out[key] = value(rest, indent, row[2])
                continue
            nxt = peek()
            if nxt is not None and (nxt[0] > indent or (nxt[0] == indent and is_item(nxt))):
                out[key] = block(nxt[0], path + (key,))
            else:
                out[key] = None

    def block_list(indent, path):
        out = []
        while True:
            row = peek()
            if row is None or row[0] < indent:
                return out
            if row[0] > indent:
                raise RegistryParseError("line %d: unexpected indentation" % row[2])
            if not is_item(row):
                return out                       # the list ended: a sibling key follows
            rest = row[1][1:].lstrip()
            text = registry_strip_comment(rest)[0]
            if not rest:
                pos[0] += 1
                nxt = peek()
                out.append(block(nxt[0], path) if nxt is not None and nxt[0] > indent else None)
            elif REGISTRY_KEY_RE.match(text) and not text.startswith("["):
                row[0] += len(row[1]) - len(rest)         # the item's keys line up behind the dash
                row[1] = rest
                out.append(block_map(row[0], path))
            else:
                pos[0] += 1
                out.append(value(text, indent, row[2]))

    first = peek()
    if first is None:
        return {}, {}
    if is_item(first):
        raise RegistryParseError("line %d: a list at the top level" % first[2])
    data = block_map(first[0], ())
    leftover = peek()
    if leftover is not None:
        raise RegistryParseError("line %d: unexpected indentation" % leftover[2])
    return data, route_comments


def registry_text(v):
    """A parsed value as display text."""
    if isinstance(v, bool):
        return "true" if v else "false"
    if v is None:
        return ""
    if isinstance(v, list):
        return ", ".join(registry_text(x) for x in v)
    if isinstance(v, dict):
        return json.dumps(v, ensure_ascii=False)
    return str(v)


def registry_map(v):
    return v if isinstance(v, dict) else {}


def registry_settings(d):
    """A section's scalars (to go on one line) and one `key: value` line for each of its lists and maps."""
    d = registry_map(d)
    scalars = ["%s %s" % (k, registry_text(v)) for k, v in d.items() if not isinstance(v, (list, dict))]
    return scalars, ["%s: %s" % (k, registry_text(v)) for k, v in d.items() if isinstance(v, (list, dict))]


def registry_header(key, prov):
    parts = ["%s %s" % (f, registry_text(prov[f])) for f in ("lane", "billing", "quota_key", "efforts") if f in prov]
    parts += ["%s: %s" % (f, registry_text(prov[f])) for f in ("invoke", "invoke_when_not_lead") if f in prov]
    parts += ["%s=%s" % (k, registry_text(v)) for k, v in prov.items() if k not in REGISTRY_PROVIDER_FIELDS]
    return "%s: %s" % (key, " · ".join(parts))


def registry_model_cell(model, pv, effort=None):
    """A slot's model; a family as `sol→gpt-6.2-sol`, the version a run of the slot (its effort, lowered to the
    profile's max_effort as a run's) runs now. `pv`: the provider's entry of model_families_view."""
    fams = (pv or {}).get("families") if isinstance(pv, dict) else None
    if not model or not fams or split_variant(model)[0].lower() not in fams:
        return model
    if pv.get("profile") is not None:
        effort = profile_effort(pv["profile"], effort)
    info = resolve_model(pv["provider"], pv["label"], model, record=False, effort=effort, allow=pv.get("allow"),
                         entry=pv.get("entry") or {})
    return "%s→%s" % (model, info["model"])


def registry_families(view, key):
    v = (view or {}).get(str(key).lower())
    return v if isinstance(v, dict) else None


def registry_families_line(view):
    """The brief view's line on families: what `a→b` means and where each provider's versions come from; a provider
    whose profile is off or unreadable says so (its slots show the family alone)."""
    parts = []
    for provider, v in (view or {}).items():
        if v.get("profile_error"):
            parts.append("%s: PROFILE_ERROR %s, no list read" % (provider, v["profile_error"]))
            continue
        if v.get("off"):
            parts.append("%s: off here" % provider)
            continue
        if not v.get("families"):
            continue
        entry = v.get("entry") or {}
        read = parse_iso(entry.get("read_at")) if isinstance(entry.get("models"), list) and not model_lists_off() \
            else None
        parts.append("%s: %s" % (provider, "listed %s" % read.strftime("%Y-%m-%d") if read else "unchecked"))
    if not parts:
        return None
    return "model a→b: family a runs as its newest version b (%s) · orch registry models" % "; ".join(parts)


def registry_slot_lines(prov, families=None):
    rows = []
    for s in prov["slots"] if isinstance(prov.get("slots"), list) else []:
        if not isinstance(s, dict):
            continue
        cells = [registry_text(s.get("id")) or "?",
                 registry_model_cell(registry_text(s.get("model")), families, registry_text(s.get("effort"))) or "-",
                 registry_text(s.get("effort")) or "-",
                 "c%s d%s" % (registry_text(s.get("cost")) or "-", registry_text(s.get("max_difficulty")) or "-")]
        tail = [registry_text(s.get("good_for"))] if "good_for" in s else []
        if "agent" in s:
            tail.append("agent=%s" % registry_text(s["agent"]))
        tail += ["%s=%s" % (k, registry_text(v)) for k, v in s.items() if k not in REGISTRY_SLOT_FIELDS]
        rows.append((cells, tail))
    # one outlier (a long model name) must not widen a column for every line: it only overflows its own
    widths = [max([len(cells[i]) for cells, _ in rows if len(cells[i]) <= 24] or [0]) for i in range(4)]
    return ["  " + "  ".join(["  ".join(c.ljust(w) for c, w in zip(cells, widths)).rstrip()] + tail)
            for cells, tail in rows]


def registry_route_lines(routing, comments, provider=None):
    """`  name: slot, slot  # comment`; with a provider, only the routes that name one of its slots."""
    names = []
    for name, slots in routing.items():
        items = [registry_text(x) for x in slots] if isinstance(slots, list) else [registry_text(slots)]
        if provider is None or any(x.startswith(provider + "/") for x in items):
            names.append((str(name), ", ".join(items), comments.get(name)))
    return ["  %s: %s%s" % (n, s, "  # " + c if c else "") for n, s, c in names]


def registry_kind(path):
    if path == REGISTRY_BUILTIN:
        return "built-in registry"
    return "personal copy" if path == ORCH_HOME / "providers.yaml" else "project copy"


def registry_brief(data, comments, path, view=None):
    """The registry as the orchestrator reads it: settings, slots and routes; a provider's notes stay out."""
    out = ["Registry in effect: %s (%s)" % (registry_kind(path), path)]
    note = registry_stale_note()
    if note:
        out[0] += " · " + note
    for name in ("policy", "operator"):
        scalars, others = registry_settings(data.get(name))
        out += (["%s: %s" % (name, " · ".join(scalars))] if scalars else []) + others
    levels = registry_map(data.get("difficulty"))
    if levels:
        out.append("difficulty: " + " · ".join("%s %s" % (k, re.split(r"\s[—–]", registry_text(v), maxsplit=1)[0].strip())
                                                 for k, v in levels.items()))
    out.append(REGISTRY_LEGEND)
    families = registry_families_line(view)
    if families:
        out.append(families)
    for key, prov in data["providers"].items():
        prov = registry_map(prov)
        out += [registry_header(key, prov)] + registry_slot_lines(prov, registry_families(view, key))
    routing = registry_map(data.get("routing"))
    if routing:
        out += ["routing (order = preference):"] + registry_route_lines(routing, comments)
    extra = [str(k) for k in data if k not in REGISTRY_SECTIONS]
    if extra:
        out.append("other sections: " + ", ".join(extra))
    return "\n".join(out + [REGISTRY_FOOTER]) + "\n"


def registry_provider_view(data, comments, key, view=None):
    """One provider in full: its header, notes as one paragraph, slots and the routes that name them."""
    import textwrap
    prov = registry_map(data["providers"][key])
    out = [registry_header(key, prov)]
    notes = registry_text(prov.get("notes")).strip()
    if notes:
        out.append("notes:")
        out += [textwrap.fill(p, width=110, initial_indent="  ", subsequent_indent="  ")
                for p in notes.split("\n") if p.strip()]
    out += [REGISTRY_LEGEND] + ([registry_families_line(view)] if registry_families_line(view) else []) \
        + registry_slot_lines(prov, registry_families(view, key))
    routes = registry_route_lines(registry_map(data.get("routing")), comments, key)
    if routes:
        out += ["routes naming %s slots:" % key] + routes
    return "\n".join(out) + "\n"


def registry_emit(raw):
    """The file's own bytes on every platform, except that an agent named under one of the plugin's old names is
    shown under the current one (current_agent)."""
    raw = LEGACY_AGENT_RE.sub(lambda m: m.group(1) + PLUGIN_NAME.encode() + b":", raw)
    sys.stdout.flush()
    try:
        sys.stdout.buffer.write(raw)
        sys.stdout.buffer.flush()
    except AttributeError:
        sys.stdout.write(raw.decode("utf-8", "replace"))


def registry_model_view(providers, only=None):
    """model_families_view for the providers whose slots name a family (only `only` when given): their lists are read
    first when a day old."""
    wanted = []
    for key, prov in providers.items():
        if only is not None and key != only:
            continue
        slots = registry_map(prov).get("slots")
        if any(isinstance(x, dict) and is_family(str(key), registry_text(x.get("model")))
               for x in (slots if isinstance(slots, list) else [])):
            wanted.append(str(key).lower())
    return model_families_view(wanted) if wanted else {}


def registry_json_models(providers, view):
    """--json: a slot naming a family gets `resolved_model`, the version a run of it (its effort) runs now."""
    for key, prov in providers.items():
        pv = registry_families(view, key)
        slots = registry_map(prov).get("slots") if pv else None
        for x in slots if isinstance(slots, list) else []:
            if not isinstance(x, dict):
                continue
            model = registry_text(x.get("model"))
            cell = registry_model_cell(model, pv, registry_text(x.get("effort")))
            if cell != model:
                x["resolved_model"] = cell.split("→", 1)[1]


def registry_show(a):
    path = registry_path()
    try:
        raw = path.read_bytes()
    except OSError as e:
        print("cannot read %s: %s" % (path, e), file=sys.stderr)
        return 1
    if a.full:
        registry_emit(raw)
        return 0
    wanted = (a.provider or "").lower()
    try:
        data, comments = registry_parse(raw.decode("utf-8"))
        registry_current_agents(data)
        providers = data.get("providers")
        if not isinstance(providers, dict) or not providers:
            raise RegistryParseError("no providers")
        known = {str(k).lower(): k for k in providers}
        if wanted and wanted not in known:
            print("unknown provider %r: the registry has %s" % (a.provider, ", ".join(map(str, providers))),
                  file=sys.stderr)
            return 2
        view = quietly(registry_model_view, providers, known[wanted] if wanted else None)
        if a.json:
            body = {known[wanted]: providers[known[wanted]]} if wanted else dict(data, routing_comments=comments)
            registry_json_models(body.get("providers", body), view)
            text = json.dumps(body, indent=2, ensure_ascii=False) + "\n"
        elif wanted:
            text = registry_provider_view(data, comments, known[wanted], view)
        else:
            text = registry_brief(data, comments, path, view)
    except Exception as e:
        reason = str(e) or e.__class__.__name__
        if a.json:
            print("could not read %s as a registry (%s)" % (path, reason), file=sys.stderr)
            return 1
        print("could not read %s as a registry (%s): showing the file as is" % (path, reason))
        registry_emit(raw)
        return 0
    sys.stdout.write(text)
    return 0


def cmd_registry(a):
    if a.action != "show" and (getattr(a, "provider", None) or getattr(a, "full", False) or getattr(a, "json", False)):
        print("a provider, --full and --json belong to `orch registry show`", file=sys.stderr)
        return 2
    dry_run, prefer = getattr(a, "dry_run", False), getattr(a, "prefer", None)
    if a.action != "update" and (dry_run or prefer):
        print("--dry-run and --prefer belong to `orch registry update`", file=sys.stderr)
        return 2
    if a.action == "update" and (a.project or a.force or a.accept):
        print("`orch registry update` works on the copy in effect: it takes only --dry-run and --prefer",
              file=sys.stderr)
        return 2
    if a.action != "models" and getattr(a, "refresh", False):
        print("--refresh belongs to `orch registry models`", file=sys.stderr)
        return 2
    if a.action == "models":
        if a.project or a.force or a.accept:
            print("`orch registry models` takes only --refresh", file=sys.stderr)
            return 2
        return cmd_registry_models(a)
    if a.action == "path":
        print(registry_path())
    elif a.action == "show":
        if a.full and (a.provider or a.json):
            print("--full prints the whole file: it takes neither a provider nor --json", file=sys.stderr)
            return 2
        return registry_show(a)
    elif a.action == "init":
        dest = (project_dir() / state_dir_name() / "providers.yaml") if a.project else (ORCH_HOME / "providers.yaml")
        if dest.exists() and not a.force:
            print("already exists: %s" % dest)
            return 0
        if a.project:
            state_dir(create=True)
        dest.parent.mkdir(parents=True, exist_ok=True)
        registry_save(dest, registry_builtin()[0])
        print("created: %s (edit it; it overrides the built-in registry)" % dest)
    elif a.action == "diff":
        return registry_diff(a)
    elif a.action == "update":
        return registry_update(a)
    return 0


