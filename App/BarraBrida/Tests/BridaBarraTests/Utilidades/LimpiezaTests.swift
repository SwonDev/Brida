import Foundation
import Testing
@testable import BarraBrida

@Suite("Limpieza: qué sobra y qué no", .estadoDePruebaPropio)
@MainActor
struct LimpiezaTests {
    private let casa = CasaDePrueba(), carpeta = CarpetaDePrueba(), abiertos = AbiertosFalsos(), permisos = PermisosFalsos()
    private let apps = AppsDePrueba(conocidas: ["com.enotrositio.App"])
    private final class Preguntas { var hechas: [PreguntaUtilidad] = []; var acepta = true }
    private let preguntas = Preguntas(), lugares: LugaresDePrueba

    init() { lugares = LugaresDePrueba(casa.lugares) }

    private func nueva() -> UtilidadLimpieza {
        permisos.estados[.discoEntero] = permisos.estados[.discoEntero] ?? .falta
        let preguntas = preguntas, lugares = lugares
        let utilidad = UtilidadLimpieza(carpeta: carpeta.url, casa: casa.casa, lugares: { lugares.leer() }, apps: apps, abiertos: abiertos, papelera: casa.papelera, permisos: permisos) {
            preguntas.hechas.append($0)
            if preguntas.acepta { $0.aceptar() }
        }
        utilidad.arrancar()
        return utilidad
    }

    private func buscada() async -> UtilidadLimpieza {
        let utilidad = nueva()
        utilidad.buscar()
        await utilidad.terminar()
        return utilidad
    }

    private func rutas(_ utilidad: UtilidadLimpieza, _ clase: ClaseLimpieza) -> Set<String> {
        Set(utilidad.de(clase).flatMap(\.piezas).map { rutaCorta($0.ruta, casa: casa.casa) })
    }

    @Test("Encenderla no mira nada")
    func encender() {
        casa.archivo("Library/Caches/com.ejemplo.Notas/a")
        let utilidad = nueva()
        utilidad.mirar(.fila)
        #expect(utilidad.fase == .sinMirar && utilidad.hallazgos.isEmpty && lugares.veces == 0)
    }

    @Test("Las cachés salen solo si se sabe de qué app son")
    func caches() async {
        casa.app("Notas Rápidas", "com.ejemplo.Notas", extensiones: ["com.ejemplo.Notas.Widget"])
        casa.app("Safari", "com.apple.Safari")
        casa.archivo("Library/Caches/com.ejemplo.Notas/a")
        casa.archivo("Library/Caches/com.ejemplo.Notas.ShipIt/a")
        casa.archivo("Library/Caches/com.ejemplo.NotasPro/a")
        casa.archivo("Library/Caches/com.apple.Safari/a")
        casa.archivo("Library/Caches/GeoServices/a")
        casa.archivo("Library/Application Support/Notas Rápidas/Code Cache/a")
        casa.archivo("Library/Application Support/Notas Rápidas/datos.db")
        casa.archivo("Library/Logs/Notas Rápidas/a.log")
        let utilidad = await buscada()
        #expect(rutas(utilidad, .caches) == ["~/Library/Caches/com.ejemplo.Notas", "~/Library/Caches/com.ejemplo.Notas.ShipIt", "~/Library/Application Support/Notas Rápidas/Code Cache"])
        #expect(rutas(utilidad, .registros) == ["~/Library/Logs/Notas Rápidas"])
        #expect(utilidad.de(.caches).count == 1 && utilidad.marcada(.caches) == true)
        #expect(utilidad.hallazgos.allSatisfy { $0.bytes >= 2_000_000 })
    }

    @Test("Del navegador se van las cachés de cada perfil, no las sesiones")
    func navegadores() async {
        casa.app("Google Chrome", "com.google.Chrome")
        casa.archivo("Library/Caches/Google/Chrome/a")
        let perfil = "Library/Application Support/Google/Chrome/Default/"
        for suyo in ["Code Cache/a", "Cookies", "Login Data", "Service Worker/CacheStorage/a"] { casa.archivo(perfil + suyo) }
        let utilidad = await buscada()
        #expect(rutas(utilidad, .navegadores) == ["~/Library/Caches/Google/Chrome", "~/" + perfil + "Code Cache"])
        #expect(utilidad.de(.caches).isEmpty, "no sale también como app")
    }

