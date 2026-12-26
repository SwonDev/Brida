// portabilidad: fixture sintético — clave inventada para comprobar la redacción de la exportación
//
//  ActividadAsistenteFilasTests.swift — filas del bloque Asistente en Actividad y su exportación
//
//  La auditoría del servidor se lee como el Registro: la frase arriba y el momento debajo, las
//  repetidas seguidas agrupadas con su tramo y sus veces, los pasos internos fuera de la pantalla
//  y el resto detrás de «Más». La exportación incluye todos los registros, también los internos.
//

import Foundation
import GestorModelosCore
import SwiftUI
import Synchronization
import Testing
@testable import GestorModelos

nonisolated private func linea(_ herramienta: String, _ estado: String,
                               ts: String = "2026-11-30T10:19:03+00:00", causa: String? = nil,
                               confirmadoPor: String? = nil, confirmacionId: String? = nil, resumen: String? = nil) -> String {
    var campos = ["\"ts\":\"\(ts)\"", "\"herramienta\":\"\(herramienta)\"", "\"estado\":\"\(estado)\""]
    if let causa { campos.append("\"causa\":\"\(causa)\"") }
    if let confirmadoPor { campos.append("\"confirmado_por\":\"\(confirmadoPor)\"") }
    if let confirmacionId { campos.append("\"confirmacion_id\":\"\(confirmacionId)\"") }
    if let resumen { campos.append("\"resumen\":\(resumen)") }
    return "{" + campos.joined(separator: ",") + "}"
}

nonisolated private func auditoria(_ lineas: String...) -> [RegistroAuditoriaAsistente] {
    RegistroAuditoriaAsistente.leerJSONL(lineas.joined(separator: "\n"))
}

@Suite("Actividad · filas del Asistente", .estadoCompartidoEnSerie)
struct ActividadAsistenteFilasTests {

