//
//  ProveedorGitHubTests.swift — proveedor HTTPS de GitHub Releases
//
//  Servidor HTTP de la suite solo en 127.0.0.1; ninguna petición sale a internet.
//  La lista cerrada de hosts de GitHub se comprueba sin abrir conexión.
//

import CryptoKit
import Foundation
import Testing
@testable import GestorModelos

@Suite("Proveedor HTTPS de GitHub Releases", .serialized, .estadoDePruebaPropio)
nonisolated struct ProveedorGitHubTests {
    /// La suite completa satura la máquina y el servidor local puede tardar en responder:
    /// ninguna de estas pruebas mide el plazo, así que se les da uno holgado.
    private static let plazo: TimeInterval = 110
    private static let identificador = "dev.swon.brida"

    private static let paquete = Data("paquete de prueba".utf8)

    private static func appcast() throws -> (datos: Data, clave: String) {
        let clave = Curve25519.Signing.PrivateKey()
        let contenido = ManifiestoRelease(
            esquema: 1, canal: "estable", appID: identificador, version: "1.4.0", build: 140,
            macOSMinimo: "27.0", arquitectura: "arm64", publicado: "2026-12-01T00:00:00Z",
            caduca: "2027-06-01T00:00:00Z", backendCompatible: "0.1", mcpCompatible: "0.1",
            esquemaEstado: 1, kid: "k1",
            artefactos: [ArtefactoManifiestoRelease(
                nombre: "Brida-de-prueba.zip", tamano: paquete.count,
                sha256: SHA256.hash(data: paquete).map { String(format: "%02x", $0) }.joined(),
                tipo: "app")],
            firma: "")
        var firmado = contenido
        firmado.firma = try clave.signature(for: contenido.datosCanonicos()).base64EncodedString()
        return (try firmado.bytesPublicados(),
                clave.publicKey.rawRepresentation.base64EncodedString())
    }

    @Test("Lee el appcast, sigue la redirección propia y corta la externa")
    func lecturaYRedirecciones() async throws {
        let fixture = try Self.appcast()
        let servidor = try ServidorFixtureReleases()
        let base = try await servidor.iniciar()
        defer { servidor.detener() }
        servidor.registrar(ruta: "/appcast.json", respuesta: .json(fixture.datos))
        servidor.registrar(ruta: "/redir.json", respuesta: .redireccion("/appcast.json"))
        servidor.registrar(ruta: "/externo.json",
                           respuesta: .redireccion("https://externo.invalid/appcast.json"))
        let proveedor = ProveedorAppcastGitHub(
            urlAppcast: base.appendingPathComponent("appcast.json"), plazoLectura: Self.plazo)
        #expect(try await proveedor.leerManifiesto() == fixture.datos)
        await #expect(throws: ErrorActualizacionBrida.sinVerificacion) {
            _ = try await proveedor.ultimoRelease(ConfiguracionActualizacionBrida())
        }
        let redirigido = ProveedorAppcastGitHub(
            urlAppcast: base.appendingPathComponent("redir.json"), plazoLectura: Self.plazo)
        #expect(try await redirigido.leerManifiesto() == fixture.datos)
        let externo = ProveedorAppcastGitHub(
            urlAppcast: base.appendingPathComponent("externo.json"), plazoLectura: Self.plazo)
        await #expect(throws: ErrorActualizacionBrida.descargaFallida) {
            try await externo.leerManifiesto()
        }
        let ajeno = ProveedorAppcastGitHub(
            urlAppcast: URL(string: "http://example.com/appcast.json")!, plazoLectura: Self.plazo)
        await #expect(throws: ErrorActualizacionBrida.destinoNoAdmitido) {
            try await ajeno.leerManifiesto()
        }
        let segunda = try ServidorFixtureReleases()
        let baseSegunda = try await segunda.iniciar()
        defer { segunda.detener() }
        servidor.registrar(ruta: "/otra-escucha.json",
                           respuesta: .redireccion("\(baseSegunda)/appcast.json"))
        let entreEscuchas = ProveedorAppcastGitHub(
            urlAppcast: base.appendingPathComponent("otra-escucha.json"), plazoLectura: Self.plazo)
        await #expect(throws: ErrorActualizacionBrida.descargaFallida) {
            try await entreEscuchas.leerManifiesto()
        }
        #expect(segunda.peticiones.isEmpty)
    }

    @Test("Lista cerrada de hosts, puerto 443, topes y conformidad con ProveedorRelease")
    func hostsYTopes() async throws {
        let baseGitHub = URL(string: "https://github.com/proyecto/brida/releases/latest/download/appcast.json")!
        #expect(PoliticaURLActualizacion.destinoPermitido(
            URL(string: "https://release-assets.githubusercontent.com/a.zip")!, base: baseGitHub))
        #expect(PoliticaURLActualizacion.destinoPermitido(
            URL(string: "https://objects.githubusercontent.com/a.zip")!, base: baseGitHub))
        #expect(!PoliticaURLActualizacion.destinoPermitido(
            URL(string: "https://evil.invalid/a.zip")!, base: baseGitHub))
        #expect(!PoliticaURLActualizacion.destinoPermitido(
            URL(string: "http://github.com/a.zip")!, base: baseGitHub))
        #expect(!PoliticaURLActualizacion.destinoPermitido(
            URL(string: "https://objects.githubusercontent.com:8443/a.zip")!, base: baseGitHub))
        #expect(!PoliticaURLActualizacion.destinoPermitido(
            URL(string: "https://github.com:444/a.zip")!, base: baseGitHub))
        #expect(!PoliticaURLActualizacion.destinoPermitido(
            URL(string: "https://objects.githubusercontent.com:22/a.zip")!, base: baseGitHub))
        // El delegado, que es quien ve cada salto, aplica la misma regla a la CDN.
        let delegado = DelegadoMismoOrigen(base: baseGitHub)
        let salto = { (destino: String) -> URLRequest? in
            var admitida: URLRequest?
            delegado.urlSession(
                .shared, task: URLSession.shared.dataTask(with: baseGitHub),
                willPerformHTTPRedirection: HTTPURLResponse(),
                newRequest: URLRequest(url: URL(string: destino)!)) { admitida = $0 }
            return admitida
        }
        #expect(salto("https://objects.githubusercontent.com/a.zip") != nil)
        #expect(salto("https://objects.githubusercontent.com:8443/a.zip") == nil)
        #expect(salto("http://127.0.0.1/a.zip") == nil)
        let baseNoGitHub = URL(string: "https://descargas.brida.invalid/releases/latest/download/appcast.json")!
        #expect(!PoliticaURLActualizacion.destinoPermitido(
            URL(string: "https://descargas.brida.invalid:8443/appcast.json")!, base: baseNoGitHub))
        #expect(!PoliticaURLActualizacion.destinoPermitido(
            URL(string: "https://descargas.brida.invalid:22/appcast.json")!, base: baseNoGitHub))
        #expect(PoliticaURLActualizacion.destinoPermitido(
            URL(string: "https://descargas.brida.invalid/appcast.json")!, base: baseNoGitHub))
        #expect(PoliticaURLActualizacion.destinoPermitido(
            URL(string: "https://descargas.brida.invalid:443/appcast.json")!, base: baseNoGitHub))
        let configuracion = ProveedorAppcastGitHub.configuracion(plazo: 60)
        #expect(configuracion.urlCache == nil)
        #expect(configuracion.httpCookieStorage == nil)
        #expect(!configuracion.httpShouldSetCookies)
        #expect(!PoliticaURLActualizacion.admitida(
            URL(string: "https://usuario:clave@github.com/x")!))
        let fixture = try Self.appcast()
        let servidor = try ServidorFixtureReleases()
        let base = try await servidor.iniciar()
        defer { servidor.detener() }
        servidor.registrar(ruta: "/appcast.json", respuesta: .json(fixture.datos))
        servidor.registrar(ruta: "/grande.json",
                           respuesta: .binario(Data(count: ManifiestoRelease.tope + 1)))
        let proveedor: any ProveedorRelease = ProveedorAppcastGitHub(
            urlAppcast: base.appendingPathComponent("appcast.json"), plazoLectura: Self.plazo)
        #expect(try await proveedor.datos(base.appendingPathComponent("appcast.json")) == fixture.datos)
        let grande = ProveedorAppcastGitHub(urlAppcast: base.appendingPathComponent("grande.json"), plazoLectura: Self.plazo)
        await #expect(throws: ErrorManifiestoRelease.tamanoNoCoincide) {
            try await grande.leerManifiesto()
        }
    }

    /// Servidor con el appcast firmado y el manifiesto ya verificado.
    private static func entorno() async throws -> (
        servidor: ServidorFixtureReleases, proveedor: ProveedorAppcastGitHub,
        verificado: ManifiestoVerificado, carpeta: URL
    ) {
        let fixture = try appcast()
        let servidor = try ServidorFixtureReleases()
        let base = try await servidor.iniciar()
        servidor.registrar(ruta: "/appcast.json", respuesta: .json(fixture.datos))
        let proveedor = ProveedorAppcastGitHub(
            urlAppcast: base.appendingPathComponent("appcast.json"), plazoLectura: Self.plazo)
        let verificado = try VerificadorManifiestoRelease(
            claves: [ClaveConfianzaRelease(kid: "k1", publica: fixture.clave, retirada: nil)],
            canal: "estable", appID: identificador, macOS: VersionBridaComparable("27.0")!,
            ahora: { ISO8601DateFormatter().date(from: "2026-12-07T00:00:00Z")! })
            .verificar(try await proveedor.leerManifiesto(),
                       versionInstalada: VersionBridaComparable("1.3.0")!, buildInstalado: 130)
        // Carpeta propia del destino: todo lo que escriba la descarga se ve dentro.
        let carpeta = EntornoActualizacion.raizTemporal
            .appendingPathComponent("brida-github-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        return (servidor, proveedor, verificado, carpeta)
    }

    private static func contenido(_ carpeta: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: carpeta.path).sorted()
    }

    @Test("Una descarga HTTP con éxito, también redirigida, publica solo el archivo")
    func descargaConExitoPorHTTP() async throws {
        let (servidor, proveedor, verificado, carpeta) = try await Self.entorno()
        defer {
            servidor.detener()
            try? FileManager.default.removeItem(at: carpeta)
        }
        servidor.registrar(ruta: "/Brida-de-prueba.zip", respuesta: .binario(Self.paquete))
        let destino = carpeta.appendingPathComponent("Brida.zip")
        let antes = Self.temporalesDeDescarga()
        try await proveedor.descargarArtefacto("Brida-de-prueba.zip", a: destino, en: verificado)
        #expect(try Data(contentsOf: destino) == Self.paquete)
        #expect(try Self.contenido(carpeta) == ["Brida.zip"])
        // Segunda descarga sobre un destino existente y a través de una redirección propia.
        try Data("versión anterior".utf8).write(to: destino)
        servidor.registrar(ruta: "/Brida-de-prueba.zip", respuesta: .redireccion("/real.zip"))
        servidor.registrar(ruta: "/real.zip", respuesta: .binario(Self.paquete))
        try await proveedor.descargarArtefacto("Brida-de-prueba.zip", a: destino, en: verificado)
        #expect(try Data(contentsOf: destino) == Self.paquete)
        #expect(try Self.contenido(carpeta) == ["Brida.zip"])
        #expect(await Self.temporalesNuevosSeBorran(antes).isEmpty,
                "el éxito no deja copia en el temporal del sistema")
        // Un enlace simbólico en el destino no sirve para escribir en el archivo enlazado.
        let otro = carpeta.appendingPathComponent("otro.txt")
        try Data("intacto".utf8).write(to: otro)
        let enlace = carpeta.appendingPathComponent("enlace.zip")
        try FileManager.default.createSymbolicLink(at: enlace, withDestinationURL: otro)
        await #expect(throws: ErrorActualizacionBrida.descargaFallida) {
            try await proveedor.descargarArtefacto("Brida-de-prueba.zip", a: enlace, en: verificado)
        }
        #expect(try Data(contentsOf: otro) == Data("intacto".utf8))
        #expect(try Self.contenido(carpeta) == ["Brida.zip", "enlace.zip", "otro.txt"])
    }

    /// La interfaz pide la descarga desde el hilo principal. Comprobar la huella de un paquete de cientos
    /// de megas ahí congelaría la ventana: el archivo tiene que publicarse con ese hilo ocupado.
    @Test("La descarga comprueba y publica el archivo sin usar el hilo principal")
    @MainActor
    func descargaFueraDelHiloPrincipal() async throws {
        let (servidor, proveedor, verificado, carpeta) = try await Self.entorno()
        defer {
            servidor.detener()
            try? FileManager.default.removeItem(at: carpeta)
        }
        servidor.registrar(ruta: "/Brida-de-prueba.zip", respuesta: .binario(Self.paquete))
        let destino = carpeta.appendingPathComponent("Brida.zip")
        let tarea = Task.immediate {
            try await proveedor.descargarArtefacto("Brida-de-prueba.zip", a: destino, en: verificado)
        }
        #expect(retenerHiloPrincipal { FileManager.default.fileExists(atPath: destino.path) })
        try await tarea.value
    }

    @Test("La descarga no llega a pedir nada a otro origen al que la redirijan")
    func descargaSinRedireccionAjena() async throws {
        let (servidor, proveedor, verificado, carpeta) = try await Self.entorno()
        let ajeno = try ServidorFixtureReleases()
        let baseAjena = try await ajeno.iniciar()
        defer {
            servidor.detener()
            ajeno.detener()
            try? FileManager.default.removeItem(at: carpeta)
        }
        ajeno.registrar(ruta: "/Brida-de-prueba.zip", respuesta: .binario(Self.paquete))
        servidor.registrar(ruta: "/Brida-de-prueba.zip",
                           respuesta: .redireccion("\(baseAjena)/Brida-de-prueba.zip"))
        let destino = carpeta.appendingPathComponent("Brida.zip")
        await #expect(throws: ErrorActualizacionBrida.descargaFallida) {
            try await proveedor.descargarArtefacto("Brida-de-prueba.zip", a: destino, en: verificado)
        }
        await #expect(throws: ErrorActualizacionBrida.destinoNoAdmitido) {
            try await proveedor.descargar(
                baseAjena.appendingPathComponent("Brida-de-prueba.zip"), a: destino)
        }
        #expect(ajeno.peticiones.isEmpty)
        #expect(try Self.contenido(carpeta).isEmpty)
    }

    struct Rechazo: Sendable, CustomTestStringConvertible {
        let testDescription: String
        let respuesta: ServidorFixtureReleases.Respuesta
        let error: any Error & Sendable
    }

    private static func respuesta(
        _ cuerpo: Data, estado: Int = 200, declarado: Int? = nil,
        marco: ServidorFixtureReleases.Respuesta.Marco = .longitud
    ) -> ServidorFixtureReleases.Respuesta {
        ServidorFixtureReleases.Respuesta(
            estado: estado, tipo: "application/zip", cuerpo: cuerpo,
            longitudDeclarada: declarado, marco: marco)
    }

    /// El paquete mide 17 bytes. Cada caso lo detiene la barrera que nombra; sin ella el
    /// resultado sería otro.
    static var rechazos: [Rechazo] {
        let diez = Data(repeating: 0x41, count: 10)
        let tamano = ErrorManifiestoRelease.tamanoNoCoincide
        let transporte = ErrorActualizacionBrida.descargaFallida
        return [
            Rechazo(testDescription: "declara de más: se rechaza por la cabecera",
                    respuesta: respuesta(diez, declarado: 40), error: tamano),
            Rechazo(testDescription: "declara de menos: se rechaza por la cabecera",
                    respuesta: respuesta(Data(repeating: 0x41, count: 3), declarado: 5), error: tamano),
            Rechazo(testDescription: "sin longitud y de menos: se cuenta al terminar",
                    respuesta: respuesta(diez, marco: .trozos), error: tamano),
            Rechazo(testDescription: "envío interrumpido",
                    respuesta: respuesta(diez, declarado: 17), error: transporte),
            Rechazo(testDescription: "estado de error con un cuerpo del tamaño esperado",
                    respuesta: respuesta(Data("paquete de prueba".utf8), estado: 404), error: transporte),
            Rechazo(testDescription: "mismo tamaño y otra huella: no se publica",
                    respuesta: respuesta(Data("paquete de pruebo".utf8)),
                    error: ErrorManifiestoRelease.huellaNoCoincide),
        ]
    }

    @Test("Un artefacto rechazado no toca el destino ni deja temporales",
          arguments: rechazos)
    func artefactoRechazado(_ caso: Rechazo) async throws {
        let (servidor, proveedor, verificado, carpeta) = try await Self.entorno()
        defer {
            servidor.detener()
            try? FileManager.default.removeItem(at: carpeta)
        }
        servidor.registrar(ruta: "/Brida-de-prueba.zip", respuesta: caso.respuesta)
        let destino = carpeta.appendingPathComponent("Brida.zip")
        try Data("versión anterior".utf8).write(to: destino)
        let antes = Self.temporalesDeDescarga()
        do {
            try await proveedor.descargarArtefacto("Brida-de-prueba.zip", a: destino, en: verificado)
            Issue.record("se aceptó la descarga")
        } catch {
            #expect(String(reflecting: error) == String(reflecting: caso.error))
        }
        #expect(try Data(contentsOf: destino) == Data("versión anterior".utf8))
        #expect(try Self.contenido(carpeta) == ["Brida.zip"])
        #expect(await Self.temporalesNuevosSeBorran(antes).isEmpty)
    }

    @Test("Sin longitud declarada, se corta al pasar el tope sin esperar al final")
    func topeDuranteLaTransferencia() async throws {
        let (servidor, proveedor, verificado, carpeta) = try await Self.entorno()
        defer {
            servidor.detener()
            try? FileManager.default.removeItem(at: carpeta)
        }
        var interminable = Self.respuesta(Data(repeating: 0x41, count: 40), marco: .trozosSinFinal)
        interminable.retrasoCierre = 20
        servidor.registrar(ruta: "/Brida-de-prueba.zip", respuesta: interminable)
        let inicio = ContinuousClock.now
        let antes = Self.temporalesDeDescarga()
        await #expect(throws: ErrorManifiestoRelease.tamanoNoCoincide) {
            try await proveedor.descargarArtefacto(
                "Brida-de-prueba.zip", a: carpeta.appendingPathComponent("Brida.zip"), en: verificado)
        }
        #expect(ContinuousClock.now - inicio < .seconds(10))
        #expect(try Self.contenido(carpeta).isEmpty)
        #expect(await Self.temporalesNuevosSeBorran(antes).isEmpty)
    }

    @Test("Cancelar la tarea corta la descarga sin esperar al servidor y sin residuos")
    func cancelacion() async throws {
        let (servidor, proveedor, verificado, carpeta) = try await Self.entorno()
        defer {
            servidor.detener()
            try? FileManager.default.removeItem(at: carpeta)
        }
        var lenta = Self.respuesta(Data(repeating: 0x41, count: 10), declarado: 17)
        lenta.retrasoCierre = 20
        servidor.registrar(ruta: "/Brida-de-prueba.zip", respuesta: lenta)
        let destino = carpeta.appendingPathComponent("Brida.zip")
        let inicio = ContinuousClock.now
        let tarea = Task {
            try await proveedor.descargarArtefacto("Brida-de-prueba.zip", a: destino, en: verificado)
        }
        while !servidor.peticiones.contains("/Brida-de-prueba.zip") {
            try await Task.sleep(for: .milliseconds(20))
        }
        tarea.cancel()
        await #expect(throws: CancellationError.self) { try await tarea.value }
        #expect(ContinuousClock.now - inicio < .seconds(10))
        #expect(try Self.contenido(carpeta).isEmpty)
    }

    @Test("El manifiesto que anuncia más de 64 KB se rechaza sin leer el cuerpo")
    func longitudDeclaradaDelManifiesto() async throws {
        let servidor = try ServidorFixtureReleases()
        let base = try await servidor.iniciar()
        defer { servidor.detener() }
        // Declara más de lo admitido y corta el cuerpo: si se llegara a leer el flujo, el
        // fallo sería de transporte; al contrastar la cabecera se rechaza sin leer nada.
        servidor.registrar(ruta: "/declarado.json", respuesta: Self.respuesta(
            Data("{}".utf8), declarado: ManifiestoRelease.tope + 1))
        let declarado = ProveedorAppcastGitHub(
            urlAppcast: base.appendingPathComponent("declarado.json"), plazoLectura: Self.plazo)
        await #expect(throws: ErrorManifiestoRelease.tamanoNoCoincide) {
            try await declarado.leerManifiesto()
        }
    }

    /// Control: el contador ve de verdad el temporal que deja una descarga cruda. Si
    /// mirásemos la ruta equivocada, las pruebas anteriores pasarían sin comprobar nada.
    @Test("El contador de temporales ve los que deja una descarga cruda (control)")
    func controlDeTemporales() async throws {
        let servidor = try ServidorFixtureReleases()
        let base = try await servidor.iniciar()
        defer { servidor.detener() }
        servidor.registrar(ruta: "/control.zip", respuesta: .binario(Data("control".utf8)))
        let sesion = URLSession(configuration: .ephemeral)
        defer { sesion.finishTasksAndInvalidate() }
        let (temporal, _) = try await sesion.download(
            from: base.appendingPathComponent("control.zip"))
        defer { try? FileManager.default.removeItem(at: temporal) }
        #expect(Self.temporalesDeDescarga().contains(temporal.path),
                "el contador de temporales tiene que ver \(temporal.lastPathComponent)")
    }

    /// Archivos de `URLSession.download` en el temporal del sistema, que es el de
    /// usuario aunque `TMPDIR` apunte a otro sitio. La descarga del proveedor no debe
    /// crear ninguno; esta comprobación detecta que alguien vuelva a esa API.
    private static func temporalesDeDescarga() -> Set<String> {
        let raices = [FileManager.default.temporaryDirectory,
                      URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)]
        var encontrados = Set<String>()
        for raiz in raices {
            let rutas = (try? FileManager.default.contentsOfDirectory(atPath: raiz.path)) ?? []
            for ruta in rutas where ruta.hasPrefix("CFNetworkDownload_") && ruta.hasSuffix(".tmp") {
                encontrados.insert(raiz.appendingPathComponent(ruta).path)
            }
        }
        return encontrados
    }

    /// Otras suites descargan en paralelo y mueven su temporal enseguida: se espera a
    /// que no quede ninguno nuevo.
    private static func temporalesNuevosSeBorran(_ antes: Set<String>) async -> Set<String> {
        var nuevos = temporalesDeDescarga().subtracting(antes)
        _ = await esperarConPlazo(cada: .milliseconds(80)) {
            nuevos = temporalesDeDescarga().subtracting(antes)
            return nuevos.isEmpty
        }
        return nuevos
    }
}
