//
//  PresentacionCatalogo.swift — texto honesto de los datos del catálogo
//
//  Los valores ausentes se dicen («Sin dato»), nunca se rellenan. El color de
//  estado siempre va acompañado de texto y, cuando aporta, de un SF Symbol.
//

import Foundation
import GestorModelosCore
import SwiftUI

enum PresentacionCatalogo {
    /// Tamaño con la unidad que corresponde. `FormatoNumeros.bytes` ya elige
    /// B, KiB, MiB o GiB, así que un plan de 11,2 MiB nunca se anuncia como
    /// «0 GiB» (el redondeo a GiB de todo lo que no llegaba a 1 MiB dejaba
    /// «0 GiB» en el plan y en la cola de Descargas).
    static func tamano(_ bytes: Int?) -> String {
        guard let bytes, bytes > 0 else { return TextosZona02b.texto("zona02b.presentacioncatalogoswift.001") }
        return FormatoNumeros.bytes(bytes)
    }

    static func cabe(_ valor: Bool?) -> String {
        guard let valor else { return TextosZona02b.texto("zona02b.presentacioncatalogoswift.002") }
        return valor ? TextosZona02b.texto("zona02b.presentacioncatalogoswift.003") : TextosZona02b.texto("zona02b.presentacioncatalogoswift.004")
    }

    static func simboloCabe(_ valor: Bool?) -> IconoBrida {
        guard let valor else { return .cabeDesconocido }
        return valor ? .cabe : .noCabe
    }

    /// El listado no siempre trae `cabe_ahora`: se dice por qué en vez de
    /// repetir un icono de duda en cada fila. El plan vuelve a evaluarlo.
    static func motivoCabe(_ item: ItemCatalogo) -> String? {
        guard item.cabeAhora == nil else { return nil }
        if let motivo = item.motivoEncajeVisible, !motivo.isEmpty { return motivo }
        return TextosZona02b.texto("zona02b.presentacioncatalogoswift.005")
    }

    /// Métricas del listado `explorar`, solo cuando el backend las entregó.
    static func metricas(_ item: ItemCatalogo) -> String? {
        var partes: [String] = []
        if let descargas = item.descargas, descargas >= 0 {
            let numero = FormatoNumeros.entero(descargas)
            partes.append(TextosZona02b.texto(
                descargas == 1 ? "zona02b.presentacioncatalogoswift.016" : "zona02b.presentacioncatalogoswift.017",
                [numero]))
        }
        if let likes = item.likes, likes >= 0 {
            let numero = FormatoNumeros.entero(likes)
            partes.append(TextosZona02b.texto(
                likes == 1 ? "zona02b.presentacioncatalogoswift.018" : "zona02b.presentacioncatalogoswift.019",
                [numero]))
        }
        if let texto = item.actualizado { partes.append(fecha(texto)) }
        return partes.isEmpty ? nil : partes.joined(separator: " · ")
    }

    static func numero(_ valor: Int?) -> String {
        guard let valor else { return TextosZona02b.texto("zona02b.presentacioncatalogoswift.001") }
        return FormatoNumeros.entero(valor)
    }

    /// Licencia publicada o permisos comerciales; `nil` si la fuente no publicó nada.
    static func licenciaOpcional(_ item: ItemCatalogo) -> String? {
        if let licencia = item.licenciaHf, !licencia.isEmpty { return licencia }
        if let permisos = item.permisosCivitai {
            let comercial = permisos.allowCommercialUse
            guard !comercial.isEmpty else { return nil }
            return TextosZona02b.texto("zona02b.presentacioncatalogoswift.006", [String(describing: (comercial.joined(separator: ", ")))])
        }
        return nil
    }

    static func licencia(_ item: ItemCatalogo) -> String {
        licenciaOpcional(item) ?? TextosZona02b.texto("zona02b.presentacioncatalogoswift.001")
    }

    /// Muestra el aviso regional y la definición literal de «Model Derivatives»;
    /// no interpreta si una LoRA concreta cae bajo esa definición.
    static func avisoLicenciaH3(_ item: ItemCatalogo, proveedor: ProveedorCatalogo) -> String? {
        func esH3(_ valor: String) -> Bool {
            let normalizado = valor.trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased().replacingOccurrences(of: "_", with: "-")
            return normalizado == "minimax h3" || normalizado == "minimax-h3"
                || normalizado == "minimaxai/minimax-h3"
        }
        let repositorioH3 = proveedor == .hf && item.id.caseInsensitiveCompare("MiniMaxAI/MiniMax-H3") == .orderedSame
        let etiquetaH3 = proveedor == .hf && item.tags.contains(where: esH3)
        let baseH3 = item.baseModels.contains(where: esH3)
        let licenciaH3 = proveedor == .hf
            && item.licenciaHf?.lowercased().contains("minimax-h3-community-license") == true
        guard repositorioH3 || etiquetaH3 || baseH3 || licenciaH3 else { return nil }
        return TextosZona02b.texto("zona02b.presentacioncatalogoswift.007")
    }

    static var enlaceLicenciaH3: URL? {
        URL(string: "https://huggingface.co/MiniMaxAI/MiniMax-H3/blob/b8b09e34f8d2b9d1b7a51982ccb26ae2b8b9ef08/LICENSE")
    }

    private enum LicenciaConCondiciones {
        case qwenResearch, qwenCommunity, tencentHy, minimaxMusic3

