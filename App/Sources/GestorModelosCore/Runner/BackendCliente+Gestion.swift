//
//  BackendCliente+Gestion.swift — gestión del modelo en disco
//
//  Toda operación con efecto exige el token que emite `impacto` (ligado al
//  objetivo y a su huella). Los errores del backend vuelven dentro del sobre,
//  nunca como excepción: solo el transporte (proceso, JSON) lanza.
//

import Foundation

extension BackendCliente {
    public func gestionTamano(_ id: String) async throws -> SobreGestion<TamanoGestion> {
        try await gestion(.tamano, EntradaGestion(id: id))
    }

    public func gestionInventario() async throws -> SobreGestion<InventarioGestion> {
        try await gestion(.inventario, EntradaGestion())
    }

    /// Impacto de una operación: bloqueos, consumidores y el token para confirmarla.
    public func gestionImpacto(_ operacion: OperacionGestion, id: String?, modo: ModoEliminarGestion? = nil,
                               destino: String? = nil, paquete: String? = nil)
        async throws -> SobreGestion<ImpactoGestion>
    {
        try await gestion(.impacto, EntradaGestion(operacion: operacion, id: id, modo: modo,
                                                   destino: destino, paquete: paquete))
    }

    /// Borrado definitivo: el token y el identificador escrito por la persona.
    public func gestionEliminarDefinitivo(_ id: String, token: String, nombreConfirmado: String)
        async throws -> SobreGestion<EliminarGestion>
    {
        try await gestion(.eliminar, EntradaGestion(id: id, modo: .definitivo, token: token,
                                                    nombreConfirmado: nombreConfirmado))
    }

    /// Papelera, fase 1: el backend revalida y entrega las rutas exactas que se reciclan.
    /// Fase 2 (`confirmar`): comprueba que ya no están, limpia residuos y da de baja el catálogo.
    public func gestionPapelera(_ id: String, token: String, confirmar: Bool)
        async throws -> SobreGestion<EliminarGestion>
    {
        try await gestion(.eliminar, EntradaGestion(id: id, modo: .papelera,
                                                    fase: confirmar ? "confirmar" : "preparar", token: token))
    }

    /// Respaldar, restaurar o mover: lanza el trabajo y devuelve su `job_id`.
    public func gestionIniciar(_ operacion: OperacionGestion, id: String?, token: String,
                               destino: String? = nil, paquete: String? = nil)
        async throws -> SobreGestion<TrabajoIniciadoGestion>
    {
        precondition(operacion.esTrabajo, TextosZona02e.t("core.backend-cliente-gestion.solo-respaldar-restaurar-mover-son-trabajos"))
        return try await gestion(operacion, EntradaGestion(id: id, destino: destino, paquete: paquete, token: token))
    }

    public func gestionVerificar(_ id: String) async throws -> SobreGestion<VerificarGestion> {
        try await gestion(.verificar, EntradaGestion(id: id))
    }

    public func gestionTrabajo(_ jobId: String) async throws -> EstadoTrabajoGestion {
        try await decodificarGestion(.trabajoEstado(jobId), jsonStdin: nil)
    }

    public func gestionCancelar(_ jobId: String) async throws -> EstadoTrabajoGestion {
        try await decodificarGestion(.trabajoCancelar(jobId), jsonStdin: nil)
    }

    private func gestion<T: Decodable & Sendable>(_ operacion: OperacionGestion, _ entrada: EntradaGestion)
        async throws -> SobreGestion<T>
    {
        try await decodificarGestion(.gestion(operacion), jsonStdin: try entrada.datosJSON())
    }

    /// El CLI sale con 1 cuando el sobre trae `error`: ese sobre también se lee.
    @concurrent
    private func decodificarGestion<T: Decodable>(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> T {
        let respuesta = try await ejecutor.ejecutar(orden, jsonStdin: jsonStdin)
        guard respuesta.codigoSalida == 0 || respuesta.codigoSalida == 1 else {
            throw ErrorBackend.datosNoValidos("código de salida \(respuesta.codigoSalida)")
        }
        let decodificador = JSONDecoder()
        decodificador.keyDecodingStrategy = .convertFromSnakeCase
        do {
            return try decodificador.decode(T.self, from: respuesta.datos)
        } catch {
            throw ErrorBackend.datosNoValidos(String(describing: error))
        }
    }
}
