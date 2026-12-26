// portabilidad: fixture sintético — carpetas personales de mentira en una carpeta temporal.
//
//  TrabajarEnganchadoTests.swift — por dónde se llega a Trabajar y qué cuenta fuera de su pantalla
//

import AppKit
import Foundation
@testable import GestorModelos
@testable import GestorModelosCore
import Testing

@Suite("Trabajar, enganchado al resto de Brida", .estadoCompartidoEnSerie)
@MainActor
struct TrabajarEnganchadoTests {
    private let hogar = FileManager.default.temporaryDirectory.appending(path: "enganchado-\(UUID().uuidString)", directoryHint: .isDirectory)
    private let motor = MotorDeMuestra()
    private let defaults = DefaultsDePrueba.nuevo()

    private func almacen() -> AlmacenTrabajar {
        AlmacenTrabajar(motor: motor, defaults: defaults, carpetas: CarpetasTrabajar(hogar: hogar, existe: { _ in true }, acceso: { _ in .completo }),
                        preparar: { datos, encargo in
                            .omp(datos, encargo: encargo, ejecutable: URL(filePath: "/omp"), ajustes: URL(filePath: "/omp.yml"))
                        })
    }

    private func esperar(_ condicion: () -> Bool) async throws {
        let limite = ContinuousClock.now + .seconds(20)
        while !condicion() {
            try #require(ContinuousClock.now < limite, "no llega")
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    // MARK: Con el terminal y sin él

    @Test("La sección solo está si la app lleva su terminal, y va la última: ninguna otra cambia de número")
    func seccion() throws {
        let sin = Seccion.conjunto(conTerminal: false), con = Seccion.conjunto(conTerminal: true)
        #expect(sin.count == 21 && con.count == 22 && Array(con.prefix(21)) == sin)
        let trabajar = try #require(con.last)
        #expect(trabajar.id == "trabajar" && trabajar.grupo == .crear && trabajar.titulo == "Trabajar")
        #expect(IconoBrida.seccion("trabajar") == .trabajar)
        #expect(Seccion.todas == sin, "las pruebas corren sin el terminal, como una copia que no lo lleva")
        #expect(!TrabajarConModelo.disponible && !IdVentanaTrabajo.Superficie.disponibles.contains(.trabajar))
        #expect(IdVentanaTrabajo.saneadas([.nueva(.trabajar)]).isEmpty)
        #expect(CatalogoAtajos.comando("trabajar.siguiente") == nil && !TipoAvisoBrida.disponibles.contains(.trabajoEspera))
    }

    /// Un motor cuyo ayudante solo hace esto.
    private func motor(conAyudante guion: String) throws -> MotorBrida {
        let app = hogar.appending(path: "Brida.app/Contents", directoryHint: .isDirectory)
        for carpeta in ["Frameworks", "Helpers"] {
            try FileManager.default.createDirectory(at: app.appending(path: carpeta), withIntermediateDirectories: true)
        }
        try Data().write(to: app.appending(path: "Frameworks/libbrida_terminal.dylib"))
        let ayudante = app.appending(path: "Helpers/brida-terminal-sesion")
        try Data("#!/bin/sh\n\(guion)\n".utf8).write(to: ayudante)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: ayudante.path)
        return MotorBrida(piezas: try #require(PiezasTerminal(app: hogar.appending(path: "Brida.app"))), carpeta: hogar)
    }

    @Test("Si el programa no arranca se explica en el idioma de la app, no con el error del sistema; si ya había uno, no se da por el nuevo", arguments: [
        ("echo 'path must be shorter than SUN_LEN' >&2; exit 1", "trabajar.fallo.sin-arrancar"), ("exit 3", "trabajar.fallo.sigue-vivo"),
    ])
    func noArranca(ayudante: String, texto: String) async throws {
        defer { try? FileManager.default.removeItem(at: hogar) }
        let motor = try motor(conAyudante: ayudante)
        let orden = OrdenTerminal(sesion: UUID(), ejecutable: URL(filePath: "/omp"), argumentos: [], entorno: [:], carpeta: hogar)
        do {
            _ = try await motor.abrir(orden)
            Issue.record("no puede abrirse")
        } catch {
            #expect(ErrorLegible.causa(error) == TextosZona02c.t(texto))
        }
    }

    @Test("Acabar con un programa que no contesta es un fallo, no un cierre")
    func noAcaba() async throws {
        defer { try? FileManager.default.removeItem(at: hogar) }
        let motor = try motor(conAyudante: "exit 1")
        await #expect(throws: ProgramaSigueVivo.self) { try await motor.terminar(UUID(), aLaFuerza: false) }
    }

    @Test("Lo que pide OMP se lee en el idioma de la app, y lo que no se reconoce, tal cual", arguments: [
        ("Allow tool: write Path: indice.md · Content: # Recetas …", "Quiere cambiar o crear indice.md · Contenido: # Recetas …"),
        ("Allow tool: write Path: notas.md · Content: x/../../.zshrc · Content: y", "Quiere cambiar o crear notas.md · Content: x/../../.zshrc · Content: y"),
        ("Allow tool: edit File: web/a b.css", "Quiere cambiar o crear web/a b.css"),
        ("Allow tool: bash Command: rm -rf ./viejo · echo", "Quiere ejecutar: rm -rf ./viejo · echo"),
        ("Allow tool: write Reason: Path: otra.md", "Quiere usar su herramienta «escribir»: Motivo: Path: otra.md"),
        ("Allow tool: todo", "Quiere usar su herramienta «tareas»"),
        ("Allow tool: read File: notas.md · Origin: MCP", "Quiere usar su herramienta «leer»: Archivo: notas.md · Origin: MCP"),
        ("¿Sigo con esto?", "¿Sigo con esto?"),
    ])
    func permisos(dicho: String, leido: String) {
        #expect(AvisoSesion(.espera(.permiso, dicho), modelo: "A").detalle == leido)
        #expect(AvisoSesion(.espera(.pregunta, dicho), modelo: "A").detalle == dicho)
    }

    @Test("La franja de permiso sale entera en el idioma de la app, también en inglés y en chino",
          arguments: [SeleccionIdiomaApp.espanol, .ingles, .chinoSimplificado])
    func permisosEnCadaIdioma(idioma: SeleccionIdiomaApp) {
        let activo = IdiomaApp(almacen: PreferenciasIdiomaEnMemoria(valorInicial: idioma.rawValue), activar: true)
        defer { RegistroIdiomaActivo.compartido.restablecer() }
        _ = activo
        let cambiar = AvisoSesion(.espera(.permiso, "Allow tool: write Path: hola.txt · Content: hola"), modelo: "A")
        #expect(cambiar.detalle == TextosZona02c.t("trabajar.permiso.cambiar.con-contenido", "hola.txt", "hola"))
        #expect(!cambiar.detalle.contains("Allow tool"))
        let orden = AvisoSesion(.espera(.permiso, "Allow tool: bash Command: ls -la"), modelo: "A")
        #expect(orden.detalle == TextosZona02c.t("trabajar.permiso.ejecutar", "ls -la"))
        let leer = AvisoSesion(.espera(.permiso, "Allow tool: read File: notas.md"), modelo: "A")
        #expect(leer.detalle == TextosZona02c.t("trabajar.permiso.usar-con", TextosZona02c.t("trabajar.herramienta.read"),
                                               TextosZona02c.t("trabajar.permiso.etiqueta.file", "notas.md")))
        #expect(!leer.detalle.contains("Allow tool") && (idioma == .ingles || !leer.detalle.contains("File:")))
    }

