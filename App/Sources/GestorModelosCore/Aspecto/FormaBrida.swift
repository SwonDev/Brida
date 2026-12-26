//
//  FormaBrida.swift — el contorno de cada pieza según el tema: recto, redondeado, en escalera, a mano, hacia dentro o doblado
//

import SwiftUI

/// Qué se está dibujando; el tema decide su esquina.
public enum PiezaForma: Sendable {
    case panel, control, insignia
    /// Menús y avisos que flotan: redondeados sin comerse sus filas.
    case flotante
    /// Barras de capacidad y de progreso.
    case medidor
}

/// La forma de una pieza. Sustituye a `Rectangle()` en cajas, controles, bordes y aros de foco.
public struct FormaTemaPieza: InsettableShape {
    enum Esquina: Hashable, Sendable { case redonda, escalera, mano, concava, doblada }

    let radio: Double
    let esquina: Esquina
    /// Una caja pequeña con el radio de un panel grande saldría redonda.
    let proporcional: Bool
    var margen: Double = 0

    public init(_ pieza: PiezaForma, ficha: FichaTema) {
        radio = switch pieza {
        case .panel: ficha.forma.radioPanel
        case .control: ficha.forma.radioControl
        case .insignia: ficha.forma.radioInsignia
        case .flotante: min(12, ficha.forma.radioPanel)
        case .medidor: ficha.panel == .escalon ? 0 : ficha.forma.radioControl
        }
        proporcional = pieza == .panel
        esquina = switch ficha.panel {
        case .garabato: .mano
        case .escalon: .escalera
        case .cenefa where pieza != .medidor: .concava
        case .pliegue where pieza == .panel: .doblada
        default: .redonda
        }
    }

    public func inset(by cantidad: CGFloat) -> FormaTemaPieza {
        var copia = self
        copia.margen += cantidad
        return copia
    }

    public func path(in marco: CGRect) -> Path {
        let caja = marco.insetBy(dx: margen, dy: margen)
        guard caja.width > 0, caja.height > 0 else { return Path() }
        // El radio acompaña al margen para que un borde por dentro o un aro por fuera sigan siendo paralelos.
        let limite = min(caja.width, caja.height) / 2
        guard radio > 0 else { return Path(caja) }
        let tope = proporcional ? min(marco.width, marco.height) * 0.28 : limite
        let util = min(limite, max(0, min(radio, tope) - margen))
        if esquina == .concava { return Self.concava(caja, radio: min(limite * 0.8, min(radio, tope) + margen * 0.4)) }
        if esquina == .doblada { return Self.doblada(caja, lado: max(0, min(radio, tope) - margen * 0.6)) }
        switch esquina {
        // La curva continua necesita sitio para entrar: en una píldora haría un quiebro.
        case .redonda, .concava, .doblada: return Path(roundedRect: caja, cornerRadius: util, style: util > limite * 0.75 ? .circular : .continuous)
        case .escalera: return Self.escalera(caja, lado: min(radio, tope))
        case .mano: return Self.aMano(caja, radio: util)
        }
    }

    /// Un cuarto de círculo vaciado en cada esquina.
    private static func concava(_ c: CGRect, radio r: Double) -> Path {
        var camino = Path()
        camino.move(to: CGPoint(x: c.minX + r, y: c.minY))
        camino.addLine(to: CGPoint(x: c.maxX - r, y: c.minY))
        camino.addArc(center: CGPoint(x: c.maxX, y: c.minY), radius: r, startAngle: .degrees(180), endAngle: .degrees(90), clockwise: true)
        camino.addLine(to: CGPoint(x: c.maxX, y: c.maxY - r))
        camino.addArc(center: CGPoint(x: c.maxX, y: c.maxY), radius: r, startAngle: .degrees(270), endAngle: .degrees(180), clockwise: true)
        camino.addLine(to: CGPoint(x: c.minX + r, y: c.maxY))
        camino.addArc(center: CGPoint(x: c.minX, y: c.maxY), radius: r, startAngle: .degrees(0), endAngle: .degrees(270), clockwise: true)
        camino.addLine(to: CGPoint(x: c.minX, y: c.minY + r))
        camino.addArc(center: CGPoint(x: c.minX, y: c.minY), radius: r, startAngle: .degrees(90), endAngle: .degrees(0), clockwise: true)
        camino.closeSubpath()
        return camino
    }

    /// La esquina de arriba a la derecha, cortada por donde se dobla la hoja.
    private static func doblada(_ c: CGRect, lado: Double) -> Path {
        Path { camino in
            camino.move(to: CGPoint(x: c.minX, y: c.minY))
            camino.addLine(to: CGPoint(x: c.maxX - lado, y: c.minY))
            camino.addLine(to: CGPoint(x: c.maxX, y: c.minY + lado))
            camino.addLine(to: CGPoint(x: c.maxX, y: c.maxY))
            camino.addLine(to: CGPoint(x: c.minX, y: c.maxY))
            camino.closeSubpath()
        }
    }

