"""Regression tests for GitHub Actions artifact evidence contracts."""

from __future__ import annotations

import hashlib
import json
import os
import re
import subprocess
import tempfile
import textwrap
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
WORKFLOWS = ROOT / ".github" / "workflows"
STEP_BOUNDARY = re.compile(r"^ {6}- name:", re.MULTILINE)
SMOKE_FIXTURE = ROOT / "Tools" / "ci" / "compose-cli-smoke-fixture.sh"
LIVE_PARITY_LANE = ROOT / "Tools" / "parity" / "run-live-lane.sh"
GITHUB_HOSTED_RUNNER_LABELS = frozenset(
    {
        "macos-26",
        "ubuntu-24.04",
        "ubuntu-latest",
    }
)
RUBY_RUNS_ON_SELECTORS = r"""
require "json"
require "yaml"

selectors = {}
ARGV.each do |path|
  document = YAML.safe_load(
    File.read(path, encoding: "UTF-8"),
    permitted_classes: [],
    permitted_symbols: [],
    aliases: true
  )
  jobs = document.fetch("jobs")
  raise "jobs must be a mapping: #{path}" unless jobs.is_a?(Hash)
  selectors[path] = jobs.filter_map do |name, job|
    next unless job.is_a?(Hash)
    if job.key?("uses")
      {
        "job" => name.to_s,
        "reusable_workflow" => job.fetch("uses")
      }
    elsif job.key?("runs-on")
      {"job" => name.to_s, "selector" => job.fetch("runs-on")}
    end
  end
end
STDOUT.write(JSON.generate(selectors))
"""


def workflow_files(directory: Path = WORKFLOWS) -> list[Path]:
    """Return every supported GitHub Actions workflow file."""
    return sorted((*directory.glob("*.yml"), *directory.glob("*.yaml")))


def workflow_job_block(contents: str, job_name: str) -> str:
    """Return one top-level job's source block without matching nested keys."""
    jobs_start = re.search(r"^jobs:\s*$", contents, re.MULTILINE)
    if jobs_start is None:
        raise ValueError("workflow has no jobs mapping")
    job_pattern = re.compile(r"^  ([A-Za-z0-9_-]+):\s*$", re.MULTILINE)
    matches = list(job_pattern.finditer(contents, jobs_start.end()))
    for index, match in enumerate(matches):
        if match.group(1) == job_name:
            end = matches[index + 1].start() if index + 1 < len(matches) else len(contents)
            return contents[match.start():end]
    raise ValueError(f"workflow has no {job_name!r} job")


def workflow_step_block(job: str, step_name: str) -> str:
    """Return one named workflow step's source block."""
    step_pattern = re.compile(r"^      - name: (.+)$", re.MULTILINE)
    matches = list(step_pattern.finditer(job))
    for index, match in enumerate(matches):
        if match.group(1) == step_name:
            end = matches[index + 1].start() if index + 1 < len(matches) else len(job)
            return job[match.start():end]
    raise ValueError(f"job has no {step_name!r} step")


def workflow_run_script(step: str) -> str:
    """Return a literal block-style shell script from one workflow step."""
    marker = re.search(r"^        run: \|[ \t]*$", step, re.MULTILINE)
    if marker is None:
        raise ValueError("workflow step has no block-style run script")
    lines = step[marker.end():].splitlines()
    body: list[str] = []
    for line in lines:
        if line.strip() and len(line) - len(line.lstrip()) < 10:
            break
        body.append(line[10:] if line.startswith("          ") else line)
    return textwrap.dedent("\n".join(body)).strip() + "\n"


def workflow_runner_labels(
    workflows: list[Path],
) -> list[tuple[Path, str, list[str]]]:
    """Parse workflow job selectors with Ruby's standard YAML implementation."""
    result = subprocess.run(
        [
            "ruby",
            "-e",
            RUBY_RUNS_ON_SELECTORS,
            *(str(path) for path in workflows),
        ],
        check=True,
        capture_output=True,
        text=True,
    )
    document = json.loads(result.stdout)
    parsed: list[tuple[Path, str, list[str]]] = []
    for workflow in workflows:
        for entry in document[str(workflow)]:
            if "reusable_workflow" in entry:
                raise ValueError(
                    f"{workflow.name}:{entry['job']} uses an uninspected "
                    "reusable workflow"
                )
            selector = entry["selector"]
            if isinstance(selector, str):
                labels = [selector]
            elif isinstance(selector, list) and all(
                isinstance(label, str) for label in selector
            ):
                labels = selector
            else:
                raise ValueError(
                    f"{workflow.name}:{entry['job']} has an opaque runs-on selector"
                )
            parsed.append((workflow, entry["job"], labels))
    return parsed


def is_self_hosted_selector(labels: list[str]) -> bool:
    """Require designated routing unless a selector is known to be hosted."""
    if "self-hosted" in labels:
        return True
    if any("${{" in label for label in labels):
        raise ValueError("dynamic runs-on selectors cannot prove hosted isolation")
    return not (
        len(labels) == 1 and labels[0] in GITHUB_HOSTED_RUNNER_LABELS
    )


