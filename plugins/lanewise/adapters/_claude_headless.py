# Shared runner of Lanewise's headless Claude Code executors (adapters `claude`, `claude-sdk`, `deepseek` and the agent
# runs of `local`).
#
# Not an adapter itself: orch ignores adapter names that start with "_". The adapters import it from their own
# directory, so if you override one of them in the personal folder's adapters/ (~/.lanewise; ~/.partitura before
# 0.36.0 and ~/.orchestra before 0.35.0), copy this file next to it.
import json
import os
import re
import shlex
import shutil
import subprocess
import sys
from pathlib import Path

EFFORTS = ("low", "medium", "high", "xhigh", "max")
# Read-only git, as prefix rules. Claude Code itself refuses write-capable flags (`git log --output=…`, `git diff
# --no-index`, `git -c …`) and paths outside the working directories even under these prefix rules (checked with
# Claude Code 2.1.354 in dontAsk mode), so the rules allow only the reads.
GIT_READ = ["Bash(git status:*)", "Bash(git diff:*)", "Bash(git log:*)", "Bash(git show:*)", "Bash(git blame:*)"]
# Never let a worker read secret files; whatever it reads goes to its provider. A deny outranks an allow, so `.env.*`
# covers `.env.example` too: a tracked one stays readable with `git show HEAD:.env.example`. A project's own
# secrets.env is denied the same way. Claude Code applies Read rules to a Bash command that names the file
# (`cat .env`), but a search that walks the tree prints what it finds in ignored files, and it auto-approves such
# commands as read-only. So those are denied: the Grep tool does the same job and skips ignored and hidden files.
ENV_FILE_DENY = ["Read(**/.env)", "Read(**/.env.*)", "Read(**/secrets.env)",
               "Bash(grep *)", "Bash(egrep *)", "Bash(fgrep *)", "Bash(rg *)", "Bash(ag *)", "Bash(ack *)",
               "Bash(git grep *--no-index*)", "Bash(git grep *--untracked*)"]
EXIT_QUOTA = 75
KEEP_CLAUDE_VARS = ("CLAUDE_CODE_GIT_BASH_PATH",)
STATE_DIR_NAMES = (".lanewise", ".partitura", ".orchestra")     # the project's state folder, newest name first


def orch_home():
    """The personal folder, in the same order as orch itself (00-header.py): ORCH_HOME; else the first that exists
    of ~/.lanewise, ~/.partitura and ~/.orchestra; else ~/.lanewise."""
    v = os.environ.get("ORCH_HOME")
    if v:
        return Path(v)
    base = Path.home()
    for name in STATE_DIR_NAMES:
        if (base / name).is_dir():
            return base / name
    return base / ".lanewise"


def utf8_stdio():
    for stream in (sys.stdout, sys.stderr):     # the run log is UTF-8; Windows pipes/files default to the ANSI page
        stream.reconfigure(encoding="utf-8", errors="replace")


def one_line(text, n):
    text = " ".join(str(text).split())
    return text if len(text) <= n else text[:n] + "…"


def brief(tool_input):
    if not isinstance(tool_input, dict):
        return one_line(tool_input, 160)
    for k in ("command", "file_path", "pattern", "path", "url"):
        if tool_input.get(k):
            return one_line(tool_input[k], 160)
    return one_line(json.dumps(tool_input, ensure_ascii=False), 160)


def find_claude():
    """ORCH_CLAUDE_BIN, else `claude` on PATH, else where Claude Code's native installer puts it (~/.local/bin; on
    Windows claude.exe): a shell started without the user's own PATH entries (seen in Git Bash) still finds it."""
    found = os.environ.get("ORCH_CLAUDE_BIN") or shutil.which("claude")
    if found:
        return found
    for name in (("claude.exe", "claude") if os.name == "nt" else ("claude",)):
        path = Path.home() / ".local" / "bin" / name
        if path.is_file() and os.access(str(path), os.X_OK):
            return str(path)
    return None


def lead_vars():
    """Variables a non-Claude lead session (`orch launch`) set for itself: its API endpoint, token and models."""
    return {v for v in os.environ.get("ORCH_LEAD_ENV", "").split(",") if v}


