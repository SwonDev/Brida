//
//  GrabacionEnCurso.swift — que Brida sepa que la barra está grabando
//
//  Graba el proceso de la barra, y al actualizarse Brida lo cierra. La app mira esta marca antes de reiniciarse. Si la barra se
//  cae, la marca deja de valer sola: lleva qué proceso la puso y cuándo empezó ese proceso.
//

import Foundation
import GestorModelosCore

public struct GrabacionEnCurso: Sendable {
    private struct Marca: Codable, Equatable {
        let pid: pid_t
        let inicio: Date
    }

    private let archivo: URL

    public init(rutas: RutasBarra = RutasBarra()) { self.init(carpeta: rutas.utilidades.appendingPathComponent(IdUtilidadBarra.grabar.rawValue, isDirectory: true)) }
    init(carpeta: URL) { archivo = carpeta.appendingPathComponent("en-curso.json") }

    public var hay: Bool {
        guard let datos = try? Data(contentsOf: archivo), let marca = try? JSONDecoder().decode(Marca.self, from: datos),
              let inicio = DatosProceso.inicio(marca.pid) else { return false }
        return abs(inicio.timeIntervalSince(marca.inicio)) < 1
    }

    /// Si no se puede escribir se graba igual: solo se pierde que la actualización espere.
    func apuntar(pid: pid_t = getpid()) {
        guard let inicio = DatosProceso.inicio(pid), let datos = try? JSONEncoder().encode(Marca(pid: pid, inicio: inicio)) else { return }
        try? FileManager.default.createDirectory(at: archivo.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? datos.write(to: archivo, options: .atomic)
    }

    func quitar() { try? FileManager.default.removeItem(at: archivo) }
}
