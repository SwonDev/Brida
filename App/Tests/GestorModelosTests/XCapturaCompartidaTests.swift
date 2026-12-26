//
//  XCapturaCompartidaTests.swift — del menú Compartir al almacén de X
//
//  Recorre el camino de un envío: la extensión lo deposita en el buzón y la app lo recoge. El
//  buzón es siempre una carpeta temporal; el contenedor real del App Group no se toca.
//

import AppKit
import Darwin
import Foundation
import Testing
@testable import GestorModelos
@testable import GestorModelosCore

@Suite("X · captura desde el menú Compartir", .serialized, .estadoDePruebaPropio)
@MainActor
struct XCapturaCompartidaTests {
    /// Buzón, almacén y drenaje sobre una carpeta temporal que se borra al terminar.
    private final class Escenario {
        let carpeta: URL
        let buzon: URL
        let almacen: AlmacenColeccionesX
        let drenaje: DrenajeBuzonX

        init(puntoEscritura: @escaping @Sendable () throws -> Void = {}) throws {
            carpeta = FileManager.default.temporaryDirectory.appendingPathComponent("compartir-\(UUID().uuidString)")
            let buzon = carpeta.appendingPathComponent("buzon", isDirectory: true)
            self.buzon = buzon
            try FileManager.default.createDirectory(at: buzon, withIntermediateDirectories: true)
            almacen = AlmacenColeccionesX(archivo: carpeta.appendingPathComponent("guardados.json"),
                                          puntoEscritura: puntoEscritura)
            drenaje = DrenajeBuzonX(almacen: almacen, buzon: { buzon })
        }

        deinit {
            do { try FileManager.default.removeItem(at: carpeta) } catch { Issue.record(error) }
        }

        @discardableResult
        func compartir(_ url: String, texto: String = "Texto elegido") throws -> URL {
            try BuzonCompartirX.depositar(ValidadorCompartidoX.validar(url: url, texto: texto).get(), en: buzon)
        }

        /// Un archivo con nombre de envío y el contenido que se quiera.
        @discardableResult
        func colar(_ datos: Data) throws -> URL {
            let archivo = buzon.appendingPathComponent("\(UUID().uuidString).json")
            try datos.write(to: archivo)
            return archivo
        }

        func contenido(_ subcarpeta: String) throws -> [String] {
            let ruta = buzon.appendingPathComponent(subcarpeta).path
            return FileManager.default.fileExists(atPath: ruta)
                ? try FileManager.default.contentsOfDirectory(atPath: ruta).sorted() : []
        }

        var pendientes: [URL] { get throws { try BuzonCompartirX.elementos(en: buzon) } }
    }

    @Test("Lo compartido llega al almacén una sola vez y el buzón queda vacío")
    func seGuardaSinDuplicados() async throws {
        let e = try Escenario()
        try e.compartir("https://x.com/ana/status/42?ref=share")
        try e.compartir("https://twitter.com/ana/status/42")

        await e.drenaje.drenar()

        let guardados = try await e.almacen.todos()
        #expect(guardados.map(\.raiz.urlCanonica) == ["https://x.com/ana/status/42"])
        #expect(guardados.first?.procedencia.origen == .hojaCompartir)
        #expect(guardados.first?.raiz.texto == "Texto elegido")
        #expect(e.drenaje.pasadasConGuardados == 1)
        #expect(e.drenaje.aviso == nil)
        #expect(try e.pendientes.isEmpty)
        #expect(try e.contenido("en-proceso").isEmpty)
    }

    @Test("Un enlace sin autor y otro con él son la misma publicación, llegue antes el que llegue", arguments: [
        ["https://x.com/i/web/status/42", "https://x.com/ana/status/42"],
        ["https://x.com/ana/status/42", "https://x.com/i/status/42"],
    ])
    func enlaceSinAutor(enlaces: [String]) async throws {
        let e = try Escenario()
        try e.compartir(enlaces[0], texto: "Texto elegido")
        await e.drenaje.drenar()
        try e.compartir(enlaces[1], texto: "")
        await e.drenaje.drenar()

        let guardados = try await e.almacen.todos()
        #expect(guardados.map(\.clave) == ["https://x.com/ana/status/42"])
        #expect(guardados.first?.raiz.usuario == "ana")
        #expect(guardados.first?.raiz.texto == "Texto elegido")
        #expect(ExportadorBrida.filtrarColeccionesXValidas(guardados).descartados == 0)
    }

