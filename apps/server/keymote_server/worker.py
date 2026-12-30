import asyncio
import json
import logging
from time import time
from uuid import uuid4

from .pipeline import Development
from .store import TERMINAL, WAITING, Conflict
from .tools import ToolFailure

log = logging.getLogger("keymote")


async def demo_plan(prompt, model):
    if prompt.startswith('{"project":'):
        try:
            role = json.loads(prompt)
        except ValueError:
            role = None
        if (
            isinstance(role, dict)
            and isinstance(role.get("materials"), list)
            and isinstance(role.get("assignment"), str)
        ):
            yield "本机联调 · " + (role["assignment"] or "核对任务要求") + "。\n"
            await asyncio.sleep(0.12)
            yield f"本角色可用资料 {len(role['materials'])} 项。离线样例未调用业务模型。"
            return
    for text in (
        "本机联调 · 模拟回复\n",
        "1. 明确需求与验收条件。\n",
        "2. 在独立分支实现改动。\n",
        "3. 运行测试并交给独立审核。\n",
        "此模式未修改代码。",
    ):
        await asyncio.sleep(0.12)
        yield text


class Worker:
    """One writer, bounded project-fair execution and conservative resource locks."""

    def __init__(self, store, config, planner, registry=None):
        self.store = store
        self.config = config
        self.planner = planner
        self.registry = registry
        self.running = {}
        self.last_project = None
        if registry:
            registry.cancel_running = self.interrupt

    def next_ready(self):
        busy = {t["projectId"] for t, _ in self.running.values()}
        locks = {key for t, _ in self.running.values() for key in t.get("locks", [])}
        waiting = {}
        for state in ("approved", "queued"):
            for task in self.store.pending(state):
                pid = task["projectId"]
                if (
                    pid not in busy
                    and task["id"] not in self.running
                    and locks.isdisjoint(task.get("locks", []))
                ):
                    waiting.setdefault(pid, task)
        if not waiting:
            return None
        projects = sorted(waiting)
        return waiting[next((p for p in projects if p > (self.last_project or "")), projects[0])]

    async def run(self):
        try:
            while True:
                wake = self.store.changed
                while len(self.running) < self.config.slots:
                    task = self.next_ready()
                    if not task:
                        break
                    self.last_project = task["projectId"]
                    child = asyncio.create_task(self.supervise(task))
                    self.running[task["id"]] = (task, child)
                    child.add_done_callback(lambda done, tid=task["id"]: self.finished(tid, done))
                await wake.wait()
        finally:
            children = [child for _, child in self.running.values()]
            for child in children:
                child.cancel()
            await asyncio.gather(*children, return_exceptions=True)

    def finished(self, tid, child):
        self.running.pop(tid, None)
        if not child.cancelled() and child.exception():
            log.error("Failed to record outcome for task=%s", tid)
        self.store.wake()

    async def supervise(self, task):
        try:
            # A cancellation or policy update can win before the child starts.
            stage = self.store.get(task["id"])
            if stage["status"] not in {"queued", "approved"}:
                return
            await self.execute(stage)
        except asyncio.CancelledError:
            if self.store.get(task["id"])["status"] == "cancelling":
                self.store.update(task["id"], status="cancelled")
            raise
        except Exception as exc:
            failed_step = self.store.get(task["id"])["status"]
            if failed_step in TERMINAL:
                return
            code = "MODEL_FAILED" if failed_step == "planning" else "EXECUTION_FAILED"
            if isinstance(exc, TimeoutError):
                code = "TIMEOUT"
            if isinstance(exc, ToolFailure):
                code = str(exc)
            log.error("task=%s error=%s", task["id"], code)
            uncertain = (failed_step == "deploying" and code == "TIMEOUT") or code in {
                "RELEASE_UNCONFIRMED",
                "ROLLBACK_UNSAFE",
                "UNKNOWN_RELEASE",
                "CLI_BUDGET",
                "SESSION_MISMATCH",
                "CLI_INCOMPLETE",
                "TEST_INTERRUPTED",
                "WORKSPACE_CHANGED",
                "COMMIT_CHANGED",
                "REVIEW_NOT_INDEPENDENT",
                "CONFIG_CHANGED",
            }
            status = {"ACCESS_REVOKED": "revoked", "APPROVAL_EXPIRED": "expired"}.get(
                code, "needs_attention" if uncertain else "failed"
            )
            self.store.update(
                task["id"],
                status=status,
                error=code,
                failedStep=failed_step,
                event={"type": "RUN_ERROR", "message": code, "code": code},
            )

    def interrupt(self, tid):
        if tid in self.running:
            self.running[tid][1].cancel()

    def cancel(self, task):
        if task["status"] in TERMINAL | {"deploying", "approved"}:
            raise Conflict("This task cannot be cancelled")
        if task["id"] in self.running and task["status"] != "queued":
            result = self.store.update(task["id"], status="cancelling")
            self.interrupt(task["id"])
            return result
        return self.store.update(task["id"], status="cancelled")

    async def expirations(self):
        # Deadlines continue to run while the serial worker is busy with another job.
        while True:
            for status in WAITING:
                for task in self.store.pending(status):
                    if task["expiresAt"] <= time():
                        self.store.update(task["id"], status="expired")
            await asyncio.sleep(0.5)

    async def execute(self, task):
        tid, run = task["id"], task["runId"]

        def emit(event, **changes):
            return self.store.update(tid, event=event, **changes)

        managed = not task.get("legacy", True)
        config = self.config
        if managed:
            from .task_policy import require_current, run_config

            require_current(self.registry, task)
            config = run_config(self.registry, task)
        elif (
            task["mode"] != config.workflow
            or task["project"] != config.project
            or not self.store.legacy(config.project)
            or (task["status"] == "queued" and task.get("executionKey") != config.execution_key)
            or (
                task["source"] == "telegram"
                and (
                    not config.gateway_token
                    or task["owner"] not in {f"telegram:{u}" for u in config.telegram_users}
                )
            )
        ):
            self.store.update(tid, status="needs_attention", error="CONFIG_CHANGED")
            return
        if task["status"] == "approved":
            from .release import publish

            async with asyncio.timeout(self.config.timeout):
                await publish(config, self.store, task)
            return
        async with asyncio.timeout(self.config.timeout):
            emit({"type": "RUN_STARTED", "threadId": tid, "runId": run}, status="planning")
            emit({"type": "TEXT_MESSAGE_START", "messageId": run, "role": "assistant"})
            length = 0
            if managed:
                from .team_run import TeamRun

                stream = TeamRun(self.registry, task, self.planner).perform()
            else:
                stream = self.planner(task["prompt"], config.model)
            async for delta in stream:
                length += len(delta)
                if length > 32000:
                    raise ValueError("Output limit")
                if delta:
                    emit({"type": "TEXT_MESSAGE_CONTENT", "messageId": run, "delta": delta})
            if not length:
                raise ValueError("Empty model response")
            gates = ["需求有可验证的实施步骤和验收条件。"]
            tools = ["show_task"] if task.get("presentOnMac") else []
            if managed:
                gates = ["已按当前团队的角色和本次授权范围处理任务。"]
                tools.extend(op["action"] for op in task["operations"])
                if task["mode"] == "coding":
                    gates = ["在仅含获准文件的隔离副本生成候选提交，并通过 git diff --check。"]
            development_mode = task["mode"] == "rehearsal" or (
                not managed and task["mode"] == "coding"
            )
            if development_mode:
                gates = ["候选提交符合需求，在隔离副本通过测试，并通过独立审核。"]
                if task["mode"] == "rehearsal":
                    gates.append("预览中包含 Build version: 1.0。")
                    tools = ["git", "check-version-page", "local-rehearsal"]
                else:
                    tools = [
                        "git",
                        self.config.coder,
                        self.config.reviewer,
                        self.config.test_runner.name,
                    ]
            emit(
                {"type": "TEXT_MESSAGE_END", "messageId": run}, acceptance=gates, allowedTools=tools
            )
            if development_mode:
                development = Development(config, self.store, self.store.get(tid))
                if self.config.engine == "crew":
                    from .crew import develop

                    passed = await develop(development)
                else:
                    passed = await development.run()
                if not passed:
                    if self.store.get(tid)["status"] not in TERMINAL:
                        raise ToolFailure("FLOW_INCOMPLETE")
                    return
                if task["mode"] == "rehearsal":
                    from .release import preview

                    await preview(development)
                    return
            if task.get("presentOnMac"):
                call = {"id": uuid4().hex, "name": "show_task", "target": "mac"}
                emit(
                    {
                        "type": "TOOL_CALL_START",
                        "toolCallId": call["id"],
                        "toolCallName": "show_task",
                    }
                )
                emit({"type": "TOOL_CALL_ARGS", "toolCallId": call["id"], "delta": "{}"})
                emit(
                    {"type": "TOOL_CALL_END", "toolCallId": call["id"]},
                    status="awaiting_device",
                    tool=call,
                    expiresAt=int(time()) + 120,
                )
                return
            emit({"type": "RUN_FINISHED", "threadId": tid, "runId": run}, status="succeeded")