    @Test("Cada final se dice con una frase directa")
    func frasesDirectas() {
        let casos: [(String, String)] = [
            (linea("personal_favorito", "ejecutada"), "El Asistente cambió tus favoritos."),
            (linea("mcp__brida_personal_favorito", "ejecutada"), "El Asistente cambió tus favoritos."),
            (linea("modelo_borrar", "ejecutada", confirmadoPor: "app"), "El Asistente borró un modelo con tu permiso."),
            (linea("modelo_verificar", "ejecutada"), "El Asistente verificó los archivos de un modelo."),
            (linea("red_local_cambiar", "ejecutada"), "El Asistente abrió o cerró el acceso desde la red local."),
            (linea("cuentas_ver", "ejecutada"), "El Asistente consultó tus cuentas."),
            (linea("ui_navegar", "pendiente"), "El Asistente te pidió permiso para abrir una sección."),
            (linea("ui_navegar", "aprobada", confirmadoPor: "app"), "Diste permiso al Asistente para abrir una sección."),
            (linea("ui_navegar", "otro"), "El Asistente intentó abrir una sección; no consta cómo acabó."),
            (linea("ui_navegar", "ejecutada", resumen: #"{"tipo":"navegar","seccion":"favoritos"}"#), "El Asistente abrió Favoritos."),
            (linea("ui_navegar", "error", resumen: #"{"tipo":"navegar","seccion":"hf"}"#), "El Asistente no pudo abrir Hugging Face."),
            (linea("ui_navegar", "ejecutada", resumen: #"{"tipo":"navegar","seccion":"estudio","pestana":"video"}"#),
             "El Asistente abrió Vídeo, en Estudio."),
            (linea("ui_filtrar", "ejecutada", resumen: #"{"tipo":"filtrar","seccion":"hf"}"#),
             "El Asistente aplicó un filtro en Hugging Face."),
            (linea("ui_comando", "ejecutada", resumen: #"{"tipo":"comando","comando":"ver.seccion.motores"}"#),
             "El Asistente abrió Motores."),
            (linea("ui_comando", "ejecutada", resumen: #"{"tipo":"comando","comando":"ver.tema.ambar"}"#),
             "El Asistente cambió lo que se ve en Brida (Tema Ámbar)."),
            (linea("ui_comando", "error"), "El Asistente no pudo cambiar lo que se ve en Brida."),
            (linea("retirada_hace_tiempo", "ejecutada"), "El Asistente hizo una acción en Brida."),
        ]
        for (json, esperada) in casos {
            #expect(auditoria(json).map(PresentacionAsistente.fraseAuditoria) == [esperada])
        }
    }

    @Test("Equivocarse, fallar, no poder, no querer y no contestar se dicen distinto y nunca se juntan",
          arguments: ["es", "en", "zh-Hans"])
    func finalesDistintos(idioma: String) {
        let lineas = [
            linea("personal_favorito", "ejecutada"),
            linea("personal_favorito", "denegada", causa: "modelo"), linea("personal_favorito", "error", causa: "modelo"),
            linea("personal_favorito", "error", causa: "brida"), linea("personal_favorito", "error"),
            linea("personal_favorito", "denegada", causa: "veto"), linea("personal_favorito", "error", causa: "veto"),
            linea("personal_favorito", "denegada"),
            linea("personal_favorito", "cancelada", confirmadoPor: "app"),
            linea("personal_favorito", "denegada", causa: "caducada"),
        ]
        let registros = RegistroAuditoriaAsistente.leerJSONL(lineas.joined(separator: "\n"))
        #expect(registros.count == lineas.count)
        let plantillas = ["hecho", "equivocado", "fallo", "denegado", "cancelado", "caducado"].map {
            TextosZona02c.t("actividad.asistente.\($0)", "X", locale: Locale(identifier: idioma))
        }
        #expect(Set(plantillas).count == plantillas.count && !plantillas.contains { $0.contains("actividad.") })
        guard idioma == "es" else { return }
        let grupos = FiltroAsistenteActividad.grupos(registros)
        #expect(grupos.map(\.frase) == [
            "El Asistente cambió tus favoritos.",
            "El Asistente se equivocó al intentar cambiar tus favoritos.",
            "El Asistente no pudo cambiar tus favoritos.",
            "Brida no dejó al Asistente cambiar tus favoritos.",
            "No diste permiso al Asistente para cambiar tus favoritos.",
            "El permiso para cambiar tus favoritos caducó y no se hizo.",
        ])
        #expect(grupos.map(\.veces) == [1, 2, 2, 3, 1, 1])
    }

    @Test("Una causa que esta versión no conoce no deja la línea fuera del registro")
    func causaDesconocida() {
        let registros = auditoria(linea("estado", "error", causa: "nueva"))
        #expect(registros.map(PresentacionAsistente.fraseAuditoria) == ["El Asistente no pudo consultar el estado."])
    }

    @Test("Dos cambios distintos de la misma área van cada uno en su fila")
    func laMismaAreaNoSeJunta() {
        let nombres = ["modelo_verificar", "modelo_mover", "modelo_copiar", "archivo_importar", "red_local_cambiar", "puertos_cambiar",
                       "memoria_ver", "cuentas_ver"]
        let grupos = FiltroAsistenteActividad.grupos(
            RegistroAuditoriaAsistente.leerJSONL(nombres.map { linea($0, "ejecutada") }.joined(separator: "\n")))
        #expect(grupos.flatMap(\.registros).compactMap(\.herramienta) == nombres)
        #expect(grupos.map(\.veces) == nombres.map { _ in 1 })
    }

    @Test("Las repetidas seguidas se juntan con su tramo y sus veces")
    func agrupaRepetidasSeguidas() throws {
        let calendario = Calendar.current
        let base = try #require(calendario.date(from: DateComponents(
            year: 2026, month: 12, day: 2, hour: 10, minute: 0)))
        let fechas = [base, base.addingTimeInterval(600), base.addingTimeInterval(1200),
                      base.addingTimeInterval(1800)]
        let formato = ISO8601DateFormatter()
        let registros = RegistroAuditoriaAsistente.leerJSONL(fechas.map {
            linea("estado", "ejecutada", ts: formato.string(from: $0))
        }.joined(separator: "\n"))
        let grupos = FiltroAsistenteActividad.grupos(registros)
        let grupo = try #require(grupos.first)
        #expect(grupos.count == 1)
        #expect(grupo.veces == 4)
        #expect(grupo.registros.count == 4)
        #expect(grupo.frase == "El Asistente consultó cómo está Brida.")
        let tramo = try #require(RegistroEdicion.tramo(fechas))
        let veces = TextosZona02c.t("registro.veces", FormatoNumeros.entero(4))
        #expect(grupo.cuando == "\(tramo) · \(veces)")
        #expect(grupo.cuando.contains("4 veces"))

        let separados = auditoria(
            linea("estado", "ejecutada", ts: "2026-12-02T10:00:00+00:00"),
            linea("ui_navegar", "ejecutada", ts: "2026-12-02T10:05:00+00:00"),
            linea("estado", "ejecutada", ts: "2026-12-02T10:00:00+00:00"))
        let distintos = FiltroAsistenteActividad.grupos(separados)
        #expect(distintos.map(\.frase) == [
            "El Asistente consultó cómo está Brida.",
            "El Asistente abrió una sección.",
            "El Asistente consultó cómo está Brida.",
        ])
        #expect(distintos.map(\.veces) == [1, 1, 1])
        #expect(Set(distintos.map(\.id)).count == 3)
    }

    @Test("Los pasos internos no salen en pantalla ni separan lo que se repite")
    func pasosInternos() {
        let grupos = FiltroAsistenteActividad.grupos(auditoria(
            linea("estado", "ejecutada", ts: "2026-12-02T10:03:00+00:00"),
            linea("abrir_area", "ejecutada", ts: "2026-12-02T10:02:00+00:00"),
            linea("mcp__brida_abrir_area", "ejecutada", ts: "2026-12-02T10:02:00+00:00"),
            linea("estado", "ejecutada", ts: "2026-12-02T10:01:00+00:00")))
        #expect(grupos.map(\.frase) == ["El Asistente consultó cómo está Brida."])
        #expect(grupos.map(\.veces) == [2])
    }

    @Test("De siete grupos se enseñan cinco hasta pulsar Más")
    func cincoYMas() {
        let herramientas = ["estado", "ui_navegar", "ui_filtrar", "ui_comando", "ui_abrir_modelo",
                            "personal_favorito", "ui_estado"]
        let registros = RegistroAuditoriaAsistente.leerJSONL(herramientas.enumerated().map { indice, herramienta in
            linea(herramienta, "ejecutada", ts: "2026-12-02T10:0\(indice):00+00:00")
        }.joined(separator: "\n"))
        let grupos = FiltroAsistenteActividad.grupos(registros)
        #expect(grupos.count == 7)
        let cinco = FiltroAsistenteActividad.mostradas(grupos, todas: false)
        #expect(cinco.count == 5)
        #expect(cinco.map(\.id) == Array(grupos.prefix(5)).map(\.id))
        #expect(FiltroAsistenteActividad.mostradas(grupos, todas: true).count == 7)
    }

    @Test("La exportación lleva la auditoría entera, línea a línea y con los pasos internos")
    func exportacionCompleta() throws {
        let registros = auditoria(
            linea("ui_navegar", "ejecutada", ts: "2026-12-02T10:05:00+00:00", confirmadoPor: "app", confirmacionId: "sk-abcdefghij"),
            linea("ui_navegar", "aprobada", ts: "2026-12-02T10:04:00+00:00", confirmadoPor: "app", confirmacionId: "sk-abcdefghij"),
            linea("ui_navegar", "pendiente", ts: "2026-12-02T10:03:00+00:00", confirmacionId: "sk-abcdefghij"),
            linea("abrir_area", "ejecutada", ts: "2026-12-02T10:02:00+00:00"),
            linea("abrir_area", "ejecutada", ts: "2026-12-02T10:01:00+00:00"),
            linea("estado", "denegada", ts: "2026-11-02T10:00:00+00:00", causa: "modelo"))
        let ahora = try #require(RegistroEdicion.parsearFecha("2026-12-02T12:00:00+00:00"))
        func exportada(_ filtros: FiltrosRegistro) throws -> [[String: Any]] {
            let datos = try ExportacionActividad.datos([], auditoria: registros, filtros: filtros, ahora: ahora)
            #expect(!String(decoding: datos, as: UTF8.self).contains("sk-"))
            let objeto = try #require(try JSONSerialization.jsonObject(with: datos) as? [String: Any])
            return try #require(objeto["asistente"] as? [[String: Any]])
        }

        let entera = try exportada(FiltrosRegistro())
        try #require(entera.compactMap { $0["herramienta"] as? String }
            == ["ui_navegar", "ui_navegar", "ui_navegar", "abrir_area", "abrir_area", "estado"])
        #expect(entera.compactMap { $0["estado"] as? String }
            == ["ejecutada", "aprobada", "pendiente", "ejecutada", "ejecutada", "denegada"])
        #expect(entera[0]["confirmado_por"] as? String == "app")
        #expect(entera[0]["confirmacion_id"] as? String == "[redactado]")
        #expect(entera[3]["frase"] as? String == "El Asistente buscó la herramienta adecuada.")
        #expect(entera[5]["causa"] as? String == "modelo")
        #expect(entera[5]["frase"] as? String == "El Asistente se equivocó al intentar consultar el estado.")

