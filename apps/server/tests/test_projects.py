"""v2 integration tests. Always a disposable state directory and local models."""

import asyncio
import json
import sqlite3
from contextlib import closing
from dataclasses import replace
from importlib.util import find_spec
from threading import Event
from time import monotonic, sleep
from uuid import uuid4

import pytest
from fastapi.testclient import TestClient

from keymote_server import deployer
from keymote_server.app import create_app
from keymote_server.config import Settings
from keymote_server.store import Store
from keymote_server.tools import git


@pytest.fixture
def cfg(tmp_path):
    files = tmp_path / "public"
    files.mkdir()
    return Settings(
        tmp_path / "state",
        "s" * 32,
        gateway_token="g" * 32,
        telegram_users=("21", "22"),
        telegram_approvers=("22",),
        asset_dir=files,
    )


def client(cfg, planner=None):
    return TestClient(create_app(cfg, planner), headers={"Authorization": "Bearer " + cfg.token})


def post(c, path, data):
    r = c.post("/v2" + path, json=data)
    assert r.is_success, (path, r.text)
    return r.json()


def get(c, path):
    r = c.get("/v2" + path)
    assert r.is_success, (path, r.text)
    return r.json()


def project(c, name="品牌项目"):
    return "/projects/" + post(c, "/projects", {"name": name})["id"]


def team(c, p, name="运营", template="内容运营"):
    t = next(t for t in get(c, "/team-templates") if t["name"] == template)
    return post(
        c, p + "/teams", {"name": name, "templateId": t["id"], "templateVersion": t["version"]}
    )


def asset(c, name="方案", **kw):
    data = {"kind": "document", "adapter": "inline", "content": "独立资料-A"} if not kw else kw
    return post(c, "/assets", {"name": name, **data})


def bind(c, p, a, scope="营销部", approvals=(), actions=None):
    return post(
        c,
        p + "/assets",
        {
            "assetId": a["id"],
            "scope": scope,
            "allowedActions": a["actions"] if actions is None else actions,
            "approvalActions": list(approvals),
        },
    )


def grant(c, p, b, t, actions=None, **kw):
    item = {
        "bindingId": b["id"],
        "teamId": t["id"],
        "allow": actions if actions is not None else b["allowedActions"],
        **kw,
    }
    data = {"expectedVersion": get(c, p)["version"], "grants": [item]}
    view = post(c, p + "/grants/preview", data)
    result = c.put("/v2" + p + "/grants", json=data).raise_for_status().json()
    assert result["affected"] == view["affected"]
    return result


def rights(c, p, t):
    return get(c, p + "/teams/" + t["id"] + "/effective-assets")


def test_mac_registry_and_template_instances(cfg):
    with client(cfg) as c:
        for path in ["/bootstrap", "/projects", "/assets", "/team-templates"]:
            assert (
                c.get(
                    "/v2" + path, headers={"Authorization": "Bearer " + cfg.gateway_token}
                ).status_code
                == 403
            )
            assert c.get("/v2" + path, headers={"Authorization": ""}).status_code == 401
        a, b = project(c, "商城"), project(c)
        assert not get(c, b)["teams"] and not get(c, b)["bindings"]
        first, second = team(c, a), team(c, b)
        assert first["templateId"] == second["templateId"] and first["templateVersion"] == 1
        assert not set(r["id"] for r in first["roles"]) & set(r["id"] for r in second["roles"])
        path = f"{a}/teams/{first['id']}"
        update = {"expectedVersion": 1, "roles": first["roles"] + [{"name": "策划"}]}
        assert len(c.patch("/v2" + path, json=update).raise_for_status().json()["roles"]) == 4
        assert c.patch("/v2" + path, json=update).status_code == 409
        assert get(c, b)["teams"] == [second]
        v2 = post(
            c,
            f"/team-templates/{first['templateId']}/versions",
            {"expectedVersion": 1, "roles": [{"name": "内容主编"}]},
        )
        assert v2["version"] == 2 and get(c, b)["teams"] == [second]
        assert team(c, b, "新团队")["roles"][0]["name"] == "内容主编"
        assert (
            post(c, path + "/preview", {"expectedVersion": 2, "templateVersion": 2})["before"][
                "templateVersion"
            ]
            == 1
        )
        assert get(c, a)["teams"][0]["templateVersion"] == 1
        assert c.post("/v2/projects", json={"name": "商城"}).status_code == 409
        assert c.patch("/v2" + a, json={"expectedVersion": 1, "name": "覆盖"}).status_code == 409
        assert c.patch(
            "/v2" + a, json={"expectedVersion": get(c, a)["version"], "archived": True}
        ).is_success
        assert (
            c.post(
                "/v2" + a + "/teams", json={"name": "新增", "templateId": first["templateId"]}
            ).status_code
            == 409
        )
        assert get(c, a)["archived"]
        server = get(c, "/bootstrap")["serverId"]
    with client(cfg) as c:
        assert get(c, "/bootstrap")["serverId"] == server
        assert get(c, a)["archived"] and get(c, b)["teams"][0] == second


def test_scoped_matrix_and_grant_versions(cfg):
    with client(cfg) as c:
        a, b = project(c, "商城"), project(c)
        dev, ops = team(c, a, "开发", "全栈开发"), team(c, a)
        other = team(c, b)
        shared = asset(c)
        assert "独立资料" not in str(get(c, "/assets"))
        x, y = bind(c, a, shared), bind(c, b, shared)
        assert rights(c, a, dev) == [] and rights(c, a, ops) == []
        grant(
            c,
            a,
            x,
            dev,
            roles=[
                {"roleId": dev["roles"][1]["id"], "allow": x["allowedActions"]},
                {"roleId": dev["roles"][2]["id"], "allow": ["document.read"]},
            ],
        )
        assert [r["action"] for r in rights(c, a, dev)[0]["permissions"]] == [
            "document.read",
            "document.write",
            "document.read",
        ]
        grant(c, a, x, ops, deny=x["allowedActions"])
        assert not rights(c, a, ops) and not rights(c, b, other)
        forged = {"teamId": other["id"], "bindingId": x["id"], "allow": ["document.read"]}
        ok = forged | {"teamId": ops["id"]}
        for payload, code in [
            (forged, 404),
            (ok | {"bindingId": y["id"]}, 404),
            (ok | {"allow": ["code.write"]}, 422),
            (ok | {"roles": [{"roleId": dev["roles"][1]["id"]}]}, 422),
        ]:
            data = {"expectedVersion": get(c, a)["version"], "grants": [ok, payload]}
            if code == 422:
                data["grants"] = [payload]
            assert c.put("/v2" + a + "/grants", json=data).status_code == code
            assert not rights(c, a, ops)
        version = get(c, a)["version"]
        grant(c, a, x, ops, ["document.read"])
        assert (
            c.put(
                "/v2" + a + "/grants", json={"expectedVersion": version, "grants": [ok]}
            ).status_code
            == 409
        )
        assert c.patch(
            "/v2" + a + "/teams/" + ops["id"],
            json={"expectedVersion": 1, "roles": ops["roles"] + [{"name": "新角色"}]},
        ).is_success
        assert "新角色" not in str(rights(c, a, ops))
        assert c.patch(
            "/v2" + a + "/assets/" + x["id"], json={"expectedVersion": 1, "scope": "新范围"}
        ).is_success
        assert not rights(c, a, ops) and not rights(c, a, dev)
        grant(c, b, y, other)
        assert rights(c, b, other)
        assert c.patch(
            "/v2/assets/" + shared["id"], json={"expectedVersion": 1, "enabled": False}
        ).is_success
        assert not rights(c, b, other)
        assert "独立资料" not in str(get(c, a + "/audit"))
        unconnected = asset(c, "线上", kind="server")
        target = bind(c, a, unconnected)
        grant(c, a, target, dev)
        assert not rights(c, a, dev)


