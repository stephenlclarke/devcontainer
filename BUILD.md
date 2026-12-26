# Build and development guide

## Current status

The repository contains the implemented Swift package, Docker Engine protocol
compatibility service, stock Apple runtime adapter, privately bundled native
`container-compose` provider, command-line tools, tests, parity harness, DocC
site, and package/Homebrew tooling.

Hosted-safe development is fully automated. Live runtime parity remains a
separate trusted-runner activity: building or testing this package never
starts, stops, installs, or replaces a developer's Apple container runtime.

## Development host

| Work | Required host |
| --- | --- |
| Build, tests, coverage, sanitizers, and DocC | Apple-silicon macOS 15 or later, Xcode 26/Swift 6.2, Python 3, Ruby 2.7 or newer with JSON and Psych, GNU Make |
| Live stock Apple parity | Physical Apple-silicon macOS 26 host with the pinned stock `container` release |
| Live Compose parity | Reserved physical Apple-silicon host with pinned `container-compose` and its declared matched stack; the workflow serializes this lane when sharing the stock/Docker host |
| VS Code end-to-end parity | Physical Apple-silicon host with a logged-in GUI session and the pinned VS Code/VSIX artifacts |

Run the non-mutating prerequisite probe first:

```console
make bootstrap
```

It requires `swift`, `python3`, Ruby 2.7 or newer with its standard JSON and
Psych YAML libraries, `make`, and `git`, and reports missing optional quality
tools. The full local quality aggregate also expects `actionlint`,
`markdownlint`, `shellcheck`, `swiftformat`, and `swiftlint`.

Run the Docker-less product-boundary audit independently with:

```console
python3 Tools/ci/check-dockerless-product.py
```

It is also mandatory within `make lint`; only the isolated parity oracle is
permitted to discover or execute real Docker. Colima, Podman, and nerdctl are
never candidate, build, package, or installation dependencies. Package
identities, source repositories, linked libraries, frameworks, and linker flags
are checked by the same fail-closed audit. Candidate
adapter processes also authenticate the local `devcontainer-engine` endpoint
before their first workload request, so renaming a foreign runtime socket does
not bypass the boundary.

## Package structure

The package targets enforce the provider boundary described in
[DESIGN.md](DESIGN.md):

```text
DevContainerVersionGenerator -> GenerateDevContainerVersion -> DevContainerModel
DevContainerModel -> DevContainerRuntimeSPI
DevContainerRuntimeSPI -> DevContainerState -> DevContainerCore
ContainerEngineWire -> DevContainerDockerAPI
ContainerEngineRouter -> DevContainerDockerAPI
DevContainerCore -> DevContainerDockerAPI
DevContainerRuntimeSPI -> DevContainerAppleRuntime
DevContainerRuntimeSPI -> DevContainerComposeProvider
DevContainerDockerAPI -> DevContainerTestSupport
ContainerEngineRuntimeSPI -> DevContainerService
ContainerEngineProviderSession -> DevContainerService
ContainerUnixHTTPServer -> DevContainerService
```

The four executable products are:

| Product | Purpose |
| --- | --- |
| `devcontainer` | Configure, diagnose, and inspect the local compatibility installation and durable provider claims |
| `devcontainer-engine` | Translate requests to stock Apple runtime operations; normal mode starts its private provider session behind the embedded shared gateway, while `--provider-socket` exposes only that private session to a separately managed gateway |
| `devcontainer-docker` | Present the Docker CLI-compatible command surface expected by the official Dev Containers CLI and VS Code while connecting only to the project-owned Apple-backed socket |
| `devcontainer-compose` | Docker-shaped invocation adapter that selects the bundled stock-profile native `container-compose` executable or an explicit development override |

Only `DevContainerAppleRuntime` links Apple runtime products. The Compose
provider invokes an executable and has no `ComposeCore` or custom Apple-stack
source dependency.

The exact `container-engine-api` dependency also provides the shared
`container-engine` development executable. It owns the public user socket,
generated API 1.44 through 1.53 route ledger, persistent provider selection,
and fail-closed provider dispatch. Release packages embed that gateway in
`devcontainer-engine`; they do not install a separate `container-engine`
command.

`Package.resolved` is authoritative. CI copies it, resolves the package, and
fails if resolution changes the copy. Use:

```console
make resolve
git diff --exit-code -- Package.resolved
```

## Build commands

The [opt-in native Bazel workflow](docs/bazel-workflow.md) builds all three project executables with exact stock or enhanced pins. Run `make bazel-configure`, then `make bazel-build` and `make bazel-unit`; select stock with `BAZEL_PROFILE=stock`. `make bazel-package` creates and retains an unsigned candidate; `Tools/bazel/run.sh restore-candidate INVOCATION-ID` restores its verified bytes without rebuilding. Bazel scratch/cache storage is restricted to the enrolled external SSD, with completed evidence retained internally. This path does not yet replace signing, release publication or runtime parity.

