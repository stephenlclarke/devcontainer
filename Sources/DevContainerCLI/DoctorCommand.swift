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
import Darwin
import DevContainerCore
import DevContainerModel
import DevContainerProcess
import Foundation

struct DoctorCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "doctor",
        abstract: "Validate the local Apple runtime and compatibility endpoint",
        discussion: "External probes have a five-second deadline and reap owned processes on cancellation. "
            + "The engine socket check validates file ownership, type and permissions, not HTTP responsiveness. "
            + "Success means local prerequisite checks passed. "
            + "Runtime compatibility and release qualification are not assessed."
    )

    @Option(name: .long, help: "Apple container executable.")
    var container: String?

    @Option(name: .long, help: "Engine Unix socket.")
    var socket: String?

    @Option(name: .long, help: "Configuration file path.")
    var config: String?

    @Option(name: .long, help: "Optional container-compose executable.")
    var compose: String?

    @Option(name: .long, help: "Output format: pretty or json.")
    var format = "pretty"

    mutating func run() async throws {
        guard format == "pretty" || format == "json" else {
            throw ValidationError("unsupported format \(format); expected pretty or json")
        }
        let report = try await report()
        try write(report)
        if !report.ready {
            throw ExitCode.failure
        }
    }

    func report(probeTimeout: TimeInterval = 5) async throws -> DoctorReport {
        guard probeTimeout.isFinite, probeTimeout > 0 else {
            throw ValidationError("diagnostic probe timeout must be finite and positive")
        }
        let selection = try DevContainerRuntimeSelectionResolver.resolve(
            configuration: config,
            containerExecutable: container,
            socket: socket
        )
        let checks = await checks(
            container: selection.containerExecutable,
            socket: selection.socket,
            probeTimeout: probeTimeout
        )
        return DoctorReport(
            build: DevContainerProject.buildInfo,
            checks: checks,
            ready: checks.allSatisfy { $0.status != .fail },
            scope: "local-prerequisites",
            runtimeQualification: "not-assessed"
        )
    }

    private func checks(container: String, socket: String, probeTimeout: TimeInterval) async -> [DoctorCheck] {
        var checks: [DoctorCheck] = []
        let architecture = machineArchitecture()
        checks.append(
            DoctorCheck(
                name: "architecture",
                status: architecture == "arm64" ? .pass : .fail,
                detail: architecture
            )
        )

        let containerURL = URL(fileURLWithPath: container).standardizedFileURL
        let executable = FileManager.default.isExecutableFile(atPath: containerURL.path)
        checks.append(
            DoctorCheck(
                name: "container-executable",
                status: executable ? .pass : .fail,
                detail: containerURL.path
            )
        )
        if executable {
            await checks.append(commandCheck(
                name: "container-version",
                executable: containerURL,
                arguments: ["system", "version", "--format", "json"],
                timeout: probeTimeout
            ))
            await checks.append(commandCheck(
                name: "container-service",
                executable: containerURL,
                arguments: ["system", "status"],
                timeout: probeTimeout
            ))
        }

        checks.append(socketCheck(path: socket))

        if let compose {
            let composeURL = URL(fileURLWithPath: compose).standardizedFileURL
            await checks.append(commandCheck(
                name: "container-compose",
                executable: composeURL,
                arguments: ["version", "--format", "json"],
                timeout: probeTimeout
            ))
        }
        return checks
    }

    private func write(_ report: DoctorReport) throws {
        switch format {
        case "pretty":
            for check in report.checks {
                print("[\(check.status.rawValue.uppercased())] \(check.name): \(check.detail)")
            }
            print(report.ready ? "Local prerequisite checks passed" : "Local prerequisite checks failed")
            print("Runtime compatibility and release qualification were not assessed.")
        case "json":
            try FileHandle.standardOutput.write(JSONEncoder.pretty.encode(report))
            FileHandle.standardOutput.write(Data("\n".utf8))
        default:
            throw ValidationError("unsupported format \(format); expected pretty or json")
        }
    }

    private func commandCheck(
        name: String,
        executable: URL,
        arguments: [String],
        timeout: TimeInterval
    ) async -> DoctorCheck {
        guard FileManager.default.isExecutableFile(atPath: executable.path) else {
            return DoctorCheck(name: name, status: .fail, detail: "not executable at \(executable.path)")
        }
        do {
            let result = try await Self.runProcess(executable: executable, arguments: arguments, timeout: timeout)
            if result.status == 0 {
                let output = String(
                    bytes: result.standardOutput.prefix(1024),
                    encoding: .utf8
                )?.trimmingCharacters(in: .whitespacesAndNewlines)
                    ?? "non-UTF-8 output"
                return DoctorCheck(
                    name: name,
                    status: .pass,
                    detail: output.isEmpty ? "command completed" : output
                )
            }
            let error = String(
                bytes: result.standardError.prefix(1024),
                encoding: .utf8
            )?.trimmingCharacters(in: .whitespacesAndNewlines)
                ?? "non-UTF-8 diagnostic output"
            return DoctorCheck(
                name: name,
                status: .fail,
                detail: "exit \(result.status): \(error)"
            )
        } catch {
            return DoctorCheck(name: name, status: .fail, detail: String(describing: error))
        }
    }

    private func socketCheck(path: String) -> DoctorCheck {
        var status = stat()
        guard lstat(path, &status) == 0 else {
            return DoctorCheck(name: "engine-socket", status: .warning, detail: "not running at \(path)")
        }
        guard status.st_uid == getuid(), status.st_mode & S_IFMT == S_IFSOCK else {
            return DoctorCheck(name: "engine-socket", status: .fail, detail: "unsafe socket ownership or type")
        }
        let permissions = status.st_mode & 0o777
        return DoctorCheck(
            name: "engine-socket",
            status: permissions & 0o077 == 0 ? .pass : .fail,
            detail: "\(path) mode \(String(permissions, radix: 8))"
        )
    }

    private func machineArchitecture() -> String {
        var system = utsname()
        uname(&system)
        return withUnsafePointer(to: &system.machine) {
            $0.withMemoryRebound(to: CChar.self, capacity: 1) {
                String(cString: $0)
            }
        }
    }

    private static func runProcess(
        executable: URL,
        arguments: [String],
        timeout: TimeInterval
    ) async throws -> DoctorProcessResult {
        var context = RuntimeRequestScope.context ?? RuntimeRequestContext()
        let deadline = Date().addingTimeInterval(timeout)
        context.deadline = min(context.deadline ?? deadline, deadline)
        // Cancellation must drain and reap the owned process before the next
        // probe starts. Preserve a caller's earlier deadline when present.
        let result = try await RuntimeRequestScope.$context.withValue(context) {
            try await RuntimeRequestScope.withDeadline {
                try await ProcessRunner.captured(
                    executable: executable,
                    arguments: arguments,
                    environment: CLIPaths.safeEnvironment,
                    maximumOutputBytes: 1024 * 1024
                )
            }
        }
        return DoctorProcessResult(
            standardOutput: result.standardOutput,
            standardError: result.standardError,
            status: result.exitCode
        )
    }
}

private struct DoctorProcessResult: Sendable {
    let standardOutput: Data
    let standardError: Data
    let status: Int32
}

enum DoctorStatus: String, Codable, Sendable {
    case pass
    case warning
    case fail
}

struct DoctorCheck: Codable, Sendable {
    let name: String
    let status: DoctorStatus
    let detail: String
}

struct DoctorReport: Codable, Sendable {
    let build: BuildInfo
    let checks: [DoctorCheck]
    let ready: Bool
    /// `ready` describes only the checks above, not supported runtime versions.
    let scope: String
    let runtimeQualification: String
}
