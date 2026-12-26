//
//  DiarioActualizacion.swift — lo que queda escrito mientras una versión de Brida sustituye a otra
//
//  Lo escribe `PromotorVersionBrida` antes de intercambiar las dos copias y lo cierra la nueva cuando
//  funciona. También lo lee la barra de menús. Una versión lee el que escribió otra: la ruta, los
//  nombres y su significado no cambian (CONTRATOS.md).
//

import CryptoKit
import Darwin
import Foundation

public struct DiarioActualizacion: Codable, Sendable, Equatable {
    public let destino: String
    /// Nombre oculto, junto a la app, de la copia que no está instalada.
    public let temporal: String
    /// Los paquetes se reconocen por su inodo, que no cambia al moverlos dentro del volumen.
    public let inodoAnterior: UInt64
    public let inodoNueva: UInt64
    /// Huella de la copia verificada.
    public let huellaNueva: String
    public let versionAnterior: String
    public let versionNueva: String
    /// Veces que se ha intentado abrir la nueva, y quién fue el último en intentarlo.
    public var aperturas = 0
    public var sesion: String?
    public var pid: Int32?

    public init(destino: String, temporal: String, inodoAnterior: UInt64, inodoNueva: UInt64, huellaNueva: String,
                versionAnterior: String, versionNueva: String) {
        self.destino = destino
        self.temporal = temporal
        self.inodoAnterior = inodoAnterior
        self.inodoNueva = inodoNueva
        self.huellaNueva = huellaNueva
        self.versionAnterior = versionAnterior
        self.versionNueva = versionNueva
    }

    /// Carpeta de las actualizaciones. Siempre en el disco del Mac: una versión que no se abre tiene que poder deshacerse
    /// con el disco de los datos desconectado.
    public static var raizDelMac: URL {
        URL.applicationSupportDirectory.appendingPathComponent("\(AlmacenBrida.nombrePorOmision)/actualizaciones", isDirectory: true)
    }

    /// Cada copia instalada tiene su diario: abrir una no puede dar por cerrada la actualización de otra.
    public static func ruta(de destino: URL, en raiz: URL) -> URL {
        let huella = SHA256.hash(data: Data(clave(destino).utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        return raiz.appendingPathComponent("promocion-\(huella).json")
    }

    /// La app y la barra pueden llegar a la misma copia por rutas distintas si hay un enlace por medio.
    public static func clave(_ destino: URL) -> String { destino.resolvingSymlinksInPath().path }

    public static func leer(_ ruta: URL) throws -> DiarioActualizacion {
        try JSONDecoder().decode(DiarioActualizacion.self, from: Data(contentsOf: ruta))
    }

    /// Dónde está la versión anterior si la nueva está instalada y nadie la ha dado por buena; si no, `nil`.
    public func anteriorPorEstrenar(_ destino: URL) -> URL? {
        let anterior = destino.deletingLastPathComponent().appendingPathComponent(temporal)
        guard self.destino == Self.clave(destino), !temporal.contains("/"), Self.inodo(destino) == inodoNueva,
              Self.inodo(anterior) == inodoAnterior else { return nil }
        return anterior
    }

    /// Inodo de un paquete de aplicación; `nil` si falta o si la ruta es un enlace.
    public static func inodo(_ url: URL) -> UInt64? {
        var datos = stat()
        guard lstat(url.path, &datos) == 0, datos.st_mode & S_IFMT == S_IFDIR else { return nil }
        return datos.st_ino
    }
}
