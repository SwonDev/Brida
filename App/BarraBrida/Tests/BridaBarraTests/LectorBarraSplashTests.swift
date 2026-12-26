import Darwin
import Foundation
import GestorModelosCore
import Testing
@testable import BarraBrida

@Suite("Splash y mcode en la barra", .estadoDePruebaPropio)
struct LectorBarraSplashTests {
    @Test("LectorBarra reconoce Qwen4 con las respuestas reales de Splash")
    func saludSinModeloYSlotsNoDisponiblesNoOcultanLaHuella() async throws {
        let usaServicioReal = ProcessInfo.processInfo.environment["BRIDA_PRUEBA_SPLASH_REAL"] == "1"
        let servidor: ServidorHTTPBarra? = usaServicioReal ? nil : try ServidorHTTPBarra(respuestas: [
            "/health": (200, Fixture.datos("splash-health-real")),
            "/slots": (404, Fixture.datos("splash-slots-real-404")),
            "/v1/models": (200, Fixture.datos("splash-v1-models-real")),
        ])
        defer { servidor?.detener() }

        let puerto = servidor?.puerto ?? 8820
        let prueba = try RutasSplashBarra(puerto: puerto)
        defer { prueba.limpiar() }
        let red = RedLocalBarra(claves: prueba.rutas.estado("claves-motor"))
        let procesos: any ProcesosBarra = usaServicioReal
            ? ProcesosSistemaBarra(estadoDir: prueba.rutas.estadoDir)
            : ProcesosSplashBarra(puerto: puerto, huella: 14.7)
        if usaServicioReal {
            let pids = procesos.pidsEnEscucha([puerto])
            let pid = pids[puerto]
            let huella = pid.flatMap { procesos.huellaGib($0, motor: "splash") }
            let pidTexto = pid.map { String($0) } ?? "sin PID"
            let inicioTexto = pid.flatMap { procesos.inicio($0) }.map { String($0) } ?? "sin dato"
            print("PROCESOS SPLASH: puerto=\(puerto); pid=\(pidTexto); inicio=\(inicioTexto); huella=\(huella.map(FormatoNumeros.gib) ?? "sin dato")")
        }
        let ejecutor = EjecutorBarra(binario: prueba.rutas.control)
        let lector = LectorBarra(
            rutas: prueba.rutas,
            procesos: procesos,
            red: red,
            autopiloto: FuenteAutopilotoBarra(ejecutor: ejecutor),
            novedades: FuenteNovedadesBarra(ejecutor: ejecutor, depuracion: true)
        )

        guard case let .viva(instantanea) = await lector.leer() else {
            Issue.record("Se esperaba una lectura válida de Qwen4 servido por Splash")
            return
        }

        let qwen = try #require(instantanea.modelos.first { $0.id == "qwen4-35b-a3b" })
        #expect(qwen.nombre == "Qwen4 35B-A3B")
        #expect(qwen.motorActual == "splash")
        #expect(qwen.activo)
        if usaServicioReal {
            #expect(qwen.ramGib != nil && qwen.ramGib! > 0)
        } else {
            #expect(qwen.ramGib == 14.7)
            #expect(String(describing: instantanea.ramEnModelos).contains("14.7"))
        }
        print("LECTOR SPLASH: modelo=\(qwen.nombre); motor=Splash; activo=\(qwen.activo); huella=\(qwen.ramGib.map(FormatoNumeros.gib) ?? "sin dato"); total=\(String(describing: instantanea.ramEnModelos))")

        #expect(await red.salud(puerto) == SaludBarra(modelo: nil, enVuelo: false))
        #expect(await red.slots(puerto) == nil)
        #expect(await red.modelosImagen(puerto))
        if let servidor {
            #expect(servidor.rutasRecibidas().contains("/health"))
            #expect(servidor.rutasRecibidas().contains("/slots"))
            #expect(servidor.rutasRecibidas().contains("/v1/models"))
        }
    }

