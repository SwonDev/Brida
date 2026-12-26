import Testing
@testable import GestorModelos

@Suite("Versión visible de Brida", .estadoDePruebaPropio)
struct VersionBridaTests {
    @Test("Acerca muestra la versión y la compilación del bundle")
    func versionYCompilacion() {
        #expect(VersionBrida.etiqueta(version: "0.1.0", build: "2026.11.25")
                == "0.1.0 (compilación 2026.11.25)")
    }

    @Test("Los metadatos ausentes no inventan una versión")
    func datosAusentes() {
        #expect(VersionBrida.etiqueta(version: nil, build: nil) == "Desarrollo")
        #expect(VersionBrida.etiqueta(version: " ", build: "7") == "Compilación 7")
        #expect(VersionBrida.etiqueta(version: "0.1.0", build: " ") == "0.1.0")
    }
}
