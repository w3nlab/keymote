"""Authenticated Mac management APIs. No service secrets or raw file targets in responses."""

import json
import shutil

from fastapi import APIRouter, Depends, Query

from .project_models import (
    AssetCreate,
    AssetUpdate,
    BindingCreate,
    BindingUpdate,
    Channel,
    GrantChange,
    Knowledge,
    ProjectCreate,
    ProjectUpdate,
    TeamCreate,
    TeamUpdate,
    TemplateCreate,
    TemplateVersion,
)


def management(app, mac_only):
    router = APIRouter(prefix="/v2", dependencies=[Depends(mac_only)])
    project = "/projects/{pid}"

    def registry():
        return app.state.registry

    @router.get("/bootstrap")
    async def bootstrap():
        return registry().bootstrap()

    @router.get("/projects")
    async def projects():
        return registry().bootstrap()["projects"]

    @router.post("/projects", status_code=201)
    async def create(body: ProjectCreate):
        return registry().create_project(body)

    @router.get(project)
    async def details(pid: str):
        r = registry()
        return r.summary(pid) | {
            "bindings": r.bindings(pid),
            "grants": r.grants(pid),
            "knowledge": r.notes(pid, include_restricted=True),
            "channels": r.channels(pid),
        }

    @router.patch(project)
    async def edit(pid: str, body: ProjectUpdate):
        return registry().edit_project(pid, body)

    @router.get("/team-templates")
    async def templates():
        return registry().templates()

    @router.post("/team-templates", status_code=201)
    async def template(body: TemplateCreate):
        return registry().save_template(body)

    @router.get("/team-templates/{key}/versions/{version}")
    async def read_version(key: str, version: int):
        return registry().template(key, version)

    @router.post("/team-templates/{key}/versions", status_code=201)
    async def version(key: str, body: TemplateVersion):
        return registry().save_template(body, key)

    @router.get(project + "/teams")
    async def teams(pid: str):
        registry().project(pid)
        return registry().teams(pid)

    @router.post(project + "/teams", status_code=201)
    async def instantiate(pid: str, body: TeamCreate):
        return registry().instantiate(pid, body)

    @router.patch(project + "/teams/{tid}")
    async def adjust(pid: str, tid: str, body: TeamUpdate):
        return registry().edit_team(pid, tid, body)

    @router.post(project + "/teams/{tid}/preview")
    async def preview_team(pid: str, tid: str, body: TeamUpdate):
        return registry().edit_team(pid, tid, body, preview=True)

    @router.get("/assets")
    async def assets():
        return registry().assets()

    @router.post("/assets", status_code=201)
    async def new_asset(body: AssetCreate):
        return registry().add_asset(body)

    @router.patch("/assets/{aid}")
    async def update_asset(aid: str, body: AssetUpdate):
        return registry().edit_asset(aid, body)

    @router.post("/assets/{aid}/preview")
    async def asset_preview(aid: str, body: AssetUpdate):
        return registry().edit_asset(aid, body, preview=True)

    @router.get(project + "/assets")
    async def bindings(pid: str):
        return registry().bindings(pid)

    @router.post(project + "/assets", status_code=201)
    async def add_binding(pid: str, body: BindingCreate):
        return registry().bind(pid, body)

    @router.patch(project + "/assets/{bid}")
    async def update_binding(pid: str, bid: str, body: BindingUpdate):
        return registry().edit_binding(pid, bid, body)

    @router.post(project + "/assets/{bid}/preview")
    async def binding_preview(pid: str, bid: str, body: BindingUpdate):
        return registry().edit_binding(pid, bid, body, preview=True)

    @router.get(project + "/grants")
    async def grants(pid: str):
        registry().project(pid)
        return registry().grants(pid)

    @router.post(project + "/grants/preview")
    async def preview(pid: str, body: GrantChange):
        return registry().change_grants(pid, body, True)

    @router.put(project + "/grants")
    async def apply(pid: str, body: GrantChange):
        return registry().change_grants(pid, body, False)

    @router.get(project + "/teams/{tid}/effective-assets")
    async def permitted(pid: str, tid: str):
        return registry().effective_assets(pid, tid)

    @router.post(project + "/knowledge", status_code=201)
    async def record(pid: str, body: Knowledge):
        return registry().add_note(pid, body)

    @router.delete(project + "/knowledge/{key}")
    async def forget(pid: str, key: str):
        return registry().remove_note(pid, key)

    @router.put(project + "/channels")
    async def bind(pid: str, body: Channel):
        return registry().save_channel(pid, body)

    @router.post(project + "/channels/remove")
    async def unbind(pid: str, body: Channel):
        return registry().save_channel(pid, body, remove=True)

    @router.get(project + "/metrics")
    async def metrics(pid: str, after: int | None = Query(None, ge=0, le=2**63 - 1)):
        r = registry()
        r.project(pid)
        return r.store.metrics(pid, after, v2=True) | {
            "diskFreeBytes": shutil.disk_usage(r.store.root).free
        }

    @router.get(project + "/audit")
    async def audit(
        pid: str,
        before: int = Query(2**63 - 1, ge=1, le=2**63 - 1),
        limit: int = Query(100, ge=1, le=200),
    ):
        r = registry()
        r.project(pid)
        return [
            dict(row) | {"details": json.loads(row["details"])}
            for row in r.db.execute(
                "SELECT id,time,actor,action,details FROM audit_log WHERE project_id=? AND id<? ORDER BY id DESC LIMIT ?",
                (pid, before, limit),
            )
        ]

    app.include_router(router)
