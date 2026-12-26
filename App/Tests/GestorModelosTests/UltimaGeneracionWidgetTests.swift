//
//  UltimaGeneracionWidgetTests — el widget publica la última generación
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Última generación en la instantánea del widget", .estadoDePruebaPropio)
struct UltimaGeneracionWidgetTests {
    private let descarga = EstadoDescargaWidgetBrida(activa: false, detalle: "Sin descarga activa")

    @Test("La instantánea conserva el id de la última generación al codificarse")
    func idaYVuelta() throws {
        let estado = EstadoWidgetBrida(modelo: "Modelo", memoria: "1 GB", descarga: "Sin descarga activa",
                                       descargaActiva: false, ultimaGeneracion: "job-uno")
        let datos = try JSONEncoder().encode(estado)
        let leido = try JSONDecoder().decode(EstadoWidgetBrida.self, from: datos)
        #expect(leido.ultimaGeneracion == "job-uno")
    }

    @Test("Una instantánea sin el campo se lee con la generación vacía")
    func instantaneaAnteriorSinCampo() throws {
        let estado = EstadoWidgetBrida(modelo: "Modelo", memoria: "1 GB", descarga: "x", descargaActiva: false)
        let datos = try JSONEncoder().encode(estado)
        let leido = try JSONDecoder().decode(EstadoWidgetBrida.self, from: datos)
        #expect(leido.ultimaGeneracion == nil)
    }

    @Test("El publicador copia la generación y un cambio de solo ese campo fuerza una publicación")
    func publicadorCopiaYDetectaCambio() {
        let antes = PublicadorWidgetBrida.estado(salud: nil, descarga: descarga, ultimaGeneracion: "job-uno")
        #expect(antes.ultimaGeneracion == "job-uno")
        let despues = PublicadorWidgetBrida.estado(salud: nil, descarga: descarga, ultimaGeneracion: "job-dos")
        #expect(PublicadorWidgetBrida.debePublicar(estado: despues, anterior: antes))
    }
}
