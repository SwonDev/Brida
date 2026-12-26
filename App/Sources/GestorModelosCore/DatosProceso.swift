//
//  DatosProceso.swift — cuándo arrancó un proceso y qué ejecuta, según el kernel
//
//  Vale para cualquier proceso de la cuenta, lo lance quien lo lance.
//

import Darwin
import Foundation

public enum DatosProceso {
    /// Incluye dyld y la carga de bibliotecas. `nil` si el proceso ya no existe o no se deja leer.
    public static func inicio(_ pid: pid_t) -> Date? {
        var info = kinfo_proc()
        var tamano = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, u_int(mib.count), &info, &tamano, nil, 0) == 0, tamano > 0 else { return nil }
        let instante = info.kp_proc.p_starttime
        guard instante.tv_sec > 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(instante.tv_sec) + TimeInterval(instante.tv_usec) / 1_000_000)
    }

    /// Qué archivo ejecuta, aunque después se haya movido, borrado o sustituido por otro en la misma ruta: la ruta que da el
    /// kernel no distingue lo último. `nil` si ya no existe o no se deja leer.
    public static func ejecutable(_ pid: pid_t) -> IdentidadArchivo? {
        var info = proc_regionwithpathinfo()
        let tamano = Int32(MemoryLayout<proc_regionwithpathinfo>.size)
        // La primera región con archivo de un proceso es la de su ejecutable.
        guard proc_pidinfo(pid, PROC_PIDREGIONPATHINFO, 0, &info, tamano) == tamano else { return nil }
        let estado = info.prp_vip.vip_vi.vi_stat
        guard estado.vst_ino != 0 else { return nil }
        return IdentidadArchivo(disco: UInt64(estado.vst_dev), inodo: estado.vst_ino)
    }
}

/// Un archivo concreto del disco, se llame como se llame.
public struct IdentidadArchivo: Equatable, Sendable {
    public let disco: UInt64
    public let inodo: UInt64

    public init(disco: UInt64, inodo: UInt64) {
        self.disco = disco
        self.inodo = inodo
    }

    /// `nil` si no hay nada en esa ruta.
    public init?(_ url: URL) {
        var estado = stat()
        guard stat(url.path, &estado) == 0 else { return nil }
        self.init(disco: UInt64(UInt32(bitPattern: estado.st_dev)), inodo: estado.st_ino)
    }
}
