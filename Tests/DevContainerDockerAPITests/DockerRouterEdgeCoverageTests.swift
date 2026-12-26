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
@testable import DevContainerDockerAPI
import DevContainerModel
import DevContainerState
import DevContainerTestStorage
import DevContainerTestSupport
import Foundation
import Testing

private struct EdgeFixture {
    let runtime: InMemoryRuntime
    let router: DockerRouter
    let context: RuntimeRequestContext
    let identifier: String
}

private func makeEdgeFixture(name: String = "edge") async throws -> EdgeFixture {
    let runtime = InMemoryRuntime()
    let context = RuntimeRequestContext()
    await runtime.seedImage(
        ImageSnapshot(
            id: "sha256:edge",
            references: ["edge:latest"],
            createdAt: Date(),
            size: 1
        )
    )
    let container = try await runtime.createContainer(
        spec: ContainerSpec(name: name, image: "edge:latest"),
        context: context
    )
    return EdgeFixture(
        runtime: runtime,
        router: DockerRouter(runtime: runtime),
        context: context,
        identifier: container.dockerID.rawValue
    )
}

@Test
// swiftlint:disable:next function_body_length
func `auto removed container releases resource and empty project claim`() async throws {
    let directory = TestStorage.temporaryDirectory
        .appendingPathComponent(
            "devcontainer-router-auto-remove-\(UUID().uuidString)",
            isDirectory: true
        )
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try SQLiteStateStore(
        path: directory.appendingPathComponent("state.sqlite")
    )
    let runtime = InMemoryRuntime()
    await runtime.seedImage(
        ImageSnapshot(
            id: "sha256:auto-remove",
            references: ["fixture:latest"],
            createdAt: Date(timeIntervalSince1970: 1),
            size: 1
        )
    )
    let router = DockerRouter(
        runtime: runtime,
        coordinator: ProjectCoordinator(store: store)
    )
    let body = try JSONSerialization.data(
        withJSONObject: [
            "Image": "fixture:latest",
            "HostConfig": ["AutoRemove": true]
        ]
    )
    let created = await router.respond(
        to: DockerHTTPRequest(
            method: .post,
            target: "/containers/create?name=auto-remove",
            body: body
        )
    )
    let object = try #require(
        JSONSerialization.jsonObject(
            with: responseBytes(created)
        ) as? [String: Any]
    )
    let id = try #require(object["Id"] as? String)
    let project = try #require(await store.listProjects().first)
    #expect(try await store.resources(project: project.key).count == 1)

    let response = await router.respond(
        to: DockerHTTPRequest(
            method: .post,
            target: "/containers/\(id)/wait"
        )
    )
    _ = try await responseStreamBytes(response)

    #expect(try await store.resources(project: project.key).isEmpty)
    #expect(try await store.listProjects().isEmpty)
}

@Test
func `request and lifecycle edge routes retain Docker semantics`() async throws {
    let fixture = try await makeEdgeFixture()
    #expect(
        DockerHTTPRequest(
            method: .get,
            target: "/_ping",
            headers: ["x-fixture": "present"]
        ).header("X-Fixture") == "present"
    )
    #expect(
        await fixture.router.respond(
            to: DockerHTTPRequest(
                method: .get,
                target: "/containers/json?all=1&filters=%7B%22label%22:%5B%22missing%3Dvalue%22%5D%7D"
            )
        ).status == 200
    )
    #expect(
        await fixture.router.respond(
            to: DockerHTTPRequest(method: .post, target: "/containers/\(fixture.identifier)/start")
        ).status == 204
    )
    #expect(
        await fixture.router.respond(
            to: DockerHTTPRequest(method: .post, target: "/containers/\(fixture.identifier)/restart?t=1")
        ).status == 204
    )
    #expect(
        await fixture.router.respond(
            to: DockerHTTPRequest(method: .get, target: "/containers/\(fixture.identifier)/unknown")
        ).status == 404
    )
}

