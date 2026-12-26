#!/usr/bin/env bash
# Copyright 2026 devcontainer project authors. SPDX-License-Identifier: Apache-2.0
# USAGE: run.sh [--workspace ABSOLUTE_REPOSITORY] configure|test-tools|recover-runtime [--apply --case ID]|cleanup [--days N] [--apply]|restore-candidate ID|prepare-candidate ID [--family=container-compose]|coverage-report ID|build-timings ID [--baseline ID]|acquire-releases LOCK [--offline]|prepare-releases LOCK [--offline]|prepare-guest-images LOCK [--offline] [--source-archive NAME=ABSOLUTE_PATH]|prepare-docker-cli LOCK [--offline]|prepare-devcontainers-cli LOCK [--offline] | build|test|coverage|query|cquery|aquery|info|shutdown [ARGS...]
# Enrol /Volumes/SSD once with configure, then use the pinned native Bazel targets.
# File-only setup: activate-runtime --lane apple-stock|container-compose (no service launch or consent grant).
# Read-only reports: parity-report CAMPAIGN, or release-comparison --baseline CAMPAIGN --target CAMPAIGN --fixture ID --lane LANE.
# Every tool download, cache, JVM temporary file and test output stays on that disk.
# CONTAINER_FAMILY_SSD_UUID may supply an explicit expected UUID instead of enrolment.
set -euo pipefail

