//
//  VisorImagenesChatVLM.swift — visor de las imágenes adjuntas del chat
//
//  Pasa de una imagen a otra con los botones, las flechas ← y → o el gesto de VoiceOver.
//  Escape lo cierra: es una hoja de Brida, como el resto.
//

import AppKit
import GestorModelosCore
import SwiftUI

/// Visor abierto: las imágenes del mensaje o del cuadro y en cuál se abre.
struct VisorImagenesChatVLM: Identifiable, Equatable {
    let id = UUID()
    let imagenes: [ReferenciaImagenConversacionVLM]
    let indice: Int
}

/// Lógica pura para moverse entre las imágenes de un visor (da la vuelta en los extremos).
enum NavegacionImagenesChatVLM {
    static func indiceValido(_ indice: Int, total: Int) -> Int {
        guard total > 0 else { return 0 }
        return min(max(0, indice), total - 1)
    }

    static func anterior(_ indice: Int, total: Int) -> Int {
        guard total > 1 else { return 0 }
        return (indiceValido(indice, total: total) - 1 + total) % total
    }

    static func siguiente(_ indice: Int, total: Int) -> Int {
        guard total > 1 else { return 0 }
        return (indiceValido(indice, total: total) + 1) % total
    }

    static func contador(indice: Int, total: Int) -> String {
        TextosZona02a.t("chat.imagen.contador", String(indiceValido(indice, total: total) + 1), String(max(0, total)))
    }
}

struct VisorImagenesChatVLMVista: View {
    let imagenes: [ReferenciaImagenConversacionVLM]
    @State private var indice: Int
    @Environment(\.cerrarBrida) private var cerrar
    @FocusState private var enfocado: Bool

    init(visor: VisorImagenesChatVLM) {
        imagenes = visor.imagenes
        _indice = State(initialValue: NavegacionImagenesChatVLM.indiceValido(visor.indice, total: visor.imagenes.count))
    }

    private var actual: ReferenciaImagenConversacionVLM? {
        imagenes.indices.contains(indice) ? imagenes[indice] : nil
    }

    private var contador: String { NavegacionImagenesChatVLM.contador(indice: indice, total: imagenes.count) }

    private var hayVarias: Bool { imagenes.count > 1 }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            cabecera
            imagen
            if let actual {
                Text(verbatim: actual.nombre)
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                    .lineLimit(1).truncationMode(.middle)
            }
            HStack(spacing: Estilo.espacioControl) {
                if hayVarias {
                    Button { irAnterior() } label: { HStack(spacing: 4) { IconoPixel(.muestraAnterior); Text(TextosZona02a.t("chat.imagen.anterior")) } }
                        .buttonStyle(.bridaSecundario)
                        .accessibilityLabel(TextosZona02a.t("chat.imagen.anterior"))
                    Button { irSiguiente() } label: { HStack(spacing: 4) { Text(TextosZona02a.t("chat.imagen.siguiente")); IconoPixel(.muestraSiguiente) } }
                        .buttonStyle(.bridaSecundario)
                        .accessibilityLabel(TextosZona02a.t("chat.imagen.siguiente"))
                }
                Spacer(minLength: 0)
                Button(TextosZona02a.t("comun.cerrar")) { cerrar() }
                    .buttonStyle(.bridaSecundario)
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(Estilo.espacioTarjeta)
        .frame(minWidth: 460, maxWidth: .infinity, alignment: .leading)
        .focusable()
        .focused($enfocado)
        .focusEffectDisabled()
        .onKeyPress(.leftArrow) { irAnterior(); return .handled }
        .onKeyPress(.rightArrow) { irSiguiente(); return .handled }
        .onAppear {
            DispatchQueue.main.async { enfocado = true }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(TextosZona02a.t("chat.imagen.visor"))
    }

    private var cabecera: some View {
        HStack(spacing: Estilo.espacioControl) {
            Text(TextosZona02a.t("chat.imagen.visor"))
                .font(Estilo.encabezado).foregroundStyle(Estilo.texto)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            if hayVarias {
                Text(contador)
                    .font(Estilo.mono(12)).monospacedDigit().foregroundStyle(Estilo.textoSecundario)
                    .accessibilityLabel(contador)
            }
        }
    }

    @ViewBuilder
    private var imagen: some View {
        if let actual, let pintada = ValidadorImagenChatVLM.previsualizar(actual) {
            Image(nsImage: pintada)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(maxWidth: 680, maxHeight: 420, alignment: .center)
                .frame(maxWidth: .infinity, minHeight: 200)
                .background(Estilo.relleno, in: Estilo.forma(.control))
                .accessibilityElement()
                .accessibilityLabel(TextosZona02a.t("chat.imagen.adjunta.accesible", actual.nombre))
                .accessibilityValue(contador)
                .accessibilityAdjustableAction { sentido in
                    if sentido == .increment { irSiguiente() } else { irAnterior() }
                }
        } else {
            HStack(spacing: Estilo.espacioControl) {
                IconoPixel(.imagenNoDisponible).foregroundStyle(Estilo.textoSecundario).accessibilityHidden(true)
                Text(TextosZona02a.t("chat.imagen.vista-previa-no-disponible"))
                    .font(Estilo.descripcion).foregroundStyle(Estilo.textoSecundario)
            }
            .frame(maxWidth: .infinity, minHeight: 160)
            .background(Estilo.relleno, in: Estilo.forma(.control))
        }
    }

    private func irAnterior() {
        indice = NavegacionImagenesChatVLM.anterior(indice, total: imagenes.count)
        AccessibilityNotification.Announcement(contador).post()
    }

    private func irSiguiente() {
        indice = NavegacionImagenesChatVLM.siguiente(indice, total: imagenes.count)
        AccessibilityNotification.Announcement(contador).post()
    }
}
