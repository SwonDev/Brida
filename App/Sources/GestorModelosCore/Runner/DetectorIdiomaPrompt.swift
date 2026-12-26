import Foundation
import NaturalLanguage

/// Identifica el idioma de prompts cortos usando las hipótesis del reconocedor de Apple.
public enum DetectorIdiomaPrompt {
    public static let umbral = 0.30

    public static func detectar(_ texto: String) -> (codigo: String, confianza: Double)? {
        let limpio = texto.trimmingCharacters(in: .whitespacesAndNewlines)
        guard limpio.count >= 2 else { return nil }
        let reconocedor = NLLanguageRecognizer()
        // Los prompts visuales suelen ser fragmentos de 2–4 palabras. Sin restringir
        // candidatos, NaturalLanguage confunde español breve con portugués y algunas
        // etiquetas inglesas con indonesio/croata; este flujo solo necesita distinguir
        // español de inglés para decidir si debe traducir.
        reconocedor.languageConstraints = [.spanish, .english]
        reconocedor.processString(limpio)
        let hipotesis = reconocedor.languageHypotheses(withMaximum: 5)
        guard let (idioma, confianza) = hipotesis.max(by: { $0.value < $1.value }),
              confianza >= umbral else { return nil }
        return (idioma.rawValue, confianza)
    }

    public static func esIngles(_ texto: String) -> Bool {
        detectar(texto)?.codigo == NLLanguage.english.rawValue
    }

    /// Una respuesta como «the» o «red» no contiene información suficiente para ser una traducción.
    public static func traduccionValida(_ texto: String) -> Bool {
        guard esIngles(texto) else { return false }
        let funcion = Set(["the", "and", "for", "with", "from", "this", "that", "are", "was", "were",
                           "has", "have", "had", "you", "your", "its", "his", "her", "a", "an", "of",
                           "to", "in", "on", "at", "by", "or", "as"])
        let palabras = texto.lowercased().split { !$0.isLetter }
        return palabras.filter { $0.count >= 3 && !funcion.contains(String($0)) }.count >= 2
    }
}
