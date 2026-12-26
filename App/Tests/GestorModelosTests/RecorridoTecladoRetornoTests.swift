//
//  RecorridoTecladoRetornoTests.swift — Intro ejecuta la acción principal de hojas y confirmaciones
//

import AppKit
@testable import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

/// Lo que la prueba observa tras pulsar Intro.
@Observable
@MainActor
final class SondaRetorno {
    var hojaAbierta = false
    var confirmado: String?
    var confirmaciones = 0
    var cancelaciones = 0
    var restablecimientos = 0
}

/// Pulsaciones reales de teclado sobre una ventana de prueba.
@MainActor
enum TeclasRetorno {
    /// Intro como tecla: lo ve primero quien tiene el foco y, si no lo usa, el botón predeterminado.
    /// Con el foco en un campo de texto, AppKit lo pasa al botón leyendo la cola de eventos, que aquí
    /// no corre: sacarlo de ella con `nextEvent` cierra el proceso de pruebas sin aviso.
    static func intro(en ventana: NSWindow) {
        guard let evento = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                            timestamp: ProcessInfo.processInfo.systemUptime,
                                            windowNumber: ventana.windowNumber, context: nil,
                                            characters: "\r", charactersIgnoringModifiers: "\r",
                                            isARepeat: false, keyCode: 36) else {
            Issue.record("No se pudo crear el evento de Intro")
            return
        }
        ventana.sendEvent(evento)
    }

    /// Escape por la cola de eventos de la app, como en las pruebas de superposiciones.
    static func escape(en ventana: NSWindow) {
        guard let evento = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                            timestamp: ProcessInfo.processInfo.systemUptime,
                                            windowNumber: ventana.windowNumber, context: nil,
                                            characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                                            isARepeat: false, keyCode: 53) else {
            Issue.record("No se pudo crear el evento de Escape")
            return
        }
        NSApp.sendEvent(evento)
    }
}

private struct RaizHojaTexto: View {
    let sonda: SondaRetorno
    let superposiciones: SuperposicionesBrida

    var body: some View {
        ZStack {
            Color.clear
            CapaSuperposiciones()
        }
        .hojaBrida(isPresented: Binding(get: { sonda.hojaAbierta }, set: { sonda.hojaAbierta = $0 }),
                   titulo: TextosZona02d.t("favoritos.renombrar-titulo")) {
            HojaTextoGaleria(marcador: TextosZona02d.t("favoritos.nombre-coleccion"),
                             accion: TextosZona02d.t("comun.guardar"),
                             errorAlFallar: TextosZona02d.t("favoritos.error-renombrar"),
                             textoInicial: "Tablero uno") { nombre in
                sonda.confirmado = nombre
                return true
            }
        }
        .environment(superposiciones)
        .environment(\.reducirMovimientoBrida, true)
    }
}

private struct RaizRetencion: View {
    let sonda: SondaRetorno

    var body: some View {
        AccionesRetencionVista(modelo: "org/modelo", habilitado: true,
                               cancelar: { sonda.cancelaciones += 1 },
                               restablecer: { sonda.restablecimientos += 1 },
                               confirmar: { sonda.confirmaciones += 1 })
        .environment(\.reducirMovimientoBrida, true)
    }
}

private struct RaizApertura: View {
    let sonda: SondaRetorno
    let superposiciones: SuperposicionesBrida
    let destino: DestinoAperturaSeleccion
    var abrirPrograma: ConfirmacionAperturaVista.AbrirPrograma = { _, _ in throw CancellationError() }

    var body: some View {
        ZStack {
            Color.clear
            CapaSuperposiciones()
        }
        .hojaBrida(isPresented: Binding(get: { sonda.hojaAbierta }, set: { sonda.hojaAbierta = $0 }),
                   titulo: TextosZona02a.t("apertura.titulo", destino.destino.titulo)) {
            ConfirmacionAperturaVista(destino: destino, abrirPrograma: abrirPrograma)
        }
        .environment(superposiciones)
        .environment(\.reducirMovimientoBrida, true)
    }
}

