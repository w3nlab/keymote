"""Optional CrewAI runtime. Loaded only when selected."""

import asyncio
import json
import os
import subprocess
from pathlib import Path
from uuid import uuid4

os.environ.setdefault("CREWAI_DISABLE_TELEMETRY", "true")
os.environ.setdefault("OTEL_SDK_DISABLED", "true")
os.environ.setdefault("LITELLM_LOCAL_MODEL_COST_MAP", "True")
os.environ.setdefault("CREWAI_TRACING_ENABLED", "false")

from ag_ui.core import EventType  # noqa: E402
from ag_ui_crewai import add_crewai_flow_fastapi_endpoint  # noqa: E402
from ag_ui_crewai.context import flow_context  # noqa: E402
from ag_ui_crewai.events import BridgedTextMessageChunkEvent  # noqa: E402
from crewai import Agent, BaseLLM, Crew, Task  # noqa: E402
from crewai.events import crewai_event_bus  # noqa: E402
from crewai.flow.flow import Flow, listen, start  # noqa: E402
from crewai.llms.base_llm import llm_call_context  # noqa: E402
from pydantic import PrivateAttr  # noqa: E402


class OfflineLLM(BaseLLM):
    """A deterministic provider for exercising the real Crew without paid inference."""

    def call(self, messages, **kwargs):
        if self.model == "keymote/team-offline":
            return "Final Answer: 离线联调 · 已验证角色分工与授权范围。本次使用测试模型，未生成真实业务结论。"
        return (
            "Final Answer: 离线联调 · 未调用外部模型。\n"
            "1. 确认目标页面和预期的构建版本。\n"
            "2. 在隔离分支中实现版本展示。\n"
            "3. 独立检查页面展示的版本与构建结果一致。"
        )


class DeviceLLM(BaseLLM):
    """The Mac model is opt-in and has no provider credentials or external tools."""

    request: str
    _process: subprocess.Popen | None = PrivateAttr(default=None)
    _stopped: bool = PrivateAttr(default=False)

    def cancel_generation(self):
        self._stopped = True
        if self._process is not None and self._process.poll() is None:
            self._process.terminate()

    def call(self, messages, from_task=None, from_agent=None, **kwargs):
        helper = Path(__file__).resolve().parents[3] / ".build/keymote-local-planner"
        with (
            llm_call_context() as response_id,
            subprocess.Popen(
                [str(helper)],
                stdin=subprocess.PIPE,
                stdout=subprocess.PIPE,
                stderr=subprocess.DEVNULL,
                env={"PATH": "/usr/bin:/bin", "HOME": str(Path.home())},
            ) as proc,
        ):
            self._process = proc
            if self._stopped:
                proc.terminate()
                raise RuntimeError("Planning cancelled")
            request = from_task.description if from_task is not None else self.request
            proc.stdin.write(request.encode())
            proc.stdin.close()
            answer = ""
            for line in proc.stdout:
                chunk = json.loads(line)
                answer += chunk
                self._emit_stream_chunk_event(
                    chunk, from_task=from_task, from_agent=from_agent, response_id=response_id
                )
            if proc.wait() or not answer:
                raise RuntimeError("On-device planning unavailable")
            return "Final Answer: " + answer


async def plan(prompt, model, *, role=None):
    if model == "offline":
        llm = OfflineLLM(model="keymote/team-offline" if role else "keymote/offline")
    elif model == "apple-local":
        llm = DeviceLLM(model="keymote/apple-local", request=prompt)
    else:
        llm = model
    manager = Agent(
        role=role["name"] if role else "Project manager",
        goal=(role["instructions"] or "Complete the requested work within the assigned scope")
        if role
        else "Plan a small, verifiable change",
        backstory="You work within the supplied project and role only."
        if role
        else "You prepare implementation steps and acceptance criteria.",
        llm=llm,
        max_iter=2,
        max_retry_limit=0,
        allow_delegation=False,
    )
    task = Task(
        description="{request}"
        if model == "apple-local" or role
        else "Plan this request in the user's language: {request}",
        expected_output=(
            "Produce your assigned deliverable in the user's language. Do not claim external actions."
            if role
            else "A short numbered plan with acceptance criteria. Do not claim execution."
        ),
        agent=manager,
    )
    crew = Crew(agents=[manager], tasks=[task], stream=True, verbose=False)
    response = await crew.kickoff_async(inputs={"request": prompt})
    streamed = False
    try:
        async for chunk in response:
            if chunk.chunk_type.value == "text" and chunk.content:
                streamed = True
                yield chunk.content
    finally:
        if isinstance(llm, DeviceLLM):
            llm.cancel_generation()
    if not streamed:
        # Some providers return a single complete answer, including OfflineLLM.
        output = response.result.raw
        for i in range(0, len(output), 12):
            yield output[i : i + 12]
            await asyncio.sleep(0)


def register_diagnostics(app, model, dependencies):
    class PlanningFlow(Flow):
        @start()
        async def respond(self):
            prompt = self.state["messages"][-1]["content"]
            result = ""
            message_id = uuid4().hex
            async for delta in plan(prompt, model):
                result += delta
                crewai_event_bus.emit(
                    flow_context.get(),
                    BridgedTextMessageChunkEvent(
                        type=EventType.TEXT_MESSAGE_CHUNK,
                        message_id=message_id,
                        role="assistant",
                        delta=delta,
                    ),
                )
                await asyncio.sleep(0)
            self.state["answer"] = result
            return result

    add_crewai_flow_fastapi_endpoint(
        app, flow=PlanningFlow(), path="/ag-ui", dependencies=dependencies
    )


async def develop(job):
    class DevelopmentFlow(Flow):
        @start()
        async def checkout(self):
            await job.prepare()

        @listen(checkout)
        async def implement_and_review(self):
            return await job.iterate()

    flow = DevelopmentFlow()
    job.store.update(job.id, flowId=str(flow.state["id"]))
    return await flow.kickoff_async()
