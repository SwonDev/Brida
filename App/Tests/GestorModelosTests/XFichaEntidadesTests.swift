//
//  XFichaEntidadesTests.swift — ficha tipada, datos no confiables e integridad
//
//  Sin `@testable`: todo pasa por la API pública, igual que un consumidor externo. Cubren casos
//  válidos y malformados del validador JSON, el rechazo de campos
//  extra y de entidades sin evidencia, la conservación de textos de inyección como datos, y la cadena
//  completa salida → marcador → almacén → relectura con la versión 3 y su compatibilidad hacia atrás.
//

import Foundation
import GestorModelosCore
import Testing

@Suite("X · ficha de entidades tipada", .serialized, .estadoDePruebaPropio)
struct XFichaEntidadesTests {
    private static let momento = Date(timeIntervalSince1970: 1_795_000_000)
    private static let idV1 = "6F1C2E4A-1B2C-4D5E-8F90-123456789ABC"
    private static let tweet = "https://x.com/usuario/status/42"
    private static let repositorioHF = "https://huggingface.co/org-prueba/modelo-prueba"
    private static let instanteInvestigacion = "2026-12-13T10:00:00Z"

    // MARK: Helpers

    private func directorioTemporal() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("x-ficha-\(UUID().uuidString)", isDirectory: true)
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

    private func versionDel(_ archivo: URL) throws -> Int? {
        let objeto = try JSONSerialization.jsonObject(with: Data(contentsOf: archivo)) as? [String: Any]
        return objeto?["version"] as? Int
    }

    private static func entidad(
        nombre: String = "Modelo de prueba", id: String = "org-prueba/modelo-prueba", fuentes: [String] = [repositorioHF],
        evidencia: [EvidenciaX] = [EvidenciaX(texto: "Modelo de prueba disponible", url: tweet)], confianza: Double = 0.9,
        instante: String = instanteInvestigacion, bytes: Int? = nil, requisitos: [String] = []
    ) -> EntidadX {
        EntidadX(tipo: .modelo, nombre: nombre, canonicalId: id, urlsFuente: fuentes, evidencia: evidencia, confianza: confianza,
                 investigacion: FichaInvestigadaX(
                    repositorio: DatoInvestigadoX(instante: instante, valor: "org-prueba/modelo-prueba", fuente: repositorioHF),
                    licenciaSpdx: DatoInvestigadoX(instante: instante, valor: "Apache-2.0"),
                    bytes: DatoBytesX(valor: bytes), requisitos: requisitos))
    }

    // MARK: Invariantes

