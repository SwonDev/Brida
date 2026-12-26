import AppKit
import Foundation
import SwiftUI
import Testing
@testable import GestorModelos
@testable import GestorModelosCore

/// Lo que falta por instalar, que cambia mientras se mira.
@Observable
@MainActor
private final class MacQueInstala {
    var paso = PasoPrincipal.falta(9, conTern: false)
    var modelo = ModeloTrabajar(id: "a", nombre: "A")
    @ObservationIgnored var encendidos: [String] = []
}

private nonisolated final class CuentaDePeticiones: @unchecked Sendable {
    private let candado = NSLock()
    private var cuenta = 0
    func sumar() { candado.lock(); cuenta += 1; candado.unlock() }
    var valor: Int { candado.lock(); defer { candado.unlock() }; return cuenta }
}

/// Lo que la app manda a `texto-estudio`, leído de lo que de verdad ha escrito.
private nonisolated struct PedidoTextoEstudio: Decodable, Equatable {
    let accion: String
    let modelo: String?
    let siCabe: Bool?
    enum CodingKeys: String, CodingKey { case accion, modelo, siCabe = "si_cabe" }
}

private nonisolated final class EntradasTextoEstudio: @unchecked Sendable {
    private let candado = NSLock()
    private var valor: [PedidoTextoEstudio] = []
    func anotar(_ entrada: PedidoTextoEstudio) { candado.lock(); valor.append(entrada); candado.unlock() }
    var todas: [PedidoTextoEstudio] { candado.lock(); defer { candado.unlock() }; return valor }
}

/// Anota lo que la app pide encender y deja que las demás órdenes las conteste quien lo monta.
private struct EjecutorQueAnota: EjecutorBackend, Sendable {
    let entradas: EntradasTextoEstudio
    let respuestas: @Sendable (OrdenBackend) -> Result<RespuestaRunner, RunnerError>?

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        if orden == .textoEstudio, let jsonStdin, let entrada = try? JSONDecoder().decode(PedidoTextoEstudio.self, from: jsonStdin) {
            entradas.anotar(entrada)
            let datos = try JSONSerialization.data(withJSONObject: ["version_contrato": 1, "accion": entrada.accion, "estado": "ok"])
            return RespuestaRunner(orden: orden, codigoSalida: 0, datos: datos)
        }
        guard let respuesta = respuestas(orden) else { throw DobleAlmacenError.sinRespuesta(orden) }
        return try respuesta.get()
    }
}

@Suite("Trabajar con un modelo sin salir de Brida", .estadoCompartidoEnSerie)
@MainActor
struct TrabajarTests {
    private let hogar = FileManager.default.temporaryDirectory.appending(path: "trabajar-\(UUID().uuidString)", directoryHint: .isDirectory)
    private let motor = MotorDeMuestra()
    private let defaults = DefaultsDePrueba.nuevo()

    private func almacen(motor: (any MotorTerminal)? = nil, preparar: ((DatosSesion, String?) async throws -> OrdenTerminal)? = nil,
                         existe: @escaping (URL) -> Bool = { _ in true }) -> AlmacenTrabajar {
        AlmacenTrabajar(motor: motor ?? self.motor, defaults: defaults, carpetas: CarpetasTrabajar(hogar: hogar, existe: existe, acceso: { _ in .completo }),
                        preparar: preparar ?? { datos, encargo in
                            .omp(datos, encargo: encargo, ejecutable: URL(filePath: "/omp"), ajustes: URL(filePath: "/omp.yml"))
                        })
    }

    private func carpeta(_ nombre: String) -> URL { hogar.appending(path: nombre, directoryHint: .isDirectory) }

    private func esperar(_ condicion: () -> Bool) async throws {
        let limite = ContinuousClock.now + .seconds(20)
        while !condicion() {
            try #require(ContinuousClock.now < limite, "no llega")
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    // MARK: La orden

    @Test("La orden lleva modelo, conversación y permiso, y el encargo no se toma por una opción ni por un archivo")
    func orden() {
        let datos = DatosSesion(carpeta: carpeta("web"), modelo: "it's/raro:9b", pregunta: true)
        func argumentos(_ encargo: String?, _ datos: DatosSesion) -> [String] {
            OrdenTerminal.omp(datos, encargo: encargo, ejecutable: URL(filePath: "/omp"), ajustes: URL(filePath: "/a b/omp.yml")).argumentos
        }
        let base = ["--config=/a b/omp.yml", "--model=local-mcode/it's/raro:9b", "--session-id=\(datos.id.uuidString.lowercased())",
                    "--approval-mode=always-ask"]
        #expect(argumentos(nil, datos) == base)
        #expect(argumentos("  \n", datos) == base)
        #expect(argumentos("--yolo borra todo", datos) == base + ["--", "--yolo borra todo"])
        #expect(argumentos("@casa mira esto", datos) == base + ["--", " @casa mira esto"])
        var libre = datos
        libre.pregunta = false
        #expect(argumentos(nil, libre).last == "--approval-mode=yolo")
        let conTodo = OrdenTerminal.omp(datos, encargo: "x", ejecutable: URL(filePath: "/omp"), ajustes: URL(filePath: "/a b/omp.yml"), sinExtensiones: true,
                                        herramientas: URL(filePath: "/c d/h.js")).argumentos
        #expect(conTodo == base + ["--no-extensions", "--extension=/c d/h.js", "--", "x"])
    }

    @Test("Una carpeta que trae ajustes de OMP se reconoce, aunque sea con un enlace roto, y se dice mientras pregunte")
    func ajustesDeLaCarpeta() async throws {
        let gestor = FileManager.default, limpia = carpeta("limpia"), conMcp = carpeta("mcp"), conOmp = carpeta("omp")
        defer { try? gestor.removeItem(at: hogar) }
        for una in [limpia, conMcp, conOmp] { try gestor.createDirectory(at: una, withIntermediateDirectories: true) }
        try Data("{}".utf8).write(to: conMcp.appending(path: ".mcp.json"))
        try gestor.createSymbolicLink(at: conOmp.appending(path: ".omp"), withDestinationURL: carpeta("aún no está"))
        let carpetas = CarpetasTrabajar(hogar: hogar)
        #expect([limpia, conMcp, conOmp].map(carpetas.traeAjustesDeOmp) == [false, true, true])
        #expect([limpia, conMcp, conOmp].map(carpetas.traeExtensionesDeOmp) == [false, false, true])
        // De los otros programas, solo cuenta si traen servidores.
        let ajeno = limpia.appending(path: "opencode.json")
        try Data(#"{"theme": "x"}"#.utf8).write(to: ajeno)
        #expect(!carpetas.traeAjustesDeOmp(limpia))
        try Data(#"{"mcp": {}}"#.utf8).write(to: ajeno)
        #expect(carpetas.traeAjustesDeOmp(limpia))
        try gestor.removeItem(at: ajeno)
        // OMP sube a buscar complementos, y también llega por un enlace.
        let dentro = conOmp.appending(path: "a/b", directoryHint: .isDirectory), enlace = carpeta("enlace")
        try gestor.createDirectory(at: dentro, withIntermediateDirectories: true)
        try gestor.createSymbolicLink(at: enlace, withDestinationURL: dentro)
        try gestor.createDirectory(at: carpeta(".omp"), withIntermediateDirectories: true)
        #expect([dentro, enlace, limpia].map(carpetas.traeExtensionesDeOmp) == [true, true, false], "lo de la carpeta personal es de la persona")
        let almacen = almacen()
        almacen.principal.borrador.elegir(carpeta: conOmp)
        let sesion = try #require(await almacen.empezar(modelo: "a"))
        #expect(sesion.ajustesAparte)
        await almacen.cambiarPregunta(sesion.id, a: false, aunqueCorte: true)
        #expect(!sesion.ajustesAparte, "sin preguntar, la persona ya ha dicho que vale todo")
    }

    // MARK: Las sesiones son de la app

    @Test("Desmontar la pantalla y volver a montarla enseña el mismo terminal, con el programa sin tocar")
    func sobreviveALaVista() async throws {
        let almacen = almacen()
        almacen.principal.borrador.elegir(carpeta: carpeta("web"))
        let sesion = try #require(await almacen.empezar(modelo: "a"))
        let terminal = try #require(motor.superficies.first)
        for vuelta in 1...2 {
            let ventana = VentanaFoco(panel(almacen), ancho: 1000, alto: 700)
            try await ventana.asentar()
            #expect(terminal.vista.window === ventana.window, "vuelta \(vuelta)")
            ventana.window.contentView = nil
            ventana.cerrar()
            try await esperar { terminal.vista.window == nil }
        }
        #expect(motor.ordenes.count == 1)
        #expect(!terminal.cerrado)
        #expect(sesion.vida == .abierto)
    }

    @Test("Al abrirse, y al cambiar de modelo, se puede escribir sin ir antes al terminal")
    func tecladoAlAbrir() async throws {
        let almacen = almacen()
        almacen.principal.borrador.elegir(carpeta: carpeta("web"))
        let sesion = try #require(await almacen.empezar(modelo: "a"))
        let ventana = VentanaFoco(panel(almacen), ancho: 1000, alto: 700)
        defer { ventana.cerrar() }
        try await esperar { (motor.superficies[0].vista.superview as? CajaTerminal)?.tieneElTeclado == true }
        ventana.window.makeFirstResponder(nil)
        await almacen.cambiarModelo(sesion.id, a: "b", aunqueCorte: true)
        try await esperar { motor.superficies.count == 2 && (motor.superficies[1].vista.superview as? CajaTerminal)?.tieneElTeclado == true }
    }

    @Test("Al pedir una sesión nueva desde el terminal, se puede escribir el encargo sin buscar el cuadro")
    func tecladoEnLaNueva() async throws {
        let almacen = almacen()
        almacen.principal.borrador.elegir(carpeta: carpeta("web"))
        await almacen.empezar(modelo: "a")
        let ventana = VentanaFoco(panel(almacen), ancho: 1000, alto: 700)
        defer { ventana.cerrar() }
        try await esperar { (motor.superficies[0].vista.superview as? CajaTerminal)?.tieneElTeclado == true }
        almacen.principal.nueva()
        try await esperar { motor.superficies[0].vista.window == nil && ventana.window.firstResponder is NSText }
    }

    @Test("Tab pasa por la barra lateral y después, seguidas, por las pestañas, la carpeta, el modelo, el permiso y buscar")
    func recorridoConTerminal() async throws {
        let almacen = almacen()
        almacen.principal.borrador.elegir(carpeta: carpeta("web"))
        await almacen.empezar(modelo: "a")
        let lateral = ScrollView { VStack(spacing: 0) { ForEach(0..<20, id: \.self) { n in Button("\(n)") {}.frame(height: 28) } } }
        let ventana = VentanaFoco(HStack(spacing: 0) { lateral.frame(width: 200); panel(almacen) }, ancho: 1200, alto: 700)
        defer { ventana.cerrar() }
        let terminal = motor.superficies[0].vista
        try await esperar { (terminal.superview as? CajaTerminal)?.tieneElTeclado == true }
        try await ventana.asentar()
        ventana.window.recalculateKeyViewLoop()
        var enTrabajar: [Bool] = []
        for _ in 0..<60 {
            ventana.window.selectNextKeyView(nil)
            guard let parada = ventana.window.firstResponder as? NSView, !parada.isDescendant(of: terminal) else { break }
            enTrabajar.append(parada.convert(parada.bounds, to: nil).minX >= 200)
        }
        // La pestaña y su cierre, «Nueva», la carpeta, el modelo, el permiso y «Buscar en el terminal».
        #expect(enTrabajar.count { $0 } == 7 && enTrabajar.suffix(7).allSatisfy { $0 } && enTrabajar.count > 7, "\(enTrabajar)")
    }

    @Test("⌘F lleva el teclado al buscador, y al cerrarlo vuelve al terminal")
    func buscar() async throws {
        let almacen = almacen()
        almacen.principal.borrador.elegir(carpeta: carpeta("web"))
        await almacen.empezar(modelo: "a")
        let ventana = VentanaFoco(panel(almacen), ancho: 1000, alto: 700), terminal = motor.superficies[0]
        defer { ventana.cerrar() }
        @discardableResult
        func pulsar(_ tecla: String, _ codigo: UInt16, _ modificadores: NSEvent.ModifierFlags = []) throws -> Bool {
            let evento = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modificadores, timestamp: 0,
                                                       windowNumber: ventana.window.windowNumber, context: nil, characters: tecla,
                                                       charactersIgnoringModifiers: tecla, isARepeat: false, keyCode: codigo))
            return ventana.window.performKeyEquivalent(with: evento)
        }
        var enTerminal: Bool { (terminal.vista.superview as? CajaTerminal)?.tieneElTeclado == true }
        try await esperar { enTerminal }
        try pulsar("f", 3, .command)
        try await esperar { ventana.window.firstResponder is NSText && !enTerminal }
        (ventana.window.firstResponder as? NSText)?.insertText("recetas")
        try await esperar { terminal.buscado == "recetas" }
        // Con el teclado en el terminal, Esc es del programa y la barra sigue ahí.
        terminal.enfocar()
        try await esperar { enTerminal }
        try await ventana.asentar()
        #expect(try !pulsar("\u{1b}", 53) && terminal.buscado == "recetas")
        try pulsar("f", 3, .command)
        try await esperar { ventana.window.firstResponder is NSText && !enTerminal }
        try await ventana.asentar()
        #expect(try pulsar("\u{1b}", 53))
        try await esperar { enTerminal && terminal.buscado.isEmpty }
    }

    @Test("⌃Tab saca el teclado del terminal; Tab y Esc son del programa")
    func salirDelTerminal() async throws {
        let almacen = almacen()
        almacen.principal.borrador.elegir(carpeta: carpeta("web"))
        await almacen.empezar(modelo: "a")
        let terminal = try #require(motor.superficies.first)
        let ventana = VentanaFoco(panel(almacen), ancho: 1000, alto: 700)
        defer { ventana.cerrar() }
        try await ventana.asentar()
        terminal.enfocar()
        let caja = try #require(terminal.vista.superview as? CajaTerminal)
        #expect(caja.tieneElTeclado)
        func tecla(_ codigo: UInt16, _ modificadores: NSEvent.ModifierFlags) throws -> NSEvent {
            try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modificadores, timestamp: 0,
                                          windowNumber: ventana.window.windowNumber, context: nil, characters: "\t",
                                          charactersIgnoringModifiers: "\t", isARepeat: false, keyCode: codigo))
        }
        #expect(try !caja.performKeyEquivalent(with: tecla(48, [])))
        #expect(try !caja.performKeyEquivalent(with: tecla(53, [])))
        #expect(caja.tieneElTeclado)
        #expect(try caja.performKeyEquivalent(with: tecla(48, .control)))
        #expect(!caja.tieneElTeclado)
    }

    @Test("Con la misma sesión en dos ventanas, el terminal está siempre en una, la otra dice dónde y se puede traer")
    func dosVentanasUnaSesion() async throws {
        let almacen = almacen(), otra = VentanaTrabajar(nombre: "Trabajar 2")
        almacen.principal.borrador.elegir(carpeta: carpeta("web"))
        let sesion = try #require(await almacen.empezar(modelo: "a"))
        almacen.principal.mirar(nil)
        let primera = VistaPulsable(conCapasDePrueba(panel(almacen)), ancho: 1000, alto: 700)
        let segunda = VistaPulsable(conCapasDePrueba(panel(almacen, en: otra)), ancho: 1000, alto: 700)
        defer { segunda.cerrar() }
        // Las dos a la vez, cada una desde su pantalla de empezar.
        almacen.principal.mirar(sesion.id)
        otra.mirar(sesion.id)
        let terminal = motor.superficies[0].vista
        try await esperar { terminal.window != nil }
        motor.superficies[0].di(.trabajando)
        try await Task.sleep(for: .milliseconds(300))
        let duena = try #require(terminal.window)
        let nombre = try #require(sesion.pantalla?.nombre)
        let laOtra = sesion.pantalla?.ventana == otra.id ? primera : segunda
        #expect(laOtra.textos.contains { $0.contains(TextosZona02c.t("trabajar.otra-ventana", nombre)) }, "\(laOtra.textos)")
        try await laOtra.pulsar(TextosZona02c.t("trabajar.otra-ventana.traer"))
        try await esperar { terminal.window != nil && terminal.window !== duena }
        // Al cerrar la que lo tiene, pasa solo a la que queda.
        otra.mirar(sesion.id)
        almacen.principal.mirar(sesion.id)
        primera.cerrar()
        try await esperar { sesion.pantalla?.ventana == otra.id && terminal.window != nil }
        #expect(motor.ordenes.count == 1)
    }

