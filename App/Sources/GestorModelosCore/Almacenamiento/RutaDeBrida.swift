//
//  RutaDeBrida.swift — las carpetas de Brida que la app recuerda mientras está abierta
//
//  Lo que se abre al arrancar (el chat, el Estudio, los favoritos…) fija su carpeta una vez. Si después se confirma un
//  cambio de disco, esa carpeta ya es otra. Preguntar dónde están los datos en cada escritura no vale: lo que se abrió
//  sin su disco está vacío en memoria y, al volver el disco, pisaría lo guardado. Por eso una ruta solo cambia cuando
//  se confirma que su carpeta se ha copiado entera a otro sitio.
//

import Foundation
import os

/// Los cambios de disco confirmados con la app abierta, en orden.
enum MudanzasConfirmadas {
    private static let hechas = OSAllocatedUnfairLock<[Mudanzas]>(initialState: [])

    static var cuantas: Int { hechas.withLock { $0.count } }

    static func registrar(_ mudanzas: [Mudanza]) {
        guard !mudanzas.isEmpty else { return }
        let rutas = Mudanzas(mudanzas)
        hechas.withLock { $0.append(rutas) }
    }

    /// Dónde está ahora lo que estaba en `url` cuando se habían confirmado `previas` mudanzas.
    static func ahora(_ url: URL, tras previas: Int = 0) -> URL {
        let posteriores = hechas.withLock { Array($0.dropFirst(previas)) }
        return posteriores.reduce(url) { actual, mudanzas in
            mudanzas.nueva(actual.path).map { URL(fileURLWithPath: $0, isDirectory: url.hasDirectoryPath) } ?? actual
        }
    }
}

/// Una ruta fijada al abrir la app que sigue a su carpeta si se muda.
@propertyWrapper
public struct RutaDeBrida: Sendable {
    private let alAbrir: URL
    private let previas: Int

    public init(_ url: URL) {
        alAbrir = url
        previas = MudanzasConfirmadas.cuantas
    }

    public var wrappedValue: URL { MudanzasConfirmadas.ahora(alAbrir, tras: previas) }

    public var seHaMudado: Bool { wrappedValue != alAbrir }

    /// Lo mismo para una ruta suelta que se leyó con la app abierta.
    public static func ahora(_ url: URL) -> URL { MudanzasConfirmadas.ahora(url) }
}
