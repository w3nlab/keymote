"""Manual, one-hop document handoff within one project.

An input is a specific server-produced document. Supplying an ID never gives
the recipient access to the source task, source files, tools, or conversation.
"""

from fastapi import HTTPException

from .assets import denied, digest, hidden
from .deployer import run_directory
from .store import Conflict
from .tools import ToolFailure


def source(registry, pid, task_id, operation_id):
    from .task_policy import allowed

    task = registry.store.get(task_id)
    if (
        not task
        or task["projectId"] != pid
        or task["status"] != "succeeded"
        or task.get("legacy")
        or task.get("handoff")
        or not allowed(registry, task)
    ):
        hidden()
    op = next(
        (
            r
            for r in task["operations"]
            if r["id"] == operation_id
            and r["action"] == "document.write"
            and r["state"] == "consumed"
        ),
        None,
    )
    receipt = next(
        (
            r
            for r in task.get("toolReceipts", [])
            if r["id"] == operation_id and r["result"] == "draft"
        ),
        None,
    )
    if not op or not receipt:
        hidden()
    return task, op, receipt


def read_draft(registry, task, receipt):
    path = run_directory(registry.store.root, task) / "artifacts" / (receipt["id"] + ".txt")
    try:
        if (
            path.resolve() != path
            or not path.is_file()
            or path.stat().st_size != receipt["bytes"]
            or receipt["bytes"] > 120000
        ):
            raise ToolFailure("ARTIFACT_CHANGED")
        text = path.read_bytes().decode()
    except (OSError, UnicodeError) as exc:
        raise ToolFailure("ARTIFACT_CHANGED") from exc
    if receipt["digest"] != digest(text):
        raise ToolFailure("ARTIFACT_CHANGED")
    return text


def permission_plan(registry, task, output, team):
    from .task_policy import eligible

    if team["legacy"] or not team["enabled"] or team["id"] == task["teamId"]:
        denied()
    # A team-only note cannot be passed on, even via an otherwise readable output.
    if any(n["teamId"] and n["id"] in task["noteIds"] for n in registry.notes(task["projectId"])):
        denied()
    required = {
        o["bindingId"]: o["action"] for o in task["operations"] if o["action"].endswith(".read")
    }
    required[output["bindingId"]] = "document.read"
    eligible_roles = {r["id"] for r in team["roles"]}
    grants = {}
    for bid, action in required.items():
        _, matches, _ = eligible(registry, team, bid, action)
        grants[bid] = {m["roleId"]: m for m in matches}
        eligible_roles.intersection_update(grants[bid])
    # A set of individually authorized roles is insufficient. One role must be
    # entitled to the whole deliverable and all its sources.
    chosen = next((r["id"] for r in team["roles"] if r["id"] in eligible_roles), None)
    if not chosen:
        denied()
    return required, chosen, any(r[chosen]["approval"] for r in grants.values())


def preview(registry, pid, task_id, operation_id):
    task, op, receipt = source(registry, pid, task_id, operation_id)
    try:
        text = read_draft(registry, task, receipt)
    except ToolFailure as exc:
        raise Conflict("Draft changed") from exc
    teams = []
    if not registry.project(pid)["archived"]:
        for team in registry.summary(pid)["teams"]:
            try:
                _, _, approval = permission_plan(registry, task, op, team)
            except (HTTPException, Conflict):
                continue
            teams.append({"id": team["id"], "name": team["name"], "approval": approval})
    return {"content": text, "digest": receipt["digest"], "recipients": teams}


def attach(registry, context, team, request):
    from .project_models import Selection
    from .task_policy import operation

    task, op, receipt = source(registry, context["projectId"], request.taskId, request.operationId)
    if request.digest != receipt["digest"]:
        raise Conflict("Draft changed")
    required, role, _ = permission_plan(registry, task, op, team)
    context["handoff"] = request.model_dump()
    context["handoffTeamId"] = task["teamId"]
    for bid, action in required.items():
        item = Selection(bindingId=bid, actions=[action])
        check, _ = operation(registry, context, team, item, action, role_id=role)
        context["operations"].append(check)
        context["assets"].append({"bindingId": bid, "actions": [action]})


def receive(registry, task):
    from .task_policy import consume

    ref = task["handoff"]
    upstream, op, receipt = source(registry, task["projectId"], ref["taskId"], ref["operationId"])
    if receipt["digest"] != ref["digest"]:
        raise ToolFailure("ARTIFACT_CHANGED")
    receipts = []
    with registry.store.atomic():
        for check in task["operations"]:
            consume(registry, task["id"], check["id"])
            receipts.append({"id": check["id"], "action": check["action"], "result": "handoff"})
    text = read_draft(registry, upstream, receipt)
    return op["bindingId"], {"name": op["name"], "scope": op["scope"], "content": text}, receipts
