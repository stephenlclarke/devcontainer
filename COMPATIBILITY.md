# Compatibility contract

The unreleased Apple adapter accepts raw and gzip-compressed tar build contexts. Gzip decoding rejects corruption, truncation, non-gzip trailing data and decoded input above 1 GiB. Both forms retain the same tar path, link, type and expanded-entry checks before extraction. Component tests cover the Compose gzip request shape and the extraction-to-builder path; fresh signed runtime and full Compose qualification remain pending.

The `doctor` command does not qualify runtime compatibility. Its `ready` field covers local prerequisite checks only. Successful version/status commands and safe socket metadata do not establish Engine HTTP responsiveness or a supported runtime/Compose pair. Reports identify this scope explicitly.

The hosted stable-pair check uses Compose `0.16.0` as a reference. It checks
the two TARs and their executables against reviewed release provenance, then
compares the bundled runtime with the original Container release download.
The historical check accepts only those exact release files. A separate test
covers the current publisher's format; it does not use the old format as a
fallback. Neither check selects a product pin, verifies notarisation or
qualifies a native runtime.

The two Compose-hosted ARM64 archives from release `0.15.1` can be used to
replay historical runs. Both GitHub asset identities and checksums must match
the original release. Reusing those filenames does not qualify a new stable
Compose or Container runtime. A new pair needs separate evidence for both
products before Devcontainer can pin it.

The stock runtime remains the unmodified Apple Container 1.4.1 release. Devcontainer compiles its stock-facing Container SDK from the minimal Stephen-owned derivative `aad0c75555d8ccce45aea01d7e1558eb7dee408e`, based on Apple `9a8917ca2da5cd6ba059b9ba5ca5a74892e9bb7d`. Its only production change uses a direct `ContinuousClock` deadline for the XPC timeout child to avoid the allocator crash observed in the signed package; nested dependency manifests remain unchanged. This SDK source is identified separately from the stock runtime. The current profile-specific TLS manifest update requires fresh Foundation, Containerization, Engine API and Container SDK artifacts in both profiles because the build recipe binds the complete package manifest. ArgumentParser remains an unchanged released input. Each replacement layer requires focused qualification, publication and downloaded admission before the next layer consumes it. Full signed-package runtime qualification remains pending.

Native live readers encountering a running but not-yet-confirmed Engine-owned start join its captured start operation only for the same bound channel incarnation. The pending state excludes closed controls, native exit and completed process state; refreshed creation, Docker identity and terminal mode must match before readers retry. Only public live attachment and exit-wait readers opt in; internal start and history-only paths do not join. After the wait, cancellation, captured channel/operation registration and refreshed native running ownership are revalidated. Unmanaged running processes remain rejected. This corrects the observed replacement-control test race. Optimized regressions for all three reader APIs passed after failing against the old code; fresh signed runtime qualification remains pending.

The unreleased native I/O drain deadline also uses direct `ContinuousClock.sleep(until:)` inside its existing timeout task. It preserves the default 30-second drain interval, EOF cancellation and joining, output-error reporting and durable completion ordering. The signed d52 campaign passed E01, then crashed in E02 container lifecycle at the drain timeout child's `swift_task_dealloc`; E09 never ran. Existing I/O regressions cover successful separate-stream EOF and a retained-writer 20-ms drain failure; focused optimized I/O tests passed; fresh signed-package qualification remains pending. See [the drain deadline issue](docs/ISSUE-native-io-drain-clock.md) and [the correction handoff](docs/PR-native-io-drain-clock.md).

Native runtime delays use local `ContinuousClock.sleep(until:)` deadlines within their existing tasks and loops. This compiler workaround covers automatic removal, process/output polling, archive-transfer state waits, event change waits and port-forwarding observations without changing durations, cancellation handling, removal fences or ownership checks. The signed 095 campaign passed its first five stock fixtures, then crashed in E06 network/volume at the automatic-removal delay. The original failure remains recorded. The same delay workaround covers 37 runtime-test helper sleeps without changing assertions or durations. All 319 optimized stock runtime tests now pass; fresh signed runtime qualification remains required. See [the runtime delay issue](docs/ISSUE-native-runtime-clock-deadlines.md) and [the correction handoff](docs/PR-native-runtime-clock-deadlines.md).

## Current status

Current enhanced source resolves Container `38a53cb6ba8f48413534c3c4112f72489ecbecc6`, Containerization `c0607ac9aa5b759141506fbd8fc01f423d433f1e`, Engine API `6e8c932fc8755a4b922fd239426e9029be0554e0` and the TLS fork `aee34db2144717ddce7bd145e45cf4fb9dab73fb`. Stock source retains Apple TLS `2.37.4` at `03827c1a9fdb2b6b00a4e93ede8861520263af8c` and its unchanged resolved lock. These are build inputs and do not replace the recorded stock runtime or establish new parity support. See [the TLS dependency handoff](docs/PR-tls-layer-consumption.md).

The next native release campaign targets the immutable Apple `container` 1.4.1 and external `container-compose` 0.15.1 assets in the release lock, with the designated macOS 27.0 build 26A428, Xcode 27.0 build 27A266a and Swift 6.4.0.34.1 host. The 28-fixture, three-lane contract requires 84 fresh cells, including actual Compose lifecycle and VS Code sessions. Updated pins and previously released SDK assets are inputs to qualification; they do not establish new supported behavior or permit historical evidence to be relabeled.

