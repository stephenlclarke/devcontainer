# Software design

The stock runtime remains the unmodified Apple Container 1.4.1 release. Devcontainer compiles its stock-facing Container SDK from the minimal Stephen-owned derivative `aad0c75555d8ccce45aea01d7e1558eb7dee408e`, based on Apple `9a8917ca2da5cd6ba059b9ba5ca5a74892e9bb7d`. Its only production change uses a direct `ContinuousClock` deadline for the XPC timeout child to avoid the allocator crash observed in the signed package; nested dependency manifests remain unchanged. This SDK source is identified separately from the stock runtime. Foundation, Containerization and Engine API in both profiles, and the unchanged enhanced SDK, reuse their exact published archives through finite source, recipe and toolchain checks. The replacement stock SDK requires its own focused qualification, publication and downloaded admission. Full signed-package runtime qualification remains pending.

Native live readers encountering a running but not-yet-confirmed Engine-owned start join its captured start operation only for the same bound channel incarnation. The pending state excludes closed controls, native exit and completed process state; refreshed creation, Docker identity and terminal mode must match before readers retry. Only public live attachment and exit-wait readers opt in; internal start and history-only paths do not join. After the wait, cancellation, captured channel/operation registration and refreshed native running ownership are revalidated. Unmanaged running processes remain rejected. This corrects the observed replacement-control test race. Optimized regressions for all three reader APIs passed after failing against the old code; fresh signed runtime qualification remains pending.

The unreleased native I/O drain deadline also uses direct `ContinuousClock.sleep(until:)` inside its existing timeout task. It preserves the default 30-second drain interval, EOF cancellation and joining, output-error reporting and durable completion ordering. The signed d52 campaign passed E01, then crashed in E02 container lifecycle at the drain timeout child's `swift_task_dealloc`; E09 never ran. Existing I/O regressions cover successful separate-stream EOF and a retained-writer 20-ms drain failure; focused optimized I/O tests passed; fresh signed-package qualification remains pending. See [the drain deadline issue](docs/ISSUE-native-io-drain-clock.md) and [the correction handoff](docs/PR-native-io-drain-clock.md).

Native runtime delays use local `ContinuousClock.sleep(until:)` deadlines within their existing tasks and loops. This compiler workaround covers automatic removal, process/output polling, archive-transfer state waits, event change waits and port-forwarding observations without changing durations, cancellation handling, removal fences or ownership checks. The signed 095 campaign passed its first five stock fixtures, then crashed in E06 network/volume at the automatic-removal delay. The original failure remains recorded. The same delay workaround covers 37 runtime-test helper sleeps without changing assertions or durations. All 319 optimized stock runtime tests now pass; fresh signed runtime qualification remains required. See [the runtime delay issue](docs/ISSUE-native-runtime-clock-deadlines.md) and [the correction handoff](docs/PR-native-runtime-clock-deadlines.md).

## Status and decision

The next native qualification contract uses the already locked stock Apple `container` 1.4.1 and separately released `container-compose` 0.15.1 assets on the designated macOS 27/Xcode 27 host. Historical stable behavior described below remains tied to its original runtime versions. Updating the campaign pins does not certify the newer combination: all 28 scenarios in all three lanes must retain fresh identity-bound evidence, including Compose lifecycle and actual VS Code sessions.

This document describes the implemented `devcontainer` architecture. The
project provides unmodified VS Code Dev Containers compatibility through a
project-owned, Apple-backed Engine API adapter. It implements the required
Docker-shaped protocol directly with Apple-native runtime providers and never
proxies Docker software. A companion `container devcontainer` CLI manages configuration and
diagnostics; it does not replace or fork the Dev Container specification
engine.

The product has two first-class runtime modes:

1. **Stock Apple mode:** only tagged upstream `apple/container` and `apple/containerization` runtime dependencies are used. Single-container operations run through the Docker-compatible service and multi-service operations use the required, process-isolated native `container-compose` executable.
2. **Enhanced Container mode:** the same compatibility service and native Compose boundary run against Stephen Clarke's enhanced Container distribution. The runtime is selected explicitly and is never installed or substituted by this project.

The selected provider is immutable while a Dev Container project owns resources. Changing providers requires an explicit down/recreate operation so container identifiers, labels, networks, and volumes never become split-brain state.
Engine startup also requires the selected backend to match the runtime's
reported distribution; stock and enhanced provider identities cannot be
mislabelled or silently substituted.

