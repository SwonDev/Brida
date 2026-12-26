//
//  OcupacionBrida.swift — si reiniciar Brida ahora le cortaría algo a alguien
//
//  Cada pantalla que hace un trabajo largo se apunta al crearse y contesta por sí misma. Las descargas,
//  las creaciones ya lanzadas y lo demás que hace el backend lo dice él (`TurnoActualizacion`): con la
//  ventana en segundo plano la app deja de releerlo, y lo último que vio la tendría esperando siempre.
//  Ante la duda, está ocupada.
//

import AppKit
import BarraBrida
import CoreGraphics
import Foundation
import GestorModelosCore
import MotorTerminal

/// Por qué una actualización que ya se podría descargar o instalar espera.
nonisolated enum MotivoEsperaActualizacion: String, Sendable, Equatable, CaseIterable {
    case enUso = "en-uso"
    case respuesta, descarga, creacion, dialogo
    /// Suena un audio o se ve un vídeo de Brida: no hace falta tocar nada para estar usándolo.
    case reproduccion
    case textoSinEnviar = "texto"
    /// Un modelo contesta o hay una creación, una instalación, un entrenamiento o una medida en marcha.
    case trabajo
    /// Se están actualizando los motores.
    case motores
    /// Otra cuenta de este Mac tiene abierta la misma Brida.
    case otraCuenta = "otra-cuenta"
    /// Aún no se ha dicho a la persona qué permisos tendrá que volver a dar.
    case permisos
    case red, bateria, disco

    var texto: String { TextosZona02a.t("actualizacion.espera.\(rawValue)") }
}

@MainActor
final class OcupacionBrida {
    static var compartida: OcupacionBrida { EstadoPorTarea.dePrueba?.ocupacion ?? base }
    private static let base = OcupacionBrida()

    /// Lo que se ha de estar sin tocar Brida para que pueda reiniciarse sola.
    nonisolated static let reposo: TimeInterval = 600
    /// Lo que una versión nueva lleva abierta cuando se da por buena. Hasta entonces, si se cae, vuelve la anterior: cabe la que
    /// arranca y se cae al minuto. Tiene que quedar por debajo de `RelevoBrida.Plazos.apertura`.
    nonisolated static let estreno: Duration = .seconds(90)

    private struct Fuente {
        weak var quien: AnyObject?
        let motivo: @MainActor (AnyObject) -> MotivoEsperaActualizacion?
    }

    /// Graba el proceso de la barra, que se cierra con la app: aquí solo se ve su marca.
    private let grabando: @MainActor () -> Bool
    private var fuentes: [Fuente] = []
    private var ultimaOcupacion: ContinuousClock.Instant?

    init(grabando: @escaping @MainActor () -> Bool = { GrabacionEnCurso().hay }) { self.grabando = grabando }

    /// Se olvida sola cuando desaparece quien se apuntó.
    func registrar<Quien: AnyObject>(
        _ quien: Quien, _ motivo: @escaping @MainActor (Quien) -> MotivoEsperaActualizacion?
    ) {
        fuentes.removeAll { $0.quien == nil }
        fuentes.append(Fuente(quien: quien) { ($0 as? Quien).flatMap(motivo) })
    }

    /// `reposo`: segundos que tiene que llevar sin usarse; `nil` cuando la persona acaba de pedir la instalación. Cuentan desde
    /// que acaba lo último que la tenía ocupada: quien esperaba una respuesta o escuchaba algo sigue ahí.
    func motivo(reposo: TimeInterval?, ventanas: [NSWindow] = NSApp?.windows ?? [],
                sinUsar: TimeInterval = OcupacionBrida.segundosSinUsar()) -> MotivoEsperaActualizacion? {
        if let motivo = ocupacion(ventanas) {
            ultimaOcupacion = .now
            return motivo
        }
        guard let reposo else { return nil }
        let desocupada = ultimaOcupacion.map { $0.duration(to: .now) >= .seconds(reposo) } ?? true
        return sinUsar < reposo || !desocupada ? .enUso : nil
    }

    private func ocupacion(_ ventanas: [NSWindow]) -> MotivoEsperaActualizacion? {
        if let trabajo = fuentes.lazy.compactMap({ fuente in fuente.quien.flatMap(fuente.motivo) }).first { return trabajo }
        // Actualizar no corta un programa del terminal, pero quita de delante lo que se está mirando.
        if VistaTerminal.algunoAMedias { return .trabajo }
        if grabando() { return .creacion }
        if TrabajoPropioBrida.hay || CopiaDeAlmacen.compartida.enCurso { return .trabajo }
        if AlmacenEstudio.compartido.enviando || AlmacenEstudioVoz.compartido.enviando || AlmacenEstudio3D.compartido.enviando {
            return .creacion
        }
        if AlmacenVozTiempoReal.compartido.fase.conversando || VozEnMarcha.compartida.voz?.activa == true { return .respuesta }
        if Self.hayDialogo(ventanas) { return .dialogo }
        return Self.hayTexto(ventanas) ? .textoSinEnviar : nil
    }

    private static func hayDialogo(_ ventanas: [NSWindow], oculta: Bool = NSApp?.isHidden ?? false) -> Bool {
        NSApp?.modalWindow != nil || ventanas.contains {
            ($0.isVisible || oculta) && ($0.attachedSheet != nil || $0 is NSSavePanel)
        }
    }

    /// Un cuadro de varias líneas con algo escrito, o el campo que se está editando. Con Brida oculta, macOS dice que ninguna
    /// ventana es visible.
    static func hayTexto(_ ventanas: [NSWindow], oculta: Bool = NSApp?.isHidden ?? false) -> Bool {
        ventanas.contains { ventana in
            guard ventana.isVisible || ventana.isMiniaturized || oculta else { return false }
            if let editor = ventana.firstResponder as? NSTextView, editor.isEditable, !editor.string.isEmpty { return true }
            return ventana.contentView.map(tieneTexto) ?? false
        }
    }

    private static func tieneTexto(_ vista: NSView) -> Bool {
        if let editor = vista as? NSTextView, !editor.isFieldEditor, editor.isEditable, !editor.string.isEmpty { return true }
        return vista.subviews.contains(where: tieneTexto)
    }

    /// Con Brida delante, desde la última tecla o movimiento en el Mac; en segundo plano, desde que dejó de estarlo.
    static func segundosSinUsar() -> TimeInterval {
        let entrada = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        guard let desde = UsoDeBrida.compartido.enSegundoPlanoDesde else { return entrada }
        return max(entrada, Date().timeIntervalSince(desde))
    }
}

/// Desde cuándo no está Brida delante.
@MainActor
final class UsoDeBrida {
    static let compartido = UsoDeBrida()
    private(set) var enSegundoPlanoDesde: Date? = Date()

    func empezar(centro: NotificationCenter = .default) {
        enSegundoPlanoDesde = NSApp.isActive ? nil : Date()
        centro.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { Self.compartido.enSegundoPlanoDesde = nil }
        }
        centro.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { Self.compartido.enSegundoPlanoDesde = Date() }
        }
    }
}
