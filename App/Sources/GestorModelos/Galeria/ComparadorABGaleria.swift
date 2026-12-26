//
//  ComparadorABGaleria.swift — cortinilla A/B entre dos imágenes de la Galería
//
//  Dos imágenes reales, una encima de otra, reveladas por una cortinilla
//  vertical: a la izquierda A y a la derecha B. Se arrastra con el ratón o se
//  ajusta con las flechas (Mayús acelera) y con las acciones de accesibilidad.
//  Las imágenes se decodifican con ImageIO fuera del hilo principal y cada una
//  conserva su proporción: comparar nunca deforma ni recorta una salida.
//

import AppKit
import Foundation
import GestorModelosCore
import SwiftUI

/// Una imagen del comparador, ya resuelta a una ruta legible.
struct ImagenComparador: Identifiable, Equatable, Sendable {
    let id: String
    let ruta: String
    let titulo: String
    let detalle: String
    /// Proporción declarada por la receta, para reservar el lienzo antes de decodificar.
    var proporcion: CGFloat = 1
}

/// Reglas puras de la cortinilla: sin vista ni estado, comprobables en pruebas.
nonisolated enum CortinaAB {
    /// Un borde mínimo deja siempre visible la manija y la imagen escondida.
    static let minimo: CGFloat = 0.02
    static let fraccionInicial: CGFloat = 0.5
    static let paso: CGFloat = 0.02
    static let pasoAmplio: CGFloat = 0.10

    static func limitar(_ fraccion: CGFloat) -> CGFloat {
        guard fraccion.isFinite else { return fraccionInicial }
        return min(1 - minimo, max(minimo, fraccion))
    }

    /// Fracción del ancho donde cae el puntero; 0,5 si aún no hay ancho.
    static func fraccion(x: CGFloat, ancho: CGFloat) -> CGFloat {
        guard ancho > 0 else { return fraccionInicial }
        return limitar(x / ancho)
    }

    static func ajustar(_ fraccion: CGFloat, pasos: Int, amplio: Bool = false) -> CGFloat {
        limitar(fraccion + CGFloat(pasos) * (amplio ? pasoAmplio : paso))
    }

    /// Proporción del lienzo común: la de la imagen más ancha, acotada para que
    /// dos proporciones extremas no dejen una franja inútil.
    static func proporcion(anchoA: CGFloat, altoA: CGFloat, anchoB: CGFloat, altoB: CGFloat) -> CGFloat {
        let proporciones = [(anchoA, altoA), (anchoB, altoB)].compactMap { ancho, alto -> CGFloat? in
            guard ancho > 0, alto > 0, ancho.isFinite, alto.isFinite else { return nil }
            return ancho / alto
        }
        guard let mayor = proporciones.max() else { return 3 / 2 }
        return min(3, max(1 / 2, mayor))
    }

    static func porcentaje(_ fraccion: CGFloat) -> Int {
        Int((limitar(fraccion) * 100).rounded())
    }
}

struct ComparadorABGaleria: View {
    let a: ImagenComparador
    let b: ImagenComparador
    var fraccionInicial: CGFloat = CortinaAB.fraccionInicial
    /// Alto útil de la sección, para que el lienzo y el pie quepan sin recortes.
    var altoDisponible: CGFloat = 0
    let alIntercambiar: () -> Void
    let alVolver: () -> Void

    @State private var fraccion: CGFloat
    @State private var anchoLienzo: CGFloat = 0

    init(a: ImagenComparador, b: ImagenComparador,
         fraccionInicial: CGFloat = CortinaAB.fraccionInicial,
         altoDisponible: CGFloat = 0,
         alIntercambiar: @escaping () -> Void, alVolver: @escaping () -> Void) {
        self.a = a
        self.b = b
        self.fraccionInicial = fraccionInicial
        self.altoDisponible = altoDisponible
        self.alIntercambiar = alIntercambiar
        self.alVolver = alVolver
        _fraccion = State(initialValue: CortinaAB.limitar(fraccionInicial))
    }

