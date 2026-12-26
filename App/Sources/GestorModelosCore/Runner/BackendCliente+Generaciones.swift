//
//  BackendCliente+Generaciones.swift — lectura y borrado tipados de la galería
//
//  Listado (solo lectura): la respuesta conserva su `error` tal cual. Borrado y
//  restauración: la preparación nunca lanza nada (no manda `confirmacion`); la
//  ejecución solo con la huella preparada y la firma.
//

import Foundation

extension BackendCliente {
    /// Lista las generaciones según el contrato `generaciones` (solo lectura).
    public func generacionesListar(ambito: String, jobId: String? = nil, tipo: String? = nil,
                                   modo: String? = nil, modelo: String? = nil, lora: String? = nil,
                                   motor: String? = nil, desde: String? = nil, hasta: String? = nil,
                                   orden: String? = nil, limite: Int? = nil, cursor: String? = nil,
                                   benchmark: Bool? = nil, incluirSinSalida: Bool? = nil,
                                   textos: Bool? = nil) async throws -> RespuestaListarGeneraciones
    {
        let entrada = EntradaListarGeneraciones(ambito: ambito, jobId: jobId, tipo: tipo,
                                                modo: modo, modelo: modelo, lora: lora,
                                                motor: motor, desde: desde, hasta: hasta,
                                                orden: orden, limite: limite, cursor: cursor,
                                                benchmark: benchmark, incluirSinSalida: incluirSinSalida,
                                                textos: textos)
        return try await decodificarListado(.generacionesListar, jsonStdin: try entrada.datosJSON())
    }

    /// Prepara el borrado (solo lectura; no muta nada).
    public func generacionesBorrarPreparar(jobIds: [String]) async throws -> RespuestaBorradoGeneraciones {
        let entrada = EntradaBorrarGeneraciones(jobIds: jobIds)
        return try await decodificarBorrado(.generacionesBorrar, jsonStdin: try entrada.datosJSON())
    }

    /// Ejecuta el borrado con la huella de la preparación y la firma.
    public func generacionesBorrarEjecutar(jobIds: [String], huella: String,
                                           firma: DatosFirmaBrida) async throws -> RespuestaBorradoGeneraciones
    {
        guard !huella.isEmpty else {
            throw ErrorBackend.fallo(
                codigo: ErrorBackend.codigoConfirmacion,
                mensaje: TextosZona02e.t("core.backend-cliente-b16-b19.borrado-no-trae-huella-servicio-local"))
        }
        let entrada = EntradaBorrarGeneraciones(jobIds: jobIds, huella: huella, firma: firma)
        return try await decodificarBorrado(.generacionesBorrar, jsonStdin: try entrada.datosJSON())
    }

    /// Prepara la restauración (solo lectura; no muta nada).
    public func generacionesRestaurarPreparar(operacionId: String) async throws -> RespuestaBorradoGeneraciones {
        let entrada = EntradaRestaurarGeneraciones(operacionId: operacionId)
        return try await decodificarBorrado(.generacionesRestaurar, jsonStdin: try entrada.datosJSON())
    }

    /// Ejecuta la restauración con la huella de la preparación y la firma.
    public func generacionesRestaurarEjecutar(operacionId: String, huella: String,
                                              firma: DatosFirmaBrida) async throws -> RespuestaBorradoGeneraciones
    {
        guard !huella.isEmpty else {
            throw ErrorBackend.fallo(
                codigo: ErrorBackend.codigoConfirmacion,
                mensaje: TextosZona02e.t("core.backend-cliente-b27.restauracion-no-trae-huella-servicio-local"))
        }
        let entrada = EntradaRestaurarGeneraciones(operacionId: operacionId, huella: huella, firma: firma)
        return try await decodificarBorrado(.generacionesRestaurar, jsonStdin: try entrada.datosJSON())
    }

    /// Lectura del listado: conserva el estado y el error del contrato; nunca
    /// inventa datos. Devuelve `error` tal cual para que la UI lo diferencie.
    @concurrent
    private func decodificarListado(_ orden: OrdenBackend, jsonStdin: Data) async throws -> RespuestaListarGeneraciones {
        let respuesta = try await ejecutor.ejecutar(orden, jsonStdin: jsonStdin)
        try respuesta.comprobarSalida()
        do {
            return try JSONDecoder().decode(RespuestaListarGeneraciones.self, from: respuesta.datos)
        } catch {
            throw ErrorBackend.datosNoValidos(String(describing: error))
        }
    }

    @concurrent
    private func decodificarBorrado(_ orden: OrdenBackend, jsonStdin: Data) async throws -> RespuestaBorradoGeneraciones {
        let respuesta = try await ejecutor.ejecutar(orden, jsonStdin: jsonStdin)
        try respuesta.comprobarSalida()
        do {
            return try JSONDecoder().decode(RespuestaBorradoGeneraciones.self, from: respuesta.datos)
        } catch {
            throw ErrorBackend.datosNoValidos(String(describing: error))
        }
    }
}
