//
//  IdUtilidadBarra.swift — las utilidades que la barra puede tener
//
//  El nombre guardado en los ajustes es el `rawValue`: no se cambia. Una utilidad que aún no está construida no sale en
//  ninguna parte; la lista de las que sí está en `RegistroUtilidades`.
//

import Foundation

public enum IdUtilidadBarra: String, CaseIterable, Codable, Identifiable, Sendable {
    case monitor
    case portapapeles
    case mantenerActivo = "mantener-activo"
    case textoPantalla = "texto-pantalla"
    case grabar
    case cuentagotas
    case ventanas
    case cerrarUltima = "cerrar-ultima"
    case sonido
    case brillo
    case discos
    case limpieza
    case desinstalar
    case actualizarApps = "actualizar-apps"
    case puertos
    case avisosMac = "avisos-mac"

    public var id: String { rawValue }

    public var nombre: String { TextosUtilidades.t("utilidades.nombre.\(rawValue)") }

    /// Otras palabras con las que alguien la buscaría en Brida.
    public var palabras: [String] { TextosUtilidades.t("utilidades.palabras.\(rawValue)").split(separator: ",").map(String.init) }

    var icono: IconoBarra {
        switch self {
        case .monitor: .monitor
        case .portapapeles: .portapapeles
        case .mantenerActivo: .mantenerActivo
        case .textoPantalla: .textoPantalla
        case .grabar: .grabar
        case .cuentagotas: .cuentagotas
        case .ventanas: .ventanas
        case .cerrarUltima: .cerrarUltima
        case .sonido: .sonido
        case .brillo: .brillo
        case .discos: .discos
        case .limpieza: .limpieza
        case .desinstalar: .desinstalar
        case .actualizarApps: .actualizarApps
        case .puertos: .puertos
        case .avisosMac: .avisosMac
        }
    }

    var grupo: GrupoUtilidades {
        switch self {
        case .portapapeles, .mantenerActivo, .ventanas, .cerrarUltima, .puertos: .trabajar
        case .textoPantalla, .grabar, .cuentagotas, .sonido, .brillo: .sonidoYPantalla
        case .monitor, .discos, .limpieza, .desinstalar, .actualizarApps, .avisosMac: .cuidarElMac
        }
    }
}

/// Para qué sirve cada una: así se agrupan las que se pueden encender.
enum GrupoUtilidades: String, CaseIterable {
    case trabajar
    case sonidoYPantalla = "sonido-y-pantalla"
    case cuidarElMac = "cuidar-el-mac"

    var titulo: String { TextosUtilidades.t("utilidades.grupo.\(rawValue)") }
}
