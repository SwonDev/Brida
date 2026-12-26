//
//  BackendCliente+Acciones.swift — órdenes explícitas de modelo
//
//  Toda mutación pasa por la allowlist tipada. La preparación nunca aplica;
//  la confirmación de ajuste exige la huella devuelta por la preparación.
//  El job, si el backend lo emite, se expone para consulta puntual.
//

import Foundation

/// Acción `modelo` con identificador de trabajo opcional, tal como lo emite el
/// backend.
public struct AccionLocalConJob: Sendable, Equatable {
    public let respuesta: RespuestaAccionLocal
    public let jobId: String?
}

extension BackendCliente {
    /// Prepara cargar, parar o reiniciar UN modelo: no muta nada y devuelve la huella ligada.
    public func prepararCarga(_ operacion: OperacionModelo, id: String) async throws -> AccionLocalConJob {
        guard let orden = Self.ordenCarga(operacion, id: id) else {
            throw ErrorBackend.datosNoValidos(TextosZona02e.t("core.backend-cliente-acciones.operacion-sin-orden-carga"))
        }
        return try await accionLocal(orden)
    }

    /// Ejecuta la carga confirmada y firmada. Devuelve el trabajo que la sigue. `interrumpir`: a quién acepta cortar la persona.
    public func confirmarCarga(_ operacion: OperacionModelo, id: String, huella: String, interrumpir: [CorteModelo] = [],
                               firma: DatosFirmaBrida, operacionId: String? = nil) async throws -> RespuestaTrabajo
    {
        guard let orden = Self.ordenCargaConfirmada(operacion, id: id) else {
            throw ErrorBackend.datosNoValidos(TextosZona02e.t("core.backend-cliente-acciones.operacion-sin-forma-confirmacion"))
        }
        let entrada = try JSONEncoder().encode(
            ConfirmacionCargaEntrada(confirmacion: .init(confirmado: true, huella: huella, interrumpir: interrumpir, firma: firma),
                                     operacionId: operacionId))
        return try await decodificar(orden, jsonStdin: entrada)
    }

    /// Acepta apagar esos modelos para que una creación en espera tenga sitio. La creación espera a que terminen de contestar.
    public func hacerSitio(jobId: String, modelos: [String]) async throws -> EstadoGenerar {
        try await decodificar(.generarSitio, jsonStdin: try JSONEncoder().encode(EntradaHacerSitio(jobId: jobId, modelos: modelos)))
    }

    /// Estado vivo de las cargas por modelo (lectura barata; solo el registro del backend).
    public func estadoCargas() async throws -> RespuestaModeloEstado {
        try await decodificar(.modeloEstado)
    }

    static func ordenCarga(_ operacion: OperacionModelo, id: String) -> OrdenBackend? {
        switch operacion {
        case .cargar: return .modeloCargar(id)
        case .liberar: return .modeloLiberar(id)
        case .reiniciar: return .modeloReiniciar(id)
        default: return nil
        }
    }

    static func ordenCargaConfirmada(_ operacion: OperacionModelo, id: String) -> OrdenBackend? {
        switch operacion {
        case .cargar: return .modeloCargarConfirmar(id)
        case .liberar: return .modeloLiberarConfirmar(id)
        case .reiniciar: return .modeloReiniciarConfirmar(id)
        default: return nil
        }
    }

    public func prepararAjuste(_ ajuste: OrdenBackend.Ajuste) async throws -> RespuestaAccionAjuste {
        try await decodificar(.ajuste(ajuste))
    }

    public func confirmarAjuste(_ ajuste: OrdenBackend.Ajuste, huella: String, firma: DatosFirmaBrida)
        async throws -> RespuestaAccionAjuste
    {
        let datos = try JSONEncoder().encode(ConfirmacionAjusteEntrada(huella: huella, firma: firma))
        return try await decodificar(.ajusteConfirmar(ajuste), jsonStdin: datos)
    }

    /// Revisar el archivo de un modelo. No abre ventanas ni servicios externos.
    public func probarModelo(id: String) async throws -> RespuestaTrabajo {
        let entrada = EntradaTrabajo(tipo: TipoMantenimiento.verificarModelo.rawValue, modeloId: id)
        return try await decodificar(
            .trabajoIniciar, jsonStdin: try JSONEncoder().encode(entrada)
        )
    }

    /// Verifica duplicados sueltos en local (progreso por bytes; sin red). No
    /// lleva modelo_id: el trabajo es del volumen.
    public func verificarDuplicados() async throws -> RespuestaTrabajo {
        let entrada = EntradaTrabajo(tipo: TipoMantenimiento.verificarDuplicados.rawValue)
        return try await decodificar(.trabajoIniciar, jsonStdin: try JSONEncoder().encode(entrada))
    }

