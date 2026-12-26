#!/usr/bin/env python3
# Copyright 2026 devcontainer project authors.
# Licensed under the Apache License, Version 2.0.

"""Run official Dev Containers CLI fixtures against one runtime lane."""

from __future__ import annotations

import argparse
import hashlib
import importlib.util
import ipaddress
import json
import os
import platform
import pwd
import secrets
import shlex
import shutil
import signal
import socket
import sqlite3
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request
import xml.etree.ElementTree as ET
from contextlib import closing
from dataclasses import replace
from pathlib import Path
from typing import Any, Mapping, Sequence

from parity_lib import (
    LANES,
    ParityError,
    assert_contract,
    atomic_json,
    implemented_fixtures,
    load_manifest,
    parse_observations,
)
from engine_fixture_routes import (
    ENGINE_FIXTURE_ROUTES,
    validate_engine_fixture_routes,
)
from feature_cache_diagnostic import prepare_d05_feature_cache, verify_d05_feature_cache


FIXTURE_WORKSPACE_MARKER = ".devcontainer-parity-workspace-root"
FIXTURE_WORKSPACE_MARKER_CONTENT = "devcontainer parity workspace root v1\n"
FINALIZED_SCRATCH = Path("/Volumes/SSD/cf/finalized-admission")
FINALIZED_RETAINED = Path(pwd.getpwuid(os.getuid()).pw_dir) / "Library/Application Support/ContainerFamily/retained/devcontainer/finalized-admissions"
ACCOUNT_HOME = Path(pwd.getpwuid(os.getuid()).pw_dir)
WORKFLOW_RETAINED = ACCOUNT_HOME / "Library/Application Support/ContainerFamily/retained/workflow"
NATIVE_CANDIDATE_FIXTURES = frozenset({"C03-compose-resources", "D05-features", "E07-init-attachment"})


def finalized_selection(args: argparse.Namespace) -> dict[str, Any] | None:
    """Require one complete, explicit signed-package selection."""

    candidate_invocation = getattr(args, "candidate_invocation", None)
    fields = ("finalized_directory", "finalization_provenance_sha256", "finalization_state")
    if candidate_invocation is not None:
        if any(getattr(args, field, None) is not None for field in fields):
            raise ParityError("candidate and finalized package selections are mutually exclusive")
        return None
    fields = (*fields, "expected_source_commit")
    values = {field: getattr(args, field, None) for field in fields}
    if any(value is not None for value in values.values()) and not all(value is not None for value in values.values()):
        raise ParityError("all four finalized package inputs are required together")
    return values if all(value is not None for value in values.values()) else None


def candidate_selection(args: argparse.Namespace) -> dict[str, Any] | None:
    """Select one prepared stock candidate for bounded native diagnostics only."""
    invocation = getattr(args, "candidate_invocation", None)
    if invocation is None:
        return None
    if not isinstance(invocation, str) or not invocation or len(invocation) > 128:
        raise ParityError("candidate invocation must be a non-empty retained identifier")
    source_commit = getattr(args, "expected_source_commit", None)
    if not isinstance(source_commit, str) or len(source_commit) != 40 or any(
            character not in "0123456789abcdef" for character in source_commit):
        raise ParityError("candidate diagnostics require the exact lowercase product source commit")
    if getattr(args, "lane", None) == "docker":
        raise ParityError("unsigned candidate diagnostics are native-only")
    finalized_fields = ("finalized_directory", "finalization_provenance_sha256", "finalization_state")
    if any(getattr(args, field, None) is not None for field in finalized_fields):
        raise ParityError("candidate and finalized package selections are mutually exclusive")
    return {"candidate_invocation": invocation,
            "expected_source_commit": getattr(args, "expected_source_commit", None)}


def validate_candidate_fixture_set(selected: set[str]) -> None:
    """Reject an unsigned candidate invocation outside the bounded fixture set."""
    if not selected or not selected.issubset(NATIVE_CANDIDATE_FIXTURES):
        raise ParityError("unsigned candidate runner accepts only selected C03, D05 or E07 diagnostics")


def validate_d05_cache_selection(state: str, lane: str, selected: set[str],
                                 package_admitted: bool) -> None:
    """Restrict warmup to one D05 run against an admitted native package."""
    if state not in {"cold", "warm"}:
        raise ParityError("D05 cache state must be cold or warm")
    if state == "warm" and (
            lane not in {"apple-stock", "container-compose"}
            or not package_admitted or selected != {"D05-features"}):
        raise ParityError("D05 warm-cache mode requires only D05-features on an admitted native package")


def validate_init_io_trace_selection(enabled: bool, lane: str, selected: set[str],
                                     package_admitted: bool) -> None:
    """Restrict init-I/O tracing to one admitted native E07 diagnostic."""
    if enabled and (
            lane not in {"apple-stock", "container-compose"}
            or not package_admitted or selected != {"E07-init-attachment"}):
        raise ParityError("init-I/O tracing requires only E07 on an admitted native diagnostic")


def validate_attachment_generation_selection(generations: int, lane: str, selected: set[str],
                                            candidate_admitted: bool) -> None:
    """Allow extended E07 restarts only in the native unsigned-candidate diagnostic."""
    if type(generations) is not int or generations not in {2, 8}:
        raise ParityError("attachment generations must be 2 or 8")
    if generations == 8 and (
            lane not in {"apple-stock", "container-compose"}
            or not candidate_admitted or selected != {"E07-init-attachment"}):
        raise ParityError("eight attachment generations require only E07 on a native candidate diagnostic")


def init_io_trace_environment(source: Mapping[str, str], enabled: bool) -> dict[str, str]:
    """Set trace only from the explicit E07 diagnostic option."""
    result = dict(source)
    result.pop("DEVCONTAINER_TRACE_INIT_IO", None)
    if enabled:
        result["DEVCONTAINER_TRACE_INIT_IO"] = "1"
    return result


def load_candidate_admitter(repository: Path):
    """Load the exact source checkout's retained candidate admission helper."""
    path = repository / "Tools/bazel/prepare_candidate.py"
    bazel = repository / "Tools/bazel"
    if str(bazel) not in sys.path:
        sys.path.insert(0, str(bazel))
    spec = importlib.util.spec_from_file_location("parity_candidate_admission", path)
    if spec is None or spec.loader is None:
        raise ParityError("candidate package admission helper is unavailable")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    if Path(module.__file__).resolve() != path.resolve(strict=True):
        raise ParityError("candidate admission helper resolved outside the selected source checkout")
    return module


def load_finalized_admitter(repository: Path):
    """Load the maintained release admission by its selected repository path."""

    path = repository / "Tools/release/prepare_finalized_package.py"
    spec = importlib.util.spec_from_file_location("parity_finalized_admission", path)
    if spec is None or spec.loader is None:
        raise ParityError("finalized package admission helper is unavailable")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module.admit_finalized_package


def file_sha256(path: Path) -> str:
    """Bind an explicitly selected provider executable to its exact bytes."""

    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(block)
    return digest.hexdigest()


PARITY_HARNESS = (
    "Tools/parity/run_lane.py", "Tools/parity/run_vscode.py",
    "Tools/parity/feature_cache_diagnostic.py",
    "Tools/parity/compare_results.py", "Tools/parity/parity_lib.py",
    "Tools/parity/engine_fixture_routes.py", "Tools/parity/owned_guest_fixture.py",
    "Tools/parity/e04_build_readiness.py",
    "Tools/parity/run_engine_fixture.py", "Tools/parity/docker_api.py",
    "Tools/parity/vscode-driver-extension/extension.js",
    "Tools/parity/vscode-driver-extension/package.json",
    "Tools/release/prepare_finalized_package.py",
    "Tools/testing/guest_runtime.py", "Tools/testing/guest_fixture.py",
    "Tools/testing/released_engine.py",
    "Tools/testing/service_journal.py", "Tools/testing/service_switch.py",
    "Tools/testing/case_evidence.py", "Tools/testing/host_runtime.py",
    "Tools/testing/lifecycle_probe.py", "Tools/testing/exec_probe.py",
    "Tools/testing/archive_probe.py", "Tools/testing/network_volume_probe.py",
    "Tools/testing/build_fixture.py", "Tools/testing/build_runtime.py",
    "Tools/testing/fault_probe.py", "Tools/testing/attachment_probe.py",
    "Tools/testing/foreground_probe.py", "Tools/testing/initial_terminal_probe.py",
    "Tools/testing/compose_foreground_probe.py", "Tools/testing/compose_terminal_probe.py",
    "Tools/testing/json_file_oracle.py", "Tools/testing/private_keychain.py",
    "Tools/testing/engine_probe.py", "Tools/bazel/prepare_guest_images.py",
    "Tools/bazel/prepare_releases.py", "Tools/bazel/release_inputs.py",
    "Tools/bazel/oci_image_layout.py", "Tools/testing/build_images.py",
    "Tools/testing/build_probe.py", "Tools/testing/runtime_services.py",
    "Tools/testing/runtime_probe.py", "Tools/testing/background_items.py",
    "Tools/testing/devcontainer_candidate.py",
    "Tools/testing/devcontainer_build_reference.py",
    "Tools/testing/devcontainer_compose_reference.py",
    "Tools/testing/devcontainer_dependencies_reference.py",
    "Tools/testing/devcontainer_features_reference.py",
    "Tools/testing/devcontainer_lifecycle_reference.py",
    "Tools/testing/devcontainer_ports_reference.py",
    "Tools/testing/devcontainer_reference.py",
    "Tools/testing/devcontainer_resources_reference.py",
    "Tools/testing/devcontainer_reuse_reference.py",
    "Tools/testing/devcontainer_users_reference.py",
)


def parity_harness_sha256(repository: Path) -> str:
    """Bind the same C04/V01 runner and comparison sources in every lane."""

    digest = hashlib.sha256()
    for relative in PARITY_HARNESS:
        digest.update(relative.encode("utf-8") + b"\0")
        digest.update(bytes.fromhex(file_sha256(repository / relative)))
    return digest.hexdigest()