@Suite("Recorrido de teclado · Retorno en hojas", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct RecorridoTecladoRetornoTests {

    @Test("Intro confirma la hoja de texto de la Galería con lo escrito")
    func introConfirmaHojaDeTexto() async throws {
        let sonda = SondaRetorno()
        let superposiciones = SuperposicionesBrida(pilaDeshacer: PilaDeshacer())
        let escena = EscenaArbol(RaizHojaTexto(sonda: sonda, superposiciones: superposiciones))
        defer { escena.cerrar() }
        escena.ventana.orderFrontRegardless()
        try await escena.asentar()

        sonda.hojaAbierta = true
        let abierta = await escena.esperar {
            superposiciones.capas.count == 1 && escena.textos.contains("Tablero uno")
        }
        #expect(abierta, "La hoja se abre con el texto inicial: \(escena.textos.prefix(20))")

        TeclasRetorno.intro(en: escena.ventana)
        let confirmada = await escena.esperar {
            sonda.confirmado == "Tablero uno" && superposiciones.capas.isEmpty
        }
        #expect(confirmada, "Intro confirma con el texto escrito y cierra la hoja")
    }

    @Test("Intro pulsa la acción principal de la retención de un modelo")
    func introConfirmaRetencion() async throws {
        let sonda = SondaRetorno()
        let escena = EscenaArbol(RaizRetencion(sonda: sonda))
        defer { escena.cerrar() }
        escena.ventana.orderFrontRegardless()
        try await escena.asentar()

        TeclasRetorno.intro(en: escena.ventana)
        let confirmada = await escena.esperar { sonda.confirmaciones == 1 }
        #expect(confirmada, "Intro pulsa «Confirmar cambio»")
        #expect(sonda.cancelaciones == 0 && sonda.restablecimientos == 0, "Intro no pulsa otra acción")
    }

    @Test("Intro abre la configuración en la confirmación de apertura")
    func introConfirmaApertura() async throws {
        let sonda = SondaRetorno()
        let superposiciones = SuperposicionesBrida(pilaDeshacer: PilaDeshacer())
        let carpeta = FileManager.default.temporaryDirectory.appendingPathComponent("apertura-inexistente-\(UUID().uuidString)")
        let destino = DestinoAperturaSeleccion(id: "prueba", destino: DestinoApertura(id: "prueba", titulo: "Prueba", directorio: carpeta.path),
                                               modelo: "org/modelo", instancia: "prueba", perfil: nil)
        let escena = EscenaArbol(RaizApertura(sonda: sonda, superposiciones: superposiciones, destino: destino))
        defer { escena.cerrar() }
        escena.ventana.orderFrontRegardless()
        try await escena.asentar()

        sonda.hojaAbierta = true
        let titulo = TextosZona02a.t("apertura.titulo", "Prueba")
        let abierta = await escena.esperar {
            superposiciones.capas.count == 1 && escena.textos.contains(titulo)
        }
        #expect(abierta, "La confirmación se abre: \(escena.textos.prefix(20))")

        TeclasRetorno.intro(en: escena.ventana)
        let aviso = TextosZona02a.t("zona02a.confirmacionaperturavistaswift.004")
        let visible = await escena.esperar { escena.textos.contains(aviso) }
        #expect(visible, "Intro ejecuta «Abrir configuración»: la carpeta inexistente muestra su aviso")
    }

    @Test("«Abrir en OMP» abre OMP con ese modelo en el terminal elegido, no una carpeta, y dice por qué si no puede")
    func introAbreOMP() async throws {
        struct Fallo: LocalizedError { let errorDescription: String? = "No se han podido pasar tus modelos" }
        let superposiciones = SuperposicionesBrida(pilaDeshacer: PilaDeshacer()), sonda = SondaRetorno()
        let preferencias = PreferenciasApp(defaults: DefaultsDePrueba.nuevo())
        preferencias.terminal = .macos
        var pedido: [String] = [], falla = true
        let escena = EscenaArbol(RaizApertura(
            sonda: sonda, superposiciones: superposiciones,
            destino: DestinoAperturaSeleccion(id: "omp", destino: .omp, modelo: "modelo-a", instancia: "omp"),
            abrirPrograma: { modelo, terminal in
                pedido.append("\(modelo) en \(terminal)")
                if falla { throw Fallo() }
                return .macOS
            }).environment(preferencias))
        defer { escena.cerrar() }
        escena.ventana.orderFrontRegardless()
        try await escena.asentar()
        sonda.hojaAbierta = true
        let texto = TextosZona02a.t("apertura.texto-programa")
        #expect(await escena.esperar { superposiciones.capas.count == 1 && escena.textos.contains(texto) })
        TeclasRetorno.intro(en: escena.ventana)
        #expect(await escena.esperar { escena.textos.contains("No se han podido pasar tus modelos") })
        falla = false
        TeclasRetorno.intro(en: escena.ventana)
        #expect(await escena.esperar { superposiciones.capas.isEmpty }, "abierto, la hoja se cierra")
        #expect(pedido == ["modelo-a en macos", "modelo-a en macos"])
    }

    @Test("Cerrar la hoja mientras Brida prepara OMP lo cancela")
    func cerrarCancela() async throws {
        let superposiciones = SuperposicionesBrida(pilaDeshacer: PilaDeshacer()), sonda = SondaRetorno()
        var preparando = false, cancelado = false
        let escena = EscenaArbol(RaizApertura(
            sonda: sonda, superposiciones: superposiciones,
            destino: DestinoAperturaSeleccion(id: "omp", destino: .omp, modelo: "modelo-a", instancia: "omp"),
            abrirPrograma: { _, _ in
                preparando = true
                do { try await Task.sleep(for: .seconds(60)) } catch { cancelado = true; throw error }
                return .tern
            }))
        defer { escena.cerrar() }
        escena.ventana.orderFrontRegardless()
        try await escena.asentar()
        sonda.hojaAbierta = true
        #expect(await escena.esperar { superposiciones.capas.count == 1 && escena.textos.contains("Abrir en OMP") })
        TeclasRetorno.intro(en: escena.ventana)
        #expect(await escena.esperar { preparando })
        sonda.hojaAbierta = false
        #expect(await escena.esperar { cancelado })
    }
}
