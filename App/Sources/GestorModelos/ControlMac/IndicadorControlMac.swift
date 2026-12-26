//
//  IndicadorControlMac.swift — el aviso flotante mientras el Asistente maneja otra app, con «Parar» siempre a mano
//
//  Se ve en todos los espacios y por encima de las demás ventanas, también con Brida detrás u oculta. Nunca toma el
//  foco: la persona sigue escribiendo donde estaba y «Parar» responde al primer clic.
//

import AppKit
import GestorModelosCore
import SwiftUI

@MainActor
final class IndicadorControlMac {
    static let compartido = IndicadorControlMac(almacen: .compartido)

    private let almacen: AlmacenControlMac
    private var panel: PanelFlotanteBrida?

    init(almacen: AlmacenControlMac) {
        self.almacen = almacen
    }

    var visible: Bool { panel?.isVisible ?? false }

    /// Empieza a vigilar la sesión y enseña el aviso mientras dure.
    func activar() {
        almacen.vigilar()
        actualizar()
    }

    private func actualizar() {
        withObservationTracking {
            almacen.sesion == nil ? ocultar() : mostrar()
        } onChange: { [weak self] in
            Task { @MainActor in self?.actualizar() }
        }
    }

    private func mostrar() {
        let panel = panel ?? crear()
        self.panel = panel
        guard let contenido = panel.contentView else { return }
        contenido.layoutSubtreeIfNeeded()
        let medida = contenido.fittingSize
        guard let pantalla = (panel.isVisible ? panel.screen : nil) ?? NSScreen.main else { return }
        let zona = pantalla.visibleFrame
        // Si la persona lo ha movido, se queda donde lo dejó.
        let origen = panel.isVisible ? NSPoint(x: panel.frame.minX, y: panel.frame.maxY - medida.height)
            : NSPoint(x: zona.midX - medida.width / 2, y: zona.maxY - medida.height - Estilo.espacioTarjeta)
        panel.setFrame(NSRect(origin: origen, size: medida), display: true)
        panel.orderFrontRegardless()
    }

    private func ocultar() {
        panel?.orderOut(nil)
    }

    private func crear() -> PanelFlotanteBrida {
        let panel = PanelFlotanteBrida.crear(sinCaptura: false)
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.isMovable = true
        panel.isMovableByWindowBackground = true
        panel.contentView = AnfitrionPrimerClic(rootView: VistaIndicadorControlMac(almacen: almacen))
        panel.setAccessibilityLabel(TextosZona02c.t("control-mac.titulo"))
        return panel
    }
}

/// El primer clic pulsa el botón aunque la app activa sea otra.
private final class AnfitrionPrimerClic<Contenido: View>: NSHostingView<Contenido> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

struct VistaIndicadorControlMac: View {
    let almacen: AlmacenControlMac

    var body: some View {
        HStack(alignment: .center, spacing: Estilo.espacioGrupo) {
            IconoPixel(.enCurso).foregroundStyle(Estilo.acento)
            VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                Text(TextosZona02c.t("control-mac.manejando", almacen.sesion?.app.nombre ?? ""))
                    .font(Estilo.mono(13)).foregroundStyle(Estilo.texto)
                Text(PresentacionControlMac.accion(almacen.sesion?.accion))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
            }
            .lineLimit(1).truncationMode(.middle)
            .frame(width: Estilo.escalado(280), alignment: .leading)
            .accessibilityElement(children: .combine)
            BotonPararControlMac(almacen: almacen)
        }
        .padding(Estilo.espacioGrupo)
        .cajaBrida(borde: Estilo.estadoTrabajando)
        .fixedSize()
    }
}

struct BotonPararControlMac: View {
    let almacen: AlmacenControlMac

    var body: some View {
        Button(TextosZona02c.t(almacen.operacion == .parando ? "control-mac.parando" : "control-mac.parar")) {
            Task { await almacen.parar() }
        }
        .buttonStyle(.bridaPrimario)
        .disabled(almacen.operacion == .parando)
    }
}

/// Lo que se dice de cada estado. Sin vista, para poder probarlo.
enum PresentacionControlMac {
    static func accion(_ accion: AccionControlMac?) -> String {
        guard let accion else { return TextosZona02c.t("control-mac.accion.mirando") }
        let (sola, conNombre) = switch accion.tipo {
        case .pulsar: ("control-mac.accion.pulsar", "control-mac.accion.pulsar-en")
        case .escribir: ("control-mac.accion.escribir", "control-mac.accion.escribir-en")
        case .elegir: ("control-mac.accion.elegir", "control-mac.accion.elegir-en")
        case .tecla: ("control-mac.accion.tecla", "control-mac.accion.tecla-en")
        case .desplazar: ("control-mac.accion.desplazar", "control-mac.accion.desplazar-en")
        case .desconocida: ("control-mac.accion.mirando", "control-mac.accion.mirando")
        }
        guard !accion.nombre.isEmpty, accion.tipo != .desconocida else { return TextosZona02c.t(sola) }
        return TextosZona02c.t(conNombre, accion.nombre)
    }

    static func situacion(_ situacion: EstadoControlMac.Situacion?) -> (texto: String, insignia: String, tono: InsigniaBrida.Tono)? {
        guard let situacion else { return nil }
        let (clave, tono): (String, InsigniaBrida.Tono) = switch situacion {
        case .sinInstalar: ("control-mac.sin-instalar", .desconocido)
        case .sinPermisos: ("control-mac.sin-permisos", .bloqueado)
        case .listo: ("control-mac.listo", .activo)
        case .trabajando: ("control-mac.trabajando", .trabajando)
        case .rota: ("control-mac.rota", .error)
        }
        return (TextosZona02c.t(clave), TextosZona02c.t(clave + ".insignia"), tono)
    }
}