@Test
func `archive and exec edge routes reject incomplete requests`() async throws {
    let fixture = try await makeEdgeFixture()
    let requests = [
        DockerHTTPRequest(method: .head, target: "/containers/\(fixture.identifier)/archive"),
        DockerHTTPRequest(method: .put, target: "/containers/\(fixture.identifier)/archive")
    ]
    for request in requests {
        #expect(await fixture.router.respond(to: request).status == 400)
    }
    #expect(
        await fixture.router.respond(
            to: DockerHTTPRequest(
                method: .post,
                target: "/exec/missing/resize?w=80&h=24"
            )
        ).status == 409
    )
}

@Test
func `network routes create and delete local networks`() async throws {
    let fixture = try await makeEdgeFixture()
    let body = try JSONSerialization.data(withJSONObject: ["Name": "edge-network"])
    let created = await fixture.router.respond(
        to: DockerHTTPRequest(method: .post, target: "/networks/create", body: body)
    )
    let object = try JSONSerialization.jsonObject(with: responseBytes(created)) as? [String: Any]
    let identifier = try #require(object?["Id"] as? String)
    #expect(
        await fixture.router.respond(
            to: DockerHTTPRequest(method: .delete, target: "/networks/\(identifier)")
        ).status == 204
    )
}

@Test
func `container creation rejects invalid bind port and mount forms`() async throws {
    let fixture = try await makeEdgeFixture()
    let invalidBind = try JSONSerialization.data(
        withJSONObject: ["Image": "edge:latest", "HostConfig": ["Binds": ["missing-colon"]]]
    )
    let invalidPort = try JSONSerialization.data(
        withJSONObject: ["Image": "edge:latest", "HostConfig": ["PortBindings": ["invalid/tcp": []]]]
    )
    let nonnumericHostPort = try JSONSerialization.data(
        withJSONObject: [
            "Image": "edge:latest",
            "HostConfig": ["PortBindings": ["8080/tcp": [["HostPort": "abc"]]]]
        ]
    )
    let oversizedHostPort = try JSONSerialization.data(
        withJSONObject: [
            "Image": "edge:latest",
            "HostConfig": ["PortBindings": ["8080/tcp": [["HostPort": "70000"]]]]
        ]
    )
    let invalidMount = try JSONSerialization.data(
        withJSONObject: [
            "Image": "edge:latest",
            "Mounts": [["Type": "unknown", "Target": "/workspace"]]
        ]
    )
    for (body, expectedStatus) in [
        (invalidBind, 400),
        (invalidPort, 400),
        (nonnumericHostPort, 400),
        (oversizedHostPort, 400),
        (invalidMount, 501)
    ] {
        let response = await fixture.router.respond(
            to: DockerHTTPRequest(method: .post, target: "/containers/create", body: body)
        )
        #expect(response.status == expectedStatus)
    }
}

@Test(arguments: ["", "json-file"])
func `inspection advertises only retained effective logging policy`(_ driver: String) async throws {
    let fixture = try await makeEdgeFixture()
    let body = try JSONSerialization.data(withJSONObject: [
        "Image": "edge:latest", "HostConfig": ["LogConfig": ["Type": driver, "Config": [:]]]
    ])
    let response = await fixture.router.respond(to: .init(method: .post, target: "/containers/create", body: body))
    #expect(response.status == 201)
    let created = try #require(JSONSerialization.jsonObject(with: responseBytes(response)) as? [String: Any])
    let id = try #require(created["Id"] as? String)
    let inspection = await fixture.router.respond(to: .init(method: .get, target: "/containers/\(id)/json"))
    #expect(inspection.status == 200)
    let data = try #require(JSONSerialization.jsonObject(with: responseBytes(inspection)) as? [String: Any])
    let host = try #require(data["HostConfig"] as? [String: Any])
    if driver.isEmpty {
        // This fake has no provider default. Missing authority remains absent.
        #expect(host["LogConfig"] == nil)
        return
    }
    let log = try #require(host["LogConfig"] as? [String: Any])
    #expect(log["Type"] as? String == "json-file")
    #expect((log["Config"] as? [String: String]) == [:])
}

