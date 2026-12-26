//
//  AccionBarraOperacionesTests.swift — la barra lanza las operaciones del catálogo del backend
//
//  VISION §6.1: no existen caminos paralelos. Las acciones de la barra que corresponden a una
//  operación del catálogo del backend la declaran (`operacionCatalogo`) y su argv es el
//  `orden_cli` de esa operación sin el binario, que el ejecutor lanza directamente. El fixture
//  es la salida real del backend (`modelos-control operaciones --json`), el mismo que cruzan
//  las pruebas de la app; cualquier deriva entre la barra y el contrato la delata.
//

import Foundation
import Testing
@testable import BarraBrida

@Suite("Barra y catálogo de operaciones", .estadoDePruebaPropio)
struct AccionBarraOperacionesTests {

    private var urlCatalogo: URL {
        // App/BarraBrida/Tests/BridaBarraTests → App/Tests/GestorModelosTests/Fixtures/
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Tests/GestorModelosTests/Fixtures/catalogo_operaciones_backend.json")
    }

    private struct OperacionFixture: Decodable {
        let id: String
        let ordenCLI: [String]?

        enum CodingKeys: String, CodingKey {
            case id
            case ordenCLI = "orden_cli"
        }
    }

    private struct CatalogoFixture: Decodable {
        let operaciones: [OperacionFixture]
    }

    private func operaciones() throws -> [String: OperacionFixture] {
        let datos = try Data(contentsOf: urlCatalogo)
        let catalogo = try JSONDecoder().decode(CatalogoFixture.self, from: datos)
        return Dictionary(uniqueKeysWithValues: catalogo.operaciones.map { ($0.id, $0) })
    }

    @Test("Cada acción de la barra que lanza una operación del catálogo respeta su orden")
    func barraLanzaLasOperacionesDelCatalogo() throws {
        let operaciones = try operaciones()
        let conOperacion: [(AccionBarra, String)] = [
            (.refrescarRecomendaciones, "recomendaciones_refrescar"),
            (.retencionMantener(id: "m", mantener: true), "modelo_mantener"),
            (.puerto(id: "m", puerto: 8815), "modelo_puerto"), (.repararRutas, "reparar_rutas"),
        ]
        for (accion, id) in conOperacion {
            #expect(accion.operacionCatalogo == id,
                    "la acción no declara la operación del catálogo esperada: \(id)")
            guard let operacion = operaciones[id] else {
                Issue.record("la operación declarada no existe en el catálogo: \(id)")
                continue
            }
            guard let orden = operacion.ordenCLI else {
                Issue.record("la operación declarada no tiene orden del CLI: \(id)")
                continue
            }
            // orden_cli = (binario, …argumentos): la barra lanza el binario directamente.
            #expect((accion.argumentos ?? []).starts(with: Array(orden.dropFirst())),
                    "la orden de la barra no empieza por la del catálogo: \(id)")
        }
    }

    @Test("Las demás acciones de la barra no declaran operación del catálogo")
    func lasDemasAccionesNoDeclaranOperacion() {
        let sinOperacion: [AccionBarra] = [
            .descargarModelo("m"), .cargarModelo("m"), .cerrarProceso(1), .liberarTodo,
            .cancelarDescarga("m"), .probarPendientes, .pausarDescarga("m"),
            .reanudarDescarga("m"), .imagenCargar("i"), .imagenDescargar("i"),
            .activar("org/m"), .ignorar("org/m"), .descargarYAlta("org/m"),
            .descargarDesdeEnlace, .vincularCuenta("hf"), .desvincularCuenta("civitai"),
            .actualizarMotores, .sincronizar, .reparar, .contexto(ident: "m", tokens: 1024),
            .motor(ident: "m", motor: "omlx"), .razonamiento(ident: "m", nivel: "high"),
            .imponer(ident: "m", forzar: true), .avisosReintentar("caso"),
            .avisosDescartar("caso"), .avisosRecargar("chat"),
        ]
        for accion in sinOperacion {
            #expect(accion.operacionCatalogo == nil,
                    "la acción no lanza una operación del catálogo pero declara una")
        }
    }
}