import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Ayudante de la barra: qué copia se registra, arranca, sale y se da de baja", .fueraDelGrupoCooperativo, .estadoDePruebaPropio)
struct PoliticaAyudanteBarraTests {
    private static let canonica = "dev.swon.brida"
    private static let canonicoAyudante = "dev.swon.brida.barra"
    private static let pruebas = "dev.swon.brida.pruebas.2"
    /// Ids de las copias que registraron su barra en el incidente.
    private static let copiasDelIncidente = [
        "dev.swon.brida.perf01",
        "dev.swon.brida.perf01.vivo",
        "dev.swon.brida.r416r2",
    ]

    /// Carpeta temporal propia de cada prueba.
    private struct Temporal {
        let raiz: URL

        init() throws {
            raiz = FileManager.default.temporaryDirectory
                .appendingPathComponent("politica-barra-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: raiz, withIntermediateDirectories: true)
        }

        func limpiar() {
            try? FileManager.default.removeItem(at: raiz)
        }
    }

    /// Crea `<carpeta>/<nombre>.app` con un Info.plist real. Con `ayudante`, añade el ayudante
    /// en `Contents/Library/LoginItems/BridaBarra.app` igual que empaquetar.sh.
    private static func crearApp(en carpeta: URL, nombre: String, id: String, ayudante: String? = nil) throws -> URL {
        let app = carpeta.appendingPathComponent("\(nombre).app", isDirectory: true)
        try escribirBundle(app, id: id)
        if let ayudante {
            try escribirBundle(ayudanteDe(app), id: ayudante)
        }
        return app
    }

    private static func ayudanteDe(_ app: URL) -> URL {
        app.appendingPathComponent("Contents/Library/LoginItems/BridaBarra.app", isDirectory: true)
    }

    private static func escribirBundle(_ bundle: URL, id: String) throws {
        let contenido = bundle.appendingPathComponent("Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: contenido, withIntermediateDirectories: true)
        let datos = try PropertyListSerialization.data(
            fromPropertyList: ["CFBundleIdentifier": id], format: .xml, options: 0)
        try datos.write(to: contenido.appendingPathComponent("Info.plist"))
    }

    @Test("La espera de cierre espera solo a la barra de este ayudante")
    func esperaCierreFiltraPorBundle() throws {
        let propia = URL(fileURLWithPath: "/tmp/Brida.app/Contents/Library/LoginItems/BridaBarra.app")
        let ajena = URL(fileURLWithPath: "/tmp/Brida Pruebas.app/Contents/Library/LoginItems/BridaBarra.app")
        #expect(ArranqueBarraBrida.pertenece(propia, alAyudante: propia))
        #expect(!ArranqueBarraBrida.pertenece(ajena, alAyudante: propia))
        #expect(!ArranqueBarraBrida.pertenece(nil, alAyudante: propia))
        let raiz = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let fuente = try String(contentsOf: raiz.appendingPathComponent("Sources/GestorModelos/ArranqueBarraBrida.swift"), encoding: .utf8)
        let espera = try #require(fuente.components(separatedBy: "static func esperarCierre()").dropFirst().first)
        let cuerpo = try #require(espera.components(separatedBy: "func barraViva").first)
        #expect(cuerpo.contains("barraViva(identificador: identificador).isEmpty"))
        #expect(!cuerpo.contains("NSRunningApplication"))
    }

    @Test("La app con el id canónico y su ayudante canónico se registran, arrancan y nunca salen solos")
    func canonicaSeRegistraYNuncaSale() throws {
        let temporal = try Temporal()
        defer { temporal.limpiar() }
        let app = try Self.crearApp(en: temporal.raiz, nombre: "Brida",
                                    id: Self.canonica, ayudante: Self.canonicoAyudante)
        #expect(PoliticaAyudanteBarra.esAppCanonica(identificadorApp: Self.canonica))
        #expect(PoliticaAyudanteBarra.esAyudanteCanonico(
            identificadorAyudante: Self.canonicoAyudante, rutaAyudante: Self.ayudanteDe(app)))
        #expect(PoliticaAyudanteBarra.debeArrancarAyudante(canonica: true, argumentos: [], entorno: [:]))
        #expect(!PoliticaAyudanteBarra.debeSalir(canonico: true, principalEnMarcha: false, bandera: false))
    }

