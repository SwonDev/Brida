//
//  DisposicionBrida.swift — maquetación que responde al ancho de la ventana
//
//  La ventana nunca es más estrecha que 900 pt. Por debajo de 1100 pt la
//  navegación se convierte en un raíl de iconos con número (sigue visible), y
//  las vistas con dos columnas se apilan. No se usan `NavigationSplitView` ni
//  `GeometryReader` por pantalla: una sola medida en el armazón y una sola
//  preferencia de entorno para todas las secciones.
//

import SwiftUI

enum DisposicionBrida: String, Sendable, Equatable {
    /// Ventana de 900 a 1099 pt: raíl de navegación y columnas apiladas.
    case estrecha
    /// De 1100 a 1439 pt: navegación completa, columnas según su vista.
    case media
    /// 1440 pt o más: navigate completa y composición amplia.
    case amplia

    /// Función pura, verificable sin abrir la ventana.
    /// Con la letra más grande cabe menos: los cortes suben con ella, la mitad de lo que crece.
    static func para(anchoVentana: CGFloat, escala: CGFloat = Estilo.escalaLetra) -> DisposicionBrida {
        let anchoVentana = anchoVentana / (1 + (escala - 1) / 2)
        if anchoVentana < 1100 { return .estrecha }
        if anchoVentana < 1440 { return .media }
        return .amplia
    }

    var navegadorCompacto: Bool { self == .estrecha }
    var apilarColumnas: Bool { self == .estrecha }
    var cabeceraCorta: Bool { self == .estrecha }
}

private struct ClaveDisposicionBrida: EnvironmentKey {
    static let defaultValue: DisposicionBrida = .media
}

extension EnvironmentValues {
    var disposicionBrida: DisposicionBrida {
        get { self[ClaveDisposicionBrida.self] }
        set { self[ClaveDisposicionBrida.self] = newValue }
    }
}
