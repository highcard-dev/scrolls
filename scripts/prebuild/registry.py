"""Read and promote hosted Scroll manifests using an owner-granted repository token."""
import hashlib
import json
import os
import re
from urllib.parse import urlsplit
from urllib.request import HTTPRedirectHandler, Request, build_opener


class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, *args):
        return None


http = build_opener(NoRedirect)
media = "application/vnd.oci.image.manifest.v1+json"


def authorized_request(url, token, method="GET", data=None):
    if urlsplit(url).scheme != "https":
        raise ValueError("Expected an HTTPS endpoint")
    headers = {"Authorization": "Bearer " + token}
    if data is not None:
        data = json.dumps(data).encode()
        headers["Content-Type"] = "application/json"
    return http.open(Request(url, method=method, data=data, headers=headers), timeout=30)


def registry_grant(repo):
    host, path = repo.split("/", 1)
    if host != "artifacts.druid.gg" or not re.fullmatch(r"druid-team/[a-z0-9-]+", path):
        raise ValueError("Expected a team-owned Druid Scroll repository")
    url = os.environ["DRUID_PLATFORM_URL"].rstrip("/") + "/auth/v1/registry/token"
    with authorized_request(url, os.environ["DRUID_API_KEY"], "POST", {"repository": path, "action": "push"}) as response:
        grant = json.load(response)
    if grant["registry"] != host or not grant["token"] or grant["expires_in"] < 30:
        raise ValueError("Invalid repository grant")
    return grant


def manifest_url(repo, reference):
    host, path = repo.split("/", 1)
    if not re.fullmatch(r"[a-zA-Z0-9_][a-zA-Z0-9_.-]{0,127}|sha256:[a-f0-9]{64}", reference):
        raise ValueError("Invalid OCI reference")
    return f"https://{host}/v2/{path}/manifests/{reference}"


def read_manifest(repo, reference, token):
    headers = {"Authorization": "Bearer " + token, "Accept": media}
    with http.open(Request(manifest_url(repo, reference), headers=headers), timeout=60) as response:
        manifest = response.read(16 * 1024 * 1024 + 1)
        digest = response.headers.get("Docker-Content-Digest")
    if (len(manifest) > 16 * 1024 * 1024 or digest != "sha256:" + hashlib.sha256(manifest).hexdigest()
            or reference.startswith("sha256:") and reference != digest):
        raise ValueError("Registry returned a different manifest")
    return digest, manifest