        var claveAviso: String {
            switch self {
            case .qwenResearch: return "zona02b.presentacioncatalogoswift.020"
            case .qwenCommunity: return "zona02b.presentacioncatalogoswift.021"
            case .tencentHy: return "zona02b.presentacioncatalogoswift.022"
            case .minimaxMusic3: return "zona02b.presentacioncatalogoswift.023"
            }
        }

        var enlace: URL? {
            switch self {
            case .qwenResearch: return URL(string: "https://huggingface.co/Qwen/Qwen-Image-2.1/blob/main/LICENSE")
            case .qwenCommunity: return URL(string: "https://huggingface.co/Qwen/Qwen3.8-Flash-Next/blob/main/LICENSE")
            case .tencentHy: return URL(string: "https://huggingface.co/Jundot/Hy4-flash-oQ4h-mtp/blob/main/LICENSE")
            case .minimaxMusic3: return URL(string: "https://huggingface.co/MiniMaxAI/MiniMax-Music3/blob/main/LICENSE")
            }
        }
    }

    private static func normalizado(_ valor: String) -> String {
        valor.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased().replacingOccurrences(of: "_", with: "-")
    }

    /// La licencia se reconoce por su nombre, por el repositorio y por los modelos base: hay repos de cuantización
    /// que declaran Apache-2.0 o nada aunque heredan la licencia del original.
    private static func licenciaConCondiciones(_ item: ItemCatalogo, proveedor: ProveedorCatalogo) -> LicenciaConCondiciones? {
        guard proveedor == .hf else { return nil }
        let licencia = normalizado(item.licenciaHf ?? "")
        if licencia.contains("qwen-research") { return .qwenResearch }
        if licencia.contains("qwen-community") { return .qwenCommunity }
        if licencia.contains("tencent-hy") { return .tencentHy }
        if licencia.contains("minimax-music3") { return .minimaxMusic3 }
        for valor in [normalizado(item.id)] + item.baseModels.map(normalizado) {
            switch valor {
            case "qwen/qwen-image-2.1", "qwen-image-2.1":
                return .qwenResearch
            case "qwen/qwen3.8-flash-next", "qwen3.8-flash-next",
                 "ista-daslab/qwen3.8-flash-next-gsq-rco-gguf":
                return .qwenCommunity
            case "tencent/hy4-flash", "hy4-flash", "jundot/hy4-flash-oq4h-mtp":
                return .tencentHy
            case "minimaxai/minimax-music3", "minimax-music3",
                 "mlx-community/minimax-music3-mxfp8", "mlx-community/minimax-music3-bf16":
                return .minimaxMusic3
            default:
                continue
            }
        }
        return nil
    }

    /// Aviso de otras licencias con condiciones que hay que saber antes de descargar.
    static func avisoLicenciaModelo(_ item: ItemCatalogo, proveedor: ProveedorCatalogo) -> String? {
        guard let condiciones = licenciaConCondiciones(item, proveedor: proveedor) else { return nil }
        return TextosZona02b.texto(condiciones.claveAviso)
    }

    /// Enlace a la licencia original de la que el aviso es un resumen.
    static func enlaceLicenciaModelo(_ item: ItemCatalogo, proveedor: ProveedorCatalogo) -> URL? {
        licenciaConCondiciones(item, proveedor: proveedor)?.enlace
    }

    static func gating(_ item: ItemCatalogo) -> String? {
        switch item.gated {
        case .ausente: return nil
        case .abierto: return TextosZona02b.texto("zona02b.presentacioncatalogoswift.008")
        case .automatico: return TextosZona02b.texto("zona02b.presentacioncatalogoswift.009")
        case .manual: return TextosZona02b.texto("zona02b.presentacioncatalogoswift.010")
        }
    }

    /// Solo se construyen enlaces a los hosts fijos y con IDs validados por el
    /// backend. Nunca se abre una URL que viniera como texto libre del proveedor.
    static func enlace(_ item: ItemCatalogo, proveedor: ProveedorCatalogo) -> URL? {
        let id = item.id
        let permitido = !id.isEmpty && id.count <= 256 && !id.contains("..")
            && id.unicodeScalars.allSatisfy { $0.value > 0x20 }
        guard permitido else { return nil }
        switch proveedor {
        case .hf: return URL(string: "https://huggingface.co/\(id)")
        case .civitai: return URL(string: "https://civitai.com/models/\(id)")
        }
    }

    static func fecha(_ texto: String?) -> String {
        guard let texto, let fecha = MarcaFrescura.parsear(texto) else { return TextosZona02b.texto("zona02b.presentacioncatalogoswift.001") }
        return fecha.formatted(.dateTime.day().month().year().locale(FormatoNumeros.localeDeFechas(IdiomaApp.localeActiva)))
    }

    /// Red declarada por un plan, en lenguaje de usuario.
    static func red(_ red: RedDeclarada) -> String {
        guard red.usa else { return TextosZona02b.texto("zona02b.presentacioncatalogoswift.011") }
        let proveedores = red.proveedores.isEmpty ? TextosZona02b.texto("zona02b.presentacioncatalogoswift.012") : red.proveedores.joined(separator: ", ")
        guard let peticiones = red.peticionesEstimadas else { return proveedores }
        return TextosZona02b.texto("zona02b.presentacioncatalogoswift.013", [String(describing: (proveedores)), String(describing: (FormatoNumeros.plural(peticiones, TextosZona02b.texto("zona02b.presentacioncatalogoswift.014"), TextosZona02b.texto("zona02b.presentacioncatalogoswift.015"))))])
    }
}
