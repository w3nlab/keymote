"""Bind a request to a team, take a snapshot, then recheck access at every boundary."""

import json
from dataclasses import replace
from time import time

from fastapi import HTTPException

from . import handoff
from .assets import denied, digest, effective, hidden, invalid
from .schema import uid
from .store import Conflict, now
from .tools import ToolFailure

PRIVATE_FIELDS = {
    "execution",
    "executionKey",
    "requestHash",
    "locks",
    "noteIds",
    "candidates",
    "channelVersion",
    "channelCursor",
    "handoffTeamId",
    "approvalChannel",
    "readers",
}


def run_config(registry, task):
    base = registry.config
    if task.get("legacy"):
        return base
    model = base.model if task["execution"]["model"] == "server" else "offline"
    # Only the original, explicitly configured compatibility team can use native CLIs.
    return replace(
        base,
        project=task["projectId"],
        model=model,
        workflow="rehearsal" if task["mode"] == "rehearsal" else "plan",
        repo=None,
        test_runner=None,
        files=(),
    )


def execution_key(registry, task):
    config = run_config(registry, task)
    return digest([config.execution_key, str(config.asset_dir), task["execution"], task["mode"]])


def eligible(registry, team, bid, action):
    binding = registry.binding(team["projectId"], bid)
    grant = registry.grant(bid, team["id"])
    if not binding["available"]:
        denied()
    matches = [r for r in effective(team, binding, grant) if r["action"] == action]
    if not matches:
        denied()
    version = f"{binding['assetVersion']}.{binding['version']}.{grant['version']}"
    return binding, matches, version


def operation(registry, ctx, team, item, action, *, role_id=None):
    b, matches, version = eligible(registry, team, item.bindingId, action)
    if role_id is not None:
        matches = [r for r in matches if r["roleId"] == role_id]
        if not matches:
            denied()
    role = matches[0]
    if action.endswith(".read") and not role_id:
        if action == "code.read" and "code.write" in item.actions:
            _, writers, _ = eligible(registry, team, item.bindingId, "code.write")
            role = next(
                (r for r in matches if any(w["roleId"] == r["roleId"] for w in writers)), None
            )
            if not role:
                denied()
        # Freeze role visibility before the run. Larger grants or newly enabled
        # tools must not add readers to an existing task.
        ctx["readers"][item.bindingId] = [
            r["roleId"] for r in matches if not r["approval"] or r["roleId"] == role["roleId"]
        ]
    if action == "code.write":
        if "code.read" not in item.actions:
            denied()
        _, readers, _ = eligible(registry, team, item.bindingId, "code.read")
        role = next(
            (r for r in matches if any(rd["roleId"] == r["roleId"] for rd in readers)), None
        )
        if not role:
            denied()
        if (b["adapter"] == "git" and (team["workflow"] != "coding" or not item.candidate)) or (
            b["adapter"] == "sample" and team["workflow"] != "rehearsal"
        ):
            invalid()
    if item.candidate is not None and (
        b["adapter"] != "git" or "code.write" not in item.actions or "\x00" in item.candidate
    ):
        invalid()
    key = uid()
    op = role | {
        "id": key,
        "bindingId": b["id"],
        "name": b["name"],
        "adapter": b["adapter"],
        "scope": b["scope"],
        "policyVersion": version,
        "state": "pending" if role["approval"] else "ready",
    }
    if role["approval"]:
        op["expiresAt"] = int(time()) + 900
    op["digest"] = digest(
        [ctx["id"], ctx["runId"], ctx["projectId"], ctx["teamId"], ctx["requestHash"], op]
    )
    return op, b


