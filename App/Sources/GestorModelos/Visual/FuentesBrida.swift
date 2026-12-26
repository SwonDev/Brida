//
//  FuentesBrida.swift — recursos del paquete sin `Bundle.module`
//
//  En un executable target, `Bundle.module` hace fatalError si el bundle de
//  recursos no está donde SwiftPM lo espera. Aquí se prueban las rutas reales
//  (app empaquetada, `swift run` y tests) y se devuelve nil si no hay nada.
//  Las letras se registran solo para este proceso.
//

import AppKit
import Foundation

enum RecursosBrida {
    private final class Marcador {}
    nonisolated static let nombreBundle = "GestorModelos_GestorModelos.bundle"

    /// Carpetas candidatas, de la más específica a la más genérica.
    nonisolated static var carpetas: [URL] {
        var candidatas: [URL] = []
        if let recursos = Bundle.main.resourceURL {
            candidatas.append(recursos.appendingPathComponent("Fuentes", isDirectory: true))
            candidatas.append(recursos)
            candidatas.append(recursos.appendingPathComponent("\(nombreBundle)/Contents/Resources"))
            candidatas.append(recursos.appendingPathComponent(nombreBundle))
        }
        let vecinos = [
            Bundle.main.bundleURL.deletingLastPathComponent(),
            Bundle.main.executableURL?.deletingLastPathComponent(),
            Bundle(for: Marcador.self).bundleURL.deletingLastPathComponent(),
        ].compactMap { $0 }
        for carpeta in vecinos {
            candidatas.append(carpeta.appendingPathComponent("\(nombreBundle)/Contents/Resources"))
            candidatas.append(carpeta.appendingPathComponent(nombreBundle))
        }
        return candidatas
    }

    nonisolated static func url(_ nombre: String) -> URL? {
        carpetas.lazy
            .map { $0.appendingPathComponent(nombre) }
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }
}

enum FuentesBrida {
    /// Registra las letras de la marca. Las de cada estilo las registra `Estilo.letras` al usarlas.
    /// Idempotente: una letra ya registrada en este proceso no es un fallo.
    @discardableResult
    static func registrar() -> Bool {
        Estilo.Familia.allCases.map { Estilo.letras.registrar($0.rawValue) }.allSatisfy { $0 }
    }
}
