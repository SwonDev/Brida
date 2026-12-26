//
//  NotasVersionVista.swift — texto de releases y versiones, saneado
//

import GestorModelosCore
import SwiftUI

enum TextoBackendSaneado {
    static func linea(_ texto: String?, maximoCaracteres: Int = 320) -> String? {
        guard let texto, maximoCaracteres > 0 else { return nil }
        let entrada = String(texto.prefix(maximoCaracteres * 8))
        let plano = FormatoNumeros.fechasLegibles(
            en: MarkdownSaneado.lineas(entrada).prefix(4).map(\.texto).joined(separator: " "))
        let resultado = String(plano.prefix(maximoCaracteres))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return resultado.isEmpty ? nil : resultado
    }
}

struct TextoMarkdownSaneadoVista: View {
    let texto: String
    var maximoLineas = 60

    var body: some View {
        let lineas = MarkdownSaneado.lineas(texto)
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(lineas.prefix(maximoLineas))) { linea in
                Text(verbatim: linea.texto)
                    .font(linea.nivel == 0 ? Estilo.ayuda.fuente : Estilo.procedencia)
                    .foregroundStyle(Estilo.textoCuerpo)
                    .fixedSize(horizontal: false, vertical: true)
                    .seleccionBrida()
            }
            if lineas.count > maximoLineas {
                Text(TextosZona02b.texto("zona02b.notasversionvistaswift.001"))
                    .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
            }
        }
    }
}

struct NotasActualizacionVista: View {
    let disponible: DisponibleActualizacion
    let origen: String?
    var compacta = false

    private var entradas: [EntradaNotaActualizacion] { disponible.entradasDeVersion }

    private var titulo: String {
        switch String((disponible.notas?.fuente ?? origen ?? "").prefix(40)).lowercased() {
        case "hf", "huggingface": return TextosZona02b.texto("zona02b.notasversionvistaswift.002")
        case "civitai": return TextosZona02b.texto("zona02b.notasversionvistaswift.003")
        default: return TextosZona02b.texto("zona02b.notasversionvistaswift.004")
        }
    }

    var body: some View {
        if !entradas.isEmpty {
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                EtiquetaBrida(titulo)
                let visibles = Array(entradas.prefix(compacta ? 1 : 8))
                ForEach(Array(visibles.enumerated()), id: \.offset) { _, entrada in
                    VStack(alignment: .leading, spacing: 3) {
                        let encabezado = [
                            TextoBackendSaneado.linea(entrada.titulo),
                            TextoBackendSaneado.linea(entrada.fecha.map { FormatoNumeros.fecha(texto: $0) }, maximoCaracteres: 100),
                        ]
                            .compactMap { $0 }
                            .joined(separator: " · ")
                        if !encabezado.isEmpty {
                            Text(verbatim: encabezado)
                                .font(compacta ? Estilo.procedencia : Estilo.ayuda.fuente)
                                .foregroundStyle(Estilo.textoEnfasis)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if let cuerpo = textoVisible(entrada.cuerpo) {
                            TextoMarkdownSaneadoVista(texto: cuerpo, maximoLineas: compacta ? 2 : 60)
                        }
                    }
                    if !compacta && entradas.count > 1 { ReglaBrida() }
                }
                if entradas.count > visibles.count {
                    Text(TextosZona02b.texto("zona02b.notasversionvistaswift.005", [String(describing: (FormatoNumeros.entero(entradas.count - visibles.count)))]))
                        .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                }
                if !compacta, disponible.notas?.completas == false {
                    Text(TextosZona02b.texto("zona02b.notasversionvistaswift.006"))
                        .font(Estilo.procedencia).foregroundStyle(Estilo.textoSecundario)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func textoVisible(_ texto: String?) -> String? {
        guard let texto else { return nil }
        let limpio = texto.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !limpio.isEmpty else { return nil }
        return String(limpio.prefix(2 * 1024 * 1024))
    }
}

struct NotasReleaseMotorVista: View {
    let texto: String

    var body: some View {
        let lineas = MarkdownSaneado.lineas(texto)
        if !lineas.isEmpty {
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                EtiquetaBrida(TextosZona02b.texto("zona02b.notasversionvistaswift.007"))
                TextoMarkdownSaneadoVista(texto: texto)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct DescripcionVersionCivitaiVista: View {
    let item: ItemCatalogo
    let version: VersionCivitai?

    private var texto: String? {
        if let descripcion = version?.descripcion { return descripcion }
        guard version?.idVersion == item.revision else { return nil }
        return item.descripcion
    }

    private var enlaces: [EnlaceDescripcionCivitai] {
        if let version, !version.descripcionEnlaces.isEmpty { return version.descripcionEnlaces }
        guard version?.idVersion == item.revision else { return [] }
        return item.descripcionEnlaces ?? []
    }

    var body: some View {
        let tieneTexto = texto.map { !MarkdownSaneado.lineas($0).isEmpty } ?? false
        let tieneEnlaces = enlaces.contains { EnlacesBrida.seguro($0.url, hosts: Self.hostsPermitidos) != nil }
        if tieneTexto || tieneEnlaces {
            VStack(alignment: .leading, spacing: Estilo.espacioControl) {
                EtiquetaBrida(TextosZona02b.texto("zona02b.notasversionvistaswift.008"))
                if let texto, !MarkdownSaneado.lineas(texto).isEmpty {
                    TextoMarkdownSaneadoVista(texto: texto)
                }
                ForEach(enlaces) { enlace in
                    if let destino = EnlacesBrida.seguro(enlace.url, hosts: Self.hostsPermitidos) {
                        Link(destination: destino) {
                            HStack(alignment: .firstTextBaseline, spacing: Estilo.espacioControl) {
                                IconoPixel(.abrirFuera)
                                Text(verbatim: TextoBackendSaneado.linea(enlace.texto, maximoCaracteres: 120)
                                    ?? destino.host ?? TextosZona02b.texto("zona02b.notasversionvistaswift.009"))
                                    .font(Estilo.procedencia)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .accessibilityLabel(TextosZona02b.texto("zona02b.notasversionvistaswift.010", [String(describing: (enlace.texto ?? destino.host ?? "Civitai"))]))
                    }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private static let hostsPermitidos: Set<String> = [
        "civitai.com", "huggingface.co", "patreon.com", "snipfeed.co", "ko-fi.com",
        "discord.gg", "mage.space", "sinkin.ai", "randomseed.co", "rendernet.ai", "tensor.art",
    ]
}