    @Test("Con la app abierta o el archivo en uso se enseña, pero no se puede marcar ni mover")
    func enUso() async {
        casa.app("Notas", "com.ejemplo.Notas")
        casa.app("Dibujo", "com.otra.Dibujo")
        casa.archivo("Library/Caches/com.ejemplo.Notas/a")
        let usado = casa.archivo("Library/Caches/com.otra.Dibujo/a")
        apps.marcha = ["com.ejemplo.Notas"]
        abiertos.poner([usado])
        let utilidad = await buscada()
        #expect(Set(utilidad.de(.caches).map(\.veto)) == [.appAbierta, .abierto] && utilidad.marcados.isEmpty)
        utilidad.marcar(.caches, true)
        utilidad.pedirLimpiar()
        await utilidad.terminar()
        #expect(utilidad.marcados.isEmpty && preguntas.hechas.isEmpty && casa.papelera.movidas.isEmpty)
    }

    @Test("Si la app se abre después de mirar, lo suyo se queda")
    func seAbreDespues() async {
        casa.app("Notas", "com.ejemplo.Notas")
        casa.archivo("Library/Caches/com.ejemplo.Notas/a")
        let utilidad = await buscada()
        apps.marcha = ["com.ejemplo.Notas"]
        utilidad.pedirLimpiar()
        await utilidad.terminar()
        #expect(casa.papelera.movidas.isEmpty && utilidad.resultado?.quedadas.map(\.veto) == [.appAbierta])
    }

    @Test("La caché de una herramienta en marcha no se toca, tampoco si arranca después de mirar")
    func herramientas() async throws {
        casa.archivo("Library/Caches/pnpm/a")
        casa.archivo(".cargo/registry/cache/a")
        casa.archivo("Projects/web/node_modules/a.js")
        casa.archivo("Projects/web/package.json", kb: 1)
        abiertos.poner([casa.casa + "/Projects/web"], programas: ["pnpm"])
        let utilidad = await buscada()
        #expect(utilidad.de(.desarrollo).first { $0.nombre == "pnpm" }?.veto == .abierto && utilidad.elegidos.map(\.nombre) == ["Cargo"])
        #expect(utilidad.de(.proyectos).first?.veto == .abierto, "hay algo abierto en el proyecto")
        abiertos.poner([], programas: ["cargo"])
        utilidad.pedirLimpiar()
        await utilidad.terminar()
        #expect(casa.papelera.movidas.isEmpty && utilidad.resultado?.quedadas.map(\.veto) == [.abierto])
    }

    @Test("Sin saber qué es de Brida no se busca ni se mueve")
    func sinProteger() async {
        casa.app("Notas", "com.ejemplo.Notas")
        casa.archivo("Library/Caches/com.ejemplo.Notas/a")
        let utilidad = await buscada()
        lugares.perder()
        utilidad.pedirLimpiar()
        await utilidad.terminar()
        #expect(utilidad.sinProteger && casa.papelera.movidas.isEmpty)
        let otra = await buscada()
        #expect(otra.sinProteger && otra.hallazgos.isEmpty && otra.fase == .sinMirar)
    }

    @Test("Con los ajustes ilegibles no viene nada marcado, y se dice")
    func ajustesIlegibles() async throws {
        casa.app("Notas", "com.ejemplo.Notas")
        casa.archivo("Library/Caches/com.ejemplo.Notas/a")
        try FileManager.default.createDirectory(at: carpeta.url, withIntermediateDirectories: true)
        try Data("{roto".utf8).write(to: carpeta.url.appendingPathComponent("ajustes.json"))
        let utilidad = await buscada()
        #expect(utilidad.ajustesPerdidos && utilidad.de(.caches).count == 1 && utilidad.marcados.isEmpty)
    }

