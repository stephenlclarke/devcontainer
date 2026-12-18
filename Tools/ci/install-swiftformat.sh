#!/usr/bin/env bash
set -euo pipefail

formatter_dir="${RUNNER_TEMP:?RUNNER_TEMP is required}/devcontainer-swiftformat"
mkdir -p "$formatter_dir"
cd "$formatter_dir"

curl --fail --silent --show-error --location --retry 3 \
  --output swiftformat.zip \
  https://github.com/nicklockwood/SwiftFormat/releases/download/0.64.7/swiftformat.zip
printf '%s  %s\n' e82e224325cbd3403fc7b68caf6c917926dc106de3af875fca4b87e3c4634038 swiftformat.zip \
  | shasum -a 256 --check
unzip -oq swiftformat.zip
./swiftformat --version
printf '%s\n' "$formatter_dir" >> "${GITHUB_PATH:?GITHUB_PATH is required}"
