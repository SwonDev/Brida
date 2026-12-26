//
//  MarcaBrida.swift — recursos oficiales de marca/ para «Acerca de»
//
//  El wordmark y el icono se leen del paquete de marca existente, no se
//  redibujan. Si el bundle no los contiene (previews), se busca la ruta del
//  proyecto; nunca se cae a un logotipo genérico.
//

import AppKit
import SwiftUI

enum MarcaBrida {
    /// Wordmark horizontal: versión clara sobre fondo claro e inversa en oscuro.
    static func wordmark(oscuro: Bool) -> NSImage? {
        let nombre = oscuro ? "Brida-wordmark-inverso" : "Brida-wordmark"
        return imagen(nombre: nombre, extension: "svg")
    }

    /// La misma firma a una tinta, para teñirla con un color del estilo.
    static func wordmarkMono() -> NSImage? { imagen(nombre: "Brida-wordmark-mono", extension: "svg") }

    /// El símbolo solo, a una tinta.
    static func simbolo() -> NSImage? { imagen(nombre: "Brida-simbolo-mono", extension: "svg") }

    /// Icono final de Brida en su variante tintada legible para cada apariencia.
    static func icono(oscuro: Bool) -> NSImage? {
        let nombre = oscuro ? "Brida-icono-tintado-oscuro" : "Brida-icono-tintado-claro"
        return imagen(nombre: nombre, extension: "png")
    }

    private static func imagen(nombre: String, extension extensionArchivo: String) -> NSImage? {
        let bundle = Bundle.main
        if let url = bundle.url(forResource: nombre, withExtension: extensionArchivo, subdirectory: "Marca"),
           let imagen = NSImage(contentsOf: url) { return imagen }
        if let url = bundle.url(forResource: nombre, withExtension: extensionArchivo),
           let imagen = NSImage(contentsOf: url) { return imagen }
#if DEBUG
        // Sin empaquetar (swift run): los del repositorio. En la app sería la ruta del Mac que la compiló.
        let raiz = #filePath
            .split(separator: "/", omittingEmptySubsequences: false)
            .dropLast(4).joined(separator: "/")
        let ruta = raiz + "/marca/logo/\(nombre).\(extensionArchivo)"
        let alterna = raiz + "/marca/icono-final/\(nombre).\(extensionArchivo)"
        for candidato in [ruta, alterna] where FileManager.default.fileExists(atPath: candidato) {
            return NSImage(contentsOfFile: candidato)
        }
#endif
        return nil
    }
}

/// Vista pequeña y reutilizable de la identidad oficial.
struct SelloMarcaBrida: View {
    @Environment(\.colorScheme) private var esquema

    var body: some View {
        let oscuro = esquema == .dark
        HStack(spacing: Estilo.espacioGrupo) {
            if let icono = MarcaBrida.icono(oscuro: oscuro) {
                Image(nsImage: icono).resizable().scaledToFit()
                    .frame(width: 56, height: 56)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: Estilo.espacioMicro) {
                if let wordmark = MarcaBrida.wordmark(oscuro: oscuro) {
                    Image(nsImage: wordmark).resizable().scaledToFit()
                        .frame(width: 180, height: 44)
                        .accessibilityHidden(true)
                } else {
                    Text("BRIDA").font(Estilo.mono(24)).foregroundStyle(Estilo.acento)
                }
                Text(TextosZona02b.texto("zona02b.marcabridaswift.001")).font(Estilo.descripcion).foregroundStyle(Estilo.textoSecundario)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(TextosZona02b.texto("zona02b.marcabridaswift.002"))
    }
}
