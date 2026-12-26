//
//  BackendCliente+H31.swift — preparación y ejecución tipadas del deshacer
//

import Foundation

extension BackendCliente {
    /// Prepara sin efecto los verbos publicados por `historial-operaciones`.
    /// La migración de Autopiloto es la excepción: su contrato actual no
    /// ofrece una ruta de preparación y conserva la huella del plan original.
    public func prepararReversion(_ reversion: ReversionHistorial) async throws -> RespuestaReversionHistorial {
        guard let verbo = reversion.verbo else { throw ErrorBackend.confirmacionInvalida }
        switch verbo {
        case "motor-revertir":
            guard let motor = reversion.entrada?.motor, Self.identificadorReversionValido(motor) else {
                throw ErrorBackend.confirmacionInvalida
            }
            return try await decodificarH31(.motorRevertir,
                                             jsonStdin: try EntradaPrepararReversion(motor: motor).datosJSON())
        case "actualizar-modelo revertir":
            guard let modelo = reversion.entrada?.modeloId, Self.identificadorReversionValido(modelo) else {
                throw ErrorBackend.confirmacionInvalida
            }
            return try await decodificarH31(.actualizarModeloRevertir,
                                             jsonStdin: try EntradaPrepararReversion(modeloId: modelo).datosJSON())
        case "limpieza restaurar":
            guard let operacion = reversion.entrada?.operacionId,
                  Self.identificadorOperacionReversionValido(operacion) else {
                throw ErrorBackend.confirmacionInvalida
            }
            return try await decodificarH31(.limpiezaRestaurar,
                                             jsonStdin: try EntradaPrepararReversion(operacionId: operacion).datosJSON())
        case "generaciones restaurar":
            guard reversion.entrada?.versionContrato == 1,
                  let operacion = reversion.entrada?.operacionId,
                  Self.identificadorOperacionReversionValido(operacion) else {
                throw ErrorBackend.confirmacionInvalida
            }
            return try await decodificarH31(.generacionesRestaurar,
                                             jsonStdin: try EntradaPrepararReversion(operacionId: operacion).datosJSON())
        case "ajuste":
            let (ajuste, _, _) = try Self.ajusteReversion(reversion)
            return try await decodificarH31(.ajuste(ajuste))
        case "autopiloto revertir":
            throw ErrorBackend.fallo(codigo: "preparacion_no_disponible",
                                     mensaje: TextosZona02e.t("core.backend-cliente-h31.plan-autopiloto-usa-huella-plan-original"))
        default:
            throw ErrorBackend.fallo(codigo: "reversion_no_permitida", mensaje: TextosZona02e.t("core.backend-cliente-h31.verbo-reversion-no-esta-permitido"))
        }
    }

    /// Ejecuta solo con la huella de la preparación y la firma.
    public func ejecutarReversion(_ reversion: ReversionHistorial, huella: String,
                                  firma: DatosFirmaBrida) async throws -> RespuestaReversionHistorial {
        guard !huella.isEmpty, let verbo = reversion.verbo else { throw ErrorBackend.confirmacionInvalida }
        switch verbo {
        case "motor-revertir":
            guard let motor = reversion.entrada?.motor, Self.identificadorReversionValido(motor) else {
                throw ErrorBackend.confirmacionInvalida
            }
            return try await decodificarH31(.motorRevertir,
                jsonStdin: try Self.datosEntrada(motor: motor, huella: huella, firma: firma))
        case "actualizar-modelo revertir":
            guard let modelo = reversion.entrada?.modeloId, Self.identificadorReversionValido(modelo) else {
                throw ErrorBackend.confirmacionInvalida
            }
            return try await decodificarH31(.actualizarModeloRevertir,
                jsonStdin: try Self.datosEntrada(modeloId: modelo, huella: huella, firma: firma))
        case "limpieza restaurar":
            guard let operacion = reversion.entrada?.operacionId,
                  Self.identificadorOperacionReversionValido(operacion) else {
                throw ErrorBackend.confirmacionInvalida
            }
            return try await decodificarH31(.limpiezaRestaurar,
                jsonStdin: try Self.datosEntrada(operacionId: operacion, huella: huella, firma: firma))
        case "generaciones restaurar":
            guard reversion.entrada?.versionContrato == 1,
                  let operacion = reversion.entrada?.operacionId,
                  Self.identificadorOperacionReversionValido(operacion) else {
                throw ErrorBackend.confirmacionInvalida
            }
            return try await decodificarH31(.generacionesRestaurar,
                jsonStdin: try Self.datosEntrada(operacionId: operacion, huella: huella, firma: firma))
        case "autopiloto revertir":
            guard let job = reversion.entrada?.jobId,
                  job.range(of: "^[0-9a-f]{6,32}$", options: .regularExpression) != nil else {
                throw ErrorBackend.confirmacionInvalida
            }
            return try await decodificarH31(.autopilotoRevertir,
                jsonStdin: try Self.datosEntrada(jobId: job, huella: huella, firma: firma))
        case "ajuste":
            let (ajuste, _, _) = try Self.ajusteReversion(reversion)
            let datos = try JSONEncoder().encode(ConfirmacionAjusteEntrada(huella: huella, firma: firma))
            return try await decodificarH31(.ajusteConfirmar(ajuste), jsonStdin: datos)
        default:
            throw ErrorBackend.fallo(codigo: "reversion_no_permitida", mensaje: TextosZona02e.t("core.backend-cliente-h31.verbo-reversion-no-esta-permitido"))
        }
    }

