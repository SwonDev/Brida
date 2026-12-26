//
//  ConexionesHeredadas.swift — los sockets que Brida recibe ya abiertos de quien la lanza
//

import Foundation

/// Brida no usa ninguna conexión que no haya abierto ella.
///
/// Las sesiones del terminal reconocen a Brida preguntando a macOS qué programa usó por última vez el otro lado de un socket. Quien
/// lanzara Brida con el suyo puesto de entrada, de salida o en cualquier otro número, y le hiciera leer o escribir en él, podría pasar
/// por ella.
public nonisolated enum ConexionesHeredadas {
    /// Se llama al arrancar, antes que nada: después ya hay conexiones propias.
    public static func soltar() { soltar(abiertos()) }

    /// En su sitio queda `/dev/null`: así nadie reutiliza el número creyendo que es la salida.
    static func soltar(_ descriptores: [Int32]) {
        let prestados = descriptores.filter { !esUnPar($0) }
        guard !prestados.isEmpty else { return }
        let nada = open("/dev/null", O_RDWR | O_CLOEXEC)
        for descriptor in prestados where nada < 0 || dup2(nada, descriptor) < 0 { close(descriptor) }
        if nada >= 0 { close(nada) }
    }

    /// Un par de sockets, como los que Node y Bun ponen de entrada y salida a lo que lanzan: conectado y sin nombre al otro lado. Una
    /// conexión con un servicio tiene la ruta en la que escucha, y uno aún sin conectar lo puede conectar después quien lo presta.
    private static func esUnPar(_ descriptor: Int32) -> Bool {
        var otro = sockaddr_un()
        var largo = socklen_t(MemoryLayout<sockaddr_un>.size)
        let bien = withUnsafeMutablePointer(to: &otro) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getpeername(descriptor, $0, &largo) }
        }
        return bien == 0 && otro.sun_family == sa_family_t(AF_UNIX) && otro.sun_path.0 == 0
    }

    private static func abiertos() -> [Int32] {
        let cada = MemoryLayout<proc_fdinfo>.stride
        let hueco = Int(proc_pidinfo(getpid(), PROC_PIDLISTFDS, 0, nil, 0)) / cada
        guard hueco > 0 else { return [] }
        var lista = [proc_fdinfo](repeating: proc_fdinfo(), count: hueco)
        let escrito = Int(proc_pidinfo(getpid(), PROC_PIDLISTFDS, 0, &lista, Int32(hueco * cada))) / cada
        return lista.prefix(max(0, escrito)).filter { $0.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) }.map(\.proc_fd)
    }
}
