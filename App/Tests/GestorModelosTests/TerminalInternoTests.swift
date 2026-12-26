// portabilidad: fixture sintético — un ayudante de mentira en una carpeta temporal.
//
//  TerminalInternoTests.swift — el terminal de Brida sin su motor: qué piezas pide, qué ve un programa y qué se copia
//

import AppKit
import Foundation
@testable import GestorModelos
@testable import GestorModelosCore
@testable import MotorTerminal
import Testing

@Suite("Terminal de Brida", .estadoDePruebaPropio)
struct TerminalInternoTests {
    private func conCarpeta(_ probar: (URL) async throws -> Void) async throws {
        let carpeta = FileManager.default.temporaryDirectory.appending(path: "terminal-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: carpeta) }
        try await probar(carpeta)
    }

    private func escribir(_ texto: String, en url: URL, permisos: Int) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(texto.utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: permisos], ofItemAtPath: url.path)
    }

    @Test("Una app sin el motor, o con una sola pieza, no ofrece terminal propio")
    func piezas() async throws {
        try await conCarpeta { app in
            #expect(PiezasTerminal(app: app) == nil)
            try escribir("", en: app.appending(path: "Contents/Frameworks/libbrida_terminal.dylib"), permisos: 0o644)
            #expect(PiezasTerminal(app: app) == nil)
            let ayudante = app.appending(path: "Contents/Helpers/brida-terminal-sesion")
            try escribir("", en: ayudante, permisos: 0o644)
            #expect(PiezasTerminal(app: app) == nil, "un ayudante que no se puede ejecutar no sirve")
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: ayudante.path)
            #expect(PiezasTerminal(app: app)?.ayudante.path == ayudante.path)
        }
    }

    @Test("Un motor que no se puede cargar da un error, no cierra la app")
    @MainActor
    func motorRoto() async throws {
        try await conCarpeta { carpeta in
            let rota = carpeta.appending(path: "rota.dylib")
            try escribir("esto no es una biblioteca", en: rota, permisos: 0o644)
            #expect(throws: FalloDelMotor.self) { try Biblioteca.cargar(rota) }
        }
    }

    @Test("Volver a una sesión abierta no es un fallo, y un ayudante que falla dice por qué")
    func arrancarSesion() async throws {
        try await conCarpeta { carpeta in
            let ayudante = carpeta.appending(path: "ayudante")
            let largo = String(repeating: "encargo «largo» ", count: 40000)
            let programa = SesionTerminal.Programa(orden: ["omp", "--opción", largo], carpeta: carpeta, entorno: ["MIA": "sí"], nativo: true)
            let sesion = SesionTerminal(nombre: "una", en: carpeta)
            let aspecto = AspectoMotor.brida(try #require(NSAppearance(named: .aqua)))

            let ayudanteFalso = "#!/bin/sh\nprintf 0123456789abcdef >&0; /bin/cat > \"${0%/*}/orden\"; "
            try escribir(ayudanteFalso + "/usr/bin/env > \"${0%/*}/entorno\"; exit 3\n", en: ayudante, permisos: 0o755)
            try await sesion.arrancar(programa, historial: 10, aspecto: aspecto, con: ayudante)
            let recibido = try Data(contentsOf: carpeta.appending(path: "orden"))
            #expect(recibido.prefix(16) == Data("0123456789abcdef".utf8), "primero devuelve el reto")
            let orden = try #require(try JSONSerialization.jsonObject(with: Data(recibido.dropFirst(16))) as? [String: Any])
            #expect(orden["programa"] as? [String] == ["omp", "--opción", largo])
            #expect(orden["nativo"] as? Bool == true)
            #expect((orden["colores"] as? [Int])?.prefix(6) == [255, 255, 255, 0x16, 0x16, 0x16], "el fondo y el texto de Brida")
            #expect(orden["socket"] as? String == sesion.socket.path)
            let entorno = try String(contentsOf: carpeta.appending(path: "entorno"), encoding: .utf8).split(separator: "\n")
            #expect(entorno.contains("MIA=sí"))
            #expect(!entorno.contains { $0.hasPrefix("HOME=") }, "no hereda nada de Brida")

            for (codigo, fallo) in [(1, .noArranca("no hay sitio")), (4, .carpetaAjena), (5, .conPermisosAjenos),
                                    (6, .sinFirma)] as [(Int, SesionTerminal.Fallo)] {
                // Sin leer la orden: escribirla en un socket cerrado no puede cerrar Brida.
                try escribir("#!/bin/sh\necho 'no hay sitio' >&2\nexit \(codigo)\n", en: ayudante, permisos: 0o755)
                await #expect(throws: fallo) { try await sesion.arrancar(programa, historial: 10, aspecto: aspecto, con: ayudante) }
                #expect(!TextosTerminal.fallo(fallo).isEmpty && !TextosTerminal.fallo(fallo).hasPrefix("motor-terminal"))
            }
        }
    }

    @Test("Las sesiones vivas vuelven con su nombre y en su orden, y un fallo no se toma por «ninguna»")
    func sesionesVivas() async throws {
        try await conCarpeta { carpeta in
            let ayudante = carpeta.appending(path: "ayudante")
            let dichas = """
            [{"nombre": "omp-2", "carpeta": "/mi web\\nrara", "estado": "trabajando 0 - 40 Leyendo", "seEntiende": true},
             {"nombre": "mi sesión", "carpeta": null, "estado": "", "seEntiende": false}]
            """
            try escribir("#!/bin/sh\n[ \"$1\" = --vivas ] && /bin/cat <<'FIN'\n\(dichas)\nFIN\n", en: ayudante, permisos: 0o755)
            let vivas = try await SesionTerminal.vivas(en: carpeta, con: ayudante)
            #expect(vivas.map(\.sesion.nombre) == ["omp-2", "mi sesión"])
            #expect(vivas.last?.sesion.socket == SesionTerminal(nombre: "mi sesión", en: carpeta).socket)
            #expect(vivas.first?.carpeta?.path == "/mi web\nrara")
            #expect(vivas.first?.estado?.aMedias == true)
            #expect(vivas.map(\.seEntiende) == [true, false])

            try escribir("#!/bin/sh\necho 'no es tuya' >&2\nexit 1\n", en: ayudante, permisos: 0o755)
            await #expect(throws: SesionTerminal.Fallo.noArranca("no es tuya")) {
                try await SesionTerminal.vivas(en: carpeta, con: ayudante)
            }
        }
    }

    @Test("Brida suelta la conexión con un servicio que le presta quien la lanza, y conserva la entrada y salida de Node o Bun")
    func conexionPrestada() throws {
        let ruta = "/tmp/brida-prestada-\(getpid())"
        defer { unlink(ruta) }
        var direccion = sockaddr_un()
        direccion.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &direccion.sun_path) { $0.copyBytes(from: ruta.utf8) }
        func con(_ hacer: (UnsafePointer<sockaddr>, socklen_t) -> Int32) -> Int32 {
            withUnsafePointer(to: &direccion) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { hacer($0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
            }
        }
        let servicio = socket(AF_UNIX, SOCK_STREAM, 0)
        let prestada = socket(AF_UNIX, SOCK_STREAM, 0)
        defer { close(servicio); close(prestada) }
        try #require(con { bind(servicio, $0, $1) } == 0 && listen(servicio, 1) == 0)
        try #require(con { connect(prestada, $0, $1) } == 0)
        let sesion = accept(servicio, nil, nil)
        var par: [Int32] = [-1, -1]
        try #require(socketpair(AF_UNIX, SOCK_STREAM, 0, &par) == 0)
        let sinConectar = socket(AF_UNIX, SOCK_STREAM, 0)
        defer { close(sesion); close(par[0]); close(par[1]); close(sinConectar) }

        ConexionesHeredadas.soltar([prestada, par[0], sinConectar])

        #expect(con { connect(sinConectar, $0, $1) } != 0, "quien lo presta ya no puede conectarlo después")

        #expect(write(prestada, "orden", 5) == 5, "el número sigue valiendo, pero no lleva a ninguna parte")
        var leido = [UInt8](repeating: 0, count: 8)
        #expect(read(sesion, &leido, 8) == 0, "la sesión solo ve que se ha ido")
        #expect(write(par[0], "orden", 5) == 5)
        #expect(read(par[1], &leido, 8) == 5)
    }

    @Test("Cada motivo por el que se deja de ver una sesión tiene su explicación, en los tres idiomas")
    func cortes() {
        let motivos: [CorteTerminal] = [.conexion, .abiertaEnOtro, .otraVersion, .ajena]
        #expect(Set(motivos.map(TextosTerminal.corte)).count == 4)
        #expect(motivos.map(TextosTerminal.corte).allSatisfy { !$0.hasPrefix("motor-terminal") })
    }

    @Test("El estado que manda el motor se entiende entero, con lo que no dice como ausente")
    func estadoDelPrograma() throws {
        let permiso = try #require(EstadoPrograma.leer("espera 1 permiso - ¿Editar el archivo?"))
        #expect(permiso.estado == EstadoPrograma(fase: .espera(.permiso), progreso: nil, frase: "¿Editar el archivo?"))
        #expect(permiso.novedad)
        let trabajo = try #require(EstadoPrograma.leer("trabajando 0 - 40 "))
        #expect(trabajo.estado == EstadoPrograma(fase: .trabajando, progreso: 40, frase: nil))
        #expect(!trabajo.novedad)
        #expect(["quieto", "trabajando", "espera", "terminado", "fallo"].map { EstadoPrograma.leer("\($0) 1 - - ")?.estado.aMedias }
            == [false, true, true, false, false])
        #expect(EstadoPrograma.leer("") == nil)
        #expect(EstadoPrograma.leer("otro 1 - - ") == nil)
    }

    @Test("Lo que un programa quiere copiar se enseña y se copia sin caracteres que lo escondan")
    func portapapelesSinTrucos() {
        #expect(PermisoPortapapelesTerminal.sinTrucos("ls\u{202E}gpj.sh\u{200B}\u{1B}[8m\r\n\tcanción 中文") == "lsgpj.sh[8m\n\tcanción 中文")
    }
}
