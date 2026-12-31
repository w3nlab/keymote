import asyncio
import json
import os
import sys
import threading
from concurrent.futures import ThreadPoolExecutor
from dataclasses import replace
from importlib.util import find_spec
from time import monotonic, sleep
from uuid import uuid4

import pytest
from fastapi.testclient import TestClient

from keymote_server import deployer, release
from keymote_server.app import create_app
from keymote_server.config import Settings
from keymote_server.tools import ToolFailure, cli_command, command, git, parse_cli


async def planner(prompt, model):
    yield "检查版本页面"


def client(cfg):
    return TestClient(create_app(cfg, planner), headers={"Authorization": "Bearer " + cfg.token})


@pytest.fixture
def cfg(tmp_path):
    return Settings(
        tmp_path,
        "m" * 32,
        project="v1-test",
        workflow="rehearsal",
        gateway_token="g" * 32,
        telegram_users=("11", "42"),
        telegram_approvers=("42",),
    )


def wait(c, url, expected):
    end = monotonic() + 10
    while monotonic() < end:
        state = c.get(url).json()
        if state["status"] == expected:
            return state
        if state["status"] in {"failed", "cancelled", "needs_attention"}:
            break
        sleep(0.025)
    pytest.fail(f"Expected {expected}, got {state}")


def submit(c, expected="awaiting_approval"):
    task = (
        c.post(
            "/v1/tasks",
            json={"prompt": "显示构建版本", "project": "v1-test"},
            headers={"Idempotency-Key": uuid4().hex},
        )
        .raise_for_status()
        .json()
    )
    url = "/v1/tasks/" + task["id"]
    return url, wait(c, url, expected)


def decision(task):
    return {k: v for k, v in task["artifact"].items() if k != "preview"} | {"decision": "approve"}


@pytest.mark.parametrize("failures", [0, 1, 3])
def test_git_review_and_limit(cfg, failures):
    with client(replace(cfg, rehearsal_failures=failures)) as c:
        url, t = submit(c, "needs_attention" if failures == 3 else "awaiting_approval")
        assert t["commit"] != t["baseline"] and t["branch"] == "keymote/" + t["id"]
        assert t["attempt"] == min(failures + 1, 3)
        assert all(r["reviewer"] != t["sessionId"] for r in t["reviews"])
        assert len(set(r["reviewer"] for r in t["reviews"])) == t["attempt"]
        for review in t["reviews"]:
            check = review["validation"]
            assert (check["exitCode"] == 0) == review["approved"]
            assert check["command"] == "check-version-page" and check["durationMs"] >= 0
            assert len(check["evidenceDigest"]) == 64
        if failures == 3:
            assert t["error"] == "REWORK_LIMIT" and "artifact" not in t
        else:
            assert "Build version" in t["diff"] and t["reviews"][-1]["approved"]
            assert t["artifact"]["digest"] == release.digest(t["artifact"]["preview"].encode())
        assert not (cfg.root / "rehearsal/current.html").exists()


def test_approval_survives_restart_and_is_atomic(cfg):
    with client(cfg) as c:
        url, task = submit(c)
        body = decision(task)
    with client(cfg) as c:
        assert c.get(url).json()["status"] == "awaiting_approval"
        preview = "/v1/previews/" + task["id"] + "/" + body["approvalId"]
        assert c.get(preview, headers={"Authorization": ""}).text == task["artifact"]["preview"]
        assert c.get(preview + "x").status_code == 404
        endpoint = url + "/approvals"
        for name in ("approvalId", "environment", "commit", "digest"):
            assert c.post(endpoint, json=body | {name: "forged"}).status_code == 409
        gateway = {"Authorization": "Bearer " + cfg.gateway_token}
        assert c.post(endpoint, json=body, headers=gateway).status_code == 403
        assert (
            c.post(endpoint, json=body, headers=gateway | {"X-Telegram-User": "11"}).status_code
            == 403
        )
        with ThreadPoolExecutor(2) as pool:
            codes = pool.map(
                lambda h: c.post(endpoint, json=body, headers=h).status_code,
                [{}, gateway | {"X-Telegram-User": "42"}],
            )
        assert sorted(codes) == [200, 409]
        done = wait(c, url, "succeeded")
        assert c.get(preview).status_code == 404
        assert done["approval"]["actor"] in ("mac", "telegram:42")
        assert done["releaseId"] == body["approvalId"]
        assert (cfg.root / "rehearsal/current.html").read_text() == task["artifact"]["preview"]


