//
//  BackendCliente+ChatVLM.swift — ciclo de vida tipado del servicio
//
//  El contenido del chat nunca pasa por el runner. Solo se envían el modelo
//  seleccionado al arrancar y las órdenes fijas de estado y parada.
//

import Foundation

extension BackendCliente {
    public func vlmServicioEstado() async throws -> EstadoServicioVLM {
        try await estadoVLM(.vlmServicioEstado, jsonStdin: nil)
    }

    public func vlmServicioIniciar(modelo: String) async throws -> EstadoServicioVLM {
        let entrada = try JSONEncoder().encode(EntradaIniciarVLM(modelo: modelo))
        return try await estadoVLM(.vlmServicioIniciar, jsonStdin: entrada)
    }

    public func vlmServicioParar() async throws -> EstadoServicioVLM {
        try await estadoVLM(.vlmServicioParar, jsonStdin: nil)
    }

    @concurrent
    private func estadoVLM(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> EstadoServicioVLM {
        let respuesta = try await ejecutor.ejecutar(orden, jsonStdin: jsonStdin)
        let sobre = respuesta.contrato
            ?? (try? JSONDecoder().decode(SobreContratoComun.self, from: respuesta.datos))
        if let sobre, case let .fallo(codigo, mensaje) = sobre.error {
            throw ErrorBackend.fallo(codigo: codigo, mensaje: mensaje)
        }
        try respuesta.comprobarSalida()
        do {
            let estado = try JSONDecoder().decode(EstadoServicioVLM.self, from: respuesta.datos)
            if let codigo = estado.errorCodigo {
                throw ErrorBackend.fallo(codigo: codigo, mensaje: estado.errorMensaje ?? TextosZona02e.t("core.backend-cliente-chat-vlm.error-servicio-vlm"))
            }
            return estado
        } catch let error as ErrorBackend {
            throw error
        } catch {
            throw ErrorBackend.datosNoValidos(TextosZona02e.t("core.backend-cliente-chat-vlm.respuesta-servicio-vlm-no-valida"))
        }
    }
}
