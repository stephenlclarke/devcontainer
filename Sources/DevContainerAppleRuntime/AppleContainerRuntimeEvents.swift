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

import ContainerAPIClient
import Darwin
import DevContainerModel
import DevContainerRuntimeSPI
import Foundation

extension AppleContainerRuntime {
    func createNativeVolumeIfNeeded(
        spec: VolumeSpec
    ) async throws -> VolumeSnapshot {
        guard spec.driver == "local" else {
            throw DevContainerError(
                .unsupportedCapability,
                message: "volume driver \(spec.driver) is not supported"
            )
        }
        if let existing = try await nativeBuildKitVolumes().first(where: {
            $0.name == spec.name
        }) {
            return existing
        }
        var arguments = ["volume", "create"]
        for (key, value) in spec.labels.sorted(by: { $0.key < $1.key }) {
            arguments += ["--label", "\(key)=\(value)"]
        }
        arguments.append(spec.name)
        try await requireSuccess(
            command(arguments),
            operation: "volume create"
        )
        guard let created = try await nativeBuildKitVolumes().first(where: {
            $0.name == spec.name
        }) else {
            throw DevContainerError(
                .runtimeUnavailable,
                message: "created volume \(spec.name) was not returned by Apple container"
            )
        }
        return created
    }

    func nativeBuildKitVolumes() async throws -> [VolumeSnapshot] {
        let result = try await command(["volume", "list", "--format", "json"])
        try requireSuccess(result, operation: "volume list")
        return try parseJSONObjectArray(result.standardOutput).compactMap { value in
            guard
                let configuration = value["configuration"] as? [String: Any],
                let name = configuration["name"] as? String,
                Self.requiresNativeVolume(name: name)
            else {
                return nil
            }
            let labels = configuration["labels"] as? [String: String] ?? [:]
            let driver = configuration["driver"] as? String ?? "local"
            let source = configuration["source"] as? String ?? ""
            let createdAt = Self.date(configuration["creationDate"]) ?? Date(timeIntervalSince1970: 0)
            return VolumeSnapshot(
                name: name,
                spec: VolumeSpec(name: name, labels: labels, driver: driver),
                mountpoint: source,
                createdAt: createdAt
            )
        }
    }

    public func events(
        since: Date?,
        until: Date?,
        labels: [String: String],
        context: RuntimeRequestContext
    ) async throws -> AsyncThrowingStream<RuntimeEvent, any Error> {
        let poller = eventPoller()
        let stream = AsyncThrowingStream<RuntimeEvent, any Error>.makeStream()
        let identifier = try await poller.subscribe(
            continuation: stream.continuation,
            since: since,
            until: until,
            labels: labels,
            context: context
        )
        stream.continuation.onTermination = { _ in
            Task {
                await poller.unsubscribe(identifier)
            }
        }
        return stream.stream
    }

    private func eventPoller() -> AppleEventPoller {
        if let eventPollerState {
            return eventPollerState
        }
        let poller = AppleEventPoller { [weak self] context in
            guard let self else {
                throw CancellationError()
            }
            return try await containerMap(context: context)
        }
        eventPollerState = poller
        return poller
    }

    func signalEventPollers() async {
        await eventPollerState?.notifyChanged()
    }

    static func lifecycleEvents(
        previous: [String: ContainerSnapshot],
        current: [String: ContainerSnapshot],
        timestamp: Date,
        since: Date?,
        sequence: inout Int64
    ) -> [RuntimeEvent] {
        guard since.map({ timestamp >= $0 }) ?? true else {
            return []
        }
        var events: [RuntimeEvent] = []
        events.reserveCapacity(current.count + previous.count)
        let sortedCurrent = current.sorted(by: { $0.key < $1.key })
        Self.appendCreatedEvents(
            sortedCurrent,
            previous: previous,
            timestamp: timestamp,
            sequence: &sequence,
            events: &events
        )
        Self.appendTransitionEvents(
            sortedCurrent,
            previous: previous,
            timestamp: timestamp,
            sequence: &sequence,
            events: &events
        )
        Self.appendDestroyedEvents(
            previous.sorted(by: { $0.key < $1.key }),
            current: current,
            timestamp: timestamp,
            sequence: &sequence,
            events: &events
        )
        return events
    }

