# Copyright 2026 devcontainer project authors. SPDX-License-Identifier: Apache-2.0
"""Tool acquisition must reject unauthenticated archives and executables."""

import hashlib
import importlib.util
from pathlib import Path
import shutil
import tempfile
import unittest
import zipfile

SPEC = importlib.util.spec_from_file_location("swift_style", Path(__file__).with_name("swift-style.py"))
STYLE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(STYLE)


class SwiftStyleTests(unittest.TestCase):
    def test_verified_cache_reuses_bytes_without_downloading(self):
        with tempfile.TemporaryDirectory() as root:
            root = Path(root)
            archive = root / "source.zip"
            payload = b"#!/bin/sh\nexit 0\n"
            with zipfile.ZipFile(archive, "w") as package:
                package.writestr("swiftformat", payload)
            policy = dict(version="fixture", url="unused", archive=STYLE.sha256(archive),
                          executable=hashlib.sha256(payload).hexdigest())
            calls = []

            def download(url, destination):
                calls.append(url)
                shutil.copyfile(archive, destination)

            path = STYLE.install("swiftformat", root / "cache", download, policy)
            self.assertEqual(path.read_bytes(), payload)
            self.assertEqual(STYLE.install("swiftformat", root / "cache", download, policy), path)
            self.assertEqual(len(calls), 1)

    def test_wrong_archive_or_executable_never_enters_cache(self):
        for wrong in ("archive", "executable"):
            with self.subTest(wrong=wrong), tempfile.TemporaryDirectory() as root:
                root = Path(root)
                archive = root / "source.zip"
                payload = b"not executable"
                with zipfile.ZipFile(archive, "w") as package:
                    package.writestr("swiftformat", payload)
                policy = dict(version="fixture", url="unused", archive=STYLE.sha256(archive),
                              executable=hashlib.sha256(payload).hexdigest())
                policy[wrong] = "0" * 64
                with self.assertRaises(SystemExit):
                    STYLE.install("swiftformat", root / "cache",
                                  lambda _, path: shutil.copyfile(archive, path), policy)
                self.assertFalse((root / "cache/swiftformat-fixture/swiftformat").exists())


if __name__ == "__main__":
    unittest.main()
