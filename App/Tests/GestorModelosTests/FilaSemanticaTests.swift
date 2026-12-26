import Foundation
import Testing
@testable import GestorModelos
import GestorModelosCore

/// El mismo documento por dos ámbitos no puede colapsar en una sola fila.
@Suite("Identidad de las filas de resultados semánticos", .estadoDePruebaPropio)
struct FilaSemanticaTests {
    private func resultado(_ ambito: String) throws -> ResultadoSemantico {
        let json = #"{"id":"prueba/Modelo","ambito":"\#(ambito)","titulo":"Modelo","puntuacion":0.7}"#
        return try JSONDecoder().decode(ResultadoSemantico.self, from: Data(json.utf8))
    }

    @Test("Mismo documento en ámbitos distintos da identidades distintas")
    func identidadPorAmbito() throws {
        let filas = try [resultado("catalogo"), resultado("inventario")].map(FilaSemantica.init)
        #expect(filas[0].id != filas[1].id)
    }

    @Test("La misma fila conserva su identidad")
    func identidadEstable() throws {
        #expect(try FilaSemantica(resultado: resultado("catalogo")).id == FilaSemantica(resultado: resultado("catalogo")).id)
    }

    @Test("El contrato trae los ámbitos fusionados del modelo")
    func ambitosFusionados() throws {
        let json = #"{"id":"prueba/Modelo","ambito":"catalogo","ambitos":["catalogo","inventario"],"titulo":"Modelo","puntuacion":0.7}"#
        let resultado = try JSONDecoder().decode(ResultadoSemantico.self, from: Data(json.utf8))
        #expect(resultado.ambitos == ["catalogo", "inventario"])
        #expect(etiquetaAccesibleResultado(resultado) == "Modelo, ámbitos Catálogo, Inventario")
    }
}
