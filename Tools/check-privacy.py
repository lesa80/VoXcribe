"""Offline checks for Git's index, a branch history or the packaged application.

Only report rule names and file positions, never the matching value.
"""
import argparse
import hashlib
import re
import subprocess
import sys
import zipfile
from pathlib import Path

root = Path(__file__).resolve().parents[1]
checks = {
    "личный путь": rb"(?i)(?:/(?:Users|home|Volumes)/[^/\s\x00]+/|[a-z]:\\Users\\[^\\\s]+\\)",
    "временный путь": rb"/(?:private/(?:tmp|var)|var/folders)/",
    "закрытый ключ": rb"-----BEGIN (?:[A-Z0-9 ]+ )?PRIVATE KEY(?: BLOCK)?-----",
    "токен": rb"\b(?:gh[pousr]_|github_pat_|hf_|sk-(?:proj-)?|glpat-|xox[baprs]-|AIza|AKIA|ASIA)[a-zA-Z0-9_-]{16,}",
    "авторизация": rb"(?i)\b(?:bearer [\w.=-]{16,}|https?://[^\s/@:]+:[^\s/@]+@)",
    "секрет": rb"""(?i)\b(?:api[_-]?key|access[_-]?token|client[_-]?secret|password|passwd|private[_-]?key)["']?\s*[:=]\s*["'][^"'\r\n]{6,}["']""",
}
rules = [(label, re.compile(pattern)) for label, pattern in checks.items()]
private_file = re.compile(
    r"(?i)(?:^|/)(?:\.env(?:\..*)?|id_(?:rsa|ed25519)|\.netrc|\.npmrc|\.DS_Store|"
    r"credentials\.json|LocalSigning\.id|__MACOSX)(?:/|$)|"
    r"\.(?:p8|key|pem|p12|pfx|mobileprovision|provisionprofile|log|transcript\.json|jitsi\.json|sqlite.*|"
    r"pcm|m4a|mp3|wav|aac|flac|aiff?|caf|mp4|mov|webm|ogg|opus|mkv)$")
# The release has its own binaries. Keep exceptions for source assets explicit.
icons = {"Branding/VoXcribe.icns", "Browser/Chrome/icon16.png", "Browser/Chrome/icon32.png",
         "Browser/Chrome/icon48.png", "Browser/Chrome/icon128.png"}
# Pin synthetic README screenshots by path and content, including historical versions.
readme_images = {
    "images/widget.png": {
        "1caf22da84fe1ac363ed9c0a665b79e263e37d104998139769f426400e8b7cdd",
    },
    "images/export.png": {
        "9a9c99005f6c567b11c2c059f7476263101f28eb86c852f64c6aae7c932c3d49",
    },
    "images/documents.png": {
        "15031a01decdebdeec54e4c98b776e79fd77200f473430bd26f87c444e518a91",
    },
    "images/audio.png": {
        "1f951858ddbef68baa7b1d4ec8ba89f11a84e3c70d6bacac4501973c4e6655da",
        "c91d678433301a7237a11e5c8da52c4793eccb291f211ae6c122d6dcc87d4951",
    },
    "images/video.png": {
        "c7d450e2ffac2c77e0b4511b26e221ddd7bcab0e60e16bdbd7be7c6e40979199",
        "0a208428a7058bd20d21544a86c3ec17650e878147ca69c5254bfb6666fc7583",
    },
    "images/chat.png": {
        "e31d777716681397fef0e4b41550b5b4bf062b3331adbbaf466b3ee53df51210",
        "b368b88c46ae2969dcd462b34823ac302357fcc22cc47c58394316b326191feb",
        "621663c8970789ed307dc37320eb4de1affa854b9b1961ff3302144ca287730e",
        "c9cf6cd1faf6de74d40876283d046723cc4df8d0fd9c0b94ca3314bade67b359",
    },
    "images/jitsi.png": {
        "bde9aff1bfd2ca2948c5b7dfeed90b498a606e56e67f45c77a3d283a07d349be",
        "3a391baf93788d06b0d08d0e6080bf2a706ba4608d19854b59db465a45e00285",
    },
    "images/text.png": {
        "c759dca958c33a5c43f2babcc26915b3b6a284948e66a06a845d0b1294ee2829",
        "6117c0732b1f72aa4b777e222b1172765adc09927bda36eed9ed9abd4d7cac9d",
    },
    "images/workspace.png": {
        "892479388aaf9cdecac996d6fa49d825a58394db7095f937f960b517afc69ebb",
        "a0346be967567987b5d1b1fc8823b1fb283048cb7958f807b86c201ab0f79b33",
        "bc35f3b69ab27b36874c618ba90d24d971fcaf0e85fc8495ca0136d8c88a3271",
        "4353c509d8a9d417fb0c953fbe7639fa3fdc7c22a8110761611c7a685f676a34",
        "a042a4d90aa775c87c39927023867b1c81d22a1bffeef0488e80f47d8a8b5d37",
    },
}
artifact = re.compile(
    r"(?i)(?:^|/)(?:Screenshots|Benchmarks|__pycache__|DerivedData|Preview|Assets|dist|\.build|\.swiftpm|node_modules|Models|Recordings|[^/]+\.(?:app|mlmodelc|mlpackage|dSYM))(?:/|$)|"
    r"\.(?:mlmodel|zip|tgz|tar|gz|bz2|xz|zst|7z|rar|pkg|dmg|bak|bin|err|png|icns|jpe?g|gif|webp|heic|pdf|svg)$")
