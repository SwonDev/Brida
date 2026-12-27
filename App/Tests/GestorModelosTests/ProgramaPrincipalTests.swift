import ArbolPulsable
import AppKit
import Foundation
import SwiftUI
import Testing
import Vision
@testable import GestorModelos
@testable import GestorModelosCore

/// Un Mac donde se instalan OMP y Tern: recuerda lo que se le pide y lo que ya hay.
private actor MacFalso: EjecutorBackend {
    private(set) var pedido: [String] = []
    private var instaladas: Set<String>
    private let retirada: Bool
    private var fallan: Set<String>
    private let ejecutable: String?
    /// Lo que no contesta hasta que la prueba lo suelta. La consulta retenida ya lleva lo que vio al pedirse.
    enum Retenida { case consulta, instalacion }
    private var retiene: Retenida?
    private var esperan: [CheckedContinuation<Void, Never>] = []
    private var lecturas = 0

    init(instaladas: Set<String> = [], retirada: Bool = false, fallan: Set<String> = [], ejecutable: String? = nil, retiene: Retenida? = nil) {
        self.instaladas = instaladas
        self.retirada = retirada
        self.fallan = fallan
        self.ejecutable = ejecutable
        self.retiene = retiene
    }

    var retenidas: Int { esperan.count }
    func soltar() {
        retiene = nil
        esperan.forEach { $0.resume() }
        esperan = []
    }
    /// Las nuevas ya contestan; las retenidas siguen esperando.
    func dejarPasar() { retiene = nil }
    private func pasar(_ que: Retenida) async {
        if retiene == que { await withCheckedContinuation { esperan.append($0) } }
    }

    func arreglar() { fallan = [] }
    func quitar(_ pieza: String) { instaladas.remove(pieza) }
    func poner(_ pieza: String) { instaladas.insert(pieza) }

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        let salida: String
        switch orden {
        case let .baseInstalar(pieza):
            pedido.append(pieza)
            await pasar(.instalacion)
            if fallan.contains(pieza) {
                salida = #"{"version_contrato":1,"estado":"error","pieza":"\#(pieza)","error":{"codigo":"red","mensaje":"Sin conexión"}}"#
            } else {
                instaladas.insert(pieza)
                salida = #"{"version_contrato":1,"estado":"ok","pieza":"\#(pieza)","resultado":"instalada","error":null}"#
            }
        case .basePreparar:
            pedido.append("preparar")
            salida = ejecutable.map { #"{"version_contrato":1,"estado":"ok","pieza":"omp","ejecutable":"\#($0)","error":null}"# }
                ?? #"{"version_contrato":1,"estado":"error","pieza":"omp","error":{"codigo":"sin_modelos","mensaje":"No se han podido pasar tus modelos"}}"#
        default:
            lecturas += 1
            salida = """
            {"version_contrato":1,"estado":"ok","error":null,"piezas":[\
            {"id":"tern","instalada":\(instaladas.contains("tern")),"bytes":140,"bajados":\(lecturas),"retirada":\(retirada)},\
            {"id":"omp","instalada":\(instaladas.contains("omp")),"bytes":360,"bajados":null,"retirada":false}]}
            """
            await pasar(.consulta)
        }
        return RespuestaRunner(orden: orden, codigoSalida: 0, datos: Data(salida.utf8))
    }
}

@Suite("OMP, el programa principal, y su terminal", .fueraDelGrupoCooperativo, .estadoCompartidoEnSerie)
@MainActor
struct ProgramaPrincipalTests {
    private func almacen(_ mac: MacFalso, defaults: UserDefaults = PreferenciasEnMemoria()) -> AlmacenPiezasBase {
        AlmacenPiezasBase(cliente: BackendCliente(ejecutor: mac), defaults: defaults, pausa: { await Task.yield() })
    }

    // MARK: Instalar

