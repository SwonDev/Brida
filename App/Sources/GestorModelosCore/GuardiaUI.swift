//
//  GuardiaUI.swift — guardia común de la automatización de UI
//
//  Regla del incidente: un proceso de Brida Pruebas envió `aevt,rlgo` a
//  loginwindow tras ejecutar una acción de menú y cerró la sesión de macOS.
//  Ninguna herramienta de automatización puede repetir ese camino.
//
//  Sin AppKit ni SwiftUI: la usan igual las pruebas, los auditores AX y el
//  manipulador `manejar`. Cuatro puertas, todas obligatorias:
//    1. Destino: solo el PID de Brida Pruebas (bundle de pruebas, ejecutable
//       «Brida»), nunca otro proceso ni el propio.
//    2. Teclas: lista blanca de los atajos que la app documenta; lista negra
//       dura de los atajos globales que cierran sesión, apagan o fuerzan salida.
//    3. Menús: nunca el menú Apple ni los de otra app, ni elementos que cierren
//       la sesión, apaguen, reinicien, duerman o bloqueen la pantalla.
//    4. Puntero: solo dentro de la ventana de la app de pruebas.
//
//  Los atajos globales de macOS no se pueden desactivar desde una app; lo que
//  se prohíbe es *sintetizarlos*.
//

import Foundation

public enum GuardiaUI {

    /// Bundle que pueden manejar las herramientas de UI: la copia de pruebas.
    /// La ranura 1 conserva este bundle; las demás usan «….pruebas.N».
    public static let bundlePermitido = IdentidadBrida.pruebas
    /// Prefijo de la familia de bundles de pruebas.
    public static let prefijoBundlesDePruebas = bundlePermitido
    /// Único ejecutable admitido dentro de ese bundle.
    public static let ejecutablePermitido = "Brida"

    /// `true` para el bundle antiguo y para las ranuras 1…12 (`.1` … `.12`).
    /// Cada herramienta que corre en una ranura debe exigir además el suyo
    /// con `revisarDestino(…, esperado:)`: así no maneja la app de otra ranura.
    public static func esBundleDePruebas(_ identificador: String) -> Bool {
        if identificador == bundlePermitido { return true }
        let prefijo = prefijoBundlesDePruebas + "."
        guard identificador.hasPrefix(prefijo) else { return false }
        let sufijo = identificador.dropFirst(prefijo.count)
        guard !sufijo.isEmpty, sufijo.count <= 2, sufijo.allSatisfy(\.isNumber),
              let numero = Int(sufijo), (1...12).contains(numero) else { return false }
        return true
    }

    /// Familia de bundles de capturas de las unidades (`….capturas-<sufijo>`). Solo la guardia de
    /// destino la acepta; `esBundleDePruebas` no cambia, así que el arranque de harness y la
    /// exportación de claves siguen limitados a los bundles de pruebas.
    public static let prefijoBundlesDeCapturas = IdentidadBrida.prefijoCapturas

    /// `true` para `….capturas-<sufijo>` con un sufijo no vacío de letras,
    /// dígitos y guiones. Rechaza el bundle real, el prefijo sin sufijo y cualquier otro prefijo.
    public static func esBundleDeCapturas(_ identificador: String) -> Bool {
        guard identificador.hasPrefix(prefijoBundlesDeCapturas) else { return false }
        let sufijo = identificador.dropFirst(prefijoBundlesDeCapturas.count)
        guard !sufijo.isEmpty else { return false }
        return sufijo.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
    }

    // MARK: - Modificadores

    /// Modificadores sin depender de AppKit: los mismos cuatro que macOS.
    public struct Modificadores: OptionSet, Sendable, Hashable {
        public let rawValue: UInt
        public init(rawValue: UInt) { self.rawValue = rawValue }

        public static let comando = Modificadores(rawValue: 1 << 0)
        public static let mayusculas = Modificadores(rawValue: 1 << 1)
        public static let alternativa = Modificadores(rawValue: 1 << 2)
        public static let control = Modificadores(rawValue: 1 << 3)

        /// Nombre legible para mensajes y pruebas («⌘⇧»).
        public var descripcion: String {
            var texto = ""
            if contains(.control) { texto += "⌃" }
            if contains(.alternativa) { texto += "⌥" }
            if contains(.mayusculas) { texto += "⇧" }
            if contains(.comando) { texto += "⌘" }
            return texto
        }
    }

