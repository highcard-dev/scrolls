"""Assign the release tag to the exact manifest verified by the second summon."""
import hashlib
import json
import os
import re
import sys
from urllib.request import HTTPRedirectHandler, Request, build_opener


class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, *args):
        return None


release, destination = sys.argv[1:]
target, tag = destination.rsplit(":", 1)
repo, digest = release.split("@")
if (target != repo or not re.fullmatch(r"artifacts\.druid\.gg/druid-team/[a-z0-9-]+", repo)
        or not re.fullmatch(r"sha256:[a-f0-9]{64}", digest) or not re.fullmatch(r"[\w.-]+-prebuild", tag)):
    raise ValueError("Expected a verified release in the destination repository")
client = build_opener(NoRedirect)
base = os.environ["DRUID_PLATFORM_URL"].rstrip("/")
if not base.startswith("https://"):
    raise ValueError("Expected an HTTPS platform address")
ticket = Request(base + "/auth/v1/registry/token", method="POST",
                 data=json.dumps({"repository": repo.split("/", 1)[1], "action": "push"}).encode(),
                 headers={"Authorization": "Bearer " + os.environ["DRUID_API_KEY"], "Content-Type": "application/json"})
with client.open(ticket, timeout=30) as response:
    grant = json.load(response)
host, path = repo.split("/", 1)
if grant["registry"] != host or not grant["token"]:
    raise ValueError("Unexpected registry grant")
url = f"https://{host}/v2/{path}/manifests/"
media = "application/vnd.oci.image.manifest.v1+json"
headers = {"Authorization": "Bearer " + grant["token"], "Accept": media}
with client.open(Request(url + digest, headers=headers), timeout=60) as response:
    manifest = response.read(16 * 1024 * 1024 + 1)
if len(manifest) > 16 * 1024 * 1024 or "sha256:" + hashlib.sha256(manifest).hexdigest() != digest:
    raise ValueError("Registry returned a different manifest")
with client.open(Request(url + tag, method="PUT", data=manifest, headers={**headers, "Content-Type": media}), timeout=90) as response:
    if response.status != 201 or response.headers.get("Docker-Content-Digest") != digest:
        raise ValueError("Registry did not confirm the verified release digest")