    @Test("Un motor que exige su clave sale encendido y se ve si trabaja")
    func motorConClave() async throws {
        let servidor = try ServidorHTTPBarra(respuestas: [
            "/health": (200, Data("{}".utf8)),
            "/slots": (200, Data(#"[{"is_processing": true}]"#.utf8)),
        ], clave: "la-del-arranque")
        defer { servidor.detener() }
        let prueba = try RutasSplashBarra(puerto: servidor.puerto)
        defer { prueba.limpiar() }
        let claves = prueba.rutas.estado("claves-motor")
        let red = RedLocalBarra(claves: claves)
        #expect(await red.salud(servidor.puerto) == nil)

        try FileManager.default.createDirectory(at: claves, withIntermediateDirectories: true)
        try Data("la-del-arranque".utf8).write(to: claves.appendingPathComponent("\(servidor.puerto).token"))
        let lector = LectorBarra(rutas: prueba.rutas, procesos: ProcesosSplashBarra(puerto: servidor.puerto, huella: 14.7))
        guard case let .viva(instantanea) = await lector.leer() else {
            Issue.record("Se esperaba una lectura válida")
            return
        }
        let modelo = try #require(instantanea.modelos.first { $0.id == "qwen4-35b-a3b" })
        #expect(modelo.activo)
        #expect(modelo.trabajando)
    }

    @Test("La clave de un motor no sigue una redirección a otro sitio")
    func claveSinRedireccion() async throws {
        let otro = try ServidorHTTPBarra(respuestas: ["/health": (200, Data("{}".utf8))])
        defer { otro.detener() }
        let motor = try ServidorHTTPBarra(respuestas: ["/health": (302, Data("{}".utf8))],
                                          destino: "http://127.0.0.1:\(otro.puerto)/health")
        defer { motor.detener() }
        let prueba = try RutasSplashBarra(puerto: motor.puerto)
        defer { prueba.limpiar() }
        #expect(await RedLocalBarra(claves: prueba.rutas.estado("claves-motor")).salud(motor.puerto) == nil)
        #expect(motor.rutasRecibidas() == ["/health"])
        #expect(otro.rutasRecibidas().isEmpty)
    }
}

private struct RutasSplashBarra {
    let raiz: URL
    let rutas: RutasBarra

    init(puerto: Int) throws {
        raiz = FileManager.default.temporaryDirectory
            .appendingPathComponent("barra-splash-\(UUID().uuidString)", isDirectory: true)
        let home = raiz.appendingPathComponent("home", isDirectory: true)
        let minimax = home.appendingPathComponent(".minimax", isDirectory: true)
        let configuracion = home.appendingPathComponent(".config/modelos-locales", isDirectory: true)
        try FileManager.default.createDirectory(at: minimax, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: configuracion, withIntermediateDirectories: true)
        let catalogo: [String: Any] = [
            "modelos": [
                "qwen4-35b-a3b": [
                    "nombre": "Qwen4 35B A3B",
                    "motor": "splash",
                    "contexto": 524_288,
                    "vision": true,
                    "motores": ["splash": [String: String]()],
                    "compartido": ["puerto": puerto, "servicio": "splash"],
                ],
            ],
        ]
        try JSONSerialization.data(withJSONObject: catalogo, options: [.sortedKeys])
            .write(to: minimax.appendingPathComponent("modelos-locales.json"))
        try Data("{}".utf8).write(to: configuracion.appendingPathComponent("instancias.json"))
        rutas = RutasBarra(entorno: ["GESTOR_PRUEBA": raiz.path])
        try FileManager.default.createDirectory(at: rutas.catalogoImagen.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: rutas.catalogoImagen)
    }

    func limpiar() {
        try? FileManager.default.removeItem(at: raiz)
    }
}

private struct ProcesosSplashBarra: ProcesosBarra {
    let puerto: Int
    let huella: Double

    func inicio(_ pid: Int32) -> Int64? { 1 }
    func huellaGib(_ pid: Int32, motor: String?) -> Double? { huella }
    func pidsEnEscucha(_ puertos: Set<Int>) -> [Int: Int32] {
        puertos.contains(puerto) ? [puerto: 42] : [:]
    }
    var wiredGib: Double { 71.2 }
    var ramTotalGib: Double { 128 }
    var ramTotalGibEntera: Int { 128 }
    var presion: Int? { 1 }
    func vivo(_ pid: Int32) -> Bool { pid == 42 }
}

private final class ServidorHTTPBarra: @unchecked Sendable {
    private let descriptor: Int32
    private let cola = DispatchQueue(label: "brida.barra.splash-fixture")
    private let lock = NSLock()
    private let respuestas: [String: (Int, Data)]
    private let clave: String?
    private let destino: String?
    private var rutas: [String] = []
    let puerto: Int

    /// Con `clave`, contesta 401 a quien no la trae. `destino` es a dónde redirige un 302.
    init(respuestas: [String: (Int, Data)], clave: String? = nil, destino: String? = nil) throws {
        self.respuestas = respuestas
        self.clave = clave
        self.destino = destino
        let descriptor = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw POSIXError(.ENOTSOCK) }
        var direccion = sockaddr_in()
        direccion.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        direccion.sin_family = sa_family_t(AF_INET)
        direccion.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        direccion.sin_port = 0
        let ligado = withUnsafePointer(to: &direccion) { puntero in
            puntero.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard ligado == 0, Darwin.listen(descriptor, 8) == 0 else {
            Darwin.close(descriptor)
            throw POSIXError(.EADDRNOTAVAIL)
        }
        var direccionAsignada = sockaddr_in()
        var longitud = socklen_t(MemoryLayout<sockaddr_in>.size)
        let obtenido = withUnsafeMutablePointer(to: &direccionAsignada) { puntero in
            puntero.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.getsockname(descriptor, $0, &longitud)
            }
        }
        guard obtenido == 0 else {
            Darwin.close(descriptor)
            throw POSIXError(.EADDRNOTAVAIL)
        }
        self.descriptor = descriptor
        puerto = Int(UInt16(bigEndian: direccionAsignada.sin_port))
        cola.async { [self] in atender() }
    }

    func detener() {
        Darwin.shutdown(descriptor, SHUT_RDWR)
        Darwin.close(descriptor)
    }

    func rutasRecibidas() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return rutas
    }

