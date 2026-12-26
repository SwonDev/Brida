//
//  ConsumoProgramas.swift — qué programas gastan más procesador, memoria o energía
//
//  Se agrupan como en la vista de modelos: Safari con todas sus páginas. macOS solo deja leer los procesos de tu cuenta, así
//  que los del sistema no salen. Recorre todos los procesos, y por eso solo se hace con el monitor abierto.
//

import Darwin
import Foundation

enum GastoMonitor: String, CaseIterable, Sendable {
    case procesador
    case memoria
    /// Solo la del procesador: macOS no da la de la gráfica por programa.
    case energia
}

struct ConsumoPrograma: Identifiable, Equatable, Sendable {
    let nombre: String
    let ruta: String
    /// Procesador: de 0 a 1 de todo el Mac. Memoria: bytes. Energía: vatios.
    let valor: Double
    var id: String { nombre }
}

/// Lo gastado por cada proceso desde que se abrió.
struct GastoProceso: Equatable, Sendable {
    var nanosegundos: UInt64
    var nanojulios: UInt64
    var bytes: UInt64
    /// Un PID se puede reutilizar: solo se resta del mismo proceso.
    var inicio: UInt64
}

struct FotoProcesos: Sendable {
    var instante: TimeInterval
    var gastos: [Int32: GastoProceso]
}

protocol FuenteProgramas: Sendable {
    func foto() -> FotoProcesos
    func mayores(_ pesos: [Int32: UInt64], cuantos: Int) -> [ProgramaRepartido]
}

struct FuenteProgramasSistema: FuenteProgramas {
    private let procesos = ProcesosSistemaBarra()

    func foto() -> FotoProcesos {
        var gastos: [Int32: GastoProceso] = [:]
        for pid in procesos.todosLosPids() where pid > 0 {
            if let gasto = Self.gasto(pid) { gastos[pid] = gasto }
        }
        return FotoProcesos(instante: ProcessInfo.processInfo.systemUptime, gastos: gastos)
    }

    func mayores(_ pesos: [Int32: UInt64], cuantos: Int) -> [ProgramaRepartido] { procesos.reparto(pesos, cuantos: cuantos) }

    /// Los tiempos vienen en la unidad del reloj del procesador, que en Apple Silicon no es el nanosegundo.
    private static let reloj: mach_timebase_info_data_t = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return info
    }()

    private static func gasto(_ pid: Int32) -> GastoProceso? {
        var info = rusage_info_v6()
        let codigo = withUnsafeMutablePointer(to: &info) { puntero in
            puntero.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V6, $0) }
        }
        guard codigo == 0, reloj.denom > 0 else { return nil }
        let tiempo = Double(info.ri_user_time + info.ri_system_time) * Double(reloj.numer) / Double(reloj.denom)
        return GastoProceso(nanosegundos: UInt64(tiempo), nanojulios: info.ri_energy_nj, bytes: info.ri_phys_footprint,
                            inicio: info.ri_proc_start_abstime)
    }
}

enum RepartoGasto {
    static let cuantos = 5

    /// Lo que gastó cada proceso entre dos fotos. La memoria no se resta: es la de ahora.
    static func pesos(_ gasto: GastoMonitor, de antes: FotoProcesos, a ahora: FotoProcesos) -> [Int32: UInt64] {
        ahora.gastos.reduce(into: [:]) { pesos, par in
            let (pid, nuevo) = par
            guard gasto != .memoria else { return pesos[pid] = nuevo.bytes }
            guard let viejo = antes.gastos[pid], viejo.inicio == nuevo.inicio else { return }
            let (a, b) = gasto == .procesador ? (viejo.nanosegundos, nuevo.nanosegundos) : (viejo.nanojulios, nuevo.nanojulios)
            if b > a { pesos[pid] = b - a }
        }
    }

    /// De un total entre dos fotos a la cifra que se enseña.
    static func valor(_ peso: UInt64, _ gasto: GastoMonitor, segundos: Double, nucleos: Int) -> Double {
        switch gasto {
        case .memoria: Double(peso)
        case .energia: segundos > 0 ? Double(peso) / 1_000_000_000 / segundos : 0
        case .procesador: segundos > 0 ? min(1, Double(peso) / 1_000_000_000 / segundos / Double(max(1, nucleos))) : 0
        }
    }

    static func consumos(_ gasto: GastoMonitor, de antes: FotoProcesos, a ahora: FotoProcesos, fuente: any FuenteProgramas,
                         nucleos: Int) -> [ConsumoPrograma] {
        let segundos = ahora.instante - antes.instante
        return fuente.mayores(pesos(gasto, de: antes, a: ahora), cuantos: cuantos).map {
            ConsumoPrograma(nombre: $0.nombre, ruta: $0.ruta, valor: valor($0.peso, gasto, segundos: segundos, nucleos: nucleos))
        }
    }
}
