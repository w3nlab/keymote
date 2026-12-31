"""Rehearse cold backup, same-path restore and an operator rollback in a private directory."""

import json
import os
import socket
import subprocess
import sys
from contextlib import contextmanager
from pathlib import Path
from tempfile import TemporaryDirectory
from time import monotonic, sleep

import httpx

SERVER = Path(__file__).resolve().parents[1]


@contextmanager
def start(state):
    with socket.socket() as probe:
        probe.bind(("127.0.0.1", 0))
        port = probe.getsockname()[1]
    env = dict(
        PATH=os.environ["PATH"],
        HOME=str(state.parent),
        KEYMOTE_PROJECT="v1-test",
        KEYMOTE_STATE=str(state),
        KEYMOTE_PORT=str(port),
        KEYMOTE_ENGINE="crew",
        KEYMOTE_WORKFLOW="rehearsal",
        KEYMOTE_MODEL="offline",
    )
    proc = subprocess.Popen(["scripts/run.sh"], cwd=SERVER, env=env)
    try:
        url = f"http://127.0.0.1:{port}"
        with httpx.Client(base_url=url, trust_env=False, timeout=20) as client:
            end = monotonic() + 60
            while True:
                if proc.poll() is not None or monotonic() > end:
                    raise RuntimeError("Startup failed")
                try:
                    if client.get("/readyz").is_success:
                        break
                except httpx.ConnectError:
                    pass
                sleep(0.1)
            assert client.get("/healthz").is_success
            token = state / "token"
            assert token.stat().st_mode & 0o077 == 0
            client.headers["Authorization"] = "Bearer " + token.read_text().strip()
            assert client.get("/v1/info").json()["workflow"] == "rehearsal"
            yield client
    finally:
        if proc.poll() is None:
            proc.terminate()
            try:
                proc.wait(timeout=12)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait()
                raise


def create(client, key):
    return (
        client.post(
            "/v1/tasks",
            json={"prompt": "显示构建版本", "project": "v1-test"},
            headers={"Idempotency-Key": key},
        )
        .raise_for_status()
        .json()
    )


def release(client, key):
    path = "/v1/tasks/" + create(client, key)["id"]
    end = monotonic() + 25
    while monotonic() < end:
        task = client.get(path).raise_for_status().json()
        if task["status"] == "awaiting_approval":
            break
        sleep(0.05)
    else:
        raise TimeoutError("No preview")
    artifact = task["artifact"]
    preview = client.get(f"/v1/previews/{task['id']}/{artifact['approvalId']}")
    assert preview.raise_for_status().text == artifact["preview"]
    binding = {k: artifact[k] for k in ("approvalId", "commit", "digest", "environment")}
    client.post(path + "/approvals", json={**binding, "decision": "approve"}).raise_for_status()
    client.get(path + "/events").raise_for_status()
    result = client.get(path).json()
    assert result["status"] == "succeeded" and result["deployment"]["healthy"]
    return result


def check(*args):
    return subprocess.check_output(args, timeout=15, text=True).strip()


def main():
    os.umask(0o077)
    with TemporaryDirectory() as temp:
        root = Path(temp).resolve()
        state, snapshot = root / "state", root / "snapshot"
        with start(state) as client:
            first, second = release(client, "first"), release(client, "second")
            token = (state / "token").read_bytes()
        check("cp", "-pR", state, snapshot)
        db = snapshot / "tasks.sqlite3"
        assert check("sqlite3", "-readonly", db, "PRAGMA integrity_check;") == "ok"
        assert (
            check("sqlite3", "-readonly", db, "SELECT status,count(*) FROM tasks GROUP BY status;")
            == "succeeded|2"
        )
        state.rename(root / "original")
        check("cp", "-pR", snapshot, state)
        with start(state) as client:
            assert (state / "token").read_bytes() == token
            assert create(client, "second") == second
            assert len(client.get("/v1/tasks").json()["items"]) == 2
        work = state / "runs" / second["id"] / "workspace"
        assert check("git", "-C", work, "rev-parse", "HEAD") == second["commit"]
        assert not check("git", "-C", work, "status", "--porcelain")
        folder = state / "rehearsal"
        current = folder / "current.html"
        assert check("readlink", current) == second["releaseId"] + ".html"
        assert check("shasum", "-a", "256", current).split()[0] == second["artifact"]["digest"]
        record = json.loads(
            check(
                sys.executable,
                "-I",
                SERVER / "keymote_server/deployer.py",
                "rollback",
                state,
                second["releaseId"],
            )
        )
        assert record["status"] == "rolled_back"
        assert json.loads((folder / (second["releaseId"] + ".json")).read_text()) == record
        assert check("readlink", current) == first["releaseId"] + ".html"
        assert check("shasum", "-a", "256", current).split()[0] == first["artifact"]["digest"]
        print(
            "Recovery: private token, two releases, integrity ok, same IDs and commits, previous version restored"
        )


if __name__ == "__main__":
    main()
