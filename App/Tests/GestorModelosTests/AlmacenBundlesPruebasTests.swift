import Foundation
import Synchronization
@testable import GestorModelosCore
import Testing

/// Un bundle de pruebas sin `--almacen` nunca usa el almacén de producción; el bundle de
/// producción usa la resolución inyectada (casa temporal), nunca el HOME real.
@Suite("Bundles de pruebas no tocan el almacén real", .estadoDePruebaPropio)
struct AlmacenBundlesPruebasTests {

    @Test("Bundle …pruebas.2 sin --almacen usa un temporal propio", arguments: [
        "dev.swon.brida.pruebas",
        "dev.swon.brida.pruebas.2",
        "dev.swon.brida.pruebas.8",
    ])
    func bundlePruebasNoUsaAlmacenReal(_ identificador: String) throws {
        let base = AlmacenBrida.base(argumentos: ["GestorModelos"], entorno: [:], identificadorBundle: identificador)
        #expect(base.lastPathComponent == "Brida-pruebas-\(identificador)")
        #expect(base.path.hasPrefix(FileManager.default.temporaryDirectory.path))
        // No coincide con la resolución de producción inyectada.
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

    @Test("El bundle de producción sin --almacen usa la resolución inyectada (casa temporal)")
    func bundleProduccionUsaLaResolucionInyectada() throws {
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

    @Test("Solo los identificadores de prueba exactos cuentan como bundles de pruebas", arguments: [
        ("dev.swon.brida.pruebas", true),
        ("dev.swon.brida.pruebas.3", true),
        ("dev.swon.brida.pruebasX", false),
        ("dev.swon.brida.pruebas.", true),
        ("dev.swon.brida", false),
    ] as [(String, Bool)])
    func reconoceBundlesDePruebas(_ caso: (String, Bool)) {
        #expect(AlmacenBrida.esBundleDePruebas(caso.0) == caso.1)
        #expect(!AlmacenBrida.esBundleDePruebas(nil))
    }

    @Test("Pedir la raíz de pruebas desde muchos hilos a la vez no rompe la memoria")
    func raizDesdeMuchosHilos() {
        let esperada = AlmacenBrida.base(argumentos: [], entorno: [:], identificadorBundle: nil,
                                         enProcesoDePruebas: true)
        let distintas = Mutex(0)
        DispatchQueue.concurrentPerform(iterations: 20_000) { _ in
            let raiz = AlmacenBrida.base(argumentos: [], entorno: [:], identificadorBundle: nil,
                                         enProcesoDePruebas: true)
            if raiz != esperada { distintas.withLock { $0 += 1 } }
        }
        #expect(distintas.withLock { $0 } == 0)
    }
}
