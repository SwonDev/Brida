//
//  ControlPuertos.swift — abrir un puerto en el navegador y pedir a un programa que se cierre
//
//  A una app se le pide que se cierre, y ella pregunta si hay algo sin guardar; al resto se le manda `SIGTERM`. Nunca a la
//  fuerza. Justo antes se comprueba que el PID sigue siendo el programa que se vio: macOS reutiliza los números.
//

import AppKit
import Darwin
import Foundation

enum ResultadoCierre: Equatable, Sendable {
    case pedido
    case yaNoEstaba
    case cambioDeProceso
    case sinPermiso
    /// La app ha dicho que no.
    case rechazado
    case fallo(String)
}

@MainActor
protocol ControlPuertos: AnyObject {
    func abrir(_ escucha: EscuchaPuerto) -> Bool
    /// Una app puede preguntar antes de cerrarse; un programa suelto, no.
    func esApp(_ pid: Int32) -> Bool
    func cerrar(_ escucha: EscuchaPuerto) -> ResultadoCierre
}

@MainActor
final class ControlPuertosSistema: ControlPuertos {
    private let fuente: any FuentePuertos
    private let abrirURL: @MainActor (URL) -> Bool
    /// `nil` si no es una app; si lo es, si ha aceptado cerrarse.
    private let terminarApp: @MainActor (Int32) -> Bool?
    private let senal: @MainActor (Int32, Int32) -> Int32

    init(fuente: any FuentePuertos = EscaneoPuertos(),
         abrirURL: @escaping @MainActor (URL) -> Bool = { NSWorkspace.shared.open($0) },
         terminarApp: @escaping @MainActor (Int32) -> Bool? = { NSRunningApplication(processIdentifier: $0)?.terminate() },
         senal: @escaping @MainActor (Int32, Int32) -> Int32 = { pid, sig in kill(pid, sig) }) {
        self.fuente = fuente
        self.abrirURL = abrirURL
        self.terminarApp = terminarApp
        self.senal = senal
    }

    /// Quien escucha solo en una de las redes del Mac no contesta en `localhost`.
    static func url(_ escucha: EscuchaPuerto) -> URL? {
        guard (1...65_535).contains(escucha.puerto) else { return nil }
        let direccion = escucha.direccionLegible
        let local = escucha.esTodas || direccion.hasPrefix("127.") || direccion == "::1"
        return URL(string: "http://\(local ? "localhost" : direccion.contains(":") ? "[\(direccion)]" : direccion):\(escucha.puerto)")
    }

    func abrir(_ escucha: EscuchaPuerto) -> Bool { Self.url(escucha).map(abrirURL) ?? false }

    func esApp(_ pid: Int32) -> Bool { NSRunningApplication(processIdentifier: pid) != nil }

    func cerrar(_ escucha: EscuchaPuerto) -> ResultadoCierre {
        guard escucha.pid > 1, let ahora = fuente.programa(escucha.pid) else { return .yaNoEstaba }
        guard ahora.esElMismo(que: escucha) else { return .cambioDeProceso }
        if let aceptado = terminarApp(escucha.pid) { return aceptado ? .pedido : .rechazado }
        if senal(escucha.pid, SIGTERM) == 0 { return .pedido }
        let codigo = errno
        return switch codigo {
        case EPERM, EACCES: .sinPermiso
        case ESRCH: .yaNoEstaba
        default: .fallo(String(cString: strerror(codigo)))
        }
    }
}
