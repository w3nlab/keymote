"""Review, approval and orchestration for local version page rehearsals."""

import json
import sys
from time import time
from uuid import uuid4

from . import deployer
from .deployer import digest
from .store import Conflict, now
from .tools import ToolFailure, command, git, run

BINDINGS = ("approvalId", "commit", "digest", "environment")


async def preview(job):
    job.update("building")
    last = job.history[-1]
    if not last["approved"] or last["commit"] != job.commit or last["validation"]["exitCode"]:
        raise ToolFailure("RELEASE_NOT_AUTHORIZED")
    data = (await run(["git", "cat-file", "blob", job.commit + ":index.html"], job.work)).encode()
    path = job.root / "preview.html"
    with path.open("xb") as out:
        out.write(data)
    path.chmod(0o400)
    artifact = {
        "approvalId": uuid4().hex,
        "commit": job.commit,
        "digest": digest(data),
        "environment": "local-rehearsal",
        "preview": data.decode(),
    }
    build = {
        "time": now(),
        "command": "git cat-file blob",
        "bytes": len(data),
        "exitCode": 0,
        "commit": job.commit,
        "digest": artifact["digest"],
    }
    (job.root / "build.json").write_text(json.dumps(build))
    job.update(
        "awaiting_approval",
        artifact=artifact,
        build=build,
        expiresAt=int(time()) + job.config.approval_ttl,
    )


def decide(config, store, task, actor, body):
    revoking = body["decision"] == "revoke"
    expected = "approved" if revoking else "awaiting_approval"
    if (
        task["status"] != expected
        or task["mode"] != "rehearsal"
        or config.workflow != "rehearsal"
        or task["project"] != config.project
    ):
        raise Conflict("Approval not pending")
    artifact = task["artifact"]
    if task["expiresAt"] <= time():
        store.update(task["id"], status="expired")
        raise Conflict("Expired")
    if task["commit"] != artifact["commit"] or any(body[k] != artifact[k] for k in BINDINGS):
        raise Conflict("Release changed")
    decision = {**body, "actor": actor, "time": now()}
    if revoking:
        if actor not in {"mac", task["approval"]["actor"]}:
            raise Conflict("Only the approver or project owner can revoke")
        return store.update(task["id"], expected=expected, status="revoked", revocation=decision)
    return store.update(
        task["id"],
        expected=expected,
        status="approved" if body["decision"] == "approve" else "rejected",
        approval=decision,
    )


async def execute_deployer(root, tid, rid):
    status, data = await command(
        [sys.executable, "-I", deployer.__file__, "deploy", str(root), tid, rid],
        root,
        limit=8192,
    )
    try:
        result = json.loads(data)
    except ValueError as exc:
        raise ToolFailure("RELEASE_UNCONFIRMED") from exc
    if status:
        raise ToolFailure(result.get("error", "RELEASE_UNCONFIRMED"))
    return result


async def publish(config, store, task):
    tid = task["id"]
    artifact = task["artifact"]
    approval = task["approval"]
    if (
        task["status"] != "approved"
        or task["mode"] != "rehearsal"
        or config.workflow != "rehearsal"
        or task["project"] != config.project
        or approval["decision"] != "approve"
        or artifact["environment"] != "local-rehearsal"
        or task["commit"] != artifact["commit"]
        or any(approval[k] != artifact[k] for k in BINDINGS)
    ):
        raise ToolFailure("RELEASE_NOT_AUTHORIZED")
    work = deployer.run_directory(config.root, task) / "workspace"
    if await git(work, "rev-parse", "HEAD") != task["commit"]:
        raise ToolFailure("COMMIT_CHANGED")
    if await git(work, "status", "--porcelain"):
        raise ToolFailure("WORKSPACE_CHANGED")
    if task["expiresAt"] <= time():
        store.update(tid, expected="approved", status="expired")
        return
    # A revocation can still win while the candidate is being checked.
    deploying = store.update(tid, status="deploying", expected="approved")
    receipt = await execute_deployer(config.root, tid, artifact["approvalId"])
    if not isinstance(receipt, dict) or not store.reconcile(deploying, receipt):
        raise ToolFailure("RELEASE_UNCONFIRMED")
