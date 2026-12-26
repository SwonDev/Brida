//
//  ComparabilidadBenchmark.swift — puerta honesta de comparación
//  `benchmark-ejecutar`
//
//  Dos muestras solo son comparables cuando comparten métrica y unidad y las
//  condiciones obligatorias están informadas y son iguales. Ningún campo se
//  completa por inferencia: lo ausente se nombra y bloquea la etiqueta.
//

import Foundation
import GestorModelosCore

struct MetricaBenchmark: Sendable, Equatable {
    let clave: String
    let titulo: String
    let unidad: String

    static var catalogo: [MetricaBenchmark] {
        [
            MetricaBenchmark(clave: "ttft_s", titulo: TextosZona02a.t("zona02a.benchmarkscomparabilidadbenchmar.017"), unidad: "s"),
            MetricaBenchmark(clave: "prefill_tok_s", titulo: TextosZona02a.t("zona02a.benchmarkscomparabilidadbenchmar.018"), unidad: "tok/s"),
            MetricaBenchmark(clave: "decode_tok_s", titulo: TextosZona02a.t("zona02a.benchmarkscomparabilidadbenchmar.001"), unidad: "tok/s"),
            MetricaBenchmark(clave: "memoria_gib", titulo: TextosZona02a.t("zona02a.benchmarkscomparabilidadbenchmar.004"), unidad: "GB"),
            MetricaBenchmark(clave: "carga_s", titulo: TextosZona02a.t("zona02a.benchmarkscomparabilidadbenchmar.026"), unidad: "s"),
        ]
    }

    static func metrica(_ clave: String) -> MetricaBenchmark? {
        catalogo.first { $0.clave == clave }
    }

    /// Valor publicado por `benchmark-ejecutar` para una métrica. `nil`
    /// significa sin dato.
    func valor(en resultado: ResultadoBenchmark?) -> Double? {
        guard let resultado else { return nil }
        switch clave {
        case "ttft_s": return resultado.ttftS
        case "prefill_tok_s": return resultado.prefillTokS
        case "decode_tok_s": return resultado.decodeTokS
        case "memoria_gib": return resultado.memoriaGib
        case "carga_s": return resultado.cargaS
        default: return nil
        }
    }
}

struct CampoComparacion: Identifiable, Sendable, Equatable {
    let nombre: String
    /// Valor crudo de cada ejecución, en el mismo orden que la selección.
    /// `nil` es «sin dato»: se traduce solo al pintar y nunca coincide.
    let crudos: [String?]

    var id: String { nombre }
    var valores: [String] { crudos.map(Self.visible) }
    var valorA: String { valores.first ?? TextosZona02a.t("zona02a.benchmarkscomparabilidadbenchmar.002") }
    var valorB: String { valores.count > 1 ? valores[1] : TextosZona02a.t("zona02a.benchmarkscomparabilidadbenchmar.019") }
    /// Coincide solo si todas las ejecuciones tienen dato y es el mismo.
    /// «Sin dato» nunca cuenta como coincidencia.
    var coincide: Bool {
        crudos.count > 1 && crudos.allSatisfy { $0 != nil } && Set(crudos.compactMap { $0 }).count == 1
    }
    var cambia: Bool { !coincide }
    var faltaAlguno: Bool { crudos.contains { $0 == nil } }

    var resumen: String {
        valores.enumerated().map { "E\($0.offset + 1): \($0.element)" }.joined(separator: " · ")
    }

    private static func visible(_ valor: String?) -> String {
        guard let valor, !valor.isEmpty else { return TextosZona02a.t("zona02a.benchmarkscomparabilidadbenchmar.019") }
        return valor
    }
}

struct ResultadoComparacion: Sendable, Equatable {
    let comparable: Bool
    let metrica: MetricaBenchmark?
    let campos: [CampoComparacion]
    let razones: [String]
    let numeroEjecuciones: Int
    let variablesCambiadas: [String]
    let variablesSinDato: [String]

    var etiqueta: String {
        if numeroEjecuciones < 2 { return TextosZona02a.t("zona02a.benchmarkscomparabilidadbenchmar.005") }
        if comparable { return numeroEjecuciones == 2 ? TextosZona02a.t("zona02a.benchmarkscomparabilidadbenchmar.020") : TextosZona02a.t("zona02a.benchmarkscomparabilidadbenchmar.027", String(describing: (numeroEjecuciones))) }
        return numeroEjecuciones == 2 ? TextosZona02a.t("zona02a.benchmarkscomparabilidadbenchmar.021") : TextosZona02a.t("zona02a.benchmarkscomparabilidadbenchmar.028", String(describing: (numeroEjecuciones)))
    }