@Test
// swiftlint:disable:next function_body_length
func `container creation rejects host Docker sockets before side effects`() async throws {
    let fixture = try await makeEdgeFixture()
    let socketDirectory = FileManager.default.temporaryDirectory
        .appendingPathComponent("devcontainer-docker-socket-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: socketDirectory) }
    try FileManager.default.createDirectory(
        at: socketDirectory,
        withIntermediateDirectories: false
    )
    let socket = socketDirectory.appendingPathComponent("docker.sock")
    #expect(FileManager.default.createFile(atPath: socket.path, contents: Data()))
    let alias = socketDirectory.appendingPathComponent("runtime.sock")
    try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: socket)
    let requests: [[String: Any]] = [
        [
            "Image": "edge:latest",
            "HostConfig": ["Binds": ["/var/run/docker.sock:/var/run/docker.sock"]]
        ],
        [
            "Image": "edge:latest",
            "Mounts": [[
                "Type": "bind",
                "Source": "/Users/example/.docker/run/docker.raw.sock",
                "Target": "/var/run/docker.sock"
            ]]
        ],
        [
            "Image": "edge:latest",
            "Mounts": [[
                "Type": "bind",
                "Source": alias.path,
                "Target": "/runtime.sock"
            ]]
        ],
        [
            "Image": "edge:latest",
            "Mounts": [[
                "Type": "bind",
                "Source": socketDirectory.path,
                "Target": "/host-run"
            ]]
        ]
    ]
    for request in requests {
        let body = try JSONSerialization.data(withJSONObject: request)
        let response = await fixture.router.respond(
            to: DockerHTTPRequest(method: .post, target: "/containers/create", body: body)
        )
        #expect(response.status == 501)
    }
    #expect(
        await fixture.runtime.listContainers(
            all: true,
            labels: [:],
            context: fixture.context
        ).count == 1
    )
}

