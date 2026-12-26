//
//  ActualizacionBridaTests.swift — actualización de la app sin feed notarizado
//
//  Todas las pruebas trabajan contra un servidor local de fixture en 127.0.0.1 y
//  contra bundles de prueba firmados ad hoc en un temporal propio: nunca salen a
//  la red, nunca tocan la app instalada ni el almacén real de la persona.
//

import CryptoKit
import Foundation
import Network
import Testing
@testable import GestorModelos

// MARK: - Servidor local de fixture

/// Servidor HTTP mínimo en 127.0.0.1 con puerto elegido por el sistema. Sirve la
/// publicación de prueba y sus archivos adjuntos; cualquier otra ruta da 404.
nonisolated final class ServidorFixtureReleases: @unchecked Sendable {
    struct Respuesta: Sendable {
        let estado: Int
        let tipo: String
        let cuerpo: Data
        var ubicacion: String? = nil
        /// Longitud que se declara en la cabecera; por omisión, la del cuerpo.
        var longitudDeclarada: Int? = nil
        var marco = Marco.longitud
        /// Segundos que la conexión sigue abierta después de enviar.
        var retrasoCierre = 0.0
        /// Marca del archivo (`ETag`). Con ella el servidor sabe seguir una descarga a medias.
        var marca: String? = nil
        /// Bytes tras los que se corta la conexión, aunque anuncie el archivo entero.
        var cortarTras: Int? = nil

        /// Cómo se delimita el cuerpo: por `Content-Length`, en trozos o en trozos a
        /// los que les falta el final (respuesta sin longitud que se interrumpe).
        enum Marco: Sendable { case longitud, trozos, trozosSinFinal }

        static func texto(_ contenido: String) -> Respuesta {
            Respuesta(estado: 200, tipo: "text/plain; charset=utf-8", cuerpo: Data(contenido.utf8))
        }

        static func json(_ contenido: Data) -> Respuesta {
            Respuesta(estado: 200, tipo: "application/json", cuerpo: contenido)
        }

        static func binario(_ contenido: Data) -> Respuesta {
            Respuesta(estado: 200, tipo: "application/zip", cuerpo: contenido)
        }

        static func redireccion(_ ubicacion: String) -> Respuesta {
            Respuesta(estado: 302, tipo: "text/plain; charset=utf-8",
                      cuerpo: Data(), ubicacion: ubicacion)
        }

        static let noEncontrado = Respuesta(estado: 404, tipo: "text/plain; charset=utf-8",
                                            cuerpo: Data("no encontrado".utf8))
    }

    private let listener: NWListener
    private let cola = DispatchQueue(label: "brida.pruebas.actualizacion.servidor")
    private let candado = NSLock()
    private var respuestas: [String: Respuesta] = [:]
    private var registro: [String] = []
    private var tramosPedidos: [String] = []
    private var arranco = false

    init() throws {
        let parametros = NWParameters.tcp
        parametros.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        listener = try NWListener(using: parametros)
    }

    /// Arranca el servidor y devuelve su base con el puerto real.
    func iniciar() async throws -> URL {
        let puerto = try await withCheckedThrowingContinuation { (continuacion: CheckedContinuation<UInt16, Error>) in
            listener.stateUpdateHandler = { [weak self] estado in
                guard let self else { return }
                switch estado {
                case .ready:
                    guard let puerto = self.listener.port?.rawValue else { return }
                    self.candado.lock()
                    let primero = !self.arranco
                    self.arranco = true
                    self.candado.unlock()
                    if primero { continuacion.resume(returning: puerto) }
                case .failed(let error):
                    self.candado.lock()
                    let primero = !self.arranco
                    self.arranco = true
                    self.candado.unlock()
                    if primero { continuacion.resume(throwing: error) }
                default:
                    break
                }
            }
            listener.newConnectionHandler = { [weak self] conexion in
                self?.atender(conexion)
            }
            listener.start(queue: cola)
        }
        return URL(string: "http://127.0.0.1:\(puerto)")!
    }

    func detener() {
        listener.cancel()
    }

    func registrar(ruta: String, respuesta: Respuesta) {
        candado.lock()
        respuestas[ruta] = respuesta
        candado.unlock()
    }

    func quitar(ruta: String) {
        candado.lock()
        respuestas.removeValue(forKey: ruta)
        candado.unlock()
    }

    /// Rutas pedidas hasta ahora, en orden.
    var peticiones: [String] {
        candado.lock()
        defer { candado.unlock() }
        return registro
    }

    /// Valor de `Range` de cada petición que lo llevaba.
    var tramos: [String] { candado.withLock { tramosPedidos } }

    private func responder(ruta: String) -> Respuesta {
        candado.lock()
        registro.append(ruta)
        let respuesta = respuestas[ruta] ?? .noEncontrado
        candado.unlock()
        return respuesta
    }

    private func atender(_ conexion: NWConnection) {
        conexion.start(queue: cola)
        acumular(conexion, datos: Data(), intentos: 0)
    }

    private func acumular(_ conexion: NWConnection, datos: Data, intentos: Int) {
        conexion.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] mas, _, _, error in
            guard let self else { conexion.cancel(); return }
            let acumulado = datos + (mas ?? Data())
            let completo = String(data: acumulado, encoding: .utf8)?.contains("\r\n\r\n") ?? false
            if error == nil, !completo, !acumulado.isEmpty, intentos < 8 {
                self.acumular(conexion, datos: acumulado, intentos: intentos + 1)
                return
            }
            if acumulado.isEmpty {
                conexion.cancel()
            } else {
                self.enviar(conexion, peticion: acumulado)
            }
        }
    }

    private func enviar(_ conexion: NWConnection, peticion: Data) {
        let texto = String(data: peticion, encoding: .utf8) ?? ""
        let primera = texto.split(separator: "\r\n", maxSplits: 1).first.map(String.init) ?? ""
        let campos = primera.split(separator: " ")
        let ruta = campos.count > 1 ? String(campos[1]) : "/"
        var respuesta = responder(ruta: ruta)
        let retraso = respuesta.retrasoCierre
        var tramo = ""
        if let marca = respuesta.marca {
            tramo = "ETag: \(marca)\r\n"
            if let pedido = Self.valor("Range", en: texto) {
                candado.withLock { tramosPedidos.append(pedido) }
                if Self.valor("If-Range", en: texto) == marca, let desde = Int(pedido.dropFirst("bytes=".count).dropLast()) {
                    let total = respuesta.cuerpo.count
                    tramo += "Content-Range: bytes \(desde)-\(total - 1)/\(total)\r\n"
                    respuesta = Respuesta(estado: 206, tipo: respuesta.tipo, cuerpo: Data(respuesta.cuerpo.dropFirst(desde)))
                }
            }
        }
        if let corte = respuesta.cortarTras {
            respuesta = Respuesta(estado: respuesta.estado, tipo: respuesta.tipo, cuerpo: Data(respuesta.cuerpo.prefix(corte)),
                                  longitudDeclarada: respuesta.cuerpo.count)
        }
        var cabecera = "HTTP/1.1 \(respuesta.estado) \(Self.motivo(respuesta.estado))\r\n"
            + "Content-Type: \(respuesta.tipo)\r\n"
            + "Connection: close\r\n" + tramo
        cabecera += respuesta.marco == .longitud
            ? "Content-Length: \(respuesta.longitudDeclarada ?? respuesta.cuerpo.count)\r\n"
            : "Transfer-Encoding: chunked\r\n"
        if let ubicacion = respuesta.ubicacion {
            cabecera += "Location: \(ubicacion)\r\n"
        }
        cabecera += "\r\n"
        var salida = Data(cabecera.utf8)
        if respuesta.marco == .longitud {
            salida.append(respuesta.cuerpo)
        } else {
            salida.append(Data("\(String(respuesta.cuerpo.count, radix: 16))\r\n".utf8))
            salida.append(respuesta.cuerpo)
            salida.append(Data((respuesta.marco == .trozos ? "\r\n0\r\n\r\n" : "\r\n").utf8))
        }
        conexion.send(content: salida, completion: .contentProcessed { [cola] _ in
            cola.asyncAfter(deadline: .now() + retraso) { conexion.cancel() }
        })
    }

    private static func valor(_ cabecera: String, en peticion: String) -> String? {
        peticion.split(separator: "\r\n").first { $0.lowercased().hasPrefix(cabecera.lowercased() + ":") }
            .map { $0.dropFirst(cabecera.count + 1).trimmingCharacters(in: .whitespaces) }
    }

    private static func motivo(_ estado: Int) -> String {
        switch estado {
        case 200: return "OK"
        case 206: return "Partial Content"
        case 302: return "Found"
        case 404: return "Not Found"
        default: return "Estado"
        }
    }
}

// MARK: - Cliente de prueba

/// El cliente real de la app, apuntando al servidor local. Cuenta cada tipo de
/// acceso para poder demostrar qué se consultó y qué no.
nonisolated final class ClienteFixture: ProveedorRelease, @unchecked Sendable {
    private let base: URL
    private let real = ClienteReleasesGitHub()
    private let candado = NSLock()
    private var consultas = 0
    private var lecturas = 0
    private var descargas = 0

    init(base: URL) {
        self.base = base
    }

    func ultimoRelease(_ configuracion: ConfiguracionActualizacionBrida) async throws -> ReleaseBrida {
        candado.withLock { consultas += 1 }
        var ajustada = configuracion
        ajustada.baseAPI = base
        return try await real.ultimoRelease(ajustada)
    }

    func datos(_ url: URL) async throws -> Data {
        candado.withLock { lecturas += 1 }
        return try await real.datos(url)
    }

    func descargar(_ url: URL, a destino: URL) async throws {
        try await descargar(url, a: destino, tamano: nil, enSegundoPlano: false)
    }

    func descargar(_ url: URL, a destino: URL, tamano: Int?, enSegundoPlano: Bool) async throws {
        candado.withLock { descargas += 1 }
        try await real.descargar(url, a: destino, tamano: tamano, enSegundoPlano: enSegundoPlano)
    }

    var recuento: (consultas: Int, lecturas: Int, descargas: Int) {
        candado.withLock { (consultas: consultas, lecturas: lecturas, descargas: descargas) }
    }
}

/// Retiene la consulta hasta que la prueba la suelta.
nonisolated final class ClienteEnPausa: ProveedorRelease, @unchecked Sendable {
    private let real: ClienteFixture
    private let llegada = AsyncStream<Void>.makeStream()
    private let salida = AsyncStream<Void>.makeStream()

    init(real: ClienteFixture) { self.real = real }

    func esperarConsulta() async { for await _ in llegada.stream { return } }
    func soltar() { salida.continuation.yield() }

    func ultimoRelease(_ configuracion: ConfiguracionActualizacionBrida) async throws -> ReleaseBrida {
        llegada.continuation.yield()
        for await _ in salida.stream { break }
        return try await real.ultimoRelease(configuracion)
    }

    func datos(_ url: URL) async throws -> Data { try await real.datos(url) }
    func descargar(_ url: URL, a destino: URL) async throws { try await real.descargar(url, a: destino) }
}

