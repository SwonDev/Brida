//
//  FiltrosExploradorVista.swift — filtros acotados a valores del contrato
//
//  No hay campo libre para proveedor, host ni parámetro HTTP: cada control
//  elige entre opciones cerradas. Los enums de Civitai vienen de `/enums`.
//  Siempre visibles en la zona fija, como menús planos en una fila que salta de
//  línea con 8 pt uniformes entre controles.
//

import GestorModelosCore
import SwiftUI

struct FiltrosExploradorVista: View {
    let proveedor: ProveedorCatalogo
    @Binding var filtros: FiltrosExplorador
    let enums: EnumsCatalogo?
    /// Motivo por el que faltan los enums de Civitai, si su lectura falló.
    var errorEnums: String? = nil
    let tareas: [String]
    /// Tareas de Hugging Face con su modalidad en la etiqueta, sin duplicados.
    var tareasHF: [(valor: String, titulo: String)] = []
    let cuantizaciones: [String]

    private var formatos: [String] {
        proveedor == .civitai ? SolicitudesCatalogo.formatosCivitai : ["GGUF", "MLX", "safetensors"]
    }
    private let licencias = ["apache-2.0", "mit", "bsd-3-clause", "llama3.1", "other"]
    private let comerciales = ["Image", "Rent", "RentCivit", "Sell", "SellMerge"]
    /// Librerías publicadas por `explorar`; nunca campo libre.
    private let libreriasHF = ["gguf", "safetensors", "peft", "mtplx", "ollama"]

    var body: some View {
        controles
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(TextosZona02b.texto("zona02b.filtrosexploradorvistaswift.001", [String(describing: (proveedor.titulo))]))
    }

    /// Chips de los filtros HF activos; cada uno se puede quitar.
    var chipsHF: [(String, () -> Void)] {
        var salida: [(String, () -> Void)] = []
        if let valor = filtros.tarea { salida.append((TextosZona02b.texto("zona02b.filtrosexploradorvistaswift.002", [String(describing: (valor))]), { filtros.tarea = nil })) }
        if let valor = filtros.libreria { salida.append((TextosZona02b.texto("zona02b.filtrosexploradorvistaswift.003", [String(describing: (valor))]), { filtros.libreria = nil })) }
        if let valor = filtros.licencia { salida.append((TextosZona02b.texto("zona02b.filtrosexploradorvistaswift.004", [String(describing: (valor))]), { filtros.licencia = nil })) }
        if let valor = filtros.cuantizacion { salida.append((TextosZona02b.texto("zona02b.filtrosexploradorvistaswift.006", [String(describing: (valor))]), { filtros.cuantizacion = nil })) }
        if let valor = filtros.formato { salida.append((TextosZona02b.texto("zona02b.filtrosexploradorvistaswift.005", [String(describing: (valor))]), { filtros.formato = nil })) }
        if let valor = filtros.tamano { salida.append((TextosZona02b.texto("zona02b.filtrosexploradorvistaswift.007", [valor.titulo()]), { filtros.tamano = nil })) }
        for idioma in filtros.idiomasHF {
            salida.append((TextosZona02b.texto("zona02b.filtrosexploradorvistaswift.008", [String(describing: (idioma))]), { filtros.idiomasHF.removeAll { $0 == idioma } }))
        }
        for app in filtros.apps {
            salida.append((TextosZona02b.texto("zona02b.filtrosexploradorvistaswift.009", [String(describing: (app))]), { filtros.apps.removeAll { $0 == app } }))
        }
        if filtros.cabeAhora == true { salida.append((TextosZona02b.texto("zona02b.filtrosexploradorvistaswift.010"), { filtros.cabeAhora = nil })) }
        return salida
    }

