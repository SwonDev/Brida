import Foundation
import Testing
@testable import BarraBrida

/// La copia de prueba de la barra reenvía su aislamiento al backend; la app normal no.
@Suite("Entorno del backend en la barra", .estadoDePruebaPropio)
struct EntornoBarraPruebasTests {
    /// BRIDA_TMP real con una carpeta de pruebas dentro, como la que crea la ranura.
    private func carpetaTemporal() throws -> (tmp: String, gestorPrueba: String) {
        let raiz = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath()
            .appendingPathComponent("entorno-barra-\(UUID().uuidString)", isDirectory: true)
        let prueba = raiz.appendingPathComponent("pruebas-gestor/caso", isDirectory: true)
        try FileManager.default.createDirectory(at: prueba, withIntermediateDirectories: true)
        return (raiz.path, prueba.path)
    }

    @Test("Una copia de prueba de la barra reenvía GESTOR_PRUEBA y BRIDA_TMP al backend")
    func copiaDePruebaReenvia() throws {
        let caso = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(atPath: caso.tmp) }
        let base = ["HOME": "/Users/prueba", "PATH": "/usr/bin", "GESTOR_PRUEBA": caso.gestorPrueba, "BRIDA_TMP": caso.tmp]
        let entorno = EjecutorBarra.entornoPredeterminado(
            identificadorBundle: "dev.swon.brida.pruebas.6.barra", argumentos: [], base: base)
        #expect(entorno["GESTOR_PRUEBA"] == caso.gestorPrueba)
        #expect(entorno["BRIDA_TMP"] == caso.tmp)
    }

    @Test("La app normal no reenvía el aislamiento aunque la variable esté presente")
    func appNormalNoReenvia() throws {
        let caso = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(atPath: caso.tmp) }
        let base = ["HOME": "/Users/prueba", "GESTOR_PRUEBA": caso.gestorPrueba, "BRIDA_TMP": caso.tmp]
        let entorno = EjecutorBarra.entornoPredeterminado(
            identificadorBundle: "dev.swon.brida.barra", argumentos: [], base: base)
        #expect(entorno["GESTOR_PRUEBA"] == nil)
        #expect(entorno["BRIDA_TMP"] == nil)
    }
}