// MARK: - Aplicación de prueba

nonisolated enum AppDePrueba {
    static let identificador = "dev.swon.brida.pruebas.actualizacion"

    /// Crea un bundle mínimo y lo firma ad hoc. Su ejecutable es un guion que
    /// supera la autocomprobación; con fallaEnDefinitiva solo falla cuando la
    /// copia ya ocupa la ruta definitiva, que es lo que ejercita la reversión.
    static func crear(en carpeta: URL, nombre: String = "Brida.app", version: String,
                      identificador: String = AppDePrueba.identificador,
                      datosPlist: [String: String] = [:], recursos: [String: String] = [:],
                      fallaEnDefinitiva: Bool = false) throws -> URL {
        let gestor = FileManager.default
        let app = carpeta.appendingPathComponent(nombre, isDirectory: true)
        let macos = app.appendingPathComponent("Contents/MacOS", isDirectory: true)
        try gestor.createDirectory(at: macos, withIntermediateDirectories: true)
        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>CFBundleExecutable</key><string>Brida</string>
            <key>CFBundleIdentifier</key><string>\(identificador)</string>
            <key>CFBundlePackageType</key><string>APPL</string>
            <key>CFBundleShortVersionString</key><string>\(version)</string>
            <key>CFBundleVersion</key><string>\(version)</string>
            \(datosPlist.map { "<key>\($0)</key><string>\($1)</string>" }.joined())
        </dict>
        </plist>
        """
        try Data(plist.utf8).write(to: app.appendingPathComponent("Contents/Info.plist"))
        let carpetaRecursos = app.appendingPathComponent("Contents/Resources", isDirectory: true)
        for (nombre, contenido) in recursos {
            let archivo = carpetaRecursos.appendingPathComponent(nombre)
            try gestor.createDirectory(at: archivo.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(contenido.utf8).write(to: archivo)
        }
        let guion = fallaEnDefinitiva
            ? "#!/bin/sh\n# Falla solo cuando la copia ya ocupa la ruta definitiva.\ncase \"$0\" in\n  *Brida.app/Contents/MacOS/Brida) exit 3 ;;\nesac\nexit 0\n"
            : "#!/bin/sh\nexit 0\n"
        let ejecutable = macos.appendingPathComponent("Brida")
        try Data(guion.utf8).write(to: ejecutable)
        try gestor.setAttributes([.posixPermissions: 0o755], ofItemAtPath: ejecutable.path)
        let firma = try EjecutorProcesoBrida.ejecutar(
            "/usr/bin/codesign",
            argumentos: ["--force", "--sign", "-", "--identifier", identificador, app.path])
        guard firma.codigo == 0 else {
            throw ErrorActualizacionBrida.paqueteInvalido("no se pudo firmar la app de prueba")
        }
        return app
    }

    /// Vuelve a firmar el paquete de prueba en local, con requisito propio si se pide.
    static func firmar(_ app: URL, requisito: String? = nil) throws {
        let argumentos = ["--force", "--sign", "-", "--identifier", identificador]
            + (requisito.map { ["-r=\($0)"] } ?? []) + [app.path]
        let firma = try EjecutorProcesoBrida.ejecutar("/usr/bin/codesign", argumentos: argumentos)
        guard firma.codigo == 0 else {
            throw ErrorActualizacionBrida.paqueteInvalido("no se pudo firmar la app de prueba")
        }
    }

    static func comprimir(_ origen: URL, en destino: URL) throws {
        let resultado = try EjecutorProcesoBrida.ejecutar(
            "/usr/bin/ditto",
            argumentos: ["-c", "-k", "--sequesterRsrc", "--keepParent", origen.path, destino.path])
        guard resultado.codigo == 0 else {
            throw ErrorActualizacionBrida.paqueteInvalido("no se pudo comprimir la app de prueba")
        }
    }

    static func version(_ app: URL) -> String? {
        let plist = app.appendingPathComponent("Contents/Info.plist")
        guard let datos = try? Data(contentsOf: plist),
              let info = try? PropertyListSerialization.propertyList(from: datos, format: nil)
                as? [String: Any] else { return nil }
        return info["CFBundleShortVersionString"] as? String
    }
}

// MARK: - Entorno de una prueba

/// Carpeta temporal propia con la app «instalada», el paquete publicado y el
/// servidor local que lo sirve. Cada prueba crea el suyo y lo retira al acabar.
nonisolated struct EntornoActualizacion: Sendable {
    let raiz: URL
    let servidor: ServidorFixtureReleases
    let cliente: ClienteFixture
    let base: URL
    let destino: URL
    let paquete: URL
    let nombrePaquete: String
    let huella: String
    let clavePublica: String
    let firma: String

    var raizActualizaciones: URL {
        raiz.appendingPathComponent("actualizaciones", isDirectory: true)
    }

    var rutaRelease: String { "/repos/proyecto/brida/releases/latest" }
    var rutaDescarga: String { "/descargas/\(nombrePaquete)" }

    /// Raíz temporal de las pruebas: la carpeta que indique BRIDA_PRUEBAS_TMP
    /// (así la suite no escribe en el disco del sistema) o el temporal del proceso.
    static var raizTemporal: URL {
        if let ruta = ProcessInfo.processInfo.environment["BRIDA_PRUEBAS_TMP"], !ruta.isEmpty {
            return URL(fileURLWithPath: ruta, isDirectory: true)
        }
        return FileManager.default.temporaryDirectory
    }

    /// `requisitoInstalada` y `requisitoPublicada` reemplazan el requisito por huella de una
    /// firma local por uno con forma de certificado, como el que deja una firma de identidad.
    static func crear(versionInstalada: String = "1.3.0", versionPublicada: String = "1.4.0",
                      fallaEnDefinitiva: Bool = false, requisitoInstalada: String? = nil,
                      requisitoPublicada: String? = nil, nombrePaquete: String? = nil) async throws -> EntornoActualizacion {
        let gestor = FileManager.default
        let raiz = raizTemporal
            .appendingPathComponent("brida-actualizacion-\(UUID().uuidString)", isDirectory: true)
        let instalada = raiz.appendingPathComponent("instalada", isDirectory: true)
        let paquetes = raiz.appendingPathComponent("paquetes", isDirectory: true)
        try gestor.createDirectory(at: instalada, withIntermediateDirectories: true)
        try gestor.createDirectory(at: paquetes, withIntermediateDirectories: true)
        let destino = try AppDePrueba.crear(en: instalada, version: versionInstalada)
        if let requisitoInstalada { try AppDePrueba.firmar(destino, requisito: requisitoInstalada) }
        let publicada = try AppDePrueba.crear(en: paquetes, version: versionPublicada,
                                              fallaEnDefinitiva: fallaEnDefinitiva)
        if let requisitoPublicada { try AppDePrueba.firmar(publicada, requisito: requisitoPublicada) }
        let nombrePaquete = nombrePaquete ?? "Brida-\(versionPublicada).zip"
        let paquete = paquetes.appendingPathComponent(nombrePaquete)
        try AppDePrueba.comprimir(publicada, en: paquete)
        let huella = try VerificadorReleaseBrida.huella(archivo: paquete)
        let clave = Curve25519.Signing.PrivateKey()
        let firma = try clave.signature(for: Data(huella.utf8)).base64EncodedString()
        let clavePublica = clave.publicKey.rawRepresentation.base64EncodedString()

        let servidor = try ServidorFixtureReleases()
        let base = try await servidor.iniciar()
        servidor.registrar(ruta: "/descargas/\(nombrePaquete)",
                           respuesta: .binario(try Data(contentsOf: paquete)))
        return EntornoActualizacion(raiz: raiz, servidor: servidor,
                                    cliente: ClienteFixture(base: base), base: base,
                                    destino: destino, paquete: paquete,
                                    nombrePaquete: nombrePaquete, huella: huella,
                                    clavePublica: clavePublica, firma: firma)
    }

    /// Publica el último release en el servidor local, con o sin huella en el JSON.
    func publicar(digest: String?, etiqueta: String = "v1.4.0",
                  notas: String = "Novedades de esta versión:\n\n· Las descargas reanudan solas tras un corte.\n· El motor de voz arranca en frío sin esperas.",
                  ruta: String? = nil) {
        var recurso: [String: Any] = [
            "name": nombrePaquete,
            "browser_download_url": "\(base)/descargas/\(nombrePaquete)",
            "size": (try? Data(contentsOf: paquete).count) ?? 0,
        ]
        if let digest { recurso["digest"] = digest }
        let release: [String: Any] = [
            "tag_name": etiqueta,
            "name": "Brida \(etiqueta)",
            "body": notas,
            "published_at": "2026-11-30T10:00:00Z",
            "assets": [recurso],
        ]
        let datos = (try? JSONSerialization.data(withJSONObject: release)) ?? Data()
        servidor.registrar(ruta: ruta ?? rutaRelease, respuesta: .json(datos))
    }

    /// Publica la huella y la firma como archivos adjuntos al paquete.
    func publicarAdjuntos(huella: String? = nil, firma: String? = nil) {
        if let huella {
            servidor.registrar(ruta: rutaDescarga + ".sha256",
                               respuesta: .texto("\(huella)  \(nombrePaquete)\n"))
            servidor.registrar(ruta: "/descargas/SHA256SUMS",
                               respuesta: .texto("\(huella)  \(nombrePaquete)\n"))
        }
        if let firma {
            servidor.registrar(ruta: rutaDescarga + ".sig", respuesta: .texto(firma))
        }
    }

    func detener() {
        servidor.detener()
        try? FileManager.default.removeItem(at: raiz)
    }
}

// MARK: - Pruebas

@Suite("Actualización de la app sin feed notarizado", .estadoDePruebaPropio)
struct ActualizacionBridaTests {
    private static var archivoFuente: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/GestorModelos/ActualizacionBrida.swift")
    }

    private static var archivoAppEntry: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/GestorModelos/AppEntry.swift")
    }

    // MARK: Utilidades de las pruebas

    /// `preferenciasExistentes` abre un segundo almacén sobre las mismas
    /// preferencias, como al volver a abrir la app.
    private func nuevoAlmacen(_ entorno: EntornoActualizacion,
                              preferenciasExistentes: UserDefaults? = nil,
                              versionInstalada: String = "1.3.0",
                              argumentos: [String] = ["Brida"],
                              repositorio: String? = "proyecto/brida",
                              clavePublica: String = "",
                              origen: OrigenPublicacionBrida? = nil,
                              colaboradores: ColaboradoresActualizacion = .dePrueba(),
                              descartar: (@Sendable (URL) throws -> Void)? = nil)
        -> (almacen: AlmacenActualizacionBrida, preferencias: UserDefaults) {
        // Preferencias en memoria: no crean ningún dominio en ~/Library/Preferences.
        let preferencias = preferenciasExistentes ?? DefaultsDePrueba.nuevo()
        if let repositorio {
            preferencias.set(repositorio, forKey: AlmacenActualizacionBrida.claveRepositorio)
        }
        if !clavePublica.isEmpty {
            preferencias.set(clavePublica, forKey: AlmacenActualizacionBrida.claveClavePublica)
        }
        // Papelera de prueba dentro de la carpeta temporal: la real no se toca.
        let papelera = entorno.raiz.appendingPathComponent("papelera", isDirectory: true)
        let almacen = AlmacenActualizacionBrida(
            cliente: entorno.cliente, preferencias: preferencias, raiz: entorno.raizActualizaciones,
            destino: entorno.destino, identificador: AppDePrueba.identificador,
            argumentos: argumentos, versionInstalada: versionInstalada, origen: origen, colaboradores: colaboradores,
            descartar: descartar ?? { ruta in
                try FileManager.default.createDirectory(at: papelera, withIntermediateDirectories: true)
                try FileManager.default.moveItem(
                    at: ruta, to: papelera.appendingPathComponent(ruta.lastPathComponent))
            })
        return (almacen, preferencias)
    }

    private func preparadorDePrueba(_ entorno: EntornoActualizacion) -> PreparadorVersionBrida {
        PreparadorVersionBrida(cliente: entorno.cliente, raiz: entorno.raizActualizaciones,
                               identificadorEsperado: AppDePrueba.identificador)
    }

    private func configuracionDePrueba(_ entorno: EntornoActualizacion, clavePublica: String = "")
        -> ConfiguracionActualizacionBrida {
        var configuracion = ConfiguracionActualizacionBrida()
        configuracion.repositorio = "proyecto/brida"
        configuracion.baseAPI = entorno.base
        configuracion.clavePublica = clavePublica
        return configuracion
    }

    private func releaseDelServidor(_ entorno: EntornoActualizacion) async throws -> ReleaseBrida {
        try await ClienteReleasesGitHub().ultimoRelease(configuracionDePrueba(entorno))
    }

    private func hermanosDe(_ entorno: EntornoActualizacion) throws -> [String] {
        try FileManager.default
            .contentsOfDirectory(atPath: entorno.destino.deletingLastPathComponent().path)
            .sorted()
    }

    /// Ejecuta una preparación que tiene que fallar y comprueba el error exacto.
    private func esperarFallo(_ operacion: () async throws -> PreparacionBrida,
                              _ esperado: ErrorActualizacionBrida,
                              _ descripcion: String) async {
        do {
            _ = try await operacion()
            Issue.record("No debía llegar a preparar: \(descripcion)")
        } catch let error as ErrorActualizacionBrida {
            #expect(error == esperado, "Error distinto en \(descripcion): \(error)")
        } catch {
            Issue.record("Error inesperado en \(descripcion): \(error)")
        }
    }

    // MARK: Versiones y configuración

    @Test("Las versiones se comparan por componentes y los sufijos son anteriores")
    func versiones() {
        #expect(VersionBridaComparable("1.4.0")! > VersionBridaComparable("1.3.9")!)
        #expect(VersionBridaComparable("v1.4")! > VersionBridaComparable("1.3.9")!)
        #expect(VersionBridaComparable("2.0")! > VersionBridaComparable("1.99.99")!)
        #expect(VersionBridaComparable("1.4.0-beta")! < VersionBridaComparable("1.4.0")!)
        #expect(VersionBridaComparable("1.4.0-beta")! < VersionBridaComparable("1.4.0-rc")!)
        #expect(VersionBridaComparable("v1.4.0")!.description == "1.4.0")
        #expect(VersionBridaComparable("1.4.0-rc")!.description == "1.4.0-rc")
        #expect(VersionBridaComparable("") == nil)
        #expect(VersionBridaComparable("1..2") == nil)
        #expect(VersionBridaComparable("1.2.x") == nil)
        #expect(VersionBridaComparable("1.2.3.4.5.6.7") == nil)
        #expect(VersionBridaComparable("-1.2") == nil)
    }

    @Test("Una versión con menos componentes es la misma versión")
    func versionesEquivalentes() {
        let corta = try! #require(VersionBridaComparable("1.4"))
        let larga = try! #require(VersionBridaComparable("1.4.0"))
        #expect(corta == larga)
        #expect(!(corta < larga))
        #expect(!(larga < corta))
        #expect(corta <= larga)
        #expect(VersionBridaComparable("1.4.0")! != VersionBridaComparable("1.4.0-beta")!)
    }

    @Test("El repositorio solo admite «propietario/repositorio» y rechaza rutas")
    func repositorio() {
        #expect(ConfiguracionActualizacionBrida.repositorioValido("proyecto/brida"))
        #expect(ConfiguracionActualizacionBrida.repositorioValido("  proyecto/brida  "))
        #expect(ConfiguracionActualizacionBrida.repositorioValido("proyecto-1/brida_2.0"))
        for malo in ["", "brida", "/Users/alguien/brida", "~/brida", "proyecto/brida/extra",
                     "proyecto/../brida", "proyecto\\brida", "proyecto/brida con espacios",
                     "https://github.com/proyecto/brida", "proyecto/", "/brida"] {
            #expect(!ConfiguracionActualizacionBrida.repositorioValido(malo), "Aceptó «\(malo)»")
        }
        var configuracion = ConfiguracionActualizacionBrida()
        configuracion.repositorio = "proyecto/brida"
        #expect(configuracion.estaConfigurada)
        #expect(configuracion.urlUltimoRelease()?.absoluteString
                == "https://api.github.com/repos/proyecto/brida/releases/latest")
        #expect(ConfiguracionActualizacionBrida().urlUltimoRelease() == nil)
    }

    @Test("La configuración por omisión no trae repositorio ni rutas personales")
    func configuracionPorOmision() throws {
        let porOmision = ConfiguracionActualizacionBrida()
        #expect(porOmision.repositorio.isEmpty)
        #expect(porOmision.clavePublica.isEmpty)
        #expect(!porOmision.estaConfigurada)
        #expect(porOmision.baseAPI.absoluteString == "https://api.github.com")

        let fuente = try String(contentsOf: Self.archivoFuente, encoding: .utf8)
        // Ninguna ruta de una cuenta ni de un disco; los nombres propios los vigila la puerta de publicación.
        for prohibido in ["/Users/", "~/", "/Volumes/"] {
            #expect(!fuente.contains(prohibido), "El fuente contiene «\(prohibido)»")
        }
    }

    @Test("Solo se admiten destinos HTTPS y el propio equipo por HTTP")
    func politicaURL() {
        #expect(PoliticaURLActualizacion.admitida(URL(string: "https://api.github.com/repos/x/y/releases/latest")!))
        #expect(PoliticaURLActualizacion.admitida(URL(string: "http://127.0.0.1:8080/x")!))
        #expect(PoliticaURLActualizacion.admitida(URL(string: "http://localhost:8080/x")!))
        #expect(PoliticaURLActualizacion.admitida(URL(string: "http://[::1]:8080/x")!))
        #expect(!PoliticaURLActualizacion.admitida(URL(string: "http://example.com/x")!))
        #expect(!PoliticaURLActualizacion.admitida(URL(string: "http://192.168.1.10/x")!))
        #expect(!PoliticaURLActualizacion.admitida(URL(string: "ftp://example.com/x")!))
        #expect(!PoliticaURLActualizacion.admitida(URL(string: "httpsx://example.com")!))
        #expect(!PoliticaURLActualizacion.admitida(URL(fileURLWithPath: "/tmp/x")))
    }

    // MARK: Verificación

    @Test("La huella publicada se reconoce en sus tres formas")
    func huellaPublicada() {
        let hexadecimal = String(repeating: "ab", count: 32)
        #expect(VerificadorReleaseBrida.huellaPublicada("sha256:" + hexadecimal) == hexadecimal)
        #expect(VerificadorReleaseBrida.huellaPublicada(hexadecimal.uppercased()) == hexadecimal)
        #expect(VerificadorReleaseBrida.huellaPublicada("\(hexadecimal)  Brida-1.4.0.zip") == hexadecimal)
        #expect(VerificadorReleaseBrida.huellaPublicada("  \(hexadecimal)\n") == hexadecimal)
        #expect(VerificadorReleaseBrida.huellaPublicada("no es una huella") == nil)
        #expect(VerificadorReleaseBrida.huellaPublicada("") == nil)
        #expect(VerificadorReleaseBrida.huellaPublicada(String(repeating: "z", count: 64)) == nil)
    }

    @Test("La firma del proyecto se valida sobre la huella y se rechaza si no corresponde")
    func firmaPropia() throws {
        let clave = Curve25519.Signing.PrivateKey()
        let publica = clave.publicKey.rawRepresentation.base64EncodedString()
        let huella = String(repeating: "a", count: 64)
        let firma = try clave.signature(for: Data(huella.utf8))
        #expect(VerificadorReleaseBrida.firmaValida(huella: huella, firma: firma, clavePublica: publica))
        #expect(!VerificadorReleaseBrida.firmaValida(huella: huella + "b", firma: firma, clavePublica: publica))
        let otra = Curve25519.Signing.PrivateKey()
        let publicaOtra = otra.publicKey.rawRepresentation.base64EncodedString()
        #expect(!VerificadorReleaseBrida.firmaValida(huella: huella, firma: firma, clavePublica: publicaOtra))
        #expect(!VerificadorReleaseBrida.firmaValida(huella: huella, firma: firma, clavePublica: "no es una clave"))
        #expect(!VerificadorReleaseBrida.firmaValida(huella: huella,
                                                    firma: Data(repeating: 0, count: 64),
                                                    clavePublica: publica))
        #expect(VerificadorReleaseBrida.datosDeFirma(firma.base64EncodedString()) == firma)
        let hexadecimal = firma.map { String(format: "%02x", Int($0)) }.joined()
        #expect(VerificadorReleaseBrida.datosDeFirma(hexadecimal) == firma)
        #expect(VerificadorReleaseBrida.datosDeFirma("corta") == nil)
        #expect(VerificadorReleaseBrida.datosDeFirma("") == nil)
    }

    @Test("El hash de un archivo se calcula por trozos y coincide con CryptoKit")
    func hashDeArchivo() throws {
        let archivo = EntornoActualizacion.raizTemporal
            .appendingPathComponent("brida-hash-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: archivo) }
        let datos = Data((0..<300_000).map { UInt8($0 % 251) })
        try datos.write(to: archivo)
        let esperado = SHA256.hash(data: datos).map { String(format: "%02x", $0) }.joined()
        let calculado = try VerificadorReleaseBrida.huella(archivo: archivo)
        #expect(calculado == esperado)
    }

    // MARK: Cliente real contra el servidor local

    @Test("El cliente real lee la publicación del servidor local")
    func clienteLeeRelease() async throws {
        let entorno = try await EntornoActualizacion.crear()
        defer { entorno.detener() }
        entorno.publicar(digest: entorno.huella)
        let release = try await releaseDelServidor(entorno)
        #expect(release.etiqueta == "v1.4.0")
        #expect(release.titulo == "Brida v1.4.0")
        #expect(release.notas.contains("reanudan"))
        #expect(release.publicada != nil)
        #expect(release.version == VersionBridaComparable("1.4.0"))
        #expect(release.recursoInstalable?.nombre == entorno.nombrePaquete)
        #expect(release.recursoInstalable?.huellaPublicada == entorno.huella)
        #expect(release.recursoInstalable?.url.absoluteString
                == "\(entorno.base)/descargas/\(entorno.nombrePaquete)")
        #expect(entorno.servidor.peticiones == [entorno.rutaRelease])
    }

    @Test("El cliente rechaza un destino que no es seguro y no lo consulta")
    func clienteRechazaDestino() async {
        var configuracion = ConfiguracionActualizacionBrida()
        configuracion.repositorio = "proyecto/brida"
        configuracion.baseAPI = URL(string: "http://example.com")!
        do {
            _ = try await ClienteReleasesGitHub().ultimoRelease(configuracion)
            Issue.record("No debía consultar un destino HTTP externo")
        } catch let error as ErrorActualizacionBrida {
            #expect(error == .destinoNoAdmitido)
        } catch {
            Issue.record("Error inesperado: \(error)")
        }
        do {
            _ = try await ClienteReleasesGitHub().datos(URL(string: "http://example.com/x")!)
            Issue.record("No debía leer un destino HTTP externo")
        } catch let error as ErrorActualizacionBrida {
            #expect(error == .destinoNoAdmitido)
        } catch {
            Issue.record("Error inesperado: \(error)")
        }
        var sinRepositorio = ConfiguracionActualizacionBrida()
        sinRepositorio.baseAPI = URL(string: "http://127.0.0.1:1")!
        do {
            _ = try await ClienteReleasesGitHub().ultimoRelease(sinRepositorio)
            Issue.record("No debía consultar sin repositorio")
        } catch let error as ErrorActualizacionBrida {
            #expect(error == .sinConfigurar)
        } catch {
            Issue.record("Error inesperado: \(error)")
        }
    }

    // MARK: Índice y utilidades

    @Test("El panel está en el índice de Ajustes y se encuentra por sus términos")
    func indice() {
        let ficha = FichaIndiceAjustes.actualizacionApp
        #expect(ficha.id == "actualizacion-app")
        #expect(ficha.titulo == "Actualización de Brida")
        #expect(ficha.entradas.first?.id == "actualizacion-app.panel")
        for termino in ["actualizar", "actualización", "versión", "instalar", "aplazar", "notas"] {
            let resultados = IndiceAjustes.buscar(termino, en: [ficha])
            #expect(resultados.first?.entrada.id == "actualizacion-app.panel",
                    "No encuentra «\(termino)»")
        }
    }

    @Test("rutaUnica nunca sobrescribe lo que ya existe")
    func rutaUnica() throws {
        let carpeta = EntornoActualizacion.raizTemporal
            .appendingPathComponent("brida-ruta-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let base = carpeta.appendingPathComponent("copia")
        try Data("primera".utf8).write(to: base)
        let segunda = UtilidadesActualizacionBrida.rutaUnica(base)
        #expect(segunda.lastPathComponent == "copia-2")
        try Data("segunda".utf8).write(to: segunda)
        #expect(UtilidadesActualizacionBrida.rutaUnica(base).lastPathComponent == "copia-3")
        let contenido = try String(contentsOf: base, encoding: .utf8)
        #expect(contenido == "primera")
    }

    @Test("El nombre de carpeta de una etiqueta no puede salir de su carpeta")
    func carpetaDeEtiqueta() {
        #expect(UtilidadesActualizacionBrida.carpetaDe("v1.4.0") == "v1.4.0")
        #expect(UtilidadesActualizacionBrida.carpetaDe("") == "version")
        #expect(UtilidadesActualizacionBrida.carpetaDe("..") == "version")
        #expect(UtilidadesActualizacionBrida.carpetaDe(".") == "version")
        for etiqueta in ["v1.4.0/../../etc", "../../..", "/etc/passwd", "v1.4.0 beta"] {
            let carpeta = UtilidadesActualizacionBrida.carpetaDe(etiqueta)
            #expect(!carpeta.contains("/"), "«\(etiqueta)» deja una barra")
            #expect(!carpeta.isEmpty)
        }
    }

    @Test("El ejecutor corta un proceso colgado al agotar su plazo")
    func ejecutorConPlazo() throws {
        let inicio = Date()
        let resultado = try EjecutorProcesoBrida.ejecutar("/bin/sleep", argumentos: ["30"], tiempoMaximo: 1)
        #expect(resultado.codigo != 0)
        #expect(Date().timeIntervalSince(inicio) < 10)
        let correcto = try EjecutorProcesoBrida.ejecutar("/bin/echo", argumentos: ["hola"])
        #expect(correcto.codigo == 0)
        #expect(correcto.salida.contains("hola"))
    }

    // MARK: Recorrido completo

    @Test("Comprobar, preparar y promover instala la nueva y guarda la anterior hasta que la nueva se abra")
    func recorridoCompleto() async throws {
        let entorno = try await EntornoActualizacion.crear()
        defer { entorno.detener() }
        entorno.publicar(digest: entorno.huella)
        var relevada: URL?
        let (almacen, _) = nuevoAlmacen(entorno, colaboradores: .dePrueba(relevar: { relevada = $0 }))

        await almacen.comprobar()
        guard case .disponible(let release) = almacen.fase else {
            Issue.record("Tras comprobar debía haber una versión disponible: \(almacen.fase)")
            return
        }
        #expect(release.etiqueta == "v1.4.0")
        #expect(release.notas.contains("reanudan"))
        #expect(entorno.cliente.recuento.descargas == 0)

        await almacen.preparar()
        guard case .preparada(let preparacion) = almacen.fase else {
            Issue.record("La versión tenía que quedar preparada: \(almacen.fase)")
            return
        }
        #expect(preparacion.verificaciones == [.huellaPublicada])
        #expect(AppDePrueba.version(entorno.destino) == "1.3.0")

        await almacen.promover()
        guard case .instalada(let version) = almacen.fase else {
            Issue.record("La versión tenía que quedar instalada: \(almacen.fase)")
            return
        }
        #expect(version == "v1.4.0")
        #expect(almacen.versionInstalada == "1.4.0")
        #expect(AppDePrueba.version(entorno.destino) == "1.4.0")
        #expect(relevada.flatMap(AppDePrueba.version) == "1.3.0", "La anterior es quien abre y vigila la nueva")
        #expect(try hermanosDe(entorno).count == 2)

        let (reabierta, _) = nuevoAlmacen(entorno, versionInstalada: "1.4.0")
        await reabierta.arrancar()
        #expect(try hermanosDe(entorno) == ["Brida.app"], "Abierta la nueva, la anterior ya no hace falta")
        #expect(reabierta.ultima?.version == "1.4.0" && reabierta.ultima?.desde == "1.3.0")
        let firma = try EjecutorProcesoBrida.ejecutar(
            "/usr/bin/codesign",
            argumentos: ["--verify", "--deep", "--strict", entorno.destino.path])
        #expect(firma.codigo == 0)
    }

    @Test("Preparar deja la copia lista sin tocar la app instalada")
    func prepararNoTocaInstalada() async throws {
        let entorno = try await EntornoActualizacion.crear()
        defer { entorno.detener() }
        entorno.publicar(digest: entorno.huella)
        let (almacen, _) = nuevoAlmacen(entorno)
        await almacen.comprobar()
        await almacen.preparar()
        guard case .preparada(let preparacion) = almacen.fase else {
            Issue.record("La versión tenía que quedar preparada: \(almacen.fase)")
            return
        }
        #expect(AppDePrueba.version(entorno.destino) == "1.3.0")
        #expect(AppDePrueba.version(preparacion.ruta) == "1.4.0")
        #expect(preparacion.ruta.resolvingSymlinksInPath().path
            .hasPrefix(entorno.raizActualizaciones.resolvingSymlinksInPath().path))
        let hermanos = try hermanosDe(entorno)
        #expect(hermanos == ["Brida.app"])
        let firma = try EjecutorProcesoBrida.ejecutar(
            "/usr/bin/codesign",
            argumentos: ["--verify", "--deep", "--strict", preparacion.ruta.path])
        #expect(firma.codigo == 0)

        almacen.descartarPreparacion()
        if case .disponible = almacen.fase {} else {
            Issue.record("Descartar la copia tenía que volver a ofrecer la versión")
        }
        #expect(!FileManager.default.fileExists(atPath: preparacion.ruta.path),
                "La copia descartada no puede seguir en la carpeta de preparación")
        let papelera = entorno.raiz.appendingPathComponent("papelera", isDirectory: true)
        #expect(FileManager.default.fileExists(
            atPath: papelera.appendingPathComponent("Brida.app").path),
                "La copia descartada tiene que estar en la papelera")
        #expect(AppDePrueba.version(entorno.destino) == "1.3.0")
    }

    /// Calcular la huella del paquete y descomprimirlo tarda: hacerlo en el hilo principal
    /// congelaría la ventana mientras se prepara la versión nueva.
    @Test("Preparar descarga, comprueba y descomprime sin usar el hilo principal")
    func prepararFueraDelHiloPrincipal() async throws {
        let entorno = try await EntornoActualizacion.crear()
        defer { entorno.detener() }
        entorno.publicar(digest: entorno.huella)
        let (almacen, _) = nuevoAlmacen(entorno)
        await almacen.comprobar()
        let tarea = Task.immediate { await almacen.preparar() }
        let preparacion = entorno.raizActualizaciones.appendingPathComponent("preparacion", isDirectory: true)
        #expect(retenerHiloPrincipal {
            let rutas = FileManager.default.enumerator(at: preparacion, includingPropertiesForKeys: nil)
            return (rutas?.allObjects as? [URL])?.contains { $0.pathExtension == "app" } ?? false
        })
        await tarea.value
        guard case .preparada = almacen.fase else {
            Issue.record("La versión tenía que quedar preparada: \(almacen.fase)")
            return
        }
    }

    @Test("Si la papelera no acepta la copia, se avisa y la copia sigue en su carpeta")
    func descartarSinPapelera() async throws {
        let entorno = try await EntornoActualizacion.crear()
        defer { entorno.detener() }
        entorno.publicar(digest: entorno.huella)
        let (almacen, _) = nuevoAlmacen(entorno, descartar: { _ in
            throw NSError(domain: "pruebas.actualizacion", code: 1)
        })
        await almacen.comprobar()
        await almacen.preparar()
        guard case .preparada(let preparacion) = almacen.fase else {
            Issue.record("La versión tenía que quedar preparada: \(almacen.fase)")
            return
        }
        almacen.descartarPreparacion()
        guard case .fallo(let motivo) = almacen.fase else {
            Issue.record("Descartar sin papelera tenía que avisar: \(almacen.fase)")
            return
        }
        #expect(motivo.contains("papelera"))
        #expect(FileManager.default.fileExists(atPath: preparacion.ruta.path),
                "La copia sigue lista cuando la papelera no la acepta")
        #expect(AppDePrueba.version(entorno.destino) == "1.3.0")
    }

    // MARK: Verificación obligatoria

    @Test("Una huella publicada equivocada impide preparar")
    func huellaEquivocada() async throws {
        let entorno = try await EntornoActualizacion.crear()
        defer { entorno.detener() }
        entorno.publicar(digest: String(repeating: "0", count: 64))
        let preparador = preparadorDePrueba(entorno)
        let configuracion = configuracionDePrueba(entorno)
        let instalada = VersionBridaComparable("1.3.0")
        let release = try await releaseDelServidor(entorno)
        await esperarFallo({ try await preparador.preparar(
            release: release, configuracion: configuracion, versionInstalada: instalada) },
            .huellaNoCoincide, "huella publicada equivocada")
        let preparacion = entorno.raizActualizaciones
            .appendingPathComponent("preparacion", isDirectory: true)
        #expect(!FileManager.default.fileExists(atPath: preparacion.path))

        entorno.publicar(digest: nil)
        entorno.publicarAdjuntos(huella: String(repeating: "1", count: 64))
        let sinDigest = try await releaseDelServidor(entorno)
        await esperarFallo({ try await preparador.preparar(
            release: sinDigest, configuracion: configuracion, versionInstalada: instalada) },
            .huellaNoCoincide, "huella adjunta equivocada")
    }

    @Test("La firma del proyecto válida permite preparar; la inválida lo impide")
    func firmaDelProyecto() async throws {
        let entorno = try await EntornoActualizacion.crear()
        defer { entorno.detener() }
        entorno.publicar(digest: nil)
        entorno.publicarAdjuntos(firma: entorno.firma)
        let preparador = preparadorDePrueba(entorno)
        let configuracion = configuracionDePrueba(entorno, clavePublica: entorno.clavePublica)
        let instalada = VersionBridaComparable("1.3.0")

        let conFirma = try await preparador.preparar(
            release: releaseDelServidor(entorno), configuracion: configuracion,
            versionInstalada: instalada)
        #expect(conFirma.verificaciones == [.firmaPropia])

        var caracteres = Array(entorno.firma)
        caracteres[0] = caracteres[0] == "A" ? "B" : "A"
        let alterada = String(caracteres)
        entorno.publicarAdjuntos(firma: alterada)
        await esperarFallo({ try await preparador.preparar(
            release: releaseDelServidor(entorno), configuracion: configuracion,
            versionInstalada: instalada) }, .firmaInvalida, "firma alterada")

        entorno.publicar(digest: entorno.huella)
        entorno.publicarAdjuntos(huella: entorno.huella, firma: entorno.firma)
        let ambas = try await preparador.preparar(
            release: releaseDelServidor(entorno), configuracion: configuracion,
            versionInstalada: instalada)
        #expect(ambas.verificaciones == [.huellaPublicada, .firmaPropia])

        entorno.publicarAdjuntos(huella: entorno.huella, firma: alterada)
        await esperarFallo({ try await preparador.preparar(
            release: releaseDelServidor(entorno), configuracion: configuracion,
            versionInstalada: instalada) }, .firmaInvalida, "firma alterada con la huella correcta")

        let otraClave = Curve25519.Signing.PrivateKey()
        let firmaOtra = try otraClave.signature(for: Data(entorno.huella.utf8)).base64EncodedString()
        entorno.publicarAdjuntos(huella: entorno.huella, firma: firmaOtra)
        await esperarFallo({ try await preparador.preparar(
            release: releaseDelServidor(entorno), configuracion: configuracion,
            versionInstalada: instalada) }, .firmaInvalida, "firma de otra clave")

        // Con clave configurada, la huella que publica el release no sustituye a la firma.
        entorno.servidor.quitar(ruta: entorno.rutaDescarga + ".sig")
        entorno.publicar(digest: entorno.huella)
        entorno.publicarAdjuntos(huella: entorno.huella)
        await esperarFallo({ try await preparador.preparar(
            release: releaseDelServidor(entorno), configuracion: configuracion,
            versionInstalada: instalada) }, .firmaAusente, "huella publicada sin firma")
    }

    @Test("Sin certificado Apple: ad hoc se actualiza a ad hoc y a una versión con requisito de certificado")
    func actualizarSinCertificadoApple() async throws {
        // Doble de certificado: no hay certificado real en las pruebas, solo su forma en el requisito.
        let requisitoCert = "designated => identifier \"\(AppDePrueba.identificador)\""
            + " and certificate leaf = H\"0000000000000000000000000000000000000000\""

        func actualizar(_ entorno: EntornoActualizacion) async throws {
            entorno.publicar(digest: entorno.huella)
            entorno.publicarAdjuntos(firma: entorno.firma)
            let (almacen, _) = nuevoAlmacen(entorno, repositorio: nil, origen: try origenPublicado(entorno))
            await almacen.comprobar()
            await almacen.preparar()
            guard case .preparada(let preparacion) = almacen.fase else {
                Issue.record("La versión tenía que quedar preparada: \(almacen.fase)")
                return
            }
            #expect(preparacion.verificaciones == [.huellaPublicada, .firmaPropia])
            await almacen.promover()
            guard case .instalada = almacen.fase else {
                Issue.record("La versión tenía que quedar instalada: \(almacen.fase)")
                return
            }
            #expect(AppDePrueba.version(entorno.destino) == "1.4.0")
            let firma = try EjecutorProcesoBrida.ejecutar(
                "/usr/bin/codesign", argumentos: ["--verify", "--deep", "--strict", entorno.destino.path])
            #expect(firma.codigo == 0)
        }

        let adHoc = try await EntornoActualizacion.crear()
        defer { adHoc.detener() }
        try await actualizar(adHoc)

        let conCertificado = try await EntornoActualizacion.crear(requisitoPublicada: requisitoCert)
        defer { conCertificado.detener() }
        try await actualizar(conCertificado)
        let requisito = try EjecutorProcesoBrida.ejecutar(
            "/usr/bin/codesign", argumentos: ["-d", "-r-", conCertificado.destino.path])
        #expect(requisito.salida.contains("certificate leaf"), "\(requisito.salida)")
    }

    @Test("Sin certificado Apple: una instalación con requisito de certificado rechaza la versión ad hoc")
    func certificadoRechazaAdHoc() async throws {
        let requisitoCert = "designated => identifier \"\(AppDePrueba.identificador)\""
            + " and certificate leaf = H\"0000000000000000000000000000000000000000\""
        let entorno = try await EntornoActualizacion.crear(requisitoInstalada: requisitoCert)
        defer { entorno.detener() }
        entorno.publicar(digest: entorno.huella)
        entorno.publicarAdjuntos(firma: entorno.firma)
        let (almacen, _) = nuevoAlmacen(entorno, repositorio: nil, origen: try origenPublicado(entorno))
        await almacen.comprobar()
        await almacen.preparar()
        guard case .preparada = almacen.fase else {
            Issue.record("La firma del proyecto es válida y la copia tenía que quedar preparada: \(almacen.fase)")
            return
        }
        await almacen.promover()
        #expect(almacen.fase == .fallo(ErrorLegible.causa(ErrorActualizacionBrida.firmaDeOtroOrigen)))
        #expect(AppDePrueba.version(entorno.destino) == "1.3.0")
        #expect(try hermanosDe(entorno) == ["Brida.app"])
    }

    @Test("Sin certificado Apple: la firma ausente o de otra clave impide actualizar una copia ad hoc")
    func firmaObligatoriaEnCopiaAdHoc() async throws {
        let entorno = try await EntornoActualizacion.crear()
        defer { entorno.detener() }
        entorno.publicar(digest: entorno.huella)
        let (almacen, _) = nuevoAlmacen(entorno, repositorio: nil, origen: try origenPublicado(entorno))
        await almacen.comprobar()
        await almacen.preparar()
        #expect(almacen.fase == .fallo(ErrorLegible.causa(ErrorActualizacionBrida.firmaAusente)))

        let otraClave = Curve25519.Signing.PrivateKey()
        let firmaOtra = try otraClave.signature(for: Data(entorno.huella.utf8)).base64EncodedString()
        entorno.publicarAdjuntos(firma: firmaOtra)
        await almacen.comprobar()
        await almacen.preparar()
        #expect(almacen.fase == .fallo(ErrorLegible.causa(ErrorActualizacionBrida.firmaInvalida)))
        #expect(AppDePrueba.version(entorno.destino) == "1.3.0")
        #expect(try hermanosDe(entorno) == ["Brida.app"])
    }

    @Test("Solo se instala el paquete con el nombre de su versión; cualquier otro comprimido se ignora",
          arguments: ["../../fuera.zip", "fuentes.zip", "Brida-1.4.1.zip", "Brida-1.4.0.zip.zip"])
    func otroNombre(nombre: String) async throws {
        let entorno = try await EntornoActualizacion.crear()
        defer { entorno.detener() }
        entorno.publicar(digest: entorno.huella)
        let release = try await releaseDelServidor(entorno)
        let recurso = try #require(release.recursoInstalable)
        let ajeno = RecursoReleaseBrida(nombre: nombre, url: recurso.url, tamano: recurso.tamano,
                                        huellaPublicada: recurso.huellaPublicada)
        func conRecursos(_ recursos: [RecursoReleaseBrida]) -> ReleaseBrida {
            ReleaseBrida(etiqueta: release.etiqueta, nombre: release.nombre, notas: release.notas, publicada: release.publicada,
                         recursos: recursos)
        }
        #expect(conRecursos([ajeno, recurso]).recursoInstalable == recurso)
        let preparador = preparadorDePrueba(entorno), configuracion = configuracionDePrueba(entorno)
        await esperarFallo({ try await preparador.preparar(
            release: conRecursos([ajeno]), configuracion: configuracion,
            versionInstalada: VersionBridaComparable("1.3.0")) }, .sinPaqueteInstalable, nombre)
        #expect(!FileManager.default.fileExists(atPath: entorno.raizActualizaciones.path))
    }

    @Test("El cliente no sigue una redirección hacia un destino que no es seguro")
    func redireccionNoSegura() async throws {
        let entorno = try await EntornoActualizacion.crear()
        defer { entorno.detener() }
        entorno.servidor.registrar(
            ruta: entorno.rutaRelease,
            respuesta: .redireccion("http://publicaciones.example/ultimo"))
        do {
            _ = try await ClienteReleasesGitHub().ultimoRelease(configuracionDePrueba(entorno))
            Issue.record("No debía seguir la redirección a un destino no seguro")
        } catch let error as ErrorActualizacionBrida {
            #expect(error == .descargaFallida)
        } catch {
            Issue.record("Error inesperado: \(error)")
        }
        #expect(entorno.servidor.peticiones == [entorno.rutaRelease])
    }

    @Test("El cliente sigue una redirección hacia el propio equipo")
    func redireccionLocal() async throws {
        let entorno = try await EntornoActualizacion.crear()
        defer { entorno.detener() }
        entorno.publicar(digest: entorno.huella, ruta: "/otro")
        entorno.servidor.registrar(
            ruta: entorno.rutaRelease, respuesta: .redireccion("\(entorno.base)/otro"))
        let release = try await ClienteReleasesGitHub().ultimoRelease(configuracionDePrueba(entorno))
        #expect(release.etiqueta == "v1.4.0")
        #expect(entorno.servidor.peticiones == [entorno.rutaRelease, "/otro"])
    }

    @Test("Una publicación sin huella ni firma se rechaza")
    func sinVerificacion() async throws {
        let entorno = try await EntornoActualizacion.crear()
        defer { entorno.detener() }
        entorno.publicar(digest: nil)
        let preparador = preparadorDePrueba(entorno)
        let configuracion = configuracionDePrueba(entorno)
        let conClave = configuracionDePrueba(entorno, clavePublica: entorno.clavePublica)
        let instalada = VersionBridaComparable("1.3.0")
        let release = try await releaseDelServidor(entorno)
        #expect(release.recursoInstalable?.huellaPublicada == nil)
        await esperarFallo({ try await preparador.preparar(
            release: release, configuracion: configuracion, versionInstalada: instalada) },
            .sinVerificacion, "publicación sin verificación")
        await esperarFallo({ try await preparador.preparar(
            release: release, configuracion: conClave, versionInstalada: instalada) },
            .firmaAusente, "publicación sin firma con clave configurada")

        entorno.publicarAdjuntos(huella: entorno.huella)
        let conAdjunto = try await preparador.preparar(
            release: release, configuracion: configuracion, versionInstalada: instalada)
        #expect(conAdjunto.verificaciones == [.huellaPublicada])
    }

    @Test("Un paquete que no es una app válida se rechaza")
    func paqueteInvalido() async throws {
        let entorno = try await EntornoActualizacion.crear()
        defer { entorno.detener() }
        let gestor = FileManager.default
        let preparador = preparadorDePrueba(entorno)
        let configuracion = configuracionDePrueba(entorno)
        let instalada = VersionBridaComparable("1.3.0")

        let carpeta = entorno.raiz.appendingPathComponent("sin-app", isDirectory: true)
        try gestor.createDirectory(at: carpeta, withIntermediateDirectories: true)
        try Data("solo un texto".utf8).write(to: carpeta.appendingPathComponent("leeme.txt"))
        let comprimido = entorno.raiz.appendingPathComponent("sin-app.zip")
        try AppDePrueba.comprimir(carpeta, en: comprimido)
        let url = URL(string: "\(entorno.base)/descargas/sin-app.zip")!
        entorno.servidor.registrar(ruta: "/descargas/sin-app.zip",
                                   respuesta: .binario(try Data(contentsOf: comprimido)))
        let huella = try VerificadorReleaseBrida.huella(archivo: comprimido)
        let release = ReleaseBrida(etiqueta: "v1.4.0", nombre: nil, notas: "", publicada: nil,
                                   recursos: [RecursoReleaseBrida(nombre: "Brida-1.4.0.zip", url: url,
                                                                  tamano: nil, huellaPublicada: huella)])
        await esperarFallo({ try await preparador.preparar(
            release: release, configuracion: configuracion, versionInstalada: instalada) },
            .paqueteInvalido("no contiene ninguna aplicación"), "paquete sin aplicación")

        let otra = try AppDePrueba.crear(
            en: entorno.raiz.appendingPathComponent("paquetes", isDirectory: true),
            nombre: "Otra.app", version: "1.4.0", identificador: "ai.ejemplo.otra-app")
        let comprimidoOtra = entorno.raiz.appendingPathComponent("otra.zip")
        try AppDePrueba.comprimir(otra, en: comprimidoOtra)
        let urlOtra = URL(string: "\(entorno.base)/descargas/otra.zip")!
        entorno.servidor.registrar(ruta: "/descargas/otra.zip",
                                   respuesta: .binario(try Data(contentsOf: comprimidoOtra)))
        let huellaOtra = try VerificadorReleaseBrida.huella(archivo: comprimidoOtra)
        let releaseOtra = ReleaseBrida(etiqueta: "v1.4.0", nombre: nil, notas: "", publicada: nil,
                                       recursos: [RecursoReleaseBrida(nombre: "Brida-1.4.0.zip", url: urlOtra,
                                                                      tamano: nil,
                                                                      huellaPublicada: huellaOtra)])
        await esperarFallo({ try await preparador.preparar(
            release: releaseOtra, configuracion: configuracion, versionInstalada: instalada) },
            .paqueteInvalido("es de otra aplicación"), "app de otro identificador")
    }

    @Test("Un paquete bien firmado de otra versión no se instala con una etiqueta nueva",
          arguments: ["1.2.0", "1.3.0", "1.4.0"])
    func paqueteDeOtraVersion(instalada: String) async throws {
        let entorno = try await EntornoActualizacion.crear(versionPublicada: "1.3.0", nombrePaquete: "Brida-2.0.0.zip")
        defer { entorno.detener() }
        entorno.publicar(digest: entorno.huella, etiqueta: "v2.0.0")
        entorno.publicarAdjuntos(huella: entorno.huella, firma: entorno.firma)
        let preparador = preparadorDePrueba(entorno)
        let configuracion = configuracionDePrueba(entorno, clavePublica: entorno.clavePublica)
        await esperarFallo({ try await preparador.preparar(
            release: releaseDelServidor(entorno), configuracion: configuracion,
            versionInstalada: VersionBridaComparable(instalada)) },
            .paqueteInvalido("su versión no es la que anuncia la publicación"), "instalada \(instalada)")
    }

    @Test("Una publicación que no es más nueva no se prepara ni se descarga")
    func versionNoNueva() async throws {
        let entorno = try await EntornoActualizacion.crear()
        defer { entorno.detener() }
        entorno.publicar(digest: entorno.huella)
        let preparador = preparadorDePrueba(entorno)
        let configuracion = configuracionDePrueba(entorno)
        let release = try await releaseDelServidor(entorno)
        for instalada in ["1.4.0", "1.4", "1.5.0", "2.0"] {
            let version = try #require(VersionBridaComparable(instalada))
            await esperarFallo({ try await preparador.preparar(
                release: release, configuracion: configuracion, versionInstalada: version) },
                .versionNoNueva, "instalada \(instalada)")
        }
        #expect(entorno.cliente.recuento.descargas == 0)

        let sinVersion = ReleaseBrida(etiqueta: "ultima", nombre: nil, notas: "", publicada: nil,
                                      recursos: release.recursos)
        await esperarFallo({ try await preparador.preparar(
            release: sinVersion, configuracion: configuracion,
            versionInstalada: VersionBridaComparable("1.3.0")) },
            .respuestaInvalida, "etiqueta sin versión")
        #expect(entorno.cliente.recuento.descargas == 0)
    }

    // MARK: Aplazar

    @Test("Aplazar se recuerda al volver a abrir y se puede reanudar")
    func aplazar() async throws {
        let entorno = try await EntornoActualizacion.crear()
        defer { entorno.detener() }
        entorno.publicar(digest: entorno.huella)
        let (almacen, preferencias) = nuevoAlmacen(entorno)
        await almacen.comprobar()
        almacen.aplazar(dias: 7)
        guard case .aplazada(let release, let hasta) = almacen.fase else {
            Issue.record("La versión tenía que quedar aplazada: \(almacen.fase)")
            return
        }
        #expect(release.etiqueta == "v1.4.0")
        #expect(hasta > Date())
        #expect(entorno.cliente.recuento.descargas == 0)

        let (otro, _) = nuevoAlmacen(entorno, preferenciasExistentes: preferencias)
        await otro.comprobar()
        guard case .aplazada = otro.fase else {
            Issue.record("El aplazamiento tenía que recordarse: \(otro.fase)")
            return
        }
        otro.reanudar()
        guard case .disponible = otro.fase else {
            Issue.record("Reanudar tenía que volver a ofrecer la versión")
            return
        }
        await otro.comprobar()
        guard case .disponible = otro.fase else {
            Issue.record("Tras reanudar, la versión vuelve a ofrecerse")
            return
        }
    }

    @Test("Un aplazamiento caducado o de otra versión vuelve a ofrecer la versión")
    func aplazamientoCaducado() async throws {
        let entorno = try await EntornoActualizacion.crear()
        defer { entorno.detener() }
        entorno.publicar(digest: entorno.huella)
        let (almacen, preferencias) = nuevoAlmacen(entorno)
        preferencias.set("v1.4.0", forKey: AlmacenActualizacionBrida.claveAplazadaVersion)
        preferencias.set(Date().addingTimeInterval(-60).timeIntervalSince1970,
                         forKey: AlmacenActualizacionBrida.claveAplazadaHasta)
        await almacen.comprobar()
        guard case .disponible = almacen.fase else {
            Issue.record("Un aplazamiento caducado no debe ocultar la versión: \(almacen.fase)")
            return
        }
        preferencias.set("v1.3.5", forKey: AlmacenActualizacionBrida.claveAplazadaVersion)
        preferencias.set(Date().addingTimeInterval(86_400).timeIntervalSince1970,
                         forKey: AlmacenActualizacionBrida.claveAplazadaHasta)
        await almacen.comprobar()
        guard case .disponible = almacen.fase else {
            Issue.record("Aplazar otra versión no debe ocultar esta: \(almacen.fase)")
            return
        }
    }

    // MARK: Estados

    @Test("Con la versión instalada al día no se ofrece nada")
    func alDia() async throws {
        let entorno = try await EntornoActualizacion.crear()
        defer { entorno.detener() }
        entorno.publicar(digest: entorno.huella)
        for version in ["1.4.0", "1.4", "2.0.0"] {
            let (almacen, _) = nuevoAlmacen(entorno, versionInstalada: version)
            await almacen.comprobar()
            #expect(almacen.fase == .alDia, "Con la \(version) instalada tenía que estar al día")
        }
        let recuento = entorno.cliente.recuento
        #expect(recuento.consultas == 3)
        #expect(recuento.lecturas == 0)
        #expect(recuento.descargas == 0)
    }

    @Test("Sin repositorio configurado no se consulta nada")
    func sinConfigurar() async throws {
        let entorno = try await EntornoActualizacion.crear()
        defer { entorno.detener() }
        entorno.publicar(digest: entorno.huella)
        let (almacen, _) = nuevoAlmacen(entorno, repositorio: nil)
        #expect(almacen.fase == .sinConfigurar)
        await almacen.comprobar()
        await almacen.comprobarSiEstaConfigurada()
        #expect(almacen.fase == .sinConfigurar)
        let recuento = entorno.cliente.recuento
        #expect(recuento.consultas == 0)
        #expect(recuento.descargas == 0)
    }

    @Test("Guardar el repositorio valida la forma y no guarda nada si es inválida")
    func guardarConfiguracion() async throws {
        let entorno = try await EntornoActualizacion.crear()
        defer { entorno.detener() }
        entorno.publicar(digest: entorno.huella)
        let (almacen, _) = nuevoAlmacen(entorno, repositorio: nil)
        #expect(!almacen.guardarConfiguracion(repositorio: "/Users/x/brida", clavePublica: ""))
        #expect(almacen.configuracion.repositorio.isEmpty)
        #expect(almacen.fase == .sinConfigurar)
        #expect(almacen.guardarConfiguracion(repositorio: " proyecto/brida ", clavePublica: " clave "))
        #expect(almacen.configuracion.repositorio == "proyecto/brida")
        #expect(almacen.configuracion.clavePublica == "clave")
        #expect(almacen.fase == .inicial)
        await almacen.comprobar()
        guard case .disponible = almacen.fase else {
            Issue.record("Tras guardar el repositorio tenía que comprobar: \(almacen.fase)")
            return
        }
    }

    // MARK: Origen de la copia

    private func origenPublicado(_ entorno: EntornoActualizacion) throws -> OrigenPublicacionBrida {
        try #require(OrigenPublicacionBrida(info: [
            OrigenPublicacionBrida.claveInfoRepositorio: "proyecto/brida",
            OrigenPublicacionBrida.claveInfoClavePublica: entorno.clavePublica,
        ]))
    }

    @Test("Una copia publicada se comprueba y se actualiza sin que nadie escriba un repositorio")
    func copiaPublicada() async throws {
        let entorno = try await EntornoActualizacion.crear()
        defer { entorno.detener() }
        entorno.publicar(digest: entorno.huella)
        entorno.publicarAdjuntos(firma: entorno.firma)
        let (almacen, _) = nuevoAlmacen(entorno, repositorio: nil, origen: try origenPublicado(entorno))
        #expect(almacen.fase == .inicial)

        await almacen.arrancar()
        guard case .disponible = almacen.fase else {
            Issue.record("Al arrancar tenía que encontrar la versión publicada: \(almacen.fase)")
            return
        }
        await almacen.preparar()
        guard case .preparada(let preparacion) = almacen.fase else {
            Issue.record("La versión tenía que quedar preparada: \(almacen.fase)")
            return
        }
        #expect(preparacion.verificaciones == [.huellaPublicada, .firmaPropia])
        await almacen.promover()
        #expect(AppDePrueba.version(entorno.destino) == "1.4.0")
        for carpeta in ["descargas", "preparacion"] {
            #expect(!FileManager.default.fileExists(
                atPath: entorno.raizActualizaciones.appendingPathComponent(carpeta).path), "Queda \(carpeta)")
        }
    }

    @Test("La clave que trae la copia publicada impide instalar una publicación sin firmar")
    func copiaPublicadaExigeFirma() async throws {
        let entorno = try await EntornoActualizacion.crear()
        defer { entorno.detener() }
        entorno.publicar(digest: entorno.huella)
        let (almacen, _) = nuevoAlmacen(entorno, repositorio: nil, origen: try origenPublicado(entorno))
        await almacen.comprobar()
        await almacen.preparar()
        #expect(almacen.fase == .fallo(ErrorLegible.causa(ErrorActualizacionBrida.firmaAusente)))
    }

    @Test("Sin repositorio en Info.plist, o con uno mal escrito, la copia es una compilación local")
    func copiaLocal() {
        #expect(OrigenPublicacionBrida(info: nil) == nil)
        #expect(OrigenPublicacionBrida(info: [:]) == nil)
        #expect(OrigenPublicacionBrida(info: [OrigenPublicacionBrida.claveInfoRepositorio: ""]) == nil)
        #expect(OrigenPublicacionBrida(info: [
            OrigenPublicacionBrida.claveInfoRepositorio: "a/b/../c",
            OrigenPublicacionBrida.claveInfoClavePublica: Data(repeating: 1, count: 32).base64EncodedString(),
        ]) == nil)
    }

    @Test("Un repositorio de fábrica sin clave válida no se usa: sus versiones no se podrían comprobar",
          arguments: ["", "no es base64", Data(repeating: 1, count: 31).base64EncodedString()])
    func origenSinClave(clave: String) {
        #expect(OrigenPublicacionBrida(info: [
            OrigenPublicacionBrida.claveInfoRepositorio: "proyecto/brida",
            OrigenPublicacionBrida.claveInfoClavePublica: clave,
        ]) == nil)
    }

    @Test("Escribir a mano el repositorio de fábrica no quita la clave que trae la copia")
    func repositorioDeOrigenEscritoAMano() async throws {
        let entorno = try await EntornoActualizacion.crear()
        defer { entorno.detener() }
        let origen = try origenPublicado(entorno)
        let (almacen, _) = nuevoAlmacen(entorno, repositorio: nil, origen: origen)
        #expect(almacen.guardarConfiguracion(repositorio: " Proyecto/Brida ", clavePublica: ""))
        #expect(almacen.configuracion.clavePublica == origen.clavePublica)
        #expect(!almacen.usaOtroRepositorio)

        let (anterior, _) = nuevoAlmacen(entorno, repositorio: "PROYECTO/brida", origen: origen)
        #expect(anterior.configuracion.clavePublica == origen.clavePublica)
        #expect(!anterior.usaOtroRepositorio)
    }

    @Test("El repositorio de la persona manda, la clave sigue siendo la del paquete y se puede deshacer")
    func repositorioPropioManda() async throws {
        let entorno = try await EntornoActualizacion.crear()
        defer { entorno.detener() }
        let origen = try origenPublicado(entorno)
        let (almacen, preferencias) = nuevoAlmacen(entorno, repositorio: nil, origen: origen)
        #expect(almacen.claveDelPaquete && !almacen.usaOtroRepositorio)
        #expect(almacen.guardarConfiguracion(repositorio: "otra-cuenta/brida", clavePublica: ""))

        let (otraVez, _) = nuevoAlmacen(entorno, preferenciasExistentes: preferencias, repositorio: nil, origen: origen)
        #expect(otraVez.configuracion.repositorio == "otra-cuenta/brida")
        #expect(otraVez.configuracion.clavePublica == origen.clavePublica)
        #expect(otraVez.usaOtroRepositorio)

        otraVez.usarRepositorioDeOrigen()
        #expect(otraVez.configuracion.repositorio == origen.repositorio)
        #expect(otraVez.configuracion.clavePublica == origen.clavePublica)
        #expect(!otraVez.usaOtroRepositorio)
    }

    @Test("Otro repositorio no cuela una versión sin la firma del proyecto, ni con huella ni con su propia clave")
    func otroRepositorioSinFirmaDelProyecto() async throws {
        let entorno = try await EntornoActualizacion.crear()
        defer { entorno.detener() }
        entorno.publicar(digest: entorno.huella, ruta: "/repos/otra-cuenta/brida/releases/latest")
        let ajena = Curve25519.Signing.PrivateKey()
        let claveAjena = ajena.publicKey.rawRepresentation.base64EncodedString()
        let origen = try origenPublicado(entorno)

        // Escrito en Ajustes, sin clave: antes bastaba la huella que publica el propio repositorio.
        let (almacen, _) = nuevoAlmacen(entorno, repositorio: nil, origen: origen)
        #expect(almacen.guardarConfiguracion(repositorio: "otra-cuenta/brida", clavePublica: ""))
        await almacen.comprobar()
        await almacen.preparar()
        #expect(almacen.fase == .fallo(ErrorLegible.causa(ErrorActualizacionBrida.firmaAusente)))

        // Escrito en las preferencias por otro programa, con una clave que no es la del proyecto.
        entorno.publicarAdjuntos(firma: try ajena.signature(for: Data(entorno.huella.utf8)).base64EncodedString())
        let (manipulado, _) = nuevoAlmacen(entorno, repositorio: "otra-cuenta/brida", clavePublica: claveAjena,
                                           origen: origen)
        await manipulado.comprobar()
        await manipulado.preparar()
        #expect(manipulado.fase == .fallo(ErrorLegible.causa(ErrorActualizacionBrida.firmaInvalida)))
        #expect(AppDePrueba.version(entorno.destino) == "1.3.0")

        // Un repositorio que replica las versiones firmadas por el proyecto sí sirve.
        entorno.publicarAdjuntos(firma: entorno.firma)
        await manipulado.comprobar()
        await manipulado.preparar()
        guard case .preparada = manipulado.fase else {
            Issue.record("La firma del proyecto tenía que bastar: \(manipulado.fase)")
            return
        }
    }

    @Test("La copia preparada que alguien sustituye por otra bien firmada no se instala")
    func copiaPreparadaSustituida() async throws {
        let entorno = try await EntornoActualizacion.crear()
        defer { entorno.detener() }
        entorno.publicar(digest: entorno.huella)
        entorno.publicarAdjuntos(firma: entorno.firma)
        let (almacen, _) = nuevoAlmacen(entorno, repositorio: nil, origen: try origenPublicado(entorno))
        await almacen.comprobar()
        await almacen.preparar()
        guard case .preparada(let preparacion) = almacen.fase else {
            Issue.record("La versión tenía que quedar preparada: \(almacen.fase)")
            return
        }
        try FileManager.default.removeItem(at: preparacion.ruta)
        _ = try AppDePrueba.crear(en: preparacion.ruta.deletingLastPathComponent(), version: "1.4.0",
                                  recursos: ["ajeno.txt": "otro contenido"])
        await almacen.promover()
        #expect(almacen.fase == .fallo(ErrorLegible.causa(ErrorActualizacionBrida.copiaCambiada)))
        #expect(AppDePrueba.version(entorno.destino) == "1.3.0")
    }

    @Test("Cambiar de repositorio durante una consulta descarta su respuesta")
    func cambioDuranteLaConsulta() async throws {
        let entorno = try await EntornoActualizacion.crear()
        defer { entorno.detener() }
        entorno.publicar(digest: entorno.huella)
        let cliente = ClienteEnPausa(real: entorno.cliente)
        let almacen = AlmacenActualizacionBrida(
            cliente: cliente, preferencias: DefaultsDePrueba.nuevo(), raiz: entorno.raizActualizaciones,
            destino: entorno.destino, identificador: AppDePrueba.identificador, argumentos: ["Brida"],
            versionInstalada: "1.3.0", origen: try origenPublicado(entorno))
        let consulta = Task { await almacen.comprobar() }
        await cliente.esperarConsulta()
        #expect(almacen.guardarConfiguracion(repositorio: "otra-cuenta/brida", clavePublica: ""))
        cliente.soltar()
        await consulta.value
        #expect(almacen.fase == .inicial, "La respuesta del repositorio anterior no vale: \(almacen.fase)")
    }

    @Test("Desde el dmg, sin mover la app o en una carpeta de solo lectura, lo explica antes de descargar")
    func ubicacionNoActualizable() async throws {
        #expect(!AlmacenActualizacionBrida.sePuedeSustituir(
            URL(fileURLWithPath: "/private/var/folders/xx/yy/T/AppTranslocation/AAAA/d/Brida.app")))
        let entorno = try await EntornoActualizacion.crear()
        let carpeta = entorno.destino.deletingLastPathComponent().path
        defer {
            chmod(carpeta, 0o755)
            entorno.detener()
        }
        entorno.publicar(digest: entorno.huella)
        try #require(chmod(carpeta, 0o555) == 0)
        let (almacen, _) = nuevoAlmacen(entorno)
        await almacen.comprobar()
        await almacen.preparar()
        #expect(almacen.fase == .fallo(ErrorLegible.causa(ErrorActualizacionBrida.ubicacionNoActualizable)))
        #expect(entorno.cliente.recuento.descargas == 0)
    }

    @Test("La lista de sumas se busca por nombre: con el dmg delante del zip vale la del zip")
    func sumasPorNombre() async throws {
        let ajena = String(repeating: "a", count: 64)
        let propia = String(repeating: "b", count: 64)
        let sumas = "\(ajena)  Brida-1.4.0.dmg\n\(propia) *Brida-1.4.0.zip\n"
        #expect(VerificadorReleaseBrida.huella(de: "Brida-1.4.0.zip", enSumas: sumas) == propia)
        #expect(VerificadorReleaseBrida.huella(de: "otro.zip", enSumas: sumas) == nil)

        let entorno = try await EntornoActualizacion.crear()
        defer { entorno.detener() }
        entorno.publicar(digest: nil)
        entorno.servidor.registrar(ruta: "/descargas/SHA256SUMS", respuesta: .texto(
            "\(ajena)  Brida-1.4.0.dmg\n\(entorno.huella)  \(entorno.nombrePaquete)\n"))
        let (almacen, _) = nuevoAlmacen(entorno)
        await almacen.comprobar()
        await almacen.preparar()
        guard case .preparada(let preparacion) = almacen.fase else {
            Issue.record("La suma del zip tenía que bastar: \(almacen.fase)")
            return
        }
        #expect(preparacion.verificaciones == [.huellaPublicada])
    }

    @Test("Un repositorio sin publicaciones lo dice en vez de culpar a la descarga")
    func repositorioSinPublicaciones() async throws {
        let entorno = try await EntornoActualizacion.crear()
        defer { entorno.detener() }
        let (almacen, _) = nuevoAlmacen(entorno)
        await almacen.comprobar()
        #expect(almacen.fase == .fallo(ErrorLegible.causa(ErrorActualizacionBrida.sinPublicaciones)))
    }

    @Test("Con la app abierta, una versión publicada más tarde aparece sin reabrirla")
    func vigilaMientrasEstaAbierta() async throws {
        let entorno = try await EntornoActualizacion.crear()
        defer { entorno.detener() }
        let (almacen, _) = nuevoAlmacen(entorno)
        await almacen.arrancar()
        #expect(almacen.fase == .fallo(ErrorLegible.causa(ErrorActualizacionBrida.sinPublicaciones)))
        entorno.publicar(digest: entorno.huella)
        let vigilancia = Task { await almacen.vigilar(cada: .milliseconds(20)) }
        defer { vigilancia.cancel() }
        _ = await esperarConPlazo(cada: .milliseconds(20)) {
            if case .disponible = almacen.fase { return true }
            return false
        }
        guard case .disponible = almacen.fase else {
            Issue.record("Tenía que ofrecer la versión nueva: \(almacen.fase)")
            return
        }
        #expect(entorno.cliente.recuento.descargas == 0)
    }

    // MARK: Reversión

    @Test("Si la copia nueva falla ya instalada, se restaura la anterior y no queda rastro de la fallida")
    func reversion() async throws {
        let entorno = try await EntornoActualizacion.crear(fallaEnDefinitiva: true)
        defer { entorno.detener() }
        entorno.publicar(digest: entorno.huella)
        let (almacen, _) = nuevoAlmacen(entorno)
        await almacen.comprobar()
        await almacen.preparar()
        guard case .preparada = almacen.fase else {
            Issue.record("La versión tenía que quedar preparada: \(almacen.fase)")
            return
        }
        await almacen.promover()
        guard case .fallo(let motivo) = almacen.fase else {
            Issue.record("La promoción tenía que fallar: \(almacen.fase)")
            return
        }
        #expect(motivo.contains("restauró"))
        #expect(AppDePrueba.version(entorno.destino) == "1.3.0")
        let hermanos = try hermanosDe(entorno)
        #expect(hermanos == ["Brida.app"])
    }

    @Test("El promotor devuelve el error exacto cuando la copia falla ya instalada")
    func reversionDirecta() async throws {
        let entorno = try await EntornoActualizacion.crear(fallaEnDefinitiva: true)
        defer { entorno.detener() }
        entorno.publicar(digest: entorno.huella)
        let preparador = preparadorDePrueba(entorno)
        let configuracion = configuracionDePrueba(entorno)
        let preparacion = try await preparador.preparar(
            release: releaseDelServidor(entorno), configuracion: configuracion,
            versionInstalada: VersionBridaComparable("1.3.0"))
        let promotor = PromotorVersionBrida(identificadorEsperado: AppDePrueba.identificador,
                                            argumentoAutocomprobacion: "--autocomprobacion-instalacion",
                                            raiz: entorno.raizActualizaciones, tiempoAutocomprobacion: 10)
        do {
            _ = try promotor.promover(desde: preparacion.ruta, hacia: entorno.destino, huella: preparacion.huella, firmaDelProyecto: true)
            Issue.record("La promoción tenía que fallar")
        } catch let error as ErrorActualizacionBrida {
            #expect(error == .revertida(ErrorActualizacionBrida.autocomprobacionFallida.localizedDescription))
        } catch {
            Issue.record("Error inesperado: \(error)")
        }
        #expect(AppDePrueba.version(entorno.destino) == "1.3.0")
        #expect(preparacion.ruta.resolvingSymlinksInPath().path
            .hasPrefix(entorno.raizActualizaciones.resolvingSymlinksInPath().path))
    }

    @Test("Una copia de otra aplicación se rechaza sin tocar la instalada")
    func otraApp() async throws {
        let entorno = try await EntornoActualizacion.crear()
        defer { entorno.detener() }
        entorno.publicar(digest: entorno.huella)
        let preparador = preparadorDePrueba(entorno)
        let configuracion = configuracionDePrueba(entorno)
        let preparacion = try await preparador.preparar(
            release: releaseDelServidor(entorno), configuracion: configuracion,
            versionInstalada: VersionBridaComparable("1.3.0"))
        let promotor = PromotorVersionBrida(identificadorEsperado: "ai.ejemplo.otra-app",
                                            argumentoAutocomprobacion: "--autocomprobacion-instalacion",
                                            raiz: entorno.raizActualizaciones)
        do {
            _ = try promotor.promover(desde: preparacion.ruta, hacia: entorno.destino, huella: preparacion.huella, firmaDelProyecto: true)
            Issue.record("La promoción tenía que fallar")
        } catch let error as ErrorActualizacionBrida {
            #expect(error == .paqueteInvalido("es de otra aplicación"))
        } catch {
            Issue.record("Error inesperado: \(error)")
        }
        #expect(AppDePrueba.version(entorno.destino) == "1.3.0")
        let hermanos = try hermanosDe(entorno)
        #expect(hermanos == ["Brida.app"])
    }

    // MARK: Nada se instala sin clic

    @Test("En modo captura no se prepara ni se instala nada y no se toca la red")
    func capturaNoInstala() async throws {
        let entorno = try await EntornoActualizacion.crear()
        defer { entorno.detener() }
        entorno.publicar(digest: entorno.huella)
        let (almacen, _) = nuevoAlmacen(
            entorno, argumentos: ["Brida", "--seccion=ajustes", "--actualizacion=disponible"])
        #expect(almacen.enCaptura)
        guard case .disponible = almacen.fase else {
            Issue.record("La captura tenía que sembrar el estado disponible: \(almacen.fase)")
            return
        }
        await almacen.comprobar()
        await almacen.preparar()
        guard case .fallo(let motivo) = almacen.fase else {
            Issue.record("En captura no se prepara nada: \(almacen.fase)")
            return
        }
        #expect(motivo.contains("captura"))
        await almacen.promover()
        guard case .fallo = almacen.fase else {
            Issue.record("En captura no se instala nada: \(almacen.fase)")
            return
        }
        let recuento = entorno.cliente.recuento
        #expect(recuento.consultas == 0)
        #expect(recuento.lecturas == 0)
        #expect(recuento.descargas == 0)
        #expect(AppDePrueba.version(entorno.destino) == "1.3.0")
        #expect(!FileManager.default.fileExists(atPath: entorno.raizActualizaciones.path))
    }

    @Test("El arranque solo comprueba: no descarga ni prepara nada")
    func arranqueSoloComprueba() async throws {
        let entorno = try await EntornoActualizacion.crear()
        defer { entorno.detener() }
        entorno.publicar(digest: entorno.huella)
        let (almacen, _) = nuevoAlmacen(entorno)
        await almacen.comprobarSiEstaConfigurada()
        guard case .disponible = almacen.fase else {
            Issue.record("El arranque tenía que ofrecer la versión: \(almacen.fase)")
            return
        }
        let recuento = entorno.cliente.recuento
        #expect(recuento.consultas == 1)
        #expect(recuento.lecturas == 0)
        #expect(recuento.descargas == 0)
        #expect(!FileManager.default.fileExists(atPath: entorno.raizActualizaciones.path))
        #expect(AppDePrueba.version(entorno.destino) == "1.3.0")
    }

    @Test("Ningún argumento de lanzamiento dispara una instalación")
    func sinArgumentosDeInstalacion() throws {
        let entrada = try String(contentsOf: Self.archivoAppEntry, encoding: .utf8)
        #expect(entrada.contains("AlmacenActualizacionBrida.compartido.arrancar()"))
        for prohibido in [".preparar()", ".promover()", "compartido.preparar", "compartido.promover"] {
            #expect(!entrada.contains(prohibido), "El arranque llama a «\(prohibido)»")
        }
        let fuente = try String(contentsOf: Self.archivoFuente, encoding: .utf8)
        for prohibido in ["NSApp.terminate", "exit(", "relaunch"] {
            #expect(!fuente.contains(prohibido), "El fuente usa «\(prohibido)»")
        }
        #expect(!entrada.contains("avanzarSola"), "Solo el turno de vigilancia da el paso siguiente")
    }
}