def test_reject_expire_and_tamper(cfg, monkeypatch):
    with client(cfg) as c:
        url, t = submit(c)
        assert (
            c.post(url + "/approvals", json=decision(t) | {"decision": "reject"}).json()["status"]
            == "rejected"
        )
        assert c.post(url + "/approvals", json=decision(t)).status_code == 409
        url, t = submit(c)
        with monkeypatch.context() as m:
            m.setattr(release, "time", lambda: t["expiresAt"] + 1)
            assert c.post(url + "/approvals", json=decision(t)).status_code == 409
            assert c.get(url).json()["status"] == "expired"
        url, t = submit(c)
        f = cfg.root / "runs" / t["id"] / "preview.html"
        f.chmod(0o600)
        f.write_text("different")
        c.post(url + "/approvals", json=decision(t))
        assert wait(c, url, "failed")["error"] == "ARTIFACT_CHANGED"
        assert not (cfg.root / "rehearsal/current.html").exists()


def test_rolls_back_failed_release(cfg, monkeypatch):
    with client(cfg) as c:
        url, t = submit(c)
        c.post(url + "/approvals", json=decision(t))
        wait(c, url, "succeeded")
        current = cfg.root / "rehearsal/current.html"
        old = current.resolve()

        async def failing_check(root, tid, rid):
            return deployer.deploy(root, tid, rid)

        monkeypatch.setattr(release, "execute_deployer", failing_check)
        monkeypatch.setattr(deployer, "healthy", lambda *args: False)
        url, t = submit(c)
        c.post(url + "/approvals", json=decision(t))
        failed = wait(c, url, "failed")
        assert failed["error"] == "HEALTH_CHECK_FAILED"
        assert failed["deployment"]["status"] == "rolled_back"
        assert current.resolve() == old


def test_only_authorized_deployments_and_retained_version(cfg):
    with client(cfg) as c:
        url, t = submit(c)
        rid = t["artifact"]["approvalId"]
        release_dir = cfg.root / "rehearsal"
        with pytest.raises(deployer.Refused, match="RELEASE_NOT_AUTHORIZED"):
            deployer.deploy(cfg.root, t["id"], rid)
        root = cfg.root / "runs" / t["id"]
        assert json.loads((root / "build.json").read_text()) == t["build"]
        assert t["build"]["digest"] == t["artifact"]["digest"]
        (root / "workspace/index.html").write_text("changed after review")
        c.post(url + "/approvals", json=decision(t)).raise_for_status()
        assert wait(c, url, "needs_attention")["error"] == "WORKSPACE_CHANGED"
        assert not (release_dir / "current.html").exists()
        releases = []
        for _ in range(2):
            url, t = submit(c)
            c.post(url + "/approvals", json=decision(t)).raise_for_status()
            done = wait(c, url, "succeeded")
            releases.append(done["releaseId"])
            pointer = (release_dir / "current.html").lstat()
            assert deployer.deploy(cfg.root, t["id"], done["releaseId"]) == done["deployment"]
            assert (release_dir / "current.html").lstat().st_ino == pointer.st_ino
        with pytest.raises(deployer.Refused, match="RELEASE_NOT_CURRENT"):
            deployer.rollback(cfg.root, releases[0])
        assert deployer.rollback(cfg.root, releases[1])["status"] == "rolled_back"
        assert deployer.active(release_dir) == releases[0] + ".html"
        assert deployer.deploy(cfg.root, t["id"], releases[1])["status"] == "rolled_back"
        assert deployer.active(release_dir) == releases[0] + ".html"


def test_revocation_wins_before_atomic_deploy(cfg, monkeypatch):
    entered = threading.Event()
    resume = threading.Event()
    original = release.publish

    async def hold(*args):
        entered.set()
        while not resume.is_set():
            await asyncio.sleep(0.01)
        await original(*args)

    monkeypatch.setattr(release, "publish", hold)
    with client(cfg) as c:
        url, t = submit(c)
        path = url + "/approvals"
        c.post(path, json=decision(t)).raise_for_status()
        assert entered.wait(2)
        body = decision(t) | {"decision": "revoke"}
        assert c.post(path, json=body).json()["status"] == "revoked"
        assert c.post(path, json=decision(t)).status_code == 409
        resume.set()
        submit(c)
        assert c.get(url).json()["revocation"]["actor"] == "mac"
        assert not (cfg.root / "rehearsal/current.html").exists()


