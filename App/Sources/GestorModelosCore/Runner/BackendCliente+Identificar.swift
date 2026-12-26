//
//  BackendCliente+Identificar.swift — puerta tipada de «identificar y importar»
//
//  `identificar` registra un trabajo de tipo «identificar» (el sha256 se
//  calcula en el backend); el estado se consulta con el verbo genérico `trabajo
//  estado|cancelar` (tipo identificar, no `trabajo` propiamente dicho).
//  `importar` registra un trabajo de importación tras la confirmación con la
//  huella del plan. La app nunca construye la ruta ni el destino por sí misma.
//
import Foundation

extension BackendCliente {
    /// Registra el trabajo de identificación de un archivo o carpeta MLX.
    /// `respuesta.aceptado` solo significa que el trabajo quedó registrado.
    @concurrent
    public func identificar(ruta: String, sha256: String? = nil) async throws -> RespuestaIdentificarIniciar {
        let entrada = EntradaIdentificar(ruta: ruta, sha256: sha256)
        let datos = try entrada.datosJSON()
        let respuesta = try await ejecutor.ejecutar(.identificar, jsonStdin: datos)
        try Self.comprobarSobre(respuesta)
        try respuesta.comprobarSalida()
        do {
            let valor = try JSONDecoder().decode(RespuestaIdentificarIniciar.self, from: respuesta.datos)
            if case let .fallo(codigo, mensaje) = valor.error {
                throw ErrorBackend.fallo(codigo: codigo, mensaje: mensaje)
            }
            return valor
        } catch let error as ErrorBackend {
            throw error
        } catch {
            throw ErrorBackend.datosNoValidos(String(describing: error))
        }
    }

    /// Estado puntual del trabajo de identificación o de importación.
    /// El sobre se decodifica con tolerancia a lo que el backend aún no publica.
    @concurrent
    public func estadoIdentificar(jobId: String) async throws -> EstadoIdentificar {
        let respuesta = try await ejecutor.ejecutar(.trabajoEstado(jobId), jsonStdin: nil)
        try Self.comprobarSobre(respuesta)
        try respuesta.comprobarSalida()
        do {
            return try JSONDecoder().decode(EstadoIdentificar.self, from: respuesta.datos)
        } catch {
            throw ErrorBackend.datosNoValidos(String(describing: error))
        }
    }

    /// Cancela solo ese trabajo de identificación. El backend informa si la
    /// etapa lo permite; igual que en Estudio la app no espera un resultado.
    @concurrent
    public func cancelarIdentificar(jobId: String) async throws -> EstadoIdentificar {
        let respuesta = try await ejecutor.ejecutar(.trabajoCancelar(jobId), jsonStdin: nil)
        try Self.comprobarSobre(respuesta)
        try respuesta.comprobarSalida()
        do {
            return try JSONDecoder().decode(EstadoIdentificar.self, from: respuesta.datos)
        } catch {
            throw ErrorBackend.datosNoValidos(String(describing: error))
        }
    }

    /// Registra el trabajo de importación tras la confirmación. Requiere la
    /// huella del plan actual; sin ella el sobre de error lo rechaza.
    @concurrent
    public func importar(jobId: String, accion: String, huella: String, firma: DatosFirmaBrida) async throws -> RespuestaImportar {
        guard ["enlazar", "mover", "copiar"].contains(accion) else {
            throw ErrorBackend.confirmacionInvalida
        }
        let entrada = EntradaImportar(jobId: jobId, accion: accion, huella: huella, firma: firma)
        let datos = try entrada.datosJSON()
        let respuesta = try await ejecutor.ejecutar(.identificarImportar, jsonStdin: datos)
        try Self.comprobarSobre(respuesta)
        try respuesta.comprobarSalida()
        do {
            let valor = try JSONDecoder().decode(RespuestaImportar.self, from: respuesta.datos)
            if case let .fallo(codigo, mensaje) = valor.error {
                throw ErrorBackend.fallo(codigo: codigo, mensaje: mensaje)
            }
            return valor
        } catch let error as ErrorBackend {
            throw error
        } catch {
            throw ErrorBackend.datosNoValidos(String(describing: error))
        }
    }

    /// El sobre de error puede llegar sin las claves del DTO de importación.
    private static func comprobarSobre(_ respuesta: RespuestaRunner) throws {
        let sobre = respuesta.contrato
            ?? (try? JSONDecoder().decode(SobreContratoComun.self, from: respuesta.datos))
        if let sobre, case let .fallo(codigo, mensaje) = sobre.error {
            throw ErrorBackend.fallo(codigo: codigo, mensaje: mensaje)
        }
    }
}
