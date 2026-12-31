"""Local Swift ↔ FastAPI P6 acceptance test. No user preferences, production data, or external models."""

import os
import secrets
import socket
import subprocess
import sys
import tempfile
from pathlib import Path
from time import monotonic, sleep

import httpx

SERVER = Path(__file__).resolve().parents[1]


def preview(c, token, port):
    def create(path, **body):
        return c.post("/v2/" + path, json=body).raise_for_status().json()

    templates = {v["name"]: v["id"] for v in c.get("/v2/team-templates").raise_for_status().json()}
    store = create(
        "projects", name="电商系统", description="隔离试用 · 管理商城产品、运营资料与本地版本演练"
    )
    brand = create("projects", name="品牌运营", description="无代码团队 · 活动策划与内容复盘")
    a, b = ["projects/" + p["id"] for p in (store, brand)]

    def instance(path, name, template):
        return create(path + "/teams", name=name, templateId=templates[template])["id"]

    dev = instance(a, "开发团队", "本地版本演练")
    edit = instance(a, "运营团队", "内容运营")
    ops = instance(a, "运维团队", "系统运维")
    content = instance(b, "内容团队", "内容运营")

    def attach(name, kind, adapter, scope, approval=False, **extra):
        entry = create("assets", name=name, kind=kind, adapter=adapter, **extra)
        return create(
            a + "/assets",
            assetId=entry["id"],
            scope=scope,
            allowedActions=entry["actions"],
            approvalActions=entry["actions"] if approval else [],
        )

    report = attach(
        "经营报表",
        "report",
        "inline",
        "脱敏样例",
        True,
        content="商品页浏览量 2450，注册用户 122。模拟数据。",
    )
    copy = attach("商品素材", "document", "inline", "活动文案", content="本机试用的商品文案。")
    code = attach("商城源码", "repository", "sample", "index.html")
    server = attach("模拟服务器", "server", "simulation", "服务状态演练")

    def grant(binding, team, allowed=None, blocked=False):
        return dict(
            bindingId=binding["id"],
            teamId=team,
            allow=[] if blocked else allowed or binding["allowedActions"],
            deny=binding["allowedActions"] if blocked else [],
        )

    version = c.get("/v2/" + a).raise_for_status().json()["version"]
    c.put(
        "/v2/" + a + "/grants",
        json={
            "expectedVersion": version,
            "grants": [
                grant(report, edit),
                grant(copy, edit),
                grant(copy, dev, ["document.read"]),
                grant(code, dev),
                grant(code, edit, blocked=True),
                grant(server, ops),
                grant(server, dev, blocked=True),
                grant(server, edit, blocked=True),
            ],
        },
    ).raise_for_status()
    for path, tid, prompt, assets in [
        (a, edit, "汇总本周经营指标", [{"bindingId": report["id"], "actions": ["report.read"]}]),
        (b, content, "整理品牌活动复盘", []),
    ]:
        c.post(
            "/v2/" + path + "/tasks",
            headers={"Idempotency-Key": "trial"},
            json={"teamId": tid, "prompt": prompt, "assets": assets},
        ).raise_for_status()
    check = "--check" in sys.argv
    print("已启动本机隔离试用，关闭窗口后会清除本次数据。", flush=True)
    executable = SERVER.parent / "client" / ".build" / "debug" / "Keymote"
    subprocess.run(
        [executable, "--preview-projects"],
        env=dict(
            os.environ,
            KEYMOTE_PREVIEW_TOKEN=token,
            KEYMOTE_PREVIEW_PORT=str(port),
            KEYMOTE_PREVIEW_PROJECT=store["id"],
            KEYMOTE_PREVIEW_CHECK="1" if check else "0",
        ),
        check=True,
        timeout=60 if check else None,
    )


