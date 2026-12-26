//
//  SelectorVistaBrida.swift — lista o rejilla conmutable, con densidad
//
//  Se elige en «Más», en la barra de cada sección. La forma y la
//  densidad se guardan por sección, así que cambiar de pantalla no cambia la
//  forma de las demás. Al conmutar se conserva la selección y el ancla de
//  desplazamiento: `AnclaVista` decide cuál es el elemento que debe quedar
//  arriba y la vista lo restaura con `scrollPosition(id:)`.
//

import SwiftUI

/// Forma de presentar una colección de modelos.
enum ModoVistaBrida: String, CaseIterable, Sendable {
    case rejilla, lista

    var tituloMenu: String {
        switch self {
        case .rejilla: TextosZona02d.t("selector.ver-rejilla")
        case .lista: TextosZona02d.t("selector.ver-lista")
        }
    }
}

/// Densidad de la presentación, independiente de la forma.
enum DensidadVistaBrida: String, CaseIterable, Sendable {
    case comoda, compacta

    var tituloMenu: String {
        switch self {
        case .comoda: TextosZona02d.t("selector.comoda")
        case .compacta: TextosZona02d.t("selector.compacta")
        }
    }

    /// Aire interior de la tarjeta; la rejilla iguala alturas, la lista respira.
    var aire: CGFloat {
        switch self {
        case .comoda: Estilo.espacioTarjeta
        case .compacta: Estilo.espacioControl
        }
    }

    /// Lado del icono del modelo.
    var ladoIcono: CGFloat {
        switch self {
        case .comoda: 44
        case .compacta: 28
        }
    }
}

/// Preferencia por sección de forma y densidad. Funciones puras sobre
/// `UserDefaults`; las capturas fuerzan el valor solo para su ejecución y
/// nunca lo escriben.
enum PreferenciaVista {
    static let claveVista = "vista"
    static let claveDensidad = "densidad"

    static func claveModo(_ seccion: String) -> String { "vista.\(seccion).modo" }
    static func claveDensidad(_ seccion: String) -> String { "vista.\(seccion).densidad" }

    static func modo(
        de seccion: String,
        defaults: UserDefaults = .standard,
        argumentos: [String] = CommandLine.arguments,
        porDefecto: ModoVistaBrida = .rejilla
    ) -> ModoVistaBrida {
        if let pedido = ArgumentosCaptura.valor(claveVista, en: argumentos)
            .flatMap(ModoVistaBrida.init(rawValue:)) { return pedido }
        return defaults.string(forKey: claveModo(seccion))
            .flatMap(ModoVistaBrida.init(rawValue:)) ?? porDefecto
    }

    static func densidad(
        de seccion: String,
        defaults: UserDefaults = .standard,
        argumentos: [String] = CommandLine.arguments
    ) -> DensidadVistaBrida {
        if let pedida = ArgumentosCaptura.valor(claveDensidad, en: argumentos)
            .flatMap(DensidadVistaBrida.init(rawValue:)) { return pedida }
        return defaults.string(forKey: claveDensidad(seccion))
            .flatMap(DensidadVistaBrida.init(rawValue:)) ?? .comoda
    }

    /// Guarda la elección de la persona en su sección; nunca en las capturas.
    static func guardar(
        modo: ModoVistaBrida, densidad: DensidadVistaBrida,
        en seccion: String, defaults: UserDefaults = .standard
    ) {
        defaults.set(modo.rawValue, forKey: claveModo(seccion))
        defaults.set(densidad.rawValue, forKey: claveDensidad(seccion))
    }
}

/// Qué elemento queda arriba al conmutar: la selección si sigue en la lista y
/// si no había ancla; si el usuario ya había desplazado, el primer elemento
/// visible. Con la lista recién filtrada se cae al primero disponible.
enum AnclaVista {
    static func ancla(seleccion: String?, arriba: String?, visibles: [String]) -> String? {
        if let arriba, visibles.contains(arriba) { return arriba }
        if let seleccion, visibles.contains(seleccion) { return seleccion }
        return visibles.first
    }
}

/// Petición de desplazamiento al elemento indicado. Lleva la forma de destino
/// para que conmutar rejilla/lista vuelva a desplazar aunque el id no cambie.
struct AnclaDesplazamiento: Equatable, Sendable {
    let id: String
    let destino: ModoVistaBrida
    /// Distingue dos peticiones al mismo ancla (el buscador de Ajustes repite
    /// destino): sin este contador, `.onChange` no volvería a desplazarse.
    var version: Int = 0
}
