//
//  TextosTerminal+Brida.swift — lo que cuenta el terminal, con las palabras y en el idioma de Brida
//

import Foundation
import MotorTerminal

extension TextosTerminal {
    static var deBrida: TextosTerminal {
        TextosTerminal(copiar: TextosZona02c.t("motor-terminal.copiar"), pegar: TextosZona02c.t("motor-terminal.pegar"),
                       seleccionarTodo: TextosZona02c.t("motor-terminal.seleccionar-todo"))
    }

    static func corte(_ motivo: CorteTerminal) -> String {
        TextosZona02c.t(motivo == .conexion ? "motor-terminal.cortado" : "motor-terminal.cortado.\(motivo.rawValue)")
    }

    /// Por qué no se ha podido abrir. Lo que diga macOS (una carpeta que no existe, un programa que no está) se enseña tal cual.
    static func fallo(_ error: any Error) -> String {
        switch error {
        case SesionTerminal.Fallo.carpetaAjena: TextosZona02c.t("motor-terminal.fallo.carpeta")
        case SesionTerminal.Fallo.conPermisosAjenos: TextosZona02c.t("motor-terminal.fallo.permisos")
        case SesionTerminal.Fallo.sinFirma: TextosZona02c.t("motor-terminal.fallo.firma")
        case let SesionTerminal.Fallo.noArranca(detalle): detalle
        case VistaTerminal.Fallo.sinSesion: TextosZona02c.t("motor-terminal.fallo.no-esta")
        case is FalloDelMotor: TextosZona02c.t("motor-terminal.fallo.motor")
        default: error.localizedDescription
        }
    }
}