def test_review_access_changes_includes_idle_teams_and_scoped_roles(cfg):
    with client(cfg, echo) as c:
        a, b = project(c, "A"), project(c, "B")
        x, y = team(c, a), team(c, b)
        doc = asset(c)
        one, two = bind(c, a, doc), bind(c, b, doc)
        for p, t, item in [(a, x, one), (b, y, two)]:
            grant(c, p, item, t, ["document.read"])
        version = get(c, a)["version"]
        preview = post(
            c, "/assets/" + doc["id"] + "/preview", {"enabled": False, "expectedVersion": 1}
        )
        assert preview["affected"] == []
        assert {row["teamId"] for row in preview["accessChanges"]} == {x["id"], y["id"]}
        assert all(row["before"] and not row["after"] for row in preview["accessChanges"])
        scoped = post(
            c, a + "/assets/" + one["id"] + "/preview", {"scope": "新目标", "expectedVersion": 1}
        )
        assert [r["teamId"] for r in scoped["accessChanges"]] == [x["id"]]
        disabled = post(
            c, a + "/teams/" + x["id"] + "/preview", {"enabled": False, "expectedVersion": 1}
        )
        assert disabled["accessChanges"] == scoped["accessChanges"]
        change = {
            "bindingId": one["id"],
            "teamId": x["id"],
            "allow": ["document.read"],
            "approval": ["document.read"],
        }
        rules = post(c, a + "/grants/preview", {"expectedVersion": version, "grants": [change]})
        edit = rules["accessChanges"][0]
        assert all(not r["approval"] for r in edit["before"])
        assert all(r["approval"] for r in edit["after"])
        assert get(c, a)["version"] == version
        assert rights(c, a, x)[0]["permissions"] == edit["before"]


def test_v1_database_migration_keeps_history_and_fails_atomically(cfg):
    root = cfg.root
    root.mkdir()
    path = root / "tasks.sqlite3"
    with closing(sqlite3.connect(path)) as db:
        db.executescript("""
            CREATE TABLE tasks(ordinal INTEGER PRIMARY KEY,id TEXT UNIQUE,owner TEXT,request_key TEXT,project TEXT,status TEXT,snapshot TEXT,UNIQUE(owner,request_key));
            CREATE TABLE events(id INTEGER PRIMARY KEY AUTOINCREMENT,task TEXT REFERENCES tasks(id),seq INTEGER,project TEXT,body TEXT,UNIQUE(task,seq));
            PRAGMA user_version=1;
        """)
        ident = uuid4().hex
        item = {
            "id": ident,
            "project": "demo",
            "owner": "mac",
            "source": "mac",
            "mode": "plan",
            "seq": 1,
            "prompt": "history",
            "status": "succeeded",
        }
        db.execute(
            "INSERT INTO tasks VALUES(17,?,'mac','k','demo','succeeded',?)",
            (ident, json.dumps(item)),
        )
        db.execute("INSERT INTO events VALUES(41,?,1,'other',?)", (ident, json.dumps({"seq": 1})))
        db.commit()
        with pytest.raises(RuntimeError, match="Incomplete"):
            Store(path)
        assert db.execute("PRAGMA user_version").fetchone()[0] == 1
        assert db.execute("SELECT count(*) FROM events").fetchone()[0] == 1
        db.execute("UPDATE events SET project='demo'")
        db.commit()
    for _ in range(2):
        store = Store(path)
        try:
            assert store.cursor() == 41
            restored = store.create("mac", "k", "demo", "history", "mac", "plan")
            assert restored["id"] == ident and restored["seq"] == 1
            assert store.db.execute("PRAGMA foreign_key_check").fetchall() == []
            assert store.db.execute("PRAGMA user_version").fetchone()[0] == 2
        finally:
            store.db.close()
    backups = list(root.glob("*.bak"))
    assert len(backups) == 2 and all(b.stat().st_mode & 0o077 == 0 for b in backups)
    with closing(sqlite3.connect(backups[-1])) as db:
        assert db.execute("PRAGMA user_version").fetchone()[0] == 1
        assert db.execute("SELECT id FROM tasks").fetchone()[0] == ident


def submit(c, p, t, key=None, prompt="整理材料", assets=None, code=202, **extra):
    r = c.post(
        "/v2" + p + "/tasks",
        headers={"Idempotency-Key": key or uuid4().hex},
        json=dict(teamId=t["id"], prompt=prompt, assets=assets or [], **extra),
    )
    assert r.status_code == code, r.text
    return r.json()


def wait(c, p, task, status="succeeded", seconds=10):
    end = monotonic() + seconds
    while monotonic() < end:
        current = get(c, p + "/tasks/" + task["id"])
        if current["status"] == status:
            return current
        if current["status"] in {
            "failed",
            "cancelled",
            "succeeded",
            "needs_attention",
            "revoked",
            "expired",
        }:
            break
        sleep(0.01)
    pytest.fail(str(current)[:1400])


def select(b, *actions):
    return {"bindingId": b["id"], "actions": list(actions or b["allowedActions"])}


def event_page(c, after=0, headers=None):
    response = c.get(
        f"/v2/events?once=true&after={after}", headers=headers or {}
    ).raise_for_status()
    return [json.loads(line[5:]) for line in response.text.splitlines() if line.startswith("data:")]


async def echo(prompt, model):
    context = json.loads(prompt)
    yield context["role"] + " / " + context["request"]
    for v in context["materials"]:
        yield v["content"]


