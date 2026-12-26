//
//  VistaCerrarUltima.swift — qué apps se cierran con su última ventana
//

import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct VistaCerrarUltima: View {
    let utilidad: UtilidadCerrarUltima
    @Environment(AlmacenUtilidades.self) private var almacen: AlmacenUtilidades?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(TextosCerrarUltima.t("ultima.ayuda"))
                .font(DisenoBarra.lectura(12)).foregroundStyle(DisenoBarra.textoCuerpo).enteroBarra()
                .padding(.horizontal, 16)
                .padding(.bottom, 10)
            ScrollConIndicadorBarra(altoMaximo: 420, alCambiarAlto: { almacen?.alCambiar() }) {
                ForEach(utilidad.opciones, id: \.id) { app in
                    HStack(spacing: 8) {
                        icono(app.id)
                        Text(app.nombre).font(DisenoBarra.lectura(12)).foregroundStyle(DisenoBarra.texto).enteroBarra()
                        Spacer(minLength: 8)
                        CasillaBarra(titulo: app.nombre, activa: app.elegida, conTitulo: false) { utilidad.elegir(app.id, !app.elegida) }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 4)
                    .overlay(alignment: .top) { ReglaBarra() }
                }
                if utilidad.opciones.isEmpty {
                    TextoVacioBarra(texto: TextosCerrarUltima.t("ultima.vacio"), ayuda: TextosCerrarUltima.t("ultima.vacio.ayuda"))
                }
            }
            if let nota = utilidad.nota { TextoFalloBarra(texto: nota).padding(.horizontal, 16).padding(.vertical, 6) }
        }
    }

    private func icono(_ id: String) -> some View {
        let ruta = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)?.path
        return Image(nsImage: ruta.map(NSWorkspace.shared.icon(forFile:)) ?? NSWorkspace.shared.icon(for: .applicationBundle))
            .resizable().frame(width: 16, height: 16).accessibilityHidden(true)
    }
}
