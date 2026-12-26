//
//  EfectosVozTests — Voice Pixel sobre la pestaña Voz
//
//  La pieza solo consume estado y nivel: comprueba que sin nivel no hay
//  señal simulada, que el Bayer es estable y que el micrófono sigue siendo
//  responsabilidad del almacén de Voz.
//

import Foundation
import Testing
@testable import GestorModelos

@Suite("Voice Pixel", .estadoDePruebaPropio)
struct VoicePixelTests {
    @Test("Bayer 4×4 completo y estable")
    func bayer() {
        let valores = RejillaVoz.bayer.flatMap { $0 }
        #expect(valores.count == 16)
        #expect(Set(valores) == Set(0..<16))
        #expect(RejillaVoz.umbral(0, 0) != RejillaVoz.umbral(1, 0))
        #expect(RejillaVoz.paso >= 3.2 && RejillaVoz.paso <= 4)
    }

    @Test("Solo escuchar y hablar tienen señal; pensar no simula voz")
    func estados() {
        #expect(EstadoVozEfecto.escuchando.conSenal)
        #expect(EstadoVozEfecto.hablando.conSenal)
        #expect(!EstadoVozEfecto.pensando.conSenal)
        #expect(!EstadoVozEfecto.inactivo.conSenal)
        #expect(!EstadoVozEfecto.error.conSenal)
        #expect(EstadoVozEfecto.error.etiqueta == "Error")
    }

    @Test("Sin nivel no sube la amplitud; con nivel, ataque rápido y liberación lenta")
    func nivel() {
        let estado = EstadoVoicePixel()
        for _ in 0..<10 { estado.avanzar(nivel: nil) }
        #expect(estado.suavizado == 0)

        let faseInicial = estado.fase
        estado.avanzar(nivel: 1)
        let ataque = estado.suavizado
        #expect(ataque == 0.5)
        estado.avanzar(nivel: 0)
        let liberacion = estado.suavizado
        #expect(liberacion < ataque)
        #expect(liberacion > 0.3)
        #expect(abs(estado.fase - faseInicial - 0.24) < 0.0001)
    }

    @Test("Sin micrófono en la pieza y enganches solo en Voz")
    func enganches() throws {
        let raiz = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let pieza = try String(contentsOf: raiz.appendingPathComponent(
            "Sources/GestorModelos/Visual/Efectos/VoicePixel.swift"), encoding: .utf8)
        #expect(!pieza.contains("AVAudioEngine"))
        #expect(!pieza.contains("installTap"))
        #expect(!pieza.contains("AVAudioRecorder"))
        let grabar = try String(contentsOf: raiz.appendingPathComponent(
            "Sources/GestorModelos/Voz/VistaEstudioVoz.swift"), encoding: .utf8)
        #expect(grabar.contains("nivelEnVivo: { [almacen] in almacen.nivelGrabacion() }"))
        let resultado = try String(contentsOf: raiz.appendingPathComponent(
            "Sources/GestorModelos/Voz/VistaEstudioVoz+Resultado.swift"), encoding: .utf8)
        // El resultado de voz usa el lienzo común de las ocho modalidades (`LienzoCreacion`).
        #expect(resultado.contains("LienzoCreacion(modalidad: .voz,"))
        let lienzo = try String(contentsOf: raiz.appendingPathComponent(
            "Sources/GestorModelos/Estudio/EstadosLienzoEstudio.swift"), encoding: .utf8)
        #expect(lienzo.contains("AvanceEnLienzo(avance: avance, modalidad: modalidad, parar: parar)"))
        #expect(lienzo.contains("if modalidad == .voz"))
        #expect(lienzo.contains("VoicePixel(estado: .pensando, nivel: nil"))
        #expect(lienzo.contains("} else {\n                    OrbesPensamiento(activo: true)"))
    }

    @Test("Las fases reales de la voz se convierten al estado visual correcto")
    func fasesReales() {
        #expect(EstadoVozEfecto.desde(fase: "escuchando") == .escuchando)
        #expect(EstadoVozEfecto.desde(fase: "iniciando") == .escuchando)
        #expect(EstadoVozEfecto.desde(fase: "procesando") == .pensando)
        #expect(EstadoVozEfecto.desde(fase: "hablando") == .hablando)
        #expect(EstadoVozEfecto.desde(fase: "aplazado") == .error)
        #expect(EstadoVozEfecto.desde(fase: "parado") == .inactivo)
    }

    @Test("El puente publica nivel de entrada, salida y fase sin retener el servicio")
    func puente() {
        let indicador = IndicadorVoicePixel()
        #expect(indicador.fase == "parado")
        indicador.actualizar(nivelEntrada: 0.58, nivelSalida: 0.43, fase: "hablando")
        #expect(indicador.fase == "hablando")
        #expect(indicador.nivelEntrada == 0.58)
        #expect(indicador.nivelSalida == 0.43)
    }

    @Test("La vista de tiempo real usa el indicador con niveles reales")
    func engancheTiempoReal() throws {
        let raiz = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let vista = try String(contentsOf: raiz.appendingPathComponent(
            "Sources/GestorModelos/VozTiempoReal/VistaVozTiempoReal.swift"), encoding: .utf8)
        let puente = try String(contentsOf: raiz.appendingPathComponent(
            "Sources/GestorModelos/Visual/Efectos/IndicadorVoicePixel.swift"), encoding: .utf8)
        #expect(vista.contains("VoicePixelReal()"))
        #expect(puente.contains("tiempoReal.enganche = indicador"))
    }
}