def base_env(keep=(), drop_anthropic=False):
    """The adapter's environment without the orchestrating session: no CLAUDECODE / CLAUDE_* (a nested `claude` would
    attach to that session), no variables of a non-Claude lead, optionally no ANTHROPIC_* at all."""
    lead = lead_vars()
    return {k: v for k, v in os.environ.items()
            if not (k == "CLAUDECODE" or k in lead or (drop_anthropic and k.startswith("ANTHROPIC_"))
                    or (k.startswith("CLAUDE_") and k not in KEEP_CLAUDE_VARS and k not in keep))}


def system_prompt(run_dir, extra=""):
    """Executor role + project rules. --setting-sources user skips the project's CLAUDE.md, and Claude Code never
    reads AGENTS.md: orch hands both over in ORCH_CONTEXT_FILE (@imports already inlined). `extra` — adapter-specific
    text after the rules, such as a model's limitations."""
    parts = []
    for var in ("ORCH_ROLE_FILE", "ORCH_CONTEXT_FILE"):
        p = os.environ.get(var)
        if p and Path(p).is_file():
            parts.append(Path(p).read_text(encoding="utf-8"))
    if extra:
        parts.append(extra)
    out = run_dir / "system.md"
    out.write_text("\n\n---\n\n".join(parts), encoding="utf-8")
    return out


def is_rule(text):
    """Whether an --allow value is one permission rule: a tool's name, then nothing or `(…)`. An option (`--…`) or a
    second rule after a comma or a space is not: Claude Code splits its lists there."""
    if not re.match(r"[A-Za-z][\w*-]*(\(.*\))?$", text):
        return False
    depth = 0
    for char in text:
        if char in ", \t" and depth == 0:
            return False
        depth = max(0, depth + {"(": 1, ")": -1}.get(char, 0))
    return True


def allow_rules():
    """The rules of `orch run --allow`. They end up on Claude Code's command line, where a value that begins with "-"
    would be an option: anything that is not a rule ends the run (exit 2) before the worker starts."""
    rules = [r.strip() for r in os.environ.get("ORCH_ALLOW", "").splitlines() if r.strip()]
    for rule in rules:
        if not is_rule(rule):
            note = ("--allow %r is not a permission rule: give one rule per --allow, such as 'Bash(npm test:*)' or "
                    "WebSearch" % rule)
            print("[orch] refused: " + note, flush=True)
            if os.environ.get("ORCH_RUN_DIR"):          # a private run shows its note, not its log
                (Path(os.environ["ORCH_RUN_DIR"]) / "note.txt").write_text("refused: " + note + "\n", encoding="utf-8")
            raise SystemExit(2)
    return rules


def tool_policy():
    """analysis → Read/Grep/Glob + read-only git; write → plus Edit/Write inside ORCH_CWD; other commands only via
    `orch run --allow RULE`. An allowed `WebFetch(...)` rule also adds the WebFetch tool, and a rule exactly
    `WebSearch` adds the WebSearch tool (in either mode): without the tool the rule would allow nothing, and with no
    such rule the worker never reads a web page or searches the web."""
    allowed = GIT_READ + allow_rules()
    web = "".join("," + t for t in ("WebFetch", "WebSearch") if any(r.split("(", 1)[0] == t for r in allowed))
    if os.environ.get("ORCH_MODE") == "write":
        # `/**` in a CLI rule anchors at the primary working directory; `./**` follows the worker's `cd`, which would
        # silently shrink its write scope to wherever it last went.
        return "Read,Grep,Glob,Edit,Write,Bash" + web, ["Edit(/**)", "Write(/**)"] + allowed
    return "Read,Grep,Glob,Bash" + web, allowed


# the tools whose rules take a path: `/path` in a project's settings is relative to the project's root
PATH_RULE_TOOLS = ("Read", "Edit", "Write", "MultiEdit", "NotebookEdit", "NotebookRead", "Glob", "Grep", "LS")


def rule_path(path):
    """A path in Claude Code's permission rules: `//` and the absolute path, a Windows one in the POSIX form Claude Code
    matches against (`C:\\path\\to\\x` → `//c/path/to/x`)."""
    text = Path(path).as_posix()
    if re.match(r"^[A-Za-z]:/", text):
        text = "/" + text[0].lower() + text[2:]
    return "/" + text if text.startswith("/") else text


