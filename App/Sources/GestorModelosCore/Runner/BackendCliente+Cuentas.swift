//
//  BackendCliente+Cuentas.swift — cuentas HF/Civitai
//
//  Lectura heredada `cuentas` (sin sobre de contrato) y las dos formas JSON
//  de vincular/desvincular. El token NUNCA va en argv, entorno persistente,
//  archivo, log, error ni salida: solo viaja en el cuerpo JSON por stdin con
//  tope de 4 KiB fijado por el backend (OrdenBackend.limiteStdin).
//
import Foundation

extension BackendCliente {
    /// Cuentas vinculadas: `{"hf"?:{...},"civitai"?:{...}}` sin sobre.
    @concurrent
    public func cuentas() async throws -> RespuestaCuentas {
        let respuesta = try await ejecutor.ejecutar(.cuentas, jsonStdin: nil)
        try respuesta.comprobarSalida()
        do {
            return try JSONDecoder().decode(RespuestaCuentas.self, from: respuesta.datos)
        } catch {
            throw ErrorBackend.datosNoValidos(String(describing: error))
        }
    }

    /// Vincular: token por stdin JSON, nunca en argv. Devuelve el DTO de
    /// `motores`.
    public func vincularCuenta(proveedor: Proveedor, token: String) async throws -> RespuestaCuenta {
        let entrada = EntradaCuentaVincular(proveedor: proveedor, token: token)
        return try await decodificarCuenta(.cuentaVincular, jsonStdin: try JSONEncoder().encode(entrada))
    }

    /// Desvincular: el proveedor identificado, sin token.
    public func desvincularCuenta(proveedor: Proveedor) async throws -> RespuestaCuenta {
        let orden: OrdenBackend = switch proveedor {
        case .hf: .cuentaDesvincular(.hf)
        case .civitai: .cuentaDesvincular(.civitai)
        }
        return try await decodificarCuenta(orden)
    }

    /// Comprobar: valida la clave guardada contra el servicio. No la reemplaza ni la devuelve.
    public func comprobarCuenta(proveedor: Proveedor) async throws -> RespuestaComprobacionCuenta {
        let orden: OrdenBackend = switch proveedor {
        case .hf: .cuentaComprobar(.hf)
        case .civitai: .cuentaComprobar(.civitai)
        }
        return try await decodificarCuenta(orden)
    }

    @concurrent
    private func decodificarCuenta<T: Decodable>(
        _ orden: OrdenBackend, jsonStdin: Data? = nil
    ) async throws -> T {
        let respuesta = try await ejecutor.ejecutar(orden, jsonStdin: jsonStdin)
        try respuesta.comprobarSalida()
        let valor: T
        do {
            valor = try JSONDecoder().decode(T.self, from: respuesta.datos)
        } catch {
            throw ErrorBackend.datosNoValidos(String(describing: error))
        }
        if let error = Mirror(reflecting: valor).children.first(where: { $0.label == "error" })?.value
            as? ErrorContrato,
           case let .fallo(codigo, mensaje) = error {
            throw ErrorBackend.fallo(codigo: codigo, mensaje: mensaje)
        }
        return valor
    }
}

private struct EntradaCuentaVincular: Encodable, Sendable {
    let versionContrato = 1
    let proveedor: Proveedor
    let token: String

    enum CodingKeys: String, CodingKey {
        case proveedor, token
        case versionContrato = "version_contrato"
    }
}
