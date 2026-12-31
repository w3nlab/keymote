"""Loopback-only ASGI fixture. No production config can enable these faults."""

import json

from fastapi.responses import JSONResponse

from keymote_server.app import create_app


def client_faults():
    app = create_app()
    lose_ack = True
    tool_attempts = 0
    v2_attempts = 0

    async def fixture(scope, receive, send):
        nonlocal lose_ack, tool_attempts, v2_attempts
        if scope["type"] == "http":
            path = scope["path"]
            if path == "/faults":
                return await JSONResponse(
                    {"toolAttempts": tool_attempts, "v2Attempts": v2_attempts}
                )(scope, receive, send)
            # Reproduce a server predating capability negotiation. Authenticate
            # against the actual endpoint and suppress only the new info fields.
            if path == "/v1/info":
                response = []

                async def collect(message):
                    response.append(message)

                await app(scope, receive, collect)
                if response[0]["status"] != 200:
                    for part in response:
                        await send(part)
                    return
                return await JSONResponse(
                    {
                        "version": 1,
                        "project": json.loads(response[1]["body"])["project"],
                        "workflow": "plan",
                        "engine": "demo",
                        "offline": True,
                    }
                )(scope, receive, send)
            if path.startswith("/v2/"):
                v2_attempts += 1
                return await JSONResponse({}, status_code=404)(scope, receive, send)
            if path == "/v1/tasks" and scope["method"] == "POST" and lose_ack:
                lose_ack = False

                async def discard(message):
                    if message["type"] == "http.response.start":
                        assert message["status"] == 202

                await app(scope, receive, discard)
                return await JSONResponse({}, status_code=503)(scope, receive, send)
            if path.endswith("/tool-results"):
                tool_attempts += 1
                if tool_attempts == 1:
                    return await JSONResponse({}, status_code=503)(scope, receive, send)
        return await app(scope, receive, send)

    return fixture