@Test
// swiftlint:disable:next function_body_length
func `container creation rejects every unsupported root and host field`() async throws {
    let fixture = try await makeEdgeFixture()
    let requests: [[String: Any]] = [
        ["Image": "edge:latest", "Domainname": "example.test"],
        ["Image": "edge:latest", "ArgsEscaped": true],
        ["Image": "edge:latest", "MacAddress": "02:00:00:00:00:01"],
        ["Image": "edge:latest", "NetworkDisabled": true],
        ["Image": "edge:latest", "OnBuild": ["RUN true"]],
        ["Image": "edge:latest", "Shell": ["/bin/sh"]],
        ["Image": "edge:latest", "StopTimeout": -1],
        ["Image": "edge:latest", "HostConfig": ["CpuShares": 1]],
        ["Image": "edge:latest", "HostConfig": ["CpusetCpus": "0"]],
        ["Image": "edge:latest", "HostConfig": ["CpusetMems": "0"]],
        ["Image": "edge:latest", "HostConfig": ["DeviceRequests": [["Count": -1]]]],
        ["Image": "edge:latest", "HostConfig": ["Devices": [["PathOnHost": "/dev/null"]]]],
        ["Image": "edge:latest", "HostConfig": ["BlkioWeight": 1]],
        ["Image": "edge:latest", "HostConfig": ["BlkioDeviceWriteIOps": [[:]]]],
        ["Image": "edge:latest", "HostConfig": ["LogConfig": ["Type": "local"]]],
        ["Image": "edge:latest", "HostConfig": ["LogConfig": ["Type": "json-file", "Config": ["max-size": "1m"]]]],
        ["Image": "edge:latest", "HostConfig": ["MemorySwappiness": 0]],
        ["Image": "edge:latest", "HostConfig": ["IOMaximumBandwidth": 1]],
        ["Image": "edge:latest", "HostConfig": ["IOMaximumIOps": 1]],
        ["Image": "edge:latest", "HostConfig": ["PublishAllPorts": true]],
        ["Image": "edge:latest", "HostConfig": ["OomKillDisable": true]],
        ["Image": "edge:latest", "HostConfig": ["OomScoreAdj": 1]],
        ["Image": "edge:latest", "HostConfig": ["VolumesFrom": ["fixture"]]],
        ["Image": "edge:latest", "HostConfig": ["Annotations": ["test": "value"]]],
        ["Image": "edge:latest", "HostConfig": ["Tmpfs": ["/tmp": "size=1m"]]],
        ["Image": "edge:latest", "HostConfig": ["Cgroup": "test"]],
        ["Image": "edge:latest", "HostConfig": ["VolumeDriver": "local"]],
        ["Image": "edge:latest", "HostConfig": [
            "Ulimits": [["Name": "nofile", "Soft": 1024, "Hard": 1024]]
        ]],
        ["Image": "edge:latest", "HostConfig": ["IpcMode": "private"]],
        ["Image": "edge:latest", "HostConfig": ["CgroupnsMode": "host"]],
        ["Image": "edge:latest", "HostConfig": ["RestartPolicy": ["Name": "always"]]],
        ["Image": "edge:latest", "Mounts": [[
            "Type": "bind", "Source": "/tmp", "Target": "/work",
            "Consistency": "future"
        ]]],
        ["Image": "edge:latest", "Mounts": [[
            "Type": "bind", "Source": "/tmp", "Target": "/work",
            "BindOptions": ["ReadOnlyForceRecursive": true]
        ]]],
        ["Image": "edge:latest", "Mounts": [[
            "Type": "volume", "Source": "fixture", "Target": "/work",
            "VolumeOptions": ["DriverConfig": ["Name": "local"]]
        ]]],
        ["Image": "edge:latest", "Mounts": [[
            "Type": "tmpfs", "Target": "/tmp",
            "TmpfsOptions": ["Mode": 493]
        ]]],
        ["Image": "edge:latest", "NetworkingConfig": ["EndpointsConfig": [
            "edge": ["Links": ["fixture"]]
        ]]],
        ["Image": "edge:latest", "NetworkingConfig": ["EndpointsConfig": [
            "edge": ["IPAMConfig": ["LinkLocalIPs": ["169.254.1.1"]]]
        ]]],
        ["Image": "edge:latest", "NetworkingConfig": ["EndpointsConfig": [
            "edge": ["MacAddress": "02:00:00:00:00:01"]
        ]]],
        ["Image": "edge:latest", "NetworkingConfig": ["EndpointsConfig": [
            "edge": ["DriverOpts": ["test": "value"]]
        ]]],
        ["Image": "edge:latest", "NetworkingConfig": ["EndpointsConfig": [
            "edge": ["GwPriority": 1]
        ]]],
        ["Image": "edge:latest", "NetworkingConfig": ["EndpointsConfig": [
            "edge": ["GlobalIPv6Address": "2001:db8::2"]
        ]]],
        ["Image": "edge:latest", "NetworkingConfig": ["EndpointsConfig": [
            "edge": ["IPPrefixLen": 24]
        ]]],
        ["Image": "edge:latest", "NetworkingConfig": ["EndpointsConfig": [
            "edge": ["GlobalIPv6PrefixLen": 64]
        ]]],
        ["Image": "edge:latest", "NetworkingConfig": ["EndpointsConfig": [
            "edge": ["DNSNames": ["fixture"]]
        ]]]
    ]

    #expect(!fixture.router.labelsMatch(["present": "value"], expected: ["missing": ""]))
    for object in requests {
        let body = try JSONSerialization.data(withJSONObject: object)
        let response = await fixture.router.respond(
            to: DockerHTTPRequest(
                method: .post,
                target: "/containers/create",
                body: body
            )
        )
        #expect(response.status == 501)
        let decoded = try JSONDecoder().decode(
            DockerCreateContainerRequest.self,
            from: body
        )
        #expect(throws: DevContainerError.self) {
            try fixture.router.validateCreateContainerRequest(decoded)
        }
    }
}

