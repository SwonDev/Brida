//
//  VistaAjustes+Cache.swift — panel de caché con tamaños, tope y purga LRU
//
//  La instantánea de último estado se muestra con su tamaño fijo; las miniaturas,
//  con su tope configurable. Bajar el tope o purgar piden confirmación: las
//  miniaturas son copias y se regeneran al abrir la galería.
//

import GestorModelosCore
import SwiftUI

struct CacheAjustesVista: View {
    @Environment(AlmacenApp.self) private var appAlmacen: AlmacenApp?
    @State var almacen = AlmacenCacheAjustes()
    @State private var topePendiente: Int?
    @State private var confirmarPurga = false

    private var almacenamiento: NombreAlmacenamiento { appAlmacen?.nombreAlmacenamiento ?? .actual }

    var body: some View {
        PanelBrida(titulo: TextosZona02c.t("cache.titulo"),
                   detalle: TextosZona02c.t("cache.detalle", almacenamiento.en)) {
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                EtiquetaBrida(TextosZona02c.t("cache.ultimo-estado"))
                FilaAjusteBrida(TextosZona02c.t("cache.tamano")) {
                    Text(textoInstantanea).font(Estilo.mono(12)).foregroundStyle(Estilo.texto)
                }
                Text(TextosZona02c.t("cache.instantanea-ayuda"))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
                ReglaBrida()

                EtiquetaBrida(TextosZona02c.t("cache.miniaturas"))
                if let informe = almacen.informe, let bytes = informe.miniaturasBytes {
                    FilaAjusteBrida(TextosZona02c.t("cache.en-uso")) {
                        Text(AlmacenCacheAjustes.texto(bytes)).font(Estilo.mono(12)).foregroundStyle(Estilo.texto)
                    }
                    FilaAjusteBrida(TextosZona02c.t("cache.tope")) {
                        MenuBrida(
                            TextosZona02c.t("cache.tope-accesible"),
                            opciones: PresupuestoCacheMiniaturas.opciones.map { (valor: $0, titulo: AlmacenCacheAjustes.texto($0)) },
                            seleccion: Binding(get: { informe.tope }, set: { elegirTope($0) }),
                            mostrarEtiqueta: false
                        )
                        .disabled(almacen.ocupado)
                    }
                    Button(TextosZona02c.t("cache.purgar-menos-usadas")) { confirmarPurga = true }
                        .buttonStyle(.bridaSecundario)
                        .disabled(almacen.ocupado || bytes == 0)
                } else if almacen.informe != nil {
                    FilaClaveValor(TextosZona02c.t("cache.estado"), TextosZona02c.t("cache.no-conectado", almacenamiento.alInicio), anchoClave: 150)
                }
                if let mensaje = almacen.mensaje {
                    Text(mensaje).font(Estilo.ayuda).foregroundStyle(Estilo.estadoActivo)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .etiquetasAjusteAlineadas()
        .anclaAjuste("cache.panel")
        .task { await LecturaAlEntrar.leer(almacen) { await almacen.cargar() } }
        .dialogoBrida(
            TextosZona02c.t("cache.bajar-tope-titulo"),
            isPresented: Binding(get: { topePendiente != nil }, set: { if !$0 { topePendiente = nil } }),
            mensaje: TextosZona02c.t("cache.bajar-tope-mensaje"),
            confirmar: AccionDialogoBrida(titulo: TextosZona02c.t("cache.bajar-tope-confirmar"), destructiva: true) {
                guard let nuevo = topePendiente else { return }
                topePendiente = nil
                Task { await almacen.fijarTope(nuevo) }
            }
        )
        .dialogoBrida(
            TextosZona02c.t("cache.purgar-titulo"),
            isPresented: $confirmarPurga,
            mensaje: TextosZona02c.t("cache.purgar-mensaje"),
            confirmar: AccionDialogoBrida(titulo: TextosZona02c.t("cache.purgar-confirmar"), destructiva: true) {
                Task { await almacen.purgarMenosUsadas() }
            }
        )
    }

    private var textoInstantanea: String {
        guard let bytes = almacen.informe?.instantaneaBytes else { return TextosZona02c.t("cache.sin-instantanea") }
        return TextosZona02c.t("cache.tamano-instantanea", AlmacenCacheAjustes.texto(bytes),
                               AlmacenCacheAjustes.texto(AlmacenInstantaneasSQLite.limiteTotal))
    }

    private func elegirTope(_ nuevo: Int) {
        if almacen.bajaRequiereConfirmacion(tope: nuevo) {
            topePendiente = nuevo
        } else {
            Task { await almacen.fijarTope(nuevo) }
        }
    }
}

// MARK: - Índice de búsqueda de Ajustes

extension FichaIndiceAjustes {
    static var cache: FichaIndiceAjustes {
        FichaIndiceAjustes(
            id: "cache", titulo: TextosZona02c.t("cache.titulo"),
            entradas: [
                EntradaIndiceAjustes(
                    id: "cache.panel", control: TextosZona02c.t("cache.control"),
                    terminos: ["caché", "cache", "miniaturas", "tope", "purgar", "liberar", "espacio",
                               "menos usadas", "LRU", "instantánea", "instantanea", "tamaño"]),
            ])
    }
}
