//
//  SesionTerminal.swift — el proceso que tiene el programa y sigue vivo sin Brida
//

import Foundation

/// Un programa en marcha, con nombre propio. Abrir el mismo nombre otra vez vuelve al mismo programa.
public struct SesionTerminal: Sendable {
    public enum Fallo: Error, Equatable {
        /// Lo que haya dicho macOS.
        case noArranca(String)
        /// Otros podrían entrar en la carpeta de las sesiones.
        case carpetaAjena
        /// El programa heredaría los permisos de Brida.
        case conPermisosAjenos
        /// El ayudante no reconoce a esta Brida, o su propia firma está rota.
        case sinFirma

        /// Los códigos con los que sale el ayudante (`salida`, en `sesion/src/main.rs`).
        init(_ codigo: Int32, _ detalle: String) {
            switch codigo {
            case 4: self = .carpetaAjena
            case 5: self = .conPermisosAjenos
            case 6: self = .sinFirma
            default: self = .noArranca(detalle)
            }
        }
    }

    /// Qué se ejecuta y con qué.
    public struct Programa: Sendable {
        let orden: [String]
        let carpeta: URL
        let entorno: [String: String]
        let nativo: Bool

        /// `nativo` deja que dibuje su propia interfaz: solo para OMP. Lo guarda la sesión, así que al volver a ella no cuenta.
        /// `entorno` es todo lo que verá: el de Brida puede llevar claves y ajustes de otros programas.
        public init(orden: [String], carpeta: URL, entorno: [String: String], nativo: Bool) {
            self.orden = orden
            self.carpeta = carpeta
            self.entorno = entorno
            self.nativo = nativo
        }
    }

    /// Lo que devuelve el ayudante cuando ya hay una sesión con ese nombre.
    private static let yaEsta: Int32 = 3

    public let nombre: String
    let socket: URL

    public init(nombre: String, en carpeta: URL) {
        self.nombre = nombre
        socket = carpeta.appending(path: "\(nombre).sock")
    }

    /// Las sesiones de esta copia de Brida. La carpeta la crea el ayudante, solo para esta cuenta.
    public static func carpeta(soporte: URL, app: String) -> URL {
        soporte.appending(path: app, directoryHint: .isDirectory).appending(path: "Terminal", directoryHint: .isDirectory)
    }

    /// Una sesión que sigue en marcha, sin abrirla.
    public struct Viva: Sendable {
        public let sesion: SesionTerminal
        /// Dónde empezó su programa. Nada, si no ha contestado a tiempo.
        public let carpeta: URL?
        /// Lo que dice que está haciendo; nada si no lo dice.
        public let estado: EstadoPrograma?
        /// Se puede volver a ella. La que dejó abierta otra versión de Brida puede no entenderse con esta: sigue hasta que acaba su
        /// programa, y se puede terminar.
        public let seEntiende: Bool
    }

    /// Las que siguen en marcha, de la más antigua a la más nueva: para volver a dibujarlas al abrir Brida. No carga el motor.
    public static func vivas(en carpeta: URL, con ayudante: URL) async throws -> [Viva] {
        struct Dicha: Decodable { let nombre: String, carpeta: String?, estado: String, seEntiende: Bool }
        let (codigo, salida, error) = try await ejecutar(ayudante, ["--vivas", carpeta.path], entorno: [:])
        guard codigo == 0 else { throw Fallo(codigo, error) }
        return try JSONDecoder().decode([Dicha].self, from: Data(salida.utf8)).map {
            Viva(sesion: SesionTerminal(nombre: $0.nombre, en: carpeta), carpeta: $0.carpeta.map { URL(filePath: $0) },
                 estado: EstadoPrograma.leer($0.estado)?.estado, seEntiende: $0.seEntiende)
        }
    }

    /// Arranca el programa y devuelve si es nuevo. Si la sesión ya existe, no la toca: quien la abra encontrará lo que haya dentro, que
    /// puede ser otra orden. Con los colores de `aspecto` se contesta al programa que los pregunte antes de que haya una vista delante.
    @discardableResult
    public func arrancar(_ programa: Programa, historial: Int, aspecto: AspectoMotor, con ayudante: URL) async throws -> Bool {
        struct Orden: Encodable {
            let socket: String, carpeta: String, historial: Int, nativo: Bool, colores: [UInt8], programa: [String]
        }
        let orden = try JSONEncoder().encode(Orden(socket: socket.path, carpeta: programa.carpeta.path, historial: historial,
                                                   nativo: programa.nativo, colores: aspecto.paraElPrograma,
                                                   programa: programa.orden))
        let (codigo, _, error) = try await Self.ejecutar(ayudante, ["--abrir"], entorno: programa.entorno, entrada: orden)
        guard codigo == 0 || codigo == Self.yaEsta else { throw Fallo(codigo, error) }
        return codigo == 0
    }

