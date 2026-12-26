//
//  BackendCliente+Artefactos.swift — verbo `artefactos`
//
//  Todas las respuestas se descodican incluso cuando `estado == "error"`: la
//  interfaz necesita el código tipado (`servicio`, `ruta`, `permisos`, …) para
//  decidir si ofrece búsqueda por texto, avisa de una raíz inválida, etc.
//

import Foundation

extension BackendCliente {
    public func estadoArtefactos() async throws -> RespuestaEstadoArtefactos {
        try await decodificarArtefactos(.artefactosEstado, jsonStdin: nil)
    }

    public func consultarArtefactos(_ entrada: EntradaConsultarArtefactos) async throws
        -> RespuestaConsultarArtefactos {
        try await decodificarArtefactos(.artefactosConsultar, jsonStdin: try entrada.datosJSON())
    }

    public func indexarArtefactos(_ entrada: EntradaIndexarArtefactos) async throws
        -> RespuestaIndexarArtefactos {
        try await decodificarArtefactos(.artefactosIndexar, jsonStdin: try entrada.datosJSON())
    }

    public func listarRaicesArtefactos() async throws -> RespuestaRaicesArtefactos {
        try await decodificarArtefactos(.artefactosRaicesListar, jsonStdin: nil)
    }

    public func anadirRaizArtefactos(_ ruta: String) async throws -> RespuestaRaicesArtefactos {
        try await decodificarArtefactos(
            .artefactosRaicesAnadir,
            jsonStdin: try EntradaRaizArtefactos(ruta: ruta).datosJSON())
    }

    public func quitarRaizArtefactos(_ ruta: String) async throws -> RespuestaRaicesArtefactos {
        try await decodificarArtefactos(
            .artefactosRaicesQuitar,
            jsonStdin: try EntradaRaizArtefactos(ruta: ruta).datosJSON())
    }

    public func borrarIndiceArtefactos() async throws -> RespuestaBorrarArtefactos {
        try await decodificarArtefactos(.artefactosBorrar, jsonStdin: nil)
    }

    @concurrent
    private func decodificarArtefactos<T: Decodable>(
        _ orden: OrdenBackend, jsonStdin: Data?
    ) async throws -> T {
        let respuesta = try await ejecutor.ejecutar(orden, jsonStdin: jsonStdin)
        do {
            return try JSONDecoder().decode(T.self, from: respuesta.datos)
        } catch {
            throw ErrorBackend.datosNoValidos(String(describing: error))
        }
    }
}
