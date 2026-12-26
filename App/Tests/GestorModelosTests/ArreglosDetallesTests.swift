// portabilidad: fixture sintético — ventanas, menús, popovers y trabajos inventados para Escape
import AppKit
import Foundation
@testable import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

@MainActor
@Suite("Escape · lo que está delante se mira en su ventana", .serialized, .estadoCompartidoEnSerie)
struct EscapeBridaAlgoDelanteTests {
    private func ventana() -> NSWindow {
        let ventana = NSWindow(contentRect: NSRect(x: -30_000, y: -30_000, width: 400, height: 300),
                               styleMask: [.borderless], backing: .buffered, defer: false)
        ventana.isReleasedWhenClosed = false
        ventana.contentView = NSView()
        return ventana
    }

    @Test("Un menú abierto en una ventana bloquea esa ventana y no las demás")
    func menuPorVentana() {
        _ = NSApplication.shared
        let a = ventana(), b = ventana()
        let presentador = PresentadorMenuBrida.compartido
        presentador.mostrarEnPantalla = false
        defer { presentador.cerrar(animar: false); presentador.mostrarEnPantalla = true }
        presentador.abrir(dueno: UUID(), titulo: "Menú de prueba",
                          acciones: [AccionMenuBrida(titulo: "Opción") {}],
                          ancla: CGRect(x: 10, y: 200, width: 80, height: 24), ventana: a)
        #expect(presentador.estaAbierto(en: a))
        #expect(!presentador.estaAbierto(en: b))
        #expect(EscapeBrida.algoDelante(en: a))
        #expect(!EscapeBrida.algoDelante(en: b))
    }

    @Test("Un popover abierto bloquea Escape en su ventana y no en otra")
    func popoverPorVentana() {
        _ = NSApplication.shared
        let a = ventana(), b = ventana()
        let popover = PopoverFlotanteBrida()
        popover.mostrarEnPantalla = false
        defer { popover.cerrar(animar: false) }
        popover.abrir(contenido: AnyView(Text("Panel")),
                      ancla: CGRect(x: 40, y: 200, width: 90, height: 26), ventana: a)
        #expect(PopoverFlotanteBrida.hayAbierto(en: a))
        #expect(!PopoverFlotanteBrida.hayAbierto(en: b))
        #expect(EscapeBrida.algoDelante(en: a))
        #expect(!EscapeBrida.algoDelante(en: b))

        // Un menú que sale de un panel de la ventana también es suyo.
        popover.cerrar(animar: false)
        let panel = ventana()
        a.addChildWindow(panel, ordered: .above)
        defer { a.removeChildWindow(panel); panel.orderOut(nil); a.orderOut(nil) }
        let menu = PresentadorMenuBrida.compartido
        menu.mostrarEnPantalla = false
        defer { menu.cerrar(animar: false); menu.mostrarEnPantalla = true }
        menu.abrir(dueno: UUID(), titulo: "Menú", acciones: [AccionMenuBrida(titulo: "Opción") {}],
                   ancla: CGRect(x: 10, y: 200, width: 80, height: 24), ventana: panel)
        #expect(EscapeBrida.algoDelante(en: a))
        #expect(!EscapeBrida.algoDelante(en: b))
    }

    @Test("Una hoja abierta bloquea Escape en su ventana y no en otra")
    func capaPorVentana() {
        _ = NSApplication.shared
        let a = ventana(), b = ventana()
        let presentador = SuperposicionesBrida(pilaDeshacer: PilaDeshacer())
        let id = UUID()
        defer { presentador.quitar(id) }
        presentador.mostrar(SuperposicionesBrida.Capa(id: id, tipo: .hoja, titulo: "Hoja de prueba",
                                                      contenido: AnyView(Text("Contenido")), cerrar: {}), en: a)
        #expect(SuperposicionesBrida.hayCapaAbierta(en: a))
        #expect(!SuperposicionesBrida.hayCapaAbierta(en: b))
        #expect(EscapeBrida.algoDelante(en: a))
        #expect(!EscapeBrida.algoDelante(en: b), "una hoja en otra ventana no bloquea esta")
    }
}

@MainActor
@Suite("Escape en Estudio y Descargas", .serialized, .estadoCompartidoEnSerie)
struct EscapeEstudioYDescargasTests {
    private static func trabajo(modalidad: ModalidadEstudio, estado: EstadoTrabajo = .ejecutando) -> TrabajoEstudio {
        TrabajoEstudio(jobId: "trabajo-prueba", estado: estado, paso: nil, hechos: 0, total: 1,
                       vistaPrevia: nil, salidas: [], semilla: nil, metricas: nil, error: nil,
                       cancelable: true, espera: nil, aplazado: nil, efimero: false, guardada: false,
                       descartada: false, efimeraHuella: nil, modalidad: modalidad, pista: nil)
    }

