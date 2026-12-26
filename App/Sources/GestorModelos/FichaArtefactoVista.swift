//
//  FichaArtefactoVista.swift — identidad, revisión, licencia y ficheros
//

import GestorModelosCore
import SwiftUI

struct FichaArtefactoVista: View {
    let item: ItemCatalogo
    let proveedor: ProveedorCatalogo

    private var ficha: FichaArtefacto { PresentacionArtefacto.desde(item, proveedor: proveedor) }

    /// Sin licencia publicada no se repite «No informado · fuente: No informado»:
    /// la ausencia se dice una vez y se explica, sin inferir nada del repositorio.
    private var licencia: some View {
        let publicada = PresentacionMetadatosFicha.licencia(
            ficha.licencia, fuente: ficha.fuenteLicencia,
            sinDato: PresentacionArtefacto.noInformado)
        return VStack(alignment: .leading, spacing: 2) {
            FilaClaveValor(TextosZona02a.t("zona02a.fichaartefactovistaswift.001"), publicada.texto, anchoClave: 120)
            Text(publicada.procedencia.map { TextosZona02a.t("zona02a.fichaartefactovistaswift.013", String(describing: ($0))) }
                 ?? TextosZona02a.t("zona02a.fichaartefactovistaswift.005"))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityHidden(true)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            EtiquetaBrida(TextosZona02a.t("zona02a.fichaartefactovistaswift.006"))
            FilaClaveValor(TextosZona02a.t("zona02a.fichaartefactovistaswift.007"), ficha.proveedor, anchoClave: 120)
            FilaClaveValor(TextosZona02a.t("zona02a.fichaartefactovistaswift.002"), ficha.idRepositorio, anchoClave: 120)
            FilaClaveValor(TextosZona02a.t("zona02a.fichaartefactovistaswift.008"), ficha.propietario, anchoClave: 120)
            FilaClaveValor(TextosZona02a.t("zona02a.fichaartefactovistaswift.003"), ficha.modelo, anchoClave: 120)
            FilaClaveValor(TextosZona02a.t("zona02a.fichaartefactovistaswift.009"), ficha.revision, anchoClave: 120)
            FilaClaveValor(TextosZona02a.t("zona02a.fichaartefactovistaswift.004"),
                           "\(ficha.modalidad) (\(ficha.modalidadCanonica))", anchoClave: 120)
            FilaClaveValor(TextosZona02a.t("zona02a.fichaartefactovistaswift.010"), "\(ficha.tarea) (\(ficha.tareaCanonica))", anchoClave: 120)
            if let descripcion = ficha.descripcion, !descripcion.isEmpty {
                FilaClaveValor(TextosZona02a.t("descripcion.titulo"), descripcion, anchoClave: 120)
            }
            licencia
            FilaClaveValor(TextosZona02a.t("zona02a.fichaartefactovistaswift.011"), ficha.compatibilidad, anchoClave: 120)
            if let causa = ficha.causaCompatibilidadVisible(motivoEncaje: item.compatibilidadMotivo) {
                FilaClaveValor(TextosZona02a.t("zona02a.fichaartefactovistaswift.012"), causa, anchoClave: 120)
            }
            ReglaBrida()
            EtiquetaBrida(TextosZona02a.t("artefacto.ficheros", String(ficha.archivos.count)))
            if ficha.archivos.isEmpty {
                Text(TextosZona02a.t("artefacto.sin-ficheros"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                if ficha.archivos.allSatisfy({ $0.cuantizacion == PresentacionArtefacto.noInformado }) {
                    Text(TextosZona02a.t("artefacto.sin-cuantizacion"))
                        .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(ficha.archivos, id: \.nombre) { archivo in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(archivo.nombre)
                            .font(Estilo.mono(12)).foregroundStyle(Estilo.texto)
                            .lineLimit(2).truncationMode(.middle)
                            .tooltipBrida(archivo.nombre)
                        Text(TextosZona02a.t("artefacto.fila", archivo.rol, PresentacionArtefacto.formato(archivo.formato), archivo.tamano))
                            .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                            .fixedSize(horizontal: false, vertical: true)
                        if archivo.cuantizacion != PresentacionArtefacto.noInformado {
                            Text(TextosZona02a.t("artefacto.cuantizacion", archivo.cuantizacion))
                                .font(Estilo.procedencia).foregroundStyle(Estilo.textoEnfasis)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Text(TextosZona02a.t("artefacto.hash", archivo.hash))
                            .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                            .monospacedDigit()
                            .tooltipBrida(archivo.hashCompleto ?? PresentacionArtefacto.noInformado)
                        Text(archivo.escaneo)
                            .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .combine)
                    ReglaBrida()
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(ficha.etiquetaAccesibilidad)
    }
}
