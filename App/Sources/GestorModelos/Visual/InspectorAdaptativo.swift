//
//  InspectorAdaptativo.swift — la ficha de lo elegido, en una columna que empuja la lista
//
//  Es siempre una columna (300–360 pt) que empuja la rejilla; no hay hoja superpuesta que tape las tarjetas ni
//  cabecera flotante. La dibuja Brida y no `.inspector`: el del sistema pinta su propio fondo detrás de la pieza y
//  rehace la barra de título al montarse, que era lo que descolocaba los semáforos. Se ensancha arrastrando su borde y
//  Esc la cierra. `anchoMinimoInspectorLateral` sigue marcando cuándo las filas se apilan en dos líneas.
//

import GestorModelosCore
import SwiftUI

extension Estilo {
    /// Ancho de contenido por debajo del cual las filas de lista se apilan en dos líneas.
    static let anchoMinimoInspectorLateral: CGFloat = 1100
}

extension View {
    /// Inspector nativo de columna (300–360 pt), que empuja el contenido.
    func inspectorAdaptativo<Panel: View>(
        abierto: Binding<Bool>, alCerrar: @escaping () -> Void = {},
        @ViewBuilder panel: @escaping () -> Panel
    ) -> some View {
        modifier(InspectorAdaptativo(abierto: abierto, panel: panel, alCerrar: alCerrar))
    }
}

struct InspectorAdaptativo<Panel: View>: ViewModifier {
    @Binding var abierto: Bool
    let panel: () -> Panel
    let alCerrar: () -> Void
    @Environment(\.reducirMovimientoBrida) private var reducirMovimiento

    /// No crea un inspector vacío cuando aún no hay una selección.
    static func debeMostrar(abierto: Bool, seleccionado: String?) -> Bool {
        abierto && seleccionado != nil
    }

    /// Lo que la persona dejó de ancho.
    @AppStorage("vista.inspector.ancho") private var anchoElegido = Double(Estilo.anchoInspectorIdeal)
    @State private var alEmpezar: Double?

    /// Dentro de sus límites, que crecen con la letra. Función pura (pruebas).
    static func ancho(_ pedido: Double) -> CGFloat {
        min(Estilo.anchoInspectorMax, max(Estilo.anchoInspectorMin, CGFloat(pedido)))
    }

    /// El borde que se arrastra para ensanchar la ficha.
    private var asa: some View {
        Color.clear
            .frame(width: 8)
            .contentShape(Rectangle())
            .pointerStyle(.columnResize)
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { gesto in
                    let desde = alEmpezar ?? Double(Self.ancho(anchoElegido))
                    alEmpezar = desde
                    anchoElegido = Double(Self.ancho(desde - gesto.translation.width))
                }
                .onEnded { _ in alEmpezar = nil })
            .accessibilityHidden(true)
    }

    func body(content: Content) -> some View {
        HStack(spacing: 0) {
            content.llenaElHueco()
            ZStack {
                if abierto {
                    panel()
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .planoDeFicha(.alLado)
                        .overlay(alignment: .leading) { asa }
                        .frame(width: Self.ancho(anchoElegido))
                        // La lista ya ocupa su ancho nuevo; solo se mueve la ficha.
                        .transition(reducirMovimiento ? .opacity : .entraDesde(.trailing, reducir: false))
                }
            }
            .animation(MovimientoBrida.fundido(abierto ? .entrada : .salida, reducir: reducirMovimiento), value: abierto)
        }
        // Esc cierra la ficha desde cualquier control de la sección.
        .onExitCommand { abierto = false }
        .accessibilityAction(.escape) { abierto = false }
        .onChange(of: abierto) { antes, ahora in
            if antes && !ahora { alCerrar() }
        }
    }
}

// MARK: - Fila que salta de línea

/// Controles en fila que saltan de línea, con separación uniforme y compacta.
struct FlujoBrida: Layout {
    var espacio: CGFloat = 8

    /// Mide lo que ocupa en vez de todo el ancho ofrecido.
    var ajustado = false

    private func colocar(ancho: CGFloat, subviews: Subviews) -> (posiciones: [CGPoint], tamano: CGSize) {
        var x: CGFloat = 0, y: CGFloat = 0, altoFila: CGFloat = 0, maxX: CGFloat = 0
        var posiciones: [CGPoint] = [], fila: [(indice: Int, alto: CGFloat)] = []
        // Una insignia y un botón de la misma fila se centran entre sí.
        func cerrarFila() {
            for pieza in fila { posiciones[pieza.indice].y = y + (altoFila - pieza.alto) / 2 }
            fila = []
        }
        for (indice, sub) in subviews.enumerated() {
            let t = sub.sizeThatFits(.unspecified)
            if x > 0, x + t.width > ancho {
                cerrarFila()
                x = 0; y += altoFila + espacio; altoFila = 0
            }
            posiciones.append(CGPoint(x: x, y: y))
            fila.append((indice, t.height))
            x += t.width + espacio
            altoFila = max(altoFila, t.height)
            maxX = max(maxX, x - espacio)
        }
        cerrarFila()
        return (posiciones, CGSize(width: maxX, height: y + altoFila))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let ancho = proposal.width ?? .infinity
        let r = colocar(ancho: ancho.isFinite ? ancho : 10_000, subviews: subviews)
        return CGSize(width: ajustado ? r.tamano.width : proposal.width ?? r.tamano.width, height: r.tamano.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let r = colocar(ancho: bounds.width, subviews: subviews)
        for (indice, sub) in subviews.enumerated() {
            sub.place(at: CGPoint(x: bounds.minX + r.posiciones[indice].x, y: bounds.minY + r.posiciones[indice].y),
                      anchor: .topLeading, proposal: .unspecified)
        }
    }
}
