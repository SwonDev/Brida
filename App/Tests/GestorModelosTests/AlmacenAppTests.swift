//
//  AlmacenAppTests.swift — pruebas del almacén compartido con dobles y fixtures
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

nonisolated let ahoraFixtureGlobal = MarcaFrescura.parsear("2026-11-24T11:16:30+00:00") ?? Date()

@Suite("AlmacenApp · fases y frescura", .serialized, .estadoDePruebaPropio)
@MainActor
struct AlmacenAppTests {

    private func cliente(con fixtures: [(OrdenBackend, String)]) -> BackendCliente {
        BackendCliente(ejecutor: EjecutorDoble { orden in
            guard let nombre = fixtures.first(where: { $0.0 == orden })?.1 else { return nil }
            return respuestaFixture(orden, nombre)
        })
    }

    @Test("Inicio: carga `estado-app`+`motores` con procedencia y fase listo")
    func inicioListo() async throws {
        let almacen = AlmacenApp(
            cliente: cliente(con: [
                (.estadoApp, "estado_app_exito"), (.motores, "motores_exito"),
                (.harnesses, "harnesses_exito"), (.actividad, "actividad_exito"),
            ]),
            lector: LectorLocalDoble(discoDatos: nil, vigilanteDatos: nil),
            ahora: { ahoraFixtureGlobal }
        )
        await almacen.cargarInicio()
        #expect(almacen.inicio.fase == .listo)
        let salud = try #require(almacen.inicio.valor)
        #expect(salud.tarjetas.count == 3) // RAM, wired y modelos
        #expect(salud.tarjetas.allSatisfy { !$0.marca.fuente.isEmpty })
        #expect(almacen.inicio.marca?.fuente == "modelos-control estado_menu")
        #expect(almacen.numeroLecturas == 4)
    }

    @Test("Inventario: lista modelos y conserva la marca de captura")
    func inventarioListo() async throws {
        let almacen = AlmacenApp(
            cliente: cliente(con: [(.estadoApp, "estado_app_exito")]),
            ahora: { ahoraFixtureGlobal }
        )
        await almacen.cargarInventario()
        #expect(almacen.inventario.fase == .listo)
        #expect(almacen.inventario.valor?.count == 6)
        #expect(almacen.inventario.marca?.tipo == .lecturaViva)
    }

    @Test("Inventario: sin benchmark, la última medición válida es solo orientativa")
    func inventarioConMediciones() async throws {
        let medicion = MedicionPrueba(
            fecha: "2026-11-26 10:43:47", motor: "mtplx", modelo: "inkling-2-mini",
            estado: "ok", tokS: 29.2, detalle: nil
        )
        let almacen = AlmacenApp(
            cliente: cliente(con: [(.estadoApp, "estado_app_exito")]),
            lector: LectorLocalDoble(discoDatos: nil, vigilanteDatos: nil, pruebasDatos: [medicion]),
            ahora: { ahoraFixtureGlobal }
        )
        await almacen.cargarInventario()
        let inkling = try #require(almacen.inventario.valor?.first { $0.id == "inkling-2-mini" })
        #expect(inkling.tokS == nil)
        #expect(inkling.resumen.orientativo?.tokS == 29.2)
        #expect(inkling.tokFuente.contains("26/11/26 10:43"))
    }

    @Test("Sin respuesta del runner: fase error con motivo")
    func errorDelRunner() async {
        let almacen = AlmacenApp(cliente: BackendCliente(ejecutor: EjecutorDoble { _ in
            .failure(.tiempoAgotado)
        }))
        await almacen.cargarInicio()
        #expect(almacen.inicio.fase == .error("Está tardando demasiado en responder."))
    }

    @Test("Lista vacía del backend: fase vacío, no error")
    func listaVacia() async throws {
        var objeto = try Fixture.objeto("estado_app_exito")
        objeto["modelos"] = [] as [Any]
        // Las otras dos listas de las que salen modelos también tienen que haber contestado.
        objeto["motores"] = [] as [Any]
        let datos = try Fixture.datos(objeto)
        let almacen = AlmacenApp(cliente: BackendCliente(ejecutor: EjecutorDoble { orden in
            .success(RespuestaRunner(orden: orden, codigoSalida: 0, datos: datos))
        }), ahora: { ahoraFixtureGlobal })
        await almacen.cargarInventario()
        #expect(almacen.inventario.fase == .vacio)
    }

    @Test("Captura con más de 15 min: fase obsoleto conservando los datos")
    func datosObsoletos() async {
        let despues = ahoraFixtureGlobal.addingTimeInterval(16 * 60)
        let almacen = AlmacenApp(
            cliente: cliente(con: [(.estadoApp, "estado_app_exito")]),
            ahora: { despues }
        )
        await almacen.cargarInventario()
        #expect(almacen.inventario.fase == .obsoleto)
        #expect(almacen.inventario.valor != nil)
    }

    @Test("Sin intervención no se emiten lecturas; el reloj no sondea")
    func sinSondeoEnReposo() async {
        let almacen = AlmacenApp(cliente: cliente(con: [(.estadoApp, "estado_app_exito")]),
                                 ahora: { ahoraFixtureGlobal })
        await almacen.alVolverAFoco()
        #expect(almacen.numeroLecturas == 0)
        await almacen.cargarInventario()
        let leidas = almacen.numeroLecturas
        await almacen.alVolverAFoco()
        #expect(almacen.numeroLecturas == leidas)
    }
}