    @concurrent
    private func decodificarH31(_ orden: OrdenBackend, jsonStdin: Data? = nil) async throws
        -> RespuestaReversionHistorial
    {
        let respuesta = try await ejecutor.ejecutar(orden, jsonStdin: jsonStdin)
        let sobre = respuesta.contrato
            ?? (try? JSONDecoder().decode(SobreContratoComun.self, from: respuesta.datos))
        if let sobre, case let .fallo(codigo, mensaje) = sobre.error {
            throw ErrorBackend.fallo(codigo: codigo, mensaje: mensaje)
        }
        try respuesta.comprobarSalida()
        let valor: RespuestaReversionHistorial
        do {
            valor = try JSONDecoder().decode(RespuestaReversionHistorial.self, from: respuesta.datos)
        } catch {
            throw ErrorBackend.datosNoValidos(String(describing: error))
        }
        return valor
    }

    private static func datosEntrada(motor: String? = nil, modeloId: String? = nil,
                                     operacionId: String? = nil, jobId: String? = nil,
                                     huella: String, firma: DatosFirmaBrida) throws -> Data {
        try JSONEncoder().encode(EntradaConfirmarReversionHistorial(
            motor: motor, modeloId: modeloId, operacionId: operacionId, jobId: jobId,
            huella: huella, firma: firma))
    }

    private static func identificadorReversionValido(_ valor: String) -> Bool {
        valor.range(of: "^[A-Za-z0-9][A-Za-z0-9._:-]{0,99}$", options: .regularExpression) != nil
    }

    private static func identificadorOperacionReversionValido(_ valor: String) -> Bool {
        valor.range(of: "^[0-9a-f]{16}$", options: .regularExpression) != nil
    }

    private static func ajusteReversion(_ reversion: ReversionHistorial) throws
        -> (OrdenBackend.Ajuste, String, String)
    {
        guard let args = reversion.argumentos, args.count == 3,
              identificadorReversionValido(args[1]) else { throw ErrorBackend.confirmacionInvalida }
        let nombre = args[0], ident = args[1], valor = args[2]
        switch nombre {
        case "contexto":
            guard let tokens = Int(valor), (1...1_000_000_000).contains(tokens) else {
                throw ErrorBackend.confirmacionInvalida
            }
            return (.contexto(ident: ident, tokens: tokens), nombre, valor)
        case "razonamiento":
            guard identificadorReversionValido(valor) else { throw ErrorBackend.confirmacionInvalida }
            return (.razonamiento(ident: ident, nivel: valor), nombre, valor)
        case "motor":
            guard identificadorReversionValido(valor) else { throw ErrorBackend.confirmacionInvalida }
            return (.motor(ident: ident, motor: valor), nombre, valor)
        case "imponer":
            guard valor == "on" || valor == "off" else { throw ErrorBackend.confirmacionInvalida }
            return (.imponer(ident: ident, forzar: valor == "on"), nombre, valor)
        case "flash":
            guard ["on", "off", "auto"].contains(valor) else { throw ErrorBackend.confirmacionInvalida }
            return (.flash(ident: ident, valor: valor), nombre, valor)
        case "capas":
            guard let capas = Int(valor), (0...999).contains(capas) else { throw ErrorBackend.confirmacionInvalida }
            return (.capas(ident: ident, capas: capas), nombre, valor)
        default:
            throw ErrorBackend.fallo(codigo: "reversion_no_permitida", mensaje: TextosZona02e.t("core.backend-cliente-h31.ese-ajuste-no-tiene-reversion-admitida"))
        }
    }
}

private struct EntradaPrepararReversion: Encodable {
    let versionContrato = 1
    let motor: String?
    let modeloId: String?
    let operacionId: String?

    init(motor: String? = nil, modeloId: String? = nil, operacionId: String? = nil) {
        self.motor = motor
        self.modeloId = modeloId
        self.operacionId = operacionId
    }

    enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato"
        case motor
        case modeloId = "modelo_id"
        case operacionId = "operacion_id"
    }

    func datosJSON() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }
}
