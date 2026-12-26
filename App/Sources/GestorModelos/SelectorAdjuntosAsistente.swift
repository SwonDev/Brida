//
//  SelectorAdjuntosAsistente.swift — selector de adjuntos del compositor.
//
//  Añade texto, log, configuración, informe PDF y captura, o pega del
//  portapapeles. Valida tipo, tamaño y cantidad; el contenido se lee al enviar.
//  Los límites se ven antes de adjuntar, cada rechazo explica su causa y
//  cancelar no cambia nada.
//

import AppKit
import GestorModelosCore
import SwiftUI
import UniformTypeIdentifiers

struct SelectorAdjuntosAsistente: View {
    @Binding var estado: EstadoAdjuntosAsistente

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            HStack(alignment: .center, spacing: Estilo.espacioGrupo) {
                EtiquetaBrida(TextosZona02c.t("adjuntos.titulo"))
                Spacer(minLength: Estilo.espacioControl)
                Button(TextosZona02c.t("adjuntos.adjuntar-archivos"), action: elegirArchivos)
                    .buttonStyle(.bridaSecundario)
                Button(TextosZona02c.t("adjuntos.pegar-portapapeles"), action: pegar)
                    .buttonStyle(.bridaSecundario)
            }
            .disabled(bloqueo != nil)
            Text(limites)
                .font(Estilo.procedencia)
                .foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
            if let bloqueo {
                aviso(bloqueo, Estilo.estadoTrabajando)
            }
            if estado.adjuntos.isEmpty {
                Text(TextosZona02c.t("adjuntos.sin-adjuntos"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true).frame(maxWidth: 560, alignment: .leading)
            } else {
                lista
            }
            if !estado.errores.isEmpty {
                aviso(estado.errores.map(\.mensaje).joined(separator: "\n"), Estilo.estadoError)
            } else if estado.cancelado {
                aviso(ErrorAdjuntoAsistente.cancelado.mensaje, Estilo.textoSecundario)
            }
        }
    }

    /// Panel del sistema explícito: `runModal` devuelve `.cancel` al cerrar con
    /// Esc o «Cancelar», así que la cancelación siempre deja su estado visible.
    private func elegirArchivos() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = tiposPermitidos
        if panel.runModal() == .OK {
            estado.agregar(archivos: panel.urls)
        } else {
            estado.cancelar()
        }
    }

    private var bloqueo: String? {
        estado.adjuntos.count >= estado.limites.maxArchivos
            ? TextosZona02c.t("adjuntos.limite-alcanzado", "\(estado.limites.maxArchivos)")
            : nil
    }

    private var limites: String { estado.limites.resumen() }

    private var lista: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(estado.adjuntos.enumerated()), id: \.element.id) { indice, adjunto in
                if indice > 0 { ReglaBrida() }
                HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioGrupo) {
                    Text(adjunto.nombre)
                        .font(Estilo.cuerpo)
                        .foregroundStyle(Estilo.texto)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: Estilo.espacioControl)
                    Text("\(adjunto.tipo.etiqueta) · \(FormatoNumeros.bytes(adjunto.bytes))")
                        .font(Estilo.procedencia)
                        .foregroundStyle(Estilo.textoSecundario)
                        .monospacedDigit()
                        .fixedSize()
                    Button(TextosZona02c.t("comun.quitar")) { estado.quitar(id: adjunto.id) }
                        .buttonStyle(EstiloBotonPlanoBrida())
                        .font(Estilo.ayuda)
                        .accessibilityLabel(TextosZona02c.t("adjuntos.quitar-accesible", adjunto.nombre))
                        .accessibilityHint(TextosZona02c.t("adjuntos.quitar-pista"))
                }
                .padding(.vertical, 6)
            }
        }
    }

    private func aviso(_ texto: String, _ tono: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
            IconoPixel(.aviso).foregroundStyle(tono).accessibilityHidden(true)
            Text(texto)
                .font(Estilo.ayuda)
                .foregroundStyle(tono)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var tiposPermitidos: [UTType] {
        TipoAdjuntoAsistente.extensionesAdmitidas.compactMap { UTType(filenameExtension: $0) }
    }
    private func pegar() {
        let tablero = NSPasteboard.general
        let urls = (tablero.readObjects(forClasses: [NSURL.self],
                                        options: [.urlReadingFileURLsOnly: true]) as? [NSURL] ?? [])
            .compactMap { $0 as URL }
        if !urls.isEmpty { estado.agregar(archivos: urls) }
        else { estado.pegar(texto: tablero.string(forType: .string) ?? "") }
    }
}
