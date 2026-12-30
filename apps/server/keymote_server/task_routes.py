"""One authenticated event stream across all visible projects, with task-local sequencing."""

import asyncio
import json
from secrets import compare_digest
from time import time
from typing import Annotated

from fastapi import APIRouter, Header, HTTPException, Query, Request
from fastapi.responses import HTMLResponse, StreamingResponse

from . import handoff
from .assets import denied, hidden
from .deployer import Refused, read_artifact
from .project_models import Decision, ProjectTask
from .store import Conflict, encode
from .task_policy import allowed, choose, create, mac_view


def channel_access(registry, actor, pid, request, *, task=None, approval=False):
    if actor == "mac":
        registry.project(pid)
        return None
    try:
        chat = int(request.headers.get("x-telegram-chat", ""))
        topic = int(request.headers.get("x-telegram-topic", ""))
        version = int(request.headers.get("x-telegram-binding", ""))
        route = registry.channel(chat, topic)
    except (ValueError, OverflowError):
        hidden()
    if (
        route["projectId"] != pid
        or route["version"] != version
        or registry.project(pid)["archived"]
        or not registry.team(pid, route["teamId"])["enabled"]
    ):
        hidden()
    user = actor.removeprefix("telegram:")
    if actor != "gateway" and user not in route["users"]:
        hidden()
    if approval and (
        user not in route["approvers"] or user not in registry.config.telegram_approvers
    ):
        denied()
    if task:
        origin = task.get("telegram")
        if (
            task["teamId"] != route["teamId"]
            or task.get("channelCursor", -1) < version
            or (origin and (origin["chat"], origin["topic"]) != (chat, topic))
            or not allowed(registry, task)
        ):
            hidden()
    return route


def channel_routes(registry):
    return [
        registry.channel(*r)
        for r in registry.db.execute("""
        SELECT c.chat,c.topic FROM channel_bindings c JOIN projects p ON p.id=c.project_id
        JOIN teams t ON t.id=c.team_id WHERE p.archived=0 AND t.enabled=1 ORDER BY c.chat,c.topic""")
    ]


def stream_item(registry, row, actor):
    pid, tid = row["project_id"], row["team_id"]
    meta = {"id": row["id"], "version": 2, "projectId": pid, "teamId": tid}
    body = json.loads(row["body"])
    if row["task"] is None:
        if actor == "mac":
            return body | meta
        # The gateway only needs a routing refresh, no project metadata.
        if body["event"]["name"] == "access.changed":
            return {
                "version": 2,
                "id": row["id"],
                "event": {"type": "CUSTOM", "name": "access.changed"},
            }
        return None
    task = registry.store.get(row["task"])
    active = allowed(registry, task)
    if actor == "gateway":
        event = body["event"]
        if (
            not active
            or task["legacy"]
            or (
                event["type"] not in {"RUN_STARTED", "RUN_FINISHED", "RUN_ERROR"}
                and event.get("name") != "task.status"
            )
        ):
            return None
        origin = task.get("telegram")
        targets = [
            {"chat": r["chat"], "topic": r["topic"], "version": r["version"]}
            for r in channel_routes(registry)
            if r["projectId"] == pid
            and r["teamId"] == tid
            and r["version"] <= task.get("channelCursor", -1)
            and (not origin or (origin["chat"], origin["topic"]) == (r["chat"], r["topic"]))
        ]
        if not targets:
            return None
        return meta | {
            "taskId": task["id"],
            "seq": body["seq"],
            "status": body["status"],
            "event": {"type": event["type"], "name": event.get("name", "")},
            "targets": targets,
        }
    if not active:
        # Never replay text generated under an obsolete policy.
        body["event"] = {"type": "CUSTOM", "name": "task.updated", "value": "restricted"}
    return body | meta


def subscribe(registry, actor, request, after, once):
    if actor not in ("mac", "gateway"):
        denied()
    store = registry.store
    try:
        cursor = int(request.headers.get("last-event-id", after))
        if not 0 <= cursor < 2**63:
            raise ValueError()
    except ValueError:
        raise HTTPException(400, "Invalid cursor")
    if cursor > store.cursor():
        raise Conflict("Snapshot required")

    async def stream(start):
        last = start
        while True:
            wake = store.changed
            rows = store.db.execute(
                "SELECT * FROM events WHERE id>? ORDER BY id LIMIT 128", (last,)
            ).fetchall()
            for row in rows:
                last = row["id"]
                # Re-evaluate even after yielding an earlier entry in the same batch.
                item = stream_item(registry, row, actor)
                if item:
                    yield f"id: {last}\ndata: {encode(item)}\n\n"
            if rows:
                await asyncio.sleep(0)
                continue
            if once:
                return
            try:
                await asyncio.wait_for(wake.wait(), timeout=10)
            except TimeoutError:
                yield ": keep-alive\n\n"

    return StreamingResponse(
        stream(cursor),
        media_type="text/event-stream",
        headers={"Cache-Control": "no-store", "X-Accel-Buffering": "no"},
    )


