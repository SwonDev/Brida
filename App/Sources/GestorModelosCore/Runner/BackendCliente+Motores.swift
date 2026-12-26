//
//  BackendCliente+Motores.swift — lecturas de uso y medidas para Motores
//
//  Ambas son órdenes de lectura de la allowlist; el runner comprueba el sobre
//  y este cliente solo descodifica. Sin red directa ni sondeos.
//

import Foundation

extension BackendCliente {
    /// Agregados `uso` de caché: filas por modelo/motor/hora y regresiones.
    @concurrent
    public func uso() async throws -> RespuestaUso {
        let respuesta = try await ejecutor.ejecutar(.uso, jsonStdin: nil)
        return try Self.decodificarMotores(respuesta)
    }

    /// `medidas` con los tipos anidados que no cubre `RespuestaMedidas`.
    @concurrent
    public func curvas() async throws -> RespuestaCurvas {
        let respuesta = try await ejecutor.ejecutar(.medidas, jsonStdin: nil)
        try respuesta.comprobarSalida()
        do {
            return try JSONDecoder().decode(RespuestaCurvas.self, from: respuesta.datos)
        } catch {
            throw ErrorBackend.datosNoValidos(String(describing: error))
        }
    }

    /// Benchmarks de `benchmark-multimedia` por modalidad, leídos de series
    /// comparables sin ejecutarlos.
    @concurrent
    public func benchmarkMultimedia() async throws -> RespuestaBenchmarkMultimedia {
        try Self.decodificarMotores(
            try await ejecutor.ejecutar(.benchmarkMultimedia, jsonStdin: nil)
        )
    }

    /// `benchmark-multimedia` completo: medidas crudas, métricas principales por
    /// modalidad y unidades. Lo usa el Inventario para mostrar la velocidad real de
    /// imagen, vídeo, voz, música y 3D, que no se mide en tok/s.
    @concurrent
    public func benchmarkMultimediaDetalle() async throws -> RespuestaMedidaMultimedia {
        let respuesta = try await ejecutor.ejecutar(.benchmarkMultimedia, jsonStdin: nil)
        try respuesta.comprobarSalida()
        do {
            let valor = try JSONDecoder().decode(RespuestaMedidaMultimedia.self, from: respuesta.datos)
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

    private static func decodificarMotores<T: Decodable & EnvolventeConError>(
        _ respuesta: RespuestaRunner
    ) throws -> T {
        try respuesta.comprobarSalida()
        do {
            let valor = try JSONDecoder().decode(T.self, from: respuesta.datos)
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
}

/// Las respuestas con sobre declaran `error`, igual que `SobreContratoComun`.
public protocol EnvolventeConError: Sendable {
    var error: ErrorContrato { get }
}

extension RespuestaUso: EnvolventeConError {}
