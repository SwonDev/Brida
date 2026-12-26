//
//  TranscripcionSTT.swift — transcripción final de un trabajo STT
//
//  El backend entrega solo lo que tiene: texto, y opcionalmente idioma y
//  segmentos con marcas de tiempo. Nunca se inventa un idioma ni un hablante
//  que no venga en el archivo. `.srt`/`.vtt` solo se generan cuando hay
//  segmentos con tiempos reales; sin ellos solo se permite `.txt`.
//

import Foundation

/// Segmento de una transcripción con marcas de tiempo. Solo existe cuando el
/// backend lo entrega; `hablante` es `nil` si no hubo diarización.
public struct SegmentoTranscripcion: Codable, Sendable, Equatable {
    /// Segundos desde el inicio del audio.
    public let inicio: Double
    /// Segundos hasta donde termina el segmento.
    public let fin: Double
    /// Texto de este segmento.
    public let texto: String
    /// Nombre del hablante si el backend dio diarización; `nil` en caso contrario.
    public let hablante: String?

    public init(inicio: Double, fin: Double, texto: String, hablante: String? = nil) {
        self.inicio = inicio
        self.fin = fin
        self.texto = texto
        self.hablante = hablante
    }
}

/// Transcripción final de un trabajo STT: texto completo, idioma y segmentos
/// opcionales. Solo lee archivos locales; nunca escribe en el estado.
public struct TranscripcionSTT: Sendable {
    public let texto: String
    public let idioma: String?
    public let segmentos: [SegmentoTranscripcion]

    /// Verdadero solo si el backend entregó segmentos con tiempos reales.
    public var tieneTiempos: Bool { !segmentos.isEmpty }

    public init(texto: String, idioma: String? = nil, segmentos: [SegmentoTranscripcion] = []) {
        self.texto = texto
        self.idioma = idioma
        self.segmentos = segmentos
    }

    /// Lee un archivo de transcripción local (`.txt` o `.json`). Devuelve `nil`
    /// si el archivo no existe o no se puede leer. En `.txt` todo el contenido
    /// es texto; en `.json` se extrae texto, idioma y segmentos cuando el
    /// backend los entrega.
    public static func leer(_ url: URL) -> TranscripcionSTT? {
        guard let datos = try? Data(contentsOf: url), datos.count < 4 * 1024 * 1024 else { return nil }
        let ext = url.pathExtension.lowercased()
        if ext == "json" {
            if let json = try? JSONSerialization.jsonObject(with: datos) as? [String: Any] {
                return parse(json: json)
            }
            // JSON inválido: se cae al texto plano.
        }
        let texto = String(data: datos, encoding: .utf8) ?? ""
        return TranscripcionSTT(texto: texto)
    }

    /// Texto exportado como `.txt`: el texto tal cual, conservando UTF-8.
    public func exportarTxt() -> String {
        texto
    }

    /// Exporta como `.srt`. Solo si hay segmentos con tiempos reales; en caso
    /// contrario devuelve `nil` (la vista no ofrece este formato).
    public func exportarSrt() -> String? {
        guard tieneTiempos else { return nil }
        var lines: [String] = []
        for (i, segmento) in segmentos.enumerated() {
            lines.append(String(i + 1))
            lines.append("\(srtTiempo(segmento.inicio)) --> \(srtTiempo(segmento.fin))")
            lines.append(segmento.texto)
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }

    /// Exporta como `.vtt`. Solo si hay segmentos con tiempos reales; en caso
    /// contrario devuelve `nil` (la vista no ofrece este formato).
    public func exportarVtt() -> String? {
        guard tieneTiempos else { return nil }
        var lines: [String] = ["WEBVTT", ""]
        for segmento in segmentos {
            lines.append("\(vttTiempo(segmento.inicio)) --> \(vttTiempo(segmento.fin))")
            lines.append(segmento.texto)
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }

    /// Serializa la transcripción completa (texto, idioma y segmentos) como
    /// JSON. Se usa para «Guardar» en archivos `.json`, conservando la
    /// estructura entregada por el backend.
    public func exportarJson() -> String {
        struct Payload: Encodable {
            let texto: String
            let idioma: String?
            let segmentos: [SegmentoTranscripcion]
        }
        guard let data = try? JSONEncoder().encode(Payload(texto: texto, idioma: idioma, segmentos: segmentos)) else {
            return exportarTxt()
        }
        return String(data: data, encoding: .utf8) ?? exportarTxt()
    }

    // MARK: - Deserialización del JSON del backend

    private static func parse(json: [String: Any]) -> TranscripcionSTT {
        var texto: String?
        var idioma: String?
        var segmentos: [SegmentoTranscripcion] = []

        if let t = json["texto"] as? String { texto = t }
        if let l = json["idioma"] as? String { idioma = l }
        if let lista = json["segmentos"] as? [[String: Any]] {
            for item in lista {
                guard let inicio = item["inicio"] as? Double,
                      let fin = item["fin"] as? Double,
                      let texto = item["texto"] as? String else { continue }
                let hablante = item["hablante"] as? String
                segmentos.append(SegmentoTranscripcion(inicio: inicio, fin: fin, texto: texto, hablante: hablante))
            }
        }

        // Si no hay texto completo pero sí segmentos, se reconstruye.
        let textoFinal = texto ?? segmentos.map(\.texto).joined(separator: " ")
        return TranscripcionSTT(texto: textoFinal, idioma: idioma, segmentos: segmentos)
    }

    // MARK: - Formatos de tiempo

    /// `HH:MM:SS,mmm` (SRT).
    private func srtTiempo(_ segundos: Double) -> String {
        let total = Int((segundos * 1000).rounded())
        let ms = total % 1000
        let secs = (total / 1000) % 60
        let mins = (total / 60_000) % 60
        let hrs = total / 3_600_000
        return String(format: "%02d:%02d:%02d,%03d", hrs, mins, secs, ms)
    }

    /// `HH:MM:SS.mmm` (VTT).
    private func vttTiempo(_ segundos: Double) -> String {
        let total = Int((segundos * 1000).rounded())
        let ms = total % 1000
        let secs = (total / 1000) % 60
        let mins = (total / 60_000) % 60
        let hrs = total / 3_600_000
        return String(format: "%02d:%02d:%02d.%03d", hrs, mins, secs, ms)
    }
}
