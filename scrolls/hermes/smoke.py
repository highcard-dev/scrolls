"""Run with the pinned Hermes venv Python, from a clean test environment."""
import asyncio
import json
import os
from pathlib import Path
import sys
import tempfile
from aiohttp import web, ClientSession, ClientError

async def test(home):
    token = home / "token"
    token.write_text("test-before")
    calls = []
    async def completion(request):
        calls.append(request.headers.get("Authorization"))
        assert calls[-1] == "Bearer " + token.read_text()
        body = await request.json()
        msg = {"role": "assistant", "content": "DRUID_OK"}
        result = {"id": "test", "model": "druid-default", "object": "chat.completion",
                  "created": 123456, "choices": [{"index": 0, "message": msg, "finish_reason": "stop"}]}
        if body.get("stream"):
            result["choices"][0]["delta"] = result["choices"][0].pop("message")
            result["object"] += ".chunk"
            return web.Response(content_type="text/event-stream", text="data: " + json.dumps(result) + "\n\ndata: [DONE]\n\n")
        return web.json_response(result)

    api = web.Application()
    api.router.add_post("/fixture/api/v1/ai/chat/completions", completion)
    runner = web.AppRunner(api)
    await runner.setup()
    site = web.TCPSite(runner, "127.0.0.1", 0)
    await site.start()
    env = dict(DRUID_BIND="127.0.0.1", PATH=os.environ["PATH"], HOME=str(home), HERMES_HOME=str(home / "agent"),
               DRUID_TOKEN_FILE=str(token), DRUID_API_URL=f"http://127.0.0.1:{runner.addresses[0][1]}/fixture")
    proc = await asyncio.create_subprocess_exec(sys.executable, "-B", str(Path(__file__).parent / "1.0.0/data/home/bridge/druid.py"), env=env)
    try:
        async with ClientSession("http://127.0.0.1:8788") as c:
            for _ in range(90):
                if proc.returncode is not None:
                    raise RuntimeError("Hermes stopped")
                try:
                    async with c.get("/healthz") as r:
                        if r.status == 200:
                            break
                except ClientError:
                    pass
                await asyncio.sleep(1)
            else:
                raise TimeoutError("Hermes didn't start")
            assert (await c.get("/workspace")).status == 403
            c.headers.update({"X-Druid-Subject": "tester", "X-Druid-Deployment-Id": "fixture"})
            async def post(path, body):
                async with c.post(path, json=body) as r:
                    assert r.status == 200, (path, r.status, await r.text())
                    return await r.json()
            assert (await c.get("/api/config")).status == 404
            await post("/workspace/profile", {"original":"", "content":"Test profile"})
            assert (await (await c.get("/workspace")).json())["profile"] == "Test profile"
            assert (await c.post("/tools", json={"enabled":["terminal"]})).status == 400
            assert (await post("/tools", {"enabled":["todo","memory"]}))["enabled"] == ["memory","todo"]
            assert (await (await c.get("/v1/toolsets")).json())["data"]
            assert (await (await c.get("/results/fixture")).json())["output"] is None
            session = (await post("/api/sessions", {}))["session"]["id"]
            for value in ("test-before", "test-after"):
                token.write_text(value)
                turn = await post(f"/api/sessions/{session}/chat", {"message":"Say DRUID_OK"})
                assert "DRUID_OK" in turn["message"]["content"], turn["message"]["content"][:250]
                assert "Bearer " + value in calls
            assert len((await (await c.get(f"/api/sessions/{session}/messages")).json())["data"]) >= 4
            job = (await post("/api/jobs", {"name":"Fixture","prompt":"Test task","schedule":"0 9 * * 1"}))["job"]
            await post("/api/jobs/" + job["id"] + "/pause", {})
            assert (await (await c.get("/api/jobs")).json())["jobs"]
            print("Hermes integration passed", flush=True)
    finally:
        if proc.returncode is None:
            proc.terminate()
            await asyncio.wait_for(proc.wait(), 20)
        await runner.cleanup()
        await asyncio.sleep(1)

with tempfile.TemporaryDirectory() as tmp:
    asyncio.run(test(Path(tmp)))
