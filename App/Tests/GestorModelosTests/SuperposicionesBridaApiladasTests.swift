//
//  SuperposicionesBridaApiladasTests.swift — un diálogo abierto desde una hoja no cierra la hoja
//
//  La pila dibuja todas las capas: la hoja de debajo sigue montada y conserva su
//  estado mientras el diálogo está abierto. Sin el arreglo, dibujar solo la capa
//  superior desmontaba la hoja, el `onDisappear` de su disparador retiraba el
//  diálogo y la hoja se recreaba con el estado vacío.
//

import AppKit
import SwiftUI
import Testing
@testable import GestorModelos

/// Estado que comparten la prueba y las vistas reales (los mismos modificadores
/// `hojaBrida` y `dialogoBrida` que usa la app).
@Observable
@MainActor
private final class SondaCapas {
    var hojaAbierta = false
    var dialogoAbierto = false
    var texto = ""
    var apariciones = 0
    var desapariciones = 0
    var tokenDeLaHoja: UUID?
    var confirmaciones = 0
}

private struct HojaDePrueba: View {
    let sonda: SondaCapas
    /// Estado propio de la vista: si la hoja se recrea, cambia.
    @State private var token = UUID()

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            Text("Hoja de prueba")
                .font(Estilo.encabezado)
            Text("Elegido: \(sonda.texto)")
            Button("Abrir diálogo") { sonda.dialogoAbierto = true }
            Button("Cerrar hoja") { sonda.hojaAbierta = false }
        }
        .onAppear {
            sonda.apariciones += 1
            sonda.tokenDeLaHoja = token
        }
        .onDisappear { sonda.desapariciones += 1 }
        .dialogoBrida("Confirmar la acción",
                      isPresented: Binding(get: { sonda.dialogoAbierto }, set: { sonda.dialogoAbierto = $0 }),
                      mensaje: "Mensaje de prueba",
                      confirmar: AccionDialogoBrida(titulo: "Confirmar", destructiva: false) { sonda.confirmaciones += 1 })
    }
}

private struct RaizDePrueba: View {
    let sonda: SondaCapas
    let superposiciones: SuperposicionesBrida

    var body: some View {
        ZStack {
            Color.clear
            CapaSuperposiciones()
        }
        .hojaBrida(isPresented: Binding(get: { sonda.hojaAbierta }, set: { sonda.hojaAbierta = $0 }),
                   titulo: "Hoja de prueba") {
            HojaDePrueba(sonda: sonda)
        }
        // El entorno va por fuera del modificador de hoja: lo recibe como ancestro,
        // igual que en la app.
        .environment(superposiciones)
        // Sin animación: el desmontaje es inmediato y la prueba no depende de plazos.
        .environment(\.reducirMovimientoBrida, true)
    }
}

@MainActor
private final class VistaFocableDePrueba: NSView {
    override var acceptsFirstResponder: Bool { true }
}

/// Ventana que rechaza el foco las primeras veces que se lo piden, como una
/// capa de debajo que sigue inerte un reparto más.
@MainActor
private final class VentanaReintentoDePrueba: NSWindow {
    var rechazos = 0
    override func makeFirstResponder(_ respondedor: NSResponder?) -> Bool {
        if rechazos > 0 {
            rechazos -= 1
            return false
        }
        return super.makeFirstResponder(respondedor)
    }
}

