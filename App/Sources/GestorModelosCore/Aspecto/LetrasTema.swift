//
//  LetrasTema.swift — qué archivo de letra corresponde a cada pieza, y cómo se carga
//
//  Las familias viajan dentro de Brida, recortadas al alfabeto latino. El chino lo pone macOS: Songti para las
//  letras con remate y PingFang para las demás. Pedir por su nombre una letra china que no viene de serie haría
//  que macOS intentara descargarla, así que solo se usan esas dos.
//

import AppKit
import CoreText
import Synchronization

/// Nombre PostScript de cada letra empaquetada; su archivo se llama igual.
public enum PesoLetra: Sendable { case normal, media, fuerte }

extension LetraBrida {
    /// Letra de los rótulos, los botones, la navegación y las cifras.
    public func rotulo(_ peso: PesoLetra) -> String {
        switch (self, peso) {
        case (.brida, _): "OpenMonoNerd-Regular"
        case (.hanken, .normal): "BridaHanken-Regular"
        case (.hanken, .media): "BridaHanken-Medium"
        case (.hanken, .fuerte): "BridaHanken-SemiBold"
        case (.prensa, .normal): "BridaInstrument-Regular"
        case (.prensa, .media): "BridaInstrument-Medium"
        case (.prensa, .fuerte): "BridaNewsreader-Medium"
        case (.archivo, .normal): "BridaArchivo-Regular"
        case (.archivo, _): "BridaArchivo-Medium"
        case (.consola, .normal): "BridaRedHatMono-Regular"
        case (.consola, _): "BridaRedHatMono-Medium"
        case (.schibsted, .normal): "BridaSchibsted-Regular"
        case (.schibsted, .media): "BridaSchibsted-Medium"
        case (.schibsted, .fuerte): "BridaSchibsted-SemiBold"
        case (.cuaderno, .fuerte): "BridaShantell-Bold"
        case (.cuaderno, _): "BridaShantell-Medium"
        case (.atkinson, .normal): "BridaAtkinson-Regular"
        case (.atkinson, .media): "BridaAtkinson-Medium"
        case (.atkinson, .fuerte): "BridaAtkinson-SemiBold"
        case (.figtree, .normal): "BridaFigtree-Regular"
        case (.figtree, .media): "BridaFigtree-Medium"
        case (.figtree, .fuerte): "BridaFigtree-SemiBold"
        case (.rubik, .normal): "BridaRubik-Regular"
        case (.rubik, _): "BridaRubik-Medium"
        case (.host, .normal): "BridaHost-Regular"
        case (.host, _): "BridaHost-Medium"
        case (.literata, .normal): "BridaLiterata-Regular"
        case (.literata, _): "BridaLiterata-SemiBold"
        }
    }

    /// Letra del texto que se lee seguido.
    public var lectura: String {
        switch self {
        case .brida: "Inter-Regular"
        case .prensa: "BridaNewsreader-Regular"
        case .cuaderno: "BridaAtkinson-Regular"
        default: rotulo(.normal)
        }
    }

    /// Ajuste óptico del texto de lectura: la altura de la x cambia de una familia a otra.
    public var escalaLectura: Double {
        switch self {
        case .prensa: 1.12
        case .cuaderno, .atkinson, .figtree: 1.04
        default: 1
        }
    }

    /// Las familias técnicas escriben los nombres de campo en mayúsculas; las demás, como una frase.
    public var etiquetasEnMayusculas: Bool { self == .brida || self == .consola }
}

extension TituloBrida {
    /// Letra propia del título; `nil` si es la de los rótulos.
    public var archivo: String {
        switch self {
        case .pixel: "DepartureMono-Regular"
        case .mono: "OpenMonoNerd-Regular"
        case .grotesca: "BridaHanken-SemiBold"
        case .cartel: "BridaArchivo-Black"
        case .editorial: "BridaNewsreader-Display"
        case .cursiva: "BridaNewsreader-DisplayItalic"
        case .laca: "BridaGloock-Regular"
        case .terminal: "BridaVT323-Regular"
        case .mano: "BridaShantell-Bold"
        case .redonda: "BridaRubik-Medium"
        case .fina: "BridaHost-Light"
        case .libro: "BridaLiterata-Display"
        }
    }

    /// Cuerpo del título de sección. Las letras de píxel solo caen enteras en múltiplos de su rejilla: 11 y 16.
    public func puntos(_ tamano: TamanoTextoBrida) -> Double {
        // Estándar y amplio, grande y muy grande, máximo.
        let pasos: (Double, Double, Double) = switch self {
        case .pixel: (33, 44, 55)
        case .terminal: (48, 64, 80)
        case .mono: (28, 34, 42)
        case .grotesca, .redonda: (31, 38, 47)
        case .cartel, .editorial: (40, 48, 60)
        case .cursiva, .laca, .mano: (36, 44, 54)
        case .fina, .libro: (35, 42, 53)
        }
        return switch tamano {
        case .estandar, .amplio: pasos.0
        case .grande, .muyGrande: pasos.1
        case .maximo: pasos.2
        }
    }

