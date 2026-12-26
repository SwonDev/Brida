//
//  BandaVozAsistente.swift — hablar con el Asistente: el cuadro del chat mientras se habla y su aviso en el resto de Brida
//
//  Ocupa el sitio del cuadro de escribir. Dice en palabras si escucha, piensa o habla, enseña lo último que ha entendido y
//  tiene siempre a mano cómo terminar. Con otra sección delante, una banda bajo la barra superior recuerda que sigue
//  escuchando: el micrófono nunca está abierto sin que se vea.
//

import GestorModelosCore
import SwiftUI

extension VozAsistente {
    /// Qué está pasando. «Te escucho» solo si de verdad entra sonido.
    var titulo: String {
        switch fase {
        case .parada, .preparando: TextosZona02a.t("voz.asistente.preparando")
        case .escuchando:
            switch entrada {
            case .oye: TextosZona02a.t("voz.asistente.escuchando")
            case .esperando: TextosZona02a.t("voz.asistente.audio.abriendo")
            case .cambiando: TextosZona02a.t("voz.asistente.audio.cambiando.titulo")
            case .muda: TextosZona02a.t("voz.asistente.audio.sin-sonido.titulo")
            }
        case .pensando: TextosZona02a.t("voz.asistente.pensando")
        case .hablando: TextosZona02a.t("voz.asistente.hablando")
        case .error: TextosZona02a.t("voz.asistente.error")
        }
    }

    /// Qué le pasa al micrófono y qué hacer. Se va solo en cuanto vuelve a entrar sonido, sin tocar los demás avisos.
    var avisoEntrada: String? {
        guard activa else { return nil }
        switch entrada {
        case .oye, .esperando: return nil
        case .cambiando: return TextosZona02a.t("voz.asistente.audio.cambiando")
        case let .muda(nombre?): return TextosZona02a.t("voz.asistente.audio.sin-sonido", nombre)
        case .muda(nil): return TextosZona02a.t("voz.asistente.audio.sin-sonido.sin-nombre")
        }
    }

    fileprivate var dibujo: EstadoVozEfecto {
        switch fase {
        case .parada: .inactivo
        case .preparando, .pensando: .pensando
        case .escuchando: entrada == .oye ? .escuchando : .pensando
        case .hablando: .hablando
        case .error: .error
        }
    }
}

/// El dibujo del nivel: el del micrófono mientras escucha y el de la voz mientras habla.
private struct NivelVozAsistente: View {
    let voz: VozAsistente

    var body: some View {
        VoicePixel(estado: voz.dibujo, nivel: nil,
                     nivelEnVivo: { [voz] in
                         guard voz.dibujo.conSenal else { return nil }
                         return Double(voz.fase == .hablando ? voz.nivelSalida : voz.nivelEntrada)
                     }, conEtiqueta: false)
    }
}

struct BandaVozAsistente: View {
    let voz: VozAsistente
    let lote: AlmacenLoteDescarga
    /// Empieza a escuchar con los nombres que conviene que entienda.
    let empezar: () -> Void
    let cerrar: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            if lote.completo || voz.activa { conversacion } else { descarga }
        }
        .padding(.vertical, Estilo.espacioControl)
        .padding(.horizontal, Estilo.espacioTarjeta)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Estilo.superficie, in: Estilo.forma(.control))
        .overlay { Estilo.forma(.control).strokeBorder(voz.activa ? Estilo.acento : Estilo.bordeControl, lineWidth: Estilo.grosorLinea) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(TextosZona02a.t("voz.asistente.accesible"))
        .modifier(AnunciosVoz(voz: voz))
    }

    private var conversacion: some View {
        HStack(alignment: .center, spacing: Estilo.espacioTarjeta) {
            NivelVozAsistente(voz: voz)
            VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                Text(voz.titulo).font(Estilo.encabezado).foregroundStyle(voz.fase == .error ? Estilo.estadoError : Estilo.texto)
                    .contentTransition(.opacity)
                Text(verbatim: detalle).font(Estilo.descripcion).foregroundStyle(Estilo.textoSecundario)
                    .lineLimit(voz.fase == .error ? 5 : 2).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if !voz.activa {
                MenuBrida(TextosZona02a.t("voz.asistente.voz"), opciones: VozSherry.allCases.map { ($0, $0.nombre) },
                          seleccion: Binding(get: { voz.voz }, set: { voz.voz = $0 }), mostrarEtiqueta: false)
                Button(TextosZona02a.t("voz.asistente.reintentar"), action: empezar).buttonStyle(.bridaPrimario)
            }
            Button(TextosZona02a.t(voz.activa ? "voz.asistente.terminar" : "voz.asistente.cerrar"), action: cerrar)
                .buttonStyle(.bridaSecundario)
                .keyboardShortcut(.cancelAction)
                .accessibilityLabel(TextosZona02a.t("voz.asistente.terminar.accesible"))
        }
        .frame(minHeight: Estilo.altoControl * 2)
    }

    private var detalle: String {
        if let aviso = voz.avisoEntrada ?? voz.aviso { return aviso }
        if !voz.oido.isEmpty { return TextosZona02a.t("voz.asistente.oido", voz.oido) }
        if voz.fase == .preparando { return TextosZona02a.t("voz.asistente.pista.preparando") }
        let pista = TextosZona02a.t("voz.asistente.pista")
        // En chino, tras el punto no va espacio.
        return voz.quienContesta.map { $0 + ($0.hasSuffix("。") ? "" : " ") + pista } ?? pista
    }

    /// La primera vez: qué se descarga, con qué condiciones y cómo va. Empieza sola: quien ha pulsado «Hablar» ya lo ha pedido.
    private var descarga: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                Text(TextosZona02a.t("voz.asistente.falta.titulo")).font(Estilo.encabezado).foregroundStyle(Estilo.texto)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                Button(TextosZona02a.t("voz.asistente.cerrar"), action: cerrar).buttonStyle(.bridaSecundario)
                    .keyboardShortcut(.cancelAction)
            }
            Text(TextosZona02a.t("voz.asistente.falta.texto")).font(Estilo.descripcion).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
            PanelLoteDescarga(almacen: lote, sola: true, alCompletar: empezar)
        }
    }
}

