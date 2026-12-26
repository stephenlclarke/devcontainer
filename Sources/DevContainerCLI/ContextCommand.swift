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

import ArgumentParser
import DevContainerCore

struct ContextCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "context",
        abstract: "Print explicit compatibility endpoint configuration"
    )

    @Option(name: .long, help: "Engine Unix socket.")
    var socket: String?

    @Option(name: .long, help: "Configuration file path.")
    var config: String?

    @Option(name: .long, help: "Output format: shell or value.")
    var format = "shell"

    func run() throws {
        try print(renderedOutput())
    }

    func renderedOutput() throws -> String {
        let selection = try DevContainerRuntimeSelectionResolver.resolve(
            configuration: config,
            socket: socket
        )
        let endpoint = "unix://\(selection.socket)"
        switch format {
        case "shell":
            return "export DOCKER_HOST='\(endpoint.replacingOccurrences(of: "'", with: "'\\''"))'"
        case "value":
            return endpoint
        default:
            throw ValidationError("unsupported format \(format); expected shell or value")
        }
    }
}