    private static func appendCreatedEvents(
        _ current: [(key: String, value: ContainerSnapshot)],
        previous: [String: ContainerSnapshot],
        timestamp: Date,
        sequence: inout Int64,
        events: inout [RuntimeEvent]
    ) {
        for (identifier, snapshot) in current where previous[identifier] == nil {
            sequence += 1
            events.append(
                event(
                    sequence: sequence,
                    timestamp: timestamp,
                    snapshot: snapshot,
                    action: .create
                )
            )
            if snapshot.state == .running {
                sequence += 1
                events.append(
                    event(
                        sequence: sequence,
                        timestamp: timestamp,
                        snapshot: snapshot,
                        action: .start
                    )
                )
            }
        }
    }

    private static func appendTransitionEvents(
        _ current: [(key: String, value: ContainerSnapshot)],
        previous: [String: ContainerSnapshot],
        timestamp: Date,
        sequence: inout Int64,
        events: inout [RuntimeEvent]
    ) {
        for (identifier, snapshot) in current {
            if previous[identifier] == nil {
                continue
            }
            guard
                let previousSnapshot = previous[identifier],
                previousSnapshot.state != snapshot.state,
                let action = eventAction(for: snapshot.state)
            else {
                continue
            }
            sequence += 1
            events.append(
                event(
                    sequence: sequence,
                    timestamp: timestamp,
                    snapshot: snapshot,
                    action: action
                )
            )
        }
    }

    private static func appendDestroyedEvents(
        _ previous: [(key: String, value: ContainerSnapshot)],
        current: [String: ContainerSnapshot],
        timestamp: Date,
        sequence: inout Int64,
        events: inout [RuntimeEvent]
    ) {
        for (identifier, snapshot) in previous where current[identifier] == nil {
            sequence += 1
            events.append(
                event(
                    sequence: sequence,
                    timestamp: timestamp,
                    snapshot: snapshot,
                    action: .destroy
                )
            )
        }
    }

    static func eventAction(
        for state: RuntimeContainerState
    ) -> RuntimeEventAction? {
        switch state {
        case .running:
            .start
        case .stopped:
            .stop
        default:
            nil
        }
    }

    func containerMap(
        context: RuntimeRequestContext
    ) async throws -> [String: ContainerSnapshot] {
        let snapshots = try await listContainers(
            all: true,
            labels: [:],
            context: context
        )
        var containers: [String: ContainerSnapshot] = [:]
        containers.reserveCapacity(snapshots.count)
        for snapshot in snapshots {
            containers[snapshot.runtimeID.rawValue] = snapshot
        }
        return containers
    }

    static func event(
        sequence: Int64,
        timestamp: Date,
        snapshot: ContainerSnapshot,
        action: RuntimeEventAction
    ) -> RuntimeEvent {
        var attributes = snapshot.spec.labels
        attributes["name"] = snapshot.spec.name
        attributes["image"] = snapshot.spec.image
        return RuntimeEvent(
            sequence: sequence,
            timestamp: timestamp,
            resourceID: snapshot.dockerID.rawValue,
            action: action,
            attributes: attributes
        )
    }

    func synchronizeNetworkHosts(
        context: RuntimeRequestContext,
        targetID: RuntimeID? = nil
    ) async throws {
        _ = try await synchronizeNetworkHostsAndInventory(context: context, targetID: targetID)
    }

