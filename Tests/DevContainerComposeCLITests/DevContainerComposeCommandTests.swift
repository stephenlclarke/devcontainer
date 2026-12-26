//===----------------------------------------------------------------------===//
// Copyright 2026 devcontainer project authors.
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
// https://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.
//===----------------------------------------------------------------------===//

import Darwin
@testable import DevContainerComposeCLI
import DevContainerCore
import DevContainerModel
import DevContainerState
import DevContainerTestStorage
import Foundation
import Testing

@Suite(.serialized)
struct DevContainerComposeCommandTests {
    @Test(arguments: [Int32(0), Int32(7)], [BackendProvider.stock, .containerCompose])
    func `version entrypoint preserves status for the native provider on either backend`(
        status: Int32, backend: BackendProvider
    ) async throws {
        let fixture = try ComposeCommandFixture(
            projectName: "version-entrypoint",
            backend: backend,
            exitStatus: status
        )
        #expect(try await DevContainerComposeCommand.run(
            arguments: ["version", "--short"], environment: fixture.environment
        ) == status)
        #expect(try fixture.invocations() == ["version --format json"])
        #expect(!FileManager.default.fileExists(atPath: fixture.state.path))
    }

    @Test(arguments: ["--short", "-s"])
    func `native short version cannot be mistaken for Docker Compose v1`(flag: String) async throws {
        let fixture = try ComposeCommandFixture(projectName: "cf-c01-project")
        let environment = fixture.environment
        let executable = try URL(fileURLWithPath: #require(environment["DEVCONTAINER_COMPOSE_BIN"]))
        let result = try #require(try await DevContainerComposeCommand.nativeShortVersion(
            provider: .containerCompose,
            executable: executable,
            arguments: ["version", flag], environment: environment
        ))
        #expect(result.exitCode == 0)
        #expect(String(data: result.standardOutput, encoding: .utf8) == "container-compose 0.15.1\n")
        #expect(String(data: result.standardError, encoding: .utf8) == "native diagnostic\n")
        #expect(!FileManager.default.fileExists(atPath: fixture.state.path))
        #expect(try fixture.invocations() == ["version --format json"])
    }

    @Test
    func `native version failure preserves status and both streams`() async throws {
        let fixture = try ComposeCommandFixture(projectName: "version-failure", exitStatus: 7)
        let environment = fixture.environment
        let executable = try URL(fileURLWithPath: #require(environment["DEVCONTAINER_COMPOSE_BIN"]))
        let result = try #require(try await DevContainerComposeCommand.nativeShortVersion(
            provider: .containerCompose,
            executable: executable,
            arguments: ["version", "--short"], environment: environment
        ))
        #expect(result.exitCode == 7)
        let json = #"{"version":"0.15.1","source":"stephenlclarke/container-compose","commit":"test"}"#
        #expect(String(data: result.standardOutput, encoding: .utf8) == json + "\n")
        #expect(String(data: result.standardError, encoding: .utf8) == "native diagnostic\n")
        #expect(try fixture.invocations() == ["version --format json"])
    }

    @Test(arguments: ["", "one\ntwo"])
    func `invalid native short version is rejected`(version: String) async throws {
        let fixture = try ComposeCommandFixture(projectName: "invalid-version")
        var environment = fixture.environment
        environment["VERSION_OUTPUT"] = version
        await #expect(throws: DevContainerError.self) {
            _ = try await DevContainerComposeCommand.nativeShortVersion(
                provider: .containerCompose,
                executable: URL(fileURLWithPath: #require(environment["DEVCONTAINER_COMPOSE_BIN"])),
                arguments: ["version", "--short"], environment: environment
            )
        }
    }

    @Test
    func `native short version rejects an unexpected provider source`() async throws {
        let fixture = try ComposeCommandFixture(projectName: "invalid-provider-source")
        var environment = fixture.environment
        environment["VERSION_SOURCE"] = "unrecognized/provider"
        await #expect(throws: DevContainerError.self) {
            _ = try await DevContainerComposeCommand.nativeShortVersion(
                provider: .containerCompose,
                executable: URL(fileURLWithPath: #require(environment["DEVCONTAINER_COMPOSE_BIN"])),
                arguments: ["version", "--short"], environment: environment
            )
        }
    }

    @Test(arguments: [["version"], ["version", "--format", "json"]])
    func `ordinary native version commands are untouched`(arguments: [String]) async throws {
        #expect(try await DevContainerComposeCommand.nativeShortVersion(
            provider: .containerCompose, executable: URL(fileURLWithPath: "/must-not-launch"),
            arguments: arguments, environment: [:]
        ) == nil)
    }

    @Test(arguments: [BackendProvider.stock, .containerCompose], [true, false])
    func `explicit native provider receives selected runtime and socket despite ambient conflicts`(
        backend: BackendProvider, useConfiguration: Bool
    ) async throws {
        let fixture = try ComposeCommandFixture(projectName: "native-selection", backend: backend)
        var environment = fixture.environment
        environment.removeValue(forKey: "DEVCONTAINER_COMPOSE_PROVIDER")
        let runtime = fixture.root.appendingPathComponent("selected-container").path
        let socket = fixture.root.appendingPathComponent("selected.sock").path
        environment["CONTAINER_BIN"] = "/unrelated/container"
        environment["CONTAINER_COMPOSE_CONTAINER"] = "/another/container"
        environment["CONTAINER_COMPOSE_ENGINE_SOCKET"] = "/unrelated/engine.sock"
        environment["CONTAINER_COMPOSE_RUNTIME_CAPABILITIES"] = "unrelated-capability"
        environment["CONTAINER_COMPOSE_RUNTIME_PROFILE"] = backend == .stock
            ? "enhanced"
            : "stock"
        environment["DEVCONTAINER_DOCKER_BIN"] = "/missing/docker"
        environment["DEVCONTAINER_DOCKER_COMPOSE_BIN"] = "/missing/docker-compose"
        if useConfiguration {
            environment.removeValue(forKey: "DEVCONTAINER_SOCKET")
            try DevContainerConfigurationStore.save(
                DevContainerConfiguration(
                    backend: backend, composeProvider: .containerCompose, containerExecutable: runtime,
                    socket: socket, stateDatabase: fixture.state.path
                ),
                to: fixture.root.appendingPathComponent("config.toml")
            )
        } else {
            environment["DEVCONTAINER_COMPOSE_PROVIDER"] = ComposeProviderKind.containerCompose.rawValue
            environment["DEVCONTAINER_CONTAINER_BIN"] = runtime
            environment["DEVCONTAINER_SOCKET"] = socket
        }
        #expect(try await DevContainerComposeCommand.run(
            arguments: useConfiguration ? ["up"] : ["--project-name", "native-selection", "up"],
            environment: environment
        ) == 0)
        let expectedEnvironment = [
            socket, runtime, runtime,
            "io.github.stephenlclarke.container.compose.network-aliases.v1",
            backend == .stock ? "stock" : "enhanced"
        ]
        #expect(try fixture.runtimeEnvironment() == (
            useConfiguration ? expectedEnvironment + expectedEnvironment : expectedEnvironment
        ))
        let store = try SQLiteStateStore(path: fixture.state)
        #expect(try await store.project(
            key: ProjectKey(rawValue: "\(getuid()):native-selection")
        )?.provider == backend)
        #expect(try fixture.invocations().count == (useConfiguration ? 2 : 1))
    }

    @Test(arguments: [BackendProvider.stock, .containerCompose])
    func `native frontend preserves configured runtime ownership`(backend: BackendProvider) async throws {
        let fixture = try ComposeCommandFixture(
            projectName: "selected-runtime",
            backend: backend
        )
        var environment = fixture.environment
        environment["CONTAINER_COMPOSE_RUNTIME_PROFILE"] = backend == .stock
            ? "enhanced"
            : "stock"
        #expect(
            try await DevContainerComposeCommand.run(
                arguments: ["--project-name", "selected-runtime", "up"],
                environment: environment
            ) == 0
        )
        let expectedProfile = backend == .stock ? "stock" : "enhanced"
        #expect(try fixture.runtimeEnvironment().last == expectedProfile)
        let store = try SQLiteStateStore(path: fixture.state)
        let project = try await store.project(key: ProjectKey(rawValue: "\(getuid()):selected-runtime"))
        #expect(project?.provider == backend)
        #expect(try fixture.invocations().count == 1)
    }

    @Test
    func `missing native frontend cannot claim a project or fall back to Docker`() async throws {
        let fixture = try ComposeCommandFixture(projectName: "missing-native", backend: .stock)
        var environment = fixture.environment
        environment["DEVCONTAINER_COMPOSE_PROVIDER"] = ComposeProviderKind.containerCompose.rawValue
        let native = environment["DEVCONTAINER_COMPOSE_BIN"]
        environment["DEVCONTAINER_DOCKER_BIN"] = native
        environment["DEVCONTAINER_DOCKER_COMPOSE_BIN"] = native
        environment["DEVCONTAINER_COMPOSE_BIN"] = fixture.root.appendingPathComponent("missing").path
        await #expect(throws: DevContainerError.self) {
            _ = try await DevContainerComposeCommand.run(
                arguments: ["--project-name", "missing-native", "up"],
                environment: environment
            )
        }
        #expect(try fixture.invocations().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: fixture.state.path))
    }

    @Test
    func `orchestration cannot migrate an existing project to another runtime`() async throws {
        let fixture = try ComposeCommandFixture(projectName: "owned", backend: .stock)
        let store = try SQLiteStateStore(path: fixture.state)
        let key = ProjectKey(rawValue: "\(getuid()):owned")
        _ = try await store.claimProject(
            key: key,
            provider: .containerCompose,
            composeProject: "owned",
            projectDirectory: fixture.root.path,
            configurationHash: "previous"
        )
        await #expect(throws: DevContainerError.self) {
            _ = try await DevContainerComposeCommand.run(
                arguments: ["--project-name", "owned", "up"],
                environment: fixture.environment
            )
        }
        #expect(try fixture.invocations().isEmpty)
        #expect(try await store.project(key: key)?.provider == .containerCompose)
        #expect(try await store.unfinishedOperations().isEmpty)
    }

    @Test
    func `mutating command claims the project name resolved by Compose`() async throws {
        let fixture = try ComposeCommandFixture(projectName: "canonical-project")
        let environment = fixture.environment

        #expect(
            try await DevContainerComposeCommand.run(
                arguments: [
                    "--env-file", fixture.root.appendingPathComponent(".env").path,
                    "-f", "/projects/example/compose.yaml",
                    "up", "--profile", "debug", "--detach"
                ],
                environment: environment
            ) == 0
        )

        let store = try SQLiteStateStore(path: fixture.state)
        let project = try await store.project(
            key: ProjectKey(rawValue: "\(getuid()):canonical-project")
        )
        #expect(project?.provider == .stock)
        let invocations = try fixture.invocations()
        #expect(
            invocations.contains(
                "--env-file \(fixture.root.appendingPathComponent(".env").path) "
                    + "-f /projects/example/compose.yaml --profile debug config --format json"
            )
        )
        #expect(
            invocations.contains(
                "--env-file \(fixture.root.appendingPathComponent(".env").path) "
                    + "-f /projects/example/compose.yaml up --profile debug --detach"
            )
        )
    }

    @Test
    func `enhanced runtime claims projects with its engine provider`() async throws {
        let fixture = try ComposeCommandFixture(
            projectName: "enhanced-project",
            backend: .containerCompose
        )

        #expect(
            try await DevContainerComposeCommand.run(
                arguments: ["--project-name", "enhanced-project", "up", "--detach"],
                environment: fixture.environment
            ) == 0
        )

        let store = try SQLiteStateStore(path: fixture.state)
        #expect(
            try await store.project(
                key: ProjectKey(rawValue: "\(getuid()):enhanced-project")
            )?.provider == .containerCompose
        )
    }

    @Test
    func `native compose never falls back to Docker or Colima executables`() async throws {
        let fixture = try ComposeCommandFixture(projectName: "dockerless-project")

        #expect(
            try await DevContainerComposeCommand.run(
                arguments: ["--project-name", "dockerless-project", "up", "--detach"],
                environment: fixture.environment
            ) == 0
        )
        #expect(try fixture.trapInvocations().isEmpty)
        let packagedAdapter = Paths(environment: fixture.environment)
            .dockerCompatibility.path
        #expect(try fixture.runtimeSelections() == [
            "stock|/fixtures/container|\(packagedAdapter)|\(fixture.socket.path)"
                + "|io.github.stephenlclarke.container.compose.network-aliases.v1"
                + "|unix://\(fixture.socket.path)"
        ])
        #expect(
            try fixture.invocations() == [
                "--project-name dockerless-project up --detach"
            ]
        )
    }

    @Test
    func `native compose rejects explicit Docker and Colima executables`() async throws {
        let fixture = try ComposeCommandFixture(projectName: "dockerless-project")

        for executable in ["docker-compose", "colima"] {
            var environment = fixture.environment
            environment["DEVCONTAINER_COMPOSE_BIN"] = fixture
                .forbiddenExecutable(named: executable).path
            await #expect(throws: DevContainerError.self) {
                _ = try await DevContainerComposeCommand.run(
                    arguments: ["--project-name", "dockerless-project", "up"],
                    environment: environment
                )
            }
        }
        #expect(try fixture.trapInvocations().isEmpty)
        #expect(try fixture.invocations().isEmpty)
    }

    @Test
    func `compatibility adapter environment override is ignored`() async throws {
        let fixture = try ComposeCommandFixture(projectName: "dockerless-project")
        var environment = fixture.environment
        let forbidden = fixture.forbiddenExecutable(named: "docker")
        environment["DEVCONTAINER_DOCKER_BIN"] = forbidden.path

        #expect(
            try await DevContainerComposeCommand.run(
                arguments: ["--project-name", "dockerless-project", "up"],
                environment: environment
            ) == 0
        )
        #expect(try fixture.trapInvocations().isEmpty)
        #expect(try fixture.runtimeSelections().allSatisfy { !$0.contains(forbidden.path) })
    }

    @Test
    func `external compose must identify the native provider source`() async throws {
        let fixture = try ComposeCommandFixture(
            projectName: "dockerless-project",
            composeSource: "example/foreign-compose"
        )

        await #expect(throws: DevContainerError.self) {
            _ = try await DevContainerComposeCommand.run(
                arguments: ["--project-name", "dockerless-project", "up"],
                environment: fixture.environment
            )
        }
        #expect(try fixture.invocations().isEmpty)
    }

    @Test
    func `explicit project mutations claim without a configuration probe`() async throws {
        let fixture = try ComposeCommandFixture(projectName: "ignored")

        #expect(
            try await DevContainerComposeCommand.run(
                arguments: ["scale", "--project-name", "explicit-project", "web=2"],
                environment: fixture.environment
            ) == 0
        )

        let store = try SQLiteStateStore(path: fixture.state)
        #expect(
            try await store.project(
                key: ProjectKey(rawValue: "\(getuid()):explicit-project")
            )?.provider == .stock
        )
        #expect(try fixture.invocations() == ["scale --project-name explicit-project web=2"])
    }

    @Test
    func `invalid explicit project names fail before provider execution`() async throws {
        let fixture = try ComposeCommandFixture(projectName: "ignored")

        await #expect(throws: DevContainerError.self) {
            _ = try await DevContainerComposeCommand.run(
                arguments: ["--project-name", "Invalid", "up"],
                environment: fixture.environment
            )
        }
        #expect(try fixture.invocations().isEmpty)
    }

    @Test
    func `failed mutations preserve child status and failed recovery state`() async throws {
        let fixture = try ComposeCommandFixture(
            projectName: "ignored",
            exitStatus: 17
        )

        #expect(
            try await DevContainerComposeCommand.run(
                arguments: ["--project-name", "failed-project", "up"],
                environment: fixture.environment
            ) == 17
        )

        let store = try SQLiteStateStore(path: fixture.state)
        let project = try await store.project(
            key: ProjectKey(rawValue: "\(getuid()):failed-project")
        )
        #expect(project?.reconciliationState == .failed)
        #expect(project?.desiredGeneration == 1)
        #expect(try await store.unfinishedOperations().isEmpty)
    }

    @Test
    func `mutating child cannot outlive its request deadline`() async throws {
        let fixture = try ComposeCommandFixture(projectName: "ignored")
        var environment = fixture.environment
        environment["HANG_MUTATION"] = "1"
        let clock = ContinuousClock()
        let started = clock.now

        await #expect(throws: DevContainerError.self) {
            _ = try await DevContainerComposeCommand.run(
                arguments: ["--project-name", "deadline-project", "up"],
                environment: environment,
                mutationTimeout: 2
            )
        }

        #expect(started.duration(to: clock.now) < .seconds(5))
        #expect(try fixture.invocations() == [
            "--project-name deadline-project up"
        ])
        let recordedProcessID = try fixture.mutationProcessID()
        let processID = try #require(recordedProcessID)
        let processStatus = Darwin.kill(processID, 0)
        let processError = errno
        #expect(processStatus == -1)
        #expect(processError == ESRCH)
    }

    @Test
    func `project discovery cannot outlive its mutation deadline`() async throws {
        let fixture = try ComposeCommandFixture(projectName: "ignored")
        var environment = fixture.environment
        environment["HANG_CONFIG"] = "1"
        let clock = ContinuousClock()
        let started = clock.now

        await #expect(throws: DevContainerError.self) {
            _ = try await DevContainerComposeCommand.run(
                arguments: ["up"],
                environment: environment,
                mutationTimeout: 2
            )
        }

        #expect(started.duration(to: clock.now) < .seconds(5))
        #expect(try fixture.invocations() == ["config --format json"])
        let recordedProcessID = try fixture.mutationProcessID()
        let processID = try #require(recordedProcessID)
        let processStatus = Darwin.kill(processID, 0)
        let processError = errno
        #expect(processStatus == -1)
        #expect(processError == ESRCH)
    }

    @Test
    func `native down retains claim when live volume probe is nonempty`() async throws {
        let projectName = "native-volume-project"
        let fixture = try ComposeCommandFixture(
            projectName: "ignored",
            liveVolumes: ["\(projectName)_cache"]
        )
        let project = ProjectKey(rawValue: "\(getuid()):\(projectName)")

        #expect(
            try await DevContainerComposeCommand.run(
                arguments: ["--project-name", projectName, "down"],
                environment: fixture.environment
            ) == 0
        )

        let store = try SQLiteStateStore(path: fixture.state)
        #expect(try await store.project(key: project)?.provider == .stock)
        #expect(
            try fixture.invocations() == [
                "--project-name \(projectName) down",
                "--project-name \(projectName) volumes --quiet"
            ]
        )
    }

    @Test
    func `native down retains claim when volume reconciliation fails`() async throws {
        let projectName = "unreconciled-volume-project"
        let fixture = try ComposeCommandFixture(
            projectName: "ignored",
            volumeProbeStatus: 23
        )
        let project = ProjectKey(rawValue: "\(getuid()):\(projectName)")

        #expect(
            try await DevContainerComposeCommand.run(
                arguments: ["--project-name", projectName, "down"],
                environment: fixture.environment
            ) == 0
        )

        let store = try SQLiteStateStore(path: fixture.state)
        #expect(try await store.project(key: project)?.provider == .stock)
    }

    @Test
    func `volume reconciliation cannot outlive the mutation deadline`() async throws {
        let projectName = "volume-deadline-project"
        let fixture = try ComposeCommandFixture(projectName: "ignored")
        var environment = fixture.environment
        environment["HANG_VOLUME_PROBE"] = "1"
        let clock = ContinuousClock()
        let started = clock.now

        #expect(
            try await DevContainerComposeCommand.run(
                arguments: ["--project-name", projectName, "down"],
                environment: environment,
                mutationTimeout: 2
            ) == 0
        )

        #expect(started.duration(to: clock.now) < .seconds(5))
        #expect(try fixture.invocations() == [
            "--project-name \(projectName) down",
            "--project-name \(projectName) volumes --quiet"
        ])
        let recordedProcessID = try fixture.mutationProcessID()
        let processID = try #require(recordedProcessID)
        let processStatus = Darwin.kill(processID, 0)
        let processError = errno
        #expect(processStatus == -1)
        #expect(processError == ESRCH)

        let store = try SQLiteStateStore(path: fixture.state)
        let project = ProjectKey(rawValue: "\(getuid()):\(projectName)")
        #expect(try await store.project(key: project)?.provider == .stock)
    }

    @Test
    func `successful project removal releases the provider claim`() async throws {
        for arguments in [
            ["--project-name", "down-project", "down"],
            ["--project-name", "wait-project", "wait", "web", "--down-project"]
        ] {
            let fixture = try ComposeCommandFixture(projectName: "ignored")
            let projectName = arguments[1]
            let project = ProjectKey(rawValue: "\(getuid()):\(projectName)")
            let store = try SQLiteStateStore(path: fixture.state)
            _ = try await store.claimProject(
                key: project,
                provider: .stock,
                composeProject: projectName,
                projectDirectory: fixture.root.path,
                configurationHash: "previous"
            )
            let now = Date()
            try await store.recordResource(
                ResourceRecord(
                    runtimeKind: "container",
                    runtimeID: RuntimeID(rawValue: "\(projectName)-app"),
                    dockerID: DockerID(rawValue: "\(projectName)-docker"),
                    project: project,
                    logicalName: "app",
                    role: "primary",
                    provider: .stock,
                    specificationHash: "specification",
                    generation: 1,
                    observedState: "running",
                    labelsHash: "labels",
                    createdAt: now,
                    updatedAt: now
                )
            )
            #expect(
                try await DevContainerComposeCommand.run(
                    arguments: arguments,
                    environment: fixture.environment
                ) == 0
            )

            #expect(
                try await store.project(key: project) == nil
            )
            #expect(try await store.resources(project: project).isEmpty)
        }
    }
}

