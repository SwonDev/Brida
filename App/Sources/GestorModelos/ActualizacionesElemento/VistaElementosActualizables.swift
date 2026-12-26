//
//  VistaElementosActualizables.swift — runtimes y nodos de ComfyUI en su sección
//
//  Una lista de bloques (un elemento por bloque) con su versión instalada, la disponible
//  y el canal. La comprobación se pide aquí y no se sondea: en reposo solo se lee el
//  inventario del backend. El enganche de descubrimiento apunta al contrato del catálogo
//  de motores sin fingir que ya existe.
//

import GestorModelosCore
import SwiftUI

struct VistaElementosActualizables: View {
    let categoria: CategoriaElementoActualizable
    var consultaFicha: String? = nil

    @Environment(AlmacenApp.self) private var almacen
    @State private var actualizaciones = AlmacenActualizacionesElemento()

    private var elementos: [ElementoActualizable] {
        actualizaciones.elementos(de: categoria).filter { elemento in
            guard let consultaFicha else { return true }
            let prefijo = "\(categoria.rawValue):"
            let referencia = elemento.id.hasPrefix(prefijo)
                ? String(elemento.id.dropFirst(prefijo.count)) : elemento.id
            return consultaFicha == elemento.id || consultaFicha == referencia
        }
    }

    private var titulo: String {
        categoria == .runtime ? TextosZona02a.t("actualizacion.runtimes.titulo") : TextosZona02a.t("actualizacion.nodos.titulo")
    }

    private var detalle: String {
        categoria == .runtime
            ? TextosZona02a.t("actualizacion.runtimes.detalle")
            : TextosZona02a.t("actualizacion.nodos.detalle")
    }

    var body: some View {
        ContenedorSeccion {
            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                    Text(titulo).font(Estilo.mono(13)).foregroundStyle(Estilo.texto)
                        .accessibilityAddTraits(.isHeader)
                    Text(detalle).font(Estilo.descripcion).foregroundStyle(Estilo.textoSecundario)
                }
                Spacer(minLength: Estilo.espacioControl)
                if let comprobado = actualizaciones.ultimaComprobacion {
                    Text(TextosZona02a.t("actualizacion.comprobado", FormatoNumeros.fecha(texto: comprobado)))
                        .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                }
                Button(actualizaciones.comprobando ? TextosZona02a.t("comun.buscando") : TextosZona02a.t("comun.buscar-actualizaciones")) {
                    Task { await actualizaciones.comprobar(categoria) }
                }
                .buttonStyle(.bridaSecundario)
                .disabled(actualizaciones.comprobando || actualizaciones.hayOperacion)
                .accessibilityLabel(TextosZona02a.t("actualizacion.buscar.accesible-categoria", categoria.pluralEnMinuscula))
            }
        } contenido: {
            VStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
                contenido
                if !actualizaciones.problemas.isEmpty {
                    PanelBrida(titulo: TextosZona02a.t("actualizacion.problemas.titulo"),
                               detalle: TextosZona02a.t("actualizacion.problemas.detalle")) {
                        ForEach(actualizaciones.problemas, id: \.elemento) { problema in
                            FilaClaveValor(problema.elemento, TextoLegible.limpiar(problema.mensaje),
                                           anchoClave: 220)
                        }
                    }
                }
            }
        }
        .cabeceraBrida(subtitulo: TextosZona02a.t("actualizacion.cabecera.subtitulo", categoria.pluralEnMinuscula))
        .task { await actualizaciones.cargar(categoria) }
        .onChange(of: actualizaciones.politicaGlobal?.actualizado) { _, _ in
            Task { await actualizaciones.refrescar(categoria) }
        }
    }

    @ViewBuilder
    private var contenido: some View {
        switch actualizaciones.fase {
        case .inicial, .cargando:
            EstadoCargando(seccion: categoria == .runtime ? TextosZona02a.t("actualizacion.cargando.runtimes") : TextosZona02a.t("actualizacion.cargando.nodos"))
        case let .error(mensaje):
            EstadoSinDatos(titulo: TextosZona02a.t("actualizacion.error.inventario-corto"), causa: mensaje, esError: true) {
                Task { await actualizaciones.cargar(categoria) }
            }
        case .vacio:
            EstadoSinDatos(titulo: emptyTitulo, causa: emptyCausa, esError: false) {
                Task { await actualizaciones.cargar(categoria) }
            }
        case .listo:
            LazyVStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
                ForEach(elementos) { elemento in
                    PanelBrida {
                        VistaActualizacionElemento(elemento: elemento, almacen: actualizaciones,
                                                   inventario: almacen.inventario.valor ?? [])
                    }
                    .id(elemento.id)
                }
            }
        }
    }

    private var emptyTitulo: String {
        categoria == .runtime ? TextosZona02a.t("actualizacion.vacio.runtimes") : TextosZona02a.t("actualizacion.vacio.nodos")
    }

    private var emptyCausa: String {
        categoria == .runtime
            ? TextosZona02a.t("actualizacion.vacio.runtimes-causa")
            : TextosZona02a.t("actualizacion.vacio.nodos-causa")
    }
}

/// Enganche: el catálogo real vive en Recomendados.
struct DescubrimientoVista: View {
    let categoria: CategoriaElementoActualizable

    private var que: String {
        categoria == .runtime ? TextosZona02a.t("actualizacion.descubrir.runtimes") : TextosZona02a.t("actualizacion.descubrir.nodos")
    }

    var body: some View {
        ContenedorSeccion {
            Text(TextosZona02a.t("actualizacion.descubrir.titulo", que))
                .font(Estilo.encabezado).foregroundStyle(Estilo.texto)
                .accessibilityAddTraits(.isHeader)
        } contenido: {
            PanelBrida(titulo: TextosZona02a.t("actualizacion.descubrir.catalogo"),
                       detalle: TextosZona02a.t("actualizacion.descubrir.catalogo-detalle")) {
                Text(TextosZona02a.t("actualizacion.descubrir.instalados", que))
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
            }
        }
        .cabeceraBrida(ayuda: TextosZona02a.t("actualizacion.descubrir.ayuda"))
    }
}