    @Test("Restaurar una copia tampoco duplica la publicación guardada sin autor")
    func restauracionSinAutor() throws {
        func elemento(_ url: String) throws -> ElementoX {
            let captura = try #require(CapturaX(compartida: ValidadorCompartidoX.validar(url: url, texto: "").get()))
            return ElementoX(id: UUID(), clave: captura.raiz.urlCanonica, coleccion: "Guardados", raiz: captura.raiz,
                             respuestas: [], procedencia: ProcedenciaX(origen: .hojaCompartir, capturadaEn: .now,
                                                                       paginaOrigen: captura.paginaOrigen,
                                                                       versionSelectores: captura.versionSelectores))
        }
        let local = try elemento("https://x.com/i/status/42")
        let fusion = ExportadorBrida.fusionarColeccionesX(
            locales: [local], importadas: [try elemento("https://x.com/ana/status/42")])
        #expect(fusion.map(\.id) == [local.id])
        #expect(fusion.map(\.clave) == ["https://x.com/ana/status/42"])
    }

    @Test("Lo que X no atribuye a nadie no se muestra como @i")
    func autorVisible() {
        #expect(ModeloX.autor("ana") == "@ana")
        #expect(ModeloX.autor("i") == TextosZona02d.t("x.usuario-desconocido"))
        #expect(!ModeloX.autor("i").contains("@"))
    }