class LaneRunner:
    """Owns lane processes, commands, evidence, and deterministic cleanup."""

    def __init__(self, lane: str, repository: Path, evidence_root: Path,
                 selection: dict[str, Any] | None = None,
                 candidate: dict[str, Any] | None = None,
                 d05_cache_state: str = "cold", trace_init_io: bool = False,
                 attachment_generations: int = 2) -> None:
        self.lane = lane
        self.repository = repository
        self.output = evidence_root / lane
        self.runtime_root = evidence_root / "runtime" / lane
        self.manifest = load_manifest(
            repository / "Tests" / "Parity" / "manifest.json"
        )
        self.cli_reference = self.manifest["referencePins"]["devcontainersCli"]
        self.cli_version = self.cli_reference["version"]
        if lane == "docker":
            self.docker = os.environ.get(
                "DEVCONTAINER_DOCKER_BIN"
            ) or shutil.which("docker")
        else:
            self.docker = os.environ.get(
                "DEVCONTAINER_CANDIDATE_DOCKER_BIN"
            ) or str(repository / ".build" / "debug" / "devcontainer-docker")
        self.devcontainer_docker = self.docker
        self.node_package_runner = shutil.which("npx")
        self.engine: subprocess.Popen[bytes] | None = None
        self.engine_log: Any | None = None
        self.builder_name: str | None = None
        self.builder_container_ids: set[str] = set()
        self.docker_builder_identity: dict[str, str] | None = None
        self.cleanup_differences: list[str] = []
        self.baseline_projects: set[str] = set()
        self.baseline_runtime_containers: set[str] = set()
        self.socket_root: Path | None = None
        self.environment = safe_environment(os.environ)
        self.harness_repository = Path(__file__).resolve().parents[2]
        self.finalized_selection = selection
        self.candidate_selection = candidate
        self.d05_cache_state = d05_cache_state
        self.trace_init_io = trace_init_io
        self.attachment_generations = attachment_generations
        if selection is not None and candidate is not None:
            raise ParityError("candidate and finalized package selections are mutually exclusive")
        self.finalized: dict[str, Any] | None = None
        self.finalized_identity: dict[str, Any] | None = None
        self.candidate: dict[str, Any] | None = None
        self.candidate_identity: dict[str, Any] | None = None
        self.provider_paths: dict[str, str] = {}
        self.provider_hashes: dict[str, str] = {}
        self.harness_sha256: str | None = None
        self.configure_runtime_path()

    def admit_finalized(self) -> None:
        """Authenticate the shared stock package before any native runtime starts."""

        if self.finalized_selection is None:
            return
        self.harness_sha256 = parity_harness_sha256(getattr(self, "harness_repository", self.repository))
        if self.lane != "docker":
            names = ("DEVCONTAINER_CONTAINER_BIN", "DEVCONTAINER_COMPOSE_BIN") if self.lane == "container-compose" else ("DEVCONTAINER_CONTAINER_BIN",)
            for name in names:
                value = os.environ.get(name)
                path = Path(value) if value else None
                if path is None or not path.is_absolute() or not path.is_file() or not os.access(path, os.X_OK) or path.resolve() != path:
                    raise ParityError(f"finalized native lane requires an exact qualified {name}")
                self.provider_paths[name] = str(path)
                self.provider_hashes[name] = file_sha256(path)
        self.readmit_finalized(first=True)

    def readmit_finalized(self, *, first: bool = False) -> None:
        """Reject changed signed inputs or provider binaries after the fixture."""

        if self.finalized_selection is None:
            return
        if self.harness_sha256 != parity_harness_sha256(getattr(self, "harness_repository", self.repository)):
            raise ParityError("parity harness changed during finalized package run")
        for name, expected in self.provider_hashes.items():
            if os.environ.get(name) != self.provider_paths[name] or file_sha256(Path(self.provider_paths[name])) != expected:
                raise ParityError(f"qualified provider changed during parity: {name}")
        selection = self.finalized_selection
        try:
            admission = load_finalized_admitter(self.repository)(
                repository=self.repository.resolve(),
                finalized=selection["finalized_directory"],
                trusted_provenance_sha256=selection["finalization_provenance_sha256"],
                expected_source_commit=selection["expected_source_commit"],
                provider_lane="apple-stock" if self.lane == "docker" else self.lane,
                state=selection["finalization_state"],
                scratch_root=FINALIZED_SCRATCH,
                retained_root=FINALIZED_RETAINED,
                evidence_root=FINALIZED_RETAINED / "signature-evidence",
            )
        except (OSError, ValueError) as error:
            raise ParityError(f"finalized package admission failed: {error}") from error
        if admission.get("scope") != "finalized-native-package-runtime-input" or admission.get("runtimeProfile") != "stock":
            raise ParityError("finalized package has an unsupported runtime scope")
        identity = {key: admission[key] for key in (
            "scope", "kind", "sourceCommit", "runtimeProfile", "candidateReceiptSHA256",
            "finalizationProvenanceSHA256", "trustedStateSHA256", "archiveSHA256", "archiveSize",
            "preparationSHA256", "inventorySHA256", "productionBinarySHA256", "signatureInventorySHA256",
        )}
        identity["referenceRuntimeFiles"] = admission["referenceRuntime"]["files"]
        if first:
            self.finalized = admission
            self.finalized_identity = identity
        elif identity != self.finalized_identity:
            raise ParityError("finalized package identity changed during parity")

    def admit_candidate(self) -> None:
        """Admit one unsigned schema-2 stock candidate for native diagnostics."""
        if getattr(self, "candidate_selection", None) is None:
            return
        if self.lane == "docker":
            raise ParityError("unsigned candidate diagnostics are native-only")
        head = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=self.repository, text=True).strip()
        status = subprocess.check_output(
            ["git", "status", "--porcelain", "--untracked-files=all"],
            cwd=self.repository, text=True)
        if head != self.candidate_selection["expected_source_commit"] or status:
            raise ParityError("candidate product checkout is not clean at its exact source commit")
        self.harness_sha256 = parity_harness_sha256(self.harness_repository)
        names = ("DEVCONTAINER_CONTAINER_BIN", "DEVCONTAINER_COMPOSE_BIN") if self.lane == "container-compose" else ("DEVCONTAINER_CONTAINER_BIN",)
        for name in names:
            value = os.environ.get(name)
            path = Path(value) if value else None
            if path is None or not path.is_absolute() or not path.is_file() or not os.access(path, os.X_OK) or path.resolve() != path:
                raise ParityError(f"candidate native lane requires an exact qualified {name}")
            self.provider_paths[name] = str(path)
            self.provider_hashes[name] = file_sha256(path)
        self.readmit_candidate(first=True)

    def readmit_candidate(self, *, first: bool = False) -> None:
        """Re-authenticate retained candidate contents and selected providers."""
        if getattr(self, "candidate_selection", None) is None:
            return
        if self.lane == "docker":
            raise ParityError("unsigned candidate diagnostics are native-only")
        head = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=self.repository, text=True).strip()
        status = subprocess.check_output(
            ["git", "status", "--porcelain", "--untracked-files=all"],
            cwd=self.repository, text=True)
        if head != self.candidate_selection["expected_source_commit"] or status:
            raise ParityError("candidate product checkout changed from its exact clean source commit")
        if self.harness_sha256 != parity_harness_sha256(getattr(self, "harness_repository", self.repository)):
            raise ParityError("parity harness changed during candidate run")
        for name, expected in self.provider_hashes.items():
            if os.environ.get(name) != self.provider_paths[name] or file_sha256(Path(self.provider_paths[name])) != expected:
                raise ParityError(f"qualified provider changed during parity: {name}")
        try:
            admission_module = load_candidate_admitter(self.repository)
            invocation = self.candidate_selection["candidate_invocation"]
            receipt, _asset = admission_module.retained_candidate(
                WORKFLOW_RETAINED / "bazel-evidence.sqlite",
                invocation, "devcontainer")
            if (receipt.get("schemaVersion") != 2 or receipt.get("runtimeProfile") != "stock"
                    or receipt.get("commit") != self.candidate_selection.get("expected_source_commit")):
                raise ValueError("candidate must be a schema-2 stock package from the exact product source")
            admission = admission_module.admit_candidate(
                WORKFLOW_RETAINED,
                invocation, "stock", "devcontainer")
        except (OSError, ValueError, KeyError, TypeError) as error:
            raise ParityError(f"unsigned candidate admission failed: {error}") from error
        if admission.get("scope") != "local-candidate-integration-only" or admission.get("sourceCommit") != self.candidate_selection.get("expected_source_commit"):
            raise ParityError("candidate admission returned an unsupported native scope or source")
        identity = {key: admission[key] for key in (
            "scope", "candidateInvocation", "sourceCommit", "runtimeProfile", "assetSHA256",
            "preparationSHA256", "inventorySHA256", "dependencyLockSHA256", "executables",
            "terminalLaunchers", "goSDKLicenseSHA256")}
        identity["candidateReceiptSHA256"] = hashlib.sha256(
            admission_module.canonical(receipt).encode()).hexdigest()
        identity["referenceRuntime"] = receipt["referenceRuntime"]
        if first:
            self.candidate = admission
            self.candidate_identity = identity
        elif identity != self.candidate_identity:
            raise ParityError("unsigned candidate identity changed during parity")

    def package_executable(self, name: str) -> str:
        """Select an admitted signed executable or the development build."""

        if getattr(self, "finalized_selection", None) is not None:
            if self.finalized is None:
                raise ParityError("finalized package was not admitted")
            return self.finalized["executables"][name]
        if getattr(self, "candidate_selection", None) is not None:
            if self.candidate is None:
                raise ParityError("unsigned candidate was not admitted")
            return self.candidate["executables"][name]
        return str(self.repository / ".build" / "debug" / name)

    def provider_executable(self, name: str, fallback: str) -> str:
        """Keep the qualified external provider separate from the package adapter."""

        return getattr(self, "provider_paths", {}).get(name) or os.environ.get(name) or fallback

    def devcontainers_command(self) -> list[str]:
        """Use the signed installation-owned Node and pinned CLI in release mode."""

        if (getattr(self, "finalized_selection", None) is not None or
                getattr(self, "candidate_selection", None) is not None) and self.lane != "docker":
            return [self.package_executable("devcontainer")]
        return [self.node_package_runner, "--yes", f"@devcontainers/cli@{self.cli_version}"]

    def lifecycle_backend_arguments(self) -> list[str]:
        """Select the explicit Docker backend only when the CLI owns backend selection."""

        if self.lane != "docker" and (self.finalized_selection is not None
                                      or getattr(self, "candidate_selection", None) is not None):
            return []
        return ["--docker-path", self.devcontainer_docker]

    def configure_runtime_path(self) -> None:
        """Prefer explicitly selected provider binaries throughout the lane."""

        if self.lane != "container-compose":
            return
        container = os.environ.get("DEVCONTAINER_CONTAINER_BIN")
        if container:
            self.environment["CONTAINER_COMPOSE_CONTAINER"] = container
        directories = [
            str(Path(value).parent)
            for value in (
                container,
                os.environ.get("DEVCONTAINER_COMPOSE_BIN"),
            )
            if value
        ]
        directories.extend(self.environment.get("PATH", "").split(os.pathsep))
        self.environment["PATH"] = os.pathsep.join(
            dict.fromkeys(value for value in directories if value)
        )

    def run(self) -> int:
        if self.lane not in LANES:
            raise ParityError(f"unknown lane {self.lane!r}")
        try:
            validate_engine_fixture_routes(self.manifest)
        except ValueError as error:
            raise ParityError(f"engine fixture route preflight failed: {error}") from error
        if not self.node_package_runner and (self.lane == "docker" or (
                self.finalized_selection is None and getattr(self, "candidate_selection", None) is None)):
            raise ParityError("npx is required for the pinned @devcontainers/cli")

        fixtures = implemented_fixtures(self.repository, self.manifest)
        fixtures = [
            fixture
            for fixture in fixtures
            if self.lane in fixture.backends and fixture.runner != "vscode"
        ]
        selected = {
            value.strip()
            for value in os.environ.get(
                "DEVCONTAINER_PARITY_FIXTURES",
                "",
            ).split(",")
            if value.strip()
        }
        if selected:
            available = {fixture.identifier for fixture in fixtures}
            unknown = selected - available
            if unknown:
                raise ParityError(
                    "unknown or unavailable parity fixture(s): "
                    + ", ".join(sorted(unknown))
                )
            fixtures = [
                fixture
                for fixture in fixtures
                if fixture.identifier in selected
            ]
        if getattr(self, "candidate_selection", None) is not None:
            validate_candidate_fixture_set(selected)
        validate_d05_cache_selection(
            getattr(self, "d05_cache_state", "cold"), self.lane, selected,
            self.finalized_selection is not None or getattr(self, "candidate_selection", None) is not None)
        package_admitted = self.finalized_selection is not None or getattr(self, "candidate_selection", None) is not None
        validate_init_io_trace_selection(
            getattr(self, "trace_init_io", False), self.lane, selected, package_admitted)
        validate_attachment_generation_selection(
            getattr(self, "attachment_generations", 2), self.lane, selected,
            getattr(self, "candidate_selection", None) is not None)
        self.environment = init_io_trace_environment(
            getattr(self, "environment", dict(os.environ)), getattr(self, "trace_init_io", False))

        self.admit_finalized()
        self.admit_candidate()
        if not self.docker or (not package_admitted and self.lane != "docker" and not os.access(self.docker, os.X_OK)):
            if self.lane == "docker":
                raise ParityError("Docker oracle CLI is required")
            raise ParityError(
                "project-owned devcontainer-docker adapter is required"
            )
        owned_fixtures = [fixture for fixture in fixtures
                          if ENGINE_FIXTURE_ROUTES.get(fixture.identifier) == "owned_guest"
                          or (self.lane != "docker" and selected == {"E06-network-volume"}
                              and fixture.identifier == "E06-network-volume")]
        native_e04_builder = (self.lane != "docker" and self.finalized_identity is not None
                              and self.finalized_identity.get("runtimeProfile") == "stock"
                              and any(fixture.identifier == "E04-image-build" for fixture in fixtures))
        # Selection and provisioning are distinct: D05/C03 must preserve the
        # pre-start builder image even when no E04 readiness worker is requested.
        native_builder_inputs = (self.lane != "docker" and package_admitted and any(
            fixture.identifier in {"E04-image-build", "C03-compose-resources", "D02-dockerfile-config",
                                   "D03-users-environment", "D05-features"} for fixture in fixtures))
        native_d05_cache_preparation = (
            self.lane != "docker" and getattr(self, "d05_cache_state", "cold") == "warm"
            and selected == {"D05-features"})
        native_c03_provider_preparation = (
            self.lane != "docker" and selected == {"C03-compose-resources"})
        native_guest_preparation = (owned_fixtures or native_e04_builder
                                    or native_d05_cache_preparation or native_c03_provider_preparation)
        if native_guest_preparation:
            from owned_guest_fixture import OwnedGuestFixtureRunner, _retained_root, admit_guest_inputs

            retained = _retained_root(self)
            self._owned_guest_inputs = admit_guest_inputs(
                self.repository, self.lane, retained, builder=native_builder_inputs)
            self._owned_guest_runner = OwnedGuestFixtureRunner(
                self, owned_fixtures, admitted_inputs=self._owned_guest_inputs,
                fixture_selection=tuple(fixture.identifier for fixture in fixtures),
                builder_required=native_e04_builder,
                provider_required=(native_d05_cache_preparation or native_c03_provider_preparation),
                attachment_generations=getattr(self, "attachment_generations", 2))
        if self.output.exists():
            shutil.rmtree(self.output)
        self.output.mkdir(parents=True)
        native_preparation_failed = False
        e04_readiness_failed = False
        if self.lane == "docker":
            self.configure_docker_oracle()
        elif native_guest_preparation:
            try:
                self._owned_guest_runner.prepare_native_provider()
                if native_e04_builder:
                    self._owned_guest_runner.prepare_native_builder()
            except (OSError, ValueError, RuntimeError, ParityError,
                    subprocess.SubprocessError, TimeoutError) as error:
                native_preparation_failed = True
                self.cleanup_differences.append(f"owned guest input preparation failed: {error}")
                self._preserve_engine_on_uncertain_guest_cleanup = True
                self._owned_guest_runner.preparation_error = str(error)
        if self.lane != "docker" and not native_preparation_failed:
            self.start_engine()

        if native_guest_preparation and not native_preparation_failed:
            try:
                self._owned_guest_runner.attach_endpoint()
                if self.lane == "docker":
                    self._owned_guest_runner.prepare()
                elif native_e04_builder:
                    self._owned_guest_runner.prepare_native_builder_readiness()
            except (OSError, ValueError, RuntimeError, ParityError,
                    subprocess.SubprocessError, TimeoutError) as error:
                self.cleanup_differences.append(f"owned guest input preparation failed: {error}")
                self._preserve_engine_on_uncertain_guest_cleanup = True
                self._owned_guest_runner.preparation_error = str(error)
                if native_e04_builder:
                    native_preparation_failed = True

        results: list[dict[str, Any]] = []
        component_terminal_only = (
            len(selected) == 1
            and next(iter(selected)) in {"E13-compose-signals", "E14-compose-terminal-size"}
            and len(fixtures) == 1
            and fixtures[0].identifier == next(iter(selected))
        )
        try:
            if native_preparation_failed:
                results = [{"id": fixture.identifier, "status": "failed", "durationSeconds": 0.0,
                            "observations": {}, "differences": [],
                            "diagnostic": "native guest provisioning failed before Engine startup"}
                           for fixture in fixtures]
            else:
                self.configure_devcontainer_client()
                if self.lane != "docker" and not package_admitted and any(
                    fixture.runner == "feature-test" for fixture in fixtures
                ):
                    self.prepare_candidate_reference_cli()
                if self.lane == "docker" and not component_terminal_only:
                    self.prepare_builder()
                if self.lane == "docker" and any(fixture.identifier == "E04-image-build" for fixture in fixtures):
                    from e04_build_readiness import docker_readiness
                    socket_value = self.environment.get("DOCKER_HOST", "")
                    if not socket_value.startswith("unix://"):
                        raise ParityError("Docker E04 readiness requires the selected Unix Engine endpoint")
                    try:
                        docker_readiness(self.docker, self.repository, self.environment,
                                         Path(socket_value.removeprefix("unix://")),
                                         self.output / "e04-build-readiness.json")
                    except (OSError, ValueError, RuntimeError, ParityError,
                            subprocess.SubprocessError, TimeoutError) as error:
                        e04_readiness_failed = True
                        self.cleanup_differences.append(f"Docker E04 builder readiness failed: {error}")
                self.capture_runtime_state_baseline()
                atomic_json(self.output / "fingerprint.json", self.fingerprint())
                if e04_readiness_failed:
                    results = [{"id": fixture.identifier, "status": "failed", "durationSeconds": 0.0,
                                "observations": {}, "differences": [],
                                "diagnostic": "Docker builder readiness failed before fixture timing"}
                               for fixture in fixtures]
                else:
                    for fixture in fixtures:
                        results.append(self.run_fixture(fixture))
        finally:
            try:
                if getattr(self, "_owned_guest_runner", None) is not None:
                    try:
                        self._owned_guest_runner.cleanup()
                    except (OSError, ValueError, RuntimeError, ParityError,
                            subprocess.SubprocessError, TimeoutError) as error:
                        self.cleanup_differences.append(f"owned guest lane cleanup failed: {error}")
                        self._preserve_engine_on_uncertain_guest_cleanup = True
                self.stop_builder()
                self.check_runtime_state_cleanup()
            finally:
                try:
                    if not getattr(self, "_preserve_engine_on_uncertain_guest_cleanup", False):
                        self.stop_engine()
                finally:
                    self.readmit_finalized()
                    self.readmit_candidate()

        success = (
            all(result["status"] == "passed" for result in results)
            and not self.cleanup_differences
        )
        payload = {
            "schemaVersion": 1,
            "backend": self.lane,
            "status": "passed" if success else "failed",
            "fixtures": results,
            "cleanupDifferences": self.cleanup_differences,
        }
        if getattr(self, "finalized_identity", None) is not None:
            payload["finalizedPackage"] = self.finalized_identity
            payload["providerBinarySHA256"] = self.provider_hashes
            payload["parityHarnessSHA256"] = self.harness_sha256
        if getattr(self, "candidate_identity", None) is not None:
            payload["unsignedCandidate"] = self.candidate_identity
            payload["providerBinarySHA256"] = self.provider_hashes
            payload["parityHarnessSHA256"] = self.harness_sha256
        if getattr(self, "d05_cache_state", "cold") == "warm":
            payload["d05CacheState"] = "warm"
            payload["d05FeatureCacheDiagnostic"] = getattr(
                self, "d05_feature_cache_diagnostic",
                {"status": "not_comparable", "performanceComparisonEligible": False,
                 "reason": "D05 functional fixture did not complete"})
        if getattr(self, "trace_init_io", False):
            payload["operatorInputs"] = {"traceInitIO": True, "timingClassification": "diagnostic-only"}
        if getattr(self, "attachment_generations", 2) == 8:
            payload["operatorInputs"] = {
                **payload.get("operatorInputs", {}),
                "attachmentGenerations": 8,
                "timingClassification": "diagnostic-only",
            }
        atomic_json(self.output / "results.json", payload)
        write_junit(
            self.output / "junit.xml",
            self.lane,
            results,
            self.cleanup_differences,
        )
        return 0 if success else 1

    def start_engine(self) -> None:
        if platform.system() != "Darwin" or platform.machine() != "arm64":
            raise ParityError("Apple lanes require an arm64 Mac")
        engine = Path(self.package_executable("devcontainer-engine"))
        if self.finalized_selection is None and not engine.is_file():
            run_checked(
                ["swift", "build", "--disable-automatic-resolution"],
                cwd=self.repository,
                environment=self.environment,
                timeout_seconds=1800,
            )
        if self.runtime_root.exists():
            shutil.rmtree(self.runtime_root)
        self.runtime_root.mkdir(parents=True)
        self.socket_root = create_socket_root()
        socket_path = self.socket_root / "engine.sock"
        state_path = self.runtime_root / "state.sqlite"
        container = self.provider_executable("DEVCONTAINER_CONTAINER_BIN", shutil.which("container") or "")
        if not container:
            raise ParityError("Apple container CLI is required")
        self.engine_log = (self.output / "engine.log").open("wb")
        self.engine = subprocess.Popen(
            [
                str(engine),
                "--socket",
                str(socket_path),
                "--state",
                str(state_path),
                "--container",
                container,
                "--provider",
                "container-compose" if self.lane == "container-compose" else "stock",
            ],
            cwd=self.repository,
            env=self.environment,
            stdin=subprocess.DEVNULL,
            stdout=self.engine_log,
            stderr=subprocess.STDOUT,
            start_new_session=True,
        )
        self.environment["DOCKER_HOST"] = f"unix://{socket_path}"
        self.environment["DEVCONTAINER_SOCKET"] = str(socket_path)
        self.environment["DEVCONTAINER_STATE"] = str(state_path)
        self.environment["DEVCONTAINER_CONFIG"] = str(
            self.runtime_root / "missing-config.toml"
        )
        self.environment["DEVCONTAINER_BACKEND"] = (
            "container-compose" if self.lane == "container-compose" else "stock"
        )
        deadline = time.monotonic() + 20
        while time.monotonic() < deadline:
            if self.engine.poll() is not None:
                returncode = self.engine.returncode
                self.stop_engine()
                raise ParityError(
                    f"compatibility engine exited with {returncode}"
                )
            if socket_path.exists():
                result = subprocess.run(
                    [self.docker, "version", "--format", "{{.Server.Version}}"],
                    env=self.environment,
                    capture_output=True,
                    check=False,
                    timeout=2,
                )
                if result.returncode == 0:
                    return
            time.sleep(0.1)
        self.stop_engine()
        raise ParityError(f"compatibility engine did not become ready at {socket_path}")

    def stop_engine(self) -> None:
        if self.engine is not None and self.engine.poll() is None:
            os.killpg(self.engine.pid, signal.SIGTERM)
            try:
                self.engine.wait(timeout=10)
            except subprocess.TimeoutExpired:
                os.killpg(self.engine.pid, signal.SIGKILL)
                self.engine.wait(timeout=5)
        if self.engine_log is not None:
            self.engine_log.close()
        if self.socket_root is not None:
            shutil.rmtree(self.socket_root, ignore_errors=True)
            self.socket_root = None

    def configure_devcontainer_client(self) -> None:
        """Route official CLI subprocesses through the selected runtime lane."""

        self.devcontainer_docker = self.docker
        if self.lane == "docker":
            return
        if self.socket_root is None or not self.docker:
            raise ParityError(
                "candidate compatibility wrapper requires a live engine"
            )
        self.environment["DOCKER_BUILDKIT"] = "0"
        wrapper = self.socket_root / "devcontainer-client"
        if self.docker == str(wrapper):
            return
        docker = self.docker
        compose = self.repository / ".build" / "debug" / "devcontainer-compose"
        if not compose.is_file() or not os.access(compose, os.X_OK):
            raise ParityError(
                f"native Compose wrapper is not executable at {compose}"
            )
        wrapper.write_text(
            "#!/bin/sh\n"
            "set -eu\n"
            f"docker={shlex.quote(docker)}\n"
            f"compose={shlex.quote(str(compose))}\n"
            'if [ "${1-}" = "compose" ]; then\n'
            "    shift\n"
            '    exec "$compose" "$@"\n'
            "fi\n"
            'if [ "${1-}" = "buildx" ]; then\n'
            '    printf "%s\\n" "docker: unknown command: docker buildx" >&2\n'
            "    exit 1\n"
            "fi\n"
            'exec "$docker" "$@"\n',
            encoding="utf-8",
        )
        wrapper.chmod(0o700)
        self.devcontainer_docker = str(wrapper)
        self.docker = str(wrapper)
        self.environment["DEVCONTAINER_DOCKER_BIN"] = str(wrapper)

    def prepare_candidate_reference_cli(self) -> None:
        """Install the checksum-pinned upstream CLI beside debug candidates."""

        executable = (self.repository / ".build/debug/devcontainer").resolve()
        destination = (
            executable.parent.parent
            / "share"
            / "devcontainer"
            / "reference-cli"
        )
        if destination.exists():
            shutil.rmtree(destination)
        result = subprocess.run(
            [
                str(self.repository / "Tools/release/fetch-reference-cli.sh"),
                self.cli_version,
                str(self.cli_reference["tarballSHA256"]),
                str(destination),
            ],
            cwd=self.repository,
            env=self.environment,
            capture_output=True,
            text=True,
            check=False,
            timeout=300,
        )
        (self.output / "reference-cli-fetch.log").write_text(
            result.stdout + result.stderr,
            encoding="utf-8",
        )
        script = destination / "devcontainer.js"
        if result.returncode != 0 or not script.is_file():
            raise ParityError("checksum-pinned reference CLI could not be staged")

    def prepare_builder(self) -> None:
        if self.lane != "docker":
            raise ParityError("Buildx is restricted to the Docker oracle lane")
        self.prepare_docker_builder()

    def docker_builder_resource(self, kind: str, name: str) -> dict[str, Any] | None:
        """Inspect one exact Docker builder resource without listing unrelated resources."""

        result = subprocess.run(
            [self.docker, kind, "inspect", name, "--format", "{{json .}}"],
            cwd=self.repository, env=self.environment, capture_output=True,
            text=True, check=False, timeout=30,
        )
        if result.returncode != 0:
            if "no such" in result.stderr.lower() or "not found" in result.stderr.lower():
                return None
            raise ParityError(f"cannot inspect exact Docker builder {kind}: {result.stderr.strip()}")
        try:
            value = json.loads(result.stdout)
        except json.JSONDecodeError as error:
            raise ParityError(f"invalid exact Docker builder {kind} inspection") from error
        if not isinstance(value, dict):
            raise ParityError(f"invalid exact Docker builder {kind} inspection")
        return value

    @staticmethod
    def require_docker_builder_ownership(container: dict[str, Any] | None,
                                         volume: dict[str, Any] | None,
                                         identity: dict[str, str]) -> None:
        """Match one owned builder container to its named local cache volume."""

        if container is not None and (
                container.get("Name") != f"/{identity['containerName']}"
                or not isinstance(container.get("Config"), dict)
                or container["Config"].get("Image") != identity["image"]
                or not isinstance(container.get("Id"), str)
                or ("containerID" in identity and container["Id"] != identity["containerID"])
                or not isinstance(container.get("Mounts"), list)
                or not any(isinstance(mount, dict)
                           and mount.get("Type") == "volume"
                           and mount.get("Name") == identity["volumeName"]
                           and mount.get("Destination") == "/var/lib/buildkit"
                           for mount in container.get("Mounts", []))):
            raise ParityError("Docker builder container ownership changed before cleanup")
        if volume is not None and (
                volume.get("Name") != identity["volumeName"]
                or volume.get("Driver") != "local"
                or not isinstance(volume.get("CreatedAt"), str)
                or not volume["CreatedAt"]
                or ("volumeCreatedAt" in identity
                    and volume["CreatedAt"] != identity["volumeCreatedAt"])):
            raise ParityError("Docker builder volume ownership changed before cleanup")

    def prepare_docker_builder(self) -> None:
        """Create a fresh BuildKit cache owned by this Docker parity campaign."""

        pins = self.manifest["referencePins"]["docker"]
        name = f"devcontainer-parity-docker-{secrets.token_hex(12)}"
        container_name = f"buildx_buildkit_{name}0"
        volume_name = f"{container_name}_state"
        config = Path(self.environment["DOCKER_CONFIG"]) / "buildx" / "instances" / name
        if (config.exists() or config.is_symlink()
                or self.docker_builder_resource("container", container_name) is not None
                or self.docker_builder_resource("volume", volume_name) is not None):
            raise ParityError("fresh Docker builder name already has resources")
        self.builder_name = name
        self.docker_builder_identity = {
            "name": name, "containerName": container_name, "volumeName": volume_name,
            "image": pins["buildKitImage"], "version": pins["buildKitVersion"],
            "cacheScope": "fresh-campaign-docker-container",
        }
        atomic_json(self.output / "buildx-ownership-intent.json", self.docker_builder_identity)
        create = subprocess.run(
            [self.docker, "buildx", "create", "--name", name, "--driver", "docker-container",
             "--driver-opt", f"image={pins['buildKitImage']}",
             "--driver-opt", "restart-policy=no"],
            cwd=self.repository, env=self.environment, capture_output=True,
            text=True, check=False, timeout=120,
        )
        (self.output / "buildx-create.log").write_text(create.stdout + create.stderr, encoding="utf-8")
        if create.returncode != 0 or create.stdout.strip() != name:
            raise ParityError("cannot create exact fresh Docker BuildKit builder")
        self.environment["BUILDX_BUILDER"] = name
        bootstrap = subprocess.run(
            [self.docker, "buildx", "inspect", "--bootstrap", name],
            cwd=self.repository, env=self.environment, capture_output=True,
            text=True, check=False, timeout=300,
        )
        (self.output / "buildx-bootstrap.log").write_text(
            bootstrap.stdout + bootstrap.stderr, encoding="utf-8")
        reported_versions = [line.partition(":")[2].strip()
                             for line in bootstrap.stdout.splitlines()
                             if line.startswith("BuildKit version:")]
        if bootstrap.returncode != 0 or reported_versions != [pins["buildKitVersion"]]:
            raise ParityError("fresh Docker BuildKit builder did not report its pinned version")
        container = self.docker_builder_resource("container", container_name)
        volume = self.docker_builder_resource("volume", volume_name)
        self.require_docker_builder_ownership(container, volume, self.docker_builder_identity)
        if container is None or volume is None:
            raise ParityError("fresh Docker builder container, image or cache volume differs")
        self.builder_container_ids = {container["Id"]}
        self.docker_builder_identity["containerID"] = container["Id"]
        self.docker_builder_identity["volumeCreatedAt"] = volume["CreatedAt"]
        atomic_json(self.output / "buildx-ownership.json", self.docker_builder_identity)

    def stop_builder(self) -> None:
        if self.builder_name is None or not self.docker:
            return
        if getattr(self, "lane", None) == "docker":
            self.stop_docker_builder()
            return
        builder_name = self.builder_name
        result = subprocess.run(
            [self.docker, "buildx", "rm", "--force", self.builder_name],
            cwd=self.repository,
            env=self.environment,
            capture_output=True,
            text=True,
            check=False,
            timeout=120,
        )
        (self.output / "buildx-remove.log").write_text(
            result.stdout + result.stderr,
            encoding="utf-8",
        )
        if result.returncode != 0:
            self.cleanup_differences.append(
                f"buildx rm for {builder_name} exited {result.returncode}: "
                f"{result.stderr.strip()}"
            )

        remaining = set(self.builder_container_ids)
        deadline = time.monotonic() + 15
        while remaining and time.monotonic() < deadline:
            try:
                remaining &= self.docker_container_inventory()
            except ParityError as error:
                self.cleanup_differences.append(str(error))
                break
            if remaining:
                time.sleep(0.2)
        if remaining:
            identifiers = sorted(remaining)
            cleanup = subprocess.run(
                [self.docker, "rm", "-f", *identifiers],
                cwd=self.repository,
                env=self.environment,
                capture_output=True,
                text=True,
                check=False,
                timeout=120,
            )
            diagnostic = (
                "isolated buildx builder leaked container(s): "
                + ", ".join(identifiers)
            )
            if cleanup.returncode != 0:
                diagnostic += (
                    f"; exact cleanup exited {cleanup.returncode}: "
                    f"{cleanup.stderr.strip()}"
                )
            self.cleanup_differences.append(diagnostic)
        self.builder_name = None
        self.builder_container_ids = set()

    def stop_docker_builder(self) -> None:
        """Remove only the nonce-bound builder and its exact cache volume."""

        identity = self.docker_builder_identity
        if identity is None or self.builder_name != identity["name"]:
            self.cleanup_differences.append("Docker builder ownership intent is missing")
            return
        container_name = identity["containerName"]
        volume_name = identity["volumeName"]
        cleanup = {"builder": dict(identity), "status": "uncertain"}
        try:
            container = self.docker_builder_resource("container", container_name)
            volume = self.docker_builder_resource("volume", volume_name)
            self.require_docker_builder_ownership(container, volume, identity)
            config = Path(self.environment["DOCKER_CONFIG"]) / "buildx" / "instances" / identity["name"]
            if config.exists() or config.is_symlink():
                result = subprocess.run(
                    [self.docker, "buildx", "rm", "--force", identity["name"]],
                    cwd=self.repository, env=self.environment, capture_output=True,
                    text=True, check=False, timeout=120,
                )
                (self.output / "buildx-remove.log").write_text(
                    result.stdout + result.stderr, encoding="utf-8")
                if result.returncode != 0:
                    raise ParityError("exact Docker buildx rm failed")
            if container is not None and self.docker_builder_resource("container", container_name) is not None:
                result = subprocess.run(
                    [self.docker, "rm", "-f", container["Id"]],
                    cwd=self.repository, env=self.environment, capture_output=True,
                    text=True, check=False, timeout=120,
                )
                if result.returncode != 0:
                    raise ParityError("exact Docker builder container removal failed")
            current_volume = self.docker_builder_resource("volume", volume_name)
            if volume is not None and current_volume is not None:
                self.require_docker_builder_ownership(None, current_volume, identity)
                result = subprocess.run(
                    [self.docker, "volume", "rm", volume_name],
                    cwd=self.repository, env=self.environment, capture_output=True,
                    text=True, check=False, timeout=120,
                )
                if result.returncode != 0:
                    raise ParityError("exact Docker builder cache volume removal failed")
            if (self.docker_builder_resource("container", container_name) is not None
                    or self.docker_builder_resource("volume", volume_name) is not None
                    or config.exists() or config.is_symlink()):
                raise ParityError("exact Docker builder or cache volume survived cleanup")
        except (OSError, ParityError, subprocess.TimeoutExpired) as error:
            self.cleanup_differences.append(f"Docker builder cleanup is uncertain: {error}")
            cleanup["reason"] = str(error)
            atomic_json(self.output / "buildx-cleanup.json", cleanup)
            return
        cleanup["status"] = "restored"
        cleanup["containerAbsent"] = True
        cleanup["volumeAbsent"] = True
        cleanup["configAbsent"] = True
        atomic_json(self.output / "buildx-cleanup.json", cleanup)
        self.builder_name = None
        self.builder_container_ids = set()
        self.docker_builder_identity = None

    def docker_container_inventory(self) -> set[str]:
        """Return the exact container IDs visible through the selected lane."""

        result = subprocess.run(
            [self.docker, "ps", "-aq"],
            cwd=self.repository,
            env=self.environment,
            capture_output=True,
            text=True,
            check=False,
            timeout=30,
        )
        if result.returncode != 0:
            raise ParityError(
                "cannot inventory parity containers: "
                f"{result.stderr.strip()}"
            )
        return {
            value.strip()
            for value in result.stdout.splitlines()
            if value.strip()
        }

    def check_runtime_state_cleanup(self) -> None:
        """Require Apple lanes to leave no durable project/container ownership."""

        if self.lane == "docker":
            return
        state = self.runtime_root / "state.sqlite"
        if not state.is_file():
            self.cleanup_differences.append(
                f"lane state database is missing: {state}"
            )
            return
        try:
            with closing(
                sqlite3.connect(f"file:{state}?mode=ro", uri=True)
            ) as database:
                projects = {
                    str(row[0])
                    for row in database.execute("SELECT project_key FROM projects")
                }
                containers = {
                    str(row[0])
                    for row in database.execute(
                        "SELECT runtime_id FROM runtime_containers"
                    )
                }
        except sqlite3.Error as error:
            self.cleanup_differences.append(
                f"cannot inspect lane state cleanup: {error}"
            )
            return
        leaked_projects = projects - getattr(self, "baseline_projects", set())
        leaked_containers = containers - getattr(
            self,
            "baseline_runtime_containers",
            set(),
        )
        if leaked_projects or leaked_containers:
            self.cleanup_differences.append(
                "lane state leaked "
                f"{len(leaked_projects)} project claim(s) and "
                f"{len(leaked_containers)} runtime container record(s)"
            )

    def capture_runtime_state_baseline(self) -> None:
        """Exclude runtime records that predate this isolated parity run."""

        if self.lane == "docker":
            return
        state = self.runtime_root / "state.sqlite"
        try:
            with closing(
                sqlite3.connect(f"file:{state}?mode=ro", uri=True)
            ) as database:
                self.baseline_projects = {
                    str(row[0])
                    for row in database.execute("SELECT project_key FROM projects")
                }
                self.baseline_runtime_containers = {
                    str(row[0])
                    for row in database.execute(
                        "SELECT runtime_id FROM runtime_containers"
                    )
                }
        except sqlite3.Error as error:
            raise ParityError(f"cannot capture lane state baseline: {error}") from error

    def require_docker_oracle(self) -> None:
        result = run_checked(
            [self.docker, "info", "--format", "{{json .}}"],
            environment=self.environment,
        )
        try:
            info = json.loads(result.stdout)
        except json.JSONDecodeError as error:
            raise ParityError("Docker oracle returned invalid info JSON") from error
        operating_system = str(info.get("OperatingSystem", "")).lower()
        if "apple container" in operating_system or "devcontainer" in operating_system:
            raise ParityError("docker oracle lane points at the Apple compatibility service")

    def configure_docker_oracle(self) -> None:
        """Resolve the selected context to one explicit, non-ambient endpoint."""

        endpoint = os.environ.get(
            "DEVCONTAINER_DOCKER_ORACLE_HOST",
            os.environ.get("DOCKER_HOST", ""),
        )
        explicit_endpoint = bool(endpoint)
        if not endpoint:
            context = run_checked(
                [
                    self.docker,
                    "context",
                    "inspect",
                    "--format",
                    "{{.Endpoints.docker.Host}}",
                ],
                environment=self.environment,
            )
            endpoint = context.stdout.strip()
        if not endpoint:
            raise ParityError("Docker oracle context has no endpoint")
        self.environment["DOCKER_HOST"] = endpoint
        if explicit_endpoint:
            self.environment.pop("DOCKER_CONTEXT", None)
        elif self.environment.get("DOCKER_CONTEXT"):
            self.environment.setdefault(
                "DOCKER_CONFIG",
                str(Path(self.environment["HOME"]) / ".docker"),
            )
        self.require_docker_oracle()

    def fingerprint(self) -> dict[str, Any]:
        commands: dict[str, Sequence[str]] = {
            "devcontainers": [*self.devcontainers_command(), "--version"],
        }
        if self.lane == "docker":
            commands["docker"] = [
                self.docker,
                "version",
                "--format",
                "{{json .}}",
            ]
        else:
            commands["compatibilityAdapter"] = [
                self.docker,
                "info",
            ]
            commands["compatibilityAdapterVersion"] = [
                self.docker,
                "--version",
            ]
        if self.lane != "docker":
            container = self.provider_executable("DEVCONTAINER_CONTAINER_BIN", "container")
            commands["container"] = [
                container,
                "system",
                "version",
                "--format",
                "json",
            ]
        if self.lane != "docker":
            commands["containerCompose"] = [
                self.provider_executable("DEVCONTAINER_COMPOSE_BIN", "container-compose"),
                "version",
                "--format",
                "json",
            ]
        fingerprints: dict[str, Any] = {
            "backend": self.lane,
            "machine": platform.machine(),
            "platform": platform.platform(),
            "devcontainersReference": self.cli_reference,
            "commands": {},
        }
        if getattr(self, "finalized_identity", None) is not None:
            fingerprints["finalizedPackage"] = self.finalized_identity
            fingerprints["providerBinarySHA256"] = self.provider_hashes
            fingerprints["parityHarnessSHA256"] = self.harness_sha256
        if getattr(self, "candidate_identity", None) is not None:
            fingerprints["unsignedCandidate"] = self.candidate_identity
            fingerprints["providerBinarySHA256"] = self.provider_hashes
            fingerprints["parityHarnessSHA256"] = self.harness_sha256
        if self.lane == "docker" and getattr(self, "docker_builder_identity", None) is not None:
            fingerprints["dockerBuildKit"] = dict(self.docker_builder_identity)
        for name, command in commands.items():
            result = subprocess.run(
                command,
                cwd=self.repository,
                env=self.environment,
                capture_output=True,
                text=True,
                check=False,
                timeout=30,
            )
            fingerprints["commands"][name] = {
                "argv": list(command),
                "exitCode": result.returncode,
                "stdout": result.stdout.strip(),
                "stderr": result.stderr.strip(),
            }
            if result.returncode != 0:
                raise ParityError(f"{name} fingerprint command failed")
        if self.lane == "apple-stock":
            container_output = fingerprints["commands"]["container"]["stdout"]
            try:
                versions = json.loads(container_output)
                versions = versions if isinstance(versions, list) else [versions]
                distribution = next(
                    (
                        value.get("distribution")
                        for value in versions
                        if isinstance(value, dict) and value.get("distribution")
                    ),
                    "apple",
                )
            except json.JSONDecodeError as error:
                raise ParityError("container version returned invalid JSON") from error
            fingerprints["containerDistribution"] = distribution
            if (
                distribution != "apple"
                and (self.finalized_selection is not None or getattr(self, "candidate_selection", None) is not None
                     or os.environ.get("DEVCONTAINER_ALLOW_CUSTOM_STOCK") != "1")
            ):
                raise ParityError(
                    "apple-stock lane requires Apple's stock distribution; "
                    f"found {distribution!r}"
                )
        return fingerprints

    def run_fixture(self, fixture: Any) -> dict[str, Any]:
        raw = self.output / "raw" / fixture.identifier
        raw.mkdir(parents=True)
        if fixture.runner == "engine":
            return self.run_engine_fixture(fixture, raw)
        if fixture.runner == "feature-test":
            return self.run_feature_test_fixture(fixture, raw)
        workspace_root, workspace = self.create_fixture_workspace(fixture)
        runtime_fixture = replace(fixture, directory=workspace)
        d05_cache_warmup = None
        d05_cache_warmup_error = None
        d05_cache_evidence = self.output / "d05-feature-cache"
        warm_d05 = (getattr(self, "d05_cache_state", "cold") == "warm"
                    and fixture.identifier == "D05-features")
        if warm_d05:
            identity = getattr(self, "finalized_identity", None) or getattr(self, "candidate_identity", None)
            if identity is None:
                raise ParityError("D05 warm-cache mode requires an admitted native package")
            try:
                d05_cache_warmup = prepare_d05_feature_cache(
                    lane=self.lane, fixture_id=fixture.identifier, workspace=workspace,
                    backend_arguments=self.lifecycle_backend_arguments(),
                    candidate_identity=identity, evidence_dir=d05_cache_evidence,
                    invoke=lambda argv, timeout: self.devcontainer(list(argv), timeout=timeout))
            except Exception as error:
                d05_cache_warmup_error = type(error).__name__
        functional_started_monotonic_ns = time.monotonic_ns() if warm_d05 else None
        started = time.monotonic()
        cache_verification_seconds = 0.0
        up_stdout: str | bytes = ""
        up_stderr: str | bytes = ""
        status = "failed"
        observations: dict[str, str] = {}
        differences: list[str] = []
        diagnostic = ""
        try:
            up = self.devcontainer(
                [
                    "up",
                    "--workspace-folder",
                    str(runtime_fixture.directory),
                    *self.lifecycle_backend_arguments(),
                    "--remove-existing-container",
                    "--log-level",
                    "info",
                    "--log-format",
                    "json",
                ],
                timeout=1800,
            )
            up_stdout, up_stderr = up.stdout, up.stderr
            (raw / "up.stdout").write_text(up.stdout, encoding="utf-8")
            (raw / "up.stderr").write_text(up.stderr, encoding="utf-8")
            if up.returncode != 0:
                raise ParityError(f"devcontainer up exited {up.returncode}")
            remote_workspace = self.remote_workspace_from_up(up.stdout)
            probe = self.devcontainer(
                [
                    "exec",
                    "--workspace-folder",
                    str(runtime_fixture.directory),
                    "--",
                    "/bin/sh",
                    "-c",
                    'cd "$1" && exec /bin/sh ./probe.sh',
                    "probe",
                    remote_workspace,
                ],
                timeout=120,
            )
            (raw / "probe.stdout").write_text(probe.stdout, encoding="utf-8")
            (raw / "probe.stderr").write_text(probe.stderr, encoding="utf-8")
            if probe.returncode != 0:
                raise ParityError(f"devcontainer exec exited {probe.returncode}")
            observations = parse_observations(probe.stdout)
            observations.update(
                self.additional_fixture_observations(
                    runtime_fixture,
                    raw,
                    up,
                )
            )
            differences = assert_contract(runtime_fixture, observations)
            if differences:
                raise ParityError("; ".join(differences))
            status = "passed"
        except (OSError, ParityError, subprocess.TimeoutExpired) as error:
            diagnostic = str(error)
            if warm_d05 and isinstance(error, subprocess.TimeoutExpired):
                up_stdout = error.stdout or ""
                up_stderr = error.stderr or ""
        finally:
            cleanup = self.cleanup_fixture(runtime_fixture)
            if warm_d05:
                verify_started = time.monotonic()
                if d05_cache_warmup_error is not None:
                    self.d05_feature_cache_diagnostic = {
                        "status": "not_comparable", "performanceComparisonEligible": False,
                        "reason": f"cache warmup failed: {d05_cache_warmup_error}",
                    }
                else:
                    try:
                        identity = getattr(self, "finalized_identity", None) or getattr(self, "candidate_identity", None)
                        verification = verify_d05_feature_cache(
                            lane=self.lane, fixture_id=fixture.identifier, workspace=workspace,
                            candidate_identity=identity, warmup_receipt=d05_cache_warmup,
                            functional_started_monotonic_ns=functional_started_monotonic_ns,
                            up_stdout=up_stdout, up_stderr=up_stderr,
                            evidence_dir=d05_cache_evidence)
                        self.d05_feature_cache_diagnostic = {
                            "status": verification["status"],
                            "performanceComparisonEligible": verification["performanceComparisonEligible"],
                            "reason": verification["reason"],
                            "warmupReceiptSHA256": verification["warmupReceiptSHA256"],
                            "cacheVerificationSHA256": hashlib.sha256(
                                (d05_cache_evidence / "cache-verification.json").read_bytes()).hexdigest(),
                        }
                    except Exception as error:
                        self.d05_feature_cache_diagnostic = {
                            "status": "not_comparable", "performanceComparisonEligible": False,
                            "reason": f"cache verification failed: {type(error).__name__}",
                        }
                cache_verification_seconds = time.monotonic() - verify_started
            workspace_cleanup = self.cleanup_fixture_workspace(workspace_root)
            if workspace_cleanup:
                cleanup = f"{cleanup}{workspace_cleanup}"
            (raw / "cleanup.log").write_text(cleanup, encoding="utf-8")
            if cleanup.startswith("ERROR:") or workspace_cleanup.startswith("ERROR:"):
                status = "failed"
                diagnostic = f"{diagnostic}; {cleanup}".strip("; ")
        return {
            "id": fixture.identifier,
            "status": status,
            "durationSeconds": round(time.monotonic() - started - cache_verification_seconds, 3),
            "observations": observations,
            "differences": differences,
            "diagnostic": diagnostic,
        }

    def run_feature_test_fixture(
        self,
        fixture: Any,
        raw: Path,
    ) -> dict[str, Any]:
        """Run the upstream Feature author test through the selected product."""

        workspace_root, workspace = self.create_fixture_workspace(fixture)
        started = time.monotonic()
        status = "failed"
        observations: dict[str, str] = {}
        differences: list[str] = []
        diagnostic = ""
        cleanup = ""
        command_temporary_root: Path | None = None
        baseline_container_ids: set[str] | None = None
        try:
            build_root = self.repository / ".build"
            build_root.mkdir(parents=True, exist_ok=True)
            command_temporary_root = Path(
                tempfile.mkdtemp(
                    prefix=f"feature-test-{self.lane}-",
                    dir=build_root,
                )
            )
            command_environment = dict(self.environment)
            command_environment["TMPDIR"] = str(command_temporary_root)
            baseline_container_ids = set(self.feature_test_container_ids())
            arguments = [
                "features",
                "test",
                "--project-folder",
                str(workspace),
                "--features",
                "hello",
                "--skip-scenarios",
                "--skip-duplicated",
                "--base-image",
                (
                    "ubuntu:24.04@sha256:"
                    "4fbb8e6a8395de5a7550b33509421a2bafbc0aab6c06ba2cef9ebffbc7092d90"
                ),
                "--remote-user",
                "root",
                "--quiet",
            ]
            if self.lane == "docker":
                command = [
                    self.node_package_runner,
                    "--yes",
                    f"@devcontainers/cli@{self.cli_version}",
                    *arguments,
                ]
            else:
                command = [
                    str(self.repository / ".build/debug/devcontainer"),
                    *arguments,
                ]
            result = subprocess.run(
                command,
                cwd=self.repository,
                env=command_environment,
                capture_output=True,
                text=True,
                check=False,
                timeout=1800,
            )
            (raw / "test.stdout").write_text(result.stdout, encoding="utf-8")
            (raw / "test.stderr").write_text(result.stderr, encoding="utf-8")
            observations["feature_test"] = (
                "true" if result.returncode == 0 else "false"
            )
            observations["automatic_cleanup"] = (
                "true"
                if self.wait_for_feature_test_cleanup(baseline_container_ids)
                else "false"
            )
            differences = assert_contract(fixture, observations)
            if differences:
                raise ParityError("; ".join(differences))
            status = "passed"
        except (OSError, ParityError, subprocess.TimeoutExpired) as error:
            diagnostic = str(error)
        finally:
            if baseline_container_ids is not None:
                cleanup = self.cleanup_feature_test_containers(
                    baseline_container_ids
                )
            if command_temporary_root is not None:
                shutil.rmtree(command_temporary_root, ignore_errors=True)
            workspace_cleanup = self.cleanup_fixture_workspace(workspace_root)
            cleanup += workspace_cleanup
            (raw / "cleanup.log").write_text(cleanup, encoding="utf-8")
            if "ERROR:" in cleanup:
                status = "failed"
                diagnostic = f"{diagnostic}; {cleanup}".strip("; ")
        return {
            "id": fixture.identifier,
            "status": status,
            "durationSeconds": round(time.monotonic() - started, 3),
            "observations": observations,
            "differences": differences,
            "diagnostic": diagnostic,
        }

    def feature_test_container_ids(
        self,
        excluding: set[str] | None = None,
    ) -> list[str]:
        """Return Feature-test containers without accepting free-form filters."""

        result = subprocess.run(
            [
                self.docker,
                "ps",
                "-aq",
                "--filter",
                "label=devcontainer.is_test_run=true",
            ],
            cwd=self.repository,
            env=self.environment,
            capture_output=True,
            text=True,
            check=False,
            timeout=30,
        )
        if result.returncode != 0:
            raise ParityError("could not inspect Feature-test cleanup state")
        ignored = excluding or set()
        return [
            value
            for value in (
                line.strip() for line in result.stdout.splitlines()
            )
            if value and value not in ignored
        ]

    def wait_for_feature_test_cleanup(
        self,
        baseline_container_ids: set[str] | None = None,
    ) -> bool:
        """Allow asynchronous runtime removal to reach its terminal state."""

        deadline = time.monotonic() + 10
        while time.monotonic() < deadline:
            if not self.feature_test_container_ids(baseline_container_ids):
                return True
            time.sleep(0.1)
        return not self.feature_test_container_ids(baseline_container_ids)

    def cleanup_feature_test_containers(
        self,
        baseline_container_ids: set[str] | None = None,
    ) -> str:
        """Remove only Feature-test containers created by this fixture."""

        try:
            identifiers = self.feature_test_container_ids(baseline_container_ids)
        except (OSError, ParityError, subprocess.TimeoutExpired) as error:
            return f"ERROR: {error}\n"
        output = ""
        for identifier in identifiers:
            result = subprocess.run(
                [self.docker, "rm", "-f", identifier],
                cwd=self.repository,
                env=self.environment,
                capture_output=True,
                text=True,
                check=False,
                timeout=30,
            )
            output += result.stdout + result.stderr
            removal_in_progress = "removal of container" in result.stderr and (
                "already in progress" in result.stderr
            )
            if result.returncode != 0 and not removal_in_progress:
                return f"{output}ERROR: could not remove Feature-test container\n"
        if not self.wait_for_feature_test_cleanup(baseline_container_ids):
            return f"{output}ERROR: Feature-test container cleanup timed out\n"
        return output

    def fixture_workspace_parent(self) -> Path:
        """Return the Docker-visible parent for copied fixture workspaces."""

        return self.repository / ".build" / "parity-workspaces"

    def create_fixture_workspace(self, fixture: Any) -> tuple[Path, Path]:
        """Copy one fixture under the repository so Docker can bind mount it."""

        parent = self.fixture_workspace_parent()
        parent.mkdir(mode=0o700, parents=True, exist_ok=True)
        root = Path(tempfile.mkdtemp(prefix=f"{fixture.identifier}-", dir=parent))
        marker = root / FIXTURE_WORKSPACE_MARKER
        marker.write_text(FIXTURE_WORKSPACE_MARKER_CONTENT, encoding="utf-8")
        workspace = root / fixture.identifier
        try:
            shutil.copytree(fixture.directory, workspace)
        except OSError:
            self.cleanup_fixture_workspace(root)
            raise
        return root, workspace

    def cleanup_fixture_workspace(self, root: Path) -> str:
        """Remove only a marker-owned copied fixture workspace after cleanup."""

        parent = self.fixture_workspace_parent()
        marker = root / FIXTURE_WORKSPACE_MARKER
        try:
            if root.is_symlink() or not root.is_dir():
                return f"ERROR: unsafe fixture workspace root: {root}"
            if root.parent.resolve() != parent.resolve():
                return f"ERROR: fixture workspace escaped its parent: {root}"
            if marker.is_symlink() or not marker.is_file():
                return f"ERROR: fixture workspace marker is unsafe: {marker}"
            if marker.read_text(encoding="utf-8") != FIXTURE_WORKSPACE_MARKER_CONTENT:
                return f"ERROR: fixture workspace marker did not match: {marker}"
            shutil.rmtree(root)
            try:
                parent.rmdir()
            except OSError:
                pass
        except OSError as error:
            return f"ERROR: fixture workspace cleanup failed: {error}"
        return ""

    def additional_fixture_observations(
        self,
        fixture: Any,
        raw: Path,
        up: subprocess.CompletedProcess[str],
    ) -> dict[str, str]:
        """Exercise semantics that cannot be observed from inside the container."""

        if fixture.identifier == "D05-features":
            return self.validate_feature_lock(fixture, raw)
        if fixture.identifier == "D06-ports":
            return self.validate_ports(raw)
        if fixture.identifier == "D07-reuse-cleanup":
            return self.validate_reuse_cleanup(fixture, raw, up)
        if fixture.identifier == "C04-compose-lifecycle":
            return self.validate_compose_lifecycle(fixture, raw, up)
        return {}

    def validate_feature_lock(self, fixture: Any, raw: Path) -> dict[str, str]:
        lockfile = fixture.directory / ".devcontainer" / "devcontainer-lock.json"
        frozen_rejected = False
        if lockfile.is_file():
            missing = lockfile.with_suffix(".json.parity-missing")
            lockfile.replace(missing)
            try:
                frozen = self.devcontainer(
                    [
                        "up",
                        "--workspace-folder",
                        str(fixture.directory),
                        *self.lifecycle_backend_arguments(),
                        "--remove-existing-container",
                        "--frozen-lockfile",
                        "--log-level",
                        "info",
                        "--log-format",
                        "json",
                    ],
                    timeout=1800,
                )
                (raw / "frozen.stdout").write_text(
                    frozen.stdout,
                    encoding="utf-8",
                )
                (raw / "frozen.stderr").write_text(
                    frozen.stderr,
                    encoding="utf-8",
                )
                frozen_rejected = frozen.returncode != 0
            finally:
                missing.replace(lockfile)
        return {"frozen_lock": "true" if frozen_rejected else "false"}

    def validate_ports(self, raw: Path) -> dict[str, str]:
        body = ""
        attempts: list[str] = []
        for attempt in range(1, 51):
            try:
                with urllib.request.urlopen(
                    "http://127.0.0.1:49277/",
                    timeout=2,
                ) as response:
                    body = response.read().decode(errors="replace").strip()
                attempts.append(
                    f"attempt {attempt}: HTTP success; body={body!r}"
                )
                break
            except (OSError, urllib.error.URLError) as error:
                attempts.append(
                    f"attempt {attempt}: {type(error).__name__}: {error}"
                )
                time.sleep(0.1)
        (raw / "host-connectivity.log").write_text(
            "\n".join(attempts) + "\n",
            encoding="utf-8",
        )

        collision_name = f"dcparity-port-collision-{os.getpid()}"
        collision = subprocess.run(
            [
                self.docker,
                "run",
                "--name",
                collision_name,
                "--label",
                "devcontainer.parity=D06-collision",
                "--publish",
                "127.0.0.1:49277:8123",
                "--detach",
                "alpine:3.22",
                "sleep",
                "30",
            ],
            cwd=self.repository,
            env=self.environment,
            capture_output=True,
            text=True,
            check=False,
            timeout=120,
        )
        (raw / "collision.stdout").write_text(
            collision.stdout,
            encoding="utf-8",
        )
        (raw / "collision.stderr").write_text(
            collision.stderr,
            encoding="utf-8",
        )
        subprocess.run(
            [self.docker, "rm", "--force", collision_name],
            cwd=self.repository,
            env=self.environment,
            capture_output=True,
            check=False,
            timeout=60,
        )
        return {
            "collision_rejected": "true" if collision.returncode != 0 else "false",
            "host_connectivity": "true" if body == "devcontainer-port" else "false",
        }

    def validate_reuse_cleanup(
        self,
        fixture: Any,
        raw: Path,
        up: subprocess.CompletedProcess[str],
    ) -> dict[str, str]:
        first = self.container_id_from_up(up.stdout)
        reused = self.devcontainer(
            [
                "up",
                "--workspace-folder",
                str(fixture.directory),
                *self.lifecycle_backend_arguments(),
                "--log-level",
                "info",
                "--log-format",
                "json",
            ],
            timeout=1800,
        )
        (raw / "reuse.stdout").write_text(reused.stdout, encoding="utf-8")
        (raw / "reuse.stderr").write_text(reused.stderr, encoding="utf-8")
        second = self.container_id_from_up(reused.stdout) if reused.returncode == 0 else ""
        reused_counters = subprocess.run(
            [
                self.docker,
                "exec",
                second or first,
                "sh",
                "-c",
                "printf '%s|%s' \"$(cat /cache/create-count)\" \"$(cat /cache/start-count)\"",
            ],
            cwd=self.repository,
            env=self.environment,
            capture_output=True,
            text=True,
            check=False,
            timeout=60,
        )
        hooks_idempotent = (
            reused_counters.returncode == 0
            and reused_counters.stdout.strip() == "1|1"
        )
        rebuild = self.devcontainer(
            [
                "up",
                "--workspace-folder",
                str(fixture.directory),
                *self.lifecycle_backend_arguments(),
                "--remove-existing-container",
                "--log-level",
                "info",
                "--log-format",
                "json",
            ],
            timeout=1800,
        )
        (raw / "rebuild.stdout").write_text(rebuild.stdout, encoding="utf-8")
        (raw / "rebuild.stderr").write_text(rebuild.stderr, encoding="utf-8")
        third = (
            self.container_id_from_up(rebuild.stdout)
            if rebuild.returncode == 0
            else ""
        )
        rebuilt_counters = subprocess.run(
            [
                self.docker,
                "exec",
                third or second or first,
                "sh",
                "-c",
                "printf '%s|%s' \"$(cat /cache/create-count)\" \"$(cat /cache/start-count)\"",
            ],
            cwd=self.repository,
            env=self.environment,
            capture_output=True,
            text=True,
            check=False,
            timeout=60,
        )
        create_count, _, start_count = rebuilt_counters.stdout.strip().partition("|")
        rebuilt = (
            rebuild.returncode == 0
            and bool(second)
            and bool(third)
            and second != third
            and rebuilt_counters.returncode == 0
            and create_count == "2"
            and start_count == "2"
        )
        final = third or second or first
        remove = subprocess.run(
            [self.docker, "rm", "--force", final],
            cwd=self.repository,
            env=self.environment,
            capture_output=True,
            text=True,
            check=False,
            timeout=120,
        )
        volume_remove = subprocess.run(
            [self.docker, "volume", "rm", "--force", "dcparity-d07-reuse"],
            cwd=self.repository,
            env=self.environment,
            capture_output=True,
            text=True,
            check=False,
            timeout=60,
        )
        remaining_container = subprocess.run(
            [self.docker, "inspect", final],
            cwd=self.repository,
            env=self.environment,
            capture_output=True,
            check=False,
            timeout=30,
        )
        remaining_volume = subprocess.run(
            [self.docker, "volume", "inspect", "dcparity-d07-reuse"],
            cwd=self.repository,
            env=self.environment,
            capture_output=True,
            check=False,
            timeout=30,
        )
        cleanup = (
            remove.returncode == 0
            and volume_remove.returncode == 0
            and remaining_container.returncode != 0
            and remaining_volume.returncode != 0
        )
        return {
            "cleanup": "true" if cleanup else "false",
            "create_count": create_count,
            "hooks_idempotent_on_reuse": "true" if hooks_idempotent else "false",
            "rebuilt": "true" if rebuilt else "false",
            "reused": "true" if first and first == second else "false",
            "start_count": start_count,
        }

    def validate_compose_lifecycle(
        self,
        fixture: Any,
        raw: Path,
        up: subprocess.CompletedProcess[str],
    ) -> dict[str, str]:
        first = self.container_id_from_up(up.stdout)
        inspect = subprocess.run(
            [self.docker, "inspect", first],
            cwd=self.repository,
            env=self.environment,
            capture_output=True,
            text=True,
            check=False,
            timeout=30,
        )
        value = json.loads(inspect.stdout)[0] if inspect.returncode == 0 else {}
        first_created = value.get("Created", "")
        labels = value.get("Config", {}).get("Labels", {})
        project = labels.get("com.docker.compose.project", "")
        primary_label = labels.get("com.docker.compose.service") == "app"
        compose = self.compose_command(
            project=project,
            file=fixture.directory / "compose.yaml",
        )
        environment = self.compose_environment()
        restart = subprocess.run(
            [*compose, "restart", "app"],
            cwd=fixture.directory,
            env=environment,
            capture_output=True,
            text=True,
            check=False,
            timeout=180,
        )
        (raw / "compose-restart.log").write_text(
            restart.stdout + restart.stderr,
            encoding="utf-8",
        )
        signal_value = subprocess.run(
            [self.docker, "exec", first, "cat", "/state/signal"],
            cwd=self.repository,
            env=self.environment,
            capture_output=True,
            text=True,
            check=False,
            timeout=60,
        )
        recreate = subprocess.run(
            [*compose, "up", "--detach", "--force-recreate", "app"],
            cwd=fixture.directory,
            env=environment,
            capture_output=True,
            text=True,
            check=False,
            timeout=300,
        )
        (raw / "compose-recreate.log").write_text(
            recreate.stdout + recreate.stderr,
            encoding="utf-8",
        )
        discovery = subprocess.run(
            [
                self.docker,
                "ps",
                "--quiet",
                "--filter",
                f"label=com.docker.compose.project={project}",
                "--filter",
                "label=com.docker.compose.service=app",
            ],
            cwd=self.repository,
            env=self.environment,
            capture_output=True,
            text=True,
            check=False,
            timeout=30,
        )
        discovery_all = subprocess.run(
            [self.docker, "ps", "--all", "--no-trunc"],
            cwd=self.repository,
            env=self.environment,
            capture_output=True,
            text=True,
            check=False,
            timeout=30,
        )
        (raw / "compose-discovery-docker.log").write_text(
            "filtered stdout:\n"
            + discovery.stdout
            + "\nfiltered stderr:\n"
            + discovery.stderr
            + "\nall stdout:\n"
            + discovery_all.stdout
            + "\nall stderr:\n"
            + discovery_all.stderr,
            encoding="utf-8",
        )
        if self.lane != "docker":
            container_inventory = subprocess.run(
                [
                    self.provider_executable("DEVCONTAINER_CONTAINER_BIN", shutil.which("container") or "container"),
                    "list",
                    "--all",
                    "--format",
                    "json",
                ],
                cwd=self.repository,
                env=self.environment,
                capture_output=True,
                text=True,
                check=False,
                timeout=30,
            )
            (raw / "compose-discovery-container.log").write_text(
                container_inventory.stdout + container_inventory.stderr,
                encoding="utf-8",
            )
        second = discovery.stdout.strip()
        second_inspect = subprocess.run(
            [self.docker, "inspect", second],
            cwd=self.repository,
            env=self.environment,
            capture_output=True,
            text=True,
            check=False,
            timeout=30,
        )
        second_value = (
            json.loads(second_inspect.stdout)[0]
            if second_inspect.returncode == 0
            else {}
        )
        second_created = second_value.get("Created", "")
        (raw / "compose-discovery.log").write_text(
            json.dumps(
                {
                    "first": first,
                    "firstCreated": first_created,
                    "second": second,
                    "secondCreated": second_created,
                },
                indent=2,
                sort_keys=True,
            )
            + "\n",
            encoding="utf-8",
        )
        down = subprocess.run(
            [*compose, "down", "--volumes", "--remove-orphans"],
            cwd=fixture.directory,
            env=environment,
            capture_output=True,
            text=True,
            check=False,
            timeout=300,
        )
        (raw / "compose-down.log").write_text(
            down.stdout + down.stderr,
            encoding="utf-8",
        )
        remaining = subprocess.run(
            [
                self.docker,
                "ps",
                "--all",
                "--quiet",
                "--filter",
                f"label=com.docker.compose.project={project}",
            ],
            cwd=self.repository,
            env=self.environment,
            capture_output=True,
            text=True,
            check=False,
            timeout=30,
        )
        return {
            "primary_label": "true" if primary_label else "false",
            "recreated": (
                "true"
                if (
                    recreate.returncode == 0
                    and second
                    and (
                        second != first
                        or (
                            first_created
                            and second_created
                            and first_created != second_created
                        )
                    )
                )
                else "false"
            ),
            "restart_signal": signal_value.stdout.strip(),
            "restarted": "true" if restart.returncode == 0 else "false",
            "shutdown": (
                "true"
                if down.returncode == 0 and not remaining.stdout.strip()
                else "false"
            ),
        }

    def container_id_from_up(self, output: str) -> str:
        try:
            value = json.loads(output)
        except json.JSONDecodeError as error:
            raise ParityError("devcontainer up returned invalid JSON") from error
        identifier = value.get("containerId") if isinstance(value, dict) else None
        if not isinstance(identifier, str) or not identifier:
            raise ParityError("devcontainer up did not return a containerId")
        return identifier

    def remote_workspace_from_up(self, output: str) -> str:
        try:
            value = json.loads(output)
        except json.JSONDecodeError as error:
            raise ParityError("devcontainer up returned invalid JSON") from error
        workspace = value.get("remoteWorkspaceFolder") if isinstance(value, dict) else None
        if not isinstance(workspace, str) or not workspace.startswith("/"):
            raise ParityError(
                "devcontainer up did not return an absolute remoteWorkspaceFolder"
            )
        return workspace

    def compose_environment(self) -> dict[str, str]:
        environment = dict(self.environment)
        if self.lane == "container-compose":
            environment["DEVCONTAINER_BACKEND"] = "container-compose"
            environment["DEVCONTAINER_COMPOSE_PROVIDER"] = "container-compose"
            environment["DEVCONTAINER_COMPOSE_BIN"] = self.provider_executable(
                "DEVCONTAINER_COMPOSE_BIN", shutil.which("container-compose") or "container-compose"
            )
        return environment

    def compose_command(self, project: str, file: Path) -> list[str]:
        if not project:
            raise ParityError("Compose container did not expose a project label")
        if self.lane == "docker":
            command = [self.docker, "compose"]
        else:
            command = [self.package_executable("devcontainer-compose")]
        return [
            *command,
            "--project-name",
            project,
            "--file",
            str(file),
        ]

    def run_engine_fixture(self, fixture: Any, raw: Path) -> dict[str, Any]:
        if ENGINE_FIXTURE_ROUTES.get(fixture.identifier) == "owned_guest":
            guest_runner = getattr(self, "_owned_guest_runner", None)
            if guest_runner is None:
                raise ParityError("owned guest fixture reached execution without admitted lane inputs")
            return guest_runner.run(fixture, raw)
        started = time.monotonic()
        status = "failed"
        observations: dict[str, str] = {}
        differences: list[str] = []
        diagnostic = ""
        try:
            result = subprocess.run(
                [
                    sys.executable,
                    str(self.repository / "Tools" / "parity" / "run_engine_fixture.py"),
                    fixture.identifier,
                ],
                cwd=self.repository,
                env=self.environment,
                capture_output=True,
                text=True,
                check=False,
                timeout=1800,
            )
            (raw / "probe.stdout").write_text(result.stdout, encoding="utf-8")
            (raw / "probe.stderr").write_text(result.stderr, encoding="utf-8")
            if result.returncode != 0:
                raise ParityError(f"engine probe exited {result.returncode}")
            observations = parse_observations(result.stdout)
            differences = assert_contract(fixture, observations)
            if differences:
                raise ParityError("; ".join(differences))
            status = "passed"
        except (OSError, ParityError, subprocess.TimeoutExpired) as error:
            diagnostic = str(error)
        return {
            "id": fixture.identifier,
            "status": status,
            "durationSeconds": round(time.monotonic() - started, 3),
            "observations": observations,
            "differences": differences,
            "diagnostic": diagnostic,
        }

    def devcontainer(
        self,
        arguments: Sequence[str],
        timeout: int,
    ) -> subprocess.CompletedProcess[str]:
        environment = dict(self.environment)
        if self.lane == "container-compose":
            environment["DEVCONTAINER_BACKEND"] = "container-compose"
            environment["DEVCONTAINER_COMPOSE_PROVIDER"] = "container-compose"
            environment["DEVCONTAINER_COMPOSE_BIN"] = self.provider_executable(
                "DEVCONTAINER_COMPOSE_BIN", shutil.which("container-compose") or "container-compose"
            )
        command_arguments = list(arguments)
        if (self.lane != "docker" and command_arguments and self.finalized_selection is None
                and getattr(self, "candidate_selection", None) is None):
            compose_wrapper = (
                self.package_executable("devcontainer-compose")
            )
            separator = (
                command_arguments.index("--")
                if "--" in command_arguments
                else len(command_arguments)
            )
            cli_arguments = command_arguments[:separator]
            payload_arguments = command_arguments[separator:]
            if "--docker-path" not in cli_arguments:
                cli_arguments += ["--docker-path", self.devcontainer_docker]
            if "--docker-compose-path" not in cli_arguments:
                cli_arguments += ["--docker-compose-path", str(compose_wrapper)]
            command_arguments = cli_arguments + payload_arguments
        return subprocess.run(
            [*self.devcontainers_command(), *command_arguments],
            cwd=self.repository,
            env=environment,
            capture_output=True,
            text=True,
            check=False,
            timeout=timeout,
        )

    def cleanup_fixture(self, fixture: Any) -> str:
        cleanup_output = ""
        cleanup_error = ""
        label = f"devcontainer.local_folder={fixture.directory}"
        result = subprocess.run(
            [self.docker, "ps", "-aq", "--filter", f"label={label}"],
            cwd=self.repository,
            env=self.environment,
            capture_output=True,
            text=True,
            check=False,
            timeout=30,
        )
        if result.returncode != 0:
            return f"ERROR: container discovery exited {result.returncode}: {result.stderr}"
        identifiers = [line for line in result.stdout.splitlines() if line]
        compose_config = fixture.directory / "compose.yaml"
        devcontainer_config = fixture.directory / ".devcontainer" / "devcontainer.json"
        is_compose = False
        if devcontainer_config.is_file():
            try:
                is_compose = "dockerComposeFile" in json.loads(
                    devcontainer_config.read_text(encoding="utf-8")
                )
            except json.JSONDecodeError:
                pass
        if is_compose:
            project = fixture.directory.name.lower()
            if identifiers:
                inspect = subprocess.run(
                    [
                        self.docker,
                        "inspect",
                        "--format",
                        '{{ index .Config.Labels "com.docker.compose.project" }}',
                        identifiers[0],
                    ],
                    cwd=self.repository,
                    env=self.environment,
                    capture_output=True,
                    text=True,
                    check=False,
                    timeout=30,
                )
                if inspect.returncode == 0 and inspect.stdout.strip():
                    project = inspect.stdout.strip()
            if self.lane == "docker":
                compose_command = [self.docker, "compose"]
            else:
                compose_command = [self.package_executable("devcontainer-compose")]
            down = subprocess.run(
                [
                    *compose_command,
                    "--project-name",
                    project,
                    "-f",
                    str(compose_config),
                    "down",
                    "--volumes",
                    "--remove-orphans",
                ],
                cwd=fixture.directory,
                env=self.compose_environment(),
                capture_output=True,
                text=True,
                check=False,
                timeout=180,
            )
            if down.returncode == 0:
                cleanup_output += down.stdout + down.stderr
            else:
                cleanup_output += down.stdout + down.stderr
                cleanup_error = (
                    f"compose down exited {down.returncode}: "
                    f"{down.stderr.strip() or down.stdout.strip() or 'no diagnostic output'}"
                )
            rediscovered = subprocess.run(
                [
                    self.docker,
                    "ps",
                    "-aq",
                    "--filter",
                    f"label=com.docker.compose.project={project}",
                ],
                cwd=self.repository,
                env=self.environment,
                capture_output=True,
                text=True,
                check=False,
                timeout=30,
            )
            if rediscovered.returncode == 0:
                identifiers = [
                    line for line in rediscovered.stdout.splitlines() if line
                ]
                if not identifiers and not cleanup_error:
                    return cleanup_output
            else:
                return (
                    "ERROR: compose cleanup discovery exited "
                    f"{rediscovered.returncode}: {rediscovered.stderr}"
                )
        if identifiers:
            remove = subprocess.run(
                [self.docker, "rm", "-f", *identifiers],
                cwd=self.repository,
                env=self.environment,
                capture_output=True,
                text=True,
                check=False,
                timeout=120,
            )
            if remove.returncode != 0:
                return f"ERROR: cleanup exited {remove.returncode}: {remove.stderr}"
            cleanup_output += remove.stdout
        else:
            cleanup_output += "no fixture containers remained\n"
        if cleanup_error:
            return f"ERROR: {cleanup_error}\n{cleanup_output}"
        return cleanup_output


