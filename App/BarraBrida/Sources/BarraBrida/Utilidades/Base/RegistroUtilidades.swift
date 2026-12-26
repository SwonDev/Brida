//
//  RegistroUtilidades.swift — las utilidades construidas
//
//  Para añadir una: su carpeta en `Utilidades/`, su catálogo de textos en `Resources/` y su línea aquí, en lugar del `nil`.
//

import Foundation

@MainActor
enum RegistroUtilidades {
    static func crear(_ id: IdUtilidadBarra, _ entorno: EntornoUtilidad) -> (any UtilidadBarra)? {
        switch id {
        case .monitor:
            UtilidadMonitor(entorno)
        case .portapapeles:
            UtilidadPortapapeles(entorno)
        case .mantenerActivo:
            UtilidadMantenerActivo(entorno)
        case .textoPantalla:
            UtilidadTextoPantalla(entorno)
        case .grabar:
            UtilidadGrabar(entorno)
        case .cuentagotas:
            UtilidadCuentagotas(entorno)
        case .ventanas:
            UtilidadVentanas(entorno)
        case .cerrarUltima:
            UtilidadCerrarUltima(entorno)
        case .sonido:
            UtilidadSonido(entorno)
        case .brillo:
            UtilidadBrillo(entorno)
        case .discos:
            UtilidadDiscos(entorno)
        case .limpieza:
            UtilidadLimpieza(entorno)
        case .desinstalar:
            UtilidadDesinstalar(entorno)
        case .actualizarApps:
            UtilidadActualizarApps(entorno)
        case .puertos:
            UtilidadPuertos(entorno)
        case .avisosMac:
            UtilidadAvisosMac(entorno)
        }
    }
}
