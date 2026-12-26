import Foundation
import GestorModelosCore
import Testing
@testable import BarraBrida

@Suite("Lo que Limpieza, Desinstalar y Discos nunca se llevan", .estadoDePruebaPropio)
@MainActor
struct LoQueSeQuedaTests {
    private let casa = CasaDePrueba(), carpeta = CarpetaDePrueba(), abiertos = AbiertosFalsos(), permisos = PermisosFalsos()
    private let apps = AppsDePrueba(conocidas: ["com.lejos.App", "com.ejemplo.Notas.beta"])

    private func limpieza(conTodo: Bool = false) async -> UtilidadLimpieza {
        permisos.estados[.discoEntero] = conTodo ? .concedido : .falta
        let lugares = LugaresDePrueba(casa.lugares)
        let utilidad = UtilidadLimpieza(carpeta: carpeta.url, casa: casa.casa, lugares: { lugares.leer() }, apps: apps, abiertos: abiertos, papelera: casa.papelera, permisos: permisos) { $0.aceptar() }
        utilidad.arrancar()
        utilidad.buscar()
        await utilidad.terminar()
        return utilidad
    }

    private func desinstalar(_ nombre: String) async throws -> UtilidadDesinstalar {
        permisos.estados[.discoEntero] = .concedido
        let lugares = LugaresDePrueba(casa.lugares)
        let utilidad = UtilidadDesinstalar(casa: casa.casa, lugares: { lugares.leer() }, mac: apps, abiertos: abiertos, papelera: casa.papelera,
                                           arranques: DesinstalarTests.ArranquesFalsos(), permisos: permisos) { $0.aceptar() }
        utilidad.arrancar()
        utilidad.mirar(.pantalla)
        await utilidad.terminar()
        utilidad.elegir(try #require(utilidad.apps.first { $0.nombre == nombre }))
        await utilidad.terminar()
        return utilidad
    }

    private func rutas(_ utilidad: UtilidadLimpieza, _ clase: ClaseLimpieza) -> Set<String> {
        Set(utilidad.de(clase).flatMap(\.piezas).map { rutaCorta($0.ruta, casa: casa.casa) })
    }

    private func lanzar(_ programa: String, _ argumentos: String...) throws {
        let proceso = Process()
        proceso.executableURL = URL(fileURLWithPath: programa)
        proceso.arguments = argumentos
        proceso.standardOutput = FileHandle.nullDevice
        proceso.standardError = FileHandle.nullDevice
        try proceso.run()
        proceso.waitUntilExit()
        #expect(proceso.terminationStatus == 0)
    }

    // MARK: Limpieza

    @Test("Lo que se pidió no ver no vuelve porque la app cree otra caché")
    func excluir() async throws {
        casa.app("Notas", "com.ejemplo.Notas")
        casa.archivo("Library/Caches/com.ejemplo.Notas/a")
        let antes = await limpieza()
        antes.excluir(try #require(antes.de(.caches).first))
        casa.archivo("Library/Caches/com.ejemplo.Notas.ShipIt/a")
        let despues = await limpieza()
        #expect(despues.hallazgos.isEmpty && despues.marcados.isEmpty && despues.ajustes.excluidos.count == 1)
    }

    @Test("Una caché que guarda algo de la persona no se ofrece: Raycast, y las que lo dicen por dentro")
    func cachesConDatos() async {
        casa.app("Raycast", "com.raycast.macos")
        casa.app("Dibujo", "com.otra.Dibujo")
        casa.app("Notas", "com.ejemplo.Notas")
        casa.archivo("Library/Caches/com.raycast.macos/urlcache/a")
        casa.archivo("Library/Caches/com.otra.Dibujo/v2/Drafts/a")
        casa.archivo("Library/Caches/com.ejemplo.Notas/v2/imagenes/a")
        #expect(rutas(await limpieza(), .caches) == ["~/Library/Caches/com.ejemplo.Notas"])
    }

    @Test("De una sesión vieja de Claude Code se queda la memoria del proyecto")
    func memoria() async {
        casa.archivo(".claude/projects/-viejo/a.jsonl", dias: 120)
        casa.archivo(".claude/projects/-viejo/memory/MEMORY.md", kb: 1, dias: 120)
        let utilidad = await limpieza()
        #expect(rutas(utilidad, .asistentes) == ["~/.claude/projects/-viejo/a.jsonl"])
        utilidad.marcar(.asistentes, true)
        utilidad.pedirLimpiar()
        await utilidad.terminar()
        #expect(casa.hay(".claude/projects/-viejo/memory/MEMORY.md") && casa.papelera.movidas.count == 1)
    }

    @Test("Un cambio reciente cuenta, por hondo que esté")
    func cambioHondo() async {
        for app in ["com.viva.Juego", "com.quieta.Juego"] {
            casa.archivo("Library/Saved Application State/\(app).savedState/a", dias: 60)
            casa.archivo("Library/Application Support/\(app)/a/b/c/datos", dias: app == "com.viva.Juego" ? 0 : 60)
            casa.envejecer("\(casa.casa)/Library/Application Support/\(app)/a/b/c", 60)
        }
        for proyecto in ["-vivo", "-quieto"] {
            casa.archivo(".claude/projects/\(proyecto)/s/subagents/tarea/a.jsonl", dias: proyecto == "-vivo" ? 0 : 120)
            casa.envejecer("\(casa.casa)/.claude/projects/\(proyecto)/s/subagents/tarea", 120)
        }
        let utilidad = await limpieza()
        #expect(utilidad.de(.restos).map(\.nombre) == ["com.quieta.Juego"] && rutas(utilidad, .asistentes) == ["~/.claude/projects/-quieto"])
    }

    @Test("No es resto lo de una herramienta de terminal, un ayudante de una app viva ni un complemento")
    func restos() async throws {
        casa.archivo("Library/Application Support/com.vercel.cli/auth.json", dias: 60)
        casa.archivo("Library/HTTPStorages/com.lejos.App.helper/a", dias: 60)
        casa.archivo("Library/Preferences/com.sonidos.Sinte.plist", dias: 60)
        casa.archivo("Library/Preferences/com.borrada.Juego.plist", dias: 60)
        let ficha = casa.plist("Complementos/Sinte.component/Contents/Info.plist", ["CFBundleIdentifier": "com.sonidos.Sinte.au"])
        let lugares = casa.lugares
        let conComplementos = LugaresMac(casa: lugares.casa, apps: lugares.apps, deBrida: lugares.deBrida, complementos: [casa.lugares.en("Complementos")])
        #expect(FileManager.default.fileExists(atPath: ficha))
        let buscador = BuscadorLimpieza(guardas: GuardasEspacio(lugares: conComplementos), apps: [], enMarcha: [], copias: apps.copias)
        #expect(buscador.buscar().map(\.nombre) == ["com.borrada.Juego"])
    }

    @Test("Una carpeta de compilación con un repositorio, un vídeo o un documento dentro se queda")
    func proyectos() async throws {
        for ruta in ["v/package.json", "v/out/video.mp4", "v/build/sitio/.git/HEAD", "v/node_modules/@yo/lib/.git/HEAD", "v/dist/a.js", "hondo/Cargo.toml", "hondo/target/CACHEDIR.TAG", "hondo/target/a/b/c/lib/.git/HEAD", "py/pyproject.toml", "py/.venv/src/lib/.git/HEAD"] {
            casa.archivo("Projects/" + ruta)
        }
        try "out\nbuild\ndist\nnode_modules\n".write(toFile: casa.casa + "/Projects/v/.gitignore", atomically: true, encoding: .utf8)
        try lanzar(try #require(BuscadorProyectos.gitInstalado), "-C", casa.casa + "/Projects/v", "init", "-q")
        #expect(rutas(await limpieza(), .proyectos) == ["~/Projects/v/dist"])
    }

    @Test("Antes de mover se busca otra vez: lo que ya no saldría se queda y se dice")
    func alMover() async throws {
        casa.archivo("Projects/w/package.json", kb: 1)
        casa.archivo("Projects/w/node_modules/a.js")
        let utilidad = await limpieza()
        utilidad.marcar(.proyectos, true)
        casa.archivo("Projects/w/node_modules/mio/.git/HEAD", kb: 1)
        utilidad.pedirLimpiar()
        await utilidad.terminar()
        #expect(casa.papelera.movidas.isEmpty && utilidad.resultado?.quedadas.map(\.veto) == [.cambiado])
    }

    @Test("Una carpeta con otro disco montado dentro no se mueve, y su tamaño se dice incompleto")
    func discoDentro() async throws {
        casa.archivo("Projects/web/package.json", kb: 1)
        casa.archivo("Projects/web/node_modules/a.js")
        let punto = casa.casa + "/Projects/web/node_modules/disco", imagen = (casa.casa as NSString).deletingLastPathComponent + "/prueba.dmg"
        try FileManager.default.createDirectory(atPath: punto, withIntermediateDirectories: true)
        try lanzar("/usr/bin/hdiutil", "create", "-quiet", "-size", "5m", "-fs", "HFS+", "-volname", "PruebaDeBrida", imagen)
        let antes = await limpieza()
        #expect(antes.de(.proyectos).count == 1)
        antes.marcar(.proyectos, true)
        try lanzar("/usr/bin/hdiutil", "attach", "-quiet", "-nobrowse", "-mountpoint", punto, imagen)
        let disco = try #require(TablaMontajesSistema().entradas().first { $0.puntoMontaje == punto }).origen
        let carpeta = casa.casa + "/Projects/web/node_modules"
        let veto = casa.guardas.veto(carpeta, ambito: [casa.casa]), medida = MedidorEspacio.medir(carpeta), despues = await limpieza()
        antes.pedirLimpiar()
        await antes.terminar()
        // Por su disco, no por su carpeta: así no se queda la imagen conectada.
        try lanzar("/usr/bin/hdiutil", "detach", "-force", "-quiet", disco)
        #expect(veto == .conDisco && medida?.completa == false && despues.de(.proyectos).isEmpty && casa.papelera.movidas.isEmpty)
    }

    @Test("Un .dmg cifrado o en el que se puede escribir no es un instalador, ni un .zip con documentos")
    func instaladores() async throws {
        casa.archivo("Downloads/privado.dmg", kb: 10)
        try LimpiezaTests.instalador(casa.casa + "/Downloads/app.dmg")
        try LimpiezaTests.zip(con: ["Cosa.app/a", "tesis.docx"]).write(to: URL(fileURLWithPath: casa.casa + "/Downloads/copia.zip"))
        try LimpiezaTests.zip(con: ["Cosa.app/a", "LEEME.txt", "__MACOSX/a"]).write(to: URL(fileURLWithPath: casa.casa + "/Downloads/app.zip"))
        #expect(rutas(await limpieza(conTodo: true), .instaladores) == ["~/Downloads/app.dmg", "~/Downloads/app.zip"])
    }

    @Test("Apagarla a media mudanza no vuelve a crear su carpeta")
    func apagar() async throws {
        casa.app("Notas", "com.ejemplo.Notas")
        casa.archivo("Library/Caches/com.ejemplo.Notas/a")
        let utilidad = await limpieza()
        utilidad.pedirLimpiar()
        utilidad.parar()
        try await Task.sleep(for: .milliseconds(500))
        #expect(!FileManager.default.fileExists(atPath: carpeta.url.path))
    }

    // MARK: Desinstalar

    @Test("Los datos aparte de una app con documentos de la persona se enseñan sin marcar")
    func documentos() async throws {
        casa.app("Notas", "com.ejemplo.Notas")
        casa.archivo("Library/Containers/com.ejemplo.Notas/Data/Documents/novela.txt")
        for suyo in ["Application Support/com.ejemplo.Notas/v/Fotos.photoslibrary/a", "WebKit/com.ejemplo.Notas/m/pesos.gguf", "HTTPStorages/com.ejemplo.Notas/r/.git/HEAD"] {
            casa.archivo("Library/" + suyo)
        }
        casa.archivo("Library/Caches/com.ejemplo.Notas/a")
        let utilidad = try await desinstalar("Notas")
        #expect(utilidad.restos.map(\.duda) == [nil, .documentos, .documentos, .documentos, .documentos] && utilidad.marcados == [casa.casa + "/Library/Caches/com.ejemplo.Notas"])
    }

    @Test("No se lleva lo de una app hermana guardada en otro sitio, y con otra copia de la misma no marca nada")
    func enOtroSitio() async throws {
        casa.app("Notas", "com.ejemplo.Notas")
        casa.app("App", "com.lejos.App")
        for nombre in ["com.ejemplo.Notas", "com.ejemplo.Notas.beta", "com.lejos.App"] { casa.archivo("Library/Caches/\(nombre)/a") }
        #expect(try await desinstalar("Notas").restos.map { ($0.pieza.ruta as NSString).lastPathComponent } == ["com.ejemplo.Notas"])
        let copiada = try await desinstalar("App")
        #expect(copiada.restos.map(\.duda) == [.copia] && copiada.marcados.isEmpty)
    }

    @Test("Apagarla a media mudanza deja la app en su sitio y no inventa un fallo")
    func apagarDesinstalar() async throws {
        let app = casa.app("Notas", "com.ejemplo.Notas"), utilidad = try await desinstalar("Notas")
        utilidad.pedirQuitar()
        utilidad.parar()
        await utilidad.terminar()
        #expect(utilidad.fin == nil && utilidad.fase == .lista && casa.hay(app) && casa.papelera.movidas.isEmpty)
    }

    // MARK: Discos

    @Test("De un disco de red no se mueve nada, tampoco si es una carpeta de proyectos elegida a mano")
    func deRed() {
        func montaje(_ punto: String, _ tipo: String) -> EntradaMontaje { EntradaMontaje(tipo: tipo, puntoMontaje: punto, origen: tipo == "smbfs" ? "//casa/comun" : "/dev/disk9", libreBytes: 1, totalBytes: 2) }
        let montajes = [montaje("/", "apfs"), montaje("/Volumes/comun", "smbfs"), montaje("/Volumes/comun/usb", "apfs")]
        func veto(_ ruta: String) -> VetoEspacio? { GuardasEspacio.vetoDeMontaje(ruta, montajes) }
        #expect(veto("/Volumes/comun/web/node_modules") == .compartida && veto("/Volumes/comun/usb/x") == nil && veto("/casa/x") == nil && veto("/Volumes/comun") == .conDisco)
    }

    @Test("A mano no se rompe un documento por dentro, ni lo de Brida por una mayúscula, ni una carpeta compartida")
    func discos() {
        for ruta in ["Documents/n.photoslibrary/originals/a", "Fotos/Boda.lrlibrary/x/a", "Documents/Cancion.logicx/a", "brida/AI/m"] { casa.archivo(ruta, kb: 1) }
        let explorador = ExploradorDiscos(guardas: casa.guardas), ambito = [casa.casa]
        #expect(["Documents/n.photoslibrary/originals", "Documents/Cancion.logicx/a"].allSatisfy { explorador.veto(casa.casa + "/" + $0, ambito: ambito) == .fuera })
        #expect(explorador.veto(casa.casa + "/brida", ambito: ambito) == .deBrida)
        #expect(!ExploradorDiscos.seAbre(EntradaDisco(ruta: casa.casa + "/Fotos/Boda.lrlibrary", carpeta: true)))
        let deRed = DiscoMac(ruta: "/Volumes/comun", nombre: "comun", total: 1, libre: 1, expulsable: true, deRed: true)
        #expect(ExploradorDiscos.ambito(casa: casa.casa, discos: [deRed]) == [casa.casa])
    }

    @Test("Antes de mover una carpeta dice si dentro hay repositorios o bibliotecas de fotos")
    func avisos() async throws {
        for ruta in ["Trabajo/web/.git/HEAD", "Trabajo/web/node_modules/x/.git/HEAD", "Trabajo/Fotos.photoslibrary/a", "Otra/a"] { casa.archivo(ruta, kb: 1) }
        permisos.estados[.discoEntero] = .falta
        let lugares = LugaresDePrueba(casa.lugares)
        var textos: [String] = []
        let utilidad = UtilidadDiscos(casa: casa.casa, lugares: { lugares.leer() }, mac: DiscosTests.MacFalso(), abiertos: abiertos, papelera: casa.papelera, permisos: permisos) { textos.append($0.texto) }
        utilidad.mirar(.pantalla)
        utilidad.entrar(casa.casa)
        await utilidad.terminar()
        for nombre in ["Trabajo", "Otra"] { utilidad.pedirMover(try #require(utilidad.entradas.first { $0.nombre == nombre })) }
        #expect(textos.count == 2 && textos[0].contains(TextosDiscos.t("discos.pregunta.git", 1)) && textos[0].contains(TextosDiscos.t("discos.pregunta.bibliotecas", 1)))
        #expect(!textos[1].contains("\n"))
    }
}