def test_submission_privileges_notes_and_backwards_compatibility(cfg):
    cfg = replace(cfg, project="v1-test")
    seen = []

    async def spy(prompt, model):
        seen.append(json.loads(prompt))
        async for part in echo(prompt, model):
            yield part

    with client(cfg, spy) as c:
        info = c.get("/v1/info").json()
        assert info["version"] == 1 and "projects.v2" in info["capabilities"]
        a, b = project(c, "A"), project(c, "B")
        dev = team(c, a, "开发", "全栈开发")
        ops = team(c, a)
        other = team(c, b)
        x = bind(c, a, asset(c))
        grant(
            c,
            a,
            x,
            dev,
            ["document.read"],
            roles=[{"roleId": dev["roles"][1]["id"], "allow": ["document.read"]}],
        )
        post(
            c,
            a + "/knowledge",
            {
                "title": "研发",
                "content": "项目A团队限定",
                "teamId": dev["id"],
                "sources": [x["id"]],
            },
        )
        post(c, b + "/knowledge", {"title": "测试", "content": "项目B独立笔记"})
        picked = [select(x, "document.read")]
        assert not rights(c, a, ops)
        for p, t, code in [(b, dev, 404), (b, other, 404), (a, ops, 403)]:
            submit(c, p, t, assets=picked, code=code)
        submit(c, a, dev, assets=[select(x, "document.write")], code=403)
        submit(c, a, dev, assets=picked, roleId=dev["roles"][1]["id"], code=422)
        req = submit(c, a, dev, "k", assets=picked)
        assert "execution" not in req and "独立资料" not in str(req)
        result = wait(c, a, req)
        assert "独立资料-A" in result["output"]
        assert "独立资料-A" in json.dumps(seen[1], ensure_ascii=False) and len(seen) == 3
        assert "项目A团队限定" in str(seen[1])
        assert "独立资料-A" not in str(seen[0]) + str(seen[2]) and not seen[2]["notes"]
        assert "项目B独立笔记" not in str(seen)
        assert c.get("/v1/tasks/" + result["id"]).status_code == 404
        assert c.get("/v2" + b + "/tasks/" + result["id"]).status_code == 404
        assert submit(c, a, dev, "k", assets=picked)["id"] == req["id"]
        submit(c, a, dev, "k", prompt="changed", assets=picked, code=409)
        wait(c, a, submit(c, a, ops, "k"))
        wait(c, b, submit(c, b, other, "k"))
        assert not seen[3]["materials"] and "项目A团队限定" not in str(seen[3:])
        assert "项目B独立笔记" in str(seen[-1])
        assert not list(cfg.root.rglob(".git"))
        assert get(c, a + "/metrics")["tasks"] == 2
        default = get(c, "/bootstrap")["projects"][0]
        p = "/projects/" + default["id"]
        wait(c, p, submit(c, p, team(c, p), "k"))
        assert c.get("/v1/tasks").json()["items"] == []
        assert c.get("/v1/metrics").json()["tasks"] == 0


def test_interleaved_events_and_concurrent_cancellation(cfg):
    released = Event()

    async def slow(prompt, model):
        yield "始"
        while not released.is_set():
            await asyncio.sleep(0.01)
        yield "终"

    with client(cfg, slow) as c:
        a, b = project(c, "A"), project(c, "B")
        x, y = team(c, a), team(c, b)
        start = get(c, "/bootstrap")["cursor"]
        one = submit(c, a, x)
        two = submit(c, b, y)
        wait(c, a, one, "planning")
        wait(c, b, two, "planning")
        assert sum(p["active"] for p in get(c, "/bootstrap")["projects"]) == 2
        early = event_page(c, start)
        assert {event["teamId"] for event in early} == {x["id"], y["id"]}
        c.post("/v2" + a + "/tasks/" + one["id"] + "/cancel").raise_for_status()
        released.set()
        wait(c, a, one, "cancelled")
        wait(c, b, two)
        later = event_page(c, headers={"Last-Event-ID": str(early[-1]["id"])})
        all_events = event_page(c, start)
        assert early + later == all_events
        for task in (one, two):
            seq = [e["seq"] for e in all_events if e["taskId"] == task["id"]]
            assert seq == list(range(1, len(seq) + 1))
        assert c.get("/v2/events?once=true&after=-1").status_code == 400
        assert c.get("/v2/events?once=true&after=99999999").status_code == 409


def test_changed_note_sources_hide_text_and_prevent_reuse(cfg):
    used = []

    async def planner(prompt, model):
        used.extend(json.loads(prompt)["notes"])
        yield "done"

    with client(cfg, planner) as c:
        a, b = project(c, "A"), project(c, "B")
        x, y = team(c, a), team(c, b)
        original = asset(c)
        one, two = bind(c, a, original), bind(c, b, original)
        for path, team_row, binding in [(a, x, one), (b, y, two)]:
            grant(c, path, binding, team_row)
            post(
                c,
                path + "/knowledge",
                {"title": "机密摘要", "content": "内部活动", "sources": [binding["id"]]},
            )
        wait(c, a, submit(c, a, x, assets=[select(one, "document.read")]))
        assert used and used[0]["content"] == "内部活动"
        used.clear()
        c.patch(
            "/v2" + a + "/assets/" + one["id"], json={"expectedVersion": 1, "scope": "变更"}
        ).raise_for_status()
        note = get(c, a)["knowledge"][0]
        assert note["restricted"] and not note["content"] and not note["title"]
        assert get(c, b)["knowledge"][0]["content"] == "内部活动"
        grant(c, a, one, x)
        wait(c, a, submit(c, a, x, assets=[select(one, "document.read")]))
        assert not used
        c.patch(
            "/v2/assets/" + original["id"], json={"expectedVersion": 1, "enabled": False}
        ).raise_for_status()
        assert "内部活动" not in str(get(c, b)) and get(c, b)["knowledge"][0]["restricted"]
        c.delete("/v2" + a + "/knowledge/" + note["id"]).raise_for_status()
        assert get(c, a)["knowledge"] == []


def test_project_pagination_keeps_team_filter_on_interleaved_writes(cfg):
    with client(cfg, echo) as c:
        a, b = project(c, "A"), project(c, "B")
        x, y, z = team(c, a), team(c, b), team(c, a, "策划")
        ids = []
        for _ in range(4):
            ids.append(submit(c, a, x)["id"])
            submit(c, b, y)
            submit(c, a, z)
        url = a + "/tasks?limit=2&teamId=" + x["id"]
        page = get(c, url)
        assert [r["id"] for r in page["items"]] == ids[3:1:-1]
        assert c.get("/v2" + b + "/tasks?teamId=" + x["id"]).status_code == 404
        latest = submit(c, a, x)
        more = get(c, url + "&before=" + str(page["next"]))
        assert [r["id"] for r in more["items"]] == ids[1::-1]
        assert more["next"] is None and more["cursor"] > page["cursor"]
        assert get(c, url)["items"][0]["id"] == latest["id"]
        wait(c, a, latest)


def test_shared_write_lock_and_grant_revocation_during_inference(cfg):
    entered = Event()
    release = Event()

    async def slow(prompt, model):
        if json.loads(prompt)["request"] == "first":
            yield "sensitive"
            entered.set()
            while not release.is_set():
                await asyncio.sleep(0.01)
        yield "done"

    with client(cfg, slow) as c:
        a, b = project(c, "A"), project(c, "B")
        x, y = team(c, a), team(c, b)
        shared = asset(c)
        one, two = bind(c, a, shared), bind(c, b, shared)
        grant(c, a, one, x)
        grant(c, b, two, y)
        start = get(c, "/bootstrap")["cursor"]
        first = submit(c, a, x, prompt="first", assets=[select(one)])
        assert entered.wait(3)
        second = submit(c, b, y, prompt="second", assets=[select(two)])
        sleep(0.08)
        assert get(c, b + "/tasks/" + second["id"])["status"] == "queued"
        changed = grant(c, a, one, x, [])
        assert [item["taskId"] for item in changed["affected"]] == [first["id"]]
        assert wait(c, a, first, "revoked")["restricted"]
        release.set()
        done = wait(c, b, second)
        assert any(r["result"] == "draft" for r in done["toolReceipts"])
        assert "sensitive" not in str(event_page(c, start))
        assert "sensitive" not in str(get(c, a + "/tasks"))
        assert rights(c, b, y) and not rights(c, a, x)
        assert c.patch(
            "/v2" + b + "/assets/" + two["id"], json={"expectedVersion": 1, "active": False}
        ).is_success
        assert get(c, b + "/tasks/" + second["id"])["restricted"]


