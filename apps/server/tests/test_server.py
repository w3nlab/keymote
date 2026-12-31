import asyncio
import json
from concurrent.futures import ThreadPoolExecutor
from dataclasses import replace
from pathlib import Path

import pytest
from ag_ui.core import Event
from fastapi.testclient import TestClient
from pydantic import TypeAdapter

from keymote_server.app import create_app
from keymote_server.config import Settings
from keymote_server.store import Store

V1_PROJECT = "v1-test"


@pytest.fixture
def config(tmp_path):
    return Settings(
        tmp_path, "a" * 32, project=V1_PROJECT, gateway_token="g" * 32, telegram_users=("42",)
    )


def connect(config, planner=None):
    return TestClient(
        create_app(config, planner), headers={"Authorization": "Bearer " + config.token}
    )


def submit(client, key="one", prompt="显示构建版本", **extra):
    return client.post(
        "/v1/tasks",
        headers={"Idempotency-Key": key},
        json={"project": V1_PROJECT, "prompt": prompt, **extra},
    )


def decode(text):
    return [json.loads(line[5:]) for line in text.splitlines() if line.startswith("data:")]


def test_auth_and_boundaries(config):
    with connect(config) as client:
        for url in ("/v1/tasks", "/v1/info", "/v1/events", "/v1/tasks/missing"):
            assert client.get(url, headers={"Authorization": "invalid"}).status_code == 401
        assert client.get("/healthz").is_success
        assert client.get("/readyz").is_success
        assert client.get("/v1/info").json()["offline"]
        assert submit(client, prompt=" ").status_code == 422
        assert submit(client, project="no").status_code == 403
        assert submit(client, source="telegram").status_code == 403
        assert client.get("/v1/events?after=-1").status_code == 400
        assert client.get("/v1/tasks/no").status_code == 404
        client.headers["Authorization"] = "Bearer " + config.gateway_token
        assert submit(client, source="telegram").status_code == 403
        client.headers["X-Telegram-User"] = "99"
        assert submit(client, source="telegram").status_code == 403
        client.headers["X-Telegram-User"] = "42"
        assert submit(client, source="telegram").json()["owner"] == "telegram:42"


def test_subscriptions_replay_and_dedup(config):
    calls = []

    async def plan(prompt, model):
        calls.append(prompt)
        await asyncio.sleep(0.1)
        yield "方案"
        yield " ✅"

    with connect(config, plan) as client:
        task = submit(client).json()
        url = "/v1/tasks/" + task["id"]
        assert (
            client.get("/v1/tasks?prefix=" + task["id"][:8]).json()["items"][0]["id"] == task["id"]
        )
        assert client.get("/v1/tasks?prefix=" + task["id"][:7]).status_code == 422
        assert task["id"] == submit(client).json()["id"]
        assert submit(client, prompt="changed").status_code == 409
        with ThreadPoolExecutor(2) as pool:
            first, second = pool.map(lambda _: client.get(url + "/events").text, range(2))
        assert first == second
        events = decode(first)
        assert [e["seq"] for e in events] == list(range(1, 8))
        for e in events:
            TypeAdapter(Event).validate_python(e["event"])
        assert (
            decode(client.get(url + "/events", headers={"Last-Event-ID": "3"}).text) == events[3:]
        )
        assert client.get(url).json()["output"] == "方案 ✅"
        assert client.post(url + "/cancel").status_code == 409
        assert calls == [task["prompt"]]
    with connect(config, plan) as client:
        assert client.get(url).json()["status"] == "succeeded"
        assert task["id"] == submit(client).json()["id"]
        assert len(calls) == 1


def test_active_tasks_older_than_first_page(config):
    store = Store(config.root / "tasks.sqlite3", config.project)
    try:
        active = []
        for i in range(57):
            task = store.create("mac", str(i), config.project, "test", "mac", "plan")
            if i < 3:
                active.insert(0, task["id"])
                store.update(
                    task["id"], status=["awaiting_device", "planning", "awaiting_approval"][i]
                )
            else:
                store.update(task["id"], status="succeeded")
        page = store.list_tasks(config.project)
        assert page["next"] and len(page["items"]) == 50
        older = store.list_tasks(config.project, page["next"], 2, "active")
        last = store.list_tasks(config.project, older["next"], 2, "active")
        assert [item["id"] for item in older["items"] + last["items"]] == active
        assert last["next"] is None
        assert store.list_tasks(config.project, status="planning")["items"][0]["id"] == active[1]
    finally:
        store.db.close()


