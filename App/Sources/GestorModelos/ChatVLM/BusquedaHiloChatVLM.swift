//
//  BusquedaHiloChatVLM.swift — ⌘F en la conversación abierta, y cuándo el hilo sigue a la respuesta
//

import GestorModelosCore
import SwiftUI

/// Los mensajes que se ven y llevan ese texto, del primero al último. No distingue mayúsculas ni tildes.
enum BusquedaHiloChatVLM {
    static func hallados(_ consulta: String, en mensajes: [MensajeConversacionVLM]) -> [UUID] {
        let buscada = consulta.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !buscada.isEmpty else { return [] }
        return mensajes.filter { mensaje in
            mensaje.visibleEnChat && (mensaje.texto.localizedStandardContains(buscada)
                || mensaje.documentos.contains { $0.nombre.localizedStandardContains(buscada) })
        }.map(\.id)
    }
}

/// Mientras llega texto, el hilo baja solo si se estaba leyendo el final.
nonisolated enum SeguimientoHilo {
    /// Lo que se puede haber subido y seguir al final.
    static let holgura: CGFloat = 48

    static func alFinal(_ medida: PlegadoCabecera.Medida) -> Bool {
        medida.bajado + medida.visible >= medida.contenido - holgura
    }

    /// Solo subir deja de seguir; que el texto crezca, no.
    static func siguiente(_ sigue: Bool, de antes: PlegadoCabecera.Medida, a ahora: PlegadoCabecera.Medida, aMano: Bool) -> Bool {
        if alFinal(ahora) { return true }
        let haSubido = ahora.bajado < antes.bajado - 0.5
        let mideLoMismo = ahora.contenido == antes.contenido && ahora.visible == antes.visible
        return haSubido && (aMano || mideLoMismo) ? false : sigue
    }
}

/// Va sobre la esquina del hilo, sin cambiarlo de tamaño. Retorno pasa al siguiente; con mayúsculas, al anterior.
struct BarraBuscarHilo: View {
    @Binding var texto: String
    let hallados: [UUID]
    @Binding var actual: UUID?
    let vecesPedida: Int
    let cerrar: () -> Void
    @State private var foco = true

    var body: some View {
        HStack(spacing: Estilo.espacioControl) {
            CampoBusquedaBrida(texto: $texto, indicacion: TextosZona02a.t("chat.hilo.buscar"),
                               identificadorAccesibleCampo: "chat.hilo.buscar",
                               alEnviar: { ir(NSEvent.modifierFlags.contains(.shift) ? -1 : 1) }, focoExterno: $foco)
                .frame(width: 260)
            Text(verbatim: cuenta)
                .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario).monospacedDigit()
                .frame(minWidth: 52, alignment: .leading)
            boton("chat.hilo.anterior", .ordenAscendente, paso: -1)
            boton("chat.hilo.siguiente", .ordenDescendente, paso: 1)
            Button(TextosZona02a.t("comun.cerrar"), action: cerrar).buttonStyle(.bridaSecundario)
        }
        .fixedSize()
        .padding(Estilo.espacioControl)
        .cajaFlotanteBrida(borde: Estilo.lineaFuerte)
        .onChange(of: hallados) { _, nuevos in
            if actual.map(nuevos.contains) != true { actual = nuevos.last }
        }
        .onChange(of: cuenta) { _, nueva in
            if !nueva.isEmpty { AccessibilityNotification.Announcement(nueva).post() }
        }
        .onChange(of: vecesPedida) { foco = true }
    }

    private var cuenta: String {
        if texto.allSatisfy(\.isWhitespace) { return "" }
        guard let actual, let indice = hallados.firstIndex(of: actual) else { return TextosZona02a.t("chat.hilo.nada") }
        return TextosZona02a.t("chat.hilo.cuenta", FormatoNumeros.entero(indice + 1), FormatoNumeros.entero(hallados.count))
    }

    private func boton(_ clave: String, _ icono: IconoBrida, paso: Int) -> some View {
        Button { ir(paso) } label: { IconoPixel(icono) }
            .buttonStyle(.bridaSecundario)
            .disabled(hallados.count < 2)
            .tooltipBrida(TextosZona02a.t(clave))
            .accessibilityLabel(TextosZona02a.t(clave))
    }

    private func ir(_ paso: Int) {
        guard !hallados.isEmpty else { return }
        let indice = actual.flatMap(hallados.firstIndex(of:)) ?? 0
        actual = hallados[((indice + paso) % hallados.count + hallados.count) % hallados.count]
    }
}

