//
//  XModeloTests.swift — modelo de la sección X: fases, avisos, filtros y archivo ilegible
//

import Foundation
import Testing
@testable import GestorModelos
@testable import GestorModelosCore

@Suite("X · modelo de la sección", .serialized, .estadoDePruebaPropio)
@MainActor
struct XModeloTests {
    private func almacenTemporal() throws -> AlmacenColeccionesX {
        let carpeta = FileManager.default.temporaryDirectory
            .appendingPathComponent("x-modelo-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        return AlmacenColeccionesX(archivo: carpeta.appendingPathComponent("x.json"))
    }

    private func mensaje(url: String, usuario: String = "usuario", texto: String = "Probando un modelo local") throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "version": "x-dom-1",
            "paginaOrigen": url,
            "diagnostico": ["articulos": 1, "conPermalink": 1],
            "publicaciones": [[
                "url": url, "usuario": usuario, "texto": texto,
                "fecha": "2026-11-27T10:15:00.000Z", "medios": [], "enlaces": [],
            ]],
        ] as [String: Any])
    }

    private func mensajeRoto() throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "version": "x-dom-1",
            "paginaOrigen": "https://x.com/usuario/status/42",
            "diagnostico": ["articulos": 2, "conPermalink": 0],
            "publicaciones": [],
        ] as [String: Any])
    }

    @Test("Sin guardados, la sección queda en vacío y no inventa filas")
    func vacioSinGuardados() async throws {
        let modelo = ModeloX(almacen: try almacenTemporal())

        await modelo.cargar()

        #expect(modelo.fase == .vacio)
        #expect(modelo.filtrados.isEmpty)
    }

    @Test("Una captura válida se guarda, aparece en la lista y avisa de que se guardó")
    func guardaCapturaValida() async throws {
        let modelo = ModeloX(almacen: try almacenTemporal())

        await modelo.recibirCaptura(try mensaje(url: "https://x.com/usuario/status/42"))

        #expect(modelo.aviso == .guardado)
        #expect(modelo.fase == .listo)
        #expect(modelo.filtrados.map(\.raiz.texto) == ["Probando un modelo local"])
    }

    @Test("Repetir la misma publicación avisa de que ya estaba guardada y no la duplica")
    func repetidaAvisa() async throws {
        let modelo = ModeloX(almacen: try almacenTemporal())
        await modelo.recibirCaptura(try mensaje(url: "https://x.com/usuario/status/42"))

        await modelo.recibirCaptura(try mensaje(url: "https://twitter.com/Usuario/status/42?s=20"))

        #expect(modelo.aviso == .yaGuardado)
        #expect(modelo.elementos.count == 1)
    }

    @Test("Una captura rota no guarda nada y muestra su motivo")
    func roturaNoGuarda() async throws {
        let modelo = ModeloX(almacen: try almacenTemporal())

        await modelo.cargar()
        await modelo.recibirCaptura(try mensajeRoto())

        #expect(modelo.aviso == .rotura(.estructuraCambiada))
        #expect(modelo.elementos.isEmpty)
        #expect(modelo.fase == .vacio)
    }

    @Test("Un mensaje que no es JSON se rechaza sin tocar el almacén")
    func jsonInvalidoSeRechaza() async throws {
        let modelo = ModeloX(almacen: try almacenTemporal())

        await modelo.recibirCaptura(Data("no es json".utf8))

        guard case .fallo = modelo.aviso else {
            Issue.record("Se esperaba un fallo y llegó \(String(describing: modelo.aviso))")
            return
        }
        #expect(modelo.elementos.isEmpty)
    }

    @Test("El filtro busca sin distinguir mayúsculas ni tildes, en el texto y en el autor")
    func filtraPorTextoYAutor() async throws {
        let modelo = ModeloX(almacen: try almacenTemporal())
        await modelo.recibirCaptura(try mensaje(url: "https://x.com/ana/status/1", usuario: "ana", texto: "Modelo módelo de vídeo"))
        await modelo.recibirCaptura(try mensaje(url: "https://x.com/luis/status/2", usuario: "luis", texto: "Otro tema"))

        modelo.consulta = "VIDEO"
        #expect(modelo.filtrados.map(\.raiz.usuario) == ["ana"])

        modelo.consulta = ""
        modelo.filtros.autores = ["luis"]
        #expect(modelo.filtrados.map(\.raiz.usuario) == ["luis"])
        #expect(modelo.autores.map(\.usuario) == ["ana", "luis"])
    }

    @Test("Un archivo ilegible deja la sección en error y no lo sobrescribe")
    func archivoIlegibleEnError() async throws {
        let almacen = try almacenTemporal()
        let archivo = almacen.archivo
        let original = Data("no es JSON".utf8)
        try original.write(to: archivo)
        let modelo = ModeloX(almacen: almacen)

        await modelo.cargar()

        guard case .error = modelo.fase else {
            Issue.record("Se esperaba error y llegó \(modelo.fase)")
            return
        }
        #expect(try Data(contentsOf: archivo) == original)
    }

    @Test("Un aviso caduca al cabo de su plazo y no queda fijado en la pantalla")
    func avisoCaduca() async throws {
        let modelo = ModeloX(almacen: try almacenTemporal(), duracionAviso: .milliseconds(50))

        await modelo.recibirCaptura(try mensajeRoto())
        #expect(modelo.aviso == .rotura(.estructuraCambiada))

        try await PruebasWebX.esperar(2) { modelo.aviso == nil }
    }

    @Test("Un hilo que trae respuestas nuevas avisa de cuántas se añadieron")
    func hiloActualizadoAvisa() async throws {
        let modelo = ModeloX(almacen: try almacenTemporal())
        await modelo.recibirCaptura(try mensaje(url: "https://x.com/usuario/status/1"))

        await modelo.recibirCaptura(try JSONSerialization.data(withJSONObject: [
            "version": "x-dom-1",
            "paginaOrigen": "https://x.com/usuario/status/1",
            "diagnostico": ["articulos": 2, "conPermalink": 2],
            "publicaciones": [
                ["url": "https://x.com/usuario/status/1", "usuario": "usuario", "texto": "Uno", "medios": [], "enlaces": []],
                ["url": "https://x.com/usuario/status/2", "usuario": "usuario", "texto": "Dos", "medios": [], "enlaces": []],
            ],
        ] as [String: Any]))

        #expect(modelo.aviso == .hiloActualizado(nuevas: 1))
        #expect(modelo.elementos.count == 1)
    }
}