    /// Acaba el programa y vuelve cuando ya no está; si no estaba, no hace nada. No carga el motor, y vale también para la sesión que
    /// dejó abierta otra versión de Brida, a la que no se puede volver. `aLaFuerza` no se lo pide a la sesión: la mata, con su programa y
    /// lo que él tuviera en marcha. Es para la que no contesta.
    public func terminar(con ayudante: URL, aLaFuerza: Bool = false) async throws {
        let (codigo, _, error) = try await Self.ejecutar(ayudante, [aLaFuerza ? "--matar" : "--terminar", socket.path], entorno: [:])
        guard codigo == 0 else { throw Fallo(codigo, error) }
    }

    /// Lanza el ayudante y espera a que acabe. Lo que escribe cabe de sobra en una tubería.
    private static func ejecutar(_ ayudante: URL, _ argumentos: [String], entorno: [String: String],
                                 entrada: Data? = nil) async throws -> (codigo: Int32, salida: String, error: String) {
        let proceso = Process()
        proceso.executableURL = ayudante
        proceso.arguments = argumentos
        proceso.environment = entorno
        let (salida, error) = (Pipe(), Pipe())
        proceso.standardOutput = salida
        proceso.standardError = error
        // Un socket, y no una tubería: por él sabe la sesión que quien le da la orden es Brida.
        let socket = try entrada.map { _ in try parDeSockets() }
        proceso.standardInput = socket?.suyo ?? FileHandle.nullDevice
        let codigo: Int32 = try await withCheckedThrowingContinuation { continuacion in
            proceso.terminationHandler = { continuacion.resume(returning: $0.terminationStatus) }
            do {
                try proceso.run()
            } catch {
                proceso.terminationHandler = nil
                return continuacion.resume(throwing: error)
            }
            guard let entrada, let socket else { return }
            // Aparte: un encargo largo no cabe de una vez, y el ayudante aún está arrancando.
            DispatchQueue.global(qos: .userInitiated).async { darOrden(entrada, por: socket) }
        }
        func texto(_ tuberia: Pipe) -> String {
            String(decoding: tuberia.fileHandleForReading.availableData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return (codigo, texto(salida), texto(error))
    }

    private static let largoDelReto = 16

    /// Devuelve al ayudante el número que manda al empezar, y detrás la orden: así sabe que la escribe quien él ha comprobado, y no
    /// alguien que la dejó escrita antes. Si acaba sin leerla, lo cuenta su código de salida.
    private static func darOrden(_ orden: Data, por socket: (mio: FileHandle, suyo: FileHandle)) {
        do {
            // Con el otro extremo abierto aquí, no se sabría que el ayudante se ha ido.
            try socket.suyo.close()
            guard let reto = try socket.mio.read(upToCount: largoDelReto), reto.count == largoDelReto else { return }
            try socket.mio.write(contentsOf: reto + orden)
            shutdown(socket.mio.fileDescriptor, SHUT_WR)
            // Abierto hasta que el ayudante lo suelte: tras la respuesta comprueba otra vez quién hay aquí.
            _ = try socket.mio.readToEnd()
        } catch {
            shutdown(socket.mio.fileDescriptor, SHUT_RDWR)
        }
    }

    private static func parDeSockets() throws -> (mio: FileHandle, suyo: FileHandle) {
        var extremos: [Int32] = [-1, -1]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &extremos) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        // Escribir a un ayudante que ya se ha ido es un error, no una señal que cierre Brida.
        var si: Int32 = 1
        setsockopt(extremos[0], SOL_SOCKET, SO_NOSIGPIPE, &si, socklen_t(MemoryLayout<Int32>.size))
        for extremo in extremos { _ = fcntl(extremo, F_SETFD, FD_CLOEXEC) }
        return (FileHandle(fileDescriptor: extremos[0], closeOnDealloc: true), FileHandle(fileDescriptor: extremos[1], closeOnDealloc: true))
    }
}
