//
//  BackendCliente+Salud.swift — puente del Centro de salud
//
//  Las tres órdenes de `salud` (`salud estado|comprobar|exportar --json-stdin`).
//  `estado` y `comprobar` devuelven la instantánea de `centro_salud`; `exportar`,
//  el documento que ya saneó `diagnostico_exportable`: lista positiva, sin rutas ni
//  credenciales. La app no lo recompone: guarda exactamente los bytes recibidos, y
//  los DTO solo describen el contrato para la interfaz. Si el sobre trae un error,
//  se convierte en `ErrorBackend` tipado y la interfaz lo muestra con un texto
//  propio.
//

import Foundation

/// Contrato canónico de la causa: `codigo` del catálogo cerrado (o «otro») y `resumen` con el
/// texto fijo de la plantilla. Ningún backend emite `plantilla`, así que la decodificación es
/// estricta: cualquier otra clave, también junto a `resumen`, se rechaza.
public struct CausaSalud: Decodable, Sendable, Equatable {
    public let codigo: String
    public let resumen: String

    private enum Claves: String, CodingKey { case codigo, resumen }
    private struct ClaveLibre: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    public init(from decoder: Decoder) throws {
        let todas = try decoder.container(keyedBy: ClaveLibre.self)
        if let ajena = todas.allKeys.first(where: { Claves(rawValue: $0.stringValue) == nil }) {
            throw DecodingError.dataCorruptedError(
                forKey: ajena, in: todas, debugDescription: "La causa solo admite codigo y resumen")
        }
        let causa = try decoder.container(keyedBy: Claves.self)
        codigo = try causa.decode(String.self, forKey: .codigo)
        resumen = try causa.decode(String.self, forKey: .resumen)
    }
}

/// Una comprobación de `centro_salud`, igual en la instantánea y en el documento
/// exportable.
public struct ComprobacionSalud: Decodable, Sendable, Equatable {
    public let id: String
    public let categoria: String
    public let estado: String
    public let peso: Double?
    public let reparable: Bool?
    public let causa: CausaSalud?
    /// A qué se refiere: «modelo» o «motor» con su nombre.
    public var evidencias: [EvidenciaSalud]?
}

public struct EvidenciaSalud: Decodable, Sendable, Equatable {
    public let tipo: String
    public let valor: String
}

/// Instantánea de `centro_salud` tal como la emiten `salud estado` y `salud comprobar`. Sin
/// revisión previa `salud` responde `parcial`, sin puntuación y sin comprobaciones.
/// `adelantada` y `aplazada` solo viajan en `comprobar`: si la revisión se ha hecho en ese
/// momento o, si no, por qué y cuándo se hará.
public struct InstantaneaSalud: Decodable, Sendable, Equatable {
    public let versionContrato: VersionContrato
    public let estado: String
    public let error: ErrorContrato
    public let capturado: String
    public let proximaComprobacion: String
    public let puntuacion: Int?
    public let cobertura: Double
    public let comprobaciones: [ComprobacionSalud]
    public let adelantada: Bool?
    public let aplazada: Aplazamiento?

    /// Motivo por el que la revisión pedida queda para más tarde, ya redactado en el idioma de la app.
    public struct Aplazamiento: Decodable, Sendable, Equatable {
        public let codigo: String
        public let mensaje: String
    }

    public enum CodingKeys: String, CodingKey {
        case estado, error, capturado, puntuacion, cobertura, comprobaciones, adelantada, aplazada
        case versionContrato = "version_contrato"
        case proximaComprobacion = "proxima_comprobacion"
    }
}

/// Documento saneado. `diagnostico_exportable` omite el campo cuando no hay
/// dato (no lo envía como `null`), así que las claves opcionales son opcionales
/// de verdad.
public struct DocumentoSaludExportable: Decodable, Sendable, Equatable {
    public struct Resumen: Decodable, Sendable, Equatable {
        public let estado: String
        public let puntuacion: Int?
        public let cobertura: Double?
        public let capturado: String?
        public let proximaComprobacion: String?

        public enum CodingKeys: String, CodingKey {
            case estado, puntuacion, cobertura, capturado
            case proximaComprobacion = "proxima_comprobacion"
        }
    }

    public struct Omision: Decodable, Sendable, Equatable {
        public let campo: String
        public let razon: String
    }

    public let versionContrato: VersionContrato
    public let tipo: String
    public let error: ErrorContrato
    public let generado: String
    public let resumen: Resumen
    public let comprobaciones: [ComprobacionSalud]
    public let truncado: Bool
    public let omitidos: [Omision]

    public enum CodingKeys: String, CodingKey {
        case tipo, error, generado, resumen, comprobaciones, truncado, omitidos
        case versionContrato = "version_contrato"
    }

