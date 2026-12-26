//
//  VentanaFicha.swift — contenido de una ficha en ventana separada
//
//  Todas las ventanas leen el mismo `AlmacenApp` y el mismo
//  `AlmacenExplorador` inyectados por `AppEntry`: cuando cambia una lectura,
//  cambian a la vez todas las fichas abiertas.
//

import GestorModelosCore
import SwiftUI

struct VentanaFicha: View {
    let id: IdFichaModelo
    @Environment(AlmacenApp.self) private var app
    @Environment(AlmacenExplorador.self) private var explorador
    @Environment(GestorVentanasFicha.self) private var gestor
    @Environment(\.dismiss) private var dismiss
    /// `FichaModelo` lee estos almacenes del entorno; en el inspector los
    /// inyecta `VistaInventario`, aquí deben inyectarse también.
    @State private var actualizaciones = AlmacenActualizaciones()
    @State private var servicios = AlmacenServicios()

    /// Gestión en disco del modelo de esta ventana (tamaño, respaldar, mover, eliminar).
    @State private var gestion: AlmacenGestion?
    /// Lectura independiente por id para fichas HF/Civitai aunque cambie la búsqueda.
    @State private var fichaCatalogoCargada = EstadoFicha()

    var body: some View {
        Group {
            if id.origen == .inventario {
                contenido
            } else {
                contenido.ventanaDeFicha(titulo: titulo, cerrar: cerrar) {
                    Button(TextosZona02c.t("comun.actualizar")) { Task { await cargarFichaCatalogo(forzar: true) } }
                        .buttonStyle(.bridaSecundario)
                        .disabled(fichaCatalogoCargada.fase == .cargando)
                        .keyboardShortcut("r", modifiers: .command)
                }
            }
        }
        .environment(actualizaciones)
        .environment(servicios)
        .gestionModelos(gestion)
        .frame(minWidth: 720, minHeight: 560)
        .onAppear {
            // Las ventanas se crean antes de que aparezca la principal: la
            // apariencia de captura y la lectura del inventario se piden aquí.
            ArgumentosCaptura.aplicarApariencia()
            if id.origen == .inventario {
                Task { await app.cargarSiHaceFalta(Seccion.inventario) }
                if gestion == nil {
                    let nueva = AlmacenGestion.para(app)
                    gestion = nueva
                    Task { await nueva.cargarInventario() }
                }
            }
        }
        .task(id: id) {
            await cargarFichaCatalogo(forzar: false)
        }
        .onDisappear { gestor.cerrar(id) }
    }

    private var titulo: String { id.titulo ?? NombreModelo.visible(id.referencia ?? id.id).nombre }

    @ViewBuilder
    private var contenido: some View {
        switch id.origen {
        case .inventario:
            VentanaFichaUniversal(id: IdFichaUniversal(tipo: .modelo, referencia: id.id, titulo: id.titulo))
        case .hf, .civitai:
            let proveedor: ProveedorCatalogo = id.origen == .hf ? .hf : .civitai
            if let item = itemCatalogoDisponible(proveedor: proveedor) {
                fichaCatalogo(item: item, proveedor: proveedor)
            } else {
                switch fichaCatalogoCargada.fase {
                case .inicial, .cargando:
                    EstadoCargando(seccion: TextosZona02c.t("ventana-ficha.cargando", id.titulo ?? id.referencia ?? id.id), forma: TextosZona02c.formaCarga("ventana-ficha.cargando"))
                case let .requiereCuenta(motivo), let .noDisponible(motivo), let .error(motivo):
                    EstadoSinDatos(
                        titulo: TextosZona02c.t("ventana-ficha.no-cargar"),
                        causa: motivo,
                        esError: true,
                        accion: TextosZona02c.t("comun.reintentar"),
                        bloqueo: .buscarEnLinea
                    ) {
                        Task { await cargarFichaCatalogo(forzar: true) }
                    }
                case let .limite(segundos):
                    EstadoSinDatos(
                        titulo: TextosZona02c.t("ventana-ficha.limite-peticiones"),
                        causa: segundos.map { TextosZona02c.t("ventana-ficha.espera-segundos", "\($0)") }
                            ?? TextosZona02c.t("ventana-ficha.proveedor-limito"),
                        esError: true,
                        accion: TextosZona02c.t("comun.reintentar"),
                        bloqueo: .buscarEnLinea
                    ) {
                        Task { await cargarFichaCatalogo(forzar: true) }
                    }
                case .vacio, .listo, .cargandoMas:
                    EstadoSinDatos(
                        titulo: TextosZona02c.t("ventana-ficha.no-encontrada"),
                        causa: TextosZona02c.t("ventana-ficha.modelo-no-encontrado", id.titulo ?? id.referencia ?? id.id, proveedor.titulo),
                        esError: false,
                        accion: TextosZona02c.t("comun.reintentar"),
                        bloqueo: .buscarEnLinea
                    ) {
                        Task { await cargarFichaCatalogo(forzar: true) }
                    }
                }
            }
        }
    }

    private func itemCatalogoDisponible(proveedor: ProveedorCatalogo) -> ItemCatalogo? {
        if let cargado = fichaCatalogoCargada.item { return cargado }
        let referencia = id.referencia ?? id.id
        if let fichaInspector = explorador.ficha.item,
           fichaInspector.id == referencia || fichaInspector.id == id.id {
            return fichaInspector
        }
        return explorador.estado(proveedor).items.first(where: {
            $0.id == referencia || $0.id == id.id
        })
    }

    private func cargarFichaCatalogo(forzar: Bool) async {
        guard id.origen == .hf || id.origen == .civitai else { return }
        let proveedor: ProveedorCatalogo = id.origen == .hf ? .hf : .civitai
        let existente = itemCatalogoDisponible(proveedor: proveedor)
        if !forzar, let existente, existente.metadatosCompletos {
            fichaCatalogoCargada = EstadoFicha(fase: .listo, item: existente, mensaje: nil)
            return
        }
        fichaCatalogoCargada = EstadoFicha(fase: .cargando, item: existente, mensaje: nil)
        let filtros = RestauracionBrida.compartida.filtros(para: proveedor)
        let resultado = await explorador.cargarFichaPorId(
            proveedor: proveedor,
            id: id.referencia ?? id.id,
            filtros: filtros
        )
        if resultado.item == nil, let existente {
            fichaCatalogoCargada = EstadoFicha(fase: .listo, item: existente, mensaje: resultado.mensaje)
        } else {
            fichaCatalogoCargada = resultado
        }
    }

    @ViewBuilder
    private func fichaCatalogo(item: ItemCatalogo, proveedor: ProveedorCatalogo) -> some View {
        if proveedor == .hf {
            FichaHF(cerrar: cerrar, itemFijado: item)
        } else {
            VistaFichaCatalogo(proveedor: proveedor, cerrar: cerrar, itemFijado: item)
        }
    }

    private func cerrar() {
        dismiss()
        gestor.cerrar(id)
    }
}