`make bazel-coverage-report INVOCATION=ID` restores exact retained LCOV and exports Sonar generic XML on SSD without another test execution. It rejects dirty or invalid source-unit receipts. The output receipt retains the original commit/profile and must be matched to the scanned source before any Sonar upload; existing scanner targets remain unchanged.

```console
make build
make build-release
```

`make build` uses exact resolved dependencies. `make build-release` injects the
current commit and release lane through the `GenerateDevContainerVersion`
SwiftPM build-tool plug-in. The generator declares `Makefile` as an input, so a
version change invalidates SwiftPM's generated-source cache.
`DEVCONTAINER_VERSION` in `Makefile` is the only editable product version.

Useful direct commands are:

```console
swift build --disable-automatic-resolution
swift run --disable-automatic-resolution devcontainer version --format json
swift run --disable-automatic-resolution devcontainer-engine --help
```

The dependency-first shared-gateway development path starts `devcontainer-engine --provider-socket PRIVATE_PATH`, then starts `container-engine --provider-socket PRIVATE_PATH --socket PUBLIC_PATH --state-directory PRIVATE_STATE`. Both sockets are local Unix sockets; the provider socket and parent directory are private to the current user, and the gateway refuses a provider identity that differs from its persisted selection.

## Hosted-safe test workflow

The normal development loop is:

```console
make format-check
make lint
make test
make coverage-check
make docs
make parity-manifest
```

Or run the aggregate:

```console
make check
```

`make check` is deliberately safe for a workstation that is also running
unrelated Apple containers. It uses in-memory or process fakes and temporary,
user-owned sockets; it does not invoke a live `container system` operation.

The Swift test harness prebuilds the tests and service executable. With Swift
6.3 from Xcode 26.6 it loads the aggregate bundle through Xcode's Swift Testing
helper, avoiding a reproducible hosted-runner launch stall. With Swift 6.4 from
Xcode 27 it asks the same selected Swift executable to launch the already-built
per-target bundles using `--skip-build`; this version-based selection also
prevents a stale aggregate bundle from an older toolchain from being executed.
Both paths retain the supported Swift Testing runtime, explicit serial
execution, and exact service executable. The
harness writes complete output to `.build/swift-test.log`, bounds execution,
and refuses signal-based success fallbacks during coverage. The current suite
covers model, state, core, Docker-wire, Apple-adapter, Compose-provider,
service-process, fault, and concurrency behavior.

Host-process integration tests are opt-in:

```console
make test-integration
```

They start only repository-built processes with isolated temporary paths.

## Coverage

```console
make coverage-check
```

The coverage pipeline:

1. builds instrumented test binaries and the service executable in
   `SWIFT_COVERAGE_SCRATCH_PATH`
   (default `.build/coverage`);
2. runs those prebuilt tests with code coverage enabled;
3. builds and exercises both CLI products as instrumented executables;
4. merges every non-empty profile with `llvm-profdata`;
5. exports LLVM JSON;
6. writes `coverage.lcov` and Sonar generic `coverage.xml` from the same unique
   executable-line map;
7. fails below 90% aggregate first-party line coverage.

CI additionally supplies `SWIFT_COVERAGE_BASE`, so the same command fails below
90% coverage on executable lines changed since the pull-request merge base or
the protected-main comparison commit:

```console
make coverage-check SWIFT_COVERAGE_BASE=origin/main
```

Uncovered changed lines are printed as paths and line numbers and become GitHub
source annotations. Percentages are compared before display rounding.

## Memory and concurrency checks

The following targets run on GitHub-hosted Actions only. On local and
self-hosted machines they stop before building any instrumented code:

```console
make test-asan
make test-tsan
```

AddressSanitizer uses `SWIFT_ASAN_SCRATCH_PATH` (default `.build/asan`);
ThreadSanitizer uses `SWIFT_TSAN_SCRATCH_PATH` (default `.build/tsan`). Both
run the complete Swift suite without test parallelism and retain full logs in
`.build/swift-asan.log` and `.build/swift-tsan.log`. A sanitizer diagnostic,
test failure, empty run, or unaccepted helper termination fails the target.
SwiftPM builds each sanitizer's test binaries and service executable before
starting the bounded test execution. The execution loads that exact bundle
through Xcode's Swift Testing helper and receives the exact service executable
path, so a clean hosted compile cannot consume the test timeout or resolve a
stale product.

Each hosted job has an isolated checkout, resolves the exact dependency graph
once in `.build`, and overrides its lane scratch path to `.build`. This avoids
materializing the same large SwiftPM checkout twice while preserving the
separate local defaults needed for sequential developer runs.

These checks cover first-party host code. They do not claim that an upstream
Apple service or guest binary was sanitizer-instrumented.

## CLI development

Build first, then use an isolated configuration and state root:

