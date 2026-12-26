//
//  TransporteChatVLM.swift — contrato de transporte del chat: eventos tipados y medición
//
//  La vista y el almacén no saben de dónde llega la respuesta. Un transporte solo
//  sabe responder y detener. Si además gestiona un servicio local (arrancarlo,
//  consultarlo, pararlo), lo declara con `ServicioModeloVLM`; el almacén lo usa
//  solo cuando el transporte lo ofrece. Las métricas salen de los eventos.
//

import Foundation
import GestorModelosCore

/// Un evento del flujo de una respuesta, igual para cualquier transporte.
nonisolated enum EventoChatVLM: Equatable, Sendable {
    case razonamiento(String)
    case texto(String)
    /// `id` es el de la llamada: puede haber dos a la vez de la misma herramienta.
    case llamadaHerramienta(nombre: String, argumentos: String, id: String? = nil)
    case resultadoHerramienta(nombre: String, resultado: String, id: String? = nil)
    /// Cifras que informa el motor o el harness; el primer token lo mide el consumidor.
    case metricas(MetricasRespuestaVLM)
    case fin(FinRespuestaChatVLM)
    case error(String)
}

/// Cierre de una respuesta: el texto completo, si el transporte lo entrega, y su estado.
nonisolated struct FinRespuestaChatVLM: Equatable, Sendable {
    let texto: String?
    let razonamiento: String?
    let truncado: Bool
    let modelo: String?
}

/// Lo mínimo que necesita cualquier transporte: una respuesta por eventos y su parada.
protocol TransporteChat: Sendable {
    /// Eventos de una respuesta en orden. El flujo termina con `.fin`; un fallo llega como error del flujo.
    func responder(_ solicitud: SolicitudChatVLM) -> AsyncThrowingStream<EventoChatVLM, Error>
    /// Corta la respuesta en curso. Lo ya recibido se conserva.
    func detener() async
}

/// Servicio local que el transporte puede arrancar, consultar y parar. Opcional para un transporte.
protocol ServicioModeloVLM: Sendable {
    func estadoServicio() async throws -> EstadoServicioVLM
    func iniciarServicio(modelo: String) async throws -> EstadoServicioVLM
    func pararServicio() async throws -> EstadoServicioVLM
}

/// Medición de una respuesta a partir de sus eventos: el primer token cuando llega
/// (texto o razonamiento) y las cifras del motor que llegan con `.metricas`.
struct MedidorRespuestaChatVLM: Sendable {
    private let comienzo: TimeInterval
    private var primerFragmentoEn: TimeInterval?
    private var tuvoRazonamiento = false
    private var tuvoContenido = false
    private(set) var metricas = MetricasRespuestaVLM()

    init(comienzo: TimeInterval) {
        self.comienzo = comienzo
    }

    mutating func registrar(_ evento: EventoChatVLM, en instante: TimeInterval) {
        switch evento {
        case let .razonamiento(texto) where !texto.isEmpty:
            tuvoRazonamiento = true
            if primerFragmentoEn == nil { primerFragmentoEn = instante }
            if metricas.primerTokenS == nil { metricas.primerTokenS = instante - comienzo }
            if metricas.primerTokenRazonamientoS == nil { metricas.primerTokenRazonamientoS = instante - comienzo }
        case let .texto(texto) where !texto.isEmpty:
            tuvoContenido = true
            if primerFragmentoEn == nil { primerFragmentoEn = instante }
            if metricas.primerTokenS == nil { metricas.primerTokenS = instante - comienzo }
            if metricas.primerTokenContenidoS == nil { metricas.primerTokenContenidoS = instante - comienzo }
        case let .metricas(motor):
            let primerToken = metricas.primerTokenS ?? motor.primerTokenS
            let primerRazonamiento = metricas.primerTokenRazonamientoS ?? motor.primerTokenRazonamientoS
            let primerContenido = metricas.primerTokenContenidoS ?? motor.primerTokenContenidoS
            let tokensRazonamiento = motor.tokensRazonamiento ?? metricas.tokensRazonamiento
            metricas = motor
            metricas.primerTokenS = primerToken
            metricas.primerTokenRazonamientoS = primerRazonamiento
            metricas.primerTokenContenidoS = primerContenido
            metricas.tokensRazonamiento = tokensRazonamiento
            metricas.decodeTokSCalculado = nil
        case .fin:
            if metricas.tokensRazonamiento == nil, tuvoRazonamiento, !tuvoContenido,
               let tokensSalida = metricas.tokensSalida, tokensSalida > 0 {
                metricas.tokensRazonamiento = tokensSalida
            }
            guard metricas.decodeTokS == nil, let tokensSalida = metricas.tokensSalida, tokensSalida > 0,
                  let primerFragmentoEn else { return }
            let duracion = instante - primerFragmentoEn
            guard duracion.isFinite, duracion > 0 else { return }
            metricas.decodeTokS = Double(tokensSalida) / duracion
            metricas.decodeTokSCalculado = true
        case .texto, .razonamiento:
            break
        case .llamadaHerramienta, .resultadoHerramienta, .error:
            break
        }
    }
}
