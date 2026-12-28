"""What the two parts of the app share: the sellers' and buyers' (app.main) and
the internal one (internal.main). Nothing here knows what a question is about."""

import asyncio
import json
import time
from datetime import date, datetime
from decimal import Decimal

from fastapi import FastAPI, Request
from fastapi.responses import JSONResponse
from fastapi.staticfiles import StaticFiles
from starlette.datastructures import MutableHeaders

from app.engine import Engine, EngineUnavailable, RequestTiming, request_timing
from app.queries import Statement


class ServerTiming:
    """Adds a Server-Timing header to every API answer.

    engine: what the request's query took in the engine, from sending it to
    having read the whole result. total: the whole request in this process,
    which adds validation, waiting for a pooled connection, shaping and
    encoding. The dashboard reads both for its footer, and browsers show them
    in their network panel.
    """

    def __init__(self, app):
        self.app = app

    async def __call__(self, scope, receive, send):
        # The path within this app: the internal one is mounted at /internal.
        if scope["type"] != "http" or not scope["path"].removeprefix(scope.get("root_path", "")).startswith("/api/"):
            await self.app(scope, receive, send)
            return
        started = time.perf_counter()
        timing = RequestTiming()
        token = request_timing.set(timing)

        async def send_with_timing(message):
            if message["type"] == "http.response.start":
                total_ms = (time.perf_counter() - started) * 1000
                MutableHeaders(scope=message).append(
                    "Server-Timing", f"engine;dur={timing.engine_seconds * 1000:.2f}, total;dur={total_ms:.2f}")
            await send(message)

        try:
            await self.app(scope, receive, send_with_timing)
        finally:
            request_timing.reset(token)


def _encode(value):
    # Amounts leave as JSON numbers. A double holds every amount these
    # tables can hold to the cent, and the dashboard only displays them.
    if isinstance(value, Decimal):
        return float(value)
    if isinstance(value, (date, datetime)):
        return value.isoformat()
    raise TypeError(f"cannot encode {type(value).__name__}")


class Answer(JSONResponse):
    """JSON for rows as the driver returns them: with decimals and dates."""

    def __init__(self, content):
        # These are business figures: no shared cache may keep them.
        super().__init__(content, headers={"Cache-Control": "no-store"})

    def render(self, content) -> bytes:
        return json.dumps(content, default=_encode, ensure_ascii=False, separators=(",", ":")).encode("utf-8")


class RevalidatedStaticFiles(StaticFiles):
    """A page's script and stylesheet, which the browser must check before reusing.

    Without a Cache-Control header a browser may keep a copy for hours. The
    page itself is always fetched fresh, so after an update it would run with
    yesterday's script: new buttons, and nothing listening to them.
    """

    def file_response(self, *args, **kwargs):
        response = super().file_response(*args, **kwargs)
        response.headers["Cache-Control"] = "no-cache"
        return response


def add_common_parts(app: FastAPI, engine: Engine) -> None:
    """The timing header, the answer when the engine is away, and /healthz."""
    app.add_middleware(ServerTiming)

    @app.exception_handler(EngineUnavailable)
    async def engine_unavailable(_: Request, __: EngineUnavailable):
        # The cause is in the log. The caller only needs to know to try again.
        return JSONResponse({"detail": "The analytics engine is not available right now."}, status_code=503)

    @app.get("/healthz", include_in_schema=False)
    async def healthz():
        """Healthy when the engine answers a trivial query within three seconds."""
        try:
            await asyncio.wait_for(engine.fetch(Statement("SELECT 1", None)), timeout=3)
        except (EngineUnavailable, asyncio.TimeoutError):
            return JSONResponse({"status": "engine unreachable"}, status_code=503)
        return {"status": "ok"}
