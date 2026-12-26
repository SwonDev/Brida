//
//  FuenteAvisos.swift — lo que se mide para los avisos del Mac
//
//  La memoria sale de `ProcesosSistemaBarra` y la batería y el estado térmico, de las mismas fuentes que usa el
//  monitor. El disco se consulta en la carpeta personal con los valores del volumen: una lectura puntual, sin temporizador.
//

import Foundation

struct MemoriaAvisos: Equatable, Sendable {
    var presion: Int
    var usadaGib: Double
    var totalGib: Double
}

struct DiscoAvisos: Equatable, Sendable {
    var libreBytes: Int64
    var totalBytes: Int64

    var usadosBytes: Int64 { max(0, totalBytes - libreBytes) }
    var fraccionUsada: Double { totalBytes > 0 ? min(1, max(0, Double(usadosBytes) / Double(totalBytes))) : 0 }
}

struct MedidaAvisos: Equatable, Sendable {
    var memoria: MemoriaAvisos?
    var termico: ProcessInfo.ThermalState
    var bateria: BateriaMonitor?
    var disco: DiscoAvisos?
}

@MainActor
protocol FuenteAvisos: AnyObject {
    func medir() -> MedidaAvisos
}

@MainActor
final class FuenteAvisosSistema: FuenteAvisos {
    private let procesos = ProcesosSistemaBarra()
    private let carpetaPersonal: URL

    init(carpetaPersonal: URL = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)) {
        self.carpetaPersonal = carpetaPersonal
    }

    func medir() -> MedidaAvisos {
        let memoria = procesos.presion.flatMap { presion in
            procesos.memoriaUsadaGib.map { MemoriaAvisos(presion: presion, usadaGib: $0, totalGib: procesos.ramTotalGib) }
        }
        return MedidaAvisos(memoria: memoria, termico: ProcessInfo.processInfo.thermalState,
                            bateria: BateriaMonitor.leer(), disco: Self.disco(en: carpetaPersonal))
    }

    /// Lo que queda para quien usa el Mac, contando lo que macOS suelta solo en cuanto hace falta.
    static func disco(en carpeta: URL) -> DiscoAvisos? {
        let claves: Set<URLResourceKey> = [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey]
        guard let valores = try? carpeta.resourceValues(forKeys: claves), let total = valores.volumeTotalCapacity, total > 0 else { return nil }
        // En los discos que no son APFS la primera cifra es cero: sin la segunda, saldrían siempre llenos.
        let importante = valores.volumeAvailableCapacityForImportantUsage ?? 0
        guard let libre = importante > 0 ? importante : valores.volumeAvailableCapacity.map(Int64.init) else { return nil }
        return DiscoAvisos(libreBytes: min(Int64(total), libre), totalBytes: Int64(total))
    }
}
