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

import DevContainerModel
import Foundation

public protocol RuntimeProcessSession: Sendable {
    var frames: AsyncThrowingStream<RuntimeIOFrame, any Error> { get }

    func write(_ data: Data) async throws
    func closeStandardInput() async throws
    func resize(width: UInt16, height: UInt16) async throws
    func wait() async throws -> Int32
    func cancel() async
}

/// An acknowledged subscription to one container's next native process exit.
/// Registration precedes startup; cancellation releases only this waiter.
/// The authenticated snapshot/result remain usable after automatic removal.
public protocol RuntimeContainerExitWait: Sendable {
    var snapshot: ContainerSnapshot { get }
    func wait() async throws -> Int32
    func cancel() async
}

public protocol RuntimeIdentityProvider: Sendable {
    func descriptor(context: RuntimeRequestContext) async throws -> ProtocolDescriptor
}

public struct RuntimeContainerMetadata: Codable, Equatable, Sendable {
    public var runtimeID: RuntimeID
    public var dockerID: DockerID
    public var imageID: String?
    public var spec: ContainerSpec
    public var createdAt: Date
    public var startedAt: Date?

    public init(
        runtimeID: RuntimeID,
        dockerID: DockerID,
        imageID: String? = nil,
        spec: ContainerSpec,
        createdAt: Date,
        startedAt: Date? = nil
    ) {
        self.runtimeID = runtimeID
        self.dockerID = dockerID
        self.imageID = imageID
        self.spec = spec
        self.createdAt = createdAt
        self.startedAt = startedAt
    }
}

/// Persists Docker-only lifecycle details which the Apple runtime does not
/// expose after the compatibility service restarts.
public protocol RuntimeMetadataStore: Sendable {
    func recordContainerMetadata(_ metadata: RuntimeContainerMetadata) async throws
    func containerMetadata(id: String) async throws -> RuntimeContainerMetadata?
    func listContainerMetadata() async throws -> [RuntimeContainerMetadata]
    func markContainerStarted(id: String, at date: Date) async throws
    func removeContainerMetadata(id: String) async throws
}

/// Write-ahead identity for a native create whose acknowledgement may be lost.
/// This is not successful container metadata and must survive provider restart.
public struct RuntimeContainerCreation: Codable, Equatable, Sendable {
    public let operationID: UUID
    public let runtimeID: String
    public let nativeCreatedAt: Date
    public let imageID: String
    public let spec: ContainerSpec
    public let nativeConfiguration: Data

    public init(
        operationID: UUID = UUID(), runtimeID: String, nativeCreatedAt: Date,
        imageID: String, spec: ContainerSpec, nativeConfiguration: Data
    ) {
        self.operationID = operationID
        self.runtimeID = runtimeID
        self.nativeCreatedAt = nativeCreatedAt
        self.imageID = imageID
        self.spec = spec
        self.nativeConfiguration = nativeConfiguration
    }
}

/// Implementations must durably persist intent before returning and atomically
/// publish metadata with intent removal. In-memory stores are for tests only.
/// Ordinary metadata writes must reject a pending creation in the same storage
/// transaction. Discard is an explicit reconciliation primitive, not permission
/// to clear intent merely because name-based deletion or lookup succeeded.
public protocol RuntimeCreationStore: RuntimeMetadataStore {
    func hasPendingContainerCreations() async throws -> Bool
    func pendingContainerCreations() async throws -> [RuntimeContainerCreation]
    func beginContainerCreation(_ creation: RuntimeContainerCreation) async throws
    func pendingContainerCreation(id: String) async throws -> RuntimeContainerCreation?
    func finishContainerCreation(_ metadata: RuntimeContainerMetadata, operationID: UUID) async throws
    func discardContainerCreation(id: String, operationID: UUID) async throws
}

public extension RuntimeCreationStore {
    func hasPendingContainerCreations() async throws -> Bool {
        throw DevContainerError(.unsupportedCapability, message: "Creation quiescence is unavailable")
    }

    func pendingContainerCreations() async throws -> [RuntimeContainerCreation] {
        throw DevContainerError(.unsupportedCapability, message: "Creation reconciliation is unavailable")
    }
}

/// Receiver-side check used only after the gateway has frozen new mutations.
public protocol RuntimeRecoveryProbe: Sendable {
    func requireRecoveryQuiescence(context: RuntimeRequestContext) async throws
}

/// Read-only check for write-ahead native create intents owned by one request.
public protocol RuntimeContainerCreationProbe: Sendable {
    func requireNoPendingContainerCreation(context: RuntimeRequestContext) async throws
}

public enum RuntimeOperationLabel {
    public static let key = "io.github.stephenlclarke.devcontainer.operation"
}

