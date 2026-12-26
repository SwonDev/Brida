import PackagePlugin
import Foundation

/// Compila los shaders Metal del paquete a `default.metallib`.
///
/// Parche de Brida sobre RifeMetal 0.1.8 (ver `PROCEDENCIA.md`): el original
/// descubría los `.metal` con `FileManager.default.contentsOfDirectory(atPath:)`
/// sobre `Sources/RifeMetalCore/Shaders`, que puede bloquearse con un volumen de red
/// montado. Aquí la lista es fija y se comprueba con `fileExists`.
@main
struct CompileMetalShaders: BuildToolPlugin {
    /// Shaders del paquete, con su ruta relativa al directorio del objetivo.
    /// RifeMetal 0.1.8 trae uno solo; si una revisión posterior añade otro, se
    /// añade aquí (el original lo descubría solo).
    private static let shaders = ["BackwardWarp.metal"]

    func createBuildCommands(context: PluginContext, target: Target) async throws -> [Command] {
        guard let target = target as? SourceModuleTarget else { return [] }

        let shadersDir = target.directory.appending("Shaders")
        let metalFiles = Self.shaders.map { shadersDir.appending($0) }
            .filter { FileManager.default.fileExists(atPath: $0.string) }
        guard !metalFiles.isEmpty else { return [] }

        let outputDir = context.pluginWorkDirectory.appending("MetalLib")
        let moduleCacheDir = context.pluginWorkDirectory.appending("MetalModuleCache")
        let airFiles = metalFiles.map { metal -> Path in
            outputDir.appending(metal.stem + ".air")
        }
        let metallibPath = outputDir.appending("default.metallib")

        // Localiza metal y metallib con xcrun.
        let metalPath = try xcrunFind("metal")
        let metallibToolPath = try xcrunFind("metallib")

        var commands: [Command] = []

        // Compila cada .metal a .air.
        for (metal, air) in zip(metalFiles, airFiles) {
            commands.append(.buildCommand(
                displayName: "Compile \(metal.lastComponent)",
                executable: Path(metalPath),
                arguments: [
                    "-c",
                    "-fmodules-cache-path=\(moduleCacheDir.string)",
                    metal.string,
                    "-o", air.string,
                ],
                inputFiles: [metal],
                outputFiles: [air]
            ))
        }

        // Enlaza los .air en default.metallib.
        commands.append(.buildCommand(
            displayName: "Link default.metallib",
            executable: Path(metallibToolPath),
            arguments: airFiles.map { $0.string } + ["-o", metallibPath.string],
            inputFiles: airFiles,
            outputFiles: [metallibPath]
        ))

        return commands
    }

    private func xcrunFind(_ tool: String) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        process.arguments = ["--find", tool]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        process.waitUntilExit()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        let path = String(data: data, encoding: .utf8)!
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty else {
            throw PluginError.toolNotFound(tool)
        }
        return path
    }

    enum PluginError: Error {
        case toolNotFound(String)
    }
}
