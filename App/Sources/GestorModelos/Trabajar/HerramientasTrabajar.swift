//
//  HerramientasTrabajar.swift — por dónde llegan a Brida las sesiones de OMP que usan sus herramientas
//
//  Un socket en la carpeta de las sesiones, que es solo de esta cuenta. Cada sesión que se conecta recibe su propio servidor, igual
//  que el del Asistente y con los mismos permisos. Las sesiones siguen vivas sin Brida: al volver a abrirla, se conectan solas.
//

import Foundation
import GestorModelosCore
import os

/// Lo que OMP necesita para encontrarlas.
nonisolated struct EnlaceHerramientas: Equatable, Sendable {
    /// `brida_mcp/herramientas_omp.js`, dentro de la app.
    let programa: URL
    let socket: URL

    func entorno(sesion: UUID) -> [String: String] {
        ["BRIDA_HERRAMIENTAS": socket.path, "BRIDA_SESION": sesion.uuidString.lowercased(), "BRIDA_IDIOMA": IdiomaApp.codigoActivoEnProceso]
    }
}

@MainActor
final class HerramientasTrabajar {
    private nonisolated static let registro = Logger(subsystem: IdentidadBrida.aplicacion, category: "herramientas")
    /// La ruta de un socket no puede ser más larga (`sockaddr_un`).
    private nonisolated static let largoMaximo = 103
    /// Este agente lee los archivos de la persona y puede entrar en internet sin que Brida lo vea: para el servidor, la conversación ya ha
    /// leído de todo desde el principio, y cada cambio, y lo que salga del Mac, lo decide la persona. El servidor da por puestas las
    /// marcas de una carpeta que no está, y esta no la puede crear nadie; unas de verdad las podría borrar el agente.
    nonisolated static let marcas = "/dev/null/brida"
    /// Quién pide el permiso (`VARIABLE_SESION` en `brida_mcp/confirmaciones.py`).
    nonisolated static let variableSesion = "BRIDA_SESION_PERMISOS"
    /// El control del Mac se queda en el Asistente: se permite una vez y vale para todo lo que venga después, sin mirar quién lo pide.
    private nonisolated static let areaDelMac = "mac"

    let enlace: EnlaceHerramientas
    /// Con qué se lanza el servidor y se firma. Se pide al conectarse la primera sesión: mira el Llavero.
    private let confirmador: () -> ConfirmadorAccionAsistente?
    /// Pregunta a la persona en la pestaña de esa sesión.
    var preguntar: @MainActor (UUID, ConfirmacionPendienteAsistente, ConfirmadorAccionAsistente) async -> DecisionDePermiso = { _, _, _ in .imposible }
    private var escucha: (any DispatchSourceRead)?

