import Foundation
import Testing

/// Los guiones de prueba de `App/scripts` no pueden llegar a un llavero del usuario: macOS
/// abriría un diálogo en su pantalla. El propio guion confinado comprueba el resto.
@Suite("Llavero en los guiones de prueba", .fueraDelGrupoCooperativo, .estadoDePruebaPropio)
nonisolated struct LlaveroDePruebasTests {
    @Test("Ningún guion de prueba usa un llavero del usuario sin permiso expreso")
    func guionesSinLlaveroReal() throws {
        let raizApp = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let proceso = Process()
        proceso.executableURL = URL(fileURLWithPath: "/bin/bash")
        proceso.arguments = [raizApp.appending(path: "scripts/test-llavero-aislado.sh").path, "--guiones"]
        proceso.environment = ["PATH": "/usr/bin:/bin"]
        let salida = Pipe()
        proceso.standardOutput = salida
        proceso.standardError = salida
        try proceso.run()
        let texto = String(decoding: salida.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        proceso.waitUntilExit()
        #expect(proceso.terminationStatus == 0, "\(texto)")
    }
}
