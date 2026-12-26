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

import DevContainerCore
import DevContainerModel
import DevContainerState
import DevContainerTestStorage
import DevContainerTestSupport
import Foundation
import Testing

@Suite(.serialized)
struct CoreBehaviorTests {
    @Test
    func `native Compose is the default and upgrades the legacy provider spelling`() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("config.toml")
        #expect(DevContainerConfiguration(socket: "/test.sock").composeProvider == .containerCompose)
        #expect(try DevContainerRuntimeSelectionResolver.resolve(
            environment: [:], configuration: path.path
        ).composeProvider == .containerCompose)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        for backend in ["stock", "container-compose"] {
            try Data("backend = \"\(backend)\"\n".utf8).write(to: path)
            #expect(try DevContainerRuntimeSelectionResolver.resolve(
                environment: [:], configuration: path.path
            ).composeProvider == .containerCompose)
        }
        try Data("[compose]\nprovider = \"docker\"\n".utf8).write(to: path)
        #expect(try DevContainerRuntimeSelectionResolver.resolve(
            environment: [:], configuration: path.path
        ).composeProvider == .containerCompose)
    }

    @Test
    func `configuration round trips and rejects invalid values`() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("config.toml")
        let value = DevContainerConfiguration(
            backend: .containerCompose,
            composeProvider: .containerCompose,
            containerExecutable: "/opt/example/container",
            socket: "/tmp/example.sock",
            stateDatabase: "/tmp/example-state.sqlite",
            strictCompatibility: false
        )
        try DevContainerConfigurationStore.save(value, to: path)
        #expect(
            try DevContainerConfigurationStore.load(
                from: path,
                defaultSocket: "unused"
            ) == value
        )

        try Data("backend = \"invalid\"\n".utf8).write(to: path)
        #expect(throws: DevContainerError.self) {
            try DevContainerConfigurationStore.load(from: path, defaultSocket: "socket")
        }
    }

    @Test
    func `configuration defaults expands home and rejects malformed policy`() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("config.toml")

        let defaults = try DevContainerConfigurationStore.load(
            from: path,
            defaultSocket: "default.sock"
        )
        #expect(defaults == DevContainerConfiguration(socket: "default.sock"))
        #expect(defaults.composeProvider == .containerCompose)

        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: false
        )
        try Data(
            """
            socket = "~/Library/Caches/devcontainer.sock"

            [compose]
            provider = "container-compose"

            [compatibility]
            strict = true
            """.utf8
        ).write(to: path)
        let expanded = try DevContainerConfigurationStore.load(
            from: path,
            defaultSocket: "unused"
        )
        #expect(
            expanded.socket
                == FileManager.default.homeDirectoryForCurrentUser.path
                + "/Library/Caches/devcontainer.sock"
        )
        #expect(expanded.composeProvider == .containerCompose)
        #expect(expanded.strictCompatibility)

        for invalid in [
            "not-an-assignment\n",
            "unknown = \"value\"\n",
            "socket = \"/one.sock\"\nsocket = \"/two.sock\"\n",
            "[compose]\nprovider = \"invalid\"\n",
            "[compatibility]\nstrict = maybe\n"
        ] {
            try Data(invalid.utf8).write(to: path)
            #expect(throws: DevContainerError.self) {
                try DevContainerConfigurationStore.load(
                    from: path,
                    defaultSocket: "unused"
                )
            }
        }
    }

    @Test
    func `legacy compose provider configuration migrates to native compose`() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("config.toml")
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: false
        )
        try Data("[compose]\nprovider = \"docker\"\n".utf8).write(to: path)

        let configuration = try DevContainerConfigurationStore.load(
            from: path,
            defaultSocket: "unused"
        )
        #expect(configuration.composeProvider == .containerCompose)
        try DevContainerConfigurationStore.save(configuration, to: path)
        #expect(
            try String(contentsOf: path, encoding: .utf8).contains(
                "provider = \"container-compose\""
            )
        )
    }

    @Test
    // The single scenario makes all four precedence levels directly comparable.
    // swiftlint:disable:next function_body_length
    func `runtime selection uses override environment configuration default precedence`() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("config.toml")
        try DevContainerConfigurationStore.save(
            DevContainerConfiguration(
                backend: .stock,
                composeProvider: .containerCompose,
                containerExecutable: "/config/container",
                socket: "/config/engine.sock",
                stateDatabase: "/config/state.sqlite",
                strictCompatibility: false
            ),
            to: path
        )

        let environment = [
            "DEVCONTAINER_BACKEND": "container-compose",
            "DEVCONTAINER_COMPOSE_PROVIDER": "container-compose",
            "DEVCONTAINER_CONTAINER_BIN": "/environment/container",
            "DEVCONTAINER_SOCKET": "/environment/engine.sock",
            "DEVCONTAINER_STATE": "/environment/state.sqlite"
        ]
        let selected = try DevContainerRuntimeSelectionResolver.resolve(
            environment: environment,
            configuration: path.path,
            backend: "stock",
            composeProvider: "container-compose",
            containerExecutable: "/override/container",
            socket: "/override/engine.sock",
            stateDatabase: "/override/state.sqlite"
        )
        #expect(selected.configuration == path)
        #expect(selected.backend == .stock)
        #expect(selected.composeProvider == .containerCompose)
        #expect(selected.containerExecutable == "/override/container")
        #expect(selected.socket == "/override/engine.sock")
        #expect(selected.stateDatabase == "/override/state.sqlite")
        #expect(!selected.strictCompatibility)

        let fromEnvironment = try DevContainerRuntimeSelectionResolver.resolve(
            environment: environment,
            configuration: path.path
        )
        #expect(fromEnvironment.backend == .containerCompose)
        #expect(fromEnvironment.composeProvider == .containerCompose)
        #expect(fromEnvironment.containerExecutable == "/environment/container")
        #expect(fromEnvironment.socket == "/environment/engine.sock")
        #expect(fromEnvironment.stateDatabase == "/environment/state.sqlite")

        let fromConfiguration = try DevContainerRuntimeSelectionResolver.resolve(
            environment: [:],
            configuration: path.path
        )
        #expect(fromConfiguration.backend == .stock)
        #expect(fromConfiguration.composeProvider == .containerCompose)
        #expect(fromConfiguration.containerExecutable == "/config/container")
        #expect(fromConfiguration.socket == "/config/engine.sock")
        #expect(fromConfiguration.stateDatabase == "/config/state.sqlite")
    }

    @Test
    func `runtime selection accepts only local absolute socket endpoints`() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("missing.toml")

        let dockerHost = try DevContainerRuntimeSelectionResolver.resolve(
            environment: ["DOCKER_HOST": "unix:///tmp/from-docker-host.sock"],
            configuration: path.path
        )
        #expect(dockerHost.socket == DevContainerPathDefaults.socket)

        #expect(throws: DevContainerError.self) {
            try DevContainerRuntimeSelectionResolver.resolve(
                environment: ["DEVCONTAINER_SOCKET": "relative.sock"],
                configuration: path.path
            )
        }
        let remoteDockerHost = try DevContainerRuntimeSelectionResolver.resolve(
            environment: ["DOCKER_HOST": "tcp://127.0.0.1:2375"],
            configuration: path.path
        )
        #expect(remoteDockerHost.socket == DevContainerPathDefaults.socket)
        #expect(throws: DevContainerError.self) {
            try DevContainerRuntimeSelectionResolver.resolve(
                environment: [:],
                configuration: path.path,
                containerExecutable: "relative-container"
            )
        }
    }

    @Test(arguments: ["false", "False", "true", "True"])
    func `complete Docker Compose service identity is imported without changing wire labels`(oneoff: String) throws {
        let docker = "com.docker.compose."
        let native = "com.apple.container.compose."
        let labels = [docker + "project": "example", docker + "service": "database", docker + "oneoff": oneoff]
        let imported = try RuntimeLabels.importDockerComposeServiceLabels(labels)
        #expect(imported[native + "version"] == "1")
        #expect(imported[native + "project"] == "example")
        #expect(imported[native + "service"] == "database")
        #expect(imported[native + "oneoff"] == oneoff.lowercased())
        #expect(try RuntimeLabels.projectComposeLabels(imported)[docker + "oneoff"] == oneoff)
        for key in labels.keys {
            var partial = labels
            partial.removeValue(forKey: key)
            #expect(try RuntimeLabels.importDockerComposeServiceLabels(partial) == partial)
        }
        for key in ["version", "project", "service", "oneoff"] {
            var conflicting = labels
            conflicting[native + key] = "conflict"
            #expect(throws: DevContainerError.self) {
                try RuntimeLabels.importDockerComposeServiceLabels(conflicting)
            }
        }
    }

    @Test
    func `runtime selection rejects Docker runtime socket paths`() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("missing.toml")

        for socket in [
            "/var/run/docker.sock",
            "/Users/example/.docker/run/docker.raw.sock"
        ] {
            #expect(throws: DevContainerError.self) {
                try DevContainerRuntimeSelectionResolver.resolve(
                    environment: ["DEVCONTAINER_SOCKET": socket],
                    configuration: path.path
                )
            }
        }

        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: false
        )
        let dockerSocket = directory.appendingPathComponent("docker.sock")
        let projectSocket = directory.appendingPathComponent("engine.sock")
        try Data().write(to: dockerSocket)
        try FileManager.default.createSymbolicLink(
            at: projectSocket,
            withDestinationURL: dockerSocket
        )
        #expect(throws: DevContainerError.self) {
            try DevContainerRuntimeSelectionResolver.resolve(
                environment: ["DEVCONTAINER_SOCKET": projectSocket.path],
                configuration: path.path
            )
        }
    }

    @Test
    func `runtime selection rejects non Apple executable paths`() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let configuration = directory.appendingPathComponent("missing.toml")

        for executable in [
            "docker", "docker-compose", "docker-buildx", "colima", "podman", "nerdctl"
        ] {
            #expect(throws: DevContainerError.self) {
                try DevContainerRuntimeSelectionResolver.resolve(
                    environment: [:],
                    configuration: configuration.path,
                    containerExecutable: "/usr/local/bin/\(executable)"
                )
            }
        }

        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: false
        )
        let target = directory.appendingPathComponent("docker")
        let alias = directory.appendingPathComponent("container")
        try Data().write(to: target)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: target)
        #expect(throws: DevContainerError.self) {
            try DevContainerRuntimeSelectionResolver.resolve(
                environment: [:],
                configuration: configuration.path,
                containerExecutable: alias.path
            )
        }

        #expect(throws: DevContainerError.self) {
            try DevContainerRuntimeSelectionResolver.resolve(
                environment: [:],
                configuration: configuration.path,
                containerExecutable: "/opt/homebrew/bin/podman"
            )
        }
    }

    @Test
    func `labels project and translate without overwriting conflicts`() throws {
        let native = "com.apple.container.compose.project"
        let docker = "com.docker.compose.project"
        let projected = try RuntimeLabels.projectComposeLabels([native: "demo"])
        #expect(projected[docker] == "demo")
        #expect(
            try RuntimeLabels.translateDockerFilters([docker: "demo"])
                == [native: "demo"]
        )
        #expect(throws: DevContainerError.self) {
            try RuntimeLabels.projectComposeLabels([native: "one", docker: "two"])
        }
        #expect(throws: DevContainerError.self) {
            try RuntimeLabels.translateDockerFilters([native: "one", docker: "two"])
        }
        let labels = RuntimeLabels.projectLabels(
            project: ProjectKey(rawValue: "501:demo"),
            provider: .stock,
            generation: 2,
            operation: OperationID(rawValue: "operation"),
            configurationHash: "hash"
        )
        #expect(labels[RuntimeLabels.generation] == "2")
    }

    @Test
    func `registry requires explicit provider registration`() async throws {
        let registry = RuntimeRegistry()
        await #expect(throws: DevContainerError.self) {
            try await registry.runtime(for: .stock)
        }
        let runtime = InMemoryRuntime()
        await registry.register(runtime, for: .stock)
        _ = try await registry.runtime(for: .stock)
        await registry.unregister(provider: .stock)
        await #expect(throws: DevContainerError.self) {
            try await registry.runtime(for: .stock)
        }
    }

    @Test
    func `coordinator commits success and records failure`() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try SQLiteStateStore(path: directory.appendingPathComponent("state.sqlite"))
        let coordinator = ProjectCoordinator(store: store)
        let key = ProjectKey(rawValue: "501:coordinator")
        let result = try await coordinator.withMutation(
            request: ProjectMutation(
                project: key,
                provider: .stock,
                configurationHash: "configuration",
                requestKind: "create",
                requestHash: "request"
            )
        ) { context in
            #expect(context.project == key)
            #expect(context.generation == 1)
            return "done"
        }
        #expect(result == "done")
        #expect(try await coordinator.recoveryOperations().isEmpty)
        #expect(try await coordinator.provider(for: key) == .stock)

        await #expect(throws: DevContainerError.self) {
            try await coordinator.withMutation(
                request: ProjectMutation(
                    project: key,
                    provider: .stock,
                    configurationHash: "configuration",
                    requestKind: "start",
                    requestHash: "second"
                )
            ) { _ in
                throw DevContainerError(.conflict, message: "injected failure")
            } as String
        }
        let record = try await store.project(key: key)
        #expect(record?.reconciliationState == .failed)
        try await coordinator.drainAndReset(project: key)
        #expect(try await coordinator.provider(for: key) == nil)
    }

    @Test
    func `coordinator releases an empty configured project`() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try SQLiteStateStore(path: directory.appendingPathComponent("state.sqlite"))
        let coordinator = ProjectCoordinator(store: store)
        let key = ProjectKey(rawValue: "501:devcontainer:fixture")

        _ = try await coordinator.withMutation(
            request: ProjectMutation(
                project: key,
                provider: .stock,
                configurationHash: "configuration",
                requestKind: "remove",
                requestHash: "configured",
                releaseProjectWhenEmpty: true
            )
        ) { _ in
            "removed"
        }

        #expect(try await coordinator.provider(for: key) == nil)
    }

    @Test
    func `coordinator serializes one project while unrelated projects remain concurrent`() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try SQLiteStateStore(path: directory.appendingPathComponent("state.sqlite"))
        let coordinator = ProjectCoordinator(store: store)
        let probe = MutationConcurrencyProbe()

        try await withThrowingTaskGroup(of: Void.self) { group in
            for (project, suffix) in [
                ("501:shared", "one"),
                ("501:shared", "two"),
                ("501:unrelated", "three")
            ] {
                group.addTask {
                    _ = try await coordinator.withMutation(
                        request: ProjectMutation(
                            project: ProjectKey(rawValue: project),
                            provider: .stock,
                            configurationHash: suffix,
                            requestKind: "test",
                            requestHash: suffix
                        )
                    ) { _ in
                        await probe.enter(project: project)
                        try await Task.sleep(for: .milliseconds(100))
                        await probe.leave(project: project)
                    }
                }
            }
            try await group.waitForAll()
        }

        #expect(await probe.maximum(for: "501:shared") == 1)
        #expect(await probe.globalMaximum >= 2)
    }

    @Test
    func `unfinished operations become explicit manual recovery failures`() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try SQLiteStateStore(path: directory.appendingPathComponent("state.sqlite"))
        let coordinator = ProjectCoordinator(store: store)
        let project = ProjectKey(rawValue: "501:recovery")
        _ = try await store.claimProject(
            key: project,
            provider: .stock,
            composeProject: nil,
            projectDirectory: nil,
            configurationHash: "configuration"
        )
        try await store.setProjectState(
            key: project,
            desiredState: .running,
            reconciliationState: .applying,
            generation: 1
        )
        let now = Date()
        let operation = OperationRecord(
            id: OperationID(rawValue: "unfinished"),
            project: project,
            requestKind: "create",
            requestHash: "hash",
            createdAt: now,
            updatedAt: now
        )
        try await store.beginOperation(operation)

        #expect(try await coordinator.failUnfinishedOperationsForManualRecovery() == [operation])
        #expect(try await coordinator.recoveryOperations().isEmpty)
        #expect(try await store.project(key: project)?.reconciliationState == .failed)
    }

    private func temporaryDirectory() -> URL {
        TestStorage.temporaryDirectory
            .appendingPathComponent("devcontainer-core-\(UUID().uuidString)", isDirectory: true)
    }
}

private actor MutationConcurrencyProbe {
    private var activeByProject: [String: Int] = [:]
    private var maximumByProject: [String: Int] = [:]
    private var active = 0
    private(set) var globalMaximum = 0

    func enter(project: String) {
        active += 1
        activeByProject[project, default: 0] += 1
        globalMaximum = max(globalMaximum, active)
        maximumByProject[project] = max(
            maximumByProject[project, default: 0],
            activeByProject[project, default: 0]
        )
    }

    func leave(project: String) {
        active -= 1
        activeByProject[project, default: 0] -= 1
    }

    func maximum(for project: String) -> Int {
        maximumByProject[project, default: 0]
    }
}
