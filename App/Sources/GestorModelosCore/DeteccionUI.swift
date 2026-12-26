//
//  DeteccionUI.swift — reglas puras de la batería de UI
//
//  Sin AppKit ni SwiftUI: las usan igual las pruebas, el comparador de píxeles
//  y el auditor de accesibilidad. Un texto truncado solo es defecto si además
//  carece de ayuda accesible; con tooltip el recorte está explicado.
//

import Foundation

public enum DeteccionUI {
    public struct TextoObservado: Sendable {
        public let rol: String
        public let texto: String
        public let ayuda: String
        public let ancho: Double
        public let anchoPorCaracter: Double

        public init(rol: String, texto: String, ayuda: String,
                    ancho: Double, anchoPorCaracter: Double = 7) {
            self.rol = rol
            self.texto = texto
            self.ayuda = ayuda
            self.ancho = ancho
            self.anchoPorCaracter = anchoPorCaracter
        }
    }

    public struct Hallazgo: Sendable, Equatable {
        public enum Motivo: String, Sendable {
            case elipsis
            case desbordamiento
        }

        public let motivo: Motivo
        public let rol: String
        public let texto: String
        public let ancho: Double

        public init(motivo: Motivo, rol: String, texto: String, ancho: Double) {
            self.motivo = motivo
            self.rol = rol
            self.texto = texto
            self.ancho = ancho
        }
    }

    /// La elipsis solo prueba un recorte cuando cierra el texto: SwiftUI trunca
    /// por el final. Una elipsis intermedia es notación de la copia (`⌘1 … ⌘9`),
    /// no un texto perdido.
    public static func elipsisFinal(_ texto: String) -> Bool {
        let limpio = texto.trimmingCharacters(in: .whitespacesAndNewlines)
        return limpio.hasSuffix("…") || limpio.hasSuffix("...")
    }

    /// Detecta texto recortado sin tooltip. La elipsis final es prueba directa;
    /// el desbordamiento estimado es la señal cuando AX no expone la elipsis.
    public static func textoTruncadoSinTooltip(_ observado: TextoObservado) -> Hallazgo? {
        guard observado.ayuda.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let rol = observado.rol
        guard !rol.isEmpty else { return nil }
        if elipsisFinal(observado.texto) {
            return Hallazgo(motivo: .elipsis, rol: rol, texto: observado.texto, ancho: observado.ancho)
        }
        guard observado.ancho > 0, observado.texto.count >= 12 else { return nil }
        let estimado = Double(observado.texto.count) * observado.anchoPorCaracter
        guard estimado > observado.ancho * 1.4 else { return nil }
        return Hallazgo(motivo: .desbordamiento, rol: rol, texto: observado.texto, ancho: observado.ancho)
    }

    /// Lo que AX expone de un control, antes de decidir si su falta de nombre
    /// es un defecto de la app o ruido del árbol de accesibilidad.
    public struct ControlObservado: Sendable {
        public let rol: String
        public let subrol: String
        public let titulo: String
        public let descripcion: String
        public let ayuda: String
        public let marcador: String
        public let ancho: Double
        public let alto: Double

        public init(rol: String, subrol: String = "", titulo: String = "",
                    descripcion: String = "", ayuda: String = "", marcador: String = "",
                    ancho: Double, alto: Double) {
            self.rol = rol
            self.subrol = subrol
            self.titulo = titulo
            self.descripcion = descripcion
            self.ayuda = ayuda
            self.marcador = marcador
            self.ancho = ancho
            self.alto = alto
        }
    }

    /// Cromo que dibuja macOS. VoiceOver lo anuncia por su subrol y la app no
    /// puede darle otro nombre: ni los semáforos ni las flechas de la barra de
    /// desplazamiento son controles de Brida.
    public static let subrolesDelSistema: Set<String> = [
        "AXCloseButton", "AXMinimizeButton", "AXZoomButton", "AXFullScreenButton",
        "AXIncrementArrow", "AXDecrementArrow", "AXIncrementPage", "AXDecrementPage",
        "AXScrollBar", "AXValueIndicator",
    ]

