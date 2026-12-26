//
//  BackendCliente+AjustesMotor.swift: ficha, versiones, ajustes, autoarranque y registro
//
//  El sobre con `error` se decodifica como dato, como en el resto del control de servidores.
//

import Foundation

/// Lo que la app necesita de la ficha de un motor. Protocolo para probar el almacén sin proceso.
public protocol ClienteAjustesMotor: Sendable {
    @concurrent
    func fichaServidorMotor(instancia: String) async throws -> RespuestaFichaServidor
    func prepararConmutarVersion(instancia: String, version: String) async throws -> RespuestaPrepararConmutar
    func confirmarConmutarVersion(_ entrada: EntradaConmutarVersion) async throws -> RespuestaConmutarVersion
    func guardarAjustesMotor(_ entrada: EntradaGuardarAjustesMotor) async throws -> RespuestaGuardarAjustesMotor
    func guardarAutoMotor(_ entrada: EntradaAutoMotor) async throws -> RespuestaAutoMotor
    func vigilarServidoresMotor() async throws -> RespuestaVigilarMotores
    func logsServidorMotor(instancia: String, lineas: Int) async throws -> RespuestaLogsServidor
}

extension BackendCliente: ClienteAjustesMotor {
    public func fichaServidorMotor(instancia: String) async throws -> RespuestaFichaServidor {
        try await decodificarAjustesMotor(.servidorMotorFicha(instancia), jsonStdin: nil)
    }

    public func prepararConmutarVersion(instancia: String, version: String) async throws
        -> RespuestaPrepararConmutar {
        try await decodificarAjustesMotor(
            .servidorMotorConmutar(instancia: instancia, version: version), jsonStdin: nil)
    }

    public func confirmarConmutarVersion(_ entrada: EntradaConmutarVersion) async throws
        -> RespuestaConmutarVersion {
        try await decodificarAjustesMotor(
            .servidorMotorConmutarConfirmar, jsonStdin: try JSONEncoder().encode(entrada))
    }

    public func guardarAjustesMotor(_ entrada: EntradaGuardarAjustesMotor) async throws
        -> RespuestaGuardarAjustesMotor {
        try await decodificarAjustesMotor(
            .servidorMotorAjustesGuardar, jsonStdin: try JSONEncoder().encode(entrada))
    }

    public func guardarAutoMotor(_ entrada: EntradaAutoMotor) async throws -> RespuestaAutoMotor {
        try await decodificarAjustesMotor(
            .servidorMotorAutoGuardar, jsonStdin: try JSONEncoder().encode(entrada))
    }

    public func vigilarServidoresMotor() async throws -> RespuestaVigilarMotores {
        try await decodificarAjustesMotor(.servidorMotorVigilar, jsonStdin: nil)
    }

    public func logsServidorMotor(instancia: String, lineas: Int) async throws -> RespuestaLogsServidor {
        try await decodificarAjustesMotor(
            .servidorMotorLogs(instancia: instancia, lineas: lineas), jsonStdin: nil)
    }

    @concurrent
    private func decodificarAjustesMotor<T: Decodable>(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> T {
        let respuesta = try await ejecutor.ejecutar(orden, jsonStdin: jsonStdin)
        do {
            return try JSONDecoder().decode(T.self, from: respuesta.datos)
        } catch {
            try respuesta.comprobarSalida()
            throw ErrorBackend.datosNoValidos(String(describing: error))
        }
    }
}
