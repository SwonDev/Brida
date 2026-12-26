//
//  MuestraMonitor.swift — lo que se mide y cómo se convierte en cifras
//
//  macOS da contadores que solo suben: el uso es la diferencia entre dos lecturas. Lo que no se puede leer se queda en
//  `nil` y su fila no sale; nunca se enseña un cero inventado.
//

import Foundation

/// Los contadores tal como los da el sistema en un instante.
struct ContadoresMonitor: Equatable, Sendable {
    /// Un reloj que no salta si se cambia la hora del Mac.
    var instante: TimeInterval = 0
    var procesador: Procesador?
    /// Uso de la gráfica, de 0 a 1. Ya viene hecho.
    var grafica: Double?
    var memoria: MemoriaMonitor?
    var red: Trafico?
    var disco: Trafico?

    struct Procesador: Equatable, Sendable {
        var programas: UInt64
        var sistema: UInt64
        var libre: UInt64
    }

    /// Bytes desde que se encendió el Mac: `entra` es bajar o leer; `sale`, subir o escribir.
    struct Trafico: Equatable, Sendable {
        var entra: UInt64
        var sale: UInt64
    }
}

struct MemoriaMonitor: Equatable, Sendable {
    var apps: UInt64
    var fija: UInt64
    var comprimida: UInt64
    /// Archivos en memoria que macOS suelta en cuanto hace falta: no cuenta como usada.
    var cache: UInt64
    var total: UInt64
    var swap: UInt64?
    /// 1 normal, 2 elevada, 4 crítica.
    var presion: Int?

    var usada: UInt64 { apps + fija + comprimida }
}

/// Lo que se enseña.
struct MuestraMonitor: Equatable, Sendable {
    var programas: Double?
    var sistema: Double?
    var grafica: Double?
    var memoria: MemoriaMonitor?
    /// Bytes por segundo.
    var red: Velocidad?
    var disco: Velocidad?

    struct Velocidad: Equatable, Sendable {
        var entra: Double
        var sale: Double
        var total: Double { entra + sale }
    }

    var procesador: Double? { programas.flatMap { p in sistema.map { p + $0 } } }

    /// `nil` si entre las dos lecturas no ha pasado tiempo.
    init?(de antes: ContadoresMonitor, a ahora: ContadoresMonitor) {
        let segundos = ahora.instante - antes.instante
        guard segundos > 0.05 else { return nil }
        if let a = antes.procesador, let b = ahora.procesador {
            let programas = b.programas.desde(a.programas), sistema = b.sistema.desde(a.sistema)
            let total = programas + sistema + b.libre.desde(a.libre)
            if total > 0 {
                self.programas = Double(programas) / Double(total)
                self.sistema = Double(sistema) / Double(total)
            }
        }
        grafica = ahora.grafica
        memoria = ahora.memoria
        red = Self.velocidad(antes.red, ahora.red, segundos)
        disco = Self.velocidad(antes.disco, ahora.disco, segundos)
    }

    private static func velocidad(_ antes: ContadoresMonitor.Trafico?, _ ahora: ContadoresMonitor.Trafico?, _ segundos: Double) -> Velocidad? {
        guard let antes, let ahora else { return nil }
        return Velocidad(entra: Double(ahora.entra.desde(antes.entra)) / segundos, sale: Double(ahora.sale.desde(antes.sale)) / segundos)
    }
}

private extension UInt64 {
    /// Un disco o una red que se desconecta hace bajar la suma: eso no es tráfico.
    func desde(_ antes: UInt64) -> UInt64 { self > antes ? self - antes : 0 }
}

/// La última hora de un dato, un hueco por minuto. Vive solo en memoria: al apagar el monitor no queda nada.
struct HoraMonitor: Equatable, Sendable {
    static let minutos = 60
    /// Recién encendido se enseña al menos este rato: una hora vacía con una raya al final no dice nada.
    static let minimoALaVista = 10
    /// Minuto del reloj → el mayor valor visto, para que un pico corto no desaparezca.
    private var valores: [Int: Double] = [:]

    mutating func anotar(_ valor: Double, ahora: Date) {
        let minuto = Self.minuto(ahora)
        valores[minuto] = max(valores[minuto] ?? 0, valor)
        valores = valores.filter { $0.key > minuto - Self.minutos && $0.key <= minuto }
    }

    /// Desde la primera medida, como mucho hace una hora, hasta ahora. Los minutos sin medir son huecos.
    func serie(ahora: Date) -> [Double?] {
        let minuto = Self.minuto(ahora)
        let primero = max(minuto - Self.minutos, min(valores.keys.min() ?? minuto, minuto + 1 - Self.minimoALaVista) - 1) + 1
        return (primero...minuto).map { valores[$0] }
    }

    /// Lo mismo, de 0 a 1 respecto al mayor valor: para lo que no tiene un techo, como la red. Con menos de `minimo` la línea se
    /// queda abajo: unos pocos KB/s no pueden parecer una descarga.
    func serieRelativa(ahora: Date, minimo: Double = 1_000_000) -> [Double?] {
        let serie = serie(ahora: ahora)
        let techo = max(minimo, serie.compactMap { $0 }.max() ?? 0)
        return serie.map { $0.map { $0 / techo } }
    }

    private static func minuto(_ fecha: Date) -> Int { Int(fecha.timeIntervalSince1970 / 60) }
}
