//
//  BackendCliente+Documentos.swift — chat con documentos y carpetas
//
//  Descodifica siempre el JSON del sobre, incluso con `estado: "error"`, para que
//  la app distinga códigos concretos (`servicio`, `indexando`, `ruta`, etc.).
//

import Foundation

extension BackendCliente {
    public func listarDocumentos() async throws -> RespuestaListarDocumentos {
        try await decodificarDocumento(.documentosListar, jsonStdin: nil)
    }

    public func crearDocumentos(_ entrada: EntradaCrearDocumentos) async throws -> RespuestaCrearDocumentos {
        try await decodificarDocumento(.documentosCrear, jsonStdin: try entrada.datosJSON())
    }

    public func estadoDocumentos(id: String) async throws -> RespuestaEstadoDocumentos {
        try await decodificarDocumento(.documentosEstado(id), jsonStdin: nil)
    }

    public func consultarDocumentos(id: String, entrada: EntradaConsultarDocumentos) async throws -> RespuestaConsultarDocumentos {
        try await decodificarDocumento(.documentosConsultar(id), jsonStdin: try entrada.datosJSON())
    }

    public func borrarDocumentos(id: String) async throws -> RespuestaBorrarDocumentos {
        try await decodificarDocumento(.documentosBorrar(id), jsonStdin: nil)
    }

    @concurrent
    private func decodificarDocumento<T: Decodable>(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> T {
        let respuesta = try await ejecutor.ejecutar(orden, jsonStdin: jsonStdin)
        do {
            return try JSONDecoder().decode(T.self, from: respuesta.datos)
        } catch {
            throw ErrorBackend.datosNoValidos(String(describing: error))
        }
    }
}
