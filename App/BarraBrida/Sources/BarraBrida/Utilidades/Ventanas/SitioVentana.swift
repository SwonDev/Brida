//
//  SitioVentana.swift — dónde se pone una ventana
//
//  Solo cuentas, en las coordenadas de Accesibilidad: el origen es la esquina de arriba a la izquierda de la pantalla principal
//  y la vertical crece hacia abajo.
//

import AppKit

enum SitioVentana: String, CaseIterable, Sendable {
    case maximizar, centro, volver, otraPantalla = "otra-pantalla"
    case izquierda, derecha, arriba, abajo
    case arribaIzquierda = "arriba-izquierda", arribaDerecha = "arriba-derecha"
    case abajoIzquierda = "abajo-izquierda", abajoDerecha = "abajo-derecha"

    var nombre: String { TextosVentanas.t("ventanas.sitio.\(rawValue)") }

    enum Clase: CaseIterable { case entera, mitad, cuarto }

    var clase: Clase {
        switch self {
        case .maximizar, .centro, .volver, .otraPantalla: .entera
        case .izquierda, .derecha, .arriba, .abajo: .mitad
        case .arribaIzquierda, .arribaDerecha, .abajoIzquierda, .abajoDerecha: .cuarto
        }
    }

    /// La parte de la pantalla que ocupa, de 0 a 1. `nil` si depende de cómo esté la ventana.
    var parte: CGRect? {
        switch self {
        case .maximizar: CGRect(x: 0, y: 0, width: 1, height: 1)
        case .izquierda: CGRect(x: 0, y: 0, width: 0.5, height: 1)
        case .derecha: CGRect(x: 0.5, y: 0, width: 0.5, height: 1)
        case .arriba: CGRect(x: 0, y: 0, width: 1, height: 0.5)
        case .abajo: CGRect(x: 0, y: 0.5, width: 1, height: 0.5)
        case .arribaIzquierda: CGRect(x: 0, y: 0, width: 0.5, height: 0.5)
        case .arribaDerecha: CGRect(x: 0.5, y: 0, width: 0.5, height: 0.5)
        case .abajoIzquierda: CGRect(x: 0, y: 0.5, width: 0.5, height: 0.5)
        case .abajoDerecha: CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5)
        case .centro, .volver, .otraPantalla: nil
        }
    }

    /// ⌃⌥ y una tecla que recuerda el sitio, como en las demás apps que hacen esto. Las letras de los cuartos están en el
    /// teclado como los cuartos en la pantalla.
    var atajoDeFabrica: AtajoGlobal {
        let (tecla, etiqueta): (UInt16, String) = switch self {
        case .maximizar: (36, "↩")
        case .volver: (51, "⌫")
        case .centro: (8, "C")
        case .otraPantalla: (48, "⇥")
        case .izquierda: (123, "←")
        case .derecha: (124, "→")
        case .arriba: (126, "↑")
        case .abajo: (125, "↓")
        case .arribaIzquierda: (32, "U")
        case .arribaDerecha: (34, "I")
        case .abajoIzquierda: (38, "J")
        case .abajoDerecha: (40, "K")
        }
        return AtajoGlobal(tecla: tecla, modificadores: [.control, .opcion], etiqueta: etiqueta)
    }

    /// Dónde acaba la ventana. `pantallas` son las zonas libres, sin la barra de menús ni el Dock. `nil` si no hay nada que hacer.
    func destino(de ventana: CGRect, pantallas: [CGRect]) -> CGRect? {
        guard let suya = Self.pantalla(de: ventana, entre: pantallas) else { return nil }
        let zona = pantallas[suya]
        if let parte {
            return CGRect(x: zona.minX + parte.minX * zona.width, y: zona.minY + parte.minY * zona.height,
                          width: parte.width * zona.width, height: parte.height * zona.height).integral.intersection(zona)
        }
        switch self {
        case .centro:
            let ancho = min(ventana.width, zona.width), alto = min(ventana.height, zona.height)
            return CGRect(x: (zona.midX - ancho / 2).rounded(), y: (zona.midY - alto / 2).rounded(), width: ancho, height: alto)
        case .otraPantalla:
            guard pantallas.count > 1 else { return nil }
            return Self.trasladar(ventana, de: zona, a: pantallas[(suya + 1) % pantallas.count])
        default:
            return nil
        }
    }

    /// La pantalla en la que está casi toda la ventana; si no toca ninguna, la primera.
    static func pantalla(de ventana: CGRect, entre pantallas: [CGRect]) -> Int? {
        pantallas.indices.max { (area(ventana, pantallas[$0]), -$0) < (area(ventana, pantallas[$1]), -$1) }
    }

    private static func area(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let comun = a.intersection(b)
        return comun.isNull ? 0 : comun.width * comun.height
    }

    /// Ocupa en la otra pantalla la misma parte que ocupaba en esta.
    private static func trasladar(_ ventana: CGRect, de una: CGRect, a otra: CGRect) -> CGRect {
        let x = (ventana.minX - una.minX) / una.width, y = (ventana.minY - una.minY) / una.height
        let ancho = min(otra.width, ventana.width / una.width * otra.width), alto = min(otra.height, ventana.height / una.height * otra.height)
        return ajustar(CGRect(x: otra.minX + x * otra.width, y: otra.minY + y * otra.height, width: ancho, height: alto).integral, dentro: otra)
    }

    /// Una app puede no aceptar un tamaño tan pequeño: entonces se mueve para que no se salga de la pantalla.
    static func ajustar(_ ventana: CGRect, dentro zona: CGRect) -> CGRect {
        var ventana = ventana
        ventana.origin.x = max(zona.minX, min(ventana.minX, zona.maxX - ventana.width))
        ventana.origin.y = max(zona.minY, min(ventana.minY, zona.maxY - ventana.height))
        return ventana
    }
}

extension CGRect {
    /// Las apps redondean a su manera: unos puntos de más o de menos son el mismo sitio.
    func casiIgual(_ otro: CGRect, margen: CGFloat = 12) -> Bool {
        abs(minX - otro.minX) <= margen && abs(minY - otro.minY) <= margen && abs(width - otro.width) <= margen && abs(height - otro.height) <= margen
    }
}
