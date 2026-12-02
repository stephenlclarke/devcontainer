"""Contract tests for the current Compose publisher's stable handoff."""

import hashlib
import io
import json
from pathlib import Path
import tarfile
import tempfile
import unittest

from verify_stable_compose_pair import COMPOSE, COMPOSE_TAR, PAIR, RUNTIME, RUNTIME_TAR, STABLE, sha256, verify


class StablePairTests(unittest.TestCase):
    def setUp(self) -> None:
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.directory = Path(temporary.name)
        self.compose = {"repository": COMPOSE, "tag": "1.2.3", "commit": "1" * 40,
                        **self.archive(COMPOSE_TAR, "compose/bin/compose", b"compose")}
        self.runtime = {"repository": RUNTIME, "tag": "runtime-test", "commit": "2" * 40,
                        **self.archive(RUNTIME_TAR, "bin/container", b"runtime")}
        self.original = {"asset": "container-homebrew-arm64.tar.gz", "repository": RUNTIME,
                         "tag": self.runtime["tag"], "targetCommit": self.runtime["commit"],
                         "sha256": self.runtime["archiveSHA256"]}
        self.pair = {"schemaVersion": 1, "scope": "compose-stable-runtime-pair", "compose": self.compose.copy(),
                     "runtime": self.runtime, "originalLocks": {"runtime": self.original}}

    def archive(self, name: str, member: str, payload: bytes) -> dict:
        path = self.directory / name
        with tarfile.open(path, "w:gz") as package:
            entry = tarfile.TarInfo(member)
            entry.mode, entry.size = 0o755, len(payload)
            package.addfile(entry, io.BytesIO(payload))
        return {"archiveSHA256": sha256(path), "binarySHA256": hashlib.sha256(payload).hexdigest()}

    def check(self) -> dict:
        pair_path = self.directory / PAIR
        pair_path.write_text(json.dumps(self.pair))
        stable_path = self.directory / STABLE
        stable_path.write_text(json.dumps({"schemaVersion": 1, "scope": "compose-stable-qualification-binding",
                                           **self.compose, "runtimePairSHA256": sha256(pair_path)}))
        return verify(self.directory, self.compose["tag"], self.compose["commit"], sha256(stable_path))

    def test_returns_original_runtime_lock(self) -> None:
        self.assertEqual(self.check(), self.original)

    def test_rejects_mismatched_candidate(self) -> None:
        self.pair["compose"]["commit"] = "3" * 40
        with self.assertRaisesRegex(ValueError, "does not bind"):
            self.check()

    def test_rejects_mismatched_runtime_source(self) -> None:
        self.original["targetCommit"] = "3" * 40
        with self.assertRaisesRegex(ValueError, "original runtime release identity"):
            self.check()

    def test_rejects_mismatched_binary(self) -> None:
        self.runtime["binarySHA256"] = "0" * 64
        with self.assertRaisesRegex(ValueError, "executable digest mismatch"):
            self.check()
