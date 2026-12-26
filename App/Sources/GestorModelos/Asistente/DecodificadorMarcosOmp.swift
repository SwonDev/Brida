//
//  DecodificadorMarcosOmp.swift — marcos del modo rpc de omp (protocolo 1) a eventos del chat.
//
//  Solo se traducen los marcos que el chat muestra: deltas de texto y razonamiento,
//  llamadas y resultados de herramienta, fin del agente y órdenes rechazadas. El resto
//  (protocolo, interfaz, comandos disponibles) se ignora sin producir eventos.
//

import Foundation
import GestorModelosCore

nonisolated enum ErrorMarcoOmp: Error, Equatable {
    case marcoDemasiadoGrande
    case marcoNoJSON
}

nonisolated enum DecodificadorMarcosOmp {
    /// Tope de omp para un marco (`maxFrameBytes` del `ready`).
    static let topeMarco = 1_048_576
    private static let ajustes: Set = ["set_event_filter", "set_thinking_level", "get_state", "abort"]

    static func eventos(desde marco: Data) throws -> [EventoChatVLM] {
        guard marco.count <= topeMarco else { throw ErrorMarcoOmp.marcoDemasiadoGrande }
        guard let objeto = try? JSONSerialization.jsonObject(with: marco) as? [String: Any] else {
            throw ErrorMarcoOmp.marcoNoJSON
        }
        switch objeto["type"] as? String {
        case "message_update":
            return eventoDeMensaje(objeto["assistantMessageEvent"] as? [String: Any])
        case "message_end":
            return eventoDeMetricas(objeto["message"] as? [String: Any])
        case "tool_execution_start":
            let nombre = objeto["toolName"] as? String ?? ""
            let argumentos = compacto(objeto["args"] ?? [String: Any]())
            return [.llamadaHerramienta(nombre: nombre, argumentos: argumentos, id: objeto["toolCallId"] as? String)]
        case "tool_execution_end":
            let nombre = objeto["toolName"] as? String ?? ""
            return [.resultadoHerramienta(nombre: nombre, resultado: textoDeResultado(objeto["result"]),
                                          id: objeto["toolCallId"] as? String)]
        case "agent_end":
            // isTerminal: false avisa de que la ejecución continúa (por ejemplo, una entrega asíncrona
            // o una continuación): no es el fin del turno. Con true o sin el campo, sí lo es.
            if let terminal = objeto["isTerminal"] as? Bool, !terminal { return [] }
            return [.fin(FinRespuestaChatVLM(texto: nil, razonamiento: nil, truncado: false, modelo: nil))]
        case "response":
            // Solo un `prompt` rechazado deja a la persona sin respuesta. Un ajuste que esta versión de omp no conoce, no.
            guard objeto["success"] as? Bool == false,
                  !ajustes.contains(objeto["command"] as? String ?? "") else { return [] }
            return [.error(objeto["error"] as? String ?? TextosZona02a.t("zona02a.asistentedecodificadormarcosomps.001"))]
        default:
            return []
        }
    }

    private static func eventoDeMensaje(_ evento: [String: Any]?) -> [EventoChatVLM] {
        guard let evento, let delta = evento["delta"] as? String else { return [] }
        switch evento["type"] as? String {
        case "text_delta": return [.texto(delta)]
        case "thinking_delta": return [.razonamiento(delta)]
        default: return []
        }
    }

    private static func eventoDeMetricas(_ mensaje: [String: Any]?) -> [EventoChatVLM] {
        guard mensaje?["role"] as? String == "assistant",
              let usage = mensaje?["usage"] as? [String: Any] else { return [] }
        // omp aparta lo que el motor ya tenía leído; para la persona, todo es entrada.
        let entrada = enteroNoNegativo(usage["input"]).map { $0 + (enteroNoNegativo(usage["cacheRead"]) ?? 0) }
        let salida = enteroNoNegativo(usage["output"])
        guard entrada != nil || salida != nil else { return [] }
        return [.metricas(MetricasRespuestaVLM(tokensEntrada: entrada, tokensSalida: salida))]
    }

    /// Cómo acabó un mensaje del modelo.
    struct Cierre: Equatable {
        /// Se quedó sin sitio para seguir escribiendo.
        let cortado: Bool
        /// Llegó a decir algo o a usar una herramienta, además de razonar.
        let conContenido: Bool
        /// Por qué falló el modelo o su servidor.
        let error: String?
        /// Lo que tardó en escribir, sin contar la espera a la primera palabra.
        let escribiendoS: Double?
    }

    static func cierre(de marco: Data) -> Cierre? {
        guard let objeto = try? JSONSerialization.jsonObject(with: marco) as? [String: Any],
              objeto["type"] as? String == "message_end",
              let mensaje = objeto["message"] as? [String: Any], mensaje["role"] as? String == "assistant" else { return nil }
        let partes = mensaje["content"] as? [[String: Any]] ?? []
        let conContenido = partes.contains {
            $0["type"] as? String == "toolCall" || !(($0["text"] as? String) ?? "").allSatisfy(\.isWhitespace)
        }
        let motivo = mensaje["stopReason"] as? String
        let tardo = (mensaje["duration"] as? Double).map { ($0 - (mensaje["ttft"] as? Double ?? 0)) / 1000 }
        return Cierre(cortado: motivo == "length", conContenido: conContenido,
                      error: motivo == "error" ? mensaje["errorMessage"] as? String ?? "" : nil,
                      escribiendoS: tardo.flatMap { $0 > 0 ? $0 : nil })
    }

    private static func enteroNoNegativo(_ valor: Any?) -> Int? {
        guard let numero = valor as? Int, numero >= 0 else { return nil }
        return numero
    }

    /// Texto de un resultado `{content:[{type:"text",text:…}]}`; sin contenido de texto, su JSON compacto.
    private static func textoDeResultado(_ resultado: Any?) -> String {
        guard let objeto = resultado as? [String: Any],
              let partes = objeto["content"] as? [[String: Any]] else {
            return compacto(resultado ?? NSNull())
        }
        return partes.compactMap { $0["text"] as? String }.joined(separator: "\n")
    }

    private static func compacto(_ valor: Any) -> String {
        guard let datos = try? JSONSerialization.data(withJSONObject: valor, options: [.sortedKeys, .withoutEscapingSlashes]),
              let texto = String(data: datos, encoding: .utf8) else {
            return ""
        }
        return texto
    }
}