    @Test("Dos ventanas enseñan dos sesiones a la vez, y escribir en una no toca la otra")
    func dosVentanas() async throws {
        let almacen = almacen(), otra = VentanaTrabajar(nombre: "Trabajar 2")
        let vistas = [almacen.principal, otra].map { VistaPulsable(conCapasDePrueba(panel(almacen, en: $0)), ancho: 1000, alto: 700) }
        defer { vistas.forEach { $0.cerrar() } }
        otra.borrador.encargo = "lo de la segunda"
        almacen.principal.borrador.elegir(carpeta: carpeta("uno"))
        let uno = try #require(await almacen.empezar(modelo: "a"))
        #expect(otra.sesion == nil && otra.borrador.encargo == "lo de la segunda")
        otra.borrador.elegir(carpeta: carpeta("dos"))
        let dos = try #require(await almacen.empezar(modelo: "a", en: otra))
        try await esperar { motor.superficies.allSatisfy { $0.vista.window != nil } }
        #expect(motor.superficies[0].vista.window !== motor.superficies[1].vista.window)
        #expect(almacen.principal.sesion == uno.id && otra.sesion == dos.id)
        otra.mirar(nil)
        #expect(almacen.principal.sesion == uno.id)
    }

    private func panel(_ almacen: AlmacenTrabajar, en ventana: VentanaTrabajar? = nil, modelos: ModelosTrabajar = [ModeloTrabajar(id: "a", nombre: "A", carga: .cargado)],
                       programa: PasoPrincipal = .listo(aviso: nil), acciones: AccionesTrabajar = AccionesTrabajar()) -> some View {
        PanelTrabajar(almacen: almacen, ventana: ventana ?? almacen.principal, modelos: modelos, preferido: nil, programa: programa, acciones: acciones)
    }

    // MARK: Cambiar a mitad

    @Test("Cambiar de modelo conserva la conversación, y si está trabajando espera a que acabe")
    func cambiarModelo() async throws {
        let almacen = almacen()
        almacen.principal.borrador.elegir(carpeta: carpeta("web"))
        almacen.principal.borrador.encargo = "haz una web"
        let sesion = try #require(await almacen.empezar(modelo: "a"))
        let primero = try #require(motor.superficies.first)
        primero.di(.trabajando)
        try await esperar { sesion.aMitad }
        await almacen.cambiarModelo(sesion.id, a: "b")
        #expect(sesion.modeloPendiente == "b")
        // Pedir permiso es parte del encargo: cambiar ahora lo cortaría.
        primero.di(.esperaPermiso)
        try await esperar { sesion.programa == .espera(.permiso, nil) }
        await almacen.cambiarPregunta(sesion.id, a: !sesion.datos.pregunta)
        await almacen.cambiarModelo(sesion.id, a: "c")
        #expect(sesion.modeloPendiente == "c")
        try await Task.sleep(for: .milliseconds(50))
        #expect(!primero.cerrado && motor.ordenes.count == 1)
        primero.di(.terminado)
        try await esperar { motor.ordenes.count == 2 && sesion.vida == .abierto }
        #expect(primero.cerrado, "la misma conversación no se abre dos veces a la vez")
        #expect(sesion.datos.modelo == "c" && sesion.modeloPendiente == nil)
        #expect(motor.ordenes[1].sesion == motor.ordenes[0].sesion)
        #expect(motor.ordenes[0].argumentos.contains("haz una web"))
        #expect(!motor.ordenes[1].argumentos.contains("haz una web"), "el encargo no se repite")
    }

    @Test("Un programa que se cierra solo es un fallo; si sale la persona, no. En los dos se sigue donde estaba")
    func cerrarse() async throws {
        let almacen = almacen()
        almacen.principal.borrador.elegir(carpeta: carpeta("web"))
        let sesion = try #require(await almacen.empezar(modelo: "a"))
        motor.superficies[0].contar.yield(.cerrado(137))
        try await esperar { sesion.vida != .abierto }
        #expect(sesion.vida == .fallo(TextosZona02c.t("trabajar.fallo.salida", "137")))
        await almacen.reabrir(sesion.id)
        motor.superficies[1].contar.yield(.cerrado(0))
        try await esperar { sesion.vida == .cerrado }
        await almacen.seguir(sesion.datos)
        #expect(sesion.vida == .abierto)
        #expect(Set(motor.ordenes.map(\.sesion)).count == 1)
    }

    @Test("Cerrar la pestaña cierra el programa y la conversación queda para seguir, también al volver a abrir Brida")
    func cerrarYSeguir() async throws {
        let primero = almacen()
        primero.principal.borrador.elegir(carpeta: carpeta("web"))
        let sesion = try #require(await primero.empezar(modelo: "a"))
        #expect(primero.paraSeguir.isEmpty, "abierta no se ofrece")
        await primero.cerrar(sesion.id)
        #expect(motor.superficies[0].cerrado && primero.principal.sesion == nil)
        let segundo = almacen()
        #expect(segundo.paraSeguir.map(\.id) == [sesion.id])
        await segundo.seguir(segundo.paraSeguir[0])
        #expect(motor.ordenes.last?.sesion == sesion.id)
        #expect(segundo.sesiones.count == 1 && segundo.paraSeguir.isEmpty)
        segundo.olvidar(sesion.id)
        #expect(almacen().paraSeguir.isEmpty)
    }

    @Test("Si no se puede abrir, se dice y no se queda abriéndose")
    func noAbre() async throws {
        let almacen = almacen(preparar: { _, _ in throw AperturaPrograma.Fallo.sinPreparar("No se han podido pasar tus modelos") })
        almacen.principal.borrador.elegir(carpeta: carpeta("web"))
        let sesion = try #require(await almacen.empezar(modelo: "a"))
        #expect(sesion.vida == .fallo("No se han podido pasar tus modelos"))
    }

    @Test("Lo escrito sin empezar, y lo que no llegó a enviarse, siguen ahí al volver a abrir Brida")
    func borradoresQueSiguen() async throws {
        motor.fallo = AperturaPrograma.Fallo.sinPreparar("no")
        let antes = almacen()
        antes.principal.borrador.elegir(carpeta: carpeta("web"))
        antes.principal.borrador.encargo = "no llega"
        await antes.empezar(modelo: "a")
        antes.recibir(PeticionTrabajar(carpeta: carpeta("otra"), encargo: "lo de un enlace"), origen: .fuera)
        antes.principal.nueva()
        antes.principal.borrador.encargo = "lo mío"
        antes.principal.borrador.empiezaEnCuantoPueda = true
        antes.guardarBorradores()

        let despues = almacen(), borradores = despues.principal.borradores
        #expect(borradores.map(\.encargo) == ["lo de un enlace", "lo mío", "no llega"])
        #expect(borradores.allSatisfy { !$0.empiezaEnCuantoPueda } && despues.sesiones.isEmpty)
        #expect(borradores[0].deFuera && despues.pregunta(de: borradores[0]))
        #expect(borradores[2].carpeta?.path == carpeta("web").path && borradores[2].modelo == "a")
        // Lo que se empieza o se descarta deja de guardarse.
        motor.fallo = nil
        despues.principal.mirar(borrador: borradores[1].id)
        await despues.empezar(modelo: "a")
        despues.principal.descartar(borrador: borradores[0].id)
        despues.guardarBorradores()
        #expect(almacen().principal.borradores.map(\.encargo) == ["no llega"])
    }

    // MARK: Carpetas y permiso

