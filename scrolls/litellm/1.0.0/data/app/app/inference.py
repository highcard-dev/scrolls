"""Owner-only inference surface. Keep the upstream admin API on the internal port."""
import asyncio
import os
from contextlib import asynccontextmanager
from pathlib import Path

import httpx
import uvicorn
from fastapi import FastAPI, HTTPException, Request
from fastapi.responses import StreamingResponse
from starlette.background import BackgroundTask


@asynccontextmanager
async def lifespan(app):
    process = await asyncio.create_subprocess_exec(
        "/app/docker-entrypoint.sh", "proxy", "--host", "0.0.0.0",
        "--port", "4000", "--config", "/scroll/config.yaml")
    try:
        async with httpx.AsyncClient(base_url="http://127.0.0.1:4000", timeout=120, trust_env=False) as client:
            app.state.client = client
            app.state.key = Path("/credentials/SIDEBAR_KEY").read_text().strip()
            app.state.initialized = False
            app.state.lock = asyncio.Lock()
            yield
    finally:
        if process.returncode is None:
            process.terminate()
        await process.wait()


app = FastAPI(lifespan=lifespan, openapi_url=None, docs_url=None, redoc_url=None)


async def configure_key(client, key):
    headers = {"Authorization": "Bearer " + key}
    result = await client.get("/v1/models", headers=headers)
    if result.status_code in (401, 403):
        result = await client.post("/key/generate", headers={
            "Authorization": "Bearer " + os.environ["LITELLM_MASTER_KEY"]
        }, json={"key": key, "key_alias": "sidebar", "models": ["all-proxy-models"],
                 "allowed_routes": ["/v1/models", "/v1/chat/completions", "/v1/responses"]})
        result.raise_for_status()
        result = await client.get("/v1/models", headers=headers)
    result.raise_for_status()


@app.get("/ready")
async def ready():
    try:
        response = await app.state.client.get("/health/readiness", timeout=2)
        response.raise_for_status()
        async with app.state.lock:
            if not app.state.initialized:
                await configure_key(app.state.client, app.state.key)
                app.state.initialized = True
    except httpx.HTTPError:
        raise HTTPException(503)
    return {"ready": True}


@app.get("/v1/models")
@app.post("/v1/chat/completions")
@app.post("/v1/responses")
async def inference(request: Request):
    if not request.headers.get("x-druid-subject") or not request.headers.get("x-druid-deployment-id"):
        raise HTTPException(403)
    if not app.state.initialized:
        raise HTTPException(503)
    client = app.state.client
    body = None
    if request.method == "POST":
        data = await request.json()
        if not isinstance(data, dict) or not isinstance(data.get("model"), str):
            raise HTTPException(400)
        field = "input" if request.url.path == "/v1/responses" else "messages"
        body = {key: data[key] for key in ("model", field, "stream", "tools", "store",
                                          "temperature", "max_tokens", "max_output_tokens") if key in data}
        if not isinstance(body.get("tools", []), list) or any(
            not isinstance(tool, dict) or tool.get("type") != "function" for tool in body.get("tools", [])
        ):
            raise HTTPException(400)
    # No caller-supplied path, query, credentials, provider overrides or forwarding headers.
    outgoing = client.build_request(request.method, request.url.path, json=body,
                                    headers={"Authorization": "Bearer " + app.state.key})
    response = await client.send(outgoing, stream=True)
    if not response.is_success:
        await response.aclose()
        raise HTTPException(response.status_code if response.status_code >= 400 else 502)
    return StreamingResponse(response.aiter_bytes(), media_type=response.headers.get("content-type"),
                             background=BackgroundTask(response.aclose))


if __name__ == "__main__":
    uvicorn.run(app, host="0.0.0.0", port=4001, access_log=False)
