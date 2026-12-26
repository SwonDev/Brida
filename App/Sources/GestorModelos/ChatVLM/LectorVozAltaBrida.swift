//
//  LectorVozAltaBrida.swift — citar y leer en voz alta lo que se elige en una respuesta del chat
//
//  La cita entra en el cuadro como texto citado («> …») para escribir encima; la lectura usa las voces
//  del Mac que ya emplea el Estudio. Nada de esto toca la conversación: solo el borrador o el altavoz.
//

import AVFoundation
import GestorModelosCore
import Observation
import SwiftUI

/// Cómo entra una selección en el cuadro de escribir.
enum CitaChatVLM {
    /// Cada línea de lo seleccionado va citada con «> »; los extremos en blanco no se citan.
    static func cita(_ seleccion: String) -> String {
        let limpio = seleccion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !limpio.isEmpty else { return "" }
        return limpio.components(separatedBy: .newlines).map { linea in
            linea.trimmingCharacters(in: .whitespaces).isEmpty ? ">" : "> \(linea)"
        }.joined(separator: "\n")
    }

    /// Añade la cita al borrador separada por una línea en blanco; si el borrador está vacío, queda sola.
    static func insertar(_ cita: String, en borrador: String) -> String {
        guard !cita.isEmpty else { return borrador }
        let previo = borrador.trimmingCharacters(in: .whitespacesAndNewlines)
        return previo.isEmpty ? cita : previo + "\n\n" + cita
    }
}

/// Lo que se dice de una respuesta: su texto, con el mismo análisis con el que se pinta, sin marcas de Markdown.
enum TextoVozAltaBrida {
    static func plano(_ markdown: String) -> String {
        dicho(AnalizadorMarkdownChatVLM.bloques(markdown)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Cada bloque en su línea: el sintetizador hace una pausa en el salto.
    private static func dicho(_ bloques: [BloqueMarkdownChatVLM]) -> String {
        bloques.map(dicho).filter { !$0.isEmpty }.joined(separator: "\n")
    }

    private static func dicho(_ bloque: BloqueMarkdownChatVLM) -> String {
        switch bloque {
        case .parrafo(let texto), .encabezado(_, let texto): frase(texto)
        case .lista(let lista):
            lista.elementos.enumerated().map { posicion, elemento in
                (lista.inicio.map { "\($0 + posicion). " } ?? "") + dicho(elemento.bloques)
            }.joined(separator: "\n")
        case .tabla(let encabezados, _, let filas):
            ([encabezados] + filas).map { $0.map(frase).filter { !$0.isEmpty }.joined(separator: ", ") }.joined(separator: "\n")
        case .cita(let dentro): dicho(dentro)
        case .codigo(_, let contenido): contenido
        case .formula(let formula): formula
        case .regla: ""
        }
    }

    private static func frase(_ texto: String) -> String {
        let opciones = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return FormulasEnLinea.separar(texto).map { tramo in
            guard !tramo.esFormula else { return tramo.texto }
            do {
                return String(try AttributedString(markdown: tramo.texto, options: opciones).characters)
            } catch {
                return tramo.texto   // no era Markdown: se lee tal cual
            }
        }.joined()
    }
}

/// Lo que el lector necesita de un sintetizador de voz: hablar y callar. Se inyecta para probar sin sonido real.
protocol SintetizadorVozAltaBrida: AnyObject {
    var alTerminar: (() -> Void)? { get set }
    func decir(_ texto: String, idioma: String)
    func callar()
}

/// Sintetizador del sistema con las voces del Mac.
final class SintetizadorVozAltaMac: NSObject, SintetizadorVozAltaBrida, AVSpeechSynthesizerDelegate {
    private let sintetizador = AVSpeechSynthesizer()
    var alTerminar: (() -> Void)?

    override init() {
        super.init()
        sintetizador.delegate = self
    }

    func decir(_ texto: String, idioma: String) {
        let frase = AVSpeechUtterance(string: texto)
        frase.voice = AVSpeechSynthesisVoice(language: idioma)
        sintetizador.speak(frase)
    }

    func callar() {
        sintetizador.delegate = nil
        sintetizador.stopSpeaking(at: .immediate)
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in self?.alTerminar?() }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in self?.alTerminar?() }
    }
}

