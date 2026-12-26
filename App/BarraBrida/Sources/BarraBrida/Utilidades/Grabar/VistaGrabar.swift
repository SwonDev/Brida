//
//  VistaGrabar.swift — qué se graba, con qué sonido y dónde queda
//

import AppKit
import GestorModelosCore
import SwiftUI

struct MandoGrabar: View {
    let utilidad: UtilidadGrabar

    var body: some View {
        if utilidad.grabando {
            Button(TextosGrabar.t("grabar.parar")) { utilidad.dejarDeGrabar() }.buttonStyle(EstiloBotonBarra(tipo: .peligro, mini: true)).aroFocoBarra().fixedSize()
        } else {
            Button(TextosGrabar.t("grabar.empezar")) { utilidad.empezar(conZona: false) }.buttonStyle(EstiloBotonBarra(mini: true)).aroFocoBarra().disabled(utilidad.fase != .lista).fixedSize()
        }
    }
}

struct VistaGrabar: View {
    let utilidad: UtilidadGrabar
    @Environment(AlmacenUtilidades.self) private var almacen: AlmacenUtilidades?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            principal
            if let nota = utilidad.nota { TextoFalloBarra(texto: nota).padding(.horizontal, 16).padding(.bottom, 10) }
            if let ultima = utilidad.ultima { hecha(ultima) }
            opciones.disabled(utilidad.fase != .lista)
            carpeta
            atajo
        }
        .onChange(of: utilidad.fase) { almacen?.alCambiar() }
        .onChange(of: utilidad.nota) { almacen?.alCambiar() }
        .onChange(of: utilidad.ultima) { almacen?.alCambiar() }
        .onChange(of: utilidad.microfonoNegado) { almacen?.alCambiar() }
    }

    @ViewBuilder
    private var principal: some View {
        VStack(alignment: .leading, spacing: 10) {
            if utilidad.grabando {
                HStack(spacing: 12) {
                    Circle().fill(DisenoBarra.error).frame(width: 10, height: 10).accessibilityHidden(true)
                    Text(UtilidadGrabar.tiempo(utilidad.segundos)).font(DisenoBarra.mono(22)).foregroundStyle(DisenoBarra.texto).monospacedDigit().fixedSize()
                    Spacer(minLength: 8)
                    Button(TextosGrabar.t("grabar.parar")) { utilidad.dejarDeGrabar() }.buttonStyle(EstiloBotonBarra(tipo: .primario)).aroFocoBarra().fixedSize()
                }
            } else if utilidad.fase == .lista {
                Text(TextosGrabar.t("grabar.ayuda")).font(DisenoBarra.lectura(12)).foregroundStyle(DisenoBarra.textoCuerpo).enteroBarra()
                HStack(spacing: 8) {
                    Button(TextosGrabar.t("grabar.elegir")) { utilidad.empezar(conZona: false) }.buttonStyle(EstiloBotonBarra(tipo: .primario)).aroFocoBarra().fixedSize()
                    Button(TextosGrabar.t("grabar.zona")) { utilidad.empezar(conZona: true) }.buttonStyle(EstiloBotonBarra()).aroFocoBarra().fixedSize()
                }
            } else {
                Text(utilidad.estado).font(DisenoBarra.lectura(12)).foregroundStyle(DisenoBarra.texto).enteroBarra()
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func hecha(_ ultima: GrabacionHecha) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(ultima.url.lastPathComponent).font(DisenoBarra.lectura(12)).foregroundStyle(DisenoBarra.texto).enteroBarra()
            Text(TextosGrabar.t("grabar.hecha", UtilidadGrabar.tiempo(Int(ultima.segundos.rounded())), FormatoNumeros.bytes(ultima.bytes)))
                .font(DisenoBarra.mono(11)).foregroundStyle(DisenoBarra.textoSecundario).monospacedDigit().enteroBarra()
            HStack(spacing: 6) {
                Button(TextosGrabar.t("grabar.abrir")) { utilidad.abrir() }.buttonStyle(EstiloBotonBarra(mini: true)).aroFocoBarra()
                Button(TextosEspacio.t("espacio.finder")) { utilidad.ensenar() }.buttonStyle(EstiloBotonBarra(mini: true)).aroFocoBarra()
                Spacer(minLength: 0)
                Button(TextosEspacio.t("espacio.mover")) { utilidad.tirar() }.buttonStyle(EstiloBotonBarra(mini: true)).aroFocoBarra()
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DisenoBarra.rellenoHover)
    }

    private var opciones: some View {
        let ajustes = utilidad.ajustes.opciones
        return VStack(alignment: .leading, spacing: 2) {
            CasillaBarra(titulo: TextosGrabar.t("grabar.sonido"), activa: ajustes.sonido) { poner(\.sonido, !ajustes.sonido) }
            CasillaBarra(titulo: TextosGrabar.t("grabar.microfono"), activa: ajustes.microfono) { poner(\.microfono, !ajustes.microfono) }
            if utilidad.microfonoNegado {
                HStack(spacing: 8) {
                    Text(TextosGrabar.t("grabar.microfono.negado")).font(DisenoBarra.lectura(11)).foregroundStyle(DisenoBarra.trabajando).enteroBarra()
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button(TextosUtilidades.t("utilidades.permiso.ajustes")) {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") { NSWorkspace.shared.open(url) }
                    }
                    .buttonStyle(EstiloBotonBarra(mini: true))
                    .aroFocoBarra()
                    .fixedSize()
                }
            }
            CasillaBarra(titulo: TextosGrabar.t("grabar.clics"), activa: ajustes.clics) { poner(\.clics, !ajustes.clics) }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .top) { ReglaBarra() }
    }

    private func poner(_ cual: WritableKeyPath<OpcionesGrabacion, Bool>, _ si: Bool) {
        var nuevas = utilidad.ajustes.opciones
        nuevas[keyPath: cual] = si
        utilidad.ponerOpciones(nuevas)
    }

    private var carpeta: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(TextosGrabar.t("grabar.carpeta")).font(DisenoBarra.lectura(12)).foregroundStyle(DisenoBarra.texto).enteroBarra()
                Text(carpetaLegible(utilidad.carpeta.path, casa: NSHomeDirectory())).font(DisenoBarra.lectura(11)).foregroundStyle(DisenoBarra.textoSecundario).enteroBarra()
            }
            Spacer(minLength: 8)
            Button(TextosGrabar.t("grabar.carpeta.cambiar")) { elegirCarpeta() }.buttonStyle(EstiloBotonBarra(mini: true)).aroFocoBarra().disabled(utilidad.fase != .lista).fixedSize()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .overlay(alignment: .top) { ReglaBarra() }
    }

    @ViewBuilder
    private var atajo: some View {
        if let almacen, let accion = utilidad.accionesConAtajo.first {
            HStack(spacing: 6) {
                Text(accion.nombre).font(DisenoBarra.lectura(12)).foregroundStyle(DisenoBarra.texto).enteroBarra()
                Spacer(minLength: 8)
                BotonAtajoBarra(almacen: almacen, clave: ClaveAtajo(.grabar, accion.clave), corto: true)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .overlay(alignment: .top) { ReglaBarra() }
        }
    }

    private func elegirCarpeta() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = utilidad.carpeta
        NSApp.activate()
        panel.begin { respuesta in
            MainActor.assumeIsolated { if respuesta == .OK, let url = panel.url { utilidad.ponerCarpeta(url) } }
        }
    }
}