SAFE_ENVIRONMENT_KEYS = frozenset(
    {
        "CONTAINER_APP_ROOT",
        "CONTAINER_COMPOSE_BUILD_INFO",
        "CONTAINER_COMPOSE_CONTAINER",
        "CONTAINER_HOST",
        "CONTAINER_INSTALL_ROOT",
        "CONTAINER_INSTALLATION_ROOT",
        "CONTAINER_LOG_ROOT",
        "CONTAINER_REGISTRY_CONFIG",
        "CONTAINER_RUNTIME_CONFIG",
        "CONTAINER_SERVICE_NAMESPACE",
        "DEVELOPER_DIR",
        "DEVCONTAINER_ALLOW_CUSTOM_STOCK",
        "DEVCONTAINER_API_DEFINITION_SHA256",
        "DEVCONTAINER_API_SERVER_SHA256",
        "DEVCONTAINER_API_SERVICE_PID",
        "DEVCONTAINER_COMPOSE_BIN",
        "DEVCONTAINER_COMPOSE_PROVIDER_SHA256",
        "DEVCONTAINER_CONTAINER_BIN",
        "DEVCONTAINER_DOCKER_BIN",
        "DEVCONTAINER_DOCKER_COMPOSE_BIN",
        "DEVCONTAINER_DOCKER_ORACLE_HOST",
        "DEVCONTAINER_PARITY_RETAINED_ROOT",
        "DEVCONTAINER_PARITY_GUARD",
        "DEVCONTAINER_PARITY_FIXTURES",
        "DEVCONTAINER_TRACE_PROCESS",
        "DEVCONTAINER_TRACE_INIT_IO",
        "DOCKER_CERT_PATH",
        "DOCKER_CONFIG",
        "DOCKER_CONTEXT",
        "DOCKER_DEFAULT_PLATFORM",
        "DOCKER_HOST",
        "DOCKER_TLS_VERIFY",
        "HOME",
        "LANG",
        "LC_ALL",
        "LC_CTYPE",
        "NO_COLOR",
        "PATH",
        # Preserve GitHub's orphan-process cleanup marker on self-hosted runners.
        "RUNNER_TRACKING_ID",
        "SDKROOT",
        "SSL_CERT_DIR",
        "SSL_CERT_FILE",
        "TERM",
        "TMPDIR",
        "TOOLCHAINS",
    }
)