def op_decision(c, p, task, op, choice="approve", code=200, **kw):
    r = c.post(
        "/v2" + p + "/approvals/" + op["id"] + "/decisions",
        json={"taskId": task["id"], "digest": op["digest"], "decision": choice, **kw},
    )
    assert r.status_code == code, r.text
    return r.json()


def test_demo_uses_explicit_grants_and_requires_asset_selection(cfg):
    cfg = replace(cfg, workflow="rehearsal")
    with client(cfg, echo) as c:
        (summary,) = get(c, "/bootstrap")["projects"]
        assert summary["name"] == "demo" and not summary["legacy"]
        dev, editor, ops = summary["teams"]
        assert [t["name"] for t in summary["teams"]] == ["开发团队", "运营团队", "运维团队"]
        assert all(not t["legacy"] and t["model"] == "offline" for t in summary["teams"])
        p = "/projects/" + summary["id"]
        bindings = {b["kind"]: b for b in get(c, p)["bindings"]}
        assert len(bindings) == len(get(c, "/assets")) == 4
        code, report, server = (bindings[k] for k in ("repository", "report", "server"))
        assert code["adapter"] == "sample" and code["scope"] == "index.html"
        assert c.get("/v1/info").is_success
        assert (
            c.post(
                "/v1/tasks",
                headers={"Idempotency-Key": "old"},
                json={"project": "demo", "prompt": "old"},
            ).status_code
            == 403
        )

        def permissions(t):
            return {
                (b["kind"], r["action"], r["approval"])
                for b in rights(c, p, t)
                for r in b["permissions"]
            }

        assert permissions(dev) == {
            ("repository", "code.read", False),
            ("repository", "code.write", False),
            ("document", "document.read", False),
        }
        assert permissions(editor) == {
            ("document", "document.read", False),
            ("document", "document.write", False),
            ("report", "report.read", True),
        }
        assert permissions(ops) == {("server", "server.check", True)}
        repo = next(a for a in rights(c, p, dev) if a["kind"] == "repository")
        assert {r["roleName"] for r in repo["permissions"] if r["action"] == "code.write"} == {
            "开发工程师"
        }
        submit(c, p, editor, assets=[select(code, "code.read")], code=403)
        submit(c, p, dev, assets=[select(server)], code=403)
        submit(c, p, dev, assets=[select(code, "code.write")], code=403)
        plain = wait(c, p, submit(c, p, dev, prompt="修改版本"))
        assert plain["mode"] == "plan" and not plain["assets"] and not list(cfg.root.rglob(".git"))
        read = wait(c, p, submit(c, p, dev, assets=[select(code, "code.read")]))
        assert "<title>Keymote</title>" in read["output"] and "commit" not in read
        for t, b in [(editor, report), (ops, server)]:
            job = submit(c, p, t, assets=[select(b)])
            assert job["status"] == "awaiting_approval" and not job["output"]
            op_decision(c, p, job, job["operations"][0])
            result = wait(c, p, job)
            if t == editor:
                assert "120 次" in result["output"]
            else:
                assert result["toolReceipts"][0]["result"] == "simulated"
        job = submit(c, p, dev, assets=[select(code)])
        review = wait(c, p, job, "awaiting_approval")
        assert "Build version: 1.0" in review["diff"] and review["artifact"]["commit"]
        root = deployer.run_directory(cfg.root, review)
        assert (root / "sample/index.html").read_text() in read["output"]
        assert not (cfg.root / "rehearsal").exists()
        grant(c, p, code, dev, [])
        assert get(c, p + "/tasks/" + job["id"])["status"] == "revoked"
        version = get(c, p)["version"]
        c.patch("/v2" + p, json={"expectedVersion": version, "name": "我的项目"}).raise_for_status()
        cursor = get(c, "/bootstrap")["cursor"]
    with client(cfg, echo) as c:
        assert get(c, "/bootstrap")["cursor"] == cursor
        assert [item["name"] for item in get(c, "/bootstrap")["projects"]] == ["我的项目"]
        assert permissions(dev) == {("document", "document.read", False)}
        assert len(get(c, "/assets")) == 4
        submit(c, p, dev, assets=[select(code)], code=403)


def test_demo_migration_preserves_identity_history_and_unrelated_assets(cfg):
    from keymote_server.project_models import AssetCreate, TeamCreate
    from keymote_server.registry import Registry
    from keymote_server.schema import create_legacy

    db = Store(cfg.root / "tasks.sqlite3")
    with closing(db.db), db.atomic():
        pid, tid = create_legacy(db.db, "demo", "rehearsal")
        server = db.server_id
        task = db.create("mac", "stable", "demo", "historical", "mac", "rehearsal")
        old = db.update(task["id"], status="succeeded", output="历史输出")
        registry = Registry(db, cfg)
        extra = registry.instantiate(
            pid, TeamCreate(name="运营团队", templateId=registry.templates()[0]["id"])
        )
        private = registry.add_asset(
            AssetCreate(name="版本页源码", kind="document", adapter="inline", content="private")
        )
        cursor = db.cursor()

    with client(cfg) as c:
        boot = get(c, "/bootstrap")
        assert boot["serverId"] == server and boot["cursor"] > cursor
        (project,) = boot["projects"]
        assert project["id"] == pid and not project["legacy"] and project["total"] == 1
        dev, original, editor, ops = project["teams"]
        assert dev["id"] == tid and dev["name"] == "开发团队" and not dev["legacy"]
        assert original == extra and editor["name"] == "运营团队 (2)"
        p = "/projects/" + pid
        assert not rights(c, p, extra)
        assert private["id"] not in {b["assetId"] for b in get(c, p)["bindings"]}
        assert len(get(c, "/assets")) == 5
        history = get(c, p + "/tasks/" + old["id"])
        assert history["output"] == "历史输出" and history["seq"] == old["seq"]
    store = Store(cfg.root / "tasks.sqlite3")
    with closing(store.db):
        assert store.get(old["id"]) == old
        assert store.legacy("demo") is None
    with client(cfg) as c:
        assert get(c, "/bootstrap") == boot


def test_demo_initialization_defers_pending_work_and_rolls_back_on_failure(cfg, monkeypatch):
    from keymote_server.registry import Registry
    from keymote_server.schema import create_legacy

    path = cfg.root / "tasks.sqlite3"
    store = Store(path)
    with closing(store.db), store.atomic():
        pid, tid = create_legacy(store.db, "demo", "plan")
        task = store.create("mac", "pending", "demo", "original task", "mac", "plan")
        store.update(task["id"], status="awaiting_device")
    with client(cfg) as c:
        assert get(c, "/bootstrap")["projects"][0]["legacy"]
        assert not get(c, "/assets")
    store = Store(path)
    with closing(store.db):
        assert store.legacy("demo") == (pid, tid)
        store.update(task["id"], status="cancelled")
        cursor = store.cursor()

    def stop(*args, **kw):
        raise RuntimeError("simulate interrupted provisioning")

    with monkeypatch.context() as patch:
        patch.setattr(Registry, "change_grants", stop)
        with pytest.raises(RuntimeError, match="interrupted provisioning"), client(cfg):
            pytest.fail("startup should stop")
    store = Store(path)
    with closing(store.db):
        assert store.legacy("demo") == (pid, tid) and store.cursor() == cursor
        assert not Registry(store, cfg).assets()
    with client(cfg) as c:
        assert not get(c, "/bootstrap")["projects"][0]["legacy"]
        assert len(get(c, "/assets")) == 4