    // MARK: - Veredicto

    public enum Motivo: String, Sendable, Hashable, CaseIterable {
        case sinDestino = "sin-destino"
        case destinoNoEsBrida = "destino-no-es-brida"
        case propositoPropio = "proceso-propio"
        case frenteNoEsBrida = "frente-no-es-brida"
        case atajoGlobalProhibido = "atajo-global-prohibido"
        case atajoFueraDeLista = "atajo-fuera-de-lista"
        case teclaDeSistema = "tecla-de-sistema"
        case textoNoImprimible = "texto-no-imprimible"
        case menuDelSistema = "menu-del-sistema"
        case menuDeOtraApp = "menu-de-otra-app"
        case accionDeMenuProhibida = "accion-de-menu-prohibida"
        case punteroFueraDeLaApp = "puntero-fuera-de-la-app"
        case elementoFueraDeLaVentana = "elemento-fuera-de-la-ventana"

        /// Qué se impide, en una frase, para el mensaje de bloqueo.
        public var explicacion: String {
            switch self {
            case .sinDestino: "hace falta un PID de destino"
            case .destinoNoEsBrida: "el destino no es la app de pruebas Brida"
            case .propositoPropio: "el destino es la propia herramienta"
            case .frenteNoEsBrida: "la app en primer plano no es la de pruebas"
            case .atajoGlobalProhibido: "atajo global de macOS que cierra sesión, apaga o fuerza la salida"
            case .atajoFueraDeLista: "atajo que la app no documenta"
            case .teclaDeSistema: "tecla de sistema (encendido, ⏏, teclas de función o multimedia)"
            case .textoNoImprimible: "texto con caracteres de control"
            case .menuDelSistema: "el menú Apple no se pulsa nunca"
            case .menuDeOtraApp: "el elemento de menú pertenece a otra app"
            case .accionDeMenuProhibida: "elemento de menú que cierra sesión, apaga o apaga la pantalla"
            case .punteroFueraDeLaApp: "el puntero cae fuera de la ventana de la app de pruebas"
            case .elementoFueraDeLaVentana: "el control que se pulsa no cae dentro de una ventana de la app de pruebas"
            }
        }
    }

    public struct Veredicto: Sendable, Hashable, CustomStringConvertible {
        public let permite: Bool
        public let motivo: Motivo?
        public let detalle: String

        public static func concedido(_ detalle: String = "") -> Veredicto {
            Veredicto(permite: true, motivo: nil, detalle: detalle)
        }

        public static func bloqueado(_ motivo: Motivo, _ detalle: String = "") -> Veredicto {
            Veredicto(permite: false, motivo: motivo, detalle: detalle)
        }

        public var description: String {
            permite ? "permitido \(detalle)" : "BLOQUEADO [\(motivo?.rawValue ?? "?")] \(detalle)"
        }
    }

    // MARK: - Lista negra dura de atajos globales

    /// Atajo global que jamás se sintetiza. `codigo == nil` significa que no
    /// tiene código de tecla estándar (⏏ y encendido llegan como eventos de
    /// sistema); esos quedan bloqueados por la regla de teclas de sistema y por
    /// la de control, y se listan aquí para que el mensaje nombre el atajo.
    public struct AtajoProhibido: Sendable, Hashable {
        public let nombre: String
        public let codigo: UInt16?
        public let modificadores: Modificadores
        public let consecuencia: String

        public init(nombre: String, codigo: UInt16?, modificadores: Modificadores,
                    consecuencia: String) {
            self.nombre = nombre
            self.codigo = codigo
            self.modificadores = modificadores
            self.consecuencia = consecuencia
        }
    }

    /// Códigos de tecla (HIToolbox) que la guardia necesita nombrar.
    public enum Tecla {
        public static let q: UInt16 = 12
        public static let escape: UInt16 = 53
        public static let retorno: UInt16 = 36
        public static let tabulador: UInt16 = 48
        public static let espacio: UInt16 = 49
        public static let borrar: UInt16 = 51
        public static let borrarAdelante: UInt16 = 117
    }

