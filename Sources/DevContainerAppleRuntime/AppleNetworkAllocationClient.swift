// Copyright 2026 devcontainer project authors. SPDX-License-Identifier: Apache-2.0

import ContainerNetworkClient
import ContainerResource
import ContainerXPC
import Foundation

protocol AppleNetworkAllocationClient: Sendable {
    func lookup(network: String, plugin: String, hostname: String) async throws -> Attachment?
}

struct LiveAppleNetworkAllocationClient: AppleNetworkAllocationClient {
    typealias Sender = @Sendable (String, XPCMessage) async throws -> XPCMessage
    private let send: Sender

    init(send: @escaping Sender = { service, request in
        let client = XPCClient(service: service)
        return try await client.send(request)
    }) {
        self.send = send
    }

    func lookup(network: String, plugin: String, hostname: String) async throws -> Attachment? {
        // Query this network's allocator, never the global cross-network DNS
        // service. Allocations exist after bootstrap, before the init process.
        #if DEVCONTAINER_ENHANCED_RUNTIME
            let prefix = ContainerServiceNamespace.current.networkServicePrefix
        #else
            let prefix = "com.apple.container.network"
        #endif
        let request = XPCMessage(route: NetworkRoutes.lookup.rawValue)
        // Apple 1.4.1 reads hostname; Apple 1.7.1 reads name. Both identify
        // the same allocation, so one request supports either server.
        request.set(key: "hostname", value: hostname)
        request.set(key: "name", value: hostname)
        let response = try await send("\(prefix).\(plugin).\(network)", request)
        if let data = response.dataNoCopy(key: "attachments") {
            return try JSONDecoder().decode([Attachment].self, from: data).first
        }
        guard let data = response.dataNoCopy(key: "attachment") else { return nil }
        return try JSONDecoder().decode(Attachment.self, from: data)
    }
}
