import io
import json
import os
import runpy
import sys
import unittest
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
            if url.endswith("/auth/v2/token"):
                self.assertEqual(token, "owner-key")
                return io.BytesIO(b'{"token":"operator-jwt"}')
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
        with (patch.dict(os.environ, env), patch.object(sys, "argv", ["publish.py", "installer", self.repo + ":" + self.tag]),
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


if __name__ == "__main__":
    unittest.main()
