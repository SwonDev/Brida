// portabilidad: fixture sintético — una carpeta personal de mentira que prepara quien lanza la prueba.
//
//  TareaDePrincipioAFinTests.swift — una tarea entera desde la pantalla, con el programa, el terminal y OMP de verdad
//
//  La lanza `App/scripts/tarea-real.py`, con BRIDA_TAREA_REAL=<caso.json>: `brida`, `app` (con el terminal dentro), `carpeta` (el proyecto), `modelo`, `encargo`, `sesiones`, `salida` (las
//  capturas) y `entorno`, con el de prueba de `brida`. El modelo lo pone quien lo prepara: uno simulado que pregunta, escribe
//  «indice.html» y lo pinta de azul si se le pide.
//

import AppKit
@testable import GestorModelos
@testable import GestorModelosCore
import SwiftUI
import Testing

@Suite("Una tarea entera desde la pantalla", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct TareaDePrincipioAFinTests {
    nonisolated private static let ruta = ProcessInfo.processInfo.environment["BRIDA_TAREA_REAL"]

    private struct Caso: Decodable {
        let brida: String, app: String, carpeta: String, sesiones: String, salida: String
        let modelo: String, encargo: String
        let entorno: [String: String]
    }

    /// El `brida` de verdad con la carpeta personal de mentira.
    private struct Programa: EjecutorAgentes {
        let caso: Caso

        func ejecutar(_ orden: OrdenAgentes) async throws -> Data {
            let proceso = Process(), salida = Pipe(), entrada = Pipe(), escrito = try orden.entrada
            proceso.executableURL = URL(filePath: caso.brida)
            proceso.arguments = orden.argumentos
            proceso.environment = caso.entorno
            (proceso.standardOutput, proceso.standardInput) = (salida, entrada)
            try proceso.run()
            return try await Task.detached {
                if let escrito { try entrada.fileHandleForWriting.write(contentsOf: escrito) }
                try entrada.fileHandleForWriting.close()
                return try salida.fileHandleForReading.readToEnd() ?? Data()
            }.value
        }
    }

    /// Como en la ventana de Brida: con un diálogo encima, lo de detrás no hace caso.
    private struct ConDialogos: View {
        let panel: PanelTrabajar
        @Environment(SuperposicionesBrida.self) private var superposiciones

        var body: some View {
            ZStack {
                panel.disabled(!superposiciones.capas.isEmpty)
                CapaSuperposiciones()
            }
            .background(Estilo.fondo)
        }
    }

    @Test("Pedir, contestar, revisar, pedir arreglos, llevar, deshacer, descartar y recuperar, con el teclado", .enabled(if: Self.ruta != nil))
    func recorrido() async throws {
        let caso = try JSONDecoder().decode(Caso.self, from: Data(contentsOf: URL(filePath: try #require(Self.ruta))))
        _ = NSApplication.shared
        _ = FuentesBrida.registrar()
        FichaOffscreenCapturasTests.declararClienteAccesibilidad(true)
        defer { FichaOffscreenCapturasTests.declararClienteAccesibilidad(false) }
        for icono in IconoBrida.allCases { for lado in [12, 24, 48] { await AlmacenIconoRaster.compartido.asegurar(.init(icono: icono, lado: lado)) } }
        let motor = MotorBrida(piezas: try #require(PiezasTerminal(app: URL(filePath: caso.app))), carpeta: URL(filePath: caso.sesiones, directoryHint: .isDirectory))
        let brida = URL(filePath: caso.brida), proyecto = URL(filePath: caso.carpeta, directoryHint: .isDirectory)
        let terminal = EntornoTerminal.construir(ruta: "/usr/bin:/bin", ejecutable: brida)
        let trabajar = AlmacenTrabajar(motor: motor, defaults: DefaultsDePrueba.nuevo(), carpetas: CarpetasTrabajar(hogar: proyecto.deletingLastPathComponent()),
                                       preparar: { datos, _ in .tarea(datos, brida: brida, entorno: caso.entorno.merging(terminal) { suya, _ in suya }) })
        let cliente = AgentesCliente(ejecutor: Programa(caso: caso)), comentarios = FileManager.default.temporaryDirectory.appending(path: "real-\(UUID().uuidString)")
        let tareas = AlmacenTareas(cliente: cliente, trabajar: trabajar, cadaCuanto: .seconds(1), fichas: FichasTareas(
            cliente: cliente, comentarios: { RegistroComentarios(clave: $0, directorio: comentarios, deshacer: PilaDeshacer()) }, defaults: DefaultsDePrueba.nuevo()))
        trabajar.tareas = tareas
        let ventana = trabajar.principal, modelos: ModelosTrabajar = [ModeloTrabajar(id: caso.modelo, nombre: caso.modelo, carga: .cargado)]
        ventana.borrador.elegir(carpeta: proyecto)
        ventana.borrador.enCopia = true
        let vista = VentanaFoco(ConDialogos(panel: PanelTrabajar(almacen: trabajar, ventana: ventana, modelos: modelos, preferido: caso.modelo, programa: .listo(aviso: nil),
                                                                 acciones: AccionesTrabajar())), ancho: 1_190, alto: 760)
        defer { vista.cerrar() }

        var paso = 0
        func foto(_ nombre: String) async throws {
            try await vista.asentar()
            paso += 1
            let png = try #require(try vista.foto().imagen.representation(using: .png, properties: [:]))
            try png.write(to: URL(filePath: caso.salida).appending(path: String(format: "%02d-%@.png", paso, nombre)))
        }
        func tecla(_ letra: String, _ codigo: UInt16, _ con: NSEvent.ModifierFlags = []) async throws {
            let tecla = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: con, timestamp: 0, windowNumber: vista.window.windowNumber, context: nil,
                                                      characters: letra, charactersIgnoringModifiers: letra, isARepeat: false, keyCode: codigo))
            if !con.contains(.command) || !vista.window.performKeyEquivalent(with: tecla) { vista.window.sendEvent(tecla) }
            try await vista.asentar()
        }
        func escribir(_ texto: String) async throws {
            try await esperar("un campo con el teclado") { vista.window.firstResponder is NSTextView }
            (vista.window.firstResponder as? NSTextView)?.insertText(texto, replacementRange: NSRange(location: NSNotFound, length: 0))
            try await vista.asentar()
        }
        func esperar(_ que: String, _ condicion: () -> Bool) async throws {
            let limite = ContinuousClock.now + .seconds(240)
            while !condicion() {
                if ContinuousClock.now > limite {
                    try await foto("atascada")
                    Issue.record("no llega: \(que). \(tareas.tareas.map(\.fase)) \(tareas.fichas.remates) \(trabajar.sesiones.map(\.vida)) \(tareas.fallo ?? "")")
                    throw CancellationError()
                }
                try await Task.sleep(for: .milliseconds(100))
            }
        }
        func una() -> TareaBrida? { tareas.tareas.first }
        func lista() -> Bool { if case .lista = una()?.fase { true } else { false } }
        /// Con Tab hasta el botón que se llama así. Pulsarlo con Espacio es cosa de macOS, y en una ventana de prueba no llega.
        func pulsarConTab(_ que: String) async throws {
            let raiz = try #require(vista.window.contentView)
            for _ in 0..<60 {
                vista.pasarAlSiguiente()
                try await vista.asentar()
                guard let enfocado = vista.window.firstResponder as? NSView, enfocado !== raiz else { continue }
                let donde = vista.window.convertToScreen(enfocado.convert(enfocado.bounds, to: nil))
                let boton = FichaOffscreenCapturasTests.descendientes(raiz).first { FichaOffscreenCapturasTests.textoAccesible($0, "accessibilityLabel") == que }
                guard let marco = boton?.value(forKey: "accessibilityFrame") as? NSRect, donde.width < 600, marco.contains(NSPoint(x: donde.midX, y: donde.midY)) else { continue }
                _ = boton?.perform(NSSelectorFromString("accessibilityPerformPress"))
                return try await vista.asentar()
            }
            Issue.record("con Tab no se llega a «\(que)»")
        }
        let indice = proyecto.appending(path: "indice.html")
        func enLaCarpeta() -> String? { FileManager.default.contents(atPath: indice.path).map { String(decoding: $0, as: UTF8.self) } }

        // Pedir
        try await vista.asentar()
        try await escribir(caso.encargo)
        try await foto("pedir")
        try await tecla("\r", 36)
        try await esperar("la tarea") { ventana.tarea != nil && ventana.tarea == una()?.id }
        let id = try #require(una()?.id)
        try await esperar("trabaja") { una()?.fase == .trabajando && trabajar.sesion(id)?.superficie != nil }
        try await foto("trabajando")

        // Contestar
        try await esperar("pregunta") { una()?.fase == .teEspera(que: "pregunta") && una()?.preguntas.isEmpty == false }
        try await foto("pregunta")
        try await escribir("Primero el Gazpacho")
        try await tecla("\r", 36)
        try await esperar("lista", lista)
        try await foto("lista")
        #expect(enLaCarpeta() == nil, "la carpeta no cambia hasta que se diga")

        // Revisar y pedir arreglos
        try await tecla("d", 2, [.command, .shift])
        try await esperar("los cambios") { tareas.fichas.vistas[id] != nil }
        try await foto("cambios")
        try await tecla("j", 38)
        try await tecla("c", 8)
        try await escribir("Pon el título en azul")
        try await tecla("\r", 36)
        try await foto("comentado")
        try await tecla("\r", 36, .command)
        try await esperar("vuelve a trabajar") { una()?.fase == .trabajando || una()?.fase == .enEspera(motivo: "turno") }
        try await esperar("lista otra vez") { lista() && una()?.nuevoDesde != nil }
        let hecha = try #require(una()), revision = try #require(tareas.fichas.revision(de: hecha, en: ventana.id))
        try await esperar("solo lo nuevo") { revision.desde == una()?.nuevoDesde && revision.cambios?.archivos.count == 1 }
        try await foto("solo-lo-nuevo")

        // Llevar y deshacer
        try await esperar("se ha visto") { tareas.fichas.vistas[id] != nil }
        try await pulsarConTab(TextosTareas.t("gesto.llevar"))
        try await esperar("en la carpeta") { una()?.fase == .enCarpeta }
        try await foto("llevada")
        #expect(una()?.fase == .enCarpeta && enLaCarpeta() != nil)
        // Uno de verdad puede escribir el azul de muchas maneras.
        if caso.modelo == "falso" { #expect(enLaCarpeta()?.contains("blue") == true) }
        #expect(revision.prueba?.resultado != .lista, "ya está llevada: no se dice qué pasaría")
        try await pulsarConTab(TextosTareas.t("gesto.deshacer"))
        try await esperar("fuera de la carpeta", lista)
        try await foto("deshecha")
        #expect(lista() && enLaCarpeta() == nil)

        // Descartar, con algo que git ignora y no está en ningún otro sitio
        let arbol = URL(filePath: try #require(una()?.arbol))
        try Data("datos".utf8).write(to: arbol.appending(path: "base.sqlite"))
        ventana.mirarTareas()
        try await foto("conjunto")
        try await tecla("\u{7F}", 51)
        try await foto("descartar")
        // Retorno no confirma lo que borra: hay que ir al botón.
        try await pulsarConTab(TextosTareas.t("gesto.descartar"))
        try await esperar("se nombra") { tareas.fichas.remates[id] == nil && !tareas.fichas.ocupadas.contains(id) }
        try await foto("descartar-que-se-pierde")
        #expect(una()?.fase != .descartada, "primero se nombra")
        try await pulsarConTab(TextosTareas.t("gesto.descartar"))
        try await esperar("descartada") { una()?.fase == .descartada }
        try await foto("descartada")
        #expect(trabajar.destinos(en: ventana).contains(.conjunto))
        await tareas.hacer(.recuperar, con: try #require(una()))
        #expect(lista() && FileManager.default.fileExists(atPath: arbol.appending(path: "indice.html").path))
        try await foto("recuperada")
        _ = await tareas.descartar(try #require(una()), confirmado: true)
        for viva in try await motor.vivas() { try await motor.terminar(viva.id, aLaFuerza: false) }
    }
}
