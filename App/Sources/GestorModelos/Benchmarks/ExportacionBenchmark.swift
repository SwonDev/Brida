//
//  ExportacionBenchmark.swift — exportación local sin red
//
//  JSON versionado como registro completo y CSV como resumen con unidades en
//  cada fila. Solo campos publicados por `benchmark-ejecutar`: sin prompts,
//  entradas, rutas privadas, secretos ni telemetría. La persona elige el
//  destino.
//

import AppKit
import Foundation
import GestorModelosCore

enum FormatoExportacionBenchmark: String, CaseIterable, Sendable {
    case json, csv

    var extensionArchivo: String { rawValue }
    var titulo: String { self == .json ? TextosZona02a.t("zona02a.benchmarksexportacionbenchmarksw.001") : TextosZona02a.t("zona02a.benchmarksexportacionbenchmarksw.004") }
}

enum ExportacionBenchmark {
    static let esquema = 1
    static let cabeceraCSV = ["job_id", "fecha", "estado", "modelo", "motor", "revision",
                             "cuantizacion", "contexto", "perfil", "cache", "chip", "ram_gib",
                             "macos", "concurrente", "metrica", "valor", "unidad"]

    /// ISO 8601 en UTC; se pasa desde la vista para que el JSON sea reproducible.
    static func fechaISO(_ fecha: Date = Date()) -> String {
        let formato = ISO8601DateFormatter()
        formato.formatOptions = [.withInternetDateTime]
        return formato.string(from: fecha)
    }

    static func json(_ ejecuciones: [EjecucionBenchmark], fecha: String) throws -> String {
        let objeto: [String: Any] = [
            "esquema": esquema,
            "generado": fecha,
            "procedencia": TextosZona02a.t("zona02a.benchmarksexportacionbenchmarksw.005"),
            "definiciones": MetricaBenchmark.catalogo.reduce(into: [String: Any]()) { resultado, metrica in
                resultado[metrica.clave] = ["titulo": metrica.titulo, "unidad": metrica.unidad]
            },
            "muestras": ejecuciones.map { muestra($0) },
        ]
        let datos = try JSONSerialization.data(withJSONObject: objeto, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        return String(decoding: datos, as: UTF8.self) + "\n"
    }

    static func csv(_ ejecuciones: [EjecucionBenchmark]) -> String {
        var lineas = [cabeceraCSV.joined(separator: ",")]
        for ejecucion in ejecuciones {
            let base = [
                ejecucion.jobId, ejecucion.fecha ?? "", ejecucion.estado, ejecucion.modelo,
                ejecucion.motor, ejecucion.revision ?? "", ejecucion.cuantizacion ?? "",
                ejecucion.contexto.map(String.init) ?? "", ejecucion.perfil ?? "", ejecucion.cache ?? "",
                ejecucion.chip ?? "", ejecucion.ramGib.map { String($0) } ?? "",
                ejecucion.macos ?? "", ejecucion.concurrente.map { $0 ? TextosZona02a.t("zona02a.benchmarksexportacionbenchmarksw.003") : "no" } ?? "",
            ]
            for metrica in MetricaBenchmark.catalogo {
                guard let valor = metrica.valor(en: ejecucion.resultado) else { continue }
                lineas.append((base + [metrica.clave, String(valor), metrica.unidad]).map(escapar).joined(separator: ","))
            }
            for (longitud, valor) in ejecucion.resultado?.prefillPorLongitud.sorted(by: { $0.key < $1.key }) ?? [] {
                lineas.append((base + ["prefill_tok_s@\(longitud)", String(valor), "tok/s"])
                    .map(escapar).joined(separator: ","))
            }
        }
        return lineas.joined(separator: "\n") + "\n"
    }

    /// NSSavePanel: cancelar no crea fichero; escribir informa éxito o error.
    @MainActor
    static func guardar(_ texto: String, formato: FormatoExportacionBenchmark) -> Result<URL, Error>? {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "brida-benchmarks-\(fechaArchivo()).\(formato.extensionArchivo)"
        panel.allowedContentTypes = [formato == .csv ? .commaSeparatedText : .json]
        panel.message = TextosZona02a.t("zona02a.benchmarksexportacionbenchmarksw.002")
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        do {
            try texto.write(to: url, atomically: true, encoding: .utf8)
            return .success(url)
        } catch {
            return .failure(error)
        }
    }

    private static func muestra(_ ejecucion: EjecucionBenchmark) -> [String: Any] {
        var objeto: [String: Any] = [
            "job_id": ejecucion.jobId,
            "estado": ejecucion.estado,
            "modelo": ejecucion.modelo,
            "motor": ejecucion.motor,
            "medidas_pedidas": ejecucion.medidasPedidas,
            "medidas_registradas": ejecucion.medidasRegistradas,
        ]
        for (clave, valor) in [
            ("fecha", ejecucion.fecha.map { $0 as Any }),
            ("revision", ejecucion.revision.map { $0 as Any }),
            ("cuantizacion", ejecucion.cuantizacion.map { $0 as Any }),
            ("contexto", ejecucion.contexto.map { $0 as Any }),
            ("perfil", ejecucion.perfil.map { $0 as Any }),
            ("version", ejecucion.version.map { $0 as Any }),
            ("cache", ejecucion.cache.map { $0 as Any }),
            ("chip", ejecucion.chip.map { $0 as Any }),
            ("ram_gib", ejecucion.ramGib.map { $0 as Any }),
            ("macos", ejecucion.macos.map { $0 as Any }),
            ("concurrente", ejecucion.concurrente.map { $0 as Any }),
            ("duracion_s", ejecucion.duracionS.map { $0 as Any }),
        ] { if let valor { objeto[clave] = valor } }
        if let resultado = ejecucion.resultado {
            var medidas: [String: Any] = [:]
            for metrica in MetricaBenchmark.catalogo {
                if let valor = metrica.valor(en: resultado) { medidas[metrica.clave] = valor }
            }
            if !resultado.prefillPorLongitud.isEmpty {
                medidas["prefill_por_longitud"] = resultado.prefillPorLongitud
            }
            objeto["resultado"] = medidas
        }
        // La térmica de inicio y fin viaja con la ejecución exportada.
        if let termica = ejecucion.estadoTermico {
            var niveles: [String: Any] = [:]
            if let inicio = termica.inicio?.nivel { niveles["inicio"] = inicio }
            if let fin = termica.fin?.nivel { niveles["fin"] = fin }
            if !niveles.isEmpty { objeto["estado_termico"] = niveles }
        }
        if let motivo = ejecucion.aplazado?.motivo, !motivo.isEmpty { objeto["aplazado"] = motivo }
        return objeto
    }

    private static func escapar(_ valor: String) -> String {
        valor.contains(",") || valor.contains("\"") || valor.contains("\n")
            ? "\"" + valor.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : valor
    }

    private static func fechaArchivo() -> String {
        let formato = DateFormatter()
        formato.dateFormat = "yyyy-MM-dd"
        return formato.string(from: Date())
    }
}
