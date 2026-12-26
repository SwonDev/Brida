//
//  EnlaceUltimaGeneracionTests — enlace profundo a una generación concreta
//
//  La barra, el Dock y el widget abren `brida://seccion/galeria?generacion=<id>`.
//  Estas pruebas fijan el formato, el rechazo de ids no válidos y el enrutado
//  hasta la petición de control que la Galería consume.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Enlace a una generación concreta", .estadoDePruebaPropio)
struct EnlaceUltimaGeneracionTests {
    @Test("generacion= en la galería produce el control de la ficha de ese id")
    func analizaGeneracion() throws {
        let destino = try #require(try? EnlaceBrida.parsear("brida://seccion/galeria?generacion=job-uno").get())
        guard case let .controlUI(seccion, consulta, pestana) = destino else {
            Issue.record("Se esperaba un control de la galería")
            return
        }
        #expect(seccion.id == "galeria")
        #expect(consulta == "ficha:job-uno")
        #expect(pestana == nil)
    }

    @Test("El enlace que construye EnlaceGeneracionBrida se analiza de vuelta al mismo id")
    func idaYVuelta() throws {
        let url = try #require(EnlaceGeneracionBrida.url(jobId: "job-uno"))
        #expect(url.absoluteString == "brida://seccion/galeria?generacion=job-uno")
        let destino = try EnlaceBrida.parsear(url.absoluteString).get()
        guard case let .controlUI(_, consulta, _) = destino else {
            Issue.record("Se esperaba un control de la galería")
            return
        }
        #expect(ReferenciaControlGaleria.jobId(consulta) == "job-uno")
    }

    @Test("Ids vacíos, con espacios, con rutas o demasiado largos se rechazan")
    func rechazaIdsNoValidos() {
        #expect(EnlaceGeneracionBrida.url(jobId: "") == nil)
        #expect(EnlaceGeneracionBrida.url(jobId: "a b") == nil)
        #expect(EnlaceGeneracionBrida.url(jobId: "../x") == nil)
        #expect(EnlaceGeneracionBrida.url(jobId: String(repeating: "a", count: 121)) == nil)
        #expect(EnlaceBrida.parsear("brida://seccion/galeria?generacion=../x")
            == .failure(.idInvalido("../x")))
        #expect(EnlaceBrida.parsear("brida://seccion/galeria?generacion=")
            == .failure(.idInvalido("")))
    }

    @Test("generacion solo existe en la galería y no se repite")
    func soloEnGaleria() {
        #expect(EnlaceBrida.parsear("brida://seccion/inventario?generacion=job-uno")
            == .failure(.parametroDesconocido("generacion")))
        #expect(EnlaceBrida.parsear("brida://seccion/galeria?generacion=a&generacion=b")
            == .failure(.parametroRepetido("generacion")))
    }

    @Test("El enrutador deja la galería con la petición de esa generación")
    func enrutadorPideLaGeneracion() {
        let estado = EstadoSecciones(defaults: DefaultsDePrueba.nuevo())
        let panel = PanelGlobal()
        EnlaceBridaEnrutador.enrutar(
            "brida://seccion/galeria?generacion=job-uno", estado: estado, panel: panel)
        #expect(estado.seccion.id == "galeria")
        #expect(estado.solicitudControlUI?.seccion == "galeria")
        #expect(ReferenciaControlGaleria.jobId(estado.solicitudControlUI?.consulta) == "job-uno")
        #expect(estado.solicitudControlUI?.pestana == nil)
    }

    @Test("Todo enlace que acepta la lista blanca de la barra lo analiza el analizador de la app")
    func contratoListaBlancaAnalizador() throws {
        for texto in ["brida://seccion/galeria", "brida://seccion/galeria?generacion=job-uno",
                      "brida://seccion/motores?motor=splash"] {
            let url = try #require(URL(string: texto))
            #expect(EnlaceGeneracionBrida.esAbrirDesdeBarra(url))
            _ = try EnlaceBrida.parsear(texto).get()
        }
    }
}
