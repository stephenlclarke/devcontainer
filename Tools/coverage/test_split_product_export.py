# Copyright 2026 devcontainer project authors. SPDX-License-Identifier: Apache-2.0
"""Exercise both coverage export layouts with real LLVM tools and tiny C fixtures."""

import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]


@unittest.skipUnless(sys.platform == "darwin", "uses the macOS LLVM coverage toolchain")
class TestProductExportTests(unittest.TestCase):
    def test_legacy_aggregate_and_cli_objects_are_exported(self):
        self.check_export(["fixturePackageTests"])

    def test_every_test_and_cli_object_is_exported(self):
        self.check_export(["FirstTests", "SecondTests"])

    def check_export(self, bundle_names):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            binary = root / "bin"
            profiles = binary / "codecov"
            profiles.mkdir(parents=True)
            tests = ["FirstTests", "SecondTests"]
            manifest = root / "manifest.json"
            manifest.write_text(json.dumps({"name": "fixture", "targets": [
                {"name": name, "type": "test"} for name in tests
            ]}))
            sources = []
            for index, name in enumerate(bundle_names + ["devcontainer", "devcontainer-compose", "devcontainer-docker"]):
                source = root / (name + ".c")
                source.write_text(f"int fixture_{index}(void) {{ return 0; }}\nint main(void) {{ return fixture_{index}(); }}\n")
                sources.append(str(source))
                executable = (binary / (name + ".xctest/Contents/MacOS/" + name)) if name in bundle_names else binary / name
                executable.parent.mkdir(parents=True, exist_ok=True)
                subprocess.run(["xcrun", "clang", "-fprofile-instr-generate", "-fcoverage-mapping",
                                str(source), "-o", str(executable)], check=True, capture_output=True)
                subprocess.run([str(executable)], check=True,
                               env={**os.environ, "LLVM_PROFILE_FILE": str(profiles / (name + ".profraw"))})
            result = subprocess.run(["/bin/bash", str(ROOT / "Tools/coverage/export-swift-coverage.sh"),
                                     str(binary), str(manifest)], capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            report = json.loads(Path(result.stdout.strip()).read_text())
            exported = {file["filename"] for unit in report["data"] for file in unit["files"]}
            self.assertTrue(set(sources).issubset(exported), (sources, exported))


if __name__ == "__main__":
    unittest.main()
