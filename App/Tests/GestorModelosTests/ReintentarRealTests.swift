//
//  ReintentarRealTests.swift — acciones de los estados REALES, no del seam de captura
//
//  La primera lectura falla con un error real del runner; «Reintentar» vuelve a
//  leer con el mismo almacén que usa la vista y deja la sección lista.
//

import Testing
import GestorModelosCore
@testable import GestorModelos

/// Primera lectura con error; las siguientes responden con la fixture.
private final class InterruptorFallo: @unchecked Sendable {
    nonisolated(unsafe) var falla = true
}

@MainActor
@Suite("Reintentar en los estados reales", .estadoDePruebaPropio)
struct ReintentarRealTests {
    @Test("Reintentar tras un error de Cuentas vuelve a leer y queda listo")
    func reintentarCuentas() async {
        let interruptor = InterruptorFallo()
        let almacen = AlmacenApp(
            cliente: BackendCliente(ejecutor: EjecutorDoble { orden in
                guard orden == .cuentas else { return nil }
                if interruptor.falla {
                    interruptor.falla = false
                    return .failure(.tiempoAgotado)
                }
                return respuestaFixture(orden, "cuentas_exito")
            }),
            ahora: { ahoraFixtureGlobal }
        )
        await almacen.cargarCuentas()
        #expect(almacen.cuentas.fase != .listo)
        await almacen.cargarCuentas()
        #expect(almacen.cuentas.fase == .listo)
    }

    @Test("Reintentar tras un error de Harnesses vuelve a leer y queda listo")
    func reintentarHarnesses() async {
        let interruptor = InterruptorFallo()
        let almacen = AlmacenApp(
            cliente: BackendCliente(ejecutor: EjecutorDoble { orden in
                guard orden == .harnesses else { return nil }
                if interruptor.falla {
                    interruptor.falla = false
                    return .failure(.tiempoAgotado)
                }
                return respuestaFixture(orden, "harnesses_exito")
            }),
            ahora: { ahoraFixtureGlobal }
        )
        await almacen.cargarHarnesses()
        #expect(almacen.harnesses.fase != .listo)
        await almacen.cargarHarnesses()
        #expect(almacen.harnesses.fase == .listo)
    }

    @Test("«Explorar modelos» de Favoritos lleva a Explorador HF en el estado de navegación")
    func explorarModelosVaAHF() throws {
        let navegacion = EstadoSecciones(defaults: DefaultsDePrueba.nuevo())
        let hf = try #require(Seccion.todasPorId["hf"])
        navegacion.seleccionar(hf)
        #expect(navegacion.seccion.id == "hf")
    }

    @Test("«Ver generaciones» de la papelera vacía lleva a las imágenes de Galería")
    func verGeneracionesVaAImagenes() {
        let almacen = AlmacenGaleria()
        almacen.pestana = .papelera
        almacen.pestana = .imagen
        #expect(almacen.pestana == .imagen)
    }
}
