//
//  HojaActualizacionesModelo.swift — actualizaciones de los modelos del Inventario
//
//  El Inventario lista miles de filas: las acciones por modelo viven en esta
//  hoja (y en el menú contextual de cada fila) para no anidar botones dentro de
//  la fila que abre la ficha. Cada elemento enseña sus versiones, su canal, el
//  impacto, la vuelta atrás y su historial con el mismo bloque que el resto de
//  secciones. La comprobación es explícita: abrir la hoja no sale a la red.
//

import GestorModelosCore
import SwiftUI

struct HojaActualizacionesModelo: View {
    /// `nil` lista todo el inventario; con un id, solo ese modelo.
    var seleccion: String?
    /// Filas del Inventario, para nombrar los modelos afectados por un cambio.
    var inventario: [FilaModelo] = []

    @State private var actualizaciones = AlmacenActualizacionesElemento()
    @State private var consulta = ""
    @State private var soloConCambio = false

    private var elementos: [ElementoActualizable] {
        var lista = actualizaciones.elementos(de: .modelo)
        if let seleccion {
            lista = lista.filter { $0.id == "modelo:\(seleccion)" }
        } else if !consulta.isEmpty {
            let texto = consulta.lowercased()
            lista = lista.filter {
                $0.nombre.lowercased().contains(texto) || $0.id.lowercased().contains(texto)
            }
        }
        if soloConCambio {
            lista = lista.filter { $0.estado == "actualizacion" || $0.estado == "reciente" }
        }
        return lista
    }

    private var conCambio: Int {
        actualizaciones.elementos(de: .modelo).filter { $0.estado == "actualizacion" }.count
    }

    var body: some View {
        ContenedorSeccion {
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                    VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                        Text(titulo).font(Estilo.mono(13)).foregroundStyle(Estilo.texto)
                            .accessibilityAddTraits(.isHeader)
                    }
                    Spacer(minLength: Estilo.espacioControl)
                    if conCambio > 0 {
                        InsigniaBrida(TextosZona02a.t("actualizacion.hoja.modelos.contador", "\(conCambio)"), tono: .trabajando)
                    }
                    Button(actualizaciones.comprobando ? TextosZona02a.t("comun.buscando") : TextosZona02a.t("comun.buscar-actualizaciones")) {
                        Task { await actualizaciones.comprobar(.modelo) }
                    }
                    .buttonStyle(.bridaSecundario)
                    .disabled(actualizaciones.comprobando || actualizaciones.hayOperacion)
                    .accessibilityLabel(TextosZona02a.t("actualizacion.buscar.accesible"))
                }
                if seleccion == nil {
                    HStack(spacing: Estilo.espacioControl) {
                        CampoBusquedaBrida(texto: $consulta, indicacion: TextosZona02a.t("actualizacion.filtro.modelos"),
                                           etiquetaAccesibleCampo: TextosZona02a.t("actualizacion.filtro.modelos-accesible"))
                        Button(soloConCambio ? TextosZona02a.t("actualizacion.filtro.ver-todos") : TextosZona02a.t("actualizacion.filtro.solo-cambio")) {
                            soloConCambio.toggle()
                        }
                        .buttonStyle(.bridaSecundario)
                        .accessibilityLabel(soloConCambio ? TextosZona02a.t("actualizacion.filtro.ver-todos-accesible") : TextosZona02a.t("actualizacion.filtro.solo-cambio-accesible"))
                        Spacer(minLength: 0)
                    }
                }
            }
        } contenido: {
            contenido
        }
        .task {
            await actualizaciones.cargar(.modelo)
            if let seleccion { await actualizaciones.cargarHistorial("modelo:\(seleccion)") }
        }
    }

    private var titulo: String {
        if let seleccion { return TextosZona02a.t("actualizacion.titulo.con-seleccion", seleccion) }
        return TextosZona02a.t("actualizacion.titulo.modelos")
    }

    @ViewBuilder
    private var contenido: some View {
        switch actualizaciones.fase {
        case .inicial, .cargando:
            EstadoCargando(seccion: TextosZona02a.t("actualizacion.cargando"))
        case let .error(mensaje):
            EstadoSinDatos(titulo: TextosZona02a.t("actualizacion.error.inventario"),
                           causa: mensaje, esError: true) {
                Task { await actualizaciones.cargar(.modelo) }
            }
        case .vacio:
            EstadoSinDatos(titulo: TextosZona02a.t("actualizacion.vacio.sin-modelos"),
                           causa: TextosZona02a.t("actualizacion.vacio.sin-modelos-causa"),
                           esError: false) {
                Task { await actualizaciones.cargar(.modelo) }
            }
        case .listo:
            if elementos.isEmpty {
                EstadoSinDatos(titulo: soloConCambio ? TextosZona02a.t("actualizacion.vacio.sin-cambio") : TextosZona02a.t("actualizacion.vacio.sin-coincidencia"),
                               causa: soloConCambio
                                   ? TextosZona02a.t("actualizacion.vacio.borrar-filtro")
                                   : TextosZona02a.t("actualizacion.vacio.borrar-texto"),
                               esError: false) { soloConCambio = false; consulta = "" }
            } else {
                LazyVStack(alignment: .leading, spacing: Estilo.espacioTarjeta) {
                    if !actualizaciones.problemas.isEmpty {
                        Text(TextosZona02a.t("actualizacion.problemas.contador", "\(actualizaciones.problemas.count)"))
                            .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    }
                    ForEach(elementos) { elemento in
                        PanelBrida {
                            VistaActualizacionElemento(elemento: elemento, almacen: actualizaciones,
                                                       inventario: inventario)
                        }
                        .id(elemento.id)
                    }
                }
            }
        }
    }
}
