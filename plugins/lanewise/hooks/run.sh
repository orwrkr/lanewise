#!/bin/sh
# Hook launcher: finds Python >= 3.8 and runs `orch hook <event>`.
# No Python → silent exit 0: a hook must never break a Claude Code session.
# Inside a Lanewise worker (ORCH_WORKER set) hooks are a no-op: events belong to the orchestrator.
# The one exception is `private-guard` (the PreToolUse guard of private paths, see `orch private`; its hook timeout in
# hooks.json is 60 s): it also guards a Claude Code that runs inside a worker, it exits at once when the home folder
# can be searched and neither $ORCH_HOME/private_paths.json nor $ORCH_HOME/lead (a local lead's folder, private without
# a list) is there (most sessions have no private paths, and no Python starts; a folder that cannot be searched is not
# "no list"), and, unlike every other hook, it fails closed: with the list present and no Python 3.8+ it prints a
# denial instead of staying silent. With the lead's folder and no list, the reading tools' entry (`private-guard quick`:
# Read, NotebookRead, LSP, whose inputs are small) reads the call with shell builtins only and lets one whose input
# says neither `lead` (in any case) nor `/proc/` pass without Python: such a call can reach the folder only through a
# link or alias of it made outside the guard (orch guide local). Everything else goes to Python with what was read; the
# other tools' entry (Edit, Write, … whose inputs can be large, a shell read of them slow) goes to Python unread.
# The interpreter that passed the check is cached in $ORCH_HOME/.hook-python-<platform> (one line, sys.executable;
# per platform, since WSL and Git Bash may share ORCH_HOME), so the usual run starts a single process: in Git Bash
# `python3` is often the Microsoft Store alias, whose redirect costs ~0.2 s, and every process start is slow. The
# cached path is used only when it is an absolute path to a file named python* or py*; anything else is rediscovered.
if [ "${1:-}" != private-guard ]; then
  [ -n "${ORCH_WORKER:-}" ] && exit 0
