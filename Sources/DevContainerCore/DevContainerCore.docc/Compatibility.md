# Compatibility

The unreleased Apple adapter decodes gzip-compressed tar contexts from Docker Compose before applying the same archive safety checks used for raw tar input. Decoding is limited to 1 GiB and rejects corrupt or incomplete gzip data. This source correction has component coverage; it does not extend the qualified runtime matrix.

`container devcontainer doctor` reports local prerequisites, not runtime compatibility or release qualification. The JSON `ready` field has `scope: "local-prerequisites"`; `runtimeQualification` is `"not-assessed"`. Consult the qualified compatibility matrix for supported runtime pairs.

The next native campaign selects the existing immutable Apple `container` 1.4.1 and external `container-compose` 0.15.1 release assets on the designated macOS 27/Xcode 27 host. All 28 fixtures must pass in each of the three lanes, including Compose lifecycle and actual VS Code sessions. These pins identify the pending qualification inputs; they do not extend historical release support or permit old receipts to be relabeled.

Compatibility is evidence-based. Each release records exact versions and
commits for Docker Engine, Docker CLI, Docker Compose, VS Code, the Dev
Containers extension, `@devcontainers/cli`, macOS, Apple container, and the
optional Compose provider.

The parity manifest binds every scenario to Docker-oracle, stock-Apple, and
Compose-provider lanes. A serialized trusted-runner workflow prepares and
fingerprints one distribution at a time so a lane never replaces another
lane's live runtime distribution. Release validation rejects incomplete or
missing evidence.

Stock Apple `container` 1.1.0 does not transport explicit Docker hostnames or
security options. The adapter rejects a non-empty hostname and security
options other than the already-native `seccomp=unconfined` state before
runtime creation. Stock privileged mode is also rejected instead of being
approximated with `--cap-add ALL`. A separately fingerprinted enhanced runtime
uses native flags only when its actual help surface advertises them.

The certified fixture matrix is not a claim of complete Development
Containers Specification support. See <doc:Conformance> for the complete
property audit, including arbitrary `runArgs`, GPU, advanced mounts, anonymous
volumes, and network-attachment limitations.

See the maintained repositories in the
[Dev Containers organization](https://github.com/devcontainers), especially
the [specification](https://github.com/devcontainers/spec), the
[reference CLI](https://github.com/devcontainers/cli), published
[Features](https://github.com/devcontainers/features), and
[Images](https://github.com/devcontainers/images).
