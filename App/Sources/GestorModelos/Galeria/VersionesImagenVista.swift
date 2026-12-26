//
//  VersionesImagenVista.swift — lista de la original y sus ediciones
//

import AppKit
import GestorModelosCore
import SwiftUI

struct VersionesImagenVista: View {
    let original: ImagenEditableGaleria
    let almacen: AlmacenOrganizacionGaleria
    let alComparar: (VersionEditadaGaleria) -> Void
    /// Lanza si el archivo no se puede borrar; la hoja lo muestra.
    let alEliminar: (VersionEditadaGaleria) throws -> Void

    @State private var pendienteBorrado: VersionEditadaGaleria?
    @State private var fallo: String?

    private var versiones: [VersionEditadaGaleria] {
        almacen.estado.versionesDe(original.jobId)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: Estilo.espacioControl) {
                    fila(titulo: TextosZona02b.texto("zona02b.galeriaversionesimagenvistaswift.001"), ruta: original.ruta, detalle: TextosZona02b.texto("zona02b.galeriaversionesimagenvistaswift.002")) {
                        botonTexto(TextosZona02b.texto("zona02b.galeriaversionesimagenvistaswift.003"), ayuda: TextosZona02b.texto("zona02b.galeriaversionesimagenvistaswift.004")) { abrir(original.ruta) }
                    }
                    ForEach(versiones.reversed()) { version in
                        fila(titulo: TextosZona02b.texto("zona02b.galeriaversionesimagenvistaswift.005"), ruta: version.ruta,
                             detalle: EditorRapidoImagen.resumen(version.receta)) {
                            if pendienteBorrado == version {
                                botonTexto(TextosZona02b.texto("zona02b.galeriaversionesimagenvistaswift.006"), ayuda: TextosZona02b.texto("zona02b.galeriaversionesimagenvistaswift.007")) { eliminar(version) }
                                botonTexto(TextosZona02b.texto("zona02b.galeriaversionesimagenvistaswift.008"), ayuda: TextosZona02b.texto("zona02b.galeriaversionesimagenvistaswift.008")) { pendienteBorrado = nil }
                            } else {
                                botonTexto(TextosZona02b.texto("zona02b.galeriaversionesimagenvistaswift.003"), ayuda: TextosZona02b.texto("zona02b.galeriaversionesimagenvistaswift.004")) { abrir(version.ruta) }
                                botonTexto(TextosZona02b.texto("zona02b.galeriaversionesimagenvistaswift.009"), ayuda: TextosZona02b.texto("zona02b.galeriaversionesimagenvistaswift.010"),
                                           identificador: IdentificadoresGaleria.compararVersion) { alComparar(version) }
                                botonTexto(TextosZona02b.texto("zona02b.galeriaversionesimagenvistaswift.011"), ayuda: TextosZona02b.texto("zona02b.galeriaversionesimagenvistaswift.007")) { pendienteBorrado = version }
                            }
                        }
                    }
                    if versiones.isEmpty {
                        Text(TextosZona02b.texto("zona02b.galeriaversionesimagenvistaswift.012"))
                            .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    }
                }
            }
            .barrasEnMargenBrida()
            if let fallo {
                Text(fallo).font(Estilo.ayuda).foregroundStyle(Estilo.estadoError)
            }
        }
        .padding(Estilo.espacioTarjeta)
        .frame(width: 560, height: 480)
    }

    private func fila<Acciones: View>(titulo: String, ruta: String, detalle: String,
                                      @ViewBuilder acciones: () -> Acciones) -> some View {
        HStack(alignment: .center, spacing: Estilo.espacioGrupo) {
            MiniaturaArchivo(ruta: ruta)
            VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                Text(titulo).font(Estilo.mono(13)).foregroundStyle(Estilo.texto)
                Text(detalle).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .lineLimit(2)
            }
            Spacer(minLength: 0)
            HStack(spacing: Estilo.espacioControl) {
                acciones()
            }
        }
        .padding(Estilo.espacioControl)
        .overlay { Estilo.forma(.panel).strokeBorder(Estilo.linea, lineWidth: 1) }
    }

    private func botonTexto(_ texto: String, ayuda: String, identificador: String? = nil,
                            accion: @escaping () -> Void) -> some View {
        Button(texto, action: accion)
            .buttonStyle(.bridaSecundario)
            .tooltipBrida(ayuda)
            .accessibilityLabel(ayuda)
            .accessibilityIdentifier(identificador ?? "")
    }

    private func abrir(_ ruta: String) {
        NSWorkspace.shared.open(URL(fileURLWithPath: ruta))
    }

    private func eliminar(_ version: VersionEditadaGaleria) {
        do {
            try alEliminar(version)
            pendienteBorrado = nil
            fallo = nil
        } catch {
            fallo = TextosZona02b.texto("zona02b.galeriaversionesimagenvistaswift.013")
        }
    }
}

/// Miniatura del archivo, decodificada a tamaño de lista.
private struct MiniaturaArchivo: View {
    let ruta: String
    @State private var imagen: CGImage?

    var body: some View {
        ZStack {
            Rectangle().fill(Estilo.relleno)
            if let imagen {
                Image(decorative: imagen, scale: 1).resizable().scaledToFit().padding(4)
            }
        }
        .frame(width: 72, height: 72)
        .marcoBrida()
        .task(id: ruta) { imagen = EditorRapidoImagen.miniatura(de: ruta, lado: 144) }
    }
}