The development candidate now maps Docker create-time `ConsoleSize` onto initial TTY startup. A package-owned, architecture-matched Linux launcher sets the size before workload execution; its hash is embedded in the signed engine, and the guest mount is read-only. Default `[0, 0]` and non-TTY paths retain native behavior, while partial-zero dimensions are preserved. Apple's stock provider is unchanged. Fresh E15 first-instruction evidence and all 84 release observations remain pending, so this is not yet a certified compatibility claim.

E13's complete-release comparison covers inspected TTY signal forwarding with noninteractive stdin, identified by `signalContract` mode 2. It requires exactly one guest USR1 trap, one TERM trap, exact LF stdout hash and order, exit 23 and auto-removal in all three lanes. Missing, malformed, duplicate or unequal evidence fails parity; old non-TTY receipts cannot be replayed as mode 2. E09 separately covers non-TTY foreground streams. E13 does not claim non-TTY signal-output equivalence, and the prior non-TTY failure remains failed. A complete 84-cell campaign is required for release.

The finalized-package component mode accepts E06 network/volume, E07 init attachment/history, E13 Compose signals or E14 Compose terminal size for phased feedback using the existing three-lane runner, exact comparator and owned cleanup. It emits only a nonqualifying component result naming the selected fixture, with V01 skipped and no release authority. A complete 84-cell campaign remains required for release. Corrected wrapper signal forwarding and explicit native-provider selection require fresh live proof. A measured TTY signal-count difference remains a release blocker; the complete 84-cell campaign is still required.