@pytest.mark.parametrize("corrupt", [None, "content", "receipt", "link", "actor", "missing"])
def test_lost_publish_ack_reconciles_once(cfg, monkeypatch, corrupt):
    published = threading.Event()
    original = release.execute_deployer

    async def lose_ack(*args):
        await original(*args)
        published.set()
        await asyncio.Event().wait()

    monkeypatch.setattr(release, "execute_deployer", lose_ack)
    with client(cfg) as c:
        url, t = submit(c)
        c.post(url + "/approvals", json=decision(t)).raise_for_status()
        assert published.wait(3)
        assert c.get(url).json()["status"] == "deploying"
    current = cfg.root / "rehearsal/current.html"
    pointer = current.lstat().st_ino
    receipt = current.resolve().with_suffix(".json")
    if corrupt == "content":
        current.chmod(0o600)
        current.write_text("unexpected version")
    elif corrupt == "link":
        target = current.resolve()
        moved = target.with_suffix(".other")
        target.rename(moved)
        target.symlink_to(moved)
    elif corrupt == "missing":
        receipt.unlink()
    elif corrupt:
        record = json.loads(receipt.read_text())
        if corrupt == "receipt":
            del record["previous"]
        else:
            record["actor"] = "unrelated"
        receipt.write_text(json.dumps(record))
    with client(cfg) as c:
        restored = c.get(url).json()
        if corrupt:
            assert restored["status"] == "needs_attention" and "releaseId" not in restored
        else:
            assert restored["status"] == "succeeded" and restored["reconciled"]
            assert restored["releaseId"] == t["artifact"]["approvalId"]
        assert current.lstat().st_ino == pointer


@pytest.mark.parametrize("with_previous", [True, False])
def test_lost_rollback_ack_recovers_failure_without_republishing(cfg, monkeypatch, with_previous):
    rolled_back = threading.Event()

    async def lose_ack(root, tid, rid):
        record = deployer.deploy(root, tid, rid)
        assert record["status"] == "rolled_back"
        rolled_back.set()
        await asyncio.Event().wait()

    with client(cfg) as c:
        folder = cfg.root / "rehearsal"
        if with_previous:
            url, t = submit(c)
            c.post(url + "/approvals", json=decision(t)).raise_for_status()
            wait(c, url, "succeeded")
        previous = deployer.active(folder)
        monkeypatch.setattr(deployer, "healthy", lambda *args: False)
        monkeypatch.setattr(release, "execute_deployer", lose_ack)
        url, t = submit(c)
        c.post(url + "/approvals", json=decision(t)).raise_for_status()
        assert rolled_back.wait(3) and c.get(url).json()["status"] == "deploying"
    assert deployer.active(folder) == previous
    with client(cfg) as c:
        restored = c.get(url).json()
        assert restored["status"] == "failed" and restored["reconciled"]
        assert restored["error"] == "HEALTH_CHECK_FAILED"
        assert restored["deployment"]["status"] == "rolled_back"
        assert "releaseId" not in restored and deployer.active(folder) == previous
        gateway = {"Authorization": "Bearer " + cfg.gateway_token}
        assert c.get(url, headers=gateway).json()["rolledBack"] is True


@pytest.mark.parametrize("tool", ["codex", "claude"])
def test_native_session_contract(tool):
    session = str(uuid4())
    response = (
        "".join(
            json.dumps(row) + "\n"
            for row in [
                {"type": "thread.started", "thread_id": session},
                {"type": "item.completed", "item": {"type": "agent_message", "text": "answer"}},
                {"type": "turn.completed"},
            ]
        )
        if tool == "codex"
        else json.dumps({"session_id": session, "subtype": "success", "result": "answer"})
    )
    assert parse_cli(tool, response, session) == (session, "answer")
    assert session in cli_command(tool, session)
    if tool == "codex":
        assert "--no-subagents" in cli_command(tool)
        assert "--no-subagents" not in cli_command(tool, session)
    with pytest.raises(ToolFailure):
        parse_cli(tool, response, str(uuid4()))


