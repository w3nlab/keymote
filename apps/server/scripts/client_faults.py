"""Loopback-only ASGI fixture. No production config can enable these faults."""

from fastapi.responses import JSONResponse

from keymote_server.app import create_app


def client_faults():
    app = create_app()
    lose_ack = True
    tool_attempts = 0

    async def fixture(scope, receive, send):
        nonlocal lose_ack, tool_attempts
        if scope["type"] == "http":
            path = scope["path"]
            if path == "/faults":
                return await JSONResponse({"toolAttempts": tool_attempts})(scope, receive, send)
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