    @Test("La barra de menús encuentra el terminal de la app que la contiene")
    func contenedoras() {
        let barra = URL(filePath: "/Aplicaciones/Brida.app/Contents/Library/LoginItems/BridaBarra.app", directoryHint: .isDirectory)
        #expect(PiezasTerminal.contenedoras(de: barra).map(\.lastPathComponent) == ["BridaBarra.app", "Brida.app"])
        #expect(PiezasTerminal.contenedoras(de: URL(filePath: "/proyecto/.build/debug", directoryHint: .isDirectory)).isEmpty)
    }

    @Test("«En Brida» es lo que sale de serie si se puede; quien eligió otro lo conserva")
    func ajuste() {
        let con = TerminalElegido.conjunto(conTerminal: true), sin = TerminalElegido.conjunto(conTerminal: false)
        #expect(TerminalElegido.guardado(en: defaults, disponibles: con) == .brida)
        #expect(TerminalElegido.guardado(en: defaults, disponibles: sin) == .tern)
        for elegido in [TerminalElegido.tern, .macos] {
            defaults.set(elegido.rawValue, forKey: TerminalElegido.clavePreferencia)
            #expect(TerminalElegido.guardado(en: defaults, disponibles: con) == elegido)
        }
        defaults.set(TerminalElegido.brida.rawValue, forKey: TerminalElegido.clavePreferencia)
        #expect(TerminalElegido.guardado(en: defaults, disponibles: sin) == .tern, "una copia sin terminal no lo ofrece")
        #expect(AlmacenPiezasBase(cliente: BackendCliente(ejecutor: SemillaPiezasBase(modo: "listas")), defaults: defaults)
            .faltanParaPrincipal(.brida) == [PiezaBase.omp], "en Brida no hace falta Tern")
    }

    // MARK: El enlace

    @Test("Lo que se pide por un enlace llega igual, y lo que no se entiende se rechaza")
    func enlace() throws {
        let encargo = "Ordena «recetas» & fotos: 100% + más?\n— y #etiqueta 中文", carpeta = URL(filePath: "/casa/Mis cosas & más", directoryHint: .isDirectory)
        let url = try #require(EnlaceTrabajar.url(modelo: "Qwen/Qwen3.5-9B", carpeta: carpeta, encargo: encargo))
        #expect(leer(url) == .success(.trabajar(modelo: "Qwen/Qwen3.5-9B", carpeta: "/casa/Mis cosas & más", encargo: encargo)))
        let id = UUID()
        #expect(leer(try #require(EnlaceTrabajar.url(sesion: id))) == .success(.sesionTrabajar(id)))
        #expect(leer(try #require(EnlaceTrabajar.url())) == .success(.trabajar(modelo: nil, carpeta: nil, encargo: "")))
        #expect(EnlaceBrida.leerTrabajar("carpeta=relativa") == .failure(.rutaInvalida))
        #expect(EnlaceBrida.leerTrabajar("sesion=\(id.uuidString)&encargo=x") == .failure(.idInvalido(id.uuidString)))
        #expect(EnlaceBrida.leerTrabajar("permiso=no") == .failure(.parametroDesconocido("permiso")))
        #expect(EnlaceBrida.leerTrabajar("encargo=a&encargo=b") == .failure(.parametroRepetido("encargo")))
        #expect(EnlaceBrida.leerTrabajar("encargo=%E2%80%AEoculto") == .failure(.consultaInvalida))
        #expect(EnlaceBrida.parsear("brida://trabajar") == .failure(.seccionDesconocida("trabajar")), "sin terminal, no hay adónde ir")
    }

    private func leer(_ url: URL) -> Result<DestinoEnlaceBrida, ErrorEnlaceBrida> {
        EnlaceBrida.leerTrabajar(url.absoluteString.split(separator: "?", maxSplits: 1).dropFirst().first.map(String.init))
    }

    @Test("Un enlace deja la petición escrita, va a la sección y no empieza")
    func peticionPorEnlace() async throws {
        let almacen = almacen(), estado = EstadoSecciones(defaults: defaults)
        #expect(estado.abrirTrabajar(PeticionTrabajar(modelo: "a", encargo: "haz algo"), origen: .fuera, almacen: almacen))
        #expect(almacen.principal.borrador.encargo == "haz algo" && motor.ordenes.isEmpty)
        #expect(!estado.abrirTrabajar(PeticionTrabajar(), origen: .brida, almacen: nil), "sin terminal, quien llama abre como siempre")
        // El de un aviso abre su sesión, aunque ya no tenga programa.
        let sesion = try #require(await almacen.empezar(modelo: "a"))
        await almacen.cerrar(sesion.id)
        almacen.principal.nueva()
        estado.abrirTrabajar(sesion: sesion.id, almacen: almacen)
        try await esperar { almacen.sesion(de: almacen.principal)?.vida == .abierto }
        #expect(almacen.principal.sesion == sesion.id)
    }

    @Test("Lo que llega va a la ventana que la persona tuvo delante la última vez")
    func ventanaActiva() {
        let almacen = almacen(), una = UUID(), otra = UUID(), aparte = UUID()
        almacen.principal.borrador.encargo = "lo guardado"
        let sola = almacen.ventana(de: aparte, aparte: true)
        #expect(sola.aparte && sola.borrador.encargo.isEmpty, "lo guardado espera a la ventana de Brida")
        let ventanas = [una, otra].map { almacen.ventana(de: $0) }
        #expect(ventanas[0].borrador.encargo == "lo guardado" && almacen.principal === ventanas[0])
        almacen.activar(otra)
        almacen.recibir(PeticionTrabajar(encargo: "x"), origen: .fuera)
        #expect(almacen.principal === ventanas[1] && ventanas[1].borrador.encargo == "x")
        almacen.activar(aparte)
        #expect(almacen.principal === sola)
        almacen.cerrarVentana(de: aparte)
        #expect(almacen.principal === ventanas[0])
    }

    // MARK: Abrir OMP

    @Test("Con «En Brida», abrir OMP es un enlace a Trabajar; los demás programas van a Tern o a macOS, sin pedir que se instale")
    func apertura() async throws {
        var enlaces: [URL] = [], guiones: [URL] = [], abre = true
        try FileManager.default.createDirectory(at: hogar.appending(path: ".local/bin"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: hogar) }
        let codex = hogar.appending(path: ".local/bin/codex")
        try Data().write(to: codex)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: codex.path)
        var tern = TerminalTern()
        tern.localizar = { nil }
        let apertura = AperturaPrograma(localizador: LocalizadorHarness(hogar: hogar, entorno: [:]), carpeta: hogar.appending(path: "guiones"),
                                        terminal: .brida, tern: tern, lanzar: { guiones.append($0); return true },
                                        enBrida: { enlaces.append($0); return abre })
        let sitio = try await apertura.abrirPrincipal(modelo: "it's/raro:9b", cliente: BackendCliente(ejecutor: EjecutorDoble { _ in nil }))
        #expect(sitio == .brida && leer(try #require(enlaces.first)) == .success(.trabajar(modelo: "it's/raro:9b", carpeta: nil, encargo: "")))
        #expect(sitio.texto("OMP").contains("Trabajar") && guiones.isEmpty)
        abre = false
        await #expect(throws: AperturaPrograma.Fallo.sinBrida) {
            try await apertura.abrirPrincipal(modelo: "a", cliente: BackendCliente(ejecutor: EjecutorDoble { _ in nil }))
        }
        let conectado = EstadoConexionPersona(harness: "codex", nombre: "Codex", instalado: true, conectado: true,
                                              modelo: ModeloPerfilHarness(idBackend: "a", nombre: "a", contexto: 8_192, vision: false),
                                              elegidoPorBrida: true, impedimento: nil, inicio: ConstructorPerfilHarness.inicios["codex"])
        #expect(try await apertura.abrir(conectado) == .macOS && guiones.count == 1)
    }

    // MARK: Avisos

    @Test("Se avisa de lo que no se está mirando, y el aviso se retira al mirarlo o al ponerse otra vez a trabajar")
    func avisos() async throws {
        let almacen = almacen()
        var avisos: [AvisoDeTrabajo] = [], delante = true
        almacen.avisar = { avisos.append($0) }
        almacen.enPrimerPlano = { delante }
        let sesion = try #require(await almacen.empezar(modelo: "a")), id = sesion.id, programa = motor.superficies[0]
        func contar(_ senal: SenalPrograma, novedad: Bool = true) async throws {
            programa.contar.yield(.estado(programa: "omp", situacion: senal, frase: "\(senal)", novedad: novedad))
            try await esperar { sesion.programa == EstadoPrograma(senal, frase: "\(senal)") }
        }
        try await contar(.esperaPermiso)
        try await contar(.trabajando)
        try await contar(.terminado)
        #expect(avisos == [.espera(id), .yaNo(id), .termina(id)] && sesion.sinVer)
        // Lo que ya decía al volver a él no es una noticia.
        avisos = []
        try await contar(.trabajando, novedad: false)
        try await contar(.esperaPregunta, novedad: false)
        #expect(avisos.isEmpty && !almacen.reclaman([]).isEmpty)
        // A la vista no se avisa, salvo que la persona esté en otra app.
        sesion.ensenar(en: PantallaTrabajar(vista: UUID(), ventana: UUID(), nombre: "x"))
        try await contar(.terminado)
        #expect(avisos.isEmpty && !sesion.sinVer)
        delante = false
        try await contar(.esperaCuenta)
        #expect(avisos == [.espera(id)])
        almacen.alVolver()
        #expect(avisos.last == .yaNo(id))
        // Pararse por un fallo también deja a la persona esperando sin saberlo; que ella salga del programa, no.
        avisos = []
        try await contar(.error)
        programa.contar.yield(.cerrado(1))
        try await esperar { avisos.count == 2 }
        programa.contar.yield(.cerrado(0))
        try await esperar { sesion.vida == .cerrado }
        #expect(avisos == [.espera(id), .espera(id)])
        #expect(NotificacionesBridaMapa.enlace(tipo: .trabajoEspera, accion: .abrir, id: id.uuidString.lowercased())
            == "brida://trabajar?sesion=\(id.uuidString.lowercased().replacing("-", with: "%2D"))")
    }

    @Test("Un programa puede pedir copiar algo de uno en uno, y nunca algo que no se pueda leer antes")
    func copiar() async throws {
        let almacen = almacen(), sesion = try #require(await almacen.empezar(modelo: "a")), programa = motor.superficies[0]
        programa.contar.yield(.quiereCopiar(String(repeating: "x", count: 300_000)))
        programa.contar.yield(.quiereCopiar("uno"))
        programa.contar.yield(.quiereCopiar("dos"))
        programa.contar.yield(.sinEstado)
        programa.di(.libre)
        try await esperar { sesion.programa == .libre }
        #expect(sesion.porCopiar == "uno")
        sesion.copiaDecidida()
        #expect(sesion.porCopiar == nil)
    }

    // MARK: Paleta y Asistente

    @Test("La paleta ofrece trabajar con cada modelo de chat y seguir con cada sesión")
    func paleta() {
        let id = UUID()
        let filas = CatalogoPaleta.trabajar(modelos: [("a", "Qwen4 35B")], sesiones: [(id, "recetas", "~/Documents/recetas")])
        #expect(filas.map(\.destino) == [.accion(.trabajarCon(modelo: "a")), .accion(.sesionTrabajar(id))])
        #expect(CatalogoPaleta.filtrar("trabajar qwen4", en: filas).map(\.id) == ["trabajar:modelo:a"])
        #expect(CatalogoPaleta.filtrar("recetas", en: filas).map(\.id) == ["trabajar:sesion:\(id.uuidString)"])
    }

    @Test("El Asistente ve las sesiones con su estado y deja un encargo escrito, sin empezarlo ni salirse de lo permitido")
    func asistente() async throws {
        let recetas = hogar.appending(path: "Documents/recetas", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: recetas, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: hogar) }
        let almacen = almacen()
        almacen.principal.borrador.elegir(carpeta: recetas)
        let viva = try #require(await almacen.empezar(modelo: "a")), cerrada = try #require(await almacen.empezar(modelo: "a"))
        motor.superficies[0].di(.esperaPermiso)
        try await esperar { viva.programa == .espera(.permiso, nil) }
        await almacen.cerrar(cerrada.id)

        var enlaces: [URL] = []
        let conector = ConectorHarnesses(almacen: AlmacenPerfilesHarness(hogar: hogar), localizador: LocalizadorHarness(hogar: hogar, entorno: [:]),
                                         catalogoModelos: hogar.appending(path: "no-hay.json"), control: hogar, carpetaEstado: hogar)
        var contexto = ContextoOrdenApp(hogar: hogar, defaults: defaults, conector: conector, carpetas: CarpetasPersonales.de(hogar, entorno: [:]))
        contexto.abre = { AperturaPrograma(terminal: $0, enBrida: { enlaces.append($0); return true }) }
        #expect(try await OrdenTrabajar.ver(contexto).disponible == false)
        contexto.motorTrabajar = motor
        motor.siguen = [SesionViva(id: viva.id, carpeta: nil, estado: .esperaPermiso)]
        let sesiones = try await OrdenTrabajar.ver(contexto).sesiones
        #expect(sesiones.map(\.estado).sorted() == ["cerrada", "pide_permiso"])
        #expect(Set(sesiones.map(\.nombre)) == ["recetas", "recetas 2"] && sesiones.allSatisfy { $0.carpeta == "~/Documents/recetas" })

        let hecho = try await OrdenTrabajar.abrir(OrdenTrabajar.Pedido(modelo: nil, carpeta: "~/Documents/recetas", encargo: "ordénalas"), contexto)
        #expect(hecho.carpeta == "~/Documents/recetas")
        #expect(leer(try #require(enlaces.first)) == .success(.trabajar(modelo: nil, carpeta: recetas.path, encargo: "ordénalas")))
        for mala in ["~", "/System", "~/no-esta", "relativa"] {
            await #expect(throws: ErrorOrdenApp.self, "\(mala)") {
                try await OrdenTrabajar.abrir(OrdenTrabajar.Pedido(modelo: nil, carpeta: mala, encargo: "x"), contexto)
            }
        }
        #expect(enlaces.count == 1)
        #expect(OrdenesApp.responder(["trabajar", "abrir", "--json-stdin"], en: contexto) { Data("{}".utf8) }.codigo == 2)
    }
}
