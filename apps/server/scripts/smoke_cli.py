"""Exercise the installed CLI binaries with isolated homes and local model doubles.

The doubles only emit predefined text. Never use real accounts or a business repo.
"""

import asyncio
import json
import os
import secrets
import shlex
import shutil
import subprocess
import sys
import tempfile
from contextlib import contextmanager
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from threading import Thread
from unittest.mock import patch
from uuid import uuid4

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from keymote_server.tools import cli_command, git, parse_cli  # noqa: E402


def responses(answer, model):
    item = {
        "id": "msg_" + uuid4().hex,
        "type": "message",
        "status": "completed",
        "role": "assistant",
        "content": [{"type": "output_text", "text": answer, "annotations": []}],
    }
    resp = {"id": "resp_" + uuid4().hex, "object": "response", "model": model}
    yield "response.created", {"response": {**resp, "status": "in_progress", "output": []}}
    yield (
        "response.output_item.added",
        {"output_index": 0, "item": {**item, "status": "in_progress", "content": []}},
    )
    yield (
        "response.output_text.delta",
        {"item_id": item["id"], "output_index": 0, "content_index": 0, "delta": answer},
    )
    yield "response.output_item.done", {"output_index": 0, "item": item}
    yield (
        "response.completed",
        {
            "response": {
                **resp,
                "status": "completed",
                "output": [item],
                "usage": {"input_tokens": 9, "output_tokens": 4, "total_tokens": 13},
            }
        },
    )


def messages(answer, model):
    yield (
        "message_start",
        {
            "message": {
                "id": "msg_" + uuid4().hex,
                "type": "message",
                "role": "assistant",
                "model": model,
                "content": [],
                "stop_reason": None,
                "stop_sequence": None,
                "usage": {"input_tokens": 9, "output_tokens": 0},
            }
        },
    )
    yield "content_block_start", {"index": 0, "content_block": {"type": "text", "text": ""}}
    yield "content_block_delta", {"index": 0, "delta": {"type": "text_delta", "text": answer}}
    yield "content_block_stop", {"index": 0}
    yield (
        "message_delta",
        {
            "delta": {"stop_reason": "end_turn", "stop_sequence": None},
            "usage": {"output_tokens": 4},
        },
    )
    yield "message_stop", {}