    private func atender() {
        while true {
            let cliente = Darwin.accept(descriptor, nil, nil)
            guard cliente >= 0 else { return }
            atender(cliente)
        }
    }

    private func atender(_ cliente: Int32) {
        defer { Darwin.close(cliente) }
        var datos = Data()
        var terminado = false
        while !terminado && datos.count < 16_384 {
            var bytes = [UInt8](repeating: 0, count: 2_048)
            let leidos = bytes.withUnsafeMutableBytes {
                Darwin.read(cliente, $0.baseAddress, $0.count)
            }
            guard leidos > 0 else { return }
            datos.append(contentsOf: bytes.prefix(leidos))
            terminado = datos.range(of: Data("\r\n\r\n".utf8)) != nil
        }
        let lineas = String(data: datos, encoding: .utf8)?.components(separatedBy: "\r\n") ?? []
        guard let linea = lineas.first,
              let ruta = linea.split(separator: " ").dropFirst().first.map(String.init) else { return }
        lock.lock()
        rutas.append(ruta)
        lock.unlock()
        let admitida = clave.map { lineas.contains("Authorization: Bearer \($0)") } ?? true
        let (estado, cuerpo) = admitida ? respuestas[ruta] ?? (404, Data("{}".utf8)) : (401, Data("{}".utf8))
        let motivo = estado == 200 ? "OK" : "No"
        let redireccion = destino.map { "Location: \($0)\r\n" } ?? ""
        let cabecera = "HTTP/1.1 \(estado) \(motivo)\r\n\(redireccion)Content-Type: application/json\r\nContent-Length: \(cuerpo.count)\r\nConnection: close\r\n\r\n"
        var respuesta = Data(cabecera.utf8)
        respuesta.append(cuerpo)
        respuesta.withUnsafeBytes { buffer in
            guard let base = buffer.baseAddress else { return }
            _ = Darwin.send(cliente, base, buffer.count, 0)
        }
    }
}