@pytest.mark.parametrize("coder,reviewer", [("codex", "claude"), ("claude", "codex")])
def test_real_git_fake_cli_resume_and_independent_review(cfg, monkeypatch, coder, reviewer):
    from keymote_server import pipeline

    repo = cfg.root / "repo"
    repo.mkdir()
    asyncio.run(git(repo, "init", "-q"))
    (repo / "version.txt").write_text("0")
    asyncio.run(git(repo, "add", "version.txt"))
    asyncio.run(git(repo, "commit", "-qm", "Seed"))
    runner = cfg.root / "check-example"
    runner.write_text(
        """#!/bin/sh
set -e
test -f "$1/version.txt"
test ! -e "$1/.git"
test -n "$2"
test -z "$KEYMOTE_TOKEN"
original=$(cat "$1/version.txt")
echo "changed by test" > "$1/version.txt"
echo "private test log"
if [ "$original" = 1 ]; then exit 17; fi
"""
    )
    runner.chmod(0o700)
    monkeypatch.setenv("KEYMOTE_TOKEN", "sentinel-token")
    config = replace(
        cfg,
        workflow="coding",
        coder=coder,
        reviewer=reviewer,
        repo=repo,
        files=("version.txt",),
        test_runner=runner,
    )
    other_repo = cfg.root / "other-repo"
    other_repo.mkdir()
    assert config.execution_key != replace(config, repo=other_repo).execution_key
    assert config.execution_key != replace(config, files=("other.txt",)).execution_key
    assert config.execution_key != replace(config, max_cli_calls=2).execution_key
    sid = str(uuid4())
    seen = []

    async def fake(tool, work, prompt, session=None, *, record):
        data = json.loads(prompt)
        if tool == coder:
            seen.append(session)
            if session:
                assert data["files"]["version.txt"] == "1"
                assert "exit 17" in data["feedback"]
            return sid, json.dumps({"version.txt": str(len(seen))})
        assert session is None and "diff" in data and "plan" not in data
        assert data["baseline"] != data["candidate"]
        assert data["validation"]["exitCode"] == (17 if len(seen) == 1 else 0)
        assert "private test log" not in prompt
        return str(uuid4()), json.dumps({"approved": True, "notes": "check version"})

    monkeypatch.setattr(pipeline, "invoke", fake)
    with client(config) as c:
        _, t = submit(c, "succeeded")
        assert seen == [None, sid]
        assert "+2" in t["diff"] and t["sessionId"] == sid
        assert (repo / "version.txt").read_text() == "0"
        assert [r["approved"] for r in t["reviews"]] == [False, True]
        assert [r["validation"]["exitCode"] for r in t["reviews"]] == [17, 0]
        assert [s["role"] for s in t["sessions"]] == ["coder", "reviewer"] * 2
        assert [s["resumedFrom"] for s in t["sessions"]] == [None, None, sid, None]
        assert "private test log" not in json.dumps(t)
        assert not list((cfg.root / "runs" / t["id"]).glob("validation-*"))
    seen.clear()
    with client(replace(config, max_cli_calls=2)) as c:
        _, limited = submit(c, "needs_attention")
        assert limited["error"] == "CLI_BUDGET" and len(limited["sessions"]) == 2
        assert limited["failedStep"] == "coding" and len(seen) == 1


def test_cancel_and_output_limit_clean_up_only_the_child_group(cfg):
    async def exercise():
        with pytest.raises(ToolFailure, match="OUTPUT_LIMIT"):
            await command([sys.executable, "-c", "print('x'*8192)"], cfg.root, limit=1024)
        pid_file = cfg.root / "pid"
        child = asyncio.create_task(
            command(
                [
                    sys.executable,
                    "-c",
                    "import os,time; open('pid','w').write(str(os.getpid())); time.sleep(30)",
                ],
                cfg.root,
            )
        )
        for _ in range(100):
            if pid_file.exists() and pid_file.stat().st_size:
                break
            await asyncio.sleep(0.02)
        child.cancel()
        with pytest.raises(asyncio.CancelledError):
            await child
        with pytest.raises(ProcessLookupError):
            os.kill(int(pid_file.read_text()), 0)

    asyncio.run(exercise())


def test_symlink_and_test_harness_outside_project(cfg):
    from keymote_server.pipeline import Development

    repo = cfg.root / "repo"
    repo.mkdir()
    runner = repo / "verify"
    runner.write_text("#!/bin/sh\nexit 0\n")
    runner.chmod(0o700)
    with pytest.raises(ValueError, match="trusted test runner"):
        replace(cfg, workflow="coding", repo=repo, test_runner=runner, files=("version.txt",))
    job = Development(cfg, None, {"id": "sample", "mode": "rehearsal"})
    job.work.mkdir(parents=True)
    (job.work / "index.html").symlink_to(runner)
    with pytest.raises(ToolFailure, match="PATH_DENIED"):
        job.selected_files()


@pytest.mark.skipif(not find_spec("crewai"), reason="crew extra not installed")
def test_crewai_flow(cfg, monkeypatch):
    monkeypatch.setenv("CREWAI_STORAGE_DIR", str(cfg.root / "crew"))
    monkeypatch.setenv("HOME", str(cfg.root))
    with TestClient(
        create_app(replace(cfg, engine="crew")), headers={"Authorization": "Bearer " + cfg.token}
    ) as c:
        url, t = submit(c)
        assert t["flowId"] and t["attempt"] == 2
        assert c.post(url + "/approvals", json=decision(t)).is_success
        wait(c, url, "succeeded")