private final class ComposeCommandFixture {
    let root: URL
    let state: URL
    let socket: URL
    private let executable: URL
    private let invocationLog: URL
    private let trapLog: URL
    private let runtimeSelectionLog: URL
    private let mutationProcessIDLog: URL
    private let backend: BackendProvider
    private let exitStatus: Int32
    private let liveVolumes: [String]
    private let volumeProbeStatus: Int32

    init(
        projectName: String,
        backend: BackendProvider = .stock,
        exitStatus: Int32 = 0,
        liveVolumes: [String] = [],
        volumeProbeStatus: Int32 = 0,
        composeSource: String = "stephenlclarke/container-compose"
    ) throws {
        self.backend = backend
        self.exitStatus = exitStatus
        self.liveVolumes = liveVolumes
        self.volumeProbeStatus = volumeProbeStatus
        root = TestStorage.temporaryDirectory
            .appendingPathComponent(
                "devcontainer-compose-cli-tests-\(UUID().uuidString)",
                isDirectory: true
            )
        state = root.appendingPathComponent("state.sqlite")
        socket = root.appendingPathComponent("engine.sock")
        executable = root.appendingPathComponent("container-compose")
        invocationLog = root.appendingPathComponent("invocations.log")
        trapLog = root.appendingPathComponent("forbidden-executables.log")
        runtimeSelectionLog = root.appendingPathComponent("runtime-selections.log")
        mutationProcessIDLog = root.appendingPathComponent("mutation-process.pid")
        try FileManager.default.createDirectory(
            at: root,
            withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700]
        )
        try Data(Self.composeScript(
            projectName: projectName,
            exitStatus: exitStatus,
            composeSource: composeSource
        ).utf8).write(to: executable, options: .atomic)
        #expect(chmod(executable.path, S_IRWXU) == 0)
        for forbidden in ["docker", "docker-compose", "colima"] {
            let trap = root.appendingPathComponent(forbidden)
            let trapScript = """
            #!/bin/sh
            printf '%s\n' '\(forbidden)' >> '\(trapLog.path)'
            exit 97
            """
            try Data(trapScript.utf8).write(to: trap, options: .atomic)
            #expect(chmod(trap.path, S_IRWXU) == 0)
        }
    }

    private static func composeScript(
        projectName: String,
        exitStatus: Int32,
        composeSource: String
    ) -> String {
        """
        #!/bin/sh
        set -eu
        if [ "$*" = "version --format json" ]; then
          test -z "${DOCKER_CONTEXT-}"
          test -z "${DOCKER_CONFIG-}"
          test -z "${DOCKER_API_VERSION-}"
          printf '%s\n' '{"version":"0.15.0","source":"\(composeSource)","commit":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","containerDistribution":"apple"}'
          exit 0
        fi
        printf '%s\n' "$*" >> "$INVOCATION_LOG"
        printf '%s|%s|%s|%s|%s|%s\n' \
          "$CONTAINER_COMPOSE_RUNTIME_PROFILE" \
          "$CONTAINER_COMPOSE_CONTAINER" \
          "$CONTAINER_BIN" \
          "$CONTAINER_COMPOSE_ENGINE_SOCKET" \
          "${CONTAINER_COMPOSE_RUNTIME_CAPABILITIES-}" \
          "$DOCKER_HOST" >> "$RUNTIME_SELECTION_LOG"
        printf '%s\n' "${CONTAINER_COMPOSE_ENGINE_SOCKET-}" "${CONTAINER_BIN-}" \\
          "${CONTAINER_COMPOSE_CONTAINER-}" "${CONTAINER_COMPOSE_RUNTIME_CAPABILITIES-}" \\
          "${CONTAINER_COMPOSE_RUNTIME_PROFILE-}" >> "$RUNTIME_ENVIRONMENT_LOG"
        case " $* " in
          *" version --format json "*)
            printf '{"version":"%s","source":"%s","commit":"test"}\n' \\
              "${VERSION_OUTPUT-0.15.1}" "${VERSION_SOURCE-stephenlclarke/container-compose}"
            printf '%s\n' 'native diagnostic' >&2
            exit \(exitStatus)
            ;;
          *" config --format json "*)
            if [ "${HANG_CONFIG-0}" = 1 ]; then
              printf '%s\n' "$$" > "$MUTATION_PROCESS_ID_LOG"
              while :; do sleep 60; done
            fi
            printf '%s\n' '{"name":"\(projectName)"}'
            ;;
          *" volumes --quiet "*)
            if [ "${HANG_VOLUME_PROBE-0}" = 1 ]; then
              printf '%s\n' "$$" > "$MUTATION_PROCESS_ID_LOG"
              while :; do sleep 60; done
            fi
            if [ -n "${LIVE_VOLUMES-}" ]; then
              printf '%s\n' "$LIVE_VOLUMES"
            fi
            exit "$VOLUME_PROBE_STATUS"
            ;;
          *)
            if [ "${HANG_MUTATION-0}" = 1 ]; then
              printf '%s\n' "$$" > "$MUTATION_PROCESS_ID_LOG"
              while :; do sleep 60; done
            fi
            exit \(exitStatus)
            ;;
        esac
        """
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
    }

    var environment: [String: String] {
        var result = [
            "DEVCONTAINER_COMPOSE_PROVIDER": ComposeProviderKind.containerCompose.rawValue,
            "DEVCONTAINER_BACKEND": backend.rawValue,
            "DEVCONTAINER_CONFIG": root.appendingPathComponent("config.toml").path,
            "DEVCONTAINER_SOCKET": socket.path,
            "DOCKER_HOST": "unix:///tmp/ambient-docker.sock",
            "DOCKER_CONTEXT": "desktop-linux",
            "DOCKER_CONFIG": "/tmp/docker-config",
            "DOCKER_API_VERSION": "1.24",
            "DEVCONTAINER_STATE": state.path,
            "INVOCATION_LOG": invocationLog.path,
            "MUTATION_PROCESS_ID_LOG": mutationProcessIDLog.path,
            "RUNTIME_SELECTION_LOG": runtimeSelectionLog.path,
            "RUNTIME_ENVIRONMENT_LOG": root.appendingPathComponent("runtime-environment.log").path,
            "LIVE_VOLUMES": liveVolumes.joined(separator: "\n"),
            "VOLUME_PROBE_STATUS": String(volumeProbeStatus),
            "PATH": "\(root.path):/usr/bin:/bin",
            "DEVCONTAINER_CONTAINER_BIN": "/fixtures/container"
        ]
        result["DEVCONTAINER_COMPOSE_BIN"] = executable.path
        result["DEVCONTAINER_DOCKER_BIN"] = "/fixtures/ignored-devcontainer-docker"
        return result
    }

    func runtimeEnvironment() throws -> [String] {
        try String(contentsOf: root.appendingPathComponent("runtime-environment.log"), encoding: .utf8)
            .split(separator: "\n", omittingEmptySubsequences: false)
            .dropLast().map(String.init)
    }

    func invocations() throws -> [String] {
        guard FileManager.default.fileExists(atPath: invocationLog.path) else {
            return []
        }
        return try String(contentsOf: invocationLog, encoding: .utf8)
            .split(separator: "\n")
            .map(String.init)
    }

    func trapInvocations() throws -> [String] {
        guard FileManager.default.fileExists(atPath: trapLog.path) else {
            return []
        }
        return try String(contentsOf: trapLog, encoding: .utf8)
            .split(separator: "\n")
            .map(String.init)
    }

    func mutationProcessID() throws -> Int32? {
        guard FileManager.default.fileExists(atPath: mutationProcessIDLog.path) else {
            return nil
        }
        let value = try String(contentsOf: mutationProcessIDLog, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return Int32(value)
    }

    func forbiddenExecutable(named name: String) -> URL {
        root.appendingPathComponent(name)
    }

    func runtimeSelections() throws -> [String] {
        guard FileManager.default.fileExists(atPath: runtimeSelectionLog.path) else {
            return []
        }
        return try String(contentsOf: runtimeSelectionLog, encoding: .utf8)
            .split(separator: "\n")
            .map(String.init)
    }
}

@Test
func `packaged compose is resolved beside the dispatcher archive`() {
    #expect(
        Paths.bundledComposePath(
            executablePath: "/opt/homebrew/Cellar/devcontainer/1.0.2/bin/devcontainer-compose"
        )
            == "/opt/homebrew/Cellar/devcontainer/1.0.2/libexec/devcontainer-compose/bin/compose"
    )
}

@Test
func `packaged Docker compatibility command is resolved beside the dispatcher`() {
    #expect(
        Paths.bundledDockerCompatibilityPath(
            executablePath: "/opt/homebrew/Cellar/devcontainer/1.0.2/bin/devcontainer-compose"
        )
            == "/opt/homebrew/Cellar/devcontainer/1.0.2/bin/devcontainer-docker"
    )
}
