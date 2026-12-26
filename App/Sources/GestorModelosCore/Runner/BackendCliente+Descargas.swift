//
//  BackendCliente+Descargas.swift — cola de `descargas` y ejecución de `plan
//  ejecutar`
//
//  Todas las órdenes salen de la allowlist cerrada. La cola es un array llano
//  (sin sobre común); `plan ejecutar` usa el sobre de `RespuestaEjecucion`.
//  Ninguna de estas funciones ejecuta una descarga real por sí misma: solo
//  traduce la respuesta del ejecutor inyectado (doble en pruebas) a DTOs.
//

import Foundation

extension BackendCliente {
    /// `modelos-control descargas` devuelve la cola como array JSON. Si no puede leerla (el disco de la
    /// cola está desconectado o no responde), devuelve un error con la causa en lugar del array.
    @concurrent
    public func colaDescargas() async throws -> [Descarga] {
        let respuesta = try await ejecutor.ejecutar(.descargas, jsonStdin: nil)
        try respuesta.comprobarSalida()
        do {
            return try .legibles(try JSONDecoder().decode([SiSeLee<Descarga>].self, from: respuesta.datos))
        } catch let errorDeCola {
            let fallo: RespuestaAccionDescarga
            do {
                fallo = try JSONDecoder().decode(RespuestaAccionDescarga.self, from: respuesta.datos)
            } catch {
                throw ErrorBackend.datosNoValidos(String(describing: errorDeCola))
            }
            guard let causa = fallo.error else {
                throw ErrorBackend.datosNoValidos(String(describing: errorDeCola))
            }
            throw ErrorBackend.fallo(codigo: causa.codigo, mensaje: causa.mensaje)
        }
    }

    /// Inicia el plan confirmado. Solo se ejecuta con la huella del backend (la de
    /// `planificar` o la de la preparación), enviada por stdin con
    /// `confirmado=true`. Sin huella no se lanza ningún proceso: el error es
    /// «confirmacion».
    public func ejecutarPlan(planId: String, huella: String?, firma: DatosFirmaBrida,
                             operacionId: String? = nil) async throws -> RespuestaEjecucion {
        guard let huella, !huella.isEmpty else {
            throw ErrorBackend.fallo(
                codigo: ErrorBackend.codigoConfirmacion,
                mensaje: TextosZona02e.t("core.backend-cliente-descargas.plan-no-trae-huella-servicio-local"))
        }
        let cuerpo = try ConfirmacionPlanEntrada(huella: huella, firma: firma, operacionId: operacionId).datosJSON()
        return try await ejecucion(.planEjecutar(planId), jsonStdin: cuerpo)
    }

    /// Vuelve a preparar el plan al reanudar. El backend conserva las partes
    /// válidas; la app no reimplementa rangos ni Xet.
    public func planificar(_ entrada: EntradaPlanCatalogo) async throws -> RespuestaPlan {
        try await ClienteCatalogo(ejecutor: ejecutor).planificar(entrada)
    }

    /// Consulta puntual del trabajo. Nunca se llama en reposo.
    public func estadoEjecucion(jobId: String) async throws -> RespuestaEjecucion {
        try await ejecucion(.trabajoEstado(jobId))
    }

    /// Cancelación segura. El backend rechaza la petición en etapas no
    /// reversibles; el estado devuelto dice siempre si se aceptó.
    public func cancelarTrabajo(jobId: String) async throws -> RespuestaEjecucion {
        try await ejecucion(.trabajoCancelar(jobId))
    }

    @concurrent
    private func ejecucion(_ orden: OrdenBackend, jsonStdin: Data? = nil) async throws -> RespuestaEjecucion {
        let respuesta = try await ejecutor.ejecutar(orden, jsonStdin: jsonStdin)
        // El CLI sale con código 1 cuando la respuesta trae `error` no nulo, y eso incluye un trabajo que
        // terminó en fallo: su JSON de stdout es la respuesta y se lee antes de juzgar el código de salida.
        let valor = try? JSONDecoder().decode(RespuestaEjecucion.self, from: respuesta.datos)
        if let valor, valor.estado == .fallido { return valor }
        // Sobre de error (`error` no nulo, p. ej. «confirmacion» o «firma»): su código llega tal cual, salga como salga.
        if let sobre = try? JSONDecoder().decode(SobreErrorBackend.self, from: respuesta.datos),
           case let .fallo(codigo, mensaje) = sobre.error {
            throw ErrorBackend.fallo(codigo: codigo, mensaje: mensaje)
        }
        try respuesta.comprobarSalida()
        guard let valor else {
            throw ErrorBackend.datosNoValidos(TextosZona02e.t("core.backend-cliente-descargas.respuesta-sin-campos-trabajo"))
        }
        if case let .fallo(codigo, mensaje) = valor.error {
            throw ErrorBackend.fallo(codigo: codigo, mensaje: mensaje)
        }
        return valor
    }
}

/// Solo el campo `error` del contrato común: lee la causa de una respuesta sin campos de trabajo.
private struct SobreErrorBackend: Decodable {
    let error: ErrorContrato
}