The unreleased stock-Apple candidate now passes the original C02 dependency fixture, including app-startup DNS, later dependency DNS, health and selected helper service, with verified zero-residue cleanup. [Exact candidate and sealed evidence](docs/bazel-test-harness.md#c02-dependency-health-and-service-selection) do not qualify the enhanced lane, quiet benchmarks or a new stable release. Historical C02 failures below describe superseded candidates.

The unreleased gateway candidate preserves bind `CreateMountpoint` as an explicit host-directory creation policy; legacy `Binds` host paths opt in, while structured mounts without the option still require an existing source. Native preparation does not overwrite files or remove caller-owned directories. Apple parser restrictions and unsupported propagation/recursive options still fail explicitly. Component proof does not establish live mount or full C02 parity.

Prepared Compose gateway creation requires the unreleased `ContainerImageReference=1` capability. It preserves historical image spelling separately from immutable launch identity; no new stable or live parity claim follows from its component tests.

Unreleased gateway work preserves finite per-container stop timeouts, including explicit zero, and honors stop/restart query overrides. Indefinite waits remain unsupported, and live Docker stop/restart parity has not been qualified. [Component evidence and bounds](docs/bazel-test-harness.md#c02-dependency-health-and-service-selection) do not expand the stable release claims.

The unreleased native gateway distinguishes bare environment-removal keys from empty values through creation, saved metadata and inspection. Legacy CLI creation rejects removal explicitly. [Component proof](docs/bazel-test-harness.md#c02-dependency-health-and-service-selection) does not establish live Compose/environment parity.

The unreleased gateway candidate forwards memory bytes, shared-memory size, read-only rootfs, sysctls and stop signal to native creation, with component-tested inspection and recovery. Nonempty settings require native creation; unsupported CLI fallback fails explicitly. VM memory allocation does not establish Docker cgroup accounting parity. Live enforcement and Compose routing remain unqualified; this does not expand the stable matrix. See [component evidence](docs/bazel-test-harness.md#c02-dependency-health-and-service-selection).

The unreleased gateway candidate preserves omitted/null versus explicitly cleared entrypoints, including the Engine `[""]` reset form. Descriptor-bound image defaults are resolved before launch and retained in metadata. Native/CLI creation and recovery have component coverage; live process parity remains unqualified. See [the pinned reference and evidence](docs/bazel-test-harness.md#c02-dependency-health-and-service-selection).

The unreleased gateway candidate preserves `HostConfig.Dns`, `DnsSearch` and `DnsOptions` through Apple native creation and inspection. Nameservers must be IPv4/IPv6 literals; search domains/options must be nonempty single tokens. Backward-compatible metadata and typed/JSON adoption have component coverage. Live DNS parity and Compose gateway cutover remain unqualified; this does not expand the stable matrix. See [candidate evidence](docs/bazel-test-harness.md#c02-dependency-health-and-service-selection).

C02 health-policy projection is an unreleased candidate. It requires a matching Compose stock adapter and an explicitly negotiated gateway capability; unknown gateways or malformed policy fail rather than silently losing health checks. The evaluator uses actual guest probes but remains inspect-driven. Legacy Compose label policy v1 rejects explicit `start_interval`; the candidate direct Engine create API now preserves and applies `StartInterval`, without adding background monitoring or changing first-probe behavior. Managed gateway creation now passes the stock original-command startup lookup as well as running-state DNS, health and service selection. Enhanced/release evidence remains incomplete. This does not expand the stable compatibility matrix. See [C02 evidence and limits](docs/bazel-test-harness.md#c02-dependency-health-and-service-selection).

The unreleased Bazel candidate frontend supports `rm -f/--force` for one complete 64-character hexadecimal or native UUID container ID through the selected private Engine socket. Names, short IDs, multiple targets and volume-removal flags are deliberately rejected. Component, executable/socket and stock live D07 rebuild/cleanup tests pass (`d3a775e0-6b1f-4bc5-ad82-18d86a911e32`); enhanced qualification remains blocked. This narrow command does not claim full Docker CLI compatibility or change the stable baseline below.

> [!IMPORTANT]
> Version 1.0.1 remains the latest immutable stable compatibility baseline. In
> its exact tag run, real Docker, stock Apple `container` 1.1.0, and the
> separate `container-compose` 0.10.1 provider passed all 18 CLI fixtures and
> the real VS Code end-to-end fixture with zero normalized semantic
> differences. The largest CLI ratios were 2.876x for stock Apple and 4.509x
> for `container-compose`; the corresponding VS Code ratios were 1.232x and
> 1.311x. The release fingerprints below remain the only certified runtime
> matrix. Current source dependency profiles are recorded separately and do
> not retroactively change the 1.0.1 tag evidence. Repeated-run statistics are
> in [PERFORMANCE.md](PERFORMANCE.md).

The project's north-star goal is 100% behavioural parity with Docker-based Development Containers and comparable or better performance. This document remains the narrower current compatibility contract; [`PARITY-ROADMAP.md`](PARITY-ROADMAP.md) defines the work and evidence required to reach the north star.

This document is the support and claim ledger for `devcontainer`. A stable
release may claim only the exact combinations and behaviors that have passed
the three-lane differential suite in
[`Tests/Parity/manifest.json`](Tests/Parity/manifest.json). Version proximity,
successful compilation, unit tests, or an apparently successful container
startup are not compatibility evidence.

## Claim vocabulary

Unreleased D06 port work is `candidate`, not `supported`. The bounded frontend accepts explicit canonical `IPv4:host-port:container-port[/tcp]` with nonzero fixed ports through `-p`/`--publish`. Dynamic ports, ranges, IPv6 and UDP syntax fail before mutation. The pinned Docker reference and stock Apple candidate pass the original loopback fixture, including collision rejection and cleanup; enhanced qualification remains blocked on its exact guest input. These limits describe the new frontend, not the entire Engine API, and do not change the stable matrix.

D07's candidate frontend also accepts explicit named `type=volume` mounts with an absolute target and optional read-only flag. Anonymous volumes, quoted CSV, driver/subpath/propagation options and invalid names are rejected before create. Docker and the corrected stock candidate pass the reuse/rebuild fixture and cleanup; enhanced qualification remains blocked on its published guest input. This does not promote the stable compatibility matrix.

Unreleased Bazel D02 work is `candidate`, not `supported`: the Docker reference and stock Apple candidate pass their unchanged observations and cleanup, while enhanced prerequisites and release qualification remain open. Stock evidence is `3530b684-a77e-42fb-b1a0-11e4c507e401` at `106144a`. The native build frontend currently accepts local contexts, explicit Dockerfile/tag/target/build-argument forms and bounded streamed progress. Existing `.dockerignore` files, remote/stdin contexts, implicit environment arguments, oversized inputs and other unimplemented flags fail explicitly. This does not widen the stable compatibility matrix or certify full Docker-build semantics. Native image-layer inspection is additive; older provider snapshots lacking layer data remain decodable and do not fabricate ancestry.

| State | Meaning |
| --- | --- |
| `planned` | Design and fixture exist, but there is no functional support claim. |
| `candidate` | Implemented on a development branch and under test; not a release claim. |
| `supported` | The exact recorded component fingerprint passed every required parity, quality, sanitizer, and recovery gate. |
| `unsupported` | Outside the bounded compatibility surface or failed a required semantic assertion. |

No row may move to `supported` while a required fixture is skipped, retried
until it passes, normalized to hide a difference, or waived.

This release vocabulary applies to the fixture claim. The broader standards
audit also uses `delegated`, `partial`, and `unverified`; see
[CONFORMANCE.md](CONFORMANCE.md).

## Provider lanes

| Lane | Runtime and Compose path | Installation boundary | Status |
| --- | --- | --- | --- |
| `docker` | Official `@devcontainers/cli` and Docker Compose against a real Docker Engine | Independent behavioral oracle | `supported` |
| `apple-stock` | Official `@devcontainers/cli` and upstream Docker Compose against this project's Docker Engine bridge, then an unmodified tagged `apple/container` runtime | Required runtime lane; no Stephen fork or `container-compose` package dependency | `supported` |
| `container-compose` | The same Docker inspection, exec, copy, attach, and event bridge, with Stephen Clarke's `container compose` selected for Compose planning and lifecycle | Optional external executable; separately installed and provenance-checked; not supplied by Apple | `supported` |

The stock lane must remain fully functional when `container compose` is not
installed. The optional provider is nevertheless a first-class release lane:
all Compose-backed Dev Container fixtures must pass through both
`apple-stock` and `container-compose` before a stable release.

`container-compose` is not a Swift package dependency of the runtime-neutral
core, is not copied into this product, and is not a service startup
prerequisite. Its adapter discovers and launches an explicitly configured
executable using argv-based process creation. It must not import `ComposeCore`
or another implementation module.

## Pinned 1.0.1 release provenance

Current development source separates Compose frontend choice from runtime ownership and rejects missing frontend executables before claiming state. Component tests cover both frontend choices with both runtime backends and reject cross-runtime claim migration. These tests do not certify additional frontend/runtime combinations; the immutable 1.0.1 matrix below remains the release claim.

The candidate native-create path also distinguishes failed local preparation from uncertain runtime submission. Mount/kernel failures do not create pending container intent, while failures after journalling retain it. Component tests do not substitute for live creation/recovery qualification.

The candidate image-build path preserves completed builder progress and emits an in-band Docker build error only after recording failed reconciliation. Preflight, cancellation and abandonment remain failures. Stock/enhanced component checks do not replace live E04 builder/failure-phase qualification or change the historical release matrix below.

Parity E04 setup now requires a separately measured readiness build on both Docker and finalized native lanes. It uses a unique temporary image tag, records the setup receipt outside the fixture timer and removes only that exact image; the legacy E04 build command, observations, cache-sensitive RUN work and timing threshold remain part of the compatibility check.

These pins define the immutable 1.0.1 compatibility matrix and match the
`Tests/Parity/manifest.json` stored at the 1.0.1 tag. Release-bound evidence
also records the signing identity where applicable, platform triple, and each
component's machine-readable version output.

| Component | Version or ref | Exact source provenance | Role |
| --- | --- | --- | --- |
| `@devcontainers/cli` | `0.88.0` | Official `v0.88.0` tag commit `f683c29f64a20109b4453e5149807e390ff65133`; npm SHA-512 SRI `sha512-sMkruPy/icfov20mdQh2EjFYZogxvMEZptDEvg5/eMBIUOr2xr+8wlsI7nvDR6EJxoBjqoasXqgRGbiMqbaJ1w==` | Unmodified reference client |
| Docker CLI | `29.6.2` | Executable SHA-256 `eade1c3a5dda47534dc776f2f534c99cc94cfcf9ce07c4bf09e98258d13e7d7a`; Homebrew bottle SHA-256 `b05a401b661f2d0c3b54b10fd1e0c4adb26b479dcfb953d86febfdfb57dd9821` | Unmodified client used by the reference CLI |
| Docker Engine | `29.2.1`, API `1.53`, build `6bc6209` | Executable SHA-256 `e70ffe2700ffeffa099decd1111816c475e59972945ac0a48b508b3ee306bad2` | Behavioral oracle |
| Docker Compose | `5.3.1` | Executable SHA-256 `6c4a20e62f3a776dc7ee603dc296ec63c7194b46067c6461be9208d191c922b3`; Homebrew bottle SHA-256 `9df565543164437312a50347eb2785b59b0f35e9fc1c044aaea5b6fa78952608` | Oracle and stock Compose client |
| `apple/container` stable | `1.1.0` | Annotated tag object `82fc9a5ba73c34c478ce15958bb75dbb45c67e3b`; source commit `5973b9cc626a3e7a499bb316a958237ebe14e2ed` | Initial stable stock lane |
| `apple/containerization` for `container` 1.1.0 | `0.35.0` | Apple resolution/tag object `44bec8b9933bc491d0cbf44abac90a1f6aaebf6b`; source commit `0334a3e790bbed50420de71cd0d706191bdf84d1` | Must be inherited from the Apple `container` resolution |
| `container-compose` stable | `0.10.1` | Annotated tag object `5be84c712176d745b4736e82f97b7458813cb7ec`; source commit `77d2191a75f3a15092bbead1991b0d6a37fafa91` | Optional provider |
| Stable provider's `stephenlclarke/container` | Revision | `367430446959e3048da37f5f64d3c10e1293d3de` | Exact fork dependency declared by `container-compose` 0.10.1 |
| Stable provider's `stephenlclarke/containerization` | Revision | `043193efa5f1a2e21a240041d6edd71d7673739e` | Exact fork dependency declared by `container-compose` 0.10.1 |
| VS Code | `1.131.0`, arm64 stable | Commit `e4c7e7b1d6d060162f4aa7f8225271b67ce1df75`; official archive SHA-256 `796c3ae1cd28d45b3fb8450c0f8661cf2f43632e3a0f38f5025f0c49675bcf99`; application identifier `com.microsoft.VSCode`; Microsoft team `UBF8T346G9` | End-to-end client |
| VS Code Dev Containers extension | `0.467.0` | Official Marketplace VSIX SHA-256 `b3bd40702da5dd7d1a99aac697da5c437f28deeec899d0bb6e78dd76a5c1b012`; embedded CLI `0.88.0` at `f683c29f64a20109b4453e5149807e390ff65133`, SHA-256 `ff3934cb098a78e2ed59a2199c225be2f79a8c79636d45682685e85fb3d6e5ca` | End-to-end reference integration |
| Release host | macOS `26.5.2` (`25F84`), Xcode `26.6` (`17F113`), Swift `6.3.3`, arm64 | Exact values enforced by the release parity preflight | Host and toolchain |

## Current source dependency profiles

The September 2026 Bazel requalification has found a specific gap with released devcontainer 1.0.1 and stock Apple Container 1.4.1: inspection by the original OCI configuration digest returns 404 before E02 creates its guest. Configuration-digest lookup and descriptor-bound native creation are implemented in the development branch with focused tests, not release certification. Live SDK transport, alias-safe image mutations and the complete parity cycle remain open. See the [retained attempt evidence](docs/bazel-test-harness.md#approved-helpers-and-first-stock-protocol-pass). Do not extend the historical 1.1.0 matrix above to this newer runtime combination.

Draft creation recovery uses current state schema 6 and requires `RuntimeCreationStore` for direct native creation. It retains uncertain operations and blocks launch/exec/archive/rename of the affected incarnation without unsafe automatic deletion. Schema-2/3/4/5 metadata migration is supported; older binaries cannot open the upgraded state. Legacy output journals retain raw evidence but refuse projected replay/new capture because their natural EOF boundaries are unknown. Operator reconciliation and live interrupted-create proof are still outstanding, so this is not a completed recovery/parity claim. [Native creation recovery](DESIGN.md#native-creation-recovery) specifies the exact scope and rollback rule.

Unreleased native `attach?logs=1` uses schema-6 versioned `json-file` projection for engine-owned process generations. Live output remains raw; saved logical records replace invalid UTF-8 like the pinned Docker driver. Natural source EOF, not cancellation or an active snapshot, flushes an unfinished record. Capture retains independent raw evidence and saved logs across clean restart/reopen, with an atomic log/live subscription boundary. It does not relabel merged native logs. Each raw/projected stream has a 1-GiB payload and 1,048,576-row budget; generation metadata also has a 1,048,576-row bound. Five-minute replay, 256-frame live buffering and refusal of interrupted, legacy or external capture remain explicit development constraints. Inspection advertises the retained logger only when supported native creation/process capture and durable storage selected it. Reopening with an incompatible engine configuration cannot silently discard that policy at start/restart. General `/logs` and complete Docker foreground parity remain unqualified. See [source-aware output history](DESIGN.md#source-aware-output-history).

Current `main` builds two explicit dependency graphs. These are compile and
hosted-test inputs, not a new runtime-parity claim. The latest source-bearing
runtime workflow did not produce complete lane evidence, so the release
claim deliberately remains on the certified 1.0.1 matrix.

The working [`Tests/Parity/manifest.json`](Tests/Parity/manifest.json) is a
development input. It retains the 1.0.1 Dev Containers, Apple, Compose, VS
Code, and host pins but now selects Docker Engine 29.5.2, API 1.54, build
`568f755`, with executable SHA-256
`eb4bf018da78f7b9d01d69209d0944d1fe995869ac3caefa5c93e4552e181301`.
That post-release repin is not attributed to the 1.0.1 tag.

| Profile component | Exact current source provenance | Status boundary |
| --- | --- | --- |
| Stock-facing Container SDK derivative | Apple 1.4.1 plus XPC timeout correction at `aad0c75555d8ccce45aea01d7e1558eb7dee408e` | Stephen-owned SDK dependency selected by `Package.stock.resolved`; unmodified Apple runtime remains separate; qualification pending |
| Stock `apple/containerization` | 0.45.0 at `9eacc197d7c3663eb29cbab6d51244ede6d1cd7d` | Inherited official Apple dependency in the stock graph |
| Stock `apple/swift-nio-ssl` | 2.37.4 at `03827c1a9fdb2b6b00a4e93ede8861520263af8c` | Official dependency in the stock graph |
| Enhanced `stephenlclarke/container` | `f86fea2236fab118c0e0c6f8be5eb7672df894e2` | Exact revision selected by `Package.resolved`; no stock-Apple claim |
| Enhanced `stephenlclarke/containerization` | `6db16197bbad8196a78132f86529daa89125aafb` | Exact nested revision selected by the enhanced Container package and `Package.resolved`; no stock-Apple claim |
| Enhanced `apple/swift-nio-ssl` | `322f3c2a4a21df31c84ca416bf65ee5e9059e440` | Resolved transitive dependency of the selected enhanced graph; no stock-Apple runtime claim |
| Enhanced `stephenlclarke/container-engine-api` | `48e44d74d738ca3d24351ba02c4869be1a3e6998` | Exact revision selected by the enhanced Container package and `Package.resolved`; no stock-Apple claim |
| Stock `stephenlclarke/container-engine-api` | `40436017e1e93012b8dab7cfc3c79783538065c3` | Exact revision selected by the stock graph |

The enhanced source graph now follows the nested revisions selected by its Container package. The replacement enhanced Foundation archive `f4127f90` is published, freshly downloaded and admitted, with 57 CLI and 25 Service cases passing. The older enhanced Foundation, Containerization, Engine API and Container SDK archives cannot qualify this graph. Containerization `0329ac5e` and Engine API `4c249211` are also published, downloaded and admitted against that Foundation release; their full source-mode qualifications pass 287 runtime and 162 API/service cases. The enhanced Container SDK `ea37bb64` is now published, freshly downloaded and admitted against those exact layers, with all 287 required source-mode runtime cases passing at clean producer `07ab7fc`. Final Devcontainer package and live qualification remain pending. Unchanged stock layer archives remain reusable through their authenticated finite compatibility checks.

`Package.resolved` and `Package.stock.resolved` are authoritative for source
builds. The parity manifest becomes authoritative for a newer runtime claim
only when its exact clients, runtimes, host, and fixture evidence are updated
and the complete release gate succeeds.

Moving branch heads are never stable compatibility claims and are not inputs
to the 1.0.1 release matrix. The machine-readable manifest stored at a release
tag is authoritative for that release; the working manifest is authoritative
only for the next candidate gate that consumes it.

The Apple adapter must take `containerization` from the selected
`apple/container` release resolution. Depending on a second independently
selected `containerization` revision would create an untested ABI/source
combination and is forbidden.

### Upstream fix ownership

Any fix required in `stephenlclarke/container`,
`stephenlclarke/containerization`, or
`stephenlclarke/container-compose` must be implemented in its owning
repository, protected by a regression test there, and delivered as a focused
pull request for review. After that change is reviewed, this repository may
pin and record the exact accepted commit and rerun the complete affected
parity lane.

This repository must never carry a patched vendor directory, copied upstream
source, ad hoc diff, or release-only binary replacement for those projects.

## Docker Engine API bounds

The service advertises the bounded API envelope:

- minimum implemented version: `1.44`;
- maximum implemented version: `1.53`;
- pinned oracle version: `1.54`, from Docker Engine `29.5.2`;
- versions above `1.53`: out of scope until separately pinned and tested;
- versions below `1.44`: out of scope for the initial release.

Version 1.0.1 advertises the contiguous, tested subset `1.44...1.53`.
Unversioned routes and every advertised version prefix must negotiate and
return Docker-compatible status codes, JSON fields, headers, event ordering,
and stream framing. Advertising a version means every endpoint needed by the
pinned Dev Containers and Compose clients works at that version; it does not
mean the bridge is a general-purpose Docker daemon.

The shared gateway owns the public version and route envelope. In normal mode, `devcontainer-engine` starts one internal mode-`0600`, fingerprint-bound provider session and routes its public socket through `ContainerEngineGatewayResponder`; `devcontainer-engine --provider-socket PATH` exposes only the private session for a separately managed `container-engine` process. There is no legacy direct-listener path and therefore no second public route authority.

The bounded endpoint surface is:

- ping, version, information, and API negotiation;
- container list, create, inspect, start, stop, kill, wait, remove, logs, raw attach, and binary WebSocket attach; the unreleased candidate also declares running-terminal resize for init processes whose native handle it retained during bootstrap. Externally started/reopened processes are not silently adopted. Stock E08 passes; enhanced and full release qualification remain pending, so this does not extend stable-release support;
- exec create, start, resize, inspect, cancellation, and TTY/non-TTY streams;
- archive upload/download and path metadata;
- image list, inspect, pull, build, tag, and remove;
- network and volume lifecycle needed by the fixtures, with network attachment
  fixed at container creation;
- label-filtered, ordered, reconnectable events.

Modelled runtime-affecting container, exec, network, and volume request objects
use strict nested decoding. Unknown fields fail before side effects with a
Docker-shaped `400`; known but unenforceable non-default fields fail with
`501`. Complete schema-derived coverage for every Docker endpoint is still
open, so arbitrary `runArgs` are not a blanket support surface. This boundary
and its remediation priority are recorded in [CONFORMANCE.md](CONFORMANCE.md).
Buildx is reported only after its session and stream behavior passes the
Feature and build-context fixtures.

### Stock Apple 1.1.0 create-time boundary

The unmodified Apple 1.1.0 `container create` command does not expose `--hostname`, `--security-opt`, or `--privileged`. Its public `ContainerConfiguration` also has no hostname or security-option transport field. The stock adapter therefore:

- accepts the normal Dev Containers path where Docker sends an empty hostname and no security options;
- treats `seccomp=unconfined` as the already-native state because Apple containers do not install Docker’s default seccomp profile;
- rejects Docker privileged mode before creation rather than approximating it with `--cap-add ALL`;
- rejects a non-empty Docker `Hostname` or any remaining `SecurityOpt` before creating managed volumes, containers, or other runtime resources;
- reports a Docker-shaped unsupported-capability response rather than claiming a weakened security approximation.

The complete implementation design for these and every other current `501` capability path is in [`UNSUPPORTED-CAPABILITIES.md`](UNSUPPORTED-CAPABILITIES.md). It identifies which gaps can use an existing tagged Apple API, which require a new upstream runtime primitive, and the Docker/stock/provider evidence required before the compatibility claim expands.

The separately fingerprinted enhanced runtime used by the optional Compose lane exposes native `--hostname`, `--security-opt`, and `--privileged` flags. The adapter probes the selected executable’s actual `create --help` surface and uses those flags only when advertised. These enhanced semantics are not attributed to stock Apple. The exact stock boundary follows Apple’s pinned [`Flags.Management`](https://github.com/apple/container/blob/1.1.0/Sources/Services/ContainerAPIService/Client/Flags.swift) and [`ContainerConfiguration`](https://github.com/apple/container/blob/1.1.0/Sources/ContainerResource/Container/ContainerConfiguration.swift) sources.

## Certified fixture ledger

Every row is bounded by the assertions in its implemented parity fixture and
release-bound evidence. A row does not certify every option in that broad
technology area; [CONFORMANCE.md](CONFORMANCE.md) records the untested and
non-conformant forms.

| Area | Required behavior | Status |
| --- | --- | --- |
| Engine negotiation | Ping, version negotiation, versioned paths, errors | `supported` |
| Container lifecycle | Create through remove, inspect, wait, idempotent cleanup | `supported` |
| Exec and streams | TTY/non-TTY output, user/environment/workdir, 4 MiB stdin/stdout, stderr, exit status | `supported` |
| Images and builds | Public arm64 pull/inspect, checked-in Dockerfile context/arguments/target, failed-build stream | `supported` |
| Archive | Copy in/out, content, mode, symlink, long path, 1 MiB file | `supported` |
| Networks and volumes | Checked-in lifecycle, bind and named volumes, read-only and tmpfs behavior | `supported` |
| Image Dev Container | Workspace, environment, selected user, post-create command | `supported` |
| Dockerfile Dev Container | Dockerfile/context path, target, build argument, workspace, post-create command | `supported` |
| Users and environment | Checked-in container/remote users, environment expansion, and explicit no-UID-update path | `supported` |
| Lifecycle hooks | Checked-in string-valued create/update/post-create/start/attach ordering | `supported` |
| Features | Two public OCI Features, generated build, lockfile, frozen-lock rejection | `supported` |
| Ports | TCP publishing, forward metadata, real VS Code forwarding, collision rejection, host/container connectivity | `supported` |
| Reuse and cleanup | Same-config reuse, forced replacement, hook counts, volume/container cleanup | `supported` |
| Compose service | Selected service, generated overrides, workspace projection | `supported` |
| Compose dependencies | `runServices`, health gates, service DNS | `supported` |
| Compose resources | Named volumes, networks, aliases, environment files | `supported` |
| Compose lifecycle | Recreation, shutdown, E13 TTY signals with noninteractive stdin, restart, discovery labels | `supported` |
| Fault recovery | Missing backend, bounded empty events, signal exit, concurrent start/remove convergence | `supported` |
| VS Code | Open, attach, server install, terminal, ports, rebuild, reopen, cleanup | `supported` |

The machine-readable source of these rows is
[`Tests/Parity/manifest.json`](Tests/Parity/manifest.json). Documentation must
not mark a row supported before its manifest fixture is `implemented` and
every required release-bound parity and release gate has passed.

## Standards claim

The fixture ledger is not a full Development Containers Specification claim.
Version 1.0.1 has confirmed gaps in arbitrary `runArgs`, GPU requests, exact
Docker privileged behavior, stock security options and hostname, advanced
mount fields, image-anonymous volume semantics, and post-create network
changes. It also has properties delegated to the official CLI or VS Code that
are not independently certified. The complete property-by-property audit and
known non-conformance IDs are maintained in
[CONFORMANCE.md](CONFORMANCE.md).

## Parity definition

The `docker` lane is the behavioral oracle. For a fixture to pass,
`apple-stock` and `container-compose` must have zero semantic differences from the
oracle within the claimed surface.

Each lane records monotonic fixture wall time in its JSON and JUnit evidence. The aggregate matrix reports candidate/Docker ratios for each matching fixture. Comparable or better performance (`<=1.00x` Docker) is the objective. A completed result above `2.50x` Docker requires further investigation but does not, by itself, alter functional parity. A timeout, other non-completion, or missing or invalid timing evidence fails the gate and is never retried or normalized away. The complete performance objective and investigation policy are in [`PARITY-ROADMAP.md`](PARITY-ROADMAP.md).

The Docker oracle's Buildx layer cache is now scoped to one qualification campaign through a fresh, pinned `docker-container` builder. Builds within that campaign retain normal caching; the harness never prunes the shared daemon cache. The D05 failure from the earlier campaign compared cached Docker Feature installers with uncached native installers and remains a failed timing result. D06's local-image versus native-pull difference is separate and remains visible in raw timings.

The harness may normalize only:

- stable symbolic resource identifiers;
- temporary workspace and runtime roots;
- timestamps and durations while preserving ordering and deadlines;
- dynamic ports and IP addresses while preserving connectivity;
- ANSI progress/spinner frames;
- ordering that the upstream contract explicitly defines as unordered.

It may not normalize or waive:

- process exit codes, stderr, or warnings;
- lifecycle and event ordering;
- file content, ownership, modes, or symlink behavior;
- missing resources;
- mount, DNS, alias, network, or volume semantics;
- security behavior;
- a result that passes only after retrying.

Parity evidence includes raw client output, normalized observations, backend
fingerprints, event streams, cleanup proofs, JUnit output, and a human-readable
matrix. The exact official `@devcontainers/cli` is exercised directly with
`devcontainer up`, `exec`, `run-user-commands`, rebuild, and removal flows.
The same fixtures are driven through an unmodified Docker CLI. A real VS Code
and Dev Containers extension must additionally pass open, attach, integrated
terminal, port forwarding, rebuild, reopen, and cleanup smoke tests.

## Provider ownership and split-brain prevention

Compose provider selection is durable project state:

New configurations default to Docker Compose for stock Apple and the independently installed `container-compose` frontend for the matched fork, preserving explicit saved selections. Native frontend discovery and mutation receive the resolved Engine socket and Container executable rather than ambient Compose overrides. Focused configuration tests prove this handoff on both backend choices; published compatibility and live stock/enhanced Compose qualification are unchanged.

1. Before the first resource-changing Compose command, the dispatcher consumes every supported global option, fails closed on an option it cannot classify, acquires a project-scoped lease, and records either `stock` or `container-compose`.
2. The key is based on the local user and canonical Compose project name. An explicit `-p` or `COMPOSE_PROJECT_NAME` is validated directly; otherwise the selected provider's `config --format json` resolves file, top-level `name:`, project-directory, and current-directory precedence. The invocation project directory is retained as diagnostic metadata, not as an independent ownership domain.
3. Every later mutation must present the recorded provider; a conflicting
   selection fails before the provider process runs.
4. An unavailable selected provider produces an explicit failure; it never
   falls back to the other provider.
5. Provider reset requires explicit `down`, reconciliation proving zero live
   project resources, and an explicit reset or migration command.
6. Resources from both provider namespaces place the project in conflict.
   Recovery is explicit and non-destructive.

The Apple runtime is authoritative for live resources. The compatibility
database stores provider claims, leases, Docker aliases, event cursors, and
operation recovery metadata; it is not a second Compose lifecycle database.
Out-of-band `container compose` resources may be adopted only when their
project identity and provider are unambiguous.

A provider handoff may carry stopped-container identity and lifecycle state
only after an atomic quiescence check. Canonical names, Docker identifiers,
immutable Apple bundle keys, and the selected-provider fingerprint are
preserved. Running containers, active execs, starts, and concurrent lifecycle
mutations reject the export. The stock poller cannot prove historical events,
so the handoff reports no event history instead of manufacturing it.

The optional `container-compose` provider's compatibility labels happen to use
the `com.apple.container.compose.*` namespace; they do not identify an
Apple-authored Compose product. They are projected to the
`com.docker.compose.*` labels consumed by Dev Containers. Docker label filters
are translated in the other direction. Conflicting native and projected values
are reconciliation errors and are never overwritten.

## Runner and evidence requirements

Unit, contract, documentation, and manifest validation can run on ordinary
hosted macOS workers. Runtime compatibility claims require isolated physical
Apple-silicon Macs with:

- the exact macOS 26 product/build under test;
- Xcode 26 and Swift 6.2 or newer, recorded by full version output;
- hardware virtualization enabled;
- sufficient memory and disk for several per-container VMs and retained
  evidence;
- a dedicated non-administrator test user and user-owned Docker socket;
- no unrelated Apple container resources;
- a verified clean state before and after every fixture.

Prefer separate physical runner profiles for stock Apple and Stephen's matched
fork stack. If one host is reused, installation changes must be serialized,
the previous stack must be removed through its supported uninstaller, and the
next job must verify exact runtime provenance before executing. Public
pull-request code must never run on these trusted runtime hosts.

Every stable candidate also requires:

- at least 90% first-party Swift line coverage under the documented exclusions;
- clean Swift Address Sanitizer and Thread Sanitizer jobs;
- fault-injection recovery tests;
- all three parity lanes with no required fixture skipped;
- a signed evidence manifest bound to the release commit and binary checksums.

The implemented build, verification, parity, packaging, and runner commands
are documented in [`BUILD.md`](BUILD.md) and exposed through the checked-in
`Makefile`.

An isolated native E06 component prepares the retained, authenticated guest kernel and images through the existing owned-guest provider path before Engine startup. Its legacy network/volume probe and assertions remain unchanged. Preparation writes only the admitted active private provider HOME, verifies kernel bytes and source identity, and preserves failure and cleanup fences. Docker and full-campaign fixture selection retain their existing preparation behavior. The original missing-kernel component failure remains failed; all 16 focused offline regressions pass; fresh signed E06 proof remains required.

Enhanced CLI whole-second creation and process-start dates are validated with the same `JSONEncoder.iso8601` codec used by the provider. This avoids a formatter rounding mismatch at the second boundary while retaining exact native timestamps and existing fractional-date and identity checks. Wrong fields and adjacent encoded seconds remain rejected; no timestamp tolerance is introduced. The signed 577 E06 fork failure remains recorded. All 322 optimized stock runtime cases pass, including precise boundary checks with preserved seeded metadata and adjacent encoded-second rejection; fresh signed qualification remains required.

The unreleased native Docker frontend treats an Engine HTTP 404 from its supported complete-ID `rm -f`/`rm --force` command as nonfatal absence, matching the pinned Docker CLI. It returns no removed-ID output for absence. Other statuses, transport failures, cancellation and malformed successful responses remain errors; ordinary inspection and the Engine API keep their existing not-found behavior. This permits VS Code rebuild and its shutdown monitor to race removal of the same container without changing ownership or cleanup proof requirements. The tests-only optimized stock run reproduces the absent-target failure; the corrected optimized stock suite passes all 113 cases, with coverage on every removal-helper line. Fresh signed runtime qualification remains required.

Shared non-TTY duplex probe evidence records only accepted input bytes, received wire bytes, EOF flags and elapsed monotonic times/counts for positive socket reads and writes. Timings start when duplex pumping begins; bytes already received during upgrade are counted but have no invented read timestamp. Missing progress uses null timestamps and zero operation counts. These observations do not prove guest consumption and do not change payloads, deadlines, parity comparison or cleanup admission.

Native component diagnostics admit only a single selected E06, E07, E13 or E14 fixture; duplicate and mixed selections remain rejected. An inspect HTTP 409 can retain a valid message-only JSON body of at most 64 KiB in the private service journal. Probe events expose only its entry name, checksum and byte count. Success, absence, ownership checks, fixture assertions and deadlines remain unchanged; diagnostic results cannot authorize publication.
