//
//  VistaManualBrida.swift — ventana del manual integrado
//
//  Una ventana propia, no una hoja: el manual se consulta mientras se trabaja.
//  El catálogo de secciones es el MANUAL.md empaquetado; no hay copia aparte.
//

import AppKit
import GestorModelosCore
import SwiftUI

struct VistaManualBrida: View {
    private let contenido = ManualBrida.contenido
    @State private var consulta = ""
    @State private var seleccion: String?

    private var visibles: [SeccionManual] {
        ManualBrida.filtrar(consulta, en: contenido.secciones)
    }

    private var actual: SeccionManual? {
        if let seleccion, let elegida = visibles.first(where: { $0.id == seleccion }) {
            return elegida
        }
        return visibles.first
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            cabecera
            ReglaBrida()
            if contenido.disponible {
                cuerpo
            } else {
                ausencia
            }
        }
        .frame(minWidth: 780, minHeight: 560)
        .background(Estilo.superficie)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(TextosZona02d.t("manual.titulo"))
    }

    private var cabecera: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
            Text(TextosZona02d.t("manual.descripcion"))
                .font(Estilo.ayuda)
                .foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, Estilo.espacioMargen)
        .padding(.vertical, Estilo.espacioTarjeta)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var cuerpo: some View {
        HStack(alignment: .top, spacing: 0) {
            indice
                .frame(width: Estilo.anchoNavegador)
            ReglaBrida(vertical: true)
            pagina
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var indice: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            CampoBusquedaBrida(texto: $consulta, indicacion: TextosZona02d.t("manual.buscar"))
                .menuEdicionBrida { }
                .padding(.horizontal, Estilo.espacioGrupo)
                .padding(.top, Estilo.espacioGrupo)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if visibles.isEmpty {
                        Text(TextosZona02d.t("manual.sin-coincidencias", "\(consulta)"))
                            .font(Estilo.ayuda)
                            .foregroundStyle(Estilo.textoSecundario)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(Estilo.espacioGrupo)
                    }
                    ForEach(visibles) { seccion in
                        fila(seccion)
                    }
                }
                .padding(.vertical, Estilo.espacioControl)
            }
            .barrasBrida()
        }
    }

    private func fila(_ seccion: SeccionManual) -> some View {
        let elegida = actual?.id == seccion.id
        return Button {
            seleccion = seccion.id
        } label: {
            HStack(spacing: Estilo.espacioControl) {
                Text(seccion.titulo)
                    .font(Estilo.cuerpo)
                    .foregroundStyle(elegida ? Estilo.texto : Estilo.textoCuerpo)
                    .lineLimit(2)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Estilo.espacioGrupo)
            .padding(.vertical, Estilo.espacioControl)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(elegida ? Estilo.superficieSecundaria : Color.clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(EstiloBotonPlanoBrida())
        .accessibilityAddTraits(elegida ? .isSelected : [])
        .accessibilityLabel(seccion.titulo)
    }

    @ViewBuilder
    private var pagina: some View {
        if let actual {
            ScrollView {
                VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
                    HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioGrupo) {
                        Text(actual.titulo).font(Estilo.tituloVista)
                        Spacer(minLength: Estilo.espacioGrupo)
                        if ManualBrida.tieneLibroDeAyuda() {
                            Button(TextosZona02d.t("manual.abrir-en-ayuda")) {
                                NSHelpManager.shared.openHelpAnchor(actual.id, inBook: ManualBrida.nombreLibro)
                            }
                            .accessibilityHint(TextosZona02d.t("manual.abrir-en-ayuda-ayuda"))
                        }
                    }
                    ReglaBrida()
                    LectorMarkdownBrida(lineas: MarkdownSaneado.lineas(actual.markdown))
                }
                .padding(Estilo.espacioMargen)
                // 640 pt con Inter 13 deja 70–80 caracteres por línea; 760 daba
                // cerca de 100 y cansaba la lectura.
                .frame(maxWidth: 640, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .barrasBrida()
        }
    }

    private var ausencia: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            EstadoSinDatos(titulo: TextosZona02d.t("manual.no-disponible"), causa: ManualBrida.mensajeAusente, esError: true)
        }
        .padding(Estilo.espacioMargen)
        .frame(maxWidth: 720, alignment: .leading)
    }
}