class WorkflowArtifactTests(unittest.TestCase):
    def test_all_external_actions_are_immutable_sha_pinned(self) -> None:
        uses_pattern = re.compile(r"^\s+uses:\s+([^@\s]+)@([^\s#]+)", re.MULTILINE)
        checked = 0

        for workflow in workflow_files():
            contents = workflow.read_text(encoding="utf-8")
            for action, revision in uses_pattern.findall(contents):
                if action.startswith("./"):
                    continue
                checked += 1
                self.assertRegex(
                    revision,
                    r"^[0-9a-f]{40}$",
                    f"{workflow.name}: {action} is not immutable-SHA pinned",
                )

        self.assertGreater(checked, 20)

    def test_repeated_external_actions_use_one_revision(self) -> None:
        uses_pattern = re.compile(r"^\s+uses:\s+([^@\s]+)@([^\s#]+)", re.MULTILINE)
        revisions: dict[str, set[str]] = {}
        occurrences: dict[str, int] = {}

        for workflow in workflow_files():
            for action, revision in uses_pattern.findall(
                workflow.read_text(encoding="utf-8")
            ):
                if action.startswith("./"):
                    continue
                revisions.setdefault(action, set()).add(revision)
                occurrences[action] = occurrences.get(action, 0) + 1

        repeated = {
            action: values
            for action, values in revisions.items()
            if occurrences[action] > 1
        }
        self.assertTrue(repeated)
        for action, values in repeated.items():
            self.assertEqual(
                len(values),
                1,
                f"{action} uses inconsistent immutable revisions: {sorted(values)}",
            )

    def test_supply_chain_workflows_are_fail_closed(self) -> None:
        dependency_review = (
            WORKFLOWS / "dependency-review.yml"
        ).read_text(encoding="utf-8")
        self.assertIn("fail-on-severity: moderate", dependency_review)
        self.assertIn(
            "fail-on-scopes: runtime, development, unknown",
            dependency_review,
        )
        self.assertIn("license-check: true", dependency_review)
        self.assertNotIn("warn-only: true", dependency_review)

        scorecard = (WORKFLOWS / "scorecard.yml").read_text(encoding="utf-8")
        self.assertIn("publish_results: true", scorecard)
        self.assertIn("security-events: write", scorecard)
        self.assertIn("id-token: write", scorecard)
        self.assertIn("persist-credentials: false", scorecard)
        self.assertIn("results_format: sarif", scorecard)

    def test_hidden_build_evidence_is_explicitly_included(self) -> None:
        required_uploads = (
            ("ci.yml", "test", "Upload test logs"),
            ("ci.yml", "stock-test", "Upload stock test logs"),
            ("parity.yml", "verify", "Upload authenticated local qualification and recomputed comparisons"),
            ("quality.yml", "sanitizer", "Upload sanitizer log"),
            ("sonar.yml", "analyze", "Upload coverage evidence"),
            ("stable-release-gate.yml", "authority", "Upload candidate-bound authority"),
        )
        pinned_uploader = (
            ROOT / "Tools" / "ci" / "upload-artifact-pinned.sh"
        ).read_text(encoding="utf-8")

        for workflow in workflow_files():
            contents = workflow.read_text(encoding="utf-8")
            boundaries = [match.start() for match in STEP_BOUNDARY.finditer(contents)]
            boundaries.append(len(contents))

            for start, end in zip(boundaries, boundaries[1:]):
                block = contents[start:end]
                uses_action = "uses: actions/upload-artifact@" in block
                uses_pinned_uploader = (
                    "uses: ./Tools/ci/upload-artifact-action" in block
                )
                if not uses_action and not uses_pinned_uploader:
                    continue
                if ".build/" not in block:
                    continue

                if uses_action:
                    self.assertIn(
                        "include-hidden-files: true",
                        block,
                        f"{workflow.name} omits hidden .build evidence",
                    )
                else:
                    self.assertIn(
                        "INPUT_INCLUDE-HIDDEN-FILES=true",
                        pinned_uploader,
                        "pinned uploader omits hidden .build evidence",
                    )

        for workflow_name, job_name, step_name in required_uploads:
            contents = (WORKFLOWS / workflow_name).read_text(encoding="utf-8")
            job = workflow_job_block(contents, job_name)
            step = workflow_step_block(job, step_name)
            with self.subTest(workflow=workflow_name, job=job_name):
                self.assertIn(".build/", step)
                if "uses: actions/upload-artifact@" in step:
                    self.assertIn("include-hidden-files: true", step)
                else:
                    self.assertIn(
                        "uses: ./Tools/ci/upload-artifact-action",
                        step,
                    )
                    self.assertIn(
                        "INPUT_INCLUDE-HIDDEN-FILES=true",
                        pinned_uploader,
                    )

        ci = (WORKFLOWS / "ci.yml").read_text(encoding="utf-8")
        stock_job = workflow_job_block(ci, "stock-test")
        stock_upload = workflow_step_block(stock_job, "Upload stock test logs")
        self.assertIn("path: .build/swift-test.log", stock_upload)
        self.assertIn("include-hidden-files: true", stock_upload)

    def test_self_hosted_parity_verifier_avoids_runner_action_downloads(self) -> None:
        contents = (WORKFLOWS / "parity.yml").read_text(encoding="utf-8")
        lane = workflow_job_block(contents, "verify")

        self.assertNotRegex(lane, r"\n        uses:\s+[^./]")
        self.assertIn(
            'git -C "${GITHUB_WORKSPACE}" fetch --no-tags --depth=1 origin',
            lane,
        )
        self.assertIn("uses: ./Tools/ci/upload-artifact-action", lane)

    def test_self_hosted_jobs_require_the_designated_mbp(self) -> None:
        checked = set()

        for workflow, job, labels in workflow_runner_labels(workflow_files()):
            if not is_self_hosted_selector(labels):
                continue
            checked.add((workflow.name, job))
            self.assertIn(
                "devcontainer-designated-mbp",
                labels,
                f"{workflow.name}:{job} can route outside the designated MBP",
            )
            self.assertNotIn("devcontainer-ultuk2m30000", labels)

        self.assertEqual(checked, {
            ("parity.yml", "verify"),
            ("prebuilt-binaries.yml", "package"),
            ("verify-notary-identity.yml", "verify"),
            ("recover-notary-profile.yml", "recover"),
            ("stable-release.yml", "tag"),
        })

    def test_runner_specification_parser_covers_yaml_forms(self) -> None:
        contents = """
jobs:
  scalar:
    runs-on: self-hosted
  flow:
    runs-on: [self-hosted, macOS]
  next-line-flow:
    runs-on:
      [self-hosted, macOS]
  block:
    'runs-on':
      - self-hosted
      - macOS
  quoted:
    "runs-on": [
      self-hosted,
      "macOS,ARM64"
    ]
"""
        with tempfile.TemporaryDirectory() as directory:
            workflow = Path(directory) / "forms.yml"
            workflow.write_text(contents, encoding="utf-8")
            parsed = {
                job: labels
                for _, job, labels in workflow_runner_labels([workflow])
            }
        self.assertEqual(
            parsed,
            {
                "scalar": ["self-hosted"],
                "flow": ["self-hosted", "macOS"],
                "next-line-flow": ["self-hosted", "macOS"],
                "block": ["self-hosted", "macOS"],
                "quoted": ["self-hosted", "macOS,ARM64"],
            },
        )

    def test_runner_comments_cannot_supply_required_labels(self) -> None:
        contents = """
jobs:
  spoofed:
    runs-on: [self-hosted, macOS] # devcontainer-designated-mbp
"""
        with tempfile.TemporaryDirectory() as directory:
            workflow = Path(directory) / "comment.yaml"
            workflow.write_text(contents, encoding="utf-8")
            parsed = workflow_runner_labels([workflow])
        self.assertEqual(parsed[0][2], ["self-hosted", "macOS"])

    def test_reusable_workflow_jobs_fail_closed(self) -> None:
        contents = """
jobs:
  delegated:
    uses: owner/repository/.github/workflows/build.yml@0123456789abcdef
"""
        with tempfile.TemporaryDirectory() as directory:
            workflow = Path(directory) / "reusable.yml"
            workflow.write_text(contents, encoding="utf-8")
            with self.assertRaisesRegex(
                ValueError,
                "uses an uninspected reusable workflow",
            ):
                workflow_runner_labels([workflow])

    def test_development_contract_declares_the_required_ruby(self) -> None:
        guide = (ROOT / "docs/GETTING-STARTED.md").read_text(encoding="utf-8")
        build = (ROOT / "BUILD.md").read_text(encoding="utf-8")
        bootstrap = (ROOT / "Tools" / "ci" / "bootstrap.sh").read_text(
            encoding="utf-8"
        )

        self.assertIn("standard JSON and Psych YAML libraries", guide)
        self.assertIn("Ruby 2.7 or newer with JSON and Psych", build)
        self.assertIn("standard JSON and\nPsych YAML libraries", build)
        self.assertIn('minimum_ruby_version="2.7"', bootstrap)
        self.assertIn("RUBY_VERSION", bootstrap)
        self.assertIn('require "json"', bootstrap)
        self.assertIn("JSON.parse(JSON.generate", bootstrap)
        self.assertIn('require "yaml"', bootstrap)
        self.assertIn("YAML.safe_load", bootstrap)

    def test_dynamic_runner_selection_fails_closed(self) -> None:
        with self.assertRaisesRegex(ValueError, "cannot prove hosted isolation"):
            is_self_hosted_selector(["${{ matrix.runner }}"])

    def test_only_known_github_hosted_selectors_skip_designated_routing(
        self,
    ) -> None:
        for label in GITHUB_HOSTED_RUNNER_LABELS:
            self.assertFalse(is_self_hosted_selector([label]), label)

        for labels in (
            ["devcontainer-release"],
            ["macOS", "ARM64"],
            ["future-github-hosted-label"],
        ):
            self.assertTrue(is_self_hosted_selector(labels), labels)

    def test_release_docs_require_the_designated_mbp(self) -> None:
        contents = (ROOT / "RELEASE.md").read_text(encoding="utf-8")
        self.assertIn(
            "runs-on: [self-hosted, macOS, ARM64, devcontainer-release, "
            "devcontainer-designated-mbp]",
            contents,
        )
        self.assertIn(
            "both the `devcontainer-release` and "
            "`devcontainer-designated-mbp` labels",
            contents,
        )

    def test_workflow_discovery_includes_both_yaml_suffixes(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            for name in ("one.yml", "two.yaml", "ignored.txt"):
                (root / name).touch()
            self.assertEqual(
                [path.name for path in workflow_files(root)],
                ["one.yml", "two.yaml"],
            )

    def test_pinned_uploader_verifies_the_action_archive(self) -> None:
        contents = (
            ROOT / "Tools" / "ci" / "upload-artifact-pinned.sh"
        ).read_text(encoding="utf-8")

        self.assertIn(
            "action_revision=043fb46d1a93c77aae656e7c1c64a875d1fc6a0a",
            contents,
        )
        self.assertIn(
            "archive_sha256="
            "d14fb1cada435a236a66b448fbb370cd126564c2c2d6cb52abd14d20bcbb9748",
            contents,
        )
        self.assertIn('[[ "${actual_sha256}" != "${archive_sha256}" ]]', contents)

        action = (
            ROOT / "Tools" / "ci" / "upload-artifact-action" / "action.yml"
        ).read_text(encoding="utf-8")
        wrapper = (
            ROOT / "Tools" / "ci" / "upload-artifact-action" / "index.js"
        ).read_text(encoding="utf-8")
        self.assertIn("using: node24", action)
        self.assertIn("'upload-artifact-pinned.sh'", wrapper)
        self.assertIn("env: process.env", wrapper)

    def test_hosted_workflows_cancel_superseded_runs(self) -> None:
        workflows = (
            "ci.yml",
            "codeql.yml",
            "dependency-review.yml",
            "docs.yml",
            "homebrew.yml",
            "quality.yml",
            "scorecard.yml",
            "sonar.yml",
        )
        for name in workflows:
            contents = (WORKFLOWS / name).read_text(encoding="utf-8")
            self.assertIn("\nconcurrency:\n", contents, name)
            self.assertIn("  cancel-in-progress: true\n", contents, name)

    def test_sonar_compares_each_analysis_with_the_previous_commit(self) -> None:
        workflow = (WORKFLOWS / "sonar.yml").read_text(encoding="utf-8")
        makefile = (ROOT / "Makefile").read_text(encoding="utf-8")
        quality = (ROOT / "QUALITY.md").read_text(encoding="utf-8")

        self.assertEqual(workflow.count('== ["previous_version"]'), 2)
        self.assertIn(
            "SONAR_PROJECT_VERSION: ${{ env.ANALYSIS_REVISION }}",
            workflow,
        )
        self.assertIn(
            '-Dsonar.projectVersion="$$sonar_project_version"',
            makefile,
        )
        self.assertIn("Previous version new-code definition", quality)
        self.assertIn("previous analyzed\ncommit becomes the baseline", quality)

    def test_hosted_swift_tests_have_process_group_timeouts(self) -> None:
        required_steps = (
            ("ci.yml", "test", "Test and enforce coverage"),
            ("ci.yml", "stock-test", "Test stock-facing SDK and Apple Containerization"),
            ("quality.yml", "sanitizer", "Run sanitizer"),
            ("sonar.yml", "analyze", "Generate and enforce Swift coverage"),
        )
        for workflow_name, job_name, step_name in required_steps:
            contents = (WORKFLOWS / workflow_name).read_text(encoding="utf-8")
            job = workflow_job_block(contents, job_name)
            step = workflow_step_block(job, step_name)
            with self.subTest(workflow=workflow_name, job=job_name):
                self.assertIn('SWIFT_TEST_ATTEMPTS: "1"', step)
                self.assertIn('SWIFT_TEST_TIMEOUT_SECONDS: "300"', step)

        runner = (ROOT / "Tools" / "ci" / "run-swift-test.sh").read_text(encoding="utf-8")
        self.assertIn("start_new_session=True", runner)
        self.assertIn("os.killpg(process.pid, signal.SIGTERM)", runner)
        self.assertIn("os.killpg(process.pid, signal.SIGKILL)", runner)

    def test_hosted_swift_tests_reuse_the_resolved_default_scratch(self) -> None:
        ci = (WORKFLOWS / "ci.yml").read_text(encoding="utf-8")
        quality = (WORKFLOWS / "quality.yml").read_text(encoding="utf-8")
        sonar = (WORKFLOWS / "sonar.yml").read_text(encoding="utf-8")
        makefile = (ROOT / "Makefile").read_text(encoding="utf-8")

        self.assertIn("SWIFT_COVERAGE_SCRATCH_PATH: .build", ci)
        self.assertIn("SWIFT_COVERAGE_SCRATCH_PATH: .build", sonar)
        self.assertIn("SWIFT_ASAN_SCRATCH_PATH: .build", quality)
        self.assertIn("SWIFT_TSAN_SCRATCH_PATH: .build", quality)
        self.assertEqual(ci.count("- name: Resolve exact dependencies"), 1)
        self.assertEqual(quality.count("- name: Resolve exact dependencies"), 1)
        self.assertEqual(sonar.count("- name: Resolve exact dependencies"), 1)
        self.assertIn(
            "SWIFT_COVERAGE_SCRATCH_PATH ?= .build/coverage",
            makefile,
        )
        self.assertIn("SWIFT_ASAN_SCRATCH_PATH ?= .build/asan", makefile)
        self.assertIn("SWIFT_TSAN_SCRATCH_PATH ?= .build/tsan", makefile)
        self.assertNotIn("--scratch-path .build/coverage", makefile)
        self.assertNotIn("--scratch-path .build/asan", makefile)
        self.assertNotIn("--scratch-path .build/tsan", makefile)
        self.assertIn("devcontainer-swift-profile.XXXXXX", makefile)
        self.assertIn(
            'LLVM_PROFILE_FILE="$$TEST_BIN_PATH/codecov/devcontainer-tests-%m-%p.profraw"',
            makefile,
        )
        self.assertEqual(makefile.count("--build-tests"), 4)
        self.assertEqual(
            makefile.count("--product devcontainer-engine"),
            4,
        )
        self.assertEqual(
            makefile.count("DEVCONTAINER_ENGINE_TEST_EXECUTABLE="),
            4,
        )
        self.assertEqual(
            makefile.count("$(SWIFT_TEST_RUNNER_FLAGS)"),
            4,
        )
        self.assertEqual(
            makefile.count("Tools/ci/run-swift-testing-bundle.sh"),
            4,
        )
        self.assertEqual(
            makefile.count("Tools/ci/run-swift-test-shards.sh"),
            1,
        )
        self.assertEqual(
            makefile.count("devcontainerPackageTests.xctest/Contents/MacOS"),
            4,
        )
        self.assertEqual(makefile.count("--enable-code-coverage"), 6)
        self.assertEqual(makefile.count("--sanitize=address"), 3)
        self.assertEqual(makefile.count("--sanitize=thread"), 3)

    def test_swiftpm_tls_mirror_matches_the_profile_locks(self) -> None:
        configuration = ROOT / ".swiftpm" / "configuration"
        enhanced = json.loads((configuration / "mirrors.json").read_text(encoding="utf-8"))
        stock = json.loads((configuration / "stock-mirrors.json").read_text(encoding="utf-8"))
        urls = []
        for filename in ("Package.stock.resolved", "Package.resolved"):
            lock = json.loads((ROOT / filename).read_text(encoding="utf-8"))
            pin = next(pin for pin in lock["pins"] if pin["identity"] == "swift-nio-ssl")
            urls.append(pin["location"])

        self.assertEqual(enhanced, {
            "version": 1,
            "object": [{"original": urls[0], "mirror": urls[1]}],
        })
        self.assertEqual(stock, {"version": 1, "object": []})

    def test_ci_builds_the_exact_stock_facing_sdk_graph(self) -> None:
        ci = (WORKFLOWS / "ci.yml").read_text(encoding="utf-8")
        stock_job = workflow_job_block(ci, "stock-test")

        self.assertIn("DEVCONTAINER_RUNTIME_PROFILE: stock", stock_job)
        self.assertIn(
            "SWIFTPM_MIRROR_CONFIG: ${{ github.workspace }}/.swiftpm/configuration/stock-mirrors.json",
            stock_job,
        )
        self.assertIn("cp Package.stock.resolved Package.resolved", stock_job)
        resolve_step = workflow_step_block(stock_job, "Resolve stock dependencies")
        self.assertIn("swift package resolve", resolve_step)
        self.assertIn("cmp /tmp/devcontainer-stock-Package.resolved Package.resolved", resolve_step)
        test_step = workflow_step_block(stock_job, "Test stock-facing SDK and Apple Containerization")
        self.assertIn('SWIFT_TEST_ATTEMPTS: "1"', test_step)
        self.assertIn('SWIFT_TEST_ACCEPT_SIGNAL_13: "0"', test_step)
        self.assertIn("run: make test", test_step)
        makefile = (ROOT / "Makefile").read_text(encoding="utf-8")
        self.assertIn(
            "export SWIFTPM_MIRROR_CONFIG ?= $(CURDIR)/.swiftpm/configuration/stock-mirrors.json",
            makefile,
        )
        self.assertIn("SWIFT_STRICT_FLAGS ?= -Xswiftc -warnings-as-errors", makefile)
        self.assertIn("test: swift-test", makefile)
        self.assertIn("swift-test: swiftpm-prepare\n", makefile)
        self.assertIn("coverage: swiftpm-prepare-coverage\n", makefile)
        swift_test = makefile[
            makefile.index("swift-test: swiftpm-prepare\n"):
            makefile.index("\ncoverage: swiftpm-prepare-coverage\n")
        ]
        self.assertIn("$(SWIFT_STRICT_FLAGS)", swift_test)
        self.assertIn("Tools/ci/run-swift-test.sh", swift_test)
        self.assertIn("Tools/ci/run-swift-testing-bundle.sh", swift_test)

        resolved = json.loads(
            (ROOT / "Package.stock.resolved").read_text(encoding="utf-8")
        )
        pins = {pin["identity"]: pin for pin in resolved["pins"]}
        self.assertEqual(
            pins["container"]["location"],
            "https://github.com/stephenlclarke/container.git",
        )
        self.assertEqual(pins["container"]["state"],
                         {"revision": "aad0c75555d8ccce45aea01d7e1558eb7dee408e"})
        self.assertEqual(
            pins["containerization"]["location"],
            "https://github.com/apple/containerization.git",
        )
        self.assertEqual(
            pins["containerization"]["state"]["version"],
            "0.45.0",
        )
        self.assertEqual(
            pins["swift-nio-ssl"]["location"],
            "https://github.com/apple/swift-nio-ssl.git",
        )

    def test_ci_requires_all_release_input_and_profile_checks(self) -> None:
        ci = (WORKFLOWS / "ci.yml").read_text(encoding="utf-8")
        job = workflow_job_block(ci, "validate")
        step = workflow_step_block(job, "Require successful validation")
        results = {"TEST_RESULT": "test", "STOCK_RESULT": "stock-test",
                   "INPUT_RESULT": "release-inputs"}
        self.assertIn("if: always()", job)
        needs = re.search(r"^    needs: \[([^\]]+)\]$", job, re.MULTILINE)
        self.assertIsNotNone(needs)
        self.assertEqual({key.strip() for key in needs[1].split(",")}, set(results.values()))
        for variable, dependency in results.items():
            self.assertIn(f"{variable}: ${{{{ needs.{dependency}.result }}}}", step)
        command = re.search(r"^        run: (.+)$", step, re.MULTILINE)
        self.assertIsNotNone(command)
        success = dict.fromkeys(results, "success")
        self.assertEqual(subprocess.run(["/bin/sh", "-c", command[1]], env=success).returncode, 0)
        for variable in results:
            for outcome in ("failure", "cancelled", "skipped"):
                with self.subTest(variable=variable, outcome=outcome):
                    env = {**success, variable: outcome}
                    self.assertNotEqual(subprocess.run(["/bin/sh", "-c", command[1]], env=env).returncode, 0)

    def test_hosted_swift_jobs_pin_xcode_and_bound_reporter_output(self) -> None:
        swift_workflows = (
            "ci.yml",
            "codeql.yml",
            "docs.yml",
            "homebrew.yml",
            "quality.yml",
            "sonar.yml",
            "stable-release-gate.yml",
        )
        developer_dir = (
            "DEVELOPER_DIR: /Applications/Xcode_26.6.app/Contents/Developer"
        )
        for name in swift_workflows:
            contents = (WORKFLOWS / name).read_text(encoding="utf-8")
            self.assertIn(developer_dir, contents, name)

        makefile = (ROOT / "Makefile").read_text(encoding="utf-8")
        self.assertIn(
            "SWIFT_TEST_RUNNER_FLAGS ?= --no-parallel",
            makefile,
        )
        self.assertNotIn("$(SWIFT) test", makefile)

    def test_codeql_traces_first_party_sources_after_dependency_build(self) -> None:
        contents = (WORKFLOWS / "codeql.yml").read_text(encoding="utf-8")
        prime = contents.index("- name: Prime resolved SwiftPM dependencies")
        initialize = contents.index("- name: Initialize CodeQL")
        recompile = contents.index("- name: Build first-party Swift")
        analyze = contents.index("- name: Analyze")

        self.assertIn("timeout-minutes: 90", contents)
        self.assertIn("build-mode: manual", contents)
        self.assertEqual(
            contents.count("swift build --disable-automatic-resolution --arch arm64"),
            2,
        )
        self.assertIn("find Sources -type f -name '*.swift' -exec touch {} +", contents)
        self.assertLess(prime, initialize)
        self.assertLess(initialize, recompile)
        self.assertLess(recompile, analyze)

    def test_codeql_is_required_by_release_authorities_and_fails_closed(self) -> None:
        for name in ("prebuilt-binaries.yml", "stable-release-gate.yml"):
            contents = (WORKFLOWS / name).read_text(encoding="utf-8")
            required = re.search(
                r"(?ms)^[ \t]+required_workflows=\([ \t]*\n(.*?)^[ \t]+\)",
                contents,
            )
            self.assertIsNotNone(required, name)
            entries = re.findall(
                r"(?m)^[ \t]+([a-z0-9-]+\.yml)[ \t]*$", required.group(1)
            )
            self.assertIn("codeql.yml", entries, name)

        codeql = (WORKFLOWS / "codeql.yml").read_text(encoding="utf-8")
        guard = workflow_job_block(codeql, "require-main-push-enabled")
        self.assertIn(
            "if: github.event_name == 'push' && github.ref == 'refs/heads/main'",
            guard,
        )
        step = workflow_step_block(guard, "Fail closed when CodeQL is disabled")
        self.assertIn("CODEQL_ENABLED: ${{ vars.CODEQL_ENABLED }}", step)
        script_match = re.search(
            r"(?m)^        run: \|\n((?:^          .*\n)+)", step
        )
        self.assertIsNotNone(script_match)
        script = textwrap.dedent(script_match.group(1))
        for value, expected in (("false", 1), ("true", 0)):
            with self.subTest(CODEQL_ENABLED=value):
                result = subprocess.run(
                    ["bash", "-euo", "pipefail", "-c", script],
                    capture_output=True,
                    text=True,
                    env={**os.environ, "CODEQL_ENABLED": value},
                    check=False,
                )
                self.assertEqual(result.returncode, expected, result.stderr)
                if value == "false":
                    self.assertIn("CodeQL is required for main release authority", result.stderr)

        analyze = workflow_job_block(codeql, "analyze")
        self.assertIn("vars.CODEQL_ENABLED == 'true'", analyze)
        self.assertIn("github.event_name != 'pull_request'", analyze)
        self.assertIn("github.event.pull_request.draft == false", analyze)

    def test_write_permissions_are_scoped_to_mutating_jobs(self) -> None:
        codeql = (WORKFLOWS / "codeql.yml").read_text(encoding="utf-8")
        codeql_top_level = codeql[:codeql.index("\njobs:\n")]
        self.assertNotIn("security-events: write", codeql_top_level)
        self.assertIn(
            "    permissions:\n"
            "      contents: read\n"
            "      security-events: write\n",
            codeql,
        )

        prebuilt = (WORKFLOWS / "prebuilt-binaries.yml").read_text(
            encoding="utf-8"
        )
        prebuilt_top_level = prebuilt[:prebuilt.index("\njobs:\n")]
        self.assertIn("permissions: read-all", prebuilt_top_level)
        self.assertNotIn("contents: write", prebuilt_top_level)
        self.assertIn(
            "    permissions:\n"
            "      actions: read\n"
            "      attestations: write\n"
            "      contents: write\n"
            "      id-token: write\n",
            prebuilt,
        )

        stable = (WORKFLOWS / "stable-release-gate.yml").read_text(
            encoding="utf-8"
        )
        self.assertNotIn("checks: write", stable)

    def test_stable_authority_is_candidate_bound_without_check_write(self) -> None:
        stable = (WORKFLOWS / "stable-release-gate.yml").read_text(
            encoding="utf-8"
        )
        prebuilt = (WORKFLOWS / "prebuilt-binaries.yml").read_text(
            encoding="utf-8"
        )

        for marker in (
            "stable-authority-${{ inputs.ref }}-${{ needs.resolve.outputs.sha }}",
            "candidateSha: $candidate_sha",
            "workflow: \"Stable Release Gate\"",
            "retention-days: 90",
            'repos/${GITHUB_REPOSITORY}/immutable-releases',
            ".immutable == true",
        ):
            self.assertIn(marker, stable)
        for marker in (
            "gh run download",
            "stable-authority-${ref_name}-${sha}",
            '.headBranch == "main"',
            '.candidateSha == $candidate_sha',
            '.workflow == "Stable Release Gate"',
            '.runId == $run_id',
        ):
            self.assertIn(marker, prebuilt)
        stable_resolution = prebuilt[
            prebuilt.index('elif [[ "${DISPATCH_REF}" =~'):
            prebuilt.index('else\n            printf \'unsupported package ref')
        ]
        self.assertNotIn('"${sha}" != "${current_main}"', stable_resolution)
        self.assertNotIn('"${sha}" != "${GITHUB_SHA}"', stable_resolution)

    def test_parity_container_images_are_digest_pinned(self) -> None:
        fixtures = ROOT / "Tests" / "Parity" / "fixtures"
        references: list[tuple[Path, str]] = []
        pattern = re.compile(r"^\s*(?:FROM|image:)\s+([^\s]+)", re.MULTILINE)

        for path in fixtures.rglob("*"):
            if path.name != "Dockerfile" and path.suffix not in {".yaml", ".yml"}:
                continue
            contents = path.read_text(encoding="utf-8")
            references.extend((path, value) for value in pattern.findall(contents))

        self.assertGreaterEqual(len(references), 10)
        for path, reference in references:
            self.assertRegex(
                reference,
                r"@sha256:[0-9a-f]{64}$",
                f"{path.relative_to(ROOT)} uses a mutable image reference",
            )

        dependabot = (ROOT / ".github" / "dependabot.yml").read_text(
            encoding="utf-8"
        )
        self.assertIn("package-ecosystem: docker\n", dependabot)
        self.assertIn("package-ecosystem: docker-compose\n", dependabot)
        self.assertIn(
            "/Tests/Parity/fixtures/D02-dockerfile-config",
            dependabot,
        )
        self.assertIn(
            "/Tests/Parity/fixtures/V01-vscode-end-to-end",
            dependabot,
        )

    def test_release_copy_describes_an_apple_backed_engine(self) -> None:
        contents = (WORKFLOWS / "prebuilt-binaries.yml").read_text(
            encoding="utf-8"
        )

        self.assertIn("Apple-backed Engine API adapter", contents)
        self.assertNotIn("Docker-compatible engine adapter", contents)

    def test_release_admits_prepared_package_without_credential_prompts(self) -> None:
        contents = (WORKFLOWS / "prebuilt-binaries.yml").read_text(encoding="utf-8")
        package = workflow_step_block(workflow_job_block(contents, "package"),
                                      "Verify signed and notarized native package")
        for name in ("DEVCONTAINER_NATIVE_FINALIZED_DIRECTORY",
                     "DEVCONTAINER_NATIVE_FINALIZATION_SHA256",
                     "DEVCONTAINER_NATIVE_QUALIFICATION_SHA256"):
            self.assertIn(f"vars.{name}", package)
        self.assertIn("DEVCONTAINER_SIGNING_REQUIRED=1", package)
        self.assertNotIn("read -p", package)
        self.assertNotIn("read -s", package)

    def test_stable_release_has_one_unattended_controller(self) -> None:
        contents = (WORKFLOWS / "stable-release.yml").read_text(encoding="utf-8")

        self.assertIn("Exact checked-in MAJOR.MINOR.PATCH version", contents)
        self.assertIn("Create or verify the signed stable tag", contents)
        self.assertIn("dispatch_and_wait", contents)
        self.assertIn("X-GitHub-Api-Version: 2026-03-10", contents)
        self.assertIn(".workflow_run_id", contents)
        self.assertIn("stable-release-gate.yml", contents)
        self.assertIn("prebuilt-binaries.yml", contents)
        self.assertIn(".immutable == true", contents)
        self.assertIn("releases/latest", contents)
        self.assertIn("Formula/devcontainer.rb?ref=main", contents)
        self.assertIn('GH_PROMPT_DISABLED: "1"', contents)
        self.assertIn('GIT_TERMINAL_PROMPT: "0"', contents)
        self.assertIn("test \"$(jq -r '.object.type'", contents)
        self.assertNotIn("gh run list", contents)
        self.assertNotIn("read -p", contents)
        self.assertNotIn("read -s", contents)

    def test_cli_smoke_uses_a_policy_valid_native_compose_fixture(self) -> None:
        contents = (WORKFLOWS / "ci.yml").read_text(encoding="utf-8")

        self.assertIn(
            'install -m 0755 Tools/ci/compose-cli-smoke-fixture.sh \\\n'
            '            "${RUNNER_TEMP}/container-compose"',
            contents,
        )
        self.assertIn(
            'DEVCONTAINER_COMPOSE_BIN="${RUNNER_TEMP}/container-compose"',
            contents,
        )
        self.assertNotIn(
            'DEVCONTAINER_COMPOSE_BIN="$PWD/Tools/ci/compose-cli-smoke-fixture.sh"',
            contents,
        )

    def test_parity_verifies_authenticated_local_inputs_without_repeating_guests(self) -> None:
        contents = (WORKFLOWS / "parity.yml").read_text(encoding="utf-8")
        verify = workflow_job_block(contents, "verify")
        tool_checkout = workflow_step_block(verify, "Check out exact workflow tooling commit")
        admission = workflow_step_block(verify, "Authenticate qualification and admit unchanged native inputs")
        product_checkout = workflow_step_block(verify, "Check out exact qualified product source")
        step = workflow_step_block(verify, "Authenticate locally executed qualification and recompute comparisons")
        for required in ("FINALIZED_DIRECTORY", "FINALIZATION_SHA256", "ACCEPTED_STATE"):
            self.assertIn(f'test -n "${{{required}}}"', step)
        for required in ("QUALIFICATION_DIRECTORY", "QUALIFICATION_SHA256"):
            self.assertIn(f'test -n "${{{required}}}"', admission)
        self.assertIn("verify_local_qualification.py", step)
        self.assertIn('--expected-source-commit "${QUALIFIED_SOURCE}"', step)
        self.assertIn('--repository "${GITHUB_WORKSPACE}/product-source"', step)
        self.assertIn("TOOL_COMMIT: ${{ github.sha }}", tool_checkout + admission)
        self.assertIn('diff --quiet', admission)
        self.assertIn('qualification.json does not match trusted SHA-256', admission)
        self.assertIn('qualification.json', admission)
        self.assertIn(':(exclude)Tools/ci/test_workflow_artifacts.py', admission)
        for path in ("Sources", "Tests", "Plugins", "Package.resolved", "MODULE.bazel.lock",
                     "Tools/bazel", "Tools/parity", "Tools/testing", "Tools/version-generator",
                     "Tools/ci"):
            self.assertIn(path, admission)
        self.assertLess(verify.index("Authenticate qualification and admit unchanged native inputs"),
                        verify.index("Check out exact qualified product source"))
        self.assertLess(verify.index("Check out exact qualified product source"),
                        verify.index("Authenticate locally executed qualification and recompute comparisons"))
        self.assertIn('rev-parse HEAD', tool_checkout)
        self.assertIn('rev-parse HEAD', product_checkout)
        self.assertIn('status --porcelain', tool_checkout)
        self.assertIn('status --porcelain', product_checkout)
        self.assertNotIn("runner-runtime.sh", contents)
        self.assertNotIn("make parity-", contents)
        upload = workflow_step_block(verify, "Upload authenticated local qualification and recomputed comparisons")
        self.assertNotIn("if: always()", upload)
        for path in ("comparison.json", "matrix.md", "vscode/comparison.json",
                     "vscode/matrix.md", "local-qualification.json"):
            self.assertIn(".build/parity/" + path, upload)

    def test_parity_admission_authenticates_source_and_checks_native_git_closure(self) -> None:
        contents = (WORKFLOWS / "parity.yml").read_text(encoding="utf-8")
        job = workflow_job_block(contents, "verify")
        step = workflow_step_block(job, "Authenticate qualification and admit unchanged native inputs")
        script = workflow_run_script(step)

        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            remote = root / "remote.git"
            repository = root / "work"
            qualification = root / "qualification"
            qualification.mkdir()
            output = root / "github-output"
            subprocess.run(["git", "init", "--bare", str(remote)], check=True,
                           capture_output=True, text=True)
            repository.mkdir()
            subprocess.run(["git", "init", "-b", "main", str(repository)], check=True,
                           capture_output=True, text=True)
            subprocess.run(["git", "-C", str(repository), "remote", "add", "origin", str(remote)],
                           check=True, capture_output=True, text=True)
            git_env = os.environ.copy()
            git_env.update({
                "GIT_AUTHOR_NAME": "Workflow Fixture",
                "GIT_AUTHOR_EMAIL": "workflow-fixture@example.invalid",
                "GIT_COMMITTER_NAME": "Workflow Fixture",
                "GIT_COMMITTER_EMAIL": "workflow-fixture@example.invalid",
            })

            def git(*arguments: str) -> str:
                result = subprocess.run(["git", "-C", str(repository), *arguments],
                                        check=True, capture_output=True, text=True, env=git_env)
                return result.stdout.strip()

            def commit() -> str:
                git("add", "--all")
                git("commit", "-m", "fixture update")
                return git("rev-parse", "HEAD")

            native_files = (
                "Sources/Runtime.swift", "Tests/RuntimeTests.swift", "Plugins/Plugin.swift",
                "Package.swift", "Package.resolved", "Makefile", ".bazelrc", ".bazelversion",
                ".bazelignore", "BUILD", "BUILD.bazel", "WORKSPACE", "WORKSPACE.bazel",
                "MODULE.bazel", "MODULE.bazel.lock", "Tools/bazel/runtime.sh",
                "Tools/parity/runner.py", "Tools/testing/runtime.py",
                "Tools/version-generator/generate.py", "Tools/ci/runtime-helper.sh",
                "Tools/ci/test_workflow_artifacts.py", ".github/workflows/parity.yml",
                "README.md", "docs/qualification.md",
            )
            for relative in native_files:
                path = repository / relative
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text("qualified source\n", encoding="utf-8")
            qualified_source = commit()
            git("push", "origin", "HEAD:main")

            for relative in (".github/workflows/parity.yml", "README.md", "docs/qualification.md",
                             "Tools/ci/test_workflow_artifacts.py"):
                (repository / relative).write_text("tooling-only change\n", encoding="utf-8")
            tool_commit = commit()
            git("push", "origin", "HEAD:main")
            receipt_path = qualification / "qualification.json"
            receipt_path.write_text(json.dumps({"sourceCommit": qualified_source}) + "\n",
                                    encoding="utf-8")
            trusted_sha = hashlib.sha256(receipt_path.read_bytes()).hexdigest()

            def admit(tool_sha: str, authority_sha: str = trusted_sha) -> subprocess.CompletedProcess[str]:
                output.unlink(missing_ok=True)
                return subprocess.run(
                    ["bash", "-euo", "pipefail", "-c", script], cwd=repository,
                    capture_output=True, text=True,
                    env={**os.environ, "QUALIFICATION_DIRECTORY": str(qualification),
                         "QUALIFICATION_SHA256": authority_sha, "TOOL_COMMIT": tool_sha,
                         "GITHUB_WORKSPACE": str(repository), "GITHUB_OUTPUT": str(output)},
                )

            admitted = admit(tool_commit)
            self.assertEqual(admitted.returncode, 0, admitted.stderr + admitted.stdout)
            self.assertIn("Native product inputs match qualified source", admitted.stdout)
            self.assertIn(f"qualified_source={qualified_source}", output.read_text(encoding="utf-8"))

            git("reset", "--hard", tool_commit)
            (repository / "Sources/Runtime.swift").write_text("native product drift\n", encoding="utf-8")
            drift_commit = commit()
            rejected_drift = admit(drift_commit)
            self.assertNotEqual(rejected_drift.returncode, 0)
            self.assertIn("Native product inputs differ from qualified source", rejected_drift.stderr)

            git("reset", "--hard", tool_commit)
            (repository / "Tests/RuntimeTests.swift").unlink()
            deletion_commit = commit()
            rejected_deletion = admit(deletion_commit)
            self.assertNotEqual(rejected_deletion.returncode, 0)
            self.assertIn("Native product inputs differ from qualified source", rejected_deletion.stderr)

            git("reset", "--hard", tool_commit)
            original = repository / "Tools/testing/runtime.py"
            original.rename(repository / "Tools/testing/runtime-renamed.py")
            rename_commit = commit()
            rejected_rename = admit(rename_commit)
            self.assertNotEqual(rejected_rename.returncode, 0)
            self.assertIn("Native product inputs differ from qualified source", rejected_rename.stderr)

            receipt_path.write_text(json.dumps({"sourceCommit": "f" * 40}) + "\n", encoding="utf-8")
            rejected_authority = admit(tool_commit)
            self.assertNotEqual(rejected_authority.returncode, 0)
            self.assertIn("qualification.json does not match trusted SHA-256", rejected_authority.stderr)

    def test_release_publication_promotes_only_a_tested_tap_commit(self) -> None:
        contents = (WORKFLOWS / "prebuilt-binaries.yml").read_text(
            encoding="utf-8"
        )
        stage = contents.index("- name: Stage GitHub release assets")
        render = contents.index("- name: Render and validate tap formula")
        commit = contents.index("- name: Commit candidate tap state locally")
        install = contents.index("- name: Install and test tap formula")
        push = contents.index("- name: Push tested tap state")
        finalize = contents.index("- name: Promote tested stable release as latest")

        self.assertLess(stage, render)
        self.assertLess(render, commit)
        self.assertLess(commit, install)
        self.assertLess(install, push)
        self.assertLess(push, finalize)
        self.assertIn("mode=stable-stage", contents)
        self.assertIn("mode=stable-finalize", contents)
        self.assertIn(
            'formula_path="${PWD}/homebrew-tap/Formula/${formula}.rb"',
            contents,
        )
        self.assertIn(
            'test_tap="stephenlclarke/devcontainer-release-ci-${GITHUB_RUN_ID}"',
            contents,
        )
        self.assertIn("export HOMEBREW_NO_AUTO_UPDATE=1", contents)
        installation = workflow_step_block(contents, "Install and test tap formula")
        self.assertIn("Tools/release/homebrew_installation.py", installation)
        self.assertIn('--formula-path "${formula_path}"', installation)
        self.assertIn('--test-tap "${test_tap}"', installation)
        self.assertIn('--expected-source-sha "${{ needs.resolve.outputs.sha }}"', installation)
        self.assertIn('--receipt-output "${RUNNER_TEMP}/homebrew-installation.json"', installation)
        self.assertNotIn("brew uninstall --force", contents)
        self.assertNotIn('brew tap "${tap}" "${PWD}/homebrew-tap"', contents)
        self.assertNotIn('brew untap "stephenlclarke/tap"', contents)

    def test_published_recovery_reauthenticates_every_distribution_boundary(
        self,
    ) -> None:
        publisher = (
            ROOT / "Tools" / "release" / "publish-github-release.sh"
        ).read_text(encoding="utf-8")
        verifier = (
            ROOT / "Tools" / "release" / "verify-recovered-assets.sh"
        ).read_text(encoding="utf-8")

        for marker in (
            '"$GH" attestation verify "$downloaded"',
            '--signer-workflow "$RECOVERY_SIGNER_WORKFLOW"',
            '--source-digest "$PUBLISH_SHA"',
            '--source-ref "$RECOVERY_SOURCE_REF"',
            '"$RECOVERY_VERIFIER" "$temporary" "$PUBLISH_SHA"',
        ):
            self.assertIn(marker, publisher)
        for marker in (
            'python3 "$PACKAGE_VERIFIER"',
            '--require-notarization',
            '"$CODESIGN" --verify --strict --verbose=2',
            '--extract-certificates',
            "flags=.*\\(runtime\\)",
            'notarytool info "$notary_id"',
            '.status == "Accepted"',
        ):
            self.assertIn(marker, verifier)

    def test_every_swift_build_lane_treats_warnings_as_errors(self) -> None:
        makefile = (ROOT / "Makefile").read_text(encoding="utf-8")
        package = (ROOT / "scripts" / "package.sh").read_text(encoding="utf-8")
        docs = (ROOT / "scripts" / "make-docs.sh").read_text(encoding="utf-8")
        codeql = (WORKFLOWS / "codeql.yml").read_text(encoding="utf-8")

        self.assertIn(
            "SWIFT_STRICT_FLAGS ?= -Xswiftc -warnings-as-errors",
            makefile,
        )
        self.assertGreaterEqual(makefile.count("$(SWIFT_STRICT_FLAGS)"), 8)
        for name, contents in (
            ("package", package),
            ("documentation", docs),
            ("CodeQL", codeql),
        ):
            self.assertIn(
                "-Xswiftc -warnings-as-errors",
                contents,
                f"{name} build permits compiler warnings",
            )

        self.assertIn("Package.stock.resolved", docs)
        self.assertIn("DEVCONTAINER_RUNTIME_PROFILE=stock swift package", docs)
        self.assertIn("trap restore_resolved EXIT", docs)

    def test_compose_cli_smoke_fixture_is_strict(self) -> None:
        ci = (WORKFLOWS / "ci.yml").read_text(encoding="utf-8")
        smoke = workflow_step_block(
            workflow_job_block(ci, "test"),
            "CLI smoke",
        )
        success = subprocess.run(
            [SMOKE_FIXTURE, "version"],
            capture_output=True,
            text=True,
        )
        invalid = subprocess.run(
            [SMOKE_FIXTURE, "compose", "version"],
            capture_output=True,
            text=True,
        )

        self.assertIn('DEVCONTAINER_COMPOSE_BIN="${RUNNER_TEMP}/container-compose"', smoke)
        self.assertEqual(success.returncode, 0, success.stderr)
        self.assertEqual(success.stdout, '{"Version":"fixture"}\n')
        self.assertEqual(invalid.returncode, 64)
        self.assertIn("expected: version", invalid.stderr)


if __name__ == "__main__":
    unittest.main()
