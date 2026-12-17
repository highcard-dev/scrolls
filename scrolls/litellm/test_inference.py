import os
import sys
import unittest
from pathlib import Path
from unittest.mock import patch
import httpx

sys.path.insert(0, str(Path(__file__).parent / "1.0.0/data/app/app"))
from inference import app, configure_key


class PrivateInference(unittest.IsolatedAsyncioTestCase):
    async def test_only_scoped_inference_reaches_litellm(self):
        requests = []
        def upstream(request):
            requests.append(request)
            return httpx.Response(200, json={"data":[]})
        app.state.key = "virtual"
        app.state.initialized = True
        async with httpx.AsyncClient(base_url="http://localhost", transport=httpx.MockTransport(upstream)) as client:
            app.state.client = client
            async with httpx.AsyncClient(base_url="https://test", transport=httpx.ASGITransport(app=app)) as browser:
                self.assertEqual((await browser.get("/v1/models")).status_code,403)
                browser.headers.update({"x-druid-subject":"owner","x-druid-deployment-id":"test","authorization":"Bearer browser"})
                self.assertEqual((await browser.post("/key/generate")).status_code,404)
                self.assertEqual((await browser.get("/v1/models")).status_code,200)
        self.assertEqual(len(requests),1)
        self.assertEqual(requests[0].headers["authorization"],"Bearer virtual")
        self.assertNotIn("x-druid-subject",requests[0].headers)

    async def test_provisions_only_once(self):
        keys=[]
        def upstream(request):
            if request.url.path == "/key/generate":
                self.assertEqual(request.headers["authorization"],"Bearer admin")
                keys.append(request.content)
            return httpx.Response(200 if keys else 401,json={})
        with patch.dict(os.environ,LITELLM_MASTER_KEY="admin"):
            async with httpx.AsyncClient(base_url="http://localhost",transport=httpx.MockTransport(upstream)) as client:
                await configure_key(client,"virtual")
                await configure_key(client,"virtual")
        self.assertEqual(len(keys),1)