@Test
// swiftlint:disable:next function_body_length
func `network and volume creation reject unsupported Docker fields`() async throws {
    let fixture = try await makeEdgeFixture()
    let networkRequests: [[String: Any]] = [
        ["Name": "edge", "Options": ["test": "value"]],
        ["Name": "edge", "IPAM": ["Config": [["Subnet": "192.0.2.0/24"]]]],
        ["Name": "edge", "EnableIPv4": false],
        ["Name": "edge", "EnableIPv6": true],
        ["Name": "edge", "Attachable": true],
        ["Name": "edge", "Ingress": true],
        ["Name": "edge", "ConfigOnly": true],
        ["Name": "edge", "ConfigFrom": ["Network": "source"]],
        ["Name": "edge", "Scope": "swarm"]
    ]
    for object in networkRequests {
        let body = try JSONSerialization.data(withJSONObject: object)
        let response = await fixture.router.respond(
            to: DockerHTTPRequest(
                method: .post,
                target: "/networks/create",
                body: body
            )
        )
        #expect(response.status == 501)
        let decoded = try JSONDecoder().decode(
            DockerNetworkCreateRequest.self,
            from: body
        )
        #expect(throws: DevContainerError.self) {
            try fixture.router.validateNetworkCreateRequest(decoded)
        }
    }

    for object: [String: Any] in [
        ["Name": "edge", "DriverOpts": ["test": "value"]],
        ["Name": "edge", "ClusterVolumeSpec": [:]]
    ] {
        let body = try JSONSerialization.data(withJSONObject: object)
        let response = await fixture.router.respond(
            to: DockerHTTPRequest(
                method: .post,
                target: "/volumes/create",
                body: body
            )
        )
        #expect(response.status == 501)
        let decoded = try JSONDecoder().decode(
            DockerVolumeCreateRequest.self,
            from: body
        )
        #expect(throws: DevContainerError.self) {
            try fixture.router.validateVolumeCreateRequest(decoded)
        }
    }
}

@Test
func `container inspect accepts empty port bindings and sorted aliases`() async throws {
    let fixture = try await makeEdgeFixture()
    _ = try await fixture.runtime.createNetwork(
        spec: NetworkSpec(name: "edge-network"), context: RuntimeRequestContext()
    )
    let body = try JSONSerialization.data(
        withJSONObject: [
            "Image": "edge:latest",
            "HostConfig": ["PortBindings": ["8080/tcp": []]],
            "NetworkingConfig": [
                "EndpointsConfig": ["edge-network": ["Aliases": ["zeta", "alpha"]]]
            ]
        ]
    )
    let created = await fixture.router.respond(
        to: DockerHTTPRequest(method: .post, target: "/containers/create?name=configured", body: body)
    )
    #expect(created.status == 201)
    let object = try JSONSerialization.jsonObject(with: responseBytes(created)) as? [String: Any]
    let identifier = try #require(object?["Id"] as? String)
    #expect(
        await fixture.router.respond(
            to: DockerHTTPRequest(method: .get, target: "/containers/\(identifier)/json")
        ).status == 200
    )
}

@Test
func `uncommon filter build and image identifiers are handled`() async throws {
    let fixture = try await makeEdgeFixture()
    let requests = [
        DockerHTTPRequest(
            method: .get,
            target: "/events?filters=%7B%22event%22:%7B%22create%22:1,%22start%22:0%7D%7D"
        ),
        DockerHTTPRequest(method: .post, target: "/build?buildargs=%5B%5D"),
        DockerHTTPRequest(method: .post, target: "/images/edge/not-tag?repo=fixture"),
        DockerHTTPRequest(method: .delete, target: "/images/edge/extra"),
        DockerHTTPRequest(method: .delete, target: "/images/")
    ]
    for request in requests {
        let response = await fixture.router.respond(to: request)
        if request.target.hasPrefix("/events") {
            #expect(response.status == 200)
            _ = try await responseStreamBytes(response)
        } else {
            #expect([400, 404].contains(response.status))
        }
    }
}

