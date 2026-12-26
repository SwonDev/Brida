//
//  InstanciaUnicaBarra.swift — una sola barra de menús: la que arranca cierra a la anterior
//
//  El login item, el arranque desde Brida y una actualización pueden dejar dos copias a la vez. Manda la más
//  nueva, que es la del código instalado ahora. El orden sale de la hora a la que el kernel arrancó cada proceso
//  y no de `NSRunningApplication.launchDate`, que es nil para lo que lanza launchd. Es un orden total (en empate,
//  el PID), así que dos copias que arrancan a la vez deciden lo mismo y siempre queda exactamente una.
//

import Foundation
import GestorModelosCore

public struct InstanciaAyudante: Equatable, Sendable {
    public let pid: pid_t
    /// Cuándo arrancó. `nil` si el proceso ya no existe.
    public let inicio: Date?
    /// Dónde está el ayudante.
    public let ruta: URL?

    public init(pid: pid_t, inicio: Date?, ruta: URL?) {
        self.pid = pid
        self.inicio = inicio
        self.ruta = ruta
    }
}

public enum RelevoBarra: Equatable, Sendable {
    /// Sigue y cierra a las anteriores.
    case seguir(cerrando: [pid_t])
    /// Hay otra que manda.
    case salir
}

/// Qué hace `propia` al arrancar. `instancias` puede incluirla (se reconoce por el PID).
/// Una copia que no está instalada (una carpeta temporal, un respaldo) nunca cierra a la instalada: sale ella.
public func relevo(propia: InstanciaAyudante, instancias: [InstanciaAyudante],
                   carpetasApps: [URL] = carpetasDeAplicaciones) -> RelevoBarra {
    let vivas = instancias.filter { $0.pid != propia.pid && $0.inicio != nil }
    func manda(_ x: InstanciaAyudante, sobre y: InstanciaAyudante) -> Bool {
        let instaladas = (estaInstalada(x, en: carpetasApps), estaInstalada(y, en: carpetasApps))
        if instaladas.0 != instaladas.1 { return instaladas.0 }
        let (inicioX, inicioY) = (x.inicio ?? .distantPast, y.inicio ?? .distantPast)
        return inicioX != inicioY ? inicioX > inicioY : x.pid > y.pid
    }
    if vivas.contains(where: { manda($0, sobre: propia) }) { return .salir }
    return .seguir(cerrando: vivas.map(\.pid))
}

public let carpetasDeAplicaciones = [
    URL(fileURLWithPath: "/Applications", isDirectory: true),
    FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true),
]

/// Su Brida es una app de esas carpetas. Un respaldo de la instalación (`Brida.app.respaldo-<fecha>`) no lo es.
private func estaInstalada(_ instancia: InstanciaAyudante, en carpetas: [URL]) -> Bool {
    guard let ruta = instancia.ruta?.resolvingSymlinksInPath(),
          let app = PoliticaAyudanteBarra.appContenedora(deAyudante: ruta) else { return false }
    let carpeta = app.deletingLastPathComponent().standardizedFileURL.path
    return carpetas.contains { $0.resolvingSymlinksInPath().standardizedFileURL.path == carpeta }
}
