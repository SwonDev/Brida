//
//  BackendCliente+Servicios.swift — prueba y benchmark de modelos de servicio
//
//  `modelo-probar` crea un trabajo con fixtures versionados: ni comandos, rutas
//  ni URLs desde la UI, y nunca se lanza al abrir una ficha.
//

import Foundation

extension BackendCliente {
    /// Lanza la prueba/benchmark y devuelve el sobre del trabajo creado.
    @concurrent
    public func modeloProbar(_ entrada: EntradaPruebaModelo) async throws -> RespuestaPruebaModelo {
        let respuesta = try await ejecutor.ejecutar(.modeloProbar, jsonStdin: try entrada.datosJSON())
        try respuesta.comprobarSalida()
        let sobre = try JSONDecoder().decode(RespuestaPruebaModelo.self, from: respuesta.datos)
        if case let .fallo(codigo, mensaje) = sobre.error {
            throw ErrorBackend.fallo(codigo: codigo, mensaje: mensaje)
        }
        return sobre
    }
}