    /// Dos peldaños por esquina, en cuadros de `lado / 2`.
    private static func escalera(_ c: CGRect, lado: Double) -> Path {
        let p = (lado / 2).rounded(.down)
        guard p >= 1 else { return Path(c) }
        var camino = Path()
        let puntos: [(Double, Double)] = [
            (0, 2 * p), (p, 2 * p), (p, p), (2 * p, p), (2 * p, 0),
        ]
        func esquina(_ f: (Double, Double) -> CGPoint, invertida: Bool) {
            for (x, y) in invertida ? puntos.reversed() : puntos { camino.addLine(to: f(x, y)) }
        }
        camino.move(to: CGPoint(x: c.minX, y: c.minY + 2 * p))
        esquina({ CGPoint(x: c.minX + $0, y: c.minY + $1) }, invertida: false)
        esquina({ CGPoint(x: c.maxX - $0, y: c.minY + $1) }, invertida: true)
        esquina({ CGPoint(x: c.maxX - $0, y: c.maxY - $1) }, invertida: false)
        esquina({ CGPoint(x: c.minX + $0, y: c.maxY - $1) }, invertida: true)
        camino.closeSubpath()
        return camino
    }

    /// Un trazo de pulso firme: los lados se comban menos de 1,5 puntos y cada esquina tiene su propio radio.
    /// Sale de las medidas de la pieza, así que no tiembla al redibujar.
    private static func aMano(_ c: CGRect, radio r: Double) -> Path {
        var semilla = UInt64(bitPattern: Int64((c.width * 7 + c.height * 13).rounded())) &* 0x9E37_79B9_7F4A_7C15
        func azar(_ desde: Double, _ hasta: Double) -> Double {
            semilla ^= semilla << 13; semilla ^= semilla >> 7; semilla ^= semilla << 17
            return desde + (hasta - desde) * Double(semilla % 1000) / 999
        }
        let limite = min(c.width, c.height) / 2
        let radios = (0..<4).map { _ in min(limite, max(1, r * azar(0.7, 1.3))) }
        let comba = min(1.5, min(c.width, c.height) * 0.04)
        func combado(_ a: CGPoint, _ b: CGPoint) -> (CGPoint, CGPoint) {
            func medio(_ t: Double) -> CGPoint {
                CGPoint(x: a.x + (b.x - a.x) * t + (a.x == b.x ? azar(-comba, comba) : 0),
                        y: a.y + (b.y - a.y) * t + (a.y == b.y ? azar(-comba, comba) : 0))
            }
            return (medio(0.3), medio(0.72))
        }
        var camino = Path()
        func lado(hasta destino: CGPoint, desde origen: CGPoint) {
            let (c1, c2) = combado(origen, destino)
            camino.addCurve(to: destino, control1: c1, control2: c2)
        }
        let p = [CGPoint(x: c.minX + radios[0], y: c.minY), CGPoint(x: c.maxX - radios[1], y: c.minY),
                 CGPoint(x: c.maxX, y: c.minY + radios[1]), CGPoint(x: c.maxX, y: c.maxY - radios[2]),
                 CGPoint(x: c.maxX - radios[2], y: c.maxY), CGPoint(x: c.minX + radios[3], y: c.maxY),
                 CGPoint(x: c.minX, y: c.maxY - radios[3]), CGPoint(x: c.minX, y: c.minY + radios[0])]
        camino.move(to: p[0])
        lado(hasta: p[1], desde: p[0])
        camino.addQuadCurve(to: p[2], control: CGPoint(x: c.maxX, y: c.minY))
        lado(hasta: p[3], desde: p[2])
        camino.addQuadCurve(to: p[4], control: CGPoint(x: c.maxX, y: c.maxY))
        lado(hasta: p[5], desde: p[4])
        camino.addQuadCurve(to: p[6], control: CGPoint(x: c.minX, y: c.maxY))
        lado(hasta: p[7], desde: p[6])
        camino.addQuadCurve(to: p[0], control: CGPoint(x: c.minX, y: c.minY))
        camino.closeSubpath()
        return camino
    }
}

/// El reverso de la hoja, doblado sobre su esquina. Va encima de una caja con `EstiloPanel.pliegue`.
public struct ReversoDoblado: Shape {
    let lado: Double

    public init(lado: Double) { self.lado = lado }

    public func path(in marco: CGRect) -> Path {
        let l = min(lado, min(marco.width, marco.height) * 0.28)
        return Path { camino in
            camino.move(to: CGPoint(x: marco.maxX - l, y: marco.minY))
            camino.addLine(to: CGPoint(x: marco.maxX, y: marco.minY + l))
            camino.addLine(to: CGPoint(x: marco.maxX - l, y: marco.minY + l))
            camino.closeSubpath()
        }
    }
}
