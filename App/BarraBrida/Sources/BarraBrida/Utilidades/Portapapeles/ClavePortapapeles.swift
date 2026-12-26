//
//  ClavePortapapeles.swift — la clave que cifra lo copiado, atada a este Mac
//
//  Sale de una clave privada del Secure Enclave, que nunca lo abandona: en el disco solo queda una referencia que no sirve en
//  otro Mac. No va en el Llavero porque la Brida que se publica no tiene equipo de Apple, y macOS preguntaría por ella después
//  de cada actualización. A cambio, un programa que se ejecute con tu cuenta y sepa hacerlo podría usarla (PRIVACY.md).
//

import CryptoKit
import Foundation
import Security

protocol ClavePortapapeles: Sendable {
    /// `nil` si no hay ninguna.
    func leer() throws -> SymmetricKey?
    /// Crea una nueva en lugar de la que hubiera.
    func crear() throws -> SymmetricKey
}

struct ClavePortapapelesEnclave: ClavePortapapeles {
    /// En la carpeta de la utilidad: al apagarla se va con todo lo demás.
    let url: URL

    private struct Guardada: Codable {
        /// La referencia del Secure Enclave, que solo entiende este Mac.
        let privada: Data
        let publica: Data
    }

    init(carpeta: URL) { url = carpeta.appendingPathComponent("clave") }

    func leer() throws -> SymmetricKey? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let guardada = try JSONDecoder().decode(Guardada.self, from: Data(contentsOf: url))
        return try derivar(SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: guardada.privada), guardada.publica)
    }

    func crear() throws -> SymmetricKey {
        // Desde que se inicia la sesión, también con la pantalla bloqueada: la barra se relanza sola para actualizarse.
        guard let acceso = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly, .privateKeyUsage, nil) else {
            throw CocoaError(.featureUnsupported)
        }
        let privada = try SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: acceso)
        let publica = P256.KeyAgreement.PrivateKey().publicKey.rawRepresentation
        let clave = try derivar(privada, publica)
        try CajaPortapapeles.prepararCarpeta(url.deletingLastPathComponent())
        try JSONEncoder().encode(Guardada(privada: privada.dataRepresentation, publica: publica)).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        return clave
    }

    private func derivar(_ privada: SecureEnclave.P256.KeyAgreement.PrivateKey, _ publica: Data) throws -> SymmetricKey {
        try privada.sharedSecretFromKeyAgreement(with: P256.KeyAgreement.PublicKey(rawRepresentation: publica))
            .hkdfDerivedSymmetricKey(using: SHA256.self, salt: Data(), sharedInfo: Data("brida.portapapeles.v1".utf8), outputByteCount: 32)
    }
}