    private var controles: some View {
        VStack(alignment: .leading, spacing: Estilo.espacioControl) {
            FlujoBrida(espacio: Estilo.espacioControl) {
                if proveedor == .hf {
                    menu(TextosZona02b.texto("zona02b.filtrosexploradorvistaswift.011"), seleccion: $filtros.licencia, opciones: licencias)
                    menu(TextosZona02b.texto("zona02b.filtrosexploradorvistaswift.012"), seleccion: $filtros.cuantizacion, opciones: cuantizaciones)
                } else {
                    menu(TextosZona02b.texto("zona02b.filtrosexploradorvistaswift.013"), seleccion: $filtros.tipoCivitai, opciones: enums?.tipos ?? [])
                    menu(TextosZona02b.texto("zona02b.filtrosexploradorvistaswift.014"), seleccion: $filtros.baseModel, opciones: enums?.baseModels ?? [])
                    MenuBrida(TextosZona02b.texto("zona02b.filtrosexploradorvistaswift.015"),
                              opciones: [(nil, TextosZona02b.texto("zona02b.filtrosexploradorvistaswift.016")), (TipoCheckpoint.trained, TextosZona02b.texto("zona02b.filtrosexploradorvistaswift.017")), (.merge, TextosZona02b.texto("zona02b.filtrosexploradorvistaswift.018"))],
                              seleccion: $filtros.checkpoint)
                    MenuBrida(TextosZona02b.texto("zona02b.filtrosexploradorvistaswift.019"),
                              opciones: [(nil, TextosZona02b.texto("zona02b.filtrosexploradorvistaswift.020"))] + OrdenCivitai.allCases.map { (Optional($0), Self.titulo($0)) },
                              seleccion: $filtros.ordenCivitai)
                    MenuBrida(TextosZona02b.texto("zona02b.filtrosexploradorvistaswift.021"),
                              opciones: [(nil, TextosZona02d.t("explorador.periodo-ahora"))] + PeriodoCivitai.allCases.map { (Optional($0), Self.titulo($0)) },
                              seleccion: $filtros.periodoCivitai)
                }
                menu(TextosZona02b.texto("zona02b.filtrosexploradorvistaswift.023"), seleccion: $filtros.formato, opciones: formatos)
                MenuBrida(TextosZona02b.texto("zona02b.filtrosexploradorvistaswift.024"),
                          opciones: [(nil, TextosZona02b.texto("zona02b.filtrosexploradorvistaswift.025"))] + TamanoFiltro.allCases.map { (Optional($0), $0.titulo()) },
                          seleccion: $filtros.tamano)
                InterruptorBrida(TextosZona02b.texto("zona02b.filtrosexploradorvistaswift.026"), activo: Binding(
                    get: { filtros.cabeAhora ?? false },
                    set: { filtros.cabeAhora = $0 ? true : nil }
                ))
            }
            if proveedor == .hf { panelHF }
            if proveedor == .civitai, enums == nil, let errorEnums {
                Text(errorEnums).font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if proveedor == .civitai { permisos }
        }
    }

    /// Panel lateral plegable: queda fijo en la zona de búsqueda, fuera del
    /// desplazamiento de resultados. A 900 pt es solo el botón «Filtros».
    private var panelHF: some View {
        DesplegableBrida(TextosZona02b.texto("zona02b.filtrosexploradorvistaswift.027")) {
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                MenuBrida(TextosZona02b.texto("zona02b.filtrosexploradorvistaswift.028"),
                          opciones: [(nil, TextosZona02b.texto("zona02b.filtrosexploradorvistaswift.016"))] + tareasHF.map { (Optional($0.valor), $0.titulo) },
                          seleccion: $filtros.tarea)
                menu(TextosZona02b.texto("zona02b.filtrosexploradorvistaswift.029"), seleccion: $filtros.libreria, opciones: libreriasHF)
                MenuBrida(TextosZona02b.texto("zona02b.filtrosexploradorvistaswift.030"),
                          opciones: [(nil, TextosZona02b.texto("zona02b.filtrosexploradorvistaswift.025"))] + TamanoFiltro.allCases.map { (Optional($0), $0.titulo()) },
                          seleccion: $filtros.tamano)
                FiltroIdiomasHF(idiomas: $filtros.idiomasHF)
                appsHF
                if !chipsHF.isEmpty { chips }
            }
            .frame(maxWidth: 320, alignment: .leading)
        }
        .accessibilityLabel(TextosZona02b.texto("zona02b.filtrosexploradorvistaswift.031"))
    }

