#!/usr/bin/env bash
set -euo pipefail

repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
cd "$repository_root"

resolved_backup="$(mktemp "${TMPDIR:-/tmp}/devcontainer-package-resolved.XXXXXX")"
cp Package.resolved "$resolved_backup"
restore_resolved() {
  cp "$resolved_backup" Package.resolved
  rm -f "$resolved_backup"
}
trap restore_resolved EXIT
cp Package.stock.resolved Package.resolved

version="$(
  awk '$1 == "DEVCONTAINER_VERSION" && $2 == "?=" { print $3; exit }' \
    Makefile
)"
if [[ -z "$version" ]]; then
  printf 'DEVCONTAINER_VERSION is missing from Makefile\n' >&2
  exit 1
fi
if ! commit="$(git rev-parse --verify HEAD 2>/dev/null)"; then
  commit="unspecified"
fi
lane="${DEVCONTAINER_PACKAGE_LANE:-development}"
run_number="${DEVCONTAINER_PACKAGE_RUN_NUMBER:-}"
architecture="$(uname -m)"
if [[ "$architecture" != "arm64" ]]; then
  printf 'release packages require arm64; found %s\n' "$architecture" >&2
  exit 1
fi
source_date_epoch="${SOURCE_DATE_EPOCH:-}"
if [[ -z "$source_date_epoch" ]]; then
  if [[ "$commit" =~ ^[0-9a-f]{40}$ ]]; then
    source_date_epoch="$(git show -s --format=%ct "$commit")"
  else
    source_date_epoch=0
  fi
fi
if [[ ! "$source_date_epoch" =~ ^[0-9]+$ ]]; then
  printf 'SOURCE_DATE_EPOCH must be a non-negative integer\n' >&2
  exit 1
fi

if [[ "${DEVCONTAINER_SIGNING_REQUIRED:-0}" == "1" ]]; then
  : "${DEVCONTAINER_NATIVE_FINALIZED_DIRECTORY:?set the internally retained completed native package directory}"
  : "${DEVCONTAINER_NATIVE_FINALIZATION_SHA256:?set the independently supplied finalization provenance SHA-256}"
  : "${DEVCONTAINER_NATIVE_SSD_SCRATCH:?set enrolled SSD scratch for archive verification}"
  adapter_arguments=(
    --repository "$repository_root"
    --finalized-directory "$DEVCONTAINER_NATIVE_FINALIZED_DIRECTORY"
    --finalization-sha256 "$DEVCONTAINER_NATIVE_FINALIZATION_SHA256"
    --lane "$lane"
    --profile "${DEVCONTAINER_NATIVE_RELEASE_PROFILE:-stock}"
    --run-number "$run_number"
    --publish-sha "${PUBLISH_SHA:-}"
    --ssd-scratch "$DEVCONTAINER_NATIVE_SSD_SCRATCH"
  )
  python3 Tools/release/consume-native-finalized-package.py "${adapter_arguments[@]}"
  exit 0
fi

dist="$repository_root/dist"
context="$dist/package-context.json"
mkdir -p "$dist"
context_arguments=(
  --product-version "$version"
  --lane "$lane"
  --commit "$commit"
)
if [[ -n "$run_number" ]]; then
  context_arguments+=(--run-number "$run_number")
fi
python3 Tools/release/package-context.py "${context_arguments[@]}" >"$context"
archive_name="$(
  python3 -c \
    'import json,sys; from pathlib import Path; print(json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))["asset"])' \
    "$context"
)"
stage="$dist/stage/devcontainer-$version"
archive="$dist/$archive_name"
cp "$context" "$archive.context.json"
python3 Tools/ci/safe-package-path.py "$stage" "$dist"

rm -rf "$dist/stage"
mkdir -p \
  "$stage/bin" \
  "$stage/libexec" \
  "$stage/libexec/container/plugins/devcontainer/bin" \
  "$stage/share/devcontainer/reference-cli"

GIT_COMMIT="$commit" DEVCONTAINER_BUILD_LANE="$lane" \
  DEVCONTAINER_RUNTIME_PROFILE=stock \
  swift build --disable-automatic-resolution \
    -Xswiftc -warnings-as-errors \
    -c release

