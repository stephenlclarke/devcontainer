#!/usr/bin/env python3
# Copyright 2026 devcontainer project authors.
# Licensed under the Apache License, Version 2.0.

"""Tests for the differential parity manifest validator."""

from __future__ import annotations

import copy
import json
import unittest
from pathlib import Path

from validate_manifest import ManifestError, validate_manifest


class ValidateManifestTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        manifest_path = Path(__file__).parents[2] / "Tests/Parity/manifest.json"
        cls.payload = json.loads(manifest_path.read_text(encoding="utf-8"))

    def test_design_manifest_is_valid(self) -> None:
        validate_manifest(copy.deepcopy(self.payload))

    def test_release_rejects_planned_fixtures(self) -> None:
        payload = copy.deepcopy(self.payload)
        payload["fixtures"][0]["status"] = "planned"

        with self.assertRaisesRegex(ManifestError, "cannot enter a stable release"):
            validate_manifest(payload, release=True)

    def test_release_manifest_is_fully_implemented(self) -> None:
        validate_manifest(copy.deepcopy(self.payload), release=True)

    def test_backend_omission_is_rejected(self) -> None:
        payload = copy.deepcopy(self.payload)
        payload["fixtures"][0]["backends"].remove("container-compose")

        with self.assertRaisesRegex(ManifestError, "all three required backends"):
            validate_manifest(payload)

    def test_functional_difference_policy_cannot_be_disabled(self) -> None:
        payload = copy.deepcopy(self.payload)
        payload["releasePolicy"]["requireZeroFunctionalDifferences"] = False

        with self.assertRaisesRegex(ManifestError, "zero functional differences"):
            validate_manifest(payload)

    def test_vscode_distribution_digest_is_required(self) -> None:
        payload = copy.deepcopy(self.payload)
        payload["referencePins"]["vscode"]["archiveSHA256"] = "not-a-digest"

        with self.assertRaisesRegex(ManifestError, "archiveSHA256"):
            validate_manifest(payload)

    def test_docker_binary_digest_is_required(self) -> None:
        payload = copy.deepcopy(self.payload)
        payload["referencePins"]["docker"]["cliSHA256"] = "not-a-digest"

        with self.assertRaisesRegex(ManifestError, "docker.cliSHA256"):
            validate_manifest(payload)

    def test_docker_buildx_digest_and_version_are_required(self) -> None:
        payload = copy.deepcopy(self.payload)
        payload["referencePins"]["docker"]["buildxSHA256"] = "not-a-digest"
        with self.assertRaisesRegex(ManifestError, "docker.buildxSHA256"):
            validate_manifest(payload)
        payload = copy.deepcopy(self.payload)
        payload["referencePins"]["docker"]["buildxVersion"] = "latest"
        with self.assertRaisesRegex(ManifestError, "docker.buildxVersion"):
            validate_manifest(payload)

    def test_docker_buildkit_arm64_image_and_version_are_immutable(self) -> None:
        for field, changed in (("buildKitImage", "moby/buildkit:v0.30.0"),
                               ("buildKitVersion", "v0.31.0")):
            with self.subTest(field=field):
                payload = copy.deepcopy(self.payload)
                payload["referencePins"]["docker"][field] = changed
                with self.assertRaisesRegex(ManifestError, "verified arm64 BuildKit"):
                    validate_manifest(payload)

    def test_devcontainers_cli_commit_is_required(self) -> None:
        payload = copy.deepcopy(self.payload)
        payload["referencePins"]["devcontainersCli"]["commit"] = "not-a-commit"

        with self.assertRaisesRegex(ManifestError, "devcontainersCli.commit"):
            validate_manifest(payload)

    def test_devcontainers_cli_source_is_upstream(self) -> None:
        payload = copy.deepcopy(self.payload)
        payload["referencePins"]["devcontainersCli"]["source"] = (
            "https://example.invalid/fork"
        )

        with self.assertRaisesRegex(ManifestError, "upstream repository"):
            validate_manifest(payload)

    def test_devcontainers_cli_npm_integrity_is_required(self) -> None:
        payload = copy.deepcopy(self.payload)
        payload["referencePins"]["devcontainersCli"]["npmIntegrity"] = (
            "not-an-integrity"
        )

        with self.assertRaisesRegex(ManifestError, "npmIntegrity"):
            validate_manifest(payload)

    def test_devcontainers_cli_tarball_digest_is_required(self) -> None:
        payload = copy.deepcopy(self.payload)
        payload["referencePins"]["devcontainersCli"]["tarballSHA256"] = "invalid"

        with self.assertRaisesRegex(ManifestError, "tarballSHA256"):
            validate_manifest(payload)

    def test_enhanced_runtime_commits_are_required(self) -> None:
        payload = copy.deepcopy(self.payload)
        payload["referencePins"]["containerCompose"]["containerCommit"] = "main"

        with self.assertRaisesRegex(
            ManifestError,
            "containerCompose.containerCommit",
        ):
            validate_manifest(payload)

    def test_release_host_identity_is_required(self) -> None:
        payload = copy.deepcopy(self.payload)
        payload["referencePins"]["releaseHost"]["macOSBuildVersion"] = ""

        with self.assertRaisesRegex(ManifestError, "macOSBuildVersion"):
            validate_manifest(payload)

    def test_vscode_embedded_cli_version_matches_direct_oracle(self) -> None:
        payload = copy.deepcopy(self.payload)
        payload["referencePins"]["vscode"]["devContainersExtension"][
            "embeddedCliVersion"
        ] = "different"

        with self.assertRaisesRegex(ManifestError, "same Dev Containers CLI version"):
            validate_manifest(payload)

    def test_vscode_embedded_cli_commit_matches_direct_oracle(self) -> None:
        payload = copy.deepcopy(self.payload)
        payload["referencePins"]["vscode"]["devContainersExtension"][
            "embeddedCliCommit"
        ] = "f" * 40

        with self.assertRaisesRegex(ManifestError, "same Dev Containers CLI commit"):
            validate_manifest(payload)


if __name__ == "__main__":
    unittest.main()
