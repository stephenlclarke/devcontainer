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

import CryptoKit
import Darwin
import DevContainerComposeProvider
import DevContainerCore
import DevContainerModel
import DevContainerProcess
import DevContainerState
import Foundation

@main
enum DevContainerComposeCommand {
    private static let networkAliasCapability =
        "io.github.stephenlclarke.container.compose.network-aliases.v1"

    private struct ChildCommandFailure: Error {
        let status: Int32
    }

    static func main() async {
        do {
            let exitCode = try await run(arguments: Array(CommandLine.arguments.dropFirst()))
            exit(exitCode)
        } catch {
            FileHandle.standardError.write(Data("devcontainer-compose: \(error)\n".utf8))
            exit(1)
        }
    }

    static func run(arguments: [String]) async throws -> Int32 {
        try await run(
            arguments: arguments,
            environment: ProcessInfo.processInfo.environment
        )
    }

    // Provider setup and coordinator ownership intentionally share one
    // top-level lifecycle.
    // swiftlint:disable:next function_body_length
    static func run(
        arguments: [String],
        environment: [String: String],
        mutationTimeout: TimeInterval = 30 * 60
    ) async throws -> Int32 {
        var paths = Paths(environment: environment)
        try DevContainerExecutablePolicy.requireNativeCompose(
            paths.containerCompose.path,
            name: "Compose provider"
        )
        try DevContainerExecutablePolicy.requireDockerless(
            paths.dockerCompatibility.path,
            name: "compatibility adapter"
        )
        let selection = try DevContainerRuntimeSelectionResolver.resolve(
            environment: environment,
            configuration: paths.configuration.path
        )
        if !paths.containerComposeIsBundled {
            let composeProvider = try ExecutableComposeProvider(
                executable: paths.containerCompose,
                environment: environment
            )
            _ = try await composeProvider.descriptor(
                context: RuntimeRequestContext(deadline: Date().addingTimeInterval(30))
            )
        }
        paths.socket = selection.socket
        paths.state = URL(fileURLWithPath: selection.stateDatabase)
        let provider = selection.composeProvider
        let envelope = try ComposeCommandEnvelope(arguments: arguments)
        let execution = ComposeExecutionEnvironment(
            paths: paths,
            environment: environment,
            socket: selection.socket,
            backend: selection.backend,
            containerExecutable: selection.containerExecutable,
            compatibilityExecutable: paths.dockerCompatibility.path
        )
        let child = childCommand(arguments: arguments, execution: execution)
        let mutationContext = RuntimeRequestContext(
            deadline: Date().addingTimeInterval(mutationTimeout)
        )
        // Reject a missing selected frontend before recording project ownership.
        // Never fall back to a different orchestration tool or runtime.
        try requireExecutable(child.executable)
        if let version = try await nativeShortVersion(
            provider: provider, executable: child.executable,
            arguments: child.arguments, environment: child.environment
        ) {
            FileHandle.standardOutput.write(version.standardOutput)
            FileHandle.standardError.write(version.standardError)
            return version.exitCode
        }
        let claim = try await claimIfNeeded(
            envelope: envelope,
            execution: execution,
            context: mutationContext
        )

        let result: Int32
        if let claim {
            let encodedArguments = Data(arguments.joined(separator: "\u{0}").utf8)
            let requestHash = digest(encodedArguments)
            do {
                result = try await claim.coordinator.withMutation(
                    request: ProjectMutation(
                        project: claim.key,
                        provider: claim.provider,
                        composeProject: claim.projectName,
                        projectDirectory: claim.projectDirectory,
                        configurationHash: requestHash,
                        requestKind: "compose \(envelope.command ?? "unknown")",
                        requestHash: requestHash,
                        resourceKey: "compose-project:\(claim.projectName)"
                    ),
                    context: mutationContext
                ) { context in
                    try await executeMutationChild(child, context: context)
                }
            } catch let failure as ChildCommandFailure {
                result = failure.status
            }
        } else {
            result = try await execute(
                executable: child.executable,
                arguments: child.arguments,
                environment: child.environment
            )
        }
        if result == 0, envelope.removesProject, let claim {
            try await reconcileProjectRemoval(
                envelope: envelope,
                provider: provider,
                claim: claim,
                execution: execution,
                context: mutationContext
            )
        }
        return result
    }

