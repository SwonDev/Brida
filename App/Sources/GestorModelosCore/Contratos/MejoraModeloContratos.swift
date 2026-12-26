//
//  MejoraModeloContratos.swift — activar o quitar la visión o el borrador especulativo de un modelo
//
//  Sin confirmación prepara: dice qué archivo es, cuánto hay que bajar y su huella. Con ella devuelve el trabajo
//  que lo hace, que se sigue con `trabajo estado`.
//

import Foundation

public struct RespuestaMejoraModelo: Codable, Sendable, Equatable {
    public let versionContrato: VersionContrato
    public let estado: String
    public let error: ErrorContrato
    public let modeloId, clase, archivo, repo, jobId: String?
    public let activar: Bool?
    /// Cero cuando la pieza ya está en este Mac, que es también cuando no hay `repo`. Nulo si no se sabe cuánto ocupa.
    public let bytesADescargar: Int64?
    public let efectos: [String]?
    public let confirmacion: DatosConfirmacionHuella?

    enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato"
        case estado, error, clase, archivo, repo, activar, efectos, confirmacion
        case modeloId = "modelo_id", jobId = "job_id", bytesADescargar = "bytes_a_descargar"
    }
}

public struct EntradaMejoraModelo: Encodable, Sendable, Equatable {
    public let versionContrato = 1
    public let modeloId, clase: String
    public let activar: Bool
    public let confirmacion: DatosConfirmacionHuella?

    public init(modeloId: String, clase: String, activar: Bool, huella: String? = nil, firma: DatosFirmaBrida? = nil) {
        self.modeloId = modeloId
        self.clase = clase
        self.activar = activar
        confirmacion = huella.map { DatosConfirmacionHuella(huella: $0, confirmado: true, firma: firma) }
    }

    enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato", modeloId = "modelo_id"
        case clase, activar, confirmacion
    }
}
