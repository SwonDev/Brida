//
//  AccionesModeloServicio+Confirmar.swift — aplicación comprobada de los ajustes
//
//  Cargar, parar y reiniciar ya no se aplican aquí: son un trabajo del backend que se sigue con
//  `trabajo estado` (ver `AccionesModeloServicio.swift`).
//

import Foundation

extension AccionesModeloServicio {
    func confirmarAjuste(_ s: SolicitudConfirmacion, firma: DatosFirmaBrida?,
                         rereer: @Sendable () async -> ModeloSnapshot?) async -> ResultadoAccionModelo
    {
        guard let huella = s.huella, let firma,
              let ajuste = Self.orden(s.operacion, id: s.modeloId) else {
            return fallo(s.operacion, id: s.modeloId, detalle: TextosZona02e.t("core.acciones-modelo-servicio-confirmar.falta-confirmacion-preparada"))
        }
        do {
            let r = try await cliente.confirmarAjuste(ajuste, huella: huella, firma: firma)
            guard r.estado == .aplicado else {
                return fallo(s.operacion, id: s.modeloId, detalle: TextosZona02e.t("core.acciones-modelo-servicio-confirmar.orden-ajuste-no-aplico"))
            }
            guard let modelo = await rereer(), Self.tieneEfecto(s.operacion, en: modelo) else {
                return ResultadoAccionModelo(
                    operacion: s.operacion, modeloId: s.modeloId, estado: .sinEfecto,
                    detalle: TextosZona02e.t("core.acciones-modelo-servicio-confirmar.orden-termino-pero-relectura-no-muestra"),
                    propagacion: "desconocido")
            }
            return ResultadoAccionModelo(
                operacion: s.operacion, modeloId: s.modeloId, estado: .aplicado,
                detalle: TextosZona02e.t("core.acciones-modelo-servicio-confirmar.cambio-persistente-comprobado-tras-releer-estado"),
                efectos: r.efectos ?? [],
                propagacion: r.propagacion?.estado.rawValue ?? "desconocido")
        } catch {
            return fallo(s.operacion, id: s.modeloId, detalle: texto(error))
        }
    }

    static func orden(_ op: OperacionModelo, id: String) -> OrdenBackend.Ajuste? {
        switch op {
        case let .contexto(v): return .contexto(ident: id, tokens: v)
        case let .razonamiento(v): return .razonamiento(ident: id, nivel: v)
        case let .motor(v): return .motor(ident: id, motor: v)
        case let .flashAttention(v): return .flash(ident: id, valor: v)
        case let .capasGPU(v): return .capas(ident: id, capas: v)
        default: return nil
        }
    }

    static func tieneEfecto(_ op: OperacionModelo, en modelo: ModeloSnapshot) -> Bool {
        switch op {
        case let .contexto(v): return modelo.contexto == v
        case let .razonamiento(v): return modelo.razonamiento == v
        case let .motor(v): return modelo.motor == v || modelo.motorElegido == v
        case let .flashAttention(v): return modelo.flashAttn == v
        case let .capasGPU(v): return modelo.capasGPU == v
        default: return false
        }
    }

    func fallo(_ op: OperacionModelo, id: String, detalle: String, codigo: String? = nil) -> ResultadoAccionModelo {
        ResultadoAccionModelo(operacion: op, modeloId: id, estado: .fallo, detalle: detalle, codigo: codigo)
    }

    func texto(_ error: Error) -> String {
        if let e = error as? ErrorBackend, case let .fallo(codigo, mensaje) = e {
            return TextosZona02e.t("core.acciones-modelo-servicio-confirmar.servicio-local-devolvio", codigo, mensaje)
        }
        return TextosZona02e.t("core.acciones-modelo-servicio-confirmar.no-pudo-completar-accion")
    }
}