    private var altoLienzo: CGFloat {
        // Barra, etiquetas, pie, separaciones y relleno: el lienzo no puede
        // comerse el pie ni recortarse contra el borde de la sección.
        let altoCromo: CGFloat = 158
        let porAlto = altoDisponible > 0 ? altoDisponible - altoCromo : 720
        return min(720, max(280, porAlto))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            barra
            etiquetas
            LienzoComparadorAB(a: a, b: b, fraccion: $fraccion)
                .cajaBrida()
                .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { ancho in
                    anchoLienzo = ancho
                }
                .frame(maxWidth: .infinity, maxHeight: altoLienzo, alignment: .center)
            pie
        }
        .padding(Estilo.espacioGrupo)
        .background(Estilo.relleno)
        .onExitCommand(perform: alVolver)
    }

    // MARK: - Barra

    private var barra: some View {
        HStack(alignment: .center, spacing: Estilo.espacioControl) {
            Button {
                alVolver()
            } label: {
                HStack(spacing: 4) {
                    IconoPixel(.cerrar)
                    Text(TextosZona02b.texto("zona02b.galeriacomparadorabgaleriaswift.001"))
                }
                .font(Estilo.ayuda)
                .foregroundStyle(Estilo.textoSecundario)
            }
            .buttonStyle(EstiloBotonPlanoBrida())
            .tooltipBrida(TextosZona02b.texto("zona02b.galeriacomparadorabgaleriaswift.002"))
            .accessibilityLabel(TextosZona02b.texto("zona02b.galeriacomparadorabgaleriaswift.003"))
            .keyboardShortcut(.cancelAction)

            ReglaBrida(vertical: true, color: Estilo.lineaFuerte).frame(height: Estilo.altoControl)

            Text(TextosZona02b.texto("zona02b.galeriacomparadorabgaleriaswift.004")).font(Estilo.mono(13)).foregroundStyle(Estilo.texto)
                .accessibilityAddTraits(.isHeader)

            Spacer(minLength: Estilo.espacioGrupo)

            Button(TextosZona02b.texto("zona02b.galeriacomparadorabgaleriaswift.005")) { fraccion = CortinaAB.fraccionInicial }
                .buttonStyle(.bridaSecundario)
                .tooltipBrida(TextosZona02b.texto("zona02b.galeriacomparadorabgaleriaswift.006"))
            Button(TextosZona02b.texto("zona02b.galeriacomparadorabgaleriaswift.007")) { alIntercambiar() }
                .buttonStyle(.bridaSecundario)
                .tooltipBrida(TextosZona02b.texto("zona02b.galeriacomparadorabgaleriaswift.008"))
        }
    }

    private var etiquetas: some View {
        HStack(alignment: .top, spacing: Estilo.espacioGrupo) {
            etiqueta("A", imagen: a, alineacion: .leading)
            Spacer(minLength: Estilo.espacioGrupo)
            etiqueta("B", imagen: b, alineacion: .trailing)
        }
        .frame(width: anchoLienzo > 0 ? anchoLienzo : nil)
        .frame(maxWidth: .infinity, alignment: .center)
    }

    private func etiqueta(_ letra: String, imagen: ImagenComparador,
                          alineacion: HorizontalAlignment) -> some View {
        VStack(alignment: alineacion, spacing: 3) {
            Text(letra)
                .font(Estilo.mono(11))
                .foregroundStyle(Estilo.texto)
                .padding(.horizontal, 6)
                .frame(minHeight: 20)
                .background { FondoInsignia(color: Estilo.bordeControl, neutra: true) }
                .accessibilityHidden(true)
            Text(imagen.titulo)
                .font(Estilo.mono(12))
                .foregroundStyle(Estilo.texto)
                .lineLimit(2)
                .multilineTextAlignment(alineacion == .trailing ? .trailing : .leading)
                .fixedSize(horizontal: false, vertical: true)
            Text(imagen.detalle)
                .font(Estilo.ayuda)
                .foregroundStyle(Estilo.textoSecundario)
                .lineLimit(1)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(TextosZona02b.texto("zona02b.galeriacomparadorabgaleriaswift.009", [String(describing: (letra)), String(describing: (imagen.titulo)), String(describing: (imagen.detalle))]))
    }

    private var pie: some View {
        HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioGrupo) {
            Text(TextosZona02b.texto("zona02b.galeriacomparadorabgaleriaswift.017"))
                .font(Estilo.ayuda)
                .foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: Estilo.espacioGrupo)
            Text(TextosZona02b.texto("zona02b.galeriacomparadorabgaleriaswift.018", [String(describing: (CortinaAB.porcentaje(fraccion))), String(describing: (100 - CortinaAB.porcentaje(fraccion)))]))
                .font(Estilo.mono(11))
                .monospacedDigit()
                .foregroundStyle(Estilo.texto)
                .accessibilityLabel(TextosZona02b.texto("zona02b.galeriacomparadorabgaleriaswift.019", [String(describing: (CortinaAB.porcentaje(fraccion))), String(describing: (100 - CortinaAB.porcentaje(fraccion)))]))
        }
        .frame(width: anchoLienzo > 0 ? anchoLienzo : nil)
        .frame(maxWidth: .infinity, alignment: .center)
    }
}

