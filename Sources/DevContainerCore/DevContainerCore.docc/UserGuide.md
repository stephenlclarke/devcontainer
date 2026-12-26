# User Guide

Use the official Dev Containers CLI and VS Code extension with stock Apple
`container` through a local Apple-backed Engine API socket. This is a
project-owned Unix socket that implements the required Docker-shaped protocol,
not a Docker daemon or proxy. Its default path is
`devcontainer/engine.sock` below the current user's private macOS temporary
directory; the Docker-shaped names exposed
to VS Code are compatibility vocabulary only. Before sending a workload
request, the adapter verifies that the socket is served by the project-owned
Apple runtime engine and rejects any foreign Docker-compatible endpoint.

## Install

Install and verify Apple `container` 1.4.1 separately. The currently published
stable `devcontainer` formula is legacy version 1.0.1 and still declares Docker
dependencies, so it does not satisfy this candidate's Docker-free contract.
After the stable formula reports 1.0.2, install and verify it with:

```console
brew tap stephenlclarke/tap
brew trust --tap stephenlclarke/tap
brew install --formula stephenlclarke/tap/devcontainer
devcontainer version --short
/usr/local/bin/container system start
brew services start stephenlclarke/tap/devcontainer
devcontainer doctor --container /usr/local/bin/container
```

When macOS displays the Local Network prompt for the selected runtime's
`container-runtime-linux` helper, choose **Allow** so published host ports can
reach the container VM.

## Configure stock mode

The unreleased candidate preserves stored settings when their `configure` options are omitted. Use `--strict` or `--no-strict` to change strict compatibility explicitly. New configurations default to Docker Compose for the stock backend and the separately installed `container-compose` frontend for the matched backend. A configuration without an explicit frontend follows its selected backend; explicitly saved frontend choices remain unchanged. The native frontend receives the resolved socket and Container executable for discovery, mutation and cleanup probes, overriding ambient Compose-specific runtime settings. Backend and frontend remain independently overrideable. The Docker example below shows the stock route and can also be used to override the selection.

```console
devcontainer configure \
  --backend stock \
  --compose-provider container-compose \
  --container /usr/local/bin/container
```

The engine, context, doctor, diagnostics, and Compose commands resolve this
same configuration. Command options take precedence over environment
variables, which take precedence over the file. The context command only
prints an optional shell export for diagnostic compatibility and never changes
global system configuration.

In current development source, Compose claims the resolved runtime backend independently of frontend selection. A conflicting existing claim is rejected, and a missing frontend fails before creating project state without falling back to Docker. Component coverage of these choices does not expand the certified release matrix or remove the Docker client dependency.

The candidate native-create path completes mount and kernel checks before recording possible submission. Repairing a failed prerequisite permits retry without clearing database records. Once create may have been submitted, failure retains its recovery record; never remove that record merely to force a retry. Live recovery qualification remains separate from component tests.

## Run the official CLI

```console
devcontainer up --workspace-folder /path/to/project

devcontainer exec \
  --workspace-folder /path/to/project \
  /bin/sh -c 'uname -a'
```

## Run VS Code

Configure both Apple-backed compatibility adapters:

```json
{
  "dev.containers.dockerPath": "/opt/homebrew/bin/devcontainer-docker",
  "dev.containers.dockerComposePath": "/opt/homebrew/bin/devcontainer-compose"
}
```

Launch VS Code normally:

```console
code /path/to/project
```

Then run **Dev Containers: Reopen in Container**.

## Runtime boundary

Apple does not supply a Compose plug-in. Every Compose-backed project uses the
pinned stock-profile `container-compose` executable bundled inside the signed
devcontainer archive. The `devcontainer-compose` dispatcher never launches
Docker Compose. The same Engine-socket boundary supports stock Apple
`container` and Stephen Clarke's optional enhanced Container distribution.
An explicitly selected external Compose executable must identify its source as
`stephenlclarke/container-compose`, report a semantic version and exact source
commit, and pass that probe before it receives a project command. The selected
runtime must identify stock `apple/container` or the explicit
`stephenlclarke/container` distribution. Foreign custom distributions and
Docker-named backend or Compose-provider values fail before project work.

The 1.0.2 release candidate includes checked-in image, Dockerfile, Feature,
user, environment, lifecycle, port, reuse, Compose, engine, fault, and real VS
Code fixtures. Those fixtures become a stable certification claim only after
the release-bound parity gate passes. They do not cover every standard
property or arbitrary Docker argument. Read <doc:Conformance> before using
GPU, privileged, security, device, resource, hostname, or advanced mount
behavior.

Bind sources resolving to `docker.sock` or `docker.raw.sock` are rejected
before creation. Selecting either name as the compatibility endpoint is also
rejected, including through a symlink. The product has no host-daemon proxy
mode, and its selected runtime path must resolve to an executable named
`container`.

## Diagnostics

Current-source support-archive probes have a five-second maximum. An individual probe failure is recorded and collection continues, but cancellation or an expired enclosing request aborts and removes staging after subprocess cleanup. Published 1.0.1 does not include this change.

In current source, the Compose bridge bounds project-name and remaining-volume probes to 30 seconds without extending an earlier request deadline, and rejects truncated output above 1 MiB per stream. Failed volume discovery preserves project ownership; cancelled discovery propagates cancellation after owned-child cleanup. Actual Compose operations keep their existing lifetime. This is not yet in the published release.

Current source also bounds `plugin register`, `plugin status` and `plugin unregister` installation discovery to five seconds, preserving any earlier request deadline and reaping the owned probe. Use `--install-root` to skip discovery for an offline installation. This change is not in the published 1.0.1 binary.

In the unreleased candidate, `doctor` validates output format before running any probe and gives each runtime/Compose command a five-second deadline with owned-process cleanup. Socket metadata checks are not HTTP health checks; an absent socket is a warning. Candidate service cleanup also covers startup/waiter failure and cancellation. These component-tested changes do not expand the certified release matrix.

```console
devcontainer diagnostics \
  --container /usr/local/bin/container \
  --output "$PWD/devcontainer-diagnostics.tar.gz"
```

Review the printed manifest and archive before sharing them.

The complete task-oriented manual, including Dockerfile and Compose examples,
provider switching, backend claims, service operation, troubleshooting,
upgrade, and uninstall instructions, is the repository
[user guide](https://github.com/stephenlclarke/devcontainer/blob/main/USER_GUIDE.md).
