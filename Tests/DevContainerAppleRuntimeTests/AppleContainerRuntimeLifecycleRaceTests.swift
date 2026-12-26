//===----------------------------------------------------------------------===//
// Copyright 2026 devcontainer project authors.
// Licensed under the Apache License, Version 2.0.
//===----------------------------------------------------------------------===//

@testable import DevContainerAppleRuntime
import DevContainerModel
import DevContainerRuntimeSPI
import Foundation
import Testing

@Suite(.serialized)
struct AppleContainerRuntimeLifecycleRaceTests {
    @Test
    func `restart waits for an in-flight start then executes`() async throws {
        let fixture = try FakeAppleCLI()
        try fixture.setState("created")
        let runtime = try fixture.runtime()
        let context = RuntimeRequestContext()

        async let start: Void = runtime.startContainer(
            id: "fixture",
            context: context
        )
        let deadline = ContinuousClock.now + .seconds(10)
        while !((try? fixture.log()) ?? "").contains("start fixture"),
              ContinuousClock.now < deadline
        {
            let clock = ContinuousClock()
            try await clock.sleep(until: clock.now.advanced(by: .milliseconds(5)))
        }
        #expect(try fixture.log().contains("start fixture"))
        try await runtime.restartContainer(
            id: "fixture",
            timeout: nil,
            context: context
        )
        try await start

        let lifecycleCommands = try fixture.log().split(separator: "\n")
            .filter { $0 == "start fixture" || $0 == "restart fixture" }
        #expect(lifecycleCommands == ["start fixture", "restart fixture"])
    }

    @Test
    func `automatic removal does not delete a restarted generation`() async throws {
        let fixture = try FakeAppleCLI()
        let runtime = try fixture.runtime()
        let context = RuntimeRequestContext()
        let container = try await runtime.createContainer(
            spec: ContainerSpec(
                name: "fixture",
                image: "fixture:latest",
                autoRemove: true
            ),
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

        try fixture.setState("running")
        let clock = ContinuousClock()
        try await clock.sleep(until: clock.now.advanced(by: .milliseconds(1100)))

        #expect(try !fixture.log().contains("delete --force fixture"))
    }

    @Test
    func `automatic removal does not delete a replaced stopped incarnation`() async throws {
        let fixture = try FakeAppleCLI()
        let runtime = try fixture.runtime()
        _ = try await runtime.createContainer(
            spec: ContainerSpec(
                name: "fixture",
                image: "fixture:latest",
                autoRemove: true
            ),
            context: RuntimeRequestContext()
        )
        try fixture.setMode("recreated-stopped")

        await runtime.scheduleAutomaticRemoval(id: "fixture")
        await runtime.waitForTestAutomaticRemoval(id: "fixture")

        #expect(try !fixture.log().contains("delete --force fixture"))
    }

    @Test(arguments: ["fail-list-once", "fail-delete-once"])
    func `automatic removal recovers from a transient native failure`(
        mode: String
    ) async throws {
        let fixture = try FakeAppleCLI()
        try fixture.setState("stopped")
        let runtime = try fixture.runtime()
        try fixture.setMode(mode)

        await runtime.scheduleAutomaticRemoval(id: "fixture")
        await runtime.waitForTestAutomaticRemoval(id: "fixture")

        #expect(try fixture.log().contains("delete --force fixture"))
    }

    @Test
    func `automatic removal scheduling does not wait for native inventory`() async throws {
        let fixture = try FakeAppleCLI()
        try fixture.setState("stopped")
        try fixture.setMode("slow-list")
        let runtime = try fixture.runtime()
        let deadline = ContinuousClock.now + .milliseconds(200)

        await runtime.scheduleAutomaticRemoval(id: "fixture")

        #expect(ContinuousClock.now < deadline)
        await runtime.waitForTestAutomaticRemoval(id: "fixture")
        #expect(try fixture.log().contains("delete --force fixture"))
    }

    @Test
    func `automatic removal coalesces native and Docker aliases`() async throws {
        let fixture = try FakeAppleCLI()
        try fixture.setState("stopped")
        let runtime = try fixture.runtime()

        async let nativeRemoval: Void = runtime.scheduleAutomaticRemoval(id: "fixture")
        async let dockerRemoval: Void = runtime.scheduleAutomaticRemoval(id: "docker-fixture")
        _ = await (nativeRemoval, dockerRemoval)
        await runtime.waitForTestAutomaticRemoval(id: "fixture")

        let removals = try fixture.log().split(separator: "\n")
            .filter { $0 == "delete --force fixture" }
        #expect(removals.count == 1)
    }

    @Test
    func `automatic removal waits through an active restart`() async throws {
        let fixture = try FakeAppleCLI()
        try fixture.setState("stopped")
        let runtime = try fixture.runtime()
        let operation = Task {
            let clock = ContinuousClock()
            try await clock.sleep(until: clock.now.advanced(by: .seconds(5)))
        }
        await runtime.registerTestStartOperation(
            id: "fixture",
            operation: operation
        )

        await runtime.scheduleAutomaticRemoval(id: "fixture")
        let clock = ContinuousClock()
        try await clock.sleep(until: clock.now.advanced(by: .milliseconds(1100)))

        #expect(!((try? fixture.log()) ?? "").contains("delete --force fixture"))
        operation.cancel()
        await runtime.clearTestStartOperation(id: "fixture")
    }

    @Test
    func `restart rejects an active automatic removal fence`() async throws {
        let fixture = try FakeAppleCLI()
        let runtime = try fixture.runtime()
        await runtime.registerTestAutomaticRemoval(id: "fixture")

        await #expect(throws: DevContainerError.self) {
            try await runtime.restartContainer(
                id: "fixture",
                timeout: nil,
                context: RuntimeRequestContext()
            )
        }
        #expect(!((try? fixture.log()) ?? "").contains("restart fixture"))
        await runtime.clearTestAutomaticRemoval(id: "fixture")
    }

