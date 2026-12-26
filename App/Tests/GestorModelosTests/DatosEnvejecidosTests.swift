//
//  DatosEnvejecidosTests.swift — una ficha mala no tira la sección entera
//
//  Coge las respuestas de las lecturas que pintan una lista y estropea una sola ficha de cada lista: vacía, nula o con
//  un campo a nulo. La pantalla tiene que seguir leyendo las demás.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Datos envejecidos: una ficha mala no tira la sección", .estadoDePruebaPropio)
struct DatosEnvejecidosTests {
    /// Las que pintan una sección con una lista de fichas. La limpieza no está: es lo que se confirma antes de borrar, y
    /// ahí una fila que no se lee tiene que parar.
    nonisolated static let secciones = [
        "estado-app", "motores", "harnesses", "actividad", "recomendaciones", "magnitude-recomendaciones", "muestra-recomendaciones-senales",
        "muestra-actualizaciones", "actualizaciones", "descargas", "almacenamiento", "motores-descubrir", "novedades-x",
        "historial-operaciones", "benchmark-historial", "benchmark-multimedia", "capacidad", "magnitude-capacidad", "medidas", "uso",
        "peticiones", "retencion", "generar-recursos", "gguf-locales", "catalogo-recomendados",
        "inventario-manifiesto", "buscar-semantico", "autopiloto-estado",
    ]

    /// Una ficha estropeada de cada lista, hasta tres niveles.
    static func estropeadas(_ valor: Any, ruta: String = "", nivel: Int = 0) -> [(String, Any)] {
        guard nivel < 4 else { return [] }
        if let objeto = valor as? [String: Any] {
            let fichas = objeto.count > 1 && objeto.values.allSatisfy { $0 is [String: Any] }
            return objeto.keys.sorted().flatMap { clave -> [(String, Any)] in
                func con(_ nuevo: Any) -> Any { var copia = objeto; copia[clave] = nuevo; return copia }
                let dentro = estropeadas(objeto[clave]!, ruta: "\(ruta).\(clave)", nivel: nivel + 1).map { ($0.0, con($0.1)) }
                return dentro + (fichas ? [("\(ruta).\(clave)=nulo", con(NSNull()))] : [])
            }
        }
        guard let lista = valor as? [Any], let primera = lista.first as? [String: Any] else { return [] }
        func con(_ nuevo: Any) -> Any { [nuevo] + lista }   // con una buena detrás, aunque la captura solo trajera una
        var salida: [(String, Any)] = [("\(ruta)[0]={}", con([String: Any]())), ("\(ruta)[0]=nulo", con(NSNull()))]
        for clave in primera.keys.sorted() {
            var ficha = primera
            ficha[clave] = NSNull()
            salida.append(("\(ruta)[0].\(clave)=nulo", con(ficha)))
        }
        return salida + estropeadas(primera, ruta: "\(ruta)[0]", nivel: nivel + 1).map { ($0.0, con($0.1)) }
    }

    /// La cola llega suelta, sin sobre: la lee el cliente.
    private struct Cola: EjecutorBackend {
        let datos: Data
        func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
            RespuestaRunner(orden: orden, codigoSalida: 0, datos: datos)
        }
    }

    @Test("Se lee sin la ficha mala", arguments: secciones)
    func seSalta(_ fixture: String) async throws {
        let caso = try #require(ConformidadContratos.casos.first { $0.fixture == fixture })
        let bruto = try JSONSerialization.jsonObject(with: Data(contentsOf: ConformidadContratos.url(try ConformidadContratos.entrada(fixture))))
        var malas: [String] = []
        for (que, valor) in Self.estropeadas(bruto) {
            let datos = try JSONSerialization.data(withJSONObject: valor)
            for lectura in caso.decodificadores {
                do {
                    if fixture == "descargas" { _ = try await BackendCliente(ejecutor: Cola(datos: datos)).colaDescargas() }
                    else { try lectura.decodificar(datos) }
                } catch { malas.append("\(que) → \(String(describing: error).prefix(140))") }
            }
        }
        for m in malas { print("ENVEJECIDO \(fixture) \(m)") }
        #expect(malas.isEmpty)
    }
}