    @Test("Se instala Tern y después OMP, que así lo mantiene Tern")
    func orden() async {
        let mac = MacFalso(), piezas = almacen(mac)
        await piezas.comprobar()
        #expect(PasoPrincipal(piezas, terminal: .tern) == .falta(500, conTern: true))
        await piezas.instalarPrincipal(.tern)
        #expect(await mac.pedido == ["tern", "omp"])
        #expect(PasoPrincipal(piezas, terminal: .tern) == .listo(aviso: nil))
    }

    @Test("Con el terminal de macOS, o si la persona quitó Tern, solo se instala OMP")
    func sinTern() async {
        for (mac, terminal) in [(MacFalso(), TerminalElegido.macos), (MacFalso(retirada: true), .tern)] {
            let piezas = almacen(mac)
            await piezas.comprobar()
            #expect(PasoPrincipal(piezas, terminal: terminal) == .falta(360, conTern: false))
            await piezas.instalarPrincipal(terminal)
            #expect(await mac.pedido == ["omp"])
        }
    }

    @Test("Un Tern que no se puede instalar no deja sin OMP, y se dice")
    func ternFalla() async {
        let mac = MacFalso(fallan: ["tern"]), piezas = almacen(mac)
        await piezas.instalarPrincipal(.tern)
        #expect(PasoPrincipal(piezas, terminal: .tern) == .listo(aviso: "Sin conexión"))
        #expect(PasoPrincipal(piezas, terminal: .tern, conTerminal: true) == .error("Sin conexión"), "la puesta en marcha deja reintentarlo")
        let soloOMP = almacen(MacFalso(instaladas: ["omp"]))
        await soloOMP.comprobar()
        #expect(PasoPrincipal(soloOMP, terminal: .tern, conTerminal: true) == .falta(140, conTern: true), "quien ya tenía OMP también recibe Tern")
        let ninguno = almacen(MacFalso(fallan: ["tern", "omp"]))
        await ninguno.instalarPrincipal(.tern)
        #expect(PasoPrincipal(ninguno, terminal: .tern) == .error("Sin conexión"))
        #expect(PasoPrincipal(ninguno, terminal: .tern, instalado: true) == .listo(aviso: "Sin conexión"), "la persona ya tenía el suyo")
    }

    @Test("Lo que se quedó a medias sigue al volver a abrir la app, y lo que nadie pidió no empieza solo")
    func reanudar() async {
        let mac = MacFalso(fallan: ["omp"]), defaults = PreferenciasEnMemoria()
        await almacen(mac, defaults: defaults).reanudarPrincipal(.tern)
        #expect(await mac.pedido.isEmpty)
        await almacen(mac, defaults: defaults).instalarPrincipal(.tern)
        await mac.arreglar()
        await almacen(mac, defaults: defaults).reanudarPrincipal(.tern)
        #expect(await mac.pedido == ["tern", "omp", "omp"])
        await almacen(mac, defaults: defaults).reanudarPrincipal(.tern)
        #expect(await mac.pedido.count == 3)
    }

    @Test("Lo que se instaló y la persona quitó no vuelve al reanudar lo que faltaba")
    func quitadoNoVuelve() async {
        let mac = MacFalso(fallan: ["tern"]), defaults = PreferenciasEnMemoria()
        await almacen(mac, defaults: defaults).instalarPrincipal(.tern)
        await mac.quitar("omp")
        await mac.arreglar()
        await almacen(mac, defaults: defaults).reanudarPrincipal(.tern)
        #expect(await mac.pedido == ["tern", "omp", "tern"])
    }

