//
//  HistorialMemoriaBarra.swift — la memoria de los modelos durante la última hora
//
//  Nadie más guarda este dato: la barra es lo único que mira siempre. Anota un punto por minuto con la misma cifra que
//  enseña arriba, y lo deja en disco para que cerrar sesión o actualizar Brida no borre la gráfica. Un rato sin barra es
//  un hueco, no una línea recta inventada.
//

import Foundation

public struct MuestraMemoriaBarra: Codable, Sendable, Equatable {
    public let fecha: Date
    public let gib: Double

    public init(fecha: Date, gib: Double) {
        self.fecha = fecha
        self.gib = gib
    }
}

public struct HistorialMemoriaBarra: Sendable, Equatable {
    static let ventana: TimeInterval = 3600
    static let cadencia: TimeInterval = 60
    /// Más de esto sin un punto es que la barra no estaba: ahí se corta la línea.
    static let hueco: TimeInterval = 150

    public private(set) var muestras: [MuestraMemoriaBarra]

    public init(_ muestras: [MuestraMemoriaBarra] = []) {
        self.muestras = muestras.sorted { $0.fecha < $1.fecha }
    }

    /// Anota la lectura; `true` si hay un punto nuevo que guardar. Dentro del mismo minuto se queda con la mayor, para que
    /// un pico entre dos puntos no desaparezca.
    @discardableResult
    public mutating func anotar(_ gib: Double, ahora: Date) -> Bool {
        guard gib.isFinite, gib >= 0 else { return false }
        // Un reloj que va hacia atrás dejaría puntos del futuro para siempre.
        muestras.removeAll { $0.fecha > ahora || ahora.timeIntervalSince($0.fecha) > Self.ventana }
        if let ultima = muestras.last, ahora.timeIntervalSince(ultima.fecha) < Self.cadencia {
            if gib > ultima.gib { muestras[muestras.count - 1] = MuestraMemoriaBarra(fecha: ultima.fecha, gib: gib) }
            return false
        }
        muestras.append(MuestraMemoriaBarra(fecha: ahora, gib: gib))
        return true
    }

    /// Los puntos seguidos, partidos donde la barra no estuvo.
    public var tramos: [[MuestraMemoriaBarra]] {
        muestras.reduce(into: []) { tramos, muestra in
            if let ultima = tramos.last?.last, muestra.fecha.timeIntervalSince(ultima.fecha) <= Self.hueco {
                tramos[tramos.count - 1].append(muestra)
            } else {
                tramos.append([muestra])
            }
        }
    }

    public var maximo: Double? { muestras.map(\.gib).max() }

    /// El punto más cercano a esa altura de la gráfica (0 hace una hora, 1 ahora).
    public func muestra(en fraccion: Double, ahora: Date) -> MuestraMemoriaBarra? {
        let instante = ahora.addingTimeInterval((fraccion - 1) * Self.ventana)
        return muestras.min { abs($0.fecha.timeIntervalSince(instante)) < abs($1.fecha.timeIntervalSince(instante)) }
            .flatMap { abs($0.fecha.timeIntervalSince(instante)) <= Self.hueco ? $0 : nil }
    }
}

/// Dónde se guarda. Un archivo ilegible se da por vacío: es una gráfica, no un dato que haya que recuperar.
public protocol AlmacenHistorialMemoria: Sendable {
    func leer() -> HistorialMemoriaBarra
    func guardar(_ historial: HistorialMemoriaBarra)
}

public struct HistorialMemoriaArchivo: AlmacenHistorialMemoria {
    let url: URL

    public init(url: URL) { self.url = url }

    public func leer() -> HistorialMemoriaBarra {
        guard let datos = try? Data(contentsOf: url),
              let muestras = try? JSONDecoder().decode([MuestraMemoriaBarra].self, from: datos) else { return HistorialMemoriaBarra() }
        return HistorialMemoriaBarra(muestras)
    }

    public func guardar(_ historial: HistorialMemoriaBarra) {
        guard let datos = try? JSONEncoder().encode(historial.muestras) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? datos.write(to: url, options: .atomic)
    }
}