    private static func executeMutationChild(
        _ child: ComposeChildCommand,
        context: RuntimeRequestContext
    ) async throws -> Int32 {
        try await RuntimeRequestScope.$context.withValue(context) {
            try await RuntimeRequestScope.withDeadline {
                try context.checkActive()
                let status = try await execute(
                    executable: child.executable,
                    arguments: child.arguments,
                    environment: child.environment
                )
                guard status == 0 else {
                    throw ChildCommandFailure(status: status)
                }
                return status
            }
        }
    }

    private static func reconcileProjectRemoval(
        envelope: ComposeCommandEnvelope,
        provider _: ComposeProviderKind,
        claim: ComposeProjectClaim,
        execution: ComposeExecutionEnvironment,
        context: RuntimeRequestContext
    ) async throws {
        guard let liveVolumes = try await liveContainerComposeVolumes(
            envelope: envelope,
            execution: execution,
            context: context
        ) else {
            return
        }
        let resources = try await claim.store.resources(project: claim.key)
        for resource in resources where !Self.isLiveVolume(resource, names: liveVolumes) {
            try await claim.store.removeResource(runtimeID: resource.runtimeID)
        }
        guard liveVolumes.isEmpty else {
            return
        }
        try await releaseProjectIfEmpty(claim)
    }

    private static func liveContainerComposeVolumes(
        envelope: ComposeCommandEnvelope,
        execution: ComposeExecutionEnvironment,
        context: RuntimeRequestContext
    ) async throws -> Set<String>? {
        let child = childCommand(
            arguments: envelope.projectArguments + ["volumes", "--quiet"],
            execution: execution
        )
        let result: CapturedProcessResult
        do {
            result = try await RuntimeRequestScope.$context.withValue(context) {
                try await RuntimeRequestScope.withDeadline {
                    try context.checkActive()
                    return try await executeCaptured(
                        executable: child.executable,
                        arguments: child.arguments,
                        environment: child.environment
                    )
                }
            }
        } catch {
            try Task.checkCancellation()
            return nil
        }
        try Task.checkCancellation()
        guard result.exitCode == 0, let output = String(bytes: result.standardOutput, encoding: .utf8) else {
            return nil
        }
        return Set(
            output.split(whereSeparator: \.isNewline)
                .map(String.init)
        )
    }

    private static func isLiveVolume(
        _ resource: ResourceRecord,
        names: Set<String>
    ) -> Bool {
        resource.runtimeKind == "volume"
            && (
                names.contains(resource.runtimeID.rawValue)
                    || names.contains(resource.logicalName)
            )
    }

    private static func releaseProjectIfEmpty(
        _ claim: ComposeProjectClaim
    ) async throws {
        guard try await claim.store.resources(project: claim.key).isEmpty else {
            return
        }
        do {
            try await claim.store.releaseProject(key: claim.key)
        } catch let error as DevContainerError where error.code == .conflict {
            // A concurrent Engine API mutation won the cross-process race and
            // attached a resource after the empty read. Its claim must survive.
        }
    }

