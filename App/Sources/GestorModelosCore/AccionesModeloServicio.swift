//
//  AccionesModeloServicio.swift — preparar las acciones del inspector
//
//  Preparar no muta nada. Cargar, parar y reiniciar UN modelo se preparan con
//  huella (acción, modelo y contexto) y se ejecutan solo tras la confirmación
//  firmada: el backend lanza entonces un trabajo `carga_modelo` que comprueba
//  el efecto (responde o baja la memoria) y se sigue con `trabajo estado`.
//

import Foundation

public struct AccionesModeloServicio: Sendable {
    public let cliente: BackendCliente

    public init(cliente: BackendCliente) { self.cliente = cliente }

    /// Operaciones que se ejecutan por el camino de carga por modelo (preparar → firmar → trabajo).
    public static let operacionesDeCarga: Set<String> = ["cargar", "liberar", "reiniciar"]

    public func preparar(_ operacion: OperacionModelo, modelo: ModeloSnapshot) async throws
        -> SolicitudConfirmacion
    {
        let id = modelo.idBackend
        switch operacion {
        case .cargar, .liberar, .reiniciar:
            let r = try await cliente.prepararCarga(operacion, id: id)
            return solicitudDeCarga(operacion, modelo: modelo, r: r.respuesta)
        case .probar:
            return SolicitudConfirmacion(
                operacion: operacion, modeloId: id,
                resumen: TextosZona02e.t("core.acciones-modelo-servicio.releer-archivo-sin-red-sin-cambiar", NombreModelo.presentable(modelo.nombre)),
                efectos: [TextosZona02e.t("core.acciones-modelo-servicio.lectura-local-archivo-con-progreso-bytes")])
        case let .contexto(tokens):
            return ajuste(operacion, id: id,
                          r: try await cliente.prepararAjuste(.contexto(ident: id, tokens: tokens)))
        case let .razonamiento(nivel):
            return ajuste(operacion, id: id,
                          r: try await cliente.prepararAjuste(.razonamiento(ident: id, nivel: nivel)))
        case let .motor(motor):
            return ajuste(operacion, id: id,
                          r: try await cliente.prepararAjuste(.motor(ident: id, motor: motor)))
        case let .flashAttention(valor):
            return ajuste(operacion, id: id,
                          r: try await cliente.prepararAjuste(.flash(ident: id, valor: valor)))
        case let .capasGPU(capas):
            return ajuste(operacion, id: id,
                          r: try await cliente.prepararAjuste(.capas(ident: id, capas: capas)))
        }
    }

    public func confirmar(_ solicitud: SolicitudConfirmacion, firma: DatosFirmaBrida?,
                          rereer: @Sendable () async -> ModeloSnapshot?) async -> ResultadoAccionModelo
    {
        let op = solicitud.operacion
        do {
            switch op {
            case .cargar, .liberar, .reiniciar:
                return try await confirmarCarga(solicitud, firma: firma)
            case .probar:
                let r = try await cliente.probarModelo(id: solicitud.modeloId)
                guard let job = r.jobId else {
                    return fallo(op, id: solicitud.modeloId,
                                 detalle: TextosZona02e.t("core.acciones-modelo-servicio.servicio-local-no-devolvio-trabajo-consultable"))
                }
                return ResultadoAccionModelo(
                    operacion: op, modeloId: solicitud.modeloId, estado: .enCurso,
                    detalle: TextosZona02e.t("core.acciones-modelo-servicio.trabajo-iniciado-estado-es-consultable"), jobId: job)
            case .contexto, .razonamiento, .motor, .flashAttention, .capasGPU:
                return await confirmarAjuste(solicitud, firma: firma, rereer: rereer)
            }
        } catch {
            var codigo: String?
            if case let .fallo(suyo, _)? = error as? ErrorBackend { codigo = suyo }
            return fallo(op, id: solicitud.modeloId, detalle: texto(error), codigo: codigo)
        }
    }

    /// La carga ya está en marcha en el backend: el resultado final llega al consultar el trabajo.
    func confirmarCarga(_ s: SolicitudConfirmacion, firma: DatosFirmaBrida?) async throws
        -> ResultadoAccionModelo
    {
        guard let huella = s.huella, !huella.isEmpty else {
            return fallo(s.operacion, id: s.modeloId,
                         detalle: TextosZona02e.t("core.acciones-modelo-servicio.falta-huella-preparada-vuelve-preparar-accion"))
        }
        guard let firma else {
            return fallo(s.operacion, id: s.modeloId,
                         detalle: TextosZona02e.t("core.acciones-modelo-servicio.falta-firma-brida-servicio-local-exige"))
        }
        let r = try await cliente.confirmarCarga(s.operacion, id: s.modeloId, huella: huella,
                                                 interrumpir: s.interrumpir, firma: firma)
        guard let job = r.jobId else {
            return fallo(s.operacion, id: s.modeloId,
                         detalle: TextosZona02e.t("core.acciones-modelo-servicio.servicio-local-acepto-orden-pero-no"))
        }
        if case let .fallo(codigo, mensaje) = r.error {
            return fallo(s.operacion, id: s.modeloId, detalle: TextosZona02e.t("core.acciones-modelo-servicio-confirmar.servicio-local-devolvio", codigo, mensaje))
        }
        return ResultadoAccionModelo(
            operacion: s.operacion, modeloId: s.modeloId, estado: .enCurso,
            detalle: s.operacion == .cargar ? TextosZona02e.t("core.acciones-modelo-servicio.cargando-modelo")
                : (s.operacion == .liberar ? TextosZona02e.t("core.acciones-modelo-servicio.parando-modelo") : TextosZona02e.t("core.acciones-modelo-servicio.reiniciando-modelo")),
            jobId: job)
    }

