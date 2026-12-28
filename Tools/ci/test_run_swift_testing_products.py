# Copyright 2026 devcontainer project authors. SPDX-License-Identifier: Apache-2.0
"""All declared test products are required; one failure cannot hide another."""

import importlib.util
import json
import os
from pathlib import Path
import subprocess
import sys
from types import SimpleNamespace
import tempfile
import unittest

SPEC = importlib.util.spec_from_file_location("swift_products", Path(__file__).with_name("run-swift-testing-products.py"))
RUNNER = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(RUNNER)
MANIFEST = {"name": "example", "targets": [{"name": name, "type": "test"} for name in ("FirstTests", "SecondTests")]}


class SwiftTestingProductsTests(unittest.TestCase):
    def product(self, root, name):
        path = root / (name + ".xctest/Contents/MacOS/" + name)
        path.parent.mkdir(parents=True)
        path.touch()
        return path

    def test_aggregate_and_complete_split_layouts(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            aggregate = self.product(root, "examplePackageTests")
            self.assertEqual(RUNNER.products(root, MANIFEST), [aggregate])
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            selected = [self.product(root, name) for name in ("FirstTests", "SecondTests")]
            self.assertEqual(RUNNER.products(root, MANIFEST), selected)

    def test_partial_or_ambiguous_builds_fail_before_execution(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            self.product(root, "FirstTests")
            with self.assertRaisesRegex(ValueError, "missing declared"):
                RUNNER.products(root, MANIFEST)
            self.product(root, "examplePackageTests")
            with self.assertRaisesRegex(ValueError, "ambiguous"):
                RUNNER.products(root, MANIFEST)

    def test_all_products_run_and_any_failure_fails_the_batch(self):
        calls = []

        def invoke(command, check):
            calls.append(command)
            return SimpleNamespace(returncode=7 if len(calls) == 1 else 0)

        executables = [Path("/build/FirstTests"), Path("/build/SecondTests")]
        self.assertEqual(RUNNER.run(executables, ["--no-parallel"], Path("/runner"), invoke), 7)
        self.assertEqual([command[1] for command in calls], [str(path) for path in executables])
        self.assertTrue(all(command[-1] == "--no-parallel" for command in calls))

    def test_signal_13_exception_cannot_hide_another_product_failure(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            for name in ("FirstTests", "SecondTests"):
                self.product(root, name)
            manifest = root / "manifest.json"
            manifest.write_text(json.dumps(MANIFEST))
            helper = root / "helper"
            helper.write_text(
                '#!/bin/sh\ncase "$*" in *FirstTests*) exit 7;; esac\n'
                "printf 'swiftpm-testing-helper signal code 13\\n✔ Test sample passed\\n'\nexit 13\n"
            )
            helper.chmod(0o755)
            platform = root / "platform"
            (platform / "Developer/Library/Frameworks").mkdir(parents=True)
            (platform / "Developer/Library/PrivateFrameworks").mkdir()
            (platform / "Developer/usr/lib").mkdir(parents=True)
            result = subprocess.run(
                [str(Path(__file__).with_name("run-swift-test.sh")), sys.executable,
                 str(Path(__file__).with_name("run-swift-testing-products.py")), str(root), str(manifest)],
                env={**os.environ, "SWIFT_TEST_HELPER": str(helper), "SWIFT_TEST_PLATFORM_PATH": str(platform),
                     "SWIFT_TEST_RESULT_LOG": str(root / "results.log"), "SWIFT_TEST_ATTEMPTS": "1",
                     "SWIFT_TEST_ACCEPT_SIGNAL_13": "1"},
                capture_output=True, text=True, timeout=10,
            )
            self.assertEqual(result.returncode, 7, result.stdout + result.stderr)
            output = (root / "results.log").read_text()
            self.assertIn("FirstTests.xctest", output)
            self.assertIn("SecondTests.xctest", output)
            self.assertIn("✘ Swift test product failed", output)


if __name__ == "__main__":
    unittest.main()
