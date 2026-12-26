# fix(ci): integrate Compose lifecycle and shared validation repairs

<!-- markdownlint-disable MD013 -->

## Contract and source

Integrate the reviewed Homebrew assertion, stock network lookup, gzip context and Doctor scope repairs from PRs #132, #133, #134 and #135 without changing runtime or dependency pins. Preserve their signed source histories. Keep the earlier qualifications as historical evidence; this branch does not establish a supported new runtime pair.

The first hosted run of PR #132 exposed two shared baseline failures. Its source gate used an unpinned Homebrew SwiftFormat and rejected existing files. The stock suite ran 817 tests and failed only the known `DockerRunTests` 200 ms wall-clock assertion at 201.19575 ms. Include the previously reviewed `097e0e4e` test repair from PR #112, preserving the 40 ms product deadline, typed error and closed-connection assertion while directly checking terminal-wait cancellation. The unrelated Python image update in PR #112 is not included.

## Deterministic style policy

Use the already verified family SwiftFormat 0.63.0 and SwiftLint 0.65.1 release archives and executable SHA-256 hashes. The installer verifies both layers before atomic installation and rechecks cached executables. Both Make and the CI/stable source gates use this policy. No Swift lint rule is removed. Four baseline files receive indentation-only corrections; a namespace test splits a long environment lookup so both tools agree.

Tool-acquisition regressions check verified cache reuse and rejection of an incorrect archive or executable. Full-repository formatter and strict SwiftLint checks pass. The component and whole-repository checkpoint results are recorded in the retained maintenance report; they remain separate from live runtime and release qualification.

## Complete test-product discovery

The local Swift 6.4.4 toolchain defaults to Swift Build and emits one test product per declared test target. The existing Make launcher expected a single `devcontainerPackageTests` bundle and failed before running tests. Read the current profile's package manifest and require the complete declared inventory before launching any test. Run either the legacy aggregate product or every declared split product; reject missing or mixed layouts. Continue after a product failure so later products still run, but fail the batch if any product fails. Unit, coverage and sanitizer paths share this selection and retain the existing bounded wrapper and sanitizer admission rules. No deprecated build engine or test omission is used as a workaround.

Coverage export uses the same complete binary inventory. A real LLVM fixture compiles and runs two test products and three CLI objects, then confirms all five source files occur in the exported report. Mixed-result regression coverage proves that a signal-13 diagnostic and a passing later product cannot hide an earlier product failure. The unit batch also disables the outer signal-13 exception, and clean coverage checkouts create `.build` before writing the package manifest. All four product-discovery tests and the real LLVM export test pass.

## Remaining boundary

Issue #117 remains open for actual Buildx restart-policy semantics. This branch does not ignore that unsupported request field. Container #307 still requires protected merge and a fresh producer/package chain. SDK guest assets and the final matched Compose release remain dependent on their exact-source validation and publication gates.
