//
//  AspectoBarra.swift — el estilo que la persona eligió en Brida, también en la barra de menús
//
//  La barra es otro proceso: lee las preferencias de la app y se entera de los cambios por un aviso.
//

import AppKit
import GestorModelosCore
import SwiftUI

@Observable
@MainActor
public final class AspectoBarra {
    public static let compartido = AspectoBarra()

    private(set) var ficha = TemaBrida.deFabrica.ficha
    private(set) var claro = CristalTema(TemaBrida.deFabrica.ficha.paletas.claro, oscuro: false, cantidad: 0)
    private(set) var oscuro = CristalTema(TemaBrida.deFabrica.ficha.paletas.oscuro, oscuro: true, cantidad: 0)
    /// El tamaño de letra que la persona eligió en Brida.
    private(set) var tamano = TamanoTextoBrida.estandar
    /// El panel deja ver lo que tiene detrás.
    var conCristal: Bool { claro.velo < 1 || oscuro.velo < 1 }

    @ObservationIgnored private var observadores: [NSObjectProtocol] = []

    private init() { leer(PreferenciasIdiomaUsuario.principales()) }

    /// Empieza a seguir a la app. Las pruebas no lo llaman: no escuchan a la Brida de la persona.
    public func seguirALaApp() {
        guard observadores.isEmpty else { return }
        let releer: @Sendable (Notification) -> Void = { _ in
            MainActor.assumeIsolated { AspectoBarra.compartido.leer(PreferenciasIdiomaUsuario.principales()) }
        }
        observadores = [
            DistributedNotificationCenter.default().addObserver(
                forName: PreferenciasAspecto.avisoCambio, object: nil, queue: .main, using: releer),
            NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main,
                using: releer),
        ]
        leer(PreferenciasIdiomaUsuario.principales())
    }

    func leer(_ defaults: UserDefaults) {
        TransparenciaPropia.aplicar(siempre: defaults.bool(forKey: PreferenciasAspecto.claveCristalSiempre))
        aplicar(PreferenciasAspecto.leer(defaults), tamano: .guardado(en: defaults))
    }

    func aplicar(_ aspecto: AspectoBrida, tamano: TamanoTextoBrida = .estandar) {
        self.tamano = tamano
        let nueva = aspecto.ficha
        let cantidad = TransparenciaPropia.reducida
            || NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? 0 : nueva.cristal
        ficha = nueva
        claro = CristalTema(nueva.paletas.claro, oscuro: false, cantidad: cantidad)
        oscuro = CristalTema(nueva.paletas.oscuro, oscuro: true, cantidad: cantidad)
    }

    /// Una regla del estilo, visible también a través del cristal.
    func regla(_ campo: KeyPath<PaletaTema, ColorTema>) -> Color {
        let (claro, oscuro) = (claro.regla(campo), oscuro.regla(campo))
        return Color(nsColor: NSColor(name: nil) { apariencia in
            let (c, opacidad) = apariencia.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? oscuro : claro
            return NSColor(srgbRed: c.rojo, green: c.verde, blue: c.azul, alpha: opacidad)
        })
    }

    /// Un color del estilo que sigue la apariencia de macOS.
    func color(_ campo: (PaletaTema) -> ColorTema) -> Color {
        let (claro, oscuro) = (campo(claro.paleta), campo(oscuro.paleta))
        return Color(nsColor: NSColor(name: nil) { apariencia in
            let c = apariencia.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? oscuro : claro
            return NSColor(srgbRed: c.rojo, green: c.verde, blue: c.azul, alpha: 1)
        })
    }
}

/// Fondo del panel: el papel del estilo, con el cristal que lleve.
struct FondoPanelBarra: View {
    @Environment(\.colorScheme) private var esquema

    var body: some View {
        let aspecto = AspectoBarra.compartido
        let velo = (esquema == .dark ? aspecto.oscuro : aspecto.claro).velo
        ZStack {
            if velo < 1 { MaterialDetras() }
            DisenoBarra.superficie.opacity(velo)
        }
    }
}
