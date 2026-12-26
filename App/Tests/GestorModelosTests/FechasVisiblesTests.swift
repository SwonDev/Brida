// portabilidad: fixture sintético — avisos y registros inventados para comprobar el formato de las fechas
//
//  FechasVisiblesTests — ninguna fecha llega a la pantalla como la escribe el backend
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Fechas visibles: hora local y formato de la app", .estadoDePruebaPropio)
@MainActor
struct FechasVisiblesTests {
    private static let iso = "2026-12-23T11:50:52+00:00"

    /// La hora local de este Mac para la fecha de la prueba.
    private func local() throws -> String {
        FormatoNumeros.fecha(try #require(FormatoNumeros.parsearFecha(Self.iso)))
    }

    private func evento(_ id: String, _ resumen: String, severidad: String = "aviso") throws -> EventoActividad {
        try JSONDecoder().decode(EventoActividad.self, from: JSONSerialization.data(withJSONObject: [
            "id": id, "fecha": Self.iso, "fuente": "vigilante", "severidad": severidad,
            "tipo": "incidencia", "resumen": resumen, "detalle_redactado": NSNull(),
        ] as [String: Any]))
    }

    @Test("Inicio › Ahora: la incidencia lleva la hora local, no el texto del backend")
    func avisosDeInicio() throws {
        let avisos = InicioGaleria.avisosAhora([try evento("a", "El motor no arrancó", severidad: "error")])
        let aviso = try #require(avisos.first)
        #expect(aviso.fecha == (try local()))
        #expect(!PresentacionFechas.contieneISO(aviso.texto + aviso.fecha))
        #expect(aviso.esError)
    }

    @Test("Inicio › Ahora: dos avisos iguales salen una vez, aunque compartan identificador")
    func avisosSinRepetir() throws {
        let avisos = InicioGaleria.avisosAhora([
            try evento("x", "Splash dejó de responder"), try evento("x", "Splash dejó de responder"),
            try evento("x", "Queda poco espacio"), try evento("i", "Todo en orden", severidad: "info"),
        ])
        #expect(avisos.map(\.texto) == ["Splash dejó de responder", "Queda poco espacio"])
        #expect(Set(avisos.map(\.id)).count == 2)
    }

    @Test("Inicio › Ahora: el botón de un aviso hace lo que dice el aviso; un suceso pasado no lleva botón")
    func botonDelAviso() throws {
        let aviso = AvisoVigilante(id: "acceso:por-renovar", texto: "Pulsa «Arreglar»", desde: 1,
                                   accion: "arreglar:acceso_por_renovar:acceso")
        let rutas = AvisoVigilante(id: "rutas:muertas", texto: "Rutas", desde: 1, accion: "reparar-rutas")
        let vigilante = DatosVigilante(avisos: 2, servicios: 1, serviciosConFallos: 0, ultima: 1, avisosDetallados: [aviso, rutas])
        let avisos = InicioGaleria.avisosAhora([try evento("acceso:por-renovar", "Pulsa «Arreglar»"),
                                                try evento("rutas:muertas", "Rutas")], vigilante: vigilante)
        #expect(avisos.map(\.destino) == [.arreglar(instancia: "acceso_por_renovar:acceso"), .avisos])
        #expect(avisos.first?.destino?.titulo == "Arreglar")
        let estado = EstadoSecciones(defaults: DefaultsDePrueba.nuevo())
        let seccion = estado.seccion
        var reparada: String?
        EnlaceBridaEnrutador.enrutar(try #require(avisos.first?.destino?.enlace).absoluteString, estado: estado, panel: PanelGlobal(),
                                     arreglar: { reparada = $0 })
        #expect(reparada == "acceso_por_renovar:acceso" && estado.seccion == seccion, "abre la reparación sin salir de Inicio")
        #expect(InicioGaleria.avisosAhora([try evento("op-1", "Falló una descarga")], vigilante: vigilante).first?.destino == nil)
    }

    @Test("El centro de avisos y la auditoría del Asistente traducen las fechas de sus textos")
    func avisosYAuditoria() throws {
        let fila = FilaCentroAviso(fuente: .brida(EntradaCentroAviso(
            id: "b", tipo: .avisoVigilante, titulo: "Aviso", cuerpo: "Prueba fallida el \(Self.iso)", fecha: 1)))
        #expect(!PresentacionFechas.contieneISO(fila.texto))
        #expect(fila.texto.contains(try local()))

        let registro = try JSONDecoder().decode(RegistroAuditoriaAsistente.self, from: Data(
            #"{"ts": "\#(Self.iso)", "herramienta": "ui_filtrar", "estado": "ok"}"#.utf8))
        let auditoria = try #require(FiltroAsistenteActividad.grupos([registro]).first)
        let local = try local()
        #expect(!PresentacionFechas.contieneISO(auditoria.frase + auditoria.cuando))
        #expect(auditoria.cuando.contains(local))
        #expect(!auditoria.frase.contains(local))
    }

    @Test("Las métricas de la ficha y de Inicio ya llevan la fecha legible")
    func metricasDePrompt() throws {
        let medidas = try JSONDecoder().decode(RespuestaMedidas.self, from: JSONSerialization.data(withJSONObject: [
            "modelo-x": ["splash": ["benchmark": [
                "fecha": Self.iso, "modelo": "modelo-x", "motor": "splash", "tipo": "benchmark",
                "estado": "ok", "tok_s_mediana": 40.0,
            ] as [String: Any]]],
        ]))
        let metrica = try #require(Rendimiento.prompt(modeloId: "modelo-x", medidas: medidas).first)
        #expect(metrica.fecha == (try local()))
    }

    // MARK: Guarda del código

    /// Campos de fecha que el backend entrega como texto.
    private static let campos = [
        "fecha", "fechaAlta", "fechaCaducidad", "benchmarkFecha", "capturado", "sueltosCapturado", "actualizado",
        "anadido", "calibrado", "comprobado", "consultadaEn", "creada", "creado", "creadoHF", "editadaEn",
        "earlyAccessEndsAt", "accesoAnticipadoHasta", "esperandoDesde", "expiraEn", "caduca", "generado", "medidoEn",
        "publicado", "publicada", "registradaEl", "registroMtime", "terminada", "ultimaActividad",
        "ultimaComprobacion", "ultimaRecogida", "ts",
    ].joined(separator: "|")

    /// Quita de una línea lo que no enseña una fecha cruda: claves de texto, llamadas a un formateador,
    /// desempaquetados y las métricas que ya llegan formateadas.
    private static let inofensivo = [
        #""[^"\\]*""#,
        #"(?:FormatoNumeros\.\w+|MarcaFrescura(?:\.\w+)?|PresentacionFechas\.\w+|PresentacionCatalogo\.\w+|tiempoRelativo|antiguedad|textoActualizado|\b\w*[fF]echa\w*)\((?:[^()]|\([^()]*\))*\)"#,
        #"\b(?:if|guard) let \w+ = [\w.?]+"#,
        #"\btexto: [\w.?]+, fuente:"#,
        #"\b(?:prompt|metrica)\.fecha\b"#,
    ]

    /// Fecha cruda que entra en un texto de la interfaz.
    static func enseñaFechaCruda(_ linea: String) -> Bool {
        let codigo = inofensivo.reduce(linea) {
            $0.replacingOccurrences(of: $1, with: " ", options: .regularExpression)
        }
        // Identidades y claves internas, que no se ven.
        if codigo.range(of: #"\bid\b *[:=]|var id\b|insert\(|\|\\\("#, options: .regularExpression) != nil { return false }
        let destino = #"\b(?:Text|CampoAsistente|FilaClaveValor|EtiquetaBrida|linea|campo|fila|dato|t|texto|tooltipBrida|accessibilityLabel|accessibilityValue|partes\.append)\(|\\\("#
        let campo = #"(?<=[\w)\]?])\.(?:\#(campos))\b(?! *(?:[(:=!<>]|\.map|\.formatted|\?\.))"#
        guard let inicio = codigo.range(of: destino, options: .regularExpression) else { return false }
        return codigo.range(of: campo, options: .regularExpression, range: inicio.lowerBound..<codigo.endIndex) != nil
    }

    @Test("Ninguna vista escribe una fecha del backend sin pasar por el formato común")
    func codigoSinFechasCrudas() throws {
        // La guarda reconoce el fallo que se vio en Inicio y no se queja de su arreglo.
        #expect(Self.enseñaFechaCruda("Text(alerta.fecha)"))
        #expect(Self.enseñaFechaCruda(#"FilaClaveValor(TextosZona02c.t("x.fecha"), descarga.creado ?? "", anchoClave: 96)"#))
        #expect(Self.enseñaFechaCruda(#"let detalle = "Leído el \(estado.capturado)""#))
        #expect(!Self.enseñaFechaCruda("Text(FormatoNumeros.fecha(texto: alerta.fecha))"))

        let fuentes = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources")
        let archivos = try #require(FileManager.default.enumerator(at: fuentes, includingPropertiesForKeys: nil))
        var revisados = 0
        for case let archivo as URL in archivos where archivo.pathExtension == "swift" {
            revisados += 1
            let lineas = try String(contentsOf: archivo, encoding: .utf8).components(separatedBy: "\n")
            for (numero, linea) in lineas.enumerated()
            where !linea.trimmingCharacters(in: .whitespaces).hasPrefix("//") && Self.enseñaFechaCruda(linea) {
                Issue.record("Fecha sin formato en \(archivo.lastPathComponent):\(numero + 1) → \(linea.trimmingCharacters(in: .whitespaces))")
            }
        }
        #expect(revisados > 100)
    }
}