    private func carpeta() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("escape-detalles-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func esperar(_ condicion: @escaping @MainActor () -> Bool) async -> Bool {
        let limite = ContinuousClock.now + .seconds(5)
        while ContinuousClock.now < limite {
            if condicion() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return condicion()
    }

    @Test("Escape no cancela el trabajo de otra modalidad y sí el de la visible")
    func estudioSoloCancelaLaModalidadVisible() async throws {
        let temporal = try carpeta()
        defer { try? FileManager.default.removeItem(at: temporal) }
        let entorno = CapturasInterfazTests.Entorno(idioma: .espanol, carpeta: temporal)
        let ejecutor = EjecutorCancelacionEstudio()
        let almacenes = AlmacenesEstudio.propios(en: temporal, cliente: BackendCliente(ejecutor: ejecutor))
        let estudio = almacenes.estudio
        estudio.trabajo = Self.trabajo(modalidad: .imagen)
        estudio.modalidad = .video
        let arbol = ArbolAccesible(entorno.raiz {
            EscenasEstudio.seccion(VistaEstudio(almacen: almacenes.estudio, texto: almacenes.texto,
                                                voz: almacenes.voz, tresD: almacenes.tresD))
        }, ancho: 1352, alto: 780)
        defer { arbol.cerrar() }
        try await arbol.esperar("La sección Estudio no llega a pintar") { !arbol.textos.isEmpty }

        _ = EscapeBrida.compartida.cancelar()
        try? await Task.sleep(for: .milliseconds(120))
        #expect(estudio.cancelacionesMismaSolicitudHaz == 0, "un trabajo de Imagen no se cancela desde Vídeo")
        #expect(estudio.trabajo?.estado == .ejecutando)

        estudio.modalidad = .imagen
        _ = EscapeBrida.compartida.cancelar()
        let cancelo = await esperar { estudio.cancelacionesMismaSolicitudHaz >= 1 }
        #expect(cancelo, "en la modalidad visible, Escape cancela su generación")
    }

    @Test("En Texto, Escape detiene la generación de texto visible")
    func estudioTextoDetieneLaGeneracion() async throws {
        let temporal = try carpeta()
        defer { try? FileManager.default.removeItem(at: temporal) }
        let entorno = CapturasInterfazTests.Entorno(idioma: .espanol, carpeta: temporal)
        let ejecutor = EjecutorTextoRetenido()
        let almacenes = AlmacenesEstudio.propios(en: temporal, cliente: BackendCliente(ejecutor: ejecutor))
        let texto = almacenes.texto
        await texto.cargar()
        texto.modeloId = "qwen3-8b-4bit"
        texto.prompt = "Escribe algo largo"
        texto.empezar()
        defer { texto.parar() }
        #expect(await esperar { texto.generando }, "la generación de texto debe estar en marcha")
        almacenes.estudio.modalidad = .texto
        almacenes.estudio.trabajo = Self.trabajo(modalidad: .imagen)

        let arbol = ArbolAccesible(entorno.raiz {
            EscenasEstudio.seccion(VistaEstudio(almacen: almacenes.estudio, texto: almacenes.texto,
                                                voz: almacenes.voz, tresD: almacenes.tresD))
        }, ancho: 1352, alto: 780)
        defer { arbol.cerrar() }
        try await arbol.esperar("La sección Estudio no llega a pintar") { !arbol.textos.isEmpty }

        _ = EscapeBrida.compartida.cancelar()
        #expect(await esperar { !texto.generando }, "Escape debe parar la generación de texto")
        #expect(almacenes.estudio.cancelacionesMismaSolicitudHaz == 0, "y no tocar la generación de otra modalidad")
    }

    @Test("Escape sin detalle abierto en Descargas no abre el diálogo de cancelación")
    func descargasEscapeNoPideCancelar() async throws {
        let temporal = try carpeta()
        defer { try? FileManager.default.removeItem(at: temporal) }
        let descargas = AlmacenDescargas(cliente: BackendCliente(ejecutor: EjecutorDoble { _ in nil }))
        descargas.cola = [Descarga(id: "d1", entrada: "Modelo de prueba", resumen: "Modelo de prueba",
                                   estado: "descargando", mensaje: nil, bytesTotal: 100, bytesHechos: 10,
                                   creado: nil, actualizado: nil, ident: nil, archivoDestino: nil)]
        let superposiciones = SuperposicionesBrida(pilaDeshacer: PilaDeshacer())
        let vista = ZStack {
            VistaDescargas()
            CapaSuperposiciones()
        }
        .environment(descargas)
        .environment(superposiciones)
        .environment(EstadoSecciones(defaults: DefaultsDePrueba.nuevo()))
        let arbol = ArbolAccesible(vista, ancho: 1000, alto: 600)
        defer { arbol.cerrar() }
        try await arbol.esperar("Descargas no llega a pintar") { !arbol.textos.isEmpty }
        _ = EscapeBrida.compartida.cancelar()
        try? await Task.sleep(for: .milliseconds(200))
        #expect(superposiciones.capas.isEmpty, "sin una fila elegida, Escape no abre la confirmación")
    }
}

/// Ejecutor de texto que mantiene la generación abierta hasta que se cancela.
nonisolated final class EjecutorTextoRetenido: EjecutorBackend, @unchecked Sendable {
    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        guard orden == .textoEstudio else {
            return RespuestaRunner(orden: orden, codigoSalida: 0, datos: Data("{}".utf8))
        }
        let objeto = (jsonStdin.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }) ?? [:]
        let accion = objeto["accion"] as? String ?? "estado"
        if accion == "generar" {
            for _ in 0..<500 {
                if Task.isCancelled { break }
                try? await Task.sleep(for: .milliseconds(20))
            }
            if Task.isCancelled { throw CancellationError() }
        }
        let estado = await MainActor.run { RespuestasTextoFixture.estado }
        return RespuestaRunner(orden: orden, codigoSalida: 0, datos: Data(estado.utf8))
    }
}

