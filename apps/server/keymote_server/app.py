import asyncio
import fcntl
import shutil
import sqlite3
from contextlib import asynccontextmanager, closing
from secrets import compare_digest
from time import time
from typing import Annotated, Literal

from fastapi import Depends, FastAPI, Header, HTTPException, Query, Request
from fastapi.exceptions import RequestValidationError
from fastapi.responses import HTMLResponse, JSONResponse, StreamingResponse
from pydantic import BaseModel, ConfigDict, Field

from .config import Settings
from .demo import initialize_demo
from .project_routes import management
from .registry import Registry
from .store import TERMINAL, Conflict, Store, encode
from .task_policy import allowed, mac_view
from .task_routes import execution_routes
from .worker import Worker, demo_plan


class Input(BaseModel):
    model_config = ConfigDict(extra="forbid", str_strip_whitespace=True)


class Approval(Input):
    approvalId: str
    decision: Literal["approve", "reject", "revoke"]
    digest: str
    commit: str
    environment: str


class ToolResult(Input):
    callId: str
    result: Literal["shown", "declined"]


class TelegramOrigin(Input):
    chat: int
    message: int = Field(gt=0)
    topic: int = Field(ge=0, default=0)


class Submission(Input):
    telegram: TelegramOrigin | None = None
    presentOnMac: bool = False
    project: str = Field(min_length=1, max_length=100)
    prompt: str = Field(min_length=1, max_length=8000)
    source: Literal["mac", "voice", "telegram"] = "mac"


