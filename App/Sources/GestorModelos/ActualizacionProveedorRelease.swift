//
//  ActualizacionProveedorRelease.swift — manifiesto y confianza de releases
//
//  Tipos del appcast firmado: protocolos de fuente, claves de confianza con `kid` y
//  retirada, errores y manifiesto versionado. La verificación y los proveedores viven
//  en sus propios archivos por responsabilidad. No hay conversión a `ReleaseBrida` sin
//  verificar: las huellas solo salen del verificador.
//

import CryptoKit
import Foundation

// MARK: - Fuentes

/// Fuente de publicaciones del actualizador; el cliente de GitHub la implementa.
nonisolated protocol ProveedorRelease: Sendable {
    func ultimoRelease(_ configuracion: ConfiguracionActualizacionBrida) async throws -> ReleaseBrida
    func datos(_ url: URL) async throws -> Data
    func descargar(_ url: URL, a destino: URL) async throws
    /// `tamano`: lo que mide según la publicación. `enSegundoPlano`: nadie la ha pedido, así que no gasta una conexión con
    /// datos reducidos.
    func descargar(_ url: URL, a destino: URL, tamano: Int?, enSegundoPlano: Bool) async throws
}

extension ProveedorRelease {
    func descargar(_ url: URL, a destino: URL, tamano: Int?, enSegundoPlano: Bool) async throws {
        try await descargar(url, a: destino)
    }
}

/// Fuente de un appcast firmado: manifiesto y artefactos con topes de tamaño. El
/// artefacto solo se descarga desde un `ManifiestoVerificado`: sus huellas no se
/// pueden usar sin haber pasado por el verificador.
nonisolated protocol ProveedorManifiestoRelease: ProveedorRelease {
    func leerManifiesto() async throws -> Data
    func descargarArtefacto(_ nombre: String, a destino: URL,
                            en verificado: ManifiestoVerificado) async throws
}

// MARK: - Confianza

/// Clave pública fijada en la build. `retirada` marca el fin de la ventana de rotación.
nonisolated struct ClaveConfianzaRelease: Sendable, Equatable {
    let kid: String
    let publica: String
    var retirada: Date?
}

// MARK: - Errores

nonisolated enum ErrorManifiestoRelease: Error, Equatable, LocalizedError {
    case sinClaveFijada, manifiestoIlegible, caducado, versionNoNueva
    case manifiestoIncompatible(String), firmaAusente, firmaInvalida
    case kidDesconocido, claveRetirada
    case artefactoNoPermitido, tamanoNoCoincide, huellaNoCoincide

    var errorDescription: String? {
        switch self {
        case .sinClaveFijada: return TextosZona02a.t("zona02a.actualizacionproveedorreleaseswi.001")
        case .manifiestoIlegible: return TextosZona02a.t("zona02a.actualizacionproveedorreleaseswi.002")
        case .manifiestoIncompatible(let motivo): return TextosZona02a.t("zona02a.actualizacionproveedorreleaseswi.012", String(describing: (motivo)))
        case .caducado: return TextosZona02a.t("zona02a.actualizacionproveedorreleaseswi.003")
        case .versionNoNueva: return TextosZona02a.t("zona02a.actualizacionproveedorreleaseswi.004")
        case .firmaAusente: return TextosZona02a.t("zona02a.actualizacionproveedorreleaseswi.005")
        case .firmaInvalida: return TextosZona02a.t("zona02a.actualizacionproveedorreleaseswi.006")
        case .kidDesconocido: return TextosZona02a.t("zona02a.actualizacionproveedorreleaseswi.007")
        case .claveRetirada: return TextosZona02a.t("zona02a.actualizacionproveedorreleaseswi.008")
        case .artefactoNoPermitido: return TextosZona02a.t("zona02a.actualizacionproveedorreleaseswi.009")
        case .tamanoNoCoincide: return TextosZona02a.t("zona02a.actualizacionproveedorreleaseswi.010")
        case .huellaNoCoincide: return TextosZona02a.t("zona02a.actualizacionproveedorreleaseswi.011")
        }
    }
}

// MARK: - Manifiesto versionado

nonisolated struct ArtefactoManifiestoRelease: Codable, Sendable, Equatable {
    let nombre: String
    let tamano: Int
    let sha256: String
    let tipo: String
}

/// Manifiesto firmado de una publicación. La firma cubre su forma canónica JCS con un
/// prefijo de dominio.
nonisolated struct ManifiestoRelease: Codable, Sendable, Equatable {
    static let esquemaActual = 1
    static let nombreAppcast = "appcast.json"
    static let tope = 64 * 1024
    static let prefijoFirma = "brida-release-manifest-v1\n"

    let esquema: Int
    let canal: String
    let appID: String
    let version: String
    let build: Int
    let macOSMinimo: String
    let arquitectura: String
    let publicado: String
    let caduca: String
    let backendCompatible: String
    let mcpCompatible: String
    let esquemaEstado: Int
    let kid: String
    let artefactos: [ArtefactoManifiestoRelease]
    var firma: String

    static let clavesPermitidas: Set<String> = [
        "esquema", "canal", "appID", "version", "build", "macOSMinimo", "arquitectura",
        "publicado", "caduca", "backendCompatible", "mcpCompatible", "esquemaEstado",
        "kid", "artefactos", "firma",
    ]
    static let clavesArtefacto: Set<String> = ["nombre", "tamano", "sha256", "tipo"]

    /// Cuerpo firmable: objeto sin `firma`, JCS y prefijo de dominio.
    static func cuerpoCanonico(_ objeto: [String: Any]) throws -> Data {
        var cuerpo = objeto
        cuerpo.removeValue(forKey: "firma")
        return Data(prefijoFirma.utf8) + (try CanonicalizacionJCS.canonico(cuerpo))
    }

    /// Para el publicador: la misma serialización que verifica la app.
    func datosCanonicos() throws -> Data {
        let json = try JSONEncoder().encode(self)
        return try Self.cuerpoCanonico(try CanonicalizacionJCS.objeto(json))
    }
}
