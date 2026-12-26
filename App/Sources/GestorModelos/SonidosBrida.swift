//
//  SonidosBrida.swift — sonidos de interfaz opcionales
//
//  Cuatro eventos, cuatro archivos AIFF cortos, un reproductor precargado.
//  Apagado por defecto, sin sonido en hover y subordinado a la preferencia
//  del sistema «Reproducir efectos de sonido de la interfaz».
//

import AVFoundation
import Foundation

enum EventoSonido: String, Sendable, CaseIterable, Identifiable {
    case descargaTerminada, error, benchmarkTerminado, copiado

    var id: String { rawValue }

    var archivo: String {
        switch self {
        case .descargaTerminada: return "descarga-terminada"
        case .error: return "error"
        case .benchmarkTerminado: return "benchmark-terminado"
        case .copiado: return "copiado"
        }
    }
}

enum SonidosBrida {
    /// Preferencia de la app: apagada por defecto.
    static let clavePreferencia = "sonidosInterfaz"
    /// Preferencia del sistema: solo se lee, nunca se escribe.
    static let claveSistema = "com.apple.sound.uiaudio.enabled"

    /// Un valor ausente significa que el sistema permite el sonido.
    static func habilitadoPorSistema(_ valor: Any?) -> Bool {
        switch valor {
        case let numero as NSNumber: return numero.boolValue
        case let texto as String: return texto == "1" || texto.lowercased() == "true"
        case let flag as Bool: return flag
        default: return true
        }
    }

    static var sistemaHabilitado: Bool {
        let valor = UserDefaults.standard.object(forKey: claveSistema)
            ?? UserDefaults.standard.persistentDomain(forName: UserDefaults.globalDomain)?[claveSistema]
        return habilitadoPorSistema(valor)
    }

    static func debeSonar(activado: Bool, sistemaHabilitado: Bool) -> Bool {
        activado && sistemaHabilitado
    }

    static func debeSonar(activado: Bool) -> Bool {
        debeSonar(activado: activado, sistemaHabilitado: Self.sistemaHabilitado)
    }
}

/// Un `AVAudioPlayer` por evento, creado la primera vez y reutilizado.
@MainActor
final class ReproductorSonidos {
    static let compartido = ReproductorSonidos()

    private var jugadores: [EventoSonido: AVAudioPlayer] = [:]

    func reproducir(_ evento: EventoSonido) {
        guard SonidosBrida.debeSonar(activado: UserDefaults.standard.bool(forKey: SonidosBrida.clavePreferencia))
        else { return }
        guard let jugador = jugador(para: evento) else { return }
        jugador.currentTime = 0
        jugador.play()
    }

    private func jugador(para evento: EventoSonido) -> AVAudioPlayer? {
        if let existente = jugadores[evento] { return existente }
        guard let url = RecursosBrida.url("Sonidos/\(evento.archivo).aiff"),
              let nuevo = try? AVAudioPlayer(contentsOf: url) else { return nil }
        jugadores[evento] = nuevo
        return nuevo
    }
}
