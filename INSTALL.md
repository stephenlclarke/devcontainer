# Installing devcontainer

<!-- markdownlint-disable MD013 -->

> Version 1.0.2 is the current release candidate. The latest published stable
> release remains 1.0.1 until the 1.0.2 archive has passed signing,
> notarization, parity, checksum, and Homebrew publication gates. The Apple
> runtime remains a separate installation.

`devcontainer` provides Dev Containers compatibility for Apple's stock
`container` runtime on Apple-silicon Macs running macOS Tahoe. It installs as a
standalone command and does not install, replace, relink, start, stop, or modify
an Apple container runtime. Its separate Homebrew service starts and stops only
the `devcontainer-engine` compatibility endpoint.

For a task-oriented walkthrough after installation, use the
[`USER_GUIDE.md`](USER_GUIDE.md). The exact release scope and known standards
gaps are in [`COMPATIBILITY.md`](COMPATIBILITY.md) and
[`CONFORMANCE.md`](CONFORMANCE.md).

## Installation Contract

The supported installation preserves these boundaries:

- Apple's stock `container` runtime is installed separately from Apple.
- `devcontainer` uses the `container` executable selected by explicit configuration or `PATH`.
- The selected runtime path and its resolved symlink target must both be named
  `container`; other runtime CLIs are rejected before launch.
- The runtime version probe must identify stock `apple/container` or the
  explicit `stephenlclarke/container` distribution. Other custom distributions
  and Docker-named provider configuration are rejected before project work.
- The packaged `devcontainer-docker` compatibility adapter is the only
  Docker-shaped client used by VS Code and the official Dev Containers CLI.
  It is project-owned software and is not the Docker CLI.
- Compatibility fields named `DOCKER_HOST`, `dockerPath`, and
  `dockerComposePath` resolve only to the package-owned `engine.sock` and
  adapters. They never select, proxy, or mount a Docker daemon socket.
- Explicit engine-socket configuration rejects `docker.sock` and
  `docker.raw.sock`, including symlink aliases, before any connection attempt.
- The packaged adapter performs a cached, side-effect-free identity probe before
  its first workload request and rejects any endpoint that is not the
  Apple-container-backed `devcontainer-engine`.
- The release bundles an exact stock-profile build of the native
  `container-compose` executable as its process-isolated multi-service
  implementation.
- Installing `devcontainer` never installs `stephenlclarke/container`.
- Installing `devcontainer` never removes or replaces Apple's `container`.
- Homebrew and archive installs use that private bundled copy by default; no
  external Compose formula is required.
- Installing `devcontainer` never links a Compose plugin into Apple's install root.
- The formula does not register itself under Apple's install root. An explicit
  `devcontainer plugin register` command owns one reversible symlink and refuses
  to replace a foreign registration.
- A missing or invalid bundled native Compose executable produces an actionable
  capability error, never a fallback to Docker software or an automatic
  runtime replacement.
- Compatibility-adapter environment overrides are ignored. An explicitly
  selected external Compose executable must report a semantic version, an
  exact 40-character commit, and the source `stephenlclarke/container-compose`
  before it receives a project command.

## Requirements

The prebuilt and Homebrew packages require:

- Apple silicon (`arm64`).
- macOS Tahoe 26 or later.
- Apple's stock `container` 1.4.1 runtime for the stock Apple backend.
- Local Network permission for the selected runtime's
  `container-runtime-linux` helper so published host ports can reach the
  container VM.
- Node.js. The native `container-compose` executable and normalizer are already
  contained in the release archive.
- A supported Xcode or Command Line Tools installation when required by Apple's runtime.

Real Docker may be installed only on a parity-test host as an isolated reference
oracle. Docker, Colima, Podman, and nerdctl are not supported product backends or
installation dependencies.

The release notes and `devcontainer version --format json` identify the exact
versions used for release validation.

## Verify The Runtime Before Installation

