"""Validate a Git snapshot, including files absent from a developer's working tree."""
import json
import argparse
import plistlib
import posixpath
import re
import subprocess
from pathlib import Path
from urllib.parse import unquote, urlsplit

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--identity", action="store_true")
args = parser.parse_args()
root = Path(__file__).resolve().parents[1]


def git(*args):
    return subprocess.check_output(["git", *args], cwd=root)


files = {f.decode() for f in git("ls-files", "-z").split(b"\0") if f}
errors = []
required = {
    "CONTRIBUTING.md", "SECURITY.md", "PRIVACY.md", "CHANGELOG.md", "Tools/package-dmg.sh",
    ".githooks/pre-commit", ".githooks/pre-push",
    "LICENSE", "Tools/check-privacy.py", "Package.swift", "Tools/build-tinyasr.sh", "Info.plist", "Tools/models.json",
    "Tools/package.sh", "Tools/release.sh", "Browser/VoXcribeBridge.swift",
    "Browser/Chrome/manifest.json", "Browser/Chrome/telemost.js", "Browser/Chrome/offscreen.html", "Browser/Chrome/offscreen.js",
    "Tools/Silero-LICENSE", "Tools/FluidAudio-LICENSE",
    "Sources/VoXcribe/TinyASR.swift", "Branding/VoXcribe.icns", "README.md", "build.sh",
}
for path in sorted(required - files):
    errors.append(f"Missing build input: {path}")


def read(path):
    return git("show", ":" + path)


def link(source, href):
    parts = urlsplit(href)
    if parts.scheme or not parts.path:
        return
    dest = posixpath.normpath(posixpath.join(posixpath.dirname(source), unquote(parts.path)))
    if dest not in files:
        errors.append(f"{source}: untracked or missing target {dest}")


for name in sorted(files):
    if name.endswith(".md"):
        for md, html in re.findall(r'\]\(([^)]+)\)|\bsrc="([^"]+)"', read(name).decode()):
            link(name, md or html)
    if name.endswith(".json"):
        json.loads(read(name))

manifest = "Browser/Chrome/manifest.json"
if manifest in files:
    chrome = json.loads(read(manifest))
    resources = [chrome["background"]["service_worker"], chrome["action"]["default_popup"],
                 *chrome["icons"].values()]
    for group in chrome["content_scripts"]:
        resources.extend(group["js"])
    for group in chrome["web_accessible_resources"]:
        resources.extend(group["resources"])
    for item in resources:
        link(manifest, item)

if "Info.plist" in files:
    info = plistlib.loads(read("Info.plist"))
    if info["CFBundleIdentifier"] != "app.voxcribe.macos":
        errors.append("Unexpected application identifier")
    for doc in ("README.md", "Docs/Guide.md", "CHANGELOG.md"):
        if doc in files and info["CFBundleShortVersionString"].encode() not in read(doc):
            errors.append(f"Version missing in {doc}")
    if "Branding/" + info["CFBundleIconFile"] not in files:
        errors.append("Missing application icon from Info.plist")
privacy = ["python3", "Tools/check-privacy.py"]
if args.identity:
    privacy.append("--identity")
subprocess.run(privacy, cwd=root, check=True)
if errors:
    raise SystemExit("\n".join(errors))
print(f"PASS Git snapshot, build inputs and local links ({len(files)} files)")