class Fixture(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_POST(self):
        path = self.path.split("?")[0]
        if path not in ("/v1/messages", "/v1/responses"):
            self.send_error(404)
            return
        data = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        channel = "codex" if path == "/v1/responses" else "claude"
        history = json.dumps(data.get("input", data.get("messages")), ensure_ascii=False)
        answer = self.server.answer(channel, history)
        events = responses if channel == "codex" else messages
        body = b""
        for i, (name, payload) in enumerate(events(answer, data["model"])):
            event = {"type": name, **payload}
            if channel == "codex":
                event["sequence_number"] = i
            body += f"event: {name}\ndata: {json.dumps(event)}\n\n".encode()
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


@contextmanager
def loopback(answer):
    with ThreadingHTTPServer(("127.0.0.1", 0), Fixture) as server:
        server.answer = answer
        worker = Thread(target=server.serve_forever, daemon=True)
        worker.start()
        try:
            yield server.server_port
        finally:
            server.shutdown()
            worker.join()


def isolated_env(root, port):
    base = f"http://127.0.0.1:{port}"
    for name in ("home", "temp", "codex", "claude"):
        (root / name).mkdir(exist_ok=True)
    (root / "codex" / "config.toml").write_text(f"""
model = "gpt-5"
model_provider = "loopback"
check_for_update_on_startup = false
[analytics]
enabled = false
[model_providers.loopback]
name = "Keymote CLI replay"
base_url = "{base}/v1"
wire_api = "responses"
requires_openai_auth = false
request_max_retries = 0
stream_max_retries = 0
""")
    return {
        "HOME": str(root / "home"),
        "PATH": os.environ["PATH"],
        "TMPDIR": str(root / "temp"),
        "CODEX_HOME": str(root / "codex"),
        "CLAUDE_CONFIG_DIR": str(root / "claude"),
        "ANTHROPIC_BASE_URL": base,
        "ANTHROPIC_API_KEY": "local-fixture-only",
        "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC": "1",
        "DISABLE_AUTOUPDATER": "1",
        "HTTP_PROXY": "http://127.0.0.1:1",
        "HTTPS_PROXY": "http://127.0.0.1:1",
        "NO_PROXY": "127.0.0.1,localhost",
        "LANG": "en_US.UTF-8",
        "GIT_CONFIG_NOSYSTEM": "1",
        "GIT_CONFIG_GLOBAL": os.devnull,
    }


def isolated_args(command, port):
    binary = shutil.which(command[0])
    if binary is None:
        raise RuntimeError(f"Install {command[0]} to run this test")
    args = [binary, *command[1:]]
    if command[0] == "claude":
        # Skip keychain reads, plugins, and interactive login during the test.
        args.append("--bare")
    if sys.platform == "darwin":
        profile = f'(version 1)(allow default)(deny network-outbound)(allow network-outbound (remote ip "localhost:{port}"))'
        args = ["/usr/bin/sandbox-exec", "-p", profile, *args]
    return args


def verify_resume(root, tool):
    first, second = "FIRST-" + uuid4().hex, "NEXT-" + uuid4().hex
    calls = []

    def answer(channel, history):
        calls.append((channel, first in history, second in history))
        return "retained" if first in history and second in history else "created"

    with loopback(answer) as port:
        env = isolated_env(root, port)
        previous = None
        for text, expected in [(first, "created"), (second, "retained")]:
            result = subprocess.run(
                isolated_args(cli_command(tool, previous), port),
                cwd=root / "repo",
                input=text,
                capture_output=True,
                env=env,
                timeout=45,
                text=True,
            )
            if result.returncode:
                raise RuntimeError(
                    f"{tool} exited {result.returncode}: {result.stderr[-500:]}, {result.stdout[-500:]}"
                )
            session, response = parse_cli(tool, result.stdout, previous)
            assert response.strip() == expected, (tool, calls)
            if previous is None:
                # Restore an offline copy of the session directory before resuming.
                backup = root / (tool + "-backup")
                (root / tool).rename(backup)
                shutil.copytree(backup, root / tool, symlinks=True)
            previous = session
        assert (tool, True, True) in calls
        print(f"{tool}: original ID and history retained across two CLI processes", flush=True)


def verify_pipeline(root, coder, reviewer, failures):
    """Use the production server adapter, Git and test runner; stub only inference."""
    from fastapi.testclient import TestClient

    from keymote_server.app import create_app
    from keymote_server.config import Settings

    harness = root / "verify-version"
    harness.write_text(
        '#!/bin/sh\nset -eu\ntest ! -e "$1/.git"\ngrep -F "Build version: 1.0" "$1/index.html"\n'
    )
    harness.chmod(0o700)
    case = f"{coder}-{failures}"
    config = Settings(
        root / ("state-" + case),
        secrets.token_urlsafe(32),
        project="v1-test",
        workflow="coding",
        engine="crew",
        repo=root / "repo",
        files=("index.html",),
        coder=coder,
        reviewer=reviewer,
        test_runner=harness,
        timeout=90,
    )
    turns = []

    def answer(channel, history):
        if "Review independently." in history:
            ok = "Build version: 1.0" in history
            turns.append((channel, "review", "mapping changed paths" in history))
            return json.dumps({"approved": ok, "notes": "passed" if ok else "KM_REVIEW_RETRY"})
        if "mapping changed paths" in history:
            retry = "KM_REVIEW_RETRY" in history
            turns.append((channel, "write", retry))
            attempt = sum(role == "write" for _, role, _ in turns)
            content = "Build version: 1.0\n" if attempt > failures else f"Draft {attempt}\n"
            return json.dumps({"index.html": content})
        return "fixture"

    with loopback(answer) as port:
        env = isolated_env(root, port)
        wrapper = root / ("bin-" + case)
        wrapper.mkdir()
        for tool in (coder, reviewer):
            # Only the temporary test PATH sees these wrappers. Production commands
            # and CLI arguments are passed through unchanged to the installed binary.
            executable = wrapper / tool
            exports = "".join(f"export {k}={shlex.quote(v)}\n" for k, v in env.items())
            cmd = shlex.join(isolated_args([tool], port))
            executable.write_text("#!/bin/sh\n" + exports + "exec " + cmd + ' "$@"\n')
            executable.chmod(0o700)
        local = {
            "PATH": str(wrapper) + os.pathsep + env["PATH"],
            "HOME": env["HOME"],
            "CREWAI_STORAGE_DIR": str(root / "crewai"),
        }
        with (
            patch.dict(os.environ, local, clear=True),
            TestClient(
                create_app(config), headers={"Authorization": "Bearer " + config.token}
            ) as client,
        ):
            item = (
                client.post(
                    "/v1/tasks",
                    headers={"Idempotency-Key": "probe-" + coder},
                    json={"prompt": "Display the current build version", "project": config.project},
                )
                .raise_for_status()
                .json()
            )
            url = "/v1/tasks/" + item["id"]
            client.get(url + "/events").raise_for_status()
            result = client.get(url).raise_for_status().json()
            limited = failures > config.reworks
            attempts = min(failures, config.reworks) + 1
            expected = "needs_attention" if limited else "succeeded"
            assert result["status"] == expected, (result.get("error"), turns)
            if limited:
                assert result["error"] == "REWORK_LIMIT"
            assert result["flowId"] and result["attempt"] == attempts
            assert "artifact" not in result and "deployment" not in result
            sessions = result["sessions"]
            assert len(sessions) == 2 * attempts and all(s["exitCode"] == 0 for s in sessions)
            assert all(s["sessionId"] == result["sessionId"] for s in sessions[::2])
            assert all(s["resumedFrom"] == result["sessionId"] for s in sessions[2::2])
            assert all(s["resumedFrom"] is None for s in sessions[1::2])
            assert [r["validation"]["exitCode"] for r in result["reviews"]] == [
                int(i < failures) for i in range(attempts)
            ]
            assert (
                len({result["sessionId"], *(r["reviewer"] for r in result["reviews"])})
                == attempts + 1
            )
            assert turns == [
                turn
                for i in range(attempts)
                for turn in ((coder, "write", i > 0), (reviewer, "review", False))
            ], turns
            count = asyncio.run(
                git(
                    config.repo, "rev-list", "--count", result["baseline"] + ".." + result["commit"]
                )
            )
            assert int(count) == attempts
            assert not (config.repo / "index.html").exists()
            print(
                f"{coder} → {reviewer}: {attempts} commits, {expected}, independent reviews, no release"
            )


def main():
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp).resolve()
        repo = root / "repo"
        repo.mkdir()
        asyncio.run(git(repo, "init", "-q"))
        asyncio.run(git(repo, "commit", "--allow-empty", "-qm", "Fixture"))
        for tool in ("codex", "claude"):
            verify_resume(root, tool)
        for pair in [("codex", "claude"), ("claude", "codex")]:
            for failures in (0, 1, 3):
                verify_pipeline(root, *pair, failures)


if __name__ == "__main__":
    main()
