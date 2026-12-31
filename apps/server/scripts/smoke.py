"""Run an isolated loopback server, exercise curl + two SSE clients and stop it."""

import json
import os
import resource
import secrets
import socket
import subprocess
import sys
import tempfile
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from time import monotonic, sleep

import httpx


def rss(pid):
    return int(subprocess.check_output(["ps", "-o", "rss=", "-p", str(pid)])) // 1024


def smoke(root):
    with socket.socket() as probe:
        probe.bind(("127.0.0.1", 0))
        port = str(probe.getsockname()[1])
    base = "http://127.0.0.1:" + port
    token = secrets.token_urlsafe(32)
    headers = {"Authorization": "Bearer " + token}
    env = dict(
        PATH=os.environ["PATH"],
        HOME=root,
        KEYMOTE_PROJECT="v1-test",
        KEYMOTE_STATE=root,
        KEYMOTE_PORT=port,
        KEYMOTE_TOKEN=token,
        KEYMOTE_ENGINE="crew",
        KEYMOTE_DIAGNOSTICS="1",
        KEYMOTE_MODEL="offline",
    )
    baseline = "--baseline" in sys.argv
    local_model = "--local-model" in sys.argv
    if local_model:
        env["KEYMOTE_MODEL"] = "apple-local"
    cross = "--cross" in sys.argv
    reverse = "--reverse" in sys.argv
    restart = "--restart" in sys.argv
    marker = Path(root) / "preview-checked"
    if restart and "--approval" not in sys.argv:
        raise ValueError("Use --restart with --approval")
    if "--proxy" in sys.argv:
        env.pop("KEYMOTE_DIAGNOSTICS")
        env["KEYMOTE_ENGINE"] = "demo"
    if baseline:
        if len(sys.argv) != 2:
            raise ValueError("Run the single task baseline on its own")
        env.pop("KEYMOTE_DIAGNOSTICS")
    if "--gateway" in sys.argv or cross or reverse:
        env.update(
            KEYMOTE_GATEWAY_TOKEN=secrets.token_urlsafe(32),
            KEYMOTE_TELEGRAM_USERS="42",
            KEYMOTE_TELEGRAM_APPROVERS="42",
            KEYMOTE_WORKFLOW="rehearsal",
        )
    if "--approval" in sys.argv:
        env["KEYMOTE_WORKFLOW"] = "rehearsal"
    start = monotonic()
    faults = "--client-faults" in sys.argv
    command = ["scripts/run.sh"]
    if faults:
        env.pop("KEYMOTE_DIAGNOSTICS")
        env["KEYMOTE_ENGINE"] = "demo"
        command = [
            sys.executable,
            "-m",
            "uvicorn",
            "scripts.client_faults:client_faults",
            "--factory",
            "--host",
            "127.0.0.1",
            "--port",
            port,
            "--no-access-log",
        ]
    server = subprocess.Popen(command, env=env)
    try:
        with httpx.Client(base_url=base, headers=headers, trust_env=False, timeout=50) as client:
            for _ in range(900):
                if server.poll() is not None:
                    raise RuntimeError("Server failed to start")
                try:
                    if client.get("/readyz").is_success:
                        break
                except httpx.ConnectError:
                    pass
                sleep(0.1)
            else:
                raise TimeoutError("Startup timed out")
            print(
                f"Cold start: {monotonic() - start:.2f}s, idle RSS: {rss(server.pid)} MiB",
                flush=True,
            )
            assert (
                client.get("/v1/tasks", headers={"Authorization": "Bearer invalid"}).status_code
                == 401
            )
            if "--proxy" in sys.argv:
                from smoke_proxy import verify_proxy

                verify_proxy(Path(root), port, headers)
                return
            if baseline:
                task = (
                    client.post(
                        "/v1/tasks",
                        json={"project": env["KEYMOTE_PROJECT"], "prompt": "显示构建版本"},
                        headers={"Idempotency-Key": "baseline"},
                    )
                    .raise_for_status()
                    .json()
                )
                url = "/v1/tasks/" + task["id"]
                client.get(url + "/events").raise_for_status()
                assert client.get(url).json()["status"] == "succeeded"
                print(f"RSS after one planning task: {rss(server.pid)} MiB", flush=True)
                return

            def swift():
                subprocess.run(
                    [
                        "swift",
                        "test",
                        "--package-path",
                        "../client",
                        "--filter",
                        "teamRetryIntegration" if faults else "teamLoopbackIntegration",
                    ],
                    check=True,
                    timeout=180,
                    env=dict(
                        os.environ,
                        KEYMOTE_TEST_URL=base,
                        KEYMOTE_TEST_TOKEN=token,
                        KEYMOTE_TEST_CROSS="1" if cross else "0",
                        KEYMOTE_TEST_FAULTS="1" if faults else "0",
                        KEYMOTE_TEST_REVERSE="1" if reverse else "0",
                        KEYMOTE_TEST_RESTART_MARKER=str(marker) if restart else "",
                    ),
                )

            def telegram(phase=""):
                subprocess.run(
                    ["go", "test", "-count=1", "-v", "-run", "TestLocalRehearsal", "."],
                    cwd="../im-gateway",
                    env=dict(
                        os.environ,
                        KEYMOTE_TEST_URL=base,
                        KEYMOTE_TEST_PROJECT=env["KEYMOTE_PROJECT"],
                        KEYMOTE_TEST_GATEWAY_TOKEN=env["KEYMOTE_GATEWAY_TOKEN"],
                        KEYMOTE_TEST_CROSS="1" if cross else "0",
                        KEYMOTE_TEST_RELAY_PHASE=phase,
                        KEYMOTE_TEST_CURSOR=str(Path(root) / "cursor.json"),
                    ),
                    timeout=180,
                    check=True,
                )

            if faults:
                swift()
                items = client.get("/v1/tasks").json()["items"]
                assert len(items) == 2 and all(t["status"] == "succeeded" for t in items)
                assert items[0]["toolResult"] == "shown"
                assert client.get("/faults").json() == {"toolAttempts": 2, "v2Attempts": 0}
                return
            if cross or reverse or "--gateway" in sys.argv or "--approval" in sys.argv:
                if restart:
                    with ThreadPoolExecutor(1) as pool:
                        task = pool.submit(swift)
                        end = monotonic() + 160
                        while not marker.exists():
                            if task.done():
                                task.result()
                                raise RuntimeError("Swift did not reach the restart check")
                            if monotonic() > end:
                                raise TimeoutError("Client never saw the preview")
                            sleep(0.1)
                        pending = client.get("/v1/tasks").raise_for_status().json()["items"]
                        assert len(pending) == 1 and pending[0]["status"] == "awaiting_approval"
                        assert not (Path(root) / "rehearsal/current.html").exists()
                        # Interrupt only our temporary server with its WAL and live SSE connection.
                        server.kill()
                        server.wait(timeout=10)
                        server = subprocess.Popen(command, env=env)
                        task.result()
                elif reverse:
                    telegram("submit")
                    swift()
                    telegram("replay")
                elif cross:
                    with ThreadPoolExecutor(2) as pool:
                        jobs = [pool.submit(cmd) for cmd in (telegram, swift)]
                        for job in jobs:
                            job.result()
                elif "--gateway" in sys.argv:
                    telegram()
                else:
                    swift()
                items = client.get("/v1/tasks").json()["items"]
                assert len(items) == 1 and items[0]["status"] == "succeeded"
                expected = "mac" if "--approval" in sys.argv or reverse else "telegram:42"
                assert items[0]["approval"]["actor"] == expected
                if restart:
                    assert items[0]["id"] == pending[0]["id"]
                    assert items[0]["artifact"] == pending[0]["artifact"]
                    assert items[0]["reviews"] == pending[0]["reviews"]
                    assert len(list((Path(root) / "rehearsal").glob("*.json"))) == 1
                    print("Restart: same task, candidate and approval, exactly one receipt")
                if reverse:
                    assert items[0]["owner"] == "telegram:42"
                    assert items[0]["telegram"]["topic"] == 12
                if cross:
                    # This task belongs to an ephemeral fixture. Exclude user input,
                    # model output, source, the preview URL and network credentials.
                    fields = (
                        "id",
                        "runId",
                        "flowId",
                        "project",
                        "mode",
                        "source",
                        "status",
                        "createdAt",
                        "steps",
                        "sessionId",
                        "baseline",
                        "branch",
                        "reviews",
                        "commit",
                        "build",
                        "approval",
                        "deployment",
                    )
                    trace = {key: items[0][key] for key in fields}
                    assert trace["mode"] == "rehearsal" and trace["sessionId"].startswith(
                        "fixture-"
                    )
                    assert trace["approval"]["digest"] == trace["deployment"]["digest"]
                    print("Rehearsal trace:", json.dumps(trace, ensure_ascii=False))
                return
            payload = {
                "threadId": "trial",
                "runId": "smoke",
                "state": {},
                "tools": [],
                "context": [],
                "forwardedProps": {},
                "messages": [
                    {
                        "id": "m1",
                        "role": "user",
                        "content": "给测试站点增加版本页面，显示当前构建版本。",
                    }
                ],
            }
            result = subprocess.check_output(
                [
                    "curl",
                    "-q",
                    "-sfSN",
                    "--noproxy",
                    "*",
                    "--max-time",
                    "60",
                    "-H",
                    "@-",
                    "-H",
                    "Content-Type: application/json",
                    "-H",
                    "Accept: text/event-stream",
                    "--data",
                    json.dumps(payload),
                    base + "/ag-ui",
                ],
                input=("Authorization: Bearer " + token + "\n").encode(),
            )
            raw = [
                json.loads(line[5:]) for line in result.splitlines() if line.startswith(b"data:")
            ]
            print("Raw AG-UI:", [x["type"] for x in raw], flush=True)
            assert raw[0]["type"] == "RUN_STARTED" and raw[-1]["type"] == "RUN_FINISHED", raw
            for boundary in (raw[0], raw[-1]):
                assert boundary["threadId"] == payload["threadId"]
                assert boundary["runId"] == payload["runId"]
            assert not any(x["type"] == "RUN_ERROR" for x in raw)
            deltas = [
                x["delta"]
                for x in raw
                if x["type"] in ("TEXT_MESSAGE_CHUNK", "TEXT_MESSAGE_CONTENT")
            ]
            assert len(deltas) > 1 and "".join(deltas).strip()
            if not local_model:
                assert "离线联调" in "".join(deltas)
            req = {
                "json": {
                    "project": env["KEYMOTE_PROJECT"],
                    "prompt": payload["messages"][0]["content"],
                },
                "headers": {"Idempotency-Key": "first"},
            }
            task = client.post("/v1/tasks", **req).raise_for_status().json()
            url = "/v1/tasks/" + task["id"]
            assert client.post("/v1/tasks", **req).json()["id"] == task["id"]
            with client.stream("GET", url + "/events") as stream:
                assert next(stream.iter_lines()) == "id: 1"
            first_content = None
            with client.stream("GET", url + "/events") as events:
                events.raise_for_status()
                lines = []
                for line in events.iter_lines():
                    lines.append(line + "\n")
                    if not first_content and "TEXT_MESSAGE_CONTENT" in line:
                        first_content = monotonic()
            full = "".join(lines)
            assert first_content
            elapsed = monotonic() - first_content
            resumed = client.get(url + "/events", headers={"Last-Event-ID": "1"}).text
            assert full.split("\n\n", 1)[1] == resumed
            data = [json.loads(line[5:]) for line in full.splitlines() if line.startswith("data:")]
            assert [e["seq"] for e in data] == list(range(1, len(data) + 1))
            assert all(e["taskId"] == task["id"] and e["runId"] == task["runId"] for e in data)
            for boundary in (data[1]["event"], data[-1]["event"]):
                assert boundary["threadId"] == task["id"] and boundary["runId"] == task["runId"]
            assert sum(e["event"]["type"] == "RUN_STARTED" for e in data) == 1
            snapshot = client.get(url).json()
            assert snapshot["status"] == "succeeded"
            content = [
                e["event"]["delta"] for e in data if e["event"]["type"] == "TEXT_MESSAGE_CONTENT"
            ]
            assert len(content) > 1 and "".join(content) == snapshot["output"]
            if local_model:
                assert "离线联调" not in snapshot["output"]
                assert client.get("/v1/info").json()["onDevice"]
                print(f"Local model: {len(content)} deltas, first to completion {elapsed:.3f}s")
                assert elapsed > 0.01, "Only received text after model completion"
            print(
                "Task:",
                [x["event"]["type"] for x in data],
                f"RSS after task: {rss(server.pid)} MiB",
            )
            if "--client" in sys.argv:
                swift()
    finally:
        if server.poll() is None:
            server.terminate()
            try:
                server.wait(timeout=8)
            except subprocess.TimeoutExpired:
                server.kill()
                server.wait()
        if baseline:
            # Only the server and small ps probes run under this fresh parent.
            # Report the OS high water mark, including startup and shutdown.
            unit = 1024**2 if sys.platform == "darwin" else 1024
            peak = resource.getrusage(resource.RUSAGE_CHILDREN).ru_maxrss / unit
            print(f"Peak RSS for single-task process: {peak:.1f} MiB", flush=True)


if __name__ == "__main__":
    os.chdir(Path(__file__).resolve().parents[1])
    with tempfile.TemporaryDirectory() as root:
        smoke(root)