def safe_environment(source: Mapping[str, str]) -> dict[str, str]:
    """Build a fail-closed environment without credentials or shell hooks."""

    return {
        key: value
        for key, value in source.items()
        if key in SAFE_ENVIRONMENT_KEYS
    }


def create_socket_root() -> Path:
    """Create a private root whose candidate engine socket fits Darwin's limit."""

    socket_parent = Path("/tmp").resolve(strict=True)
    root = Path(tempfile.mkdtemp(prefix="dc-sock-", dir=str(socket_parent)))
    if root.resolve(strict=True) != root:
        shutil.rmtree(root)
        raise ParityError("compatibility socket root is not canonical")
    socket_path = root / "engine.sock"
    if len(os.fsencode(socket_path)) >= 104:
        shutil.rmtree(root)
        raise ParityError(
            f"compatibility socket exceeds Darwin's 103-byte limit: {socket_path}"
        )
    return root


def run_checked(
    command: Sequence[str],
    *,
    cwd: Path | None = None,
    environment: dict[str, str],
    timeout_seconds: int = 60,
) -> subprocess.CompletedProcess[str]:
    """Run a bounded command and surface its diagnostic on failure."""

    result = subprocess.run(
        command,
        cwd=cwd,
        env=environment,
        capture_output=True,
        text=True,
        check=False,
        timeout=timeout_seconds,
    )
    if result.returncode != 0:
        raise ParityError(
            f"{' '.join(command)} exited {result.returncode}: {result.stderr.strip()}"
        )
    return result


