import Foundation
import Testing
@testable import BarraBrida

@Suite("Espacio: qué se puede mover a la Papelera", .estadoDePruebaPropio)
struct EspacioTests {
    private let casa = CasaDePrueba()
    private var ambito: [String] { [casa.casa + "/Library/Caches", casa.casa + "/Library/Logs"] }
    private func veto(_ ruta: String) -> VetoEspacio? { casa.guardas.veto(ruta, ambito: ambito) }

    @Test("Solo dentro de lo declarado, y nunca lo de Apple, lo de Brida ni un enlace")
    func vetos() throws {
        #expect(veto((casa.archivo("Library/Caches/com.ejemplo.app/a") as NSString).deletingLastPathComponent) == nil)
        #expect(veto(casa.casa + "/Library/Caches") == .fuera, "la propia carpeta de cachés no se mueve")
        #expect(veto(casa.archivo("Documents/carta.txt")) == .fuera)
        #expect(veto(casa.archivo("Library/Caches/com.apple.Safari/a")) == .deApple)
        #expect(veto(casa.archivo("Library/Caches/dev.brida.app/a")) == .deBrida)
        #expect(veto(casa.archivo("Library/Caches/modelos/peso.gguf")) == .deBrida)
        #expect(veto(casa.casa + "/Library/Caches/no-esta") == .cambiado)
        let enlace = casa.casa + "/Library/Caches/enlace"
        try FileManager.default.createSymbolicLink(atPath: enlace, withDestinationPath: casa.casa + "/Documents")
        #expect(veto(enlace) == .esEnlace)
        #expect(veto(enlace + "/carta.txt") == .esEnlace, "ni lo que hay al otro lado de uno")
        #expect(veto(casa.casa + "/Library/Caches/../../Documents/carta.txt") == .esEnlace)
    }

    @Test("Cómo se llame la carpeta personal o el disco no cambia nada")
    func nombreDeArriba() {
        #expect(casa.casa.contains("/brida-"), "la carpeta de estas pruebas ya empieza como lo de Brida")
        #expect(veto(casa.archivo("Library/Caches/com.ejemplo.app/a")) == nil)
    }

    @Test("Una carpeta que contiene algo de Brida tampoco se mueve")
    func contieneLoDeBrida() {
        casa.archivo("Library/Caches/modelos/peso.gguf")
        let guardas = GuardasEspacio(lugares: LugaresMac(casa: URL(fileURLWithPath: casa.casa), apps: [], deBrida: [casa.casa + "/Library/Caches/todo/dentro/modelos"]))
        casa.archivo("Library/Caches/todo/dentro/modelos/a")
        #expect(guardas.veto(casa.casa + "/Library/Caches/todo", ambito: ambito) == .deBrida)
        #expect(guardas.veto(casa.casa + "/Library/Caches/modelos", ambito: ambito) == nil)
    }

    @Test("Se mueve justo lo que se enseñó: si cambió, está abierto o no se sabe, se queda")
    func mudanza() async throws {
        let abiertos = AbiertosFalsos()
        let mudanza = MudanzaPapelera(guardas: casa.guardas, abiertos: abiertos, papelera: casa.papelera)
        let piezas = try ["libre", "cambiada", "usada", "rechazada"].map { nombre in
            try #require(PiezaEspacio((casa.archivo("Library/Caches/\(nombre)/a") as NSString).deletingLastPathComponent, bytes: 10))
        }
        try FileManager.default.removeItem(atPath: piezas[1].ruta)
        casa.archivo("Library/Caches/cambiada/otra")
        abiertos.poner([piezas[2].ruta + "/a"])
        casa.papelera.rechazar(piezas[3].ruta)
        let hecho = await mudanza.mover(piezas, ambito: ambito)
        #expect(hecho.movidas == [piezas[0].ruta] && hecho.bytes == 10)
        #expect(hecho.quedadas.map(\.veto) == [.cambiado, .abierto, .noSePudo])
        #expect(casa.hay("Library/Caches/cambiada/otra") && casa.hay("Library/Caches/rechazada/a"), "lo que la Papelera no acepta no se borra")

        abiertos.poner(nil)
        let sinSaber = await mudanza.mover([piezas[3]], ambito: ambito)
        #expect(sinSaber.movidas.isEmpty && sinSaber.quedadas.map(\.veto) == [.sinSaber])
    }