    @Test("Un texto más largo que el tope, escrito directamente en el buzón, se guarda acotado")
    func textoSinAcotar() async throws {
        let e = try Escenario()
        let largo = String(repeating: "a", count: ValidadorCompartidoX.maximoTexto + 500)
        try e.colar(Data(#"{"version":1,"url":"https://x.com/ana/status/42","texto":"\#(largo)"}"#.utf8))
        await e.drenaje.drenar()
        #expect(try await e.almacen.todos().map(\.raiz.texto.unicodeScalars.count) == [ValidadorCompartidoX.maximoTexto])
    }

    @Test("Si el buzón no se puede leer, se avisa; al recuperarlo se guarda todo y el aviso se retira",
          arguments: ["", "en-proceso"])
    func buzonIlegible(subcarpeta: String) async throws {
        let e = try Escenario()
        let reclamado = try e.compartir("https://x.com/ana/status/41")
        #expect(try BuzonCompartirX.reclamar(reclamado, en: e.buzon) != nil)
        try e.compartir("https://x.com/ana/status/42")
        let ruta = e.buzon.appendingPathComponent(subcarpeta).path
        #expect(chmod(ruta, 0) == 0)
        defer { chmod(ruta, 0o700) }

        await e.drenaje.drenar()
        #expect(e.drenaje.aviso?.contains(TextosBrida.texto("x.buzon.ilegible", respaldo: "")) == true)
        #expect(e.drenaje.tituloAviso == TextosBrida.texto("x.buzon.titulo-ilegible", respaldo: ""))

        #expect(chmod(ruta, 0o700) == 0)
        await e.drenaje.drenar()
        #expect(e.drenaje.aviso == nil)
        #expect(Set(try await e.almacen.todos().map(\.raiz.identificador)) == ["41", "42"])
    }

    @Test("Un envío reclamado que no se puede devolver al buzón no frena a los demás")
    func recuperacionParcial() async throws {
        let e = try Escenario()
        for id in ["41", "42"] {
            #expect(try BuzonCompartirX.reclamar(e.compartir("https://x.com/ana/status/\(id)"), en: e.buzon) != nil)
        }
        let atascado = e.buzon.appendingPathComponent("en-proceso").appendingPathComponent(try e.contenido("en-proceso")[0])
        #expect(chflags(atascado.path, UInt32(UF_IMMUTABLE)) == 0)
        defer { chflags(atascado.path, 0) }
        try e.compartir("https://x.com/ana/status/43")

        await e.drenaje.drenar()

        #expect(try await e.almacen.todos().count == 2)
        #expect(try e.contenido("en-proceso") == [atascado.lastPathComponent])
        #expect(e.drenaje.aviso == Self.avisoPendientes(1))
        #expect(e.drenaje.tituloAviso == TextosBrida.texto("x.buzon.titulo", respaldo: ""), "La carpeta sí se ha leído")
    }

    @Test("Si el buzón se lee pero no deja mover nada, lo pendiente se cuenta y se guarda después",
          arguments: ["", "en-proceso"])
    func buzonSinEscritura(subcarpeta: String) async throws {
        let e = try Escenario()
        try FileManager.default.createDirectory(at: e.buzon.appendingPathComponent("en-proceso"), withIntermediateDirectories: true)
        try e.compartir("https://x.com/ana/status/42")
        let ruta = e.buzon.appendingPathComponent(subcarpeta).path
        #expect(chmod(ruta, 0o500) == 0)
        defer { chmod(ruta, 0o700) }

        await e.drenaje.drenar()
        #expect(try await e.almacen.todos().isEmpty)
        #expect(e.drenaje.aviso == Self.avisoPendientes(1))

        #expect(chmod(ruta, 0o700) == 0)
        await e.drenaje.drenar()
        #expect(e.drenaje.aviso == nil)
        #expect(try await e.almacen.todos().count == 1)
    }

    private static func avisoPendientes(_ cuantos: Int) -> String {
        TextosBrida.texto("x.buzon.pendientes", respaldo: "", causa: FormatoNumeros.entero(cuantos))
    }

    @Test("Una publicación que ya vive como respuesta no se duplica")
    func respuestaYaGuardada() async throws {
        let e = try Escenario()
        let publicacion = { (id: String) in
            PublicacionX(usuario: "ana", identificador: id, urlCanonica: "https://x.com/ana/status/\(id)",
                         texto: "", fecha: nil, medios: [], enlaces: [])
        }
        _ = try await e.almacen.guardar(CapturaX(raiz: publicacion("1"), respuestas: [publicacion("42")],
                                                 paginaOrigen: "https://x.com/ana/status/1", versionSelectores: "prueba"))
        try e.compartir("https://x.com/ana/status/42")

        await e.drenaje.drenar()

        let guardados = try await e.almacen.todos()
        #expect(guardados.map(\.raiz.identificador) == ["1"])
        #expect(guardados.first?.respuestas.map(\.identificador) == ["42"])
    }

    @Test("Del archivo del buzón solo salen un enlace a X y un texto: lo demás se rechaza", arguments: [
        "esto no es un envío",
        #"{"version":1,"url":"https://evil.example/ana/status/42","texto":"x"}"#,
        #"{"version":1,"url":"file:///etc/passwd","texto":"x"}"#,
        #"{"version":2,"url":"https://x.com/ana/status/42","texto":"x"}"#,
        #"{"raiz":{"usuario":"ana","identificador":"42","urlCanonica":"javascript:1","texto":"","medios":["file:///x"],"enlaces":[]},"respuestas":[],"paginaOrigen":"x","versionSelectores":"x"}"#,
    ])
    func contenidoNoFiable(contenido: String) async throws {
        let e = try Escenario()
        let intruso = try e.colar(Data(contenido.utf8))
        try e.compartir("https://x.com/ana/status/42")

        await e.drenaje.drenar()

        #expect(try await e.almacen.todos().count == 1)
        #expect(try e.contenido("apartados") == [intruso.lastPathComponent])
        #expect(try e.pendientes.isEmpty)
        #expect(e.drenaje.aviso?.contains("1") == true)
        e.drenaje.descartarAviso()
        #expect(e.drenaje.aviso == nil)
    }

    @Test("Un archivo enorme, un enlace simbólico, una tubería o una carpeta no se leen")
    func tiposYTamanosNoFiables() async throws {
        let e = try Escenario()
        let valido = Data(#"{"version":1,"url":"https://x.com/ana/status/7","texto":"x"}"#.utf8)
        try e.colar(valido + Data(repeating: 0x20, count: BuzonCompartirX.maximoBytesElemento))
        let fuera = e.carpeta.appendingPathComponent("fuera.json")
        try valido.write(to: fuera)
        try FileManager.default.createSymbolicLink(
            at: e.buzon.appendingPathComponent("\(UUID().uuidString).json"), withDestinationURL: fuera)
        #expect(mkfifo(e.buzon.appendingPathComponent("\(UUID().uuidString).json").path, 0o600) == 0)
        try FileManager.default.createDirectory(
            at: e.buzon.appendingPathComponent("\(UUID().uuidString).json"), withIntermediateDirectories: false)

        await e.drenaje.drenar()

        #expect(try await e.almacen.todos().isEmpty)
        #expect(try e.contenido("apartados").count == 4)
        #expect(FileManager.default.fileExists(atPath: fuera.path))
    }

    @Test("Un archivo que no tiene nombre de envío no se toca")
    func nombreAjeno() async throws {
        let e = try Escenario()
        for nombre in ["notas.json", ".guardado.json", "\(UUID().uuidString).txt"] {
            try Data("{}".utf8).write(to: e.buzon.appendingPathComponent(nombre))
        }
        await e.drenaje.drenar()
        #expect(try e.contenido("").count == 3)
        #expect(e.drenaje.aviso == nil)
    }

    @Test("Cada pasada recoge un número acotado y la siguiente sigue con el resto")
    func pasadaAcotada() async throws {
        let e = try Escenario()
        for id in 1...(BuzonCompartirX.maximoPorPasada + 3) { try e.compartir("https://x.com/ana/status/\(id)") }
        await e.drenaje.drenar()
        #expect(try e.pendientes.count == 3)
        await e.drenaje.drenar()
        #expect(try e.pendientes.isEmpty)
        #expect(try await e.almacen.todos().count == BuzonCompartirX.maximoPorPasada + 3)
    }

    @Test("Lo que quedó reclamado al cerrarse Brida se guarda en la siguiente pasada, sin duplicar")
    func pasadaInterrumpida() async throws {
        let e = try Escenario()
        let archivo = try e.compartir("https://x.com/ana/status/42")
        #expect(try BuzonCompartirX.reclamar(archivo, en: e.buzon) != nil)
        #expect(try BuzonCompartirX.reclamar(archivo, en: e.buzon) == nil)
        #expect(try e.pendientes.isEmpty)
        // El corte pudo llegar después de guardar y antes de borrar.
        _ = try await e.almacen.guardar(try #require(CapturaX(compartida:
            ValidadorCompartidoX.validar(url: "https://x.com/ana/status/42", texto: "Texto elegido").get())))

        await e.drenaje.drenar()

        #expect(try await e.almacen.todos().count == 1)
        #expect(try e.contenido("en-proceso").isEmpty)
    }

    @Test("Si el almacén falla, el envío se conserva, se avisa y el aviso se retira al guardarlo")
    func almacenConFallo() async throws {
        struct SinEspacio: Error {}
        let fallar = Interruptor()
        let e = try Escenario(puntoEscritura: { if fallar.activo { throw SinEspacio() } })
        try e.compartir("https://x.com/ana/status/42")

        fallar.activo = true
        await e.drenaje.drenar()
        #expect(e.drenaje.aviso != nil)
        #expect(e.drenaje.pasadasConGuardados == 0)
        #expect(try e.contenido("en-proceso").count == 1)

        fallar.activo = false
        await e.drenaje.drenar()
        #expect(e.drenaje.aviso == nil)
        #expect(try await e.almacen.todos().count == 1)
    }

    @Test("Guardar lo compartido no pisa lo que otra instancia acaba de escribir")
    func escrituraConcurrente() async throws {
        let e = try Escenario()
        #expect(try await e.almacen.todos().isEmpty)
        let otra = AlmacenColeccionesX(archivo: e.almacen.archivo)
        _ = try await otra.guardar(try #require(CapturaX(compartida:
            ValidadorCompartidoX.validar(url: "https://x.com/ana/status/10", texto: nil).get())))
        try e.compartir("https://x.com/ana/status/12")