/// Sobre qué mensaje está el puntero. Aparte de la vista del hilo, para que moverlo no vuelva a dibujar la conversación.
@Observable
@MainActor
final class PunteroHiloChatVLM {
    private(set) var mensaje: UUID?

    func atender(_ encima: Bool, _ id: UUID) {
        if encima { mensaje = id } else if mensaje == id { mensaje = nil }
    }
}

/// Cuándo se escribió, y quién si fue un modelo. Ocupa siempre su sitio: al aparecer no mueve nada.
struct HoraMensajeChatVLM: View {
    let mensaje: MensajeConversacionVLM
    let modelo: String?
    let puntero: PunteroHiloChatVLM

    private var texto: String {
        let hora = Calendar.current.isDateInToday(mensaje.creado) ? FormatoNumeros.hora(mensaje.creado) : FormatoNumeros.fecha(mensaje.creado)
        return [hora, modelo].compactMap(\.self).joined(separator: " · ")
    }

    var body: some View {
        Text(verbatim: texto)
            // Transparente y no con opacidad cero, que la quitaría también de VoiceOver.
            .font(Estilo.procedencia).foregroundStyle(puntero.mensaje == mensaje.id ? Estilo.textoSecundario : .clear).monospacedDigit()
            .lineLimit(1).truncationMode(.middle)
            .accessibilityLabel(texto)
            .accessibilityIdentifier("chat.mensaje.hora")
    }
}

/// Una de las dos flechas de versión de un mensaje.
struct PasoVersionChatVLM: Hashable {
    let mensaje: UUID
    let siguiente: Bool
}

/// Adónde vuelven el teclado y VoiceOver tras cambiar de versión: a la flecha que se usaba o, si ya no lleva a nada, a la otra.
struct VueltaAVersionChatVLM: Equatable {
    let destino: PasoVersionChatVLM
    let conTeclado: Bool
    let conLector: Bool
}

/// «‹ 2/3 ›»: las versiones de un mensaje que quedaron al editarlo o al volver a responder.
struct VersionesMensajeVista: View {
    let versiones: VersionesMensajeVLM
    let mensaje: UUID
    let foco: FocusState<PasoVersionChatVLM?>.Binding
    let lector: AccessibilityFocusState<PasoVersionChatVLM?>.Binding
    let ir: (Int) -> Void

    var body: some View {
        HStack(spacing: 0) {
            boton("chat.version.anterior", .muestraAnterior, siguiente: false)
            Text(verbatim: TextosZona02a.t("chat.version.cuenta", String(versiones.actual + 1), String(versiones.total)))
                .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario).monospacedDigit()
                .accessibilityLabel(TextosZona02a.t("chat.version.accesible", String(versiones.actual + 1), String(versiones.total)))
            boton("chat.version.siguiente", .muestraSiguiente, siguiente: true)
        }
    }

    private func boton(_ clave: String, _ icono: IconoBrida, siguiente: Bool) -> some View {
        let indice = versiones.actual + (siguiente ? 1 : -1)
        let hay = (0..<versiones.total).contains(indice)
        return Button { ir(indice) } label: {
            IconoPixel(icono).foregroundStyle(hay ? Estilo.texto : Estilo.lineaFuerte)
                .frame(width: Estilo.altoControl, height: Estilo.altoControl)
                .contentShape(Rectangle())
        }
        .buttonStyle(EstiloBotonPlanoBrida())
        .disabled(!hay)
        .focused(foco, equals: PasoVersionChatVLM(mensaje: mensaje, siguiente: siguiente))
        .accessibilityFocused(lector, equals: PasoVersionChatVLM(mensaje: mensaje, siguiente: siguiente))
        .tooltipBrida(TextosZona02a.t(clave))
        .accessibilityLabel(TextosZona02a.t(clave))
    }
}