def test_single_use_approval_revocation_and_restart(cfg):
    with client(cfg, echo) as c:
        p = project(c)
        team1 = team(c, p)
        b = bind(c, p, asset(c), approvals=["document.read", "document.write"])
        grant(c, p, b, team1)
        task = submit(c, p, team1, assets=[select(b)])
        assert task["status"] == "awaiting_approval"
        first, second = task["operations"]
        op_decision(c, p, task, first, digest="wrong", code=409)
        op_decision(c, p, task, first, code=409, commit="no")
        assert op_decision(c, p, task, first)["status"] == "awaiting_approval"
        assert op_decision(c, p, task, first)["status"] == "awaiting_approval"
    with client(cfg, echo) as c:
        assert get(c, p + "/approvals")[0]["id"] == task["id"]
        op_decision(c, p, task, second)
        result = wait(c, p, task)
        assert op_decision(c, p, task, first)["status"] == "succeeded"
        assert all(op["state"] == "consumed" for op in result["operations"])
        assert (
            len(
                [entry for entry in get(c, p + "/audit") if entry["action"] == "operation.consumed"]
            )
            == 2
        )
        new = submit(c, p, team1, assets=[select(b)])
        op_decision(c, p, new, first, code=404)
        pending = new["operations"][0]
        grant(c, p, b, team1, [])
        op_decision(c, p, new, pending, code=404)
        assert not get(c, p + "/approvals")
        assert wait(c, p, new, "revoked")["restricted"]


def test_local_document_adapter_scoped_relative_read(cfg):
    root = cfg.asset_dir / "approved"
    root.mkdir()
    (root / "approved.txt").write_text("AUTHORIZED DOCUMENT")
    (root / "large.txt").write_bytes(b"x" * 32001)
    (root / "link.txt").symlink_to(cfg.root / "tasks.sqlite3")
    with client(cfg, echo) as c:
        p = project(c)
        t = team(c, p)
        a = asset(c, "资料", kind="folder", adapter="file", reference="approved")
        for name in ["../allowed", "/absolute", ".env", "nested/../other"]:
            assert (
                c.post(
                    "/v2" + p + "/assets",
                    json={"assetId": a["id"], "scope": name, "allowedActions": ["document.read"]},
                ).status_code
                == 422
            )
        for path in ["approved.txt", "large.txt", "link.txt"]:
            b = bind(c, p, a, scope=path, actions=["document.read"])
            grant(c, p, b, t)
            task = submit(c, p, t, assets=[select(b)])
            result = wait(c, p, task, "succeeded" if path == "approved.txt" else "failed")
            if path == "approved.txt":
                assert "AUTHORIZED DOCUMENT" in result["output"]
            else:
                assert result["error"] in {"FILE_LIMIT", "ASSET_UNAVAILABLE"}
                assert not result["output"]


def test_shared_folder_bindings_only_expose_project_file(cfg):
    base = cfg.asset_dir / "approved"
    for name in ("store", "brand"):
        folder = base / name
        folder.mkdir(parents=True)
        (folder / "brief.txt").write_text(f"only for {name}")
    with client(cfg, echo) as c:
        a, b = project(c, "Store"), project(c, "Brand")
        x, y = team(c, a), team(c, b)
        shared = asset(c, kind="folder", adapter="file", reference="approved")
        one, two = bind(c, a, shared, "store/brief.txt"), bind(c, b, shared, "brand/brief.txt")
        for p, t, item, other, expected, excluded in [
            (a, x, one, two, "store", "brand"),
            (b, y, two, one, "brand", "store"),
        ]:
            grant(c, p, item, t, ["document.read"])
            submit(c, p, t, assets=[select(other, "document.read")], code=404)
            done = wait(c, p, submit(c, p, t, assets=[select(item, "document.read")]))
            assert "only for " + expected in done["output"]
            assert "only for " + excluded not in str(done)


def test_real_git_candidate_has_one_file_only(cfg):
    entered, release = Event(), Event()

    async def hold_development(prompt, model):
        if json.loads(prompt)["team"] == "开发":
            entered.set()
            while not release.is_set():
                await asyncio.sleep(0.01)
        async for part in echo(prompt, model):
            yield part

    repo = cfg.asset_dir / "checkout"
    repo.mkdir()
    asyncio.run(git(repo, "init", "-q"))
    (repo / "version.txt").write_text("version 1")
    (repo / "private.txt").write_text("never include this")
    asyncio.run(git(repo, "add", "."))
    asyncio.run(git(repo, "commit", "-qm", "Seed"))
    with client(cfg, hold_development) as c:
        p = project(c)
        t = team(c, p, "开发", "全栈开发")
        c.patch(
            "/v2" + p + "/teams/" + t["id"], json={"expectedVersion": 1, "workflow": "coding"}
        ).raise_for_status()
        a = asset(c, "测试仓库", kind="repository", adapter="git", reference="checkout")
        b = bind(c, p, a, "version.txt")
        grant(c, p, b, t)
        submit(c, p, t, assets=[select(b, "code.write") | {"candidate": "bad"}], code=403)
        task = submit(c, p, t, assets=[select(b) | {"candidate": "version 2\n"}])
        assert entered.wait(4)
        try:
            other = project(c, "无代码")
            content = wait(c, other, submit(c, other, team(c, other), prompt="周报"))
            assert "周报" in content["output"] and "version 1" not in str(content)
            note_root = deployer.run_directory(cfg.root, content)
            assert note_root.is_dir() and not list(note_root.rglob(".git"))
            assert not (note_root / "workspace").exists()
        finally:
            release.set()
        result = wait(c, p, task)
        assert deployer.run_directory(cfg.root, result) != note_root and "周报" not in str(result)
        assert "version 1" in result["output"] and "+version 2" in result["diff"]
        assert "never include" not in str(result)
        assert (repo / "version.txt").read_text() == "version 1"
        check = deployer.run_directory(cfg.root, result) / "workspace"
        assert (check / "version.txt").read_text() == "version 2\n" and not (
            check / "private.txt"
        ).exists()
        assert not asyncio.run(git(check, "remote"))


def test_rehearsal_targets_and_rollback_are_project_scoped(cfg):
    cfg = replace(cfg, project="v1-test")
    with client(cfg, echo) as c:
        a, b = project(c, "A"), project(c, "B")
        jobs = []
        base = asset(c, "本地演练", kind="repository", adapter="sample")
        for p in (a, b):
            t = team(c, p, "开发", "本地版本演练")
            binding = bind(c, p, base, "index.html")
            grant(c, p, binding, t)
            jobs.append(submit(c, p, t, assets=[select(binding)]))
        folders = []
        final = []
        for p, other, start in [(a, b, jobs[0]), (b, a, jobs[1])]:
            pending = wait(c, p, start, "awaiting_approval")
            proof = pending["artifact"]
            ident = proof["approvalId"]
            path = "/tasks/" + pending["id"] + "/previews/" + ident
            assert "Build version: 1.0" in c.get("/v2" + p + path).text
            assert c.get("/v2" + other + path).status_code == 404
            assert c.get("/v1/previews/" + pending["id"] + "/" + ident).status_code == 404
            decision = {k: proof[k] for k in ("environment", "digest", "commit")} | {
                "decision": "approve",
                "taskId": pending["id"],
            }
            endpoint = "/approvals/" + ident + "/decisions"
            assert c.post("/v2" + other + endpoint, json=decision).status_code == 404
            post(c, p + endpoint, decision)
            result = wait(c, p, start)
            assert result["releaseId"] == ident
            final.append(result)
            folders.append(deployer.release_directory(cfg.root, result))
        assert folders[0] != folders[1] and all((f / "current.html").exists() for f in folders)
        assert deployer.rollback(cfg.root, final[0]["releaseId"])["status"] == "rolled_back"
        assert not (folders[0] / "current.html").exists() and (folders[1] / "current.html").exists()
        assert not (cfg.root / "rehearsal").exists()