    private var appsHF: some View {
        FiltroAppsHF(apps: $filtros.apps)
    }

    private var chips: some View {
        FlujoBrida(espacio: Estilo.espacioMicro) {
            ForEach(Array(chipsHF.enumerated()), id: \.offset) { indice, chip in
                Button {
                    chip.1()
                } label: {
                    HStack(spacing: 4) {
                        Text(chip.0).font(Estilo.mono(11)).foregroundStyle(Estilo.texto)
                        IconoPixel(.borrarTexto).foregroundStyle(Estilo.iconoTerciario)
                    }
                    .padding(.horizontal, 6).frame(minHeight: 22)
                    .background { FondoInsignia(color: Estilo.bordeControl, neutra: true) }
                }
                .buttonStyle(EstiloBotonPlanoBrida())
                .accessibilityLabel(TextosZona02b.texto("zona02b.filtrosexploradorvistaswift.032", [String(describing: (chip.0))]))
                .id(indice)
            }
        }
    }

    private func menu(_ titulo: String, seleccion: Binding<String?>, opciones: [String]) -> some View {
        MenuBrida(titulo,
                  opciones: [(nil, TextosZona02b.texto("zona02b.filtrosexploradorvistaswift.016"))] + Array(Set(opciones)).sorted().map { (Optional($0), $0) },
                  seleccion: seleccion)
    }

    private var permisos: some View {
        DesplegableBrida(TextosZona02b.texto("zona02b.filtrosexploradorvistaswift.033")) {
            RejillaFilasIguales(minimo: 120, espacio: Estilo.espacioControl) {
                ForEach(comerciales, id: \.self) { permiso in
                    InterruptorBrida(permiso, activo: Binding(
                        get: { filtros.permisosComerciales.contains(permiso) },
                        set: { activo in
                            if activo {
                                if !filtros.permisosComerciales.contains(permiso) {
                                    filtros.permisosComerciales.append(permiso)
                                }
                            } else {
                                filtros.permisosComerciales.removeAll { $0 == permiso }
                            }
                        }
                    ))
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                }
            }
        }
        .accessibilityLabel(TextosZona02b.texto("zona02b.filtrosexploradorvistaswift.033"))
    }

    static func titulo(_ orden: OrdenCivitai) -> String {
        switch orden {
        case .highestRated: TextosZona02b.texto("zona02b.filtrosexploradorvistaswift.034")
        case .mostDownloaded: TextosZona02b.texto("zona02b.filtrosexploradorvistaswift.020")
        case .mostLiked: TextosZona02b.texto("zona02b.filtrosexploradorvistaswift.035")
        case .mostDiscussed: TextosZona02b.texto("zona02b.filtrosexploradorvistaswift.036")
        case .mostCollected: TextosZona02b.texto("zona02b.filtrosexploradorvistaswift.037")
        case .mostImages: TextosZona02b.texto("zona02b.filtrosexploradorvistaswift.038")
        case .newest: TextosZona02b.texto("zona02b.filtrosexploradorvistaswift.039")
        case .oldest: TextosZona02b.texto("zona02b.filtrosexploradorvistaswift.040")
        }
    }

    static func titulo(_ periodo: PeriodoCivitai) -> String {
        switch periodo {
        case .allTime: TextosZona02b.texto("zona02b.filtrosexploradorvistaswift.022")
        case .year: TextosZona02b.texto("zona02b.filtrosexploradorvistaswift.041")
        case .month: TextosZona02b.texto("zona02b.filtrosexploradorvistaswift.042")
        case .week: TextosZona02b.texto("zona02b.filtrosexploradorvistaswift.043")
        case .day: TextosZona02b.texto("zona02b.filtrosexploradorvistaswift.044")
        }
    }
}
