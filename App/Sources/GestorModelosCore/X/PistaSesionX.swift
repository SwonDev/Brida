//
//  PistaSesionX.swift — si esta instalación ya tuvo una sesión de X
//
//  No es una credencial ni guarda cookies: solo un fichero vacío que distingue «nunca entró»
//  de «X invalidó una sesión que existía». Vive bajo el almacén de Brida, así que cada ranura
//  y cada prueba usan el suyo, y una reinstalación de la app no lo borra.
//

import Foundation

public struct PistaSesionX: Sendable {
    /// Fichero marcador. Su existencia significa «aquí ya hubo una sesión de X».
    public let archivo: URL

    public init(archivo: URL) {
        self.archivo = archivo
    }

    /// Pista de la instancia actual: `AlmacenBrida.base()/X/sesion-iniciada`.
    public static func porOmision(
        argumentos: [String] = CommandLine.arguments,
        entorno: [String: String] = ProcessInfo.processInfo.environment,
        identificadorBundle: String? = Bundle.main.bundleIdentifier
    ) -> PistaSesionX {
        PistaSesionX(
            archivo: AlmacenBrida.base(
                argumentos: argumentos,
                entorno: entorno,
                identificadorBundle: identificadorBundle
            )
            .appendingPathComponent("X", isDirectory: true)
            .appendingPathComponent("sesion-iniciada", isDirectory: false)
        )
    }

    public func estabaIniciada() -> Bool {
        FileManager.default.fileExists(atPath: archivo.path)
    }

    /// Idempotente. Un fallo de escritura no bloquea la sesión: solo evita un aviso engañoso
    /// en el próximo arranque, así que se ignora a propósito.
    public func marcarIniciada() {
        guard !estabaIniciada() else { return }
        do {
            try FileManager.default.createDirectory(
                at: archivo.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try Data("1".utf8).write(to: archivo, options: .atomic)
        } catch {
            return
        }
    }

    /// Al cerrar sesión desde Brida: la próxima página de acceso no es una caducidad.
    public func olvidar() {
        try? FileManager.default.removeItem(at: archivo)
    }
}
