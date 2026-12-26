// Copyright 2026 devcontainer project authors. SPDX-License-Identifier: Apache-2.0

import ContainerXPC
@testable import DevContainerAppleRuntime
import Foundation
import Testing

struct AppleNetworkAllocationClientTests {
    private static let attachment = Data(
        #"{"network":"isolated","hostname":"app","address":"192.0.2.2/24","gateway":"192.0.2.1"}"#.utf8
    )

    @Test(arguments: ["hostname", "name"])
    func `lookup supports the legacy and current stock name fields`(_ field: String) async throws {
        let client = LiveAppleNetworkAllocationClient { service, request in
            #if DEVCONTAINER_ENHANCED_RUNTIME
                let configuredNamespace = ProcessInfo.processInfo.environment["CONTAINER_SERVICE_NAMESPACE"]
                let namespace = configuredNamespace ?? "com.apple.container"
            #else
                let namespace = "com.apple.container"
            #endif
            #expect(service == "\(namespace).network.bridge.isolated")
            #expect(request.string(key: XPCMessage.routeKey) == "com.apple.container.network/lookup")
            #expect(request.string(key: field) == "app")
            let response = XPCMessage(route: "reply")
            response.set(key: "attachment", value: Self.attachment)
            return response
        }
        let allocation = try await client.lookup(network: "isolated", plugin: "bridge", hostname: "app")
        #expect(allocation?.network == "isolated")
        #expect(allocation?.hostname == "app")
    }

    @Test(arguments: [false, true])
    func `lookup preserves an absent allocation`(_ plural: Bool) async throws {
        let client = LiveAppleNetworkAllocationClient { _, _ in
            let response = XPCMessage(route: "reply")
            if plural {
                response.set(key: "attachments", value: Data("[]".utf8))
            }
            return response
        }
        #expect(try await client.lookup(network: "isolated", plugin: "bridge", hostname: "app") == nil)
    }

    @Test func `lookup decodes the enhanced attachment list`() async throws {
        let client = LiveAppleNetworkAllocationClient { _, _ in
            let response = XPCMessage(route: "reply")
            response.set(key: "attachments", value: Data("[".utf8) + Self.attachment + Data("]".utf8))
            return response
        }
        let allocation = try await client.lookup(network: "isolated", plugin: "bridge", hostname: "app")
        #expect(allocation?.hostname == "app")
    }

    @Test(arguments: ["attachment", "attachments"])
    func `lookup rejects malformed allocation data`(_ field: String) async throws {
        let client = LiveAppleNetworkAllocationClient { _, _ in
            let response = XPCMessage(route: "reply")
            response.set(key: field, value: Data("{".utf8))
            return response
        }
        await #expect(throws: DecodingError.self) {
            _ = try await client.lookup(network: "isolated", plugin: "bridge", hostname: "app")
        }
    }

    @Test func `lookup propagates a transport failure`() async throws {
        let client = LiveAppleNetworkAllocationClient { _, _ in throw CancellationError() }
        await #expect(throws: CancellationError.self) {
            _ = try await client.lookup(network: "isolated", plugin: "bridge", hostname: "app")
        }
    }
}
