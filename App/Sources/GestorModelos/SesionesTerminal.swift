//
//  SesionesTerminal.swift — los programas del terminal que siguen en marcha con esta Brida, se vean o no
//

import Foundation
import GestorModelosCore
import MotorTerminal
import os

enum SesionesTerminal {
    nonisolated static let carpeta = SesionTerminal.carpeta(soporte: .applicationSupportDirectory,
                                                            app: Bundle.main.bundleIdentifier ?? "Brida")

    /// Ninguna, si esta Brida no lleva el terminal.
    static func vivas() async throws -> [SesionTerminal.Viva] {
        guard let piezas = PiezasTerminal.deEstaApp else { return [] }
        return try await SesionTerminal.vivas(en: carpeta, con: piezas.ayudante)
    }

    /// Alguna trabaja o espera una respuesta sin que ninguna pantalla la enseñe. Lo que se enseña lo dice `VistaTerminal`. Si no se puede
    /// saber, no: actualizar Brida no corta ninguna sesión, y un ayudante roto se arregla justo así.
    static func algunaAMedias() async -> Bool { await lasQueHaya().contains { $0.estado?.aMedias == true } }

    /// Acaba con todas, para que tirar Brida a la papelera no deje programas detrás.
    static func acabar() async {
        guard let piezas = PiezasTerminal.deEstaApp else { return }
        for viva in await lasQueHaya() {
            do { try await viva.sesion.terminar(con: piezas.ayudante) } catch { anotar(error) }
        }
    }

    private static func lasQueHaya() async -> [SesionTerminal.Viva] {
        do { return try await vivas() } catch {
            anotar(error)
            return []
        }
    }

    private static func anotar(_ error: any Error) {
        Logger(subsystem: IdentidadBrida.aplicacion, category: "terminal")
            .error("sesiones del terminal: \(String(describing: error), privacy: .public)")
    }
}