install -m 0755 .build/release/devcontainer "$stage/bin/devcontainer"
install -m 0755 .build/release/devcontainer-engine "$stage/bin/devcontainer-engine"
install -m 0755 .build/release/devcontainer-docker "$stage/bin/devcontainer-docker"
install -m 0755 .build/release/devcontainer-compose "$stage/bin/devcontainer-compose"
if [[ -n "${DEVCONTAINER_NATIVE_COMPOSE_ROOT:-}" ]]; then
  test -x "$DEVCONTAINER_NATIVE_COMPOSE_ROOT/bin/compose"
  test -x "$DEVCONTAINER_NATIVE_COMPOSE_ROOT/resources/compose-normalizer"
  test -s "$DEVCONTAINER_NATIVE_COMPOSE_ROOT/resources/build-info.json"
  cp -R "$DEVCONTAINER_NATIVE_COMPOSE_ROOT" \
    "$stage/libexec/devcontainer-compose"
else
  Tools/release/build-native-compose.sh \
    "$stage/libexec/devcontainer-compose"
fi
install -m 0755 .build/release/devcontainer \
  "$stage/libexec/container/plugins/devcontainer/bin/devcontainer"
install -m 0644 Packaging/devcontainer-plugin-config.toml \
  "$stage/libexec/container/plugins/devcontainer/config.toml"
install -m 0644 LICENSE NOTICE.md "$stage/share/devcontainer/"
Tools/release/fetch-reference-cli.sh \
  "${DEVCONTAINER_CLI_VERSION:-0.89.0}" \
  "${DEVCONTAINER_CLI_SHA256:-49c7d71d40058f89e1fd8b019a193ed4215b7fc773c0f6273f7032a46cd33f4b}" \
  "$stage/share/devcontainer/reference-cli"
python3 Tools/release/render-package-readme.py \
  --source README.md \
  --repository-root "$repository_root" \
  --repository stephenlclarke/devcontainer \
  --revision "$commit" \
  --output "$stage/share/devcontainer/README.md"
chmod 0644 "$stage/share/devcontainer/README.md"
install -m 0644 Packaging/com.github.stephenlclarke.devcontainer.plist.in \
  "$stage/share/devcontainer/"

python3 Tools/release/write-build-info.py \
  --version "$version" \
  --commit "$commit" \
  --lane "$lane" \
  --architecture "$architecture" \
  --output "$stage/share/devcontainer/build-info.json"
compose_version="$(jq -er '.version' Tools/release/native-compose.json)"
compose_commit="$(jq -er '.commit' Tools/release/native-compose.json)"
compose_checksum="$(
  shasum -a 256 "$stage/libexec/devcontainer-compose/bin/compose" \
    | awk '{ print $1 }'
)"
python3 Tools/release/write-sbom.py \
  --version "$version" \
  --commit "$commit" \
  --source-date-epoch "$source_date_epoch" \
  --license-manifest Tools/release/dependency-licenses.stock.json \
  --bundled-dependency "devcontainers-cli|${DEVCONTAINER_CLI_VERSION:-0.89.0}|${DEVCONTAINER_CLI_REVISION:-5dc7533314b5ba7ec3875c30143dfe1aec644870}|https://registry.npmjs.org/@devcontainers/cli/-/cli-${DEVCONTAINER_CLI_VERSION:-0.89.0}.tgz|${DEVCONTAINER_CLI_SHA256:-49c7d71d40058f89e1fd8b019a193ed4215b7fc773c0f6273f7032a46cd33f4b}|MIT" \
  --bundled-dependency "container-compose|${compose_version}|${compose_commit}|https://github.com/stephenlclarke/container-compose|${compose_checksum}|Apache-2.0" \
  --output "$stage/share/devcontainer/devcontainer.spdx.json"
python3 Tools/release/write-third-party-notices.py \
  --license-manifest Tools/release/dependency-licenses.stock.json \
  --checkouts .build/checkouts \
  --output "$stage/share/devcontainer/THIRD-PARTY-NOTICES.txt"

python3 Tools/release/create-reproducible-archive.py \
  --source "$stage" \
  --output "$archive" \
  --epoch "$source_date_epoch"
archive_digest="$(shasum -a 256 "$archive" | awk '{ print $1 }')"
printf '%s  %s\n' "$archive_digest" "$(basename "$archive")" >"$archive.sha256"
verification_arguments=(
  --archive "$archive"
  --checksum "$archive.sha256"
  --expected-version "$version"
  --expected-lane "$lane"
  --expected-commit "$commit"
  --license-manifest Tools/release/dependency-licenses.stock.json
  --output "$archive.verification.json"
)
python3 Tools/release/verify-package.py "${verification_arguments[@]}"
printf '%s\n' "$archive"
