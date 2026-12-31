#!/usr/bin/env python3
"""The form of dev/promises.md and dev/assumptions.md, and how long ago each assumption was checked.

    check_assumptions.py [--root DIR] [--today YYYY-MM-DD]

Exit 0 when both files are in order, 1 when they are not (each problem on a line), 2 on a usage error or an unreadable
file. An assumption nobody has compared with its source for WARN_DAYS gets a warning line; it never fails, since a test
run must not start failing on a date. Assumptions whose failure nothing notices are counted, so that they stay in view.
"""
import argparse
import datetime as dt
import re
import sys
from pathlib import Path

MAX_PROMISES = 12
WARN_DAYS = 60
FIELDS = ("We assume", "Noticed by", "The user sees", "Where", "Checked")
CHECKED = re.compile(r"^(\d{4}-\d{2}-\d{2}), (live|code)$")


def entries(text):
    """[(title, {field: value})] of the register: a `### ` heading and its `- **Field**: value` lines."""
    out = []
    current = field = None
    for line in text.splitlines():
        if line.startswith("#"):
            current = field = None              # any heading ends the entry before it
            if line.startswith("### "):
                current = {}
                out.append((line[4:].strip(), current))
            continue
        if current is None:
            continue
        m = re.match(r"^- \*\*([^*]+)\*\*:\s*(.*)$", line)
        if m:
            field = m.group(1)
            current[field] = m.group(2).strip()
        elif field and line.startswith("  "):
            current[field] = (current[field] + " " + line.strip()).strip()
        else:
            field = None
    return out


def source_exists(plugin, name):
    return any((base / name).is_file() for base in (plugin, plugin / "lib" / "orch_core"))


def check_register(text, plugin, today):
    """(problems, warnings, number of entries, entries nothing notices)"""
    problems, warnings, unnoticed = [], [], 0
    found = entries(text)
    if not found:
        problems.append("dev/assumptions.md has no entry (### title)")
    for title, fields in found:
        missing = [f for f in FIELDS if not fields.get(f)]
        if missing:
            problems.append("%s: no %s" % (title, ", ".join(missing)))
        if re.search(r"\bnothing\b", fields.get("Noticed by", ""), re.I):
            unnoticed += 1
        names = re.findall(r"`([^`]+)`", fields.get("Where", ""))
        if fields.get("Where") and not names:
            problems.append("%s: Where names no file" % title)
        for name in names:
            if not source_exists(plugin, name):
                problems.append("%s: Where names %s, which the plugin does not have" % (title, name))
        if not fields.get("Checked"):
            continue
        m = CHECKED.match(fields["Checked"])
        try:
            day = dt.datetime.strptime(m.group(1), "%Y-%m-%d").date() if m else None
        except ValueError:
            day = None
        if day is None:
            problems.append("%s: Checked is not \"YYYY-MM-DD, live\" or \"YYYY-MM-DD, code\"" % title)
        elif (today - day).days > WARN_DAYS:
            warnings.append("%s: not compared with its source for %d days" % (title, (today - day).days))
    return problems, warnings, len(found), unnoticed


def check_promises(text):
    """(problems, number of promises): numbered 1, 2, 3 … and no more than MAX_PROMISES."""
    numbers = [int(n) for n in re.findall(r"^(\d+)\. ", text, re.M)]
    problems = []
    if not numbers:
        problems.append("dev/promises.md has no numbered promise")
    elif numbers != list(range(1, len(numbers) + 1)):
        problems.append("dev/promises.md: the promises are not numbered 1 to %d" % len(numbers))
    if len(numbers) > MAX_PROMISES:
        problems.append("dev/promises.md has %d promises, over the %d that can be held in mind: join or drop some"
                        % (len(numbers), MAX_PROMISES))
    return problems, len(numbers)


def main(argv=None):
    ap = argparse.ArgumentParser(description="Check dev/promises.md and dev/assumptions.md.")
    ap.add_argument("--root", default=str(Path(__file__).resolve().parent.parent))
    ap.add_argument("--today", help="the day to count from (for the tests)")
    a = ap.parse_args(argv)
    root = Path(a.root)
    try:
        today = dt.datetime.strptime(a.today, "%Y-%m-%d").date() if a.today else dt.date.today()
        promises = (root / "dev" / "promises.md").read_bytes().decode("utf-8")
        register = (root / "dev" / "assumptions.md").read_bytes().decode("utf-8")
    except (OSError, ValueError) as ex:
        print("check_assumptions: %s" % ex, file=sys.stderr)
        return 2
    problems, promised = check_promises(promises)
    more, warnings, count, unnoticed = check_register(register, root / "plugins" / "lanewise", today)
    problems += more
    for w in warnings:
        print("warning: " + w)
    for p in problems:
        print(p)
    if not problems:
        print("%d promises; %d assumptions, %d of them with a failure that nothing notices, %d not checked for %d days"
              % (promised, count, unnoticed, len(warnings), WARN_DAYS))
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
