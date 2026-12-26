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
import ContainerResource
import Darwin
@testable import DevContainerAppleRuntime
import DevContainerModel
import DevContainerRuntimeSPI
import DevContainerTestStorage
import Foundation
import Testing

// Runtime scenarios stay in one serialized suite until direct-client live
// fixtures can be split from CLI fallback fixtures.
// swiftlint:disable file_length

@Suite(.serialized)
struct AppleContainerRuntimeTests {
    @Test
    func `native build DNS arguments use valid resolver nameservers`() {
        let configuration = """
        # Generated resolver configuration
        nameserver 192.0.2.53
        nameserver 2001:db8::53
        nameserver fe80::1%en0
        nameserver 192.0.2.53
        nameserver invalid.example
        search example.test

        """

        #expect(
            AppleContainerRuntime.buildDNSArguments(
                resolverConfiguration: configuration
            ) == [
                "--dns", "192.0.2.53",
                "--dns", "2001:db8::53",
                "--dns", "fe80::1%en0"
            ]
        )
        #expect(
            AppleContainerRuntime.requiresHostDNS(
                ContainerSpec(
                    name: "buildx_buildkit_devcontainer0",
                    image: "moby/buildkit:buildx-stable-1"
                )
            )
        )
        #expect(
            !AppleContainerRuntime.requiresHostDNS(
                ContainerSpec(name: "application", image: "buildkit-client:latest")
            )
        )
    }

    @Test
    func `managed hosts replacement preserves unmanaged entries`() {
        let original = """
        127.0.0.1 localhost
        # BEGIN devcontainer managed network hosts
        192.0.2.1 stale
        # END devcontainer managed network hosts
        203.0.113.1 custom

        """
        let managed = """
        # BEGIN devcontainer managed network hosts
        192.0.2.2 current
        # END devcontainer managed network hosts

        """
        #expect(
            AppleContainerRuntime.replacingManagedHosts(
                in: original,
                with: managed
            ) == """
            127.0.0.1 localhost

            203.0.113.1 custom
            # BEGIN devcontainer managed network hosts
            192.0.2.2 current
            # END devcontainer managed network hosts

            """
        )
        #expect(
            AppleContainerRuntime.requiresNativeVolume(
                name: "buildx_buildkit_fixture_state"
            )
        )
        #expect(!AppleContainerRuntime.requiresNativeVolume(name: "user-cache"))
    }

    @Test
    func `native states events and file modes map to Docker values`() {
        #expect(AppleContainerRuntime.eventAction(for: .running) == .start)
        #expect(AppleContainerRuntime.eventAction(for: .stopped) == .stop)
        #expect(AppleContainerRuntime.eventAction(for: .unknown) == nil)
        #expect(
            AppleContainerRuntime.containerState(
                "stopped",
                createdByThisEngine: true,
                wasStarted: false
            ) == .created
        )
        #expect(AppleContainerRuntime.dockerFileTypeMode(S_IFDIR) == 1 << 31)
        #expect(AppleContainerRuntime.dockerFileTypeMode(S_IFLNK) == 1 << 27)
        #expect(AppleContainerRuntime.dockerFileTypeMode(S_IFREG) == 0)
        #expect(AppleContainerRuntime.dockerModeBit(S_ISUID, mask: S_ISUID, bit: 8) == 8)
        #expect(
            AppleContainerRuntime.isTransientContainerCopyFailure(
                AppleCommandResult(
                    standardOutput: Data(),
                    standardError: Data(
                        #"internalError: invalidState: "cannot copyOut: container is not running""#.utf8
                    ),
                    exitCode: 1
                )
            )
        )
        #expect(
            !AppleContainerRuntime.isTransientContainerCopyFailure(
                AppleCommandResult(
                    standardOutput: Data(),
                    standardError: Data("permission denied".utf8),
                    exitCode: 1
                )
            )
        )
    }

    #if DEVCONTAINER_ENHANCED_RUNTIME
        @Test
        func `native inventory omits attachments without IPv4 addresses`() {
            let attachment = Attachment(
                network: "ipv6-only",
                hostname: "fixture",
                ipv6Address: nil,
                macAddress: nil
            )

            #expect(AppleContainerRuntime.networkAddresses([attachment]).isEmpty)
        }
    #endif

    @Test
    func `descriptor and inventory decode stock Apple records`() async throws {
        let fixture = try FakeAppleCLI()
        let runtime = try fixture.runtime()
        let context = RuntimeRequestContext()

        let descriptor = try await runtime.descriptor(context: context)
        #expect(descriptor.provider == .stock)
        #expect(descriptor.providerVersion == "1.1.0")
        #expect(descriptor.providerCommit == "fixture-commit")
        #expect(descriptor.capabilities[.events] == .emulated)
        #expect(descriptor.capabilities[.composeHealthPolicy] == .emulated)

        try await assertContainerInventory(runtime, context: context)
        try await assertImageInventory(runtime, context: context)
        try await assertNetworkInventory(runtime, context: context)
        try await assertVolumeInventory(runtime, context: context)
    }

    @Test
    func `stock create rejects options it cannot enforce before native creation`() async throws {
        let fixture = try FakeAppleCLI(enhancedCreateOptions: false)
        let runtime = try fixture.runtime()
        let context = RuntimeRequestContext()

        do {
            _ = try await runtime.createContainer(
                spec: ContainerSpec(
                    name: "fixture",
                    image: "fixture:latest",
                    hostname: "requested-host"
                ),
                context: context
            )
            Issue.record("stock hostname creation unexpectedly succeeded")
        } catch let error as DevContainerError {
            #expect(error.code == .unsupportedCapability)
            #expect(error.message.contains("--hostname"))
        }

        do {
            _ = try await runtime.createContainer(
                spec: ContainerSpec(
                    name: "fixture",
                    image: "fixture:latest",
                    securityOptions: ["no-new-privileges=true"]
                ),
                context: context
            )
            Issue.record("stock security option creation unexpectedly succeeded")
        } catch let error as DevContainerError {
            #expect(error.code == .unsupportedCapability)
            #expect(error.message.contains("--security-opt"))
        }

        do {
            _ = try await runtime.createContainer(
                spec: ContainerSpec(
                    name: "fixture",
                    image: "fixture:latest",
                    privileged: true
                ),
                context: context
            )
            Issue.record("stock privileged creation unexpectedly succeeded")
        } catch let error as DevContainerError {
            #expect(error.code == .unsupportedCapability)
            #expect(error.message.contains("--privileged"))
        }
        let log = try fixture.log()
        #expect(log.contains("create --help"))
        #expect(!log.contains("create --name fixture"))
        #expect(!log.contains("--cap-add ALL"))
    }

    @Test
    func `stale metadata is discarded when native compose reuses a name`() async throws {
        let fixture = try FakeAppleCLI()
        let store = TestMetadataStore()
        await store.recordContainerMetadata(
            RuntimeContainerMetadata(
                runtimeID: RuntimeID(rawValue: "fixture"),
                dockerID: DockerID(rawValue: "stale-docker-id"),
                spec: ContainerSpec(
                    name: "fixture",
                    image: "stale:latest",
                    labels: ["stale": "true"]
                ),
                createdAt: Date(timeIntervalSince1970: 0)
            )
        )
        let runtime = try fixture.runtime(metadataStore: store)
        let container = try #require(
            try await runtime.listContainers(
                all: true,
                labels: [:],
                context: RuntimeRequestContext()
            ).first
        )
        #expect(container.dockerID == DockerID(rawValue: "docker-fixture"))
        #expect(container.spec.labels["stale"] == nil)
        #expect(await store.containerMetadata(id: "fixture") == nil)
        #expect(
            AppleContainerRuntime.sameContainerIncarnation(
                metadataCreatedAt: container.createdAt,
                observedCreatedAt: container.createdAt.addingTimeInterval(
                    0.0005
                )
            )
        )
    }

    @Test
    func `internal Apple builder is excluded and stale metadata is removed`() async throws {
        let fixture = try FakeAppleCLI()
        try fixture.setMode("internal-builder")
        let store = TestMetadataStore()
        await store.recordContainerMetadata(
            RuntimeContainerMetadata(
                runtimeID: RuntimeID(rawValue: "buildkit"),
                dockerID: DockerID(rawValue: "docker-buildkit"),
                spec: ContainerSpec(name: "buildkit", image: "builder:latest"),
                createdAt: Date(timeIntervalSince1970: 1)
            )
        )
        let runtime = try fixture.runtime(metadataStore: store)

        let containers = try await runtime.listContainers(
            all: true,
            labels: [:],
            context: RuntimeRequestContext()
        )

        #expect(containers.isEmpty)
        #expect(await store.containerMetadata(id: "buildkit") == nil)
    }

    @Test
    func `native compose containers receive stable Docker identities`() async throws {
        let fixture = try FakeAppleCLI()
        try fixture.setMode("recreated")
        let store = TestMetadataStore()
        let runtime = try fixture.runtime(metadataStore: store)

        let first = try #require(
            try await runtime.listContainers(
                all: true,
                labels: [:],
                context: RuntimeRequestContext()
            ).first
        )
        let second = try #require(
            try await runtime.listContainers(
                all: true,
                labels: [:],
                context: RuntimeRequestContext()
            ).first
        )

        #expect(first.dockerID == second.dockerID)
        #expect(first.dockerID.rawValue.count == 64)
        #expect(
            first.dockerID.rawValue.allSatisfy {
                $0.isNumber || ("a" ... "f").contains(String($0))
            }
        )
        #expect(
            await store.containerMetadata(id: "fixture")?.dockerID
                == first.dockerID
        )
    }

    @Test
    func `metadata for externally removed native containers is pruned`() async throws {
        let fixture = try FakeAppleCLI()
        let store = TestMetadataStore()
        await store.recordContainerMetadata(
            RuntimeContainerMetadata(
                runtimeID: RuntimeID(rawValue: "externally-removed"),
                dockerID: DockerID(rawValue: "stale-docker-id"),
                spec: ContainerSpec(
                    name: "externally-removed",
                    image: "fixture:latest"
                ),
                createdAt: Date()
            )
        )
        let runtime = try fixture.runtime(metadataStore: store)

        _ = try await runtime.listContainers(
            all: true,
            labels: [:],
            context: RuntimeRequestContext()
        )

        #expect(
            await store.containerMetadata(id: "externally-removed") == nil
        )
    }

    @Test
    func `container listing batches metadata reads`() async throws {
        let fixture = try FakeAppleCLI()
        let store = TestMetadataStore()
        let runtime = try fixture.runtime(metadataStore: store)

        _ = try await runtime.listContainers(
            all: true,
            labels: [:],
            context: RuntimeRequestContext()
        )
        await store.resetAccessCounts()

        _ = try await runtime.listContainers(
            all: true,
            labels: [:],
            context: RuntimeRequestContext()
        )

        let counts = await store.accessCounts()
        #expect(counts.list == 1)
        #expect(counts.lookup == 0)
    }

    @Test
    func `container listing excludes missing label values`() async throws {
        let fixture = try FakeAppleCLI()
        let runtime = try fixture.runtime()

        let containers = try await runtime.listContainers(
            all: true,
            labels: ["missing": "yes"],
            context: RuntimeRequestContext()
        )

        #expect(containers.isEmpty)
    }

    @Test
    func `container resolution distinguishes missing ambiguous and exact identifiers`() async throws {
        let fixture = try FakeAppleCLI()
        let runtime = try fixture.runtime()
        let first = ContainerSnapshot(
            runtimeID: RuntimeID(rawValue: "native-first"),
            dockerID: DockerID(rawValue: "abcdef000000"),
            spec: ContainerSpec(name: "first", image: "fixture:latest"),
            state: .running,
            createdAt: Date(timeIntervalSince1970: 1)
        )
        let second = ContainerSnapshot(
            runtimeID: RuntimeID(rawValue: "native-second"),
            dockerID: DockerID(rawValue: "abcdef111111"),
            spec: ContainerSpec(name: "second", image: "fixture:latest"),
            state: .running,
            createdAt: Date(timeIntervalSince1970: 2)
        )

        let exact = try await runtime.resolvedContainerSnapshot(
            id: first.dockerID.rawValue,
            in: [first, second]
        )
        #expect(exact == first)
        do {
            _ = try await runtime.resolvedContainerSnapshot(id: "abcdef", in: [first, second])
            Issue.record("ambiguous prefix unexpectedly resolved")
        } catch let error as DevContainerError {
            #expect(error.code == .invalidRequest)
        }
        do {
            _ = try await runtime.resolvedContainerSnapshot(id: "missing", in: [first, second])
            Issue.record("missing identifier unexpectedly resolved")
        } catch let error as DevContainerError {
            #expect(error.code == .notFound)
        }
    }

    @Test
    func `stale in-memory request is discarded when native compose reuses a name`() async throws {
        let fixture = try FakeAppleCLI()
        let runtime = try fixture.runtime()
        let context = RuntimeRequestContext()
        _ = try await runtime.createContainer(
            spec: ContainerSpec(
                name: "fixture",
                image: "fixture:latest",
                labels: ["com.docker.compose.oneoff": "False"]
            ),
            context: context
        )
        await runtime.handleContainerExit(
            AppleContainerRuntime.ContainerExit(
                code: 99,
                finishedAt: Date()
            ),
            id: "fixture"
        )
        #expect(await runtime.containerExits["fixture"]?.code == 99)

        try fixture.setMode("recreated")
        let container = try #require(
            try await runtime.listContainers(
                all: true,
                labels: [:],
                context: context
            ).first
        )

        #expect(container.spec.labels["com.docker.compose.oneoff"] == nil)
        #expect(container.spec.labels["com.apple.container.compose.oneoff"] == "false")
        #expect(container.createdAt > Date(timeIntervalSince1970: 1_800_000_000))
        #expect(await runtime.requestedContainers["fixture"] == nil)
        #expect(await runtime.containerExits["fixture"] == nil)
    }

    @Test
    func `metadata is persisted on create and start`() async throws {
        let fixture = try FakeAppleCLI()
        let store = TestMetadataStore()
        let runtime = try fixture.runtime(metadataStore: store)
        let context = RuntimeRequestContext()

        let created = try await runtime.createContainer(
            spec: ContainerSpec(
                name: "fixture",
                image: "fixture:latest",
                labels: ["metadata": "persisted"]
            ),
            context: context
        )
        let metadata = try #require(
            await store.containerMetadata(id: created.runtimeID.rawValue)
        )
        #expect(metadata.spec.labels["metadata"] == "persisted")
        #expect(metadata.startedAt == nil)

        try await runtime.startContainer(
            id: created.runtimeID.rawValue,
            context: context
        )
        #expect(
            await store.containerMetadata(id: created.runtimeID.rawValue)?
                .startedAt != nil
        )
    }

    @Test
    func `metadata failure rolls back a newly created Apple container`() async throws {
        let fixture = try FakeAppleCLI()
        let runtime = try fixture.runtime(metadataStore: FailingMetadataStore())

        await #expect(throws: MetadataTestError.self) {
            _ = try await runtime.createContainer(
                spec: ContainerSpec(
                    name: "fixture",
                    image: "fixture:latest"
                ),
                context: RuntimeRequestContext()
            )
        }

        #expect(try fixture.log().contains("delete --force fixture"))
    }

    @Test
    func `metadata failure leaves an Apple container rename unchanged`() async throws {
        let fixture = try FakeAppleCLI()
        let runtime = try fixture.runtime(metadataStore: FailingMetadataStore())
        let context = RuntimeRequestContext()

        await #expect(throws: MetadataTestError.self) {
            try await runtime.renameContainer(
                id: "fixture",
                name: "renamed",
                context: context
            )
        }

        #expect(
            try await runtime.inspectContainer(
                id: "fixture",
                context: context
            ).spec.name == "fixture"
        )
        await #expect(throws: DevContainerError.self) {
            _ = try await runtime.inspectContainer(
                id: "renamed",
                context: context
            )
        }
    }

    @Test
    func `automatic removal follows process exit without a wait subscriber`() async throws {
        let fixture = try FakeAppleCLI()
        let store = TestMetadataStore()
        let runtime = try fixture.runtime(metadataStore: store)
        let context = RuntimeRequestContext()
        let container = try await runtime.createContainer(
            spec: ContainerSpec(
                name: "fixture",
                image: "fixture:latest",
                autoRemove: true
            ),
            context: context
        )
        try await runtime.startContainer(
            id: container.runtimeID.rawValue,
            context: context
        )
        try fixture.setState("stopped")

        await runtime.handleContainerExit(
            AppleContainerRuntime.ContainerExit(
                code: 23,
                finishedAt: Date()
            ),
            id: container.runtimeID.rawValue
        )
        #expect(
            try await runtime.waitContainer(
                id: container.runtimeID.rawValue,
                context: context
            ) == 23
        )

        // Sanitizer instrumentation can make this process-backed cleanup
        // substantially slower than the ordinary suite. Preserve a bounded
        // liveness assertion without treating sub-10x overhead as failure.
        let deadline = ContinuousClock.now + .seconds(30)
        while await store.containerMetadata(id: "fixture") != nil,
              ContinuousClock.now < deadline
        {
            let clock = ContinuousClock()
            try await clock.sleep(until: clock.now.advanced(by: .milliseconds(25)))
        }
        #expect(try fixture.log().contains("delete --force fixture"))
        #expect(await store.containerMetadata(id: "fixture") == nil)
    }

    @Test
    func `container lifecycle encodes every supported Apple CLI option`() async throws {
        let fixture = try FakeAppleCLI()
        let runtime = try fixture.runtime()
        let context = RuntimeRequestContext()

        _ = try await runtime.createContainer(spec: supportedContainerSpec(), context: context)
        try await runtime.startContainer(id: "fixture", context: context)
        try await runtime.stopContainer(id: "fixture", timeout: .milliseconds(1001), context: context)
        try await runtime.killContainer(id: "fixture", signal: "SIGTERM", context: context)
        try await runtime.renameContainer(id: "fixture", name: "renamed", context: context)
        try await runtime.removeContainer(id: "renamed", force: true, context: context)
        #expect(await runtime.requestedContainers["docker-fixture"] == nil)
        #expect(await runtime.requestedContainers["renamed"] == nil)

        try assertLifecycleLog(fixture.log())

        let metadata = #"{"postCreateCommand":"value=$(printf A=B)"}"#
        let metadataContainer = try await runtime.createContainer(
            spec: ContainerSpec(
                name: "fixture",
                image: "fixture",
                command: ["printf ok"],
                entrypoint: ["/bin/sh", "-c"],
                labels: ["devcontainer.metadata": metadata]
            ),
            context: context
        )
        #expect(
            try fixture.log().contains(
                "create --name fixture --entrypoint /bin/sh fixture -c printf ok"
            )
        )
        #expect(try !fixture.log().contains("devcontainer.metadata"))
        #expect(
            metadataContainer.spec.labels["devcontainer.metadata"] == metadata
        )
        try await runtime.renameContainer(id: "fixture", name: "renamed", context: context)
        #expect(
            try await runtime.inspectContainer(id: "renamed", context: context).spec.name
                == "renamed"
        )
    }

    @Test
    func `concurrent starts share one native bootstrap`() async throws {
        let fixture = try FakeAppleCLI()
        try fixture.setState("created")
        let runtime = try fixture.runtime()
        let context = RuntimeRequestContext()

        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0 ..< 4 {
                group.addTask {
                    try await runtime.startContainer(
                        id: "fixture",
                        context: context
                    )
                }
            }
            try await group.waitForAll()
        }

        let starts = try fixture.log().split(separator: "\n")
            .filter { $0 == "start fixture" }
        #expect(starts.count == 1)
    }

    @Test
    func `exec logs attach pull and build stream process output`() async throws {
        let fixture = try FakeAppleCLI()
        let runtime = try fixture.runtime()
        let context = RuntimeRequestContext()

        try await assertContainerLogsAndAttach(
            fixture: fixture,
            runtime: runtime,
            context: context
        )
        try await assertExecSession(runtime, context: context)
        try await assertImageStreams(fixture: fixture, runtime: runtime, context: context)
    }

    @Test
    func `direct exec launch failure completes its snapshot`() async throws {
        let fixture = try FakeAppleCLI()
        let runtime = try fixture.runtime(useDirectProcessAPI: true)
        let context = RuntimeRequestContext()
        let exec = try await runtime.createExec(
            containerID: "fixture",
            spec: ExecSpec(command: []),
            context: context
        )

        await #expect(throws: DevContainerError.self) {
            _ = try await runtime.startExec(id: exec.id, context: context)
        }
        let completed = try await runtime.inspectExec(id: exec.id, context: context)
        #expect(!completed.running)
        #expect(completed.exitCode == 255)
    }

    @Test
    func `network volume image and archive mutations delegate safely`() async throws {
        let fixture = try FakeAppleCLI()
        let runtime = try fixture.runtime()
        let context = RuntimeRequestContext()

        try await exerciseNetworkAndVolumeMutations(runtime, context: context)
        try await exerciseImageAndArchiveMutations(
            fixture: fixture,
            runtime: runtime,
            context: context
        )
        try assertMutationLog(fixture.log())
    }

    @Test
    func `not found malformed output failures and stopped waits are bounded`() async throws {
        let fixture = try FakeAppleCLI()
        let context = RuntimeRequestContext()
        let runtime = try fixture.runtime()

        await #expect(throws: DevContainerError.self) {
            _ = try await runtime.inspectContainer(id: "missing", context: context)
        }
        await #expect(throws: DevContainerError.self) {
            _ = try await runtime.inspectImage(reference: "missing", context: context)
        }
        await #expect(throws: DevContainerError.self) {
            _ = try await runtime.inspectNetwork(id: "missing", context: context)
        }
        await #expect(throws: DevContainerError.self) {
            _ = try await runtime.inspectVolume(name: "missing", context: context)
        }
        await #expect(throws: DevContainerError.self) {
            _ = try await runtime.startExec(id: .random(), context: context)
        }

        _ = try await runtime.createContainer(
            spec: ContainerSpec(name: "fixture", image: "fixture:latest"),
            context: context
        )
        try fixture.setState("stopped")
        #expect(
            try await runtime.inspectContainer(id: "fixture", context: context).state == .created
        )
        try await runtime.startContainer(id: "fixture", context: context)
        #expect(
            try await runtime.inspectContainer(id: "fixture", context: context).state == .stopped
        )
        #expect(try await runtime.waitContainer(id: "fixture", context: context) == 17)

        try fixture.setMode("malformed")
        await #expect(throws: DevContainerError.self) {
            _ = try await runtime.listContainers(all: true, labels: [:], context: context)
        }
        try fixture.setMode("failure")
        await #expect(throws: DevContainerError.self) {
            try await runtime.startContainer(id: "fixture", context: context)
        }

        #expect(throws: DevContainerError.self) {
            _ = try AppleContainerRuntime(
                executable: fixture.root.appendingPathComponent("missing"),
                environment: [:]
            )
        }
    }

    @Test
    func `events report create start stop and destroy state transitions`() async throws {
        let fixture = try FakeAppleCLI()
        try fixture.setState("missing")
        let runtime = try fixture.runtime()
        let stream = try await runtime.events(
            since: Date(timeIntervalSince1970: 0),
            until: Date().addingTimeInterval(15),
            labels: ["fixture": "yes"],
            context: RuntimeRequestContext()
        )
        try fixture.setState("running")

        var actions: [RuntimeEventAction] = []
        events: for try await event in stream {
            #expect(event.resourceID == "docker-fixture")
            #expect(event.attributes["name"] == "fixture")
            actions.append(event.action)
            switch event.action {
            case .start:
                try fixture.setState("stopped")
            case .stop:
                try fixture.setState("missing")
            case .destroy:
                break events
            default:
                continue
            }
        }
        #expect(actions == [.create, .start, .stop, .destroy])
        await runtime.shutdown()
    }
}

