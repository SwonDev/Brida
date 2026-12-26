//
//  PistaVideoGaleria.swift — línea de tiempo propia del editor
//
//  Una pista neutra, sin controles del sistema: marca el avance, el cabezal y
//  el tramo A-B (o el recorte). Se busca con clic o arrastre; los extremos del
//  tramo se arrastran cuando el tramo es editable. Tokens de DESIGN.md.
//

import GestorModelosCore
import SwiftUI

struct PistaVideoGaleria: View {
    let duracion: Double
    let tiempo: Double
    /// Tramo marcado: bucle A-B o selección de recorte.
    var rango: RangoVideo?
    var rangoEditable = false
    var siglas = ("A", "B")
    let alBuscar: (Double) -> Void
    var alCambiarRango: ((RangoVideo) -> Void)?

    private enum Arrastre { case ninguno, cabezal, inicio, fin }
    @State private var arrastre: Arrastre = .ninguno
    @State private var ancho: CGFloat = 0
    @FocusState private var conFoco: Bool

    private let margen: CGFloat = 8
    private let alto: CGFloat = 40

    private var util: CGFloat { max(1, ancho - margen * 2) }
    private var fraccion: Double {
        guard duracion > 0 else { return 0 }
        return min(1, max(0, tiempo / duracion))
    }

    private func x(_ segundo: Double) -> CGFloat {
        guard duracion > 0 else { return margen }
        let f = min(1, max(0, segundo / duracion))
        return margen + CGFloat(f) * util
    }

    private func segundo(_ posicion: CGFloat) -> Double {
        guard duracion > 0 else { return 0 }
        let f = min(1, max(0, (posicion - margen) / util))
        return Double(f) * duracion
    }

    var body: some View {
        GeometryReader { geo in
            let anchoActual = geo.size.width
            ZStack(alignment: .topLeading) {
                fondo
                if duracion > 0, let rango, rango.duracion > 0 {
                    Rectangle()
                        .fill(Estilo.rellenoHover)
                        .frame(width: max(1, x(rango.fin) - x(rango.inicio)), height: 14)
                        .offset(x: x(rango.inicio), y: 13)
                    marca(rango.inicio, sigla: siglas.0, arrastrable: rangoEditable)
                    marca(rango.fin, sigla: siglas.1, arrastrable: rangoEditable)
                }
                if duracion > 0 {
                    Rectangle()
                        .fill(Estilo.textoEnfasis)
                        .frame(width: max(0, x(tiempo) - margen), height: 2)
                        .offset(x: margen, y: 19)
                    cabezal
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .onAppear { ancho = anchoActual }
            .onChange(of: anchoActual) { _, nuevo in ancho = nuevo }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { valor in
                        guard duracion > 0 else { return }
                        if arrastre == .ninguno {
                            arrastre = decidirArrastre(en: valor.startLocation.x)
                        }
                        aplicarArrastre(en: valor.location.x)
                    }
                    .onEnded { _ in arrastre = .ninguno }
            )
        }
        .frame(height: alto)
        .focusable()
        .focused($conFoco)
        .focusEffectDisabled()
        .overlay {
            if conFoco { Estilo.forma(.control).strokeBorder(Estilo.acento, lineWidth: 1).padding(-2) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(TextosZona02b.texto("zona02b.galeriapistavideogaleriaswift.001"))
        .accessibilityValue(accesible)
        .accessibilityAdjustableAction { direccion in
            let salto = direccion == .increment ? 1.0 : -1.0
            alBuscar(VideoEdicionNucleo.acotar(tiempo + salto, duracion: duracion))
        }
        .tooltipBrida(TextosZona02b.texto("zona02b.galeriapistavideogaleriaswift.002"))
    }

    private var accesible: String {
        var texto = TextosZona02b.texto("zona02b.galeriapistavideogaleriaswift.003", [String(describing: (VideoEdicionNucleo.textoTiempo(tiempo))), String(describing: (VideoEdicionNucleo.textoTiempo(duracion)))])
        if let rango {
            texto += TextosZona02b.texto("zona02b.galeriapistavideogaleriaswift.004", [String(describing: (VideoEdicionNucleo.textoTiempo(rango.inicio))), String(describing: (VideoEdicionNucleo.textoTiempo(rango.fin)))])
        }
        return texto
    }

    private func decidirArrastre(en posicion: CGFloat) -> Arrastre {
        guard rangoEditable, let rango else { return .cabezal }
        let distanciaInicio = abs(posicion - x(rango.inicio))
        let distanciaFin = abs(posicion - x(rango.fin))
        let distanciaCabezal = abs(posicion - x(tiempo))
        let minima = min(distanciaInicio, distanciaFin, distanciaCabezal)
        if minima > 12 { return .cabezal }
        if minima == distanciaInicio { return .inicio }
        if minima == distanciaFin { return .fin }
        return .cabezal
    }

    private func aplicarArrastre(en posicion: CGFloat) {
        let valor = segundo(posicion)
        switch arrastre {
        case .ninguno, .cabezal:
            alBuscar(valor)
        case .inicio:
            if let rango {
                let fin = rango.fin
                let inicio = min(valor, fin - VideoEdicionNucleo.duracionMinimaRango)
                alCambiarRango?(RangoVideo(inicio: max(0, inicio), fin: fin))
            }
        case .fin:
            if let rango {
                let inicio = rango.inicio
                let fin = max(valor, inicio + VideoEdicionNucleo.duracionMinimaRango)
                alCambiarRango?(RangoVideo(inicio: inicio, fin: min(duracion, fin)))
            }
        }
    }

    private var fondo: some View {
        Rectangle()
            .fill(Estilo.bordeControl)
            .frame(height: 2)
            .offset(y: 19)
            .padding(.horizontal, margen)
    }

    private var cabezal: some View {
        ZStack(alignment: .top) {
            Rectangle()
                .fill(Estilo.acento)
                .frame(width: 2, height: 18)
                .offset(y: 11)
            Rectangle()
                .fill(Estilo.acento)
                .frame(width: 7, height: 7)
                .offset(y: 6)
        }
        .offset(x: x(tiempo) - 1)
        .allowsHitTesting(false)
    }

    private func marca(_ segundoMarca: Double, sigla: String, arrastrable: Bool) -> some View {
        VStack(spacing: 1) {
            Text(sigla)
                .font(Estilo.mono(11))
                .foregroundStyle(Estilo.textoSecundario)
            Rectangle()
                .fill(Estilo.texto)
                .frame(width: 3, height: 16)
        }
        .frame(width: 14)
        .offset(x: x(segundoMarca) - 7, y: 4)
        .allowsHitTesting(false)
        .opacity(arrastrable ? 1 : 0.85)
    }
}
