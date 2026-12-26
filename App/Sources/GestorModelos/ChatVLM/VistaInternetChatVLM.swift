//
//  VistaInternetChatVLM.swift — la pregunta antes de buscar y las fuentes de una respuesta
//

import AppKit
import GestorModelosCore
import SwiftUI

/// La conversación tiene algo de la persona: ve el texto exacto que saldría y decide.
struct PreguntaInternetVista: View {
    let pregunta: PreguntaInternetChatVLM
    let alDecidir: (_ buscar: Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            Text(TextosZona02a.t("chat.internet.pregunta"))
                .font(Estilo.cuerpo).foregroundStyle(Estilo.textoCuerpo)
                .fixedSize(horizontal: false, vertical: true)
            Text(verbatim: pregunta.consulta)
                .font(Estilo.cuerpo).foregroundStyle(Estilo.texto)
                .fixedSize(horizontal: false, vertical: true)
                .seleccionBrida()
                .padding(Estilo.espacioControl)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Estilo.relleno)
            HStack(spacing: Estilo.espacioControl) {
                Spacer(minLength: 0)
                Button(TextosZona02a.t("chat.internet.pregunta.no")) { alDecidir(false) }
                    .buttonStyle(.bridaSecundario)
                Button(TextosZona02a.t("chat.internet.pregunta.si")) { alDecidir(true) }
                    .buttonStyle(.bridaPrimario)
            }
        }
        .padding(Estilo.espacioTarjeta)
        .cajaBrida(borde: Estilo.bordeControl, grosor: Estilo.grosorLinea)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(TextosZona02a.t("chat.internet.aviso.titulo"))
    }
}

/// Las páginas que se le dieron al modelo, con el número con el que las cita. Salen de lo que devolvió el
/// buscador, no de lo que escriba el modelo, y se abren en el navegador de la persona.
struct FuentesRespuestaVista: View {
    let busqueda: BusquedaRespuesta
    var abrir: (URL) -> Void = { NSWorkspace.shared.open($0) }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            if let fallo = busqueda.fallo {
                aviso(TextosZona02a.t("chat.internet.fallo", fallo))
            } else if busqueda.fuentes.isEmpty {
                aviso(TextosZona02a.t("chat.internet.nada", busqueda.consulta))
            } else {
                Text(TextosZona02a.t("chat.internet.fuentes", busqueda.consulta))
                    .font(Estilo.descripcion).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(busqueda.fuentes.enumerated()), id: \.element.id) { indice, fuente in
                        if let enlace = fuente.enlace { fila(indice + 1, fuente, enlace) }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }

    private func aviso(_ texto: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
            IconoPixel(.aviso).foregroundStyle(Estilo.estadoTrabajando).accessibilityHidden(true)
            Text(verbatim: texto).font(Estilo.descripcion).foregroundStyle(Estilo.estadoTrabajando)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func fila(_ numero: Int, _ fuente: FuenteInternet, _ enlace: URL) -> some View {
        Button { abrir(enlace) } label: {
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                Text(verbatim: "[\(numero)]").font(Estilo.mono(12)).foregroundStyle(Estilo.textoSecundario)
                Text(verbatim: fuente.titulo).font(Estilo.descripcion).foregroundStyle(Estilo.acento)
                    .lineLimit(1).truncationMode(.tail)
                Text(verbatim: [fuente.sitio, fuente.fecha.map(Self.dia)].compactMap(\.self).joined(separator: " · "))
                    .font(Estilo.descripcion).foregroundStyle(Estilo.textoSecundario)
                    .lineLimit(1).layoutPriority(1)
                Spacer(minLength: 0)
            }
            .padding(.vertical, Estilo.espacioMicro)
            .contentShape(Rectangle())
        }
        .buttonStyle(EstiloBotonPlanoBrida(margen: -2))
        .tooltipBrida(fuente.url)
        .accessibilityLabel(TextosZona02a.t("chat.internet.fuente.accesible", String(numero), fuente.titulo, fuente.sitio))
        .accessibilityAddTraits(.isLink)
    }

    /// `2026-05-04` en el orden del idioma de Brida; si no es una fecha, tal cual.
    static func dia(_ fecha: String) -> String {
        do {
            let valor = try Date(fecha, strategy: .iso8601.year().month().day())
            return valor.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, locale: IdiomaApp.localeActiva,
                                                    timeZone: .gmt))
        } catch {
            return fecha
        }
    }
}