def create(registry, pid, actor, body, key):
    store = registry.store
    p = registry.project(pid, active=True)
    team = registry.team(pid, body.teamId, active=True)
    origin = body.telegram.model_dump() if body.telegram else None
    if body.handoff and (actor != "mac" or body.source != "mac" or body.assets or team["legacy"]):
        denied()
    route = None
    if actor == "mac":
        if origin or body.source == "telegram":
            denied()
    else:
        if (
            not actor.startswith("telegram:")
            or not origin
            or body.source != "telegram"
            or body.presentOnMac
            or body.assets
        ):
            denied()
        route = registry.channel(origin["chat"], origin["topic"])
        if (
            route["projectId"] != pid
            or route["teamId"] != team["id"]
            or actor[9:] not in route["users"]
        ):
            hidden()
    if team["legacy"]:
        if (
            actor != "mac"
            or p["legacy_key"] != registry.config.project
            or body.assets
            or (body.presentOnMac and registry.config.workflow != "plan")
        ):
            denied()
        return store.create(
            actor,
            key,
            registry.config.project,
            body.prompt,
            body.source,
            registry.config.workflow,
            body.presentOnMac,
            execution_key=registry.config.execution_key,
        )
    request_hash = digest([actor, pid, body.model_dump(), route["version"] if route else None])
    replay = store.db.execute(
        "SELECT snapshot FROM tasks WHERE owner=? AND project_id=? AND team_id=? AND request_key=?",
        (actor, pid, team["id"], key),
    ).fetchone()
    if replay:
        old = json.loads(replay[0])
        if request_hash != old.get("requestHash"):
            raise Conflict("Idempotency key was already used for different input")
        return old
    ctx = {
        "id": uid(),
        "runId": uid(),
        "projectId": pid,
        "teamId": team["id"],
        "requestHash": request_hash,
        "teamName": team["name"],
        "teamVersion": team["version"],
        "execution": {
            "roles": team["roles"],
            "description": p["description"],
            "model": team["model"],
            "workflow": team["workflow"],
        },
        "assets": [],
        "operations": [],
        "readers": {},
        "locks": [],
        "candidates": {},
        "noteIds": [],
        "channelVersion": route["version"] if route else None,
        "channelCursor": store.cursor(),
    }
    bids = set()
    mode = "plan"
    if body.handoff:
        handoff.attach(registry, ctx, team, body.handoff)
    for item in body.assets:
        if (
            item.bindingId in bids
            or not item.actions
            or len(set(item.actions)) != len(item.actions)
        ):
            invalid()
        bids.add(item.bindingId)
        for action in sorted(item.actions):
            op, b = operation(registry, ctx, team, item, action)
            ctx["operations"].append(op)
            if not action.endswith(".read"):
                asset = registry.asset(b["assetId"])
                # Serialise aliases of the same backing resource even across projects.
                ctx["locks"].append(asset["adapter"] + ":" + (asset["reference"] or asset["id"]))
            if action == "code.write":
                if mode != "plan":
                    invalid()
                mode = "rehearsal" if b["adapter"] == "sample" else "coding"
        if item.candidate:
            if not item.candidate.strip() or len(item.candidate.encode()) > 32000:
                invalid()
            ctx["candidates"][item.bindingId] = item.candidate
        ctx["assets"].append({"bindingId": item.bindingId, "actions": sorted(item.actions)})
    if body.presentOnMac and mode != "plan":
        invalid()
    if mode == "rehearsal":
        if len(body.assets) != 1:
            invalid()
        ctx["targetId"] = body.assets[0].bindingId
    for note in registry.notes(pid):
        if note["teamId"] in (None, team["id"]) and all(s["id"] in bids for s in note["sources"]):
            ctx["noteIds"].append(note["id"])
    pending = [o for o in ctx["operations"] if o["approval"]]
    if pending:
        ctx.update(status="awaiting_approval", expiresAt=min(o["expiresAt"] for o in pending))
    stamp = execution_key(registry, ctx | {"mode": mode})
    with store.atomic():
        task = store.create(
            actor,
            key,
            pid,
            body.prompt,
            body.source,
            mode,
            body.presentOnMac,
            origin,
            execution_key=stamp,
            context=ctx,
        )
        store.audit(
            actor,
            pid,
            "task.created",
            taskId=task["id"],
            teamId=team["id"],
            mode=mode,
            version=team["version"],
        )
    return task


def allowed(registry, task, *, running=False):
    if task.get("restricted"):
        return False
    if task.get("legacy"):
        return task["project"] == registry.config.project
    try:
        pid, tid = task["projectId"], task["teamId"]
        registry.project(pid, active=running)
        team = registry.team(pid, tid, active=True)
        if ref := task.get("approvalChannel"):
            channel = registry.channel(ref["chat"], ref["topic"])
            user = task["approval"]["actor"].removeprefix("telegram:")
            if (
                channel["version"] != ref["version"]
                or channel["projectId"] != pid
                or channel["teamId"] != tid
                or user not in channel["approvers"]
                or user not in registry.config.telegram_approvers
            ):
                return False
        if ref := task.get("handoff"):
            _, _, receipt = handoff.source(registry, pid, ref["taskId"], ref["operationId"])
            if receipt["digest"] != ref["digest"]:
                return False
        if origin := task.get("telegram"):
            route = registry.channel(origin["chat"], origin["topic"])
            user = task["owner"].removeprefix("telegram:")
            if (
                route["projectId"] != pid
                or route["teamId"] != tid
                or user not in route["users"]
                or route["version"] != task["channelVersion"]
                or user not in registry.config.telegram_users
            ):
                return False
        for op in task["operations"]:
            _, roles, stamp = eligible(registry, team, op["bindingId"], op["action"])
            if stamp != op["policyVersion"] or not any(
                r["roleId"] == op["roleId"] and r["approval"] == op["approval"] for r in roles
            ):
                return False
        if task.get("noteIds") and not set(task["noteIds"]) <= {
            n["id"] for n in registry.notes(pid)
        }:
            return False
        return True
    except (HTTPException, Conflict):
        return False


