//
//  PreferenciasBarra.swift — el plegado de las secciones, recordado entre aperturas
//
//  La barra guarda en un archivo propio qué secciones abrió la persona; las demás
//  están plegadas. El archivo es estado de la propia barra, no del backend; una
//  copia de pruebas usa su HOME aislado.
//

import Foundation

public protocol AlmacenPreferenciasBarra: Sendable {
    /// Decisiones explícitas de secciones: `true` abierta, `false` plegada.
    func leerSecciones() -> [String: Bool]
    func guardarSecciones(_ secciones: [String: Bool])
}

/// Archivo JSON de la barra. La escritura es atómica: un archivo a la vez, sin
/// dejar una copia a medio escribir si el proceso muere.
public struct PreferenciasArchivoBarra: AlmacenPreferenciasBarra {
    public let url: URL

    public init(url: URL) {
        self.url = url
    }

    public func leerSecciones() -> [String: Bool] {
        guard let datos = try? Data(contentsOf: url),
              let raiz = (try? JSONSerialization.jsonObject(with: datos)) as? [String: Any] else { return [:] }
        var secciones: [String: Bool] = [:]
        for (clave, valor) in raiz {
            guard let abierto = valor as? Bool else { continue }
            secciones[clave] = abierto
        }
        return secciones
    }

    public func guardarSecciones(_ secciones: [String: Bool]) {
        let datos = (try? JSONSerialization.data(withJSONObject: secciones, options: [.prettyPrinted])) ?? Data()
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        do {
            try datos.write(to: url, options: .atomic)
        } catch {
            // Sin escritura no hay preferencia que recordar; la barra sigue en memoria.
        }
    }
}

/// Doble de las pruebas: no toca disco.
public final class PreferenciasEnMemoriaBarra: AlmacenPreferenciasBarra, @unchecked Sendable {
    private let cerrojo = NSLock()
    private var secciones: [String: Bool]

    public init(secciones: [String: Bool] = [:]) {
        self.secciones = secciones
    }

    public func leerSecciones() -> [String: Bool] {
        cerrojo.lock()
        defer { cerrojo.unlock() }
        return secciones
    }

    public func guardarSecciones(_ nuevas: [String: Bool]) {
        cerrojo.lock()
        defer { cerrojo.unlock() }
        secciones = nuevas
    }
}