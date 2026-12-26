//
//  VistaFormulaChatVLM.swift — cómo se dibuja una fórmula, sola o dentro de una frase
//

import AppKit
import SwiftUI

/// Dentro de una frase no caben dos pisos: las fracciones van con barra y las raíces con paréntesis.
@MainActor
enum FormulaEnFrase {
    /// `nil` si no se sabe leer o necesita más de una línea.
    static func atribuida(_ latex: String, escala: CGFloat = 1) -> AttributedString? {
        guard let pieza = LectorFormula.leer(latex) else { return nil }
        return componer(pieza, escala: escala, altura: 0)
    }

    private static func texto(_ t: String, _ letra: Estilo.LetraFormula, _ escala: CGFloat, _ altura: CGFloat) -> AttributedString {
        var hecho = AttributedString(t)
        hecho.font = Font(Estilo.nsFormula(letra, escala: escala))
        if altura != 0 { hecho.baselineOffset = altura }
        return hecho
    }

    private static func componer(_ pieza: PiezaFormula, escala: CGFloat, altura: CGFloat) -> AttributedString? {
        func recta(_ t: String) -> AttributedString { texto(t, .recta, escala, altura) }
        switch pieza {
        case .variable(let t): return texto(t, .cursiva, escala, altura)
        case .recta(let t): return recta(t)
        case .signo(let t): return recta("\u{2005}\(t)\u{2005}")
        case .hueco(let ancho): return recta(ancho == 0 ? "" : ancho < 0.5 ? "\u{2005}" : "\u{2003}")
        case .grupo(let piezas):
            var salida = AttributedString()
            for (indice, suya) in piezas.enumerated() {
                // Un menos al principio, o detrás de otro signo, va pegado a lo suyo.
                if case .signo(let t) = suya, indice == 0 || esSigno(piezas[indice - 1]) {
                    salida += recta(t)
                    continue
                }
                guard let hecha = componer(suya, escala: escala, altura: altura) else { return nil }
                salida += hecha
                if case .recta(let nombre) = suya, LectorFormula.Tablas.funciones.contains(nombre), indice + 1 < piezas.count { salida += recta("\u{2009}") }
            }
            return salida
        case .indices(let base, let sub, let sup):
            guard var salida = componer(base, escala: escala, altura: altura) else { return nil }
            let puntos = Estilo.nsFormula(.recta, escala: escala).pointSize
            for (indice, sube) in [(sub, -0.18), (sup, 0.36)] {
                guard let indice else { continue }
                guard let hecho = componer(indice, escala: escala * 0.72, altura: altura + puntos * sube) else { return nil }
                salida += hecho
            }
            return salida
        case .grande(let nombre, let sub, let sup):
            return componer(.indices(.recta(nombre), sub: sub, sup: sup), escala: escala, altura: altura).map { $0 + recta("\u{2009}") }
        case .fraccion(let arriba, let abajo):
            guard let uno = componer(cerrado(arriba), escala: escala, altura: altura),
                  let otro = componer(cerrado(abajo), escala: escala, altura: altura) else { return nil }
            return uno + recta("/") + otro
        case .raiz(let dentro, let indice):
            guard let suyo = componer(cerrado(dentro), escala: escala, altura: altura) else { return nil }
            var delante = AttributedString()
            if let indice {
                guard let hecho = componer(indice, escala: escala * 0.6, altura: altura + Estilo.nsFormula(.recta, escala: escala).pointSize * 0.4) else { return nil }
                delante = hecho
            }
            return delante + recta("√") + suyo
        case .acento(let base, let marca):
            // La combinante de cada marca, que se pone sobre la última letra.
            let combinantes = ["ˆ": "\u{0302}", "‾": "\u{0304}", "˜": "\u{0303}", "→": "\u{20D7}", "˙": "\u{0307}", "¨": "\u{0308}"]
            guard let combinante = combinantes[marca], case .variable(let letra) = base else { return nil }
            return texto(letra + combinante, .cursiva, escala, altura)
        case .delimitado(let abre, let dentro, let cierra):
            return componer(dentro, escala: escala, altura: altura).map { recta(abre) + $0 + recta(cierra) }
        case .matriz: return nil
        }
    }

    private static func esSigno(_ pieza: PiezaFormula) -> Bool { if case .signo = pieza { true } else { false } }

