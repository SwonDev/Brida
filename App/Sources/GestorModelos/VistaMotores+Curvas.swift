//
//  VistaMotores+Curvas.swift — curvas reales de llenado y generación
//
//  Solo se dibujan puntos publicados por `medidas`. Las longitudes ausentes o
//  canceladas no se interpolan; las leyendas van fuera del área del gráfico
//  para que ningún texto toque líneas o barras. Sin selección explícita no se
//  muestra ni leyenda ni resultado; una modalidad sin tokens no ofrece tok/s.
//

import Charts
import GestorModelosCore
import SwiftUI

/// Textos accesibles de la curva. Los ids de motor se muestran con su nombre de presentación.
enum EtiquetaCurva {
    static func punto(motor: String, tokens: Int) -> String {
        TextosZona02d.t("motores.curvas.punto", "\(PresentacionEvento.motorPresentado(motor) ?? motor)", "\(tokens)")
    }

    static func leyenda(motor: String) -> String {
        TextosZona02d.t("motores.curvas.leyenda", "\(PresentacionEvento.motorPresentado(motor) ?? motor)")
    }
}

private struct PuntoGrafica: Identifiable, Sendable {
    var id: String { "\(motor)|\(x)" }
    let motor: String
    let x: Double
    let y: Double
}

private enum MetricaCurva: String, CaseIterable, Sendable {
    case frio, caliente, incremental, decode

    var titulo: String {
        switch self {
        case .frio: TextosZona02d.t("motores.curvas.metrica-frio")
        case .caliente: TextosZona02d.t("motores.curvas.metrica-caliente")
        case .incremental: TextosZona02d.t("motores.curvas.metrica-incremental")
        case .decode: TextosZona02d.t("motores.curvas.metrica-decode")
        }
    }

    var tipo: String { self == .decode ? "decode-profundidad" : "prefill" }
    var unidad: String { self == .decode ? "tok/s" : "s" }

    func valor(_ detalle: DetalleCurva) -> Double? {
        switch self {
        case .frio: return detalle.ttftFrioS
        case .caliente: return detalle.ttftCalienteS
        case .incremental: return detalle.ttftIncrementalS
        case .decode: return detalle.decodeTokS
        }
    }
}

struct CurvasMotorVista: View {
    let curvas: RespuestaCurvas?
    /// Catálogo de `motores`: aporta las modalidades declaradas por cada motor.
    var motores: [MotorCatalogo] = []
    /// Nombre visible por id de modelo; sin dato, se queda el id.
    var nombres: [String: String] = [:]
    /// Solo para capturas: `embeddings` o `decision` fuerzan una selección.
    var seleccionForzada: String? = nil
    /// Cambia a la pestaña Benchmarks desde el estado vacío.
    var abrirBenchmarks: (() -> Void)? = nil
    @State private var modelo = ""
    @State private var motorA = ""
    @State private var motorB = ""
    @State private var metrica: MetricaCurva = .frio
    /// Solo el punto que acaba de llegar se revela; el histórico ya resuelto no.
    @State private var vistos: Set<String> = []
    @State private var puntoNuevo: String? = nil
    @State private var reveladoPunto = true
    @Environment(\.reducirMovimientoBrida) private var reducir
    private static let estadoGrafica = EstadoReveladoGrafica()