def anchored_rules(rule, roots):
    """A project's path rule with a `/path` anchor → the rule as it is, and made absolute at each of `roots`
    (`//<root>/path`): forwarded in a --settings file or on the command line, `/path` would be read from another
    folder, and the root by the path given and by its real one (a `subst` drive, a junction, a link) reaches the same
    files. Extra deny rules cannot loosen anything. A root's own glob characters (`*`, `?`, `[`) are matched as a
    pattern, as Claude Code reads the rule. `//`, `~/` and relative forms are kept as they are."""
    m = re.match(r"^\s*([A-Za-z]+)\((/(?!/).*)\)\s*$", rule, re.S)
    if not m or m.group(1) not in PATH_RULE_TOOLS:
        return [rule]
    return list(dict.fromkeys([rule] + ["%s(%s%s)" % (m.group(1), rule_path(root).rstrip("/"), m.group(2))
                                        for root in roots]))


def settings_deny(say, kinds=("Read", "Bash")):
    """The target project's permissions.deny rules of these tools (every one with `kinds=None`: a local lead's).
    `--setting-sources user` skips the project's settings, so orch forwards the deny rules the worker would otherwise
    lose, a `/path` one kept and made absolute at the folder by its path given and its real one (anchored_rules)."""
    deny = []
    given = Path(os.path.abspath(os.environ.get("ORCH_CWD") or "."))
    d = given.resolve()
    walk = [d]
    for _ in range(7):
        if (d / ".git").exists() or any((d / name).exists() for name in STATE_DIR_NAMES) or d.parent == d:
            break
        d = d.parent
        walk.append(d)
    for i, d in enumerate(walk):
        # the folder by the path given: the start, and its parents as far as they resolve to the same folders
        alias = given
        for _ in range(i):
            alias = alias.parent
        roots = [d] + ([alias] if alias != d and same_folder(alias, d) else [])
        for name in ("settings.json", "settings.local.json"):
            p = d / ".claude" / name
            try:
                data = json.loads(p.read_text(encoding="utf-8-sig"))
            except FileNotFoundError:
                continue
            except (OSError, ValueError):
                say("cannot read the deny rules from %s — the project's deny rules are not forwarded" % p)
                continue
            perms = data.get("permissions") if isinstance(data, dict) else None
            rules = perms.get("deny") if isinstance(perms, dict) else None
            if isinstance(rules, list):
                for rule in rules:
                    if isinstance(rule, str) and rule.strip() and (kinds is None or rule.split("(", 1)[0] in kinds):
                        deny += anchored_rules(rule, roots[::-1])
    return list(dict.fromkeys(deny))


def same_folder(a, b):
    """Do the two paths name one folder (through a link, a junction or a `subst` drive)?"""
    try:
        return os.path.samefile(str(a), str(b))
    except (OSError, ValueError):
        return False


def disallowed_tools(say):
    return ENV_FILE_DENY + settings_deny(say)


def command(claude, model, run_dir, isolation, extra_args, say, system_extra="", tools=None):
    """`claude -p` in stream-json with the executor's tools, role and project rules. `tools`: a narrower comma list than
    the mode's own (the caller checks that it adds nothing)."""
    mode_tools, allowed = tool_policy()
    tools = mode_tools if tools is None else tools
    cmd = [sys.executable, claude] if claude.endswith(".py") else [claude]
    cmd += ["-p", "--model", model, "--output-format", "stream-json", "--verbose", "--no-session-persistence",
            "--strict-mcp-config"] + list(isolation) + ["--permission-mode", "dontAsk", "--tools", tools,
                                                        "--append-system-prompt-file",
                                                        str(system_prompt(run_dir, system_extra))]
    effort = (os.environ.get("ORCH_EFFORT") or "").lower()
    if effort in EFFORTS:
        cmd += ["--effort", effort]
    elif effort:
        say("effort %r is not supported (%s) — keeping the default" % (effort, "|".join(EFFORTS)))
    disallowed = disallowed_tools(say)
    cmd += shlex.split(extra_args or "")
    cmd += ["--disallowedTools"] + disallowed + ["--allowedTools"] + allowed    # variadic options: allowed last
    say("model=%s mode=%s tools=%s allow=%s deny=%s" % (model, os.environ.get("ORCH_MODE"), tools,
                                                        " ".join(allowed), " ".join(disallowed)))
    return cmd