@Test
func `wait until removed completes after runtime removal`() async throws {
    let fixture = try await makeEdgeFixture()
    try await fixture.runtime.startContainer(id: fixture.identifier, context: fixture.context)
    try await fixture.runtime.stopContainer(
        id: fixture.identifier,
        timeout: nil,
        context: fixture.context
    )
    let wait = await fixture.router.respond(
        to: DockerHTTPRequest(
            method: .post,
            target: "/containers/\(fixture.identifier)/wait?condition=removed"
        )
    )
    let removal = Task {
        try await Task.sleep(for: .milliseconds(50))
        try await fixture.runtime.removeContainer(
            id: fixture.identifier,
            force: true,
            context: fixture.context
        )
    }
    _ = try await responseStreamBytes(wait)
    try await removal.value
}

@Test
func `in memory runtime secondary negative paths are deterministic`() async throws {
    let fixture = try await makeEdgeFixture()
    let missing = ExecID(rawValue: "missing")
    await #expect(throws: DevContainerError.self) {
        _ = try await fixture.runtime.startExec(id: missing, context: fixture.context)
    }
    await #expect(throws: DevContainerError.self) {
        _ = try await fixture.runtime.inspectExec(id: missing, context: fixture.context)
    }
    await #expect(throws: DevContainerError.self) {
        _ = try await fixture.runtime.inspectVolume(name: "missing", context: fixture.context)
    }
    await #expect(throws: DevContainerError.self) {
        try await fixture.runtime.removeVolume(name: "missing", force: false, context: fixture.context)
    }
}

@Test
func `in memory runtime reuses volumes and resolves container names`() async throws {
    let fixture = try await makeEdgeFixture()
    let volume = await fixture.runtime.createVolume(
        spec: VolumeSpec(name: "fixture"),
        context: fixture.context
    )
    #expect(
        await fixture.runtime.createVolume(
            spec: VolumeSpec(name: "fixture"),
            context: fixture.context
        ) == volume
    )
    #expect(
        try await fixture.runtime.inspectContainer(
            id: "edge",
            context: fixture.context
        ).dockerID.rawValue == fixture.identifier
    )
}

@Test
func `health registry accepts a missing container start time`() async {
    let registry = ContainerHealthRegistry()
    let now = Date(timeIntervalSince1970: 1000)
    let check = ContainerHealthcheck(test: ["CMD", "true"])
    guard case let .check(reservation) = await registry.decision(
        id: "nil-start",
        startedAt: nil,
        healthcheck: check,
        now: now
    ) else {
        Issue.record("a missing start time must permit the first check")
        return
    }
    let health = await registry.record(
        id: "nil-start",
        startedAt: nil,
        reservation: reservation,
        healthcheck: check,
        observation: ContainerHealthObservation(
            exitCode: 0,
            started: now,
            ended: now
        )
    )
    #expect(health?.status == "healthy")
}

@Test
func `container health inspect reuses a fresh cached observation`() async throws {
    let fixture = try await makeEdgeFixture()
    let body = try JSONSerialization.data(
        withJSONObject: [
            "Image": "edge:latest",
            "Healthcheck": [
                "Test": ["CMD", "true"],
                "Interval": 10_000_000_000
            ]
        ]
    )
    let created = await fixture.router.respond(
        to: DockerHTTPRequest(
            method: .post,
            target: "/containers/create?name=health-cache",
            body: body
        )
    )
    let object = try JSONSerialization.jsonObject(with: responseBytes(created)) as? [String: Any]
    let identifier = try #require(object?["Id"] as? String)
    #expect(
        await fixture.router.respond(
            to: DockerHTTPRequest(method: .post, target: "/containers/\(identifier)/start")
        ).status == 204
    )
    for _ in 0 ..< 2 {
        #expect(
            await fixture.router.respond(
                to: DockerHTTPRequest(method: .get, target: "/containers/\(identifier)/json")
            ).status == 200
        )
    }
}

private func responseBytes(_ response: DockerHTTPResponse) throws -> Data {
    guard case let .bytes(data) = response.body else {
        throw DevContainerError(.invalidRequest, message: "expected byte response")
    }
    return data
}

private func responseStreamBytes(_ response: DockerHTTPResponse) async throws -> Data {
    guard case let .stream(stream) = response.body else {
        throw DevContainerError(.invalidRequest, message: "expected stream response")
    }
    var result = Data()
    for try await data in stream {
        result.append(data)
    }
    return result
}
