//
//  OrdenSuelta.swift — una orden que se deja terminar pase lo que pase
//
//  Cortar a Homebrew a mitad de una instalación puede dejar una aplicación sin poner. Esta orden tiene su propio grupo de
//  procesos y escribe en un archivo sin nombre, no en una tubería: apagar la utilidad, cerrar la barra o que Brida se
//  actualice no la corta.
//

import Darwin
import Foundation

enum OrdenSuelta {
    /// Lo último que escribió, sin separar salida y errores. `nil` si no se pudo lanzar.
    static func correr(_ binario: URL, _ argumentos: [String], entorno: [String: String], limite: Int = 262_144) async -> (codigo: Int32, salida: String)? {
        var plantilla = Array((NSTemporaryDirectory() + "brida-orden.XXXXXX").utf8CString)
        let archivo = mkstemp(&plantilla)
        guard archivo >= 0 else { return nil }
        unlink(plantilla)
        defer { close(archivo) }
        guard let pid = lanzar(binario.path, argumentos, entorno, salida: archivo) else { return nil }
        let codigo = await withCheckedContinuation { continuacion in
            // Espera en su propio hilo: puede tardar lo que tarde una descarga grande.
            Thread.detachNewThread {
                var estado: Int32 = 0
                while waitpid(pid, &estado, 0) == -1, errno == EINTR {}
                continuacion.resume(returning: estado & 0x7F == 0 ? (estado >> 8) & 0xFF : 128 + (estado & 0x7F))
            }
        }
        let largo = lseek(archivo, 0, SEEK_END)
        var datos = [UInt8](repeating: 0, count: min(limite, Int(max(0, largo))))
        let leidos = pread(archivo, &datos, datos.count, max(0, largo - off_t(datos.count)))
        return (codigo, String(decoding: datos.prefix(max(0, leidos)), as: UTF8.self))
    }

    private static func lanzar(_ ruta: String, _ argumentos: [String], _ entorno: [String: String], salida: Int32) -> pid_t? {
        var atributos: posix_spawnattr_t?, acciones: posix_spawn_file_actions_t?
        guard posix_spawnattr_init(&atributos) == 0 else { return nil }
        defer { posix_spawnattr_destroy(&atributos) }
        guard posix_spawn_file_actions_init(&acciones) == 0 else { return nil }
        defer { posix_spawn_file_actions_destroy(&acciones) }
        var ninguna = sigset_t()
        sigemptyset(&ninguna)
        guard posix_spawnattr_setflags(&atributos, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGMASK)) == 0,
              posix_spawnattr_setpgroup(&atributos, 0) == 0, posix_spawnattr_setsigmask(&atributos, &ninguna) == 0,
              posix_spawn_file_actions_addopen(&acciones, STDIN_FILENO, "/dev/null", O_RDONLY, 0) == 0,
              posix_spawn_file_actions_adddup2(&acciones, salida, STDOUT_FILENO) == 0,
              posix_spawn_file_actions_adddup2(&acciones, salida, STDERR_FILENO) == 0 else { return nil }
        let argv = ([ruta] + argumentos).map { strdup($0) } + [nil], envp = entorno.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { (argv + envp).forEach { free($0) } }
        var pid: pid_t = 0
        return posix_spawn(&pid, ruta, &acciones, &atributos, argv, envp) == 0 ? pid : nil
    }
}