    private static func claimIfNeeded(
        envelope: ComposeCommandEnvelope,
        execution: ComposeExecutionEnvironment,
        context: RuntimeRequestContext
    ) async throws -> ComposeProjectClaim? {
        guard envelope.mutating else {
            return nil
        }
        let projectName = try await RuntimeRequestScope.$context.withValue(context) {
            try await RuntimeRequestScope.withDeadline {
                try await resolvedProjectName(
                    envelope: envelope,
                    execution: execution
                )
            }
        }
        let projectKey = ProjectKey(rawValue: "\(getuid()):\(projectName)")
        let store = try SQLiteStateStore(path: execution.paths.state)
        return ComposeProjectClaim(
            key: projectKey,
            store: store,
            coordinator: ProjectCoordinator(store: store),
            provider: execution.backend,
            projectName: projectName,
            projectDirectory: envelope.projectDirectory
                ?? FileManager.default.currentDirectoryPath
        )
    }

    private static func resolvedProjectName(
        envelope: ComposeCommandEnvelope,
        execution: ComposeExecutionEnvironment
    ) async throws -> String {
        if let explicit = envelope.projectName ?? execution.environment["COMPOSE_PROJECT_NAME"] {
            return try validatedProjectName(explicit)
        }
        let child = childCommand(
            arguments: envelope.configurationArguments,
            execution: execution
        )
        let result = try await executeCaptured(
            executable: child.executable,
            arguments: child.arguments,
            environment: child.environment
        )
        guard result.exitCode == 0 else {
            throw DevContainerError(
                .invalidRequest,
                message: "cannot resolve Compose project name: \(boundedError(result.standardError))"
            )
        }
        let configuration: ComposeConfiguration
        do {
            configuration = try JSONDecoder().decode(
                ComposeConfiguration.self,
                from: result.standardOutput
            )
        } catch {
            throw DevContainerError(
                .providerProtocolMismatch,
                message: "Compose config returned invalid project JSON: \(error)"
            )
        }
        return try validatedProjectName(configuration.name)
    }

    private static func validatedProjectName(_ value: String) throws -> String {
        let scalars = value.unicodeScalars
        let validFirst = scalars.first.map {
            (97 ... 122).contains($0.value) || (48 ... 57).contains($0.value)
        } ?? false
        let validBody = scalars.allSatisfy {
            (97 ... 122).contains($0.value)
                || (48 ... 57).contains($0.value)
                || $0 == "-"
                || $0 == "_"
        }
        guard validFirst, validBody else {
            throw DevContainerError(
                .invalidRequest,
                message: "invalid Compose project name \(value)"
            )
        }
        return value
    }

    private static func childCommand(
        arguments: [String],
        execution: ComposeExecutionEnvironment
    ) -> ComposeChildCommand {
        var childEnvironment = safeChildEnvironment(execution.environment)
        childEnvironment["CONTAINER_COMPOSE_RUNTIME_PROFILE"] =
            execution.backend == .stock ? "stock" : "enhanced"
        childEnvironment["CONTAINER_COMPOSE_RUNTIME_CAPABILITIES"] =
            execution.backend == .stock ? networkAliasCapability : nil
        childEnvironment["CONTAINER_COMPOSE_CONTAINER"] = execution.containerExecutable
        childEnvironment["CONTAINER_BIN"] = execution.compatibilityExecutable
        childEnvironment["CONTAINER_COMPOSE_ENGINE_SOCKET"] = execution.socket
        childEnvironment["DEVCONTAINER_SOCKET"] = execution.socket
        childEnvironment["DOCKER_HOST"] = "unix://\(execution.socket)"
        var childArguments = arguments
        let executable: URL
        executable = execution.paths.containerCompose
        if childArguments.isEmpty {
            childArguments = ["help"]
        }
        return ComposeChildCommand(
            executable: executable,
            arguments: childArguments,
            environment: childEnvironment
        )
    }