    /// Un control sin nombre accesible solo es un fallo real si el usuario puede
    /// encontrarlo y usarlo: tiene tamaño, no lo anuncia un marcador, no es
    /// cromo de la ventana y no lo explica una ayuda accesible.
    public static func controlSinNombreReal(_ observado: ControlObservado) -> Bool {
        guard !observado.rol.isEmpty else { return false }
        let vacio = { (texto: String) in
            texto.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        guard vacio(observado.titulo), vacio(observado.descripcion) else { return false }
        guard vacio(observado.ayuda), vacio(observado.marcador) else { return false }
        guard !subrolesDelSistema.contains(observado.subrol) else { return false }
        return observado.ancho > 0 && observado.alto > 0
    }
}

/// Comparación de píxeles y generación del mapa de diferencias. El color del
/// mapa es el token `error` de DESIGN.md (#B3261E).
public enum Pixeles {
    public struct Resultado: Sendable, Equatable {
        public let mismoTamano: Bool
        public let distintos: Int
        public let total: Int
        public let fraccion: Double
        public let umbral: Double

        public var coincide: Bool { mismoTamano && fraccion <= 0.001 }
    }

    public static func comparar(_ referencia: [UInt8], _ actual: [UInt8],
                                ancho: Int, alto: Int, umbral: Double) -> Resultado {
        let total = max(0, ancho * alto)
        guard referencia.count >= total * 4, actual.count >= total * 4 else {
            return Resultado(mismoTamano: false, distintos: total, total: total,
                             fraccion: 1, umbral: umbral)
        }
        var distintos = 0
        for indice in 0..<total {
            let p = indice * 4
            let dr = abs(Int(referencia[p]) - Int(actual[p]))
            let dg = abs(Int(referencia[p + 1]) - Int(actual[p + 1]))
            let db = abs(Int(referencia[p + 2]) - Int(actual[p + 2]))
            if Double((dr + dg + db) / 3) > umbral { distintos += 1 }
        }
        let fraccion = Double(distintos) / Double(max(1, total))
        return Resultado(mismoTamano: true, distintos: distintos, total: total,
                         fraccion: fraccion, umbral: umbral)
    }

    /// Rojo `error` sobre fondo neutro translúcido: lo mismo en claro y oscuro.
    public static func mapaDiferencias(_ referencia: [UInt8], _ actual: [UInt8],
                                       ancho: Int, alto: Int, umbral: Double) -> [UInt8] {
        var mapa = [UInt8](repeating: 0, count: ancho * alto * 4)
        for indice in 0..<(ancho * alto) {
            let p = indice * 4
            mapa[p + 3] = 60
            guard referencia.count > p + 2, actual.count > p + 2 else { continue }
            let dr = abs(Int(referencia[p]) - Int(actual[p]))
            let dg = abs(Int(referencia[p + 1]) - Int(actual[p + 1]))
            let db = abs(Int(referencia[p + 2]) - Int(actual[p + 2]))
            if Double((dr + dg + db) / 3) > umbral {
                mapa[p] = 0xB3; mapa[p + 1] = 0x26; mapa[p + 2] = 0x1E; mapa[p + 3] = 255
            }
        }
        return mapa
    }

    /// Buffer RGBA sólido. Permite construir vistas sintéticas en las pruebas.
    public static func imagenSolida(ancho: Int, alto: Int,
                                    rgb: (UInt8, UInt8, UInt8)) -> [UInt8] {
        var datos = [UInt8](repeating: 0, count: max(0, ancho * alto) * 4)
        for indice in 0..<max(0, ancho * alto) {
            let p = indice * 4
            datos[p] = rgb.0; datos[p + 1] = rgb.1; datos[p + 2] = rgb.2; datos[p + 3] = 255
        }
        return datos
    }

    /// Pinta una vista de ancho fijo recortada por la ventana. Lo que queda
    /// fuera del marco nunca entra en el buffer, igual que en una captura.
    public static func inyectarVista(anchoFijo: Int, en buffer: inout [UInt8],
                                     anchoVentana: Int, alto: Int, altoFranja: Int,
                                     rgb: (UInt8, UInt8, UInt8)) {
        let visible = min(max(0, anchoFijo), max(0, anchoVentana))
        for y in 0..<min(max(0, altoFranja), max(0, alto)) {
            for x in 0..<visible {
                let p = (y * anchoVentana + x) * 4
                guard p + 2 < buffer.count else { return }
                buffer[p] = rgb.0; buffer[p + 1] = rgb.1; buffer[p + 2] = rgb.2; buffer[p + 3] = 255
            }
        }
    }
}