def write_junit(
    path: Path,
    lane: str,
    results: list[dict[str, Any]],
    cleanup_differences: Sequence[str] = (),
) -> None:
    """Write a portable JUnit report for CI readers."""

    failures = sum(result["status"] != "passed" for result in results)
    failures += bool(cleanup_differences)
    suite = ET.Element(
        "testsuite",
        {
            "name": f"parity-{lane}",
            "tests": str(len(results) + bool(cleanup_differences)),
            "failures": str(failures),
            "time": f"{sum(result['durationSeconds'] for result in results):.3f}",
        },
    )
    for result in results:
        case = ET.SubElement(
            suite,
            "testcase",
            {
                "classname": f"parity.{lane}",
                "name": result["id"],
                "time": f"{result['durationSeconds']:.3f}",
            },
        )
        if result["status"] != "passed":
            failure = ET.SubElement(case, "failure", {"message": result["diagnostic"]})
            failure.text = "\n".join(result["differences"])
    if cleanup_differences:
        case = ET.SubElement(
            suite,
            "testcase",
            {
                "classname": f"parity.{lane}",
                "name": "runtime-cleanup",
                "time": "0.000",
            },
        )
        failure = ET.SubElement(
            case,
            "failure",
            {"message": "runtime resources leaked after parity"},
        )
        failure.text = "\n".join(cleanup_differences)
    ET.ElementTree(suite).write(path, encoding="utf-8", xml_declaration=True)