    func synchronizeNetworkHostsAndInventory(
        context: RuntimeRequestContext,
        targetID: RuntimeID? = nil,
        beforeTransfers: (@Sendable ([ContainerSnapshot]) async throws -> Void)? = nil
    ) async throws -> [ContainerSnapshot] {
        let previous = networkHostsOperation?.task
        let identifier = UUID()
        let task = Task {
            // Actor isolation alone does not serialize file transfers across
            // awaits. A failed predecessor must not poison later recovery.
            _ = try? await previous?.value
            try context.checkActive()
            return try await self.performNetworkHostsSynchronization(
                context: context,
                targetID: targetID,
                beforeTransfers: beforeTransfers
            )
        }
        networkHostsOperation = (identifier, task)
        defer {
            if networkHostsOperation?.id == identifier {
                networkHostsOperation = nil
            }
        }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private func performNetworkHostsSynchronization(
        context: RuntimeRequestContext,
        targetID: RuntimeID?,
        beforeTransfers: (@Sendable ([ContainerSnapshot]) async throws -> Void)?
    ) async throws -> [ContainerSnapshot] {
        // Read after acquiring the transfer queue: caller snapshots may have
        // become stale while another reconciliation was uploading files.
        let inventory = try await listContainers(all: true, labels: [:], context: context)
        // Start forwarding before copies can suspend: an intervening process
        // exit must close existing listeners, never precede a stale late open.
        try await beforeTransfers?(inventory)
        let observed = Dictionary(
            uniqueKeysWithValues: inventory.map {
                ($0.runtimeID.rawValue, $0.createdAt)
            }
        )
        managedHostsState = managedHostsState.filter { id, state in
            observed[id] == state.createdAt
        }
        let running = inventory.filter {
            $0.state == .running
                && $0.spec.networks.contains {
                    Self.isUserDefinedNetwork($0.name)
                }
        }
        guard !running.isEmpty else {
            return inventory
        }

        for target in running {
            if let targetID, target.runtimeID != targetID {
                continue
            }
            try await synchronizeNetworkHosts(
                target: target,
                containers: running,
                context: context
            )
        }
        return inventory
    }

    // Direct and CLI fallback copies intentionally retain identical
    // state-race handling.
    // swiftlint:disable:next cyclomatic_complexity function_body_length
    func synchronizeNetworkHosts(
        target: ContainerSnapshot,
        containers: [ContainerSnapshot],
        context: RuntimeRequestContext
    ) async throws {
        let hosts = Self.managedHosts(target: target, containers: containers)
        let targetID = target.runtimeID.rawValue
        let nextState = AppleManagedHostsState(
            createdAt: target.createdAt,
            startedAt: target.startedAt,
            managedHosts: hosts
        )
        guard
            managedHostsState[targetID] != nextState,
            try await networkHostsTargetIsCurrent(target, context: context)
        else {
            return
        }
        if try await updateMountedNetworkHosts(target: target, hosts: hosts, context: context) {
            if try await networkHostsTargetIsCurrent(target, context: context) {
                managedHostsState[targetID] = nextState
            }
            return
        }
        #if !DEVCONTAINER_ENHANCED_RUNTIME
            if useDirectProcessAPI, Self.nativeComposeServiceName(labels: target.spec.labels) != nil {
                // Apple generates this mount outside the writable image filesystem.
                // Native Compose launches it without a Devcontainer managed-hosts mount.
                do {
                    try await synchronizeGeneratedHosts(target: target, hosts: hosts, context: context)
                } catch {
                    try context.checkActive()
                    guard try await networkHostsTargetIsCurrent(target, context: context) else { return }
                    throw error
                }
                if try await networkHostsTargetIsCurrent(target, context: context) {
                    managedHostsState[targetID] = nextState
                }
                return
            }
        #endif
        let temporary = try TemporaryDirectory(base: transferRoot)
        defer { temporary.remove() }
        let localHosts = temporary.url.appendingPathComponent("hosts")
        if useDirectContainerAPI {
            do {
                try context.checkActive()
                try await fileClient.copyOut(
                    id: targetID,
                    source: "/etc/hosts",
                    destination: localHosts.path
                )
                try context.checkActive()
            } catch {
                try context.checkActive()
                let observedState = await (try? inspectContainer(
                    id: targetID,
                    context: context
                ).state)
                guard observedState == .running else {
                    return
                }
                throw directAPIError(error, operation: "container hosts download")
            }
        } else {
            let download = try await command([
                "cp",
                "\(targetID):/etc/hosts",
                localHosts.path
            ])
            try context.checkActive()
            let observedState = await (try? inspectContainer(
                id: targetID,
                context: context
            ).state)
            if download.exitCode != 0 {
                if observedState != .running
                    || Self.isTransientContainerCopyFailure(download)
                {
                    return
                }
                try requireSuccess(download, operation: "container hosts download")
            }
        }
        let current = try String(contentsOf: localHosts, encoding: .utf8)
        let updated = Self.replacingManagedHosts(in: current, with: hosts)
        if current != updated {
            guard try await networkHostsTargetIsCurrent(target, context: context) else { return }
            // This private staging copy needs no atomic publication. Keep its
            // downloaded permissions rather than changing transfer metadata.
            try Data(updated.utf8).write(to: localHosts)
            if useDirectContainerAPI {
                do {
                    try context.checkActive()
                    try await requireCompletedCreation(id: targetID)
                    try await fileClient.copyIn(
                        id: targetID,
                        source: localHosts.path,
                        destination: "/etc/hosts"
                    )
                    try context.checkActive()
                } catch {
                    try context.checkActive()
                    let observedState = await (try? inspectContainer(
                        id: targetID,
                        context: context
                    ).state)
                    guard observedState == .running else {
                        return
                    }
                    throw directAPIError(error, operation: "container hosts upload")
                }
            } else {
                try await requireCompletedCreation(id: targetID)
                let upload = try await command([
                    "cp",
                    localHosts.path,
                    "\(targetID):/etc/hosts"
                ])
                try context.checkActive()
                if upload.exitCode != 0 {
                    let observedState = await (try? inspectContainer(
                        id: targetID,
                        context: context
                    ).state)
                    if observedState != .running
                        || Self.isTransientContainerCopyFailure(upload)
                    {
                        return
                    }
                }
                try requireSuccess(upload, operation: "container hosts upload")
            }
        }
        if try await networkHostsTargetIsCurrent(target, context: context) {
            managedHostsState[targetID] = nextState
        }
    }

    #if !DEVCONTAINER_ENHANCED_RUNTIME
        private func synchronizeGeneratedHosts(
            target: ContainerSnapshot,
            hosts: String,
            context: RuntimeRequestContext
        ) async throws {
            let id = target.runtimeID.rawValue
            let data = try await runGeneratedHostsProcess(
                id: id, command: ["/bin/cat", "/etc/hosts"], context: context
            )
            guard let current = String(data: data, encoding: .utf8) else {
                throw DevContainerError(.runtimeUnavailable, message: "Container hosts file is not UTF-8")
            }
            let updated = Self.replacingManagedHosts(in: current, with: hosts)
            guard updated != current, try await networkHostsTargetIsCurrent(target, context: context) else {
                return
            }
            try await requireCompletedCreation(id: id)
            _ = try await runGeneratedHostsProcess(
                id: id, command: ["/bin/sh", "-c", "cat > /etc/hosts"],
                input: Data(updated.utf8), context: context
            )
        }

        private func launchGeneratedHostsProcess(id: String, spec: ExecSpec) async throws -> any RuntimeProcessSession {
            if let launch = generatedHostsProcess {
                return try await launch(id, spec)
            }
            return try await startDirectProcess(containerID: id, spec: spec)
        }

        private func runGeneratedHostsProcess(
            id: String,
            command: [String],
            input: Data? = nil,
            context: RuntimeRequestContext
        ) async throws -> Data {
            let maximumBytes = 64 * 1024
            guard (input?.count ?? 0) <= maximumBytes else {
                throw DevContainerError(
                    .runtimeUnavailable,
                    message: "Container hosts file exceeds 64 KiB"
                )
            }
            try context.checkActive()
            return try await RuntimeRequestScope.withDeadline {
                let spec = ExecSpec(command: command, user: "0:0", attachStandardInput: input != nil)
                let session: any RuntimeProcessSession = if let launch = self.generatedHostsProcess {
                    try await launch(id, spec)
                } else {
                    try await self.startDirectProcess(containerID: id, spec: spec)
                }
                return try await withTaskCancellationHandler {
                    do {
                        if let input {
                            try await session.write(input)
                            try await session.closeStandardInput()
                        }
                        var output = Data()
                        var diagnostic = Data()
                        for try await frame in session.frames {
                            try context.checkActive()
                            if frame.channel == .standardOutput {
                                guard frame.data.count <= maximumBytes - output.count else {
                                    throw DevContainerError(
                                        .runtimeUnavailable,
                                        message: "Container hosts file exceeds 64 KiB"
                                    )
                                }
                                output.append(frame.data)
                            } else if frame.channel == .standardError {
                                diagnostic.append(frame.data.prefix(maximumBytes - diagnostic.count))
                            }
                        }
                        try await Self.checkGeneratedHostsExit(session.wait(), diagnostic: diagnostic)
                        return output
                    } catch {
                        await session.cancel()
                        throw error
                    }
                } onCancel: {
                    Task { await session.cancel() }
                }
            }
        }

        private static func checkGeneratedHostsExit(_ status: Int32, diagnostic: Data) throws {
            guard status == 0 else {
                let message = String(bytes: diagnostic, encoding: .utf8) ?? "Invalid UTF-8"
                throw DevContainerError(.runtimeUnavailable, message: "Container hosts process failed: \(message)")
            }
        }
    #endif

    static func isTransientContainerCopyFailure(
        _ result: AppleCommandResult
    ) -> Bool {
        guard result.exitCode != 0 else {
            return false
        }
        let diagnostic = String(
            bytes: result.standardError,
            encoding: .utf8
        )?.lowercased() ?? ""
        return diagnostic.contains("container is not running")
            || diagnostic.contains("container was not found")
    }

    static func managedHosts(
        target: ContainerSnapshot,
        containers: [ContainerSnapshot]
    ) -> String {
        let targetNetworks = Set(
            target.spec.networks.map(\.name).filter(isUserDefinedNetwork)
        )
        let lines = Set(containers.flatMap { source in
            source.spec.networks.compactMap { attachment in
                managedHostLine(
                    source: source,
                    attachment: attachment,
                    targetNetworks: targetNetworks
                )
            }
        })
        return """
        # BEGIN devcontainer managed network hosts
        \(lines.sorted().joined(separator: "\n"))
        # END devcontainer managed network hosts

        """
    }

    static func managedHostLine(
        source: ContainerSnapshot,
        attachment: NetworkAttachment,
        targetNetworks: Set<String>
    ) -> String? {
        guard
            targetNetworks.contains(attachment.name),
            let address = networkAddress(source, network: attachment.name)
        else {
            return nil
        }
        let names = Set(
            [
                source.spec.name,
                source.spec.hostname,
                nativeComposeServiceName(labels: source.spec.labels)
            ].compactMap(\.self)
                + attachment.aliases
        ).filter(isSafeHostName)
        guard !names.isEmpty else {
            return nil
        }
        return "\(address) \(names.sorted().joined(separator: " "))"
    }

    static func isUserDefinedNetwork(_ name: String) -> Bool {
        !["bridge", "default", "host", "none"].contains(name)
    }

    static var defaultVolumeRoot: URL {
        let applicationSupport = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first ?? FileManager.default.homeDirectoryForCurrentUser
        return applicationSupport
            .appendingPathComponent("devcontainer", isDirectory: true)
            .appendingPathComponent("volumes", isDirectory: true)
    }

    static func replacingManagedHosts(
        in value: String,
        with managed: String
    ) -> String {
        let startMarker = "# BEGIN devcontainer managed network hosts"
        let endMarker = "# END devcontainer managed network hosts"
        var unmanaged = value
        if let start = unmanaged.range(of: startMarker),
           let end = unmanaged.range(
               of: endMarker,
               range: start.upperBound ..< unmanaged.endIndex
           )
        {
            unmanaged.removeSubrange(start.lowerBound ..< end.upperBound)
        }
        unmanaged = unmanaged.trimmingCharacters(in: .newlines)
        return unmanaged.isEmpty
            ? managed
            : "\(unmanaged)\n\(managed)"
    }

    static func networkAddress(
        _ snapshot: ContainerSnapshot,
        network: String
    ) -> String? {
        let raw = snapshot.networkAddresses[network]
            ?? (
                snapshot.spec.networks.count == 1
                    && snapshot.networkAddresses.count == 1
                    ? snapshot.networkAddresses.values.first
                    : nil
            )
        guard let raw else {
            return nil
        }
        let address = String(raw.split(separator: "/", maxSplits: 1)[0])
        guard
            !address.isEmpty,
            address.utf8.allSatisfy({
                ($0 >= 48 && $0 <= 57)
                    || ($0 >= 65 && $0 <= 70)
                    || ($0 >= 97 && $0 <= 102)
                    || $0 == 46
                    || $0 == 58
            })
        else {
            return nil
        }
        return address
    }

    static func isSafeHostName(_ value: String) -> Bool {
        !value.isEmpty
            && value.utf8.count <= 253
            && value.utf8.allSatisfy {
                ($0 >= 48 && $0 <= 57)
                    || ($0 >= 65 && $0 <= 90)
                    || ($0 >= 97 && $0 <= 122)
                    || $0 == 45
                    || $0 == 46
                    || $0 == 95
            }
    }

    static func sameContainerIncarnation(
        metadataCreatedAt: Date,
        observedCreatedAt: Date
    ) -> Bool {
        abs(metadataCreatedAt.timeIntervalSince(observedCreatedAt)) < 0.001
    }

    func command(
        _ arguments: [String],
        input: Data? = nil
    ) async throws -> AppleCommandResult {
        try await AppleCommandRunner.run(
            executable: executable,
            arguments: arguments,
            environment: environment,
            input: input
        )
    }

    func process(_ arguments: [String]) throws -> AppleProcessSession {
        try AppleProcessSession(
            executable: executable,
            arguments: arguments,
            environment: environment
        )
    }

    func terminalProcess(
        _ arguments: [String]
    ) throws -> AppleTerminalProcessSession {
        try AppleTerminalProcessSession(
            executable: executable,
            arguments: arguments,
            environment: environment
        )
    }

    func requireSuccess(
        _ result: AppleCommandResult,
        operation: String
    ) throws {
        guard result.exitCode == 0 else {
            let error = String(
                bytes: result.standardError.prefix(4096),
                encoding: .utf8
            )?.trimmingCharacters(in: .whitespacesAndNewlines)
                ?? "non-UTF-8 diagnostic output"
            throw DevContainerError(
                .runtimeUnavailable,
                message: "\(operation) failed with exit \(result.exitCode): \(error.isEmpty ? "no diagnostic output" : error)"
            )
        }
    }

    func parseJSONObjectArray(_ data: Data) throws -> [[String: Any]] {
        guard let values = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw DevContainerError(.providerProtocolMismatch, message: "Apple container returned non-array JSON")
        }
        return values
    }