    /// Nil si no se puede escuchar: entonces las sesiones se abren sin las herramientas de Brida.
    init?(programa: URL, carpeta: URL, confirmador: @escaping () -> ConfirmadorAccionAsistente?) {
        enlace = EnlaceHerramientas(programa: programa, socket: carpeta.appending(path: "brida"))
        self.confirmador = confirmador
        do {
            try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try escuchar()
        } catch {
            Self.registro.error("Sin herramientas en Trabajar: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    isolated deinit { escucha?.cancel() }

    private func escuchar() throws {
        let ruta = enlace.socket.path
        guard ruta.utf8.count <= Self.largoMaximo else { throw POSIXError(.ENAMETOOLONG) }
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC)
        _ = fcntl(descriptor, F_SETFL, O_NONBLOCK)
        // El de una Brida que ya se cerró.
        unlink(ruta)
        var direccion = sockaddr_un()
        direccion.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &direccion.sun_path) { $0.copyBytes(from: ruta.utf8) }
        let puesto = withUnsafePointer(to: &direccion) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard puesto == 0, chmod(ruta, 0o600) == 0, listen(descriptor, 16) == 0 else {
            let fallo = POSIXError(.init(rawValue: errno) ?? .EIO)
            close(descriptor)
            throw fallo
        }
        let fuente = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: .main)
        fuente.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                while let conexion = Self.aceptar(descriptor) { self?.recibir(conexion) }
            }
        }
        fuente.setCancelHandler { close(descriptor) }
        fuente.resume()
        escucha = fuente
    }

    private nonisolated static func aceptar(_ descriptor: Int32) -> FileHandle? {
        let conexion = accept(descriptor, nil, nil)
        guard conexion >= 0 else { return nil }
        var (uid, gid): (uid_t, gid_t) = (0, 0)
        guard getpeereid(conexion, &uid, &gid) == 0, uid == getuid() else {
            close(conexion)
            return aceptar(descriptor)
        }
        _ = fcntl(conexion, F_SETFD, FD_CLOEXEC)
        _ = fcntl(conexion, F_SETFL, fcntl(conexion, F_GETFL) & ~O_NONBLOCK)
        // Escribir a una sesión que ya se ha ido es un error, no una señal que cierre Brida.
        var si: Int32 = 1
        setsockopt(conexion, SOL_SOCKET, SO_NOSIGPIPE, &si, socklen_t(MemoryLayout<Int32>.size))
        return FileHandle(fileDescriptor: conexion, closeOnDealloc: true)
    }

    private func recibir(_ conexion: FileHandle) {
        guard let confirmador = confirmador() else { return Self.registro.error("No hay servidor de herramientas o no se puede firmar") }
        let servidor = Self.servidor(confirmador.servidor)
        let preguntar = preguntar
        Task {
            do {
                try await Self.atender(conexion, servidor) { sesion, confirmacion in await preguntar(sesion, confirmacion, confirmador) }
            } catch {
                Self.registro.error("Se corta una sesión de herramientas: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    private nonisolated static func mandar(_ datos: Data, a destino: FileHandle) {
        do {
            try destino.write(contentsOf: datos)
        } catch {
            // El otro se ha ido: lo cuenta su lectura, que se acaba.
            registro.debug("No llega un mensaje: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// El del Asistente, con lo que cambia para un agente con terminal. Cada uno pide por su cuenta: su tarjeta no estorba a la de otra
    /// sesión ni a la del Asistente, y la que dejara a medias una Brida que se cerró no estorba a la siguiente.
    static func servidor(_ base: ServidorMCPBrida) -> ServidorMCPBrida {
        let sinMac = base.conHerramientasPersona(CatalogoHerramientasBrida.todas.filter { $0.area != areaDelMac }.map(\.nombre))
        return ServidorMCPBrida(python: sinMac.python, carpetaPaquete: sinMac.carpetaPaquete,
                                entorno: sinMac.entorno.merging([MarcaSesionAsistente.variable: marcas,
                                                                 variableSesion: UUID().uuidString]) { $1 })
    }

    /// Hasta que la sesión cuelga o el servidor acaba.
    @concurrent
    private nonisolated static func atender(_ conexion: FileHandle, _ servidor: ServidorMCPBrida,
                                            preguntar: @escaping @Sendable (UUID, ConfirmacionPendienteAsistente) async -> DecisionDePermiso) async throws {
        let agente = FileHandle(fileDescriptor: fcntl(conexion.fileDescriptor, F_DUPFD_CLOEXEC, 0), closeOnDealloc: true)
        let suyas = try LectorLineasProceso(salida: conexion)
        var lineas = suyas.lineas.makeAsyncIterator()
        defer { suyas.cancelar() }
        guard let saludo = try await lineas.next().flatMap(MensajeHerramientas.leer),
              let sesion = (saludo["sesion"] as? String).flatMap(UUID.init(uuidString:)) else { return }

        let proceso = Process(), entrada = Pipe(), salida = Pipe()
        entrada.fileHandleForWriting.evitarSIGPIPE()
        proceso.executableURL = URL(filePath: servidor.python)
        proceso.arguments = ["-B", "-m", "brida_mcp"]
        proceso.currentDirectoryURL = URL(filePath: servidor.carpetaPaquete, directoryHint: .isDirectory)
        proceso.environment = servidor.entorno
        proceso.standardInput = entrada
        proceso.standardOutput = salida
        proceso.standardError = FileHandle.nullDevice
        try proceso.run()
        let respuestas = try LectorLineasProceso(salida: salida.fileHandleForReading)
        let paso = ConexionHerramientas(alAgente: { mandar($0, a: agente) },
                                        alServidor: { [alServidor = entrada.fileHandleForWriting] in mandar($0, a: alServidor) },
                                        preguntar: { await preguntar(sesion, $0) })
        let vuelta = Task {
            for try await linea in respuestas.lineas { await paso.delServidor(linea) }
            shutdown(agente.fileDescriptor, SHUT_RDWR)
        }
        defer {
            respuestas.cancelar()
            vuelta.cancel()
            if proceso.isRunning { proceso.terminate() }
        }
        do {
            while let linea = try await lineas.next() { await paso.delAgente(linea) }
        } catch {
            await paso.cerrar()
            throw error
        }
        await paso.cerrar()
    }
}