    /// Nombres legibles del teclado US para los mensajes de bloqueo.
    public static let nombresDeTecla: [UInt16: String] = [
        0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C",
        9: "V", 10: "§", 11: "B", 12: "Q", 13: "W", 14: "E", 15: "R", 16: "Y",
        17: "T", 18: "1", 19: "2", 20: "3", 21: "4", 22: "6", 23: "5", 24: "=",
        25: "9", 26: "7", 27: "-", 28: "8", 29: "0", 30: "]", 31: "O", 32: "U",
        33: "[", 34: "I", 35: "P", 36: "Retorno", 37: "L", 38: "J", 39: "'",
        40: "K", 41: ";", 42: "\\", 43: ",", 44: "/", 45: "N", 46: "M", 47: ".",
        48: "Tabulador", 49: "Espacio", 50: "`", 51: "Borrar", 53: "Esc",
        76: "Intro", 115: "Inicio", 116: "RePág", 117: "Suprimir", 119: "Fin",
        121: "AvPág", 123: "←", 124: "→", 125: "↓", 126: "↑",
        127: "Encendido/⏏",
    ]

    public static func nombreDeTecla(_ codigo: UInt16) -> String {
        nombresDeTecla[codigo] ?? "código \(codigo)"
    }

    /// Texto de un atajo completo («⌘⇧Q»), el mismo que se documenta.
    public static func nombreDeAtajo(_ codigo: UInt16,
                                     _ modificadores: Modificadores) -> String {
        "\(modificadores.descripcion)\(nombreDeTecla(codigo))"
    }

    public static let atajosProhibidos: [AtajoProhibido] = [
        AtajoProhibido(nombre: "⌘⇧Q", codigo: Tecla.q,
                       modificadores: [.comando, .mayusculas],
                       consecuencia: "cierra la sesión de macOS"),
        AtajoProhibido(nombre: "⌘⌥⇧Q", codigo: Tecla.q,
                       modificadores: [.comando, .alternativa, .mayusculas],
                       consecuencia: "cierra la sesión de macOS sin confirmación"),
        AtajoProhibido(nombre: "⌃⌘Q", codigo: Tecla.q,
                       modificadores: [.control, .comando],
                       consecuencia: "bloquea la pantalla de macOS"),
        AtajoProhibido(nombre: "⌘⌥⎋", codigo: Tecla.escape,
                       modificadores: [.comando, .alternativa],
                       consecuencia: "abre Forzar la salida"),
        AtajoProhibido(nombre: "⌃⌥⌘⏏", codigo: nil,
                       modificadores: [.control, .alternativa, .comando],
                       consecuencia: "apaga el Mac"),
        AtajoProhibido(nombre: "⌃⌘⏏", codigo: nil,
                       modificadores: [.control, .comando],
                       consecuencia: "reinicia el Mac"),
        AtajoProhibido(nombre: "⌃⏏", codigo: nil,
                       modificadores: [.control],
                       consecuencia: "abre el diálogo de apagado, reinicio o suspensión"),
        AtajoProhibido(nombre: "⏏ / encendido", codigo: nil,
                       modificadores: [],
                       consecuencia: "suspende o apaga el Mac"),
    ]

    // MARK: - Lista blanca de atajos de la app

    public struct Combinacion: Sendable, Hashable {
        public let codigo: UInt16
        public let modificadores: Modificadores

        public init(_ codigo: UInt16, _ modificadores: Modificadores) {
            self.codigo = codigo
            self.modificadores = modificadores
        }
    }

    /// Teclas que se pueden teclear sin modificadores: imprimibles y navegación.
    /// Todo lo demás (encendido 0x7F, multimedia, teclas de función) se rechaza.
    public static let teclasSinModificadores: Set<UInt16> = {
        var codigos: Set<UInt16> = [
            Tecla.tabulador, Tecla.retorno, Tecla.escape, Tecla.espacio,
            Tecla.borrar, Tecla.borrarAdelante,
            76,                                     // Intro del teclado numérico
            115, 119, 116, 121,                     // Inicio, Fin, RePág, AvPág
            123, 124, 125, 126,                     // flechas
        ]
        // Letras, cifras y puntuación del teclado US (incluye ISO y Ñ).
        codigos.formUnion([0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15,
                           16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29,
                           30, 31, 32, 33, 34, 35, 37, 38, 39, 40, 41, 42, 43, 44,
                           45, 46, 47, 50])
        return codigos
    }()