    @Test("Mide lo que ocupa: un archivo con dos nombres cuenta una vez, un enlace no se sigue y lo ilegible se dice")
    func medida() throws {
        let uno = casa.archivo("Library/Caches/x/uno", kb: 1024)
        try FileManager.default.linkItem(atPath: uno, toPath: casa.casa + "/Library/Caches/x/dos")
        casa.archivo("Documents/enorme", kb: 8192)
        try FileManager.default.createSymbolicLink(atPath: casa.casa + "/Library/Caches/x/fuera", withDestinationPath: casa.casa + "/Documents")
        let medida = try #require(MedidorEspacio.medir(casa.casa + "/Library/Caches/x"))
        #expect(medida.completa && (1_048_576..<1_200_000).contains(medida.bytes))
        casa.archivo("Library/Caches/x/cerrada/a")
        let cerrada = casa.casa + "/Library/Caches/x/cerrada"
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: cerrada)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cerrada) }
        #expect(MedidorEspacio.medir(casa.casa + "/Library/Caches/x")?.completa == false)
        #expect(MedidorEspacio.medir(casa.casa + "/no-esta") == nil)
    }

    @Test("Una carpeta está en uso si hay abierto algo de dentro, no si otra empieza igual")
    func abiertas() {
        let rutas = LectorLsof.rutas(Data("p12\nfcwd\nn/a/caché\nn/a/b/c.db\nn/a/b-otra\nnlocalhost:80\nn/a/cami\\xc3\\xb3n/x\n".utf8))
        #expect(rutas.hay(en: "/a/b") && rutas.hay(en: "/a/b/c.db") && rutas.hay(en: "/a/camión"))
        #expect(RutasAbiertas(["/a/an\u{303}o/x"]).hay(en: "/a/a\u{F1}o") && RutasAbiertas(["/a/a\u{F1}o/x"]).hay(en: "/a/an\u{303}o"), "la ñ, escrita de las dos formas")
        #expect(!rutas.hay(en: "/a/b/c") && !rutas.hay(en: "/a/b/c.db/x") && !rutas.hay(en: "/z"))
    }

    @Test("lsof ve un archivo que este programa tiene abierto")
    func lsofDeVerdad() async throws {
        let ruta = casa.archivo("Library/Caches/abierto/ñu.db", kb: 1)
        let archivo = try #require(FileHandle(forReadingAtPath: ruta))
        let uso = try #require(await LectorLsof().leer()).rutas
        #expect(uso.hay(en: ruta) && uso.hay(en: casa.casa + "/Library/Caches/abierto") && !uso.hay(en: casa.casa + "/Library/Logs"))
        try archivo.close()
    }

    @Test("Una herramienta en marcha se reconoce también cuando es un guion")
    func programas() {
        let nombres = LectorLsof.programas("node /opt/homebrew/bin/pnpm.cjs install\npython3 -m pip install x\n/bin/bash /opt/homebrew/Library/Homebrew/brew.sh upgrade\nnpm: install\n")
        #expect(nombres.isSuperset(of: ["node", "pnpm", "pip", "brew", "npm"]))
        var pieza = PiezaEspacio(casa.archivo("Library/Caches/pnpm/a"))
        pieza?.programas = ["pnpm"]
        pieza?.carpeta = "/proyecto"
        #expect(pieza.map { UsoDelMac(programas: ["pnpm"]).usa($0) } == true && pieza.map { UsoDelMac(rutas: RutasAbiertas(["/proyecto"])).usa($0) } == true)
        #expect(pieza.map { UsoDelMac(rutas: RutasAbiertas(["/proyecto-otro"]), programas: ["npm"]).usa($0) } == false)
    }

    @Test("Si hay una lista de lo que es de Brida y no se entiende, no se sabe qué proteger")
    func sinProteger() throws {
        let rutas = RutasBarra(home: URL(fileURLWithPath: casa.casa), entorno: [:], appContenedora: nil)
        #expect(LugaresMac(rutas: rutas) != nil, "sin lista no hay nada que leer")
        let env = casa.archivo(".config/modelos-locales/rutas.env", kb: 0)
        try "export X=\(casa.casa)/Modelos\n".write(toFile: env, atomically: true, encoding: .utf8)
        #expect(LugaresMac(rutas: rutas)?.deBrida.contains(casa.casa + "/Modelos") == true)
        try Data([0xFF, 0xFE, 0x00, 0xD8]).write(to: URL(fileURLWithPath: env))
        #expect(LugaresMac(rutas: rutas) == nil)
        try FileManager.default.removeItem(atPath: env)
        let inventario = rutas.estado("almacenamientos.json").path
        casa.archivo(inventario, kb: 0)
        #expect(LugaresMac(rutas: rutas) == nil)
    }

    @Test("Lo de Brida sale de su configuración, también en otro disco")
    func deBrida() throws {
        let env = casa.archivo(".config/modelos-locales/rutas.env", kb: 0)
        try "# nota\nexport UNO=\"/x/con espacio\"   # comentario\nexport DOS=/y/z # otro\nexport TRES=\"\"\nCUATRO=/no\n".write(toFile: env, atomically: true, encoding: .utf8)
        #expect(LugaresMac.rutasDeModelos(try String(contentsOfFile: env, encoding: .utf8)) == ["/x/con espacio", "/y/z"])
        #expect(LugaresMac.deBrida(en: "/Volumes/Disco") == ["/Volumes/Disco/AI", "/Volumes/Disco/Brida"])
        #expect(LugaresMac.deBrida(en: "/").isEmpty && LugaresMac.deBrida(en: "/Volumes/Disco/Modelos") == ["/Volumes/Disco/Modelos"])
    }
}