fi
case "$0" in    # hooks.json passes ".../hooks/run.sh": no `dirname` process then; a Windows-only path still gets one
  */*) HERE="${0%/*}" ;;
  *) HERE="$(dirname "$0")" ;;
esac
ORCH="$HERE/../bin/orch"
# The personal folder, found exactly as orch finds it (00-header.py): ORCH_HOME; else under Python's home folder, which
# on Windows is USERPROFILE, not Git Bash's HOME (the two can differ, and a guard that looked in the wrong place would
# take the fast exit while orch enforces a list).
BASE="$HOME"
case "${OSTYPE:-}" in
  msys* | cygwin*) WINBASE=1 ;;
  *) WINBASE="" ;;
esac
if [ -z "${ORCH_HOME:-}" ] && [ -n "${USERPROFILE:-}" ]; then
  if [ -n "$WINBASE" ]; then
    BASE="$USERPROFILE"    # Git Bash and Cygwin take the Windows form as it is: no cygpath process on every hook
  elif command -v cygpath >/dev/null 2>&1; then
    B="$(cygpath -u "$USERPROFILE" 2>/dev/null)" && [ -n "$B" ] && BASE="$B"
  fi
fi
if [ -n "${ORCH_HOME:-}" ]; then
  HOME_DIR="$ORCH_HOME"
elif [ -d "$BASE/.lanewise" ]; then
  HOME_DIR="$BASE/.lanewise"
elif [ -d "$BASE/.partitura" ]; then
  HOME_DIR="$BASE/.partitura"
elif [ -d "$BASE/.orchestra" ]; then
  HOME_DIR="$BASE/.orchestra"
else
  HOME_DIR="$BASE/.lanewise"
fi
GUARD_PIPED=""      # the guard's input, read below, is in GUARD_IN and no longer on stdin
GUARD_IN=""
LIST_THERE=""
QUICK=""
if [ "${1:-}" = private-guard ]; then
  [ "${2:-}" = quick ] && QUICK=1
  set -- private-guard
  # `-e` is false for "no such file" and for "cannot look": the fast exit needs a folder that can be searched, or
  # nothing at all where it would be (a file or a broken link there goes on to the guard, which denies)
  if [ ! -e "$HOME_DIR" ] && [ ! -L "$HOME_DIR" ]; then exit 0; fi
  if [ -e "$HOME_DIR/private_paths.json" ] || [ -L "$HOME_DIR/private_paths.json" ]; then LIST_THERE=1; fi
  # no list, and no local lead's folder (orch launch local), which is private without a list in every session but its
  # own private ones
  if [ -d "$HOME_DIR" ] && [ -x "$HOME_DIR" ] && [ -z "$LIST_THERE" ]; then
    # a private session (both marks, as orch's private_lead() reads them) is not kept from its own folder
    if [ ! -e "$HOME_DIR/lead" ] || { [ "${ORCH_LEAD_PRIVATE:-}" = 1 ] && [ -n "${ORCH_LEAD:-}" ]; }; then exit 0; fi
    # only the lead's folder: a reading tool whose input does not name it passes here, with no process started
    if [ -n "$QUICK" ]; then
      NL='
'
      [ -t 0 ] || while IFS= read -r LINE || [ -n "$LINE" ]; do GUARD_IN="$GUARD_IN$LINE$NL"; LINE=""; done
      GUARD_PIPED=1
      case "$GUARD_IN" in
        *[Ll][Ee][Aa][Dd]* | */proc/*) ;;
        *'"tool_name":"Read"'* | *'"tool_name":"NotebookRead"'* | *'"tool_name":"LSP"'*) exit 0 ;;
      esac
    fi
  fi
fi
guard_exec() {      # the guard on the interpreter $1, given the input read above
  exec "$1" "$ORCH" hook private-guard <<EOF
$GUARD_IN
EOF
}
CACHE="$HOME_DIR/.hook-python-${OSTYPE:-posix}"
if [ -f "$CACHE" ]; then
  CACHED=""
  IFS= read -r CACHED < "$CACHE" 2>/dev/null
  case "$CACHED" in
    /* | ?:/*)
      case "${CACHED##*/}" in
        [Pp]ython* | [Pp]y*)
          if [ -f "$CACHED" ] && [ -x "$CACHED" ]; then
            [ -n "$GUARD_PIPED" ] && guard_exec "$CACHED"
            exec "$CACHED" "$ORCH" hook "$@"
          fi ;;
      esac ;;
  esac
fi
# Real interpreters first: an alias under .../WindowsApps/ is taken only when nothing else passes.
PY=""
for KIND in real alias; do
  for p in python3 python py; do
    CMD="$(command -v "$p" 2>/dev/null)" || continue
    case "$CMD" in
      *WindowsApps*) [ "$KIND" = real ] && continue ;;
      *) [ "$KIND" = alias ] && continue ;;
    esac
    EXE="$("$p" -c 'import sys; print(sys.executable.replace("\\", "/")) if sys.version_info >= (3, 8) else sys.exit(1)' 2>/dev/null)" || continue
    if [ -n "$EXE" ]; then PY="$EXE"; break 2; fi
  done
done
if [ -z "$PY" ]; then
  if [ "${1:-}" = private-guard ]; then
    if [ -n "$LIST_THERE" ] || [ ! -x "$HOME_DIR" ]; then
      printf '%s\n' '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"Lanewise private paths: no Python 3.8+ was found, so the private path list cannot be checked."}}'
    else
      printf '%s\n' '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"Lanewise private paths: no Python 3.8+ was found, so this call cannot be checked against the local lead'"'"'s folder (~/.lanewise/lead, private outside its own sessions: orch launch local)."}}'
    fi
  fi
  exit 0
fi
mkdir -p "$HOME_DIR" 2>/dev/null
TMP="$CACHE.$$"
if printf '%s\n' "$PY" > "$TMP" 2>/dev/null; then
  mv -f "$TMP" "$CACHE" 2>/dev/null || rm -f "$TMP" 2>/dev/null
fi
[ -n "$GUARD_PIPED" ] && guard_exec "$PY"
exec "$PY" "$ORCH" hook "$@"