        // Con un periodo elegido sale ese periodo, también con sus pasos internos.
        let reciente = try exportada(FiltrosRegistro(intervalo: .sieteDias))
        #expect(reciente.count == 5 && reciente.filter { $0["herramienta"] as? String == "abrir_area" }.count == 2)
    }
}

@Suite("Actividad · bloque Asistente en pantalla", .estadoCompartidoEnSerie)
@MainActor
struct ActividadAsistenteRenderTests {

    private static func marco(_ nodo: NSObject) -> NSRect? {
        (nodo.value(forKey: "accessibilityFrame") as? NSValue)?.rectValue
    }

    private static func nodo(_ escena: EscenaArbol, valor: String) -> NSObject? {
        escena.descendientes().first { EscenaArbol.texto($0, "accessibilityValue") == valor }
    }

    @Test("Cada fila pone la frase encima del momento y el botón Más enseña el resto")
    func filaYMas() async throws {
        let herramientas = ["estado", "ui_navegar", "ui_filtrar", "ui_comando", "ui_abrir_modelo",
                            "personal_favorito", "ui_estado"]
        let registros = RegistroAuditoriaAsistente.leerJSONL(herramientas.enumerated().map { indice, herramienta in
            linea(herramienta, "ejecutada", ts: "2026-12-02T10:0\(indice):00+00:00")
        }.joined(separator: "\n"))
        let defaults = DefaultsDePrueba.nuevo()
        let almacen = AlmacenApp(
            cliente: BackendCliente(ejecutor: EjecutorDoble { _ in nil }),
            lector: LectorLocalDoble(auditoriaDatos: registros),
            ahora: { MarcaFrescura.parsear("2026-12-02T12:00:00+00:00") ?? Date() })
        let escena = EscenaArbol(
            BloqueAsistenteActividad(registros: registros)
                .environment(almacen)
                .defaultAppStorage(defaults), ancho: 700, alto: 900)
        defer { escena.cerrar() }
        let grupos = FiltroAsistenteActividad.grupos(registros)
        let primera = try #require(grupos.first)
        let listo = await escena.esperar { escena.textos.contains(primera.frase) }
        #expect(listo, "Falta la primera fila: \(escena.textos)")
        #expect(escena.textos.contains(primera.cuando))
        let sexta = grupos[5]
        #expect(escena.textos.contains(primera.frase))
        #expect(!escena.textos.contains(sexta.frase), "La sexta fila espera al botón Más")

        let nodoFrase = try #require(Self.nodo(escena, valor: primera.frase))
        let nodoTiempo = try #require(Self.nodo(escena, valor: primera.cuando))
        let marcoFrase = try #require(Self.marco(nodoFrase))
        let marcoTiempo = try #require(Self.marco(nodoTiempo))
        #expect(marcoFrase.minY >= marcoTiempo.maxY && marcoFrase.minY - marcoTiempo.maxY < 24,
                "La frase va encima del momento: \(marcoFrase) / \(marcoTiempo)")