    @Test("Mientras se descarga se ve cuánto lleva")
    func avance() async {
        let mac = MacFalso(retiene: .instalacion), piezas = almacen(mac)
        let instalacion = Task { await piezas.instalar(PiezaBase.tern) }
        #expect(await esperarConPlazo { (piezas.bajados[PiezaBase.tern] ?? 0) >= 2 })
        let paso = PasoPrincipal(piezas, terminal: .tern)
        if case let .instalando(pieza, bajados?, total?) = paso {
            #expect((pieza, total) == ("tern", 140))
            #expect(paso.fraccion == Double(bajados) / 140)
        } else {
            Issue.record("no se está instalando: \(paso)")
        }
        await mac.soltar()
        await instalacion.value
        #expect(piezas.fases[PiezaBase.tern] == .lista)
        #expect(PasoPrincipal.instalando(pieza: "omp", bajados: nil, total: 360).fraccion == nil)
    }

    /// La consulta sale antes de que haya nada instalado y contesta la última: lo que diga ya no vale.
    @Test("Una consulta que contesta tarde no vuelve a dar por quitado lo recién instalado", arguments: [true, false])
    func consultaTardia(instalaBrida: Bool) async {
        let mac = MacFalso(retiene: .consulta)
        // Sin ventana, dos consultas nunca comparten respuesta; y el seguimiento de la descarga no añade ninguna.
        let piezas = AlmacenPiezasBase(cliente: BackendCliente(ejecutor: LecturasEnVuelo(mac, ventana: .zero)),
                                       defaults: PreferenciasEnMemoria(), pausa: { throw CancellationError() })
        let tardia = Task { await piezas.comprobar() }
        let pedida = await esperarConPlazo { await mac.retenidas == 1 }
        #expect(pedida)
        if instalaBrida {
            await piezas.instalar(PiezaBase.tern)
            await mac.soltar()
        } else {
            // La instaló la persona por su cuenta, y otra consulta ya lo ha visto.
            await mac.poner("tern")
            await mac.dejarPasar()
            await piezas.comprobar()
            await mac.soltar()
        }
        await tardia.value
        #expect(piezas.fases[PiezaBase.tern] == .lista)
        #expect(piezas.fases[PiezaBase.omp] == .falta, "de lo demás sí se aprende")
        await mac.quitar("tern")
        await piezas.comprobar()
        #expect(piezas.fases[PiezaBase.tern] == .falta, "una consulta nueva sí lo cambia")
    }

    @Test("El almacén de toda la app no mira ni instala nada desde una prueba")
    func inerteEnPruebas() async {
        await AlmacenPiezasBase.compartido.instalarPrincipal(.tern)
        #expect(AlmacenPiezasBase.compartido.fases.isEmpty)
    }

