//
//  AccesibilidadComunBrida.swift — composición de textos accesibles y foco visible
//
//  Funciones puras para componer etiquetas, valores de progreso, estados y
//  resúmenes textuales de gráficas (probables en la suite sin lanzar la UI),
//  y modificador común de foco visible para botones planos y controles propios.
//

import Foundation
import GestorModelosCore
import SwiftUI

/// Funciones puras de accesibilidad para controles, progreso y resúmenes de gráficas.
enum TextosAccesibilidadBrida {
    /// Normaliza una fracción `[0, 1]` y devuelve etiqueta y valor en porcentaje.
    static func progreso(etiqueta: String, fraccion: Double) -> (etiqueta: String, valor: String) {
        let acotada = fraccion.isFinite ? max(0, min(1, fraccion)) : 0
        let porcentaje = Int((acotada * 100).rounded())
        return (etiqueta, FormatoNumeros.porCiento("\(porcentaje)"))
    }

    /// Compone una descripción de estado sin depender del color.
    static func estado(titulo: String, estado: String, detalle: String? = nil) -> String {
        let partes = [titulo, estado, detalle]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return partes.joined(separator: ", ")
    }

    /// Etiqueta accesible del encabezado de una `TablaBrida`.
    static func etiquetaCabeceraTabla(columnas: [String]) -> String {
        let nombres = columnas.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !nombres.isEmpty else { return TextosZona02a.t("zona02a.accesibilidadcomunbridaswift.001") }
        return TextosZona02a.t("zona02a.accesibilidadcomunbridaswift.002", nombres.joined(separator: ", "))
    }

    /// Etiqueta accesible de una opción en `BarraFiltrosBrida`.
    /// La selección se comunica únicamente mediante el trait `.isSelected` para evitar anuncios duplicados.
    static func etiquetaFiltroOpcion(titulo: String, recuento: Int?) -> String {
        recuento.map { TextosZona02a.t("zona02a.accesibilidadcomunbridaswift.004", String(describing: (titulo)), String(describing: (FormatoNumeros.entero($0)))) } ?? titulo
    }

    /// Etiqueta, valor y pista accesible de `MenuBrida`.
    static func etiquetaMenuBrida(titulo: String, actual: String) -> (etiqueta: String, valor: String, pista: String) {
        (
            etiqueta: titulo,
            valor: actual,
            pista: TextosZona02a.t("zona02a.accesibilidadcomunbridaswift.003", String(describing: (titulo)))
        )
    }

    /// Resumen textual de `GraficoMemoria` para VoiceOver y Audio Graphs.
    static func resumenGraficoMemoria(_ segmentos: [(etiqueta: String, gib: Double)], sinModelos: Bool) -> String {
        guard !segmentos.isEmpty else {
            return TextosZona02a.t("zona02a.accesibilidadcomunbridaswift.006")
        }
        let desglose = segmentos.map { "\($0.etiqueta): \(FormatoNumeros.gib($0.gib))" }.joined(separator: ", ")
        if sinModelos {
            return TextosZona02a.t("zona02a.accesibilidadcomunbridaswift.007", String(describing: (desglose)))
        }
        return desglose
    }

    /// Resumen textual de `GraficoRendimiento` para VoiceOver y Audio Graphs.
    static func resumenGraficoRendimiento(
        total: Int,
        maximo: (tokS: Double, motor: String, hora: String)?,
        ultimo: (tokS: Double, motor: String, hora: String)?
    ) -> String {
        guard total > 0 else {
            return TextosZona02a.t("zona02a.accesibilidadcomunbridaswift.008")
        }
        var partes = [FormatoNumeros.plural(total, TextosZona02a.t("zona02a.accesibilidadcomunbridaswift.009"), TextosZona02a.t("zona02a.accesibilidadcomunbridaswift.010"))]
        if let maximo {
            partes.append(TextosZona02a.t("zona02a.accesibilidadcomunbridaswift.011", String(describing: (FormatoNumeros.tokS(maximo.tokS))), String(describing: (maximo.motor)), String(describing: (maximo.hora))))
        }
        if let ultimo, ultimo.tokS != maximo?.tokS || ultimo.motor != maximo?.motor {
            partes.append(TextosZona02a.t("zona02a.accesibilidadcomunbridaswift.012", String(describing: (FormatoNumeros.tokS(ultimo.tokS))), String(describing: (ultimo.motor)), String(describing: (ultimo.hora))))
        }
        return partes.joined(separator: ", ")
    }

