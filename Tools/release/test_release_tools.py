"""Tests for deterministic release metadata, SBOM, and Homebrew rendering."""

from __future__ import annotations

import hashlib
import json
import os
import subprocess
import sys
import tarfile
import tempfile
import unittest
from pathlib import Path


REPOSITORY_ROOT = Path(__file__).resolve().parents[2]
TOOLS = REPOSITORY_ROOT / "Tools" / "release"


class ReleaseToolTests(unittest.TestCase):
    def run_tool(self, name: str, *arguments: str, cwd: Path | None = None) -> None:
        subprocess.run(
            [sys.executable, str(TOOLS / name), *arguments],
            cwd=cwd or REPOSITORY_ROOT,
            check=True,
            capture_output=True,
            text=True,
        )

    def test_build_info_is_deterministic_and_identifies_the_source(self) -> None:
        with tempfile.TemporaryDirectory() as temporary_directory:
            output = Path(temporary_directory) / "build-info.json"
            self.run_tool(
                "write-build-info.py",
                "--version",
                "1.2.3",
                "--commit",
                "0123456789abcdef0123456789abcdef01234567",
                "--lane",
                "stable",
                "--architecture",
                "arm64",
                "--output",
                str(output),
            )

            value = json.loads(output.read_text(encoding="utf-8"))
            self.assertEqual(value["version"], "1.2.3")
            self.assertEqual(
                value["commit"],
                "0123456789abcdef0123456789abcdef01234567",
            )
            self.assertEqual(value["source"], "stephenlclarke/devcontainer")
            self.assertEqual(value["lane"], "stable")
            self.assertEqual(value["buildType"], "release")
            self.assertEqual(value["architecture"], "arm64")
            self.assertEqual(value["containerDistribution"], "apple")
            self.assertEqual(value["provider"], "none")

    def test_archive_is_byte_reproducible_and_metadata_is_normalized(self) -> None:
        with tempfile.TemporaryDirectory() as temporary_directory:
            root = Path(temporary_directory)
            source = root / "devcontainer-1.2.3"
            executable = source / "bin" / "devcontainer"
            metadata = source / "share" / "devcontainer" / "build-info.json"
            executable.parent.mkdir(parents=True)
            metadata.parent.mkdir(parents=True)
            executable.write_bytes(b"executable")
            metadata.write_text('{"version":"1.2.3"}\n', encoding="utf-8")
            executable.chmod(0o755)
            metadata.chmod(0o644)
            first = root / "first.tar.gz"
            second = root / "second.tar.gz"
            epoch = "1785100000"

            self.run_tool(
                "create-reproducible-archive.py",
                "--source",
                str(source),
                "--output",
                str(first),
                "--epoch",
                epoch,
            )
            os.utime(executable, (1_000_000_000, 1_000_000_000))
            os.utime(metadata, (1_100_000_000, 1_100_000_000))
            self.run_tool(
                "create-reproducible-archive.py",
                "--source",
                str(source),
                "--output",
                str(second),
                "--epoch",
                epoch,
            )

            self.assertEqual(first.read_bytes(), second.read_bytes())
            with tarfile.open(first, "r:gz") as archive:
                members = archive.getmembers()
                self.assertEqual(
                    [member.name for member in members],
                    sorted(member.name for member in members),
                )
                self.assertTrue(
                    all(member.mtime == int(epoch) for member in members)
                )
                self.assertTrue(all(member.uid == 0 for member in members))
                self.assertTrue(all(member.gid == 0 for member in members))
                executable_member = archive.getmember(
                    "devcontainer-1.2.3/bin/devcontainer"
                )
                self.assertEqual(executable_member.mode, 0o755)

    def test_archive_rejects_symbolic_links(self) -> None:
        with tempfile.TemporaryDirectory() as temporary_directory:
            root = Path(temporary_directory)
            source = root / "devcontainer-1.2.3"
            source.mkdir()
            (source / "target").write_text("value", encoding="utf-8")
            (source / "link").symlink_to("target")

            arguments = (
                "create-reproducible-archive.py",
                "--source",
                str(source),
                "--output",
                str(root / "archive.tar.gz"),
                "--epoch",
                "1",
            )
            with self.assertRaises(subprocess.CalledProcessError):
                self.run_tool(*arguments)

    def test_sbom_contains_the_root_and_every_resolved_dependency(self) -> None:
        with tempfile.TemporaryDirectory() as temporary_directory:
            output = Path(temporary_directory) / "sbom.spdx.json"
            self.run_tool(
                "write-sbom.py",
                "--version",
                "1.2.3",
                "--commit",
                "0123456789abcdef0123456789abcdef01234567",
                "--source-date-epoch",
                "1785100000",
                "--output",
                str(output),
            )

            document = json.loads(output.read_text(encoding="utf-8"))
            resolved = json.loads(
                (REPOSITORY_ROOT / "Package.resolved").read_text(encoding="utf-8")
            )
            pins = resolved.get("pins", resolved.get("object", {}).get("pins", []))
            package_names = {package["name"] for package in document["packages"]}
            self.assertIn("devcontainer", package_names)
            self.assertTrue(
                {pin["identity"] for pin in pins}.issubset(package_names)
            )
            self.assertEqual(len(document["relationships"]), len(pins))
            self.assertEqual(
                document["creationInfo"]["created"],
                "2026-07-26T21:06:40Z",
            )
            self.assertEqual(
                document["packages"][0]["sourceInfo"],
                (
                    "Exact Git commit "
                    "0123456789abcdef0123456789abcdef01234567"
                ),
            )
            dependency_packages = [
                package
                for package in document["packages"]
                if package["name"] != "devcontainer"
            ]
            self.assertTrue(
                all(
                    package["licenseDeclared"] != "NOASSERTION"
                    and package["licenseConcluded"] != "NOASSERTION"
                    and package["sourceInfo"].startswith("Exact Git revision ")
                    for package in dependency_packages
                )
            )

    def test_sbom_file_checksum_is_bound_to_exact_staged_bytes(self) -> None:
        with tempfile.TemporaryDirectory() as temporary_directory:
            root = Path(temporary_directory)
            sbom = root / "sbom.json"
            binary = root / "compose"
            binary.write_bytes(b"signed-compose")
            sbom.write_text(
                json.dumps(
                    {
                        "packages": [
                            {
                                "name": "container-compose",
                                "checksums": [
                                    {"algorithm": "SHA256", "checksumValue": "0" * 64}
                                ],
                            }
                        ]
                    }
                ),
                encoding="utf-8",
            )

            self.run_tool(
                "update-sbom-file-checksum.py",
                "--sbom",
                str(sbom),
                "--package",
                "container-compose",
                "--file",
                str(binary),
            )

            value = json.loads(sbom.read_text(encoding="utf-8"))
            self.assertEqual(
                value["packages"][0]["checksums"][0]["checksumValue"],
                hashlib.sha256(b"signed-compose").hexdigest(),
            )

    def test_third_party_notices_include_exact_reviewed_legal_texts(self) -> None:
        with tempfile.TemporaryDirectory() as temporary_directory:
            root = Path(temporary_directory)
            resolved = root / "Package.resolved"
            licenses = root / "dependency-licenses.json"
            checkouts = root / "checkouts"
            checkout = checkouts / "fixture"
            output = root / "THIRD-PARTY-NOTICES.txt"
            checkout.mkdir(parents=True)
            resolved.write_text(
                json.dumps(
                    {
                        "pins": [
                            {
                                "identity": "fixture",
                                "location": "https://example.com/fixture.git",
                                "state": {
                                    "revision": "a" * 40,
                                    "version": "1.2.3",
                                },
                            }
                        ]
                    }
                ),
                encoding="utf-8",
            )
            licenses.write_text(
                json.dumps(
                    {
                        "schemaVersion": 1,
                        "licenses": {"fixture": "MIT"},
                    }
                ),
                encoding="utf-8",
            )
            (checkout / "LICENSE.txt").write_text(
                "MIT License\nPermission is hereby granted, free of charge\n",
                encoding="utf-8",
            )
            (checkout / "NOTICE.txt").write_text(
                "Fixture attribution\n",
                encoding="utf-8",
            )

            self.run_tool(
                "write-third-party-notices.py",
                "--resolved",
                str(resolved),
                "--license-manifest",
                str(licenses),
                "--checkouts",
                str(checkouts),
                "--output",
                str(output),
            )

            rendered = output.read_text(encoding="utf-8")
            self.assertIn("Dependency: fixture", rendered)
            self.assertIn("Version: 1.2.3", rendered)
            self.assertIn("Revision: " + "a" * 40, rendered)
            self.assertIn("Declared license: MIT", rendered)
            self.assertIn("----- LICENSE.txt -----", rendered)
            self.assertIn("----- NOTICE.txt -----", rendered)
            self.assertIn("Fixture attribution", rendered)

    def test_native_compose_legal_inventory_covers_swift_go_and_standard_library(
        self,
    ) -> None:
        with tempfile.TemporaryDirectory() as temporary_directory:
            root = Path(temporary_directory)
            resolved = root / "Package.resolved"
            licenses = root / "dependency-licenses.json"
            checkouts = root / "checkouts"
            swift_checkout = checkouts / "swift-fixture"
            vendor = root / "vendor"
            go_module = vendor / "example.com" / "go-fixture"
            go_license = root / "go" / "LICENSE"
            notices = root / "THIRD-PARTY-NOTICES.txt"
            sbom = root / "container-compose.spdx.json"
            swift_checkout.mkdir(parents=True)
            go_module.mkdir(parents=True)
            go_license.parent.mkdir(parents=True)
            resolved.write_text(
                json.dumps(
                    {
                        "pins": [
                            {
                                "identity": "swift-fixture",
                                "location": "https://example.com/swift-fixture.git",
                                "state": {
                                    "revision": "a" * 40,
                                    "version": "1.2.3",
                                },
                            }
                        ]
                    }
                ),
                encoding="utf-8",
            )
            licenses.write_text(
                json.dumps(
                    {
                        "schemaVersion": 1,
                        "licenses": {"swift-fixture": "MIT"},
                    }
                ),
                encoding="utf-8",
            )
            mit = (
                "MIT License\nPermission is hereby granted, free of charge, "
                "to any person obtaining a copy\n"
            )
            bsd = (
                "Redistribution and use in source and binary forms are permitted.\n"
            )
            (swift_checkout / "LICENSE").write_text(mit, encoding="utf-8")
            (go_module / "LICENSE").write_text(mit, encoding="utf-8")
            (vendor / "modules.txt").write_text(
                "# example.com/go-fixture v2.3.4\n## explicit; go 1.26\n",
                encoding="utf-8",
            )
            go_license.write_text(bsd, encoding="utf-8")

            self.run_tool(
                "write-native-compose-legal.py",
                "--version",
                "0.15.1",
                "--commit",
                "b" * 40,
                "--source-date-epoch",
                "1785100000",
                "--resolved",
                str(resolved),
                "--license-manifest",
                str(licenses),
                "--checkouts",
                str(checkouts),
                "--go-vendor",
                str(vendor),
                "--go-version",
                "1.26.3",
                "--go-license",
                str(go_license),
                "--notices-output",
                str(notices),
                "--sbom-output",
                str(sbom),
            )

            package_names = {
                package["name"]
                for package in json.loads(sbom.read_text(encoding="utf-8"))[
                    "packages"
                ]
            }
            self.assertEqual(
                package_names,
                {
                    "container-compose",
                    "container-compose-swift:swift-fixture",
                    "container-compose-go:example.com/go-fixture",
                    "container-compose-go:standard-library",
                },
            )
            rendered = notices.read_text(encoding="utf-8")
            self.assertIn("Dependency type: SwiftPM", rendered)
            self.assertIn("Dependency type: Go module", rendered)
            self.assertIn("Dependency type: Go standard library", rendered)

    def test_dependency_license_ledger_must_exactly_match_lockfile(self) -> None:
        with tempfile.TemporaryDirectory() as temporary_directory:
            root = Path(temporary_directory)
            resolved = root / "Package.resolved"
            licenses = root / "dependency-licenses.json"
            output = root / "sbom.json"
            resolved.write_text(
                json.dumps(
                    {
                        "pins": [
                            {
                                "identity": "fixture",
                                "location": "https://example.com/fixture.git",
                                "state": {
                                    "revision": "a" * 40,
                                    "version": "1.2.3",
                                },
                            }
                        ]
                    }
                ),
                encoding="utf-8",
            )
            licenses.write_text(
                '{"schemaVersion":1,"licenses":{}}\n',
                encoding="utf-8",
            )

            arguments = (
                "write-sbom.py",
                "--version",
                "1.2.3",
                "--commit",
                "0123456789abcdef0123456789abcdef01234567",
                "--source-date-epoch",
                "1785100000",
                "--resolved",
                str(resolved),
                "--license-manifest",
                str(licenses),
                "--output",
                str(output),
            )
            with self.assertRaises(subprocess.CalledProcessError):
                self.run_tool(*arguments)

    def test_package_readme_links_target_the_exact_source_commit(self) -> None:
        with tempfile.TemporaryDirectory() as temporary_directory:
            root = Path(temporary_directory)
            source = root / "README.md"
            output = root / "packaged" / "README.md"
            (root / "docs").mkdir()
            (root / "Examples" / "hello").mkdir(parents=True)
            (root / "GUIDE.md").write_text("# Guide\n", encoding="utf-8")
            (root / "docs" / "demo.gif").write_bytes(b"GIF89a")
            source.write_text(
                '<img src="docs/demo.gif" />\n'
                "<a href='GUIDE.md'>HTML guide</a>\n"
                "[Guide](GUIDE.md#install)\n"
                "[Example](Examples/hello)\n"
                "![Demo](docs/demo.gif)\n"
                "[Section](#section)\n"
                "[Upstream](https://github.com/devcontainers)\n",
                encoding="utf-8",
            )
            revision = "0123456789abcdef0123456789abcdef01234567"

            self.run_tool(
                "render-package-readme.py",
                "--source",
                str(source),
                "--repository-root",
                str(root),
                "--repository",
                "stephenlclarke/devcontainer",
                "--revision",
                revision,
                "--output",
                str(output),
            )

            rendered = output.read_text(encoding="utf-8")
            source_root = (
                "https://github.com/stephenlclarke/devcontainer"
            )
            raw_root = (
                "https://raw.githubusercontent.com/"
                "stephenlclarke/devcontainer"
            )
            self.assertIn(
                f"{source_root}/blob/{revision}/GUIDE.md#install",
                rendered,
            )
            self.assertIn(
                f"href='{source_root}/blob/{revision}/GUIDE.md'",
                rendered,
            )
            self.assertIn(
                f"{source_root}/tree/{revision}/Examples/hello",
                rendered,
            )
            self.assertEqual(
                rendered.count(f"{raw_root}/{revision}/docs/demo.gif"),
                2,
            )
            self.assertIn("[Section](#section)", rendered)
            self.assertIn(
                "[Upstream](https://github.com/devcontainers)",
                rendered,
            )

    def test_package_readme_rejects_a_missing_source_target(self) -> None:
        with tempfile.TemporaryDirectory() as temporary_directory:
            root = Path(temporary_directory)
            source = root / "README.md"
            source.write_text("[Missing](MISSING.md)\n", encoding="utf-8")

            arguments = (
                "render-package-readme.py",
                "--source",
                str(source),
                "--repository-root",
                str(root),
                "--repository",
                "stephenlclarke/devcontainer",
                "--revision",
                "0123456789abcdef0123456789abcdef01234567",
                "--output",
                str(root / "output.md"),
            )
            with self.assertRaises(subprocess.CalledProcessError):
                self.run_tool(*arguments)

    def test_homebrew_formula_embeds_version_and_archive_digest(self) -> None:
        with tempfile.TemporaryDirectory() as temporary_directory:
            temporary_root = Path(temporary_directory)
            archive = temporary_root / "devcontainer.tar.gz"
            template = temporary_root / "formula.rb.in"
            output = temporary_root / "devcontainer.rb"
            archive.write_bytes(b"release-archive")
            template.write_text(
                "class @FORMULA_CLASS@\n"
                'url "@URL@"\n'
                "@VERSION_DECLARATION@\n"
                'product "@PRODUCT_VERSION@"\n'
                "@CONFLICT_DECLARATION@\n"
                'sha256 "@SHA256@"\n',
                encoding="utf-8",
            )

            self.run_tool(
                "render-homebrew-formula.py",
                "--product-version",
                "1.2.3",
                "--formula-version",
                "current.418.0123456789ab",
                "--formula-class",
                "DevcontainerCurrent",
                "--url",
                (
                    "https://github.com/stephenlclarke/devcontainer/releases/"
                    "download/current-"
                    "0123456789abcdef0123456789abcdef01234567/"
                    "devcontainer-current-0123456789ab-arm64.tar.gz"
                ),
                "--conflicts-with",
                "devcontainer",
                "--archive",
                str(archive),
                "--template",
                str(template),
                "--output",
                str(output),
            )

            rendered = output.read_text(encoding="utf-8")
            self.assertIn("class DevcontainerCurrent", rendered)
            self.assertIn(
                (
                    'url "https://github.com/stephenlclarke/devcontainer/'
                    "releases/download/current-"
                    "0123456789abcdef0123456789abcdef01234567/"
                    'devcontainer-current-0123456789ab-arm64.tar.gz"'
                ),
                rendered,
            )
            self.assertIn('version "current.418.0123456789ab"', rendered)
            self.assertIn('product "1.2.3"', rendered)
            self.assertIn(
                'conflicts_with "devcontainer", because: '
                '"both install devcontainer commands"',
                rendered,
            )
            self.assertIn(
                f'sha256 "{hashlib.sha256(archive.read_bytes()).hexdigest()}"',
                rendered,
            )

    def test_native_homebrew_template_installs_and_smokes_complete_runtime(self) -> None:
        with tempfile.TemporaryDirectory() as temporary_directory:
            temporary_root = Path(temporary_directory)
            archive = temporary_root / "devcontainer.tar.gz"
            output = temporary_root / "devcontainer.rb"
            archive.write_bytes(b"native-release-archive")

            self.run_tool(
                "render-homebrew-formula.py",
                "--product-version",
                "1.2.3",
                "--formula-class",
                "Devcontainer",
                "--url",
                "https://github.com/stephenlclarke/devcontainer/releases/download/1.2.3/devcontainer-release-arm64.tar.gz",
                "--archive",
                str(archive),
                "--template",
                str(TOOLS / "devcontainer.rb.in"),
                "--output",
                str(output),
            )

            rendered = output.read_text(encoding="utf-8")
            subprocess.run(["ruby", "-c", str(output)], check=True, capture_output=True, text=True)
            lines = rendered.splitlines()
            start = lines.index("  def install")
            end = lines.index("  end", start + 1)
            install_method = "\n".join(lines[start : end + 1])
            package = temporary_root / "extracted-package"
            for relative in (
                "bin/devcontainer",
                "bin/devcontainer-engine",
                "bin/devcontainer-compose",
                "bin/devcontainer-docker",
                "libexec/container",
                "libexec/devcontainer",
                "share/devcontainer",
            ):
                path = package / relative
                if relative.startswith("bin/"):
                    path.parent.mkdir(parents=True, exist_ok=True)
                    path.write_text("fixture", encoding="utf-8")
                else:
                    path.mkdir(parents=True, exist_ok=True)

            harness = temporary_root / "install-formula.rb"
            harness.write_text(
                "require 'json'\n"
                "class InstallTarget\n"
                "  def initialize(name, root, events)\n"
                "    @name, @root, @events = name, root, events\n"
                "  end\n"
                "  def install(source)\n"
                "    raise \"missing package input: #{source}\" unless File.exist?(File.join(@root, source))\n"
                "    @events << [@name, source]\n"
                "  end\n"
                "end\n"
                "class InstallHarness\n"
                "  def initialize(root)\n"
                "    @root, @events = root, []\n"
                "  end\n"
                "  def bin = InstallTarget.new('bin', @root, @events)\n"
                "  def libexec = InstallTarget.new('libexec', @root, @events)\n"
                "  def pkgshare = InstallTarget.new('pkgshare', @root, @events)\n"
                "  def events = @events\n"
                "end\n"
                "InstallHarness.class_eval(<<~FORMULA)\n"
                f"{install_method}\n"
                "FORMULA\n"
                "installer = InstallHarness.new(ARGV.fetch(0))\n"
                "installer.install\n"
                "puts JSON.generate(installer.events)\n",
                encoding="utf-8",
            )
            result = subprocess.run(
                ["ruby", str(harness), str(package)],
                check=True,
                capture_output=True,
                text=True,
            )
            installed = json.loads(result.stdout)
            self.assertEqual(
                installed,
                [
                    ["bin", "bin/devcontainer"],
                    ["bin", "bin/devcontainer-engine"],
                    ["bin", "bin/devcontainer-compose"],
                    ["bin", "bin/devcontainer-docker"],
                    ["libexec", "libexec/container"],
                    ["libexec", "libexec/devcontainer"],
                    ["pkgshare", "share/devcontainer"],
                ],
            )

    def test_stable_homebrew_formula_uses_url_version_without_conflict(self) -> None:
        with tempfile.TemporaryDirectory() as temporary_directory:
            temporary_root = Path(temporary_directory)
            archive = temporary_root / "devcontainer.tar.gz"
            template = temporary_root / "formula.rb.in"
            output = temporary_root / "devcontainer.rb"
            archive.write_bytes(b"release-archive")
            template.write_text(
                "class @FORMULA_CLASS@\n"
                'url "@URL@"\n'
                "@VERSION_DECLARATION@\n"
                "@CONFLICT_DECLARATION@\n"
                'sha256 "@SHA256@"\n',
                encoding="utf-8",
            )

            self.run_tool(
                "render-homebrew-formula.py",
                "--product-version",
                "1.2.3",
                "--formula-class",
                "Devcontainer",
                "--url",
                (
                    "https://github.com/stephenlclarke/devcontainer/"
                    "releases/download/1.2.3/"
                    "devcontainer-release-arm64.tar.gz"
                ),
                "--archive",
                str(archive),
                "--template",
                str(template),
                "--output",
                str(output),
            )

            rendered = output.read_text(encoding="utf-8")
            self.assertIn("class Devcontainer", rendered)
            self.assertNotIn("version ", rendered)
            self.assertNotIn("conflicts_with", rendered)

    def test_release_formula_is_dockerless_and_installs_flat_payload(self) -> None:
        template = (TOOLS / "devcontainer.rb.in").read_text(encoding="utf-8")

        self.assertIn('depends_on "node"', template)
        self.assertNotIn(
            'depends_on "stephenlclarke/tap/container-compose"', template
        )
        self.assertNotIn('depends_on "docker"', template)
        self.assertNotIn('depends_on "docker-compose"', template)
        self.assertIn(
            'assert_match "devcontainer Apple compatibility"',
            template,
        )
        self.assertNotIn('assert_match "Docker version"', template)
        self.assertIn('bin.install "bin/devcontainer-docker"', template)
        self.assertIn('libexec.install Dir["libexec/*"]', template)
        self.assertIn(
            'libexec/"devcontainer-compose/resources/compose-normalizer"',
            template,
        )
        self.assertIn(
            'volume_initializer = libexec/"devcontainer-compose/resources/volume-initializer"',
            template,
        )
        self.assertIn(
            'volume_initializer/"compose-volume-initializer-linux-arm64"',
            template,
        )
        self.assertIn(
            'volume_initializer/"compose-volume-initializer-linux-amd64"',
            template,
        )
        self.assertFalse(
            [line for line in template.splitlines() if len(line) > 118]
        )
        self.assertIn('pkgshare.install Dir["share/devcontainer/*"]', template)
        self.assertIn('"dev.containers.dockerPath"', template)
        self.assertIn('"dev.containers.dockerComposePath"', template)

    def test_release_archive_builds_a_pinned_stock_native_compose(self) -> None:
        metadata = json.loads(
            (TOOLS / "native-compose.json").read_text(encoding="utf-8")
        )
        builder = (TOOLS / "build-native-compose.sh").read_text(encoding="utf-8")
        package = (TOOLS.parents[1] / "scripts" / "package.sh").read_text(
            encoding="utf-8"
        )

        self.assertEqual(metadata["schemaVersion"], 1)
        self.assertRegex(metadata["commit"], r"^[0-9a-f]{40}$")
        self.assertEqual(metadata["appleContainerVersion"], "1.4.1")
        self.assertEqual(metadata["appleContainerizationVersion"], "0.45.0")
        self.assertEqual(metadata["goVersion"], "1.26.3")
        self.assertIn("CONTAINER_COMPOSE_BUILD_PROFILE=stock", builder)
        self.assertIn('go env GOVERSION', builder)
        self.assertIn("Package.stock.resolved", builder)
        self.assertIn("go mod vendor", builder)
        self.assertIn("write-native-compose-legal.py", builder)
        self.assertIn("--runtime-profile stock", builder)
        self.assertIn("DEVCONTAINER_RUNTIME_PROFILE=stock", package)
        self.assertIn("Tools/release/build-native-compose.sh", package)

    def test_homebrew_renderer_rejects_cross_channel_identity(self) -> None:
        with tempfile.TemporaryDirectory() as temporary_directory:
            temporary_root = Path(temporary_directory)
            archive = temporary_root / "devcontainer.tar.gz"
            template = temporary_root / "formula.rb.in"
            output = temporary_root / "devcontainer.rb"
            archive.write_bytes(b"release-archive")
            template.write_text("@FORMULA_CLASS@\n", encoding="utf-8")

            arguments = (
                "render-homebrew-formula.py",
                "--product-version",
                "1.2.3",
                "--formula-version",
                "current.418.0123456789ab",
                "--formula-class",
                "Devcontainer",
                "--url",
                (
                    "https://github.com/stephenlclarke/devcontainer/"
                    "releases/download/current-"
                    "0123456789abcdef0123456789abcdef01234567/"
                    "devcontainer-current-0123456789ab-arm64.tar.gz"
                ),
                "--conflicts-with",
                "devcontainer-current",
                "--archive",
                str(archive),
                "--template",
                str(template),
                "--output",
                str(output),
            )
            with self.assertRaises(subprocess.CalledProcessError):
                self.run_tool(*arguments)


if __name__ == "__main__":
    unittest.main()