def test_failure_cancel_and_pagination(config):
    async def fail(prompt, model):
        if prompt == "slow":
            await asyncio.sleep(60)
        yield "partial"
        raise ValueError("secret")

    with connect(config, fail) as client:
        first = submit(client).json()
        url = "/v1/tasks/" + first["id"]
        events = client.get(url + "/events").text
        assert "secret" not in events and decode(events)[-1]["event"]["type"] == "RUN_ERROR"
        second = submit(client, "two", "slow").json()
        url = "/v1/tasks/" + second["id"]
        assert client.post(url + "/cancel").is_success
        assert decode(client.get(url + "/events").text)[-1]["status"] == "cancelled"
        page = client.get("/v1/tasks?limit=1").json()
        assert page["items"][0]["id"] == second["id"]
        assert (
            client.get("/v1/tasks?before=" + str(page["next"])).json()["items"][0]["id"]
            == first["id"]
        )


def test_recovery_and_cursors(config):
    store = Store(config.root / "db", config.project)
    a = store.create("mac", "key1", V1_PROJECT, "a", "mac", "plan")
    b = store.create("mac", "key2", V1_PROJECT, "b", "mac", "plan")
    store.update(a["id"], status="coding")
    store.recover()
    assert store.get(a["id"])["status"] == "needs_attention"
    assert store.get(b["id"])["status"] == "queued"
    assert [e["id"] for e in store.events(V1_PROJECT, None, 1)] == [2, 3, 4]
    assert [e["seq"] for e in store.events(V1_PROJECT, a["id"], 1)] == [2, 3]
    assert not store.events("other", None, 0)
    store.db.close()


@pytest.mark.parametrize("change", ["same", "provider", "revoked-user"])
def test_queued_task_is_bound_to_original_execution_settings(config, change):
    calls = []

    async def hold(prompt, model):
        await asyncio.Event().wait()
        yield "never"

    async def spy(prompt, model):
        calls.append(prompt)
        yield "done"

    with connect(config, hold) as client:
        submit(client, key="busy").raise_for_status()
        gateway = {
            "Authorization": "Bearer " + config.gateway_token,
            "X-Telegram-User": "42",
            "Idempotency-Key": "queued",
        }
        item = (
            client.post(
                "/v1/tasks",
                headers=gateway,
                json={"project": V1_PROJECT, "prompt": "queued input", "source": "telegram"},
            )
            .raise_for_status()
            .json()
        )
        assert item["status"] == "queued" and "executionKey" not in item
    if change == "provider":
        config = replace(config, model="changed")
    elif change == "revoked-user":
        config = replace(config, telegram_users=())
    else:
        config = replace(config, token="new-token" * 4)
    with connect(config, spy) as client:
        path = "/v1/tasks/" + item["id"]
        client.get(path + "/events").raise_for_status()
        result = client.get(path).json()
        if change == "same":
            assert result["status"] == "succeeded" and calls == ["queued input"]
        else:
            assert result["status"] == "needs_attention" and result["error"] == "CONFIG_CHANGED"
            assert calls == []


def test_config(config):
    with pytest.raises(ValueError):
        replace(config, token="")
    with pytest.raises(ValueError):
        replace(config, gateway_token=config.token)
    with pytest.raises(ValueError):
        replace(config, telegram_users=("anyone",))
    with pytest.raises(ValueError):
        replace(config, telegram_approvers=("99",))