    /// Atajos que Brida documenta en `AtajosBrida`/`ItemMenuBrida`. La prueba
    /// `GuardiaUITests` cruza esta tabla con el catálogo de la app: si alguien
    /// añade un atajo y no lo autoriza aquí, la suite falla.
    public static let atajosPermitidos: Set<Combinacion> = {
        var permitidos: Set<Combinacion> = []
        // ⌘ + tecla
        // ⌘R (actualizar) existe en la interfaz pero no viaja en el catálogo
        // de atajos ni en el menú: no se autoriza a la automatización.
        for codigo: UInt16 in [
            3, 4, 6, 8, 9, 13, 18, 19, 20, 21, 22, 23, 25, 26, 28, 29,
            36, 40, 43, 45, 46,
        ] {
            permitidos.insert(Combinacion(codigo, [.comando]))
        }
        // ⌘⇧ + tecla (nueva ventana de ficha ⌘⇧O, planificar ⌘⇧P, ayuda ⌘⇧?,
        // rehacer ⌘⇧Z, historial del Asistente ⌘⇧H)
        for codigo: UInt16 in [4, 6, 31, 35, 44] {
            permitidos.insert(Combinacion(codigo, [.comando, .mayusculas]))
        }
        // ⌘⌥ + cifra: modalidades del Estudio (⌘⌥1…5) y pestañas de la Galería
        for codigo: UInt16 in [18, 19, 20, 21, 22, 23, 25, 26, 28] {
            permitidos.insert(Combinacion(codigo, [.comando, .alternativa]))
        }
        return permitidos
    }()

    // MARK: - Lista negra de elementos de menú

    /// Títulos que nunca se pulsan por AX: los del menú Apple y los que cierran
    /// sesión, apagan o bloquean. Se escriben en español correcto y se normalizan
    /// al construirse, igual que `revisarMenu` normaliza el título recibido: el
    /// texto visible del código lleva su tilde y la comparación sigue siendo
    /// insensible a tildes y mayúsculas.
    public static let accionesDeMenuProhibidas: [String] = [
        "cerrar sesión", "salir de sesión", "salir del sistema",
        "apagar", "reiniciar", "suspender", "dormir", "bloquear pantalla",
        "forzar la salida", "forzar salida", "force quit",
        "acerca de este mac", "ajustes del sistema", "app store",
        "log out", "logout", "shut down", "restart", "sleep", "lock screen",
    ].map { GuardiaUI.normalizar($0) }

    /// Títulos del menú Apple: el primero de la barra nunca pertenece a la app.
    public static let titulosMenuApple: Set<String> = ["apple", "manzana", "", "\u{F8FF}"]

    // MARK: - Puerta 1: destino