def mac_view(registry, task):
    if not allowed(registry, task):
        fields = {
            "id",
            "runId",
            "project",
            "projectId",
            "teamId",
            "source",
            "mode",
            "createdAt",
            "updatedAt",
            "seq",
            "status",
            "legacy",
        }
        return {k: v for k, v in task.items() if k in fields} | {
            "restricted": True,
            "prompt": "",
            "output": "",
            "steps": [],
            "error": "ACCESS_REVOKED",
        }
    return {k: v for k, v in task.items() if k not in PRIVATE_FIELDS}


def require_current(registry, task):
    if not task or not allowed(registry, task, running=True):
        raise ToolFailure("ACCESS_REVOKED")
    if execution_key(registry, task) != task["executionKey"]:
        raise ToolFailure("CONFIG_CHANGED")


def choose(registry, task, actor, request_id, body, route=None):
    from .release import decide

    store = registry.store
    if not allowed(registry, task, running=True):
        hidden()
    if task.get("artifact", {}).get("approvalId") == request_id:
        if not body.commit or not body.environment:
            raise Conflict("Release binding missing")
        proof = {
            "approvalId": request_id,
            "decision": body.decision,
            "digest": body.digest,
            "commit": body.commit,
            "environment": body.environment,
        }
        previous = task.get("revocation") or task.get("approval") or {}
        if previous.get("actor") == actor and all(previous.get(k) == v for k, v in proof.items()):
            return task
        if task["status"] in {"approved", "awaiting_approval"} and task["expiresAt"] <= time():
            store.update(task["id"], status="expired")
            raise Conflict("Approval expired")
        with store.atomic():
            result = decide(run_config(registry, task), store, task, actor, proof)
            if route and body.decision == "approve":
                result = store.update(
                    task["id"], approvalChannel={k: route[k] for k in ("chat", "topic", "version")}
                )
            store.audit(
                actor,
                task["projectId"],
                "release." + body.decision,
                taskId=task["id"],
                requestId=request_id,
            )
        return result
    operations = task.get("operations", [])
    op = next((o for o in operations if o["id"] == request_id and o["approval"]), None)
    if not op:
        hidden()
    if actor != "mac":
        denied()
    if body.digest != op["digest"] or body.commit or body.environment:
        raise Conflict("Operation binding changed")
    decision = {"approve": "approved", "reject": "rejected", "revoke": "revoked"}[body.decision]
    if op.get("decision") == body.decision and op.get("actor") == actor:
        return task
    revoke = decision == "revoked"
    if (not revoke and (task["status"] != "awaiting_approval" or op["state"] != "pending")) or (
        revoke
        and (op["state"] != "approved" or task["status"] not in {"awaiting_approval", "queued"})
    ):
        raise Conflict("Operation no longer pending")
    if time() >= op["expiresAt"]:
        store.update(task["id"], status="expired")
        raise Conflict("Approval expired")
    op.update(state=decision, actor=actor, decision=body.decision, decidedAt=now())
    status = decision
    if decision == "approved":
        status = "queued" if all(o["state"] != "pending" for o in operations) else None
    with store.atomic():
        result = store.update(
            task["id"], status=status, operations=operations, expected=task["status"]
        )
        store.audit(
            actor,
            task["projectId"],
            "operation." + body.decision,
            taskId=task["id"],
            teamId=task["teamId"],
            requestId=request_id,
            bindingId=op["bindingId"],
            policyVersion=op["policyVersion"],
        )
    return result


def consume(registry, task_id, request_id):
    """Atomically spend one operation on the stored target. No caller-supplied role or path."""
    store = registry.store
    with store.atomic():
        task = store.get(task_id)
        require_current(registry, task)
        op = next(o for o in task["operations"] if o["id"] == request_id)
        if task["status"] != "planning" or op["state"] != (
            "approved" if op["approval"] else "ready"
        ):
            raise ToolFailure("ACCESS_REVOKED")
        if op["approval"] and time() >= op["expiresAt"]:
            raise ToolFailure("APPROVAL_EXPIRED")
        op.update(state="consumed", consumedAt=now())
        store.update(task_id, operations=task["operations"])
        store.audit(
            task["owner"],
            task["projectId"],
            "operation.consumed",
            taskId=task_id,
            teamId=task["teamId"],
            roleId=op["roleId"],
            bindingId=op["bindingId"],
            operation=op["action"],
            requestId=request_id,
            policyVersion=op["policyVersion"],
        )
    return op