/// Las dos imágenes con su cortinilla, sin nada alrededor: lo comparten la Galería y el lienzo del Estudio.
struct LienzoComparadorAB: View {
    let a: ImagenComparador
    let b: ImagenComparador
    @Binding var fraccion: CGFloat
    /// `false` si el sitio ya tiene su medida y las imágenes se encajan en él.
    var ajustaProporcion = true

    @State private var imagenes: [String: NSImage] = [:]
    @State private var cargando = true
    @State private var fallo = false
    @State private var intento = 0
    @FocusState private var conFoco: Bool

    var body: some View {
        Group {
            if ajustaProporcion { contenido.aspectRatio(proporcionLienzo, contentMode: .fit) } else { contenido }
        }
        .task(id: claveCarga) { await cargarImagenes() }
    }

    /// Las dos imágenes mandan, en cualquier orden: intercambiar A y B no
    /// vuelve a decodificar ni parpadea.
    private var claveCarga: String {
        ([a.id, b.id].sorted().joined(separator: "|")) + "|\(intento)"
    }

    private var imagenA: NSImage? { imagenes[a.id] }
    private var imagenB: NSImage? { imagenes[b.id] }

    private var proporcionLienzo: CGFloat {
        let tamanoA = imagenA?.size ?? .zero
        let tamanoB = imagenB?.size ?? .zero
        let anchoA = tamanoA.width > 0 ? tamanoA.width : a.proporcion
        let altoA = tamanoA.height > 0 ? tamanoA.height : 1
        let anchoB = tamanoB.width > 0 ? tamanoB.width : b.proporcion
        let altoB = tamanoB.height > 0 ? tamanoB.height : 1
        return CortinaAB.proporcion(anchoA: anchoA, altoA: altoA,
                                    anchoB: anchoB, altoB: altoB)
    }

