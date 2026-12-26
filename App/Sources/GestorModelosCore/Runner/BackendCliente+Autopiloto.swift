//
//  BackendCliente+Autopiloto.swift — Autopiloto: solo verbos cerrados del contrato
//
//  Ninguna función expone shell, rutas libres ni ejecución sin huella. El
//  trabajo padre se consulta con el mismo `trabajo estado` de `trabajo`.
//

import Foundation

extension BackendCliente {
    /// Resumen barato: no dispara comprobaciones pesadas ni carga modelos.
    public func autopilotoEstado() async throws -> RespuestaEstadoAutopiloto {
        try await decodificarB12(.autopilotoEstado)
    }

    public func autopilotoDiagnosticar(objetivo: ObjetivoAutopiloto, operacionId: String? = nil) async throws -> RespuestaDiagnosticoAutopiloto {
        try await decodificarB12(.autopilotoDiagnosticar,
                                 jsonStdin: try EntradaDiagnosticarAutopiloto(
                                    objetivo: objetivo, operacionId: operacionId).datosJSON())
    }

    /// Prepara el grafo y la huella; no descarga ni instala nada.
    public func autopilotoPlan(objetivo: ObjetivoAutopiloto, operacionId: String? = nil) async throws -> PlanAutopiloto {
        try await decodificarB12(.autopilotoPlan,
                                 jsonStdin: try EntradaPlanAutopiloto(
                                    objetivo: objetivo, operacionId: operacionId).datosJSON())
    }

    /// «Reintentar» tras aceptar una licencia. El backend vuelve a comprobar el acceso del token antes de
    /// planificar; Brida no acepta la licencia en nombre del usuario.
    public func autopilotoReintentar(objetivo: ObjetivoAutopiloto, operacionId: String? = nil)
        async throws -> PlanAutopiloto
    {
        try await decodificarB12(.autopilotoReintentar,
                                 jsonStdin: try EntradaPlanAutopiloto(
                                    objetivo: objetivo, operacionId: operacionId).datosJSON())
    }

    public func autopilotoReparar(objetivo: ObjetivoAutopiloto, causaId: String, operacionId: String? = nil)
        async throws -> PlanAutopiloto
    {
        guard !causaId.isEmpty else {
            throw ErrorBackend.fallo(codigo: "objetivo", mensaje: TextosZona02e.t("core.backend-cliente-b25.falta-causa-declarada-por-diagnostico"))
        }
        return try await decodificarB12(.autopilotoReparar,
                                        jsonStdin: try EntradaRepararAutopiloto(
                                            objetivo: objetivo, causaId: causaId, operacionId: operacionId).datosJSON())
    }

    public func autopilotoLeerLogs(objetivo: ObjetivoAutopiloto, jobId: String? = nil,
                                   maxRegistros: Int = 200) async throws -> RespuestaLogsAutopiloto
    {
        try await decodificarB12(.autopilotoLeerLogs,
                                 jsonStdin: try EntradaLogsAutopiloto(
                                    objetivo: objetivo, jobId: jobId, maxRegistros: maxRegistros).datosJSON())
    }

    /// Solo se llama tras el clic de la persona sobre un plan `listo` con huella.
    public func autopilotoEjecutar(plan: PlanAutopiloto, firma: DatosFirmaBrida) async throws -> RespuestaEjecucionAutopiloto {
        guard plan.esAplicable, let planId = plan.planId, let huella = plan.huella else {
            throw ErrorBackend.confirmacionInvalida
        }
        return try await decodificarB12(.autopilotoEjecutar,
                                        jsonStdin: try EntradaEjecutarAutopiloto(
                                            planId: planId, huella: huella, firma: firma,
                                            operacionId: plan.operacionId).datosJSON())
    }
}