    @Test("El total de la puesta en marcha suma OMP y Tern si faltan",
          .enabled(if: LectorDeImagenes.funciona, Comment(rawValue: LectorDeImagenes.motivo)), arguments: [("faltan", "73,5 GB", "77,4 GB"), ("listas", "73 GB", "76,7 GB")])
    func total(modo: String, descarga: String, ocupa: String) async throws {
        let temporal = FileManager.default.temporaryDirectory.appending(path: "total-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: temporal, withIntermediateDirectories: true)
        defer {
            RegistroIdiomaActivo.compartido.restablecer()
            try? FileManager.default.removeItem(at: temporal)
        }
        let plan = try CapturasRecorridosTests.planPequeno()
        let entorno = CapturasInterfazTests.Entorno(idioma: .espanol, carpeta: temporal, ejecutor: EjecutorDoble { orden in
            let datos = if case .puestaEnMarchaPlan = orden { plan }
                else { Data(#"{"version_contrato":1,"error":null,"estado":"sin_plan","capacidades":[]}"#.utf8) }
            return .success(RespuestaRunner(orden: orden, codigoSalida: 0, datos: datos))
        })
        let app = entorno.almacen
        app.asistentePuestaEnMarcha = AlmacenAsistentePrimeraEjecucion(
            repositorio: RepositorioProgresoAsistente(directorio: temporal), servicioPermisos: PermisosFalsos())
        app.asistentePuestaEnMarcha.alternarUso(UsoBrida.allCases[0])
        app.asistentePuestaEnMarcha.irAPaso(.descarga)
        let piezas = AlmacenPiezasBase(cliente: BackendCliente(ejecutor: SemillaPiezasBase(modo: modo)), defaults: PreferenciasEnMemoria())
        await piezas.comprobar()
        let foto = temporal.appending(path: "foto.png")
        try await CapturasInterfazTests.fotografiar(
            entorno.raiz { VistaPuestaEnMarcha(piezas: piezas) }.environment(\.locale, entorno.idioma.locale),
            ancho: 1000, alto: 1100, oscuro: false, en: foto)
        let lectura = VNRecognizeTextRequest()
        lectura.usesLanguageCorrection = false
        try VNImageRequestHandler(url: foto).perform([lectura])
        let texto = (lectura.results ?? []).compactMap { $0.topCandidates(1).first?.string }
        #expect(texto.contains { $0.contains(descarga) } && texto.contains { $0.contains(ocupa) }, "\(texto)")
    }

    // MARK: Abrir

    /// Lo que se le pide a cada terminal, sin abrir ninguno.
    @MainActor
    private final class Terminales {
        var tern: [[String]] = []
        var mostrado: [[String]] = []
        var macOS: [URL] = []
    }

    private func apertura(_ pedidos: Terminales, hogar: URL, terminal: TerminalElegido = .tern, instalado: Bool = true, enMarcha: Bool = true,
                          falla: Set<String> = [], alFrente: Bool = true, macOS: Bool = true) -> AperturaPrograma {
        var tern = TerminalTern()
        tern.localizar = { instalado ? URL(filePath: "/Aplicaciones/Tern.app") : nil }
        tern.enMarcha = { enMarcha }
        tern.ordenar = { _, argumentos in
            await MainActor.run { pedidos.tern.append(argumentos) }
            return !falla.contains(argumentos[1])
        }
        tern.mostrar = { _, argumentos in pedidos.mostrado.append(argumentos); return alFrente }
        return AperturaPrograma(localizador: LocalizadorHarness(hogar: hogar, entorno: [:]), carpeta: hogar.appending(path: "guiones"),
                                terminal: terminal, tern: tern, lanzar: { pedidos.macOS.append($0); return macOS })
    }

    private func casa(con programa: String) throws -> URL {
        let hogar = FileManager.default.temporaryDirectory.appending(path: "abrir-\(UUID().uuidString)", directoryHint: .isDirectory)
        let orden = hogar.appending(path: ".local/bin/\(programa)")
        try FileManager.default.createDirectory(at: orden.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Anota desde dónde se abre, con qué y qué recibe.
        try Data("#!/bin/sh\n{ pwd -P; echo \"TSP=$TERN_TSP\"; echo \"$@\"; } > \"$HOME/visto\"\n".utf8).write(to: orden)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: orden.path)
        return hogar
    }

    /// Ejecuta el guion como lo haría un terminal y devuelve lo que vio el programa.
    private nonisolated func ejecutar(_ guion: URL, en hogar: URL) throws -> [String] {
        let terminal = Process()
        terminal.executableURL = guion
        terminal.environment = ["HOME": hogar.path, "PATH": "/usr/bin:/bin", "TERM": "dumb"]
        terminal.standardOutput = FileHandle.nullDevice
        try terminal.run()
        terminal.waitUntilExit()
        return try String(contentsOf: hogar.appending(path: "visto"), encoding: .utf8).split(separator: "\n").map(String.init)
    }

    private func conectado(_ id: String) -> EstadoConexionPersona {
        EstadoConexionPersona(harness: id, nombre: id, instalado: true, conectado: true,
                              modelo: ModeloPerfilHarness(idBackend: "a", nombre: "a", contexto: 8_192, vision: false),
                              elegidoPorBrida: true, impedimento: nil, inicio: ConstructorPerfilHarness.inicios[id])
    }

    @Test("Una app que solo dice ser Tern no se abre: hace falta la firma de su autor")
    nonisolated func ternDeOtro() async throws {
        let app = FileManager.default.temporaryDirectory.appending(path: "tern-\(UUID().uuidString)/Tern.app", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: app.deletingLastPathComponent()) }
        let programa = app.appending(path: "Contents/MacOS/tern")
        try FileManager.default.createDirectory(at: programa.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: URL(filePath: "/usr/bin/true"), to: programa)
        let info = ["CFBundleIdentifier": TerminalTern.identificador, "CFBundleExecutable": "tern", "CFBundlePackageType": "APPL"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: app.appending(path: "Contents/Info.plist"))
        #expect(Bundle(url: app)?.bundleIdentifier == TerminalTern.identificador)
        #expect(await TerminalTern.firmadaPorSuAutor(app) == false)
        let firma = try Process.run(URL(filePath: "/usr/bin/codesign"), arguments: ["--force", "--sign", "-", app.path])
        firma.waitUntilExit()
        #expect(firma.terminationStatus == 0)
        #expect(await TerminalTern.firmadaPorSuAutor(app) == false, "una firma local no la hace nadie")
    }

    @Test("Con Tern abierto se añade una pestaña a su ventana; cerrado, se abre con ella")
    func pestana() async throws {
        let hogar = try casa(con: "codex"), pedidos = Terminales()
        defer { try? FileManager.default.removeItem(at: hogar) }
        let guion = hogar.appending(path: "guiones/codex.command").path, trabajo = hogar.appending(path: "Brida/Programas").path
        #expect(try await apertura(pedidos, hogar: hogar).abrir(conectado("codex")) == .tern)
        #expect(pedidos.tern == [["new", "tab", "--cwd", trabajo, "--", "/bin/zsh", guion]])
        #expect(pedidos.mostrado == [[]], "se trae delante, sin abrir otra")
        #expect(FileManager.default.fileExists(atPath: trabajo))

        pedidos.tern = []
        #expect(try await apertura(pedidos, hogar: hogar, falla: ["tab"]).abrir(conectado("codex")) == .tern)
        #expect(pedidos.tern.map { $0[1] } == ["tab", "session"], "sin ninguna sesión se empieza una")

        #expect(try await apertura(pedidos, hogar: hogar, alFrente: false).abrir(conectado("codex")) == .tern)
        #expect(pedidos.macOS.isEmpty, "con la pestaña hecha no se abre otra vez, aunque Tern no pase al frente")

        (pedidos.tern, pedidos.mostrado) = ([], [])
        #expect(try await apertura(pedidos, hogar: hogar, enMarcha: false).abrir(conectado("codex")) == .tern)
        #expect(pedidos.tern.isEmpty)
        #expect(pedidos.mostrado == [["-e", "/bin/zsh", guion]])
        #expect(pedidos.macOS.isEmpty)
    }

    @Test("Sin Tern, o si no contesta, se abre en el terminal de macOS y se dice por qué")
    func respaldo() async throws {
        let hogar = try casa(con: "codex"), pedidos = Terminales()
        defer { try? FileManager.default.removeItem(at: hogar) }
        #expect(try await apertura(pedidos, hogar: hogar, instalado: false).abrir(conectado("codex")) == .sinTern)
        #expect(try await apertura(pedidos, hogar: hogar, falla: ["tab", "session"]).abrir(conectado("codex")) == .ternNoContesta)
        pedidos.tern = []
        #expect(try await apertura(pedidos, hogar: hogar, terminal: .macos).abrir(conectado("codex")) == .macOS)
        #expect(pedidos.tern.isEmpty, "si la persona elige el de macOS, a Tern no se le pide nada")
        #expect(pedidos.macOS.count == 3)
        #expect(AperturaPrograma.Sitio.sinTern.texto("Codex")
            == "Tern no está en este Mac, así que Codex se abre en el terminal de macOS, en la carpeta ~/Brida/Programas.")
        await #expect(throws: AperturaPrograma.Fallo.sinTerminal) {
            try await apertura(pedidos, hogar: hogar, terminal: .macos, macOS: false).abrir(conectado("codex"))
        }
    }