@pytest.mark.skipif(not find_spec("crewai"), reason="Optional crew not installed")
def test_real_offline_team(cfg, monkeypatch):
    monkeypatch.setenv("CREWAI_STORAGE_DIR", str(cfg.root / "crew"))
    monkeypatch.setenv("HOME", str(cfg.root))
    with client(replace(cfg, engine="crew")) as c:
        p = project(c)
        t = team(c, p)
        result = wait(c, p, submit(c, p, t), seconds=25)
        assert "离线联调" in result["output"]
        assert [s["roleId"] for s in result["roleSteps"]] == [r["id"] for r in t["roles"]]
        assert len(list((deployer.run_directory(cfg.root, result) / "roles").iterdir())) == 3


def test_telegram_channels_are_versioned_and_redacted(cfg):
    auth = {"Authorization": "Bearer " + cfg.gateway_token}
    with client(cfg, echo) as c:
        a, b = project(c, "A"), project(c, "B")
        first, second = team(c, a), team(c, b)
        old = submit(c, a, first)

        def bind_chat(p, t, topic, **changes):
            body = {
                "chat": -100,
                "topic": topic,
                "teamId": t["id"],
                "users": ["21", "22"],
                "approvers": ["22"],
                **changes,
            }
            return c.put("/v2" + p + "/channels", json=body)

        route = bind_chat(a, first, 1).raise_for_status().json()
        other = bind_chat(b, second, 2).raise_for_status().json()
        assert bind_chat(a, first, 3, users=["22", "999"]).status_code == 403
        assert bind_chat(a, first, 3, approvers=["21"]).status_code == 403
        assert bind_chat(a, first, 2).status_code == 409
        assert bind_chat(a, first, 1, chat=200).status_code == 422
        channels = c.get("/v2/channels", headers=auth).json()
        assert channels["bindings"] == [route, other]
        headers = auth | {
            "X-Telegram-Chat": "-100",
            "X-Telegram-Topic": "1",
            "X-Telegram-User": "21",
            "X-Telegram-Binding": str(route["version"]),
            "Idempotency-Key": "tg:1:25",
        }
        body = {
            "source": "telegram",
            "prompt": "转到项目B，请处理私有正文",
            "teamId": first["id"],
            "telegram": {"chat": -100, "topic": 1, "message": 25},
        }
        url = "/v2" + a + "/tasks"
        assert c.get(url + "/" + old["id"], headers=headers).status_code == 404
        for change in [
            {"X-Telegram-Chat": "-101"},
            {"X-Telegram-Topic": "2"},
            {"X-Telegram-Binding": "999"},
        ]:
            assert c.post(url, headers=headers | change, json=body).status_code == 404
        assert c.post(url, headers=headers, json=body | {"teamId": second["id"]}).status_code == 404
        assert c.post(url, headers=headers, json=body | {"presentOnMac": True}).status_code == 403
        assert c.get("/v2" + b + "/tasks", headers=headers).status_code == 404
        assert c.get("/v2" + a + "/metrics", headers=headers).status_code == 403
        assert c.get("/v2/events?once=true", headers=headers).status_code == 403
        created = c.post(url, headers=headers, json=body).raise_for_status().json()
        assert c.post(url, headers=headers, json=body).json()["id"] == created["id"]
        assert (
            not {"prompt", "output", "execution", "steps", "assets", "operations"} & created.keys()
        )
        assert created["teamId"] == first["id"] and created["project"] == "A"
        wait(c, a, created)
        team_event = event_page(c, headers=auth)
        rows = [e for e in team_event if e.get("taskId")]
        assert rows and {r["taskId"] for r in rows} == {created["id"]}
        assert all(
            r["targets"] == [{"chat": -100, "topic": 1, "version": route["version"]}] for r in rows
        )
        assert "私有正文" not in str(team_event)
        assert len(c.get(url, headers=headers).json()["items"]) == 1
        assert (
            c.get(
                url + "/" + created["id"], headers=headers | {"X-Telegram-Topic": "2"}
            ).status_code
            == 404
        )
        p = url.removesuffix("/tasks") + "/channels"
        delete = {k: v for k, v in route.items() if k not in {"projectId", "version"}} | {
            "expectedVersion": route["version"]
        }
        c.post(p + "/remove", json=delete).raise_for_status()
        assert c.get(url, headers=headers).status_code == 404
        rebound = bind_chat(a, first, 1).raise_for_status().json()
        assert rebound["version"] > route["version"]
        assert c.get(url, headers=headers).status_code == 404
        current = headers | {"X-Telegram-Binding": str(rebound["version"])}
        assert c.get(url + "/" + created["id"], headers=current).status_code == 404
        assert c.get(url, headers=current).json()["items"] == []
        assert c.post(url, headers=current, json=body).status_code == 409
        assert not [e for e in event_page(c, headers=auth) if e.get("taskId")]
        assert get(c, a + "/tasks/" + created["id"])["restricted"]


def test_telegram_release_requires_matching_approver(cfg):
    with client(cfg, echo) as c:
        p = project(c)
        t = team(c, p, "开发", "本地版本演练")
        data = {
            "chat": -101,
            "topic": 12,
            "teamId": t["id"],
            "users": ["21", "22"],
            "approvers": ["22"],
        }
        route = c.put("/v2" + p + "/channels", json=data).raise_for_status().json()
        binding = bind(c, p, asset(c, "预览", kind="repository", adapter="sample"), "index.html")
        grant(c, p, binding, t)
        task = submit(c, p, t, assets=[select(binding)])
        pending = wait(c, p, task, "awaiting_approval")
        proof = pending["artifact"]
        decision = {k: proof[k] for k in ("environment", "digest", "commit")} | {
            "decision": "approve",
            "taskId": task["id"],
        }
        path = "/v2" + p + "/approvals/" + proof["approvalId"] + "/decisions"
        h = {
            "Authorization": "Bearer " + cfg.gateway_token,
            "X-Telegram-Chat": "-101",
            "X-Telegram-Topic": "12",
            "X-Telegram-Binding": str(route["version"]),
            "X-Telegram-User": "22",
        }
        assert c.post(path, headers=h | {"X-Telegram-User": "21"}, json=decision).status_code == 403
        assert c.post(path, headers=h | {"X-Telegram-Topic": "1"}, json=decision).status_code == 404
        assert c.post(path, headers=h, json=decision).is_success
        assert wait(c, p, task)["status"] == "succeeded"