@Test
func `descriptor rejects foreign Container distributions`() async throws {
    for fixture in try [
        FakeAppleCLI(distribution: "docker", source: "docker/docker"),
        FakeAppleCLI(distribution: "custom", source: "example/container")
    ] {
        let runtime = try fixture.runtime()
        do {
            _ = try await runtime.descriptor(context: RuntimeRequestContext())
            Issue.record("foreign Container distribution unexpectedly succeeded")
        } catch let error as DevContainerError {
            #expect(error.code == .providerProtocolMismatch)
            #expect(error.message.contains("stock apple/container"))
            #expect(error.message.contains("stephenlclarke/container"))
        }
    }
}

extension AppleContainerRuntimeTests {
    @Test
    func `archive transfer polls delayed native states and restores stopped container`() async throws {
        let fixture = try FakeAppleCLI()
        try fixture.setState("created")
        try fixture.setMode("archive-state-poll")
        let runtime = try fixture.runtime()
        let context = RuntimeRequestContext()
        let before = try await runtime.inspectContainer(id: "fixture", context: context)
        #expect(before.state == .stopped)

        let archive = try await runtime.copyArchiveFromContainer(
            id: "fixture", path: "/workspace/file.txt", context: context
        )
        #expect(archive.stat.name == "file.txt")
        #expect(archive.stat.size == 6)
        #expect(archive.data.range(of: Data("copied".utf8)) != nil)
        let restored = try await runtime.inspectContainer(id: "fixture", context: context)
        #expect(restored.state == before.state)
        #expect(restored.runtimeID == before.runtimeID)
        #expect(restored.createdAt == before.createdAt)

        let log = try fixture.log()
        let start = try #require(log.range(of: "start fixture"))
        let startPoll = try #require(log.range(of: "archive-state-poll-created"))
        let copy = try #require(log.range(of: "cp fixture:/workspace/file.txt"))
        let stop = try #require(log.range(of: "stop --time 10 fixture"))
        let stopPoll = try #require(log.range(of: "archive-state-poll-running"))
        #expect(start.lowerBound < startPoll.lowerBound && startPoll.lowerBound < copy.lowerBound)
        #expect(copy.lowerBound < stop.lowerBound && stop.lowerBound < stopPoll.lowerBound)
        #expect(log.components(separatedBy: "archive-state-poll-").count == 3)
        await runtime.shutdown()
    }
}

