//
//  LogsServidor.swift — contrato de `logs <servidor> --lineas N --json`
//
//  El backend ya entrega las líneas redactadas. La app no vuelve a interpretar
//  secretos: solo muestra y copia lo que llegó, con su procedencia y su tope.
//

import Foundation

/// Línea acumulada en la cola. El id es estable mientras la línea siga en ella:
/// la vista no depende del índice del array, que cambia al llegar líneas nuevas.
public struct LineaRegistro: Identifiable, Hashable, Sendable {
    public let id: String
    public let texto: String

    public init(id: String, texto: String) {
        self.id = id
        self.texto = texto
    }
}

public struct RespuestaLogsServidor: Codable, Sendable, Equatable {
    public let versionContrato: Int
    public let estado: String
    public let servidor: String
    public let ruta: String
    public let origen: String
    public let lineas: [String]
    @Requerido public var lineasSolicitadas: Int?
    @Requerido public var lineasDevueltas: Int?
    @Requerido public var bytesLeidos: Int?
    @Requerido public var limiteBytes: Int?
    @Requerido public var truncado: Bool?
    @Requerido public var porTamano: Bool?
    @Requerido public var lineasOmitidas: Int?
    @Requerido public var redaccion: RespuestaRedaccion?
    public let error: ErrorContrato?

    public enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato"
        case estado, servidor, ruta, origen, lineas, error
        case lineasSolicitadas = "lineas_solicitadas"
        case lineasDevueltas = "lineas_devueltas"
        case bytesLeidos = "bytes_leidos"
        case limiteBytes = "limite_bytes"
        case truncado, redaccion
        case porTamano = "por_tamano"
        case lineasOmitidas = "lineas_omitidas"
    }

    public var estaVacia: Bool { estado == "vacio" || lineas.isEmpty }

    /// Texto íntegro listo para copiar, sin la ruta interna del equipo.
    public var textoCopiable: String { lineas.joined(separator: "\n") }

    /// Distingue el tope de tamaño del recorte por número de líneas pedidas.
    public var avisoLectura: String? {
        if porTamano == true { return TextosZona02e.t("core.g5-logs-servidor.lectura-acotada-tamano-maximo-respuesta") }
        if let omitidas = lineasOmitidas, omitidas > 0 {
            return TextosZona02e.t("core.g5-logs-servidor.hay-fuera-esta-lectura", FormatoNumeros.plural(omitidas, TextosZona02e.t("core.g5-logs-servidor.linea-anterior"), TextosZona02e.t("core.g5-logs-servidor.lineas-anteriores")))
        }
        return nil
    }
}

public struct RespuestaRedaccion: Codable, Sendable, Equatable {
    @Requerido public var aplicada: Bool?
    @Requerido public var marca: String?

    public enum CodingKeys: String, CodingKey {
        case aplicada, marca
    }
}