def test_shared_contract():
    from keymote_server.app import Approval, Submission
    from keymote_server.pipeline import SAMPLE
    from keymote_server.release import digest

    file = Path(__file__).resolve().parents[3] / "docs/contracts/task.sse"
    submission = Submission.model_validate_json((file.parent / "create-task.json").read_bytes())
    assert submission.source == "telegram" and submission.telegram.topic == 12
    approval = Approval.model_validate_json((file.parent / "approval.json").read_bytes())
    assert approval.digest == digest(SAMPLE.encode())
    events = decode(file.read_text())
    assert events[-1]["status"] == "succeeded"
    assert "".join(e["event"].get("delta", "") for e in events) == "检查版本 ✅"
    adapter = TypeAdapter(Event)
    for e in events:
        adapter.validate_python(e["event"])


def test_metrics_are_scoped_and_unknowns_are_not_zero(config):
    async def fail(prompt, model):
        yield "starting"
        raise ValueError("private provider details")

    with connect(config, fail) as c:
        empty = c.get("/v1/metrics").json()
        assert empty["failureRate"] is None and empty["eventsAfterCursor"] is None
        t = submit(c).json()
        url = "/v1/tasks/" + t["id"]
        c.get(url + "/events")
        assert c.get(url).json()["error"] == "MODEL_FAILED"
        stats = c.get("/v1/metrics?after=0").json()
        assert stats["failureRate"] == 1 and stats["queued"] == 0
        assert stats["eventsAfterCursor"] == c.get(url).json()["seq"]
        assert stats["meanQueueMs"] >= 0 and stats["diskFreeBytes"] > 0
        assert stats["knownCLIOutputTokens"] is None
        assert "private" not in str(stats) and t["prompt"] not in str(stats)
        gateway = {"Authorization": "Bearer " + config.gateway_token}
        assert c.get("/v1/metrics", headers=gateway).status_code == 403


def test_show_task_tool(config):
    from time import sleep

    async def plan(prompt, model):
        yield "ready"

    with connect(config, plan) as client:
        task = submit(client, presentOnMac=True).json()
        url = "/v1/tasks/" + task["id"]
        for _ in range(50):
            snapshot = client.get(url).json()
            if snapshot["status"] == "awaiting_device":
                break
            sleep(0.01)
        call = {"callId": snapshot["tool"]["id"], "result": "shown"}
        endpoint = url + "/tool-results"
        assert (
            client.post(
                endpoint, json=call, headers={"Authorization": "Bearer " + config.gateway_token}
            ).status_code
            == 403
        )
        assert client.post(endpoint, json={**call, "callId": "bad"}).status_code == 409
        result = client.post(endpoint, json=call).json()
        assert result["status"] == "succeeded"
        assert client.post(endpoint, json=call).json() == result
        assert client.post(endpoint, json={**call, "result": "declined"}).status_code == 409
        for event in decode(client.get(url + "/events").text):
            TypeAdapter(Event).validate_python(event["event"])


def test_timeout_and_queue_continue(config):
    async def plan(prompt, model):
        if prompt == "hang":
            await asyncio.sleep(20)
        yield "ok"

    with connect(replace(config, timeout=0.04), plan) as c:
        slow = submit(c, prompt="hang").json()
        fast = submit(c, "next").json()
        for t, expected in ((slow, "failed"), (fast, "succeeded")):
            events = decode(c.get("/v1/tasks/" + t["id"] + "/events").text)
            assert events[-1]["status"] == expected
        assert c.get("/v1/tasks/" + slow["id"]).json()["error"] == "TIMEOUT"


def test_store_refuses_a_second_writer(config):
    with connect(config):
        with pytest.raises(BlockingIOError):
            with connect(config):
                pytest.fail("Second writer should not start")


def test_real_sqlite_full_is_atomic_and_retryable(config):
    app = create_app(config)

    # Limit only the temporary database, never the host filesystem.
    @app.post("/test/limit/{pages}")
    async def size(pages: int):
        return app.state.store.db.execute(f"PRAGMA max_page_count={pages}").fetchone()[0]

    with TestClient(app, headers={"Authorization": "Bearer " + config.token}) as c:
        c.post("/test/limit/1").raise_for_status()
        prompt = "测" * 8000
        full = submit(c, prompt=prompt)
        assert full.status_code == 507 and prompt not in full.text
        page = c.get("/v1/tasks").json()
        assert page["items"] == [] and page["cursor"] == 0
        c.post("/test/limit/10000").raise_for_status()
        accepted = submit(c, prompt=prompt).raise_for_status().json()
        assert submit(c, prompt=prompt).json()["id"] == accepted["id"]