```console
export DEVCONTAINER_CONFIG="$PWD/.build/manual/config.toml"
export DEVCONTAINER_STATE="$PWD/.build/manual/state.sqlite"
export DEVCONTAINER_SOCKET="$PWD/.build/manual/engine.sock"

.build/debug/devcontainer configure \
  --backend stock \
  --compose-provider container-compose \
  --socket "$DEVCONTAINER_SOCKET"
.build/debug/devcontainer context --format shell
.build/debug/devcontainer doctor --format json
.build/debug/devcontainer diagnostics \
  --output "$PWD/.build/manual/devcontainer-diagnostics.tar.gz"
```

The `context` command prints an explicit `DOCKER_HOST`; it does not change the
user's default Docker context. `backend show`, `backend set`, and
`backend reset` operate on a project-scoped durable claim. Reset fails while
the state database still owns resources.

To test dispatch without a real Compose installation, set
`DEVCONTAINER_COMPOSE_BIN` to a deterministic fixture executable. The selected
external command receives a hardened environment and an explicit compatibility
socket. Product code never searches for or launches `docker`, `docker-compose`,
Docker Desktop, Colima, Podman, or nerdctl.

## Parity harness

Manifest and harness tests are hosted-safe:

```console
make parity-manifest
python3 -m unittest discover Tools/parity
```

Live lane targets are intentionally explicit:

```console
make parity-docker
make parity-apple-stock
make parity-container-compose
make parity
make parity-vscode
```

Each lane requires its dedicated runner label, exact pin preflight, isolated
application root, socket, state database, workspace, evidence directory, and
resource prefix. Do not run a live lane on a host being used by another
container project unless its owner has reserved the runner for that lane.

The aggregate stores raw and normalized observations under
`.build/parity`. Comparison permits only the nondeterminism defined in the
manifest. Cleanup proof is part of a passing result. Each fixture records
monotonic wall time in JSON and JUnit, and the aggregate matrix compares the
stock and provider timings with Docker. Comparable or better performance
(`<=1.00x` Docker) is the objective. A completed candidate above `2.50x`
Docker is marked for further investigation but does not, by itself, change
functional parity. A candidate at or above `10.00x` its matching Docker
fixture, a timeout, other non-completion, or missing or invalid timing evidence
fails the gate. See [PARITY-ROADMAP.md](PARITY-ROADMAP.md).

`make parity-release` additionally requires every release-scoped fixture and
recording. It fails when required physical evidence is absent.

## Documentation

```console
make docs
make serve-docs
```

DocC output is written to `_site` with the configured GitHub Pages base path.
The workflow builds from exact resolved dependencies, uploads the static site,
and deploys it to
[stephenlclarke.github.io/devcontainer](https://stephenlclarke.github.io/devcontainer/).

## Packaging and Homebrew

Create and verify an unsigned development archive without installing it:

```console
make package
```

The arm64 archive in `dist` contains all four project commands, the pinned
official Dev Containers CLI, the stock-profile native Compose provider and its
volume initializers, the `container-devcontainer` plug-in entry point, launchd
template, Apache license, complete reviewed legal texts for every exact SwiftPM
dependency, build metadata, and SPDX 2.3 SBOMs. The bundled native Compose
payload separately records its exact SwiftPM lockfile, vendored Go build list,
full legal texts, and a provider SBOM that includes the Go standard library.
Unknown or missing provider licences fail packaging. The checked-in
dependency-license ledger must match `Package.resolved` exactly. The packaging
script writes a SHA-256
checksum and machine-readable verification result. It also rewrites
repository-relative README links to immutable file, directory, and image URLs
for the exact packaged commit, so the installed documentation never depends on
files outside the archive. Archive entries are sorted and normalize ownership
plus timestamps to the source commit epoch; two packages from identical staged
bytes are byte-for-byte identical.

Render stable and Current formula candidates:

```console
make homebrew-formula
make homebrew-formula-current DEVCONTAINER_PACKAGE_RUN_NUMBER=1
```

Stable packaging requires Developer ID signing and an accepted notarization
record:

```console
make package-release
```

Run `package-release` only on a reserved trusted release host: its prerequisite
is the complete live parity and sanitizer release gate. The command fails
closed unless the required runtime evidence, release identity, and notary
profile are available. It does not install or replace `container` or
`container-compose`.

## Version changes

The version selectors are shared with the Compose project:

```console
make release-version VERSION_SELECTOR=--+
make prepare-release VERSION_SELECTOR=--+
```

`--+`, `-+-`, and `+--` select patch, minor, and major increments. The first
command previews; the second updates the authoritative Makefile value.

## Cleaning

```console
make clean
```

Cleaning is implemented by `Tools/ci/safe-clean.py`, which accepts only the
checked-in repository-owned build and report paths. It never removes a home
directory, runtime application root, external checkout, or live container
resource.

## Upstream fixes

If live evidence identifies a defect in
`stephenlclarke/container`, `stephenlclarke/containerization`, or
`stephenlclarke/container-compose`, fix it in the owning repository with a
focused regression test and pull request. This repository then updates the
reviewed pin and reruns every affected lane. Do not vendor or patch a copied
upstream tree here.
