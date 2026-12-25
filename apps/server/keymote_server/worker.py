import asyncio
import logging
from time import time
from uuid import uuid4

from .pipeline import Development
from .store import TERMINAL, WAITING, Conflict
from .tools import ToolFailure

log = logging.getLogger("keymote")


async def demo_plan(prompt, model):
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
    """Serial execution. HTTP disconnects never cancel a run."""

    def __init__(self, store, config, planner):
        self.store = store
        self.config = config
        self.planner = planner
        self.current = None
        self.running = None

    async def run(self):
        while True:
            wake = self.store.changed
            task = self.store.next_task()
            if not task:
                try:
                    await asyncio.wait_for(wake.wait(), timeout=1)
                except TimeoutError:
                    pass
                continue
            self.current = task["id"]
            self.running = asyncio.create_task(self.execute(task))
            try:
                await self.running
            except asyncio.CancelledError:
                if asyncio.current_task().cancelling():
                    raise
                self.store.update(task["id"], status="cancelled")
            except Exception as exc:
                # Provider and CLI exceptions may contain tokens or source text.
                failed_step = self.store.get(task["id"])["status"]
                if failed_step in TERMINAL:
                    continue
                code = "MODEL_FAILED" if failed_step == "planning" else "EXECUTION_FAILED"
                if isinstance(exc, TimeoutError):
                    code = "TIMEOUT"
                if isinstance(exc, ToolFailure):
                    code = str(exc)
                log.error("task=%s error=%s", task["id"], type(exc).__name__)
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
                }
                self.store.update(
                    task["id"],
                    status="needs_attention" if uncertain else "failed",
                    error=code,
                    failedStep=failed_step,
                    event={"type": "RUN_ERROR", "message": code, "code": code},
                )
            finally:
                self.current = self.running = None

    def cancel(self, task):
        if task["status"] in TERMINAL | {"deploying", "approved"}:
            raise Conflict("This task cannot be cancelled")
        if task["id"] == self.current and not self.running.done():
            result = self.store.update(task["id"], status="cancelling")
            self.running.cancel()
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

        if (
            task["mode"] != self.config.workflow
            or task["project"] != self.config.project
            or (
                task["status"] == "queued" and task.get("executionKey") != self.config.execution_key
            )
            or (
                task["source"] == "telegram"
                and (
                    not self.config.gateway_token
                    or task["owner"] not in {f"telegram:{u}" for u in self.config.telegram_users}
                )
            )
        ):
            self.store.update(tid, status="needs_attention", error="CONFIG_CHANGED")
            return
        if task["status"] == "approved":
            from .release import publish

            async with asyncio.timeout(self.config.timeout):
                await publish(self.config, self.store, task)
            return
        async with asyncio.timeout(self.config.timeout):
            emit({"type": "RUN_STARTED", "threadId": tid, "runId": run}, status="planning")
            emit({"type": "TEXT_MESSAGE_START", "messageId": run, "role": "assistant"})
            length = 0
            async for delta in self.planner(task["prompt"], self.config.model):
                length += len(delta)
                if length > 32000:
                    raise ValueError("Output limit")
                if delta:
                    emit({"type": "TEXT_MESSAGE_CONTENT", "messageId": run, "delta": delta})
            if not length:
                raise ValueError("Empty model response")
            gates = ["需求有可验证的实施步骤和验收条件。"]
            tools = ["show_task"] if task.get("presentOnMac") else []
            if task["mode"] in {"coding", "rehearsal"}:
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
            if task["mode"] in {"coding", "rehearsal"}:
                development = Development(self.config, self.store, self.store.get(tid))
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
