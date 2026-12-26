//
//  VistaDiscos.swift — los discos y, carpeta a carpeta, lo que más ocupa
//

import AppKit
import GestorModelosCore
import SwiftUI

struct VistaDiscos: View {
    let utilidad: UtilidadDiscos
    @Environment(AlmacenUtilidades.self) private var almacen: AlmacenUtilidades?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let carpeta = utilidad.camino.last { recorrido(carpeta) } else { discos }
            if utilidad.sinProteger { TextoFalloBarra(texto: TextosEspacio.t("espacio.sin-proteger")).padding(.horizontal, 16).padding(.vertical, 6) }
            if let nota = utilidad.nota {
                Text(nota).font(DisenoBarra.lectura(11)).foregroundStyle(DisenoBarra.textoCuerpo).enteroBarra().padding(.horizontal, 16).padding(.vertical, 8)
            }
        }
        .onChange(of: utilidad.camino) { almacen?.alCambiar() }
        .onChange(of: utilidad.nota) { almacen?.alCambiar() }
    }

    // MARK: Los discos

    private var discos: some View {
        ScrollConIndicadorBarra(altoMaximo: 480, alCambiarAlto: { almacen?.alCambiar() }) {
            ForEach(utilidad.discos) { disco in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Text(disco.nombre).font(DisenoBarra.lectura(13)).foregroundStyle(DisenoBarra.texto).enteroBarra()
                        Spacer(minLength: 8)
                        if disco.expulsable {
                            Button(TextosDiscos.t(utilidad.expulsando == disco.id ? "discos.expulsando" : "discos.expulsar")) { utilidad.expulsar(disco) }
                                .buttonStyle(EstiloBotonBarra(mini: true)).aroFocoBarra().disabled(utilidad.expulsando != nil).fixedSize()
                                .accessibilityLabel(TextosDiscos.t("discos.expulsar.cual", disco.nombre))
                        }
                    }
                    BarraCapacidad(fraccion: disco.ocupado, etiqueta: TextosDiscos.t("discos.ocupacion", disco.nombre))
                    Text(TextosDiscos.t("discos.espacio", FormatoNumeros.bytes(disco.libre), FormatoNumeros.bytes(disco.total)))
                        .font(DisenoBarra.mono(11)).foregroundStyle(DisenoBarra.textoSecundario).monospacedDigit().enteroBarra()
                    ForEach(utilidad.puertas(disco), id: \.ruta) { puerta in
                        Button { utilidad.entrar(puerta.ruta) } label: {
                            HStack(spacing: 8) {
                                Text(TextosDiscos.t(puerta.clave)).font(DisenoBarra.lectura(12)).foregroundStyle(DisenoBarra.texto).enteroBarra()
                                Spacer(minLength: 8)
                                VistaIconoBarra(icono: .chevronDerecha, lado: 11, color: DisenoBarra.icono)
                            }
                            .frame(minHeight: 26)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .aroFocoBarra()
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .overlay(alignment: .top) { ReglaBarra() }
            }
            if utilidad.discos.isEmpty { TextoVacioBarra(texto: utilidad.estado) }
        }
    }

    // MARK: Una carpeta

    private func recorrido(_ carpeta: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(TextosDiscos.t("discos.en-total")).font(DisenoBarra.lectura(12)).foregroundStyle(DisenoBarra.textoCuerpo).enteroBarra()
                    .help(rutaCorta(carpeta, casa: utilidad.casa))
                Spacer(minLength: 8)
                TamanoBarra(bytes: utilidad.total.bytes, completa: utilidad.completo && !utilidad.midiendo, atenuado: utilidad.midiendo)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 12)
            ScrollConIndicadorBarra(altoMaximo: 420, alCambiarAlto: { almacen?.alCambiar() }) {
                if utilidad.sinLeer {
                    TextoVacioBarra(texto: TextosDiscos.t("discos.sin-leer"))
                } else if utilidad.conPeso.isEmpty {
                    TextoVacioBarra(texto: TextosDiscos.t(utilidad.midiendo ? "discos.midiendo" : "discos.vacia"))
                }
                ForEach(utilidad.visibles) { fila($0) }
                if utilidad.conPeso.count > UtilidadDiscos.filas {
                    Text(TextosDiscos.t("discos.mas", utilidad.conPeso.count - UtilidadDiscos.filas)).font(DisenoBarra.lectura(11))
                        .foregroundStyle(DisenoBarra.textoSecundario).enteroBarra().padding(.horizontal, 16).padding(.vertical, 8)
                }
                if !utilidad.conTodo, !utilidad.completo, !utilidad.midiendo { AccesoTotalBarra(texto: TextosDiscos.t("discos.sin-disco")) }
            }
        }
    }

    private func fila(_ entrada: EntradaDisco) -> some View {
        let abre = ExploradorDiscos.seAbre(entrada), total = max(1, utilidad.total.bytes)
        return HStack(spacing: 6) {
            Button { if abre { utilidad.entrar(entrada.ruta) } else { utilidad.ensenar(entrada) } } label: {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(FileManager.default.displayName(atPath: entrada.ruta)).font(DisenoBarra.lectura(12)).foregroundStyle(DisenoBarra.texto).enteroBarra()
                        Spacer(minLength: 8)
                        if entrada.protegida {
                            Text(TextosDiscos.t("discos.protegida")).font(DisenoBarra.lectura(11)).foregroundStyle(DisenoBarra.textoSecundario).fixedSize()
                        } else {
                            TamanoBarra(bytes: entrada.medida?.bytes, completa: entrada.medida?.completa ?? true)
                        }
                        VistaIconoBarra(icono: .chevronDerecha, lado: 11, color: DisenoBarra.icono).opacity(abre ? 1 : 0)
                    }
                    if !entrada.protegida { BarraCapacidad(fraccion: Double(entrada.medida?.bytes ?? 0) / Double(total)).accessibilityHidden(true) }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .aroFocoBarra()
            .accessibilityElement(children: .combine)
            .accessibilityHint(TextosDiscos.t(abre ? "discos.entrar" : "discos.ensenar"))
            Menu {
                Button(TextosEspacio.t("espacio.finder")) { utilidad.ensenar(entrada) }
                if utilidad.sePuedeMover(entrada) { Button(TextosEspacio.t("espacio.mover") + "…") { utilidad.pedirMover(entrada) } }
            } label: {
                VistaIconoBarra(icono: .masAcciones, lado: 14, color: DisenoBarra.icono).frame(width: 24, height: 24).contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .aroFocoBarra()
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel(TextosDiscos.t("discos.acciones", entrada.nombre))
        }
        .padding(.leading, 16)
        .padding(.trailing, 12)
        .padding(.vertical, 6)
        .overlay(alignment: .top) { ReglaBarra() }
    }
}
