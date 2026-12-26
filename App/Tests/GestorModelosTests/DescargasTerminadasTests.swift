//
//  DescargasTerminadasTests.swift — lo que ya acabó se cuenta por lo que pasó, y con su fecha
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Descargas terminadas", .estadoDePruebaPropio)
struct DescargasTerminadasTests {
    private func descarga(_ id: String, _ repo: String, _ estado: String, actualizado: String = "null") throws -> Descarga {
        try JSONDecoder().decode(Descarga.self, from: Data("""
            {"id":"\(id)","estado":"\(estado)","mensaje":null,"bytes_total":10,"bytes_hechos":10,"archivos":[],
             "entrada":"hf:\(repo)","resumen":null,"creado":null,"actualizado":\(actualizado),
             "ident":null,"archivo_destino":null,"pausable":false,"motivo_no_pausable":null}
            """.utf8))
    }

    @Test("Cada cosa por su nombre: una fallida no es una completada")
    func recuento() throws {
        let fallidas = try (1...3).map { try descarga("\($0)", "org/m\($0)", "fallido") }
        #expect(PresentacionDescargas.recuentoTerminadas(fallidas) == "3 fallidas")
        let mezcla = try [descarga("a", "org/a", "completado"), descarga("b", "org/b", "cancelado"), fallidas[0]]
        #expect(PresentacionDescargas.recuentoTerminadas(mezcla) == "1 completada · 1 fallida · 1 cancelada")
    }

    @Test("Un fallo de un modelo que ya está aquí deja de salir")
    func fallosResueltos() throws {
        let filas = try [descarga("1", "org/Haru", "fallido"), descarga("2", "org/otro", "fallido"),
                         descarga("3", "org/luego", "fallido"), descarga("4", "org/luego", "completado")]
        #expect(PresentacionDescargas.sinFallosResueltos(filas, instalados: ["Org/haru"]).map(\.id) == ["2", "4"])
        #expect(PresentacionDescargas.sinFallosResueltos(filas, instalados: []).map(\.id) == ["1", "2", "4"])
    }

    @Test("El 15 de diciembre de 2026 no se lee como el 26 de diciembre de 2015")
    func fecha() throws {
        let instante = try #require(Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: 12, minute: 54)))
        let fila = try descarga("1", "org/m", "completado", actualizado: String(instante.timeIntervalSince1970))
        #expect(FormatoNumeros.fecha(texto: fila.actualizado) == FormatoNumeros.fecha(instante))
        // Lo ya formateado se deja como está: volver a leerlo cambiaba el día por el año.
        #expect(FormatoNumeros.fecha(texto: "15/12/26 12:54") == "15/12/26 12:54")
    }

    @Test("«Descargar» en un resultado pide el plan de lo que enseña")
    func entradaDelPlan() throws {
        let hf = try Fixture.decodificar(RespuestaExplorar.self, "hf_buscar_qwen")
        let modelo = try #require(hf.items.first)
        #expect(EntradaPlanCatalogo(modelo, de: .hf) == .hf(repo: modelo.id, revision: nil, archivo: nil))

        let civitai = try Fixture.decodificar(RespuestaExplorar.self, "civitai_buscar")
        let tarjeta = try #require(civitai.items.first { $0.versionActual?.archivoPrincipal != nil })
        let version = try #require(tarjeta.versionActual)
        #expect(EntradaPlanCatalogo(tarjeta, de: .civitai)
            == .civitai(modelo: tarjeta.id, version: version.idVersion, archivo: version.archivoPrincipal?.id))
        #expect(version.idVersion != nil)
    }
}