    private var modelos: [String] { (curvas?.porModelo.keys.map { $0 } ?? []).sorted() }
    private var motoresDelModelo: [String] { curvas?.motores(modelo: modelo) ?? [] }
    private var tieneSeleccion: Bool { Self.haySeleccion(modelo: modelo, motorA: motorA) }
    private var motoresElegidos: [String] {
        [motorA, motorB].filter { !$0.isEmpty }.removingDuplicates
    }
    private var sinTokens: String? {
        Self.modalidadSinTokens(curvas: curvas, motores: motores, modelo: modelo, motor: motorA)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
            PanelBrida(titulo: TextosZona02d.t("motores.curvas.titulo"), detalle: TextosZona02d.t("motores.curvas.detalle")) {
                if curvas != nil, !modelos.isEmpty {
                    controles
                    resultado
                } else {
                    VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                        Text(TextosZona02d.t("motores.curvas.vacio"))
                            .font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
                        Text(TextosZona02d.t("motores.curvas.vacio-ayuda"))
                            .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                            .fixedSize(horizontal: false, vertical: true)
                        if let abrirBenchmarks {
                            Button(TextosZona02d.t("motores.curvas.ver-benchmarks")) { abrirBenchmarks() }
                                .buttonStyle(.bridaSecundario)
                                .tooltipBrida(TextosZona02d.t("motores.curvas.ver-benchmarks-tooltip"))
                        }
                    }
                }
            }
            if tieneSeleccion, sinTokens == nil, let curvas, !modelos.isEmpty,
               motorA != motorB, !motorB.isEmpty {
                RejillaFilasIguales(minimo: 420, espacio: Estilo.espacioTarjeta, maximoColumnas: 2) {
                    ComparadorABVista(curvas: curvas, modelo: modelo,
                                      motorA: motorA, motorB: motorB)
                    GrupoDosUsuarios(curvas: curvas, modelo: modelo,
                                     motores: [motorA, motorB])
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .onAppear { aplicar(seleccionForzada) }
    }

    // MARK: - Selección

    /// Sin modelo y motor elegidos no hay ni curva ni leyenda: el histórico
    /// mostraba una leyenda duplicada con los selectores en «Sin elegir».
    nonisolated static func haySeleccion(modelo: String, motorA: String) -> Bool {
        !modelo.isEmpty && !motorA.isEmpty
    }

    /// Detecta embeddings/decisión por las hojas medidas, por la modalidad
    /// declarada del motor o por el modelo que publica `motores`. Nunca por el
    /// nombre.
    nonisolated static func modalidadSinTokens(curvas: RespuestaCurvas?,
                                               motores: [MotorCatalogo],
                                               modelo: String, motor: String) -> String? {
        guard !modelo.isEmpty, !motor.isEmpty else { return nil }
        let hoja = curvas?.porModelo[modelo]?[motor]
        let tipos: Set<String> = hoja.map { Set($0.keys) } ?? []
        if !tipos.isEmpty, tipos.isSubset(of: ["embeddings", "decision"]), let unico = tipos.first {
            return unico
        }
        if let ficha = motores.first(where: { $0.id == motor }), ficha.soloSinTokens {
            return ficha.modalidadesDeclaradas.contains("embeddings") ? "embeddings" : "decision"
        }
        let declaradas = motores.flatMap { $0.modelosInstaladosB23 + $0.modelosConocidosB23 }
        if let modalidad = declaradas.first(where: { $0.id == modelo })?.modalidad,
           ["embeddings", "decision"].contains(modalidad) {
            return modalidad
        }
        return nil
    }

    private func aplicar(_ modo: String?) {
        switch modo {
        case "embeddings":
            modelo = "embeddinggemma-2"
            motorA = "embeddinggemma"
            motorB = ""
        case "decision":
            modelo = "laya-multilingual"
            motorA = "laya-mlx"
            motorB = ""
        default:
            break
        }
    }

    private func elegirModelo(_ id: String) {
        modelo = id
        motorA = ""
        motorB = ""
    }

    private var controles: some View {
        let menuModelo = MenuBrida(TextosZona02d.t("comun.modelo"),
                                   opciones: [("", TextosZona02d.t("fondo.sin-elegir"))] + modelos.map { ($0, nombres[$0] ?? $0) },
                                   seleccion: Binding(get: { modelo }, set: elegirModelo))
        let menuA = MenuBrida(TextosZona02d.t("motores.curvas.motor-a"),
                              opciones: [("", TextosZona02d.t("fondo.sin-elegir"))] + motoresDelModelo.map { ($0, PresentacionEvento.motorPresentado($0) ?? $0) },
                              seleccion: $motorA)
        let menuB = MenuBrida(TextosZona02d.t("motores.curvas.motor-b"),
                              opciones: [("", TextosZona02d.t("fondo.sin-elegir"))] + motoresDelModelo.map { ($0, PresentacionEvento.motorPresentado($0) ?? $0) },
                              seleccion: $motorB)
        let magnitud = MenuBrida(TextosZona02d.t("motores.curvas.medida"),
                                 opciones: MetricaCurva.allCases.map { ($0, $0.titulo) },
                                 seleccion: $metrica)
        // En modalidades sin tokens se retira el selector: ninguna de sus
        // magnitudes es una curva de tokens comparable.
        return Group {
            if sinTokens == nil {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: Estilo.espacioControl) { menuModelo; menuA; menuB; magnitud }
                    VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                        HStack(spacing: Estilo.espacioControl) { menuModelo; magnitud }
                        HStack(spacing: Estilo.espacioControl) { menuA; menuB }
                    }
                    VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                        menuModelo; magnitud; menuA; menuB
                    }
                }
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: Estilo.espacioControl) { menuModelo; menuA; menuB }
                    VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                        HStack(spacing: Estilo.espacioControl) { menuModelo; menuA }
                        menuB
                    }
                }
            }
        }
    }

    // MARK: - Resultado

    @ViewBuilder
    private var resultado: some View {
        if !tieneSeleccion {
            Text(TextosZona02d.t("motores.curvas.elige"))
                .font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
        } else if let sinTokens {
            Text(sinTokens == "embeddings"
                 ? TextosZona02d.t("motores.curvas.sin-tokens-embeddings")
                 : TextosZona02d.t("motores.curvas.sin-tokens-decision"))
                .font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            grafica
        }
    }

    private var puntos: [PuntoGrafica] {
        guard let curvas, tieneSeleccion, sinTokens == nil else { return [] }
        let series: [(String, [PuntoCurva])] = motoresElegidos.compactMap { motor in
            guard !motor.isEmpty else { return nil }
            return (motor, curvas.puntos(modelo: modelo, motor: motor, tipo: metrica.tipo))
        }
        return series.flatMap { motor, puntos in
            puntos.compactMap { punto in
                guard let valor = metrica.valor(punto.detalle) else { return nil }
                return PuntoGrafica(motor: motor, x: Double(punto.longitud), y: valor)
            }
        }
    }

    private var grafica: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            if puntos.isEmpty {
                Text(TextosZona02d.t("motores.curvas.sin-magnitud"))
                    .font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
            } else {
                Chart(puntos) { punto in
                    LineMark(x: .value(TextosZona02d.t("motores.curvas.tokens"), punto.x), y: .value(metrica.unidad, punto.y),
                             series: .value(TextosZona02d.t("comun.motor"), punto.motor))
                        .foregroundStyle(by: .value(TextosZona02d.t("comun.motor"), punto.motor))
                        .lineStyle(marca(punto.motor).trazo)
                        .accessibilityLabel(EtiquetaCurva.punto(motor: punto.motor, tokens: Int(punto.x)))
                        .accessibilityValue(FormatoNumeros.decimal(punto.y, fraccion: 0...2) + " " + metrica.unidad)
                    PointMark(x: .value(TextosZona02d.t("motores.curvas.tokens"), punto.x), y: .value(metrica.unidad, punto.y))
                        .foregroundStyle(by: .value(TextosZona02d.t("comun.motor"), punto.motor))
                        .symbol(marca(punto.motor).simbolo)
                        .symbolSize(44)
                        .opacity(punto.id == puntoNuevo ? (reveladoPunto ? 1 : 0) : 1)
                        .accessibilityHidden(true)
                }
                .chartForegroundStyleScale(domain: motoresElegidos,
                                           range: motoresElegidos.indices.map { MarcaDeSerie($0).color })
                .chartYScale(domain: .automatic(includesZero: true))
                .chartXAxis {
                    AxisMarks { _ in
                        AxisGridLine().foregroundStyle(Estilo.linea)
                        AxisValueLabel().font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                    }
                }
                .chartYAxis {
                    AxisMarks { _ in
                        AxisGridLine().foregroundStyle(Estilo.linea)
                        AxisValueLabel().font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                    }
                }
                .chartXAxisLabel(position: .bottom, alignment: .center) {
                    Text(TextosZona02d.t("motores.curvas.eje-x-titulo")).font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                }
                .chartYAxisLabel(position: .leading, alignment: .center) {
                    Text(metrica.unidad).font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                }
                .chartLegend(.hidden)
                .frame(minHeight: 200, maxHeight: 280)
                .accessibilityLabel(TextosZona02d.t("motores.curvas.accesible-curva", metrica.titulo))
                .accessibilityChartDescriptor(DescriptorGraficaBrida(
                    titulo: TextosZona02d.t("motores.curvas.titulo-descriptor", metrica.titulo),
                    resumen: TextosZona02d.t("motores.curvas.descriptor-resumen", "\(puntos.count)", "\(nombres[modelo] ?? modelo)"),
                    ejeX: TextosZona02d.t("motores.curvas.eje-x"),
                    ejeY: metrica.titulo,
                    unidadY: metrica.unidad,
                    series: motoresElegidos.map { motor in
                        SerieGraficaAccesible(
                            nombre: motor,
                            continua: true,
                            puntos: puntos.filter { $0.motor == motor }.sorted { $0.x < $1.x }.map { punto in
                                PuntoGraficaAccesible(
                                    x: punto.x,
                                    y: punto.y,
                                    etiqueta: TextosZona02d.t("motores.curvas.punto-accesible", "\(motor)", "\(Int(punto.x))", "\(FormatoNumeros.decimal(punto.y, fraccion: 0...2))", "\(metrica.unidad)")
                                )
                            }
                        )
                    }
                ))
                .onAppear { vistos = Set(puntos.map(\.id)) }
                .onChange(of: puntos.map(\.id)) { _, ids in
                    let nuevos = Set(ids).subtracting(vistos)
                    puntoNuevo = nuevos.count == 1 ? nuevos.first : nil
                    vistos = Set(ids)
                }
                .task(id: puntoNuevo) {
                    guard let clave = puntoNuevo, Self.estadoGrafica.esNuevo(clave), !reducir else {
                        reveladoPunto = true
                        return
                    }
                    reveladoPunto = false
                    // El punto se oculta un fotograma y aparece fundiéndose en su sitio.
                    await Task.yield()
                    withAnimation(MovimientoBrida.muelle(.estandar)) { reveladoPunto = true }
                }
            }
            HStack(spacing: Estilo.espacioGrupo) {
                ForEach(Array(motoresElegidos.enumerated()), id: \.element) { indice, motor in
                    leyenda(motor, MarcaDeSerie(indice))
                }
            }
            Text(procedencia).font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func marca(_ motor: String) -> MarcaDeSerie { MarcaDeSerie(motoresElegidos.firstIndex(of: motor) ?? 0) }

    private func leyenda(_ motor: String, _ marca: MarcaDeSerie) -> some View {
        HStack(spacing: Estilo.espacioControl) {
            MuestraDeSerie(marca: marca)
            Text(PresentacionEvento.motorPresentado(motor) ?? motor).font(Estilo.mono(12)).foregroundStyle(Estilo.textoEnfasis)
        }
        .accessibilityLabel(EtiquetaCurva.leyenda(motor: motor))
    }

    private var procedencia: String {
        guard let curvas else { return TextosZona02d.t("comun.sin-dato") }
        let hojas = motoresElegidos.compactMap {
            curvas.hoja(modelo: modelo, motor: $0, tipo: metrica.tipo)
        }
        let fechas = hojas.compactMap { $0.fecha.map { FormatoNumeros.fecha(texto: $0) } }
        let pasadas = hojas.compactMap(\.pasadas)
        guard !fechas.isEmpty || !pasadas.isEmpty else { return TextosZona02d.t("motores.curvas.sin-fecha-pasadas") }
        return TextosZona02d.t("motores.curvas.medido",
                               TextosZona02d.lista(fechas),
                               TextosZona02d.lista(pasadas.map(String.init)))
    }
}

private extension Array where Element: Hashable {
    /// Conserva el orden de selección sin duplicar la leyenda de un mismo motor.
    var removingDuplicates: [Element] {
        var vistos = Set<Element>()
        return filter { vistos.insert($0).inserted }
    }
}
