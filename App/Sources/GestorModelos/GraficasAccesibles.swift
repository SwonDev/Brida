import Accessibility
import Foundation
import GestorModelosCore
import SwiftUI

struct PuntoGraficaAccesible: Equatable, Sendable {
    let x: Double
    let y: Double
    let etiqueta: String
    var categoriaX: String? = nil
}

struct SerieGraficaAccesible: Equatable, Sendable {
    let nombre: String
    let continua: Bool
    let puntos: [PuntoGraficaAccesible]
}

struct DescriptorGraficaBrida: AXChartDescriptorRepresentable {
    let titulo: String
    let resumen: String
    let ejeX: String
    let ejeY: String
    let unidadY: String
    let series: [SerieGraficaAccesible]
    /// Categorías ordenadas del eje X. Cuando está presente (o cuando los puntos declaran
    /// `categoriaX`), el descriptor usa `AXCategoricalDataAxisDescriptor` en lugar de un eje numérico.
    var categoriasX: [String]? = nil

    func makeChartDescriptor() -> AXChartDescriptor {
        let puntos = series.flatMap(\.puntos)
        let rangoY = Self.rango(puntos.map(\.y))
        let y = AXNumericDataAxisDescriptor(
            title: ejeY,
            range: rangoY,
            gridlinePositions: []
        ) { valor in
            "\(Self.numero(valor)) \(unidadY)"
        }

        let categoriasResueltas = categoriasX ?? Self.inferirCategorias(puntos)
        if let categorias = categoriasResueltas, !categorias.isEmpty {
            let x = AXCategoricalDataAxisDescriptor(
                title: ejeX,
                categoryOrder: categorias
            )
            let datos = series.map { serie in
                AXDataSeriesDescriptor(
                    name: serie.nombre,
                    isContinuous: serie.continua,
                    dataPoints: serie.puntos.enumerated().map { indice, punto in
                        let cat = punto.categoriaX
                            ?? (categorias.indices.contains(indice) ? categorias[indice] : "\(indice + 1)")
                        return AXDataPoint(x: cat, y: punto.y, label: punto.etiqueta)
                    }
                )
            }
            return AXChartDescriptor(title: titulo, summary: resumen, xAxis: x, yAxis: y,
                                     additionalAxes: [], series: datos)
        }

        let rangoX = Self.rango(puntos.map(\.x))
        let x = AXNumericDataAxisDescriptor(
            title: ejeX,
            range: rangoX,
            gridlinePositions: []
        ) { valor in
            "\(Self.numero(valor)) \(ejeX)"
        }
        let datos = series.map { serie in
            AXDataSeriesDescriptor(
                name: serie.nombre,
                isContinuous: serie.continua,
                dataPoints: serie.puntos.map {
                    AXDataPoint(x: $0.x, y: $0.y, label: $0.etiqueta)
                }
            )
        }
        return AXChartDescriptor(title: titulo, summary: resumen, xAxis: x, yAxis: y,
                                 additionalAxes: [], series: datos)
    }

    func updateChartDescriptor(_ descriptor: AXChartDescriptor) {}

    private static func inferirCategorias(_ puntos: [PuntoGraficaAccesible]) -> [String]? {
        guard !puntos.isEmpty, puntos.allSatisfy({ $0.categoriaX != nil }) else { return nil }
        var vistas: Set<String> = []
        var orden: [String] = []
        for cat in puntos.compactMap(\.categoriaX) where vistas.insert(cat).inserted {
            orden.append(cat)
        }
        return orden
    }

    private static func rango(_ valores: [Double]) -> ClosedRange<Double> {
        guard let minimo = valores.min(), let maximo = valores.max() else { return 0...1 }
        guard minimo == maximo else { return minimo...maximo }
        let margen = max(abs(minimo) * 0.05, 1)
        return (minimo - margen)...(maximo + margen)
    }

    private static func numero(_ valor: Double) -> String {
        valor.formatted(.number.locale(IdiomaApp.localeActiva).precision(.fractionLength(0...2)))
    }
}

struct PuntoCalorAccesible: Equatable, Sendable {
    let hora: Double
    let indiceDia: Double
    let dia: String
    let peticiones: Int

    var etiqueta: String { TextosZona02b.texto("zona02b.graficasaccesiblesswift.001", [String(describing: (dia)), String(describing: (Self.formatoHora(hora))), String(describing: (FormatoNumeros.plural(peticiones, TextosZona02b.texto("zona02b.graficasaccesiblesswift.010"), TextosZona02b.texto("zona02b.graficasaccesiblesswift.011"))))]) }

    private static func formatoHora(_ hora: Double) -> String {
        "\(Int(hora).formatted(.number.locale(IdiomaApp.localeActiva))) h"
    }
}

struct DescriptorCalorUsoBrida: AXChartDescriptorRepresentable {
    let dias: [String]
    let puntos: [PuntoCalorAccesible]

    func makeChartDescriptor() -> AXChartDescriptor {
        let peticiones = puntos.map { Double($0.peticiones) }
        let rangoDias = 0...Double(max(dias.count, 1))
        let ejeHora = AXNumericDataAxisDescriptor(
            title: TextosZona02b.texto("zona02b.graficasaccesiblesswift.002"),
            range: 0...24,
            gridlinePositions: [0, 6, 12, 18, 24]
        ) { "\(Int($0)) h" }
        let ejeDia = AXNumericDataAxisDescriptor(
            title: TextosZona02b.texto("zona02b.graficasaccesiblesswift.003"),
            range: rangoDias,
            gridlinePositions: []
        ) { valor in
            let indice = max(0, min(Int(valor), dias.count - 1))
            return dias.indices.contains(indice) ? dias[indice] : TextosZona02b.texto("zona02b.graficasaccesiblesswift.004")
        }
        let ejeDias = AXCategoricalDataAxisDescriptor(title: TextosZona02b.texto("zona02b.graficasaccesiblesswift.005"), categoryOrder: dias)
        let ejePeticiones = AXNumericDataAxisDescriptor(
            title: TextosZona02e.t("app.graficas-accesibles.peticiones"),
            range: Self.rango(peticiones),
            gridlinePositions: []
        ) { TextosZona02b.texto("zona02b.graficasaccesiblesswift.009", [String(describing: (Int($0)))]) }
        let datos = puntos.map { punto in
            AXDataPoint(
                x: punto.hora + 0.46,
                y: punto.indiceDia + 0.5,
                additionalValues: [.category(punto.dia), .number(Double(punto.peticiones))],
                label: punto.etiqueta
            )
        }
        let serie = AXDataSeriesDescriptor(name: TextosZona02b.texto("zona02b.graficasaccesiblesswift.006"), isContinuous: false,
                                           dataPoints: datos)
        return AXChartDescriptor(
            title: TextosZona02b.texto("zona02b.graficasaccesiblesswift.007"),
            summary: TextosZona02b.texto("zona02b.graficasaccesiblesswift.008"),
            xAxis: ejeHora,
            yAxis: ejeDia,
            additionalAxes: [ejeDias, ejePeticiones],
            series: [serie]
        )
    }

    func updateChartDescriptor(_ descriptor: AXChartDescriptor) {}

    private static func rango(_ valores: [Double]) -> ClosedRange<Double> {
        guard let minimo = valores.min(), let maximo = valores.max() else { return 0...1 }
        return minimo == maximo ? 0...max(maximo + 1, 1) : minimo...maximo
    }
}