    /// Traduce el trabajo terminal a resultado comprobado. `nil` mientras siga en curso.
    public func resultado(deTrabajo trabajo: RespuestaTrabajo, operacion: OperacionModelo,
                          modeloId: String) -> ResultadoAccionModelo?
    {
        switch trabajo.estado {
        case .aceptado, .ejecutando, .cancelando:
            return nil
        case .completado:
            let efectos = trabajo.efectos ?? []
            let detalle: String
            switch operacion {
            case .cargar: detalle = TextosZona02e.t("core.acciones-modelo-servicio.modelo-cargado-respondiendo")
            case .liberar: detalle = TextosZona02e.t("core.acciones-modelo-servicio.modelo-parado-memoria-quedo-libre")
            case .reiniciar: detalle = TextosZona02e.t("core.acciones-modelo-servicio.modelo-reiniciado-respondiendo")
            default: detalle = TextosZona02e.t("core.acciones-modelo-servicio.accion-completada")
            }
            let detalleConMotor = [detalle, trabajo.veredicto].compactMap(\.self).joined(separator: " ")
            return ResultadoAccionModelo(
                operacion: operacion, modeloId: modeloId, estado: .aplicado, detalle: detalleConMotor,
                efectos: efectos, propagacion: "no remota", jobId: trabajo.jobId)
        case .fallido, .error:
            let motivo = Self.motivo(trabajo.error) ?? trabajo.paso ?? TextosZona02e.t("core.acciones-modelo-servicio.accion-no-completo")
            var codigo: String?
            if case let .fallo(suyo, _) = trabajo.error { codigo = suyo }
            return ResultadoAccionModelo(
                operacion: operacion, modeloId: modeloId, estado: .fallo, detalle: motivo,
                efectos: trabajo.efectos ?? [], jobId: trabajo.jobId, codigo: codigo)
        case .cancelado:
            return ResultadoAccionModelo(
                operacion: operacion, modeloId: modeloId, estado: .sinEfecto,
                detalle: TextosZona02e.t("core.acciones-modelo-servicio.accion-cancelo-sin-efecto-comprobado"), jobId: trabajo.jobId)
        }
    }

    static func motivo(_ error: ErrorContrato) -> String? {
        if case let .fallo(_, mensaje) = error { return mensaje }
        return nil
    }

    func solicitudDeCarga(_ operacion: OperacionModelo, modelo: ModeloSnapshot,
                          r: RespuestaAccionLocal) -> SolicitudConfirmacion
    {
        let contexto = r.contexto.map { FormatoNumeros.contexto($0) } ?? TextosZona02e.t("barra.modelo.sin-dato")
        var resumen: String
        switch operacion {
        case .cargar:
            resumen = TextosZona02e.t("core.acciones-modelo-servicio.cargar-con-contexto-servicio-local", NombreModelo.presentable(modelo.nombre), contexto)
        case .liberar:
            resumen = TextosZona02e.t("core.acciones-modelo-servicio.parar-devolver-memoria-sistema", NombreModelo.presentable(modelo.nombre))
        case .reiniciar:
            resumen = TextosZona02e.t("core.acciones-modelo-servicio.parar-volver-cargar-con-contexto", NombreModelo.presentable(modelo.nombre), contexto)
        default:
            resumen = TextosZona02e.t("core.acciones-modelo-servicio.aplicar", operacion.titulo)
        }
        var efectos = r.efectos
        if let maximo = r.contextoMaxAhora, r.contexto != maximo, operacion == .cargar {
            efectos.append(TextosZona02e.t("core.acciones-modelo-servicio.capacidad-calculada-indica-ahora-cabria-hasta", FormatoNumeros.contexto(maximo)))
        }
        for liberable in r.liberables ?? [] where (liberable.gib ?? 0) > 0 {
            let uso = liberable.estaEnUso ? TextosZona02e.t("core.acciones-modelo-servicio.uso") : ""
            efectos.append(TextosZona02e.t("core.acciones-modelo-servicio.si-hace-falta-sitio-apagara", liberable.nombre, FormatoNumeros.gib(liberable.gib ?? 0), uso))
        }
        for aviso in r.avisos ?? [] {
            efectos.append(aviso.mensaje)
        }
        let interrumpir = r.confirmacion?.interrumpir ?? []
        let dicho = interrumpir.map(\.mensaje) + [r.consecuencia].compactMap(\.self)
        return SolicitudConfirmacion(
            operacion: operacion, modeloId: modelo.idBackend, resumen: resumen,
            efectos: efectos, persistente: false, huella: r.confirmacion?.huella,
            interrumpir: interrumpir, consecuencia: r.consecuencia, ademas: (r.pierden ?? []).filter { !dicho.contains($0) })
    }

    func ajuste(_ operacion: OperacionModelo, id: String, r: RespuestaAccionAjuste)
        -> SolicitudConfirmacion
    {
        SolicitudConfirmacion(
            operacion: operacion, modeloId: id,
            resumen: TextosZona02e.t("core.acciones-modelo-servicio.aplicar-cambio-persiste-puede-propagarse", operacion.titulo),
            efectos: r.efectos ?? [], persistente: true, huella: r.confirmacion?.huella)
    }
}