    @Test
    func `wait ignores an exit from the replaced process generation`() async throws {
        let fixture = try FakeAppleCLI()
        try fixture.setState("running")
        let runtime = try fixture.runtime()
        let initialInventoryCount = ((try? fixture.log()) ?? "")
            .components(separatedBy: "list --all").count
        let oldTask = Task {
            let clock = ContinuousClock()
            try await clock.sleep(until: clock.now.advanced(by: .milliseconds(500)))
            return AppleContainerRuntime.ContainerExit(
                code: 11,
                finishedAt: Date()
            )
        }
        await runtime.registerTestExitTask(id: "fixture", task: oldTask)

        async let result = runtime.waitContainer(
            id: "fixture",
            context: RuntimeRequestContext()
        )
        let deadline = ContinuousClock.now + .seconds(1)
        while ((try? fixture.log()) ?? "")
            .components(separatedBy: "list --all").count <= initialInventoryCount,
            ContinuousClock.now < deadline
        {
            let clock = ContinuousClock()
            try await clock.sleep(until: clock.now.advanced(by: .milliseconds(5)))
        }
        let clock = ContinuousClock()
        try await clock.sleep(until: clock.now.advanced(by: .milliseconds(20)))
        let newTask = Task {
            let clock = ContinuousClock()
            try await clock.sleep(until: clock.now.advanced(by: .milliseconds(700)))
            try fixture.setState("stopped")
            return AppleContainerRuntime.ContainerExit(
                code: 22,
                finishedAt: Date()
            )
        }
        await runtime.registerTestExitTask(id: "fixture", task: newTask)

        let exitCode = try await result
        #expect(exitCode == 22)
    }

    @Test
    func `wait does not return before native exit is observable`() async throws {
        let fixture = try FakeAppleCLI()
        try fixture.setState("running")
        let runtime = try fixture.runtime()
        let exit = AppleContainerRuntime.ContainerExit(code: 42, finishedAt: Date())
        await runtime.registerTestExitTask(id: "fixture", task: Task { exit })
        let completion = WaitCompletion()
        let waiting = Task {
            let code = try await runtime.waitContainer(id: "fixture", context: RuntimeRequestContext())
            await completion.finish()
            return code
        }
        defer { waiting.cancel() }
        let deadline = ContinuousClock.now + .seconds(5)
        while await runtime.containerExits["fixture"] == nil, ContinuousClock.now < deadline {
            let clock = ContinuousClock()
            try await clock.sleep(until: clock.now.advanced(by: .milliseconds(5)))
        }
        #expect(await runtime.containerExits["fixture"]?.code == 42)
        // Allow the old early-return path to finish while inventory still says running.
        let clock = ContinuousClock()
        try await clock.sleep(until: clock.now.advanced(by: .milliseconds(100)))
        #expect(await !completion.finished)
        try fixture.setState("stopped")
        #expect(try await waiting.value == 42)
        let snapshot = try await runtime.inspectContainer(id: "fixture", context: RuntimeRequestContext())
        #expect(snapshot.state == .stopped)
        #expect(snapshot.exitCode == 42)
        #expect(snapshot.finishedAt == exit.finishedAt)
    }