    @Test("Una entidad que no cumple sus límites se rechaza con el campo culpable")
    func invariantes() {
        #expect(EntidadX.falla(Self.entidad()) == nil)
        let prueba = EvidenciaX(texto: "Texto", url: Self.tweet)
        let casos: [(EntidadX, ErrorFichaX)] = [
            (Self.entidad(nombre: "  "), .valorVacio("nombre")),
            (Self.entidad(nombre: String(repeating: "a", count: EntidadX.maximoNombre + 1)), .limiteExcedido("nombre")),
            (Self.entidad(nombre: "Mode\u{7}lo"), .valorFueraRango("nombre")),
            (Self.entidad(id: "../fuera"), .identidadInvalida("../fuera")),
            (Self.entidad(id: "https://otro"), .identidadInvalida("https://otro")),
            (Self.entidad(fuentes: ["http://huggingface.co/a/b"]), .urlNoSegura("http://huggingface.co/a/b")),
            (Self.entidad(fuentes: ["javascript:alert(1)"]), .urlNoSegura("javascript:alert(1)")),
            (Self.entidad(fuentes: Array(repeating: Self.repositorioHF, count: EntidadX.maximoUrlsFuente + 1)), .limiteExcedido("urls_fuente")),
            (Self.entidad(evidencia: []), .evidenciaAusente),
            (Self.entidad(evidencia: Array(repeating: prueba, count: EntidadX.maximoEvidencia + 1)), .limiteExcedido("evidencia")),
            (Self.entidad(evidencia: [EvidenciaX(texto: "Texto", url: "file:///etc/passwd")]), .urlNoSegura("file:///etc/passwd")),
            (Self.entidad(confianza: 1.1), .valorFueraRango("confianza")),
            (Self.entidad(instante: "ayer"), .valorFueraRango("instante")),
            (Self.entidad(bytes: -1), .valorFueraRango("bytes")),
            (Self.entidad(requisitos: [" "]), .valorVacio("requisitos")),
        ]
        for (entidad, fallo) in casos { #expect(EntidadX.falla(entidad) == fallo) }
    }

    // MARK: Cadena completa con el almacén (consumidor de la ficha)

    @Test("Una entidad se guarda en el marcador, sube a la versión 3 y sobrevive al reabrir")
    func idaYVueltaPorElAlmacen() async throws {
        let dir = try directorioTemporal()
        defer { try? FileManager.default.removeItem(at: dir) }
        let archivo = dir.appendingPathComponent("x.json")
        let almacen = AlmacenColeccionesX(archivo: archivo)
        guard case let .guardado(id) = try await almacen.guardar(captura(["42"]), ahora: Self.momento) else {
            Issue.record("La captura debía guardarse")
            return
        }
        let entidad = Self.entidad()
        let marcador = MarcadorBridaX(
            etiquetas: ["modelo"], creado: Self.momento, actualizado: Self.momento,
            investigacion: .enCurso, entidades: [entidad]
        )
        try await almacen.marcar(id, marcador)
        #expect(try versionDel(archivo) == 3)
        let reabierto = try await AlmacenColeccionesX(archivo: archivo).todos()
        #expect(reabierto.first?.marcador == marcador)
        #expect(reabierto.first?.marcador?.entidades == [entidad])
    }

    @Test("Marcar dos veces con la misma entidad no la duplica (segunda pasada)")
    func segundaPasadaNoDuplicaEntidades() async throws {
        let dir = try directorioTemporal()
        defer { try? FileManager.default.removeItem(at: dir) }
        let archivo = dir.appendingPathComponent("x.json")
        let almacen = AlmacenColeccionesX(archivo: archivo)
        guard case let .guardado(id) = try await almacen.guardar(captura(["42"]), ahora: Self.momento) else {
            Issue.record("La captura debía guardarse")
            return
        }
        let entidad = Self.entidad()
        let marcador = MarcadorBridaX(etiquetas: ["modelo"], creado: Self.momento, actualizado: Self.momento, entidades: [entidad])
        try await almacen.marcar(id, marcador)
        try await almacen.marcar(id, marcador)
        let reabierto = try await AlmacenColeccionesX(archivo: archivo).todos()
        #expect(reabierto.first?.marcador?.entidades == [entidad])
        #expect(try versionDel(archivo) == 3)
    }

    @Test("Al quitar la última entidad el archivo vuelve a la versión 2")
    func quitarUltimaEntidadVuelveAVersion2() async throws {
        let dir = try directorioTemporal()
        defer { try? FileManager.default.removeItem(at: dir) }
        let archivo = dir.appendingPathComponent("x.json")
        let almacen = AlmacenColeccionesX(archivo: archivo)
        guard case let .guardado(id) = try await almacen.guardar(captura(["42"]), ahora: Self.momento) else {
            Issue.record("La captura debía guardarse")
            return
        }
        let entidad = Self.entidad()
        try await almacen.marcar(id, MarcadorBridaX(etiquetas: ["modelo"], creado: Self.momento, actualizado: Self.momento, entidades: [entidad]))
        #expect(try versionDel(archivo) == 3)
        try await almacen.marcar(id, MarcadorBridaX(etiquetas: ["modelo"], creado: Self.momento, actualizado: Self.momento))
        #expect(try versionDel(archivo) == 2)
        let reabierto = try await AlmacenColeccionesX(archivo: archivo).todos()
        #expect(reabierto.first?.marcador?.entidades == [])
    }

    @Test("Un archivo de la versión 2 sin el campo entidades se lee sin pérdida")
    func version2SinEntidadesSeLee() async throws {
        let dir = try directorioTemporal()
        defer { try? FileManager.default.removeItem(at: dir) }
        let archivo = dir.appendingPathComponent("x.json")
        // Tal como lo escribe la build anterior: un marcador sin «entidades».
        let anterior = Data(#"""
        {"version":2,"elementos":[{"id":"6F1C2E4A-1B2C-4D5E-8F90-123456789ABC","clave":"https://x.com/usuario/status/42","coleccion":"Guardados","raiz":{"usuario":"usuario","identificador":"42","urlCanonica":"https://x.com/usuario/status/42","texto":"Probando","medios":[],"enlaces":[]},"respuestas":[],"procedencia":{"origen":"botonBrida","capturadaEn":1795000000,"paginaOrigen":"https://x.com/usuario/status/42","versionSelectores":"x-dom-1"},"marcador":{"etiquetas":["modelo"],"creado":1795000000,"actualizado":1795000000,"investigacion":"pendiente","integracion":"no_propuesta"}}]}
        """#.utf8)
        try anterior.write(to: archivo)
        let leido = try await AlmacenColeccionesX(archivo: archivo).todos()
        #expect(leido.first?.marcador?.entidades == [])
        #expect(leido.first?.marcador?.etiquetas == ["modelo"])
        #expect(try versionDel(archivo) == 2)
    }

    @Test("Marcar con una entidad inválida no toca el archivo")
    func marcarEntidadInvalidaNoEscribe() async throws {
        let dir = try directorioTemporal()
        defer { try? FileManager.default.removeItem(at: dir) }
        let archivo = dir.appendingPathComponent("x.json")
        let almacen = AlmacenColeccionesX(archivo: archivo)
        guard case let .guardado(id) = try await almacen.guardar(captura(["42"]), ahora: Self.momento) else {
            Issue.record("La captura debía guardarse")
            return
        }
        let antes = try Data(contentsOf: archivo)
        let invalida = EntidadX(
            tipo: .modelo, nombre: "Modelo de prueba", canonicalId: "org-prueba/modelo-prueba",
            urlsFuente: [Self.repositorioHF], evidencia: [], confianza: 0.9,
            investigacion: FichaInvestigadaX(
                repositorio: DatoInvestigadoX(instante: Self.instanteInvestigacion),
                licenciaSpdx: DatoInvestigadoX(instante: Self.instanteInvestigacion)
            )
        )
        await #expect(throws: AlmacenColeccionesX.Fallo.marcadorNoValido) {
            try await almacen.marcar(id, MarcadorBridaX(etiquetas: ["modelo"], creado: Self.momento, actualizado: Self.momento, entidades: [invalida]))
        }
        #expect(try Data(contentsOf: archivo) == antes)
    }

    @Test("Una entidad malformada en el archivo hace ilegible el almacén y no se sobrescribe")
    func entidadMalformadaNoSobrescribe() async throws {
        let dir = try directorioTemporal()
        defer { try? FileManager.default.removeItem(at: dir) }
        let archivo = dir.appendingPathComponent("x.json")
        let corrupto = try Self.archivoConEntidadMalformada()
        try corrupto.write(to: archivo)
        await #expect(throws: AlmacenColeccionesX.Fallo.archivoIlegible) {
            _ = try await AlmacenColeccionesX(archivo: archivo).todos()
        }
        #expect(try Data(contentsOf: archivo) == corrupto)
    }

    /// Archivo versión 3 con una entidad que decodifica pero no cumple sus invariantes (sin evidencia).
    private static func archivoConEntidadMalformada() throws -> Data {
        let entidad: [String: Any] = [
            "tipo": "modelo", "nombre": "Modelo de prueba", "canonicalId": "org-prueba/modelo-prueba",
            "urlsFuente": [repositorioHF], "evidencia": [], "confianza": 0.9,
            "investigacion": [
                "repositorio": ["instante": Self.instanteInvestigacion, "valor": "org-prueba/modelo-prueba"],
                "licenciaSpdx": ["instante": Self.instanteInvestigacion, "valor": "Apache-2.0"],
                "bytes": [:],
                "requisitos": [],
                "appleSilicon": ["mlx": "desconocido", "llamaCpp": "desconocido"],
                "vigencia": ["estado": "incierto", "evidencia": []],
            ],
        ]
        let marcador: [String: Any] = [
            "etiquetas": ["modelo"], "creado": 1_795_000_000, "actualizado": 1_795_000_000,
            "investigacion": "pendiente", "integracion": "no_propuesta", "entidades": [entidad],
        ]
        let raiz: [String: Any] = [
            "usuario": "usuario", "identificador": "42", "urlCanonica": tweet,
            "texto": "Probando", "medios": [], "enlaces": [],
        ]
        let procedencia: [String: Any] = [
            "origen": "botonBrida", "capturadaEn": 1_795_000_000,
            "paginaOrigen": tweet, "versionSelectores": "x-dom-1",
        ]
        let elemento: [String: Any] = [
            "id": idV1, "clave": tweet, "coleccion": "Guardados",
            "raiz": raiz, "respuestas": [], "procedencia": procedencia, "marcador": marcador,
        ]
        return try JSONSerialization.data(withJSONObject: ["version": 3, "elementos": [elemento]])
    }
}
