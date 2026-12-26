//
//  TranscripcionTests.swift — transcripción STT: parse, exportación y corrección
//
//  Verifica que el DTO lee .txt y .json (solo lo que el backend entrega),
//  exporta .txt siempre y .srt/.vtt solo con tiempos, y que la corrección
//  no muta el archivo original hasta que se escribe.
//

import Foundation
import AVFoundation
import GestorModelosCore
@testable import GestorModelos
import Testing

@Suite("Transcripción STT", .estadoDePruebaPropio)
struct TranscripcionTests {
    /// Escribe `contenido` en un archivo temporal único y devuelve su ruta.
    private func archivoTemporaneo(_ contenido: String, extensionArchivo: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(UUID().uuidString).\(extensionArchivo)")
        try contenido.write(toFile: url.path, atomically: true, encoding: .utf8)
        return url
    }

    @Test("Lee un .txt como texto plano sin idioma ni segmentos")
    func textoPlano() throws {
        let url = try archivoTemporaneo("Hola mundo", extensionArchivo: "txt")
        defer { try? FileManager.default.removeItem(atPath: url.path) }
        let transcripcion = try #require(TranscripcionSTT.leer(url))
        #expect(transcripcion.texto == "Hola mundo")
        #expect(transcripcion.idioma == nil)
        #expect(transcripcion.segmentos.isEmpty)
        #expect(!transcripcion.tieneTiempos)
    }

    @Test("Lee un .json con texto, idioma y segmentos (incluye hablante)")
    func jsonConCampos() throws {
        let json = """
        {
          "texto": "Hola mundo, cómo estás",
          "idioma": "es",
          "segmentos": [
            {"inicio": 0.0, "fin": 1.5, "texto": "Hola mundo"},
            {"inicio": 1.5, "fin": 3.0, "texto": "cómo estás", "hablante": "A"}
          ]
        }
        """
        let url = try archivoTemporaneo(json, extensionArchivo: "json")
        defer { try? FileManager.default.removeItem(atPath: url.path) }
        let transcripcion = try #require(TranscripcionSTT.leer(url))
        #expect(transcripcion.texto == "Hola mundo, cómo estás")
        #expect(transcripcion.idioma == "es")
        #expect(transcripcion.segmentos.count == 2)
        #expect(transcripcion.segmentos[1].hablante == "A")
        #expect(transcripcion.segmentos[0].hablante == nil)
        #expect(transcripcion.tieneTiempos)
    }

    @Test("Sin texto completo se reconstruye desde los segmentos y no se inventa idioma")
    func reconstruyeDesdeSegmentos() throws {
        let json = """
        {
          "segmentos": [
            {"inicio": 0.0, "fin": 1.0, "texto": "Uno"},
            {"inicio": 1.0, "fin": 2.0, "texto": "Dos"}
          ]
        }
        """
        let url = try archivoTemporaneo(json, extensionArchivo: "json")
        defer { try? FileManager.default.removeItem(atPath: url.path) }
        let transcripcion = try #require(TranscripcionSTT.leer(url))
        #expect(transcripcion.texto == "Uno Dos")
        #expect(transcripcion.idioma == nil)
    }

    @Test("JSON inválido cae a texto plano")
    func jsonInvalido() throws {
        let url = try archivoTemporaneo("{ no es json válido", extensionArchivo: "json")
        defer { try? FileManager.default.removeItem(atPath: url.path) }
        let transcripcion = try #require(TranscripcionSTT.leer(url))
        #expect(transcripcion.texto == "{ no es json válido")
        #expect(transcripcion.segmentos.isEmpty)
    }

    @Test("exportarTxt conserva caracteres UTF-8 y tildes")
    func exportarTxtUTF8() {
        let transcripcion = TranscripcionSTT(texto: "Café naïve ñandú — ¿verdad?", idioma: "es")
        #expect(transcripcion.exportarTxt() == "Café naïve ñandú — ¿verdad?")
    }

