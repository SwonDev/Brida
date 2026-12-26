//
//  GeneracionEfimera.swift — solicitudes firmadas para conservar o eliminar
//  una salida temporal de generación.
//

import Foundation

public struct EntradaConfirmarGeneracionEfimera: Encodable, Sendable, Equatable {
    public let versionContrato = 1
    public let jobId: String
    public let confirmacion: Confirmacion

    public struct Confirmacion: Encodable, Sendable, Equatable {
        public let confirmado = true
        public let huella: String
        public let firma: DatosFirmaBrida

        public init(huella: String, firma: DatosFirmaBrida) {
            self.huella = huella
            self.firma = firma
        }

        private enum CodingKeys: String, CodingKey { case confirmado, huella, firma }
    }

    public init(jobId: String, huella: String, firma: DatosFirmaBrida) {
        self.jobId = jobId
        self.confirmacion = Confirmacion(huella: huella, firma: firma)
    }

    private enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato"
        case jobId = "job_id"
        case confirmacion
    }
}