    static func nativeShortVersion(
        provider: ComposeProviderKind,
        executable: URL,
        arguments: [String],
        environment: [String: String]
    ) async throws -> CapturedProcessResult? {
        guard provider == .containerCompose,
              arguments == ["version", "--short"] || arguments == ["version", "-s"]
        else {
            return nil
        }
        var result = try await executeCaptured(
            executable: executable,
            arguments: ["version", "--format", "json"],
            environment: environment
        )
        guard result.exitCode == 0 else { return result }
        let probe: ComposeProviderVersion
        do {
            probe = try JSONDecoder().decode(
                ComposeProviderVersion.self,
                from: result.standardOutput
            )
        } catch {
            throw DevContainerError(
                .providerProtocolMismatch,
                message: "invalid native Compose version JSON: \(error)"
            )
        }
        guard probe.source == "stephenlclarke/container-compose",
              !probe.version.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              probe.version.split(whereSeparator: \.isNewline).count == 1
        else {
            throw DevContainerError(.providerProtocolMismatch, message: "invalid native Compose version JSON")
        }
        // The upstream CLI compares bare numbers with Docker Compose versions.
        // Qualify the native version instead of claiming a Docker release: an
        // unknown vendor version keeps its modern project-name rules enabled.
        result.standardOutput = Data("container-compose \(probe.version)\n".utf8)
        return result
    }

    private static func execute(
        executable: URL,
        arguments: [String],
        environment: [String: String]
    ) async throws -> Int32 {
        try requireExecutable(executable)
        return try await ProcessRunner.inherited(
            executable: executable,
            arguments: arguments,
            environment: environment,
            workingDirectory: URL(
                fileURLWithPath: FileManager.default.currentDirectoryPath,
                isDirectory: true
            )
        )
    }

    private static func executeCaptured(
        executable: URL,
        arguments: [String],
        environment: [String: String]
    ) async throws -> CapturedProcessResult {
        try requireExecutable(executable)
        var context = RuntimeRequestScope.context ?? RuntimeRequestContext()
        let probeDeadline = Date().addingTimeInterval(30)
        context.deadline = min(context.deadline ?? probeDeadline, probeDeadline)
        return try await RuntimeRequestScope.$context.withValue(context) {
            try await RuntimeRequestScope.withDeadline {
                let result = try await ProcessRunner.captured(
                    executable: executable,
                    arguments: arguments,
                    environment: environment,
                    workingDirectory: URL(
                        fileURLWithPath: FileManager.default.currentDirectoryPath,
                        isDirectory: true
                    ),
                    maximumOutputBytes: 1024 * 1024
                )
                guard result.omittedStandardOutputBytes == 0,
                      result.omittedStandardErrorBytes == 0
                else {
                    throw DevContainerError(
                        .providerProtocolMismatch,
                        message: "Compose discovery output exceeded the 1 MiB per-stream limit"
                    )
                }
                return result
            }
        }
    }

    private static func requireExecutable(_ executable: URL) throws {
        guard FileManager.default.isExecutableFile(atPath: executable.path) else {
            throw DevContainerError(
                .runtimeUnavailable,
                message: "required executable is missing at \(executable.path)"
            )
        }
    }

    private static func boundedError(_ data: Data) -> String {
        let message = String(bytes: data.prefix(4096), encoding: .utf8)
            ?? "non-UTF-8 diagnostic output"
        return message.isEmpty ? "no diagnostic output" : message
    }

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data)
            .map { String(format: "%02x", $0) }
            .joined()
    }

    private static func safeChildEnvironment(
        _ environment: [String: String]
    ) -> [String: String] {
        environment.filter { key, _ in
            !key.hasPrefix("DYLD_")
                && !key.hasPrefix("LD_")
                && key != "BASH_ENV"
                && !key.hasPrefix("DOCKER_")
                && key != "ENV"
                && key != "CONTAINER_BIN"
                && !key.hasPrefix("CONTAINER_COMPOSE_")
                && key != "DEVCONTAINER_BACKEND"
                && key != "DEVCONTAINER_COMPOSE_BIN"
                && key != "DEVCONTAINER_COMPOSE_PROVIDER"
                && key != "DEVCONTAINER_CONFIG"
                && key != "DEVCONTAINER_CONTAINER_BIN"
                && key != "DEVCONTAINER_DOCKER_BIN"
                && key != "DEVCONTAINER_SOCKET"
                && key != "DEVCONTAINER_STATE"
        }
    }
}