D06's captured startup command adds explicit IPv4/fixed TCP publication to the unreleased frontend. It sends `ExposedPorts` and `HostConfig.PortBindings` through the shared Unix transport; it does not create a second forwarding service or invoke Docker. Native inspection derives host bindings from the stored runtime specification, excluding expose-only entries. Dynamic ports, ranges, IPv6 and UDP publish syntax remain rejected by this bounded frontend until qualified. The reference-only Colima VM's narrowly scoped SSH forwarder is test infrastructure, not a candidate dependency. [D06 evidence](docs/bazel-test-harness.md#d06-published-ports) records passing Docker and stock-native runs; enhanced qualification remains blocked on its exact guest input.

D07 adds typed bind/named-volume projection to the same frontend mount parser. It preserves the named source and target in `HostConfig.Mounts`; the existing runtime remains the sole volume owner and no Docker process is introduced. Anonymous or advanced mount forms fail before create until separately qualified. Rebuild's `rm -f/--force` accepts exactly one full container ID and sends forced deletion through the selected private socket, without deleting volumes or resolving names. Unsupported forms fail before mutation; engine errors propagate. The [D07 contract](docs/bazel-test-harness.md#d07-reuse-and-cleanup) binds repeated CLI generations to the same owned volume and requires actual hook counters and resource absence.

## Goals

C02's unreleased stock Compose bridge carries requested health policy in a bounded versioned native label, negotiated before project resources. The stock adapter validates and adopts it; the existing Engine evaluator executes guest probes and derives observed health. Unique probe reservations reject late results across reset/restart/removal. No Docker process or enhanced fork dependency is introduced. This bounded inspect-driven bridge does not claim autonomous Docker health scheduling or event persistence; [the contract](docs/bazel-test-harness.md#c02-dependency-health-and-service-selection) records qualification and unsupported fields.

The unreleased Bazel candidate adds a project-owned `devcontainer-docker` frontend beneath its private official Dev Containers CLI bundle. D02 builds use the shared Unix HTTP transport, local tar contexts and the selected stock/enhanced Apple builder. Generated Dockerfiles outside the workspace are injected with archive-only exclusions; build errors remain failures even inside HTTP 200 progress streams. The current bounded frontend rejects existing `.dockerignore` files and unsupported flags rather than claiming full Docker-build semantics. Native image inspection projects ordered uncompressed layer digests from descriptor-bound OCI configuration. The Compose facade translates Docker-facing short-version requests through the selected native provider's JSON version contract and returns an honest vendor-qualified version. Candidate live qualification remains distinct from the immutable stable-release matrix.

- Reach 100% behavioural parity across the complete audited, Docker-independent Development Containers surface.
- Reach comparable or better user-visible performance than the matching Docker oracle, measured independently from functional parity.
- Work with the stock VS Code Dev Containers extension and the official `@devcontainers/cli` without patching either.
- Target official, tagged Apple `container` releases without requiring Stephen's forks.
- Support image, Dockerfile, Feature, and Compose `devcontainer.json` scenarios.
- Bundle an exact stock-profile `container-compose` build as the native Compose
  implementation, while permitting a separately fingerprinted enhanced build
  only through explicit selection.
- Reproduce the Docker-visible behavior that Dev Containers actually consumes, including JSON shapes, labels, streams, events, mounts, users, ports, and errors.
- Fail explicitly when an Apple runtime cannot represent a requested operation; never silently discard a security, mount, network, or lifecycle option.
- Bind every compatibility claim to pinned Docker, Dev Containers, Apple, Compose, macOS, and project versions.
- Keep local state reconstructable from runtime resources and labels.
- Ship a local-only, least-privilege service with deterministic cleanup and diagnostics.

These are north-star goals, not a claim beyond the exact certified release.
Configurations that require a host Docker daemon or its socket are permanently
excluded by the Docker-less product boundary. Current releases remain bounded
by the exact certified fixtures and known gaps in
[`CONFORMANCE.md`](CONFORMANCE.md). [`PARITY-ROADMAP.md`](PARITY-ROADMAP.md)
defines full-parity acceptance, the comparable-performance objective, the
current baseline, and audited implementation issues.
[`UNSUPPORTED-CAPABILITIES.md`](UNSUPPORTED-CAPABILITIES.md) defines the
field-by-field implementation and certification design for every current
unsupported capability.

## Non-goals

- General Docker Engine compatibility outside the endpoint and semantic surface required by the maintained Dev Container fixtures.
- A fork of VS Code, `@devcontainers/cli`, or the Dev Container specification.
- Installing or launching Docker CLI, Docker Compose, Docker Desktop, Docker Engine, Colima, Podman, or nerdctl in a product path.
- Reimplementing Compose parsing, interpolation, profiles, dependency planning, or reconciliation inside the core.
- Exposing a Docker-compatible TCP port by default.
- Kubernetes orchestration, production container scheduling, or Linux host support.
- Hiding unsupported stock-Apple primitives behind success responses.
- Treating the current matched `container-compose` fork stack as stock Apple.

Runtime-affecting fields in the modelled container, exec, network, and volume
request objects now use strict nested schemas. Unknown members fail with a
Docker-shaped `400`; known but unenforceable non-default fields fail with
`501`, before native or metadata side effects. Complete schema-derived
coverage for every Docker endpoint remains an explicit blocker, so arbitrary
`runArgs` are not a blanket support claim.

## Normative and implementation references

The Dev Containers organization is the primary source for configuration and lifecycle behavior:

| Reference | Design use |
| --- | --- |
| [github.com/devcontainers](https://github.com/devcontainers) | Maintained project organization and repository index |
| [Development Containers Specification](https://github.com/devcontainers/spec) | Configuration discovery, metadata merging, lifecycle, Features, and scenario semantics |
| [Dev Container JSON reference](https://github.com/devcontainers/spec/blob/main/docs/specs/devcontainerjson-reference.md) | Property-level runtime requirements |
| [Dev Container lifecycle reference](https://github.com/devcontainers/spec/blob/main/docs/specs/devcontainer-reference.md) | Create, resume, command ordering, user, and environment behavior |
| [Features specification](https://github.com/devcontainers/spec/blob/main/docs/specs/devcontainer-features.md) | OCI Feature resolution, ordering, installation, and lock behavior |
| [Schema](https://github.com/devcontainers/spec/blob/main/schemas/devContainer.base.schema.json) | Machine-readable configuration contract |
| [`@devcontainers/cli`](https://github.com/devcontainers/cli) | Reference implementation and black-box consumer |
| [Features](https://github.com/devcontainers/features), [Templates](https://github.com/devcontainers/templates), and [Images](https://github.com/devcontainers/images) | Published artifact compatibility fixtures |
| [Dev Container CI](https://github.com/devcontainers/ci) | Automation and prebuild compatibility |
| [containers.dev](https://containers.dev/) | Specification portal and supporting-tool registry |

The runtime integration follows [Apple container](https://github.com/apple/container), [Apple containerization](https://github.com/apple/containerization), and the [Apple API documentation](https://apple.github.io/container/documentation/). The stock Apple plug-in loader supports both external CLI commands and launchd-managed XPC services. Docker behavior is constrained to the versioned [Docker Engine API](https://docs.docker.com/reference/api/engine/) and the concrete command/API traffic observed from the pinned Dev Container CLI.

## System context

```mermaid
flowchart TB
    Developer["Developer"] --> VSCode["VS Code plus Dev Containers extension"]
    Developer --> NativeCLI["container devcontainer CLI"]
    VSCode --> ReferenceCLI["Official @devcontainers/cli"]
    NativeCLI --> Control["Configuration and diagnostic XPC API"]
    ReferenceCLI --> DockerAdapter["Bundled devcontainer-docker adapter"]
    ReferenceCLI --> ComposeAdapter["Bundled devcontainer-compose dispatcher"]
    DockerAdapter --> Socket["User-owned public Unix socket"]
    Socket --> Shared["container-engine API 1.44 through 1.53 gateway"]
    Shared --> Private["Private fingerprint-bound provider session"]
    Private --> Service["devcontainer stock provider adapter"]
    Service --> RuntimeCore["Runtime-neutral application core"]
    RuntimeCore --> AppleAdapter["Stock Apple runtime adapter"]
    AppleAdapter --> AppleAPI["ContainerAPIClient and Apple XPC services"]
    AppleAPI --> Containerization["apple/containerization"]
    ComposeAdapter --> ContainerCompose["Native container-compose executable"]
    ContainerCompose --> ComposeProfile{"Runtime profile"}
    ComposeProfile -->|stock| Socket
    ComposeProfile -->|enhanced| AppleAPI
    Service --> State["SQLite compatibility state and event journal"]
```

VS Code never talks directly to an Apple API. Its existing toolchain sees the Docker-shaped invocation and protocol contracts it expects because the packaged `devcontainer-docker` adapter targets the project Unix socket. The adapter is first-party project software, not the Docker CLI. This follows Apple's stated preference for ecosystem compatibility in an external bridge rather than Docker-shaped behavior in the native `container` CLI.

## Deployment units

The archive exposes a CLI plug-in entry point plus independently runnable
service and Compose-dispatch executables:

| Unit | Apple plug-in name | Responsibility |
| --- | --- | --- |
| `devcontainer` | `devcontainer` CLI plug-in | Packaged alias of the `devcontainer` command for `version`, `doctor`, privacy-redacted `diagnostics`, `configure`, `context`, explicit plug-in registration, and durable `backend` ownership |
| `container-engine` | Normal executable from exact `container-engine-api` revision `48e44d74d738ca3d24351ba02c4869be1a3e6998` | Owns the public compatibility Unix listener, generated API 1.44 through 1.53 route ledger, persistent provider selection, RFC 6455 framing, and fail-closed dispatch to one private provider session |
| `devcontainer-engine` | Normal executable | Stock-provider adapter, state reconciliation, and event handling; normal mode starts an internal private provider session behind the shared public gateway, while `--provider-socket` exposes only that private session for an external `container-engine` process |
| `ContainerEngineWire`, `ContainerEngineRouter`, `ContainerUnixHTTPServer`, `ContainerEngineRuntimeSPI`, `ContainerEngineProviderSession`, and `ContainerEngineGateway` | Exact `container-engine-api` revision `48e44d74d738ca3d24351ba02c4869be1a3e6998` libraries | Shared compatibility wire, generated route ledger, hardened bounded raw/WebSocket listener, provider-owned immutable state-root identity, private schema-2 session protocol, and gateway dispatch; no Apple or Compose dependency |
| `devcontainer-compose` | Docker Compose plug-in-compatible executable | Adapts the invocation contract to an explicitly resolved native `container-compose`; it has no Docker executable fallback |
| `DevContainerCore` | Swift library | Provider-neutral use cases, compatibility rules, identity, reconciliation, and errors |
| `DevContainerRuntimeSPI` | Swift library | Narrow runtime, build, process, archive, network, volume, forwarding, and capability protocols |
| `DevContainerAppleRuntime` | Swift library | Translation to official `ContainerAPIClient` and versioned Apple models |
| `DevContainerComposeProvider` | Swift library | Validates and invokes a configured `container-compose` executable; contains no `ComposeCore` source dependency |
| `DevContainerDockerAPI` | Swift library | Stock-provider endpoint policy and DTO projection over the shared wire/router contracts |
| `DevContainerState` | Swift library | SQLite schema, migrations, leases, event cursor, and rebuildable compatibility metadata |
| `DevContainerTestSupport` | Swift library | Fakes, controllable clocks, stream recorders, fault injection, and observation models |

```mermaid
flowchart LR
    CLI["DevContainerCLI"] --> Core["DevContainerCore"]
    Service["DevContainerService"] --> API["DevContainerDockerAPI"]
    Service --> Core
    Core --> SPI["DevContainerRuntimeSPI"]
    Core --> State["DevContainerState"]
    Apple["DevContainerAppleRuntime"] --> SPI
    Compose["DevContainerComposeProvider"] --> SPI
    Apple --> ApplePackages["Official Apple package products"]
    Compose --> Process["container-compose executable"]
    TestSupport["DevContainerTestSupport"] --> SPI
    TestSupport --> API
```

Only adapter targets may import Apple or Compose-specific types. Wire DTOs do not cross into the provider SPI, and Apple DTOs do not enter the core. This preserves source isolation as Apple package APIs evolve.

## Runtime SPI

The runtime SPI is capability-driven and asynchronous. Its initial protocol groups are:

- `RuntimeIdentityProvider`: version, source, commit, distribution, API protocol, and capabilities.
- `ImageRuntime`: pull, list, inspect, tag, remove, and streamed build.
- `ContainerRuntime`: create, start, stop, kill, wait, remove, list, and inspect.
- `ProcessRuntime`: create exec, start attached/detached exec, resize TTY, inspect exit state, and cancel.
- `ArchiveRuntime`: POSIX tar upload/download with ownership, mode, timestamps, symlink, and long-path fidelity.
- `NetworkRuntime`: create, inspect, connect, disconnect, aliases, DNS, and remove.
- `VolumeRuntime`: create, inspect, mount, list, and remove.
- `ForwardingRuntime`: publish TCP/UDP ports and forward Unix sockets.
- `EventRuntime`: ordered lifecycle/image/network/volume/exec events with resumable cursors.
- `ComposeProvider`: version/capability probe, config, build, up, stop, down, and primary-service discovery.

Every request receives a correlation identifier and deadline. Mutating
requests also receive an operation identifier, selected backend fingerprint,
configuration hash, project key, and generation through the production
coordinator. Explicit idempotency keys deduplicate an in-process replay and
reject conflicting reuse; persistent replay across service restart remains a
roadmap blocker. Decoded unsupported behaviour returns a typed
`unsupportedCapability` error before resources are created.

The Apple adapter also probes `container create --help` once per selected
executable. Stock Apple 1.4.1 lacks hostname, security-option, and privileged
switches: requests for those semantics fail before mount or container side
effects. A separately fingerprinted enhanced runtime uses its native switches.
Capability discovery is behavioural and never inferred from an install path
or attributed across provider lanes.

### Initial TTY dimensions

Docker create-time `HostConfig.ConsoleSize` is retained in the original container specification and inspection projection. For a non-default size on a TTY container, the Bazel-installed engine resolves an architecture-matched static Linux launcher from its own package prefix, verifies its hash against the identity embedded in the signed engine, and mounts it read-only at a fixed guest path. Native init starts through that launcher, which sets the initial window size before executing the original workload with its original arguments, environment, user, and working directory. The helper uses the native guest architecture, independent of an OCI image's architecture.

`[0, 0]` keeps the native default, partial-zero dimensions remain explicit, and non-TTY requests do not use the helper. Restart reuses the same verified native process configuration. Stock Apple remains unmodified. Focused source tests cover projection, identity rejection, mount conflicts, and Docker create/inspect mapping; fresh E15 first-instruction proof and the complete 84-cell campaign are still required before making a release claim.

### Apple adapter fast path

The unreleased direct-start path owns init input/output independently of attached clients. It supplies descriptors during bootstrap, preserves them through managed-host preparation, starts init once, and validates the observed native start identity. Stock Apple permits resize only after start; pending sizes are applied at that point. Per-client cancellation does not stop init or close other clients' input, except when the explicit non-TTY `StdinOnce` policy requires shared stdin EOF. An ID-scoped closing barrier joins descriptor/control cleanup before replacement. External init descriptors cannot be adopted. The HTTP adapter applies effective stream selection, TTY detach keys and bounded forwarding; quiet output-consumer cancellation joins EOF policy and native subscription cleanup. Attachment history uses a separate source-aware SPI and schema-6 saved-log projection; native providers never relabel Apple's merged log as stdout or stderr. Component implementation does not establish complete live logging parity. The [development evidence and limitations](docs/bazel-test-harness.md#foreground-init-attachment-development) leave complete HTTP/Compose attachment and live parity unqualified.

The adapter keeps reusable official clients for the lifetime of each engine
process. Stock Apple container inventory and exact inspection use the typed
1.4.1 schema. A separately fingerprinted enhanced distribution retains its
CLI JSON inventory path because decoding it through the stock schema would
discard additive exit, hostname, security, alias, and health fields. Network,
archive, and managed `/etc/hosts` transfers continue to use distribution-safe
direct clients. Operations without a certified typed equivalent continue
through the selected `container` executable.

Archive uploads validate their tar input before host extraction and preserve member permission bits independently of the service's file-creation mask. Extraction uses a child of an untouched private `0700` temporary directory: an archive's `.` entry may change the child mode but cannot expose the enclosing host staging tree. Both direct-client and CLI copy paths upload only that extracted child. This does not claim UID/GID or extended-attribute parity beyond the separately qualified fixture scope.

Enhanced CLI inventory retains provider-only fields but rounds timestamps. For managed or adopted resources, a narrow native XPC identity read validates labels, image and encoded creation/start dates, then restores both precise native timestamps. It avoids decoding enhanced attachment schemas through stock types. Attachment/terminal control continues to require exact process-generation identity; same-second restarts do not receive a tolerance waiver. The [enhanced terminal regression and live proof](docs/evidence/enhanced-engine-20260920.md) cover this boundary without declaring full attachment or release parity.

```mermaid
flowchart LR
    Request["Runtime SPI request"] --> Choice{"Certified typed operation?"}
    Choice -->|Yes| Client["Reusable Apple API clients"]
    Choice -->|No| CLI["Selected container executable"]
    Client --> Services["Apple XPC services"]
    CLI --> Services
    Mutation["Authoritative in-process mutation"] --> Wake["Wake event waiter"]
    Wake --> Poll["Reconcile immediately"]
    Fallback["External mutation or timeout"] --> Poll
    Poll --> Inventory["Certified typed or enhanced CLI inventory"]
```

The event loop wakes immediately after an in-process mutation and retains a
200ms reconciliation fallback for changes made by another process. Managed
host-file content is cached by container runtime identifier, creation
timestamp, observed start timestamp, and desired block. Runtime bootstrap recreates the guest's default
`/etc/hosts`, so the cache is invalidated on every adapter-owned start,
including transient archive starts, as well as container recreation, removal,
or archive upload.

Running-state reconciliation is serialized across file-transfer awaits and obtains an unfiltered inventory after entering that queue. Native Compose service names require a complete versioned native identity, a non-one-off container and a safe hosts-entry name. Docker label mirrors are optional because API inspection synthesizes them without modifying native resources; any persisted mirror must agree with its native field. Addresses come exclusively from observed shared network attachments. Native Compose exec preparation reconciles only the requested target, not every project; ordinary inventory and inspect calls do not write guest files. Reconciliation propagates request cancellation, checks target creation/start identity before transfers and before caching success, and preserves unmanaged hosts entries. These changes are supporting C02 work, not proof of startup-time resolution or a completed parity contract.

#### Startup-time name resolution: remaining C02 implementation

`ManagedNetworkHostsStore` is connected to gateway creation and lifecycle calls for validated native Compose identities. The creation journal durably records the operation UUID, owned specification and complete native configuration before allocating the backing file; uncertain creation retains both intent and file. Completion checks the observed mount and inode provenance and commits the identical specification through the real SQLite transaction. The store publishes an operation-UUID directory only after its contents and provenance are durable; unpublished `.alloc` directories are never native mount sources. Verified removal first retires the directory, then removes only known members through directory descriptors. Metadata remains the recovery authority after native disappearance, and replacement creation/adoption cannot silently overwrite it. Interrupted active/retired cleanup is retryable; unexpected members, changed provenance and unsafe paths remain untouched. The shared parent contains only the read-only-mounted hosts file, and host updates retain its inode. These component tests do not establish live startup DNS parity.

The creation adapter preserves prepared typed mounts when adding parsed user mounts, and journals that complete configuration before native submission. User mounts that lexically overlap a prepared mount (including ancestors, descendants and normalized paths) fail before kernel lookup or journalling; lexical checks cannot establish image-internal symlink safety. The stock CLI parser rejects regular-file bind sources even though the typed runtime supports them, so the managed file bypasses CLI mount parsing.

Direct startup writes running-peer addresses before bootstrap, then obtains the container's own real allocation through the specific network plugin's read-only `lookup(hostname:)` before starting the original application. Missing or mismatched allocations fail without starting the application. Stock inventory hides allocations in the booted state; global DNS and guessed addresses are not substitutes. Mounted updates revalidate creation and running-start generation before writing. A preparation failure retains the booted VM for retry/removal; stop skips the native command when already stopped but still closes host forwarding and reconciles peers. Restart likewise avoids stopping a booted VM. Actual native process-start failures explicitly require removal/recreation because stock may retain an unusable cached client. Managed startup/restart rejects the CLI-only fallback rather than reporting success without this boundary.

The pinned stock runtime's global DNS lookup traverses all networks, so assigning bare service names to it is not a network-isolated replacement. A pre-entrypoint file-copy shortcut is also invalid: the outer API requires a running container, and although the runtime-service copy/dial methods accept a booted state, their underlying `LinuxContainer` calls require the started state. Stopping that partly bootstrapped container also needs care because the outer service's cached stopped snapshot can skip normal exit cleanup. No preboot copy adapter is connected to the product.

The viable stock primitive is a single-file bind mount, installed by `FileMountContext` before `LinuxProcess.start`. Native Compose creation still must negotiate and enter the implemented gateway creation/start boundary rather than bypassing it with detached CLI `run`. Running-peer updates and restart recovery must not depend on an event-stream subscriber or a later exec. Compose integration, a pre-entrypoint reference fixture, live crash/restart proof and stock/enhanced qualification remain required before a DNS parity claim.

For a coordinated provider migration, the adapter exports one atomic,
quiescence-checked identity/lifecycle view. Each record preserves the canonical
name, Docker identifier, immutable Apple bundle key, selected-provider
fingerprint, and exact stopped-state snapshot. Running containers, running
execs, starts, and create/start/stop/restart/kill/rename/remove/exit mutations
reject the handoff. The legacy polling event source is not a durable journal,
so its portable event history is deliberately empty rather than fabricated.

## Docker-compatible API boundary

The generated shared route ledger contains all 107 method/path operations in the pinned Moby Engine API specifications from 1.44 through 1.53. The gateway advertises only operations declared by the selected provider, rejects every known but unavailable operation with a Docker-shaped `501`, and returns `404` for paths outside the ledger. The stock adapter currently declares and returns Docker-shaped identifiers, JSON, headers, streams, status codes, and errors for this tested surface:

| Area | Required endpoints or behavior |
| --- | --- |
| Negotiation | `/_ping`, `/version`, `/info`, version-prefixed routes |
| Containers | list, create, inspect, start, stop, kill, wait, remove, logs, raw attach, and binary WebSocket attach; unreleased running-terminal resize uses its retained native process handle and passes stock E08; enhanced and full release qualification remain pending |
| Exec | create, start, resize, inspect, stdin/stdout/stderr multiplexing |
| Files | archive upload/download and path stat headers |
| Images | list, inspect, create/pull, build, tag, remove |
| Resources | volume and network create/list/inspect/connect/disconnect/remove |
| Events | label-filtered, ordered JSON event stream with reconnect cursor |

Each HTTP/1.1 connection has a 1 GiB aggregate retained-body budget and a bounded pending-request queue. The project Docker CLI creates Dockerfile build archives inside a mode-0700 temporary directory, streams the file to the project-owned socket in bounded chunks, verifies its owner, link count, type, and length before transfer, and removes the staging directory on every return path. The engine currently transfers large request bodies from SwiftNIO storage into `Data` without copying the bytes; completing file-backed engine ingress remains an explicit optimisation in [`PARITY-ROADMAP.md`](PARITY-ROADMAP.md). A client that exceeds either the per-request, aggregate-byte, or queue bound is rejected without allowing a later pipelined response to overtake an earlier one.

The build-context selector compiles Docker-ignore rules into Go-compatible scalar tokens. Literal-only rules compare exact Unicode-scalar sequences in linear time without consuming the wildcard budget. Wildcard rules use deterministic dynamic programming and share a 33,554,432-work-unit budget across the complete context walk; character-class member scans are charged individually rather than treated as a constant-time state. A workspace that exhausts that budget fails before an archive is submitted, preventing a syntactically valid near-64 KiB pattern or character class from multiplying unbounded matching work across context entries. When an excluded real directory cannot contain a valid re-inclusion under Docker's parent-exclusion rule, enumeration prunes that subtree; symbolic links are never traversed or treated as pruneable directories.

Automatic removal uses one actor-isolated registration across the native runtime ID, Docker ID, and container name. Concurrent exit observations through different aliases therefore converge on one deletion, while the registration retains the pre-inspection creation timestamp and refuses to delete a same-name replacement.

Buildx support is advertised only when session and streaming semantics pass the pinned Dev Container Feature and Dockerfile-build fixtures. Until then, the compatibility service forces the reference CLI's proven non-Buildx path instead of returning a false-positive `buildx version`.

## Identity and label projection

The Apple runtime is the source of truth for container existence and lifecycle state. The SQLite store contains only compatibility data that cannot be recovered from Apple resources, such as exec instance state, Docker event sequence numbers, provider leases, and normalized metadata.

Every project resource carries:

- the Dev Container discovery labels used by `@devcontainers/cli`, including `devcontainer.local_folder` and `devcontainer.config_file`;
- standard Docker Compose project/service labels when a Compose scenario is active;
- project-owned labels recording backend kind, configuration digest, project identifier, and schema version;
- native Apple labels needed by the selected provider.

`container-compose` currently uses provider-owned compatibility labels in the
`com.apple.container.compose.*` namespace. These labels do not represent an
Apple-authored Compose product. The provider adapter and inspection layer
project them into `com.docker.compose.*` labels and translate Docker label
filters back to native discovery queries. A projected label never overwrites
conflicting runtime data; conflict is a reconciliation error.

### Image identity binding

Docker image IDs are the SHA-256 digest of the original OCI configuration blob, not Apple's image-index identifier and not a hash of re-encoded JSON. The adapter resolves that digest from the selected platform manifest using the stock `ClientImage` API. Listings and inspection group tags sharing a configuration ID; `repository@digest` matching ignores tags but must still bind the canonical repository. The source correction is under Bazel validation; it is not yet published runtime evidence.

Creation and image mutations must preserve that identity through the native operation. Do not translate a digest to a mutable tag and record the original digest as if the operation were pinned. The draft native create path captures `ImageDescription` and platform, rereads configuration from that descriptor, validates process/security/network/mount inputs before allocating volumes, and sends a complete `ContainerConfiguration` through stock `ContainerClient.create`. It checks the returned descriptor/platform before publishing compatibility metadata. Both named and digest-addressed requests use this path when the direct API is enabled; missing captured content must not trigger a mutable-tag pull. Empty user and working-directory overrides inherit the image defaults, including non-root USER. Its live SDK transport and init/kernel closure still require integration proof.

Stock `ClientImage.tag(new:)` resolves a source reference, so it is not a descriptor-bound substitute. Config-ID deletion must account for every alias and Docker force/conflict semantics. Digest-addressed tag/delete still fail before CLI mutation. Digest creation is also refused if the direct API is explicitly disabled: forwarding a config digest is unsafe because stock CLI may parse it as a repository/tag and fetch different content. These remaining refusals are visible implementation gaps, not accepted parity or a final solution.

### Native creation recovery

The draft native path requires a durable `RuntimeCreationStore`; production supplies `SQLiteStateStore`. It resolves volume arguments, final native mounts, the kernel and the request deadline before recording a possible container submission. Immediately before the native create RPC, a callback records a distinct operation UUID, native identifier, exact creation timestamp, selected configuration-image ID, requested spec and final encoded native configuration including mounts. Preparation errors leave no pending container intent, so repairing a corrupt volume or missing kernel permits retry; separately created volume resources are not implicitly deleted. This is intent, not successful metadata. After creation, final typed inspection must match the captured identifier, descriptor, platform and timestamp. Only then does one database transaction publish compatibility metadata and remove the matching intent. Inventory adoption rejects pending intent in its own transaction, closing the concurrent reconciliation race.

Failure, cancellation, verification mismatch or metadata failure retains the intent. Bridge start/restart/exec, rename and both archive-transfer directions reject the unresolved incarnation; read-only inspection remains available. A demonstrably different native incarnation is not quarantined, but never clears the earlier operation's evidence. Neither absence nor a name-based delete proves a timed-out RPC cannot still complete. No automatic rollback deletion is issued for failed native creation, because stock Apple provides no incarnation-conditional deletion. Explicit deletion retains unresolved intent as well. The separate CLI compatibility-create path is unchanged and is not covered by this native recovery guarantee.

Schema 4 introduced `runtime_container_creations`; schema 5 added raw output and current schema 6 adds the versioned log projection below, preserving schema-2/3/4/5 metadata transactionally. `RuntimeCreationStore` implementations must reject ordinary metadata writes while an intent exists and atomically validate operation/spec/image/timestamp at completion. Its token-checked discard primitive is reserved for explicit reconciliation after proving the old writer cannot still create; a safe operator reconciliation interface and live crash/restart proof remain release blockers. Do not delete journal rows to make a test pass. For rollback to a pre-schema-6 binary, restore the quiescent pre-upgrade database backup rather than lowering the schema number or dropping journal tables.

### Source-aware output history

Live E07 reference evidence exposes a required distinction between raw attachment bytes and saved Docker `json-file` history: invalid UTF-8 bytes are replaced when logical log records are encoded, while live attachment remains byte-exact. Schema 6 implements a versioned projection: each source assembles newline/16-KiB records across raw frame boundaries, and only natural source EOF flushes its residual record. Encoding consumes one invalid UTF-8 byte per replacement, matching pinned Moby rather than Swift's sequence-coalescing decoder. Snapshot cutoffs are not EOF; cancellation/error is not natural EOF. Legacy journals retain projection version zero and refuse projected history/new capture without fabricating missing boundaries; retain raw evidence and recreate those disposable development containers. [Exact Docker evidence and the independent expected-value model](docs/bazel-test-harness.md#foreground-init-attachment-development) distinguish component implementation from pending native live qualification.

The unreleased direct provider captures stdout/stderr at the descriptors it supplies before bootstrap. `RuntimeContainerOutputStore` and `RuntimeContainerOutputJournal` keep persistence behind runtime-neutral interfaces; neither stock Apple packages nor Compose libraries are modified or required for this capture. Production uses `SQLiteStateStore`. External processes whose descriptors were never owned cannot acquire fabricated history from Apple's merged log file.

```mermaid
flowchart LR
    Pipes[Native stdout/stderr] --> Broker[Ordered output broker]
    Broker -->|Commit raw and completed log records| Journal[SQLite output journal]
    EOF[Natural source EOF] --> Broker
    Broker -->|Then publish| Live[Live subscriptions]
    Journal --> History[Versioned saved-log cursor]
    History --> Reader[Demand-driven HTTP reader]
    Live --> Reader
```

Under one broker lock, raw bytes and completed projected records commit before raw live publication. The encoder's copied state becomes authoritative only after the transaction commits. Natural EOF persists its final projected records and per-source marker atomically. The same lock captures the finite projected-record cutoff and registers live delivery: an unfinished pre-attachment line is deliberately absent from saved history, so this is an atomic log/live boundary, not a lossless raw replay guarantee. Capture is prepared exactly once before bootstrap. Restart preserves earlier records for the same immutable identity; generation replacement waits for reader/control joins and durable completion with every expected source at natural EOF. TTY has one merged stdout source; non-TTY requires both. A cancelled attachment does not stop capture or manufacture EOF/exit.

Schema 6 retains `runtime_output_journals`/`runtime_output_frames` and adds `runtime_output_generations`/`runtime_output_logs`. Projected sequence cutoffs are independent of raw bytes, so a later EOF cannot enter an earlier snapshot. Completed logical records may coalesce into at-most-64-KiB rows without changing their bytes. Foreign keys delete output with its exact metadata identity. Each writer and reader owns a separate full-mutex SQLite connection; output and lifecycle connections have a one-second contention bound. WAL transactions use full durability and never remain open between replay reads. Missing records, failed writes/EOF/completion, changed identity, interrupted ownership and removal during replay are errors, not clean EOF. Shared failure state invalidates already-open readers even when disk/lock failure prevents updating the durable marker. `ContainerSpec.outputLogFormat` retains provider-selected policy; explicit `json-file` selection requires direct creation, descriptor-based process APIs and output storage, and start/restart revalidate it after engine reopen.

Current development limits are 64 KiB per raw frame (checked before encoding), independently 1 GiB/1,048,576 rows for raw and projected bytes, 1,048,576 generation records, and five minutes (or an earlier request deadline) for finite replay. Pending encoder state is below 16 KiB per source; invalid input can expand projected bytes threefold. Index/WAL overhead is additional. Exhaustion fails explicitly without deleting or truncating previous records. Live subscribers have a 256-frame bound; replay adds no intermediate HTTP queue, but a slow client can exhaust its live subscription. These limits and interrupted-capture refusal are visible compatibility constraints, not unlimited Docker log parity. General `/logs`, imported/external history, live fault tests and the complete foreground oracle remain unqualified by component evidence.

The development-only recovery control at `GET/POST /_container-family/recovery` uses the same private Unix socket, not a TCP listener. GET returns a process epoch and protocol version 1; POST requires that captured epoch and a 64-character lowercase hexadecimal owner token. Freezing closes new mutation admission, including WebSocket attach; DELETE remains available for independently ownership-verified cleanup. Every ordinary handler is tracked, including inspections that may run health probes. Frozen inspection returns cached health without starting another probe. A successful response requires no active handler, uncertain stream/attach/detached-exec outcome, failed health completion, native lifecycle mutation or durable pending create. Uncertain work remains quarantined for that epoch; this control does not reconcile or erase it. Runtime stores without an explicit quiescence implementation fail closed.

C02 failed-create cleanup additionally requires recorded nonzero CLI exit, verified disappearance of each command group and an unchanged captured receiver epoch before taking a fresh, fully owned partial inventory. A separate partial receipt is never a successful creation or parity receipt. Each removal pass rechecks epoch, exact service/network identity, incarnation and membership; unfamiliar resources prevent cleanup. Process restart, unknown command completion, pending native submission or unavailable recovery protocol prevents automatic adoption. This is component-tested recovery, not yet live fault qualification or a general operator reconciliation interface.

## Provider selection

Provider choice is explicit and recorded in a project lease:

```text
stock
  single-container -> Docker API bridge -> stock Apple adapter
  Compose          -> native container-compose -> same Engine socket -> stock Apple adapter

container-compose
  single-container -> Docker API bridge -> selected Apple runtime
  Compose          -> native container-compose -> enhanced Apple runtime
  inspect/exec     -> Docker API bridge -> runtime discovery
```

Before every resource-changing Compose command, the dispatcher consumes the complete supported global-option grammar, including inline Boolean forms, and fails closed on an option it cannot classify. Dry-run, help, and version requests do not acquire an ownership claim. Explicit project names are validated against the Compose naming contract; otherwise the selected Compose implementation resolves the canonical name through `config --format json`, preserving the official `-f`, `COMPOSE_FILE`, top-level `name:`, project-directory, and current-directory precedence. The canonical name, rather than an invocation directory alias, keys the immutable provider claim.

The dispatcher passes an explicit runtime profile, exact Container executable,
and local Engine socket to `container-compose`. In stock mode Compose uses that
socket as its runtime SPI, so it shares the same stock adapter, state authority,
and lifecycle journal as single-container operations and never loads an
enhanced XPC client against Apple's service. In enhanced mode the independently
released provider may use its richer native API after exact capability and
provenance negotiation. It never infers compatibility from an installed path.

## Single-container request sequence

```mermaid
sequenceDiagram
    participant VS as VS Code
    participant DC as @devcontainers/cli
    participant D as devcontainer-docker adapter
    participant S as Compatibility service
    participant A as Stock Apple adapter
    participant S as Compatibility service
    participant R as Apple runtime

    VS->>DC: up(workspace, config)
    DC->>D: version, inspect and label-filtered ps
    D->>S: Docker API requests over Unix socket
    S->>A: capability and discovery requests
    A->>R: ContainerAPIClient calls
    R-->>A: native state
    A-->>S: provider-neutral models
    S-->>D: Docker-shaped responses
    DC->>D: pull/build, create and start
    D->>S: image and container operations
    S->>A: idempotent runtime plan
    A->>R: build/create/start
    DC->>D: exec lifecycle commands
    D->>S: exec create/start/inspect
    S->>A: process operations
    DC-->>VS: containerId, remoteUser and workspace
    VS->>D: exec VS Code server and tools
```

## Compose request sequence

```mermaid
sequenceDiagram
    participant DC as @devcontainers/cli
    participant CP as Configured Compose provider
    participant CC as container-compose
    participant S as Compatibility service
    participant R as Apple runtime

    DC->>CP: version and normalized config
    CP->>CC: config with explicit runtime profile
    CC-->>CP: Compose-compatible model
    DC->>CP: build and up with generated overrides
    CP->>CC: container compose build/up
    CC->>S: Engine requests over the selected local Unix socket
    S->>R: create networks, volumes and containers
    DC->>S: Docker label-filtered ps
    S->>R: discover native resources
    S-->>DC: projected Docker Compose labels and IDs
    DC->>S: inspect and exec selected service
    S->>R: inspect and process operations
```

The bridge does not maintain a second Compose lifecycle database. Project leases store provider selection, canonical Compose identity, and diagnostic invocation metadata; live state is reconciled from runtime resources.

## Lifecycle and reconciliation

```mermaid
stateDiagram-v2
    [*] --> Absent
    Absent --> Planning: acquire project lease
    Planning --> Building: image or Feature build required
    Planning --> Creating: existing image
    Building --> Creating: build completed
    Creating --> Starting: resources created
    Starting --> Ready: runtime healthy and setup complete
    Ready --> Ready: exec, attach, postAttach
    Ready --> Stopped: shutdownAction stop
    Stopped --> Starting: reopen
    Ready --> Removing: rebuild or down
    Stopped --> Removing: down
    Removing --> Absent: verified cleanup
    Planning --> Failed: validation or capability error
    Building --> Failed: build error
    Creating --> Reconciling: partial failure
    Starting --> Reconciling: service interruption
    Ready --> Reconciling: daemon restart
    Reconciling --> Ready: runtime state recovered
    Reconciling --> Failed: conflicting or unrecoverable state
    Failed --> Removing: explicit cleanup
```

The service uses Swift actors for state isolation and a keyed async lock per project and resource. Runtime calls honor cancellation and deadlines. Startup reconciliation:

1. verifies schema and acquires a single-instance database lease;
2. lists project-labelled runtime resources;
3. validates the shared, immutable state-root provider fingerprint and configuration digests;
4. reconstructs recoverable state and event cursors;
5. marks conflicts for explicit repair rather than deleting them;
6. removes only invocation-owned stale exec metadata.

Cleanup requires both a project label and the invocation lease. Broad name prefixes, shell globs, and unverified filesystem roots are never deletion authority.

Process input descriptors have one owning serial worker. Input cancellation sets a synchronized flag before queueing closure, so it cannot deadlock behind a backpressured write. Nonblocking writes and bounded readiness polls observe explicit or task cancellation; ordinary input close remains ordered after accepted writes and preserves EOF. CLI-backed, PTY and direct-API output now share `ProcessPipeMonitor`. Its cancellation-resistant join waits for reader-owned closure and callbacks before session completion, preventing cross-thread close/reuse races. Terminal cancellation preserves the real process-exit waiter. Terminal master input is nonblocking; the guest terminal slave retains its separate I/O behavior. This implementation is a prerequisite, not completion, of prepared foreground container attachment.

## Error model

Provider errors become a stable internal error taxonomy before Docker serialization:

- invalid request or configuration;
- unsupported capability;
- conflict or already exists;
- not found;
- deadline exceeded or cancelled;
- authentication or registry failure;
- build failure;
- runtime unavailable;
- provider protocol mismatch;
- state corruption or reconciliation conflict.

The Docker layer maps these to the status, JSON message, stream error, and exit behavior expected by the pinned client. Diagnostics retain the internal cause and correlation ID without leaking credentials or host-private paths.

## Security architecture

- The project-owned compatibility socket is created under a user-owned runtime directory with mode `0600`; no TCP listener exists.
- The XPC service validates the connecting audit token and rejects cross-user access.
- Registry credentials remain in Apple's existing credential mechanism and are never written to SQLite.
- Secrets, build arguments marked secret, authentication headers, SSH agent paths, and environment values matching redaction rules are removed from logs and diagnostic bundles.
- Host mount paths are canonicalized, checked for symlink escapes, and authorized before resource creation.
- Bind mounts whose resolved source is a Docker or Docker Desktop runtime socket are rejected before container creation; the product has no daemon-socket proxy mode.
- The wrappers ignore ambient `DOCKER_HOST` and compatibility-adapter overrides, inject only the project-owned adapters and socket, and require runtime selection to resolve to an executable named `container`. Its version record must identify stock `apple/container` or the explicit `stephenlclarke/container` distribution; every other custom distribution is rejected before project work. Docker, Colima, Podman, and nerdctl executable selections fail before launch, and `docker` is not an accepted backend or Compose-provider configuration value. Every product child-process launch passes through the shared `ProcessRunner`, which reapplies that Docker-less executable and resolved-symlink policy before execution; the source audit rejects direct process-launch APIs outside that runner. The official client wrapper always uses the checksum-pinned packaged script and constrains Node selection to an executable named `node`. A separately selected native Compose executable must use a native provider filename and return an exact semantic version, 40-character source commit, and `stephenlclarke/container-compose` source identity before it can receive a project command. Explicit socket selection also rejects `docker.sock` and `docker.raw.sock`, including symlink aliases, before any connection attempt. A cached, side-effect-free identity probe must then identify the listening process as `devcontainer-engine` before the adapter sends its first workload request, so a foreign Docker-compatible endpoint cannot be selected under another socket filename.
- Every main product dependency is pinned through `Package.resolved`; release artifacts include Apache-compatible notices, SPDX SBOMs, checksums, and provenance attestations. The process-isolated Compose payload additionally vendors its exact Go build list and carries a separate provider SBOM plus full legal texts for its SwiftPM dependencies, Go modules, and Go standard library.
- Public pull requests never execute on the physical Apple runtime runner.

See [SECURITY.md](SECURITY.md) and [QUALITY.md](QUALITY.md) for disclosure and release gates.

## Configuration and state

User configuration lives in `~/.config/devcontainer/config.toml`. By default,
the generated `socket` is the absolute path returned by
`FileManager.default.temporaryDirectory`, followed by
`devcontainer/engine.sock`; on macOS this is the current user's private
per-login temporary root. The following example instead selects an explicit
stable user-owned runtime path:

```toml
backend = "stock"
socket = "~/.local/run/devcontainer/engine.sock"

[runtime]
executable = "/usr/local/bin/container"

[state]
database = "~/Library/Application Support/devcontainer/state.sqlite"

[compose]
provider = "container-compose"

[compatibility]
strict = true
```

All public commands resolve the same selection with this precedence: explicit
command option, documented environment variable, configuration file, then the
user-scoped default. `DEVCONTAINER_CONFIG`, `DEVCONTAINER_BACKEND`,
`DEVCONTAINER_COMPOSE_PROVIDER`, `DEVCONTAINER_CONTAINER_BIN`,
`DEVCONTAINER_SOCKET`, and `DEVCONTAINER_STATE` are the supported overrides;
ambient `DOCKER_HOST` is never an authority source. When the pinned reference
CLI or native Compose provider needs that compatibility variable, devcontainer
overwrites it with its selected project-owned Apple-backed socket.
Unknown or duplicate configuration keys and relative runtime, state, or socket
paths fail closed. Per-project provider choice and configuration digest live in
the service database. Secrets are not accepted in configuration files.
`container devcontainer doctor --format json` emits a machine-readable backend
fingerprint and capability report.

New configurations resolve an omitted Compose provider from the backend: stock uses Docker Compose over the compatibility socket, and the matched fork uses `container-compose`. Existing explicit provider choices are not rewritten. It passes the resolved socket as `CONTAINER_COMPOSE_ENGINE_SOCKET` and the resolved executable as both `CONTAINER_BIN` and `CONTAINER_COMPOSE_CONTAINER`, including configuration and cleanup probes. These values supersede inherited Compose-specific settings. Project ownership comes from the resolved runtime backend, not the frontend. Both frontend choices preserve the same runtime claim and reject conflicts before mutation. The selected frontend must be executable before project state is created; a missing native executable never triggers a Docker fallback. These checks establish configuration and state consistency, not runtime-service identity qualification. The explicit Docker example above documents the legacy opt-in path.

The unreleased inherited-process runner owns one signal relay per host process. It forwards HUP, INT, QUIT, TERM, USR1, USR2 and WINCH to the exact unreaped child PID, keeps inherited streams and child exit status, and joins signal callbacks before restoring prior dispositions. Signal forwarding and child reaping share the same lock, preventing callbacks from signalling a reused PID even during error cleanup. A competing inherited launch fails before spawning. The existing separate child process group and controlling-terminal handoff remain in place; cancellation retains its bounded owned-group cleanup.

E13 mode 2 tests that relay through a TTY Compose `run` with noninteractive stdin. The guest disables PTY newline conversion and echo before its first marker; the exact measured stream is `compose-stdout`, one `signal:USR1` and one `signal:TERM` line, followed by exit 23 and auto-removal. The result binds mode 2 to the inspected guest `Tty=true` and `OpenStdin=false`; the importer rejects old non-TTY evidence. The previous non-TTY run observed two guest USR1 traps in Docker and stock but one in the fork. Source inspection found two Docker Compose 5.3.1 non-TTY forwarding paths, while the fork used one; this explains the explicit terminal-mode scope, not a pass for the old run. E09 retains separate non-TTY stdout/stderr coverage, while non-TTY signal-output equivalence is outside E13's claim. Historical failed receipts remain unchanged.

Native runtime Compose fixtures invoke the signed `devcontainer-compose` wrapper with explicit lane selections. Stock Apple selects the manifest-pinned Docker Compose client over the owned compatibility socket; the matched fork selects the authenticated external `container-compose` provider. Both lanes bind their Container executable, private empty TOML configuration, backend, state database and Engine socket. The isolated child environment preserves these selections alongside private HOME and provider roots, preventing ambient configuration or executable discovery.

## Observability

Structured logs use correlation, project, resource, endpoint, provider, and elapsed-time fields. Values are privacy-redacted before emission. Metrics are local by default and include request latency, stream termination reason, reconciliation outcome, resource leak count, and parity fixture timing. Parity evidence compares stock Apple with Docker, the enhanced provider with Docker, and the enhanced provider directly with stock Apple for every matching fixture. Comparable or better performance (`<=1.00x` the matching comparator) is the objective, and any completed result above `2.50x` requires further investigation. A result at or above `10.00x` its matching comparator, non-completion, or missing or invalid timing evidence fails the gate without changing the separately reported functional result. The full target and current implementation gaps are defined in [`PARITY-ROADMAP.md`](PARITY-ROADMAP.md). There is no outbound telemetry in the initial product.

The E04 parity timer begins only after each lane has separately proved its selected builder with one uniquely tagged disposable build and verified removal. The setup receipt is retained outside the fixture duration; the existing E04 semantic assertions and timing limits remain unchanged.

`container devcontainer diagnostics` creates a reviewable archive containing versions, capability probes, redacted logs, runtime resource summaries, config hashes, and recent event state. The command prints the archive manifest before writing it.

## Packaging

The release archive contains a valid Apple CLI plug-in directory, standalone
executables, build metadata, license, notices, SBOM, and service definition.
The Homebrew formula installs this project without forcing either Apple runtime
distribution. `devcontainer plugin register` creates the one explicit symlink
under the active runtime's reported installation root; it is idempotent and
refuses to replace a foreign file, directory, or link. Registration can
therefore be tested independently against an official Apple package and
Stephen's Homebrew runtime.

Stable formulae use immutable semantic release assets. The generated
`devcontainer-current` formula uses a monotonically increasing
`current.RUN.SHA12` version and an immutable `current-SHA40` prerelease with a
commit-identified asset. The release is published and authenticated before the
formula fetch test, and the tap is pushed only after that exact formula passes.
A stable release remains non-latest until the tested tap commit is pushed;
only then is its editable Latest marker promoted. A retry after publication
recovers the published bytes rather than assuming a new notarized build is
byte-identical. The complete fail-closed transaction is defined in
[RELEASE.md](RELEASE.md).

## Release definition of done

A stable tag is prohibited until:

- every fixture in `Tests/Parity/manifest.json` is implemented;
- Docker oracle, stock Apple 1.4.1, and `container-compose` 0.15.1 recordings pass;
- real pinned VS Code and Dev Containers extension E2E passes;
- no functional difference is normalized, waived, retried into success, or marked expected;
- hosted CI, coverage, Sonar, CodeQL, dependency review, sanitizers, Docs, package validation, SBOM, attestation, and Homebrew tests are bound to the exact tag commit;
- the Homebrew-installed artifact passes a physical-runner smoke test;
- documentation and the compatibility ledger match the evidence.

## Risks and mitigations

| Risk | Consequence | Mitigation |
| --- | --- | --- |
| Apple package source instability | Adapter fails after minor upgrades | Exact stable pin, isolated adapter target, capability probe |
| Docker wire-semantic mismatch | VS Code fails despite successful native calls | Raw protocol tests and Docker/Dev Containers black-box oracle |
| Missing Apple primitive | Requested configuration cannot be represented | Typed fail-fast capability error, upstream issue, no false success |
| Compose label/model mismatch | Primary service cannot be discovered or reused | Native-to-Docker label projection and filter translation |
| Split provider state | Leaks, wrong attach target, unsafe cleanup | Immutable project lease and runtime-as-source-of-truth reconciliation |
| Stream/TTY differences | Broken terminal, server install, or exit status | Byte-level multiplexing, PTY resize, cancellation, and VS Code E2E fixtures |
| Self-hosted runner compromise | Release credentials or host exposed | Trusted exact commits only, ephemeral state, no fork PR code, least privilege |
| Mutable upstream oracle | Parity results drift | Checked-in exact refs, versions, image digests, and fixture revisions |
| Overbroad Docker claim | Users assume unsupported production behavior | Advertise only the tested API range and Dev Containers compatibility scope |

The finalized-package component mode accepts E06 network/volume, E07 init attachment/history, E13 Compose signals or E14 Compose terminal size for phased feedback using the existing three-lane runner, exact comparator and owned cleanup. It emits only a nonqualifying component result naming the selected fixture, with V01 skipped and no release authority. A complete 84-cell campaign remains required for release.

An isolated native E06 component prepares the retained, authenticated guest kernel and images through the existing owned-guest provider path before Engine startup. Its legacy network/volume probe and assertions remain unchanged. Preparation writes only the admitted active private provider HOME, verifies kernel bytes and source identity, and preserves failure and cleanup fences. Docker and full-campaign fixture selection retain their existing preparation behavior. The original missing-kernel component failure remains failed; all 16 focused offline regressions pass; fresh signed E06 proof remains required.

Enhanced CLI whole-second creation and process-start dates are validated with the same `JSONEncoder.iso8601` codec used by the provider. This avoids a formatter rounding mismatch at the second boundary while retaining exact native timestamps and existing fractional-date and identity checks. Wrong fields and adjacent encoded seconds remain rejected; no timestamp tolerance is introduced. The signed 577 E06 fork failure remains recorded. All 322 optimized stock runtime cases pass, including precise boundary checks with preserved seeded metadata and adjacent encoded-second rejection; fresh signed qualification remains required.

The unreleased native Docker frontend treats an Engine HTTP 404 from its supported complete-ID `rm -f`/`rm --force` command as nonfatal absence, matching the pinned Docker CLI. It returns no removed-ID output for absence. Other statuses, transport failures, cancellation and malformed successful responses remain errors; ordinary inspection and the Engine API keep their existing not-found behavior. This permits VS Code rebuild and its shutdown monitor to race removal of the same container without changing ownership or cleanup proof requirements. The tests-only optimized stock run reproduces the absent-target failure; the corrected optimized stock suite passes all 113 cases, with coverage on every removal-helper line. Fresh signed runtime qualification remains required.

Shared non-TTY duplex probe evidence records only accepted input bytes, received wire bytes, EOF flags and elapsed monotonic times/counts for positive socket reads and writes. Timings start when duplex pumping begins; bytes already received during upgrade are counted but have no invented read timestamp. Missing progress uses null timestamps and zero operation counts. These observations do not prove guest consumption and do not change payloads, deadlines, parity comparison or cleanup admission.

Native component diagnostics admit only a single selected E06, E07, E13 or E14 fixture; duplicate and mixed selections remain rejected. An inspect HTTP 409 can retain a valid message-only JSON body of at most 64 KiB in the private service journal. Probe events expose only its entry name, checksum and byte count. Success, absence, ownership checks, fixture assertions and deadlines remain unchanged; diagnostic results cannot authorize publication.
