"""Private Druid management adapter and loopback-only Hermes model transport."""
import asyncio
import json
import os
from pathlib import Path
import secrets
import signal
import sys

from aiohttp import ClientError, ClientSession, ClientTimeout, web

HOME = Path(os.environ["HERMES_HOME"])
TOKEN = Path(os.environ["DRUID_TOKEN_FILE"])
RUNTIME = os.environ["DRUID_API_URL"].rstrip("/") + "/api/v1/ai"
DEPLOYMENT = os.environ["DRUID_API_URL"].rstrip("/").split("/")[-1]
HERMES = "http://127.0.0.1:8642"
MODEL = "http://127.0.0.1:8787/v1"
KEY = secrets.token_urlsafe(36)
LOCAL = secrets.token_urlsafe(36)
FILES = {"persona": "SOUL.md", "notes": "memories/MEMORY.md", "profile": "memories/USER.md"}


TOOLS = ("memory", "todo", "session_search", "skills")
PREFERENCES = HOME / "druid-tools.json"


def enabled_tools():
    saved = json.loads(PREFERENCES.read_text()) if PREFERENCES.exists() else TOOLS
    return [tool for tool in TOOLS if tool in saved]


def write_private(file, value):
    tmp = file.with_name(secrets.token_hex(16))
    tmp.write_text(value)
    tmp.replace(file)


def configure():
    HOME.mkdir(parents=True, exist_ok=True)
    tools = enabled_tools() + ["no_mcp"]
    config = {
        "model": {"provider": "custom", "default": "druid-default", "base_url": MODEL,
                  "api_mode": "chat_completions", "context_length": 65536},
        "platform_toolsets": {"api_server": tools, "cron": tools},
        "fallback_providers": [],
    }
    write_private(HOME / "config.yaml", json.dumps(config, indent=2))
    if not (HOME / "SOUL.md").exists():
        (HOME / "SOUL.md").write_text("You are Hermes, a private assistant in Druid. Be clear, practical and concise.")