    /// Resumen textual de la gráfica de lectura de prompt por longitud (`VistaMotores+Benchmarks`).
    static func resumenGraficoPrefill(_ puntos: [(etiqueta: String, valor: Double)]) -> String {
        guard !puntos.isEmpty else { return TextosZona02a.t("zona02a.accesibilidadcomunbridaswift.013") }
        let detalle = puntos.map { "\($0.etiqueta): \(FormatoNumeros.tokS($0.valor))" }.joined(separator: ", ")
        return TextosZona02a.t("zona02a.accesibilidadcomunbridaswift.014", String(describing: (detalle)))
    }

    /// Resumen textual de una gráfica comparativa de métrica (`VistaMotores+Benchmarks`).
    static func resumenGraficoComparacion(titulo: String, puntos: [(serie: String, valor: Double)], unidad: String) -> String {
        guard !puntos.isEmpty else { return TextosZona02a.t("zona02a.accesibilidadcomunbridaswift.015", String(describing: (titulo))) }
        let detalle = puntos.map { punto in
            let numero = punto.valor.formatted(.number.locale(IdiomaApp.localeActiva).precision(.fractionLength(0...2)))
            return "\(punto.serie): \(numero) \(unidad)"
        }.joined(separator: ", ")
        return "\(titulo): \(detalle)."
    }
}

/// Botón plano de Brida, con el aro de foco de todos los controles.
///
/// El aro sale solo con el foco del propio botón (`BotonConFocoBrida`), que ya es enfocable: una sola
/// parada de Tab por control. El feedback de pulsación (escala 0,98, sin movimiento con Reducir
/// movimiento) viene de `CuerpoPulsacion`, sin relleno ni aro propios.
struct EstiloBotonPlanoBrida: PrimitiveButtonStyle {
    /// Cuánto entra el aro en el control. Negativo lo saca hacia fuera: así no pisa un texto sin margen propio.
    var margen: CGFloat = 0
    /// Algunos botones internos heredan el foco visual de su fila; no dibujan un segundo aro.
    var mostrarFoco = true

    func makeBody(configuration: Configuration) -> some View {
        BotonConFocoBrida(configuration: configuration) { interior, enfocado in
            CuerpoPulsacion(configuration: interior, rellenoHover: false, conAro: false)
                .contentShape(Rectangle())
                .focusEffectDisabled()
                .anilloFocoBrida(enfocado && mostrarFoco, margen: margen)
        }
    }
}

/// El aro de foco de Brida, el mismo en toda la app: 2 pt del acento del estilo y, por dentro, un filo de la superficie.
/// El filo no se nota sobre un fondo normal; sobre algo relleno del acento es lo que deja ver el aro.
struct AnilloFocoBrida: View {
    let visible: Bool
    var inset: CGFloat = 0
    var forma: FormaAro = .pieza(.control)
    /// En la barra lateral mandan sus colores.
    var enBarra = false

    enum FormaAro { case pieza(PiezaForma), circulo, redondeada(CGFloat) }

    static let grosor: CGFloat = 2

    var body: some View {
        if visible {
            Group {
                switch forma {
                case let .pieza(pieza): trazos(Estilo.forma(pieza))
                case .circulo: trazos(Circle())
                case let .redondeada(radio): trazos(RoundedRectangle(cornerRadius: radio, style: .continuous))
                }
            }
            .padding(inset)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    private func trazos(_ forma: some InsettableShape) -> some View {
        ZStack {
            forma.inset(by: Self.grosor).strokeBorder(enBarra ? Estilo.barraFondo : Estilo.superficieOpaca, lineWidth: 1)
            forma.strokeBorder(enBarra ? Estilo.barraSeleccion : Estilo.acento, lineWidth: Self.grosor)
        }
    }
}

extension View {
    /// El aro de foco de un control. `margen` positivo lo encaja dentro; negativo lo saca.
    func anilloFocoBrida(_ enfocado: Bool, margen: CGFloat = 0, forma: AnilloFocoBrida.FormaAro = .pieza(.control),
                         enBarra: Bool = false) -> some View {
        overlay { AnilloFocoBrida(visible: enfocado, inset: margen, forma: forma, enBarra: enBarra) }
    }
}