    @Test("Los demás programas se abren con su perfil, su carpeta y su propia interfaz, no como un chat de Tern")
    func conPerfil() async throws {
        let hogar = try casa(con: "codex"), pedidos = Terminales()
        defer { try? FileManager.default.removeItem(at: hogar) }
        let macOS = apertura(pedidos, hogar: hogar, terminal: .macos)
        _ = try await macOS.abrir(conectado("codex"))
        let guion = try #require(pedidos.macOS.first)
        #expect(try String(contentsOf: guion, encoding: .utf8).contains("CODEX_HOME=\"$HOME/.config/brida/harnesses/codex/estado\" codex"))
        // En la carpeta personal, Codex y Claude Code leerían la configuración de siempre como la de un proyecto.
        let visto = try ejecutar(guion, en: hogar)
        #expect(visto[0].hasSuffix("/\(hogar.lastPathComponent)/Brida/Programas"))
        #expect(visto[1] == "TSP=0")
        #expect(visto[2] == "--profile brida -c project_root_markers=[]")
        await #expect(throws: AperturaPrograma.Fallo.self, "su orden lleva ya un encargo escrito") { try await macOS.abrir(conectado("openclaw")) }
        await #expect(throws: AperturaPrograma.Fallo.self, "no está instalado") { try await macOS.abrir(conectado("hermes")) }
        #expect(pedidos.macOS.count == 1)
    }

