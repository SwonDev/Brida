//
//  ExportacionUso.swift — CSV/JSON solo de los agregados recibidos
//
//  La serialización ocurre en la app, pero el contenido se construye con una
//  lista blanca de campos de `uso`: nunca prompts, respuestas, identificadores
//  de cliente, credenciales ni tokens. El destino se elige explícitamente.
//

import AppKit
import Foundation
import GestorModelosCore

enum FormatoExportacionUso: String, CaseIterable, Sendable {
    case csv, json

    var extensionArchivo: String { rawValue }
}

enum ExportadorUso {
    static let cabeceraCSV = [
        "periodo", "modelo", "motor", "version", "peticiones", "prompt_tokens",
        "completion_tokens", "cached_tokens", "tasa_cache", "informa_cache",
        "ttft_medio_s", "prefill_medio_s", "prefill_tok_s", "decode_tok_s",
    ]

    /// Solo los campos agregados publicados por `uso`. Un campo ausente se
    /// escribe vacío; nunca se inventa un cero.
    static func csv(_ uso: RespuestaUso) -> String {
        var lineas = [cabeceraCSV.joined(separator: ",")]
        for fila in uso.filas {
            var valores: [String] = [fila.periodo, fila.modelo, fila.motor]
            valores.append(fila.version ?? "")
            valores.append(String(fila.peticiones))
            valores.append(String(fila.promptTokens))
            valores.append(String(fila.completionTokens))
            for opcional in [
                fila.cachedTokens.map(Double.init), fila.tasaCache, fila.informaCache,
                fila.ttftMedioS, fila.prefillMedioS, fila.prefillTokS, fila.decodeTokS,
            ] {
                valores.append(opcional.map { String($0) } ?? "")
            }
            lineas.append(valores.map(escapar).joined(separator: ","))
        }
        return lineas.joined(separator: "\n") + "\n"
    }

    static func json(_ uso: RespuestaUso, rangoDias: Int, coste: CosteEvitado? = nil) throws -> String {
        var objeto: [String: Any] = [
            "fuente": "servicio local uso",
            "rango_dias": rangoDias,
            "filas": uso.filas.map { fila in
                var campo: [String: Any] = [
                    "periodo": fila.periodo, "modelo": fila.modelo, "motor": fila.motor,
                    "peticiones": fila.peticiones, "prompt_tokens": fila.promptTokens,
                    "completion_tokens": fila.completionTokens,
                ]
                for (clave, valor) in [
                    ("version", fila.version.map { $0 as Any }),
                    ("cached_tokens", fila.cachedTokens.map { $0 as Any }),
                    ("tasa_cache", fila.tasaCache.map { $0 as Any }),
                    ("informa_cache", fila.informaCache.map { $0 as Any }),
                    ("ttft_medio_s", fila.ttftMedioS.map { $0 as Any }),
                    ("prefill_medio_s", fila.prefillMedioS.map { $0 as Any }),
                    ("prefill_tok_s", fila.prefillTokS.map { $0 as Any }),
                    ("decode_tok_s", fila.decodeTokS.map { $0 as Any }),
                ] { if let valor { campo[clave] = valor } }
                return campo
            },
            "cache": uso.cache.map { fila in
                var campo: [String: Any] = [
                    "modelo": fila.modelo, "motor": fila.motor,
                    "peticiones": fila.peticiones, "informa_cache": fila.informaCache,
                ]
                if let valor = fila.tasaCache { campo["tasa_cache"] = valor }
                if let valor = fila.version { campo["version"] = valor }
                if let valor = fila.desde { campo["desde"] = valor }
                if let valor = fila.hasta { campo["hasta"] = valor }
                return campo
            },
            "regresiones": uso.regresiones,
        ]
        if let coste {
            objeto["coste_evitado"] = [
                "entrada_tokens": coste.entradaTokens,
                "cache_tokens": coste.cacheTokens,
                "salida_tokens": coste.salidaTokens,
                "entrada_usd": coste.entradaUsd,
                "cache_usd": coste.cacheUsd,
                "salida_usd": coste.salidaUsd,
                "total_usd": coste.totalUsd,
                "vigencia": coste.vigencia,
                "editada_en": coste.editadaEn,
                "fuente": coste.fuente,
                "consultada_en": coste.consultadaEn,
                "caducada": coste.esAntigua,
                "alcance": AlcanceCoste.texto,
            ]
        }
        let datos = try JSONSerialization.data(withJSONObject: objeto, options: [.prettyPrinted, .sortedKeys])
        return String(decoding: datos, as: UTF8.self) + "\n"
    }

    /// NSSavePanel: la persona elige la ruta. Cancelación y error se informan.
    /// Nombre por defecto del archivo exportado: fecha ISO canónica del día del guardado.
    static func nombrePorDefecto(formato: FormatoExportacionUso) -> String {
        "brida-uso-\(fechaArchivo()).\(formato.extensionArchivo)"
    }

    @MainActor
    static func guardar(_ texto: String, formato: FormatoExportacionUso) -> Result<URL, Error>? {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = nombrePorDefecto(formato: formato)
        panel.allowedContentTypes = [formato == .csv ? .commaSeparatedText : .json]
        panel.message = TextosZona02a.t("zona02a.exportacionusoswift.001")
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        do {
            try texto.write(to: url, atomically: true, encoding: .utf8)
            return .success(url)
        } catch {
            return .failure(error)
        }
    }

    private static func escapar(_ valor: String) -> String {
        valor.contains(",") || valor.contains("\"") || valor.contains("\n")
            ? "\"" + valor.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : valor
    }

    private static func fechaArchivo() -> String {
        let formato = DateFormatter()
        formato.locale = Locale(identifier: "en_US_POSIX")
        formato.calendar = Calendar(identifier: .gregorian)
        formato.dateFormat = "yyyy-MM-dd"
        return formato.string(from: Date())
    }
}
