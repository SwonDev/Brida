//
//  ListaCatalogo.swift — lista densa de resultados y paginación por cursor
//
//  Filas separadas por reglas de 1 pt. La revisión y los identificadores
//  internos no aparecen aquí: van en la ficha, dentro de «Procedencia».
//

import GestorModelosCore
import SwiftUI

struct ListaCatalogo: View {
    let proveedor: ProveedorCatalogo
    let estado: EstadoListado
    let cargandoMas: Bool
    var seleccionado: String?
    @FocusState.Binding var focoResultado: String?
    let abrir: (ItemCatalogo) -> Void
    let cargarMas: () -> Void
    @State private var ancho: CGFloat = 800

    private var compacto: Bool { ancho / Estilo.escalaLetra < 560 }

    var body: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            if let nota = estado.notaBusqueda {
                Text(nota)
                    .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(TextosZona02b.texto("zona02b.listacatalogoswift.001"))
            }
            ListaBrida(estado.items) { item in
                FilaCatalogo(item: item, proveedor: proveedor, compacto: compacto,
                             elegida: seleccionado == item.id, focoResultado: $focoResultado) { abrir(item) }
            }
            .accessibilityLabel(TextosZona02b.texto("zona02b.listacatalogoswift.002", [String(describing: (proveedor.titulo))]))
            pieLista
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { ancho = $0 }
    }

    @ViewBuilder
    private var pieLista: some View {
        if estado.cursor != nil {
            Button { cargarMas() } label: {
                HStack(spacing: Estilo.espacioControl) {
                    IconoPixel(.masResultados)
                    Text(TextosZona02b.texto("zona02b.listacatalogoswift.003"))
                }
            }
            .buttonStyle(.bridaSecundario)
            .disabled(cargandoMas)
            .accessibilityLabel(TextosZona02b.texto("zona02b.listacatalogoswift.004"))
        }
    }
}

struct FilaCatalogo: View {
    let item: ItemCatalogo
    let proveedor: ProveedorCatalogo
    let compacto: Bool
    let elegida: Bool
    @FocusState.Binding var focoResultado: String?
    let abrir: () -> Void

    /// Cuenta con singular o plural según la cantidad, ya formateada para la fila.
    private static func conteo(_ cantidad: Int, formateada: String,
                               claveSingular: String, clavePlural: String) -> String {
        TextosZona02b.texto(cantidad == 1 ? claveSingular : clavePlural, [formateada])
    }

    /// Segunda línea: solo campos que el backend entregó.
    private var detalle: String? {
        var partes: [String] = []
        let descargas = item.descargas.map {
            Self.conteo($0, formateada: FormatoNumeros.entero($0),
                        claveSingular: "zona02b.listacatalogoswift.012",
                        clavePlural: "zona02b.listacatalogoswift.013")
        }
        if proveedor == .civitai {
            // Tipo, modelo base, formato y licencia quedan en el tooltip y la ficha:
            // la fila densa conserva lo que decide abrir o descartar.
            if let valor = item.descargas {
                partes.append(Self.conteo(valor, formateada: FormatoNumeros.compactoCivitai(valor),
                                          claveSingular: "zona02b.listacatalogoswift.012",
                                          clavePlural: "zona02b.listacatalogoswift.013"))
            }
        } else {
            if let tarea = item.tarea, !tarea.isEmpty { partes.append(tarea) }
            if !item.formatos.isEmpty { partes.append(item.formatos.joined(separator: ", ")) }
            if let descargas { partes.append(descargas) }
            if let likes = item.likes {
                partes.append(Self.conteo(likes, formateada: FormatoNumeros.entero(likes),
                                          claveSingular: "zona02b.listacatalogoswift.014",
                                          clavePlural: "zona02b.listacatalogoswift.015"))
            }
        }
        return partes.isEmpty ? nil : partes.joined(separator: " · ")
    }

    var body: some View {
        Button(action: abrir) {
            HStack(alignment: .top, spacing: Estilo.espacioGrupo) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.nombre ?? item.id)
                        .font(Estilo.mono(13)).foregroundStyle(Estilo.texto)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(ParaQueSirve.frase(item, proveedor: proveedor))
                        .font(Estilo.descripcion).foregroundStyle(Estilo.textoCuerpo)
                        .fixedSize(horizontal: false, vertical: true)
                    if let detalle {
                        Text(detalle).font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if compacto { EncajeVista(encaje: item.encaje, enLinea: true) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if !compacto {
                    EncajeVista(encaje: item.encaje)
                        .frame(width: EncajeVista.anchoColumna, alignment: .trailing)
                }
            }
            .fondoDeFila(elegida, vuelo: .alrededor(Estilo.espacioControl, vertical: Estilo.espacioControl - 2))
            .contentShape(Rectangle())
        }
        .buttonStyle(EstiloBotonPlanoBrida())
        .focused($focoResultado, equals: item.id)
        // Arrastrar la fila fuera de la app entrega su enlace.
        .enlaceDeTarjeta(item, proveedor: proveedor)
        .tooltipBrida(detalleCompleto)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Self.etiqueta(item))
        .accessibilityAddTraits(elegida ? [.isButton, .isSelected] : .isButton)
    }

    /// Tooltip de la fila: conserva tipo, modelo base, formato y licencia de Civitai.
    private var detalleCompleto: String { Self.detalleCompleto(item, proveedor: proveedor) }

    static func detalleCompleto(_ item: ItemCatalogo, proveedor: ProveedorCatalogo) -> String {
        var partes = [item.id]
        if proveedor == .civitai {
            if let tipo = item.tipo, !tipo.isEmpty { partes.append(tipo) }
            var vistos = Set<String>()
            let bases = item.baseModels.filter { vistos.insert($0).inserted }
            if !bases.isEmpty {
                let resto = bases.count - 3
                partes.append(bases.prefix(3).joined(separator: ", ") + (resto > 0 ? " +\(resto)" : ""))
            }
            if !item.formatos.isEmpty { partes.append(item.formatos.joined(separator: ", ")) }
            if let licencia = PresentacionCatalogo.licenciaOpcional(item) { partes.append(licencia) }
            if let metricas = PresentacionCatalogo.metricas(item) { partes.append(metricas) }
        }
        return partes.joined(separator: " · ")
    }

    private static func etiqueta(_ item: ItemCatalogo) -> String {
        var partes = [item.nombre ?? item.id, PresentacionEncaje.etiqueta(item.encaje)]
        if let tipo = item.tipo, !tipo.isEmpty { partes.append(tipo) }
        if !item.formatos.isEmpty { partes.append(item.formatos.joined(separator: ", ")) }
        if let descargas = item.descargas {
            partes.append(conteo(descargas, formateada: FormatoNumeros.compactoCivitai(descargas),
                                 claveSingular: "zona02b.listacatalogoswift.012",
                                 clavePlural: "zona02b.listacatalogoswift.013"))
        }
        return partes.joined(separator: ", ")
    }
}

extension ItemCatalogo: Identifiable {}