    /// Compara de dos a cuatro ejecuciones. La escala común es la primera
    /// métrica publicada en todas; cada condición viaja con un valor por
    /// ejecución y se marca la que cambia. Nunca se completa por inferencia.
    static func evaluar(_ ejecuciones: [EjecucionBenchmark]) -> ResultadoComparacion {
        guard ejecuciones.count >= 2 else {
            return ResultadoComparacion(comparable: false, metrica: nil, campos: [], razones:
                                        [TextosZona02a.t("zona02a.benchmarkscomparabilidadbenchmar.006")],
                                        numeroEjecuciones: ejecuciones.count,
                                        variablesCambiadas: [], variablesSinDato: [])
        }
        var razones: [String] = []
        for ejecucion in ejecuciones where ejecucion.estado != "completado" || ejecucion.fueAplazada {
            razones.append(TextosZona02a.t("zona02a.benchmarkscomparabilidadbenchmar.007"))
        }
        let candidatas = MetricaBenchmark.catalogo.filter { metrica in
            ejecuciones.allSatisfy { metrica.valor(en: $0.resultado) != nil }
        }
        guard let metrica = candidatas.first else {
            razones.append(TextosZona02a.t("zona02a.benchmarkscomparabilidadbenchmar.008"))
            return ResultadoComparacion(comparable: false, metrica: nil, campos: [], razones: razones,
                                        numeroEjecuciones: ejecuciones.count,
                                        variablesCambiadas: [], variablesSinDato: [])
        }
        var variablesCambiadas: [String] = []
        var variablesSinDato: [String] = []
        func campo(_ nombre: String, _ valores: [String?], requerido: Bool = true) -> CampoComparacion {
            let crudos = valores.map { valor -> String? in
                guard let valor, !valor.isEmpty else { return nil }
                return valor
            }
            let campo = CampoComparacion(nombre: nombre, crudos: crudos)
            if campo.faltaAlguno {
                // El hardware y la concurrencia son opcionales en el historial
                // antiguo: se muestran como sin dato, pero no impiden comparar.
                if requerido { variablesSinDato.append(nombre) }
            } else if !campo.coincide {
                variablesCambiadas.append(nombre)
            }
            return campo
        }
        var campos = [
            campo(TextosZona02a.t("zona02a.benchmarkscomparabilidadbenchmar.009"), ejecuciones.map { _ in Optional("\(metrica.titulo) · \(metrica.unidad)") }),
            campo(TextosZona02a.t("zona02a.benchmarkscomparabilidadbenchmar.003"), ejecuciones.map { $0.modelo.isEmpty ? nil : $0.modelo }),
            campo(TextosZona02a.t("zona02a.benchmarkscomparabilidadbenchmar.010"), ejecuciones.map(\.revision)),
            campo(TextosZona02a.t("zona02a.benchmarkscomparabilidadbenchmar.011"), ejecuciones.map(\.cuantizacion)),
            campo(TextosZona02a.t("zona02a.benchmarkscomparabilidadbenchmar.029"), ejecuciones.map { $0.motor.isEmpty ? nil : $0.motor }),
            campo(TextosZona02a.t("zona02a.benchmarkscomparabilidadbenchmar.012"), ejecuciones.map(\.version)),
            campo(TextosZona02a.t("zona02a.benchmarkscomparabilidadbenchmar.013"), ejecuciones.map { $0.contexto.map(String.init) }),
            campo(TextosZona02a.t("zona02a.benchmarkscomparabilidadbenchmar.030"), ejecuciones.map { $0.perfil.map(VistaBenchmarks.perfilLegible) }),
            campo(TextosZona02a.t("zona02a.benchmarkscomparabilidadbenchmar.014"), ejecuciones.map(\.cache)),
            campo(TextosZona02a.t("zona02a.benchmarkscomparabilidadbenchmar.022"), ejecuciones.map { Optional($0.medidasPedidas.sorted().joined(separator: ", ")) }),
            campo(TextosZona02a.t("zona02a.benchmarkscomparabilidadbenchmar.031"), ejecuciones.map(\.chip), requerido: false),
            campo("RAM", ejecuciones.map { $0.ramGib.map(FormatoNumeros.gib) }, requerido: false),
            campo("macOS", ejecuciones.map(\.macos), requerido: false),
            campo(TextosZona02a.t("zona02a.benchmarkscomparabilidadbenchmar.032"), ejecuciones.map { $0.concurrente.map { $0 ? TextosZona02a.t("zona02a.benchmarkscomparabilidadbenchmar.015") : TextosZona02a.t("zona02a.benchmarkscomparabilidadbenchmar.023") } }, requerido: false),
        ]
        if ["ttft_s", "prefill_tok_s", "memoria_gib"].contains(metrica.clave) {
            campos.append(campo(TextosZona02a.t("zona02a.benchmarkscomparabilidadbenchmar.025"), ejecuciones.map {
                $0.longitudesPrompt?.map(VistaBenchmarks.etiquetaLongitud).joined(separator: ", ")
            }))
        }
        if ["decode_tok_s", "memoria_gib"].contains(metrica.clave) {
            campos.append(campo(TextosZona02a.t("zona02a.benchmarkscomparabilidadbenchmar.016"), ejecuciones.map {
                $0.profundidadesGeneracion?.map(VistaBenchmarks.etiquetaLongitud).joined(separator: ", ")
            }))
        }
        // Las variables que cambian o faltan se marcan una sola vez, en su
        // fila (`cambia` y `faltaAlguno`); no se repiten como resumen.
        let comparable = razones.isEmpty && variablesCambiadas.isEmpty && variablesSinDato.isEmpty
        return ResultadoComparacion(comparable: comparable, metrica: metrica,
                                    campos: campos, razones: razones,
                                    numeroEjecuciones: ejecuciones.count,
                                    variablesCambiadas: variablesCambiadas,
                                    variablesSinDato: variablesSinDato)
    }
}
