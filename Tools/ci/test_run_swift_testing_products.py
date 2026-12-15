# Copyright 2026 devcontainer project authors. SPDX-License-Identifier: Apache-2.0
"""All declared test products are required; one failure cannot hide another."""

import importlib.util
from pathlib import Path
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


if __name__ == "__main__":
    unittest.main()
