//  EscritorStdin.swift — vuelca el JSON de `motores` a la tubería stdin del Process. El
//  secreto nunca toca disco: se escribe a la Pipe y se cierra el extremo de escritura para que
//  el hijo reciba EOF.
//
//  Un único dueño del extremo de escritura. Antes lo cerraban a la vez la tarea de escritura y
//  `ProcesoControl.cerrar()`, y `FileHandle.write(contentsOf:)` contra un hijo ya muerto
//  terminaba la app (SIGPIPE) o lanzaba una excepción de Objective-C que ningún `catch` atrapa
//  (`NSFileHandleOperationException`, visto en la E2E de la ranura 5). Ahora:
//  - el descriptor se lee una sola vez, antes de que nadie pueda cerrarlo;
//  - la escritura es POSIX, sin SIGPIPE (`F_SETNOSIGPIPE`) y sin bloquear (`O_NONBLOCK`);
//  - escribir y cerrar comparten un cerrojo, así que el descriptor nunca se cierra con una
//    escritura en curso ni se reutiliza por otro archivo mientras se escribe;
//  - `cerrar()` es idempotente y se puede llamar desde cualquier hilo.

import Foundation

extension FileHandle {
    /// Con el lector ya cerrado, escribir lanza EPIPE en vez de terminar la app con SIGPIPE.
    /// Todo extremo de escritura hacia otro proceso lo necesita: el hijo puede morir en cualquier momento.
    public func evitarSIGPIPE() {
        _ = fcntl(fileDescriptor, F_SETNOSIGPIPE, 1)
    }
}

public final class EscritorStdin: @unchecked Sendable {
    private let tuberia: Pipe
    private let datos: Data
    private let descriptor: Int32
    private let cerrojo = NSLock()
    private var cerrado = false

    public init(tuberia: Pipe, datos: Data) {
        self.tuberia = tuberia
        self.datos = datos
        // Se lee aquí, una vez: pedir `fileDescriptor` a un FileHandle ya cerrado lanza una excepción de ObjC.
        descriptor = tuberia.fileHandleForWriting.fileDescriptor
        tuberia.fileHandleForWriting.evitarSIGPIPE()
        let banderas = fcntl(descriptor, F_GETFL)
        if banderas >= 0 { _ = fcntl(descriptor, F_SETFL, banderas | O_NONBLOCK) }
    }

    /// Escribe en segundo plano; `alCerrar` permite al propietario soltar su referencia.
    public func escribir(alCerrar: @escaping @Sendable () -> Void) {
        Task.detached(priority: .utility) { [self] in
            volcar()
            cerrar()
            alCerrar()
        }
    }

    /// Cierra el extremo de escritura una sola vez. El hijo recibe EOF; una escritura pendiente se abandona.
    public func cerrar() {
        cerrojo.lock()
        defer { cerrojo.unlock() }
        guard !cerrado else { return }
        cerrado = true
        try? tuberia.fileHandleForWriting.close()
    }

    /// Escribe todo `datos` mientras el extremo siga abierto. EPIPE (el hijo murió antes de leer),
    /// cualquier otro error o un cierre concurrente terminan en silencio: cerrar la tubería basta.
    private func volcar() {
        var escritos = 0
        let total = datos.count
        while escritos < total {
            cerrojo.lock()
            if cerrado { cerrojo.unlock(); return }
            let resultado = datos.withUnsafeBytes { bytes -> Int in
                write(descriptor, bytes.baseAddress! + escritos, total - escritos)
            }
            let codigo = errno
            cerrojo.unlock()
            if resultado > 0 {
                escritos += resultado
            } else if resultado < 0 && (codigo == EAGAIN || codigo == EINTR) {
                // La tubería está llena: el hijo aún no leyó. Sin el cerrojo, `cerrar()` puede entrar.
                usleep(2_000)
            } else {
                return
            }
        }
    }
}
