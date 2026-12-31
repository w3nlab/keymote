"""Provision the local example once, using the same assets and grants as the app."""

from .project_models import (
    AssetCreate,
    BindingCreate,
    Grant,
    GrantChange,
    ProjectCreate,
    TeamCreate,
)
from .registry import instantiate_definition
from .store import encode

DESCRIPTION = (
    "本机离线示例。开发团队可在「版本页源码」选择「创建候选提交」，"
    "演练给 index.html 添加版本号 1.0。运营团队可申请读取报表，运维团队可申请模拟巡检。"
)


def unused_name(name, taken):
    """Never reuse a user's team or global asset, even when its name matches."""
    candidate = name
    suffix = 2
    while candidate.casefold() in taken:
        candidate = f"{name} ({suffix})"
        suffix += 1
    taken.add(candidate.casefold())
    return candidate


def initialize_demo(registry):
    if registry.config.project != "demo":
        return
    db = registry.db
    with registry.store.atomic():
        previous = registry.store.legacy("demo")
        if previous:
            pid, team_id = previous
            project = registry.summary(pid)
            if project["name"] != "demo" or project["active"]:
                return
            # Keep identities and task snapshots, but retire the old implicit workflow.
            db.execute(
                "UPDATE projects SET legacy_key=NULL, description=? WHERE id=?",
                (project["description"] or DESCRIPTION, pid),
            )
        else:
            # Renames, archiving, edits and revocations must survive every restart.
            # A v1 import can also contain unrelated archived legacy projects.
            if db.execute(
                """SELECT 1 FROM projects WHERE legacy_key IS NULL OR archived=0
                   OR legacy_key='demo' OR name='demo'"""
            ).fetchone():
                return
            pid = registry.create_project(ProjectCreate(name="demo", description=DESCRIPTION))["id"]
            team_id = None

        team_names = {t["name"].casefold() for t in registry.teams(pid)}
        templates = {t["name"]: t["id"] for t in registry.templates()}

        def team(name, template, existing=None):
            name = unused_name(name, team_names)
            source = templates[template]
            if existing is None:
                body = TeamCreate(name=name, templateId=source, templateVersion=1)
                return registry.instantiate(pid, body, model="offline")["id"]
            definition = instantiate_definition(registry.template(source, 1))
            definition["model"] = "offline"
            db.execute(
                """UPDATE teams SET name=?, legacy=0, version=version+1,
                   template_id=?, template_version=1, definition=?
                   WHERE project_id=? AND id=? AND legacy=1""",
                (name, source, encode(definition), pid, existing),
            )
            registry.changed(pid, "team.updated", teamId=existing, templateId=source)
            return existing

        development = team("开发团队", "本地版本演练", team_id)
        editorial = team("运营团队", "内容运营")
        operations = team("运维团队", "系统运维")

        asset_names = {r[0].casefold() for r in db.execute("SELECT name FROM assets")}

        def bind(name, kind, adapter, scope, actions, *, content="", approval=False):
            asset = registry.add_asset(
                AssetCreate(
                    name=unused_name(name, asset_names), kind=kind, adapter=adapter, content=content
                )
            )
            return registry.bind(
                pid,
                BindingCreate(
                    assetId=asset["id"],
                    scope=scope,
                    allowedActions=actions,
                    approvalActions=actions if approval else [],
                ),
            )["id"]

        code_actions = ["code.read", "code.write"]
        doc_actions = ["document.read", "document.write"]
        code = bind("版本页源码", "repository", "sample", "index.html", code_actions)
        doc = bind(
            "产品说明",
            "document",
            "inline",
            "版本页说明",
            doc_actions,
            content="版本页用于展示当前构建版本。示例验收要求是页面显示 Build version: 1.0。",
        )
        report = bind(
            "运营报表",
            "report",
            "inline",
            "示例周报",
            ["report.read"],
            content="示例数据。本周版本页访问 120 次，上周 100 次，本周收到 8 条反馈。",
            approval=True,
        )
        server = bind("模拟服务器", "server", "simulation", "版本页服务", ["server.check"])
        registry.change_grants(
            pid,
            GrantChange(
                expectedVersion=registry.project(pid)["version"],
                grants=[
                    Grant(teamId=development, bindingId=code, allow=code_actions),
                    Grant(teamId=development, bindingId=doc, allow=["document.read"]),
                    Grant(teamId=development, bindingId=server, deny=["server.check"]),
                    Grant(teamId=editorial, bindingId=doc, allow=doc_actions),
                    Grant(teamId=editorial, bindingId=report, allow=["report.read"]),
                    Grant(teamId=editorial, bindingId=code, deny=code_actions),
                    Grant(teamId=editorial, bindingId=server, deny=["server.check"]),
                    Grant(teamId=operations, bindingId=server, allow=["server.check"]),
                ],
            ),
            preview=False,
        )
