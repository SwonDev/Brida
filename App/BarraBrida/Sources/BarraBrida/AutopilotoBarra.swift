//
//  AutopilotoBarra.swift — Autopiloto y avisos vigilados en la barra
//
//  El resumen lo da el backend (`modelos-control autopiloto estado --json`), que
//  es quien conoce la raíz de estado efectiva; la barra no lee rutas fijas. Se
//  consulta como mucho cada 120 s y se reutiliza entre pasadas. La barra no
//  repara nada: la fila lleva a Brida, donde el plan se revisa y se confirma. Los
//  motores anunciados por `motores-descubrir` están en `NovedadesBarra.swift`.
//

import GestorModelosCore
import Foundation

public struct ResumenAutopilotoBarra: Sendable, Equatable {
    /// Planes en estado `listo`, vigentes según el backend y con huella.
    public let planesListos: Int
    /// Objetivos cuyo último intento falló.
    public let intentosFallidos: Int

    public static let vacio = ResumenAutopilotoBarra(planesListos: 0, intentosFallidos: 0)

    /// Solo se muestra la fila si hay algo que la persona puede revisar.
    public var accionable: Bool { planesListos > 0 || intentosFallidos > 0 }

    public var texto: String {
        var partes: [String] = []
        if planesListos > 0 {
            partes.append(planesListos == 1
                ? TextosZona02e.t("barra.autopiloto-barra.1-arreglo-listo-para-revisar")
                : TextosZona02e.t("barra.autopiloto-barra.arreglos-listos-para-revisar", planesListos))
        }
        if intentosFallidos > 0 {
            partes.append(intentosFallidos == 1
                ? TextosZona02e.t("barra.autopiloto-barra.1-arreglo-fallo")
                : TextosZona02e.t("barra.autopiloto-barra.arreglos-fallaron", intentosFallidos))
        }
        return partes.joined(separator: " · ")
    }

    /// Función pura sobre la respuesta de `autopiloto estado --json`. Un plan cuenta
    /// solo si está `listo`, el backend lo declara vigente y conserva su huella: la
    /// huella es lo que se confirma, así que sin ella no hay nada que revisar.
    public static func desde(json: [String: Any]) -> ResumenAutopilotoBarra {
        if let error = json["error"], !(error is NSNull) { return .vacio }
        let planes = json["planes"] as? [[String: Any]] ?? []
        let listos = planes.filter { plan in
            (plan["estado"] as? String) == "listo"
                && (plan["vigente"] as? Bool) == true
                && !((plan["huella"] as? String) ?? "").isEmpty
        }.count
        let intentos = (json["intentos_fallidos"] as? [Any])?.count ?? 0
        return ResumenAutopilotoBarra(planesListos: listos, intentosFallidos: intentos)
    }
}

/// Fuente del resumen: consulta al backend como mucho cada `intervalo` segundos y,
/// si falla, conserva el último resumen conocido (sin repetir la consulta en cada pasada).
public actor FuenteAutopilotoBarra {
    private struct Ultimo {
        let momento: Date
        let resumen: ResumenAutopilotoBarra
    }

    private let ejecutor: EjecutorBarra
    private let intervalo: TimeInterval
    private let ahora: @Sendable () -> Date
    private var ultimo: Ultimo?

    public init(ejecutor: EjecutorBarra,
                intervalo: TimeInterval = 120,
                ahora: @escaping @Sendable () -> Date = { Date() }) {
        self.ejecutor = ejecutor
        self.intervalo = intervalo
        self.ahora = ahora
    }

    public func resumen() async -> ResumenAutopilotoBarra {
        let momento = ahora()
        if let ultimo, momento.timeIntervalSince(ultimo.momento) < intervalo {
            return ultimo.resumen
        }
        let previo = ultimo?.resumen ?? .vacio
        guard let resultado = try? await ejecutor.estadoAutopiloto(), resultado.correcto,
              let datos = resultado.salida.data(using: .utf8),
              let json = (try? JSONSerialization.jsonObject(with: datos)) as? [String: Any] else {
            ultimo = Ultimo(momento: momento, resumen: previo)
            return previo
        }
        let nuevo = ResumenAutopilotoBarra.desde(json: json)
        ultimo = Ultimo(momento: momento, resumen: nuevo)
        return nuevo
    }
}
