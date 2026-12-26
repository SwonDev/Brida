import Foundation
@testable import GestorModelosCore
import Testing

/// El modo `--render-sin-pantalla` nunca escribe en el almacén de producción. Usa un
/// directorio temporal propio del proceso; el modo normal usa la resolución inyectada (casa
/// temporal), nunca el HOME real.
@Suite("Render sin pantalla no toca el almacén real", .estadoDePruebaPropio)
struct RenderAlmacenTests {

    @Test("Con --render-sin-pantalla la base es un temporal propio del proceso")
    func renderUsaTemporalPropio() throws {
        let base = AlmacenBrida.base(argumentos: ["GestorModelos", "--render-sin-pantalla=/tmp/s76.png"], entorno: [:])
        #expect(base.path.hasPrefix(FileManager.default.temporaryDirectory.path))
        #expect(base.lastPathComponent.hasPrefix("Brida-render-"))
        // No coincide con la resolución de producción inyectada (la base del render es propia).
        let casa = try casaTemporal("casa")
        let soporte = try casaTemporal("soporte")
        defer { limpiarCasas(casa, soporte) }
        let produccion = AlmacenBrida.base(argumentos: ["GestorModelos"], entorno: [:],
            identificadorBundle: "com.ejemplo.gestor", enProcesoDePruebas: false,
            resolucion: ResolucionProduccion(carpetaPersonal: casa, soporte: soporte,
                detector: DetectorVolumenesSimulado(volumenes: []),
                memoria: BaseSegunTroncal.Memoria(), dispositivoSistema: dispositivoSistemaAjeno))
        #expect(base.path != produccion.path)
    }

    @Test("Sin --render-sin-pantalla la base usa la resolución inyectada (casa temporal)")
    func modoNormalUsaLaResolucionInyectada() throws {
        let casa = try casaTemporal("casa")
        let soporte = try casaTemporal("soporte")
        defer { limpiarCasas(casa, soporte) }
        let base = AlmacenBrida.base(argumentos: ["GestorModelos"], entorno: [:],
            identificadorBundle: "com.ejemplo.gestor", enProcesoDePruebas: false,
            resolucion: ResolucionProduccion(carpetaPersonal: casa, soporte: soporte,
                detector: DetectorVolumenesSimulado(volumenes: []),
                memoria: BaseSegunTroncal.Memoria(), dispositivoSistema: dispositivoSistemaAjeno))
        #expect(base.path == soporte.appendingPathComponent(AlmacenBrida.nombrePorOmision).path)
    }

    @Test("Cada proceso de render tiene su propio temporal")
    func temporalesPorProceso() {
        let uno = AlmacenBrida.rutaTemporalDeRender(proceso: 101)
        let dos = AlmacenBrida.rutaTemporalDeRender(proceso: 202)
        #expect(uno != dos)
    }
}
