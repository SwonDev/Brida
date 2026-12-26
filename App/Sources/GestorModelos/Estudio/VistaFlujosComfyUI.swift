//
//  VistaFlujosComfyUI.swift — lista de los flujos oficiales de ComfyUI
//
//  Al elegir uno se cambia la lista por su ficha (`VistaFlujoComfyUI`).
//

import GestorModelosCore
import SwiftUI

struct VistaFlujosComfyUI: View {
    @Bindable var almacen: AlmacenFlujosComfyUI

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            if let aviso = almacen.avisoReceta {
                HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                    IconoPixel(.usarReceta).foregroundStyle(Estilo.iconoTerciario)
                    Text(verbatim: aviso).font(Estilo.ayuda).foregroundStyle(Estilo.textoCuerpo)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
            }
            if almacen.elegido != nil {
                VistaFlujoComfyUI(almacen: almacen)
            } else {
                switch almacen.carga {
                case .sinLeer, .cargando:
                    EstadoCargando(seccion: TextosZona02d.t("comfyui.flujo.cargando"), forma: .lineas)
                case .error(let causa):
                    EstadoSinDatos(titulo: TextosZona02d.t("comfyui.flujo.no-se-pudo-leer"), causa: causa, esError: true) {
                        Task { await almacen.cargar(forzar: true) }
                    }
                case .listo:
                    lista
                }
            }
        }
        .task {
#if !BRIDA_SIN_CAPTURAS
            if ArgumentosCaptura.esCaptura { return }
#endif
            await almacen.cargar()
        }
    }

    private var lista: some View {
        let visibles = almacen.visibles
        return VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Estilo.espacioGrupo) { buscador; tipos; utilizables }
                VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                    buscador
                    HStack(spacing: Estilo.espacioGrupo) { tipos; utilizables }
                }
            }
            Text(TextosZona02d.cantidad(visibles.count, uno: "comfyui.flujo.recuento-uno", varios: "comfyui.flujo.recuento-otros"))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
            if visibles.isEmpty {
                EstadoSinDatos(titulo: TextosZona02d.t("comfyui.flujo.sin-coincidencias"),
                               causa: TextosZona02d.t("comfyui.flujo.sin-coincidencias-causa"), esError: false,
                               accion: TextosZona02d.t("comfyui.flujo.ver-todos")) {
                    almacen.busqueda = ""
                    almacen.filtroTipo = .todos
                    almacen.soloUtilizables = false
                }
            } else {
                ListaBrida(visibles) { flujo in
                    FilaFlujoComfyUI(flujo: flujo) { Task { await almacen.elegir(flujo.flujo) } }
                }
            }
        }
    }

    private var buscador: some View {
        CampoBusquedaBrida(texto: $almacen.busqueda, indicacion: TextosZona02d.t("comfyui.flujo.buscar"),
                           etiquetaAccesibleCampo: TextosZona02d.t("comfyui.flujo.buscar"),
                           identificadorAccesibleCampo: "comfyui-flujos-buscar")
            .frame(minWidth: 260)
    }

    private var tipos: some View {
        SelectorBrida(opciones: FiltroTipoFlujo.allCases.map { ($0, TipoFlujo.titulo($0.tipo)) },
                      seleccion: $almacen.filtroTipo, etiquetaAccesible: TextosZona02d.t("comfyui.flujo.tipo"))
            .fixedSize()
    }

    private var utilizables: some View {
        InterruptorBrida(TextosZona02d.t("comfyui.flujo.solo-utilizables"), activo: $almacen.soloUtilizables)
            .fixedSize()
    }
}

/// Lo que produce un flujo, con su nombre visible.
enum TipoFlujo {
    static func titulo(_ tipo: TipoGeneracion?) -> String {
        switch tipo {
        case .imagen: ModalidadEstudio.imagen.titulo
        case .video: ModalidadEstudio.video.titulo
        case .audio: ModalidadEstudio.audio.titulo
        default: TextosZona02d.t("comfyui.flujo.todos")
        }
    }
}

private struct FilaFlujoComfyUI: View {
    let flujo: FlujoComfyUI
    let abrir: () -> Void
    @State private var encima = false
    @FocusState private var enfocada: Bool

    var body: some View {
        Button(action: abrir) {
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioGrupo) {
                VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                    Text(verbatim: flujo.titulo).font(Estilo.mono(13)).foregroundStyle(Estilo.texto).lineLimit(1)
                    Text(verbatim: flujo.motivo?.texto ?? flujo.descripcion)
                        .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario).lineLimit(2)
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: Estilo.espacioControl)
                if flujo.importado { InsigniaBrida(TextosZona02d.t("comfyui.flujo.importado"), tono: .activo) }
                Text(flujo.motivo == nil ? TipoFlujo.titulo(flujo.tipo) : TextosZona02d.t("comfyui.flujo.no-disponible"))
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
            }
            .padding(.horizontal, Estilo.espacioControl)
            .padding(.vertical, Estilo.espacioMicro)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(encima ? Estilo.rellenoHover : Color.clear, in: Estilo.forma(.control))
            .anilloFocoBrida(enfocada)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focused($enfocada)
        .onHover { encima = $0 }
        .accessibilityHint(TextosZona02d.t("comfyui.flujo.abrir-pista"))
    }
}
