import base64
import io
import json
import os
import runpy
import sys
import tempfile
import unittest
from urllib.error import HTTPError
from contextlib import redirect_stdout
from pathlib import Path
from unittest.mock import patch

prebuild = Path(__file__).resolve().parents[1] / "prebuild"
sys.path.insert(0, str(prebuild))
import registry


class PublishTest(unittest.TestCase):
    repo = "artifacts.druid.gg/druid-team/scroll-lgsm"
    tag = "cs2server-prebuild-123-1"
    digest = "sha256:" + "1" * 64

    def run_publisher(self, states):
        events = []
        self.events = events
        def request(url, token, method="GET", data=None):
            self.assertEqual(url, "https://operator.example/installer/api/v1/scroll/commands/publish_prebuild/registry-grant")
            self.assertEqual(token, "operator-jwt")
            events.append((method, data))
            return io.BytesIO()
        def grant(repo):
            self.assertEqual(repo, self.repo)
            return {"registry": "artifacts.druid.gg", "token": "grant-" + str(len(events)), "expires_in": 40}
        def queue(args):
            self.assertEqual(args, ["druid", "queue", "installer"])
            return json.dumps({"publish_prebuild": {"push": {"status": next(states)}}})
        env = {"DRUID_OPERATOR_URL": "https://operator.example", "DRUID_PLATFORM_URL": "https://platform.example", "DRUID_API_KEY": "owner-key"}
        output = io.StringIO()
        with (patch.dict(os.environ, env), patch("registry.owner_token", return_value="operator-jwt"), patch.object(sys, "argv", ["publish.py", "installer", self.repo + ":" + self.tag]),
              patch("registry.authorized_request", side_effect=request), patch("registry.registry_grant", side_effect=grant),
              patch("registry.read_manifest", return_value=(self.digest, b"")) as read, patch("time.sleep"),
              patch("time.monotonic", side_effect=[0, 1, 22, 23]), patch("subprocess.run") as run,
              patch("subprocess.check_output", side_effect=queue), redirect_stdout(output)):
            runpy.run_path(str(prebuild / "publish.py"), run_name="__main__")
            run.assert_called_once_with(["druid", "run", "installer", "publish_prebuild"], check=True)
            read.assert_called_once_with(self.repo, self.tag, "grant-2")
        return output.getvalue().strip()

    def test_renews_and_removes_projected_token(self):
        self.assertEqual(self.run_publisher(iter(["running", "done"])), self.repo + "@" + self.digest)
        self.assertEqual(self.events, [
            ("PUT", {"registry": "artifacts.druid.gg", "token": "grant-0"}),
            ("PUT", {"registry": "artifacts.druid.gg", "token": "grant-1"}),
            ("DELETE", None),
        ])

    def test_failed_publisher_revokes_projection(self):
        with self.assertRaisesRegex(RuntimeError, "in-cluster druid push failed"):
            self.run_publisher(iter(["error"]))
        self.assertEqual([method for method, _ in self.events], ["PUT", "DELETE"])


class OwnerTokenTest(unittest.TestCase):
    def test_recovers_from_429_and_reuses_the_jwt_across_polls_until_refresh(self):
        def jwt(exp):
            payload = base64.urlsafe_b64encode(json.dumps({"exp": exp}).encode()).decode().rstrip("=")
            return "header." + payload + ".signature"
        def token_response(exp):
            return io.BytesIO(json.dumps({"token": jwt(exp)}).encode())
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "owner.jwt"
            env = {"DRUID_TOKEN_FILE": str(path), "DRUID_PLATFORM_URL": "https://platform.example", "DRUID_API_KEY": "fixture"}
            requests = [HTTPError("https://platform.example", 429, "", {"Retry-After": "65"}, None),
                        token_response(1900), token_response(2750)]
            with (patch.dict(os.environ, env), patch.object(registry.http, "open", side_effect=requests) as send,
                  patch("time.sleep") as sleep, patch("time.time") as clock):
                clock.return_value = 1000
                self.assertEqual(registry.owner_token(), jwt(1900))
                for now in range(1010, 1779, 5):
                    clock.return_value = now
                    self.assertEqual(registry.owner_token(), jwt(1900))
                self.assertEqual(send.call_count, 2)
                clock.return_value = 1780
                self.assertEqual(registry.owner_token(), jwt(2750))
                self.assertEqual(path.read_text(), jwt(2750))
                self.assertEqual(path.stat().st_mode & 0o777, 0o600)
                self.assertEqual(send.call_count, 3)
                sleep.assert_called_once_with(65)


if __name__ == "__main__":
    unittest.main()
