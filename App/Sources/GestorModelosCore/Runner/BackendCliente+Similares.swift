//
//  BackendCliente+Similares.swift — lectura de imágenes parecidas
//
//  Solo lectura: ninguna búsqueda escribe nada. El DTO decodifica el estado
//  (`ok`/`aplazado`/`error`) tal cual llega, sin la comprobación de error del
//  sobre común: «aplazado» y «error» son parte del modo visto por el usuario,
//  no excepciones. La app traduce cada estado a su fase de interfaz.
//

import Foundation

extension BackendCliente {
    /// Como máximo 50 resultados y consulta ≤500 caracteres; la forma se valida
    /// antes de llegar aquí. La salida del backend puede traer el estado del
    /// servicio y el progreso de indexación (`pendientes`).
    @concurrent
    public func similares(entrada: EntradaSimilares) async throws -> RespuestaSimilares {
        let respuesta = try await ejecutor.ejecutar(.imagenesSimilares, jsonStdin: try JSONEncoder().encode(entrada))
        try respuesta.comprobarSalida()
        do {
            return try JSONDecoder().decode(RespuestaSimilares.self, from: respuesta.datos)
        } catch {
            throw ErrorBackend.datosNoValidos(String(describing: error))
        }
    }
}