    @Test
    func `wait respects the deadline when native exit never becomes observable`() async throws {
        let fixture = try FakeAppleCLI()
        try fixture.setState("running")
        let runtime = try fixture.runtime()
        await runtime.registerTestExitTask(
            id: "fixture",
            task: Task { AppleContainerRuntime.ContainerExit(code: 42, finishedAt: Date()) }
        )
        let context = RuntimeRequestContext(deadline: Date().addingTimeInterval(0.3))
        do {
            _ = try await runtime.waitContainer(id: "fixture", context: context)
            Issue.record("wait returned before native teardown")
        } catch let error as DevContainerError {
            #expect(error.code == .deadlineExceeded)
        }
    }

    @Test
    func `wait retains observed exit when removal wins native reinspection`() async throws {
        let fixture = try FakeAppleCLI()
        try fixture.setState("running")
        let runtime = try fixture.runtime()
        await runtime.registerTestExitTask(
            id: "fixture",
            task: Task { AppleContainerRuntime.ContainerExit(code: 42, finishedAt: Date()) }
        )
        let waiting = Task {
            try await runtime.waitContainer(
                id: "fixture",
                context: RuntimeRequestContext(deadline: Date().addingTimeInterval(5))
            )
        }
        defer { waiting.cancel() }
        let deadline = ContinuousClock.now + .seconds(3)
        while await runtime.containerExits["fixture"] == nil, ContinuousClock.now < deadline {
            let clock = ContinuousClock()
            try await clock.sleep(until: clock.now.advanced(by: .milliseconds(5)))
        }
        #expect(await runtime.containerExits["fixture"]?.code == 42)
        // Model automatic removal winning the next native inventory read,
        // including its deletion of the runtime's cached lifecycle metadata.
        try fixture.setState("missing")
        await runtime.discardContainerState(id: "fixture", dockerID: "fixture")
        #expect(try await waiting.value == 42)
    }

    @Test
    func `handoff rejects a concurrent transient archive lifecycle`() async throws {
        let fixture = try FakeAppleCLI()
        try fixture.setState("created")
        try fixture.setMode("slow-list")
        let runtime = try fixture.runtime()
        let initialInventoryCount = ((try? fixture.log()) ?? "")
            .components(separatedBy: "list --all").count
        let handoff = Task {
            try await runtime.portableIdentityLifecycleHandoffContainers(
                resourceIDs: ["fixture"],
                providerFingerprint: "stock",
                context: RuntimeRequestContext()
            )
        }
        let deadline = ContinuousClock.now + .seconds(1)
        while ((try? fixture.log()) ?? "")
            .components(separatedBy: "list --all").count <= initialInventoryCount,
            ContinuousClock.now < deadline
        {
            let clock = ContinuousClock()
            try await clock.sleep(until: clock.now.advanced(by: .milliseconds(5)))
        }

        _ = try await runtime.copyArchiveFromContainer(
            id: "fixture",
            path: "/tmp/value",
            context: RuntimeRequestContext()
        )
        await #expect(throws: DevContainerError.self) {
            try await handoff.value
        }
    }

    @Test
    func `handoff rejects scheduled automatic removal`() async throws {
        let fixture = try FakeAppleCLI()
        try fixture.setState("stopped")
        let runtime = try fixture.runtime()
        await runtime.scheduleAutomaticRemoval(id: "fixture")

        await #expect(throws: DevContainerError.self) {
            try await runtime.portableIdentityLifecycleHandoffContainers(
                resourceIDs: ["fixture"],
                providerFingerprint: "stock",
                context: RuntimeRequestContext()
            )
        }
    }
}

private actor WaitCompletion {
    private(set) var finished = false

    func finish() {
        finished = true
    }
}

private extension AppleContainerRuntime {
    func registerTestStartOperation(
        id: String,
        operation: Task<Void, any Error>
    ) {
        containerStartOperations[id] = ContainerStartOperation(
            registration: UUID(),
            kind: .restart,
            task: operation
        )
    }

    func clearTestStartOperation(id: String) {
        containerStartOperations.removeValue(forKey: id)
    }

    func registerTestAutomaticRemoval(id: String) {
        automaticRemovalRegistrations[id] = UUID()
    }

    func clearTestAutomaticRemoval(id: String) {
        automaticRemovalRegistrations.removeValue(forKey: id)
    }

    func waitForTestAutomaticRemoval(id: String) async {
        while let task = automaticRemovalTasks[id] {
            await task.value
        }
    }

    func registerTestExitTask(
        id: String,
        task: Task<ContainerExit, any Error>
    ) {
        startedContainers.insert(id)
        containerExitTasks[id] = task
        containerExitRegistrations[id] = UUID()
    }
}
