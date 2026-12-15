# fix(ci): integrate Compose lifecycle and shared validation repairs

<!-- markdownlint-disable MD013 -->

## Contract and source

Integrate the reviewed Homebrew assertion, stock network lookup, gzip context and Doctor scope repairs from PRs #132, #133, #134 and #135 without changing runtime or dependency pins. Preserve their signed source histories. Keep the earlier qualifications as historical evidence; this branch does not establish a supported new runtime pair.

The first hosted run of PR #132 exposed two shared baseline failures. Its source gate used an unpinned Homebrew SwiftFormat and rejected existing files. The stock suite ran 817 tests and failed only the known `DockerRunTests` 200 ms wall-clock assertion at 201.19575 ms. Include the previously reviewed `097e0e4e` test repair from PR #112, preserving the 40 ms product deadline, typed error and closed-connection assertion while directly checking terminal-wait cancellation. The unrelated Python image update in PR #112 is not included.

## Deterministic style policy

Use the already verified family SwiftFormat 0.63.0 and SwiftLint 0.65.1 release archives and executable SHA-256 hashes. The installer verifies both layers before atomic installation and rechecks cached executables. Both Make and the CI/stable source gates use this policy. No Swift lint rule is removed. Four baseline files receive indentation-only corrections; a namespace test splits a long environment lookup so both tools agree.

Tool-acquisition regressions check verified cache reuse and rejection of an incorrect archive or executable. Full-repository formatter and strict SwiftLint checks pass. The component and whole-repository checkpoint results are recorded in the retained maintenance report; they remain separate from live runtime and release qualification.

## Remaining boundary

Issue #117 remains open for actual Buildx restart-policy semantics. This branch does not ignore that unsupported request field. Container #307 still requires protected merge and a fresh producer/package chain. SDK guest assets and the final matched Compose release remain dependent on their exact-source validation and publication gates.
