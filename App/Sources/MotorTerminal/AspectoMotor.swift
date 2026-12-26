//
//  AspectoMotor.swift — los colores, la letra y las esquinas de Brida, para lo que dibuja el motor del terminal
//

import AppKit

/// Un aspecto ya resuelto en claro o en oscuro: un motor que dibuja con la GPU no entiende de colores dinámicos. Los nombres son los de
/// `DESIGN.md`. El tamaño de la letra no va aquí, sino en `VistaTerminal.letra`.
public struct AspectoMotor: Equatable, Sendable {
    /// Rojo, verde y azul en sRGB.
    public struct Tono: Hashable, Sendable, Encodable {
        public let valor: UInt32

        public init(_ valor: UInt32) { self.valor = valor & 0xFFFFFF }

        /// El color tal como se ve con esa apariencia. Si es translúcido, como queda encima de `fondo`; sin él, su tinta.
        public init(_ color: NSColor, con apariencia: NSAppearance, sobre fondo: Tono? = nil) {
            var resuelto: NSColor?
            apariencia.performAsCurrentDrawingAppearance { resuelto = color.usingColorSpace(.sRGB) }
            let suyo: [CGFloat] = resuelto.map { [$0.redComponent, $0.greenComponent, $0.blueComponent] } ?? [0, 0, 0]
            let opacidad = fondo == nil ? 1 : resuelto?.alphaComponent ?? 1
            var valor: UInt32 = 0
            for (canal, detras) in zip(suyo, fondo?.bytes ?? [0, 0, 0]) {
                let mezcla = canal * 255 * opacidad + CGFloat(detras) * (1 - opacidad)
                valor = valor << 8 | UInt32(mezcla.rounded().clamped(0, 255))
            }
            self.init(valor)
        }

        public func encode(to codificador: any Encoder) throws {
            var uno = codificador.singleValueContainer()
            try uno.encode(String(format: "#%06x", valor))
        }

        var bytes: [UInt8] { [UInt8(valor >> 16 & 0xFF), UInt8(valor >> 8 & 0xFF), UInt8(valor & 0xFF)] }
    }

    public struct Colores: Equatable, Sendable, Encodable {
        public var fondo, superficie, relleno, rellenoHover, linea, lineaFuerte, bordeControl: Tono
        public var texto, textoCuerpo, textoSecundario, acento, sobreAcento: Tono
        public var estadoActivo, estadoTrabajando, estadoError, seleccion: Tono

        public init(fondo: Tono, superficie: Tono, relleno: Tono, rellenoHover: Tono, linea: Tono, lineaFuerte: Tono, bordeControl: Tono,
                    texto: Tono, textoCuerpo: Tono, textoSecundario: Tono, acento: Tono, sobreAcento: Tono, estadoActivo: Tono,
                    estadoTrabajando: Tono, estadoError: Tono, seleccion: Tono) {
            (self.fondo, self.superficie, self.relleno, self.rellenoHover) = (fondo, superficie, relleno, rellenoHover)
            (self.linea, self.lineaFuerte, self.bordeControl) = (linea, lineaFuerte, bordeControl)
            (self.texto, self.textoCuerpo, self.textoSecundario) = (texto, textoCuerpo, textoSecundario)
            (self.acento, self.sobreAcento, self.seleccion) = (acento, sobreAcento, seleccion)
            (self.estadoActivo, self.estadoTrabajando, self.estadoError) = (estadoActivo, estadoTrabajando, estadoError)
        }
    }

    public let oscuro: Bool
    /// Moverse menos: lo que haya elegido la persona en Brida, no lo que diga macOS.
    public let reducirMovimiento: Bool
    public let colores: Colores
    /// Los dieciséis de un terminal, en su orden.
    public let ansi: [Tono]
    public let radioControl: Double
    public let radioPanel: Double
    public let letras: Letras

    /// Los archivos de cada letra.
    public struct Letras: Equatable, Sendable {
        /// La del terminal y el código.
        public let mono: URL
        public let lectura: URL
        /// La de los botones.
        public let rotulo: URL
        /// Nil si la de lectura no tiene: la pone el motor.
        public let negrita: URL?

        public init(mono: URL, lectura: URL, rotulo: URL, negrita: URL?) {
            (self.mono, self.lectura, self.rotulo, self.negrita) = (mono, lectura, rotulo, negrita)
        }
    }

    public init(oscuro: Bool, reducirMovimiento: Bool, colores: Colores, ansi: [Tono], radioControl: Double, radioPanel: Double,
                letras: Letras) {
        // El motor los toma por su lugar.
        precondition(ansi.count == 16)
        (self.oscuro, self.reducirMovimiento) = (oscuro, reducirMovimiento)
        (self.colores, self.ansi) = (colores, ansi)
        (self.radioControl, self.radioPanel, self.letras) = (radioControl, radioPanel, letras)
    }

    /// Como lo lee `brida_terminal_aspecto`.
    var json: String {
        get throws {
            struct Todo: Encodable {
                let oscuro: Bool, colores: Colores, ansi: [Tono], radioControl: Double, radioPanel: Double
                let mono: String, lectura: String, rotulo: String, negrita: String?
            }
            let todo = Todo(oscuro: oscuro, colores: colores, ansi: ansi, radioControl: radioControl, radioPanel: radioPanel,
                            mono: letras.mono.path, lectura: letras.lectura.path, rotulo: letras.rotulo.path, negrita: letras.negrita?.path)
            return String(decoding: try JSONEncoder().encode(todo), as: UTF8.self)
        }
    }

    /// Lo que la sesión contesta al programa que pregunta los colores: fondo, texto, cursor, selección y los dieciséis.
    var paraElPrograma: [UInt8] {
        ([colores.superficie, colores.texto, colores.acento, colores.seleccion] + ansi).flatMap(\.bytes)
    }
}

private extension Comparable {
    func clamped(_ minimo: Self, _ maximo: Self) -> Self { min(max(self, minimo), maximo) }
}
