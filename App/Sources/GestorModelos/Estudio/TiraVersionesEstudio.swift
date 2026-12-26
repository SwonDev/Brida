//
//  TiraVersionesEstudio.swift — las versiones de la imagen que se ve, en fila bajo el lienzo
//
//  Un clic enseña una versión. Al pasar el ratón, cada miniatura ofrece compararla con la que se ve y volver a ella,
//  también con un clic; las mismas acciones están en su menú contextual y en VoiceOver.
//

import GestorModelosCore
import SwiftUI

struct TiraVersionesEstudio: View {
    let versiones: [VersionImagen]
    let vista: String?
    let comparada: String?
    let puedeRecuperar: (VersionImagen) -> Bool
    let alVer: (VersionImagen) -> Void
    let alComparar: (VersionImagen) -> Void
    let alRecuperar: (VersionImagen) -> Void

    /// Dos botones de 28 pt caben justos al pasar el ratón.
    static let lado: CGFloat = 56
    /// Tres miniaturas: con menos sitio, la tira pasa a su propia fila.
    static let anchoMinimo: CGFloat = 3 * lado + 2 * Estilo.espacioControl + 4

    var body: some View {
        ScrollViewReader { desplazamiento in
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: Estilo.espacioControl) {
                    ForEach(versiones) { version in
                        MiniaturaVersion(
                            version: version, elegida: version.id == vista,
                            letra: comparada == nil ? nil : (version.id == comparada ? "A" : (version.id == vista ? "B" : nil)),
                            puedeRecuperar: puedeRecuperar(version),
                            alVer: { alVer(version) }, alComparar: { alComparar(version) },
                            alRecuperar: { alRecuperar(version) })
                            .id(version.id)
                    }
                }
                // El aro de la elegida mide 2 pt: sin este aire lo recorta el desplazamiento.
                .padding(2)
            }
            .barrasBrida()
            .onChange(of: vista, initial: true) { _, id in if let id { desplazamiento.scrollTo(id) } }
        }
        .frame(height: Self.lado + 4)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(TextosZona02c.t("estudio.versiones"))
        .accessibilityIdentifier("estudio.versiones")
    }
}

private struct MiniaturaVersion: View {
    let version: VersionImagen
    let elegida: Bool
    let letra: String?
    let puedeRecuperar: Bool
    let alVer: () -> Void
    let alComparar: () -> Void
    let alRecuperar: () -> Void
    @State private var encima = false
    @Environment(\.reducirMovimientoBrida) private var reducir

    private var rotulo: String {
        letra ?? (version.clase == .partida ? version.titulo : "\(version.numero)")
    }
    private var textoRecuperar: String {
        TextosZona02c.t(version.clase == .generada ? "estudio.version-recuperar" : "estudio.version-partir")
    }

    var body: some View {
        Button(action: alVer) {
            ImagenGeneracion(ruta: version.ruta, lado: 256, llena: true, descripcion: version.titulo)
                .frame(width: TiraVersionesEstudio.lado, height: TiraVersionesEstudio.lado).clipped()
                .overlay(alignment: .topLeading) {
                    Text(verbatim: rotulo).font(Estilo.procedencia).monospacedDigit()
                        .foregroundStyle(letra == nil ? Estilo.texto : Estilo.fondo)
                        .padding(.horizontal, Estilo.espacioMicro).padding(.vertical, 1)
                        .background(letra == nil ? Estilo.superficie : Estilo.texto)
                }
                .overlay { Estilo.forma(.control).strokeBorder(elegida ? Estilo.acento : Estilo.linea, lineWidth: elegida ? 2 : 1) }
                .contentShape(Rectangle())
        }
        .buttonStyle(EstiloBotonPlanoBrida())
        .accessibilityLabel(TextosZona02c.t("estudio.version-ver", version.titulo))
        .accessibilityAddTraits(elegida ? [.isSelected] : [])
        .overlay(alignment: .bottom) {
            if encima {
                HStack(spacing: 0) {
                    if !elegida { accion(.compararVideo, TextosZona02c.t("estudio.version-comparar"), alComparar) }
                    if puedeRecuperar { accion(.usarReceta, textoRecuperar, alRecuperar) }
                }
                .transition(.opacity)
                // VoiceOver las tiene como acciones de la miniatura.
                .accessibilityHidden(true)
            }
        }
        .onHover { dentro in
            MovimientoBrida.animar(MovimientoBrida.fundido(.rapido, reducir: reducir)) { encima = dentro }
        }
        .tooltipBrida([version.titulo, version.entrada?.fechaTexto].compactMap(\.self).joined(separator: " · "))
        .menuContextualBrida([
            AccionMenuBrida(titulo: TextosZona02c.t("estudio.version-comparar"), habilitada: !elegida, accion: alComparar),
            AccionMenuBrida(titulo: textoRecuperar, habilitada: puedeRecuperar, accion: alRecuperar),
        ])
        .accessibilityAction(named: TextosZona02c.t("estudio.version-comparar")) { if !elegida { alComparar() } }
        .accessibilityAction(named: textoRecuperar) { if puedeRecuperar { alRecuperar() } }
    }

    private func accion(_ icono: IconoBrida, _ texto: String, _ hacer: @escaping () -> Void) -> some View {
        Button(action: hacer) {
            IconoPixel(icono).foregroundStyle(Estilo.texto)
                .frame(maxWidth: .infinity).frame(height: Estilo.altoControl)
                .cajaBrida(borde: Estilo.bordeControl)
                .contentShape(Rectangle())
        }
        .buttonStyle(EstiloBotonPlanoBrida())
        .accessibilityLabel(texto)
        .tooltipBrida(texto)
    }
}
