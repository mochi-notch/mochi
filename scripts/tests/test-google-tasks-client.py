import json
from pathlib import Path
import runpy
import subprocess
import sys
import tempfile
import unittest

read_client = runpy.run_path(str(Path(__file__).resolve().parents[1] / "prepare-google-tasks-client.py"))["read_client"]


class GoogleClientTests(unittest.TestCase):
    def test_staged_client_is_readable_by_other_mac_accounts(self):
        with tempfile.TemporaryDirectory() as directory:
            source = Path(directory) / "source.json"
            destination = Path(directory) / "Resources" / "google-tasks-client.json"
            source.write_text(json.dumps({"installed": {"client_id": "fixture.apps.googleusercontent.com"}}))
            script = Path(__file__).resolve().parents[1] / "prepare-google-tasks-client.py"
            result = subprocess.run([sys.executable, str(script), str(source), str(destination)], capture_output=True)
            self.assertEqual(result.returncode, 0)
            self.assertEqual(destination.stat().st_mode & 0o777, 0o644)
            self.assertNotIn(b"fixture.apps", result.stdout)

    def read(self, document):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "client.json"
            path.write_text(json.dumps(document))
            return read_client(path)

    def test_bundle_contains_only_app_registration(self):
        client = self.read({"installed": {"client_id": "fixture.apps.googleusercontent.com",
            "client_secret": "fixture", "project_id": "fixture-project",
            "token_uri": "https://untrusted.invalid/token", "redirect_uris": ["http://localhost"]}})
        self.assertEqual(client, {"installed": {"client_id": "fixture.apps.googleusercontent.com", "client_secret": "fixture"}})

    def test_user_tokens_and_wrong_client_types_are_rejected(self):
        fixtures = [
            {"web": {"client_id": "fixture.apps.googleusercontent.com"}},
            {"installed": {"client_id": "fixture.apps.googleusercontent.com", "refresh_token": "fixture"}},
            {"installed": {"client_id": "fixture.apps.googleusercontent.com"}, "access_token": "fixture"},
            {"installed": {"client_id": "invalid-client"}},
        ]
        for fixture in fixtures:
            with self.subTest(fixture=fixture), self.assertRaises(ValueError):
                self.read(fixture)


if __name__ == "__main__":
    unittest.main()