    @Test("OMP se prepara, se abre con el modelo elegido y conserva su interfaz en Tern")
    func principal() async throws {
        let hogar = try casa(con: "omp"), pedidos = Terminales()
        defer { try? FileManager.default.removeItem(at: hogar) }
        let mac = MacFalso(ejecutable: hogar.appending(path: ".local/bin/omp").path)
        #expect(try await apertura(pedidos, hogar: hogar).abrirPrincipal(modelo: "it's/raro:9b", cliente: BackendCliente(ejecutor: mac)) == .tern)
        #expect(await mac.pedido == ["preparar"])
        let visto = try ejecutar(hogar.appending(path: "guiones/omp.command"), en: hogar)
        let ajustes = hogar.appending(path: "guiones/omp.yml")
        #expect(Array(visto.dropFirst()) == ["TSP=", "--config=\(ajustes.path) --model=local-mcode/it's/raro:9b"])
        // Sin esto, un OMP cuyo asistente inicial se cerró a medias lo vuelve a enseñar.
        #expect(try String(contentsOf: ajustes, encoding: .utf8) == "startup:\n  setupWizard: false\n")
        await #expect(throws: AperturaPrograma.Fallo.sinPreparar("No se han podido pasar tus modelos")) {
            try await apertura(pedidos, hogar: hogar).abrirPrincipal(modelo: "a", cliente: BackendCliente(ejecutor: MacFalso()))
        }
        #expect(pedidos.tern.count == 1, "sin prepararlo no se abre nada")
        let cancelada = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await apertura(pedidos, hogar: hogar).abrirPrincipal(modelo: "a", cliente: BackendCliente(ejecutor: mac))
        }
        await #expect(throws: CancellationError.self) { try await cancelada.value }
        #expect(pedidos.tern.count == 1, "lo que se canceló mientras se preparaba no se abre")
    }

    @Test("El OMP de la persona va antes que el que mantiene Tern")
    func cualOMP() throws {
        let hogar = FileManager.default.temporaryDirectory.appending(path: "omp-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: hogar) }
        let omp = try #require(CatalogoHarnesses.buscar(id: AperturaPrograma.principal))
        for relativa in ["Library/Application Support/Tern/omp/bin/omp", ".bun/bin/omp", ".local/bin/omp"] {
            let ruta = hogar.appending(path: relativa)
            try FileManager.default.createDirectory(at: ruta.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: ruta)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: ruta.path)
            #expect(LocalizadorHarness(hogar: hogar, entorno: [:]).ejecutable(de: omp)?.path == ruta.path)
        }
    }

    // MARK: El Asistente

    @Test("El Asistente abre OMP con el modelo pedido o el recomendado, y dice en qué terminal")
    func asistente() async throws {
        let hogar = try casa(con: "omp"), pedidos = Terminales()
        defer { try? FileManager.default.removeItem(at: hogar) }
        let catalogo = hogar.appending(path: ".minimax/modelos-locales.json")
        try FileManager.default.createDirectory(at: catalogo.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"chico":{"contexto":8192,"pesos_gib":2},"grande":{"contexto":8192,"pesos_gib":9}}"#.utf8).write(to: catalogo)
        let conector = ConectorHarnesses(almacen: AlmacenPerfilesHarness(hogar: hogar), localizador: LocalizadorHarness(hogar: hogar, entorno: [:]),
                                         catalogoModelos: catalogo, control: hogar, carpetaEstado: hogar)
        let defaults = PreferenciasEnMemoria()
        var contexto = ContextoOrdenApp(hogar: hogar, defaults: defaults, conector: conector,
                                        carpetas: CarpetasPersonales.de(hogar, entorno: [:]))
        contexto.cliente = BackendCliente(ejecutor: MacFalso(ejecutable: hogar.appending(path: ".local/bin/omp").path))
        contexto.abre = { terminal in apertura(pedidos, hogar: hogar, terminal: terminal) }
        func abrir(_ entrada: String) async throws -> OrdenHarnesses.Apertura {
            try await OrdenHarnesses.abrir(JSONDecoder().decode(OrdenHarnesses.PedidoAbrir.self, from: Data(entrada.utf8)), contexto)
        }
        let recomendado = try await abrir(#"{"harness":"omp"}"#)
        #expect(recomendado.nombre == "OMP" && recomendado.resultado.contains("en Tern"))
        #expect(try ejecutar(hogar.appending(path: "guiones/omp.command"), en: hogar).last?.hasSuffix(" --model=local-mcode/grande") == true)
        PreferenciaOrden.todas.first { $0.id == "terminal" }?.escribir("macos", defaults)
        #expect(try await abrir(#"{"harness":"omp","modelo":"chico"}"#).modelo == "Chico")
        #expect(pedidos.macOS.count == 1, "respeta el terminal elegido")
        #expect(try ejecutar(hogar.appending(path: "guiones/omp.command"), en: hogar).last?.hasSuffix(" --model=local-mcode/chico") == true)
        await #expect(throws: ErrorConexionHarness.modeloDesconocido("no-esta")) { try await abrir(#"{"harness":"omp","modelo":"no-esta"}"#) }
        await #expect(throws: ErrorConexionHarness.desconocido("inventado")) { try await abrir(#"{"harness":"inventado"}"#) }
        // Una entrada que no se entiende se rechaza antes de esperar a nada.
        #expect(OrdenesApp.responder(["harness", "abrir", "--json-stdin"], en: contexto) { Data("{}".utf8) }.codigo == 2)
    }

    // MARK: El ajuste

    @Test("Al preparar la desinstalación se dice que Tern y OMP se quedan", arguments: ["es", "en", "zh-Hans"])
    func desinstalar(idioma: String) {
        let texto = TextosZona02c.t("tareas.desinstalar-hecho", locale: Locale(identifier: idioma))
        #expect(texto.contains("Tern") && texto.contains("OMP"))
    }

    @Test("El terminal es Tern si nadie elige otra cosa, y lo elegido se conserva")
    func ajuste() {
        let defaults = PreferenciasEnMemoria()
        let preferencias = PreferenciasApp(defaults: defaults)
        #expect(preferencias.terminal == .tern)
        preferencias.terminal = .macos
        #expect(PreferenciasApp(defaults: defaults).terminal == .macos)
        #expect(TerminalElegido.guardado(en: defaults) == .macos)
    }
}