def sdk_spec(model, run_dir, say, system_extra=""):
    """The same executor as command() for the Agent SDK runner (adapters/_agent_sdk_runner.py): tools, permission
    rules, role and project rules as data, in place of `claude -p` arguments. The role and rules go as the path of
    the run's system.md (`system_file`), never as text: the SDK would put the text on the CLI's command line, and
    Windows limits that to 32,767 characters."""
    tools, allowed = tool_policy()
    effort = (os.environ.get("ORCH_EFFORT") or "").lower()
    if effort and effort not in EFFORTS:
        say("effort %r is not supported (%s) — keeping the default" % (effort, "|".join(EFFORTS)))
        effort = ""
    disallowed = disallowed_tools(say)
    say("model=%s mode=%s tools=%s allow=%s deny=%s" % (model, os.environ.get("ORCH_MODE"), tools,
                                                        " ".join(allowed), " ".join(disallowed)))
    return {"cwd": os.environ["ORCH_CWD"], "model": model, "effort": effort, "tools": tools.split(","),
            "allowed": allowed, "disallowed": disallowed,
            "system_file": str(system_prompt(run_dir, system_extra))}


def clean_live_usage(u, model):
    """A message's usage → the ledger shape: uncached input (incl. cache writes), cache reads, output, and the cache
    writes again on their own (a part of the input, never in addition to it)."""
    writes = int(u.get("cache_creation_input_tokens") or 0)
    return {"input_tokens": int(u.get("input_tokens") or 0) + writes,
            "cached_input_tokens": int(u.get("cache_read_input_tokens") or 0),
            "output_tokens": int(u.get("output_tokens") or 0), "cache_write_tokens": writes, "model": model}


LIVE_FIELDS = ("input_tokens", "cached_input_tokens", "output_tokens", "cache_write_tokens")
MODEL_FAMILIES = ("fable", "opus", "sonnet", "haiku")


def main_model(per_model, requested):
    """A run's main model among those it used (model id → token counts in the ledger shape): the one of the family that
    the requested model (alias or id) names; otherwise, or among several of that family, the one with the most tokens
    in total. Output tokens alone would let the background fast model win a short run."""
    wanted = str(requested or "").lower()
    named = [m for m in per_model if any(f in wanted and f in m.lower() for f in MODEL_FAMILIES)]
    return max(named or per_model, key=lambda m: sum(per_model[m].get(k, 0) for k in
                                                     ("input_tokens", "cached_input_tokens", "output_tokens")))


def write_live(run_dir, live, requested=None):
    """The running total of a run's token usage → usage_live.json (for orch's mid-run spend check). Per-model totals
    carry the same fields as the run's total, so orch prices cache reads and writes of each model."""
    total = dict.fromkeys(LIVE_FIELDS, 0)
    per_model = {}
    for u in live.values():
        t = per_model.setdefault(u["model"], dict.fromkeys(LIVE_FIELDS, 0))
        for k in LIVE_FIELDS:
            total[k] += u.get(k, 0)
            t[k] += u.get(k, 0)
    if per_model:
        total["model"] = main_model(per_model, requested)
        if len(per_model) > 1:
            total["models"] = per_model
    path = Path(run_dir) / "usage_live.json"
    tmp = path.with_name(path.name + ".tmp")
    try:
        tmp.write_text(json.dumps(total), encoding="utf-8")
        os.replace(tmp, path)                 # atomic: orch never reads a half-written total
    except OSError:
        pass


# The tool names a private run's log may show: a name comes from the model, so anything else could be content.
LOG_TOOL_NAMES = ("Bash", "Read", "Grep", "Glob", "Edit", "Write", "WebFetch", "WebSearch", "NotebookEdit")


def log_line(block, private):
    """The run log's line for one content block, or None. `private`: nothing the model read or wrote — a tool call shows
    its tool's name only, the model's text and a tool's error are left out."""
    kind = block.get("type")
    if kind == "tool_use":
        if private:
            name = block.get("name")
            return "→ %s" % (name if name in LOG_TOOL_NAMES else "(another tool)")
        return "→ %s %s" % (block.get("name"), brief(block.get("input")))
    if kind == "text" and block.get("text", "").strip():
        return None if private else "· " + one_line(block["text"], 300)
    if kind == "tool_result" and block.get("is_error"):
        return "  ✘ (a tool call failed)" if private else "  ✘ " + one_line(block.get("content"), 200)
    return None


