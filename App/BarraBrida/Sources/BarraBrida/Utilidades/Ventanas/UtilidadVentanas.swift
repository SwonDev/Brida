//
//  UtilidadVentanas.swift — poner la ventana en su sitio y devolverla a donde estaba
//
//  No vigila nada: actúa al pulsar un atajo o un botón. Dónde estaba cada ventana se recuerda solo en memoria.
//

import AppKit
import Observation
import SwiftUI

@MainActor
@Observable
final class UtilidadVentanas: UtilidadBarra {
    let id = IdUtilidadBarra.ventanas
    private(set) var nota: String?
    var enAtajos = false
    var dentro: PantallaInterior? {
        enAtajos ? PantallaInterior(titulo: TextosVentanas.t("ventanas.atajos")) { [weak self] in self?.enAtajos = false } : nil
    }

    @ObservationIgnored private let ventanas: any VentanasMac
    @ObservationIgnored private let acciones: AccionesUtilidades
    @ObservationIgnored private let conVoiceOver: @MainActor () -> Bool
    @ObservationIgnored private let avisar: @MainActor () -> Void
    @ObservationIgnored private var recuerdos: [Recuerdo] = []
    /// Las últimas ventanas movidas. De más atrás nadie se acuerda.
    static let maximo = 60

    private struct Recuerdo {
        let clave: AnyHashable
        /// Cómo estaba antes de tocarla.
        let original: CGRect
        /// Cómo quedó: si ya no está así, la ha movido la persona y lo de antes no vale.
        let puesta: CGRect
        let sitio: SitioVentana
    }

    convenience init(_ entorno: EntornoUtilidad) {
        self.init(ventanas: VentanasAccesibilidad(), acciones: entorno.acciones)
    }

    init(ventanas: any VentanasMac, acciones: AccionesUtilidades, conVoiceOver: @escaping @MainActor () -> Bool = { NSWorkspace.shared.isVoiceOverEnabled },
         avisar: @escaping @MainActor () -> Void = { NSSound.beep() }) {
        self.ventanas = ventanas
        self.acciones = acciones
        self.conVoiceOver = conVoiceOver
        self.avisar = avisar
    }

    var descripcion: String { TextosVentanas.t("ventanas.descripcion") }
    var permiso: PermisoUtilidad? { .accesibilidad }
    var motivoPermiso: String? { TextosVentanas.t("ventanas.permiso.motivo") }
    var estado: String { TextosVentanas.t("ventanas.estado") }

    /// ⌃⌥ es la tecla de VoiceOver: con él encendido los atajos se ponen a mano.
    var accionesConAtajo: [AccionConAtajo] {
        let libres = !conVoiceOver()
        return SitioVentana.allCases.map { AccionConAtajo(clave: $0.rawValue, nombre: $0.nombre, deFabrica: libres ? $0.atajoDeFabrica : nil) }
    }

    /// Con una sola pantalla no hay a dónde pasar la ventana.
    var sitios: [SitioVentana] { SitioVentana.allCases.filter { $0 != .otraPantalla || ventanas.pantallas.count > 1 } }

    func arrancar() {}

    func parar() {
        recuerdos = []
        nota = nil
    }

    func mirar(_ mirada: MiradaUtilidad) {
        nota = nil
        enAtajos = false
    }

    func mando() -> AnyView? { AnyView(MandoVentanas(utilidad: self)) }
    func pantalla() -> AnyView { AnyView(VistaVentanas(utilidad: self)) }

    /// Desde el atajo no hay panel donde explicarse: si no se puede, suena el aviso de macOS.
    func hacer(_ accion: String) {
        if let sitio = SitioVentana(rawValue: accion), poner(sitio) != nil { avisar() }
    }

    /// Desde el panel: la ventana es la de la app de antes, y el foco vuelve a ella.
    func usar(_ sitio: SitioVentana) {
        nota = poner(sitio)
        if nota == nil { acciones.cerrar(false) }
        acciones.cambioDeAlto()
    }

    /// `nil` si ha ido bien; si no, por qué no.
    func poner(_ sitio: SitioVentana) -> String? {
        guard let pid = acciones.appDelante(), let ventana = ventanas.activa(de: pid), let actual = ventana.marco else {
            return TextosVentanas.t("ventanas.nota.sin-ventana")
        }
        guard ventana.sePuedeMover else { return TextosVentanas.t("ventanas.nota.no-se-deja") }
        let clave = ventana.clave
        // Se separa aquí: si la persona la ha movido desde entonces, cuenta como nueva.
        let recuerdo = recuerdos.first { $0.clave == clave && $0.puesta.casiIgual(actual) }
        recuerdos.removeAll { $0.clave == clave }
        if sitio == .volver || recuerdo?.sitio == sitio {
            guard let recuerdo else { return TextosVentanas.t("ventanas.nota.sin-recuerdo") }
            ventana.poner(recuerdo.original)
            return nil
        }
        let zonas = ventanas.pantallas
        guard let destino = sitio.destino(de: actual, pantallas: zonas) else { return TextosVentanas.t("ventanas.nota.una-pantalla") }
        ventana.poner(destino)
        guard var puesta = ventana.marco else { return TextosVentanas.t("ventanas.nota.no-se-deja") }
        // Si la app no ha querido ser tan pequeña, al menos que no se salga.
        if let zona = SitioVentana.pantalla(de: destino, entre: zonas).map({ zonas[$0] }) {
            let dentro = SitioVentana.ajustar(puesta, dentro: zona)
            if dentro.origin != puesta.origin {
                ventana.poner(CGRect(origin: dentro.origin, size: puesta.size))
                puesta = ventana.marco ?? puesta
            }
        }
        if puesta == actual, !puesta.casiIgual(destino) {
            if let recuerdo { recuerdos.append(recuerdo) }
            return TextosVentanas.t("ventanas.nota.no-se-deja")
        }
        recuerdos.append(Recuerdo(clave: clave, original: recuerdo?.original ?? actual, puesta: puesta, sitio: sitio))
        if recuerdos.count > Self.maximo { recuerdos.removeFirst() }
        return nil
    }
}

enum TextosVentanas: TextosDeUtilidad {
    static let tabla = "UtilidadVentanas"
}