    /// Un documento utilizable es el que declara su tipo de contrato y no trae error.
    public var esExportacionValida: Bool { tipo == "diagnostico_salud" && error == .ninguno }
}

/// Bytes exactos del documento saneado, tal como los emitió el backend.
public struct ExportacionSalud: Sendable, Equatable {
    public let documento: DocumentoSaludExportable
    public let datos: Data

    public init(documento: DocumentoSaludExportable, datos: Data) {
        self.documento = documento
        self.datos = datos
    }
}

extension BackendCliente {
    /// Última instantánea de salud, sin sondear nada (`salud estado`).
    public func estadoSalud() async throws -> InstantaneaSalud {
        try await instantaneaSalud(.saludEstado, EntradaSalud())
    }

    /// «Comprobar ahora» (`salud comprobar`): el backend hace la revisión en ese momento.
    /// `forzar` no espera al intervalo entre revisiones, pero no salta la puerta de reposo:
    /// con trabajo en marcha llega `aplazada`.
    public func comprobarSalud(forzar: Bool = false) async throws -> InstantaneaSalud {
        try await instantaneaSalud(.saludComprobar, EntradaSalud(forzar: forzar))
    }

    /// Pide el diagnóstico exportable. El destino del guardado nunca viaja al
    /// backend: aquí solo se obtiene el contenido ya saneado.
    @concurrent
    public func exportarSalud() async throws -> ExportacionSalud {
        let datos = try await datosSalud(.saludExportar, EntradaSalud())
        let documento = try decodificarSalud(DocumentoSaludExportable.self, datos)
        if case let .fallo(codigo, mensaje) = documento.error {
            throw ErrorBackend.fallo(codigo: codigo, mensaje: mensaje)
        }
        guard documento.esExportacionValida else {
            throw ErrorBackend.datosNoValidos(TextosZona02e.t("core.backend-cliente-salud.diagnostico-recibido-no-es-centro-salud"))
        }
        return ExportacionSalud(documento: documento, datos: datos)
    }

    @concurrent
    private func instantaneaSalud(_ orden: OrdenBackend, _ entrada: EntradaSalud) async throws -> InstantaneaSalud {
        let instantanea = try decodificarSalud(InstantaneaSalud.self, try await datosSalud(orden, entrada))
        if case let .fallo(codigo, mensaje) = instantanea.error {
            throw ErrorBackend.fallo(codigo: codigo, mensaje: mensaje)
        }
        return instantanea
    }

    /// El CLI sale con 1 cuando el sobre trae `error`, igual que en el resto de
    /// órdenes (`BackendCliente+Gestion.swift`). Por eso se lee primero el sobre
    /// común que decodificó el runner y solo después el documento: un fallo del
    /// backend nunca se confunde con un documento corrupto.
    @concurrent
    private func datosSalud(_ orden: OrdenBackend, _ entrada: EntradaSalud) async throws -> Data {
        let respuesta = try await ejecutor.ejecutar(orden, jsonStdin: JSONEncoder().encode(entrada))
        guard respuesta.codigoSalida == 0 || respuesta.codigoSalida == 1 else {
            throw ErrorBackend.datosNoValidos("código de salida \(respuesta.codigoSalida)")
        }
        // El runner ya decodificó el sobre. El respaldo cubre a un ejecutor de
        // pruebas que entregue el mismo sobre sin rellenar `contrato`.
        var sobre = respuesta.contrato
        if sobre == nil {
            do {
                sobre = try JSONDecoder().decode(SobreContratoComun.self, from: respuesta.datos)
            } catch {
                sobre = nil
            }
        }
        if case let .fallo(codigo, mensaje)? = sobre?.error {
            throw ErrorBackend.fallo(codigo: codigo, mensaje: mensaje)
        }
        return respuesta.datos
    }

    private func decodificarSalud<T: Decodable>(_ tipo: T.Type, _ datos: Data) throws -> T {
        do { return try JSONDecoder().decode(tipo, from: datos) } catch {
            throw ErrorBackend.datosNoValidos(TextosZona02e.t("core.backend-cliente-salud.diagnostico-recibido-no-cumple-contrato"))
        }
    }
}

/// Entrada cerrada de las tres órdenes: sin rutas, sin destino y sin argumentos libres.
/// `forzar` solo existe en `comprobar`; `salud` rechaza cualquier otra clave.
struct EntradaSalud: Encodable, Sendable, Equatable {
    let versionContrato = 1
    var forzar: Bool?

    enum CodingKeys: String, CodingKey {
        case forzar
        case versionContrato = "version_contrato"
    }
}
