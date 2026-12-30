"""Fault injection used only by the P6 test script."""

import asyncio

from fastapi.responses import JSONResponse

from keymote_server.app import create_app


def fixture():
    app = create_app()
    drop = asyncio.Event()
    counts = {
        "streams": 0,
        "maxStreams": 0,
        "active": 0,
        "lostAcknowledgements": 0,
        "drops": 0,
        "after": [],
    }

    async def wrapper(scope, receive, send):
        if scope["type"] == "http":
            path = scope["path"]
            if path == "/fixture":
                return await JSONResponse(counts)(scope, receive, send)
            if path == "/v2/fixture/drop" and scope["method"] == "POST":
                if counts["active"] != 1:
                    return await JSONResponse({}, status_code=409)(scope, receive, send)
                drop.set()
                return await JSONResponse({})(scope, receive, send)
            if path == "/v2/events":
                counts["streams"] += 1
                counts["after"].append(int(dict(scope["headers"])[b"last-event-id"]))
                counts["active"] += 1
                counts["maxStreams"] = max(counts["active"], counts["maxStreams"])
                stream = asyncio.create_task(app(scope, receive, send))
                stop = asyncio.create_task(drop.wait())
                try:
                    completed, _ = await asyncio.wait(
                        [stream, stop], return_when=asyncio.FIRST_COMPLETED
                    )
                    if stream in completed:
                        return await stream
                    counts["drops"] += 1
                    drop.clear()
                    stream.cancel()
                    await asyncio.gather(stream, return_exceptions=True)
                    return await send(
                        {"type": "http.response.body", "body": b"", "more_body": False}
                    )
                finally:
                    stream.cancel()
                    stop.cancel()
                    await asyncio.gather(stream, stop, return_exceptions=True)
                    counts["active"] -= 1
            if (
                path.endswith("/tasks")
                and scope["method"] == "POST"
                and not counts["lostAcknowledgements"]
            ):

                async def discard(message):
                    if message["type"] == "http.response.start":
                        assert message["status"] == 202

                await app(scope, receive, discard)
                counts["lostAcknowledgements"] += 1
                return await JSONResponse({}, status_code=503)(scope, receive, send)
        return await app(scope, receive, send)

    return wrapper
