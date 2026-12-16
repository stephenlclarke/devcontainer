#!/usr/bin/env bash
# Copyright 2026 devcontainer project authors. SPDX-License-Identifier: Apache-2.0

set -euo pipefail

version=0.64.7
sha256=e82e224325cbd3403fc7b68caf6c917926dc106de3af875fca4b87e3c4634038
runner_temp=${RUNNER_TEMP:?RUNNER_TEMP must identify the runner scratch directory}
github_path=${GITHUB_PATH:?GITHUB_PATH must identify the Actions path file}
destination="$runner_temp/swiftformat-$version"
mkdir -p "$destination"
scratch=$(mktemp -d "$runner_temp/swiftformat-download.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT

curl --fail --silent --show-error --location --retry 3 --proto '=https' --proto-redir '=https' \
    "https://github.com/nicklockwood/SwiftFormat/releases/download/$version/swiftformat.zip" \
    --output "$scratch/swiftformat.zip"
printf '%s  %s\n' "$sha256" "$scratch/swiftformat.zip" | shasum -a 256 -c
unzip -p "$scratch/swiftformat.zip" swiftformat > "$scratch/swiftformat"
chmod 0755 "$scratch/swiftformat"
test "$("$scratch/swiftformat" --version)" = "$version"
mv -f "$scratch/swiftformat" "$destination/swiftformat"
printf '%s\n' "$destination" >> "$github_path"