    /// Espacio entre letras, en veces el cuerpo.
    public var seguimiento: Double {
        switch self {
        case .pixel, .mono, .terminal, .mano: 0
        case .cursiva, .laca: -0.01
        case .grotesca, .redonda, .editorial: -0.02
        case .cartel, .libro: -0.025
        case .fina: -0.035
        }
    }

    /// Cuánto crecen las cifras y los nombres destacados sobre su cuerpo normal. `nil`: usan la de los rótulos.
    public var escalaDestacado: Double? {
        switch self {
        case .pixel, .mono: nil
        case .grotesca, .redonda, .mano: 1.05
        case .fina, .libro: 1.12
        case .cartel, .laca: 1.15
        case .cursiva: 1.2
        case .editorial: 1.25
        case .terminal: 1.45
        }
    }
}

/// Crea las letras y las registra la primera vez que se piden, solo para este proceso.
public final class FabricaLetras: Sendable {
    private let buscar: @Sendable (String) -> URL?
    private let vistas = Mutex<Set<String>>([])
    /// `NSFont` es inmutable; la caché evita recomponer el descriptor en cada cuerpo de vista.
    private let hechas = Mutex<[Clave: FuenteHecha]>([:])

    private struct Clave: Hashable, Sendable {
        let nombre: String
        let puntos: Double
        let tabulares: Bool
    }

    private struct FuenteHecha: @unchecked Sendable { let valor: NSFont }

    /// `buscar` da la ruta de un archivo de letra de la app por su nombre.
    public init(buscar: @escaping @Sendable (String) -> URL?) { self.buscar = buscar }

    /// Los tres archivos cuyo nombre no coincide con su nombre PostScript.
    private static let archivos = ["OpenMonoNerd-Regular": "OpenTUIMono-Regular.ttf",
                                   "DepartureMono-Regular": "DepartureMono-Regular.otf"]

    /// Registra la letra si hace falta. Devuelve si se puede usar.
    @discardableResult
    public func registrar(_ nombre: String) -> Bool {
        if vistas.withLock({ $0.contains(nombre) }) { return true }
        var lista = false
        if let url = buscar(Self.archivos[nombre] ?? "\(nombre).ttf") {
            var error: Unmanaged<CFError>?
            lista = CTFontManagerRegisterFontsForURL(url as CFURL, .process, &error)
                || error.map { CFErrorGetCode($0.takeRetainedValue()) } == CTFontManagerError.alreadyRegistered.rawValue
        } else {
            lista = NSFont(name: nombre, size: 12) != nil   // otra parte del proceso ya la registró
        }
        if lista { vistas.withLock { _ = $0.insert(nombre) } }
        return lista
    }

    /// La letra pedida, con su compañera china y, si se quiere, las cifras del mismo ancho.
    public func fuente(_ nombre: String, puntos: Double, tabulares: Bool = false) -> NSFont {
        let clave = Clave(nombre: nombre, puntos: puntos, tabulares: tabulares)
        if let hecha = hechas.withLock({ $0[clave] }) { return hecha.valor }
        guard registrar(nombre) else { return Self.recambio(nombre, puntos: puntos) }
        var descriptor = NSFontDescriptor(name: nombre, size: puntos)
        var respaldo: [NSFontDescriptor] = []
        if nombre == "DepartureMono-Regular", registrar("OpenMonoNerd-Regular") {
            respaldo.append(NSFontDescriptor(name: "OpenMonoNerd-Regular", size: puntos))
        }
        if ["Newsreader", "Literata", "Gloock"].contains(where: nombre.contains) {
            let gruesa = nombre.contains("Gloock") || nombre.contains("SemiBold")
            respaldo.append(NSFontDescriptor(name: gruesa ? "STSongti-SC-Bold" : "STSongti-SC-Regular", size: puntos))
        }
        if !respaldo.isEmpty { descriptor = descriptor.addingAttributes([.cascadeList: respaldo]) }
        if tabulares {
            descriptor = descriptor.addingAttributes([.featureSettings: [[
                NSFontDescriptor.FeatureKey.typeIdentifier: kNumberSpacingType,
                NSFontDescriptor.FeatureKey.selectorIdentifier: kMonospacedNumbersSelector,
            ]]])
        }
        let fuente = NSFont(descriptor: descriptor, size: puntos) ?? Self.recambio(nombre, puntos: puntos)
        hechas.withLock { $0[clave] = FuenteHecha(valor: fuente) }
        return fuente
    }

    /// La letra de macOS que más se parece, si falta el archivo: de ancho fijo solo en lugar de una de ancho fijo.
    private static func recambio(_ nombre: String, puntos: Double) -> NSFont {
        nombre.contains("Mono") || nombre.contains("VT323")
            ? .monospacedSystemFont(ofSize: puntos, weight: .regular) : .systemFont(ofSize: puntos)
    }
}
