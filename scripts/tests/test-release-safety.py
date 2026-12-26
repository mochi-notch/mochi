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


# Stands in for GitHub. Each line of `attempts` is one try: conclusion, runner id, annotation, and how a second job ended.
FAKE_GH = r"""#!/usr/bin/env python3
import json, subprocess, sys
from pathlib import Path
root = Path(__file__).resolve().parents[1]
attempts = [line.split("|") for line in (root / "attempts").read_text().splitlines()]
count = root / "count"
if (root / "broken").exists():
    sys.exit("HTTP 502")
current = int(count.read_text())
path = next(arg for arg in sys.argv[2:] if arg.startswith("repos/"))
if path.endswith("/rerun-failed-jobs"):
    count.write_text(str(current + 1))
    sys.exit()
conclusion, runner, message, *other = attempts[current - 1]
if path.endswith("/jobs"):
    data = {"jobs": [{"id": 7, "conclusion": "cancelled" if runner == "0" else conclusion, "runner_id": int(runner)}]}
    data["jobs"] += [{"id": 8, "conclusion": end, "runner_id": 5} for end in other]
elif path.endswith("/annotations"):
    data = [{"message": message}, {"message": "Queue times may be longer."}]
elif "/tags" in path:
    data = [{"name": name} for name in (root / "tags").read_text().split()]
elif "/matching-refs/" in path:
    data = [{"ref": f"refs/heads/main{end}", "object": {"sha": sha}} for end, sha in (("", (root / "head").read_text()), ("-old", "abc"))]
else:
    workflow, ref = (root / "workflow").read_text().split("|")
    data = {"name": workflow, "head_branch": ref, "head_sha": "abc"}
    data |= {"status": "completed", "conclusion": conclusion, "run_attempt": current}
jq = sys.argv[sys.argv.index("--jq") + 1]
sys.stdout.write(subprocess.run(["jq", "-r", jq], input=json.dumps(data), capture_output=True, text=True, check=True).stdout)
"""
NO_MAC = "failure|0|The job was not acquired by Runner of type hosted even after multiple attempts"


@unittest.skipUnless(shutil.which("jq"), "needs jq")
class RetryTests(unittest.TestCase):
    def retry(self, attempts, tags="v1.9.9 v1.9.10", workflow="Release|v1.9.10", head="abc", broken=False):
        """Returns how many tries the run ended up with, and the script's result."""
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            (root / "bin").mkdir()
            (root / "bin/gh").write_text(FAKE_GH)
            (root / "bin/gh").chmod(0o755)
            files = {"attempts": "\n".join(attempts), "tags": tags, "workflow": workflow, "head": head, "count": "1"}
            if broken:
                files["broken"] = ""
            for name, text in files.items():
                (root / name).write_text(text)
            env = os.environ | {
                "PATH": f"{root / 'bin'}:{os.environ['PATH']}",
                "GITHUB_REPOSITORY": "example/example", "RETRY_PAUSE": "0", "RETRY_POLL": "0",
            }
            result = subprocess.run(
                ["bash", str(ROOT / "scripts/retry-run.sh"), "1"],
                env=env, capture_output=True, text=True, timeout=60,
            )
            return int((root / "count").read_text()), result

    def test_starts_again_until_a_mac_is_free(self):
        tries, result = self.retry([NO_MAC, NO_MAC, "success|5|"])
        self.assertEqual((tries, result.returncode), (3, 0), result.stderr)

    def test_gives_up_after_five_more_tries_and_says_so(self):
        tries, result = self.retry([NO_MAC] * 9)
        self.assertEqual((tries, result.returncode), (6, 1), result.stderr)

    def test_leaves_real_failures_and_cancelled_releases_alone(self):
        for attempt in ("failure|5|Process completed with exit code 1.", "cancelled|0|The run was canceled by @someone.",
                        "failure|0|The run was canceled by @someone."):
            tries, result = self.retry([attempt])
            self.assertEqual((tries, result.returncode), (1, 0), result.stderr)

    def test_starts_again_when_only_one_of_the_jobs_found_no_mac(self):
        tries, result = self.retry([NO_MAC + "|success", "success|5|"])
        self.assertEqual((tries, result.returncode), (2, 0), result.stderr)

    def test_leaves_a_release_alone_when_another_job_really_failed(self):
        tries, result = self.retry([NO_MAC + "|failure"])
        self.assertEqual((tries, result.returncode), (1, 0), result.stderr)

    def test_never_brings_back_a_version_that_was_replaced(self):
        tries, result = self.retry([NO_MAC, "success|5|"], tags="v1.9.10 v1.10.0")
        self.assertEqual((tries, result.returncode), (1, 0), result.stderr)

    def test_stops_with_an_error_when_github_does_not_answer(self):
        tries, result = self.retry([NO_MAC], broken=True)
        self.assertEqual((tries, result.returncode), (1, 1), result.stdout)

    def test_tests_start_again_only_while_their_commit_is_the_newest(self):
        for head, expected in (("abc", 2), ("def", 1)):
            tries, result = self.retry([NO_MAC, "success|5|"], workflow="Build & Test|main", head=head)
            self.assertEqual((tries, result.returncode), (expected, 0), result.stderr)

    def test_leaves_a_release_from_something_other_than_a_tag_alone(self):
        tries, result = self.retry([NO_MAC], workflow="Release|main")
        self.assertEqual((tries, result.returncode), (1, 0), result.stderr)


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
