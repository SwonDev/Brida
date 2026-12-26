//
//  ActualizacionCanalEstable.swift — configuración del canal estable
//
//  Origen GitHub Releases y claves de confianza fijadas en la build: al menos una y
//  como máximo dos, con `kid` único y no vacío, y clave Ed25519 válida. Sin
//  repositorio válido o sin claves, el canal queda desactivado.
//

import Foundation

/// Origen y confianza fijados en la build: GitHub Releases y las claves públicas
/// con su `kid` y su retirada. La clave privada vive en el Llavero, no aquí.
nonisolated struct ConfiguracionCanalEstable: Sendable {
    var repositorio: String = ""
    var claves: [ClaveConfianzaRelease] = []

    static let desactivada = ConfiguracionCanalEstable()

    var estaHabilitada: Bool {
        urlAppcast()?.scheme?.lowercased() == "https"
            && VerificadorManifiestoRelease.clavesValidas(claves)
    }

    /// Appcast de la última release de GitHub; vacío hasta que exista el repositorio.
    func urlAppcast() -> URL? {
        guard ConfiguracionActualizacionBrida.repositorioValido(repositorio) else { return nil }
        return URL(string: "https://github.com/\(repositorio)/releases/latest/download/"
            + ManifiestoRelease.nombreAppcast)
    }
}
