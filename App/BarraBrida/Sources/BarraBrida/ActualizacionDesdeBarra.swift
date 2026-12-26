//
//  ActualizacionDesdeBarra.swift — la barra pone al día Brida mientras está cerrada
//
//  La barra no sabe actualizar nada: ejecuta el archivo de la app en su modo sin ventana, que decide si
//  toca, comprueba la versión nueva y la instala. Si después la nueva se cierra sin haber funcionado
//  nunca, lanza el relevo de la anterior, que sigue entera a su lado.
//

import Foundation
import GestorModelosCore
import os

public struct ActualizacionDesdeBarra: Sendable {
    private static let registro = Logger(subsystem: IdentidadBrida.ayudante, category: "actualizacion")

    let app: URL
    let raiz: URL

    public init(app: URL, raiz: URL = DiarioActualizacion.raizDelMac) {
        self.app = app
        self.raiz = raiz
    }

    /// Devuelve `true` si ha instalado una versión nueva.
    @concurrent
    public func ponerAlDia() async -> Bool {
        let proceso = Process(), salida = Pipe()
        proceso.executableURL = Self.ejecutable(app)
        proceso.arguments = ["--actualizar-sola"]
        proceso.qualityOfService = .utility
        proceso.standardInput = FileHandle.nullDevice
        proceso.standardOutput = salida
        proceso.standardError = FileHandle.nullDevice
        do {
            try proceso.run()
            let texto = String(decoding: try salida.fileHandleForReading.readToEnd() ?? Data(), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            proceso.waitUntilExit()
            Self.registro.info("Brida, con la app cerrada: \(texto, privacy: .public)")
            return proceso.terminationStatus == 0 && texto == "instalada"
        } catch {
            Self.registro.error("no se pudo mirar si hay una versión nueva: \(String(describing: error), privacy: .public)")
            return false
        }
    }

    /// Brida acaba de cerrarse. Si es una versión nueva que no ha llegado a darse por buena, devuelve la anterior.
    @discardableResult
    public func volverSiNoSeAbrio(_ pid: Int32) -> Process? {
        let ruta = DiarioActualizacion.ruta(de: app, en: raiz)
        guard FileManager.default.fileExists(atPath: ruta.path) else { return nil }
        do {
            let diario = try DiarioActualizacion.leer(ruta)
            // Sin aperturas no es la nueva quien se ha cerrado: es la anterior, que acaba de instalarla.
            guard diario.aperturas > 0, diario.pid == pid, let anterior = diario.anteriorPorEstrenar(app) else { return nil }
            let proceso = Process()
            proceso.executableURL = Self.ejecutable(anterior)
            proceso.arguments = ["--relevo-actualizacion", app.path, "volver", String(pid)]
            try proceso.run()
            return proceso
        } catch {
            Self.registro.error("no se pudo volver a la versión anterior: \(String(describing: error), privacy: .public)")
            return nil
        }
    }

    private static func ejecutable(_ app: URL) -> URL { app.appendingPathComponent("Contents/MacOS/Brida") }
}
