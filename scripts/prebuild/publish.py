"""Run druid push in the installer, renewing only its repository grant."""
import json
import os
import re
import subprocess
import sys
import time

from registry import authorized_request, read_manifest, registry_grant

deployment, candidate = sys.argv[1:]
if not re.fullmatch(r"[a-zA-Z0-9-]+", deployment):
    raise ValueError("Invalid deployment ID")
repo, tag = candidate.rsplit(":", 1)
operator = os.environ["DRUID_OPERATOR_URL"].rstrip("/")
projection = f"{operator}/{deployment}/api/v1/scroll/commands/publish_prebuild/registry-grant"


def user_token():
    url = os.environ["DRUID_PLATFORM_URL"].rstrip("/") + "/auth/v2/token"
    with authorized_request(url, os.environ["DRUID_API_KEY"]) as response:
        return json.load(response)["token"]


def renew():
    grant = registry_grant(repo)
    with authorized_request(projection, user_token(), "PUT", {"registry": grant["registry"], "token": grant["token"]}):
        pass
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
    digest, _ = read_manifest(repo, tag, registry_grant(repo)["token"])
    print(repo + "@" + digest)
finally:
    with authorized_request(projection, user_token(), "DELETE"):
        pass