def create_app(config: Settings | None = None, planner=None):
    config = config or Settings.from_env()
    if config.engine == "crew":
        from .crew import plan

        planner = planner or plan

    @asynccontextmanager
    async def lifespan(app):
        config.root.mkdir(mode=0o700, parents=True, exist_ok=True)
        with (config.root / "server.lock").open("a") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            store = Store(config.root / "tasks.sqlite3", config.project, config.workflow)
            with closing(store.db):
                app.state.store = store
                app.state.registry = Registry(store, config)
                store.recover()
                initialize_demo(app.state.registry)
                worker = Worker(store, config, planner or demo_plan, app.state.registry)
                app.state.worker = worker
                runners = [
                    asyncio.create_task(worker.run()),
                    asyncio.create_task(worker.expirations()),
                ]
                app.state.runners = runners
                try:
                    yield
                finally:
                    for runner in runners:
                        runner.cancel()
                    await asyncio.gather(*runners, return_exceptions=True)

    app = FastAPI(
        title="Keymote Agent Server",
        lifespan=lifespan,
        docs_url=None,
        redoc_url=None,
        openapi_url=None,
    )

    @app.exception_handler(Conflict)
    async def conflict(request, exc):
        return JSONResponse({"detail": str(exc)}, status_code=409)

    @app.exception_handler(RequestValidationError)
    async def invalid(request, exc):
        return JSONResponse({"detail": "Invalid request"}, status_code=422)

    @app.exception_handler(sqlite3.Error)
    async def unavailable(request, exc):
        if isinstance(exc, sqlite3.IntegrityError):
            return JSONResponse({"detail": "Duplicate or invalid reference"}, status_code=409)
        full = getattr(exc, "sqlite_errorcode", None) == sqlite3.SQLITE_FULL
        return JSONResponse({"detail": "Storage unavailable"}, status_code=507 if full else 503)

    def check_worker():
        if any(runner.done() for runner in app.state.runners):
            raise HTTPException(503, "Worker unavailable")

    def identity(request: Request):
        if request.method in {"POST", "PUT", "PATCH", "DELETE"}:
            check_worker()
        if (
            request.url.path.startswith("/v1/")
            and request.url.path != "/v1/info"
            and not app.state.store.legacy(config.project)
        ):
            raise HTTPException(403, "Legacy project unavailable")
        authorization = request.headers.get("authorization", "").encode()
        if compare_digest(authorization, f"Bearer {config.token}".encode()):
            return "mac"
        if config.gateway_token and compare_digest(
            authorization, f"Bearer {config.gateway_token}".encode()
        ):
            user = request.headers.get("x-telegram-user")
            if not user:
                return "gateway"
            if user in config.telegram_users:
                return f"telegram:{user}"
            raise HTTPException(403, "User not authorized")
        raise HTTPException(401, "Invalid credentials", headers={"WWW-Authenticate": "Bearer"})

    def mac_only(request: Request):
        if identity(request) != "mac":
            raise HTTPException(403, "Mac only")

    management(app, mac_only)

    if config.diagnostics:
        from .crew import register_diagnostics

        register_diagnostics(app, config.model, [Depends(mac_only)])

    def visible(actor, task):
        # The gateway needs routing and approval fields, never prompts, diffs or CLI sessions.
        if actor == "mac":
            return task
        fields = ("id", "seq", "project", "status", "telegram", "expiresAt", "owner", "runId")
        item = {k: task[k] for k in fields if k in task}
        if "reviews" in task and task["reviews"]:
            item["reviewOutcome"] = (
                "passed" if task["reviews"][-1]["approved"] else "changes_requested"
            )
        if "deployment" in task:
            item["rolledBack"] = task["deployment"]["status"] == "rolled_back"
        if "artifact" in task:
            item["artifact"] = {
                k: task["artifact"][k] for k in ("approvalId", "digest", "commit", "environment")
            }
            if task["mode"] == "rehearsal" and "validation" in task:
                item["validationPassed"] = task["validation"]["exitCode"] == 0
        return item

    execution_routes(app, identity, visible)

    def require_task(task_id):
        task = app.state.store.get(task_id)
        if (
            not task
            or not task.get("legacy")
            or task["project"] != config.project
            or not app.state.store.legacy(config.project)
        ):
            raise HTTPException(404, "Unknown task")
        return task

    @app.get("/healthz")
    async def health():
        return {"ok": True}

    @app.get("/readyz")
    async def ready():
        app.state.store.db.execute("SELECT 1 FROM tasks LIMIT 1")
        check_worker()
        return {"ok": True}

    @app.get("/v1/info")
    async def info(request: Request):
        identity(request)
        return {
            "version": 1,
            "serverId": app.state.store.server_id,
            "capabilities": ["projects.v2"],
            "project": config.project,
            "engine": config.engine,
            "offline": config.workflow != "coding"
            and (config.engine == "demo" or config.model in {"offline", "apple-local"}),
            "onDevice": config.engine == "crew" and config.model == "apple-local",
            "workflow": config.workflow,
        }

    @app.get("/v1/metrics")
    async def metrics(request: Request, after: int | None = Query(None, ge=0, le=2**63 - 1)):
        mac_only(request)
        result = app.state.store.metrics(config.project, after)
        result["diskFreeBytes"] = shutil.disk_usage(config.root).free
        return result

    @app.post("/v1/tasks", status_code=202)
    async def create(
        request: Request,
        body: Submission,
        idempotency_key: Annotated[
            str, Header(min_length=1, max_length=128, pattern=r"^[a-zA-Z0-9._:-]+$")
        ],
    ):
        actor = identity(request)
        if (
            body.project != config.project
            or actor == "gateway"
            or (body.telegram is not None and body.source != "telegram")
            or (body.presentOnMac and (actor != "mac" or config.workflow != "plan"))
            or ((body.source == "telegram") != actor.startswith("telegram:"))
        ):
            raise HTTPException(403, "Invalid source or project")
        task = app.state.store.create(
            actor,
            idempotency_key,
            body.project,
            body.prompt,
            body.source,
            config.workflow,
            body.presentOnMac,
            body.telegram.model_dump() if body.telegram else None,
            execution_key=config.execution_key,
        )
        return visible(actor, task)

    @app.get("/v1/tasks")
    async def listing(
        request: Request,
        before: int | None = Query(None, ge=1, le=2**63 - 1),
        limit: int = Query(50, ge=1, le=100),
        status: str | None = None,
        prefix: str | None = Query(None, pattern="^[0-9a-f]{8,32}$"),
    ):
        actor = identity(request)
        page = app.state.store.list_tasks(config.project, before, limit, status, prefix)
        page["items"] = [visible(actor, task) for task in page["items"]]
        return page

    @app.get("/v1/tasks/{task_id}")
    async def snapshot(request: Request, task_id: str):
        actor = identity(request)
        return visible(actor, require_task(task_id))

    @app.post("/v1/tasks/{task_id}/cancel")
    async def cancel(request: Request, task_id: str):
        actor = identity(request)
        task = require_task(task_id)
        if actor not in ("mac", task["owner"]):
            raise HTTPException(403, "Not allowed to cancel")
        return visible(actor, app.state.worker.cancel(task))

    @app.get("/v1/previews/{task_id}/{approval_id}")
    async def preview(task_id: str, approval_id: str):
        # Short-lived capability scoped to the non-sensitive rehearsal page.
        from .deployer import Refused, read_artifact

        task = require_task(task_id)
        if (
            config.workflow != "rehearsal"
            or task["mode"] != "rehearsal"
            or task["status"] != "awaiting_approval"
            or task["expiresAt"] <= time()
            or not compare_digest(task["artifact"]["approvalId"].encode(), approval_id.encode())
        ):
            raise HTTPException(404, "Preview unavailable")
        try:
            data = read_artifact(config.root, task)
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

    @app.post("/v1/tasks/{task_id}/approvals")
    async def approval(request: Request, task_id: str, body: Approval):
        from .release import decide

        actor = identity(request)
        if actor != "mac" and actor not in {f"telegram:{u}" for u in config.telegram_approvers}:
            raise HTTPException(403, "Not an approver")
        return visible(
            actor, decide(config, app.state.store, require_task(task_id), actor, body.model_dump())
        )

    @app.post("/v1/tasks/{task_id}/tool-results")
    async def tool_result(request: Request, task_id: str, body: ToolResult):
        mac_only(request)
        task = require_task(task_id)
        return record_tool(task, body)

    @app.post("/v2/projects/{pid}/tasks/{task_id}/tool-results")
    async def project_tool(request: Request, pid: str, task_id: str, body: ToolResult):
        mac_only(request)
        task = app.state.store.get(task_id)
        if (
            not task
            or task["projectId"] != pid
            or not allowed(app.state.registry, task, running=True)
        ):
            raise HTTPException(404, "Unknown task")
        return mac_view(app.state.registry, record_tool(task, body))

    def record_tool(task, body):
        task_id = task["id"]
        call = task.get("tool")
        if (
            not call
            or call["id"] != body.callId
            or call["name"] != "show_task"
            or call["target"] != "mac"
        ):
            raise Conflict("Unknown tool call")
        if task.get("toolResult") == body.result:
            return task
        if task["expiresAt"] <= time():
            raise Conflict("Tool call expired")
        store = app.state.store
        store.update(
            task_id,
            expected="awaiting_device",
            status="finishing",
            toolResult=body.result,
            event={
                "type": "TOOL_CALL_RESULT",
                "toolCallId": body.callId,
                "messageId": body.callId,
                "content": body.result,
                "role": "tool",
            },
        )
        return store.update(
            task_id,
            status="succeeded",
            event={"type": "RUN_FINISHED", "threadId": task_id, "runId": task["runId"]},
        )

    def subscribe(request, task_id, after):
        actor = identity(request)
        if task_id:
            require_task(task_id)
        try:
            start = int(request.headers.get("last-event-id", after))
            if not 0 <= start < 2**63:
                raise ValueError
        except ValueError:
            raise HTTPException(400, "Invalid event cursor")
        store = app.state.store

        async def stream():
            cursor = start
            while True:
                if not store.legacy(config.project):
                    return
                signal = store.changed
                page = store.events(config.project, task_id, cursor)
                if page:
                    for entry in page:
                        cursor = entry["seq" if task_id else "id"]
                        if actor != "mac":
                            ev = entry["event"]
                            if (
                                ev["type"] not in ("RUN_STARTED", "RUN_FINISHED", "RUN_ERROR")
                                and ev.get("name") != "task.status"
                            ):
                                continue
                        yield f"id: {cursor}\ndata: {encode(entry)}\n\n"
                    continue
                if task_id and require_task(task_id)["status"] in TERMINAL:
                    return
                try:
                    await asyncio.wait_for(signal.wait(), timeout=10)
                except TimeoutError:
                    yield ": keep-alive\n\n"

        return StreamingResponse(
            stream(),
            media_type="text/event-stream",
            headers={"Cache-Control": "no-store", "X-Accel-Buffering": "no"},
        )

    @app.get("/v1/tasks/{task_id}/events")
    async def events(request: Request, task_id: str, after: int = 0):
        return subscribe(request, task_id, after)

    @app.get("/v1/events")
    async def global_events(request: Request, after: int = 0):
        return subscribe(request, None, after)

    return app
