//
//  RegistroActualizacionBrida.swift — lo que Brida recuerda de sus propias actualizaciones
//
//  Vive siempre en el disco del Mac, aunque los datos de la persona estén en otro: una versión que no
//  se abre tiene que poder deshacerse con ese disco desconectado. Aquí están también los diarios del
//  promotor. La versión siguiente lee lo que escribe esta, así que la ruta y los nombres no cambian
//  (CONTRATOS.md).
//

import Foundation
import GestorModelosCore

nonisolated struct RegistroActualizacionBrida: Sendable {
    enum Desenlace: String, Codable, Sendable { case instalada, revertida }

    struct Ultima: Codable, Sendable, Equatable {
        let version: String
        let desde: String
        let desenlace: Desenlace
        /// La persona ya ha cerrado la línea que lo cuenta.
        var vista = false
        /// Ya consta en Actividad.
        var anotada = false
    }

    private struct Contenido: Codable {
        var ultima: Ultima?
        var retiradas: [String] = []
        /// Permisos de macOS que tenía Brida la última vez que se abrió.
        var permisos: [String] = []
        /// Versión de la que se ha avisado que macOS pedirá otra vez los permisos, y desde cuándo.
        var avisada: String?
        var avisadaEl: Date?
    }

    let raiz: URL

    /// La carpeta de las actualizaciones: una copia de pruebas usa la de su almacén.
    static func raizDelMac(argumentos: [String] = CommandLine.arguments) -> URL {
        guard AlmacenBrida.valor(en: argumentos) != nil else { return DiarioActualizacion.raizDelMac }
        return AlmacenBrida.base(argumentos: argumentos).appendingPathComponent("actualizaciones", isDirectory: true)
    }

    private var archivo: URL { raiz.appendingPathComponent("registro.json") }

    private func leer() -> Contenido {
        guard let datos = FileManager.default.contents(atPath: archivo.path) else { return Contenido() }
        do { return try JSONDecoder().decode(Contenido.self, from: datos) } catch { return Contenido() }
    }

    private func cambiar(_ cambio: (inout Contenido) -> Void) throws {
        var contenido = leer()
        cambio(&contenido)
        try FileManager.default.createDirectory(at: raiz, withIntermediateDirectories: true)
        try JSONEncoder().encode(contenido).write(to: archivo, options: .atomic)
    }

    // MARK: Lo último que pasó

    var ultima: Ultima? { leer().ultima }

    func anotarInstalada(_ version: String, desde: String) throws {
        try cambiar { $0.ultima = Ultima(version: version, desde: desde, desenlace: .instalada) }
    }

    /// La versión no se ha podido abrir: ha vuelto la anterior y esa no se intenta más.
    func anotarRetirada(_ version: String, seSigueCon anterior: String) throws {
        try cambiar {
            $0.ultima = Ultima(version: version, desde: anterior, desenlace: .revertida)
            $0.retiradas = ($0.retiradas.filter { $0 != version } + [version]).suffix(20)
        }
    }

    func marcarVista() throws { try cambiar { $0.ultima?.vista = true } }
    func marcarAnotada() throws { try cambiar { $0.ultima?.anotada = true } }

    func retirada(_ version: VersionBridaComparable) -> Bool {
        leer().retiradas.contains { VersionBridaComparable($0) == version }
    }

    // MARK: Permisos

    var permisos: [String] { leer().permisos }

    func recordar(permisos: [String]) throws {
        guard permisos != leer().permisos else { return }
        try cambiar { $0.permisos = permisos }
    }

    /// Cuánto se espera desde que se avisa de que se perderán permisos hasta que se instala sola.
    static let plazoAviso: TimeInterval = 86_400

    func avisar(de version: String, ahora: Date = Date()) throws {
        guard leer().avisada != version else { return }
        try cambiar { ($0.avisada, $0.avisadaEl) = (version, ahora) }
    }

    /// La persona ha dicho que lo sabe: no hace falta esperar.
    func aceptarAviso(de version: String) throws {
        try cambiar { ($0.avisada, $0.avisadaEl) = (version, .distantPast) }
    }

    func avisoCumplido(de version: String, ahora: Date = Date()) -> Bool {
        let contenido = leer()
        guard contenido.avisada == version, let desde = contenido.avisadaEl else { return false }
        return ahora.timeIntervalSince(desde) >= Self.plazoAviso
    }
}
