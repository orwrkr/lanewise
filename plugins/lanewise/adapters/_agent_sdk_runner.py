#!/usr/bin/env python3
# Lanewise: the Agent SDK half of the claude-sdk adapter (adapters/claude-sdk). Not an adapter itself: orch ignores
# adapter names that start with "_".
#
# The one file of the plugin outside the rule "standard library only, Python 3.8": it runs in the agent-sdk virtual
# environment (`orch agent-sdk install`: Python 3.10+ with the package claude-agent-sdk), never in orch's own
# interpreter. The adapter decides everything (tools, permissions, role and project rules, model, effort) and writes
# it to a spec file; this file only drives the SDK's query() and prints every message as one line of
# `claude -p --output-format stream-json`, the stream the adapter already reads from headless Claude Code.
#
# Usage: python _agent_sdk_runner.py SPEC.json < PROMPT
# Exit: 0 once a result line was printed · 3 the SDK cannot be imported · 1 any other failure (message on stderr).
import asyncio
import json
import sys
from pathlib import Path

EXIT_NO_SDK = 3


def block_event(block, sdk):
    """An SDK content block → its stream-json shape; None for blocks the adapter does not read (thinking, …)."""
    if isinstance(block, sdk.TextBlock):
        return {"type": "text", "text": block.text}
    if isinstance(block, sdk.ToolUseBlock):
        return {"type": "tool_use", "id": block.id, "name": block.name, "input": block.input}
    if isinstance(block, sdk.ToolResultBlock):
        return {"type": "tool_result", "tool_use_id": block.tool_use_id, "content": block.content,
                "is_error": block.is_error}
    return None


def blocks(content, sdk):
    if isinstance(content, str):
        return [{"type": "text", "text": content}]
    return [e for e in (block_event(b, sdk) for b in content or []) if e is not None]


def to_event(msg, sdk, errors):
    """An SDK message → one stream-json event (assistant, user or result), or None for the rest. `errors` collects
    the error codes of assistant messages (billing_error, rate_limit, …): the result carries them as
    `assistant_errors`, so the adapter can tell that the key's credits ran out."""
    if isinstance(msg, sdk.AssistantMessage):
        if msg.error:
            errors.append(str(msg.error))
        return {"type": "assistant", "error": msg.error,
                "message": {"id": msg.message_id, "model": msg.model, "usage": msg.usage,
                            "content": blocks(msg.content, sdk)}}
    if isinstance(msg, sdk.UserMessage):
        return {"type": "user", "message": {"content": blocks(msg.content, sdk)}}
    if isinstance(msg, sdk.ResultMessage):
        return {"type": "result", "subtype": msg.subtype, "is_error": msg.is_error, "result": msg.result,
                "num_turns": msg.num_turns, "duration_ms": msg.duration_ms, "total_cost_usd": msg.total_cost_usd,
                "usage": msg.usage, "modelUsage": msg.model_usage, "permission_denials": msg.permission_denials,
                "api_error_status": msg.api_error_status, "errors": msg.errors, "assistant_errors": list(errors)}
    return None


# The longest JSON message the SDK accepts from the CLI. Its default, 1 MiB, fails a run whose agent reads an image of
# about 750 KB (base64 adds a third); a PDF the Read tool accepts (32 MB) fits in this. Memory is taken only as needed.
MAX_MESSAGE_BYTES = 64 * 1024 * 1024


def options(spec, sdk):
    """ClaudeAgentOptions from the adapter's spec: no settings, no MCP servers, the adapter's tools and rules. The role
    and project rules go to the CLI as a file (`--append-system-prompt-file`), not as text in the preset's `append`:
    the SDK would put that text on the command line, which Windows limits to 32,767 characters."""
    extra_args = dict(spec.get("extra_args") or {})
    if spec.get("system_file"):
        extra_args["append-system-prompt-file"] = str(spec["system_file"])
    return sdk.ClaudeAgentOptions(
        cwd=spec["cwd"], model=spec["model"], effort=spec.get("effort") or None,
        tools=list(spec["tools"]), allowed_tools=list(spec["allowed"]), disallowed_tools=list(spec["disallowed"]),
        permission_mode="dontAsk", setting_sources=[], strict_mcp_config=True,
        system_prompt={"type": "preset", "preset": "claude_code"},
        extra_args=extra_args, client_app=spec.get("client_app") or None, max_buffer_size=MAX_MESSAGE_BYTES)


async def drive(spec, prompt, sdk):
    errors, got = [], False
    async for msg in sdk.query(prompt=prompt, options=options(spec, sdk)):
        event = to_event(msg, sdk, errors)
        if event is None:
            continue
        print(json.dumps(event, ensure_ascii=False, default=str), flush=True)
        got = got or event["type"] == "result"
    return 0 if got else 1


def main(argv):
    for stream in (sys.stdout, sys.stderr):        # the adapter reads UTF-8; Windows pipes default to the ANSI page
        stream.reconfigure(encoding="utf-8", errors="replace")
    if len(argv) != 2:
        print("usage: _agent_sdk_runner.py SPEC.json < PROMPT", file=sys.stderr)
        return 1
    try:
        import claude_agent_sdk as sdk
    except ImportError as ex:
        print("[claude-sdk] the claude-agent-sdk package is not importable here (%s): orch agent-sdk install" % ex,
              file=sys.stderr)
        return EXIT_NO_SDK
    spec = json.loads(Path(argv[1]).read_text(encoding="utf-8"))
    prompt = sys.stdin.buffer.read().decode("utf-8", "replace")
    try:
        return asyncio.run(drive(spec, prompt, sdk))
    except Exception as ex:                          # the SDK's own errors (CLI not found, process failed, …)
        print("[claude-sdk] the Agent SDK failed: %s: %s" % (type(ex).__name__, ex), file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv))
