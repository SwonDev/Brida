//
//  XMarcadorTests.swift — marcadores de Brida sobre elementos de X: migración, estados e integridad
//

import Foundation
import Testing
@testable import GestorModelosCore

@Suite("X · marcadores de Brida", .serialized, .estadoDePruebaPropio)
struct XMarcadorTests {
    private static let momento = Date(timeIntervalSince1970: 1_795_000_000)
    private static let idV1 = "6F1C2E4A-1B2C-4D5E-8F90-123456789ABC"

    private func directorioTemporal() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("x-marcador-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func captura(_ ids: [String]) throws -> CapturaX {
        try ValidadorCapturaX.validar([
            "version": "x-dom-1",
            "paginaOrigen": "https://x.com/usuario/status/\(ids[0])",
            "diagnostico": ["articulos": ids.count, "conPermalink": ids.count],
            "publicaciones": ids.map { id -> [String: Any] in
                [
                    "url": "https://x.com/usuario/status/\(id)", "usuario": "usuario",
                    "texto": "Publicación \(id)", "medios": [], "enlaces": [],
                ]
            },
        ] as [String: Any]).get()
    }

    /// Archivo tal como lo escribe la versión 1 (sin marcadores) o una versión con el marcador dado.
    private func contenido(version: Int, marcador: String? = nil) -> Data {
        let extra = marcador.map { ",\"marcador\":\($0)" } ?? ""
        return Data(#"""
        {"version":\#(version),"elementos":[{"id":"\#(Self.idV1)","clave":"https://x.com/usuario/status/42","coleccion":"Guardados","raiz":{"usuario":"usuario","identificador":"42","urlCanonica":"https://x.com/usuario/status/42","texto":"Probando Gemma","medios":[],"enlaces":[{"url":"https://github.com/owner/repo","acortado":false}]},"respuestas":[],"procedencia":{"origen":"botonBrida","capturadaEn":1795000000,"paginaOrigen":"https://x.com/usuario/status/42","versionSelectores":"x-dom-1"}\#(extra)}]}
        """#.utf8)
    }

    private func versionDel(_ archivo: URL) throws -> Int? {
        let objeto = try JSONSerialization.jsonObject(with: Data(contentsOf: archivo)) as? [String: Any]
        return objeto?["version"] as? Int
    }

    private func marcador(_ etiquetas: [String] = ["modelo"]) -> MarcadorBridaX {
        MarcadorBridaX(etiquetas: etiquetas, creado: Self.momento, actualizado: Self.momento)
    }

    private func elementoX(_ id: String, respuestas: [String] = [], marcador: MarcadorBridaX? = nil) -> ElementoX {
        func publicacion(_ n: String) -> PublicacionX {
            PublicacionX(
                usuario: "usuario", identificador: n, urlCanonica: "https://x.com/usuario/status/\(n)",
                texto: "Publicación \(n)", fecha: nil, medios: [], enlaces: []
            )
        }
        return ElementoX(
            id: UUID(),
            clave: "https://x.com/usuario/status/\(id)",
            coleccion: "Guardados",
            raiz: publicacion(id),
            respuestas: respuestas.map(publicacion),
            procedencia: ProcedenciaX(
                origen: .botonBrida, capturadaEn: Self.momento,
                paginaOrigen: "https://x.com/usuario/status/\(id)", versionSelectores: "x-dom-1"
            ),
            marcador: marcador
        )
    }

    @Test("Un archivo de la versión 1 se lee sin pérdida y, al marcar, pasa a la versión 2 conservando todo")
    func leeVersion1SinPerdida() async throws {
        let dir = try directorioTemporal()
        defer { try? FileManager.default.removeItem(at: dir) }
        let archivo = dir.appendingPathComponent("x.json")
        try contenido(version: 1).write(to: archivo)
        let almacen = AlmacenColeccionesX(archivo: archivo)
        let esperado = ElementoX(
            id: UUID(uuidString: Self.idV1)!,
            clave: "https://x.com/usuario/status/42",
            coleccion: "Guardados",
            raiz: PublicacionX(
                usuario: "usuario", identificador: "42", urlCanonica: "https://x.com/usuario/status/42",
                texto: "Probando Gemma", fecha: nil, medios: [],
                enlaces: [EnlaceX(url: URL(string: "https://github.com/owner/repo")!, acortado: false)]
            ),
            respuestas: [],
            procedencia: ProcedenciaX(
                origen: .botonBrida, capturadaEn: Self.momento,
                paginaOrigen: "https://x.com/usuario/status/42", versionSelectores: "x-dom-1"
            )
        )
        #expect(try await almacen.todos() == [esperado])

        try await almacen.marcar(esperado.id, marcador(["modelo"]))

        let reabierto = try await AlmacenColeccionesX(archivo: archivo).todos()
        #expect(reabierto.count == 1)
        #expect(reabierto[0].marcador == marcador(["modelo"]))
        var sinMarcador = reabierto[0]
        sinMarcador.marcador = nil
        #expect(sinMarcador == esperado)
        #expect(try versionDel(archivo) == 2)
    }

    @Test("Sin marcadores el archivo sigue en la versión 1, legible por la build anterior")
    func sinMarcadoresVersion1() async throws {
        let dir = try directorioTemporal()
        defer { try? FileManager.default.removeItem(at: dir) }
        let archivo = dir.appendingPathComponent("x.json")
        _ = try await AlmacenColeccionesX(archivo: archivo).guardar(captura(["1"]), ahora: Self.momento)

        #expect(try versionDel(archivo) == 1)
    }

    @Test("El marcador sobrevive a reabrir el almacén con sus etiquetas y sus dos estados")
    func idaYVuelta() async throws {
        let dir = try directorioTemporal()
        defer { try? FileManager.default.removeItem(at: dir) }
        let archivo = dir.appendingPathComponent("x.json")
        let almacen = AlmacenColeccionesX(archivo: archivo)
        guard case let .guardado(id) = try await almacen.guardar(captura(["1"]), ahora: Self.momento) else {
            Issue.record("La captura debía guardarse")
            return
        }
        var escrito = marcador(["modelo", "local"])
        escrito.investigacion = .parcial
        escrito.integracion = .requiereFirma

        try await almacen.marcar(id, escrito)

        #expect(try await AlmacenColeccionesX(archivo: archivo).todos().first?.marcador == escrito)
    }

    @Test("Los valores de los estados son el contrato en disco y no cambian")
    func valoresDeEstadoFijos() {
        #expect(EstadoInvestigacion.allCases.map(\.rawValue) ==
            ["pendiente", "en_curso", "completa", "parcial", "error", "descartada"])
        #expect(EstadoIntegracion.allCases.map(\.rawValue) ==
            ["no_propuesta", "propuesta", "requiere_firma", "aprobada", "descargando", "instalando",
             "humo", "lista", "rollback", "fallida", "incompatible", "rechazada"])
    }

    @Test("Un estado desconocido no se sobrescribe: el archivo queda intacto para recuperarlo")
    func estadoDesconocidoNoSobrescribe() async throws {
        let dir = try directorioTemporal()
        defer { try? FileManager.default.removeItem(at: dir) }
        let archivo = dir.appendingPathComponent("x.json")
        let original = contenido(version: 2, marcador: #"{"etiquetas":[],"creado":1795000000,"actualizado":1795000000,"investigacion":"pendiente","integracion":"magia"}"#)
        try original.write(to: archivo)
        let almacen = AlmacenColeccionesX(archivo: archivo)

        await #expect(throws: AlmacenColeccionesX.Fallo.archivoIlegible) {
            _ = try await almacen.todos()
        }
        await #expect(throws: AlmacenColeccionesX.Fallo.archivoIlegible) {
            try await almacen.marcar(UUID(uuidString: Self.idV1)!, marcador())
        }
        #expect(try Data(contentsOf: archivo) == original)
    }

    @Test("Una versión futura no se sobrescribe al marcar")
    func versionFuturaNoSobrescribe() async throws {
        let dir = try directorioTemporal()
        defer { try? FileManager.default.removeItem(at: dir) }
        let archivo = dir.appendingPathComponent("x.json")
        // La versión 5 ya es legible (lleva el análisis); la futura es la 6.
        let original = contenido(version: 6)
        try original.write(to: archivo)

        await #expect(throws: AlmacenColeccionesX.Fallo.versionNoSoportada(6)) {
            try await AlmacenColeccionesX(archivo: archivo).marcar(UUID(uuidString: Self.idV1)!, marcador())
        }
        #expect(try Data(contentsOf: archivo) == original)
    }

    @Test("Un marcador mal formado o un elemento inexistente no tocan el archivo")
    func entradaInvalidaNoEscribe() async throws {
        let dir = try directorioTemporal()
        defer { try? FileManager.default.removeItem(at: dir) }
        let archivo = dir.appendingPathComponent("x.json")
        let almacen = AlmacenColeccionesX(archivo: archivo)
        guard case let .guardado(id) = try await almacen.guardar(captura(["1"]), ahora: Self.momento) else {
            Issue.record("La captura debía guardarse")
            return
        }
        let antes = try Data(contentsOf: archivo)
        let malformados = [
            [""], [" modelo"], ["a", "a"], [String(repeating: "x", count: 41)],
            (1...21).map { "e\($0)" },
        ]
        for etiquetas in malformados {
            await #expect(throws: AlmacenColeccionesX.Fallo.marcadorNoValido) {
                try await almacen.marcar(id, marcador(etiquetas))
            }
        }
        await #expect(throws: AlmacenColeccionesX.Fallo.elementoNoEncontrado) {
            try await almacen.marcar(UUID(), marcador())
        }
        #expect(try Data(contentsOf: archivo) == antes)
    }

    @Test("Capturar otra vez un hilo marcado conserva su marcador")
    func fusionConservaMarcador() async throws {
        let dir = try directorioTemporal()
        defer { try? FileManager.default.removeItem(at: dir) }
        let archivo = dir.appendingPathComponent("x.json")
        let almacen = AlmacenColeccionesX(archivo: archivo)
        guard case let .guardado(id) = try await almacen.guardar(captura(["1", "2"]), ahora: Self.momento) else {
            Issue.record("El hilo debía guardarse")
            return
        }
        try await almacen.marcar(id, marcador(["hilo"]))

        let resultado = try await almacen.guardar(captura(["2", "3"]), ahora: Self.momento)

        #expect(resultado == .actualizado(id, nuevas: 1))
        let todos = try await almacen.todos()
        #expect(todos.count == 1)
        #expect(todos.first?.marcador?.etiquetas == ["hilo"])
    }

    @Test("Si el elemento más antiguo no tiene marcador, la fusión adopta el de otro miembro")
    func fusionAdoptaMarcadorAjeno() async throws {
        let dir = try directorioTemporal()
        defer { try? FileManager.default.removeItem(at: dir) }
        let archivo = dir.appendingPathComponent("x.json")
        let almacen = AlmacenColeccionesX(archivo: archivo)
        _ = try await almacen.guardar(captura(["1"]), ahora: Self.momento)
        guard case let .guardado(marcado) = try await almacen.guardar(captura(["5"]), ahora: Self.momento.addingTimeInterval(60)) else {
            Issue.record("La segunda captura debía guardarse")
            return
        }
        try await almacen.marcar(marcado, marcador(["hilo"]))

        _ = try await almacen.guardar(captura(["1", "5"]), ahora: Self.momento.addingTimeInterval(120))

        let todos = try await almacen.todos()
        #expect(todos.count == 1)
        #expect(todos.first?.marcador?.etiquetas == ["hilo"])
    }

    @Test("Unir dos publicaciones ya leídas junta lo que se sabía de cada una y la deja por leer")
    func fusionDeMarcadores() async throws {
        let dir = try directorioTemporal()
        defer { try? FileManager.default.removeItem(at: dir) }
        let archivo = dir.appendingPathComponent("x.json")
        let almacen = AlmacenColeccionesX(archivo: archivo)
        guard case let .guardado(a) = try await almacen.guardar(captura(["1"]), ahora: Self.momento),
              case let .guardado(b) = try await almacen.guardar(captura(["5"]), ahora: Self.momento) else {
            Issue.record("Las dos capturas debían guardarse")
            return
        }
        var uno = marcador(["uno"])
        uno.investigacion = .completa
        uno.tema = .video
        var dos = marcador(["dos"])
        dos.resumen = "Un resumen."
        try await almacen.marcar(a, uno)
        try await almacen.marcar(b, dos)

        // Llega por el menú Compartir, junto a otras: no puede dejar el buzón atascado.
        try await almacen.fusionarCapturas([captura(["9"]), captura(["1", "5"])], origen: .hojaCompartir, ahora: Self.momento)

        let todos = try await almacen.todos()
        #expect(todos.count == 2)
        let unido = try #require(todos.first { $0.id == a }?.marcador)
        #expect(unido.etiquetas == ["uno", "dos"])
        #expect(unido.tema == .video && unido.resumen == "Un resumen.")
        #expect(unido.investigacion == .pendiente)
    }

    @Test("Dos publicaciones que se integran de forma distinta no se unen solas y el archivo no cambia")
    func integracionesDistintasNoSeUnen() async throws {
        let dir = try directorioTemporal()
        defer { try? FileManager.default.removeItem(at: dir) }
        let archivo = dir.appendingPathComponent("x.json")
        let almacen = AlmacenColeccionesX(archivo: archivo)
        guard case let .guardado(a) = try await almacen.guardar(captura(["1"]), ahora: Self.momento),
              case let .guardado(b) = try await almacen.guardar(captura(["5"]), ahora: Self.momento) else {
            Issue.record("Las dos capturas debían guardarse")
            return
        }
        for (id, integracion) in [(a, EstadoIntegracion.lista), (b, .descargando)] {
            var propio = marcador()
            propio.integracion = integracion
            try await almacen.marcar(id, propio)
        }
        let antes = try Data(contentsOf: archivo)
        await #expect(throws: AlmacenColeccionesX.Fallo.marcadoresEnConflicto) {
            _ = try await almacen.guardar(captura(["1", "5"]), ahora: Self.momento)
        }
        #expect(try Data(contentsOf: archivo) == antes)
    }

    @Test("El análisis y los LoRA suben el archivo a la versión 5 y sobreviven al reabrir")
    func analisisVersion5() async throws {
        let dir = try directorioTemporal()
        defer { try? FileManager.default.removeItem(at: dir) }
        let archivo = dir.appendingPathComponent("x.json")
        let almacen = AlmacenColeccionesX(archivo: archivo)
        guard case let .guardado(id) = try await almacen.guardar(captura(["1"]), origen: .hojaCompartir, ahora: Self.momento) else {
            Issue.record("La captura debía guardarse")
            return
        }
        var analizado = marcador()
        analizado.tema = .tresD
        analizado.resumen = "Hace mallas."
        analizado.intentos = 2
        analizado.sinComprobar = true
        try await almacen.marcar(id, analizado)
        #expect(try versionDel(archivo) == 5)
        let leido1 = try await AlmacenColeccionesX(archivo: archivo).todos().first?.marcador
        #expect(leido1 == analizado)
        for resumen in ["", "Dos\nlíneas", String(repeating: "a", count: MarcadorBridaX.maximoResumen + 1)] {
            analizado.resumen = resumen
            await #expect(throws: AlmacenColeccionesX.Fallo.marcadorNoValido) { try await almacen.marcar(id, analizado) }
        }
    }

    @Test("Un análisis de lo que ya ha cambiado no se guarda")
    func analisisCaducado() async throws {
        let dir = try directorioTemporal()
        defer { try? FileManager.default.removeItem(at: dir) }
        let almacen = AlmacenColeccionesX(archivo: dir.appendingPathComponent("x.json"))
        _ = try await almacen.guardar(captura(["1"]), ahora: Self.momento)
        var leido = try #require(try await almacen.todos().first)
        leido.marcador = marcador(["viejo"])
        _ = try await almacen.guardar(captura(["1", "2"]), ahora: Self.momento)
        let leido2 = try await almacen.guardarAnalisis([leido]).isEmpty
        #expect(leido2)
        let leido3 = try await almacen.todos().first?.marcador
        #expect(leido3 == nil)
        var actual = try #require(try await almacen.todos().first)
        actual.marcador = marcador(["nuevo"])
        let leido4 = try await almacen.guardarAnalisis([actual])
        #expect(leido4 == [actual.id])
        let leido5 = try await almacen.todos().first?.marcador
        #expect(leido5 == marcador(["nuevo"]))
    }

    @Test("Una respuesta nueva deja el hilo por leer y conserva lo que ya se sabía")
    func hiloAmpliadoSeVuelveALeer() async throws {
        let dir = try directorioTemporal()
        defer { try? FileManager.default.removeItem(at: dir) }
        let almacen = AlmacenColeccionesX(archivo: dir.appendingPathComponent("x.json"))
        guard case let .guardado(id) = try await almacen.guardar(captura(["1"]), ahora: Self.momento) else {
            Issue.record("La captura debía guardarse")
            return
        }
        var leido = marcador()
        leido.investigacion = .completa
        leido.resumen = "Un resumen."
        try await almacen.marcar(id, leido)
        _ = try await almacen.guardar(captura(["1"]), ahora: Self.momento)
        let leido6 = try await almacen.todos().first?.marcador?.investigacion
        #expect(leido6 == .completa, "repetirla no cambia nada")
        _ = try await almacen.guardar(captura(["1", "2"]), ahora: Self.momento)
        let marcador = try #require(try await almacen.todos().first?.marcador)
        #expect(marcador.investigacion == .pendiente && marcador.resumen == "Un resumen.")
    }

    @Test("Mover de colección cambia solo la colección, y la de por omisión es la misma en los tres idiomas")
    func moverDeColeccion() async throws {
        let dir = try directorioTemporal()
        defer { try? FileManager.default.removeItem(at: dir) }
        let archivo = dir.appendingPathComponent("x.json")
        let almacen = AlmacenColeccionesX(archivo: archivo)
        guard case let .guardado(id) = try await almacen.guardar(captura(["1"]), ahora: Self.momento) else {
            Issue.record("La captura debía guardarse")
            return
        }
        try await almacen.mover(id, a: "  Para   el corto ")
        let leido7 = try await almacen.todos().first?.coleccion
        #expect(leido7 == "Para el corto")
        for traducida in ["Saved", "已保存", "Guardados"] {
            #expect(ColeccionX.esPorOmision(traducida))
            try await almacen.mover(id, a: traducida)
            let leido8 = try await almacen.todos().first?.coleccion
            #expect(leido8 == ColeccionX.porOmision)
        }
        let antes = try Data(contentsOf: archivo)
        for nombre in [" ", String(repeating: "a", count: ColeccionX.maximo + 1)] {
            await #expect(throws: AlmacenColeccionesX.Fallo.coleccionNoValida) { try await almacen.mover(id, a: nombre) }
        }
        await #expect(throws: AlmacenColeccionesX.Fallo.elementoNoEncontrado) { try await almacen.mover(UUID(), a: "Otra") }
        #expect(try Data(contentsOf: archivo) == antes)
    }

    @Test("La restauración fusionada conserva el marcador local y adopta el importado si no hay")
    func restauracionConservaMarcador() {
        let local = elementoX("1", marcador: marcador(["local"]))
        let importada = elementoX("1", respuestas: ["2"], marcador: marcador(["importado"]))
        let fusion = ExportadorBrida.fusionarColeccionesX(locales: [local], importadas: [importada])
        #expect(fusion.count == 1)
        #expect(fusion[0].marcador == marcador(["local"]))
        #expect(fusion[0].respuestas.map(\.identificador) == ["2"])

        let sinLocal = ExportadorBrida.fusionarColeccionesX(
            locales: [elementoX("1")], importadas: [importada]
        )
        #expect(sinLocal[0].marcador == marcador(["importado"]))
    }

    @Test("Un marcador importado mal formado invalida el elemento")
    func importacionRevalidaMarcador() {
        #expect(ExportadorBrida.esElementoXValido(elementoX("1", marcador: marcador(["ok"]))))
        #expect(!ExportadorBrida.esElementoXValido(elementoX("1", marcador: marcador([""]))))
    }

    @Test("Una fixture decodificable con un marcador inválido no se sobrescribe ni al mutar")
    func marcadorSemanticamenteInvalidoNoSobrescribe() async throws {
        let dir = try directorioTemporal()
        defer { try? FileManager.default.removeItem(at: dir) }
        let archivo = dir.appendingPathComponent("x.json")
        let original = contenido(version: 2, marcador: #"{"etiquetas":[""],"creado":1795000000,"actualizado":1795000000,"investigacion":"pendiente","integracion":"no_propuesta"}"#)
        try original.write(to: archivo)
        let almacen = AlmacenColeccionesX(archivo: archivo)

        await #expect(throws: AlmacenColeccionesX.Fallo.archivoIlegible) {
            _ = try await almacen.todos()
        }
        await #expect(throws: AlmacenColeccionesX.Fallo.archivoIlegible) {
            try await almacen.eliminar(UUID())
        }
        await #expect(throws: AlmacenColeccionesX.Fallo.archivoIlegible) {
            _ = try await almacen.guardar(captura(["9"]), ahora: Self.momento)
        }
        #expect(try Data(contentsOf: archivo) == original)
    }

    @Test("reemplazarTodos rechaza un marcador inválido y no toca el archivo")
    func reemplazarRechazaMarcadorInvalido() async throws {
        let dir = try directorioTemporal()
        defer { try? FileManager.default.removeItem(at: dir) }
        let archivo = dir.appendingPathComponent("x.json")
        let almacen = AlmacenColeccionesX(archivo: archivo)
        _ = try await almacen.guardar(captura(["1"]), ahora: Self.momento)
        let antes = try Data(contentsOf: archivo)
        let malo = elementoX("1", marcador: MarcadorBridaX(etiquetas: [""], creado: Self.momento, actualizado: Self.momento))

        await #expect(throws: AlmacenColeccionesX.Fallo.marcadorNoValido) {
            try await almacen.reemplazarTodos([malo])
        }
        #expect(try Data(contentsOf: archivo) == antes)
    }
}
