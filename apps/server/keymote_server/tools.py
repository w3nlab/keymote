"""Restricted subprocess adapters. CLI input is data on stdin, never shell source."""

import asyncio
import json
import os
import signal
from contextlib import suppress
from pathlib import Path
from uuid import UUID


class ToolFailure(Exception):
    """Only the stable failure code is suitable for a task response."""


async def command(argv, cwd, stdin="", *, limit=1_000_000, home=None):
    # Do not give external commands the gateway, service, or deployment secrets.
    env = {
        "PATH": os.environ["PATH"],
        "LANG": "en_US.UTF-8",
        "GIT_TERMINAL_PROMPT": "0",
        "GIT_CONFIG_NOSYSTEM": "1",
        "GIT_CONFIG_GLOBAL": os.devnull,
    }
    if home:
        env["HOME"] = str(home)
    proc = await asyncio.create_subprocess_exec(
        *argv,
        cwd=cwd,
        env=env,
        stdin=asyncio.subprocess.PIPE,
        stdout=asyncio.subprocess.PIPE,
        stderr=asyncio.subprocess.DEVNULL,
        start_new_session=True,
    )

    async def write():
        with suppress(BrokenPipeError, ConnectionResetError):
            proc.stdin.write(stdin.encode())
            await proc.stdin.drain()
            proc.stdin.close()

    writer = asyncio.create_task(write())
    try:
        output = bytearray()
        while chunk := await proc.stdout.read(65536):
            output.extend(chunk)
            if len(output) > limit:
                raise ToolFailure("OUTPUT_LIMIT")
        await writer
        return await proc.wait(), bytes(output)
    except BaseException:
        # The leader can already have exited, leaving children holding the pipe.
        with suppress(ProcessLookupError):
            os.killpg(proc.pid, signal.SIGKILL)
        await proc.communicate()
        raise
    finally:
        writer.cancel()
        with suppress(asyncio.CancelledError):
            await writer


async def run(argv, cwd, stdin="", *, home=None):
    status, output = await command(argv, cwd, stdin, home=home)
    if status != 0:
        raise ToolFailure("COMMAND_FAILED")
    return output.decode()


async def git(cwd, *args):
    return (
        await run(
            [
                "git",
                "-c",
                "core.hooksPath=/dev/null",
                "-c",
                "commit.gpgSign=false",
                "-c",
                "user.name=Keymote",
                "-c",
                "user.email=team@keymote.invalid",
                *args,
            ],
            cwd,
        )
    ).rstrip("\n")


def cli_command(tool, session=None):
    if session:
        UUID(session)
    if tool == "codex":
        args = ["codex", "exec", "--sandbox", "read-only", "--json"]
        if session:
            args.extend(["resume", session])
        else:
            # This flag is for the creation of a local thread only.
            args.append("--no-subagents")
        return [*args, "-"]
    if tool == "claude":
        args = [
            "claude",
            "-p",
            "--output-format",
            "json",
            "--tools",
            "",
            "--strict-mcp-config",
            "--disable-slash-commands",
            "--permission-mode",
            "dontAsk",
            "--setting-sources",
            "user",
        ]
        if session:
            args.extend(["--resume", session])
        return args
    raise ToolFailure("UNKNOWN_TOOL")


def parse_cli(tool, output, previous=None):
    session = answer = None
    if tool == "codex":
        complete = False
        for line in output.splitlines():
            obj = json.loads(line)
            match obj.get("type"):
                case "thread.started":
                    session = obj["thread_id"]
                case "item.completed" if obj["item"].get("type") == "agent_message":
                    answer = obj["item"]["text"]
                case "turn.failed" | "error":
                    raise ToolFailure("CLI_FAILED")
                case "turn.completed":
                    complete = True
        if not complete:
            raise ToolFailure("CLI_INCOMPLETE")
    elif tool == "claude":
        obj = json.loads(output)
        if obj.get("is_error") or obj.get("subtype") != "success":
            raise ToolFailure("CLI_FAILED")
        session, answer = obj.get("session_id"), obj.get("result")
    if not session or not answer or (previous and session != previous):
        raise ToolFailure("SESSION_MISMATCH")
    UUID(session)
    return session, answer


async def invoke(tool, workspace, prompt, session=None, *, record):
    status, data = await command(cli_command(tool, session), workspace, prompt, home=Path.home())
    record["exitCode"] = status
    try:
        output = data.decode()
        events = (
            [json.loads(line) for line in output.splitlines()]
            if tool == "codex"
            else [json.loads(output)]
        )
        for event in events:
            sid = event.get("thread_id") if tool == "codex" else event.get("session_id")
            if sid:
                record["sessionId"] = str(UUID(sid))
            usage = event.get("usage")
            if isinstance(usage, dict):
                record["tokens"] = {
                    k: usage[k]
                    for k in ("input_tokens", "output_tokens")
                    if type(usage.get(k)) is int and usage[k] >= 0
                }
        if status != 0:
            raise ToolFailure("CLI_FAILED")
        return parse_cli(tool, output, session)
    except (KeyError, ValueError, TypeError, AttributeError) as exc:
        raise ToolFailure("CLI_FAILED" if status else "CLI_INVALID_RESPONSE") from exc
