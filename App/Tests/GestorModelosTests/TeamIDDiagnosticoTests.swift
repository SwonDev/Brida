import Foundation
import Testing

/// Un fallo de codesign al leer el Team ID debe quedar explicado en stderr y
/// devolver error, no tragarse con `|| true`. Se usa una identidad inexistente
/// y un llavero que no existe: no se toca ningún llavero real.
@Suite("Diagnóstico de codesign al leer el Team ID", .fueraDelGrupoCooperativo, .estadoDePruebaPropio)
struct TeamIDDiagnosticoTests {
    nonisolated private static let raizApp = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    @Test nonisolated func fallaConDiagnosticoSiCodesignNoPuedeFirmar() throws {
        let proceso = Process()
        proceso.executableURL = URL(fileURLWithPath: "/bin/sh")
        let script = Self.raizApp.appendingPathComponent("scripts/identidad-firma.sh").path
        proceso.arguments = ["-c", #". "$1" && identidad_team_id "$2" "$3""#, "sh", script,
                             "Identidad Inexistente", "/nonexistent/s106c.keychain-db"]
        proceso.environment = ["PATH": "/usr/bin:/bin"]
        let error = Pipe()
        proceso.standardError = error
        proceso.standardOutput = Pipe()
        try proceso.run()
        proceso.waitUntilExit()
        let diagnostico = String(decoding: error.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        #expect(proceso.terminationStatus != 0)
        #expect(diagnostico.contains("codesign"))
    }
}