private struct ComposeProjectClaim {
    let key: ProjectKey
    let store: SQLiteStateStore
    let coordinator: ProjectCoordinator
    let provider: BackendProvider
    let projectName: String
    let projectDirectory: String
}

private struct ComposeConfiguration: Decodable {
    let name: String
}

private struct ComposeProviderVersion: Decodable {
    let version: String
    let source: String
}

private struct ComposeChildCommand: Sendable {
    let executable: URL
    let arguments: [String]
    let environment: [String: String]
}

private struct ComposeExecutionEnvironment {
    let paths: Paths
    let environment: [String: String]
    let socket: String
    let backend: BackendProvider
    let containerExecutable: String
    let compatibilityExecutable: String
}

struct Paths {
    let configuration: URL
    var state: URL
    var socket: String
    let containerCompose: URL
    let containerComposeIsBundled: Bool
    let dockerCompatibility: URL

    init(
        environment: [String: String],
        executablePath: String = Self.currentExecutablePath()
    ) {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let configRoot = environment["XDG_CONFIG_HOME"]
            .map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? home.appendingPathComponent(".config", isDirectory: true)
        configuration = environment["DEVCONTAINER_CONFIG"]
            .map(URL.init(fileURLWithPath:))
            ?? configRoot
            .appendingPathComponent("devcontainer", isDirectory: true)
            .appendingPathComponent("config.toml")

        let support = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first ?? home
        state = environment["DEVCONTAINER_STATE"]
            .map(URL.init(fileURLWithPath:))
            ?? support
            .appendingPathComponent("devcontainer", isDirectory: true)
            .appendingPathComponent("state.sqlite")
        socket = environment["DEVCONTAINER_SOCKET"]
            ?? FileManager.default.temporaryDirectory
            .appendingPathComponent("devcontainer", isDirectory: true)
            .appendingPathComponent("engine.sock")
            .path
        let bundledCompose = Self.bundledComposePath(executablePath: executablePath)
        let selectedCompose = environment["DEVCONTAINER_COMPOSE_BIN"]
            ?? Self.firstExecutable([
                bundledCompose,
                "/opt/homebrew/bin/container-compose",
                "/usr/local/bin/container-compose"
            ])
        containerCompose = URL(fileURLWithPath: selectedCompose)
        containerComposeIsBundled = selectedCompose == bundledCompose
        dockerCompatibility = URL(
            fileURLWithPath: Self.bundledDockerCompatibilityPath(
                executablePath: executablePath
            )
        )
    }

    static func bundledComposePath(executablePath: String) -> String {
        URL(fileURLWithPath: executablePath)
            .resolvingSymlinksInPath()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("libexec/devcontainer-compose/bin/compose")
            .path
    }

    static func bundledDockerCompatibilityPath(executablePath: String) -> String {
        URL(fileURLWithPath: executablePath)
            .resolvingSymlinksInPath()
            .deletingLastPathComponent()
            .appendingPathComponent("devcontainer-docker")
            .path
    }

    private static func currentExecutablePath() -> String {
        var size: UInt32 = 0
        _NSGetExecutablePath(nil, &size)
        var buffer = [CChar](repeating: 0, count: Int(size))
        guard _NSGetExecutablePath(&buffer, &size) == 0 else {
            return CommandLine.arguments.first ?? "devcontainer-compose"
        }
        return FileManager.default.string(
            withFileSystemRepresentation: buffer,
            length: Int(strlen(buffer))
        )
    }

    private static func firstExecutable(_ candidates: [String]) -> String {
        candidates.first(where: FileManager.default.isExecutableFile(atPath:))
            ?? candidates[0]
    }
}