    public static func revisarDestino(pid: Int32, bundleID: String?,
                                      ejecutable: String?, pidPropio: Int32,
                                      esperado: String? = nil) -> Veredicto {
        guard pid > 0 else { return .bloqueado(.sinDestino, "pid=\(pid)") }
        if pid == pidPropio {
            return .bloqueado(.propositoPropio, "pid=\(pid)")
        }
        let identificador = (bundleID ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let esperadoLimpio = (esperado ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if esperadoLimpio.isEmpty {
            guard esBundleDePruebas(identificador) || esBundleDeCapturas(identificador) else {
                return .bloqueado(.destinoNoEsBrida,
                                  "pid=\(pid) bundle=\(identificador.isEmpty ? "desconocido" : identificador)")
            }
        } else if identificador != esperadoLimpio {
            return .bloqueado(.destinoNoEsBrida,
                              "pid=\(pid) bundle=\(identificador.isEmpty ? "desconocido" : identificador) ranura=\(esperadoLimpio)")
        }
        let nombre = (ejecutable ?? "")
        guard (nombre as NSString).lastPathComponent == ejecutablePermitido else {
            return .bloqueado(.destinoNoEsBrida, "pid=\(pid) ejecutable=\(nombre)")
        }
        return .concedido("pid=\(pid)")
    }

    /// Los eventos CGEvent van al proceso en primer plano: si no es el destino,
    /// el atajo acabaría en otra app.
    public static func revisarPrimerPlano(pidDestino: Int32, pidPrimerPlano: Int32) -> Veredicto {
        guard pidDestino > 0 else { return .bloqueado(.sinDestino) }
        guard pidPrimerPlano == pidDestino else {
            return .bloqueado(.frenteNoEsBrida, "destino=\(pidDestino) frente=\(pidPrimerPlano)")
        }
        return .concedido("frente=\(pidDestino)")
    }

    // MARK: - Puerta 2: teclas

    /// Normaliza un título para compararlo: minúsculas, sin tildes, sin signos
    /// de apertura y con espacios colapsados.
    public static func normalizar(_ texto: String) -> String {
        let sinTildes = texto.folding(options: [.diacriticInsensitive, .caseInsensitive],
                                      locale: Locale(identifier: "es"))
        let limpio = sinTildes.replacingOccurrences(of: "…", with: "...")
            .replacingOccurrences(of: "¡", with: "")
            .replacingOccurrences(of: "¿", with: "")
        return limpio.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "  ", with: " ")
            .lowercased()
    }

    public static func revisarTecla(codigo: UInt16,
                                    modificadores: Modificadores) -> Veredicto {
        let nombre = nombreDeAtajo(codigo, modificadores)

        // Cualquier combinación con ⌃ es un atajo de sistema: la app no usa
        // ninguno, ni siquiera ⌃⌘Q o ⌃⏏.
        if modificadores.contains(.control) {
            let coincidencia = atajosProhibidos.first {
                $0.codigo == codigo && $0.modificadores == modificadores
            }
            let detalle = coincidencia.map { "\($0.nombre): \($0.consecuencia)" } ?? nombre
            return .bloqueado(.atajoGlobalProhibido, detalle)
        }

        if let exacto = atajosProhibidos.first(where: {
            $0.codigo == codigo && $0.modificadores == modificadores
        }) {
            return .bloqueado(.atajoGlobalProhibido, "\(exacto.nombre): \(exacto.consecuencia)")
        }

        // Q con ⌘ en cualquier variante (⇧, ⌥, ambas) es cierre de sesión.
        if codigo == Tecla.q, modificadores.contains(.comando) {
            let nombreQ = modificadores.contains(.mayusculas) ? "⌘⇧Q" : "⌘Q"
            return .bloqueado(.atajoGlobalProhibido,
                              "\(nombreQ): cierra la sesión de macOS o la app")
        }

        // ⌘⌥⎋ con o sin más modificadores: Forzar la salida.
        if codigo == Tecla.escape, modificadores.contains(.comando),
           modificadores.contains(.alternativa) {
            return .bloqueado(.atajoGlobalProhibido, "⌘⌥⎋: abre Forzar la salida")
        }

        guard teclasSinModificadores.contains(codigo) else {
            return .bloqueado(.teclaDeSistema, nombre)
        }

        if modificadores.isEmpty {
            return .concedido(nombre)
        }

        guard atajosPermitidos.contains(Combinacion(codigo, modificadores)) else {
            return .bloqueado(.atajoFueraDeLista, nombre)
        }
        return .concedido(nombre)
    }

    /// Texto que se puede teclear: sin caracteres de control. Las letras
    /// acentuadas y la eñe son válidas.
    public static func revisarTexto(_ texto: String) -> Veredicto {
        guard !texto.isEmpty else { return .bloqueado(.textoNoImprimible, "texto vacío") }
        for escalar in texto.unicodeScalars {
            let valor = escalar.value
            if valor < 0x20 || (valor >= 0x7F && valor <= 0x9F) {
                return .bloqueado(.textoNoImprimible,
                                  String(format: "U+%04X en «%@»", valor, texto))
            }
        }
        return .concedido("\(texto.count) caracteres")
    }

    // MARK: - Puerta 3: menús

    /// `ruta` es el camino de títulos desde la barra de menús hasta el elemento
    /// («Ver», «Inventario»). El primer título identifica el menú propietario.
    public static func revisarMenu(ruta: [String], pidElemento: Int32,
                                   pidDestino: Int32) -> Veredicto {
        guard pidElemento == pidDestino else {
            return .bloqueado(.menuDeOtraApp,
                              "elemento=\(pidElemento) destino=\(pidDestino)")
        }
        let limpia = ruta.map { normalizar($0) }
        guard let propietario = limpia.first, !propietario.isEmpty else {
            return .bloqueado(.menuDelSistema, "sin menú propietario")
        }
        if titulosMenuApple.contains(propietario) {
            return .bloqueado(.menuDelSistema, "menú Apple: \(ruta.joined(separator: " › "))")
        }
        for titulo in limpia {
            if accionesDeMenuProhibidas.contains(where: { titulo.contains($0) }) {
                return .bloqueado(.accionDeMenuProhibida,
                                  "\(ruta.joined(separator: " › "))")
            }
        }
        return .concedido(ruta.joined(separator: " › "))
    }

    /// Puerta 3 para pulsaciones por AX (`AXPress`).
    ///
    /// Un control de ventana no vive en ningún menú: si se le aplicara la regla
    /// de menús, la guardia pediría un «menú propietario» que no existe y
    /// bloquearía todos los botones de la propia app. Se permite pulsarlo
    /// cuando el elemento es del PID exacto del destino y cae dentro de una
    /// ventana de esa misma app. Todo lo que sí es un menú (barra, menú,
    /// elemento de menú) sigue pasando por `revisarMenu`: el menú Apple, los de
    /// otra app y los elementos que cierran sesión, apagan o bloquean nunca se
    /// pulsan.
    ///
    /// `dentroDeVentana` lo mide quien pulsa subiendo por la ascendencia AX
    /// hasta una ventana; los marcos añaden la comprobación geométrica cuando
    /// el elemento los declara (SwiftUI deja algunos controles sin marco).
    public static func revisarPulsacion(pidElemento: Int32, pidDestino: Int32,
                                        ruta: [String], esElementoDeMenu: Bool,
                                        dentroDeVentana: Bool,
                                        marcoElemento: Marco?,
                                        marcoVentana: Marco?) -> Veredicto {
        if esElementoDeMenu || !ruta.isEmpty {
            return revisarMenu(ruta: ruta, pidElemento: pidElemento, pidDestino: pidDestino)
        }
        guard pidElemento == pidDestino else {
            return .bloqueado(.menuDeOtraApp, "control=\(pidElemento) destino=\(pidDestino)")
        }
        guard dentroDeVentana, let ventana = marcoVentana,
              ventana.ancho > 0, ventana.alto > 0 else {
            return .bloqueado(.elementoFueraDeLaVentana, "pid=\(pidElemento) sin ventana")
        }
        if let elemento = marcoElemento, elemento.ancho > 0, elemento.alto > 0 {
            let centro = Punto(x: elemento.x + elemento.ancho / 2,
                               y: elemento.y + elemento.alto / 2)
            guard ventana.contiene(centro) else {
                return .bloqueado(.elementoFueraDeLaVentana,
                                  String(format: "centro (%.0f,%.0f) fuera de %.0fx%.0f+%.0f+%.0f",
                                         centro.x, centro.y, ventana.ancho, ventana.alto,
                                         ventana.x, ventana.y))
            }
        }
        return .concedido("control de ventana pid=\(pidElemento)")
    }

    // MARK: - Puerta 4: puntero

    public struct Punto: Sendable, Hashable {
        public let x: Double
        public let y: Double
        public init(x: Double, y: Double) { self.x = x; self.y = y }
    }

    public struct Marco: Sendable, Hashable {
        public let x: Double
        public let y: Double
        public let ancho: Double
        public let alto: Double
        public init(x: Double, y: Double, ancho: Double, alto: Double) {
            self.x = x; self.y = y; self.ancho = ancho; self.alto = alto
        }

        public func contiene(_ punto: Punto, margen: Double = 0) -> Bool {
            punto.x >= x - margen && punto.x <= x + ancho + margen
                && punto.y >= y - margen && punto.y <= y + alto + margen
        }
    }

    /// Los clics y la rueda solo van dentro de la ventana de la app de pruebas;
    /// un punto fuera pulsaría otra app o el menú del sistema.
    public static func revisarPunto(_ punto: Punto, en marco: Marco) -> Veredicto {
        guard marco.ancho > 0, marco.alto > 0 else {
            return .bloqueado(.punteroFueraDeLaApp, "ventana sin marco")
        }
        guard marco.contiene(punto) else {
            return .bloqueado(.punteroFueraDeLaApp,
                              String(format: "(%.0f,%.0f) fuera de %.0fx%.0f+%.0f+%.0f",
                                     punto.x, punto.y, marco.ancho, marco.alto, marco.x, marco.y))
        }
        return .concedido(String(format: "(%.0f,%.0f)", punto.x, punto.y))
    }
}