def install_cancellation_handlers() -> None:
    """Turn workflow cancellation into a catchable failure with cleanup."""

    handled = False

    def cancel(signum: int, _frame: Any) -> None:
        nonlocal handled
        if handled:
            return
        handled = True
        name = signal.Signals(signum).name
        raise ParityError(f"CLI parity interrupted by {name}")

    signal.signal(signal.SIGINT, cancel)
    signal.signal(signal.SIGTERM, cancel)


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("lane", choices=LANES)
    parser.add_argument("evidence", type=Path)
    parser.add_argument("--finalized-directory", type=Path)
    parser.add_argument("--finalization-provenance-sha256")
    parser.add_argument("--finalization-state", type=Path)
    parser.add_argument("--expected-source-commit")
    parser.add_argument("--candidate-invocation",
                        help="prepared unsigned candidate invocation for native diagnostics only")
    parser.add_argument("--repository", type=Path,
                        help="product source checkout used for fixtures and source-bound inputs")
    parser.add_argument("--d05-cache-state", choices=("cold", "warm"), default="cold",
                        help="run only the D05 native diagnostic and optionally prepare a warm feature cache")
    parser.add_argument("--trace-init-io", action="store_true",
                        help="enable payload-free native init I/O counters for an admitted E07-only diagnostic")
    parser.add_argument("--attachment-generations", type=int, choices=(2, 8), default=2,
                        help="run 8 E07 init generations only in a native candidate diagnostic (default: 2)")
    return parser.parse_args()


def main() -> int:
    args = parse_args()
    repository = args.repository.resolve(strict=True) if args.repository else Path(__file__).resolve().parents[2]
    evidence = args.evidence.resolve()
    try:
        install_cancellation_handlers()
        return LaneRunner(args.lane, repository, evidence, finalized_selection(args),
                          candidate_selection(args), args.d05_cache_state, args.trace_init_io,
                          args.attachment_generations).run()
    except (OSError, ParityError, subprocess.TimeoutExpired) as error:
        print(f"error: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
