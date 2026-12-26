import Darwin
import Foundation

/// Hardware del Mac que ejecuta Brida, leído con sysctl. Cada campo es opcional: un valor
/// que el sistema no expone queda en nil y nunca se inventa.
public struct HardwareLocal: Equatable, Sendable {
    public let chip: String?
    public let ramGib: Double?
    public let nucleosRendimiento: Int?
    public let nucleosEficiencia: Int?

    public init(chip: String?, ramGib: Double?, nucleosRendimiento: Int?, nucleosEficiencia: Int?) {
        self.chip = chip
        self.ramGib = ramGib
        self.nucleosRendimiento = nucleosRendimiento
        self.nucleosEficiencia = nucleosEficiencia
    }

    /// Núcleos físicos sumando rendimiento y eficiencia; nil si el sistema no los declara.
    public var nucleosTotales: Int? {
        let partes = [nucleosRendimiento, nucleosEficiencia].compactMap { $0 }
        return partes.isEmpty ? nil : partes.reduce(0, +)
    }
}

/// Origen de las claves sysctl. La app usa `SysctlSistema`; las pruebas, una fuente falsa.
public protocol FuenteSysctl: Sendable {
    func cadena(_ clave: String) -> String?
    func entero(_ clave: String) -> Int64?
}

public struct SysctlSistema: FuenteSysctl {
    public init() {}

    public func cadena(_ clave: String) -> String? {
        var tamano = 0
        guard sysctlbyname(clave, nil, &tamano, nil, 0) == 0, tamano > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: tamano)
        guard sysctlbyname(clave, &buffer, &tamano, nil, 0) == 0 else { return nil }
        let texto = String(cString: buffer).trimmingCharacters(in: .whitespacesAndNewlines)
        return texto.isEmpty ? nil : texto
    }

    public func entero(_ clave: String) -> Int64? {
        // El buffer de 64 bits sirve también para valores de 32 bits: sysctl escribe solo lo que devuelve el kernel.
        var valor: Int64 = 0
        var tamano = MemoryLayout<Int64>.size
        guard sysctlbyname(clave, &valor, &tamano, nil, 0) == 0 else { return nil }
        return valor
    }
}

public enum SondeoHardware {
    /// Sondeo con sysctl: chip (marca de la CPU), memoria y núcleos de rendimiento y eficiencia.
    /// Devuelve nil si no se obtiene ningún dato.
    public static func leer(_ fuente: FuenteSysctl = SysctlSistema()) -> HardwareLocal? {
        let chip = fuente.cadena("machdep.cpu.brand_string")
        let ramGib = fuente.entero("hw.memsize").map { Double($0) / 1_073_741_824 }
        let rendimiento = fuente.entero("hw.perflevel0.physicalcpu").map { Int($0) }
        let eficiencia = fuente.entero("hw.perflevel1.physicalcpu").map { Int($0) }
        let hardware = HardwareLocal(chip: chip, ramGib: ramGib,
                                     nucleosRendimiento: rendimiento, nucleosEficiencia: eficiencia)
        return hardware == HardwareLocal(chip: nil, ramGib: nil, nucleosRendimiento: nil, nucleosEficiencia: nil)
            ? nil : hardware
    }
}
