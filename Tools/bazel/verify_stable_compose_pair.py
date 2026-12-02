"""Verify the two stable TARs against reviewed Compose release provenance, without installing them."""

from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path
import re
import tarfile

from release_inputs import sha256

COMPOSE = "stephenlclarke/container-compose"
RUNTIME = "stephenlclarke/container"
STABLE = "compose-stable-provenance.json"
PAIR = "compose-runtime-pair-provenance.json"
COMPOSE_TAR = "container-compose-plugin-release-arm64.tar.gz"
RUNTIME_TAR = "container-release-arm64.tar.gz"


def read_bound_json(path: Path, expected: str) -> dict:
    raw = path.read_bytes()
    if hashlib.sha256(raw).hexdigest() != expected:
        raise ValueError(f"{path.name}: provenance digest mismatch")
    return json.loads(raw)


def check_binary(archive: Path, member: str, archive_sha: str, binary_sha: str) -> None:
    if sha256(archive) != archive_sha:
        raise ValueError(f"{archive.name}: archive digest mismatch")
    found = False
    with tarfile.open(archive, "r|gz") as package:
        for entry in package:
            if entry.name.removeprefix("./") != member:
                continue
            if found or not entry.isfile() or not entry.mode & 0o111:
                raise ValueError(f"{archive.name}: invalid executable {member}")
            with package.extractfile(entry) as executable:
                actual = hashlib.file_digest(executable, "sha256").hexdigest()
            if actual != binary_sha:
                raise ValueError(f"{member}: executable digest mismatch")
            found = True
    if not found:
        raise ValueError(f"{archive.name}: missing executable {member}")


def verify(directory: Path, tag: str, commit: str, root_sha: str) -> dict:
    """Return the original runtime release identity, not the Compose republisher's commit."""
    if not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", tag) or not re.fullmatch(r"[0-9a-f]{40}", commit):
        raise ValueError("expected a stable Compose version and full source commit")
    stable = read_bound_json(directory / STABLE, root_sha)
    if (stable["schemaVersion"] != 1 or stable["scope"] != "compose-stable-qualification-binding"
            or (stable["repository"], stable["tag"], stable["commit"]) != (COMPOSE, tag, commit)):
        raise ValueError("stable Compose release identity mismatch")
    pair = read_bound_json(directory / PAIR, stable["runtimePairSHA256"])
    if (pair["schemaVersion"] != 1 or pair["scope"] != "compose-stable-runtime-pair"
            or pair["compose"] != {key: stable[key] for key in
                                   ("repository", "tag", "commit", "archiveSHA256", "binarySHA256")}):
        raise ValueError("runtime pair does not bind this stable Compose archive")
    runtime = pair["runtime"]
    original = pair["originalLocks"]["runtime"]
    if (runtime["repository"] != RUNTIME or not re.fullmatch(r"[0-9a-f]{40}", runtime["commit"])
            or not re.fullmatch(r"[a-zA-Z0-9][a-zA-Z0-9._-]*", runtime["tag"])
            or original["asset"] != "container-homebrew-arm64.tar.gz"
            or (original["repository"], original["targetCommit"], original["tag"], original["sha256"])
            != (RUNTIME, runtime["commit"], runtime["tag"], runtime["archiveSHA256"])):
        raise ValueError("original runtime release identity mismatch")
    check_binary(directory / COMPOSE_TAR, "compose/bin/compose", stable["archiveSHA256"], stable["binarySHA256"])
    check_binary(directory / RUNTIME_TAR, "bin/container", runtime["archiveSHA256"], runtime["binarySHA256"])
    return original


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    parser.add_argument("--tag", required=True)
    parser.add_argument("--commit", required=True)
    parser.add_argument("--provenance-sha256", required=True)
    args = parser.parse_args()
    print(json.dumps(verify(args.directory, args.tag, args.commit, args.provenance_sha256), sort_keys=True))