    @ViewBuilder
    private var contenido: some View {
        if cargando {
            VStack(spacing: Estilo.espacioControl) {
                Rectangle()
                    .fill(Estilo.relleno)
                    .marcoBrida()
                    .pulsoEsqueleto()
                Text(TextosZona02b.texto("zona02b.galeriacomparadorabgaleriaswift.010"))
                    .font(Estilo.cuerpo)
                    .foregroundStyle(Estilo.textoCuerpo)
            }
            .padding(Estilo.espacioControl)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(TextosZona02b.texto("zona02b.galeriacomparadorabgaleriaswift.011"))
            .accessibilityAddTraits(.updatesFrequently)
        } else if fallo {
            VStack(spacing: Estilo.espacioControl) {
                IconoPixel(.imagenNoDisponible, tamano: .grande)
                    .foregroundStyle(Estilo.iconoTerciario)
                Text(TextosZona02b.texto("zona02b.galeriacomparadorabgaleriaswift.012"))
                    .font(Estilo.cuerpo)
                    .foregroundStyle(Estilo.textoSecundario)
                Button(TextosZona02b.texto("zona02b.galeriacomparadorabgaleriaswift.013")) { intento += 1 }
                    .buttonStyle(.bridaSecundario)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            GeometryReader { geo in
                let ancho = max(geo.size.width, 1)
                let x = ancho * fraccion
                ZStack {
                    if let imagenA {
                        Image(nsImage: imagenA)
                            .resizable()
                            .interpolation(.high)
                            .scaledToFit()
                            .frame(width: ancho, height: geo.size.height)
                            // Con proporciones distintas, A no asoma por los márgenes de B.
                            .mask(alignment: .leading) { Rectangle().frame(width: x) }
                            .accessibilityHidden(true)
                    }
                    if let imagenB {
                        Image(nsImage: imagenB)
                            .resizable()
                            .interpolation(.high)
                            .scaledToFit()
                            .frame(width: ancho, height: geo.size.height)
                            .mask(alignment: .trailing) {
                                Rectangle().frame(width: max(0, ancho - x))
                            }
                            .accessibilityHidden(true)
                    }
                    Rectangle()
                        .fill(Estilo.superficie.opacity(0.92))
                        .frame(width: 3)
                        .position(x: x, y: geo.size.height / 2)
                        .accessibilityHidden(true)
                    Rectangle()
                        .fill(Estilo.texto)
                        .frame(width: 1)
                        .position(x: x, y: geo.size.height / 2)
                        .accessibilityHidden(true)
                    ManijaCortinaAB()
                        .position(x: min(max(x, 16), ancho - 16), y: geo.size.height / 2)
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { valor in
                            fraccion = CortinaAB.fraccion(x: valor.location.x, ancho: ancho)
                        }
                )
                .focusable()
                .focused($conFoco)
                .focusEffectDisabled()
                .onKeyPress { pulsacion in
                    let amplio = pulsacion.modifiers.contains(.shift)
                    switch pulsacion.key {
                    case .leftArrow:
                        fraccion = CortinaAB.ajustar(fraccion, pasos: -1, amplio: amplio)
                        return .handled
                    case .rightArrow:
                        fraccion = CortinaAB.ajustar(fraccion, pasos: 1, amplio: amplio)
                        return .handled
                    case .home:
                        fraccion = CortinaAB.minimo
                        return .handled
                    case .end:
                        fraccion = 1 - CortinaAB.minimo
                        return .handled
                    default:
                        return .ignored
                    }
                }
                .overlay {
                    Estilo.forma(.control).strokeBorder(conFoco ? Estilo.acento : Color.clear, lineWidth: 2)
                        .allowsHitTesting(false)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(TextosZona02b.texto("zona02b.galeriacomparadorabgaleriaswift.014"))
                .accessibilityValue(TextosZona02b.texto("zona02b.galeriacomparadorabgaleriaswift.015", [String(describing: (CortinaAB.porcentaje(fraccion))), String(describing: (100 - CortinaAB.porcentaje(fraccion)))]))
                .accessibilityHint(TextosZona02b.texto("zona02b.galeriacomparadorabgaleriaswift.016"))
                .accessibilityAdjustableAction { direccion in
                    switch direccion {
                    case .increment:
                        fraccion = CortinaAB.ajustar(fraccion, pasos: 1)
                    case .decrement:
                        fraccion = CortinaAB.ajustar(fraccion, pasos: -1)
                    @unknown default:
                        break
                    }
                }
            }
        }
    }

    private func cargarImagenes() async {
        fallo = false
        // Al cambiar solo una de las dos, la otra sigue a la vista mientras llega.
        cargando = imagenes[a.id] == nil && imagenes[b.id] == nil
        var nuevas = imagenes.filter { [a.id, b.id].contains($0.key) }
        for imagen in [a, b] where nuevas[imagen.id] == nil {
            let ruta = imagen.ruta
            let leida = await Task.detached(priority: .userInitiated) {
                GaleriaGeneraciones.miniatura(URL(fileURLWithPath: ruta), lado: 3072)
            }.value
            guard !Task.isCancelled else { return }
            if let leida { nuevas[imagen.id] = NSImage(cgImage: leida, size: NSSize(width: leida.width, height: leida.height)) }
        }
        imagenes = nuevas
        cargando = false
        fallo = imagenes[a.id] == nil || imagenes[b.id] == nil
    }
}

/// Manija de la cortinilla: el cuadrado recto de siempre con los dos iconos
/// del catálogo que indican el arrastre horizontal (← →), sin trazos a mano.
private struct ManijaCortinaAB: View {
    var body: some View {
        ZStack {
            Rectangle().fill(Estilo.superficie)
            Estilo.forma(.panel).strokeBorder(Estilo.texto, lineWidth: 1)
            HStack(spacing: 0) {
                IconoPixel(.muestraAnterior)
                Rectangle().fill(Estilo.texto).frame(width: 1, height: 12)
                IconoPixel(.muestraSiguiente)
            }
        }
        .frame(width: 32, height: 32)
    }
}
