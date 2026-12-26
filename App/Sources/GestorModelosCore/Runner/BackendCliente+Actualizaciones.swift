//
//  BackendCliente+Actualizaciones.swift — órdenes por elemento
//
//  Lecturas: inventario y política global. Mutaciones: preparar (impacto y
//  huella), aplicar/revertir (confirmación ligada), canal, política, historial,
//  progreso y cancelación. Todo viaja por la allowlist de `OrdenBackend`.
//

import Foundation

extension BackendCliente {
    /// Inventario tipado de una categoría (o de todas, sin categoría).
    public func elementosActualizables(_ categoria: CategoriaElementoActualizable? = nil) async throws
        -> RespuestaElementosActualizables
    {
        try await decodificar(.actualizacionesElementoElementos, jsonStdin: nil,
                              tolerarCodigoNoCero: true)
    }

    /// Comprueba la última versión del canal. Red solo de metadatos; nunca aplica.
    public func comprobarElementos(_ categoria: CategoriaElementoActualizable?) async throws
        -> RespuestaElementosActualizables
    {
        let entrada = EntradaActualizacionesElemento(categoria: categoria?.rawValue)
        return try await decodificar(.actualizacionesElementoComprobar, jsonStdin: entrada.datosJSON(),
                                     tolerarCodigoNoCero: true)
    }

    public func politicaActualizaciones() async throws -> RespuestaPoliticaActualizaciones {
        try await decodificar(.actualizacionesElementoPolitica, jsonStdin: nil, tolerarCodigoNoCero: true)
    }

    public func guardarPoliticaActualizaciones(_ categorias: [CategoriaElementoActualizable: Bool]) async throws
        -> RespuestaPoliticaActualizaciones
    {
        let entrada = EntradaActualizacionesElemento(
            categorias: Dictionary(uniqueKeysWithValues: categorias.map { ($0.key.rawValue, $0.value) }))
        return try await decodificar(.actualizacionesElementoPoliticaGuardar, jsonStdin: entrada.datosJSON(),
                                     tolerarCodigoNoCero: true)
    }

    /// Prepara UNA acción: no muta nada. Devuelve además los bytes exactos que
    /// se devolverán con la confirmación, sin recomponer el plan en la app.
    @concurrent
    public func prepararElemento(_ elemento: String, accion: String,
                                 simulacion: Bool = false) async throws
        -> (respuesta: RespuestaPrepararElemento, cruda: Data)
    {
        let entrada = EntradaActualizacionesElemento(elemento: elemento, accion: accion,
                                                     simulacion: simulacion ? true : nil)
        let ejecucion = try await ejecutor.ejecutar(.actualizacionesElementoPreparar,
                                                   jsonStdin: entrada.datosJSON())
        let respuesta = try Self.decodificarTolerante(RespuestaPrepararElemento.self, de: ejecucion)
        return (respuesta, ejecucion.datos)
    }

    /// Aplica la preparación exacta con la confirmación (y su firma si el modo lo exige).
    @concurrent
    public func aplicarElemento(_ cruda: Data) async throws -> RespuestaAplicarElemento {
        let ejecucion = try await ejecutor.ejecutar(.actualizacionesElementoAplicar, jsonStdin: cruda)
        return try Self.decodificarTolerante(RespuestaAplicarElemento.self, de: ejecucion)
    }

    @concurrent
    public func canalElemento(_ entrada: EntradaActualizacionesElemento) async throws -> RespuestaCanalElemento {
        let ejecucion = try await ejecutor.ejecutar(.actualizacionesElementoCanal,
                                                   jsonStdin: entrada.datosJSON())
        return try Self.decodificarTolerante(RespuestaCanalElemento.self, de: ejecucion)
    }

    @concurrent
    public func historialElemento(_ elemento: String) async throws -> RespuestaHistorialElemento {
        let entrada = EntradaActualizacionesElemento(elemento: elemento)
        let ejecucion = try await ejecutor.ejecutar(.actualizacionesElementoHistorial,
                                                   jsonStdin: entrada.datosJSON())
        return try Self.decodificarTolerante(RespuestaHistorialElemento.self, de: ejecucion)
    }

    @concurrent
    public func progresoElemento(_ elemento: String) async throws -> RespuestaProgresoElemento {
        let entrada = EntradaActualizacionesElemento(elemento: elemento)
        let ejecucion = try await ejecutor.ejecutar(.actualizacionesElementoProgreso,
                                                   jsonStdin: entrada.datosJSON())
        return try Self.decodificarTolerante(RespuestaProgresoElemento.self, de: ejecucion)
    }

    /// Pide cancelar; el backend la obedece en el siguiente punto seguro.
    @concurrent
    public func cancelarElemento(_ elemento: String) async throws -> RespuestaProgresoElemento {
        let entrada = EntradaActualizacionesElemento(elemento: elemento)
        let ejecucion = try await ejecutor.ejecutar(.actualizacionesElementoCancelar,
                                                   jsonStdin: entrada.datosJSON())
        return try Self.decodificarTolerante(RespuestaProgresoElemento.self, de: ejecucion)
    }

    /// El backend publica el motivo exacto con código de salida 1; se lee igual.
    @concurrent
    private func decodificar<T: Decodable>(_ orden: OrdenBackend, jsonStdin: Data?,
                                           tolerarCodigoNoCero: Bool) async throws -> T
    {
        let respuesta = try await ejecutor.ejecutar(orden, jsonStdin: jsonStdin)
        if tolerarCodigoNoCero { return try Self.decodificarTolerante(T.self, de: respuesta) }
        try respuesta.comprobarSalida()
        return try Self.decodificarTolerante(T.self, de: respuesta)
    }

    private static func decodificarTolerante<T: Decodable>(_ tipo: T.Type, de respuesta: RespuestaRunner) throws
        -> T
    {
        do { return try JSONDecoder().decode(tipo, from: respuesta.datos) }
        catch {
            if let sobre = try? JSONDecoder().decode(EnvolventeError.self, from: respuesta.datos),
               case let .fallo(codigo, mensaje) = sobre.error {
                throw ErrorBackend.fallo(codigo: codigo, mensaje: mensaje)
            }
            throw ErrorBackend.datosNoValidos(String(describing: error))
        }
    }
}