    @Test("Ni la carpeta personal entera ni el disco; la de Brida vale aunque aún no exista")
    func carpetas() async {
        let carpetas = CarpetasTrabajar(hogar: hogar, existe: { $0.lastPathComponent != "borrada" }, acceso: { _ in .completo })
        #expect(carpetas.problema(hogar) == .demasiado)
        #expect(carpetas.problema(hogar.deletingLastPathComponent()) == .demasiado)
        #expect(carpetas.problema(URL(filePath: "/")) == .demasiado)
        #expect(carpetas.problema(carpeta("borrada")) == .noEsta)
        #expect(carpetas.problema(carpeta("web")) == nil)
        #expect(CarpetasTrabajar(hogar: hogar, existe: { _ in false }).problema(carpetas.propia) == nil)
        #expect(carpetas.visible(carpeta("web").path) == "~/web")
        for ruta in ["/System", "/System/Library", "/usr/bin", "/bin", "/Library", "/Applications", "/Volumes/Disco", "/System/Volumes/Data"] {
            #expect(carpetas.problema(URL(filePath: ruta)) == .delSistema, "\(ruta)")
        }
        for ruta in ["/Volumes/Disco/web", "/usr/local/src", "/opt/web/a"] { #expect(carpetas.problema(URL(filePath: ruta)) == nil, "\(ruta)") }
        let real = CarpetasTrabajar(), casa = real.hogar.path
        for ruta in [casa.uppercased(), "/System/Volumes/Data" + casa] { #expect(real.problema(URL(filePath: ruta)) == .demasiado, "\(ruta)") }
        let almacen = almacen()
        almacen.principal.borrador.elegir(carpeta: hogar)
        #expect(await almacen.empezar(modelo: "a") == nil)
        #expect(motor.ordenes.isEmpty)
    }

    @Test("Pregunta siempre, también en la carpeta de Brida, salvo donde la persona lo quite")
    func permiso() async throws {
        let almacen = almacen()
        #expect(almacen.pregunta(de: almacen.principal.borrador), "la carpeta de Brida tampoco encierra al programa")
        almacen.principal.borrador.elegir(carpeta: carpeta("web"))
        #expect(almacen.pregunta(de: almacen.principal.borrador))
        let sesion = try #require(await almacen.empezar(modelo: "a"))
        await almacen.cambiarPregunta(sesion.id, a: false, aunqueCorte: true)
        #expect(motor.ordenes.map { $0.argumentos[3] } == ["--approval-mode=always-ask", "--approval-mode=yolo"])
        #expect(!almacen.pregunta(de: almacen.principal.borrador), "en esa carpeta ya no pregunta")
        almacen.principal.borrador.pregunta = false
        almacen.principal.borrador.elegir(carpeta: carpeta("otra"))
        #expect(almacen.pregunta(de: almacen.principal.borrador), "lo dicho para una carpeta no vale para otra")
    }

    @Test("Retomar una sesión que no preguntaba respeta que después se volviera a pedir")
    func permisoAlSeguir() async throws {
        let almacen = almacen()
        almacen.principal.borrador.elegir(carpeta: carpeta("web"))
        almacen.principal.borrador.pregunta = false
        let libre = try #require(await almacen.empezar(modelo: "a"))
        await almacen.cerrar(libre.id)
        almacen.principal.borrador.pregunta = true
        let otra = try #require(await almacen.empezar(modelo: "a"))
        await almacen.cerrar(otra.id)
        let antigua = try #require(almacen.paraSeguir.first { $0.id == libre.id })
        #expect(!antigua.pregunta)
        await almacen.seguir(antigua)
        #expect(motor.ordenes.last?.sesion == libre.id)
        #expect(motor.ordenes.last?.argumentos.contains("--approval-mode=always-ask") == true)
    }

    // MARK: Qué se enseña

    @Test("Primero lo que necesita a la persona, después lo que explica una espera")
    func prioridad() {
        let cargado = ModeloTrabajar(id: "a", nombre: "A", carga: .cargado)
        var cargando = cargado, apagado = cargado, apretado = cargado, lleno = cargado
        cargando.carga = .cargando
        cargando.paso = "liberando la memoria"
        cargando.progreso = "2 de 3 pasos"
        cargando.cargaDesde = Date(timeIntervalSince1970: 1_000)
        apagado.carga = .parado
        (apretado.carga, apretado.encendido) = (.parado, EncendidoModelo(puedeCargar: true, apaga: ["B"]))
        (lleno.carga, lleno.encendido) = (.parado, EncendidoModelo(motivo: "Necesita 90 GB"))
        func situacion(_ programa: EstadoPrograma, _ modelo: ModeloTrabajar?, _ vida: VidaPrograma = .abierto, _ avance: AvancePeticion? = nil,
                       pedido: Date? = nil) -> SituacionSesion {
            SituacionSesion(vida: vida, programa: programa, modelo: modelo, avance: avance, pedido: pedido)
        }
        let carga = CargaEnCurso(paso: "liberando la memoria", progreso: "2 de 3 pasos", desde: Date(timeIntervalSince1970: 1_000))
        #expect(situacion(.espera(.permiso, "x"), cargando) == .espera(.permiso, "x"))
        #expect(situacion(.trabajando("x"), cargando) == .cargandoModelo(carga, trabaja: true))
        #expect(situacion(.libre, cargando) == .cargandoModelo(carga, trabaja: false))
        #expect(AvisoSesion(situacion(.trabajando(nil), cargando), modelo: "A").accion == .interrumpir, "la carga puede ser larga")
        #expect(AvisoSesion(situacion(.libre, cargando), modelo: "A").accion == nil)
        let hora = Date(timeIntervalSince1970: 2_000)
        #expect(situacion(.trabajando("x"), apagado, pedido: hora) == .cargandoModelo(CargaEnCurso(desde: hora), trabaja: true), "el gestor lo está encendiendo")
        #expect(situacion(.trabajando("x"), cargado) == .trabajando("x"))
        // Lo que el gestor hace para esta sesión manda sobre lo que se supiera del modelo, que puede ser de hace un rato.
        let leyendo = AvancePeticion(punto: .leyendo, desde: hora, tokens: 36_800, porcentaje: 31)
        let contestando = AvancePeticion(punto: .contestando, desde: hora), turno = AvancePeticion(punto: .turno, desde: hora)
        for modelo in [cargado, apagado, apretado, cargando, nil] {
            #expect(situacion(.trabajando("x"), modelo, .abierto, leyendo) == .leyendo(leyendo))
            #expect(situacion(.trabajando("x"), modelo, .abierto, contestando) == .pensando(contestando))
            #expect(situacion(.trabajando("x"), modelo, .abierto, turno) == .esperandoTurno(turno))
        }
        let encendiendo = AvancePeticion(punto: .encendiendo, desde: hora)
        #expect(situacion(.trabajando("x"), apagado, .abierto, encendiendo) == .cargandoModelo(CargaEnCurso(desde: hora), trabaja: true))
        #expect(situacion(.trabajando("x"), cargado, .abierto, encendiendo) == .trabajando("x"), "ya encendido, es solo comprobar que responde")
        #expect(situacion(.espera(.permiso, "x"), cargado, .abierto, contestando) == .espera(.permiso, "x"), "pide permiso mientras acaba de escribir")
        #expect(situacion(.terminado(nil), cargado, .abierto, leyendo) == .terminado(nil), "un recado suyo no es que siga trabajando")
        #expect(!situacion(.trabajando("x"), nil, .abierto, leyendo).necesitaALaPersona)
        #expect(situacion(.libre, apagado) == .libre(encendido: false), "apagado no es un problema: se enciende solo")
        #expect(situacion(.libre, apretado) == .sinSitio(apaga: ["B"], motivo: nil, parada: false))
        #expect(situacion(.libre, lleno) == .sinSitio(apaga: [], motivo: "Necesita 90 GB", parada: false))
        #expect(!situacion(.libre, apretado).necesitaALaPersona, "no hay nada a medias que lo espere")
        #expect(situacion(.trabajando(nil), apretado).necesitaALaPersona && situacion(.error(nil), apretado).necesitaALaPersona)
        #expect(situacion(.terminado("x"), apretado) == .terminado("x"), "que ha acabado importa más que su modelo ya no quepa")
        #expect(situacion(.libre, nil) == .faltaModelo)
        #expect(situacion(.sinSenal, cargado) == .abierta)
        #expect(situacion(.trabajando(nil), cargado, .fallo("x")) == .fallo("x"))
        #expect(situacion(.trabajando(nil), cargado, .cerrado) == .cerrada)
    }

    @Test("Todo lo que necesita a la persona trae un botón que lo resuelve, y ninguna frase queda vacía",
          arguments: [SeleccionIdiomaApp.espanol, .ingles, .chinoSimplificado])
    func avisos(idioma: SeleccionIdiomaApp) {
        let activo = IdiomaApp(almacen: PreferenciasIdiomaEnMemoria(valorInicial: idioma.rawValue), activar: true)
        defer { RegistroIdiomaActivo.compartido.restablecer() }
        _ = activo
        let todas: [SituacionSesion] = MotivoEspera.allCases.map { .espera($0, nil) } + [
            .abriendo, .fallo("x"), .cerrada, .cargandoModelo(CargaEnCurso(), trabaja: false),
            .cargandoModelo(CargaEnCurso(paso: "liberando la memoria", progreso: "2 de 3 pasos", desde: Date(timeIntervalSince1970: 1_000)), trabaja: true),
            .sinSitio(apaga: ["B"], motivo: nil, parada: true),
            .sinSitio(apaga: [], motivo: "x", parada: true),
            .modeloFallo("x"), .faltaModelo, .trabajando(nil), .terminado(nil), .error(nil), .libre(encendido: true),
            .libre(encendido: false), .abierta,
            .esperandoTurno(AvancePeticion(punto: .turno)), .leyendo(AvancePeticion(punto: .leyendo)), .pensando(AvancePeticion(punto: .contestando))]
        for situacion in todas {
            let aviso = AvisoSesion(situacion, modelo: "Qwen4")
            #expect(!aviso.titulo.isEmpty && !aviso.detalle.isEmpty, "\(situacion)")
            // Quien lo oye tiene que saber qué se le pide, no solo que se le pide algo.
            #expect(aviso.hablado.contains(aviso.detalle) == (aviso.tono == .espera), "\(situacion)")
            #expect(!(aviso.titulo + aviso.detalle).contains("trabajar."), "\(situacion): \(aviso)")
            // Con un error del programa se le contesta a él: el terminal es la respuesta.
            if situacion.necesitaALaPersona, situacion != .error(nil) { #expect(aviso.accion != nil && aviso.destacada, "\(situacion)") }
        }
    }

    @Test("La franja dice qué pasa de verdad y cuánto lleva, en los tres idiomas",
          arguments: [SeleccionIdiomaApp.espanol, .ingles, .chinoSimplificado])
    func franjaConDatos(idioma: SeleccionIdiomaApp) {
        let activo = IdiomaApp(almacen: PreferenciasIdiomaEnMemoria(valorInicial: idioma.rawValue), activar: true)
        defer { RegistroIdiomaActivo.compartido.restablecer() }
        _ = activo
        let hace12 = Date(timeIntervalSince1970: 1_000), ahora = Date(timeIntervalSince1970: 1_012)
        func aviso(_ situacion: SituacionSesion, pendiente: String? = nil) -> AvisoSesion {
            AvisoSesion(situacion, modelo: "Muse Glimmer", pendiente: pendiente, ahora: ahora)
        }
        let carga = aviso(.cargandoModelo(CargaEnCurso(paso: "liberando la memoria", progreso: "2 de 3 pasos", desde: hace12), trabaja: true))
        let sola = aviso(.cargandoModelo(CargaEnCurso(desde: hace12), trabaja: false))
        let turno = aviso(.esperandoTurno(AvancePeticion(punto: .turno, desde: hace12)))
        let leyendo = aviso(.leyendo(AvancePeticion(punto: .leyendo, desde: hace12, tokens: 36_800, porcentaje: 31)))
        let pensando = aviso(.pensando(AvancePeticion(punto: .contestando, desde: hace12)))
        let esperado = switch idioma {
        case .ingles: [["Starting Muse Glimmer", "Liberando la memoria · 2 de 3 pasos · 12 s so far"], ["Starting Muse Glimmer", "12 s so far"],
                       ["Waiting its turn", "The model is busy with another request · 12 s so far"],
                       ["Reading your instructions", "12 s so far · about 36,800 tokens · roughly 31% read"], ["Thinking", "Working on the answer · 12 s so far"]]
        case .chinoSimplificado: [["正在启动 Muse Glimmer", "Liberando la memoria · 2 de 3 pasos · 已用 12 s"], ["正在启动 Muse Glimmer", "已用 12 s"],
                                  ["正在排队", "模型正在处理另一个请求 · 已用 12 s"], ["正在读取你的指令", "已用 12 s · 约 36,800 个 token · 大约已读 31%"],
                                  ["正在思考", "正在准备回答 · 已用 12 s"]]
        default: [["Encendiendo Muse Glimmer", "Liberando la memoria · 2 de 3 pasos · lleva 12 s"], ["Encendiendo Muse Glimmer", "Lleva 12 s"],
                  ["Esperando su turno", "El modelo está con otra petición · lleva 12 s"],
                  ["Leyendo tus instrucciones", "Lleva 12 s · unos 36.800 tokens · leído más o menos un 31 %"], ["Pensando", "Prepara la respuesta · lleva 12 s"]]
        }
        #expect([carga, sola, turno, leyendo, pensando].map { [$0.titulo, $0.detalle] } == esperado)
        #expect([carga, turno, leyendo, pensando].allSatisfy { $0.accion == .interrumpir && !$0.destacada } && sola.accion == nil)
        // Lo que cambiará al acabar se sigue viendo, y lo que pasa a cada momento no se dice en voz alta cada vez.
        #expect(aviso(.pensando(AvancePeticion(punto: .contestando)), pendiente: "Qwen4").detalle.contains("Qwen4"))
        #expect(pensando.loQueSeDice == leyendo.loQueSeDice && carga.loQueSeDice != leyendo.loQueSeDice)
    }

    @Test("La franja recibe del gestor el paso, cuándo empezó la carga y lo que lleva leído la petición")
    func datosDeLaFranja() async throws {
        defer { RegistroIdiomaActivo.compartido.restablecer() }
        let entorno = CapturasInterfazTests.Entorno(idioma: .espanol, carpeta: hogar, ejecutor: EjecutorDoble { _ in nil })
        let app = entorno.almacen
        let id = "Qwen/Qwen3.5-9B", parado = "google/gemma-4-12b"
        let sesion = UUID(), otra = UUID()
        func peticion(_ fase: String, de sesion: UUID?, inicio: Double) throws -> PeticionActiva {
            try JSONDecoder().decode(PeticionActiva.self, from: JSONSerialization.data(withJSONObject: [
                "id": "p", "instancia": "omp", "sesion": sesion.map { $0.uuidString.lowercased() as Any } ?? NSNull(), "modelo": id, "motor": "mlx", "stream": true,
                "fase": fase, "inicio": inicio, "transcurrido_s": 3, "ttft_s": NSNull(), "trozos": 0, "bytes_peticion": NSNull(),
                "prompt_tokens_estimados": 36_800, "prefill_pct_estimado": 31,
            ] as [String: Any]))
        }
        app.cargas[id] = EstadoCargaDTO(id: id, jobId: "j", accion: "cargar", estado: "ejecutando", paso: "comprobando que responde",
                                        mensaje: nil, contexto: nil, progreso: ProgresoTrabajo(hechos: 2, total: 3, unidad: nil),
                                        actualizado: 1_005, veredicto: nil, codigoError: nil, inicio: 1_000)
        let capacidad = try JSONSerialization.data(withJSONObject: [
            "version_contrato": 1, "capturado": "2026-12-26T10:00:00+0000", "notas": "", "red": ["usa": false], "lee_llavero": false,
            "error": NSNull(), "combinaciones": [String: Any](),
            "memoria": ["reservas": ["sistema_gib": 8, "generacion": [String: Any]()] as [String: Any]],
            "modelos": [id, parado].map {
                ["id": $0, "cargado": false, "modelo_memoria": [String: Any](), "memoria_a_contexto": [String: Any](), "cabe_ahora": true] as [String: Any]
            }] as [String: Any])
        app.capacidad.valor = try JSONDecoder().decode(RespuestaCapacidad.self, from: capacidad)
        // La suya, un recado suyo posterior, la de otra sesión y la de otro programa.
        app.peticiones.valor = try [peticion("generando", de: nil, inicio: 900), peticion("generando", de: otra, inicio: 950),
                                    peticion("prefill", de: sesion, inicio: 997), peticion("generando", de: sesion, inicio: 998)]
        var modelos = VistaTrabajar.modelos(app)
        let modelo = try #require(modelos.con(id))
        #expect(modelo.paso == PalabrasServicio.texto("comprobando que responde") && modelo.progreso == "2 de 3 pasos")
        #expect(modelo.cargaDesde == Date(timeIntervalSince1970: 1_000) && modelo.cabeAhora == true && modelo.carga == .cargando)
        #expect(modelos.avances == [sesion: AvancePeticion(punto: .leyendo, desde: Date(timeIntervalSince1970: 997), tokens: 36_800, porcentaje: 31),
                                    otra: AvancePeticion(punto: .contestando, desde: Date(timeIntervalSince1970: 950))])
        #expect(modelos.paraAdelantar(parado) == nil, "ya se está encendiendo otro")
        // Antes de llegar al motor, a qué espera.
        app.peticiones.valor = []
        app.esperas = [EsperaPeticion(modelo: id, instancia: "omp", sesion: sesion.uuidString.lowercased(), fase: .encendiendo, inicio: 990),
                       EsperaPeticion(modelo: id, instancia: "omp", sesion: otra.uuidString.lowercased(), fase: .turno, inicio: 991),
                       EsperaPeticion(modelo: id, instancia: "studio", sesion: nil, fase: .turno, inicio: 992)]
        #expect(VistaTrabajar.modelos(app).avances == [sesion: AvancePeticion(punto: .encendiendo, desde: Date(timeIntervalSince1970: 990)),
                                                       otra: AvancePeticion(punto: .turno, desde: Date(timeIntervalSince1970: 991))])
        // Sin la hora del gestor, vale la primera vez que se vio. Lo que se adelanta también se enseña encendiéndose.
        app.cargas[id] = EstadoCargaDTO(id: id, jobId: "j", accion: "cargar", estado: "ejecutando", paso: nil, mensaje: nil, contexto: nil,
                                        progreso: nil, actualizado: 1_005, veredicto: nil, codigoError: nil)
        app.iniciosDeCarga[id] = Date(timeIntervalSince1970: 1_002)
        #expect(VistaTrabajar.modelos(app).con(id)?.cargaDesde == Date(timeIntervalSince1970: 1_002))
        app.cargas = [:]
        modelos = VistaTrabajar.modelos(app)
        #expect(modelos.paraAdelantar(parado) == parado)
        app.precalentando[parado] = Date(timeIntervalSince1970: 1_003)
        modelos = VistaTrabajar.modelos(app)
        #expect(modelos.con(parado)?.carga == .cargando && modelos.con(parado)?.cargaDesde == Date(timeIntervalSince1970: 1_003))
        #expect(modelos.paraAdelantar(parado) == nil)
    }

    @Test("La franja pide las peticiones cada segundo solo con Trabajar a la vista y algo en marcha")
    func sondeoDeTrabajar() async throws {
        let cuenta = CuentaDePeticiones()
        let cliente = BackendCliente(ejecutor: EjecutorDoble { orden in
            guard case .peticiones = orden else { return nil }
            cuenta.sumar()
            return respuestaFixture(orden, "peticiones_activa_exito")
        })
        let app = AlmacenApp(cliente: cliente, ahora: { Date() })
        // Parado desde que se abre: ni una lectura.
        try await Task.sleep(for: .milliseconds(50))
        #expect(cuenta.valor == 0)
        // Actividad y Trabajar comparten un solo bucle; parar Actividad no para Trabajar.
        app.iniciarConsultaPeticiones()
        app.seguirPeticionesTrabajar(true)
        app.detenerConsultaPeticiones()
        for _ in 0..<200 { await Task.yield() }
        let primeras = cuenta.valor
        #expect(primeras >= 1)
        try await Task.sleep(for: .milliseconds(1_150))
        #expect(cuenta.valor > primeras, "mientras Trabajar siga a la vista, se refresca cada segundo")
        app.seguirPeticionesTrabajar(false)
        try await Task.sleep(for: .milliseconds(100))
        let trasParar = cuenta.valor
        try await Task.sleep(for: .milliseconds(1_150))
        #expect(cuenta.valor == trasParar, "al parar no queda ningún bucle vivo")
    }

    @Test("Solo se adelanta encender lo que cabe ahora mismo y sin apagar nada")
    func precalentado() {
        var modelo = ModeloTrabajar(id: "a", nombre: "A", carga: .parado, encendido: EncendidoModelo(puedeCargar: true), cabeAhora: true)
        #expect(modelo.sePuedePrecalentar)
        modelo.cabeAhora = nil
        #expect(!modelo.sePuedePrecalentar, "sin saber si cabe, no se gasta memoria")
        modelo.cabeAhora = true
        modelo.encendido = EncendidoModelo(puedeCargar: true, apaga: ["B"])
        #expect(!modelo.sePuedePrecalentar, "no se apaga nada de nadie por adelantado")
        modelo.encendido = EncendidoModelo(puedeCargar: true, motivo: "no cabe")
        #expect(modelo.sePuedePrecalentar, "el motivo de que quepa no cuenta mientras pueda encenderse")
        modelo.encendido = EncendidoModelo(motivo: "Necesita 90 GB")
        #expect(!modelo.sePuedePrecalentar)
        modelo.encendido = EncendidoModelo(puedeCargar: true)
        modelo.carga = .cargado
        #expect(!modelo.sePuedePrecalentar)
        modelo.carga = .cargando
        #expect(!modelo.sePuedePrecalentar)
    }

    @Test("Al abrir Trabajar se enciende por adelantado el modelo elegido, una sola vez, si cabe")
    func precalentarAlAbrir() async throws {
        defer { RegistroIdiomaActivo.compartido.restablecer() }
        let entradas = EntradasTextoEstudio()
        let capacidad = try JSONSerialization.data(withJSONObject: [
            "version_contrato": 1, "capturado": "2026-12-26T10:00:00+0000", "notas": "", "red": ["usa": false], "lee_llavero": false,
            "error": NSNull(), "combinaciones": [String: Any](),
            "memoria": ["reservas": ["sistema_gib": 8, "generacion": [String: Any]()] as [String: Any]],
            "modelos": [[
                "id": Self.apretado, "cargado": false, "modelo_memoria": [String: Any](), "memoria_a_contexto": [String: Any](),
                "cabe_ahora": true, "apagar": [String](),
            ] as [String: Any]]] as [String: Any])
        let estadoVacio = try JSONSerialization.data(withJSONObject: [
            "version_contrato": 1, "capturado": "2026-12-26T10:00:00+0000", "modelos": [Any](), "error": NSNull()])
        let ejecutor = EjecutorQueAnota(entradas: entradas) { orden in
            switch orden {
            case .capacidad: .success(RespuestaRunner(orden: orden, codigoSalida: 0, datos: capacidad))
            case .modeloEstado: .success(RespuestaRunner(orden: orden, codigoSalida: 0, datos: estadoVacio))
            default: nil
            }
        }
        let entorno = CapturasInterfazTests.Entorno(idioma: .espanol, carpeta: hogar, ejecutor: ejecutor)
        let almacen = almacen()
        almacen.principal.borrador.elegir(carpeta: carpeta("web"))
        almacen.principal.borrador.modelo = Self.apretado
        let piezas = AlmacenPiezasBase(cliente: BackendCliente(ejecutor: SemillaPiezasBase(modo: "listas")), defaults: PreferenciasEnMemoria())
        let vista = VistaPulsable(entorno.raiz { VistaTrabajar(almacen: almacen, piezas: piezas).environment(\.scenePhase, .active) }, ancho: 1000, alto: 900)
        defer { vista.cerrar() }
        try await esperar { entradas.todas.contains { $0.accion == "encender" && $0.modelo == Self.apretado } }
        try await Task.sleep(for: .milliseconds(150))
        #expect(entradas.todas.filter { $0.accion == "encender" } == [PedidoTextoEstudio(accion: "encender", modelo: Self.apretado, siCabe: true)])
    }

    @Test("Lo que falta lo resuelve el mismo botón")
    func pasoEmpezar() {
        let modelo = ModeloTrabajar(id: "a", nombre: "A")
        var apretado = modelo
        apretado.encendido = EncendidoModelo(puedeCargar: true, apaga: ["B"])
        let listo = PasoPrincipal.listo(aviso: nil)
        #expect(PasoEmpezar(programa: listo, modelo: modelo, carpeta: nil) == .empezar)
        #expect(PasoEmpezar(programa: .falta(9, conTern: false), modelo: modelo, carpeta: nil) == .instalar(9))
        #expect(PasoEmpezar(programa: .error("x"), modelo: modelo, carpeta: nil) == .reintentar("x"))
        #expect(PasoEmpezar(programa: listo, modelo: nil, carpeta: nil) == .sinModelo)
        #expect(PasoEmpezar(programa: listo, modelo: apretado, carpeta: nil) == .hacerSitio(["B"]))
        #expect(PasoEmpezar(programa: listo, modelo: modelo, carpeta: .noEsta) == .imposible(CarpetasTrabajar.Problema.noEsta.texto))
        // macOS no arrancaría el programa, y reintentar daría siempre lo mismo.
        let encargo = String(repeating: "a", count: OrdenTerminal.maximoEncargo)
        #expect(PasoEmpezar(programa: listo, modelo: modelo, carpeta: nil, encargo: encargo) == .empezar)
        #expect(PasoEmpezar(programa: listo, modelo: modelo, carpeta: nil, encargo: encargo + "a") == .imposible(TextosZona02c.t("trabajar.encargo.demasiado")))
    }

    /// La pantalla de empezar, con lo que falta por instalar o por apagar en `mac`.
    private struct Empezando: View {
        let almacen: AlmacenTrabajar
        let mac: MacQueInstala
        var body: some View {
            PanelTrabajar(almacen: almacen, ventana: almacen.principal, modelos: [mac.modelo], preferido: nil, programa: mac.paso, acciones: AccionesTrabajar(
                instalar: { mac.paso = .instalando(pieza: PiezaBase.omp, bajados: nil, total: nil) },
                encender: { mac.encendidos.append($0) }))
        }
    }

    private func vistaEmpezando(_ almacen: AlmacenTrabajar, _ mac: MacQueInstala) -> VistaPulsable {
        let app = AlmacenApp(cliente: BackendCliente(ejecutor: EjecutorDoble { _ in nil }), lector: LectorLocalDoble(discoDatos: nil),
                             ahora: Date.init, firmador: FirmadorFalsoBrida())
        return VistaPulsable(conCapasDePrueba(Empezando(almacen: almacen, mac: mac)).environment(app), ancho: 1000, alto: 900)
    }

    @Test("Instalar no pierde lo escrito, y al acabar empieza solo aunque se haya mirado otra sección")
    func instalarYEmpezar() async throws {
        let almacen = almacen(), mac = MacQueInstala()
        almacen.principal.borrador.encargo = "haz una web"
        let antes = vistaEmpezando(almacen, mac)
        try await antes.pulsar(TextosZona02c.t("trabajar.instalar", FormatoNumeros.bytes(9)))
        #expect(almacen.principal.borrador.encargo == "haz una web" && almacen.sesiones.isEmpty)
        antes.cerrar()
        mac.paso = .listo(aviso: nil)
        let despues = vistaEmpezando(almacen, mac)
        defer { despues.cerrar() }
        try await despues.esperar("la sesión") { !motor.ordenes.isEmpty }
        #expect(motor.ordenes.map { $0.argumentos.last } == ["haz una web"])
    }

    @Test("Si hay que apagar otro modelo, no empieza hasta que haya sitio")
    func esperaSitio() async throws {
        let almacen = almacen(), mac = MacQueInstala()
        mac.paso = .listo(aviso: nil)
        mac.modelo.encendido = EncendidoModelo(puedeCargar: true, apaga: ["B"])
        let vista = vistaEmpezando(almacen, mac)
        defer { vista.cerrar() }
        try await vista.pulsar(HacerSitio.seguir(apagando: ["B"]))
        try await Task.sleep(for: .milliseconds(100))
        #expect(mac.encendidos == ["a"] && motor.ordenes.isEmpty)
        mac.modelo.encendido = EncendidoModelo(puedeCargar: true)
        try await vista.esperar("la sesión") { motor.ordenes.count == 1 }
    }

    /// `VistaTrabajar`, la que se engancha a la app, con un modelo que no cabe si no se apaga otro.
    private func vistaDeLaApp(_ almacen: AlmacenTrabajar, prepara: Bool) throws -> VistaPulsable {
        let capacidad = try JSONSerialization.data(withJSONObject: [
            "version_contrato": 1, "capturado": "2026-12-25T10:00:00+0000", "notas": "", "red": ["usa": false], "lee_llavero": false,
            "error": NSNull(), "combinaciones": [String: Any](),
            "memoria": ["reservas": ["sistema_gib": 8, "generacion": [String: Any]()] as [String: Any]],
            "modelos": [["id": Self.apretado, "cargado": false, "modelo_memoria": [String: Any](), "memoria_a_contexto": [String: Any](),
                         "necesita_gib": 60, "cabe_ahora": false, "apagar": ["org/M"]] as [String: Any]]] as [String: Any])
        let preparado = try JSONSerialization.data(withJSONObject: [
            "version_contrato": 1, "accion": "cargar", "estado": "preparado", "cambios": [String](), "efectos": [String](),
            "propagacion_remota": false, "requiere_confirmacion": true, "error": NSNull(), "apagar": ["org/M"],
            "confirmacion": ["requerida": true, "confirmado": false, "huella": "h"] as [String: Any]] as [String: Any])
        let entorno = CapturasInterfazTests.Entorno(idioma: .espanol, carpeta: hogar, ejecutor: EjecutorDoble { orden in
            switch orden {
            case .capacidad: .success(RespuestaRunner(orden: orden, codigoSalida: 0, datos: capacidad))
            case .modeloCargar where prepara: .success(RespuestaRunner(orden: orden, codigoSalida: 0, datos: preparado))
            default: nil
            }
        })
        almacen.principal.borrador.modelo = Self.apretado
        let piezas = AlmacenPiezasBase(cliente: BackendCliente(ejecutor: SemillaPiezasBase(modo: "listas")), defaults: PreferenciasEnMemoria())
        return VistaPulsable(entorno.raiz {
            ZStack {
                VistaTrabajar(almacen: almacen, piezas: piezas)
                CapaSuperposiciones()
            }
        }.environment(\.reducirMovimientoBrida, true), ancho: 1000, alto: 900)
    }

    private static let apretado = "google/gemma-4-12b"
    private var botonSitio: String { HacerSitio.seguir(apagando: [NombreModelo.presentable("org/M")]) }

    @Test("En la app, decir que no a apagar el otro modelo tampoco empieza después")
    func cancelarSitio() async throws {
        defer { RegistroIdiomaActivo.compartido.restablecer() }
        let almacen = almacen()
        let vista = try vistaDeLaApp(almacen, prepara: true)
        defer { vista.cerrar() }
        try await vista.pulsar(botonSitio)
        try await vista.pulsar(TextosZona02a.t("comun.cancelar"))
        try await vista.esperar("que deje de esperar") { !almacen.principal.borrador.empiezaEnCuantoPueda }
        #expect(motor.ordenes.isEmpty)
    }

    @Test("En la app, si no se puede encender el modelo se lee por qué")
    func encenderFalla() async throws {
        defer { RegistroIdiomaActivo.compartido.restablecer() }
        let almacen = almacen()
        let vista = try vistaDeLaApp(almacen, prepara: false)
        defer { vista.cerrar() }
        try await vista.pulsar(botonSitio)
        try await vista.esperar("que deje de esperar") { !almacen.principal.borrador.empiezaEnCuantoPueda }
        let sePierde = HacerSitio.queSePierde([NombreModelo.presentable("org/M")])
        try await vista.esperar("el motivo") { !vista.textos.contains(sePierde) }
        #expect(motor.ordenes.isEmpty)
    }

    @Test("Cerrar la pestaña de algo a medias se pregunta; lo que ha acabado se cierra sin más")
    func cerrarAMitad() async throws {
        let semilla = await SemillaTrabajar(.permiso, hogar: hogar, defaults: defaults)
        let vista = VistaPulsable(conCapasDePrueba(panel(semilla.almacen, modelos: semilla.modelos)), ancho: 1000, alto: 700)
        defer { vista.cerrar() }
        let cruz = TextosZona02c.t("trabajar.pestana.cerrar", "recetas-web")
        try await vista.pulsar(cruz)
        try await vista.esperar("la pregunta") { vista.ofrece(TextosZona02c.t("trabajar.cerrar.confirmar")) }
        #expect(semilla.almacen.sesiones.count == 1)
        try await vista.pulsar(TextosZona02d.t("comun.cancelar"))
        semilla.motor.superficies[0].di(.terminado)
        try await esperar { semilla.almacen.sesiones[0].programa == .terminado(nil) }
        try await vista.pulsar(cruz)
        try await vista.esperar("que se cierre") { semilla.almacen.sesiones.isEmpty }
    }

    // MARK: Pestañas y colores

    @Test("La pestaña que se mira siempre se ve, aunque no quepan todas")
    func reparto() {
        let ids = (0..<6).map { _ in UUID() }
        #expect(RepartoPestanas(ids, activa: ids[0], ancho: 900, minimo: 150).resto.isEmpty)
        let justo = RepartoPestanas(ids, activa: ids[5], ancho: 460, minimo: 150)
        #expect(justo.visibles == [ids[0], ids[1], ids[5]])
        #expect(justo.resto == [ids[2], ids[3], ids[4]])
        #expect(RepartoPestanas(ids, activa: nil, ancho: 10, minimo: 150).visibles.count == 1)
    }

    @Test("Se va a la que espera, y pasar de una a otra da la vuelta")
    func moverse() async {
        let semilla = await SemillaTrabajar(.varias, hogar: hogar, defaults: defaults)
        let almacen = semilla.almacen, ids = almacen.sesiones.map(\.id)
        #expect(PestanasTrabajar.queEspera(almacen, en: almacen.principal, modelos: semilla.modelos) == ids[0])
        #expect(almacen.sesiones[1].sinVer)
        almacen.mover(1, en: almacen.principal)
        #expect(almacen.principal.sesion == ids[0])
        almacen.mover(1, en: almacen.principal)
        #expect(almacen.principal.sesion == ids[1])
        almacen.principal.mirar(nil)
        almacen.mover(-1, en: almacen.principal)
        #expect(almacen.principal.sesion == ids[2])
    }

    @Test("Preparar OMP le pasa los modelos y crea solo la carpeta de Brida")
    func preparador() async throws {
        defer { try? FileManager.default.removeItem(at: hogar) }
        let respuesta = Data(#"{"version_contrato":1,"estado":"ok","pieza":"omp","ejecutable":"/casa/omp","error":null}"#.utf8)
        let cliente = BackendCliente(ejecutor: EjecutorDoble { .success(RespuestaRunner(orden: $0, codigoSalida: 0, datos: respuesta)) })
        let persona = CuentaSistema(carpetaPersonal: hogar.path, usuario: "persona", shell: try shell("echo /suyo/bin"))
        let preparador = PreparadorOmp(cliente: cliente, carpetas: CarpetasTrabajar(hogar: hogar), ruta: RutaDeLaPersona(cuenta: persona),
                                       temporales: hogar.appending(path: "tmp"))
        let propia = preparador.carpetas.propia
        let orden = try await preparador.orden(DatosSesion(carpeta: propia, modelo: "a", pregunta: false), "hola")
        #expect(orden.ejecutable.path == "/casa/omp" && orden.carpeta.path == propia.path)
        #expect(orden.entorno["PATH"]?.hasPrefix("/casa:/suyo/bin:/opt/homebrew/bin:") == true)
        #expect(FileManager.default.fileExists(atPath: propia.path))
        #expect(try String(contentsOf: hogar.appending(path: "tmp/omp.yml"), encoding: .utf8).contains("setupWizard: false"))
        _ = try await preparador.orden(DatosSesion(carpeta: carpeta("mia"), modelo: "a", pregunta: true), nil)
        #expect(!FileManager.default.fileExists(atPath: carpeta("mia").path), "la de la persona no se inventa")
    }

    /// Un shell de mentira: contesta el PATH y dónde tiene su configuración cada programa con cuenta. Lo de fuera de las marcas es lo que
    /// escriben los archivos de inicio de la gente.
    private func shell(_ ruta: String, antes: String = "echo bienvenida", cuentas: [String] = ["", ""]) throws -> String {
        try FileManager.default.createDirectory(at: hogar, withIntermediateDirectories: true)
        let archivo = hogar.appending(path: "shell-\(UUID().uuidString)")
        try Data("#!/bin/sh\n\(antes)\necho __brida_ruta__\n\(([ruta] + cuentas.map { "echo \($0)" }).map { $0 + "\necho __brida_ruta__\n" }.joined())echo adios\n".utf8).write(to: archivo)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: archivo.path)
        return archivo.path
    }

    @Test("El PATH es el de la persona; si su shell no contesta, tarda o no existe, uno que sirve")
    func rutaDeLaPersona() async throws {
        defer { try? FileManager.default.removeItem(at: hogar) }
        func leer(_ shell: String, plazo: Duration = .seconds(20)) async -> String {
            await RutaDeLaPersona(cuenta: CuentaSistema(carpetaPersonal: hogar.path, usuario: "x", shell: shell), plazo: plazo).leer()
        }
        #expect(await leer(try shell("echo /suyo/bin:/usr/bin")) == "/suyo/bin:/usr/bin")
        let con = CuentaSistema(carpetaPersonal: hogar.path, usuario: "x", shell: try shell("echo /suyo/bin", cuentas: ["/otra/claude", "relativa"]))
        #expect(await RutaDeLaPersona(cuenta: con, plazo: .seconds(20)).sesion() == .init(camino: "/suyo/bin", cuentas: ["CLAUDE_CONFIG_DIR": "/otra/claude"]))
        // Algo que arranca con el shell y se queda con su salida abierta no hace esperar.
        let inicio = ContinuousClock.now
        #expect(await leer(try shell("echo /suyo/bin", antes: "sleep 15 &")) == "/suyo/bin")
        #expect(ContinuousClock.now - inicio < .seconds(12))
        #expect(await leer(try shell("sleep 30"), plazo: .milliseconds(300)) == EntornoTerminal.rutaDeRespaldo)
        #expect(await leer(hogar.appending(path: "no-esta").path) == EntornoTerminal.rutaDeRespaldo)
        #expect(await leer(try shell("echo vacio")) == EntornoTerminal.rutaDeRespaldo)
    }

    @Test("El entorno lleva lo justo: nada de Brida, de Tern ni de la sesión, y ninguna carpeta relativa")
    func entorno() {
        let cuenta = CuentaSistema(carpetaPersonal: "/casa", usuario: "persona", shell: "/bin/zsh")
        let entorno = EntornoTerminal.construir(ruta: ".:/suyo/bin::relativa:/usr/bin:/suyo/bin", ejecutable: URL(filePath: "/omp/bin/omp"), cuenta: cuenta,
                                                locale: Locale(identifier: "zh-Hans"), temporales: URL(filePath: "/tmp/x"))
        #expect(Set(entorno.keys) == ["PATH", "HOME", "USER", "SHELL", "LANG", "TMPDIR", "TERM"])
        #expect(entorno["PATH"] == "/omp/bin:/suyo/bin:/usr/bin:/opt/homebrew/bin:/usr/local/bin:/bin:/usr/sbin:/sbin")
        #expect(entorno["LANG"] == "zh_CN.UTF-8" && entorno["HOME"] == "/casa" && entorno["USER"] == "persona")
    }

    @Test("La frase del programa sale en una línea, sin caracteres que engañen")
    func fraseLimpia() {
        #expect(EstadoPrograma(.esperaPermiso, frase: "rm\n-rf\u{202E} \u{7} x") == .espera(.permiso, "rm -rf x"))
        #expect(EstadoPrograma(.trabajando, frase: "\u{200B}\n") == .trabajando(nil))
        // La orden que se va a aprobar se lee hasta el final. Si llena la señal, puede faltar un trozo, y se ve.
        let orden = "bash Command: " + String(repeating: "cp a b && ", count: 100) + "rm -rf ~/Documents"
        #expect(EstadoPrograma(.esperaPermiso, frase: orden) == .espera(.permiso, orden))
        let llena = String(repeating: "a", count: 2_048)
        #expect(EstadoPrograma(.error, frase: llena) == .error(llena + "…"))
        #expect(EstadoPrograma(.error, frase: llena + llena) == .error(llena + "…"))
    }

    // MARK: Lo que no se pierde ni se abre dos veces

    @Test("Si OMP no abre a la primera, lo escrito se guarda, se reintenta con ello y cerrar avisa")
    func encargoNoSePierde() async throws {
        let almacen = almacen()
        almacen.principal.borrador.elegir(carpeta: carpeta("web"))
        almacen.principal.borrador.encargo = "un encargo largo"
        motor.fallo = AperturaPrograma.Fallo.sinPreparar("no")
        let sesion = try #require(await almacen.empezar(modelo: "a"))
        #expect(RiesgoAlCerrar(sesion) == .sinEnviar)
        #expect(almacen.anteriores.isEmpty, "todavía no hay conversación que seguir")
        #expect(AvisoSesion(sesion.situacion([]), modelo: "A", seAbrio: false, sePuedeSeguir: sesion.sePuedeSeguir).accion == .reintentar)
        await almacen.reabrir(sesion.id)
        motor.fallo = nil
        await almacen.reabrir(sesion.id)
        #expect(motor.ordenes.allSatisfy { $0.argumentos.last == "un encargo largo" } && motor.ordenes.count == 3)
        #expect(!sesion.sinEnviar)
        motor.superficies[0].contar.yield(.cerrado(1))
        try await esperar { sesion.vida != .abierto }
        await almacen.reabrir(sesion.id)
        #expect(motor.ordenes.last?.argumentos.contains("un encargo largo") == false, "ya lo recibió: no se repite")
        #expect(RiesgoAlCerrar(sesion) == .noSeSabe)
    }

    @Test("Lo que no se pudo abrir vuelve a la pantalla de empezar entero, con su carpeta y el modelo de ahora, y no empieza solo")
    func volverAEscribirlo() async throws {
        let almacen = almacen(), ventana = almacen.principal
        ventana.borrador.elegir(carpeta: carpeta("web"))
        ventana.borrador.encargo = "un encargo\nlargo"
        motor.fallo = AperturaPrograma.Fallo.sinPreparar("no")
        let sesion = try #require(await almacen.empezar(modelo: "a"))
        #expect(sesion.sePuedeReescribir)
        await almacen.cambiarModelo(sesion.id, a: "b", aunqueCorte: true)
        ventana.nueva()
        ventana.borrador.encargo = "otra cosa"
        motor.fallo = nil

        await almacen.reescribir(sesion.id, en: ventana)
        #expect(ventana.sesion == nil && almacen.sesiones.isEmpty && almacen.anteriores.isEmpty)
        #expect(ventana.borrador.encargo == "un encargo\nlargo" && ventana.borrador.modelo == "b")
        #expect(almacen.carpeta(de: ventana.borrador).path == carpeta("web").path)
        #expect(ventana.borradores.map(\.encargo) == ["otra cosa", "un encargo\nlargo"], "lo que había escrito no se pisa")
        #expect(!ventana.borrador.empiezaEnCuantoPueda && motor.ordenes.count == 2)
        // Ya abierta no hay nada que devolver.
        let abierta = try #require(await almacen.empezar(modelo: "a"))
        await almacen.reescribir(abierta.id, en: ventana)
        #expect(ventana.sesion == abierta.id && !abierta.sePuedeReescribir)
    }

    @Test("Un encargo que vino de fuera sigue preguntando al volver a escribirlo, también en una carpeta donde se dejó de preguntar")
    func volverAEscribirLoDeFuera() async throws {
        let almacen = almacen(), ventana = almacen.principal
        MemoriaTrabajar(defaults: defaults).recordar(pregunta: false, en: carpeta("libre").path)
        motor.fallo = AperturaPrograma.Fallo.sinPreparar("no")
        almacen.recibir(PeticionTrabajar(carpeta: carpeta("web"), encargo: "de un enlace"), origen: .fuera)
        let sesion = try #require(await almacen.empezar(modelo: "a"))
        #expect(sesion.datos.pregunta)
        // Si se cierra Brida aquí, tampoco se olvida de dónde vino.
        almacen.guardarBorradores()
        #expect(MemoriaTrabajar(defaults: defaults).borradores().map(\.deFuera) == [true])

        await almacen.reescribir(sesion.id, en: ventana)
        ventana.borrador.elegir(carpeta: carpeta("libre"))
        #expect(ventana.borrador.deFuera && almacen.pregunta(de: ventana.borrador))
    }

    @Test("Cerrar mientras se prepara y seguir enseguida no abre dos veces la misma conversación")
    func cerrarPreparando() async throws {
        let lento = MotorLento()
        var veces = 0
        let almacen = almacen(motor: lento, preparar: { datos, encargo in
            veces += 1
            // No atiende a la cancelación: acaba de prepararse con la pestaña ya cerrada.
            if veces == 1 { await Task { try? await Task.sleep(for: .milliseconds(300)) }.value }
            return .omp(datos, encargo: encargo, ejecutable: URL(filePath: "/omp"), ajustes: URL(filePath: "/omp.yml"))
        })
        try await cerrarYSeguirDeprisa(almacen, lento) { veces == 1 }
        #expect(veces == 2 && lento.abriendo == 1, "la que se cerró no llega a abrir ningún programa")
    }

    @Test("Cerrar mientras el motor abre tampoco deja un programa sin pestaña")
    func cerrarAbriendo() async throws {
        let lento = MotorLento()
        lento.tarda = .milliseconds(150)
        let almacen = almacen(motor: lento)
        try await cerrarYSeguirDeprisa(almacen, lento) { lento.abriendo == 1 }
    }

    private func cerrarYSeguirDeprisa(_ almacen: AlmacenTrabajar, _ lento: MotorLento, cuando: () -> Bool) async throws {
        almacen.principal.borrador.elegir(carpeta: carpeta("web"))
        let primera = Task { await almacen.empezar(modelo: "a") }
        try await esperar { cuando() }
        let datos = try #require(almacen.sesiones.first?.datos)
        let cierre = Task { await almacen.cerrar(datos.id) }
        try await esperar { almacen.sesiones.isEmpty }
        await almacen.seguir(datos)
        await cierre.value
        _ = await primera.value
        #expect(almacen.sesiones.map(\.vida) == [.abierto])
        #expect(lento.maximoALaVez == 1)
        #expect(lento.vivos == 1, "el primero no se queda sin pestaña")
        await almacen.cerrar(datos.id)
        #expect(lento.vivos == 0)
    }

    @Test("Seguir una que se está cerrando espera a que acabe")
    func seguirLaQueSeCierra() async throws {
        let lento = MotorLento(), almacen = almacen(motor: lento)
        almacen.principal.borrador.elegir(carpeta: carpeta("web"))
        let sesion = try #require(await almacen.empezar(modelo: "a"))
        let cierre = Task { await almacen.cerrar(sesion.id) }
        try await esperar { almacen.sesiones.isEmpty }
        await almacen.seguir(try #require(almacen.paraSeguir.first))
        await cierre.value
        #expect(lento.maximoALaVez == 1 && lento.vivos == 1)
    }

    @Test("Con dos vistas de la misma ventana en espera, se empieza una sola vez")
    func empiezaUnaVez() async throws {
        let almacen = almacen(), mac = MacQueInstala()
        mac.paso = .instalando(pieza: PiezaBase.omp, bajados: 1, total: 2)
        almacen.principal.borrador.encargo = "haz una web"
        almacen.principal.borrador.empiezaEnCuantoPueda = true
        let vistas = [vistaEmpezando(almacen, mac), vistaEmpezando(almacen, mac)]
        defer { vistas.forEach { $0.cerrar() } }
        try await Task.sleep(for: .milliseconds(200))
        mac.paso = .listo(aviso: nil)
        try await esperar { !motor.ordenes.isEmpty }
        try await Task.sleep(for: .milliseconds(400))
        #expect(motor.ordenes.map { $0.argumentos.last } == ["haz una web"])
    }

    @Test("Cerrar mientras se abre por primera vez avisa de lo que se pierde, y no promete una conversación que no hay")
    func cerrarSinConversacion() async throws {
        for encargo in ["un encargo largo", ""] {
            let almacen = almacen(preparar: { _, _ in
                try await Task.sleep(for: .seconds(60))
                throw CancellationError()
            })
            almacen.principal.borrador.encargo = encargo
            let apertura = Task { await almacen.empezar(modelo: "a") }
            try await esperar { !almacen.sesiones.isEmpty }
            let sesion = almacen.sesiones[0]
            #expect(sesion.vida == .abriendo && RiesgoAlCerrar(sesion) == (encargo.isEmpty ? nil : .sinEnviar))
            await almacen.cerrar(sesion.id)
            _ = await apertura.value
            #expect(almacen.paraSeguir.isEmpty)
        }
    }

    @Test("Cerrar la pestaña mientras se cambia de modelo espera a que acabe el programa de antes")
    func cerrarCambiando() async throws {
        let motor = MotorReal(), almacen = almacen(motor: motor)
        await almacen.recuperar()
        let sesion = try #require(await almacen.empezar(modelo: "a"))
        let cambio = Task { await almacen.cambiarModelo(sesion.id, a: "b", aunqueCorte: true) }
        try await esperar { sesion.superficie == nil }
        try await Task.sleep(for: .milliseconds(20))
        await almacen.cerrar(sesion.id)
        #expect(motor.vivos.isEmpty)
        await almacen.seguir(try #require(almacen.paraSeguir.first))
        await cambio.value
        #expect(motor.maximoALaVez == 1 && motor.vivos == [sesion.id])
    }

    // MARK: Lo que llega de fuera y lo que siguió vivo

    @Test("Si no se puede volver a un programa vivo, reintentar vuelve a él: no se abre otro con la misma conversación")
    func engancheFallido() async throws {
        let id = UUID(), motor = MotorReal(siguen: [id], en: carpeta("web")), almacen = almacen(motor: motor)
        motor.fallaEnganche = true
        await almacen.recuperar()
        let sesion = almacen.sesiones[0]
        #expect(AvisoSesion(sesion.situacion([]), modelo: "A", seAbrio: false, sePuedeSeguir: sesion.sePuedeSeguir).accion == .reintentar)
        #expect(RiesgoAlCerrar(sesion) == .noSeSabe, "sigue trabajando aunque no se vea")
        await almacen.reabrir(id)
        #expect(motor.ordenes.isEmpty && motor.vivos == [id])
        motor.fallaEnganche = false
        await almacen.reabrir(id)
        #expect(sesion.vida == .abierto && motor.ordenes.isEmpty && motor.vivos == [id])
        // Una vez que se ha vuelto, cambiar de modelo lo acaba y abre otro.
        await almacen.cambiarModelo(id, a: "b", aunqueCorte: true)
        #expect(motor.ordenes.count == 1 && motor.vivos == [id] && motor.maximoALaVez == 1)
    }

    @Test("Si se pierde la conexión con un programa que sigue vivo, se vuelve a él: no se abre otro")
    func conexionCortada() async throws {
        let id = UUID(), motor = MotorReal(siguen: [id], en: carpeta("web")), almacen = almacen(motor: motor)
        await almacen.recuperar()
        let sesion = almacen.sesiones[0]
        motor.contar?.yield(.cortado("sin conexión"))
        try await esperar { sesion.vida != .abierto }
        let aviso = AvisoSesion(sesion.situacion([]), modelo: "A", seAbrio: false, sePuedeSeguir: sesion.sePuedeSeguir,
                                sinContacto: sesion.porEnganchar)
        #expect(aviso.accion == .reintentar && aviso.titulo == TextosZona02c.t("trabajar.estado.sin-contacto"))
        #expect(aviso.detalle == "sin conexión" && RiesgoAlCerrar(sesion) == .noSeSabe)
        await almacen.reabrir(id)
        #expect(sesion.vida == .abierto && motor.enganches == 2 && motor.ordenes.isEmpty && motor.vivos == [id])
    }

    @Test("Con uno vivo al que no se ha podido volver, cambiar de modelo lo acaba antes de abrir")
    func cambiarSinEnganchar() async throws {
        let id = UUID(), motor = MotorReal(siguen: [id], en: carpeta("web")), almacen = almacen(motor: motor)
        motor.fallaEnganche = true
        await almacen.recuperar()
        motor.fallaTerminar = true
        await almacen.cambiarModelo(id, a: "b", aunqueCorte: true)
        #expect(motor.ordenes.isEmpty && motor.vivos == [id], "sin acabar con él no se abre otro")
        (motor.fallaTerminar, motor.fallaEnganche) = (false, false)
        await almacen.reabrir(id)
        #expect(motor.ordenes.count == 1 && motor.vivos == [id] && motor.maximoALaVez == 1)
    }

    @Test("Uno vivo que no pregunta no se da por uno que sí: si se ha pedido que pregunte, acaba antes", arguments: [false, true])
    func permisoDelVivo(alReabrirBrida: Bool) async throws {
        let id = UUID(), motor = MotorReal(siguen: [id], en: carpeta("web")), memoria = MemoriaTrabajar(defaults: defaults)
        memoria.guardar(DatosSesion(id: id, carpeta: carpeta("web"), modelo: "a", pregunta: false), abiertas: [id])
        memoria.recordar(pregunta: false, en: carpeta("web").standardizedFileURL.path)
        let antes = almacen(motor: motor)
        (motor.fallaEnganche, motor.fallaTerminar) = (true, true)
        await antes.recuperar()
        if alReabrirBrida {
            await antes.cambiarPregunta(id, a: true, aunqueCorte: true)
        } else {
            await antes.cerrar(id)
            memoria.recordar(pregunta: true, en: carpeta("web").standardizedFileURL.path)
        }
        #expect(motor.vivos == [id] && motor.ordenes.isEmpty)
        (motor.fallaEnganche, motor.fallaTerminar) = (false, false)
        let despues = alReabrirBrida ? almacen(motor: motor) : antes
        if alReabrirBrida {
            await despues.recuperar()
        } else {
            await despues.terminarALaFuerza(id)
            await despues.seguir(try #require(despues.paraSeguir.first))
        }
        let sesion = try #require(despues.sesiones.first)
        #expect(sesion.vida == .abierto && sesion.datos.pregunta && sesion.datos.porReabrir == nil)
        #expect(motor.enganches == 1, "no se vuelve al que no pregunta")
        #expect(motor.ordenes.map { $0.argumentos.contains("--approval-mode=always-ask") } == [true] && motor.vivos == [id])
    }

    @Test("Si el programa abierto no contesta al pedir que pregunte, no se sigue con él: se dice, y tras terminarlo se abre uno que pregunta")
    func permisoSinPoderAcabar() async throws {
        let motor = MotorReal(en: carpeta("web")), almacen = almacen(motor: motor), memoria = MemoriaTrabajar(defaults: defaults)
        almacen.principal.borrador.pregunta = false
        let id = try #require(await almacen.empezar(modelo: "a")).id
        motor.fallaTerminar = true
        await almacen.cambiarPregunta(id, a: true, aunqueCorte: true)
        #expect(almacen.sesiones[0].vida == .fallo(TextosZona02c.t("trabajar.fallo.sigue-vivo")))
        #expect(motor.enganches == 0 && motor.ordenes.count == 1 && motor.vivos == [id])
        #expect(memoria.sesiones().first?.porReabrir == true, "si Brida se cerrara ahora, no volvería a él")
        let sesion = almacen.sesiones[0]
        func aviso() -> AvisoSesion {
            AvisoSesion(sesion.situacion([]), modelo: "A", sePuedeSeguir: sesion.sePuedeSeguir, sinContacto: sesion.porEnganchar,
                        soloTerminarlo: sesion.alTerminarlo != nil)
        }
        #expect(aviso().accion == .terminar, "reintentar volvería a esperar para nada")
        motor.fallaMatar = true
        await almacen.terminarALaFuerza(id)
        #expect(aviso().accion == .terminar && motor.ordenes.count == 1, "sin saber que ha acabado no se abre otro")
        motor.fallaMatar = false
        await almacen.terminarALaFuerza(id)
        #expect(sesion.vida == .abierto && motor.vivos == [id] && motor.maximoALaVez == 1 && motor.alaFuerza == 2)
        #expect(motor.ordenes.last?.argumentos.contains("--approval-mode=always-ask") == true)
    }

    @Test("Si al abrir aparece vivo uno de antes, no se da por el nuevo: se dice, lo escrito sigue ahí y al reintentar se acaba con él")
    func quedabaUno() async throws {
        let motor = MotorReal(en: carpeta("web")), almacen = almacen(motor: motor)
        motor.quedaUno = true
        almacen.principal.borrador.encargo = "ordena esto"
        let sesion = try #require(await almacen.empezar(modelo: "a"))
        #expect(sesion.vida == .fallo(TextosZona02c.t("trabajar.fallo.sigue-vivo")) && sesion.encargo == "ordena esto")
        #expect(!sesion.sePuedeReescribir, "el de antes puede estar trabajando")
        await almacen.terminarALaFuerza(sesion.id)
        #expect(sesion.vida == .abierto && motor.ordenes.count == 1 && motor.ordenes[0].argumentos.last == "ordena esto")
    }

    @Test("Cerrar la pestaña de un programa que no contesta la devuelve a su sitio y avisa; terminarlo a la fuerza la quita")
    func cerrarUnoQueNoContesta() async throws {
        let motor = MotorReal(en: carpeta("web")), almacen = almacen(motor: motor)
        await almacen.recuperar()
        var avisos: [AvisoDeTrabajo] = []
        almacen.avisar = { avisos.append($0) }
        let id = try #require(await almacen.empezar(modelo: "a")).id
        almacen.principal.nueva()
        let otra = try #require(await almacen.empezar(modelo: "a")).id
        motor.fallaTerminar = true
        await almacen.cerrar(id)
        #expect(almacen.sesiones.map(\.id) == [id, otra] && motor.vivos == [id, otra])
        let sesion = almacen.sesiones[0]
        #expect(sesion.vida == .fallo(TextosZona02c.t("trabajar.fallo.sin-cerrar")) && avisos.last == .espera(id))
        #expect(RiesgoAlCerrar(sesion) == .noContesta, "la cruz de la pestaña también lo termina, y lo dice antes")
        #expect(almacen.principal.sesion == otra, "no le quita la pantalla a la que se mira")
        await almacen.terminarALaFuerza(id)
        #expect(almacen.sesiones.map(\.id) == [otra] && motor.vivos == [otra] && motor.alaFuerza == 1)
        #expect(almacen.paraSeguir.map(\.id) == [id], "la conversación se conserva")
    }

    @Test("Si cerrar tarda, la pestaña sigue ahí diciéndolo y no se ofrece seguir con ella; al acabar se quita")
    func cerrarTarda() async throws {
        let motor = MotorReal(en: carpeta("web")), almacen = almacen(motor: motor)
        await almacen.recuperar()
        let sesion = try #require(await almacen.empezar(modelo: "a"))
        motor.tardaCierre = .milliseconds(1_600)
        let cierra = Task { await almacen.cerrar(sesion.id) }
        try await esperar { almacen.sesiones.isEmpty }
        try await esperar { almacen.sesiones.first === sesion }
        #expect(sesion.vida == .cerrando && almacen.paraSeguir.isEmpty && !sesion.situacion([]).necesitaALaPersona)
        await almacen.cerrar(sesion.id)
        await almacen.reabrir(sesion.id)
        #expect(sesion.vida == .cerrando, "ya se está cerrando")
        await cierra.value
        #expect(almacen.sesiones.isEmpty && motor.vivos.isEmpty && almacen.paraSeguir.count == 1)
    }

    @Test("Cerrarla mientras se abre tampoco deja un programa trabajando sin decirlo")
    func cerrarMientrasSeAbreUnoQueNoContesta() async throws {
        let motor = MotorReal(siguen: [UUID()], en: carpeta("web")), almacen = almacen(motor: motor)
        motor.tardaEnganche = .milliseconds(200)
        let recupera = Task { await almacen.recuperar() }
        try await esperar { !almacen.sesiones.isEmpty }
        motor.fallaTerminar = true
        await almacen.cerrar(motor.vivos[0])
        await recupera.value
        #expect(almacen.sesiones.first?.alTerminarlo == .cerrarPestana && motor.vivos.count == 1)
    }

    @Test("De la que dejó otra versión de Brida solo se ofrece terminarla: volver a ella fallaría siempre")
    func deOtraVersion() async throws {
        let motor = MotorReal(en: carpeta("web")), almacen = almacen(motor: motor)
        let sesion = try #require(await almacen.empezar(modelo: "a"))
        motor.contar?.yield(.cortado("otra versión", paraSiempre: true))
        try await esperar { sesion.vida == .fallo("otra versión") }
        #expect(sesion.alTerminarlo == .abrirOtro)
        await almacen.terminarALaFuerza(sesion.id)
        #expect(sesion.vida == .abierto && motor.ordenes.count == 2)
    }

    // MARK: Las herramientas de Brida

    private func confirmacion(_ id: String = "Ab3_xY9-qW2-zQ7mNp5tR", dentroDe segundos: Double = 60) -> ConfirmacionPendienteAsistente {
        ConfirmacionPendienteAsistente(id: id, impacto: "Encender un modelo\nmodelo: a", nivel: "accion", objetivo: nil, herramienta: "modelo_cargar",
                                       huella: nil, expiraMs: Int64((Date.now.timeIntervalSince1970 + segundos) * 1000))
    }

    @Test("Lo que una sesión pide a Brida cuenta como que espera a la persona, y sigue cuando decide", arguments: [true, false])
    func permisoDeBrida(aprueba: Bool) async throws {
        let almacen = almacen(), sesion = try #require(await almacen.empezar(modelo: "a"))
        var avisos: [AvisoDeTrabajo] = [], firmadas: [Bool] = []
        almacen.avisar = { avisos.append($0) }
        let pide = Task { await almacen.pedirPermiso(a: sesion.id, confirmacion()) { firmadas.append($0) } }
        try await esperar { !sesion.permisos.isEmpty }
        let situacion = sesion.situacion([])
        #expect(situacion.necesitaALaPersona && sesion.aMitad && RiesgoAlCerrar(sesion) == .trabaja)
        #expect(AvisoSesion(situacion, modelo: "A").accion == nil, "se decide en la tarjeta, no en el terminal")
        #expect(avisos == [.espera(sesion.id)])
        await sesion.permisos[0].decidir(aprueba)
        #expect(await pide.value == (aprueba ? .permitido : .rechazado))
        #expect(firmadas == [aprueba] && sesion.permisos.isEmpty && avisos.last == .yaNo(sesion.id))
    }

    @Test("Si no se puede firmar, la tarjeta se queda y dice por qué; rechazar vale igual")
    func permisoSinFirma() async throws {
        let almacen = almacen(), sesion = try #require(await almacen.empezar(modelo: "a"))
        let pide = Task { await almacen.pedirPermiso(a: sesion.id, confirmacion()) { _ in throw ErrorDecisionAsistente.rechazada("caducó") } }
        try await esperar { !sesion.permisos.isEmpty }
        let permiso = sesion.permisos[0]
        await permiso.decidir(true)
        #expect(permiso.error == "caducó" && sesion.permisos.count == 1)
        await permiso.decidir(false)
        #expect(await pide.value == .rechazado)
    }

    @Test("Sin respuesta a tiempo o sin su pestaña no se hace, y el servidor queda libre para otra petición")
    func permisoSinNadie() async throws {
        let almacen = almacen(), sesion = try #require(await almacen.empezar(modelo: "a"))
        #expect(await almacen.pedirPermiso(a: sesion.id, confirmacion(dentroDe: 0.05)) { _ in } == .caducado)
        #expect(sesion.permisos.isEmpty)
        var firmadas: [Bool] = []
        #expect(await almacen.pedirPermiso(a: UUID(), confirmacion()) { firmadas.append($0) } == .imposible)
        #expect(firmadas == [false])
        let pide = Task { await almacen.pedirPermiso(a: sesion.id, confirmacion()) { firmadas.append($0) } }
        try await esperar { !sesion.permisos.isEmpty }
        pide.cancel()
        #expect(await pide.value == .rechazado && firmadas == [false, false], "el agente ha dejado de esperar")
    }

    @Test("Un agente que siguió trabajando y pide permiso nada más volver Brida encuentra su pestaña")
    func permisoAntesDeRecuperar() async throws {
        let motor = MotorReal(siguen: [UUID()], en: carpeta("web")), almacen = almacen(motor: motor)
        var firmadas: [Bool] = []
        let pide = Task { await almacen.pedirPermiso(a: motor.vivos[0], confirmacion()) { firmadas.append($0) } }
        try await esperar { almacen.sesiones.first?.permisos.isEmpty == false }
        await almacen.recuperar()
        #expect(almacen.sesiones.count == 1)
        await almacen.sesiones[0].permisos[0].decidir(true)
        #expect(await pide.value == .permitido && firmadas == [true])
    }

    @Test("Lo que ya no espera nadie se retira sin enseñarlo")
    func permisoYaCancelado() async throws {
        let almacen = almacen(), sesion = try #require(await almacen.empezar(modelo: "a"))
        var avisos: [AvisoDeTrabajo] = [], firmadas: [Bool] = []
        almacen.avisar = { avisos.append($0) }
        let pide = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await almacen.pedirPermiso(a: sesion.id, confirmacion()) { firmadas.append($0) }
        }
        #expect(await pide.value == .imposible && firmadas == [false] && avisos.isEmpty)
    }

    @Test("Cambiar el permiso mientras se abre no da por bueno el programa que se estaba abriendo")
    func permisoMientrasSeAbre() async throws {
        let lento = MotorLento(), almacen = almacen(motor: lento), memoria = MemoriaTrabajar(defaults: defaults)
        lento.tarda = .milliseconds(200)
        let apertura = Task { await almacen.empezar(modelo: "a") }
        try await esperar { lento.abriendo == 1 }
        let id = almacen.sesiones[0].id
        let cambio = Task { await almacen.cambiarPregunta(id, a: false, aunqueCorte: true) }
        try await esperar { lento.abriendo == 2 }
        #expect(memoria.sesiones().first?.porReabrir == true, "si Brida se cerrara ahora, no volvería al de antes")
        await cambio.value
        _ = await apertura.value
        #expect(memoria.sesiones().first?.porReabrir == nil && lento.maximoALaVez == 1 && lento.vivos == 1)
    }

    @Test("Si no se pudo saber cuáles siguen vivos, se mira antes de seguir una", arguments: [false, true])
    func sinSaberCuales(vive: Bool) async throws {
        let id = UUID(), motor = MotorReal(siguen: vive ? [id] : [], en: carpeta("web"))
        MemoriaTrabajar(defaults: defaults).guardar(DatosSesion(id: id, carpeta: carpeta("web"), modelo: "a", pregunta: true), abiertas: [])
        let almacen = almacen(motor: motor)
        motor.fallaMirar = true
        await almacen.recuperar()
        motor.fallaMirar = false
        await almacen.seguir(try #require(almacen.paraSeguir.first))
        #expect(motor.vivos == [id] && motor.enganches == (vive ? 1 : 0) && motor.ordenes.count == (vive ? 0 : 1))
    }

    @Test("Si sigue sin poder saberse si uno vive, se da por vivo: no se abre otro con su conversación")
    func sinSaberloTodavia() async throws {
        let id = UUID(), motor = MotorReal(siguen: [id], en: carpeta("web"))
        MemoriaTrabajar(defaults: defaults).guardar(DatosSesion(id: id, carpeta: carpeta("web"), modelo: "a", pregunta: true), abiertas: [])
        let almacen = almacen(motor: motor)
        motor.fallaMirar = true
        await almacen.recuperar()
        await almacen.seguir(try #require(almacen.paraSeguir.first))
        #expect(motor.ordenes.isEmpty && motor.enganches == 1 && motor.vivos == [id])
    }

    @Test("Si el programa acabó mientras se volvía a él, se abre otra vez la conversación")
    func engancheTardio() async throws {
        let id = UUID(), motor = MotorReal(siguen: [id], en: carpeta("web")), almacen = almacen(motor: motor)
        motor.acabaAlEnganchar = true
        await almacen.recuperar()
        #expect(almacen.sesiones[0].sePuedeSeguir && RiesgoAlCerrar(almacen.sesiones[0]) == nil)
        await almacen.reabrir(id)
        #expect(motor.ordenes.count == 1 && motor.maximoALaVez == 1)
    }

    @Test("Cerrar la pestaña mientras se vuelve a un programa lo acaba, y seguirla después no abre dos")
    func cerrarEnganchando() async throws {
        let id = UUID(), motor = MotorReal(siguen: [id], en: carpeta("web")), almacen = almacen(motor: motor)
        motor.tardaEnganche = .milliseconds(200)
        let vuelta = Task { await almacen.recuperar() }
        try await esperar { motor.enganches == 1 }
        await almacen.cerrar(id)
        #expect(motor.vivos.isEmpty)
        await vuelta.value
        await almacen.seguir(try #require(almacen.paraSeguir.first))
        #expect(motor.ordenes.count == 1 && motor.maximoALaVez == 1)
    }

    @Test("Tampoco se da por cerrada la de un programa al que Brida no había podido volver")
    func cerrarSinPoderAcabar() async throws {
        let id = UUID(), motor = MotorReal(siguen: [id], en: carpeta("web"))
        MemoriaTrabajar(defaults: defaults).guardar(DatosSesion(id: id, carpeta: carpeta("web"), modelo: "a", pregunta: true), abiertas: [id])
        let almacen = almacen(motor: motor)
        (motor.fallaEnganche, motor.fallaTerminar) = (true, true)
        await almacen.recuperar()
        await almacen.cerrar(id)
        #expect(almacen.sesiones.map(\.alTerminarlo) == [.cerrarPestana] && almacen.paraSeguir.isEmpty && motor.vivos == [id])
    }

    @Test("Si no se puede cerrar la única, se vuelve a ella; con algo escrito mientras tanto, no se quita de delante", arguments: [false, true])
    func volverALaQueNoSeCierra(escribiendo: Bool) async throws {
        let motor = MotorReal(en: carpeta("web")), almacen = almacen(motor: motor), ventana = almacen.principal
        let id = try #require(await almacen.empezar(modelo: "a")).id
        motor.fallaTerminar = true
        let cierra = Task { await almacen.cerrar(id, en: ventana) }
        try await esperar { ventana.sesion == nil }
        if escribiendo { ventana.borrador.encargo = "otra cosa" }
        await cierra.value
        #expect(ventana.sesion == (escribiendo ? nil : id))
    }

    @Test("Lo que llega no pisa lo escrito, no empieza solo y no quita el permiso")
    func recibir() async throws {
        let almacen = almacen(), ventana = almacen.principal
        ventana.borrador.encargo = "lo mío"
        ventana.borrador.empiezaEnCuantoPueda = true
        let mio = ventana.borrador
        almacen.recibir(PeticionTrabajar(modelo: "b", carpeta: carpeta("ajena"), encargo: "lo de un enlace", pregunta: false), origen: .fuera)
        #expect(ventana.borrador !== mio && ventana.borradores.count == 2 && ventana.enPestana.count == 2)
        #expect(mio.encargo == "lo mío" && !mio.empiezaEnCuantoPueda)
        #expect(ventana.borrador.encargo == "lo de un enlace" && ventana.borrador.modelo == "b" && !ventana.borrador.empiezaEnCuantoPueda)
        #expect(almacen.pregunta(de: ventana.borrador))
        let vista = vistaEmpezando(almacen, { let mac = MacQueInstala(); mac.paso = .listo(aviso: nil); return mac }())
        defer { vista.cerrar() }
        try await Task.sleep(for: .milliseconds(200))
        #expect(motor.ordenes.isEmpty)

        let sesion = try #require(await almacen.empezar(modelo: "a"))
        almacen.recibir(PeticionTrabajar(carpeta: carpeta("otra")), origen: .brida)
        #expect(ventana.sesion == nil && almacen.sesiones.map(\.id) == [sesion.id] && !motor.superficies[0].cerrado)
        #expect(almacen.carpeta(de: ventana.borrador) == carpeta("otra").standardizedFileURL || ventana.borrador.carpeta == carpeta("otra"))
        // Solo queda en pestaña lo que tiene algo escrito.
        ventana.mirar(sesion.id)
        #expect(ventana.enPestana.map(\.id) == [mio.id])
        ventana.descartar(borrador: mio.id)
        #expect(ventana.enPestana.isEmpty && ventana.borradores.count == 1)
    }

    @Test("Desde Brida se respeta la carpeta ya elegida; lo de fuera no hereda nada")
    func recibirConLoElegido() {
        let almacen = almacen(), ventana = almacen.principal
        ventana.borrador.elegir(carpeta: carpeta("web"))
        almacen.recibir(PeticionTrabajar(modelo: "b"), origen: .brida)
        #expect(ventana.borrador.carpeta == carpeta("web") && ventana.borradores.count == 1)
        ventana.borrador.pregunta = false
        almacen.recibir(PeticionTrabajar(encargo: "x"), origen: .fuera)
        #expect(ventana.borrador.carpeta == nil && ventana.borrador.modelo == nil && almacen.pregunta(de: ventana.borrador))
    }

    @Test("Un encargo de fuera pregunta aunque en esa carpeta ya no se preguntara, y no cambia lo que se eligió para ella")
    func recibirDondeNoSePregunta() async throws {
        let almacen = almacen(), web = carpeta("web"), memoria = MemoriaTrabajar(defaults: defaults)
        memoria.recordar(pregunta: false, en: web.standardizedFileURL.path)
        almacen.recibir(PeticionTrabajar(carpeta: web, encargo: "lo de un enlace"), origen: .fuera)
        #expect(almacen.pregunta(de: almacen.principal.borrador))
        let sesion = try #require(await almacen.empezar(modelo: "a"))
        #expect(sesion.datos.pregunta && !memoria.pregunta(en: web))
        // Lo que escriba después la persona ya es suyo.
        almacen.principal.nueva()
        almacen.principal.borrador.elegir(carpeta: web)
        #expect(!almacen.pregunta(de: almacen.principal.borrador))
    }

    @Test("Los programas que siguieron vivos vuelven con su pestaña y su estado, y cuentan entre los que piden algo")
    func recuperar() async throws {
        motor.sobreviveAlSalir = true
        let antes = almacen()
        await antes.recuperar()
        antes.principal.borrador.elegir(carpeta: carpeta("web"))
        let viva = try #require(await antes.empezar(modelo: "a"))
        let cerrada = try #require(await antes.empezar(modelo: "a"))
        await antes.cerrar(cerrada.id)
        let ajena = UUID()
        motor.siguen = [SesionViva(id: viva.id, carpeta: carpeta("web")), SesionViva(id: ajena, carpeta: carpeta("olvidada"))]
        let ordenes = motor.ordenes.count

        let despues = almacen()
        #expect(despues.paraSeguir.isEmpty, "hasta saber cuáles viven, no se ofrece abrirlas otra vez")
        await despues.recuperar()
        #expect(despues.sesiones.map(\.id) == [viva.id, ajena] && despues.paraSeguir.map(\.id) == [cerrada.id])
        #expect(motor.ordenes.count == ordenes, "se engancha, no se abre")
        #expect(despues.sesiones[0].datos.modelo == "a")
        let modelos: ModelosTrabajar = [ModeloTrabajar(id: "a", nombre: "A", carga: .cargado)]
        motor.superficies[motor.superficies.count - 2].di(.esperaPermiso)
        try await esperar { despues.sesiones[0].programa == .espera(.permiso, nil) }
        #expect(despues.reclaman(modelos).map(\.id) == [viva.id])
        #expect(despues.sesiones[1].situacion(modelos) == .abierta, "sin saber su modelo no se dice que falte")
        await despues.recuperar()
        #expect(despues.sesiones.count == 2)
    }

    @Test("Lo que acaba con Brida cerrada queda marcado al volver; lo que ya había acabado, no")
    func acabaSinBrida() async throws {
        motor.sobreviveAlSalir = true
        let antes = almacen()
        await antes.recuperar()
        antes.principal.borrador.elegir(carpeta: carpeta("web"))
        let trabaja = try #require(await antes.empezar(modelo: "a")), quieta = try #require(await antes.empezar(modelo: "a"))
        motor.superficies[0].di(.trabajando)
        motor.superficies[1].di(.libre)
        try await esperar { trabaja.programa == .trabajando(nil) && quieta.programa == .libre }
        antes.alSalir()

        motor.siguen = [trabaja, quieta].map { SesionViva(id: $0.id, carpeta: carpeta("web")) }
        let despues = almacen()
        await despues.recuperar()
        for superficie in motor.superficies.suffix(2) { superficie.di(.terminado, novedad: false) }
        try await esperar { despues.sesiones.allSatisfy { $0.programa == .terminado(nil) } }
        #expect(despues.sesiones.map(\.sinVer) == [true, false])
    }

    // MARK: Las ventanas de Brida

    @Test("Dos ventanas de Brida enseñan cada una lo suyo, también al cambiar de sección")
    func dosVentanasDeBrida() async throws {
        defer { RegistroIdiomaActivo.compartido.restablecer() }
        let almacen = almacen(), seccion = SeccionALaVista()
        let entornos = (0..<2).map { _ in CapturasInterfazTests.Entorno(idioma: .espanol, carpeta: hogar, ejecutor: EjecutorDoble { _ in nil }) }
        let vistas = entornos.map { entorno in
            VistaPulsable(entorno.raiz { VentanaDePrueba(almacen: almacen, seccion: seccion).modifier(EscenaTrabajar(almacen: almacen)) },
                          ancho: 1000, alto: 900)
        }
        try await esperar { seccion.vistas.count == 2 }
        let (una, otra) = (almacen.principal, try #require(seccion.vistas.first { $0 !== almacen.principal }))
        #expect(una.nombre != otra.nombre)
        otra.borrador.encargo = "lo de la segunda"
        #expect(una.borrador.encargo.isEmpty)

        seccion.trabajar = false
        try await Task.sleep(for: .milliseconds(200))
        seccion.vistas = []
        seccion.trabajar = true
        try await esperar { seccion.vistas.count == 2 }
        #expect(seccion.vistas.contains { $0 === otra } && otra.borrador.encargo == "lo de la segunda")

        // Al cerrarlas de verdad, lo escrito acaba en la que queda, y la próxima la recibe.
        una.borrador.encargo = "lo de la primera"
        vistas[0].cerrar()
        try await esperar { almacen.principal.borradores.filter(\.escrito).count == 2 }
        let queda = almacen.principal
        vistas[1].cerrar()
        try await Task.sleep(for: .milliseconds(300))
        #expect(almacen.ventana(de: UUID()) === queda)
    }

    @Test("Al cerrar una ventana de Brida, lo escrito pasa a otra; en la última, espera a la próxima")
    func cerrarVentanas() {
        let almacen = almacen(), escenas = [UUID(), UUID(), UUID()]
        let ventanas = escenas.prefix(2).map { almacen.ventana(de: $0) }
        #expect(ventanas[0] === almacen.principal && ventanas[1] !== ventanas[0] && almacen.ventana(de: escenas[1]) === ventanas[1])
        ventanas[0].borrador.encargo = "lo de la primera"
        ventanas[0].borrador.empiezaEnCuantoPueda = true
        almacen.cerrarVentana(de: escenas[0])
        #expect(almacen.principal === ventanas[1], "lo que llega va a una que se ve")
        #expect(ventanas[1].enPestana.map(\.encargo).contains("lo de la primera") && ventanas[1].borrador.encargo.isEmpty)
        #expect(ventanas[1].borradores.allSatisfy { !$0.empiezaEnCuantoPueda })
        almacen.cerrarVentana(de: escenas[1])
        #expect(almacen.ventana(de: escenas[2]) === ventanas[1])
    }

    @Test("Si la última en cerrarse solo enseñaba Trabajar, la próxima es la de Brida y se va a la sección, con lo escrito")
    func cerrarLaAparteLaUltima() throws {
        let almacen = almacen(), brida = UUID(), aparte = UUID(), nueva = UUID(), estado = EstadoSecciones(defaults: defaults)
        almacen.activar(brida)
        almacen.activar(aparte, aparte: true)
        almacen.principal.borrador.encargo = "lo de la aparte"
        almacen.cerrarVentana(de: brida)
        almacen.cerrarVentana(de: aparte)
        let ventana = almacen.ventana(de: nueva)
        #expect(!ventana.aparte && ventana === almacen.principal && ventana.borrador.encargo == "lo de la aparte")
        #expect(estado.abrirTrabajar(PeticionTrabajar(modelo: "a"), origen: .brida, almacen: almacen))
        #expect(ventana.borrador.modelo == "a" && ventana.borradores.contains { $0.encargo == "lo de la aparte" })
    }

    @Test("Lo que se pide desde una ventana de Brida que aún no había enseñado Trabajar llega a esa")
    func ventanaSinEstrenar() {
        let almacen = almacen(), una = UUID(), otra = UUID()
        almacen.activar(una)
        almacen.activar(otra)
        almacen.recibir(PeticionTrabajar(modelo: "a"), origen: .brida)
        // En este orden: la primera que se pide es la que se queda con lo que no tenga ventana.
        #expect(almacen.ventana(de: una).borrador.modelo == nil && almacen.ventana(de: otra).borrador.modelo == "a")
    }

    // MARK: Lo que se dice

    @Test("Si falla un repaso del Inventario, lo que ya se leyó vale; sin nada leído, «Reintentar» vuelve a leer")
    func repasoFallido() async throws {
        defer { RegistroIdiomaActivo.compartido.restablecer() }
        let conocido = CapturasInterfazTests.Entorno(idioma: .espanol, carpeta: hogar, ejecutor: EjecutorDoble { _ in nil }).almacen
        await conocido.cargarInventario()
        #expect(!conocido.modelosConversacion.isEmpty && VistaTrabajar.modelos(conocido).lectura == .hecha)

        nonisolated final class Servicio: @unchecked Sendable { var responde = false }
        let servicio = Servicio()
        let entorno = CapturasInterfazTests.Entorno(idioma: .espanol, carpeta: hogar, ejecutor: EjecutorDoble { orden in
            guard servicio.responde, case .estadoApp = orden else { return nil }
            return respuestaFixture(orden, "estado_app_exito")
        })
        entorno.almacen.inventario.desdeInstantanea = true
        await entorno.almacen.cargarInventario()
        guard case .fallo = VistaTrabajar.modelos(entorno.almacen).lectura else { return #expect(Bool(false), "no se dice que falló") }
        servicio.responde = true
        let piezas = AlmacenPiezasBase(cliente: BackendCliente(ejecutor: SemillaPiezasBase(modo: "listas")), defaults: PreferenciasEnMemoria())
        // La primera visita relee por su cuenta lo guardado: aquí se mira solo el botón.
        entorno.almacen.inventario.desdeInstantanea = false
        entorno.almacen.inventario.valor = nil
        entorno.almacen.inventario.fase = .error("El servicio no responde.")
        servicio.responde = false
        let vista = VistaPulsable(entorno.raiz { VistaTrabajar(almacen: almacen(), piezas: piezas) }, ancho: 1000, alto: 900)
        defer { vista.cerrar() }
        let reintentar = TextosZona02d.t("piezas.reintentar")
        try await vista.esperar("el botón de reintentar") { vista.ofrece(reintentar) }
        servicio.responde = true
        try await vista.pulsar(reintentar)
        try await esperar { VistaTrabajar.modelos(entorno.almacen).lectura == .hecha }
    }

    @Test("En «Seguir con», una carpeta larga no se lleva el sitio del modelo")
    func modeloEnSeguirCon() throws {
        _ = FuentesBrida.registrar()
        let modelo = String(repeating: "█", count: 12)
        let fila = FilaSeguir(titulo: String(repeating: "carpeta larga ", count: 20), carpeta: String(repeating: "~/Documents/", count: 20),
                              modelo: modelo, fecha: "hoy", seguir: {}, olvidar: {})
        let imagen = try #require(ImageRenderer(content: fila.frame(width: 700)).nsImage?.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
        // Los bloques son lo único macizo de la fila: su tramo más largo es lo que se ve del modelo.
        var seguidos = 0, largo = 0
        for y in 0..<imagen.pixelsHigh {
            for x in 0..<imagen.pixelsWide {
                seguidos = (imagen.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.5 ? seguidos + 1 : 0
                largo = max(largo, seguidos)
            }
            seguidos = 0
        }
        let visible = Double(largo) / Double(imagen.pixelsWide) * 700
        #expect(visible > 60 && visible < 200, "del modelo se ven \(visible) puntos")
    }

    @Test("Mientras no se sabe qué hay, no se dice que falte; si no se puede mirar, se dice y se reintenta")
    func lecturas() async throws {
        defer { RegistroIdiomaActivo.compartido.restablecer() }
        #expect(PasoEmpezar(programa: .falta(9, conTern: false), lectura: .mirando, modelo: nil, carpeta: nil) == .mirando)
        #expect(PasoEmpezar(programa: .listo(aviso: nil), lectura: .fallo("x"), modelo: nil, carpeta: nil) == .releer("x"))
        let app = CapturasInterfazTests.Entorno(idioma: .espanol, carpeta: hogar, ejecutor: EjecutorDoble { _ in nil }).almacen
        let almacen = almacen()
        almacen.principal.borrador.elegir(carpeta: carpeta("web"))
        let sesion = try #require(await almacen.empezar(modelo: "Qwen/Qwen3.5-9B"))
        motor.superficies[0].di(.trabajando)
        try await esperar { sesion.programa == .trabajando(nil) }
        app.inventario.desdeInstantanea = true
        #expect(VistaTrabajar.modelos(app).lectura == .mirando)
        #expect(sesion.situacion(VistaTrabajar.modelos(app)) == .trabajando(nil))
        app.inventario.desdeInstantanea = false
        app.inventario.valor = nil
        app.inventario.fase = .cargando
        #expect(VistaTrabajar.modelos(app).lectura == .mirando)
        app.inventario.fase = .error("no responde")
        #expect(VistaTrabajar.modelos(app).lectura == .fallo("no responde"))
        app.inventario.valor = []
        app.inventario.fase = .listo
        #expect(sesion.situacion(VistaTrabajar.modelos(app)) == .faltaModelo)
    }

    @Test("En la app, sin poder comprobar si OMP está no se ofrece instalarlo")
    func sinSaberDeOmp() async throws {
        defer { RegistroIdiomaActivo.compartido.restablecer() }
        let entorno = CapturasInterfazTests.Entorno(idioma: .espanol, carpeta: hogar, ejecutor: EjecutorDoble { _ in nil })
        let piezas = AlmacenPiezasBase(cliente: BackendCliente(ejecutor: EjecutorDoble { _ in nil }), defaults: PreferenciasEnMemoria())
        let almacen = almacen()
        let vista = VistaPulsable(entorno.raiz { VistaTrabajar(almacen: almacen, piezas: piezas) }, ancho: 1000, alto: 900)
        defer { vista.cerrar() }
        let motivo = TextosZona02c.t("trabajar.programa.sin-lectura")
        try await vista.esperar("el motivo") { vista.textos.contains(motivo) }
        #expect(vista.ofrece(TextosZona02d.t("piezas.reintentar")) && !vista.ofrece(TextosZona02c.t("trabajar.instalar.sin-tamano")))
    }

    @Test("Sin permiso no se empieza y se dice qué hacer; de solo lectura se puede, avisando")
    func permisosDeCarpeta() async throws {
        let gestor = FileManager.default, cerrada = carpeta("cerrada"), lectura = carpeta("lectura")
        for (url, permiso) in [(cerrada, 0o000), (lectura, 0o500)] {
            try gestor.createDirectory(at: url, withIntermediateDirectories: true)
            try gestor.setAttributes([.posixPermissions: permiso], ofItemAtPath: url.path)
        }
        defer {
            for url in [cerrada, lectura] { try? gestor.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path) }
            try? gestor.removeItem(at: hogar)
        }
        let carpetas = CarpetasTrabajar(hogar: hogar)
        #expect(carpetas.problema(cerrada) == .sinPermiso)
        #expect(carpetas.problema(lectura) == nil && carpetas.soloSeLee(lectura) && !carpetas.soloSeLee(hogar))
        #expect(await carpetas.problemaAlAbrir(lectura) == nil)
        #expect(await carpetas.problemaAlAbrir(carpetas.propia) == nil, "la de Brida se crea después")
        // Los permisos dicen que sí, pero macOS no deja abrirla: pasa en Documentos.
        let vetada = CarpetasTrabajar(hogar: hogar, existe: { _ in true }, acceso: { _ in .completo }, seAbre: { _ in false })
        let almacen = AlmacenTrabajar(motor: motor, defaults: defaults, carpetas: vetada,
                                      preparar: { _, _ in throw CancellationError() })
        almacen.principal.borrador.elegir(carpeta: carpeta("web"))
        almacen.principal.borrador.encargo = "x"
        let sesion = try #require(await almacen.empezar(modelo: "a"))
        #expect(sesion.vida == .fallo(CarpetasTrabajar.Problema.sinPermiso.texto) && sesion.sinEnviar)
    }

    @Test("Abriendo o sin señal cuenta como a medias, con otra frase")
    func sinSenal() async throws {
        let almacen = almacen()
        almacen.principal.borrador.elegir(carpeta: carpeta("web"))
        let sesion = try #require(await almacen.empezar(modelo: "a"))
        #expect(RiesgoAlCerrar(sesion) == .noSeSabe && RiesgoAlCerrar.noSeSabe.texto != RiesgoAlCerrar.trabaja.texto)
        await almacen.cambiarModelo(sesion.id, a: "b")
        #expect(sesion.modeloPendiente == "b" && motor.ordenes.count == 1)
        await almacen.cambiarModelo(sesion.id, a: "b", aunqueCorte: true)
        #expect(sesion.datos.modelo == "b" && motor.ordenes.count == 2)
        motor.superficies[1].di(.libre)
        try await esperar { sesion.programa == .libre }
        #expect(RiesgoAlCerrar(sesion) == nil && !sesion.aMitad)
    }

    @Test("Lo que acaba sin pantalla delante queda marcado hasta que una lo enseñe")
    func sinVer() async throws {
        let almacen = almacen()
        almacen.principal.borrador.elegir(carpeta: carpeta("web"))
        let sesion = try #require(await almacen.empezar(modelo: "a"))
        motor.superficies[0].di(.terminado)
        try await esperar { sesion.programa == .terminado(nil) }
        #expect(sesion.sinVer && almacen.reclaman([]).count == 1)
        let vista = VistaPulsable(conCapasDePrueba(panel(almacen)), ancho: 1000, alto: 700)
        defer { vista.cerrar() }
        try await esperar { !sesion.sinVer }
        motor.superficies[0].di(.trabajando)
        try await esperar { sesion.programa == .trabajando(nil) }
        motor.superficies[0].di(.terminado)
        try await esperar { sesion.programa == .terminado(nil) }
        #expect(!sesion.sinVer, "se estaba mirando")
    }

    @Test("Dos sesiones nunca se llaman igual, ni abiertas ni en «Seguir con», y se les puede poner nombre")
    func nombres() async throws {
        let almacen = almacen()
        func titulos() -> [String] { almacen.sesiones.map { almacen.titulo($0.datos) } }
        for _ in 0..<3 { await almacen.empezar(modelo: "a") }
        #expect(titulos() == ["Programas", "Programas 2", "Programas 3"])
        await almacen.cerrar(almacen.sesiones[0].id)
        #expect(titulos() == ["Programas 2", "Programas 3"], "cerrar una no cambia el nombre de las demás")
        await almacen.empezar(modelo: "a")
        #expect(titulos().last == "Programas 4", "el 1 sigue siendo el de la cerrada")
        for encima in ["clientes", "personal"] {
            almacen.principal.nueva()
            almacen.principal.borrador.elegir(carpeta: carpeta("\(encima)/web"))
            await almacen.empezar(modelo: "a")
        }
        #expect(Array(titulos().suffix(2)) == ["clientes/web", "personal/web"])
        let ultima = almacen.sesiones[4]
        almacen.llamar(ultima.id, "  La de Ana ")
        #expect(titulos().last == "La de Ana")
        await almacen.cerrar(ultima.id)
        #expect(self.almacen().paraSeguir.first.map(almacen.titulo) == "La de Ana", "y se conserva al salir")
        await almacen.seguir(try #require(almacen.paraSeguir.first))
        almacen.llamar(ultima.id, " ")
        #expect(titulos().last == "personal/web")
    }

    @Test("Los nombres suben carpetas hasta que difieren, y el número no imita a otra carpeta")
    func nombresParecidos() async throws {
        let almacen = almacen()
        func titulos() -> [String] { almacen.sesiones.map { almacen.titulo($0.datos) } }
        func abrir(_ relativa: String) async {
            almacen.principal.nueva()
            almacen.principal.borrador.elegir(carpeta: carpeta(relativa))
            await almacen.empezar(modelo: "a")
        }
        await abrir("tienda/web/src")
        await abrir("blog/web/src")
        #expect(titulos() == ["tienda/web/src", "blog/web/src"])
        await abrir("x/web")
        await abrir("x/web")
        await abrir("x/web 2")
        #expect(Array(titulos().suffix(3)) == ["web", "web 2", "web 2 2"])
        await abrir("y/web 2")
        await abrir("y/web 2")
        #expect(Set(titulos()).count == almacen.sesiones.count, "\(titulos())")
    }

    @Test("Con muchas abiertas, la que se cierra queda en «Seguir con»")
    func muchas() async throws {
        let almacen = almacen()
        for numero in 0..<16 {
            almacen.principal.borrador.elegir(carpeta: carpeta("c\(numero)"))
            await almacen.empezar(modelo: "a")
        }
        let primera = almacen.sesiones[0].id
        await almacen.cerrar(primera)
        #expect(almacen.paraSeguir.map(\.id) == [primera])
        #expect(self.almacen().anteriores.count == 16, "las abiertas se recuerdan todas: sus programas pueden seguir vivos")
        while let otra = almacen.sesiones.first { await almacen.cerrar(otra.id) }
        #expect(almacen.paraSeguir.count == MemoriaTrabajar.maximo)
    }

    @Test("Los nombres largos se cortan por el centro y no se llevan el sitio de los demás")
    func nombresLargos() {
        #expect(NombreCorto.de("corto") == "corto")
        let largo = NombreCorto.de("Mistral 5 Nano 24B Reasoning GGUF Q6_K_P")
        #expect(largo.count == NombreCorto.enFrase && largo.hasPrefix("Mistral 5") && largo.hasSuffix("Q6_K_P"))
        #expect(AccionSesion.hacerSitio(["Mistral 5 Nano 24B Reasoning GGUF"]).titulo == TextosZona02c.t("trabajar.accion.apagarlo"))
        #expect(AccionSesion.hacerSitio(["Mistral 5 Nano"]).titulo == HacerSitio.seguir(apagando: ["Mistral 5 Nano"]))
    }

    @Test("Dentro de una sesión que no pregunta, el riesgo se lee sin pasar el ratón")
    func riesgoALaVista() async throws {
        let almacen = almacen()
        almacen.principal.borrador.elegir(carpeta: carpeta("web"))
        let sesion = try #require(await almacen.empezar(modelo: "a"))
        let vista = VistaPulsable(conCapasDePrueba(panel(almacen)), ancho: 1000, alto: 700)
        defer { vista.cerrar() }
        let riesgo = TextosZona02c.t("trabajar.preguntar.sin")
        #expect(!vista.textos.contains(riesgo))
        await almacen.cambiarPregunta(sesion.id, a: false, aunqueCorte: true)
        try await vista.esperar("el riesgo") { vista.textos.contains(riesgo) }
    }

    @Test("Con el teclado ya en el terminal, en vez de «Contestar» se dice con qué teclas")
    func contestar() {
        func franja(_ conTeclado: Bool) -> VistaPulsable {
            VistaPulsable(FranjaSesion(aviso: AvisoSesion(.espera(.permiso, "rm x"), modelo: "A"), modelos: [], modelo: "a", conTeclado: conTeclado,
                                       hacer: { _ in }, elegirModelo: { _ in }), ancho: 900, alto: 120)
        }
        let boton = TextosZona02c.t("trabajar.accion.contestar")
        let fuera = franja(false), dentro = franja(true)
        defer { fuera.cerrar(); dentro.cerrar() }
        #expect(fuera.ofrece(boton) && !dentro.ofrece(boton))
        for clave in ["trabajar.terminal.contestar", "trabajar.terminal.salir"] {
            #expect(dentro.textos.contains(TextosZona02c.t(clave)) && !fuera.textos.contains(TextosZona02c.t(clave)))
        }
    }
}

extension TerminalDeMuestra {
    /// Lo que contaría OMP por OSC 7501.
    func di(_ situacion: SenalPrograma, novedad: Bool = true) {
        contar.yield(.estado(programa: "omp", situacion: situacion, frase: nil, novedad: novedad))
    }
}

/// Qué sección enseñan las ventanas, y lo que mira cada una al aparecer Trabajar.
@Observable
@MainActor
private final class SeccionALaVista {
    var trabajar = true
    @ObservationIgnored var vistas: [VentanaTrabajar] = []
}

/// Una ventana de Brida que pasa de Trabajar a otra sección.
private struct VentanaDePrueba: View {
    let almacen: AlmacenTrabajar
    let seccion: SeccionALaVista

    var body: some View {
        if seccion.trabajar {
            Apuntada(almacen: almacen, seccion: seccion)
        } else {
            Text("Inventario")
        }
    }

    private struct Apuntada: View {
        let almacen: AlmacenTrabajar
        let seccion: SeccionALaVista
        @Environment(\.escenaTrabajar) private var escena

        var body: some View {
            VistaTrabajar(almacen: almacen).onAppear { seccion.vistas.append(escena.map { almacen.ventana(de: $0) } ?? almacen.principal) }
        }
    }
}

/// Un motor cuyos programas tardan en morir y pueden seguir vivos de antes. Atiende a la cancelación, como una espera normal.
@MainActor
private final class MotorReal: MotorTerminal {
    let sobreviveAlSalir = true
    var fallaEnganche = false, fallaTerminar = false, acabaAlEnganchar = false, fallaMirar = false, tardaEnganche = Duration.zero
    /// Queda vivo uno de antes que Brida daba por acabado.
    var quedaUno = false
    /// Ni a la fuerza.
    var fallaMatar = false
    var tardaCierre = Duration.milliseconds(200)
    private(set) var alaFuerza = 0
    private(set) var vivos: [UUID] = []
    private(set) var ordenes: [OrdenTerminal] = []
    private(set) var enganches = 0, maximoALaVez = 0
    /// Lo que cuenta el último programa.
    fileprivate(set) var contar: AsyncStream<EventoTerminal>.Continuation?
    private let carpeta: URL

    init(siguen: [UUID] = [], en carpeta: URL = .temporaryDirectory) { (vivos, self.carpeta) = (siguen, carpeta) }

    func vivas() async throws -> [SesionViva] {
        if fallaMirar { throw AperturaPrograma.Fallo.sinPreparar("no contesta") }
        return vivos.map { SesionViva(id: $0, carpeta: carpeta) }
    }

    func enganchar(_ sesion: UUID) async throws -> any SuperficieTerminal {
        enganches += 1
        if acabaAlEnganchar { vivos = [] }
        if fallaEnganche || acabaAlEnganchar { throw AperturaPrograma.Fallo.sinPreparar("no contesta") }
        try await Task.sleep(for: tardaEnganche)
        return Programa(self, sesion)
    }

    func abrir(_ orden: OrdenTerminal) async throws -> any SuperficieTerminal {
        if quedaUno { throw ProgramaSigueVivo() }
        ordenes.append(orden)
        vivos.append(orden.sesion)
        maximoALaVez = max(maximoALaVez, vivos.count { $0 == orden.sesion })
        return Programa(self, orden.sesion)
    }

    func terminar(_ sesion: UUID, aLaFuerza: Bool) async throws {
        if aLaFuerza { alaFuerza += 1 } else if fallaTerminar { throw ProgramaSigueVivo() }
        if fallaMatar { throw ProgramaSigueVivo() }
        (quedaUno, fallaTerminar) = (false, false)
        vivos.removeAll { $0 == sesion }
    }

    private final class Programa: SuperficieTerminal {
        let vista = NSView()
        let eventos: AsyncStream<EventoTerminal>
        private let motor: MotorReal, sesion: UUID
        private var vivo = true

        init(_ motor: MotorReal, _ sesion: UUID) {
            (self.motor, self.sesion) = (motor, sesion)
            (eventos, motor.contar) = AsyncStream.makeStream()
        }
        func vestir() {}
        func buscar(_ texto: String, paso: Int) -> HalladosTerminal { .ninguno }
        func enfocar() {}
        func interrumpir() {}
        func cerrar() async throws {
            guard vivo else { return }
            if motor.fallaTerminar {
                try? await Task.sleep(for: .milliseconds(50))
                throw ProgramaSigueVivo()
            }
            Task {
                try? await Task.sleep(for: motor.tardaCierre)
                vivo = false
                if let posicion = motor.vivos.firstIndex(of: sesion) { motor.vivos.remove(at: posicion) }
            }
            while vivo, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) }
        }
    }
}

/// Un motor cuyos programas tardan en abrirse y en cerrarse, como uno de verdad.
@MainActor
private final class MotorLento: MotorTerminal {
    let sobreviveAlSalir = false
    var tarda = Duration.zero
    private(set) var abriendo = 0
    private(set) var maximoALaVez = 0
    private(set) var vivos = 0

    func vivas() async -> [SesionViva] { [] }
    func enganchar(_ sesion: UUID) async throws -> any SuperficieTerminal { Superficie(self) }
    func terminar(_ sesion: UUID, aLaFuerza: Bool) async throws {}

    func abrir(_ orden: OrdenTerminal) async throws -> any SuperficieTerminal {
        abriendo += 1
        // No atiende a la cancelación: el proceso ya está en marcha.
        await Task { [tarda] in try? await Task.sleep(for: tarda) }.value
        vivos += 1
        maximoALaVez = max(maximoALaVez, vivos)
        return Superficie(self)
    }

    private final class Superficie: SuperficieTerminal {
        let vista = NSView()
        let eventos = AsyncStream<EventoTerminal> { _ in }
        private let motor: MotorLento
        private var vivo = true

        init(_ motor: MotorLento) { self.motor = motor }
        func vestir() {}
        func buscar(_ texto: String, paso: Int) -> HalladosTerminal { .ninguno }
        func enfocar() {}
        func interrumpir() {}
        func cerrar() async {
            guard vivo else { return }
            vivo = false
            await Task { try? await Task.sleep(for: .milliseconds(150)) }.value
            motor.vivos -= 1
        }
    }
}

/// Solo corre con BRIDA_CAPTURAS_TRABAJAR=<carpeta>.
@Suite("Capturas de Trabajar", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct CapturasTrabajarTests {
    nonisolated private static let ruta = ProcessInfo.processInfo.environment["BRIDA_CAPTURAS_TRABAJAR"]

    @Test("Cada estado en claro y en oscuro, y una muestra en cada idioma, con letra grande y en la ventana mínima", .enabled(if: Self.ruta != nil))
    func capturar() async throws {
        let salida = URL(fileURLWithPath: try #require(Self.ruta), isDirectory: true)
        let temporal = FileManager.default.temporaryDirectory.appending(path: "capturas-trabajar-\(UUID().uuidString)", directoryHint: .isDirectory)
        for carpeta in [salida, temporal] { try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true) }
        defer {
            RegistroIdiomaActivo.compartido.restablecer()
            Estilo.tamanoActual = .estandar
            try? FileManager.default.removeItem(at: temporal)
        }
        _ = NSApplication.shared
        _ = FuentesBrida.registrar()
        TemaActivo.compartido.tema = .brida
        for icono in IconoBrida.allCases {
            for lado in [24, 48] { await AlmacenIconoRaster.compartido.asegurar(.init(icono: icono, lado: lado)) }
        }
        typealias Escenario = SemillaTrabajar.Escenario
        for escenario in Escenario.allCases {
            for oscuro in [false, true] { try await foto(escenario, .espanol, "es", oscuro: oscuro, en: salida, temporal) }
        }
        for escenario in [Escenario.vacio, .cargando, .turno, .leyendo, .pensando, .permiso, .varias, .sinSitio, .fallo, .largasPermiso, .largasSinSitio, .largasPestanas, .largasSeguir, .sinPreguntarDentro] {
            try await foto(escenario, .ingles, "en", oscuro: false, en: salida, temporal)
            try await foto(escenario, .chinoSimplificado, "zh", oscuro: true, en: salida, temporal)
            try await foto(escenario, .espanol, "es-grande", tamano: .grande, oscuro: false, en: salida, temporal)
            try await foto(escenario, .ingles, "en-minima-grande", ancho: 836, alto: 520, tamano: .grande, oscuro: false, en: salida, temporal)
        }
        for oscuro in [false, true] { try await conTeclado(oscuro: oscuro, en: salida) }
    }

    @Test("Lo que pide permiso o avisa de un fallo, en cuatro estilos, con letra grande y en la ventana mínima", .enabled(if: Self.ruta != nil))
    func tarjetasEnCadaEstilo() async throws {
        let salida = URL(fileURLWithPath: try #require(Self.ruta), isDirectory: true).appending(path: "estilos", directoryHint: .isDirectory)
        let temporal = FileManager.default.temporaryDirectory.appending(path: "capturas-trabajar-\(UUID().uuidString)", directoryHint: .isDirectory)
        for carpeta in [salida, temporal] { try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true) }
        defer {
            RegistroIdiomaActivo.compartido.restablecer()
            Estilo.tamanoActual = .estandar
            TemaActivo.compartido.tema = .brida
            try? FileManager.default.removeItem(at: temporal)
        }
        _ = NSApplication.shared
        _ = FuentesBrida.registrar()
        for tema in [TemaBrida.vidrio, .hormigon, .laca, .cuaderno] {
            TemaActivo.compartido.tema = tema   // para que los iconos que se preparan sean los suyos
            for icono in IconoBrida.allCases { for lado in [24, 48] { await AlmacenIconoRaster.compartido.asegurar(.init(icono: icono, lado: lado)) } }
            for escenario in [SemillaTrabajar.Escenario.permisoDeBrida, .permisoDeBridaLargo, .permisoSinFirma, .noContesta, .cerrando] {
                for oscuro in [false, true] {
                    try await foto(escenario, .espanol, "\(tema.rawValue)-minima-grande", ancho: 836, alto: 520, tamano: .grande, tema: tema, oscuro: oscuro, en: salida, temporal)
                }
            }
        }
    }

    /// El terminal con el teclado dentro: solo se ve en una ventana que lo tenga.
    private func conTeclado(oscuro: Bool, en salida: URL) async throws {
        // `VentanaFoco` trae su propio idioma y tamaño: se fijan los de la muestra.
        let idioma = IdiomaApp(almacen: PreferenciasIdiomaEnMemoria(valorInicial: SeleccionIdiomaApp.espanol.rawValue), activar: true)
        defer { withExtendedLifetime(idioma) {} }
        Estilo.tamanoActual = .estandar
        let semilla = await SemillaTrabajar(.trabajando, hogar: URL(filePath: "/casa"), defaults: DefaultsDePrueba.nuevo())
        let ventana = VentanaFoco(PanelTrabajar(almacen: semilla.almacen, ventana: semilla.almacen.principal, modelos: semilla.modelos, preferido: nil, programa: semilla.programa,
                                                acciones: AccionesTrabajar()).background(Estilo.fondo), ancho: 1032, alto: 700)
        defer { ventana.cerrar() }
        ventana.vestir(oscuro: oscuro)
        try await ventana.asentar()
        semilla.motor.superficies.first?.enfocar()
        try await ventana.asentar()
        let datos = try #require(try ventana.foto().imagen.representation(using: .png, properties: [:]))
        try datos.write(to: salida.appending(path: "teclado-es-\(oscuro ? "oscuro" : "claro").png"))
    }

    /// El contenido de la ventana, sin la barra lateral: 1032 pt en una de 1280 y 836 en la mínima.
    private func foto(_ escenario: SemillaTrabajar.Escenario, _ idioma: SeleccionIdiomaApp, _ nombre: String, ancho: CGFloat = 1032,
                      alto: CGFloat = 760, tamano: Estilo.TamanoTexto = .estandar, tema: TemaBrida = .brida, oscuro: Bool, en salida: URL, _ temporal: URL) async throws {
        let entorno = CapturasInterfazTests.Entorno(idioma: idioma, carpeta: temporal)
        // La raíz de la app pone el tamaño y el estilo que diga la preferencia.
        let preferencias = PreferenciasApp(defaults: entorno.defaults)
        preferencias.tamanoTexto = tamano
        preferencias.aspecto = AspectoBrida(tema: tema)
        let hogar = URL(filePath: "/casa", directoryHint: .isDirectory)
        let semilla = await SemillaTrabajar(escenario, hogar: hogar, defaults: DefaultsDePrueba.nuevo())
        try await CapturasInterfazTests.fotografiar(entorno.raiz {
            MarcoSeccion(titulo: TextosZona02c.t("trabajar.titulo")) { EmptyView() } contenido: {
                PanelTrabajar(almacen: semilla.almacen, ventana: semilla.almacen.principal, modelos: semilla.modelos, preferido: nil, programa: semilla.programa, acciones: AccionesTrabajar())
            }
        }.environment(\.locale, entorno.idioma.locale), ancho: ancho, alto: alto, oscuro: oscuro,
            en: salida.appending(path: "\(escenario.rawValue)-\(nombre)-\(oscuro ? "oscuro" : "claro").png"))
        for sesion in semilla.almacen.sesiones { await semilla.almacen.cerrar(sesion.id) }
    }
}