    @Test("Pregunta con el total antes de mover, y solo mueve lo marcado")
    func limpiar() async throws {
        casa.app("Notas", "com.ejemplo.Notas")
        casa.app("Dibujo", "com.otra.Dibujo")
        casa.archivo("Library/Caches/com.ejemplo.Notas/a")
        casa.archivo("Library/Caches/com.otra.Dibujo/a")
        let utilidad = await buscada()
        utilidad.marcar(try #require(utilidad.de(.caches).first { $0.nombre == "Dibujo" }), false)
        preguntas.acepta = false
        utilidad.pedirLimpiar()
        await utilidad.terminar()
        #expect(preguntas.hechas.count == 1 && casa.papelera.movidas.isEmpty, "sin aceptar no se mueve nada")
        preguntas.acepta = true
        utilidad.pedirLimpiar()
        await utilidad.terminar()
        #expect(casa.papelera.movidas == [casa.casa + "/Library/Caches/com.ejemplo.Notas"] && casa.hay("Library/Caches/com.otra.Dibujo/a"))
        #expect(utilidad.de(.caches).map(\.nombre) == ["Dibujo"] && utilidad.ajustes.ultima?.bytes == utilidad.resultado?.bytes)
        #expect(nueva().ajustes.ultima != nil, "se recuerda")
    }

    @Test("Un resto es de una app que no está, lleva un mes quieto y no queda otra del mismo fabricante")
    func restos() async {
        casa.app("Notas", "com.ejemplo.Notas")
        casa.archivo("Library/Caches/com.borrada.Juego/a", dias: 60)
        casa.archivo("Library/Preferences/com.borrada.Juego.plist", kb: 4, dias: 60)
        casa.archivo("Library/Caches/com.reciente.Juego/a", dias: 3)
        casa.archivo("Library/Caches/com.ejemplo.Vieja/a", dias: 60)
        casa.archivo("Library/Caches/com.enotrositio.App/a", dias: 60)
        casa.archivo("Library/Caches/com.apple.cosa.rara/a", dias: 60)
        casa.archivo("Library/Application Support/Algo Sin Identificador/a", dias: 60)
        casa.archivo("Library/Containers/com.borrada.Aparte/a", dias: 60)
        var utilidad = await buscada()
        #expect(rutas(utilidad, .restos) == ["~/Library/Caches/com.borrada.Juego", "~/Library/Preferences/com.borrada.Juego.plist"])
        #expect(utilidad.de(.restos).count == 1 && utilidad.marcados.isEmpty, "se enseñan juntos y sin marcar")
        permisos.estados[.discoEntero] = .concedido
        utilidad = await buscada()
        #expect(rutas(utilidad, .restos).contains("~/Library/Containers/com.borrada.Aparte"))
    }

    @Test("Un arranque sale si su programa ya no está; si está en un disco desconectado, no")
    func arranques() async {
        let programa = casa.archivo("bin/vivo", kb: 1)
        let roto = casa.plist("Library/LaunchAgents/com.roto.plist", ["Label": "com.roto", "ProgramArguments": [casa.casa + "/bin/ya-no-esta"]])
        _ = casa.plist("Library/LaunchAgents/com.vivo.plist", ["Label": "com.vivo", "Program": programa])
        _ = casa.plist("Library/LaunchAgents/com.disco.plist", ["Label": "com.disco", "Program": "/Volumes/no-esta-puesto/x"])
        _ = casa.plist("Library/LaunchAgents/dev.brida.servicio.plist", ["Label": "dev.brida.servicio", "Program": "/no/esta"])
        let utilidad = await buscada()
        #expect(utilidad.de(.restos).flatMap(\.piezas).map(\.ruta) == [roto])
    }

    @Test("De los asistentes, las versiones que no se usan y las sesiones de hace tres meses")
    func asistentes() async throws {
        for version in ["1.0", "2.0"] { casa.archivo(".local/share/claude/versions/\(version)") }
        casa.archivo(".claude/projects/viejo/a.jsonl", dias: 120)
        casa.archivo(".claude/projects/vivo/a.jsonl", dias: 10)
        var utilidad = await buscada()
        #expect(rutas(utilidad, .asistentes) == ["~/.claude/projects/viejo"], "sin saber qué versión se usa no sobra ninguna")
        try FileManager.default.createDirectory(atPath: casa.casa + "/.local/bin", withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: casa.casa + "/.local/bin/claude", withDestinationPath: casa.casa + "/.local/share/claude/versions/2.0")
        utilidad = await buscada()
        #expect(rutas(utilidad, .asistentes) == ["~/.claude/projects/viejo", "~/.local/share/claude/versions/1.0"])
        #expect(utilidad.elegidos.map(\.detalle) == [.versionAnterior], "las sesiones las decide la persona")
    }

    @Test("Descargas no se mira hasta que se pide, y ahí solo salen instaladores")
    func instaladores() async throws {
        try Self.instalador(casa.casa + "/Downloads/Programa.dmg")
        casa.archivo("Downloads/fotos.zip", kb: 10)
        casa.archivo("Downloads/carta.pdf", kb: 10)
        let zip = casa.casa + "/Downloads/app.zip"
        try Self.zip(con: ["Cosa.app/Contents/Info.plist"]).write(to: URL(fileURLWithPath: zip))
        let utilidad = await buscada()
        #expect(utilidad.de(.instaladores).isEmpty && !utilidad.veDescargas)
        utilidad.mirarDescargas()
        await utilidad.terminar()
        #expect(rutas(utilidad, .instaladores) == ["~/Downloads/Programa.dmg", "~/Downloads/app.zip"] && utilidad.marcados.isEmpty)
    }

    /// Una imagen de disco cerrada lleva esa marca en sus últimos 512 bytes.
    static func instalador(_ ruta: String) throws {
        try FileManager.default.createDirectory(atPath: (ruta as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try (Data(repeating: 7, count: 9728) + Data("koly".utf8) + Data(count: 508)).write(to: URL(fileURLWithPath: ruta))
    }

    /// Un `.zip` sin comprimir con esas entradas, vacías.
    static func zip(con nombres: [String]) -> Data {
        func n(_ valor: Int, _ bytes: Int) -> Data { Data((0..<bytes).map { UInt8(valor >> (8 * $0) & 0xFF) }) }
        var locales = Data(), centrales = Data()
        for nombre in nombres {
            let texto = Data(nombre.utf8), comun = n(0, 2) + n(0, 2) + n(0, 4) + n(0, 4) + n(0, 4) + n(0, 4) + n(texto.count, 2) + n(0, 2)
            centrales += n(0x0201_4B50, 4) + n(20, 2) + n(20, 2) + comun + n(0, 2) + n(0, 2) + n(0, 2) + n(0, 4) + n(locales.count, 4) + texto
            locales += n(0x0403_4B50, 4) + n(20, 2) + comun + texto
        }
        return locales + centrales + n(0x0605_4B50, 4) + n(0, 2) + n(0, 2) + n(nombres.count, 2) + n(nombres.count, 2) + n(centrales.count, 4) + n(locales.count, 4) + n(0, 2)
    }

    @Test("Lo que se excluye no vuelve a salir, y apagarla lo olvida todo")
    func excluir() async throws {
        casa.app("Notas", "com.ejemplo.Notas")
        casa.archivo("Library/Caches/com.ejemplo.Notas/a")
        var utilidad = await buscada()
        utilidad.excluir(try #require(utilidad.de(.caches).first))
        utilidad = await buscada()
        #expect(utilidad.hallazgos.isEmpty && !utilidad.ajustes.excluidos.isEmpty)
        utilidad.parar()
        #expect(utilidad.fase == .sinMirar && utilidad.ajustes == AjustesLimpieza())
    }
}

@Suite("Limpieza: lo que un proyecto vuelve a generar", .estadoDePruebaPropio)
struct ProyectosTests {
    private let casa = CasaDePrueba()

    private func git(_ carpeta: String, _ argumentos: String...) throws {
        let proceso = Process()
        proceso.executableURL = URL(fileURLWithPath: try #require(BuscadorProyectos.gitInstalado))
        proceso.arguments = ["-C", carpeta, "-c", "user.name=p", "-c", "user.email=p@p", "-c", "commit.gpgsign=false", "-c", "core.hooksPath=/dev/null"] + argumentos
        proceso.standardOutput = FileHandle.nullDevice
        proceso.standardError = FileHandle.nullDevice
        try proceso.run()
        proceso.waitUntilExit()
        #expect(proceso.terminationStatus == 0)
    }

    @Test("Cuenta si está al lado quien lo genera y Git no guarda nada de dentro")
    func encontrar() throws {
        let raiz = casa.casa + "/Projects"
        for ruta in ["web/package.json", "web/node_modules/x/a.js", "web/node_modules/y/package.json", "suelto/node_modules/a.js", "hondo/a/b/Cargo.toml", "hondo/a/b/target/debug/x",
                     "hondo/a/b/target/CACHEDIR.TAG", "sin-git/package.json", "sin-git/dist/a.js", "contrato/Cargo.toml", "contrato/target/deploy/x-keypair.json", "contrato/target/CACHEDIR.TAG"] {
            casa.archivo("Projects/" + ruta, kb: 1)
        }
        #expect(BuscadorProyectos(raiz: raiz).buscar() == ["/hondo/a/b/target", "/web/node_modules"].map { raiz + $0 })

        for ruta in ["repo/package.json", "repo/dist/guardado.js", "repo/node_modules/a.js", "repo/build/a.js", "repo/out/a.js"] { casa.archivo("Projects/" + ruta, kb: 1) }
        try "node_modules\nbuild\n".write(toFile: raiz + "/repo/.gitignore", atomically: true, encoding: .utf8)
        try git(raiz + "/repo", "init", "-q")
        try git(raiz + "/repo", "add", "package.json", "dist")
        try git(raiz + "/repo", "commit", "-qm", "x")
        #expect(BuscadorProyectos(raiz: raiz + "/repo").buscar() == ["/repo/build", "/repo/node_modules"].map { raiz + $0 }, "dist está guardado y out no está ignorado")
        #expect(BuscadorProyectos(raiz: raiz + "/repo", git: nil).buscar().isEmpty, "sin Git no se puede saber")
    }
}
