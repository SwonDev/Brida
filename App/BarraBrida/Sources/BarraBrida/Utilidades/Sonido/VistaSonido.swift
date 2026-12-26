//
//  VistaSonido.swift — un volumen por app, el del Mac y por dónde suena
//

import AppKit
import GestorModelosCore
import SwiftUI

struct MandoSonido: View {
    let utilidad: UtilidadSonido

    var body: some View {
        HStack(spacing: 4) {
            BotonIconoBarra(icono: utilidad.mudo == true ? .mudo : .sonido,
                            titulo: TextosSonido.t(utilidad.mudo == true ? "sonido.con-sonido" : "sonido.callar")) { utilidad.callar(utilidad.mudo != true) }
            DeslizadorBarra(titulo: TextosSonido.t("sonido.volumen"), valor: utilidad.mudo == true ? 0 : utilidad.volumen ?? 0, maximo: 1) {
                utilidad.ponerVolumenGeneral($0)
            }
            .frame(width: 84)
        }
    }
}

struct VistaSonido: View {
    let utilidad: UtilidadSonido
    @Environment(AlmacenUtilidades.self) private var almacen: AlmacenUtilidades?

    var body: some View {
        ScrollConIndicadorBarra(altoMaximo: 480, alCambiarAlto: { almacen?.alCambiar() }) {
            general
            apps
            if utilidad.salidas.count > 1 { aparatos(TextosSonido.t("sonido.salidas"), utilidad.salidas, utilidad.salida, utilidad.elegirSalida) }
            if utilidad.entradas.count > 1 { aparatos(TextosSonido.t("sonido.entradas"), utilidad.entradas, utilidad.entrada, utilidad.elegirEntrada) }
        }
    }

    private var general: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(utilidad.salidas.first { $0.id == utilidad.salida }?.nombre ?? TextosSonido.t("sonido.sin-salida"))
                    .font(DisenoBarra.lectura(13)).foregroundStyle(DisenoBarra.texto).enteroBarra()
                Spacer(minLength: 8)
                if let volumen = utilidad.volumen {
                    Text(utilidad.mudo == true ? TextosSonido.t("sonido.mudo") : UtilidadSonido.porcentaje(volumen))
                        .font(DisenoBarra.mono(13)).foregroundStyle(DisenoBarra.texto).monospacedDigit().fixedSize()
                }
            }
            if utilidad.volumen != nil {
                HStack(spacing: 8) {
                    BotonIconoBarra(icono: utilidad.mudo == true ? .mudo : .sonido,
                                    titulo: TextosSonido.t(utilidad.mudo == true ? "sonido.con-sonido" : "sonido.callar")) { utilidad.callar(utilidad.mudo != true) }
                    DeslizadorBarra(titulo: TextosSonido.t("sonido.volumen"), valor: utilidad.mudo == true ? 0 : utilidad.volumen ?? 0, maximo: 1) {
                        utilidad.ponerVolumenGeneral($0)
                    }
                }
            } else if utilidad.salida != nil {
                Text(TextosSonido.t("sonido.sin-volumen")).font(DisenoBarra.lectura(11)).foregroundStyle(DisenoBarra.textoSecundario).enteroBarra()
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var apps: some View {
        VStack(alignment: .leading, spacing: 8) {
            EtiquetaBarra(texto: TextosSonido.t("sonido.apps")).accessibilityAddTraits(.isHeader)
            if utilidad.apps.isEmpty {
                Text(TextosSonido.t("sonido.apps.vacio")).font(DisenoBarra.lectura(11)).foregroundStyle(DisenoBarra.textoSecundario).enteroBarra()
            }
            ForEach(utilidad.apps) { app in
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: app.ruta)).resizable().frame(width: 16, height: 16).accessibilityHidden(true)
                        Text(app.nombre).font(DisenoBarra.lectura(12)).foregroundStyle(DisenoBarra.texto).enteroBarra()
                        Spacer(minLength: 8)
                        Text(UtilidadSonido.porcentaje(utilidad.volumen(de: app)))
                            .font(DisenoBarra.mono(12)).foregroundStyle(app.suena ? DisenoBarra.texto : DisenoBarra.textoSecundario).monospacedDigit().fixedSize()
                    }
                    DeslizadorBarra(titulo: TextosSonido.t("sonido.volumen.de", app.nombre), valor: utilidad.volumen(de: app),
                                    maximo: UtilidadSonido.maximo, marca: 1) { utilidad.ponerVolumen($0, a: app) }
                    aviso(app)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .top) { ReglaBarra() }
    }

    @ViewBuilder
    private func aviso(_ app: AppSonora) -> some View {
        if utilidad.fases[app.id] == .fallo {
            TextoFalloBarra(texto: TextosSonido.t("sonido.app.fallo"))
        } else if utilidad.sinOir.contains(app.id) {
            HStack(alignment: .center, spacing: 8) {
                Text(TextosSonido.t("sonido.app.sin-permiso")).font(DisenoBarra.lectura(11)).foregroundStyle(DisenoBarra.trabajando).enteroBarra()
                Spacer(minLength: 4)
                Button(TextosUtilidades.t("utilidades.permiso.ajustes")) { utilidad.abrirPermiso() }.buttonStyle(EstiloBotonBarra(mini: true)).aroFocoBarra().fixedSize()
            }
        }
    }

    private func aparatos(_ titulo: String, _ lista: [AparatoAudio], _ elegido: String?, _ elegir: @escaping (String) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            EtiquetaBarra(texto: titulo).accessibilityAddTraits(.isHeader).padding(.bottom, 2)
            ForEach(lista) { aparato in
                let puesto = aparato.id == elegido
                Button { elegir(aparato.id) } label: {
                    Text(aparato.nombre)
                        .font(DisenoBarra.lectura(12)).foregroundStyle(puesto ? DisenoBarra.superficie : DisenoBarra.texto).enteroBarra()
                        .padding(.horizontal, 8)
                        .frame(maxWidth: .infinity, minHeight: 26, alignment: .leading)
                        .background(puesto ? DisenoBarra.texto : .clear, in: DisenoBarra.forma(.control))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .aroFocoBarra()
                .accessibilityAddTraits(puesto ? .isSelected : [])
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .top) { ReglaBarra() }
    }
}
