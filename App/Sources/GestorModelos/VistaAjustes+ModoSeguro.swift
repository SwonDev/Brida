//
//  VistaAjustes+ModoSeguro.swift — Ajustes: modo seguro y registro de recuperación
//
//  El interruptor dice la verdad: si el modo de arranque lo activa, aparece encendido
//  y bloqueado con su motivo. El registro se lee del disco y se rehace cada vez que
//  se registra un episodio. Ninguno de los dos lanza nada.
//

import AppKit
import GestorModelosCore
import SwiftUI

struct VistaAjustesModoSeguro: View {
    @Environment(PreferenciasApp.self) private var preferencias

    private var porArranque: Bool { ModoSeguro.activoEn(argumentos: CommandLine.arguments) }

    var body: some View {
        PanelBrida(titulo: TextosZona02c.t("modo-seguro.titulo"),
                   detalle: TextosZona02c.t("modo-seguro.detalle")) {
            InterruptorBrida(
                TextosZona02c.t("modo-seguro.titulo"),
                activo: Binding(get: { preferencias.modoSeguro || porArranque },
                                set: { preferencias.modoSeguro = $0 })
            )
            .disabled(porArranque)
            .anclaAjuste("modoSeguro.interruptor")
            if porArranque {
                Text(TextosZona02c.t("modo-seguro.por-arranque"))
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
            DesplegableBrida(TextosZona02c.t("modo-seguro.que-cambia")) {
                VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                    ForEach(ModoSeguro.deshabilitados(), id: \.self) { item in
                        HStack(alignment: .top, spacing: Estilo.espacioControl) {
                            IconoPixel(.bloqueado)
                                .foregroundStyle(Estilo.textoSecundario)
                                .padding(.top, 3)
                            Text(item)
                                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Text(TextosZona02c.t("modo-seguro.explicacion"))
                        .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, Estilo.espacioControl)
            }
        }
        .anclaAjuste("modoSeguro.panel")
    }
}

struct VistaAjustesRegistroRecuperacion: View {
    private var almacen: AlmacenRecuperacionEstudio { .compartido }

    /// Lee el registro; leer `cambios` hace que la vista se rehaga al registrar.
    private var episodios: [LineaRegistroRecuperacion] {
        _ = almacen.cambios
        return almacen.registro(limite: 5)
    }

    var body: some View {
        PanelBrida(titulo: TextosZona02c.t("recuperacion.titulo"),
                   detalle: TextosZona02c.t("recuperacion.detalle")) {
            Text(TextosZona02c.t("recuperacion.alcance"))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoCuerpo)
                .fixedSize(horizontal: false, vertical: true)
            if episodios.isEmpty {
                Text(TextosZona02c.t("recuperacion.sin-episodios"))
                    .font(Estilo.descripcion).foregroundStyle(Estilo.textoSecundario)
            } else {
                VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                    ForEach(episodios.indices, id: \.self) { indice in
                        fila(episodios[indice])
                    }
                }
            }
        }
        .anclaAjuste("registroRecuperacion.panel")
    }

    private func fila(_ linea: LineaRegistroRecuperacion) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
            Text(linea.tipo == LineaRegistroRecuperacion.recuperado ? TextosZona02c.t("recuperacion.recuperado") : TextosZona02c.t("recuperacion.descartado"))
                .font(Estilo.mono(12))
                .foregroundStyle(linea.tipo == LineaRegistroRecuperacion.recuperado
                                 ? Estilo.estadoActivo : Estilo.estadoDesconocido)
            Text(ModalidadRecuperacion.nombre(linea.modalidad))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
            if let detalle = linea.detalle, !detalle.isEmpty {
                Text(detalle)
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                    .lineLimit(1)
                    .tooltipBrida(detalle)
            }
            Spacer(minLength: Estilo.espacioGrupo)
            Text(tiempoRelativo(linea.fecha))
                .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
        }
    }

    private func tiempoRelativo(_ fecha: Date) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = IdiomaApp.localeActiva
        formatter.unitsStyle = .full
        return formatter.localizedString(for: fecha, relativeTo: Date())
    }
}

// MARK: - Índice de búsqueda

extension FichaIndiceAjustes {
    static var modoSeguro: FichaIndiceAjustes {
        FichaIndiceAjustes(
            id: "modoSeguro", titulo: TextosZona02c.t("modo-seguro.titulo"),
            entradas: [
                EntradaIndiceAjustes(
                    id: "modoSeguro.interruptor", control: TextosZona02c.t("modo-seguro.titulo"),
                    terminos: ["modo seguro", "seguro", "sin cargar", "sin lanzar", "arranque"]),
            ])
    }
    static var registroRecuperacion: FichaIndiceAjustes {
        FichaIndiceAjustes(
            id: "registroRecuperacion", titulo: TextosZona02c.t("recuperacion.titulo"),
            entradas: [
                EntradaIndiceAjustes(
                    id: "registroRecuperacion.panel", control: TextosZona02c.t("recuperacion.titulo"),
                    terminos: ["recuperacion", "registro", "recuperado", "descartado", "borrador"]),
            ])
    }
}
