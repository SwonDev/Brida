//
//  XCapturaTests.swift — validación de lo que envía el script de X
//

import Foundation
import Testing
@testable import GestorModelosCore

@Suite("X · validación de capturas", .estadoDePruebaPropio)
struct XCapturaTests {
    private func publicacion(
        url: String = "https://x.com/usuario/status/42",
        usuario: String = "usuario",
        texto: String = "Probando un modelo local en el Mac",
        fecha: String? = "2026-11-27T10:15:00.000Z",
        medios: [String] = [],
        enlaces: [String] = []
    ) -> [String: Any] {
        var cuerpo: [String: Any] = [
            "url": url, "usuario": usuario, "texto": texto,
            "medios": medios, "enlaces": enlaces,
        ]
        if let fecha { cuerpo["fecha"] = fecha }
        return cuerpo
    }

    private func mensaje(
        publicaciones: [[String: Any]],
        articulos: Int = 1,
        conPermalink: Int = 1
    ) -> [String: Any] {
        [
            "version": "x-dom-1",
            "paginaOrigen": "https://x.com/usuario/status/42",
            "diagnostico": ["articulos": articulos, "conPermalink": conPermalink],
            "publicaciones": publicaciones,
        ]
    }

    @Test("Una captura válida separa la raíz de sus respuestas")
    func capturaValidaSepararaRaiz() throws {
        let cuerpo = mensaje(publicaciones: [
            publicacion(),
            publicacion(url: "https://x.com/usuario/status/43", texto: "Segunda parte del hilo"),
        ], articulos: 2, conPermalink: 2)

        let captura = try ValidadorCapturaX.validar(cuerpo).get()

        #expect(captura.raiz.urlCanonica == "https://x.com/usuario/status/42")
        #expect(captura.raiz.texto == "Probando un modelo local en el Mac")
        #expect(captura.respuestas.map(\.urlCanonica) == ["https://x.com/usuario/status/43"])
        #expect(captura.versionSelectores == "x-dom-1")
    }

    @Test("El texto se limita a 20 000 caracteres")
    func textoLimitado() throws {
        let largo = String(repeating: "a", count: 25_000)
        let captura = try ValidadorCapturaX.validar(mensaje(publicaciones: [publicacion(texto: largo)])).get()
        #expect(captura.raiz.texto.count == 20_000)
    }

    @Test("Solo se conservan enlaces salientes; los de X se descartan")
    func enlacesSalientesSinX() throws {
        let cuerpo = mensaje(publicaciones: [publicacion(enlaces: [
            "https://github.com/owner/repo",
            "https://x.com/otro/status/1",
        ])])
        let captura = try ValidadorCapturaX.validar(cuerpo).get()
        #expect(captura.raiz.enlaces.map(\.url) == [URL(string: "https://github.com/owner/repo")!])
    }

    @Test("Un enlace acortado por X queda marcado como tal, sin fingir que es el destino")
    func enlaceAcortadoMarcado() throws {
        let captura = try ValidadorCapturaX.validar(mensaje(publicaciones: [publicacion(enlaces: [
            "https://t.co/AbC123",
            "https://github.com/owner/repo",
        ])])).get()

        #expect(captura.raiz.enlaces.map(\.acortado) == [true, false])
    }

    @Test("Los medios van solo por https y como máximo cuatro")
    func mediosHttpsYLimite() throws {
        let medios = [
            "https://pbs.twimg.com/media/a.jpg",
            "http://inseguro.example/b.jpg",
            "https://pbs.twimg.com/media/c.jpg",
            "https://pbs.twimg.com/media/d.jpg",
            "https://pbs.twimg.com/media/e.jpg",
            "https://pbs.twimg.com/media/f.jpg",
        ]
        let captura = try ValidadorCapturaX.validar(mensaje(publicaciones: [publicacion(medios: medios)])).get()
        #expect(captura.raiz.medios.count == 4)
        #expect(captura.raiz.medios.allSatisfy { $0.scheme == "https" })
    }

    @Test("Una fecha ilegible no impide guardar: la publicación queda sin fecha")
    func fechaIlegibleQuedaVacia() throws {
        let captura = try ValidadorCapturaX.validar(mensaje(publicaciones: [publicacion(fecha: "ayer")])).get()
        #expect(captura.raiz.fecha == nil)
    }

    @Test("Artículos sin enlace permanente indican que X cambió su estructura")
    func estructuraCambiada() {
        let resultado = ValidadorCapturaX.validar(mensaje(publicaciones: [], articulos: 3, conPermalink: 0))
        #expect(resultado == .failure(.noDisponible(.estructuraCambiada)))
    }

    @Test("Una publicación sin identidad válida no se guarda")
    func sinIdentidad() {
        let resultado = ValidadorCapturaX.validar(mensaje(publicaciones: [publicacion(url: "https://x.com/i/bookmarks")]))
        #expect(resultado == .failure(.noDisponible(.sinIdentidad)))
    }

    @Test("Una publicación sin texto ni medios no se guarda como captura completa")
    func sinContenido() {
        let resultado = ValidadorCapturaX.validar(mensaje(publicaciones: [publicacion(texto: "", medios: [])]))
        #expect(resultado == .failure(.noDisponible(.sinContenido)))
    }

    @Test("Un mensaje con otro formato se rechaza")
    func formatoNoReconocido() {
        #expect(ValidadorCapturaX.validar("texto suelto") == .failure(.formatoNoReconocido))
    }
}