@Suite(.serialized)
struct AppleContainerRuntimeNetworkAddressTests {
    @Test
    func `native inventory preserves IPv4 prefix for Docker network inspection`() throws {
        let attachmentJSON = """
        {
          "network": "fixture-network",
          "hostname": "fixture",
          "ipv4Address": "192.168.65.2/24",
          "ipv4Gateway": "192.168.65.1"
        }
        """
        let attachment = try JSONDecoder().decode(
            Attachment.self,
            from: Data(attachmentJSON.utf8)
        )

        #expect(AppleContainerRuntime.networkAddresses([attachment]) == [
            "fixture-network": "192.168.65.2/24"
        ])
    }
}

struct FakeAppleCLI {
    let root: URL
    let executable: URL
    let logURL: URL
    private let stateURL: URL
    private let modeURL: URL
    private let enhancedCreateOptions: Bool
    private let distribution: String
    private let source: String

    init(
        enhancedCreateOptions: Bool = true,
        distribution: String = "apple",
        source: String? = nil
    ) throws {
        self.enhancedCreateOptions = enhancedCreateOptions
        self.distribution = distribution
        self.source = source ?? (distribution == "apple"
            ? "apple/container"
            : "stephenlclarke/container")
        root = TestStorage.temporaryDirectory
            .appendingPathComponent("devcontainer-apple-runtime-tests-\(UUID().uuidString)")
        executable = root.appendingPathComponent("container")
        logURL = root.appendingPathComponent("commands.log")
        stateURL = root.appendingPathComponent("state")
        modeURL = root.appendingPathComponent("mode")
        try FileManager.default.createDirectory(
            at: root,
            withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700]
        )
        try Data("running".utf8).write(to: stateURL)
        try Data("normal".utf8).write(to: modeURL)
        try Data(script.utf8).write(to: executable)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o700],
            ofItemAtPath: executable.path
        )
    }

    func runtime(
        metadataStore: (any RuntimeMetadataStore)? = nil,
        useDirectProcessAPI: Bool = false,
        images: any AppleImageIdentityClient = FakeAppleImageIdentityClient(),
        creator: (any AppleContainerCreateClient)? = nil,
        bootstrap: (any AppleContainerBootstrapClient)? = nil,
        networks: any AppleNetworkClient = AppleNetworkClientAdapter(),
        allocations: any AppleNetworkAllocationClient = LiveAppleNetworkAllocationClient(),
        files: any AppleContainerFileClient = LiveAppleContainerFileClient(client: ContainerClient()),
        inventory: (any AppleContainerInventoryClient)? = nil
    ) throws -> AppleContainerRuntime {
        try AppleContainerRuntime(
            executable: executable,
            environment: [:],
            useDirectProcessAPI: useDirectProcessAPI,
            useDirectContainerAPI: creator != nil,
            metadataStore: metadataStore ?? (creator == nil ? nil : TestMetadataStore()),
            storageRoots: AppleContainerRuntime.StorageRoots(
                volumes: root.appendingPathComponent("volumes", isDirectory: true),
                transfers: root.appendingPathComponent("transfers", isDirectory: true)
            ),
            clients: AppleContainerRuntime.DirectClients(
                api: ContainerClient(),
                inventory: inventory ?? (creator as? any AppleContainerInventoryClient)
                    ?? LiveAppleContainerInventoryClient(client: ContainerClient()),
                files: files,
                networks: networks,
                overrides: .init(
                    allocatedNetworks: allocations, bootstrap: bootstrap,
                    images: images, creator: creator
                )
            )
        )
    }

    func log() throws -> String {
        try String(contentsOf: logURL, encoding: .utf8)
    }

    func setState(_ value: String) throws {
        try Data(value.utf8).write(to: stateURL)
    }

    func setMode(_ value: String) throws {
        try Data(value.utf8).write(to: modeURL)
    }

    func setImageInventory(_ values: [[String: Any]]) throws {
        try JSONSerialization.data(withJSONObject: values).write(to: root.appendingPathComponent("images.json"))
    }

    func setContainerInventory(_ values: [[String: Any]]) throws {
        try JSONSerialization.data(withJSONObject: values).write(to: root.appendingPathComponent("containers.json"))
    }

    private var script: String {
        let log = shellQuote(logURL.path)
        let state = shellQuote(stateURL.path)
        let mode = shellQuote(modeURL.path)
        let images = shellQuote(root.appendingPathComponent("images.json").path)
        let containers = shellQuote(root.appendingPathComponent("containers.json").path)
        let archiveNextState = shellQuote(root.appendingPathComponent("archive-next-state").path)
        let createHelp = enhancedCreateOptions
            ? "--hostname\\n--publish\\n--privileged\\n--security-opt\\n--dns"
            : "--cap-add\\n--cap-drop\\n--publish"
        return """
        #!/bin/sh
        set -eu
        LOG=\(log)
        STATE=\(state)
        MODE=\(mode)
        ARCHIVE_NEXT_STATE=\(archiveNextState)
        printf '%s\\n' "$*" >> "$LOG"
        mode=$(cat "$MODE")
        if [ "$mode" = failure ]; then
          printf '%s\\n' 'fixture failure' >&2
          exit 42
        fi
        if [ "$mode" = malformed ]; then
          printf '%s\\n' '{"not":"an array"}'
          exit 0
        fi
        state=$(cat "$STATE")
        case "$1 ${2-}" in
          "system version")
            printf '%s\\n' '[{
              "appName":"container",
              "version":"1.1.0",
              "commit":"fixture-commit",
              "distribution":"\(distribution)",
              "source":"\(source)"
            }]'
            ;;
          "create --help")
            printf '%b\\n' '\(createHelp)'
            ;;
          "list --all"|"list --format")
            if [ "$mode" = fail-list-once ]; then
              printf '%s' normal > "$MODE"
              printf '%s\n' 'transient list failure' >&2
              exit 42
            fi
            if [ -f \(containers) ]; then
              cat \(containers)
              exit 0
            fi
            if [ "$mode" = slow-list ]; then
              sleep 0.3
            fi
            if [ "$mode" = archive-state-poll ] && [ -f "$ARCHIVE_NEXT_STATE" ]; then
              printf '%s\\n' "archive-state-poll-$state" >> "$LOG"
              cat "$ARCHIVE_NEXT_STATE" > "$STATE"
              rm "$ARCHIVE_NEXT_STATE"
            fi
            if [ "$state" = missing ]; then
              printf '%s\\n' '[]'
              exit 0
            fi
            if [ "$mode" = recreated ] || [ "$mode" = recreated-stopped ]; then
              recreated_state=running
              if [ "$mode" = recreated-stopped ]; then
                recreated_state=stopped
              fi
              printf '%s\\n' '[{
                "id":"fixture",
                "configuration":{
                  "image":{"reference":"fixture:latest"},
                  "initProcess":{
                    "executable":"/bin/sleep",
                    "arguments":["infinity"],
                    "environment":[],
                    "workingDirectory":"/workspace",
                    "terminal":false
                  },
                  "labels":{"com.apple.container.compose.oneoff":"false"},
                  "mounts":[],
                  "publishedPorts":[],
                  "creationDate":"2027-07-26T12:34:56.123Z"
                },
                "status":{"state":"'"$recreated_state"'"}
              }]'
              exit 0
            fi
            if [ "$mode" = internal-builder ]; then
              printf '%s\\n' '[{
                "id":"buildkit",
                "configuration":{
                  "image":{"reference":"builder:latest"},
                  "initProcess":{
                    "executable":"buildkitd",
                    "arguments":[],
                    "environment":[],
                    "workingDirectory":"/",
                    "terminal":false
                  },
                  "labels":{
                    "com.apple.container.resource.role":"builder",
                    "com.apple.container.plugin":"builder"
                  },
                  "mounts":[],
                  "publishedPorts":[],
                  "creationDate":"2026-07-29T17:31:09Z"
                },
                "status":{"state":"stopped"}
              }]'
              exit 0
            fi
            if [ "$state" = created ]; then
              cstate=created
            elif [ "$state" = stopped ]; then
              cstate=stopped
            else
              cstate=running
            fi
            printf '%s\\n' '[{
              "id":"fixture",
              "configuration":{
                "image":{"reference":"fixture:latest"},
                "initProcess":{
                  "executable":"/bin/sleep",
                  "arguments":["infinity"],
                  "environment":["A=1","EMPTY=","A=last"],
                  "workingDirectory":"/workspace",
                  "terminal":true,
                  "user":{"id":{"uid":501,"gid":20}},
                  "noNewPrivileges":true,
                  "privileged":true
                },
                "labels":{
                  "fixture":"yes",
                  "io.github.stephenlclarke.devcontainer.docker-id":"docker-fixture"
                },
                "mounts":[
                  {
                    "destination":"/bind",
                    "source":"/host",
                    "type":{"virtiofs":{}},
                    "options":["ro"]
                  },
                  {
                    "destination":"/volume",
                    "source":"cache",
                    "type":{"volume":{}}
                  },
                  {"destination":"/run","type":{"tmpfs":{}}},
                  {"source":"invalid"}
                ],
                "publishedPorts":[{
                  "containerPort":"8080",
                  "hostPort":0,
                  "protocol":"tcp",
                  "hostAddress":"127.0.0.1"
                }],
                "networks":[{
                  "network":"bridge",
                  "options":{"aliases":["workspace"]}
                }],
                "creationDate":"2026-07-26T12:34:56.123Z",
                "hostname":"fixture-host",
                "useInit":true,
                "capAdd":["SYS_PTRACE"],
                "capDrop":["NET_RAW"],
                "unconfinedSystemPaths":true
              },
              "status":{
                "state":"'"$cstate"'",
                "exitCode":17,
                "networks":[{
                  "network":"bridge",
                  "ipv4Address":"192.0.2.10/24"
                }]
              }
            }]'
            ;;
          "image list")
            if [ -f \(images) ]; then
              cat \(images)
              exit 0
            fi
            printf '%s\\n' '[{
              "id":"abc123",
              "configuration":{
                "name":"fixture:latest",
                "descriptor":{
                  "mediaType":"application/vnd.oci.image.index.v1+json",
                  "digest":"sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
                  "size":123
                },
                "creationDate":"2026-07-26T12:34:56Z"
              },
              "variants":[
                {
                  "platform":{"architecture":"amd64","os":"linux","variant":"v3"},
                  "size":1
                },
                {
                  "platform":{"architecture":"arm64","os":"linux","variant":"v8"},
                  "size":12345,
                  "config":{"config":{
                    "User":"vscode",
                    "Env":["A=1"],
                    "Entrypoint":["/bin/sh"],
                    "Cmd":["sleep","infinity"],
                    "Labels":{"fixture":"yes"}
                  }}
                }
              ]
            }]'
            ;;
          "network list")
            printf '%s\\n' '[{
              "id":"network-id",
              "configuration":{
                "name":"fixture-network",
                "labels":{"fixture":"yes"},
                "plugin":"bridge",
                "mode":"isolated",
                "creationDate":"2026-07-26T12:34:56Z"
              }
            }]'
            ;;
          "volume list")
            printf '%s\\n' '[
              {"configuration":{
                "name":"fixture-volume",
                "labels":{"fixture":"yes"},
                "driver":"local",
                "source":"/var/lib/fixture",
                "creationDate":"2026-07-26T12:34:56Z"
              }},
              {"configuration":{
                "name":"buildx_buildkit_fixture_state",
                "labels":{"buildx":"yes"},
                "driver":"local",
                "source":"/native/buildkit",
                "creationDate":"2026-07-26T12:34:57Z"
              }}
            ]'
            ;;
          "logs "*)
            printf '%s\\n' 'log-output'
            printf '%s\\n' 'log-error' >&2
            if [ "$mode" = follow-logs ]; then
              trap 'printf "%s\\n" logs-terminated >> "$LOG"; exit 0' TERM
              printf '%s\\n' logs-follow-ready >> "$LOG"
              while :; do sleep 1; done
            fi
            ;;
          "exec "*)
            if [ "${6-}" = devcontainer-stat ]; then
              printf '%s\\n' '81a4' '6' '1789380000'
            else
              printf '%s\\n' 'exec-output'
            fi
            ;;
          "image pull")
            printf '%s\\n' 'pull-progress'
            ;;
          "image load")
            test -f "$4"
            printf '%s\\n' 'load-progress'
            ;;
          "build --file")
            if grep -q '^[[:space:]]*COPY . /tmp/build-features/$' "$3"; then
              for context in "$@"; do :; done
              test "$context" = "$(dirname "$3")"
              test -f "$(dirname "$3")/common-utils_0/devcontainer-features-install.sh"
              test ! -e "$(dirname "$3")/context.tar"
              printf '%s\n' direct-feature-copy-context >> "$LOG"
            fi
            printf '%s\\n' 'build-progress'
            if [ "$mode" = build-failure ]; then
              printf '%s\\n' 'build command failed' >&2
              exit 17
            fi
            ;;
          "start fixture")
            if [ "$mode" = archive-state-poll ]; then
              printf '%s' running > "$ARCHIVE_NEXT_STATE"
            elif [ "$state" = created ]; then
              sleep 0.1
              printf '%s' running > "$STATE"
            fi
            ;;
          "start --attach")
            if [ "$mode" = attached-delayed-running ]; then
              sleep 0.1
              printf '%s' running > "$STATE"
            fi
            if [ "$mode" = attached-fast-failure ]; then
              printf '%s' stopped > "$STATE"
              exit 7
            fi
            cat
            ;;
          "stop --time")
            if [ "$4" = fixture ]; then
              if [ "$mode" = archive-state-poll ]; then
                printf '%s' stopped > "$ARCHIVE_NEXT_STATE"
              else
                printf '%s' stopped > "$STATE"
              fi
            fi
            ;;
          "delete --force")
            if [ "$mode" = fail-delete-once ]; then
              printf '%s' normal > "$MODE"
              printf '%s\n' 'transient delete failure' >&2
              exit 42
            fi
            ;;
          "cp "*)
            case "$2" in
              *:*)
                printf '%s' 'copied' > "$3"
                ;;
            esac
            ;;
          "echo-session ")
            input=$(cat)
            printf '%s' "$input"
            printf '%s' 'session-error' >&2
            ;;
          "cat-session ")
            cat
            ;;
          "sleep-session ")
            sleep 5
            ;;
        esac
        """
    }

    private func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