public protocol ImageRuntime: Sendable {
    func listImages(context: RuntimeRequestContext) async throws -> [ImageSnapshot]
    func inspectImage(reference: String, context: RuntimeRequestContext) async throws -> ImageSnapshot
    func inspectImage(
        reference: String,
        platform: String?,
        context: RuntimeRequestContext
    ) async throws -> ImageSnapshot
    func pullImage(reference: String, context: RuntimeRequestContext) async throws
        -> AsyncThrowingStream<Data, any Error>
    func loadImage(
        archive: Data,
        context: RuntimeRequestContext
    ) async throws -> AsyncThrowingStream<Data, any Error>
    func buildImage(
        request: ImageBuildRequest,
        context: RuntimeRequestContext
    ) async throws -> AsyncThrowingStream<Data, any Error>
    func tagImage(source: String, target: String, context: RuntimeRequestContext) async throws
    func removeImage(reference: String, force: Bool, context: RuntimeRequestContext) async throws
}

public extension ImageRuntime {
    func inspectImage(
        reference: String,
        platform: String?,
        context: RuntimeRequestContext
    ) async throws -> ImageSnapshot {
        let image = try await inspectImage(reference: reference, context: context)
        guard let platform, !platform.isEmpty else {
            return image
        }
        let components = platform.split(
            separator: "/",
            maxSplits: 2,
            omittingEmptySubsequences: false
        )
        guard (2 ... 3).contains(components.count),
              !components[0].isEmpty,
              !components[1].isEmpty
        else {
            throw DevContainerError(.invalidRequest, message: "invalid platform \(platform)")
        }
        let operatingSystem = String(components[0])
        let architecture = String(components[1])
        let variantMatches = components.count < 3
            || (!components[2].isEmpty && image.variant == String(components[2]))
        guard image.operatingSystem == operatingSystem,
              image.architecture == architecture,
              variantMatches
        else {
            throw DevContainerError(
                .notFound,
                message: "image \(reference) has no \(platform) variant"
            )
        }
        return image
    }
}

public protocol ContainerRuntime: Sendable {
    var supportsContainerExitWaitRegistration: Bool { get async }
    func listContainers(
        all: Bool,
        labels: [String: String],
        context: RuntimeRequestContext
    ) async throws -> [ContainerSnapshot]
    func inspectContainer(id: String, context: RuntimeRequestContext) async throws
        -> ContainerSnapshot
    func createContainer(spec: ContainerSpec, context: RuntimeRequestContext) async throws
        -> ContainerSnapshot
    func startContainer(id: String, context: RuntimeRequestContext) async throws
    func stopContainer(id: String, timeout: Duration?, context: RuntimeRequestContext) async throws
    func restartContainer(id: String, timeout: Duration?, context: RuntimeRequestContext) async throws
    func killContainer(id: String, signal: String, context: RuntimeRequestContext) async throws
    func renameContainer(id: String, name: String, context: RuntimeRequestContext) async throws
    func removeContainer(id: String, force: Bool, context: RuntimeRequestContext) async throws
    func waitContainer(id: String, context: RuntimeRequestContext) async throws -> Int32
    func prepareContainerExitWait(id: String, context: RuntimeRequestContext) async throws
        -> any RuntimeContainerExitWait
    func containerLogs(
        id: String,
        follow: Bool,
        standardOutput: Bool,
        standardError: Bool,
        context: RuntimeRequestContext
    ) async throws -> AsyncThrowingStream<RuntimeIOFrame, any Error>
    func attachContainer(
        id: String,
        terminal: Bool,
        context: RuntimeRequestContext
    ) async throws -> any RuntimeProcessSession
    func startAttachedContainer(
        id: String,
        terminal: Bool,
        context: RuntimeRequestContext
    ) async throws -> any RuntimeProcessSession
    func resizeContainer(id: String, width: UInt16, height: UInt16, context: RuntimeRequestContext) async throws
    func prepareContainerAttachment(
        id: String, terminal: Bool, history: Bool, live: Bool, context: RuntimeRequestContext
    ) async throws -> RuntimeContainerAttachment
    /// Finite, bounded-acquisition history retaining the original stream tags.
    /// A provider must not relabel a merged native log to satisfy this contract.
    func containerAttachmentHistory(
        id: String, standardOutput: Bool, standardError: Bool, context: RuntimeRequestContext
    ) async throws -> AsyncThrowingStream<RuntimeIOFrame, any Error>
}

public extension ContainerRuntime {
    func startAttachedContainer(
        id: String,
        terminal _: Bool,
        context _: RuntimeRequestContext
    ) async throws -> any RuntimeProcessSession {
        throw DevContainerError(
            .unsupportedCapability,
            message: "runtime does not support attached container start for \(id)"
        )
    }

