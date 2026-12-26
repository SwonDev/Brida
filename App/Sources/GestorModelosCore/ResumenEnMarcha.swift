//
//  ResumenEnMarcha.swift — cuántos modelos hay encendidos y cuánta memoria usan
//
//  Una cuenta para el Inventario, Inicio y la barra, sobre la misma lectura (`ModelosEnMarcha`). Cuenta los modelos con
//  los que se habla y se crea; los servicios (búsqueda, clasificación) se nombran aparte, y su memoria también suma.
//

import Foundation

public struct ResumenEnMarcha: Sendable, Equatable {
    public let encendidos: [ModeloEnMarcha]
    public let servicios: [ModeloEnMarcha]
    /// Los programas con un modelo dentro que no son modelos de Brida. Su memoria está en la suma.
    public let ajenos: [ProgramaAjeno]
    /// Lo medido. Si `incompleta`, es un mínimo.
    public let memoriaGib: Double
    public let incompleta: Bool

    public init(_ enMarcha: ModelosEnMarcha) {
        encendidos = enMarcha.modelos.filter { $0.tipo == nil }
        servicios = enMarcha.modelos.filter { $0.tipo != nil }
        ajenos = enMarcha.ajenos
        // Un cero es que no se pudo medir, salvo en un servicio en reposo, que no ocupa casi nada.
        let medidas = (encendidos.map(\.memoriaGib) + enMarcha.ajenos.map(\.memoriaGib)).map { $0.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } }
            + servicios.map { $0.memoriaGib.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil } }
        memoriaGib = medidas.compactMap(\.self).reduce(0, +)
        incompleta = medidas.contains(nil)
    }

    /// Nada tiene un modelo en la memoria.
    public var vacio: Bool { encendidos.isEmpty && servicios.isEmpty && ajenos.isEmpty }

    /// «58 de 104 GB». Con alguna medida que falta, «al menos 58»; sin ninguna, nil.
    public func memoria(paraModelosGib: Double?, locale: Locale = IdiomaApp.localeActiva) -> String? {
        guard memoriaGib > 0 else { return nil }
        let usada = FormatoNumeros.decimal(memoriaGib, fraccion: 0...1, locale: locale)
        let texto = if let paraModelosGib, paraModelosGib > 0 {
            String(format: FormatoNumeros.textoCatalogo("en-marcha.memoria-de", locale: locale),
                   usada, FormatoNumeros.decimal(paraModelosGib, fraccion: 0...0, locale: locale))
        } else {
            FormatoNumeros.gib(memoriaGib, locale: locale)
        }
        return incompleta ? String(format: FormatoNumeros.textoCatalogo("en-marcha.al-menos", locale: locale), texto) : texto
    }

    public func fraccion(paraModelosGib: Double?) -> Double? {
        guard let paraModelosGib, paraModelosGib > 0, memoriaGib > 0 else { return nil }
        return min(1, memoriaGib / paraModelosGib)
    }
}