@pytest.mark.parametrize("withdraw_note", [False, True])
def test_scoped_document_handoff_and_upstream_revocation(cfg, withdraw_note):
    received = []

    async def planner(prompt, model):
        packet = json.loads(prompt)
        if packet["team"] == "撰稿":
            yield "经过确认的一段成品"
        else:
            received.append(packet)
            yield "接收回执"

    with client(cfg, planner) as c:
        a, b = project(c, "店铺"), project(c, "隔离项目")
        author, reader, blocked = team(c, a, "撰稿"), team(c, a, "发布"), team(c, a, "审核")
        split = team(c, a, "分工审核")
        other = team(c, b)
        document = bind(c, a, asset(c))
        code = bind(c, a, asset(c, "源码", kind="repository", adapter="sample"), "index.html")
        ref = bind(
            c, a, asset(c, "内部明细", kind="report", adapter="inline", content="原始素材不得复制")
        )
        grant(c, a, document, author)
        grant(c, a, ref, author)
        grant(c, a, document, reader, ["document.read"])
        grant(c, a, ref, reader, approval=["report.read"])
        grant(c, a, document, blocked, ["document.read"])
        grant(c, a, ref, blocked)
        for t in (author, reader):
            grant(c, a, code, t, ["code.read"])
        # This team can read all three assets, but its source reviewer cannot
        # read the deliverable and the editor has no access to source code.
        for binding, action, index in [
            (document, "document.read", 0),
            (ref, "report.read", 0),
            (code, "code.read", 1),
        ]:
            grant(
                c,
                a,
                binding,
                split,
                [action],
                roles=[{"roleId": split["roles"][index]["id"], "allow": [action]}],
            )
        assert len(rights(c, a, split)) == 3
        note = post(
            c,
            a + "/knowledge",
            {"title": "来源说明", "content": "仅使用本期数据", "sources": [ref["id"]]},
        )
        start = submit(
            c, a, author, assets=[select(document), select(ref), select(code, "code.read")]
        )
        done = wait(c, a, start)
        op = next(r for r in done["toolReceipts"] if r["result"] == "draft")
        url = f"/tasks/{done['id']}/drafts/{op['id']}"
        draft = get(c, a + url)
        assert draft["content"] == "经过确认的一段成品"
        assert draft["recipients"] == [{"id": reader["id"], "name": "发布", "approval": True}]
        handle = {"taskId": start["id"], "operationId": op["id"], "digest": draft["digest"]}
        submit(c, a, blocked, handoff=handle, code=403)
        submit(c, a, split, handoff=handle, code=403)
        submit(c, a, reader, handoff=handle | {"digest": "a" * 64}, code=409)
        submit(c, b, other, handoff=handle, code=404)
        submit(c, a, reader, handoff=handle, assets=[select(ref)], code=403)
        new = submit(c, a, reader, handoff=handle)
        assert new["status"] == "awaiting_approval"
        approve = next(r for r in new["operations"] if r["approval"])
        op_decision(c, a, new, approve)
        result = wait(c, a, new)
        assert received[0]["materials"][0]["content"] == draft["content"]
        assert not received[1]["materials"] and not received[1]["prior"]
        assert "原始素材不得复制" not in str(received) and "独立资料-A" not in str(received)
        assert "Local version page fixture" not in str(received)
        assert {r["result"] for r in result["toolReceipts"]} == {"handoff"}
        again = submit(c, a, reader, handoff=handle)
        if withdraw_note:
            body = c.delete("/v2" + a + "/knowledge/" + note["id"]).raise_for_status().json()
            assert [row["taskId"] for row in body["affected"]] == [again["id"]]
        else:
            grant(c, a, ref, author, [])
        assert get(c, a + "/tasks/" + new["id"])["restricted"]
        assert wait(c, a, again, "revoked")["restricted"]
        assert c.get("/v2" + a + url).status_code == 404
        assert c.get("/v2" + b + url).status_code == 404
        submit(c, a, reader, handoff=handle, code=404)


def test_simulations_deny_expire_and_disable(cfg, monkeypatch):
    from keymote_server import task_policy

    with client(cfg, echo) as c:
        p = project(c)
        t = team(c, p, "运维", "系统运维")
        db = bind(c, p, asset(c, "只读示例", kind="database", adapter="simulation"))
        app = bind(c, p, asset(c, "发布平台", kind="application", adapter="simulation"))
        server = bind(c, p, asset(c, "受控服务", kind="server", adapter="simulation"))
        for entry in [db, app, server]:
            submit(c, p, t, assets=[select(entry)], code=403)
            grant(c, p, entry, t)
        report = wait(c, p, submit(c, p, t, assets=[select(db)]))
        assert "本地模拟" in report["output"]
        for entry in [app, server]:
            pending = submit(c, p, t, assets=[select(entry)])
            op = pending["operations"][0]
            assert op["adapter"] == "simulation"
            assert op["approval"] and op["state"] == "pending"
            with monkeypatch.context() as patch:
                patch.setattr(task_policy, "time", lambda: op["expiresAt"] + 2)
                op_decision(c, p, pending, op, code=409)
            expired = get(c, p + "/tasks/" + pending["id"])
            assert expired["status"] == "expired" and expired["operations"][0]["state"] == "expired"
            denied = submit(c, p, t, assets=[select(entry)])
            decision = op_decision(c, p, denied, denied["operations"][0], "reject")
            assert decision["status"] == "rejected" and not decision.get("toolReceipts")
            allowed = submit(c, p, t, assets=[select(entry)])
            op_decision(c, p, allowed, allowed["operations"][0])
            result = wait(c, p, allowed)
            assert [r["result"] for r in result["toolReceipts"]] == ["simulated"]
        new = submit(c, p, t, assets=[select(server)])
        path = "/v2" + p + "/teams/" + t["id"]
        c.patch(path, json={"expectedVersion": 1, "enabled": False}).raise_for_status()
        assert wait(c, p, new, "revoked")["restricted"]
        assert c.patch(path, json={"expectedVersion": 1, "enabled": True}).status_code == 409
        submit(c, p, t, code=403)
        c.patch(path, json={"expectedVersion": 2, "enabled": True}).raise_for_status()
        assert rights(c, p, t) == []
        submit(c, p, t, assets=[select(server)], code=403)
        assert get(c, p + "/tasks/" + report["id"])["restricted"]


def test_restart_interrupts_live_job_resumes_queue_and_holds_approval(cfg):
    entered = Event()

    async def block(prompt, model):
        entered.set()
        while True:
            await asyncio.sleep(10)
            yield "unreachable"

    with client(cfg, block) as c:
        p = project(c)
        t = team(c, p)
        b = bind(c, p, asset(c), approvals=["document.read"])
        grant(c, p, b, t)
        first = submit(c, p, t)
        assert entered.wait(2)
        queued = submit(c, p, t)
        pending = submit(c, p, t, assets=[select(b, "document.read")])
        assert get(c, p + "/tasks/" + queued["id"])["status"] == "queued"
    with client(cfg, echo) as c:
        assert wait(c, p, first, "needs_attention")["error"] == "INTERRUPTED"
        assert wait(c, p, queued)["status"] == "succeeded"
        assert get(c, p + "/approvals")[0]["id"] == pending["id"]
        op_decision(c, p, pending, pending["operations"][0])
        assert len(wait(c, p, pending)["toolReceipts"]) == 1


