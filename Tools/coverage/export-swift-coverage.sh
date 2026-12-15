#!/usr/bin/env bash
# USAGE:
#   export-swift-coverage.sh SWIFT_BIN_DIRECTORY PACKAGE_MANIFEST_JSON
#
# Merge test and instrumented CLI profiles, then export one LLVM JSON report.

set -euo pipefail

if (( $# != 2 )); then
  printf 'usage: %s SWIFT_BIN_DIRECTORY PACKAGE_MANIFEST_JSON\n' "$(basename "$0")" >&2
  exit 64
fi

readonly BIN_DIRECTORY="$1"
readonly PACKAGE_MANIFEST="$2"
TOOLS_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
readonly TOOLS_ROOT
readonly PYTHON_COMMAND="${PYTHON:-python3}"
readonly PROFILE_DIRECTORY="$BIN_DIRECTORY/codecov"
readonly PROFILE_DATA="$PROFILE_DIRECTORY/default.profdata"
readonly OUTPUT="$PROFILE_DIRECTORY/devcontainer.json"
readonly DEVCONTAINER="$BIN_DIRECTORY/devcontainer"
readonly DEVCONTAINER_COMPOSE="$BIN_DIRECTORY/devcontainer-compose"
readonly DEVCONTAINER_DOCKER="$BIN_DIRECTORY/devcontainer-docker"
readonly LLVM_PROFDATA="${SWIFT_LLVM_PROFDATA:-$(xcrun --find llvm-profdata)}"
readonly LLVM_COV="${SWIFT_LLVM_COV:-$(xcrun --find llvm-cov)}"

shopt -s nullglob
RAW_PROFILES=("$PROFILE_DIRECTORY"/*.profraw)
shopt -u nullglob
TEST_BINARIES=()
test_binary_list="$("$PYTHON_COMMAND" "$TOOLS_ROOT/ci/run-swift-testing-products.py" \
  --list-products "$BIN_DIRECTORY" "$PACKAGE_MANIFEST")"
while IFS= read -r executable; do
  TEST_BINARIES+=("$executable")
done <<< "$test_binary_list"

if (( ${#RAW_PROFILES[@]} == 0 )); then
  printf 'no Swift coverage profiles found in %s\n' "$PROFILE_DIRECTORY" >&2
  exit 2
fi
for executable in "$DEVCONTAINER" "$DEVCONTAINER_COMPOSE" "$DEVCONTAINER_DOCKER"; do
  if [[ ! -x "$executable" ]]; then
    printf 'instrumented executable is missing: %s\n' "$executable" >&2
    exit 2
  fi
done

"$LLVM_PROFDATA" merge -sparse "${RAW_PROFILES[@]}" -o "$PROFILE_DATA"
OBJECTS=()
for (( index = 1; index < ${#TEST_BINARIES[@]}; index++ )); do
  OBJECTS+=(-object "${TEST_BINARIES[index]}")
done
"$LLVM_COV" export \
  -instr-profile "$PROFILE_DATA" \
  "${TEST_BINARIES[0]}" \
  "${OBJECTS[@]}" \
  -object "$DEVCONTAINER" \
  -object "$DEVCONTAINER_COMPOSE" \
  -object "$DEVCONTAINER_DOCKER" \
  >"$OUTPUT"

printf '%s\n' "$OUTPUT"