    @Test("Las copias del incidente no se registran, no arrancan sin bandera y salen sin su principal")
    func copiasDelIncidente() throws {
        let temporal = try Temporal()
        defer { temporal.limpiar() }
        for id in Self.copiasDelIncidente {
            let app = try Self.crearApp(en: temporal.raiz, nombre: "Brida",
                                        id: id, ayudante: id + ".barra")
            #expect(!PoliticaAyudanteBarra.esAppCanonica(identificadorApp: id), "registro de \(id)")
            #expect(!PoliticaAyudanteBarra.esAyudanteCanonico(
                identificadorAyudante: id + ".barra", rutaAyudante: Self.ayudanteDe(app)))
            #expect(!PoliticaAyudanteBarra.debeArrancarAyudante(canonica: false, argumentos: [], entorno: [:]))
            #expect(PoliticaAyudanteBarra.debeSalir(canonico: false, principalEnMarcha: false, bandera: false),
                    "salida de \(id)")
            #expect(PoliticaAyudanteBarra.debeDarseDeBaja(identificadorAyudante: id + ".barra", canonica: false))
        }
    }

    @Test("Un ayudante con id canónico pero app contenedora de prueba no es canónico")
    func ayudanteCanonicoEnAppDePrueba() throws {
        let temporal = try Temporal()
        defer { temporal.limpiar() }
        let app = try Self.crearApp(en: temporal.raiz, nombre: "Brida Pruebas 2",
                                    id: Self.pruebas, ayudante: Self.canonicoAyudante)
        #expect(!PoliticaAyudanteBarra.esAyudanteCanonico(
            identificadorAyudante: Self.canonicoAyudante, rutaAyudante: Self.ayudanteDe(app)))
        #expect(PoliticaAyudanteBarra.debeSalir(canonico: false, principalEnMarcha: false, bandera: false))
        #expect(!PoliticaAyudanteBarra.debeDarseDeBaja(identificadorAyudante: Self.canonicoAyudante, canonica: false))
    }

    @Test("Una copia no canónica sigue viva mientras su app principal corre")
    func copiaSigueConPrincipal() {
        #expect(!PoliticaAyudanteBarra.debeSalir(canonico: false, principalEnMarcha: true, bandera: false))
    }

    @Test("El ayudante canónico nunca sale, aunque su app principal esté cerrada")
    func canonicoNuncaSale() {
        #expect(!PoliticaAyudanteBarra.debeSalir(canonico: true, principalEnMarcha: false, bandera: false))
        #expect(!PoliticaAyudanteBarra.debeSalir(canonico: true, principalEnMarcha: false, bandera: true))
    }

    @Test("Sin app principal conocida una copia no canónica sale")
    func sinPrincipalSale() {
        let suelto = URL(fileURLWithPath: "/usr/local/bin/BridaBarra")
        #expect(PoliticaAyudanteBarra.appContenedora(deAyudante: suelto) == nil)
        #expect(PoliticaAyudanteBarra.debeSalir(canonico: false, principalEnMarcha: false, bandera: false))
    }

    @Test("La app contenedora es el primer ancestro .app de la ruta del ayudante")
    func appContenedora() {
        let ayudante = URL(fileURLWithPath: "/tmp/b/Brida Pruebas 2.app/Contents/Library/LoginItems/BridaBarra.app")
        #expect(PoliticaAyudanteBarra.appContenedora(deAyudante: ayudante)?.path
            == "/tmp/b/Brida Pruebas 2.app")
    }

    @Test("La bandera explícita (capturas) mantiene viva una copia no canónica y nunca habilita el registro")
    func banderaMantieneCapturas() {
        #expect(!PoliticaAyudanteBarra.debeSalir(canonico: false, principalEnMarcha: false, bandera: true))
        #expect(PoliticaAyudanteBarra.debeArrancarAyudante(
            canonica: false, argumentos: ["--probar-barra"], entorno: [:]))
        #expect(PoliticaAyudanteBarra.debeArrancarAyudante(
            canonica: false, argumentos: [], entorno: ["BRIDA_PROBAR_BARRA": "1"]))
        #expect(!PoliticaAyudanteBarra.debeArrancarAyudante(
            canonica: false, argumentos: [], entorno: ["BRIDA_PROBAR_BARRA": "0"]))
        #expect(!PoliticaAyudanteBarra.debeArrancarAyudante(
            canonica: false, argumentos: ["--captura=claro"], entorno: [:]))
        #expect(PoliticaAyudanteBarra.banderaProbarBarra(argumentos: ["--probar-barra"], entorno: [:]))
        #expect(PoliticaAyudanteBarra.banderaProbarBarra(argumentos: [], entorno: ["BRIDA_PROBAR_BARRA": "1"]))
        #expect(!PoliticaAyudanteBarra.banderaProbarBarra(argumentos: ["--captura=claro"], entorno: [:]))
    }

    @Test("Una copia no canónica se da de baja al salir, salvo que use la etiqueta canónica")
    func bajaSoloNoCanonicas() {
        for id in Self.copiasDelIncidente + [Self.pruebas] {
            #expect(PoliticaAyudanteBarra.debeDarseDeBaja(identificadorAyudante: id + ".barra", canonica: false))
        }
        #expect(!PoliticaAyudanteBarra.debeDarseDeBaja(identificadorAyudante: Self.canonicoAyudante, canonica: false))
        #expect(!PoliticaAyudanteBarra.debeDarseDeBaja(identificadorAyudante: Self.canonicoAyudante, canonica: true))
        #expect(!PoliticaAyudanteBarra.debeDarseDeBaja(identificadorAyudante: nil, canonica: false))
    }

    @Test("Tras actualizar Brida se abre la barra nueva aunque siga viva la anterior")
    nonisolated func barraAnterior() async throws {
        let gestor = FileManager.default
        let raiz = gestor.temporaryDirectory.appendingPathComponent("barra-\(UUID().uuidString)", isDirectory: true)
        defer { try? gestor.removeItem(at: raiz) }
        try gestor.createDirectory(at: raiz, withIntermediateDirectories: true)
        // Un programa propio: macOS mata las copias de los del sistema, y un proceso muerto daría siempre la razón.
        let programa = raiz.appendingPathComponent("programa")
        let compilador = Process(), codigo = raiz.appendingPathComponent("programa.c")
        try Data("#include <unistd.h>\nint main(void) { sleep(1800); return 0; }\n".utf8).write(to: codigo)
        compilador.executableURL = URL(fileURLWithPath: "/usr/bin/cc")
        compilador.arguments = [codigo.path, "-o", programa.path]
        try compilador.run()
        compilador.waitUntilExit()
        try #require(compilador.terminationStatus == 0)

        let app = raiz.appendingPathComponent("Brida.app"), ejecutable = app.appendingPathComponent("barra")
        func instalar(en carpeta: URL) throws {
            try gestor.createDirectory(at: carpeta, withIntermediateDirectories: true)
            try gestor.copyItem(at: programa, to: carpeta.appendingPathComponent("barra"))
        }
        for cambio in ["apartar", "apartar y borrar", "borrar y copiar en el mismo sitio", "sustituir el ejecutable"] {
            try instalar(en: app)
            let viva = Process()
            viva.executableURL = ejecutable
            try viva.run()
            defer { viva.terminate() }
            func abre() throws -> Bool {
                try #require(viva.isRunning, "\(cambio): sin proceso vivo no se comprueba nada")
                return PoliticaAyudanteBarra.debeAbrirBarra(
                    vivas: [try #require(DatosProceso.ejecutable(viva.processIdentifier))], instalado: IdentidadArchivo(ejecutable))
            }
            let detectado = await esperarConPlazo(cada: .milliseconds(5), plazo: .seconds(10)) {
                DatosProceso.ejecutable(viva.processIdentifier) != nil
            }
            #expect(detectado, "\(cambio): el proceso lanzado debe aparecer en el sistema")
            #expect(try !abre(), "\(cambio): antes de tocar nada")
            let respaldo = raiz.appendingPathComponent("respaldo-\(UUID().uuidString)")
            switch cambio {
            case "apartar", "apartar y borrar":
                // La nueva estaba preparada desde antes: la fecha no las distinguiría.
                let nueva = raiz.appendingPathComponent("nueva.app")
                try instalar(en: nueva)
                try gestor.moveItem(at: app, to: respaldo)
                try gestor.moveItem(at: nueva, to: app)
                if cambio != "apartar" { try gestor.removeItem(at: respaldo) }
            case "borrar y copiar en el mismo sitio":
                try gestor.removeItem(at: app)
                try instalar(en: app)
            default:
                try gestor.removeItem(at: ejecutable)
                try gestor.copyItem(at: programa, to: ejecutable)
            }
            #expect(try abre(), "\(cambio): sigue la anterior")
            try gestor.removeItem(at: app)
        }
        #expect(PoliticaAyudanteBarra.debeAbrirBarra(vivas: [], instalado: IdentidadArchivo(programa)))
        #expect(!PoliticaAyudanteBarra.debeAbrirBarra(vivas: [], instalado: nil), "no hay barra que abrir")
    }
}
