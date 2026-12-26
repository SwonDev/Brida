//
//  GraficaCalorUso.swift — cuándo trabajan los modelos, por día y hora
//
//  Todas las horas del rango son celdas. Una hora sin peticiones es un punto; las demás, un cuadro que se llena de
//  acento a saltos (`EscalaCalor`). Hasta dos semanas, cada día es una fila; con más, cada día es una columna y la
//  rejilla mide lo mismo con 30 días que con 90.
//

import GestorModelosCore
import SwiftUI

struct GraficaCalorUso: View {
    let puntos: [PuntoCalor]
    @State private var senalada: PuntoCalor?

    private static let altoFila: CGFloat = 26
    private static let altoHora: CGFloat = 8

    var body: some View {
        let dias = Array(Set(puntos.map(\.dia))).sorted()
        let escala = EscalaCalor(maximo: puntos.map(\.peticiones).max() ?? 0)
        PanelBrida(titulo: TextosZona02b.texto("zona02b.graficacalorusoswift.001")) {
            if escala.maximo == 0 {
                Text(TextosZona02b.texto("zona02b.graficacalorusoswift.002"))
                    .font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                rejilla(dias, escala)
                pie(escala)
            }
        }
    }

    // MARK: Rejilla

    /// Un día por fila mientras quepan sus nombres.
    private static func diasEnFilas(_ dias: Int) -> Bool { dias <= 14 }

    private func rejilla(_ dias: [String], _ escala: EscalaCalor) -> some View {
        let enFilas = Self.diasEnFilas(dias.count)
        let filas = enFilas ? dias.count : 24, columnas = enFilas ? 24 : dias.count
        let alto = CGFloat(filas) * (enFilas ? Self.altoFila : Self.altoHora)
        let indice = Dictionary(uniqueKeysWithValues: dias.enumerated().map { ($1, $0) })
        let porCelda = Dictionary(puntos.map { ([indice[$0.dia] ?? 0, $0.hora], $0) }, uniquingKeysWith: { uno, _ in uno })
        // El día más reciente, arriba en filas y a la derecha en columnas.
        func punto(fila: Int, columna: Int) -> PuntoCalor? {
            enFilas ? porCelda[[dias.count - 1 - fila, columna]] : porCelda[[columna, fila]]
        }
        return HStack(alignment: .top, spacing: Estilo.espacioControl) {
            rotulosFilas(enFilas ? dias.reversed() : nil, alto: alto)
            VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                CeldasCalor(filas: filas, columnas: columnas, escala: escala, senalada: senalada?.id) { punto(fila: $0, columna: $1) }
                    .frame(height: alto)
                    .overlay {
                        GeometryReader { area in
                            Color.clear.contentShape(Rectangle()).onContinuousHover { fase in
                                guard case .active(let sitio) = fase else { return senalada = nil }
                                let columna = Int(sitio.x / area.size.width * CGFloat(columnas))
                                let fila = Int(sitio.y / area.size.height * CGFloat(filas))
                                let nueva = punto(fila: min(max(0, fila), filas - 1), columna: min(max(0, columna), columnas - 1))
                                if nueva != senalada { senalada = nueva }
                            }
                        }
                    }
                rotulosColumnas(enFilas ? nil : dias)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(TextosZona02b.texto("zona02b.graficacalorusoswift.008"))
        .accessibilityChartDescriptor(DescriptorCalorUsoBrida(
            dias: dias.map(UsoDatos.diaLegible),
            puntos: puntos.map {
                PuntoCalorAccesible(hora: Double($0.hora), indiceDia: Double(indice[$0.dia] ?? 0), dia: UsoDatos.diaLegible($0.dia), peticiones: $0.peticiones)
            }))
    }

    @ViewBuilder
    private func rotulosFilas(_ dias: [String]?, alto: CGFloat) -> some View {
        VStack(alignment: .trailing, spacing: 0) {
            if let dias {
                ForEach(dias, id: \.self) { dia in
                    rotulo(UsoDatos.diaCorto(dia)).frame(height: Self.altoFila)
                }
            } else {
                ForEach([0, 6, 12, 18], id: \.self) { hora in
                    rotulo(UsoDatos.horaLegible(hora)).frame(height: Self.altoHora * 6, alignment: .top)
                }
            }
        }
        .fixedSize(horizontal: true, vertical: false)
        .frame(height: alto, alignment: .top)
    }

    private func rotulosColumnas(_ dias: [String]?) -> some View {
        // Los rótulos nacen en su columna: cada uno ocupa el tramo hasta el siguiente.
        let salto = dias.map { $0.count > 45 ? 14 : 7 } ?? 6
        let total = dias?.count ?? 24
        return TramosIguales(total: total, salto: salto) {
            ForEach(Array(stride(from: 0, to: total, by: salto)), id: \.self) { inicio in
                rotulo(dias.map { UsoDatos.diaCorto($0[inicio]) } ?? UsoDatos.horaLegible(inicio))
            }
        }
    }

    private func rotulo(_ texto: String) -> some View {
        Text(texto).font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario).monospacedDigit().lineLimit(1)
    }