        #expect(escena.pulsar("Más"))
        let abierta = await escena.esperar { escena.textos.contains(sexta.frase) }
        #expect(abierta, "Al pulsar Más deben verse todos los grupos: \(escena.textos)")
        #expect(escena.nodo(etiqueta: "Menos") != nil)
        #expect(escena.pulsar("Menos"))
        let cerrada = await escena.esperar { !escena.textos.contains(sexta.frase) }
        #expect(cerrada)
    }

    @Test("Se agrupa al cambiar los datos o los filtros, no al pintar")
    func seCalculaUnaVez() async {
        let registros = RegistroAuditoriaAsistente.leerJSONL(
            ["estado", "ui_navegar", "ui_filtrar", "ui_comando", "ui_abrir_modelo", "personal_favorito", "modelo_borrar"]
                .map { linea($0, "ejecutada") }.joined(separator: "\n"))
        let calculos = Mutex(0)
        let defaults = DefaultsDePrueba.nuevo()
        let almacen = AlmacenApp(cliente: BackendCliente(ejecutor: EjecutorDoble { _ in nil }),
                                 lector: LectorLocalDoble(auditoriaDatos: registros))
        let escena = EscenaArbol(
            BloqueAsistenteActividad(registros: registros, agrupar: { pedido, ahora in
                calculos.withLock { $0 += 1 }
                return FiltroAsistenteActividad.agrupar(pedido, ahora: ahora)
            })
            .environment(almacen)
            .defaultAppStorage(defaults), ancho: 700, alto: 900)
        defer { escena.cerrar() }
        let ultima = "El Asistente borró un modelo."
        #expect(await escena.esperar { escena.nodo(etiqueta: "Más") != nil })
        for _ in 0..<3 {
            #expect(escena.pulsar("Más"))
            #expect(await escena.esperar { escena.textos.contains(ultima) })
            #expect(escena.pulsar("Menos"))
            #expect(await escena.esperar { !escena.textos.contains(ultima) })
        }
        #expect(calculos.withLock { $0 } == 1)

        defaults.set(SeveridadEvento.error.rawValue, forKey: ClavesRegistro.estado)
        #expect(await escena.esperar { escena.nodo(etiqueta: "Más") == nil })
        #expect(calculos.withLock { $0 } == 2)
    }
}