async def serve():
    configure()
    async with ClientSession(timeout=ClientTimeout(total=305)) as client:
        async def infer(request):
            if request.headers.get("Authorization") != "Bearer " + LOCAL:
                raise web.HTTPUnauthorized()
            # Read the projected volume every time so kubelet rotation is transparent.
            headers = {"Authorization": "Bearer " + TOKEN.read_text().strip(),
                       "Content-Type": "application/json"}
            async with client.request(request.method, RUNTIME + request.path[3:],
                                      data=await request.read(), headers=headers,
                                      allow_redirects=False) as upstream:
                if upstream.status != 200:
                    return web.json_response({"error": {"message": "Druid inference unavailable"}},
                                             status=upstream.status if upstream.status >= 400 else 502)
                response = web.StreamResponse(headers={"Content-Type": upstream.headers["Content-Type"]})
                await response.prepare(request)
                async for chunk in upstream.content.iter_any():
                    await response.write(chunk)
                return response

        async def admin(request):
            # Ingress is restricted to Envoy. Its owner-only policy sets both headers.
            if (not request.headers.get("X-Druid-Subject") or
                    request.headers.get("X-Druid-Deployment-Id") != DEPLOYMENT):
                raise web.HTTPForbidden()
            if request.method != "GET" and request.content_type != "application/json":
                raise web.HTTPUnsupportedMediaType()
            path = request.path
            body = await request.json() if request.method != "GET" else {}
            if not isinstance(body, dict):
                raise web.HTTPBadRequest()
            if path == "/tools":
                if request.method == "POST":
                    selection = body.get("enabled")
                    if not isinstance(selection, list) or not all(item in TOOLS for item in selection):
                        raise web.HTTPBadRequest()
                    write_private(PREFERENCES, json.dumps(selection))
                    configure()
                return web.json_response({"enabled": enabled_tools(), "available": TOOLS})
            if path.startswith("/results/"):
                directory = HOME / "cron" / "output" / request.match_info["id"]
                if any(p.is_symlink() for p in (directory, directory.parent, directory.parent.parent)):
                    raise web.HTTPForbidden()
                latest = max(directory.glob("*.md"), default=None)
                if latest is None or latest.is_symlink() or not latest.is_file():
                    return web.json_response({"output": None})
                with latest.open(errors="replace") as f:
                    return web.json_response({"output": f.read(64000)})
            if path == "/workspace":
                return web.json_response({k: read_note(v) for k, v in FILES.items()})
            if path.startswith("/workspace/"):
                file = HOME / FILES[request.match_info["file"]]
                if file.is_symlink() or file.parent.is_symlink():
                    raise web.HTTPForbidden()
                content = body.get("content")
                if not isinstance(content, str) or len(content) > 16000:
                    raise web.HTTPBadRequest()
                if body.get("original") != read_note(FILES[request.match_info["file"]]):
                    raise web.HTTPConflict()
                file.parent.mkdir(parents=True, exist_ok=True)
                write_private(file, content)
                return web.json_response({"saved": True})
            if path == "/api/jobs" and request.method == "POST":
                fields = ("name", "schedule", "prompt")
            elif path.endswith("/chat"):
                fields = ("message",)
            else:
                fields = ()
            if set(body) != set(fields) or any(not isinstance(v, str) or not v.strip() for v in body.values()):
                raise web.HTTPBadRequest()
            if path == "/api/jobs" and request.method == "GET":
                path += "?include_disabled=true"
            if path == "/api/sessions":
                path += "?source=api_server&limit=100"
            try:
                async with client.request(request.method, HERMES + path,
                                          headers={"Authorization": "Bearer " + KEY},
                                          json=body if request.method != "GET" else None,
                                          allow_redirects=False) as upstream:
                    if not 200 <= upstream.status < 300:
                        return web.json_response({"error": "Hermes rejected this request"},
                                                 status=400 if upstream.status == 400 else 502)
                    return web.json_response(await upstream.json(), headers={"Cache-Control": "no-store"})
            except (ClientError, TimeoutError):
                raise web.HTTPServiceUnavailable()

        async def health(_):
            try:
                async with client.get(HERMES + "/v1/models", headers={"Authorization": "Bearer " + KEY},
                                      timeout=3, allow_redirects=False) as r:
                    return web.Response(status=200 if r.status == 200 else 503)
            except (ClientError, TimeoutError):
                raise web.HTTPServiceUnavailable()

        model = web.Application(client_max_size=4 << 20)
        model.router.add_post("/v1/chat/completions", infer)
        model.router.add_get("/v1/models", infer)
        async def no_store(_, response):
            response.headers["Cache-Control"] = "no-store"

        private = web.Application(client_max_size=128 << 10)
        private.on_response_prepare.append(no_store)
        private.router.add_get("/healthz", health)
        for route in ["/tools", "/results/{id:[a-zA-Z0-9_-]+}", "/api/sessions", "/api/sessions/{id:[a-zA-Z0-9_-]+}/messages",
                      "/api/jobs", "/v1/toolsets", "/workspace"]:
            private.router.add_get(route, admin)
        for route in ["/tools", "/api/sessions", "/api/sessions/{id:[a-zA-Z0-9_-]+}/chat",
                      "/api/jobs", "/api/jobs/{id:[a-zA-Z0-9_-]+}/{action:pause|resume|run}",
                      "/workspace/{file:persona|notes|profile}"]:
            private.router.add_post(route, admin)
        runners = []
        for app, host, port in [(model, "127.0.0.1", 8787), (private, os.environ.get("DRUID_BIND", "0.0.0.0"), 8788)]:
            runner = web.AppRunner(app, access_log=None)
            await runner.setup()
            await web.TCPSite(runner, host, port).start()
            runners.append(runner)
        env = {k: v for k, v in os.environ.items() if not k.startswith("DRUID_")}
        env.update(HERMES_DISABLE_LAZY_INSTALLS="1", API_SERVER_KEY=KEY, API_SERVER_HOST="127.0.0.1", API_SERVER_PORT="8642",
                   OPENAI_API_KEY=LOCAL, OPENAI_BASE_URL=MODEL)
        process = await asyncio.create_subprocess_exec(
            str(Path(sys.executable).with_name("hermes")), "gateway", "run", "--no-supervise", env=env)
        for sig in (signal.SIGTERM, signal.SIGINT):
            asyncio.get_running_loop().add_signal_handler(sig, process.terminate)
        status = await process.wait()
        for runner in runners:
            await runner.cleanup()
        return status


def read_note(name):
    file = HOME / name
    if file.is_symlink() or file.parent.is_symlink():
        raise web.HTTPForbidden()
    return file.read_text() if file.is_file() else ""


if __name__ == "__main__":
    os.umask(0o077)
    sys.exit(asyncio.run(serve()))
