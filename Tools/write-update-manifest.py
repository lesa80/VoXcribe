"""Write latest.json only after verifying the published GitHub release."""
import hashlib
import json
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]


def parts(version):
    if not re.fullmatch(r"(?:0|[1-9][0-9]{0,8})(?:\.(?:0|[1-9][0-9]{0,8})){2}", version):
        raise SystemExit(f"Некорректная версия {version!r}")
    return tuple(map(int, version.split(".")))


def digest(path):
    sha = hashlib.sha256()
    with path.open("rb") as source:
        for block in iter(lambda: source.read(1024 * 1024), b""):
            sha.update(block)
    return sha.hexdigest()


def main():
    if len(sys.argv) > 2:
        raise SystemExit("Использование: python3 Tools/write-update-manifest.py [папка выпуска]")
    version = plistlib.loads((ROOT / "Info.plist").read_bytes())["CFBundleShortVersionString"]
    current = parts(version)
    dest = ROOT / "latest.json"
    if dest.exists() and parts(json.loads(dest.read_text())["version"]) > current:
        raise SystemExit("В latest.json уже указана более новая версия.")
    tag = "v" + version
    folder = Path(sys.argv[1]) if len(sys.argv) == 2 else ROOT / "dist"
    if len(sys.argv) == 1 and (folder / "VoXcribe.app/Contents/Resources/LocalSigning.id").exists():
        folder = folder / "packages"
    release = json.loads(subprocess.check_output([
        "gh", "api", "--hostname", "github.com", "repos/lesa80/VoXcribe/releases/tags/" + tag
    ]))
    if release["draft"] or release["tag_name"] != tag or not isinstance(release["prerelease"], bool):
        raise SystemExit(f"Выпуск {tag} ещё не опубликован.")
    hashes = {}
    lines = []
    for ext in ("zip", "dmg", None):
        name = f"VoXcribe-{version}.{ext}" if ext else "SHA256SUMS"
        path = folder / name
        assets = [a for a in release["assets"] if a["name"] == name and a["state"] == "uploaded"]
        sha = digest(path)
        if len(assets) != 1 or assets[0]["digest"] != "sha256:" + sha:
            raise SystemExit(f"Не удалось подтвердить SHA-256 файла {name} на GitHub.")
        if ext:
            hashes[ext] = sha
            lines.append(f"{sha}  {name}")
        elif path.read_text().splitlines() != lines:
            raise SystemExit("SHA256SUMS не совпадает с архивами.")
    payload = {"version": version, "prerelease": release["prerelease"], "sha256": hashes}
    with tempfile.NamedTemporaryFile("w", dir=ROOT, delete=False) as temp:
        json.dump(payload, temp, indent=2)
        temp.write("\n")
    Path(temp.name).replace(dest)
    print(f"Проверены ZIP, DMG и SHA256SUMS. Создан latest.json для {tag}.")


if __name__ == "__main__":
    main()