        await e.drenaje.drenar()

        #expect(Set(try await e.almacen.todos().map(\.raiz.identificador)) == ["10", "12"])
    }

    @Test("El arranque y la activación recogen el buzón, y a la vez hacen una sola pasada")
    func cicloDeVida() async throws {
        let e = try Escenario()
        let centro = NotificationCenter()
        try e.compartir("https://x.com/ana/status/1")
        e.drenaje.engancharAlCicloDeVida(centro: centro)
        centro.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        try await esperar { e.drenaje.pasadasConGuardados == 1 }

        try e.compartir("https://x.com/ana/status/2")
        async let primera: Void = e.drenaje.drenar()
        async let segunda: Void = e.drenaje.drenar()
        _ = await (primera, segunda)
        #expect(e.drenaje.pasadasConGuardados == 2)

        try e.compartir("https://x.com/ana/status/3")
        centro.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        try await esperar { e.drenaje.pasadasConGuardados == 3 }
        #expect(try await e.almacen.todos().count == 3)
    }

    @Test("Una app aislada no mira el contenedor real, ni una normal uno que no existe")
    func contenedorReal() throws {
        let e = try Escenario()
        var consultado = false
        #expect(DrenajeBuzonX.buzon(aislada: true, contenedor: { consultado = true; return e.carpeta }) == nil)
        #expect(!consultado)
        #expect(DrenajeBuzonX.buzonPorOmision() == nil)
        #expect(DrenajeBuzonX.buzon(aislada: false, contenedor: { e.carpeta.appendingPathComponent("no") }) == nil)
        #expect(DrenajeBuzonX.buzon(aislada: false, contenedor: { e.carpeta })
            == e.carpeta.appendingPathComponent("X/buzon-compartir", isDirectory: true))
        // Un contenedor que macOS no deja mirar existe: hay que intentar leerlo para poder avisar.
        let cerrada = e.carpeta.appendingPathComponent("cerrada")
        try FileManager.default.createDirectory(at: cerrada, withIntermediateDirectories: false)
        #expect(chmod(cerrada.path, 0) == 0)
        defer { chmod(cerrada.path, 0o700) }
        #expect(DrenajeBuzonX.buzon(aislada: false, contenedor: { cerrada.appendingPathComponent("grupo") }) != nil)
    }

    @Test("La app recoge el buzón al arrancar y la hoja de una copia de pruebas no deposita nada")
    func conexiones() throws {
        let fuentes = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources")
        let delegado = try String(contentsOf: fuentes.appendingPathComponent("GestorModelos/AppDelegate.swift"), encoding: .utf8)
        #expect(delegado.contains("            DrenajeBuzonX.compartido.engancharAlCicloDeVida()\n"))
        let hoja = try String(contentsOf: fuentes.appendingPathComponent("BridaCompartir/ShareViewController.swift"), encoding: .utf8)
        #expect(hoja.contains("        guard !BuzonCompartirX.esDePruebas(Bundle.main.bundleIdentifier) else {\n"))
        for prueba in ["dev.swon.brida.pruebas.BridaCompartir", "dev.swon.brida.pruebas.3.BridaCompartir",
                       "dev.swon.brida.capturas-x.BridaCompartir"] {
            #expect(BuzonCompartirX.esDePruebas(prueba))
        }
        #expect(!BuzonCompartirX.esDePruebas("dev.swon.brida.BridaCompartir"))
        #expect(!BuzonCompartirX.esDePruebas(nil))
    }

    @Test("Una ranura, un render o un proceso de pruebas cuentan como aislados")
    func contextosAislados() {
        let normal = "dev.swon.brida"
        #expect(!AlmacenBrida.esAislada(argumentos: [], entorno: [:], identificadorBundle: normal, enProcesoDePruebas: false))
        #expect(AlmacenBrida.esAislada(argumentos: ["--render-sin-pantalla=x"], entorno: [:],
                                       identificadorBundle: normal, enProcesoDePruebas: false))
        #expect(AlmacenBrida.esAislada(argumentos: ["--almacen=/tmp/b/ranuras/uno"], entorno: ["BRIDA_BUILDS": "/tmp/b"],
                                       identificadorBundle: normal, enProcesoDePruebas: false))
        #expect(AlmacenBrida.esAislada(argumentos: [], entorno: ["XCTestConfigurationFilePath": "/x"],
                                       identificadorBundle: normal, enProcesoDePruebas: false))
    }

    @Test("La hoja lee el texto aunque la otra app solo lo ofrezca como public.text, y lo acota")
    func lecturaDelTexto() async {
        for tipo in ["public.text", "public.plain-text"] {
            let proveedor = NSItemProvider()
            proveedor.registerDataRepresentation(forTypeIdentifier: tipo, visibility: .all) { completar in
                completar(Data(repeating: 0x61, count: 200_000), nil)
                return nil
            }
            #expect(await LecturaCompartidaX.texto(proveedor)?.utf8.count == ValidadorCompartidoX.maximoTexto * 4)
        }
    }

    private func esperar(_ condicion: () -> Bool) async throws {
        _ = await esperarConPlazo(cada: .milliseconds(10)) { condicion() }
        #expect(condicion())
    }

    private nonisolated final class Interruptor: @unchecked Sendable {
        private let candado = NSLock()
        private var valor = false
        var activo: Bool {
            get { candado.withLock { valor } }
            set { candado.withLock { valor = newValue } }
        }
    }
}
