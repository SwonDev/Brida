//
//  PermisosBrida.swift — endurecimiento de permisos con fallo registrado
//
//  Todo sitio que restringe los permisos de un archivo o directorio pasa por
//  aquí: el endurecimiento nunca se da por hecho. Si `setAttributes` falla, el
//  error se registra en el registro del sistema en vez de quedar tragado, y el
//  llamante sabe que no se aplicó. Los sitios que deben fallar cerrados (por
//  ejemplo, el directorio de la cola del Estudio) no usan este ayudante: lanzan
//  su propio error de dominio para no seguir con un estado menos privado.
//

import Foundation
import OSLog

public enum PermisosBrida {
    /// Registro propio para que un fallo de endurecimiento se pueda localizar sin
    /// buscar en todo el registro de la app.
    static let registro = Logger(subsystem: IdentidadBrida.aplicacion, category: "permisos")

    /// Restringe los permisos y registra el fallo si no se pudo aplicar.
    /// Devuelve `true` solo si los permisos quedaron aplicados.
    ///
    /// - Parameters:
    ///   - url: archivo o directorio a restringir.
    ///   - permisos: valor POSIX (por ejemplo `0o600`).
    ///   - motivo: qué protege el archivo; entra en el registro para poder actuar.
    @discardableResult
    public static func restringir(
        _ url: URL,
        a permisos: Int,
        motivo: String,
        gestor: FileManager = .default
    ) -> Bool {
        do {
            try gestor.setAttributes([.posixPermissions: NSNumber(value: permisos)],
                                     ofItemAtPath: url.path)
            return true
        } catch {
            registro.error("No se restringieron los permisos de \(url.lastPathComponent, privacy: .public) a \(String(permisos, radix: 8), privacy: .public) (\(motivo, privacy: .public)): \(error.localizedDescription, privacy: .public)")
            return false
        }
    }
}