def execution_routes(app, identity, visible):
    router = APIRouter(prefix="/v2")
    project = "/projects/{pid}"

    def registry():
        return app.state.registry

    def view(actor, task):
        if actor == "mac":
            return mac_view(registry(), task)
        pid, tid = task["projectId"], task["teamId"]
        return visible(actor, task) | {
            "projectId": pid,
            "teamId": tid,
            "project": registry().project(pid)["name"],
            "teamName": registry().team(pid, tid)["name"],
        }

    def require(request, actor, pid, task_id, approval=False):
        task = registry().store.get(task_id)
        if not task or task["projectId"] != pid:
            hidden()
        channel_access(registry(), actor, pid, request, task=task, approval=approval)
        return task

    @router.get("/events")
    async def events(request: Request, after: int = 0, once: bool = False):
        return subscribe(registry(), identity(request), request, after, once)

    @router.get("/channels")
    async def channels(request: Request):
        if identity(request) != "gateway":
            denied()
        return {"serverId": registry().store.server_id, "bindings": channel_routes(registry())}

    @router.get(project + "/tasks")
    async def listing(
        request: Request,
        pid: str,
        teamId: str | None = None,
        before: int | None = Query(None, ge=1, le=2**63 - 1),
        limit: int = Query(50, ge=1, le=100),
        status: str | None = None,
        prefix: str | None = Query(None, pattern="^[0-9a-f]{8,32}$"),
    ):
        actor = identity(request)
        route = channel_access(registry(), actor, pid, request)
        if route:
            if teamId and teamId != route["teamId"]:
                hidden()
            teamId = route["teamId"]
        if teamId:
            registry().team(pid, teamId)
        page = registry().store.list_tasks(
            pid,
            before,
            limit,
            status,
            prefix,
            v2=True,
            team=teamId,
            origin=(route["chat"], route["topic"], route["version"]) if route else None,
        )
        page["items"] = [
            view(actor, t) for t in page["items"] if not route or allowed(registry(), t)
        ]
        return page

    @router.post(project + "/tasks", status_code=202)
    async def submit(
        request: Request,
        pid: str,
        body: ProjectTask,
        idempotency_key: Annotated[
            str, Header(min_length=1, max_length=128, pattern=r"^[a-zA-Z0-9._:-]+$")
        ],
    ):
        actor = identity(request)
        route = channel_access(registry(), actor, pid, request)
        if route and (
            not body.telegram
            or (route["chat"], route["topic"], route["teamId"])
            != (body.telegram.chat, body.telegram.topic, body.teamId)
        ):
            hidden()
        try:
            return view(actor, create(registry(), pid, actor, body, idempotency_key))
        except HTTPException as exc:
            if exc.status_code in (403, 404) and actor == "mac":
                with registry().store.atomic():
                    registry().store.audit(actor, pid, "task.denied", reason="ROLE_OR_SCOPE")
            raise

    @router.get(project + "/tasks/{task_id}")
    async def snapshot(request: Request, pid: str, task_id: str):
        actor = identity(request)
        return view(actor, require(request, actor, pid, task_id))

    @router.get(project + "/tasks/{task_id}/drafts/{operation_id}")
    async def draft(request: Request, pid: str, task_id: str, operation_id: str):
        if identity(request) != "mac":
            denied()
        return handoff.preview(registry(), pid, task_id, operation_id)

    @router.post(project + "/tasks/{task_id}/cancel")
    async def cancel(request: Request, pid: str, task_id: str):
        actor = identity(request)
        task = require(request, actor, pid, task_id)
        if actor not in ("mac", task["owner"]):
            denied()
        return view(actor, app.state.worker.cancel(task))

    @router.get(project + "/approvals")
    async def pending(request: Request, pid: str):
        actor = identity(request)
        if actor != "mac":
            denied()
        registry().project(pid)
        return [
            view(actor, t)
            for t in registry().store.pending("awaiting_approval")
            if t["projectId"] == pid
        ]

    @router.post(project + "/approvals/{request_id}/decisions")
    async def decide(request: Request, pid: str, request_id: str, body: Decision):
        actor = identity(request)
        task = registry().store.get(body.taskId)
        if not task or task["projectId"] != pid:
            hidden()
        route = channel_access(registry(), actor, pid, request, task=task, approval=True)
        result = choose(registry(), task, actor, request_id, body, route)
        return view(actor, result)

    @router.get(project + "/tasks/{task_id}/previews/{approval_id}")
    async def preview(request: Request, pid: str, task_id: str, approval_id: str):
        actor = identity(request)
        if actor != "mac":
            denied()
        task = require(request, actor, pid, task_id)
        if (
            not allowed(registry(), task, running=True)
            or task["mode"] != "rehearsal"
            or task["status"] != "awaiting_approval"
            or task["expiresAt"] <= time()
            or not compare_digest(
                task.get("artifact", {}).get("approvalId", "").encode(), approval_id.encode()
            )
        ):
            hidden()
        try:
            data = read_artifact(registry().config.root, task)
        except (Refused, OSError) as exc:
            raise Conflict("Artifact changed") from exc
        return HTMLResponse(
            data,
            headers={
                "Cache-Control": "no-store",
                "Referrer-Policy": "no-referrer",
                "Content-Security-Policy": "default-src 'none'; frame-ancestors 'none'; sandbox",
                "X-Content-Type-Options": "nosniff",
            },
        )

    app.include_router(router)