def telegram(c, gateway):
    def create(path, **body):
        return c.post("/v2/" + path, json=body).raise_for_status().json()

    templates = c.get("/v2/team-templates").raise_for_status().json()
    locations = []
    for name, topic, template in [("Shop", 12, "本地版本演练"), ("Brand", 24, "内容运营")]:
        project = create("projects", name=name)
        target = "projects/" + project["id"]
        team = create(
            target + "/teams",
            name=name + " Team",
            templateId=next(t["id"] for t in templates if t["name"] == template),
        )
        c.put(
            "/v2/" + target + "/channels",
            json={
                "chat": -100,
                "topic": topic,
                "teamId": team["id"],
                "users": ["42", "43"],
                "approvers": ["42"],
            },
        ).raise_for_status()
        locations.append((target, team["id"]))
    target, tid = locations[0]
    asset = create("assets", name="Demo", kind="repository", adapter="sample")
    binding = create(
        target + "/assets", assetId=asset["id"], scope="index.html", allowedActions=asset["actions"]
    )
    version = c.get("/v2/" + target).json()["version"]
    c.put(
        "/v2/" + target + "/grants",
        json={
            "expectedVersion": version,
            "grants": [{"bindingId": binding["id"], "teamId": tid, "allow": asset["actions"]}],
        },
    ).raise_for_status()
    job = (
        c.post(
            "/v2/" + target + "/tasks",
            headers={"Idempotency-Key": "fixture-release"},
            json={
                "teamId": tid,
                "prompt": "isolated rehearsal",
                "assets": [{"bindingId": binding["id"], "actions": asset["actions"]}],
            },
        )
        .raise_for_status()
        .json()
    )
    subprocess.run(
        ["go", "test", "-count=1", "-run", "^TestProjectLoopback$", "-v", "./..."],
        env=dict(
            os.environ,
            KEYMOTE_PROJECT_GATEWAY_URL=str(c.base_url).rstrip("/"),
            KEYMOTE_PROJECT_GATEWAY_TOKEN=gateway,
            KEYMOTE_PROJECT_APPROVAL_TASK=job["id"],
        ),
        cwd=SERVER.parent / "im-gateway",
        check=True,
        timeout=120,
    )
    for path, expected in locations:
        tasks = c.get("/v2/" + path + "/tasks").raise_for_status().json()["items"]
        assert (
            len(tasks) == 1 and tasks[0]["status"] == "succeeded" and tasks[0]["teamId"] == expected
        )
    print(
        "Local Telegram callback accepted for Shop, Brand delegation isolated. No external messaging."
    )


def main(root):
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        port = sock.getsockname()[1]
    base = f"http://127.0.0.1:{port}"
    token = secrets.token_urlsafe(32)
    env = dict(
        PATH=os.environ["PATH"],
        HOME=str(root),
        KEYMOTE_STATE=str(root / "state"),
        KEYMOTE_TOKEN=token,
        KEYMOTE_MODEL="offline",
        KEYMOTE_ENGINE="crew" if "--crew" in sys.argv else "demo",
        KEYMOTE_PORT=str(port),
        KEYMOTE_PROJECT="既有项目",
    )
    service = "scripts.project_fixture:fixture"
    env["CREWAI_STORAGE_DIR"] = str(root / "crew")
    demo = "--demo" in sys.argv
    if demo:
        service = "keymote_server.app:create_app"
        env.update(KEYMOTE_PROJECT="demo", KEYMOTE_WORKFLOW="rehearsal")
    if "--preview" in sys.argv:
        service = "keymote_server.app:create_app"
    gateway = secrets.token_urlsafe(32)
    if "--telegram" in sys.argv:
        service = "keymote_server.app:create_app"
        env.update(
            KEYMOTE_GATEWAY_TOKEN=gateway,
            KEYMOTE_TELEGRAM_USERS="42,43",
            KEYMOTE_TELEGRAM_APPROVERS="42",
        )
    cmd = [
        sys.executable,
        "-m",
        "uvicorn",
        service,
        "--factory",
        "--host",
        "127.0.0.1",
        "--port",
        str(port),
        "--no-access-log",
        "--timeout-graceful-shutdown",
        "2",
    ]
    server = subprocess.Popen(cmd, env=env, cwd=SERVER)
    try:
        with httpx.Client(base_url=base, trust_env=False, timeout=10) as c:
            end = monotonic() + 60
            while monotonic() < end:
                if server.poll() is not None:
                    raise RuntimeError("Local test server exited")
                try:
                    if c.get("/readyz").is_success:
                        break
                except httpx.ConnectError:
                    pass
                sleep(0.1)
            else:
                raise TimeoutError("P6 loopback startup timed out")
            if "--preview" in sys.argv:
                c.headers["Authorization"] = "Bearer " + token
                return preview(c, token, port)
            if "--telegram" in sys.argv:
                c.headers["Authorization"] = "Bearer " + token
                return telegram(c, gateway)
            subprocess.run(
                [
                    "swift",
                    "test",
                    "--package-path",
                    "../client",
                    "--filter",
                    "teamDemoLoopback" if demo else "teamProjectLoopback",
                ],
                env=dict(
                    os.environ, KEYMOTE_PROJECT_TEST_URL=base, KEYMOTE_PROJECT_TEST_TOKEN=token
                ),
                cwd=SERVER,
                check=True,
                timeout=300,
            )
            if demo:
                c.headers["Authorization"] = "Bearer " + token
                (project,) = c.get("/v2/bootstrap").raise_for_status().json()["projects"]
                assert project["total"] == 2 and project["active"] == project["pending"] == 0
                assert not (root / "state" / "rehearsal").exists()
                return
            counters = c.get("/fixture").raise_for_status().json()
            print("Isolated project stream counts", counters)
            assert counters["lostAcknowledgements"] == 1 and counters["maxStreams"] == 1
            assert counters["streams"] == 3 and counters["drops"] == 1
            assert counters["after"][-1] > 0
    finally:
        server.terminate()
        try:
            server.wait(timeout=10)
        except subprocess.TimeoutExpired:
            server.kill()
            server.wait()
            raise


if __name__ == "__main__":
    os.umask(0o077)
    with tempfile.TemporaryDirectory(prefix="km-projects-") as directory:
        main(Path(directory).resolve())
