//
//  Cuarentena.swift — la marca que macOS pone a lo que llega de Internet
//
//  Desde macOS 27, launchd no carga un archivo que la lleve.
//

import Darwin
import Foundation

public enum Cuarentena {
    private static let atributo = "com.apple.quarantine"

    public static func tiene(_ archivo: URL) -> Bool {
        getxattr(archivo.path, atributo, nil, 0, 0, XATTR_NOFOLLOW) >= 0
    }

    public static func quitar(_ archivo: URL) throws {
        guard removexattr(archivo.path, atributo, XATTR_NOFOLLOW) != 0, errno != ENOATTR else { return }
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
}
