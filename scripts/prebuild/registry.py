"""Read and promote hosted Scroll manifests using an owner-granted repository token."""
import base64
import hashlib
import json
import os
import re
import time
from pathlib import Path
from urllib.error import HTTPError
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
    request = Request(url, method=method, data=data, headers=headers)
    for attempt in range(3):
        try:
            return http.open(request, timeout=30)
        except HTTPError as error:
            if error.code != 429 or attempt == 2:
                raise
            # Better Auth starts a fresh window after one minute without key use.
            delay = error.headers.get("Retry-After") or error.headers.get("X-Retry-After", "")
            wait = max(61, int(delay)) if delay.isdecimal() else 61
            if wait > 120:
                raise
            error.close()
            time.sleep(wait)


def token_expiry(token):
    payload = token.split(".")[1]
    return json.loads(base64.urlsafe_b64decode(payload + "=" * (-len(payload) % 4)))["exp"]


def owner_token():
    path = Path(os.environ["DRUID_TOKEN_FILE"])
    if path.exists():
        token = path.read_text().strip()
        if token_expiry(token) > time.time() + 120:
            return token
    url = os.environ["DRUID_PLATFORM_URL"].rstrip("/") + "/auth/v2/token"
    with authorized_request(url, os.environ["DRUID_API_KEY"]) as response:
        token = json.load(response)["token"]
    if token_expiry(token) <= time.time() + 120:
        raise ValueError("Auth returned an expiring operator credential")
    # Each sequential workflow owns a private temporary directory.
    with open(os.open(path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600), "w") as output:
        output.write(token)
    return token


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


if __name__ == "__main__":
    owner_token()
