//
//  AjustesDeVista.swift — lo que macOS pide en Accesibilidad para ver mejor, en un solo sitio
//
//  Las vistas de la app y de la barra preguntan aquí y no a macOS: una captura o una prueba puede fijar la respuesta.
//

import SwiftUI

private struct ClaveBordesVisibles: EnvironmentKey {
    static let defaultValue: Bool? = nil
}

private struct ClaveSinSoloColor: EnvironmentKey {
    static let defaultValue: Bool? = nil
}

extension EnvironmentValues {
    /// Todo lo que se pulsa enseña su borde: con «Mostrar bordes» y también con «Aumentar contraste».
    public var bordesVisiblesBrida: Bool {
        get { self[ClaveBordesVisibles.self] ?? (accessibilityShowBorders || colorSchemeContrast == .increased) }
        set { self[ClaveBordesVisibles.self] = newValue }
    }

    /// Un estado no se distingue solo por su color: con «Distinguir sin color», cada uno tiene su forma.
    public var sinSoloColorBrida: Bool {
        get { self[ClaveSinSoloColor.self] ?? accessibilityDifferentiateWithoutColor }
        set { self[ClaveSinSoloColor.self] = newValue }
    }
}

/// La señal de un estado: un punto de su color. Con «Distinguir sin color», lo que va bien sigue siendo un punto, lo
/// que está en marcha es un rombo, lo que falla un triángulo y lo que no se sabe un aro.
public struct SenalDeEstado: View {
    public enum Forma: Sendable, CaseIterable { case bien, enMarcha, mal, sinSaber }

    let forma: Forma
    let color: Color
    let lado: CGFloat
    @Environment(\.sinSoloColorBrida) private var sinSoloColor

    public init(_ forma: Forma, color: Color, lado: CGFloat) {
        self.forma = forma
        self.color = color
        self.lado = lado
    }

    public var body: some View {
        // Con forma propia crece algo: a seis puntos un triángulo y un rombo se confunden.
        let lado = sinSoloColor ? self.lado + 3 : self.lado
        Group {
            switch sinSoloColor ? forma : .bien {
            case .bien: Circle().fill(color)
            case .enMarcha: Rombo().fill(color)
            case .mal: Triangulo().fill(color)
            case .sinSaber: Circle().strokeBorder(color, lineWidth: 2)
            }
        }
        .frame(width: lado, height: lado)
        .accessibilityHidden(true)
    }

    private struct Rombo: Shape {
        func path(in r: CGRect) -> Path {
            Path { $0.addLines([CGPoint(x: r.midX, y: r.minY), CGPoint(x: r.maxX, y: r.midY),
                                CGPoint(x: r.midX, y: r.maxY), CGPoint(x: r.minX, y: r.midY)]); $0.closeSubpath() }
        }
    }

    private struct Triangulo: Shape {
        func path(in r: CGRect) -> Path {
            Path { $0.addLines([CGPoint(x: r.midX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)]); $0.closeSubpath() }
        }
    }
}
