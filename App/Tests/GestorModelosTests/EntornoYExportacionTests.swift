//
//  EntornoYExportacionTests.swift — entorno, exportación y precarga
//
//  Cubre el crash de entorno de los .ips de Brida, el error visible de la
//  exportación y la cancelación de la precarga al salir de Civitai.
//

import Foundation
import Testing
@testable import GestorModelos

@Suite("Entorno, exportación y precarga", .estadoDePruebaPropio)
struct EntornoYExportacionTests {
    private func fuente(_ relativa: String) throws -> String {
        let raiz = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: raiz.appendingPathComponent(relativa), encoding: .utf8)
    }

    /// Los tres .ips (09:00:03, 09:10:00, 09:10:02) son EXC_BREAKPOINT en
    /// `EnvironmentValues.subscript.getter` desde `AppEntry.$main()`: las
    /// ventanas secundarias tocaban el entorno antes de que existiera la
    /// principal. El arreglo trasladó esos efectos a `.onAppear`.
    @Test("Las ventanas secundarias no leen el entorno al construirse")
    func crashEntornoVentanaFicha() throws {
        let ficha = try fuente("Sources/GestorModelos/VentanaFicha.swift")
        guard let inicio = ficha.range(of: ".onAppear {") else {
            Issue.record("VentanaFicha.swift no tiene .onAppear para los efectos diferidos")
            return
        }
        let diferido = String(ficha[inicio.lowerBound...])
        #expect(diferido.contains("ArgumentosCaptura.aplicarApariencia()"))
        #expect(diferido.contains("cargarSiHaceFalta"))
        let app = try fuente("Sources/GestorModelos/AppEntry.swift")
        #expect(app.contains(".defaultLaunchBehavior(ModoMedicion.activo ? .presented : .suppressed)"))
    }

    /// `try? datos.write` hacía que un fallo al guardar la copia pareciera un
    /// éxito. Ahora el mensaje llega al panel de importación.
    @Test("La exportación no traga el error de escritura")
    func exportacionMuestraElFallo() throws {
        let vista = try fuente("Sources/GestorModelos/ImportarExportarVista.swift")
        #expect(!vista.contains("try? datos.write"))
        #expect(vista.contains("zona02b.importarexportarvistaswift.088"))
    }

    /// Al cambiar de sección no pueden quedar vuelos de precarga vivos.
    @Test("La precarga de Civitai se cancela al salir")
    func precargaCancelable() throws {
        let galeria = try fuente("Sources/GestorModelos/GaleriaCivitai.swift")
        #expect(galeria.contains("@State private var tareaPrecarga"))
        #expect(galeria.contains(".onDisappear { tareaPrecarga?.cancel()"))
        let precarga = try fuente("Sources/GestorModelos/PrecargaMiniaturas.swift")
        #expect(precarga.contains("Task.isCancelled"))
    }
}
