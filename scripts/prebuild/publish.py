"""Run the staged publisher with a renewable, repository-scoped registry grant."""
import json
import os
import re
import subprocess
import sys
import time
from urllib.error import HTTPError, URLError
from urllib.parse import urlsplit
from urllib.request import HTTPRedirectHandler, Request, build_opener


class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, *args):
        return None


http = build_opener(NoRedirect)
platform = os.environ["DRUID_PLATFORM_URL"].rstrip("/")
operator = os.environ["DRUID_OPERATOR_URL"].rstrip("/")
key = os.environ["DRUID_API_KEY"]
deployment, target, dev_image = sys.argv[1:]
if not re.fullmatch(r"[a-zA-Z0-9-]+", deployment):
    raise ValueError("Invalid deployment ID")
registry, repository = target.rsplit(":", 1)[0].split("/", 1)
if registry != "artifacts.druid.gg" or not repository.startswith("druid-team/"):
    raise ValueError("Expected a DruidTeam Scroll target")


def request(url, method="GET", token=None, data=None, headers=None):
    if urlsplit(url).scheme != "https":
        raise ValueError("Expected an HTTPS endpoint")
    headers = dict(headers or {})
    if token:
        headers["Authorization"] = "Bearer " + token
    if data is not None:
        data = json.dumps(data).encode()
        headers["Content-Type"] = "application/json"
    with http.open(Request(url, data=data, headers=headers, method=method), timeout=30) as res:
        return res.read(65536)


def user_token():
    return json.loads(request(platform + "/auth/v2/token", token=key))["token"]


owner = json.loads(request(platform + "/auth/v2/get-session", token=key))["user"]["id"]
if not owner:
    raise ValueError("Missing deployment owner")
service = {"run": "persistent", "procedures": [{
    "id": "files", "image": dev_image, "expectedPorts": [{"name": "webdav"}],
    "mounts": [{"volume": "publisher", "sub_path": "control", "path": "/control"}],
    "command": ["druid-dev", "--root", "/control", "--listen", ":8084",
                "--runtime-id", deployment, "--owner-id", owner,
                "--auth-jwks-url", platform + "/auth/v2/jwks"],
}]}
request(operator + "/" + deployment + "/api/v1/scroll/commands/prebuild_files", "PUT", user_token(), service)
subprocess.run(["druid", "run", deployment, "prebuild_files"], check=True)
for attempt in range(60):
    endpoints = json.loads(request(platform + "/engine/api/v1/deployment/" + deployment + "/endpoints", token=key))
    address = next((e["url"] for e in endpoints if e["name"] == "webdav" and e.get("url")), "")
    if address:
        url = address if "://" in address else "https://" + address
        parsed = urlsplit(url)
        if (parsed.scheme != "https" or parsed.username or parsed.password or parsed.query or parsed.fragment
                or parsed.path not in ("", "/") or not re.fullmatch(r"webdav-[a-z0-9-]+\.drd\.gg", parsed.netloc)):
            raise ValueError("Unexpected hosted file-service address")
        files = url.rstrip("/")
        try:
            if request(files + "/health") == b"ok":
                break
        except (HTTPError, URLError):
            pass
    time.sleep(5)
else:
    raise TimeoutError("The publisher file service did not become ready")


def renew():
    grant = json.loads(request(platform + "/auth/v1/registry/token", "POST", key,
                               {"repository": repository, "action": "push"}))
    if grant["registry"] != registry or not grant["token"] or grant["expires_in"] < 30:
        raise ValueError("Invalid repository grant")
    token = user_token()
    request(files + "/webdav/grant.next", "PUT", token, {"registry": registry, "token": grant["token"]})
    request(files + "/webdav/grant.next", "MOVE", token, headers={"Destination": files + "/webdav/grant.json", "Overwrite": "T"})
    return time.monotonic() + grant["expires_in"] / 2


refresh_at = renew()
try:
    subprocess.run(["druid", "run", deployment, "publish_prebuild"], check=True)
    while True:
        if time.monotonic() >= refresh_at:
            refresh_at = renew()
        queue = json.loads(subprocess.check_output(["druid", "queue", deployment]))
        state = queue.get("publish_prebuild", {}).get("push", {}).get("status")
        if state == "error":
            raise RuntimeError("The in-cluster druid push failed")
        if state == "done":
            break
        time.sleep(5)
    result = request(files + "/api/v1/files?path=result", token=user_token()).decode().strip()
    if not re.fullmatch(re.escape(registry + "/" + repository) + r"@sha256:[a-f0-9]{64}", result):
        raise ValueError("Publisher returned an unexpected artifact")
    print(result)
finally:
    request(files + "/webdav/grant.json", "DELETE", user_token())
