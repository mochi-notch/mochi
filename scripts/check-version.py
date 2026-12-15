"""Validate Mochi's shared app, build, and release metadata before building."""
import re
from pathlib import Path

root = Path(__file__).resolve().parents[1]
version, build, tag = [(root / name).read_text().strip() for name in ("VERSION", "BUILD_NUMBER", "RELEASE_TAG")]
if not re.fullmatch(r"(?:0|[1-9][0-9]*)(?:\.(?:0|[1-9][0-9]*)){2}", version):
    raise SystemExit("VERSION must be MAJOR.MINOR.PATCH without suffixes or leading zeros.")
if tag != f"v{version}" or not re.fullmatch(r"[1-9][0-9]*", build):
    raise SystemExit("RELEASE_TAG must equal v<VERSION> and BUILD_NUMBER must be a positive integer.")
project = (root / "Mochi/Mochi.xcodeproj/project.pbxproj").read_text()
for key, expected in {"MARKETING_VERSION": version, "CURRENT_PROJECT_VERSION": build,
                      "INFOPLIST_KEY_MochiReleaseTag": tag}.items():
    values = re.findall(rf'^\s*{key} = "?([^";]+)"?;', project, re.MULTILINE)
    if not values or any(value != expected for value in values):
        raise SystemExit(f"Set all Xcode {key} values to {expected}.")
