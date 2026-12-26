//
//  BackendCliente+AsistenteReparacion.swift — diagnóstico y reparación firmada
//
//  Tres verbos cerrados del CLI: `diagnosticar`, `plan-reparacion` y
//  `aplicar-reparacion` (el deshacer es el mismo verbo con `{deshacer: true}`).
//  El plan se confirma con la huella que devolvió el backend y la firma
//  `asistente.reparacion`; el cliente no acepta una confirmación sin firma.
//

import Foundation

extension BackendCliente {
    @concurrent
    public func asistenteDiagnosticar(codigo: String? = nil) async throws -> RespuestaDiagnosticoAsistente {
        let respuesta = try await ejecutor.ejecutar(
            .asistenteDiagnosticar(codigo), jsonStdin: nil)
        let valor: RespuestaDiagnosticoAsistente = try decodificarReparacion(
            respuesta, aceptaSalidaNoCero: true)
        if case let .fallo(codigo, mensaje) = valor.error {
            throw ErrorBackend.fallo(codigo: codigo, mensaje: mensaje)
        }
        return valor
    }

    /// Prepara el plan reversible. El backend vuelve a diagnosticar y devuelve la huella.
    @concurrent
    public func asistentePlan(id: String) async throws -> RespuestaPlanReparacionAsistente {
        guard !id.isEmpty else { throw ErrorBackend.confirmacionInvalida }
        // La forma del CLI es `--json-stdin`: el runner exige un objeto válido aunque el
        // backend vuelva a diagnosticar y no necesite más datos para preparar el plan.
        let respuesta = try await ejecutor.ejecutar(
            .asistentePlan(id), jsonStdin: Data("{\"version_contrato\":1}".utf8))
        let valor: RespuestaPlanReparacionAsistente = try decodificarReparacion(
            respuesta, aceptaSalidaNoCero: true)
        if case let .fallo(codigo, mensaje) = valor.error {
            throw ErrorBackend.fallo(codigo: codigo, mensaje: mensaje)
        }
        return valor
    }

    /// Solo se llama tras el clic de la persona; la firma cubre la huella del plan.
    /// El backend identifica el plan por su id y comprueba la huella en la confirmación.
    @concurrent
    public func asistenteAplicar(planId: String, huella: String, firma: DatosFirmaBrida) async throws
        -> RespuestaAplicarReparacionAsistente
    {
        guard !planId.isEmpty, !huella.isEmpty else { throw ErrorBackend.confirmacionInvalida }
        let datos = try EntradaAplicarReparacionAsistente(huella: huella, firma: firma).datosJSON()
        let respuesta = try await ejecutor.ejecutar(.asistenteAplicar(planId), jsonStdin: datos)
        return try decodificarReparacion(respuesta, aceptaSalidaNoCero: true)
    }

    @concurrent
    public func asistenteDeshacer(aplicacionId: String, huella: String, firma: DatosFirmaBrida) async throws
        -> RespuestaAplicarReparacionAsistente
    {
        guard !aplicacionId.isEmpty, !huella.isEmpty else { throw ErrorBackend.confirmacionInvalida }
        let datos = try EntradaDeshacerReparacionAsistente(huella: huella, firma: firma).datosJSON()
        let respuesta = try await ejecutor.ejecutar(.asistenteAplicar(aplicacionId), jsonStdin: datos)
        return try decodificarReparacion(respuesta, aceptaSalidaNoCero: true)
    }

    private func decodificarReparacion<T: Decodable>(
        _ respuesta: RespuestaRunner, aceptaSalidaNoCero: Bool
    ) throws -> T {
        guard respuesta.codigoSalida == 0 || aceptaSalidaNoCero else {
            throw ErrorBackend.datosNoValidos("código de salida \(respuesta.codigoSalida)")
        }
        do {
            return try JSONDecoder().decode(T.self, from: respuesta.datos)
        } catch {
            if let sobre = try? JSONDecoder().decode(EnvolventeError.self, from: respuesta.datos),
               case let .fallo(codigo, mensaje) = sobre.error {
                throw ErrorBackend.fallo(codigo: codigo, mensaje: mensaje)
            }
            throw ErrorBackend.datosNoValidos(String(describing: error))
        }
    }
}
