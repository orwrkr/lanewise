---
description: Open a new terminal window where DeepSeek, or privately a model on this machine, leads Claude Code in this project
argument-hint: "[local | no claude | pro | <profile> | --resume …]"
---
The operator wants a session led by another model in a window of its own: "$ARGUMENTS"

1. Run `orch launch deepseek --window` from the project. Add options only for what the operator asked:
   "no claude" → `--no-claude`; a model → `--model deepseek-v4-pro`; a named profile → `--profile <name>`;
   another executor's account → `--use codex=alt`; arguments for Claude Code → after `--` (`-- --resume`).
   Without `--profile` the key is the one this project resolves to (`orch profile show deepseek`).
   "local" or "private" → `orch launch local --window` instead (a model on this machine, from the project's `local`
   profile; `--model small|medium|ollama:<id>|lmstudio:<id>` only if the operator named one).
2. Say which profile and model lead there (the `Lead:` line) and that this session goes on unchanged: the two do not
   share a conversation. If work is to move over, offer to write the state to a file the new session can read.
3. Refused (`PROFILE_OFF`, a spend limit, an exhausted balance, no terminal, a local model without the context a lead
   needs) → give the reason and the way out from the output. Never add `--profile` or `--force` on your own.

The window belongs to the operator: do not wait for it, close it or open a second one. Details: `orch guide lead`.
