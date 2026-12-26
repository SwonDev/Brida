//
//  TextosGaleria.swift — rótulos legibles de la Galería
//
//  Funciones puras: la tarjeta y los filtros comparten el mismo texto, y las
//  regresiones se comprueban sin llegar a pintar la interfaz.
//

import Foundation
import GestorModelosCore

enum TextosGaleria {
    /// Nombre legible de una generación. Cuando el backend no informa del
    /// modelo, el tipo interno («imagen», «3d») no es un título para la persona.
    static func titulo(modeloId: String?, tipo: String, nombreCatalogo: String? = nil) -> String {
        nombreLegible(modeloId: modeloId, nombreCatalogo: nombreCatalogo) ?? TextosZona02b.texto("zona02b.galeriatextosgaleriaaaa2swift.001")
    }

    /// La tarjeta usa solo el nombre humano. El motor y la precisión quedan
    /// para la ficha, donde ayudan a distinguir variantes sin recargar la rejilla.
    static func tituloTarjeta(modeloId: String?, tipo: String, nombreCatalogo: String? = nil) -> String {
        let nombre = nombreLegible(modeloId: modeloId, nombreCatalogo: nombreCatalogo,
                                   incluirPrecision: false) ?? TextosZona02b.texto("zona02b.galeriatextosgaleriaaaa2swift.001")
        return nombre.replacingOccurrences(
            of: #"(?i)\s+(?:MFLUX|MLX|GGUF)$"#,
            with: "",
            options: .regularExpression
        ).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Extensiones de archivo de modelo que no forman parte del nombre que la persona reconoce.
    private static let extensionesDeModelo: Set<String> = [
        "safetensors", "gguf", "ckpt", "pt", "pth", "bin", "onnx", "sft", "ggml", "npz", "mlpackage", "mlmodelc",
    ]

    /// Nombre que se muestra en la tarjeta y en el filtro: el del catálogo si existe; si no, el del archivo.
    /// Pasa por el mismo humanizador que Inicio y Perfiles (`NombreModelo.visible`) y añade la precisión
    /// («· INT4», «· 4 bits») que separa dos variantes del mismo modelo. Nunca inventa: sin dato, nil.
    static func nombreLegible(modeloId: String?, nombreCatalogo: String? = nil,
                              incluirPrecision: Bool = true) -> String? {
        let catalogo = nombreCatalogo?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let archivo = nombreDeArchivo(modeloId)
        guard let fuente = catalogo.isEmpty ? archivo : catalogo, !fuente.isEmpty else { return nil }
        let nombre = NombreModelo.visible(fuente).nombre
        let insignias = NombreModelo.insigniasDePrecision(
            (archivo.map { NombreModelo.visible($0).insignias } ?? []) + NombreModelo.visible(catalogo).insignias)
        guard incluirPrecision, !insignias.isEmpty else { return nombre }
        return "\(nombre) · \(insignias.joined(separator: " · "))"
    }

    /// Nombre del archivo o identificador sin ruta, sin el hash («@…») y sin la extensión de modelo.
    static func nombreDeArchivo(_ modeloId: String?) -> String? {
        guard let ultimo = modeloId?.split(separator: "/").last else { return nil }
        var nombre = ultimo.split(separator: "@", maxSplits: 1, omittingEmptySubsequences: false)
            .first.map(String.init) ?? ""
        if let punto = nombre.lastIndex(of: "."),
           extensionesDeModelo.contains(nombre[nombre.index(after: punto)...].lowercased()) {
            nombre = String(nombre[..<punto])
        }
        let limpio = nombre.trimmingCharacters(in: .whitespacesAndNewlines)
        return limpio.isEmpty ? nil : limpio
    }

    /// El tipo va como subtítulo, nunca como sustituto del modelo.
    static func subtituloTipo(_ tipo: String) -> String {
        switch tipo {
        case "imagen": return TextosZona02b.texto("zona02b.galeriatextosgaleriaaaa2swift.002")
        case "video": return TextosZona02b.texto("zona02b.galeriatextosgaleriaaaa2swift.003")
        case "audio_voz", "voz": return TextosZona02b.texto("zona02b.galeriatextosgaleriaaaa2swift.004")
        case "musica": return TextosZona02b.texto("zona02b.galeriatextosgaleriaaaa2swift.005")
        case "3d": return "3D"
        default: return tipo.isEmpty ? TextosZona02b.texto("zona02b.galeriatextosgaleriaaaa2swift.006") : tipo
        }
    }

    /// Los controles de selección y favorito de cada tarjeta nombran su
    /// elemento: veinte «Añadir a la selección» iguales no sirven a VoiceOver.
    static func etiquetaSeleccion(titulo: String, detalle: String = "", referencia: String = "",
                                  seleccionada: Bool) -> String {
        TextosZona02b.texto("zona02b.galeriatextosgaleriaaaa2swift.007", [String(describing: (seleccionada ? TextosZona02b.texto("zona02b.galeriatextosgaleriaaaa2swift.012") : TextosZona02b.texto("zona02b.galeriatextosgaleriaaaa2swift.013"))), String(describing: (titulo)), String(describing: (detalleVacio(detalle, referencia)))])
    }

    static func etiquetaFavorito(titulo: String, detalle: String = "", referencia: String = "",
                                 favorita: Bool) -> String {
        TextosZona02b.texto("zona02b.galeriatextosgaleriaaaa2swift.008", [String(describing: (favorita ? TextosZona02b.texto("zona02b.galeriatextosgaleriaaaa2swift.014") : TextosZona02b.texto("zona02b.galeriatextosgaleriaaaa2swift.015"))), String(describing: (titulo)), String(describing: (detalleVacio(detalle, referencia)))])
    }

    /// Dos generaciones del mismo modelo y minuto pueden parecer idénticas;
    /// el sufijo corto del job las distingue sin inventar un nombre.
    private static func detalleVacio(_ detalle: String, _ referencia: String) -> String {
        var partes: [String] = []
        if !detalle.isEmpty { partes.append(detalle) }
        if !referencia.isEmpty { partes.append(TextosZona02b.texto("zona02b.galeriatextosgaleriaaaa2swift.009", [String(describing: (referencia))])) }
        return partes.isEmpty ? "" : ", \(partes.joined(separator: " · "))"
    }

    /// Separadores tras los que un nombre puede partir de línea.
    private static let separadoresDeCorte: Set<Character> = ["-", "_", ".", "/"]

    /// El nombre con un punto de corte (U+200B) tras cada separador. Los caracteres visibles no cambian:
    /// la línea parte entre palabras y no a mitad de una.
    static func conPuntosDeCorte(_ nombre: String) -> String {
        var resultado = ""
        for caracter in nombre {
            resultado.append(caracter)
            if separadoresDeCorte.contains(caracter) { resultado.append("\u{200B}") }
        }
        return resultado
    }

    /// Acorta un texto por el centro, conservando el principio y el final, hasta `maximo` caracteres.
    static func truncadoCentral(_ texto: String, maximo: Int) -> String {
        guard texto.count > maximo, maximo > 1 else { return texto }
        let cabeza = (maximo - 1) / 2
        let cola = maximo - 1 - cabeza
        return String(texto.prefix(cabeza)) + "…" + String(texto.suffix(cola))
    }

    static var desdeSinLimite = TextosZona02b.texto("zona02b.galeriatextosgaleriaaaa2swift.010")
    static var hastaSinLimite = TextosZona02b.texto("zona02b.galeriatextosgaleriaaaa2swift.011")
}