@MainActor
@Suite("Sugerencias del compositor", .serialized, .estadoCompartidoEnSerie)
struct SugerenciasCompositorTests {
    @Test("Flechas mueven la sugerencia y Retorno la elige sin enviar; sin sugerencias Retorno envía")
    func tecladoDeSugerencias() {
        let coordinador = CampoTextoNativoBrida.Coordinador(texto: .constant(""))
        coordinador.permiteSaltoDeLinea = true
        var envios = 0
        var movimientos: [Int] = []
        var confirmaciones = 0
        coordinador.alEnviar = { envios += 1 }
        coordinador.alMoverSugerencia = { movimientos.append($0); return true }
        coordinador.alConfirmarSugerencia = { confirmaciones += 1; return true }
        let campo = NSTextField()
        let editor = NSTextView()

        #expect(coordinador.control(campo, textView: editor, doCommandBy: #selector(NSResponder.moveDown(_:))))
        #expect(coordinador.control(campo, textView: editor, doCommandBy: #selector(NSResponder.moveUp(_:))))
        #expect(movimientos == [1, -1])
        #expect(envios == 0)

        #expect(coordinador.control(campo, textView: editor, doCommandBy: #selector(NSResponder.insertNewline(_:))))
        #expect(confirmaciones == 1)
        #expect(envios == 0, "Retorno elige la sugerencia y no envía")

        coordinador.alConfirmarSugerencia = { false }
        coordinador.alMoverSugerencia = nil
        #expect(coordinador.control(campo, textView: editor, doCommandBy: #selector(NSResponder.moveUp(_:))) == false,
                "sin sugerencias la flecha sigue su camino")
        #expect(coordinador.control(campo, textView: editor, doCommandBy: #selector(NSResponder.insertNewline(_:))))
        #expect(envios == 1, "sin sugerencias Retorno envía")
    }

    @Test("La fila elegida recorre las sugerencias en círculo y se reinicia al cambiar el texto")
    func moverSugerenciaEnCirculo() {
        let interfaz = InterfazChatVLM(leerGaleria: { [] })
        #expect(interfaz.indiceSugerenciaElegida(total: 0) == nil)
        #expect(interfaz.moverSugerencia(1, total: 0) == nil)
        #expect(interfaz.moverSugerencia(1, total: 3) == 1)
        #expect(interfaz.moverSugerencia(-1, total: 3) == 0)
        #expect(interfaz.moverSugerencia(-1, total: 3) == 2)
        #expect(interfaz.indiceSugerenciaElegida(total: 2) == 1, "si quedan menos, la última")
        interfaz.alCambiarTexto()
        #expect(interfaz.indiceSugerenciaElegida(total: 3) == 0)
    }
}

@MainActor
@Suite("Aviso de receta en Voz sin modos disponibles", .serialized, .estadoCompartidoEnSerie)
struct AvisoRecetaVozSinModosTests {
    @Test("Sin ningún modo de voz, recuperar una receta sigue enseñando el aviso y Deshacer")
    func avisoConModosVacios() async throws {
        let temporal = FileManager.default.temporaryDirectory.appendingPathComponent("aviso-voz-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporal, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporal) }
        let entorno = CapturasInterfazTests.Entorno(idioma: .espanol, carpeta: temporal)
        let estudio = AlmacenEstudio.propio(en: temporal)
        let voz = AlmacenEstudioVoz(raizGaleria: temporal, estilos: AlmacenEstilosEstudio(soloMemoria: true))
        voz.recursos = nil
        voz.carga = .listo
        voz.prompt = "Mi borrador"
        estudio.recuperarDelHistorial(EntradaHistorialEstudio(modalidad: .voz, prompt: "Otro texto"), voz: voz)
        #expect(voz.modos.isEmpty, "sin modos disponibles se toma la rama vacía de la vista")
        #expect(estudio.avisoReceta(en: .voz) != nil)
        #expect(voz.prompt == "Otro texto")

        let arbol = ArbolAccesible(entorno.raiz { EstudioVoz(almacen: voz, estudio: estudio) }, ancho: 1352, alto: 780)
        defer { arbol.cerrar() }
        let deshacer = try await arbol.nodo("Deshacer")
        ArbolAccesible.pulsar(deshacer)
        #expect(voz.prompt == "Mi borrador")
    }
}