    /// Entre paréntesis si es más de una cosa: `(a + b)/2`.
    private static func cerrado(_ pieza: PiezaFormula) -> PiezaFormula {
        if case .grupo(let piezas) = pieza, piezas.count > 1, piezas.contains(where: esSigno) { return .delimitado("(", pieza, ")") }
        return pieza
    }
}

private extension VerticalAlignment {
    /// El eje de una fórmula: por donde pasan la raya de una fracción y el signo igual.
    enum Eje: AlignmentID {
        static func defaultValue(in d: ViewDimensions) -> CGFloat { d[VerticalAlignment.center] }
    }
    static let eje = VerticalAlignment(Eje.self)
}

/// Una fórmula en su propia línea. Si no cabe, se desplaza; si no se sabe leer, se enseña como vino.
struct VistaFormulaChatVLM: View {
    let latex: String

    var body: some View {
        Group {
            if let pieza = LectorFormula.leer(latex) {
                ViewThatFits(in: .horizontal) {
                    dibujo(pieza)
                    ScrollView(.horizontal) { dibujo(pieza) }.barrasBrida()
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(latex)
            } else {
                Text(verbatim: latex).font(Estilo.codigoConversacion).foregroundStyle(Estilo.textoEnfasis)
                    .fixedSize(horizontal: false, vertical: true)
                    .seleccionBrida()
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, Estilo.espacioMicro)
    }

    private func dibujo(_ pieza: PiezaFormula) -> some View {
        PiezaFormulaVista(pieza: pieza, escala: 1.15).foregroundStyle(Estilo.texto).padding(.horizontal, Estilo.espacioMicro).fixedSize()
    }
}

private struct PiezaFormulaVista: View {
    let pieza: PiezaFormula
    let escala: CGFloat

    private var puntos: CGFloat { Estilo.nsFormula(.recta, escala: escala).pointSize }

    var body: some View { AnyView(vista) }

    @ViewBuilder
    private var vista: some View {
        switch pieza {
        case .variable(let t): letra(t, .cursiva)
        case .recta(let t): letra(t, .recta).padding(.trailing, LectorFormula.Tablas.funciones.contains(t) ? puntos * 0.17 : 0)
        case .signo(let t): letra(t, .recta).padding(.horizontal, puntos * 0.25)
        case .hueco(let ancho): Color.clear.frame(width: puntos * ancho, height: 1)
        case .grupo(let piezas):
            HStack(alignment: .eje, spacing: 0) {
                ForEach(Array(piezas.enumerated()), id: \.offset) { indice, suya in
                    if case .signo(let t) = suya, indice == 0 || esSigno(piezas[indice - 1]) { letra(t, .recta) } else { hija(suya) }
                }
            }
        case .indices(let base, let sub, let sup):
            HStack(alignment: .eje, spacing: 0) {
                hija(base)
                VStack(alignment: .leading, spacing: sub == nil || sup == nil ? 0 : puntos * 0.12) {
                    if let sup { hija(sup, 0.7) }
                    if let sub { hija(sub, 0.7) }
                }
                .padding(.leading, puntos * 0.04)
                .alignmentGuide(.eje) { d in sub == nil ? d.height + puntos * 0.02 : sup == nil ? -puntos * 0.02 : d.height / 2 }
            }
        case .grande(let nombre, let sub, let sup):
            VStack(spacing: puntos * 0.06) {
                if let sup { hija(sup, 0.7) }
                let simbolo = nombre.count == 1
                Text(verbatim: nombre).font(Font(Estilo.nsFormula(.recta, escala: escala * (simbolo ? 1.6 : 1))))
                    .alignmentGuide(.eje) { d in d[.firstTextBaseline] - puntos * (simbolo ? 0.42 : 0.26) }
                if let sub { hija(sub, 0.7) }
            }
            .padding(.trailing, puntos * 0.18)
        case .fraccion(let arriba, let abajo):
            VStack(spacing: puntos * 0.14) {
                hija(arriba, 0.92)
                Rectangle().frame(height: max(1, puntos * 0.055)).alignmentGuide(.eje) { $0[VerticalAlignment.center] }
                hija(abajo, 0.92)
            }
            .fixedSize()
            .padding(.horizontal, puntos * 0.12)
        case .raiz(let dentro, let indice):
            HStack(alignment: .eje, spacing: 0) {
                hija(dentro)
                    .padding(.top, puntos * 0.16)
                    .padding(.trailing, puntos * 0.08)
                    .padding(.leading, puntos * 0.62)
                    .overlay { SignoRaiz(ancho: puntos * 0.55).stroke(style: .init(lineWidth: max(1, puntos * 0.055), lineJoin: .miter)) }
                    .overlay(alignment: .topLeading) { if let indice { hija(indice, 0.55).offset(x: -puntos * 0.02, y: -puntos * 0.08) } }
            }
            .padding(.leading, puntos * 0.08)
        case .acento(let base, let marca):
            hija(base).overlay(alignment: .top) {
                if marca == "‾" {
                    Rectangle().frame(height: max(1, puntos * 0.05)).offset(y: puntos * 0.08)
                } else {
                    letra(marca, .recta, 0.7).offset(y: -puntos * 0.3)
                }
            }
        case .delimitado(let abre, let dentro, let cierra): encerrado(abre, cierra) { hija(dentro) }
        case .matriz(let filas, let abre, let cierra, let alineada):
            encerrado(abre, cierra) {
                let columnas = filas.map(\.count).max() ?? 0
                Grid(alignment: abre == "{" ? .leading : .center, horizontalSpacing: alineada ? 0 : puntos * 0.9, verticalSpacing: puntos * 0.35) {
                    ForEach(Array(filas.enumerated()), id: \.offset) { _, fila in
                        GridRow(alignment: .eje) {
                            ForEach(0..<columnas, id: \.self) { columna in
                                hija(columna < fila.count ? fila[columna] : .grupo([]))
                                    .gridColumnAlignment(alineada ? (columna.isMultiple(of: 2) ? .trailing : .leading) : abre == "{" ? .leading : .center)
                            }
                        }
                    }
                }
            }
        }
    }

    private func esSigno(_ pieza: PiezaFormula) -> Bool { if case .signo = pieza { true } else { false } }

    private func hija(_ pieza: PiezaFormula, _ factor: CGFloat = 1) -> PiezaFormulaVista { PiezaFormulaVista(pieza: pieza, escala: max(0.62, escala * factor)) }

    private func letra(_ t: String, _ tipo: Estilo.LetraFormula, _ factor: CGFloat = 1) -> some View {
        Text(verbatim: t).font(Font(Estilo.nsFormula(tipo, escala: escala * factor)))
            .alignmentGuide(.eje) { d in d[.firstTextBaseline] - puntos * 0.26 }
    }

    /// Los paréntesis, tan altos como lo de dentro.
    private func encerrado(_ abre: String, _ cierra: String, @ViewBuilder _ dentro: () -> some View) -> some View {
        dentro()
            .padding(.leading, abre.isEmpty ? 0 : puntos * 0.42)
            .padding(.trailing, cierra.isEmpty ? 0 : puntos * 0.42)
            .overlay(alignment: .leading) { cierre(abre) }
            .overlay(alignment: .trailing) { cierre(cierra) }
    }

    @ViewBuilder
    private func cierre(_ signo: String) -> some View {
        if !signo.isEmpty {
            GeometryReader { g in
                let propio = Estilo.nsFormula(.recta, escala: escala), alto = max(g.size.height * 1.04, puntos)
                Text(verbatim: signo).font(Font(propio))
                    .fixedSize()
                    .scaleEffect(x: 1, y: max(1, alto / (puntos * 1.02)), anchor: .center)
                    .frame(width: g.size.width, height: g.size.height)
            }
            .frame(width: puntos * 0.4)
        }
    }
}

private nonisolated struct SignoRaiz: Shape {
    let ancho: CGFloat

    func path(in r: CGRect) -> Path {
        Path { p in
            p.move(to: CGPoint(x: r.minX, y: r.minY + r.height * 0.6))
            p.addLine(to: CGPoint(x: r.minX + ancho * 0.28, y: r.minY + r.height * 0.52))
            p.addLine(to: CGPoint(x: r.minX + ancho * 0.6, y: r.maxY - 1))
            p.addLine(to: CGPoint(x: r.minX + ancho, y: r.minY + 1))
            p.addLine(to: CGPoint(x: r.maxX, y: r.minY + 1))
        }
    }
}