def test_mac_credential_rotation_and_telegram_tool_denial(config):
    with connect(config) as c:
        gateway = {
            "Authorization": "Bearer " + config.gateway_token,
            "X-Telegram-User": "42",
            "Idempotency-Key": "no-show",
        }
        denied = c.post(
            "/v1/tasks",
            headers=gateway,
            json={
                "source": "telegram",
                "project": V1_PROJECT,
                "prompt": "test",
                "presentOnMac": True,
            },
        )
        assert denied.status_code == 403
        response = submit(c, untrusted="PRIVATE")
        assert response.status_code == 422 and "PRIVATE" not in response.text
        task = submit(c).json()
    with connect(replace(config, token="replacement" * 3)) as c:
        old = {"Authorization": "Bearer " + config.token}
        assert c.get("/v1/tasks", headers=old).status_code == 401
        assert c.get("/v1/tasks/" + task["id"]).status_code == 200


def test_missing_device_expires_without_blocking(config, monkeypatch):
    from keymote_server import worker

    async def plan(prompt, model):
        if prompt == "busy":
            await asyncio.sleep(15)
        yield "ready"

    with connect(config, plan) as c:
        first = submit(c, presentOnMac=True).json()
        url = "/v1/tasks/" + first["id"]
        monkeypatch.setattr(worker, "time", lambda: 0)
        other = submit(c, "next").json()
        assert (
            decode(c.get("/v1/tasks/" + other["id"] + "/events").text)[-1]["status"] == "succeeded"
        )
        waiting = c.get(url).json()
        assert waiting["status"] == "awaiting_device"
        monkeypatch.setattr(worker, "time", lambda: waiting["expiresAt"] + 1)
        busy = submit(c, "third", prompt="busy").json()
        assert decode(c.get(url + "/events").text)[-1]["status"] == "expired"
        assert c.get("/v1/tasks/" + busy["id"]).json()["status"] == "planning"


@pytest.mark.parametrize(("name", "last"), [("failure", "RUN_ERROR"), ("tool", "RUN_FINISHED")])
def test_recorded_error_and_tool_contracts(name, last):
    file = Path(__file__).resolve().parents[3] / "docs/contracts" / f"{name}.sse"
    events = decode(file.read_text())
    assert events[-1]["event"]["type"] == last
    adapter = TypeAdapter(Event)
    for event in events:
        adapter.validate_python(event["event"])


def test_gateway_only_sees_routing_metadata(config):
    async def plan(prompt, model):
        yield "PRIVATE_RESPONSE"

    with connect(config, plan) as c:
        task = submit(c, prompt="PRIVATE_PROMPT").json()
        url = "/v1/tasks/" + task["id"]
        full = c.get(url + "/events").text
        assert "PRIVATE_RESPONSE" in full
        c.headers["Authorization"] = "Bearer " + config.gateway_token
        for path in (url, "/v1/tasks", url + "/events"):
            result = c.get(path).text
            assert "PRIVATE" not in result
        assert [x["event"]["type"] for x in decode(c.get(url + "/events").text)] == [
            "CUSTOM",
            "RUN_STARTED",
            "RUN_FINISHED",
        ]


def test_database_snapshot_and_restore(config):
    import sqlite3
    from contextlib import closing

    source = Store(config.root / "live", config.project)
    t = source.create("mac", "dedup", V1_PROJECT, "sample", "mac", "plan")
    source.update(t["id"], status="succeeded")
    with closing(sqlite3.connect(config.root / "backup")) as snapshot:
        source.db.backup(snapshot)
    source.db.close()
    restored = Store(config.root / "backup", config.project)
    assert restored.db.execute("PRAGMA integrity_check").fetchone()[0] == "ok"
    restored.recover()
    assert restored.get(t["id"])["status"] == "succeeded"
    assert restored.create("mac", "dedup", V1_PROJECT, "sample", "mac", "plan")["id"] == t["id"]
    assert len(restored.events(V1_PROJECT, None, 0)) == 2
    restored.db.close()