    func containerSnapshot(_ value: [String: Any]) throws -> ContainerSnapshot {
        let record = try containerRecord(value)
        return containerSnapshot(record)
    }

    func containerSnapshot(_ record: AppleContainerRecord) -> ContainerSnapshot {
        let wasStarted = startedContainers.contains(record.id)
            || startedContainers.contains(record.dockerID)
        let requestedContainer = requestedContainer(for: record)
        let requestedSpec = requestedContainer?.spec
        let state = Self.containerState(
            record.state,
            createdByThisEngine: requestedSpec != nil,
            wasStarted: wasStarted
        )
        let inferredStartedAt = containerStartedAt[record.id]
            ?? containerStartedAt[record.dockerID]
            ?? (state == .running ? record.createdAt : nil)
        var snapshot = ContainerSnapshot(
            runtimeID: RuntimeID(rawValue: record.id),
            dockerID: DockerID(rawValue: record.dockerID),
            imageID: requestedContainer?.imageID,
            spec: record.spec,
            state: state,
            createdAt: record.createdAt,
            startedAt: record.startedAt ?? inferredStartedAt,
            finishedAt: record.finishedAt,
            exitCode: record.exitCode,
            networkAddresses: record.networkAddresses
        )
        if let original = record.spec.labels[Self.composeImageReferenceLabel],
           Self.validImageDigest(original), record.spec.image == original
        {
            // Bare spelling is projected only after descriptor/platform-bound OCI config verification.
            snapshot.imageID = original
        }
        if let requestedSpec {
            snapshot.spec = Self.effectiveContainerSpec(
                requested: requestedSpec,
                observed: snapshot.spec
            )
        }
        return snapshot
    }
}