The supported installer does not change runtime state. Install Apple's signed
[`container` 1.4.1 package](https://github.com/apple/container/releases/tag/1.4.1),
then verify it before installing this project:

```sh
command -v container
container --version
container system version --format json
```

The stock-Apple backend must reject a runtime whose provenance identifies a custom distribution when strict stock mode is requested.

Do not remove Apple's package to install `devcontainer`. Do not install a custom runtime as a workaround for an installation check. Runtime compatibility gaps belong in the project's status ledger and issue template.

The first published-port operation can display a macOS Local Network privacy
prompt for the selected runtime's `container-runtime-linux` helper. Choose
**Allow**. Stock mode uses Apple's Developer-ID-signed helper; the optional
provider stack uses a separately installed helper. macOS can list them as
distinct entries. This is runtime permission, not permission for
`devcontainer` to scan the LAN.

## Homebrew Installation

The tap provides two explicit channels:

| Formula | Channel | Version form | Intended use |
| --- | --- | --- | --- |
| `devcontainer` | Stable | `MAJOR.MINOR.PATCH` | Default immutable release |
| `devcontainer-current` | Current | `current.RUN.SHA12` | Opt-in build from an immutable `current-SHA40` prerelease |

The currently published stable formula is legacy version 1.0.1. It still
declares Docker dependencies and therefore does **not** satisfy the Docker-free
installation contract in this document. Do not use 1.0.1 for a Docker-free
installation. The following stable command becomes the supported path after
the formula reports 1.0.2:

```sh
brew tap stephenlclarke/tap
brew trust --tap stephenlclarke/tap
brew install --formula stephenlclarke/tap/devcontainer
/usr/local/bin/container system start
brew services start stephenlclarke/tap/devcontainer
devcontainer doctor --container /usr/local/bin/container
```

Before starting the service, confirm that Homebrew selected the Docker-free
release:

```sh
brew info stephenlclarke/tap/devcontainer
devcontainer version --short
```

Both outputs must identify 1.0.2 or a later release whose compatibility
document explicitly retains this contract.

The live Current formula also predates the Docker-free candidate. Install a
Current build only after `brew info stephenlclarke/tap/devcontainer-current`
identifies an immutable build from the 1.0.2 source line and lists `node`, but
no Docker or external Compose dependency:

```sh
brew tap stephenlclarke/tap
brew trust --tap stephenlclarke/tap
brew install --formula stephenlclarke/tap/devcontainer-current
```

Stable and Current cannot coexist because both install the same commands. The optional Current formula declares a conflict with `devcontainer`; switch channels explicitly rather than mixing files:

```sh
brew uninstall --formula stephenlclarke/tap/devcontainer-current
brew install --formula stephenlclarke/tap/devcontainer
```

or:

```sh
brew uninstall --formula stephenlclarke/tap/devcontainer
brew install --formula stephenlclarke/tap/devcontainer-current
```

Neither formula may declare a dependency on a custom `container` runtime, an
external Compose formula, Docker, Colima, Podman, or nerdctl.

## Package Layout

The release archive contains:

```text
devcontainer-MAJOR.MINOR.PATCH/
devcontainer-MAJOR.MINOR.PATCH/bin/devcontainer
devcontainer-MAJOR.MINOR.PATCH/bin/devcontainer-compose
devcontainer-MAJOR.MINOR.PATCH/bin/devcontainer-engine
devcontainer-MAJOR.MINOR.PATCH/bin/devcontainer-docker
devcontainer-MAJOR.MINOR.PATCH/libexec/devcontainer-compose/LICENSE
devcontainer-MAJOR.MINOR.PATCH/libexec/devcontainer-compose/config.toml
devcontainer-MAJOR.MINOR.PATCH/libexec/devcontainer-compose/bin/compose
devcontainer-MAJOR.MINOR.PATCH/libexec/devcontainer-compose/resources/compose-normalizer
devcontainer-MAJOR.MINOR.PATCH/libexec/devcontainer-compose/resources/build-info.json
devcontainer-MAJOR.MINOR.PATCH/libexec/devcontainer-compose/resources/Package.resolved
devcontainer-MAJOR.MINOR.PATCH/libexec/devcontainer-compose/resources/go-modules.txt
devcontainer-MAJOR.MINOR.PATCH/libexec/devcontainer-compose/resources/container-compose.spdx.json
devcontainer-MAJOR.MINOR.PATCH/libexec/devcontainer-compose/resources/volume-initializer/compose-volume-initializer-linux-arm64
devcontainer-MAJOR.MINOR.PATCH/libexec/devcontainer-compose/resources/volume-initializer/compose-volume-initializer-linux-amd64
devcontainer-MAJOR.MINOR.PATCH/libexec/devcontainer-compose/THIRD-PARTY-NOTICES.txt
devcontainer-MAJOR.MINOR.PATCH/libexec/container/plugins/devcontainer/config.toml
devcontainer-MAJOR.MINOR.PATCH/libexec/container/plugins/devcontainer/bin/devcontainer
devcontainer-MAJOR.MINOR.PATCH/share/devcontainer/build-info.json
devcontainer-MAJOR.MINOR.PATCH/share/devcontainer/devcontainer.spdx.json
devcontainer-MAJOR.MINOR.PATCH/share/devcontainer/notarization.json
devcontainer-MAJOR.MINOR.PATCH/share/devcontainer/LICENSE
devcontainer-MAJOR.MINOR.PATCH/share/devcontainer/NOTICE.md
devcontainer-MAJOR.MINOR.PATCH/share/devcontainer/README.md
devcontainer-MAJOR.MINOR.PATCH/share/devcontainer/THIRD-PARTY-NOTICES.txt
devcontainer-MAJOR.MINOR.PATCH/share/devcontainer/com.github.stephenlclarke.devcontainer.plist.in
devcontainer-MAJOR.MINOR.PATCH/share/devcontainer/reference-cli/devcontainer.js
devcontainer-MAJOR.MINOR.PATCH/share/devcontainer/reference-cli/dist/spec-node/devContainersSpecCLI.js
devcontainer-MAJOR.MINOR.PATCH/share/devcontainer/reference-cli/LICENSE.txt
devcontainer-MAJOR.MINOR.PATCH/share/devcontainer/reference-cli/package.json
devcontainer-MAJOR.MINOR.PATCH/share/devcontainer/reference-cli/ThirdPartyNotices.txt
devcontainer-MAJOR.MINOR.PATCH/share/devcontainer/reference-cli/scripts/updateUID.Dockerfile
devcontainer-MAJOR.MINOR.PATCH/share/devcontainer/reference-cli/CHANGELOG.md
devcontainer-MAJOR.MINOR.PATCH/share/devcontainer/reference-cli/README.md
```

The `reference-cli` directory contains the checksum-pinned official
`@devcontainers/cli` distribution, including its license and third-party
notices. The bundled Compose directory contains a separate SPDX inventory and
complete legal texts for its exact SwiftPM graph, vendored Go build graph, and
Go standard library. The notarization record contains only the accepted submission ID,
status, and archive digest; it contains no credential material.

The packaged `README.md` points repository files, directories, and images at
the archive's exact source commit. Package verification rejects relative or
mismatched source links, so installed documentation cannot silently drift with
`main`.

Homebrew installs only the package payload under its own prefix and exposes
`devcontainer`, `devcontainer-engine`, `devcontainer-docker`, and
`devcontainer-compose` from that prefix's `bin` directory. It does not write
under Apple's package prefix or
`/usr/local/libexec/container-plugins`. Register the packaged Apple CLI plug-in
only after selecting and starting the intended runtime:

```sh
devcontainer plugin register
container devcontainer version
container devcontainer doctor
```

In current source builds, automatic install-root discovery has a five-second deadline and cleans up its owned probe before reporting failure. An explicit `--install-root` skips that probe. This bounded-discovery change is not included in the published 1.0.1 binary.

The command obtains `installRoot` from `container system status --format json`.
Use `--container` to select a container executable or `--install-root` for an
offline installation. If the runtime root is protected, rerun this single
registration command with the permissions required for that root. Remove only
the symlink owned by this package with:

```sh
devcontainer plugin unregister
```

## Use With The Official CLI And VS Code

The compatibility engine listens only on its user-owned Unix socket. The
packaged command injects the two project-owned adapter paths automatically:

```sh
devcontainer up --workspace-folder /path/to/project
```

For VS Code, set both adapter paths:

```json
{
  "dev.containers.dockerPath": "/opt/homebrew/bin/devcontainer-docker",
  "dev.containers.dockerComposePath": "/opt/homebrew/bin/devcontainer-compose"
}
```

Open the workspace and choose **Dev Containers: Reopen in Container**.

The two paths are project-owned adapters. The Compose wrapper always selects
native `container-compose`; there is no Docker Compose fallback.

## Verify The Installation

Verify the selected binary and embedded provenance:

```sh
command -v devcontainer
devcontainer version
devcontainer version --format json
devcontainer --help
devcontainer plugin status
container devcontainer version
```

Then verify that the Apple runtime remains the runtime the user installed:

```sh
command -v container
container system version --format json
```

The `devcontainer` output should show:

- Product version.
- Stable or Current lane.
- Source repository and exact commit.
- Release build type.
- `arm64` architecture.
- Build-time container distribution and provider identity.

`devcontainer doctor --format json` separately reports the configured socket,
selected Apple executable, detected runtime version, and optional Compose
provider probe. Static version output does not start or inspect a runtime.

Create a reviewable, privacy-redacted support archive with:

```sh
devcontainer diagnostics \
  --container /absolute/path/to/container \
  --compose /absolute/path/to/container-compose \
  --output "$PWD/devcontainer-diagnostics.tar.gz"
```

The command prints its JSON manifest to standard output before writing the
archive. The manifest lists every payload file, byte count, SHA-256 digest,
warning, and build identity. The archive contains bounded runtime probes,
configuration and state summaries, recent events, and bounded log tails.
Paths below the current home directory and credential-like values are
redacted. Inspect the manifest and archive before sharing either one.

## Verify Release Integrity

Every published channel includes an archive, portable SHA-256 sidecar, SPDX
SBOM, build-info file, package-verification result, and GitHub build-provenance
attestation. Packaging rejects unsafe archive paths, special or privileged
files, missing executables, metadata/SBOM mismatches, checksum errors, and
missing required notarization evidence before publication.

For a downloaded stable archive:

```sh
shasum -a 256 -c devcontainer-release-arm64.tar.gz.sha256
gh attestation verify devcontainer-release-arm64.tar.gz --repo stephenlclarke/devcontainer
tar -tzf devcontainer-release-arm64.tar.gz
```

Release packaging Developer ID signs every installed executable, verifies each
signature, submits a ZIP containing the exact staged payload through a keychain
profile, requires an `Accepted` response, and writes only the submission ID,
status, and archive digest into the final package. Verify an extracted binary:

```sh
codesign --verify --strict --verbose=2 devcontainer/bin/devcontainer
codesign --display --verbose=4 devcontainer/bin/devcontainer
```

The project does not claim that a standalone executable is stapled. Apple's
stapler does not support bare Mach-O command-line binaries. Release evidence
instead includes an accepted notary submission for a ZIP containing the exact
signed bytes distributed in the tarball.

## Backend Selection

The implemented user configuration uses explicit provider identities:

```sh
devcontainer configure \
  --backend stock \
  --compose-provider container-compose \
  --socket "$HOME/.local/state/devcontainer/engine.sock"

devcontainer configure \
  --backend container-compose \
  --compose-provider container-compose
```

`stock` selects this project's Apple runtime adapter. The
`container-compose` backend identity records enhanced-runtime ownership when
that runtime is selected explicitly. Both modes use the native
`container-compose` executable for multi-service planning and lifecycle; the
provider name does not imply Apple authorship.

Executable paths are explicit command or environment inputs:

```sh
devcontainer-engine --container /absolute/path/to/container
devcontainer doctor \
  --container /absolute/path/to/container \
  --compose /absolute/path/to/container-compose

DEVCONTAINER_COMPOSE_BIN=/absolute/path/to/container-compose \
  devcontainer-compose up
```

The Compose dispatcher applies this implemented precedence:

1. `DEVCONTAINER_COMPOSE_BIN`.
2. The private stock-profile executable bundled beside the release commands.
3. A development-only `container-compose` executable at one of the explicit
   Homebrew or `/usr/local` paths.

Failure to resolve that native executable stops before side effects. The
dispatcher never searches for or launches `docker`, `docker-compose`, Docker
Desktop, or Colima.

Project ownership is then recorded in the state database. `devcontainer
backend set`, `show`, and `reset` provide explicit project-scoped control and
prevent a provider change while owned resources remain.

## Native container-compose Provider

`container-compose` remains independently maintained, but every release archive
contains an exact stock-profile build and its exact provenance. Homebrew and
archive users do not install another Compose component for stock Apple mode.

The optional `stephenlclarke/tap/container-compose` installation is used only
when a user explicitly selects the separately fingerprinted enhanced stack.
It is never installed by this formula and is not needed for stock mode. An
enhanced Container installation remains an independent, explicit user choice.

Stop the compatibility service and switch the separately installed Apple
runtime distribution before running against the Compose stack:

```sh
brew services stop stephenlclarke/tap/devcontainer
/usr/local/bin/container system stop
/opt/homebrew/bin/container system start
DEVCONTAINER_CONTAINER_BIN=/opt/homebrew/bin/container \
  /opt/homebrew/bin/devcontainer-engine
```

In another shell, select the Compose provider and enhanced runtime explicitly:

```sh
DEVCONTAINER_COMPOSE_PROVIDER=container-compose \
DEVCONTAINER_COMPOSE_BIN=/opt/homebrew/bin/container-compose \
DEVCONTAINER_CONTAINER_BIN=/opt/homebrew/bin/container \
  devcontainer up --workspace-folder /path/to/project
```

This foreground form makes the non-stock runtime choice visible. Stop it with
Control-C, then restore the stock runtime and compatibility service with:

```sh
/opt/homebrew/bin/container system stop
/usr/local/bin/container system start
brew services start stephenlclarke/tap/devcontainer
```

Provider discovery verifies the configured executable with:

```sh
/explicit/path/to/container-compose version --format json
```

It also inspects the active runtime provenance. If the provider uses a custom
runtime, `devcontainer` reports that fact and does not describe the result as
stock-Apple compatibility.

When a Dev Container configuration requires Compose and no explicit provider is usable, the command should stop before side effects with:

- The missing capability.
- The provider path that was checked.
- The detected runtime distribution.
- A link to project compatibility documentation.
- No automatic installation command.

## Source Builds

The implemented source-build entry points are:

```sh
make check
make test
make build-release
make package-release
```

A source build does not require a custom runtime unless the developer explicitly invokes the optional Compose-provider parity target.

Local development binaries report lane `development`. They must not impersonate
stable or Current packages.

## Upgrading

Stable users upgrade with:

```sh
brew upgrade stephenlclarke/tap/devcontainer
```

Current users upgrade with:

```sh
brew upgrade stephenlclarke/tap/devcontainer-current
```

An upgrade changes only `devcontainer` files in the Homebrew prefix. It must not restart the Apple runtime, install a provider, or alter user container data.

## Uninstalling

Uninstall the stable package with:

```sh
brew uninstall --formula stephenlclarke/tap/devcontainer
```

or:

```sh
brew uninstall --formula stephenlclarke/tap/devcontainer-current
```

Uninstall removes only the formula-owned `devcontainer` payload. It must not remove:

- Apple's `container` package.
- Docker.
- `container-compose`.
- Images, containers, networks, volumes, caches, or Dev Container project data owned by another runtime.

## Troubleshooting

If an internally reachable container service resets its published host
connection, inspect Apple's system log:

```sh
container system logs --last 5m |
  grep -E 'forwarder|No route to host|connect failed'
```

`No route to host` from `container-runtime-linux` while the container VM
address is directly reachable means macOS denied the selected helper's Local
Network access. Open **System Settings → Privacy & Security → Local Network**
and enable the relevant `container` or `container-runtime-linux` entry, then
restart that runtime. If both stock and provider lanes are installed, authorize
each helper separately:

```sh
container system stop
container system start
```

Apple documents the privacy model in
[TN3179](https://developer.apple.com/documentation/technotes/tn3179-understanding-local-network-privacy)
and the expected `--publish` behavior in the
[`apple/container` how-to](https://github.com/apple/container/blob/main/docs/how-to.md#forward-traffic-from-localhost-to-your-container).

Before filing an issue, capture:

```sh
uname -m
sw_vers
command -v devcontainer
devcontainer version --format json
command -v container
container system version --format json
```

For an explicitly configured Compose provider, also capture:

```sh
/explicit/path/to/container-compose version --format json
```

Remove credentials, registry tokens, private registry names, proprietary configuration, SSH keys, certificates, and personal data before sharing logs.

Do not resolve a failed stock-runtime check by uninstalling Apple software or installing a custom fork. Report the mismatch so the compatibility boundary can be fixed or documented.
