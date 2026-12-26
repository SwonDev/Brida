//
//  AtajoGlobal.swift — una combinación que abre una utilidad desde cualquier app
//
//  Aquí solo está qué es un atajo. Quien habla con macOS es `RegistradorAtajosCarbon`, en el ejecutable de la barra: la
//  app principal también enlaza este módulo y no debe cargar Carbon por ello.
//

import AppKit

public struct AtajoGlobal: Codable, Equatable, Sendable {
    /// El código de la tecla, que no depende del idioma del teclado.
    public let tecla: UInt16
    public let modificadores: Modificadores
    /// Lo que pone en la tecla en el teclado de quien lo eligió.
    public let etiqueta: String

    public struct Modificadores: OptionSet, Codable, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }

        public static let control = Self(rawValue: 1)
        public static let opcion = Self(rawValue: 2)
        public static let mayusculas = Self(rawValue: 4)
        public static let comando = Self(rawValue: 8)

        /// En el orden en que los escribe macOS.
        var texto: String {
            [(Self.control, "⌃"), (.opcion, "⌥"), (.mayusculas, "⇧"), (.comando, "⌘")]
                .filter { contains($0.0) }.map(\.1).joined()
        }
    }

    public init(tecla: UInt16, modificadores: Modificadores, etiqueta: String) {
        self.tecla = tecla
        self.modificadores = modificadores
        self.etiqueta = etiqueta
    }

    public var texto: String { modificadores.texto + etiqueta }

    /// La combinación pulsada, o `nil` si no sirve: sin ⌘, ⌃ u ⌥ el atajo se dispararía al escribir.
    public init?(_ evento: NSEvent) {
        var modificadores: Modificadores = []
        if evento.modifierFlags.contains(.control) { modificadores.insert(.control) }
        if evento.modifierFlags.contains(.option) { modificadores.insert(.opcion) }
        if evento.modifierFlags.contains(.shift) { modificadores.insert(.mayusculas) }
        if evento.modifierFlags.contains(.command) { modificadores.insert(.comando) }
        self.init(tecla: evento.keyCode, modificadores: modificadores,
                  caracter: evento.characters(byApplyingModifiers: []) ?? evento.charactersIgnoringModifiers)
    }

    init?(tecla: UInt16, modificadores: Modificadores, caracter: String?) {
        guard !modificadores.isDisjoint(with: [.control, .opcion, .comando]) else { return nil }
        let etiqueta = Self.especiales[tecla] ?? Self.funciones[tecla].map { "F\($0)" } ??
             caracter?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() ?? ""
        // Una tecla de función sin nombre llega como un carácter privado que no se puede pintar.
        guard !etiqueta.isEmpty, etiqueta.unicodeScalars.allSatisfy({ !(0xF700...0xF8FF).contains($0.value) }) else { return nil }
        self.init(tecla: tecla, modificadores: modificadores, etiqueta: etiqueta)
    }

    private static let especiales: [UInt16: String] = [
        49: "␣", 36: "↩", 48: "⇥", 51: "⌫", 123: "←", 124: "→", 125: "↓", 126: "↑",
    ]
    /// Las teclas de función y su número.
    private static let funciones: [UInt16: Int] = [122: 1, 120: 2, 99: 3, 118: 4, 96: 5, 97: 6, 98: 7, 100: 8, 101: 9, 109: 10, 103: 11, 111: 12]
}

/// De qué es un atajo: de abrir una utilidad o, con `accion`, de hacer algo suyo sin abrir nada.
public struct ClaveAtajo: Hashable, Sendable {
    public let id: IdUtilidadBarra
    public let accion: String?

    public init(_ id: IdUtilidadBarra, _ accion: String? = nil) {
        self.id = id
        self.accion = accion
    }

    /// Como se guarda en los ajustes. No se cambia.
    var texto: String { accion.map { "\(id.rawValue)/\($0)" } ?? id.rawValue }
}

/// Algo que una utilidad hace con su propio atajo.
public struct AccionConAtajo: Equatable, Sendable {
    public let clave: String
    public let nombre: String
    public let deFabrica: AtajoGlobal?

    public init(clave: String, nombre: String, deFabrica: AtajoGlobal? = nil) {
        self.clave = clave
        self.nombre = nombre
        self.deFabrica = deFabrica
    }
}

@MainActor
public protocol RegistradorAtajos: AnyObject {
    var alPulsar: ((ClaveAtajo) -> Void)? { get set }
    /// `false` si macOS no lo acepta.
    func registrar(_ atajo: AtajoGlobal, para clave: ClaveAtajo) -> Bool
    func quitar(_ clave: ClaveAtajo)
}
