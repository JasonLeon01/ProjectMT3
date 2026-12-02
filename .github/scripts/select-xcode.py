#!/usr/bin/env python3
"""Select the newest stable Xcode that meets the iOS packaging minimum."""
import os
from pathlib import Path
import re
import subprocess

MINIMUM_MAJOR = 27

candidates = []
for application in Path("/Applications").glob("Xcode*.app"):
    application = application.resolve()
    if re.search(r"beta|candidate|rc", application.name, re.IGNORECASE):
        continue
    developer = application / "Contents/Developer"
    environment = dict(os.environ, DEVELOPER_DIR=str(developer))
    result = subprocess.run(["xcodebuild", "-version"], env=environment, capture_output=True, text=True)
    match = re.search(r"^Xcode (\d+(?:\.\d+)*)$", result.stdout, re.MULTILINE)
    if result.returncode or not match:
        continue
    version = tuple(int(part) for part in match[1].split("."))
    if version[0] < MINIMUM_MAJOR:
        continue
    sdk = subprocess.run(["xcrun", "--sdk", "iphoneos", "--show-sdk-version"], env=environment, capture_output=True, text=True)
    sdk_version = re.fullmatch(r"(\d+)(?:\.\d+)*", sdk.stdout.strip())
    if sdk.returncode == 0 and sdk_version and int(sdk_version[1]) >= MINIMUM_MAJOR:
        candidates.append((version, developer))
if not candidates:
    raise SystemExit(f"No stable Xcode {MINIMUM_MAJOR}+ with an iPhoneOS {MINIMUM_MAJOR}+ SDK is installed.")
_, selected = max(candidates)
subprocess.run(["sudo", "xcode-select", "--switch", str(selected)], check=True)
with open(os.environ["GITHUB_ENV"], "a") as destination:
    destination.write(f"DEVELOPER_DIR={selected}\n")
print(f"Selected {selected}")