    // MARK: Pie

    /// La leyenda, con los números de cada tono. Al pasar por una celda dice la suya, sin mover nada.
    private func pie(_ escala: EscalaCalor) -> some View {
        ZStack(alignment: .leading) {
            leyenda(escala).opacity(senalada == nil ? 1 : 0)
            if let senalada {
                Text(TextosZona02d.t("comun.formato-dos-partes", senalada.etiqueta,
                                     TextosZona02d.cantidad(senalada.peticiones, uno: "inicio.peticion-uno", varios: "inicio.peticion-otros")))
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoEnfasis).monospacedDigit().lineLimit(1)
            }
        }
    }

    private func leyenda(_ escala: EscalaCalor) -> some View {
        FlujoBrida(espacio: Estilo.espacioGrupo) {
            ForEach(1...max(1, escala.niveles), id: \.self) { nivel in
                HStack(spacing: Estilo.espacioMicro + 2) {
                    CeldasCalor.forma.fill(EscalaAcento.color(escala.intensidad(nivel))).frame(width: 10, height: 10)
                    rotulo(escala.rotulo(nivel))
                }
                .fixedSize()
            }
            rotulo(TextosZona02b.texto("zona02b.graficacalorusoswift.011"))
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(TextosZona02b.texto("zona02b.graficacalorusoswift.012"))
    }
}

/// Las celdas en un solo lienzo: con 90 días son más de dos mil.
private struct CeldasCalor: View {
    let filas: Int
    let columnas: Int
    let escala: EscalaCalor
    let senalada: String?
    let punto: (Int, Int) -> PuntoCalor?

    /// La esquina del estilo, sin llegar a píldora: una celda es un cuadro, y así se lee la rejilla.
    static var forma: RoundedRectangle {
        RoundedRectangle(cornerRadius: Estilo.ficha.panel == .escalon ? 0 : min(3, Estilo.ficha.forma.radioControl))
    }

    var body: some View {
        // Fuera del lienzo: aquí se registra de qué estilo dependen y cambian con él.
        let tonos = (0...escala.niveles).map { EscalaAcento.color(escala.intensidad($0)) }
        let vacio = Estilo.lineaFuerte, marco = Estilo.texto, forma = Self.forma
        Canvas { lienzo, medida in
            let ancho = medida.width / CGFloat(columnas), alto = medida.height / CGFloat(filas)
            let hueco: CGFloat = min(ancho, alto) > 12 ? 2 : 1
            for fila in 0..<filas {
                for columna in 0..<columnas {
                    let celda = CGRect(x: CGFloat(columna) * ancho, y: CGFloat(fila) * alto, width: ancho, height: alto)
                        .insetBy(dx: hueco / 2, dy: hueco / 2)
                    let dato = punto(fila, columna), nivel = escala.nivel(dato?.peticiones ?? 0)
                    if nivel > 0 {
                        lienzo.fill(forma.path(in: celda), with: .color(tonos[nivel]))
                    } else {
                        let lado: CGFloat = hueco > 1 ? 3 : 2
                        lienzo.fill(Path(ellipseIn: CGRect(x: celda.midX - lado / 2, y: celda.midY - lado / 2, width: lado, height: lado)),
                                    with: .color(vacio))
                    }
                    if let senalada, dato?.id == senalada {
                        lienzo.stroke(forma.path(in: celda), with: .color(marco), lineWidth: 1.5)
                    }
                }
            }
        }
    }
}

/// Coloca cada rótulo donde empieza su tramo, medido en celdas.
private struct TramosIguales: Layout {
    let total: Int
    let salto: Int

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        CGSize(width: proposal.width ?? 0, height: subviews.map { $0.sizeThatFits(.unspecified).height }.max() ?? 0)
    }

    func placeSubviews(in marco: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let celda = marco.width / CGFloat(max(1, total))
        for (i, rotulo) in subviews.enumerated() {
            let medida = rotulo.sizeThatFits(.unspecified)
            let x = min(marco.minX + CGFloat(i * salto) * celda, marco.maxX - medida.width)
            rotulo.place(at: CGPoint(x: x, y: marco.minY), proposal: .unspecified)
        }
    }
}
