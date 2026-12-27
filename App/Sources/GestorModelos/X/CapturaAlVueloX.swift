//
//  CapturaAlVueloX.swift — guarda sola la publicación cuyo enlace se copia en el navegador de X de Brida
//
//  Solo mira el portapapeles mientras ese navegador está a la vista y Brida es la app activa, y solo se queda con lo que se
//  copia en ese momento si es, entero, el enlace de una publicación. Lo que se marca en X llega por el propio navegador
//  (`SelectoresX.gestoMarcador`); el mismo interruptor apaga las dos cosas.
//

import AppKit
import Foundation
import GestorModelosCore
import Observation

@MainActor
@Observable
final class CapturaAlVueloX {
    static let compartida = CapturaAlVueloX()
    static let clave = "x.navegador.al-vuelo"

    var activa: Bool { didSet { defaults.set(activa, forKey: Self.clave) } }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let portapapeles: NSPasteboard
    @ObservationIgnored private let delante: () -> Bool
    @ObservationIgnored private var cuenta: Int
    @ObservationIgnored private var estabaDelante = false

    init(defaults: UserDefaults = .standard, portapapeles: NSPasteboard = .general, delante: @escaping () -> Bool = { NSApp.isActive }) {
        self.defaults = defaults
        self.portapapeles = portapapeles
        self.delante = delante
        activa = defaults.object(forKey: Self.clave) as? Bool ?? true
        cuenta = portapapeles.changeCount
    }

    /// Desde aquí cuenta lo que se copie.
    func empezar() {
        cuenta = portapapeles.changeCount
        estabaDelante = delante()
    }

    /// El enlace que se acaba de copiar aquí. Lo copiado en otra app no se lee: por eso Brida tiene que estar delante antes y ahora.
    func mirar() -> String? {
        let (antes, ahora, nueva) = (estabaDelante, delante(), portapapeles.changeCount)
        estabaDelante = ahora
        guard nueva != cuenta else { return nil }
        cuenta = nueva
        guard activa, antes, ahora, let texto = portapapeles.string(forType: .string) else { return nil }
        return URLCanonicaX.canonica(texto)
    }

    /// Mientras el navegador esté a la vista. Guarda la publicación entera si está en la página; si no, su enlace.
    func vigilar(_ sesion: SesionWebX, en modelo: ModeloX, alGuardar: () -> Void) async {
        empezar()
        while !Task.isCancelled {
            do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
            guard let enlace = mirar(), let tweet = URLCanonicaX.tweet(de: enlace) else { continue }
            if let datos = await sesion.capturar(tweet.identificador) {
                await modelo.recibirCaptura(datos, origen: .enlaceCopiado)
            } else {
                await modelo.guardarEnlaces(de: enlace)
            }
            alGuardar()
        }
    }
}
