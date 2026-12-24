#!/usr/bin/env python3
"""Checks that release.sh never makes an unlabelled unsigned package, and that the workflows stay safe to run."""

import os
import re
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
WORKFLOWS = sorted((ROOT / ".github/workflows").glob("*.yml"))
SIGNED = {
    "MOCHI_RELEASE_SIGN_IDENTITY": "Developer ID Application: Example (TEAM)",
    "MOCHI_NOTARY_PROFILE": "example",
}

# Stands in for the real build: notes the identity it was given and leaves a minimal app.
FAKE_BUILD = """#!/bin/bash
set -e
echo "$MOCHI_SIGN_IDENTITY" > built-with
mkdir -p build/dev/Mochi.app/Contents/MacOS
cp /usr/bin/true build/dev/Mochi.app/Contents/MacOS/Mochi
"""


def script_lines(workflow):
    """Yields (line number, text) for everything a workflow hands to a shell."""
    indent = None
    for number, line in enumerate(workflow.read_text().splitlines(), 1):
        depth = len(line) - len(line.lstrip())
        if indent is not None and line.strip() and depth <= indent:
            indent = None
        if indent is not None:
            yield number, line
        elif match := re.match(r"\s*(?:- )?run:\s*(.*)", line):
            if match[1][:1] in ("|", ">"):
                indent = line.index("run:")
            else:
                yield number, line


class ReleaseScriptTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)
        (self.root / "scripts").mkdir()
        shutil.copy(ROOT / "scripts/release.sh", self.root / "scripts")
        self.write("scripts/dev.sh", FAKE_BUILD)
        for name, text in {"VERSION": "9.9.9", "BUILD_NUMBER": "1", "LICENSE": "", "THIRD_PARTY_NOTICES.md": ""}.items():
            (self.root / name).write_text(text + "\n")
        for tool in ("codesign", "xcrun"):
            self.write(f"bin/{tool}", "#!/bin/bash\nexit 0\n")
        self.write("bin/hdiutil", '#!/bin/bash\ntouch "${@: -1}"\n')

    def write(self, name, text):
        path = self.root / name
        path.parent.mkdir(exist_ok=True)
        path.write_text(text)
        path.chmod(0o755)

    def package(self, **settings):
        env = {key: value for key, value in os.environ.items() if not key.startswith("MOCHI_")}
        env["PATH"] = f"{self.root / 'bin'}:{env['PATH']}"
        return subprocess.run(
            ["bash", "scripts/release.sh", "v9.9.9"], cwd=self.root, env=env | settings, capture_output=True, text=True
        )

    def packages(self):
        return sorted(path.name for path in (self.root / "build/releases").glob("Mochi-*"))

    def assertRefused(self, result):
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("MOCHI_ALLOW_ADHOC=1", result.stderr)
        self.assertFalse((self.root / "built-with").exists(), "it should stop before building")

    def test_refuses_to_package_without_signing_details(self):
        self.assertRefused(self.package())

    def test_refuses_to_package_a_signed_app_apple_has_not_checked(self):
        self.assertRefused(self.package(MOCHI_RELEASE_SIGN_IDENTITY=SIGNED["MOCHI_RELEASE_SIGN_IDENTITY"]))

    def test_an_allowed_unsigned_package_says_so_in_its_name(self):
        result = self.package(MOCHI_ALLOW_ADHOC="1")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((self.root / "built-with").read_text(), "-\n")
        self.assertEqual(len(self.packages()), 4)
        for name in self.packages():
            self.assertRegex(name, r"^Mochi-v9\.9\.9-[a-z0-9_]+-adhoc\.(zip|dmg)(\.sha256)?$")

    def test_a_signed_release_keeps_the_names_the_updater_looks_for(self):
        for settings in (SIGNED, SIGNED | {"MOCHI_ALLOW_ADHOC": "1"}):
            result = self.package(**settings)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual((self.root / "built-with").read_text().strip(), SIGNED["MOCHI_RELEASE_SIGN_IDENTITY"])
            self.assertEqual(
                self.packages(),
                [f"Mochi-v9.9.9-universal.{kind}" for kind in ("dmg", "dmg.sha256", "zip", "zip.sha256")],
            )


class WorkflowTests(unittest.TestCase):
    def test_scripts_never_have_values_pasted_into_them(self):
        found = [f"{w.name}:{n}: {line.strip()}" for w in WORKFLOWS for n, line in script_lines(w) if "${{" in line]
        self.assertEqual(found, [], "pass the value through env: and use it as a quoted shell variable")

    def test_actions_are_pinned_to_exact_commits(self):
        for workflow in WORKFLOWS:
            for line in re.findall(r"uses:.*", workflow.read_text()):
                self.assertRegex(line, r"^uses: [\w./-]+@[0-9a-f]{40} # v\d+\.\d+\.\d+$", workflow.name)

    def test_checkouts_do_not_leave_the_token_behind(self):
        for workflow in WORKFLOWS:
            text = workflow.read_text()
            self.assertEqual(text.count("actions/checkout@"), text.count("persist-credentials: false"), workflow.name)

    def test_dependabot_only_watches_folders_that_exist(self):
        for folder in re.findall(r"directory: (\S+)", (ROOT / ".github/dependabot.yml").read_text()):
            self.assertTrue((ROOT / folder.strip("\"'").lstrip("/")).is_dir(), folder)


if __name__ == "__main__":
    unittest.main()
