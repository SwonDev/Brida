//
//  HojaPlanDescarga.swift — el plan de descarga, igual se pida desde donde se pida
//
//  Recomendados, el Inventario, las fichas y los exploradores preparan el plan con
//  `AlmacenRecomendados.abrirPlan`; esta hoja, en la ventana principal, lo enseña y lo confirma.
//

import AppKit
import GestorModelosCore
import SwiftUI

struct HojaPlanDescarga: ViewModifier {
    let almacen: AlmacenRecomendados
    let catalogo: [MotorCatalogo]
    @State private var instalacion = AlmacenInstalacionMotor()
    @State private var mostrandoInstalacion = false

    func body(content: Content) -> some View {
        content
            .background { VentanaDelante(pedida: almacen.planEstado != .inactivo) }
            .hojaBrida(isPresented: Binding(
                get: { almacen.planEstado != .inactivo },
                set: { if !$0 { almacen.cerrarPlan() } }
            ), titulo: TextosZona02d.t("recomendados.plan-descarga")) {
                PlanResumen(
                    almacen: almacen,
                    modalidadClave: almacen.planModalidadClave ?? almacen.planCandidato.flatMap {
                        ModalidadesDeclaradas.primera(ModalidadesDeclaradas.claves(candidato: $0))
                    },
                    catalogo: catalogo,
                    prepararInstalacion: { id in
                        // La hoja del plan se cierra antes de abrir la propuesta de
                        // `motor instalar`.
                        almacen.cerrarPlan()
                        Task {
                            mostrandoInstalacion = true
                            await instalacion.preparar(id)
                        }
                    }
                )
            }
            .hojaBrida(isPresented: $mostrandoInstalacion, titulo: TextosZona02d.t("voz.instalar-motor")) {
                InstalacionMotorVista(instalacion: instalacion, avisos: [])
            }
            .onChange(of: mostrandoInstalacion) { _, abierta in if !abierta { instalacion.detenerObservador() } }
    }
}

/// Trae delante la ventana que la contiene cuando `pedida` pasa a cierto: el plan también se pide desde una ficha suelta.
private struct VentanaDelante: NSViewRepresentable {
    let pedida: Bool

    func makeCoordinator() -> Memoria { Memoria() }
    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ vista: NSView, context: Context) {
        defer { context.coordinator.pedida = pedida }
        guard pedida, !context.coordinator.pedida, let ventana = vista.window, !ventana.isKeyWindow,
              !ArgumentosCaptura.esCaptura else { return }
        ventana.makeKeyAndOrderFront(nil)
    }

    final class Memoria { var pedida = false }
}

extension AlmacenApp {
    /// «Descargar» un repositorio de Hugging Face: prepara su plan y lo enseña para confirmarlo.
    func descargar(repo: String, modalidad: String? = nil) {
        abrirPlan(.hf(repo: repo, revision: nil, archivo: nil), titulo: repo, modalidad: modalidad)
    }

    /// «Descargar» un resultado de un explorador, con lo que enseña su fila o su tarjeta.
    func descargar(_ item: ItemCatalogo, de proveedor: ProveedorCatalogo) {
        if proveedor == .hf, let version = item.encaje?.version {
            descargar(repo: version.repo, modalidad: item.modalidad)
        } else {
            abrirPlan(EntradaPlanCatalogo(item, de: proveedor), titulo: item.nombre ?? item.id, modalidad: item.modalidad)
        }
    }

    private func abrirPlan(_ entrada: EntradaPlanCatalogo, titulo: String, modalidad: String?) {
        Task { await recomendados.abrirPlan(entrada, titulo: titulo, modalidadClave: modalidad) }
    }
}

extension EntradaPlanCatalogo {
    /// Lo que se descarga de un resultado. De Civitai, la versión que enseña su tarjeta con su archivo principal.
    init(_ item: ItemCatalogo, de proveedor: ProveedorCatalogo) {
        switch proveedor {
        case .hf:
            self = .hf(repo: item.id, revision: nil, archivo: nil)
        case .civitai:
            let version = item.versionActual
            self = .civitai(modelo: item.id, version: version?.idVersion ?? item.revision,
                            archivo: version?.archivoPrincipal?.id)
        }
    }
}

/// Lo que ofrece un resultado en la lista de cualquier explorador: «Descargar» o su ficha, si no hay nada que descargar o no
/// cabe en este Mac.
struct DescargarOVerFicha: View {
    let proveedor: ProveedorCatalogo
    let item: ItemCatalogo
    let abrir: () -> Void

    var body: some View {
        if item.instaladoItem != true, item.encaje?.seDecideEnLaFicha == true {
            Button(TextosZona02a.t("hf.ver-ficha"), action: abrir)
                .buttonStyle(EstiloBotonBrida(tipo: .secundario, alto: 24))
                .fixedSize()
        } else {
            DescargarCatalogoBoton(proveedor: proveedor, item: item)
        }
    }
}

/// En la ficha de lo que no cabe, junto a su «Descargar».
struct AvisoNoCabeEnEsteMac: View {
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioMicro) {
            IconoPixel(.aviso).accessibilityHidden(true)
            Text(TextosZona02d.t("encaje.aviso-descarga")).font(Estilo.descripcion).fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(Estilo.estadoTrabajando)
        .accessibilityElement(children: .combine)
    }
}

/// «Descargar» en un resultado, sin abrir su ficha. Lo instalado ya lo dice su insignia.
struct DescargarCatalogoBoton: View {
    let proveedor: ProveedorCatalogo
    let item: ItemCatalogo
    var alto: CGFloat = 24
    @Environment(AlmacenApp.self) private var app: AlmacenApp?

    var body: some View {
        if let app, item.instaladoItem != true {
            Button(TextosZona02a.t("ejecucion.descargar")) { app.descargar(item, de: proveedor) }
                .buttonStyle(EstiloBotonBrida(tipo: .secundario, alto: alto))
                .fixedSize()
                .disabled(!puede)
                .deshabilitadaPorCondicion(.descargar, ayuda: puede ? item.encaje?.version?.repo ?? item.id : PresentacionEncaje.explicacion(item.encaje) ?? item.id)
                .accessibilityLabel("\(TextosZona02a.t("ejecucion.descargar")): \(titulo)")
        }
    }

    /// La misma puerta que «Planificar» en la ficha. Mientras se comprueba, se deja pedir.
    private var puede: Bool { item.encaje?.admiteDescarga ?? true }

    private var titulo: String {
        proveedor == .hf ? NombreModelo.visible(item.id).nombre : item.nombre ?? item.id
    }
}
