//
//  FuenteMonitor.swift — de dónde salen las cifras
//
//  Mach, `sysctl` e IOKit, sin lanzar procesos ni pedir permisos. El uso de la gráfica es la única clave que Apple no
//  documenta: se lee del registro público de IOKit y, si un día falta, esa fila desaparece y lo demás sigue.
//

import Darwin
import Foundation
import IOKit
import IOKit.storage

protocol FuenteMonitor: Sendable {
    func contadores() -> ContadoresMonitor
    func encendidoDesde() -> Date?
}

struct FuenteMonitorSistema: FuenteMonitor {
    func contadores() -> ContadoresMonitor {
        ContadoresMonitor(instante: ProcessInfo.processInfo.systemUptime, procesador: procesador(), grafica: grafica(),
                          memoria: memoria(), red: red(), disco: disco())
    }

    /// Un derecho del núcleo por proceso: pedirlo en cada lectura dejaría uno más cada vez.
    private static let mac = mach_host_self()

    private func procesador() -> ContadoresMonitor.Procesador? {
        var nucleos: natural_t = 0
        var datos: processor_info_array_t?
        var cuantos: mach_msg_type_number_t = 0
        guard host_processor_info(Self.mac, PROCESSOR_CPU_LOAD_INFO, &nucleos, &datos, &cuantos) == KERN_SUCCESS, let datos else { return nil }
        defer {
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: datos), vm_size_t(Int(cuantos) * MemoryLayout<integer_t>.stride))
        }
        var suma = ContadoresMonitor.Procesador(programas: 0, sistema: 0, libre: 0)
        for nucleo in 0..<Int(nucleos) {
            func ticks(_ estado: Int32) -> UInt64 { UInt64(UInt32(bitPattern: datos[nucleo * Int(CPU_STATE_MAX) + Int(estado)])) }
            suma.programas += ticks(CPU_STATE_USER) + ticks(CPU_STATE_NICE)
            suma.sistema += ticks(CPU_STATE_SYSTEM)
            suma.libre += ticks(CPU_STATE_IDLE)
        }
        return suma
    }

    private func memoria() -> MemoriaMonitor? {
        var datos = vm_statistics64()
        var cuantos = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.stride / MemoryLayout<integer_t>.stride)
        let codigo = withUnsafeMutablePointer(to: &datos) { puntero in
            puntero.withMemoryRebound(to: integer_t.self, capacity: Int(cuantos)) { host_statistics64(Self.mac, HOST_VM_INFO64, $0, &cuantos) }
        }
        guard codigo == KERN_SUCCESS else { return nil }
        let pagina = UInt64(getpagesize()), purgable = UInt64(datos.purgeable_count), internas = UInt64(datos.internal_page_count)
        let procesos = ProcesosSistemaBarra()
        return MemoriaMonitor(
            apps: (internas - min(internas, purgable)) * pagina, fija: UInt64(datos.wire_count) * pagina,
            comprimida: UInt64(datos.compressor_page_count) * pagina, cache: (UInt64(datos.external_page_count) + purgable) * pagina,
            total: ProcessInfo.processInfo.physicalMemory, swap: procesos.swapUsadaGib.map { UInt64($0 * 1_073_741_824) },
            presion: procesos.presion)
    }

    /// Las redes de verdad (`en0`, `en1`…). El túnel de una VPN repite lo que ya pasó por ellas. Por `IFMIB_IFDATA`, como
    /// `netstat`: los contadores de `NET_RT_IFLIST2` vuelven a cero cada 4 GiB, medio minuto en una red rápida.
    private func red() -> ContadoresMonitor.Trafico? {
        var cuantas: Int32 = 0
        var tamano = MemoryLayout<Int32>.size
        guard sysctlbyname("net.link.generic.system.ifcount", &cuantas, &tamano, nil, 0) == 0, cuantas > 0 else { return nil }
        var suma = ContadoresMonitor.Trafico(entra: 0, sale: 0)
        for indice in 1...cuantas {
            var consulta: [Int32] = [CTL_NET, PF_LINK, NETLINK_GENERIC, IFMIB_IFDATA, indice, IFDATA_GENERAL]
            var datos = ifmibdata()
            var largo = MemoryLayout<ifmibdata>.size
            guard sysctl(&consulta, 6, &datos, &largo, nil, 0) == 0,
                  withUnsafeBytes(of: &datos.ifmd_name, { $0.starts(with: "en".utf8) }) else { continue }
            suma.entra += datos.ifmd_data.ifi_ibytes
            suma.sale += datos.ifmd_data.ifi_obytes
        }
        return suma
    }

    /// Los discos de verdad. Una imagen montada (`.dmg`) repite lo que ya pasa por el disco donde está guardada.
    private func disco() -> ContadoresMonitor.Trafico? {
        var suma: ContadoresMonitor.Trafico?
        Self.servicios(kIOBlockStorageDriverClass) { servicio in
            guard !Self.esImagen(servicio), let datos = Self.propiedad(servicio, kIOBlockStorageDriverStatisticsKey) else { return }
            func bytes(_ clave: String) -> UInt64 { (datos[clave] as? NSNumber)?.uint64Value ?? 0 }
            suma = ContadoresMonitor.Trafico(entra: (suma?.entra ?? 0) + bytes(kIOBlockStorageDriverStatisticsBytesReadKey),
                                             sale: (suma?.sale ?? 0) + bytes(kIOBlockStorageDriverStatisticsBytesWrittenKey))
        }
        return suma
    }

    private static func esImagen(_ servicio: io_registry_entry_t) -> Bool {
        let conexion = IORegistryEntrySearchCFProperty(servicio, kIOServicePlane, kIOPropertyProtocolCharacteristicsKey as CFString, kCFAllocatorDefault,
                                                       IOOptionBits(kIORegistryIterateParents | kIORegistryIterateRecursively)) as? [String: Any]
        return conexion?[kIOPropertyPhysicalInterconnectTypeKey] as? String == kIOPropertyPhysicalInterconnectTypeVirtual
    }

    private func grafica() -> Double? {
        var mayor: Double?
        Self.servicios("IOAccelerator") { servicio in
            guard let uso = Self.propiedad(servicio, "PerformanceStatistics")?["Device Utilization %"] as? NSNumber else { return }
            mayor = max(mayor ?? 0, min(1, uso.doubleValue / 100))
        }
        return mayor
    }

    private static func servicios(_ clase: String, _ cada: (io_registry_entry_t) -> Void) {
        var iterador = io_iterator_t()
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(clase), &iterador) == KERN_SUCCESS else { return }
        defer { IOObjectRelease(iterador) }
        while case let servicio = IOIteratorNext(iterador), servicio != 0 {
            cada(servicio)
            IOObjectRelease(servicio)
        }
    }

    private static func propiedad(_ servicio: io_registry_entry_t, _ clave: String) -> [String: Any]? {
        IORegistryEntryCreateCFProperty(servicio, clave as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? [String: Any]
    }

    func encendidoDesde() -> Date? {
        var arranque = timeval()
        var tamano = MemoryLayout<timeval>.size
        guard sysctlbyname("kern.boottime", &arranque, &tamano, nil, 0) == 0, arranque.tv_sec > 0 else { return nil }
        return Date(timeIntervalSince1970: Double(arranque.tv_sec))
    }
}