@pytest.mark.parametrize("receipt", [True, False])
def test_project_recovery_after_deployer_interruption(cfg, monkeypatch, receipt):
    from keymote_server import release

    started = Event()
    calls = []
    deploy = release.execute_deployer

    async def hold(root, tid, rid):
        calls.append(tid)
        if receipt:
            await deploy(root, tid, rid)
        started.set()
        await asyncio.sleep(120)

    monkeypatch.setattr(release, "execute_deployer", hold)
    with client(cfg, echo) as c:
        p = project(c)
        t = team(c, p, "开发", "本地版本演练")
        b = bind(c, p, asset(c, "演练", kind="repository", adapter="sample"), "index.html")
        grant(c, p, b, t)
        item = submit(c, p, t, assets=[select(b)])
        pending = wait(c, p, item, "awaiting_approval")
        artifact = pending["artifact"]
        endpoint = p + "/approvals/" + artifact["approvalId"] + "/decisions"
        decision = {k: artifact[k] for k in ("digest", "environment", "commit")} | {
            "taskId": item["id"],
            "decision": "approve",
        }
        post(c, endpoint, decision)
        assert started.wait(5)
        assert post(c, endpoint, decision)["status"] == "deploying"
    with client(cfg, echo) as c:
        result = wait(c, p, item, "succeeded" if receipt else "needs_attention")
        assert bool(result.get("reconciled")) == receipt
        assert calls == [item["id"]]
        assert len([a for a in get(c, p + "/audit") if a["action"] == "release.approve"]) == 1


def test_template_upgrade_retains_only_stable_roles(cfg):
    with client(cfg) as c:
        p = project(c)
        t = team(c, p)
        source = next(r for r in get(c, "/team-templates") if r["id"] == t["templateId"])
        b = bind(c, p, asset(c))
        grant(c, p, b, t)
        roles = source["roles"][:2] + [{"name": source["roles"][2]["name"]}]
        post(
            c,
            "/team-templates/" + source["id"] + "/versions",
            {"expectedVersion": 1, "roles": roles},
        )
        assert len(rights(c, p, t)[0]["permissions"]) == 4
        path = "/v2" + p + "/teams/" + t["id"]
        after = (
            c.patch(path, json={"expectedVersion": 1, "templateVersion": 2})
            .raise_for_status()
            .json()
        )
        before_ids = [r["id"] for r in t["roles"]]
        assert before_ids[:2] == [r["id"] for r in after["roles"][:2]]
        assert after["roles"][2]["id"] not in before_ids
        assert {r["roleId"] for r in rights(c, p, t)[0]["permissions"]} == set(before_ids[:2])
        edited = after["roles"]
        edited[0]["tools"] = ["read"]
        c.patch(path, json={"expectedVersion": 2, "roles": edited}).raise_for_status()
        edited[0]["tools"].append("write")
        c.patch(path, json={"expectedVersion": 3, "roles": edited}).raise_for_status()
        assert {r["action"] for r in rights(c, p, t)[0]["permissions"]} == {"document.read"}


def test_migration_side_by_side_recovery_keeps_new_records(cfg):
    cfg = replace(cfg, project="v1-test")
    # Seed a real v1-compatible snapshot and event using the original wire fields.
    old = cfg.root / "tasks.sqlite3"
    cfg.root.mkdir()
    with closing(sqlite3.connect(old)) as db:
        db.executescript("""
            CREATE TABLE tasks(ordinal INTEGER PRIMARY KEY,id TEXT UNIQUE,owner TEXT,request_key TEXT,project TEXT,status TEXT,snapshot TEXT,UNIQUE(owner,request_key));
            CREATE TABLE events(id INTEGER PRIMARY KEY AUTOINCREMENT,task TEXT REFERENCES tasks(id),seq INTEGER,project TEXT,body TEXT,UNIQUE(task,seq));
            PRAGMA user_version=1;
        """)
        ident = uuid4().hex
        task = {
            "id": ident,
            "project": cfg.project,
            "owner": "mac",
            "seq": 1,
            "status": "succeeded",
            "source": "mac",
            "mode": "plan",
            "prompt": "historical",
        }
        event = {
            "taskId": ident,
            "project": cfg.project,
            "seq": 1,
            "version": 1,
            "event": {"type": "RUN_FINISHED"},
        }
        db.execute(
            "INSERT INTO tasks VALUES(1,?,'mac','stable','v1-test','succeeded',?)",
            (ident, json.dumps(task)),
        )
        db.execute("INSERT INTO events VALUES(72,?,1,'v1-test',?)", (ident, json.dumps(event)))
        db.commit()
    with client(cfg, echo) as c:
        assert get(c, "/bootstrap")["cursor"] == 72
        p = project(c)
        added = wait(c, p, submit(c, p, team(c, p)))
        assert [item["id"] for item in c.get("/v1/tasks").json()["items"]] == [ident]
        cursor = get(c, "/bootstrap")["cursor"]
        assert cursor > 72
    (backup,) = cfg.root.glob("tasks.sqlite3.v1-*.bak")
    rollback = cfg.root.parent / "rollback-copy.sqlite3"
    with closing(sqlite3.connect(backup)) as src, closing(sqlite3.connect(rollback)) as dest:
        src.backup(dest)
        assert dest.execute("PRAGMA integrity_check").fetchone() == ("ok",)
        assert dest.execute("PRAGMA user_version").fetchone() == (1,)
        assert dest.execute("SELECT id,request_key FROM tasks").fetchall() == [(ident, "stable")]
        assert dest.execute("SELECT MAX(id) FROM events").fetchone() == (72,)
    with client(cfg, echo) as c:
        assert get(c, "/bootstrap")["cursor"] == cursor
        assert get(c, p + "/tasks/" + added["id"])["status"] == "succeeded"
        assert c.get("/v1/tasks/" + ident).json()["seq"] == 1
    assert list(cfg.root.glob("*.bak")) == [backup]


def test_project_protocol_examples_validate():
    from pathlib import Path

    from keymote_server.project_models import Decision, GrantChange, ProjectTask

    sample = Path(__file__).resolve().parents[3] / "docs/contracts/v2"

    def read(name):
        return json.loads((sample / (name + ".json")).read_text())

    create = ProjectTask.model_validate(read("create-task"))
    pending = read("awaiting-operation")
    op = Decision.model_validate(read("operation-decision"))
    assert op.taskId == pending["id"] and op.digest == pending["operations"][0]["digest"]
    assert pending["teamId"] == create.teamId and not op.environment and not op.commit
    project = read("project")
    assert pending["projectId"] == project["id"]
    assert any(t["id"] == create.teamId for t in project["teams"])
    assert read("effective-assets")[0]["id"] == create.assets[0].bindingId
    revoke = GrantChange.model_validate(read("revoke-grants"))
    assert revoke.grants[0].teamId == create.teamId
    assert read("revoke-preview")["affected"][0]["taskId"] == read("restricted")["id"]
    release = Decision.model_validate(read("release-decision"))
    proof = read("release-preview")
    assert release.taskId == proof["id"] and release.environment == "local-rehearsal"
    assert (
        release.digest == proof["artifact"]["digest"]
        and release.commit == proof["artifact"]["commit"]
    )
    events = [
        json.loads(line[5:])
        for line in (sample / "interleaved.sse").read_text().splitlines()
        if line.startswith("data:")
    ]
    assert len({e["projectId"] for e in events}) == 2
    assert all(e["version"] == 2 and e["id"] > read("bootstrap")["cursor"] for e in events)