issues = 0
count = 0


def examine(name, data, *, packaged=False):
    global count, issues
    count += 1
    if not packaged and name in readme_images:
        if hashlib.sha256(data).hexdigest() not in readme_images[name]:
            print(f"Объект {count} — несогласованный снимок экрана", file=sys.stderr)
            issues += 1
    elif not packaged and name not in icons and (artifact.search(name) or b"\0" in data):
        print(f"Объект {count} — посторонний файл или двоичные данные", file=sys.stderr)
        issues += 1
    if private_file.search(name) or (not packaged and name.lower().endswith(".txt")):
        print(f"Объект {count} — локальный файл", file=sys.stderr)
        issues += 1
    for label, rule in rules:
        match = rule.search(data)
        if match or rule.search(name.encode()):
            line = data.count(b"\n", 0, match.start()) + 1 if match else 0
            print(f"Объект {count}, строка {line} — {label}", file=sys.stderr)
            issues += 1


def git(*args):
    return subprocess.check_output(["git", *args], cwd=root)


def check_identity(identity):
    global issues
    if re.search(rb"(?i)@[^>]*\.local>", identity):
        print("Локальная почта в метаданных Git", file=sys.stderr)
        issues += 1


def scan_git(history, revision, identity):
    if history:
        if git("rev-parse", "--is-shallow-repository").strip() == b"true":
            raise SystemExit("Для проверки истории нужен полный клон.")
        seen = set()
        for commit in git("rev-list", revision).decode().splitlines():
            metadata = git("cat-file", "commit", commit)
            examine("", metadata)
            for line in metadata.partition(b"\n\n")[0].splitlines():
                if line.startswith((b"author ", b"committer ")):
                    check_identity(line)
            # A rename can introduce a forbidden filename without changing the blob.
            for entry in git("ls-tree", "-rz", commit).split(b"\0"):
                if not entry or entry in seen:
                    continue
                seen.add(entry)
                header, name = entry.split(b"\t", 1)
                mode, kind, oid = header.split()
                if kind != b"blob" or mode == b"120000":
                    raise SystemExit("Неожиданная ссылка или подмодуль в истории.")
                examine(name.decode(), git("cat-file", "blob", oid.decode()))
    else:
        if identity:
            for role in ("GIT_AUTHOR_IDENT", "GIT_COMMITTER_IDENT"):
                check_identity(git("var", role))
        for entry in git("ls-files", "-s", "-z").split(b"\0"):
            if entry:
                header, name = entry.split(b"\t", 1)
                mode, oid, stage = header.split()
                if mode not in (b"100644", b"100755") or stage != b"0":
                    raise SystemExit("Неожиданный тип файла или конфликт в индексе.")
                examine(name.decode(), git("cat-file", "blob", oid.decode()))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    group = parser.add_mutually_exclusive_group()
    group.add_argument("--archive", type=Path)
    group.add_argument("--history", action="store_true")
    parser.add_argument("--revision", default="HEAD")
    parser.add_argument("--identity", action="store_true")
    args = parser.parse_args()
    if args.archive:
        with zipfile.ZipFile(args.archive) as archive:
            for member in archive.infolist():
                if not member.is_dir():
                    examine(member.filename, archive.read(member), packaged=True)
    else:
        scan_git(args.history, args.revision, args.identity)
    if issues:
        raise SystemExit(f"Требуют проверки {issues} совпадений.")
    print(f"Проверено объектов по правилам конфиденциальности — {count}")
