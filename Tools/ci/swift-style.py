#!/usr/bin/env python3
# Copyright 2026 devcontainer project authors. SPDX-License-Identifier: Apache-2.0
"""Run checksum-pinned Swift style tools locally and in CI."""

import argparse
import hashlib
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import zipfile

ROOT = Path(__file__).resolve().parents[2]
TOOLS = {
    "swiftformat": {
        "version": "0.63.0",
        "url": "https://github.com/nicklockwood/SwiftFormat/releases/download/0.63.0/swiftformat.zip",
        "archive": "28c7802e11fa5ae113d903066439c6bb1be20a8ac1ad9709c42616a7e273fb0f",
        "executable": "4cb54c31a889282e7f2473515d498f07c71f3aa0a66bbc056837c006149a8af1",
    },
    "swiftlint": {
        "version": "0.65.1",
        "url": "https://github.com/realm/SwiftLint/releases/download/0.65.1/portable_swiftlint.zip",
        "archive": "c1e429b0599cf1b516f369a2d9ec04eaf0e436f3c12b637df8851fa52ff694d0",
        "executable": "52112ece2dfa99c2442a1367f9a365d43784714cf224c3675bf8bc2f18ebd7c8",
    },
}


def sha256(path):
    digest = hashlib.sha256()
    with path.open("rb") as source:
        for chunk in iter(lambda: source.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def download(url, destination):
    subprocess.run(
        ["/usr/bin/curl", "--fail", "--location", "--silent", "--show-error",
         "--connect-timeout", "20", "--max-time", "600", "--max-filesize", "67108864",
         "--output", str(destination), url],
        check=True, stdin=subprocess.DEVNULL,
    )


def install(name, root, downloader=download, policy=None):
    policy = TOOLS[name] if policy is None else policy
    destination = root / (name + "-" + policy["version"]) / name
    if destination.is_file() and not destination.is_symlink():
        if sha256(destination) == policy["executable"]:
            return destination
    destination.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix=".install-", dir=destination.parent) as temporary:
        temporary = Path(temporary)
        archive = temporary / "tool.zip"
        downloader(policy["url"], archive)
        if sha256(archive) != policy["archive"]:
            raise SystemExit("Swift style archive checksum mismatch: " + name)
        candidate = temporary / name
        with zipfile.ZipFile(archive) as package:
            member = package.getinfo(name)
            if member.is_dir() or member.file_size > 128 * 1024 * 1024:
                raise SystemExit("Invalid Swift style executable member: " + name)
            with package.open(member) as source, candidate.open("wb") as target:
                shutil.copyfileobj(source, target)
        if sha256(candidate) != policy["executable"]:
            raise SystemExit("Swift style executable checksum mismatch: " + name)
        candidate.chmod(0o755)
        os.replace(candidate, destination)
    return destination


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("tool", choices=TOOLS)
    parser.add_argument("arguments", nargs=argparse.REMAINDER)
    arguments = parser.parse_args()
    root = Path(os.environ.get("SWIFT_STYLE_CACHE_ROOT", ROOT / ".local/share/swift-style"))
    if not root.is_absolute():
        raise SystemExit("SWIFT_STYLE_CACHE_ROOT must be absolute")
    executable = install(arguments.tool, root)
    os.execv(executable, [str(executable), *arguments.arguments])


if __name__ == "__main__":
    main()
