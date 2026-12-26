//
//  PresentacionCargaModelo.swift — textos y límites de los valores por defecto de carga
//
//  Flash Attention y capas en la GPU solo las lee llama.cpp. El resto de motores
//  no las usa: la interfaz no ofrece un control que no tendría efecto y lo dice.
//  Funciones puras para que las pruebas las cubran sin vistas.
//

import Foundation

public enum PresentacionCargaModelo {
    /// Capas que llama.cpp pide cuando el catálogo no fija ninguna: «todas».
    public static let capasTodas = 999
    public static let capasMaximas = 999

    public static var opcionesFlash: [(valor: String, titulo: String)] {
        [
            ("auto", TextosZona02e.t("core.presentacion-carga-modelo.automatica")), ("on", TextosZona02e.t("core.presentacion-carga-modelo.activada")), ("off", TextosZona02e.t("core.aceleracion-apple-silicon-contratos.desactivada")),
        ]
    }

    /// Texto del estado vigente de Flash Attention.
    public static func flash(_ valor: String?) -> String {
        guard let valor else { return TextosZona02e.t("core.presentacion-carga-modelo.por-defecto-motor") }
        return opcionesFlash.first { $0.valor == valor }?.titulo ?? TextosZona02e.t("core.presentacion-carga-modelo.por-defecto-motor")
    }

    /// Texto del estado vigente de las capas en la GPU.
    public static func capas(_ valor: Int?) -> String {
        switch valor {
        case nil: return TextosZona02e.t("core.presentacion-carga-modelo.todas")
        case .some(let n) where n >= capasTodas: return TextosZona02e.t("core.presentacion-carga-modelo.todas")
        case 0: return TextosZona02e.t("core.presentacion-carga-modelo.ninguna-solo-procesador")
        case .some(let n): return n == 1 ? TextosZona02e.t("core.presentacion-carga-modelo.1-capa") : TextosZona02e.t("core.presentacion-carga-modelo.varias-capas", FormatoNumeros.entero(n))
        }
    }

    /// Número de capas escrito por la persona, o `nil` si no es un entero entre 0 y 999.
    public static func capasEscritas(_ texto: String) -> Int? {
        let limpio = texto.trimmingCharacters(in: .whitespaces)
        guard !limpio.isEmpty, limpio.allSatisfy(\.isASCII), limpio.allSatisfy(\.isNumber),
              let n = Int(limpio), (0...capasMaximas).contains(n) else { return nil }
        return n
    }

    /// Frase que explica por qué un modelo no ofrece estos ajustes; `nil` si los ofrece.
    /// `cargaAjustable == nil` es un servicio local anterior: no se promete nada.
    public static func motivoSinAjustes(motor: String?, cargaAjustable: Bool?) -> String? {
        switch cargaAjustable {
        case true: return nil
        case false:
            let nombre = motor.flatMap { PresentacionMotorCarga.nombre($0) } ?? TextosZona02e.t("core.presentacion-carga-modelo.este-motor")
            return TextosZona02e.t("core.presentacion-carga-modelo.no-usa-estos-ajustes-solo-lee", nombre)
        case nil:
            return TextosZona02e.t("core.presentacion-carga-modelo.servicio-local-aun-no-informa-estos")
        }
    }
}

/// Nombre legible de los motores que se citan en el motivo; los demás caen en «Este motor».
enum PresentacionMotorCarga {
    static func nombre(_ motor: String) -> String? {
        switch motor {
        case "omlx": return "oMLX"
        case "mlx", "mlx-serve", "mlx-vlm", "mtplx": return "MLX"
        case "llamacpp": return "llama.cpp"
        default: return nil
        }
    }
}

/// Textos de «Mantener cargado» y «Descargar tras … sin uso» en la ficha del modelo. Leen el
/// mismo contrato de retención que Ajustes; sin jerga de motor.
public enum PresentacionRetencionModelo {
    public static func mantener(_ retencion: RetencionModelo?) -> String {
        retencion?.mantener == true ? TextosZona02e.t("core.b26-benchmarks-multimedia.si") : "No"
    }

    public static func descarga(_ retencion: RetencionModelo?) -> String {
        if retencion?.mantener == true { return TextosZona02e.t("core.presentacion-carga-modelo.no-descarga-por-inactividad") }
        if let segundos = retencion?.ttlS { return TextosZona02e.t("core.presentacion-carga-modelo.tras-sin-uso", plazo(segundos)) }
        return TextosZona02e.t("core.presentacion-carga-modelo.segun-plazo-por-defecto")
    }

    /// 45 → «45 s», 120 → «2 min», 7200 → «2 h»; lo que no es múltiplo exacto queda en segundos.
    public static func plazo(_ segundos: Int) -> String {
        if segundos >= 3600, segundos % 3600 == 0 { return "\(segundos / 3600) h" }
        if segundos >= 60, segundos % 60 == 0 { return "\(segundos / 60) min" }
        return "\(segundos) s"
    }
}
