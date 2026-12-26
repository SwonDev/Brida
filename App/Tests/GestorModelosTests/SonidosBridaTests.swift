//
//  SonidosBridaTests — familia corta, apagada por defecto y sin hover
//

import AVFoundation
import Foundation
import Testing
@testable import GestorModelos

@Suite("Sonidos de interfaz", .estadoDePruebaPropio)
@MainActor
struct SonidosBridaTests {
    private func raiz() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    @Test("Los cuatro AIFF existen y ninguno pasa de 200 ms")
    func familiaCorta() throws {
        let fuentes = raiz().appendingPathComponent("Resources/Sonidos")
        let empaquetados = raiz().appendingPathComponent("Sources/GestorModelos/Resources/Sonidos")
        for evento in EventoSonido.allCases {
            let nombre = "\(evento.archivo).aiff"
            let original = fuentes.appendingPathComponent(nombre)
            let bundle = empaquetados.appendingPathComponent(nombre)
            #expect(FileManager.default.fileExists(atPath: original.path), "falta \(nombre)")
            #expect(FileManager.default.fileExists(atPath: bundle.path), "falta en recursos \(nombre)")
            let reproductor = try AVAudioPlayer(contentsOf: original)
            #expect(reproductor.duration > 0)
            #expect(reproductor.duration <= 0.2, "\(nombre) dura \(reproductor.duration)s")
        }
        #expect(EventoSonido.allCases.map(\.archivo) == [
            "descarga-terminada", "error", "benchmark-terminado", "copiado",
        ])
    }

    @Test("Apagado por defecto y subordinado a la preferencia del sistema")
    func puertasDelSonido() {
        #expect(SonidosBrida.clavePreferencia == "sonidosInterfaz")
        #expect(!SonidosBrida.debeSonar(activado: false, sistemaHabilitado: true))
        #expect(!SonidosBrida.debeSonar(activado: true, sistemaHabilitado: false))
        #expect(SonidosBrida.debeSonar(activado: true, sistemaHabilitado: true))
        #expect(SonidosBrida.habilitadoPorSistema(nil))
        #expect(SonidosBrida.habilitadoPorSistema(NSNumber(value: true)))
        #expect(!SonidosBrida.habilitadoPorSistema(NSNumber(value: false)))
        #expect(!SonidosBrida.habilitadoPorSistema("0"))
        #expect(SonidosBrida.habilitadoPorSistema("1"))
        let defaults = DefaultsDePrueba.nuevo()
        defaults.removeObject(forKey: SonidosBrida.clavePreferencia)
        #expect(!defaults.bool(forKey: SonidosBrida.clavePreferencia))
    }

    @Test("Ningún sonido se dispara desde el hover de las tarjetas")
    func sinSonidoEnHover() throws {
        let raiz = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/GestorModelos")
        let tarjeta = try String(contentsOf: raiz.appendingPathComponent("TarjetaCivitai.swift"), encoding: .utf8)
        #expect(!tarjeta.contains("ReproductorSonidos"))
        #expect(!tarjeta.contains("reproducir("))
    }
}