/// Solo cuándo empieza a escuchar, qué le pasa al micrófono y si se para. Anunciar cada turno haría hablar a VoiceOver encima de la
/// conversación.
private struct AnunciosVoz: ViewModifier {
    let voz: VozAsistente

    func body(content: Content) -> some View {
        content
            .onChange(of: voz.fase) { _, fase in
                if fase == .error { anunciar(voz.aviso ?? voz.titulo) }
            }
            .onChange(of: voz.entrada) { _, entrada in
                guard voz.activa else { return }
                if let aviso = voz.avisoEntrada {
                    anunciar(aviso)
                } else if entrada == .oye, voz.fase == .escuchando {
                    anunciar(voz.titulo)
                }
            }
    }

    private func anunciar(_ texto: String) { AccessibilityNotification.Announcement(texto).post() }
}

/// La conversación hablada en marcha, para que se vea desde cualquier sección.
@Observable
final class VozEnMarcha {
    static let compartida = VozEnMarcha()
    var voz: VozAsistente?
}

struct BandaVozEnMarcha: View {
    @Environment(EstadoSecciones.self) private var secciones

    var body: some View {
        // Si se ha parado sola con otra sección delante, aquí se dice por qué.
        if let voz = VozEnMarcha.compartida.voz, voz.activa || voz.fase == .error, secciones.seccion.id != "asistente" {
            BandaVozEstado(voz: voz) {
                if let asistente = Seccion.todasPorId["asistente"] { secciones.seleccionar(asistente) }
            }
        }
    }
}

struct BandaVozEstado: View {
    let voz: VozAsistente
    let volver: () -> Void

    var body: some View {
        HStack(spacing: Estilo.espacioGrupo) {
            NivelVozAsistente(voz: voz)
            Text(verbatim: texto).font(Estilo.cuerpo).foregroundStyle(voz.fase == .error ? Estilo.estadoError : Estilo.textoCuerpo)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(TextosZona02a.t("voz.asistente.volver"), action: volver).buttonStyle(.bridaSecundario)
            Button(TextosZona02a.t(voz.activa ? "voz.asistente.terminar" : "voz.asistente.cerrar")) { Task { await voz.terminar() } }
                .buttonStyle(.bridaSecundario)
                .accessibilityLabel(TextosZona02a.t(voz.activa ? "voz.asistente.terminar.accesible" : "voz.asistente.cerrar"))
        }
        .padding(.horizontal, Estilo.espacioMargen)
        .padding(.vertical, Estilo.espacioControl)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Estilo.superficie)
        .accessibilityElement(children: .contain)
        .modifier(AnunciosVoz(voz: voz))
    }

    private var texto: String {
        if voz.fase == .error { return voz.aviso ?? voz.titulo }
        return voz.avisoEntrada ?? TextosZona02a.t("voz.asistente.banda", voz.titulo)
    }
}