    /// Consulta puntual, nunca sondeo: la llama la persona al pulsar «Consultar trabajo».
    public func estadoTrabajo(jobId: String) async throws -> RespuestaTrabajo {
        try await decodificar(.trabajoEstado(jobId))
    }

    /// Cómo va un trabajo que se sigue hasta el final. Uno que falló llega como cualquier otro estado, con su motivo, y no como un
    /// error de lectura: quien lo sigue no podría distinguirlos y seguiría esperando.
    @concurrent
    public func seguirTrabajo(jobId: String) async throws -> RespuestaTrabajo {
        let datos = try await ejecutor.ejecutar(.trabajoEstado(jobId), jsonStdin: nil).datos
        let trabajo = try JSONDecoder().decode(RespuestaTrabajo.self, from: datos)
        if trabajo.jobId == nil, case let .fallo(codigo, mensaje) = trabajo.error {
            throw ErrorBackend.fallo(codigo: codigo, mensaje: mensaje)
        }
        return trabajo
    }

    /// Cancela un trabajo activo si el backend lo dice. Método genérico de
    /// trabajo (devuelve RespuestaTrabajo), distinto de `cancelarTrabajo` (que
    /// devuelve RespuestaEjecucion).
    public func cancelarMantenimiento(jobId: String) async throws -> RespuestaTrabajo {
        try await decodificar(.trabajoCancelar(jobId))
    }

    @concurrent
    private func accionLocal(_ orden: OrdenBackend) async throws -> AccionLocalConJob {
        let respuesta = try await ejecutor.ejecutar(orden, jsonStdin: nil)
        // La preparación puede negarse con el motivo exacto (no cabe, está en uso…). Se lee el cuerpo aunque el
        // código de salida no sea 0 para no perder ese motivo detrás de «código de salida 1».
        guard let accion = try? JSONDecoder().decode(RespuestaAccionLocal.self, from: respuesta.datos) else {
            throw ErrorBackend.datosNoValidos("código de salida \(respuesta.codigoSalida)")
        }
        if case let .fallo(codigo, mensaje) = accion.error {
            throw ErrorBackend.fallo(codigo: codigo, mensaje: mensaje)
        }
        return AccionLocalConJob(respuesta: accion, jobId: respuesta.jobId)
    }

    @concurrent
    private func decodificar<T: Decodable>(
        _ orden: OrdenBackend, jsonStdin: Data? = nil
    ) async throws -> T {
        let respuesta = try await ejecutor.ejecutar(orden, jsonStdin: jsonStdin)
        try respuesta.comprobarSalida()
        return try decodificar(respuesta.datos)
    }

    private func decodificar<T: Decodable>(_ datos: Data) throws -> T {
        let valor = try JSONDecoder().decode(T.self, from: datos)
        if let error = Mirror(reflecting: valor).children.first(where: { $0.label == "error" })?.value
            as? ErrorContrato,
           case let .fallo(codigo, mensaje) = error {
            throw ErrorBackend.fallo(codigo: codigo, mensaje: mensaje)
        }
        return valor
    }
}

private struct ConfirmacionCargaEntrada: Encodable, Sendable {
    struct Confirmacion: Encodable, Sendable {
        let confirmado: Bool
        let huella: String
        let interrumpir: [CorteModelo]
        let firma: DatosFirmaBrida
    }

    let versionContrato = 1
    let confirmacion: Confirmacion
    let operacionId: String?

    enum CodingKeys: String, CodingKey {
        case confirmacion
        case versionContrato = "version_contrato"
        case operacionId = "operacion_id"
    }
}

private struct EntradaTrabajo: Encodable, Sendable {
    let versionContrato = 1
    let tipo: String
    let modeloId: String?

    init(tipo: String, modeloId: String? = nil) {
        self.tipo = tipo
        self.modeloId = modeloId
    }

    enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato"
        case tipo
        case modeloId = "modelo_id"
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(versionContrato, forKey: .versionContrato)
        try container.encode(tipo, forKey: .tipo)
        try container.encodeIfPresent(modeloId, forKey: .modeloId)
    }
}

/// Cuerpo de `generar sitio --json-stdin`.
private struct EntradaHacerSitio: Encodable {
    let versionContrato = 1
    let jobId: String
    let modelos: [String]

    private enum CodingKeys: String, CodingKey {
        case modelos
        case versionContrato = "version_contrato"
        case jobId = "job_id"
    }
}
