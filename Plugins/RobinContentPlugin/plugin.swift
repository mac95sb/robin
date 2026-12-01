import Foundation
import PackagePlugin

@main
struct RobinContentPlugin: BuildToolPlugin {
    func createBuildCommands(context: PluginContext, target: Target) async throws -> [Command] {
        let tool = try context.tool(named: "RobinBuildTool")
        let guides = target.directory.appending("Content/Guides")
        let directory = URL(fileURLWithPath: guides.string, isDirectory: true)
        let inputs = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "md" }
            .map { Path($0.path) }
            .sorted { $0.string < $1.string }
        let sourceDirectory = target.directory.appending("Sources")
        let sourceURL = URL(fileURLWithPath: sourceDirectory.string, isDirectory: true)
        let swiftSources = (FileManager.default.enumerator(at: sourceURL, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? [])
            .filter { $0.pathExtension == "swift" }
            .sorted { $0.path < $1.path }
        let sourceInputs = swiftSources.map { Path($0.path) }
        let validationStamp = context.pluginWorkDirectory.appending("content-validated.txt")
        let generatedIndex = context.pluginWorkDirectory.appending("RobinGeneratedRegistration.swift")
        return [
            .buildCommand(
                displayName: "Index Robin actions and validate Markdown content",
                executable: tool.path,
                arguments: [guides.string, validationStamp.string, generatedIndex.string] + swiftSources.map(\.path),
                inputFiles: inputs + sourceInputs,
                outputFiles: [validationStamp, generatedIndex]
            ),
        ]
    }
}