@Suite("Superposiciones · capas apiladas", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct SuperposicionesBridaApiladasTests {

    @Test("Un diálogo abierto desde una hoja no cierra la hoja ni le quita el estado")
    func dialogoSobreHojaConservaLaHoja() async throws {
        let sonda = SondaCapas()
        let superposiciones = SuperposicionesBrida(pilaDeshacer: PilaDeshacer())
        let ventana = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700),
                               styleMask: [.borderless], backing: .buffered, defer: false)
        ventana.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: RaizDePrueba(sonda: sonda, superposiciones: superposiciones))
        ventana.contentView = host
        ventana.orderFrontRegardless()
        defer {
            ventana.orderOut(nil)
            ventana.contentView = nil
        }

        sonda.hojaAbierta = true
        await bombear(host) { superposiciones.capas.count == 1 }
        #expect(sonda.apariciones == 1, "La hoja debe montarse una sola vez")
        let token = try #require(sonda.tokenDeLaHoja)
        sonda.texto = "disco elegido"

        sonda.dialogoAbierto = true
        await bombear(host) { superposiciones.capas.count == 2 }
        #expect(superposiciones.capas.count == 2, "El diálogo debe seguir abierto encima de la hoja")
        #expect(sonda.desapariciones == 0, "La hoja no puede desmontarse al abrir el diálogo")
        #expect(sonda.apariciones == 1, "La hoja no puede recrearse")
        #expect(sonda.tokenDeLaHoja == token, "El estado de la hoja tiene que ser el de antes del diálogo")
        #expect(sonda.texto == "disco elegido")

        sonda.dialogoAbierto = false
        await bombear(host) { superposiciones.capas.count == 1 }
        #expect(superposiciones.capas.count == 1, "Al cancelar solo se cierra el diálogo")
        #expect(sonda.desapariciones == 0)
        #expect(sonda.apariciones == 1)
        #expect(sonda.tokenDeLaHoja == token)
        #expect(sonda.texto == "disco elegido")
        #expect(sonda.confirmaciones == 0)
    }

    @Test("Si la hoja se cierra con su diálogo abierto, el diálogo se va con ella")
    func cerrarLaHojaSeLlevaSuDialogo() async throws {
        let sonda = SondaCapas()
        let superposiciones = SuperposicionesBrida(pilaDeshacer: PilaDeshacer())
        let ventana = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700),
                               styleMask: [.borderless], backing: .buffered, defer: false)
        ventana.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: RaizDePrueba(sonda: sonda, superposiciones: superposiciones))
        ventana.contentView = host
        ventana.orderFrontRegardless()
        defer {
            ventana.orderOut(nil)
            ventana.contentView = nil
        }

        sonda.hojaAbierta = true
        await bombear(host) { superposiciones.capas.count == 1 }
        sonda.dialogoAbierto = true
        await bombear(host) { superposiciones.capas.count == 2 }

        sonda.hojaAbierta = false
        await bombear(host) { superposiciones.capas.isEmpty }
        #expect(superposiciones.capas.isEmpty, "No puede quedar un diálogo sin la hoja que lo abrió")
        #expect(sonda.desapariciones == 1)
    }

    @Test("Al apilar una capa, el foco sale de la de debajo y vuelve a su disparador al cerrarla")
    func focoEntreCapas() async throws {
        let ventana = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 240),
                               styleMask: [.borderless], backing: .buffered, defer: false)
        ventana.isReleasedWhenClosed = false
        let raiz = NSView(frame: NSRect(x: 0, y: 0, width: 480, height: 240))
        let origen = VistaFocableDePrueba(frame: NSRect(x: 20, y: 20, width: 120, height: 40))
        let inferior = VistaFocableDePrueba(frame: NSRect(x: 180, y: 20, width: 120, height: 40))
        raiz.addSubview(origen)
        raiz.addSubview(inferior)
        ventana.contentView = raiz
        ventana.makeKeyAndOrderFront(nil)
        defer {
            ventana.orderOut(nil)
            ventana.contentView = nil
        }
        #expect(ventana.makeFirstResponder(origen))

        let superposiciones = SuperposicionesBrida(pilaDeshacer: PilaDeshacer())
        let hoja = UUID()
        let dialogo = UUID()
        superposiciones.mostrar(.init(id: hoja, tipo: .hoja, titulo: "Hoja",
                                      contenido: AnyView(EmptyView()), cerrar: {}), en: ventana)
        #expect(ventana.firstResponder === origen, "Con una sola capa el foco no cambia")

        #expect(ventana.makeFirstResponder(inferior))
        superposiciones.mostrar(.init(id: dialogo, tipo: .dialogo, titulo: "Diálogo",
                                      contenido: AnyView(EmptyView()), cerrar: {}), en: ventana)
        #expect(ventana.firstResponder === ventana, "Con una capa encima, el foco sale de la de debajo")

        superposiciones.quitar(dialogo)
        await bombear(raiz) { ventana.firstResponder === inferior }
        #expect(ventana.firstResponder === inferior, "Al cerrar el diálogo, el foco vuelve al disparador")
    }

    @Test("Si la capa de debajo sigue inerte un reparto, el foco se reintenta y acaba en su disparador")
    func focoSeReintentaSiLaCapaDebajoSigueInerte() async throws {
        let ventana = VentanaReintentoDePrueba(contentRect: NSRect(x: 0, y: 0, width: 480, height: 240),
                                              styleMask: [.borderless], backing: .buffered, defer: false)
        ventana.isReleasedWhenClosed = false
        let raiz = NSView(frame: NSRect(x: 0, y: 0, width: 480, height: 240))
        let origen = VistaFocableDePrueba(frame: NSRect(x: 20, y: 20, width: 120, height: 40))
        let inferior = VistaFocableDePrueba(frame: NSRect(x: 180, y: 20, width: 120, height: 40))
        raiz.addSubview(origen)
        raiz.addSubview(inferior)
        ventana.contentView = raiz
        ventana.makeKeyAndOrderFront(nil)
        defer {
            ventana.orderOut(nil)
            ventana.contentView = nil
        }
        #expect(ventana.makeFirstResponder(origen))

        let superposiciones = SuperposicionesBrida(pilaDeshacer: PilaDeshacer())
        let hoja = UUID()
        let dialogo = UUID()
        superposiciones.mostrar(.init(id: hoja, tipo: .hoja, titulo: "Hoja",
                                      contenido: AnyView(EmptyView()), cerrar: {}), en: ventana)
        #expect(ventana.makeFirstResponder(inferior))
        superposiciones.mostrar(.init(id: dialogo, tipo: .dialogo, titulo: "Diálogo",
                                      contenido: AnyView(EmptyView()), cerrar: {}), en: ventana)
        #expect(ventana.firstResponder === ventana)

        // La capa de debajo sigue inerte: la ventana rechaza el foco las
        // primeras veces que se lo piden.
        ventana.rechazos = 2
        superposiciones.quitar(dialogo)
        await bombear(raiz) { ventana.firstResponder === inferior }
        #expect(ventana.firstResponder === inferior, "El foco acaba en el disparador")
        #expect(ventana.rechazos == 0, "Hizo falta reintentar")
    }

    @Test("Esc cierra el diálogo y, con un segundo Esc, la hoja")
    func escCierraDialogoYLuegoHoja() async throws {
        let (sonda, superposiciones, ventana, host) = montarRaiz()
        defer { desmontar(ventana) }

        sonda.hojaAbierta = true
        await bombear(host) { superposiciones.capas.count == 1 }
        sonda.dialogoAbierto = true
        await bombear(host) { superposiciones.capas.count == 2 }

        pulsar(53, en: ventana)
        await bombear(host) { superposiciones.capas.count == 1 }
        #expect(superposiciones.capas.count == 1, "El primer Esc cierra solo el diálogo")
        #expect(sonda.desapariciones == 0, "La hoja sigue montada")

        pulsar(53, en: ventana)
        await bombear(host) { superposiciones.capas.isEmpty }
        #expect(superposiciones.capas.isEmpty, "El segundo Esc cierra la hoja")
        #expect(sonda.hojaAbierta == false)
        #expect(sonda.desapariciones == 1)
    }

    @Test("Un Tab dentro del diálogo no impide que Esc cierre una capa por vez")
    func tabDentroDelDialogoNoRompeEsc() async throws {
        let (sonda, superposiciones, ventana, host) = montarRaiz()
        defer { desmontar(ventana) }

        sonda.hojaAbierta = true
        await bombear(host) { superposiciones.capas.count == 1 }
        sonda.dialogoAbierto = true
        await bombear(host) { superposiciones.capas.count == 2 }

        pulsar(48, en: ventana)
        await bombear(host) { superposiciones.capas.count == 2 }
        pulsar(53, en: ventana)
        await bombear(host) { superposiciones.capas.count == 1 }
        #expect(superposiciones.capas.count == 1, "Tras Tab, Esc cierra el diálogo")
        pulsar(53, en: ventana)
        await bombear(host) { superposiciones.capas.isEmpty }
        #expect(superposiciones.capas.isEmpty, "Tras Tab, el segundo Esc cierra la hoja")
    }

    @Test("Cerrar el diálogo con Cancelar deja la hoja lista para Esc")
    func cancelarDejaLaHojaRespondiendoAEsc() async throws {
        let (sonda, superposiciones, ventana, host) = montarRaiz()
        defer { desmontar(ventana) }

        sonda.hojaAbierta = true
        await bombear(host) { superposiciones.capas.count == 1 }
        sonda.dialogoAbierto = true
        await bombear(host) { superposiciones.capas.count == 2 }

        // Cancelar cierra el diálogo por la misma vía que su botón (`cerrarBrida`).
        sonda.dialogoAbierto = false
        await bombear(host) { superposiciones.capas.count == 1 }
        pulsar(53, en: ventana)
        await bombear(host) { superposiciones.capas.isEmpty }
        #expect(superposiciones.capas.isEmpty, "Tras Cancelar, Esc cierra la hoja")
        #expect(sonda.desapariciones == 1)
    }

    @Test("Tras cerrar el diálogo, el foco queda dentro de la hoja y no en la ventana")
    func focoTrasCerrarElDialogoQuedaEnLaHoja() async throws {
        let (sonda, superposiciones, ventana, host) = montarRaiz()
        defer { desmontar(ventana) }

        sonda.hojaAbierta = true
        await bombear(host) { superposiciones.capas.count == 1 }
        sonda.dialogoAbierto = true
        await bombear(host) { superposiciones.capas.count == 2 }
        sonda.dialogoAbierto = false
        await bombear(host) { superposiciones.capas.count == 1 }

        let respondedor = ventana.firstResponder
        #expect(respondedor != nil, "El foco no puede quedarse en nil")
        #expect(respondedor !== ventana && respondedor !== ventana.contentView,
                "El foco no puede quedarse en la raíz de la ventana")
        #expect(respondedor is VistaAnclaFoco, "El foco vuelve al punto de foco de la hoja")
    }

    /// Ventana con contenido real de la app (`RaizDePrueba`) y presentador propio.
    private func montarRaiz() -> (SondaCapas, SuperposicionesBrida, NSWindow, NSHostingView<RaizDePrueba>) {
        _ = NSApplication.shared
        let sonda = SondaCapas()
        let superposiciones = SuperposicionesBrida(pilaDeshacer: PilaDeshacer())
        let ventana = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700),
                               styleMask: [.borderless], backing: .buffered, defer: false)
        ventana.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: RaizDePrueba(sonda: sonda, superposiciones: superposiciones))
        ventana.contentView = host
        ventana.orderFrontRegardless()
        return (sonda, superposiciones, ventana, host)
    }

    private func desmontar(_ ventana: NSWindow) {
        ventana.orderOut(nil)
        ventana.contentView = nil
    }

    /// Envía una pulsación real (keyDown) a la ventana, por la cola de eventos de la app.
    private func pulsar(_ codigo: UInt16, en ventana: NSWindow) {
        let caracter = codigo == 53 ? "\u{1b}" : "\t"
        guard let evento = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                            timestamp: ProcessInfo.processInfo.systemUptime,
                                            windowNumber: ventana.windowNumber, context: nil,
                                            characters: caracter, charactersIgnoringModifiers: caracter,
                                            isARepeat: false, keyCode: codigo) else {
            Issue.record("No se pudo crear el evento de teclado \(codigo)")
            return
        }
        NSApp.sendEvent(evento)
    }

    /// Bombea el bucle principal hasta que se cumple la condición (o se agota el
    /// techo) y deja pasar unas vueltas más para que se asiente lo que venga
    /// detrás. No espera un plazo fijo: solo da vueltas mientras haga falta.
    private func bombear(_ vista: NSView, hasta condicion: () -> Bool) async {
        let techo = ContinuousClock.now + .seconds(3)
        while ContinuousClock.now < techo {
            await darUnaVuelta(vista)
            if condicion() { break }
        }
        for _ in 0..<8 { await darUnaVuelta(vista) }
    }

    /// Una vuelta del bucle principal y un turno para lo que quede en la cola
    /// principal. La vuelta va en una función síncrona porque `RunLoop.run(until:)`
    /// no se puede usar desde un contexto asíncrono.
    private func darUnaVuelta(_ vista: NSView) async {
        vuelta(vista)
        await Task.yield()
    }

    private func vuelta(_ vista: NSView) {
        RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        vista.layoutSubtreeIfNeeded()
    }
}
