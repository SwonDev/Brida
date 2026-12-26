//
//  DecisionEd25519.swift — firma Ed25519 de las decisiones de confirmación del Asistente.
//
//  El servidor MCP solo verifica (brida_mcp/firma.py) con la clave pública que la app fija. La
//  privada vive en el Llavero, en un servicio propio (no es la clave), y se crea al primer uso.
//  Secure Enclave no sirve aquí: solo firma P-256, y el servidor verifica Ed25519.
//

import CryptoKit
import Foundation
import SeguridadLlaveroBrida

nonisolated enum DecisionEd25519 {
    /// Ranura del almacén de firma de decisiones.
    static let slot = "decision-ed25519-v1"

    enum Decision: String, Sendable {
        case aprobada
        case cancelada
    }

    /// Mensaje exacto que verifica el servidor:
    /// `brida-decision/v2|<id>|<herramienta>|<huella de argumentos>|<expira_ms>|<decisión>`.
    ///
    /// La herramienta, la huella y la caducidad son los que el servidor puso en la solicitud que el
    /// usuario vio en la tarjeta; el servidor los contrasta con la invocación real al consumirla. Sin
    /// ellos, reescribir `pendientes/<id>.json` convertiría una aprobación benigna en otra acción o
    /// alargaría su vida. La caducidad va en milisegundos enteros: Python produce el mismo texto.
    static func mensaje(confirmacion: String, herramienta: String, huella: String,
                        expiraMs: Int64, decision: Decision) -> Data {
        Data("brida-decision/v2|\(confirmacion)|\(herramienta)|\(huella)|\(expiraMs)|\(decision.rawValue)".utf8)
    }
}

nonisolated final class FirmanteDecisionEd25519: @unchecked Sendable {
    private let almacen: any AlmacenClaveFirmaBrida
    private let cerrojo = NSLock()

    init(almacen: any AlmacenClaveFirmaBrida) {
        self.almacen = almacen
    }

    /// Clave privada guardada; si la ranura está vacía, crea una y la guarda antes de devolverla.
    func clavePrivada() throws -> Curve25519.Signing.PrivateKey {
        cerrojo.lock()
        defer { cerrojo.unlock() }
        if let guardada = try almacen.leer(slot: DecisionEd25519.slot) {
            return try Curve25519.Signing.PrivateKey(rawRepresentation: guardada)
        }
        let nueva = Curve25519.Signing.PrivateKey()
        try almacen.guardar(nueva.rawRepresentation, slot: DecisionEd25519.slot)
        return nueva
    }

    /// Clave pública de 32 bytes: es lo que se fija en el servidor, nunca la privada.
    func clavePublica() throws -> Data {
        try clavePrivada().publicKey.rawRepresentation
    }

    /// Firma de 64 bytes del mensaje de la decisión, ligado a la herramienta, sus argumentos y su caducidad.
    func firmar(confirmacion: String, herramienta: String, huella: String,
                expiraMs: Int64, decision: DecisionEd25519.Decision) throws -> Data {
        try clavePrivada().signature(for: DecisionEd25519.mensaje(
            confirmacion: confirmacion, herramienta: herramienta, huella: huella, expiraMs: expiraMs,
            decision: decision))
    }

    /// Forma que espera `python3 -m brida_mcp confirmar` por stdin: hexadecimal minúscula.
    static func hex(_ firma: Data) -> String {
        firma.map { String(format: "%02x", $0) }.joined()
    }
}

/// Almacén Llavero de la clave de decisiones. Mismo mecanismo que `FirmaBrida.swift`: llavero clásico
/// con una ACL `SecAccess` que confía solo en el ejecutable actual (`brida_crear_acceso_local` del
/// shim `SeguridadLlaveroBrida`), sin sincronizar, y solo en la Brida instalada con identidad
/// estable. Es un servicio distinto al de las confirmaciones: no comparte ni pisa su clave.
/// `kSecAttrAccessible` no se usa: el llavero clásico lo ignora.
nonisolated struct LlaveroDecisionEd25519: AlmacenClaveFirmaBrida {
    static let servicio = "ai.gestor-modelos-app.brida.decision-ed25519.v1"

    /// El llavero, o los archivos de claves si Brida se compiló sin certificado.
    static func predeterminado() -> any AlmacenClaveFirmaBrida {
        SeleccionAlmacenFirmaBrida.modoActual() == .local
            ? AlmacenClaveFirmaBridaArchivo.local() : LlaveroDecisionEd25519()
    }

    private func exigirInstalada() throws {
        guard SeleccionAlmacenFirmaBrida.modoActual() == .instalado else {
            throw ErrorFirmaBrida.errorSistema(TextosZona02a.t("zona02a.asistentedecisioned25519swift.001"))
        }
    }

    private func acceso() throws -> SecAccess {
        var estadoAcceso: OSStatus = errSecSuccess
        guard let acceso = brida_crear_acceso_local(TextosZona02a.t("zona02a.asistentedecisioned25519swift.002") as CFString, &estadoAcceso),
              estadoAcceso == errSecSuccess else {
            throw ErrorFirmaBrida.errorSistema(TextosZona02a.t("zona02a.asistentedecisioned25519swift.003", String(describing: (estadoAcceso))))
        }
        return acceso
    }

    func leer(slot: String) throws -> Data? {
        try exigirInstalada()
        var consulta = base(slot)
        consulta[kSecReturnData as String] = true
        consulta[kSecMatchLimit as String] = kSecMatchLimitOne
        var salida: AnyObject?
        let estado = SecItemCopyMatching(consulta as CFDictionary, &salida)
        if estado == errSecItemNotFound { return nil }
        guard estado == errSecSuccess, let datos = salida as? Data else {
            throw ErrorFirmaBrida.errorSistema(TextosZona02a.t("zona02a.asistentedecisioned25519swift.004", String(describing: (estado))))
        }
        return datos
    }

    func leerConAutorizacion(slot: String) async throws -> Data? {
        try leer(slot: slot)
    }

    func guardar(_ datos: Data, slot: String) throws {
        try exigirInstalada()
        let actualizados: [String: Any] = [kSecValueData as String: datos]
        let estado = SecItemUpdate(base(slot) as CFDictionary, actualizados as CFDictionary)
        if estado == errSecItemNotFound {
            var alta = base(slot)
            alta[kSecValueData as String] = datos
            alta[kSecAttrSynchronizable as String] = false
            alta[kSecAttrAccess as String] = try acceso()
            let altaEstado = SecItemAdd(alta as CFDictionary, nil)
            guard altaEstado == errSecSuccess else {
                throw ErrorFirmaBrida.errorSistema(TextosZona02a.t("zona02a.asistentedecisioned25519swift.005", String(describing: (altaEstado))))
            }
            return
        }
        guard estado == errSecSuccess else {
            throw ErrorFirmaBrida.errorSistema(TextosZona02a.t("zona02a.asistentedecisioned25519swift.006", String(describing: (estado))))
        }
    }

    func borrar(slot: String) throws {
        try exigirInstalada()
        let estado = SecItemDelete(base(slot) as CFDictionary)
        guard estado == errSecSuccess || estado == errSecItemNotFound else {
            throw ErrorFirmaBrida.errorSistema(TextosZona02a.t("zona02a.asistentedecisioned25519swift.007", String(describing: (estado))))
        }
    }

    private func base(_ slot: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: Self.servicio,
         kSecAttrAccount as String: slot]
    }
}