TOOL_DIRECTORY="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
readonly TOOL_DIRECTORY
readonly SELF_PATH="$TOOL_DIRECTORY/${BASH_SOURCE[0]##*/}"
readonly SCRIPT_NAME="${SELF_PATH##*/}"
readonly BAZEL_VERSION="8.8.0"
readonly BAZEL_SHA256="f0ac192aba2ccaa373cdfd527d4c407cc492c1296a2f11a4b67563e4d5aa9acb"
readonly SSD_VOLUME="/Volumes/SSD"
bazel_root="$SSD_VOLUME/cf/bazel"
if [[ "${GITHUB_ACTIONS:-}" == true && "${RUNNER_ENVIRONMENT:-}" == github-hosted &&
      "${RUNNER_OS:-}" == macOS && "${RUNNER_ARCH:-}" == ARM64 &&
      "${RUNNER_TEMP:-}" == /* && -d "$RUNNER_TEMP" ]]; then
    bazel_root="$(cd "$RUNNER_TEMP" && pwd -P)/cfb"
fi
BAZEL_ROOT="$bazel_root"

# Report an actionable failure without exposing caller environment values.
error() {
    printf '%s: %s\n' "$SCRIPT_NAME" "$*" >&2
    return 2
}

# Explain the intentionally limited migration interface.
usage() {
    printf 'Optional prefix: --workspace ABSOLUTE_REPOSITORY (reuse the pinned family tools).\n'
    printf 'Usage: %s configure|test-tools|restore-candidate ID|coverage-report ID|acquire-releases LOCK [--offline] | build|test|coverage|query|cquery|aquery|info|shutdown [ARGS...]\n' "$SCRIPT_NAME"
    printf '       %s cleanup [--days N] [--apply] (default: report only, 14 days)\n' "$SCRIPT_NAME"
    printf '       %s build-timings ID [--baseline ID] (retained measured durations)\n' "$SCRIPT_NAME"
    printf '       %s prepare-releases LOCK [--offline] (extract on SSD; retain executables internally; never install/build)\n' "$SCRIPT_NAME"
    printf '       %s activate-runtime --lane apple-stock|container-compose (stable paths; no service launch or permission grant)\n' "$SCRIPT_NAME"
    printf '       %s prepare-candidate ID [--family=container-compose] (retained clean build; integration only)\n' "$SCRIPT_NAME"
    printf '       %s prepare-guest-images LOCK [--offline] [--source-archive NAME=ABSOLUTE_PATH] (pinned OCI data; no Docker, VM or build)\n' "$SCRIPT_NAME"
    printf '       %s prepare-docker-cli LOCK [--offline] (pinned public GitHub bottle; no install, VM or build)\n' "$SCRIPT_NAME"
    printf '       %s prepare-devcontainers-cli LOCK [--offline] (pinned official Node/npm reference tools; no install or build)\n' "$SCRIPT_NAME"
    printf '       %s recover-runtime [--apply --case ID] (report or restore a journalled service transaction)\n' "$SCRIPT_NAME"
    printf '       %s parity-report CAMPAIGN [--fixture ID] [--format json|markdown|junit] (read-only sealed evidence)\n' "$SCRIPT_NAME"
    printf '       %s release-comparison --baseline CAMPAIGN --target CAMPAIGN --fixture ID --lane LANE [--format json|markdown] (repeat sample flags; read-only, not quiet-qualified)\n' "$SCRIPT_NAME"
    printf 'First run configure to enrol /Volumes/SSD, or set CONTAINER_FAMILY_SSD_UUID.\n'
    printf 'Example: %s coverage //:bazel_qualification\n' "$SCRIPT_NAME"
    printf '       %s coverage-report ID [--minimum-percent N] [--inventory=unit|unit-cli] (export retained coverage; optionally enforce a quality threshold)\n' "$SCRIPT_NAME"
}

# Reject alias mounts and disk replacement, including a missing expected identity.
validate_volume() {
    local expected="$1" actual="$2" mount="$3" internal="$4"
    [[ "$expected" =~ ^[A-Fa-f0-9]{8}-[A-Fa-f0-9]{4}-[A-Fa-f0-9]{4}-[A-Fa-f0-9]{4}-[A-Fa-f0-9]{12}$ ]] || {
        error 'SSD is not enrolled; run configure first.'; return 2;
    }
    [[ "$expected" == "$actual" && "$mount" == "$SSD_VOLUME" && "$internal" == false ]] || {
        error 'SSD identity or mount does not match; refusing internal-disk fallback.'; return 2;
    }
}

# Create owned paths without following a pre-existing symlink in any component.
ensure_directory() {
    local requested="$1" part current="" parts=()
    [[ "$requested" == /* && "$requested" != *$'\n'* ]] || { error 'Expected an absolute directory.'; return 2; }
    IFS=/ read -r -a parts <<< "$requested"
    for part in "${parts[@]}"; do
        [[ -n "$part" ]] || continue
        [[ "$part" != . && "$part" != .. ]] || { error 'Relative path components are forbidden.'; return 2; }
        current="$current/$part"
        [[ ! -L "$current" ]] || { error "Refusing symlink: $current"; return 2; }
        if [[ -e "$current" ]]; then
            [[ -d "$current" ]] || { error "Not a directory: $current"; return 2; }
        else
            mkdir "$current" || return
        fi
    done
}

# Keep storage and evidence flags under launcher authority, not caller overrides.
protected_define_key() {
    case "$1" in
        DEVCONTAINER_COMMIT|DEVCONTAINER_BUILD_LANE|DEVCONTAINER_SOURCE_DIRTY|runtime_profile) return 0 ;;
        *) return 1 ;;
    esac
}

validate_arguments() {
    local argument index=1 define key next
    local arguments=("$@")
    while ((index <= $#)); do
        argument="${arguments[index - 1]}"
        case "$argument" in
            --flagfile*|--target_pattern_file*)
                error 'Indirect Bazel argument files are not supported.'; return 2 ;;
            --define|-D)
                if ((index < $#)); then
                    next="${arguments[index]}"
                    key="${next%%=*}"
                    if protected_define_key "$key"; then
                        case "$key" in
                            DEVCONTAINER_COMMIT|DEVCONTAINER_BUILD_LANE)
                                error 'Build source identity is supplied by the captured invocation, not caller overrides.'; return 2 ;;
                            DEVCONTAINER_SOURCE_DIRTY)
                                error 'Build cleanliness is supplied by the captured invocation, not caller overrides.'; return 2 ;;
                            runtime_profile)
                                error 'Select the dependency and compile profile together with --config=stock or --config=enhanced.'; return 2 ;;
                        esac
                    fi
                fi ;;
            --define=*|-D*)
                define="${argument#--define=}"
                [[ "$argument" == --define=* ]] || define="${argument#-D}"
                key="${define%%=*}"
                if protected_define_key "$key"; then
                    case "$key" in
                        DEVCONTAINER_COMMIT|DEVCONTAINER_BUILD_LANE)
                            error 'Build source identity is supplied by the captured invocation, not caller overrides.'; return 2 ;;
                        DEVCONTAINER_SOURCE_DIRTY)
                            error 'Build cleanliness is supplied by the captured invocation, not caller overrides.'; return 2 ;;
                        runtime_profile)
                            error 'Select the dependency and compile profile together with --config=stock or --config=enhanced.'; return 2 ;;
                    esac
                fi ;;
            DEVCONTAINER_COMMIT=*|DEVCONTAINER_BUILD_LANE=*)
                error 'Build source identity is supplied by the captured invocation, not caller overrides.'; return 2 ;;
            DEVCONTAINER_SOURCE_DIRTY=*)
                error 'Build cleanliness is supplied by the captured invocation, not caller overrides.'; return 2 ;;
            runtime_profile=*)
                error 'Select the dependency and compile profile together with --config=stock or --config=enhanced.'; return 2 ;;
            --override_module*|--override_repository*|--inject_repository*|--lockfile_mode*|--registry*|--module_mirrors*|--experimental_downloader_config*|--enable_bzlmod*|--noenable_bzlmod*|--enable_workspace*|--noenable_workspace*)
                error "Dependency override is not supported: ${argument%%=*}"; return 2 ;;
            --client_env*|--output_user_root*|--output_base*|--install_base*|--bazelrc*|--host_jvm_args*|--disk_cache*|--repository_cache*|--repo_contents_cache*|--test_tmpdir*|--sandbox_base*|--sandbox_writable_path*|--build_event_*|--profile*|--execution_log_*|--experimental_execution_log*|--remote_cache*|--remote_executor*|--symlink_prefix*|--action_env*|--test_env*|--host_action_env*|--repo_env*|--run_under*)
                error "Storage/environment override is not supported: ${argument%%=*}"; return 2 ;;
            *) : ;; # Other target and diagnostic options remain Bazel's responsibility.
        esac
        ((index += 1))
    done
}

# Admit retained parity output without creating build scratch or requiring the
# enrolled SSD, Bazel bootstrap, or Xcode installation.
validate_parity_report_arguments() {
    local campaign="${1:-}" argument value
    [[ "$campaign" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]{0,127}$ ]] || {
        error 'parity-report requires one retained campaign identifier.'; return 2;
    }
    shift
    while (($# > 0)); do
        argument="$1"
        shift
        case "$argument" in
            --fixture|--fixture=*)
                if [[ "$argument" == --fixture ]]; then
                    (($# > 0)) || { error 'parity-report --fixture requires an identifier.'; return 2; }
                    value="$1"; shift
                else
                    value="${argument#--fixture=}"
                fi
                [[ "$value" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]{0,127}$ ]] || {
                    error 'parity-report fixture identifier is invalid.'; return 2;
                } ;;
            --format|--format=*)
                if [[ "$argument" == --format ]]; then
                    (($# > 0)) || { error 'parity-report --format requires json, markdown, or junit.'; return 2; }
                    value="$1"; shift
                else
                    value="${argument#--format=}"
                fi
                [[ "$value" == json || "$value" == markdown || "$value" == junit ]] || {
                    error 'parity-report format must be json, markdown, or junit.'; return 2;
                } ;;
            *) error 'Unsupported parity-report option.'; return 2 ;;
        esac
    done
}

run_parity_report() {
    local retained="$HOME/Library/Application Support/ContainerFamily/retained/workflow"
    local canonical_retained home_device retained_device
    [[ "$HOME" == /* && -d "$HOME" ]] || { error 'A canonical home directory is required for retained reports.'; return 2; }
    [[ -d "$retained" && ! -L "$retained" ]] || { error 'Retained report storage is unavailable.'; return 2; }
    canonical_retained="$(cd "$retained" && pwd -P)" || return
    [[ "$canonical_retained" == "$retained" ]] || { error 'Retained report storage must be canonical.'; return 2; }
    home_device="$(/usr/bin/stat -f %d "$HOME")" || return
    retained_device="$(/usr/bin/stat -f %d "$retained")" || return
    [[ "$retained_device" == "$home_device" ]] || { error 'Retained reports must remain on internal home storage.'; return 2; }
    [[ -f "$retained/runtime-cases.sqlite" && ! -L "$retained/runtime-cases.sqlite" ]] || {
        error 'Retained report database is unavailable.'; return 2;
    }
    /usr/bin/env -i HOME="$HOME" USER="$(/usr/bin/id -un)" LOGNAME="$(/usr/bin/id -un)" \
        PATH=/usr/bin:/bin:/usr/sbin:/sbin LANG=en_US.UTF-8 LC_ALL=en_US.UTF-8 \
        PYTHONDONTWRITEBYTECODE=1 /usr/bin/python3 "$TOOL_DIRECTORY/../testing/campaign_report.py" "$@"
}

# Resolve only the two coherent dependency profiles, rejecting ambiguous requests.
runtime_profile() {
    local argument profile=enhanced selected=""
    for argument in "$@"; do
        case "$argument" in
            --config=stock|--config=enhanced)
                profile="${argument#--config=}"
                [[ -z "$selected" || "$selected" == "$profile" ]] || {
                    error 'Select one runtime profile per invocation.'; return 2;
                }
                selected="$profile" ;;
            --config) error 'Use --config=NAME, not split config arguments.'; return 2 ;;
            *) : ;; # Non-profile options do not affect this selection.
        esac
    done
    printf '%s\n' "$profile"
}

prebuilt_argument_parser() {
    local argument selected=0 release=0
    for argument in "$@"; do
        case "$argument" in
            --config=prebuilt-argument-parser|--config=prebuilt-foundation|--config=prebuilt-containerization|--config=prebuilt-engine-api|--config=prebuilt-container-sdk) selected=1 ;;
            --config=release) release=1 ;;
            *) : ;; # Other arguments do not select ArgumentParser.
        esac
    done
    if [[ "$selected" == 1 ]]; then
        [[ "$release" == 1 ]] || { error 'Compiled ArgumentParser requires --config=release.'; return 2; }
        for argument in "$@"; do
            case "$argument" in
                --config=asan|--config=tsan|-c|--compilation_mode*|--host_compilation_mode*|--macos_minimum_os*|--macos_sdk_version*|--xcode_version*|--swiftcopt*|--copt*|--conlyopt*|--cxxopt*|--objcopt*|--host_copt*|--host_conlyopt*|--host_cxxopt*|--linkopt*|--features*|--host_features*|--platforms*|--host_platform*|--cpu*|--host_cpu*|--apple_platform_type*|--apple_split_cpu*|--extra_toolchains*|--define*|--@build_bazel_rules_swift//swift:copt*)
                    error 'Compiled package layers forbid caller-selected compilation options.'; return 2 ;;
                *) : ;; # Only the deny-listed compilation options are rejected.
            esac
        done
    fi
    printf '%s\n' "$selected"
}

# Expand only the finite compiled-package dependency chain selected by callers.
prebuilt_groups() {
    local argument foundation=0 containerization=0 engine_api=0 container_sdk=0
    for argument in "$@"; do
        case "$argument" in
            --config=prebuilt-foundation) foundation=1 ;;
            --config=prebuilt-containerization) foundation=1; containerization=1 ;;
            --config=prebuilt-engine-api) foundation=1; engine_api=1 ;;
            --config=prebuilt-container-sdk) foundation=1; containerization=1; engine_api=1; container_sdk=1 ;;
            *) : ;; # Other arguments do not select a compiled dependency group.
        esac
    done
    [[ "$foundation" == 0 ]] || printf 'foundation\n'
    [[ "$containerization" == 0 ]] || printf 'containerization\n'
    [[ "$engine_api" == 0 ]] || printf 'engine-api\n'
    [[ "$container_sdk" == 0 ]] || printf 'container-sdk\n'
}

# Only these maintained roots reach the Container source package. An output
# base may retain a Container directory from a prior invocation, so its mere
# existence cannot make a model or ArgumentParser-only command require Q.
requires_loaded_container_source() {
    local argument
    for argument in "$@"; do
        case "$argument" in
            //:products|:products|products|//:product|:product|product|\
            //:candidate_archive|:candidate_archive|candidate_archive|\
            //:candidate_archive_payload|:candidate_archive_payload|candidate_archive_payload|\
            //:candidate_archive_receipt|:candidate_archive_receipt|candidate_archive_receipt|\
            //:devcontainer-engine|:devcontainer-engine|devcontainer-engine|\
            //:DevContainerAppleRuntime|:DevContainerAppleRuntime|DevContainerAppleRuntime|\
            //:DevContainerService|:DevContainerService|DevContainerService|\
            //:DevContainerAppleRuntimeTests|:DevContainerAppleRuntimeTests|DevContainerAppleRuntimeTests|\
            //:DevContainerServiceTests|:DevContainerServiceTests|DevContainerServiceTests|\
            //:DevContainerServiceIntegrationTests|:DevContainerServiceIntegrationTests|DevContainerServiceIntegrationTests|\
            //:DevContainerHostIntegrationTests|:DevContainerHostIntegrationTests|DevContainerHostIntegrationTests|\
            //:source_tests|:source_tests|source_tests|//:unit|:unit|unit|\
            //:layer_host|:layer_host|layer_host|//:layer_host_tests|:layer_host_tests|layer_host_tests|\
            //:layer_cli|:layer_cli|layer_cli|//...)
                printf '1\n'; return ;;
            *) : ;; # Only maintained product roots require loaded Container sources.
        esac
    done
    printf '0\n'
}

# Emit non-profile arguments losslessly; the selected profile is added once.
execution_arguments() {
    local argument
    for argument in "$@"; do
        case "$argument" in
            --config=stock|--config=enhanced) : ;; # Normalized by runtime_profile.
            *) printf '%s\0' "$argument" ;;
        esac
    done
}

# Bazel accepts all three spellings for a root-package target.
is_qualification_label() {
    case "$1" in
        bazel_qualification|:bazel_qualification|//:bazel_qualification) return 0 ;;
        *) return 1 ;;
    esac
}

# Never let shell credentials/startup hooks enter Bazel or its event stream.
clean_environment() {
    local host_integration="${DEVCONTAINER_HOST_INTEGRATION:-0}"
    [[ "$host_integration" == 0 || "$host_integration" == 1 ]] || { error 'Host integration opt-in must be 0 or 1.'; return 2; }
    /usr/bin/env -i HOME="$HOME" USER="$(/usr/bin/id -un)" LOGNAME="$(/usr/bin/id -un)" \
        PATH=/usr/bin:/bin:/usr/sbin:/sbin LANG=en_US.UTF-8 LC_ALL=en_US.UTF-8 \
        TMPDIR="$BAZEL_ROOT/tmp" TMP="$BAZEL_ROOT/tmp" TEMP="$BAZEL_ROOT/tmp" \
        DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}" \
        GIT_TERMINAL_PROMPT=0 GIT_ASKPASS=/usr/bin/false GCM_INTERACTIVE=never \
        GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=credential.helper GIT_CONFIG_VALUE_0= \
        SSH_ASKPASS=/usr/bin/false SSH_ASKPASS_REQUIRE=never GIT_SSH_COMMAND='/usr/bin/ssh -oBatchMode=yes' \
        PYTHONDONTWRITEBYTECODE=1 DEVCONTAINER_HOST_INTEGRATION="$host_integration" "$@"
}

# Assemble a nonempty argument array, including on macOS Bash 3.2 query paths.
run_bazel() {
    local repo="$1" command="$2" invocation="$3" executable="$4" profile="$5"
    shift 5
    local part group mirror mirror_uri imported selected imported_layers expected_groups=0 observed_groups=0
    local bazel_args=() group_args=()
    bazel_args=(--nosystem_rc --nohome_rc --noworkspace_rc "--bazelrc=$repo/.bazelrc"
        "--output_user_root=$BAZEL_ROOT/output" "--host_jvm_args=-Djava.io.tmpdir=$TMPDIR"
        "$command" "--config=$profile")
    if [[ "$BAZEL_ROOT" != "$SSD_VOLUME/cf/bazel" ]]; then
        bazel_args+=(--lockfile_mode=error)
    fi
    while IFS= read -r -d '' part; do bazel_args+=("$part"); done < <(execution_arguments "$@")
    if [[ "$(prebuilt_argument_parser "$@")" == 1 ]]; then
        imported="$(clean_environment /usr/bin/env PATH=/usr/bin:/bin:/opt/homebrew/bin:/usr/local/bin \
            /usr/bin/python3 "$TOOL_DIRECTORY/artifacts/import_argument_parser.py" prepare)" || return
        selected="$(printf '%s' "$imported" | /usr/bin/plutil -extract selected raw -)" || return
        [[ "$selected" == /* && -d "$selected" && ! -L "$selected" ]] || {
            error 'Compiled ArgumentParser has no admitted selected repository.'; return 2;
        }
        bazel_args+=("--override_repository=+dependencies+swiftpkg_swift_argument_parser=$selected")
    fi
    while IFS= read -r group; do
        [[ -n "$group" ]] || continue
        group_args+=(--group "$group")
        ((expected_groups += 1))
    done < <(prebuilt_groups "$@")
    if ((expected_groups > 0)); then
        imported_layers="$(clean_environment /usr/bin/env PATH=/usr/bin:/bin:/opt/homebrew/bin:/usr/local/bin \
            /usr/bin/python3 "$TOOL_DIRECTORY/artifacts/import_layers.py" prepare \
            --profile "$profile" "${group_args[@]}")" || return
        while IFS=$'\t' read -r group mirror mirror_uri; do
            [[ -n "$group" && "$mirror" == /* && -f "$mirror" && ! -L "$mirror" &&
               "$mirror_uri" == file:///* && "$mirror_uri" != *' '* && "$mirror_uri" != *'#'* ]] || {
                error 'Compiled group has no admitted local archive.'; return 2;
            }
            case "$group" in
                foundation) bazel_args+=("--repo_env=DEVCONTAINER_FOUNDATION_LAYER_MIRROR=$mirror_uri") ;;
                containerization) bazel_args+=("--repo_env=DEVCONTAINER_CONTAINERIZATION_LAYER_MIRROR=$mirror_uri") ;;
                engine-api) bazel_args+=("--repo_env=DEVCONTAINER_ENGINE_API_LAYER_MIRROR=$mirror_uri") ;;
                container-sdk) bazel_args+=("--repo_env=DEVCONTAINER_CONTAINER_SDK_LAYER_MIRROR=$mirror_uri") ;;
                *) error 'Compiled group selection is not finite.'; return 2 ;;
            esac
            ((observed_groups += 1))
        done <<< "$imported_layers"
        [[ "$observed_groups" == "$expected_groups" ]] || {
            error 'Compiled group importer returned an incomplete set.'; return 2;
        }
    fi
    for part in "$@"; do
        if [[ "$part" == --config=release && "$command" =~ ^(build|test|coverage|cquery|aquery)$ ]]; then
            local source_commit source_dirty
            source_commit="$(/usr/bin/plutil -extract commit raw "$invocation/inputs-before.json")" || return
            [[ "$source_commit" =~ ^[a-f0-9]{40}$ ]] || { error 'Release build requires captured source identity.'; return 2; }
            source_dirty="$(/usr/bin/plutil -extract dirty raw "$invocation/inputs-before.json")" || return
            [[ "$source_dirty" == true || "$source_dirty" == false ]] || { error 'Release build requires captured source cleanliness.'; return 2; }
            bazel_args+=("--define=DEVCONTAINER_COMMIT=$source_commit" --define=DEVCONTAINER_BUILD_LANE=candidate
                "--define=DEVCONTAINER_SOURCE_DIRTY=$source_dirty")
            break
        fi
    done
    case "$command" in
        build|test|coverage) bazel_args+=("--disk_cache=$BAZEL_ROOT/cache") ;;
        *) : ;; # Query commands have no action cache.
    esac
    case "$command" in
        test|coverage)
            # Hosted jobs have private runner scratch. A second workspace
            # hash there would overflow Darwin's 104-byte Unix socket paths.
            if [[ "$BAZEL_ROOT" == "$SSD_VOLUME/cf/bazel" ]]; then
                local scratch_key
                scratch_key="$(printf '%s' "$repo" | /usr/bin/shasum -a 256)" || return
                bazel_args+=("--test_tmpdir=$BAZEL_ROOT/t/${scratch_key:0:12}")
            else
                bazel_args+=("--test_tmpdir=$BAZEL_ROOT/t" "--test_env=DEVCONTAINER_HOSTED_BAZEL_ROOT=$BAZEL_ROOT")
            fi ;;
        *) : ;; # Only test executions need test scratch.
    esac
    local measurement=()
    case "$command" in
        build|test|coverage) measurement=(/usr/bin/python3 "$TOOL_DIRECTORY/build_timing.py" measure "$invocation/timing.json" "$profile" --) ;;
        *) : ;; # Diagnostics do not create build timing observations.
    esac
    clean_environment ${measurement[@]+"${measurement[@]}"} "$executable" "${bazel_args[@]}" \
        "--repository_cache=$BAZEL_ROOT/repository" "--build_event_json_file=$invocation/events.json"
}

# Run Bazel once and seal reports while the workspace output lease is held.
execute_invocation() {
    local repo="$1" command="$2" invocation="$3" executable="$4" profile="$5"
    shift 5
    local part group suite="" inventory=unit status=0 validation=0 imported output_base selected sdk_prebuilt=0
    local group_args=()
    # Bazel info emits no BEP. It is a leased diagnostic, not retained build proof.
    if [[ "$command" == info ]]; then
        run_bazel "$repo" "$command" "$invocation" "$executable" "$profile" "$@"
        return
    fi
    /usr/bin/python3 "$TOOL_DIRECTORY/input_identity.py" "$repo" --tooling "$TOOL_DIRECTORY" > "$invocation/inputs-before.json" || return
    if [[ "$command" == aquery ]]; then
        # Retain the exact configured action graph before returning it to the
        # caller; the compiled consumer proof replays this owned byte stream.
        run_bazel "$repo" "$command" "$invocation" "$executable" "$profile" "$@" \
            > "$invocation/aquery.stdout.log" || status=$?
        cat "$invocation/aquery.stdout.log" || validation=$?
    else
        run_bazel "$repo" "$command" "$invocation" "$executable" "$profile" "$@" || status=$?
    fi
    if [[ "$status" == 0 && "$(prebuilt_argument_parser "$@")" == 1 ]]; then
        imported="$(clean_environment /usr/bin/env PATH=/usr/bin:/bin:/opt/homebrew/bin:/usr/local/bin \
            /usr/bin/python3 "$TOOL_DIRECTORY/artifacts/import_argument_parser.py" prepare)" || validation=$?
        if [[ "$validation" == 0 ]]; then
            selected="$(printf '%s' "$imported" | /usr/bin/plutil -extract selected raw -)" || validation=$?
            output_base="$(clean_environment "$executable" --nosystem_rc --nohome_rc --noworkspace_rc \
                "--bazelrc=$repo/.bazelrc" "--output_user_root=$BAZEL_ROOT/output" \
                "--host_jvm_args=-Djava.io.tmpdir=$TMPDIR" info output_base)" || validation=$?
        fi
        if [[ "$validation" == 0 ]]; then
            clean_environment /usr/bin/python3 "$TOOL_DIRECTORY/artifacts/import_argument_parser.py" \
                verify-origin --output-base "$output_base" --selected "$selected" || validation=$?
        fi
    fi
    if [[ "$status" == 0 && "$validation" == 0 ]]; then
        while IFS= read -r group; do
            [[ -z "$group" ]] || group_args+=(--group "$group")
        done < <(prebuilt_groups "$@")
        if ((${#group_args[@]} > 0)); then
            [[ -n "$output_base" ]] || { error 'Compiled group lacks a Bazel output base.'; return 2; }
            clean_environment /usr/bin/env PATH=/usr/bin:/bin:/opt/homebrew/bin:/usr/local/bin \
                /usr/bin/python3 "$TOOL_DIRECTORY/artifacts/import_layers.py" verify-origin \
                --profile "$profile" "${group_args[@]}" --output-base "$output_base" || validation=$?
        fi
    fi
    for part in "$@"; do
        [[ "$part" != --config=prebuilt-container-sdk ]] || sdk_prebuilt=1
    done
    if [[ "$status" == 0 && "$validation" == 0 && "$sdk_prebuilt" == 0 &&
          "$(requires_loaded_container_source "$@")" == 1 ]]; then
        case "$command" in
            build|test|coverage)
                if [[ -z "$output_base" ]]; then
                    output_base="$(clean_environment "$executable" --nosystem_rc --nohome_rc --noworkspace_rc \
                        "--bazelrc=$repo/.bazelrc" "--output_user_root=$BAZEL_ROOT/output" \
                        "--host_jvm_args=-Djava.io.tmpdir=$TMPDIR" info output_base)" || validation=$?
                fi
                if [[ "$validation" == 0 ]]; then
                    clean_environment /usr/bin/python3 "$TOOL_DIRECTORY/source_graph.py" \
                        --output-base "$output_base" --profile "$profile" \
                        --output "$invocation/source-graph.json" >/dev/null || validation=$?
                fi ;;
            *) : ;; # Other launcher commands do not produce source-graph evidence.
        esac
    fi
    /usr/bin/python3 "$TOOL_DIRECTORY/input_identity.py" "$repo" --tooling "$TOOL_DIRECTORY" \
        --verify "$invocation/inputs-before.json" > "$invocation/inputs-after.json" || validation=$?
    if [[ ( "$command" == coverage || "$command" == test ) && "$status" == 0 && "$validation" == 0 ]]; then
        for part in "$@"; do
            if is_qualification_label "$part"; then suite=qualification; fi
            case "$part" in
                source_tests|:source_tests|//:source_tests|unit|:unit|//:unit|unit_stock|:unit_stock|//:unit_stock|unit_enhanced|:unit_enhanced|//:unit_enhanced) suite=source ;;
                coverage_stock|:coverage_stock|//:coverage_stock|coverage_enhanced|:coverage_enhanced|//:coverage_enhanced) suite=source; inventory="unit-cli" ;;
                *) : ;; # Focused targets retain raw evidence without a whole-suite claim.
            esac
        done
        if [[ -n "$suite" ]]; then
            local report=qualification.json
            local evidence_args=(--inventory "$inventory")
            [[ "$suite" != source ]] || report=source-tests.json
            [[ "$command" != test ]] || evidence_args+=(--tests-only)
            if [[ "$suite" == source && ( -f "$repo/Tools/bazel/evidence-policy.json" || "$repo/Tools/bazel" != "$TOOL_DIRECTORY" ) ]]; then
                evidence_args+=(--policy "$repo/Tools/bazel/evidence-policy.json")
            fi
            /usr/bin/python3 "$TOOL_DIRECTORY/check_evidence.py" ${evidence_args[@]+"${evidence_args[@]}"} --suite "$suite" --profile "$profile" \
                "$invocation/events.json" > "$invocation/$report" || validation=$?
        fi
    fi
    printf '{"bazel_exit_code":%d,"validation_exit_code":%d,"suite":"%s"}\n' \
        "$status" "$validation" "$suite" > "$invocation/outcome.json"
    # Failed completed runs are retained too; an interrupted/incomplete BEP is
    # deliberately not sealed as a result. Nothing schedules a retry here.
    /usr/bin/python3 "$TOOL_DIRECTORY/retain_evidence.py" --scratch-root "$BAZEL_ROOT" "$invocation/events.json" || {
        error "Evidence retention failed; preserve $invocation before another invocation."; return 2;
    }
    [[ "$status" == 0 ]] || return "$status"
    return "$validation"
}

# Authenticate bytes before running downloaded tooling, including cache hits.
verify_digest() {
    local file="$1" expected="$2" actual
    [[ -f "$file" && ! -L "$file" ]] || return 1
    actual="$(/usr/bin/shasum -a 256 "$file")" || return
    [[ "${actual%% *}" == "$expected" ]]
}

# Export retained coverage, binding a quality gate to the selected source scope.
export_coverage_report() {
    local repo="$1" profile="$2" part inventory=unit inventory_seen=false
    local report_args=()
    shift 2
    while IFS= read -r -d '' part; do
        case "$part" in
            --inventory=unit|--inventory=unit-cli)
                [[ "$inventory_seen" == false ]] || { error 'Select exactly one coverage inventory.'; return 2; }
                inventory="${part#--inventory=}"; inventory_seen=true ;;
            *) report_args+=("$part") ;;
        esac
    done < <(execution_arguments "$@")
    [[ ${#report_args[@]} == 1 || ( ${#report_args[@]} == 3 && "${report_args[1]}" == --minimum-percent ) ]] || {
        error 'coverage-report requires ID [--minimum-percent N] [--inventory=unit|unit-cli] [--config=stock|enhanced].'; return 2;
    }
    if [[ ${#report_args[@]} == 3 ]]; then
        [[ -z "$(/usr/bin/git -C "$repo" status --porcelain)" ]] || {
            error 'Coverage quality gate requires a clean consumer checkout; use export-only for diagnosis.'; return 2;
        }
        report_args+=(--expected-commit "$(/usr/bin/git -C "$repo" rev-parse HEAD)" --expected-profile "$profile" --expected-inventory "$inventory")
        if [[ -f "$repo/Tools/bazel/evidence-policy.json" ]]; then
            report_args+=(--expected-policy "$repo/Tools/bazel/evidence-policy.json")
        fi
    elif [[ "$inventory_seen" == true ]]; then
        error 'Inventory selection requires a quality threshold; export-only preserves the recorded inventory.'; return 2
    fi
    clean_environment /usr/bin/python3 "$TOOL_DIRECTORY/coverage_report.py" "${report_args[@]}"
}

# Resolve and enrol storage before allowing build or test tooling to start.
main() {
    local workspace="" requested_workspace="${2:-}"
    if [[ "${1:-}" == --workspace ]]; then
        [[ $# -ge 3 && "$requested_workspace" == /* && -d "$requested_workspace" ]] || { error '--workspace requires an absolute repository and a command.'; return 2; }
        workspace="$(cd "$requested_workspace" && pwd -P)"
        shift 2
    fi
    local command="${1:---help}" repo config_root config metadata expected actual mount internal
    local executable partial invocation bazel_args=() pinned_version part profile workspace_key
    local first_argument second_argument
    export PATH=/usr/bin:/bin:/usr/sbin:/sbin
    case "$command" in
        -h|--help) usage; return 0 ;;
        configure|test-tools|activate-runtime|recover-runtime|parity-report|release-comparison|cleanup|restore-candidate|prepare-candidate|coverage-report|build-timings|acquire-releases|prepare-releases|prepare-guest-images|prepare-docker-cli|prepare-devcontainers-cli|build|test|coverage|query|cquery|aquery|info|shutdown) shift ;;
        *) usage >&2; error 'Unsupported command.'; return 2 ;;
    esac
    if [[ "$command" == parity-report ]]; then
        [[ -z "$workspace" ]] || { error 'parity-report reads the maintained repository contracts and does not accept --workspace.'; return 2; }
        validate_parity_report_arguments "$@" || return
        run_parity_report "$@"
        return
    fi
    [[ "$(uname -s)" == Darwin && "$(uname -m)" == arm64 ]] || { error 'This qualification launcher requires Apple silicon macOS.'; return 2; }
    validate_arguments "$@" || return
    profile="$(runtime_profile "$@")" || return
    prebuilt_argument_parser "$@" >/dev/null || return
    first_argument="${1:-}"
    second_argument="${2:-}"
    repo="${workspace:-$(cd "$TOOL_DIRECTORY/../.." && pwd -P)}"
    if [[ "$(prebuilt_argument_parser "$@")" == 1 && "$repo" != "$(cd "$TOOL_DIRECTORY/../.." && pwd -P)" ]]; then
        error 'Compiled ArgumentParser requires this repository and its own reviewed lock.'; return 2
    fi
    [[ -f "$repo/MODULE.bazel" && -f "$repo/.bazelrc" ]] || { error 'Workspace must declare its Bazel module and configuration.'; return 2; }
    read -r pinned_version < "$repo/.bazelversion"
    [[ "$pinned_version" == "$BAZEL_VERSION" ]] || { error 'Bazel version and verified bootstrap checksum disagree.'; return 2; }
    config_root="$HOME/Library/Application Support/ContainerFamily/retained/workflow"
    config="$config_root/ssd-volume.uuid"
    if [[ "$BAZEL_ROOT" == "$SSD_VOLUME/cf/bazel" ]]; then
        metadata="$(/usr/sbin/diskutil info -plist "$SSD_VOLUME")" || { error 'SSD is unavailable.'; return 2; }
        actual="$(printf '%s' "$metadata" | /usr/bin/plutil -extract VolumeUUID raw -)"
        mount="$(printf '%s' "$metadata" | /usr/bin/plutil -extract MountPoint raw -)"
        internal="$(printf '%s' "$metadata" | /usr/bin/plutil -extract Internal raw -)"
        [[ ! -L "$config" ]] || { error 'Refusing symlinked SSD enrolment.'; return 2; }
        if [[ "$command" == configure ]]; then
            [[ $# == 0 ]] || { error 'configure accepts no arguments.'; return 2; }
            validate_volume "$actual" "$actual" "$mount" "$internal" || return
            umask 077
            ensure_directory "$config_root" || return
            [[ "$(/usr/bin/stat -f %d "$config_root")" == "$(/usr/bin/stat -f %d "$HOME")" ]] || { error 'Retained configuration must be on internal home storage.'; return 2; }
            if [[ -e "$config" ]]; then
                read -r expected < "$config"
                validate_volume "$expected" "$actual" "$mount" "$internal" || return
            else
                printf '%s\n' "$actual" > "$config"
            fi
            printf 'Enrolled SSD %s. No build started.\n' "$actual"
            return
        fi
        expected="${CONTAINER_FAMILY_SSD_UUID:-}"
        if [[ -z "$expected" && -f "$config" ]]; then read -r expected < "$config"; fi
        validate_volume "$expected" "$actual" "$mount" "$internal" || return
    else
        case "$command" in
            build|test|cquery|aquery|info|shutdown) : ;;
            *) error 'This command requires the enrolled local SSD.'; return 2 ;;
        esac
    fi
    umask 077
    ensure_directory "$BAZEL_ROOT" || return
    for part in bootstrap tmp t output cache repository invocations locks; do
        ensure_directory "$BAZEL_ROOT/$part" || return
    done
    export TMPDIR="$BAZEL_ROOT/tmp" TMP="$BAZEL_ROOT/tmp" TEMP="$BAZEL_ROOT/tmp" PYTHONDONTWRITEBYTECODE=1
    ensure_directory "$config_root" || return
    if [[ "$command" == activate-runtime ]]; then
        clean_environment /usr/bin/python3 "$TOOL_DIRECTORY/../testing/native_activation.py" "$@"
        return
    fi
    if [[ "$command" == recover-runtime ]]; then
        clean_environment /usr/bin/python3 "$TOOL_DIRECTORY/../testing/recover_runtime.py" "$@"
        return
    fi
    if [[ "$command" == release-comparison ]]; then
        clean_environment /usr/bin/python3 "$TOOL_DIRECTORY/../testing/release_comparison.py" "$@"
        return
    fi
    if [[ "$command" == cleanup ]]; then
        clean_environment /usr/bin/python3 "$TOOL_DIRECTORY/hygiene.py" cleanup "$@"
        return
    fi
    if [[ "$command" == acquire-releases || "$command" == prepare-releases || "$command" == prepare-guest-images || "$command" == prepare-docker-cli || "$command" == prepare-devcontainers-cli ]]; then
        if [[ "$command" == prepare-guest-images ]]; then
            [[ $# -ge 1 ]] || { error "$command requires LOCK [--offline] [--source-archive NAME=ABSOLUTE_PATH]."; return 2; }
        else
            [[ $# == 1 || ( $# == 2 && "$second_argument" == --offline ) ]] || { error "$command requires LOCK [--offline]."; return 2; }
        fi
        local release_helper=release_inputs.py
        if [[ "$command" == prepare-releases ]]; then
            release_helper=prepare_releases.py
            ensure_directory "$BAZEL_ROOT/prepared-releases" || return
            ensure_directory "$config_root/prepared-receipts" || return
        fi
        if [[ "$command" == prepare-guest-images ]]; then
            release_helper=prepare_guest_images.py
        fi
        if [[ "$command" == prepare-docker-cli ]]; then
            release_helper=prepare_docker_cli.py
        fi
        if [[ "$command" == prepare-devcontainers-cli ]]; then
            release_helper=prepare_devcontainers_cli.py
        fi
        clean_environment /usr/bin/lockf -k -t 300 "$BAZEL_ROOT/locks/reference-store.lock" \
            /usr/bin/python3 "$TOOL_DIRECTORY/$release_helper" "$@"
        return
    fi
    if [[ "$command" == prepare-candidate ]]; then
        [[ $# == 1 || ( $# == 2 && "$second_argument" == --family=container-compose ) ]] || { error 'prepare-candidate requires ID [--family=container-compose].'; return 2; }
        clean_environment /usr/bin/lockf -k -t 300 "$BAZEL_ROOT/locks/reference-store.lock" \
            /usr/bin/python3 "$TOOL_DIRECTORY/prepare_candidate.py" "$@"
        return
    fi
    if [[ "$command" == restore-candidate ]]; then
        [[ $# == 1 ]] || { error 'restore-candidate requires one retained invocation ID.'; return 2; }
        clean_environment /usr/bin/python3 "$TOOL_DIRECTORY/retain_evidence.py" --restore-candidate "$first_argument"
        return
    fi
    if [[ "$command" == coverage-report ]]; then
        export_coverage_report "$repo" "$profile" "$@"
        return
    fi
    if [[ "$command" == build-timings ]]; then
        [[ $# == 1 || ( $# == 3 && "$second_argument" == --baseline ) ]] || { error 'build-timings requires ID [--baseline ID].'; return 2; }
        clean_environment /usr/bin/python3 "$TOOL_DIRECTORY/build_timing.py" report "$@"
        return
    fi
    if [[ "$command" == test-tools ]]; then
        [[ $# == 0 ]] || { error 'test-tools accepts no arguments.'; return 2; }
        export PYTHONDONTWRITEBYTECODE=1
        exec /usr/bin/python3 -m unittest discover -s "$TOOL_DIRECTORY" -p 'test_*.py'
    fi
    export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
    [[ -d "$DEVELOPER_DIR/Platforms/MacOSX.platform" ]] || {
        error 'DEVELOPER_DIR must select full Xcode, not standalone Command Line Tools.'; return 2;
    }
    executable="$BAZEL_ROOT/bootstrap/bazel-$BAZEL_VERSION-darwin-arm64"
    if ! verify_digest "$executable" "$BAZEL_SHA256"; then
        [[ ! -e "$executable" && ! -L "$executable" ]] || { error 'Cached Bazel failed verification; preserve it for diagnosis.'; return 2; }
        partial="$(mktemp "$BAZEL_ROOT/tmp/bazel.XXXXXX")"
        if ! /usr/bin/curl --fail --silent --show-error --location --proto '=https' --tlsv1.2 \
            -o "$partial" "https://releases.bazel.build/$BAZEL_VERSION/release/bazel-$BAZEL_VERSION-darwin-arm64" \
            || ! verify_digest "$partial" "$BAZEL_SHA256"; then
            rm -f "$partial"
            error 'Bazel download failed verification.'; return 2
        fi
        chmod 700 "$partial"
        mv "$partial" "$executable"
    fi
    bazel_args=(--nosystem_rc --nohome_rc --noworkspace_rc "--bazelrc=$repo/.bazelrc"
        "--output_user_root=$BAZEL_ROOT/output" "--host_jvm_args=-Djava.io.tmpdir=$TMPDIR")
    cd "$repo"
    case "$command" in
        shutdown) [[ $# == 0 ]] || { error 'shutdown accepts no arguments.'; return 2; }
            clean_environment "$executable" "${bazel_args[@]}" shutdown ;;
        *) if [[ "$command" == info ]]; then
                # info writes no BEP, so do not leave an empty run directory.
                invocation="$BAZEL_ROOT/invocations/diagnostic-info"
            else
                invocation="$(mktemp -d "$BAZEL_ROOT/invocations/run.XXXXXX")"
                clean_environment /usr/bin/python3 "$TOOL_DIRECTORY/hygiene.py" register "$invocation" "$repo" --scratch-root "$BAZEL_ROOT" || return
                printf 'Bazel evidence: %s\n' "$invocation" >&2
            fi
            workspace_key="$(printf '%s' "$repo" | /usr/bin/shasum -a 256)"
            # The child expands its own positional arguments under the lease.
            # shellcheck disable=SC2016
            clean_environment /usr/bin/lockf -k -t 300 "$BAZEL_ROOT/locks/${workspace_key%% *}.lock" \
                /bin/bash -c 'source "$1"; BAZEL_ROOT="$2"; shift 2; execute_invocation "$@"' _ "$SELF_PATH" \
                "$BAZEL_ROOT" "$repo" "$command" "$invocation" "$executable" "$profile" "$@" ;;
    esac
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then main "$@"; fi
