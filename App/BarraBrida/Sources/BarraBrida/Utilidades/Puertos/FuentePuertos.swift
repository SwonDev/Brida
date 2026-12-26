//
//  FuentePuertos.swift — quién escucha en cada puerto TCP
//
//  Una lectura puntual con libproc: se recorren los procesos, se miran sus sockets y se quedan los que están
//  escuchando. No se lanza ningún proceso ni se conecta a ningún puerto.
//

import Darwin
import Foundation

struct EscuchaPuerto: Equatable, Sendable, Identifiable {
    let puerto: Int
    let pid: Int32
    let nombre: String
    let ruta: String
    /// Dirección de escucha; «*» cuando vale para todas las interfaces.
    let direccion: String
    let uid: UInt32
    /// Cuándo empezó: con el PID, dice que sigue siendo el mismo programa.
    let inicio: Int64?
    /// Quién lo arrancó, y quién arrancó a ese.
    var ascendientes: [Int32] = []

    var id: String { "\(puerto):\(pid):\(inicio ?? -1)" }
    var esTodas: Bool { direccion == "*" }

    /// El mismo proceso y el mismo programa. Sin saber cuándo empezó no se puede afirmar.
    func esElMismo(que otra: EscuchaPuerto) -> Bool {
        pid == otra.pid && inicio != nil && inicio == otra.inicio && ruta == otra.ruta && uid == otra.uid
    }

    /// Cuánto se expone, de menos a más: solo este Mac, una de sus redes o todas.
    fileprivate var exposicion: Int { esTodas ? 2 : ["127.", "::1"].contains { direccionLegible.hasPrefix($0) } ? 0 : 1 }

    var direccionLegible: String {
        if esTodas { return "*" }
        if direccion.hasPrefix("::ffff:") { return String(direccion.dropFirst(7)) }
        return direccion
    }
}

protocol FuentePuertos: Sendable {
    func leer() -> [EscuchaPuerto]
    /// Qué programa es ahora ese PID, con independencia de los puertos. `nil` si ya no está.
    func programa(_ pid: Int32) -> EscuchaPuerto?
}

struct EscaneoPuertos: FuentePuertos {
    func leer() -> [EscuchaPuerto] {
        let procesos = ProcesosSistemaBarra()
        var porClave: [String: EscuchaPuerto] = [:]
        for pid in Self.pids() where pid > 0 {
            var programa: EscuchaPuerto?
            for socket in Self.sockets(pid) {
                guard socket.soi_protocol == IPPROTO_TCP, socket.soi_kind == SOCKINFO_TCP else { continue }
                let tcp = socket.soi_proto.pri_tcp
                guard tcp.tcpsi_state == TSI_S_LISTEN else { continue }
                let puerto = Int(UInt16(bigEndian: UInt16(truncatingIfNeeded: tcp.tcpsi_ini.insi_lport)))
                guard (1...65_535).contains(puerto) else { continue }
                let base = programa ?? Self.programa(pid, procesos: procesos)
                programa = base
                let nueva = EscuchaPuerto(puerto: puerto, pid: pid, nombre: base.nombre, ruta: base.ruta, direccion: Self.direccion(tcp.tcpsi_ini),
                                          uid: base.uid, inicio: base.inicio, ascendientes: base.ascendientes)
                let clave = "\(puerto):\(pid)"
                if let anterior = porClave[clave] {
                    // En varias direcciones a la vez se enseña la más expuesta: callarla diría que solo escucha en este Mac.
                    if nueva.exposicion > anterior.exposicion { porClave[clave] = nueva }
                } else {
                    porClave[clave] = nueva
                }
            }
        }
        return Array(porClave.values)
    }

    func programa(_ pid: Int32) -> EscuchaPuerto? {
        Self.datos(pid) == nil ? nil : Self.programa(pid, procesos: ProcesosSistemaBarra())
    }

