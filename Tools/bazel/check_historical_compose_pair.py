"""Replay only the published 0.16.0 handoff. Not a release admission path."""

import argparse
import json
from pathlib import Path

from verify_stable_compose_pair import (
    COMPOSE, COMPOSE_TAR, PAIR, RUNTIME, RUNTIME_TAR, STABLE,
    check_binary, read_bound_json,
)

TAG = "0.16.0"
SOURCE = "5a60352febdbd2db04216c65b9b60443b1bf5d39"
ROOT_SHA = "b52ee7186577f440ba2089308a7ac30c672d5032e388a5df88bd336cca1a269b"
PAIR_SHA = "f6b5a94663974ec18e247a7778faceb0a60b15f18ba5e849f522b803f727f337"
CANDIDATE_SHA = "8aed41b8f28d1f70f5d41521a3ba5438f073816a602cd794497a6219e734a7aa"
ARCHIVE_SHA = "7dce00576a822a386d53047dad2a8c7e38de5f2b6e6e3e4e4bb074e95d65dfdc"
RUNTIME_SHA = "d4a9bd8e9d332b0bfbf67fc5b0b3a99c977b66d6cc50f5954b36f3263a2cf696"
RUNTIME_SOURCE = "f86fea2236fab118c0e0c6f8be5eb7672df894e2"


def replay(directory: Path, tag: str, commit: str, root_sha: str) -> dict:
    """Return the historical runtime identity after checking both distributions."""
    if (tag, commit, root_sha) != (TAG, SOURCE, ROOT_SHA):
        raise ValueError("stable Compose release identity mismatch")
    stable = read_bound_json(directory / STABLE, ROOT_SHA)
    if (stable["scope"] != "bazel-compose-stable-finalized-product-provenance"
            or (stable["repository"], stable["releaseTag"], stable["sourceCommit"]) != (COMPOSE, tag, commit)
            or stable["qualifiedCandidateProvenanceSHA256"] != CANDIDATE_SHA
            or stable["sameExecutableBytesAsQualifiedCandidate"] is not True
            or stable["binaryRebuildPerformed"] is not False):
        raise ValueError("historical stable Compose provenance mismatch")
    pair = read_bound_json(directory / PAIR, PAIR_SHA)
    if (pair["scope"] != "compose-qualified-runtime-pair-provenance"
            or pair["releaseTag"] != tag or pair["runtimeArchiveSHA256"] != RUNTIME_SHA):
        raise ValueError("historical runtime provenance mismatch")
    candidate = read_bound_json(directory / "compose-qualified-candidate-provenance.json", CANDIDATE_SHA)
    check_binary(directory / COMPOSE_TAR, "compose/bin/compose", ARCHIVE_SHA, candidate["signedPayload"]["bin/compose"])
    check_binary(directory / RUNTIME_TAR, "bin/container", RUNTIME_SHA, pair["runtimeBinarySHA256"])
    return {"repository": RUNTIME, "tag": "layer-runtime-f86fea2236fa-d4a9bd8e9d33",
            "asset": "container-homebrew-arm64.tar.gz", "targetCommit": RUNTIME_SOURCE, "sha256": RUNTIME_SHA}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    parser.add_argument("--tag", required=True)
    parser.add_argument("--commit", required=True)
    parser.add_argument("--provenance-sha256", required=True)
    args = parser.parse_args()
    print(json.dumps(replay(args.directory, args.tag, args.commit, args.provenance_sha256), sort_keys=True))