def run(cmd, env, requested=None, private=False, stream=None, on_start=None, on_tool=None, on_usage=None):
    """Run the worker on ORCH_PROMPT_FILE; condense stream-json into the run log. → (result event or None, rc).
    `requested` is the model the run was started with (see main_model). `private`: see log_line; the worker's stderr
    then goes to stderr.txt of the run folder, and a line that is not an event is not printed. `stream`: a file that
    gets the raw output. `on_start(proc)` gets the worker's process, `on_tool(name)` every tool it calls, `on_usage(u)`
    the usage object of every assistant message (a message sent in parts comes more than once)."""
    run_dir = Path(os.environ["ORCH_RUN_DIR"])
    errors = open(str(run_dir / "stderr.txt"), "wb") if private else None
    raw_out = open(str(stream), "wb") if stream else None
    try:
        with open(os.environ["ORCH_PROMPT_FILE"], "rb") as prompt:
            proc = subprocess.Popen(cmd, cwd=os.environ["ORCH_CWD"], env=env, stdin=prompt, stdout=subprocess.PIPE,
                                    stderr=errors)
            if on_start:
                on_start(proc)
            result = follow(proc.stdout, run_dir, requested, private, raw_out, on_tool, on_usage)
            return result, proc.wait()
    finally:
        for f in (errors, raw_out):
            if f:
                f.close()


def follow(lines, run_dir, requested, private, raw_out, on_tool, on_usage=None):
    """The worker's stream-json: the log and the running token total. → the result event or None."""
    live = {}                      # message id → usage, so the running total never double-counts a resend
    result = None
    for raw in lines:
        if raw_out:
            raw_out.write(raw)
            raw_out.flush()
        line = raw.decode("utf-8", "replace").strip()
        if not line:
            continue
        try:
            ev = json.loads(line)
        except ValueError:
            if not private:
                print(line, flush=True)
            continue
        kind = ev.get("type")
        if kind == "assistant":
            msg = ev.get("message") or {}
            mid, model, u = msg.get("id"), msg.get("model"), msg.get("usage") or {}
            if on_usage and isinstance(u, dict) and u:
                on_usage(u)
            if mid and model and isinstance(u, dict) and not str(model).startswith("<"):
                live[mid] = clean_live_usage(u, model)
                write_live(run_dir, live, requested)
        content = (ev.get("message") or {}).get("content") if kind in ("assistant", "user") else None
        for block in content if isinstance(content, list) else []:
            if on_tool and block.get("type") == "tool_use":
                on_tool(block.get("name"))
            shown = log_line(block, private)
            if shown:
                print(shown, flush=True)
        if kind == "result":
            result = ev
    return result


def write_usage(run_dir, result, model):
    """Token usage of the run (result event of stream-json) → usage.json for the orch usage log."""
    u = result.get("usage") if isinstance(result.get("usage"), dict) else None
    if not u:
        return
    per_model = result.get("modelUsage") if isinstance(result.get("modelUsage"), dict) else {}
    per_model = {m: v for m, v in per_model.items() if isinstance(v, dict)}
    by_model = {}
    for m, v in per_model.items():
        mw = int(v.get("cacheCreationInputTokens") or 0)
        by_model[m] = {"input_tokens": int(v.get("inputTokens") or 0) + mw,
                       "cached_input_tokens": int(v.get("cacheReadInputTokens") or 0),
                       "output_tokens": int(v.get("outputTokens") or 0), "cache_write_tokens": mw}
    if by_model:                 # the model id the API reports (an alias such as "sonnet" resolves to it)
        model = main_model(by_model, model)
    writes = int(u.get("cache_creation_input_tokens") or 0)
    usage = {"input_tokens": int(u.get("input_tokens") or 0) + writes,
             "cached_input_tokens": int(u.get("cache_read_input_tokens") or 0),
             "output_tokens": int(u.get("output_tokens") or 0), "cache_write_tokens": writes, "model": model}
    if len(by_model) > 1:        # e.g. the fast model of background calls: same fields as the totals, per model
        usage["models"] = by_model
    (run_dir / "usage.json").write_text(json.dumps(usage), encoding="utf-8")


def write_output(result):
    """The worker's answer → ORCH_OUTPUT_FILE, with the actions its permissions refused listed at the end."""
    text = result.get("result") or ""
    denied = ["%s %s" % (d.get("tool_name"), brief(d.get("tool_input"))) for d in result.get("permission_denials") or []]
    if denied:
        text += "\n\n---\n[orch] denied by the executor's permissions (grant: orch run … --allow 'Bash(<command>:*)'):\n" + \
            "\n".join("- " + d for d in denied[:15])
    Path(os.environ["ORCH_OUTPUT_FILE"]).write_text(text, encoding="utf-8")