/// Lee en voz alta un texto con la voz del Mac del idioma de la app. Solo hay una lectura a la vez y se sabe de quién es.
@Observable
@MainActor
final class LectorVozAltaBrida {
    private(set) var leyendo = false
    /// De qué mensaje es la lectura actual; `nil` si es una selección suelta.
    private(set) var leyendoID: UUID?
    @ObservationIgnored private let fabrica: () -> any SintetizadorVozAltaBrida
    @ObservationIgnored private var sintetizador: (any SintetizadorVozAltaBrida)?

    init(fabrica: @escaping () -> any SintetizadorVozAltaBrida = { SintetizadorVozAltaMac() }) {
        self.fabrica = fabrica
    }

    /// Empieza a leer el texto sin las marcas de Markdown; una lectura anterior se corta. Sin texto no hace nada.
    /// Dice si ha empezado.
    @discardableResult
    func leer(_ texto: String, id: UUID? = nil) -> Bool {
        let limpio = TextoVozAltaBrida.plano(texto)
        guard !limpio.isEmpty else { return false }
        detener()
        let sintetizador = fabrica()
        let identidad = ObjectIdentifier(sintetizador)
        sintetizador.alTerminar = { [weak self] in
            guard let self, let actual = self.sintetizador, ObjectIdentifier(actual) == identidad else { return }
            self.sintetizador = nil
            self.leyendo = false
            self.leyendoID = nil
        }
        self.sintetizador = sintetizador
        leyendo = true
        leyendoID = id
        let idioma = IdiomaApp.codigoCatalogo(for: IdiomaApp.localeActiva)
        sintetizador.decir(limpio, idioma: VozDelMac.idiomaPreferido(app: idioma))
        return true
    }

    func detener() {
        sintetizador?.alTerminar = nil
        sintetizador?.callar()
        sintetizador = nil
        leyendo = false
        leyendoID = nil
    }

    func estaLeyendo(_ id: UUID) -> Bool { leyendo && leyendoID == id }
}

/// Alterna lectura y parada en el chat, distinguiendo qué mensaje se lee y avisando a VoiceOver de las dos cosas.
@Observable
@MainActor
final class ControlLecturaVozAltaChat {
    let lector: LectorVozAltaBrida
    @ObservationIgnored private let anunciar: (String) -> Void

    init(lector: LectorVozAltaBrida = LectorVozAltaBrida(),
         anunciar: @escaping (String) -> Void = { AccessibilityNotification.Announcement($0).post() }) {
        self.lector = lector
        self.anunciar = anunciar
    }

    var leyendo: Bool { lector.leyendo }

    func estaLeyendo(mensaje id: UUID) -> Bool { lector.estaLeyendo(id) }

    /// El botón de un mensaje: si ya se lee ese, lo para; si se lee otro, pasa a este.
    func alternar(_ texto: String, mensaje id: UUID) {
        if lector.estaLeyendo(id) { detener() } else { leer(texto, mensaje: id) }
    }

    /// Lee un mensaje, o una selección suelta si no se dice cuál, en lugar de lo que se estuviera leyendo.
    func leer(_ texto: String, mensaje id: UUID? = nil) {
        if lector.leer(texto, id: id) { anunciar(TextosZona02a.t("chat.leer.anuncio")) }
    }

    /// Para la lectura en curso y lo dice a VoiceOver; si no leía nada, no anuncia nada.
    func detener() {
        guard lector.leyendo else { return }
        lector.detener()
        anunciar(TextosZona02a.t("chat.leer.parada"))
    }
}
