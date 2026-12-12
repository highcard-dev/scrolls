"""Assign the release tag to the exact manifest verified by the second summon."""
import re
import sys
from urllib.request import Request

from registry import http, manifest_url, media, read_manifest, registry_grant

release, destination = sys.argv[1:]
target, tag = destination.rsplit(":", 1)
repo, digest = release.split("@")
if target != repo or not re.fullmatch(r"sha256:[a-f0-9]{64}", digest) or not re.fullmatch(r"[\w.-]+-prebuild", tag):
    raise ValueError("Expected a verified release in the destination repository")
token = registry_grant(repo)["token"]
_, manifest = read_manifest(repo, digest, token)
headers = {"Authorization": "Bearer " + token, "Content-Type": media}
with http.open(Request(manifest_url(repo, tag), method="PUT", data=manifest, headers=headers), timeout=90) as response:
    if response.status != 201 or response.headers.get("Docker-Content-Digest") != digest:
        raise ValueError("Registry did not confirm the verified release digest")