    @Test("exportarSrt usa HH:MM:SS,mmm y numera los segmentos")
    func exportarSrt() {
        let transcripcion = TranscripcionSTT(
            texto: "Uno dos",
            segmentos: [
                SegmentoTranscripcion(inicio: 0, fin: 1.5, texto: "Uno"),
                SegmentoTranscripcion(inicio: 1.5, fin: 3.0, texto: "dos")
            ]
        )
        #expect(transcripcion.exportarSrt() ==
            "1\n00:00:00,000 --> 00:00:01,500\nUno\n\n2\n00:00:01,500 --> 00:00:03,000\ndos\n")
    }

    @Test("exportarSrt y exportarVtt son nil sin tiempos reales")
    func exportarSinTiempos() {
        let transcripcion = TranscripcionSTT(texto: "Sin tiempos", idioma: "es")
        #expect(transcripcion.exportarSrt() == nil)
        #expect(transcripcion.exportarVtt() == nil)
    }

    @Test("exportarVtt usa HH:MM:SS.mmm y el encabezado WEBVTT")
    func exportarVtt() {
        let transcripcion = TranscripcionSTT(
            texto: "Uno",
            segmentos: [SegmentoTranscripcion(inicio: 0, fin: 1.5, texto: "Uno")]
        )
        #expect(transcripcion.exportarVtt() == "WEBVTT\n\n00:00:00.000 --> 00:00:01.500\nUno\n")
    }

    @Test("exportarJson conserva texto, idioma y segmentos y se relee igual")
    func exportarJsonRonda() throws {
        let transcripcion = TranscripcionSTT(
            texto: "Hola",
            idioma: "es",
            segmentos: [SegmentoTranscripcion(inicio: 0, fin: 1, texto: "Hola")]
        )
        let url = try archivoTemporaneo(transcripcion.exportarJson(), extensionArchivo: "json")
        defer { try? FileManager.default.removeItem(atPath: url.path) }
        let otra = try #require(TranscripcionSTT.leer(url))
        #expect(otra.texto == "Hola")
        #expect(otra.idioma == "es")
        #expect(otra.segmentos == transcripcion.segmentos)
    }

    @Test("Leer no muta el archivo; escribir la copia es lo único que lo actualiza")
    func leerNoMuta() throws {
        let original = "Texto original"
        let url = try archivoTemporaneo(original, extensionArchivo: "txt")
        defer { try? FileManager.default.removeItem(atPath: url.path) }
        // Leer la transcripción no modifica el archivo en disco.
        _ = TranscripcionSTT.leer(url)
        #expect(try String(contentsOf: url, encoding: .utf8) == original)
        // La corrección vive en una copia; al escribirse (Guardar) sí se actualiza.
        let corregido = TranscripcionSTT(texto: "Texto corregido", idioma: nil, segmentos: [])
        try corregido.exportarTxt().write(to: url, atomically: true, encoding: .utf8)
        #expect(try String(contentsOf: url, encoding: .utf8) == "Texto corregido")
    }

    @MainActor
    @Test("buscar sin elemento cargado no cambia la posición")
    func buscarSinElemento() {
        let motor = MotorAudioLocal()
        motor.buscar(1.5)
        #expect(motor.tiempo == 0)
    }

    @MainActor
    @Test("buscar posiciona el reproductor en el segmento elegido")
    func buscarPosiciona() throws {
        guard let url = Bundle.module.url(forResource: "voz_muestra", withExtension: "wav") else {
            throw FixtureError.faltaFixture("voz_muestra.wav")
        }
        let motor = MotorAudioLocal()
        motor.cargar(url)
        motor.buscar(1.5)
        #expect(motor.tiempo == 1.5)
    }

    @MainActor
    @Test("buscar conserva la precisión subsegundo de la transcripción")
    func tiempoDeBusquedaConservaFraccion() {
        let destino = MotorAudioLocal.tiempoDeBusqueda(1.5)
        #expect(destino.seconds == 1.5)
    }
}
