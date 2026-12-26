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
import DevContainerModel

@main
struct DevContainerCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "devcontainer",
        abstract: "Dev Containers compatibility for Apple container",
        version: DevContainerProject.buildInfo.version,
        subcommands: configuredSubcommands(),
        defaultSubcommand: DoctorCommand.self
    )

    static func configuredSubcommands() -> [ParsableCommand.Type] {
        [
            LifecycleUpCommand.self,
            LifecycleBuildCommand.self,
            LifecycleExecCommand.self,
            LifecycleReadConfigurationCommand.self,
            LifecycleRunUserCommandsCommand.self,
            VersionCommand.self,
            DoctorCommand.self,
            ConfigureCommand.self,
            ContextCommand.self,
            BackendCommand.self,
            DiagnosticsCommand.self,
            PluginCommand.self,
            ReferenceBuildCommand.self,
            ReferenceExecCommand.self,
            ReferenceFeaturesCommand.self,
            ReferenceOutdatedCommand.self,
            ReferenceReadConfigurationCommand.self,
            ReferenceRunUserCommandsCommand.self,
            ReferenceSetUpCommand.self,
            ReferenceTemplatesCommand.self,
            ReferenceUpCommand.self,
            ReferenceUpgradeCommand.self
        ]
    }
}