/// Suma el uso de las respuestas assistant que forman un turno, incluidas las continuaciones tras herramientas.
nonisolated struct AgregadorMetricasOmp: Sendable {
    private var tokensEntrada = 0
    private var tokensSalida = 0
    private var tieneEntrada = false
    private var tieneSalida = false
    private var entradaInvalida = false
    private var salidaInvalida = false

    mutating func registrar(_ metricas: MetricasRespuestaVLM) {
        acumular(metricas.tokensEntrada, total: &tokensEntrada, disponible: &tieneEntrada, invalido: &entradaInvalida)
        acumular(metricas.tokensSalida, total: &tokensSalida, disponible: &tieneSalida, invalido: &salidaInvalida)
    }

    var resultado: MetricasRespuestaVLM? {
        guard tieneEntrada || tieneSalida else { return nil }
        return MetricasRespuestaVLM(tokensEntrada: tieneEntrada ? tokensEntrada : nil,
                                    tokensSalida: tieneSalida ? tokensSalida : nil)
    }

    private func acumular(_ valor: Int?, total: inout Int, disponible: inout Bool, invalido: inout Bool) {
        guard let valor, valor >= 0, !invalido else { return }
        if disponible {
            let (suma, desbordamiento) = total.addingReportingOverflow(valor)
            if desbordamiento {
                invalido = true
                disponible = false
            } else {
                total = suma
            }
        } else {
            total = valor
            disponible = true
        }
    }
}