    private static func programa(_ pid: Int32, procesos: ProcesosSistemaBarra) -> EscuchaPuerto {
        // Un programa actualizado mientras funciona ya no tiene ruta: escucha igual y sale sin identificar.
        let ruta = ruta(pid) ?? "", propios = datos(pid)
        var ascendientes: [Int32] = []
        var padre = propios.map { Int32(bitPattern: $0.pbi_ppid) } ?? 0
        while padre > 1, ascendientes.count < 32, !ascendientes.contains(padre) {
            ascendientes.append(padre)
            padre = datos(padre).map { Int32(bitPattern: $0.pbi_ppid) } ?? 0
        }
        return EscuchaPuerto(puerto: 0, pid: pid, nombre: nombre(pid: pid, ruta: ruta), ruta: ruta, direccion: "", uid: propios?.pbi_uid ?? .max,
                             inicio: procesos.inicio(pid), ascendientes: ascendientes)
    }

    private static func pids() -> [Int32] {
        let cuantos = proc_listallpids(nil, 0)
        guard cuantos > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(cuantos) + 64)
        let escritos = pids.withUnsafeMutableBytes { buffer in
            proc_listallpids(buffer.baseAddress, Int32(buffer.count))
        }
        guard escritos > 0 else { return [] }
        return Array(pids.prefix(Int(escritos)))
    }

    private static func ruta(_ pid: Int32) -> String? {
        var ruta = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let largo = proc_pidpath(pid, &ruta, UInt32(ruta.count))
        guard largo > 0 else { return nil }
        return String(decoding: ruta.prefix(Int(largo)), as: UTF8.self)
    }

    /// Texto C terminado en cero, sin pasar por el inicializador obsoleto de macOS 27.
    private static func texto(_ bytes: [CChar]) -> String {
        String(decoding: bytes.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    private static func nombre(pid: Int32, ruta: String) -> String {
        let base = (ruta as NSString).lastPathComponent
        if !base.isEmpty { return base }
        var buffer = [CChar](repeating: 0, count: 128)
        let largo = proc_name(pid, &buffer, UInt32(buffer.count))
        guard largo > 0 else { return "—" }
        return String(decoding: buffer.prefix(Int(largo)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    private static func datos(_ pid: Int32) -> proc_bsdinfo? {
        var info = proc_bsdinfo()
        let largo = Int32(MemoryLayout<proc_bsdinfo>.stride)
        return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, largo) == largo ? info : nil
    }

    private static func sockets(_ pid: Int32) -> [socket_info] {
        var capacidad = 256
        while capacidad <= 65_536 {
            var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: capacidad)
            let bytes = Int32(fds.count * MemoryLayout<proc_fdinfo>.stride)
            let escritos = fds.withUnsafeMutableBytes { buffer in
                proc_pidinfo(pid, PROC_PIDLISTFDS, 0, buffer.baseAddress, bytes)
            }
            guard escritos > 0 else { return [] }
            let cuenta = Int(escritos) / MemoryLayout<proc_fdinfo>.stride
            var abiertos: [socket_info] = []
            for indice in 0..<cuenta {
                let fd = fds[indice].proc_fd
                var info = socket_fdinfo()
                let leidos = withUnsafeMutablePointer(to: &info) { puntero in
                    proc_pidfdinfo(pid, fd, PROC_PIDFDSOCKETINFO, puntero, Int32(MemoryLayout<socket_fdinfo>.stride))
                }
                guard leidos == Int32(MemoryLayout<socket_fdinfo>.stride) else { continue }
                abiertos.append(info.psi)
            }
            if cuenta < capacidad { return abiertos }
            capacidad *= 2
        }
        return []
    }

    private static func direccion(_ ini: in_sockinfo) -> String {
        let banderas = Int32(ini.insi_vflag)
        if banderas & INI_IPV4 != 0 {
            var direccion = ini.insi_laddr.ina_46.i46a_addr4
            var texto = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            if inet_ntop(AF_INET, &direccion, &texto, socklen_t(texto.count)) != nil {
                let leida = Self.texto(texto)
                return leida == "0.0.0.0" ? "*" : leida
            }
        } else if banderas & INI_IPV6 != 0 {
            var direccion = ini.insi_laddr.ina_6
            var texto = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
            if inet_ntop(AF_INET6, &direccion, &texto, socklen_t(texto.count)) != nil {
                let leida = Self.texto(texto)
                return leida == "::" ? "*" : leida
            }
        }
        return "*"
    }
}
