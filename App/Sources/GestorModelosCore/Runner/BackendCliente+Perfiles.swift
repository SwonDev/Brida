//
//  BackendCliente+Perfiles.swift — costura tipada de los perfiles de inferencia
//
//  Toda mutación pasa por la allowlist y por la validación del backend. Los datos
//  viajan por stdin acotado; nunca por argv, para que un prompt no aparezca en logs.
//

import Foundation

extension BackendCliente {
    /// Lectura de todos los perfiles efectivos, presets y rangos por motor.
    public func perfiles() async throws -> RespuestaPerfilesBrida {
        try await decodificarPerfiles(.perfiles, jsonStdin: nil)
    }

    public func guardarPerfil(id: String, perfil: PerfilInferenciaBrida) async throws
        -> PerfilInferenciaBrida {
        let entrada = try JSONEncoder().encode(EntradaGuardarPerfil(id: id, perfil: perfil))
        let respuesta: RespuestaGuardarPerfil = try await decodificarPerfiles(
            .perfilesGuardar, jsonStdin: entrada)
        guard let guardado = respuesta.perfil else {
            throw ErrorBackend.datosNoValidos(TextosZona02e.t("core.backend-cliente-perfiles.servicio-local-no-devolvio-perfil-guardado"))
        }
        return guardado
    }

    public func aplicarPreset(id: String, preset: String) async throws -> PerfilInferenciaBrida {
        let entrada = try JSONEncoder().encode(EntradaPerfilSimple(id: id, preset: preset))
        let respuesta: RespuestaGuardarPerfil = try await decodificarPerfiles(
            .perfilesPreset, jsonStdin: entrada)
        guard let guardado = respuesta.perfil else {
            throw ErrorBackend.datosNoValidos(TextosZona02e.t("core.backend-cliente-perfiles.servicio-local-no-devolvio-perfil-preset"))
        }
        return guardado
    }

    public func activarPerfil(id: String) async throws {
        let entrada = try JSONEncoder().encode(EntradaPerfilSimple(id: id))
        let _: RespuestaGuardarPerfil = try await decodificarPerfiles(.perfilesActivar, jsonStdin: entrada)
    }

    public func restablecerPerfil(id: String) async throws -> PerfilInferenciaBrida {
        let entrada = try JSONEncoder().encode(EntradaPerfilSimple(id: id))
        let respuesta: RespuestaGuardarPerfil = try await decodificarPerfiles(
            .perfilesRestablecer, jsonStdin: entrada)
        guard let perfil = respuesta.perfil else {
            throw ErrorBackend.datosNoValidos(TextosZona02e.t("core.backend-cliente-perfiles.servicio-local-no-devolvio-valores-por"))
        }
        return perfil
    }

    /// Las respuestas de perfiles llevanun sobre propio. Se lee también cuando el
    /// código de salida es 1 para no perder el campo y el rango que falló.
    @concurrent
    private func decodificarPerfiles<T: Decodable>(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> T {
        let respuesta = try await ejecutor.ejecutar(orden, jsonStdin: jsonStdin)
        do {
            let valor = try JSONDecoder().decode(T.self, from: respuesta.datos)
            if let error = (Mirror(reflecting: valor).children.first { $0.label == "error" }?.value)
                as? DetalleErrorPerfil, let mensaje = error.mensaje {
                throw ErrorBackend.fallo(codigo: error.codigo ?? "perfil", mensaje: mensaje)
            }
            try respuesta.comprobarSalida()
            return valor
        } catch let error as ErrorBackend {
            throw error
        } catch {
            throw ErrorBackend.datosNoValidos(TextosZona02e.t("core.backend-cliente-perfiles.respuesta-perfiles-no-valida"))
        }
    }
}