    func prepareContainerAttachment(
        id: String, terminal: Bool, history: Bool, live: Bool, context: RuntimeRequestContext
    ) async throws -> RuntimeContainerAttachment {
        guard !history || !live else {
            throw DevContainerError(.unsupportedCapability, message: "Atomic history/live attachment is unavailable")
        }
        let saved = history ? try await containerAttachmentHistory(
            id: id, standardOutput: true, standardError: true, context: context
        ) : nil
        let session = live ? try await attachContainer(id: id, terminal: terminal, context: context) : nil
        return RuntimeContainerAttachment(history: saved, session: session)
    }

    var supportsContainerExitWaitRegistration: Bool {
        get async { false }
    }

    func prepareContainerExitWait(id _: String, context _: RuntimeRequestContext) async throws
        -> any RuntimeContainerExitWait
    {
        throw DevContainerError(
            .unsupportedCapability, message: "Acknowledged container exit registration is unavailable"
        )
    }

    func containerAttachmentHistory(
        id _: String, standardOutput _: Bool, standardError _: Bool, context _: RuntimeRequestContext
    ) async throws -> AsyncThrowingStream<RuntimeIOFrame, any Error> {
        throw DevContainerError(
            .unsupportedCapability, message: "Source-aware container attachment history is unavailable"
        )
    }

    func resizeContainer(
        id _: String,
        width _: UInt16,
        height _: UInt16,
        context _: RuntimeRequestContext
    ) async throws {
        throw DevContainerError(.unsupportedCapability, message: "Container terminal resize is unavailable")
    }

    /// Compatibility fallback for providers that have not yet adopted an
    /// authority-owned restart transaction.
    func restartContainer(
        id: String,
        timeout: Duration?,
        context: RuntimeRequestContext
    ) async throws {
        try await stopContainer(id: id, timeout: timeout, context: context)
        try await startContainer(id: id, context: context)
    }
}

public protocol ProcessRuntime: Sendable {
    func createExec(
        containerID: String,
        spec: ExecSpec,
        context: RuntimeRequestContext
    ) async throws -> ExecSnapshot
    func startExec(
        id: ExecID,
        context: RuntimeRequestContext
    ) async throws -> any RuntimeProcessSession
    func inspectExec(id: ExecID, context: RuntimeRequestContext) async throws -> ExecSnapshot
}

public protocol ArchiveRuntime: Sendable {
    func statContainerPath(
        id: String,
        path: String,
        context: RuntimeRequestContext
    ) async throws -> ArchivePathStat
    func copyArchiveFromContainer(
        id: String,
        path: String,
        context: RuntimeRequestContext
    ) async throws -> RuntimeArchive
    func copyArchiveToContainer(
        id: String,
        path: String,
        archive: Data,
        context: RuntimeRequestContext
    ) async throws
}

public protocol NetworkRuntime: Sendable {
    func listNetworks(context: RuntimeRequestContext) async throws -> [NetworkSnapshot]
    func inspectNetwork(id: String, context: RuntimeRequestContext) async throws -> NetworkSnapshot
    func createNetwork(spec: NetworkSpec, context: RuntimeRequestContext) async throws
        -> NetworkSnapshot
    func connectNetwork(
        id: String,
        containerID: String,
        aliases: [String],
        context: RuntimeRequestContext
    ) async throws
    func disconnectNetwork(
        id: String,
        containerID: String,
        force: Bool,
        context: RuntimeRequestContext
    ) async throws
    func removeNetwork(id: String, context: RuntimeRequestContext) async throws
}

public protocol VolumeRuntime: Sendable {
    func listVolumes(context: RuntimeRequestContext) async throws -> [VolumeSnapshot]
    func inspectVolume(name: String, context: RuntimeRequestContext) async throws -> VolumeSnapshot
    func createVolume(spec: VolumeSpec, context: RuntimeRequestContext) async throws -> VolumeSnapshot
    func removeVolume(name: String, force: Bool, context: RuntimeRequestContext) async throws
}

public protocol EventRuntime: Sendable {
    func events(
        since: Date?,
        until: Date?,
        labels: [String: String],
        context: RuntimeRequestContext
    ) async throws -> AsyncThrowingStream<RuntimeEvent, any Error>
}

public protocol DevContainerRuntime:
    ArchiveRuntime,
    ContainerRuntime,
    EventRuntime,
    ImageRuntime,
    NetworkRuntime,
    ProcessRuntime,
    RuntimeIdentityProvider,
    VolumeRuntime
{}
