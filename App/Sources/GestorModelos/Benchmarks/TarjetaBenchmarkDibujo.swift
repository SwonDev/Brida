import AppKit
import CoreText
import Foundation
import ImageIO

/// Error interno de la tarjeta: se muestra como mensaje de estado, nunca como fallo silencioso.
enum ErrorTarjetaBenchmark: Error { case renderizado }

/// Primitiva de dibujo de la tarjeta. Es la única descripción visual: el PNG la pinta
/// y el SVG la serializa, así que ambos formatos comparten geometría, texto y color.
enum PrimitivaTarjeta {
    /// Rectángulo en coordenadas de la tarjeta (origen arriba a la izquierda) y color 0xRRGGBB.
    case rectangulo(CGRect, Int)
    /// Línea ya compuesta con CoreText; el origen es la línea base, en coordenadas de la tarjeta.
    case texto(CTLine, CGPoint, Int)
    /// Imagen ya recortada a la proporción del marco, en coordenadas de la tarjeta.
    case imagen(CGRect, CGImage)
}

/// Disposición única de la tarjeta de benchmark (1200 × 675 unidades, 2× en el PNG).
@MainActor
enum DisposicionTarjetaBenchmark {
    static let ancho: CGFloat = 1200
    static let alto: CGFloat = 675
    static let escalaPNG: CGFloat = 2

    private static let margen: CGFloat = 56
    private static let anchoPanelImagen: CGFloat = 400
    private static let blanco = 0xFFFFFF
    private static let acento = 0x0B6E77
    private static let tinta = 0x161616
    private static let valorTexto = 0x202020
    private static let gris = 0x6B6B6B

    /// Tarjeta completa a partir de los campos visibles. Los valores pasan por `valorSeguro`.
    static func primitivas(datos: DatosTarjetaCompartible, campos: [CampoTarjetaBenchmark],
                           incluirImagen: Bool, prompt: String?) -> [PrimitivaTarjeta] {
        var salida: [PrimitivaTarjeta] = [
            .rectangulo(CGRect(x: 0, y: 0, width: ancho, height: alto), blanco),
            .rectangulo(CGRect(x: 0, y: alto - 8, width: ancho, height: 8), acento),
        ]
        let imagen = incluirImagen ? datos.imagen.flatMap { recorte($0, a: CGSize(width: anchoPanelImagen, height: alto)) } : nil
        let anchoContenido = (imagen == nil ? ancho : ancho - anchoPanelImagen) - margen * 2
        if let imagen {
            salida.append(.imagen(CGRect(x: ancho - anchoPanelImagen, y: 0, width: anchoPanelImagen, height: alto), imagen))
        }

        if let marca = marcaRasterizada() {
            let alto: CGFloat = 43
            salida.append(.imagen(CGRect(x: margen, y: 40, width: alto * CGFloat(marca.width) / CGFloat(marca.height),
                                         height: alto), marca))
        } else {
            salida.append(.texto(linea("Brida", fuente(.mono, 36), maximo: 180), CGPoint(x: margen, y: 78), acento))
        }
        salida.append(.texto(linea(TextosZona02a.t("zona02a.benchmarkstarjetabenchmarkdibujo.008"), fuente(.mono, 13), maximo: 400),
                             CGPoint(x: margen + 200, y: 66), gris))

        salida.append(.texto(linea(datos.titulo, fuente(.lectura, 52), maximo: anchoContenido),
                             CGPoint(x: margen, y: 172), tinta))

        let hayPrompt = !(prompt ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        // Las LoRAs no compiten por celda: van en un bloque de ancho completo, una por línea.
        let lorasVisibles = campos.first { $0.id == "loras" }
        let lineasLora = lorasVisibles.map { campo -> [String] in
            campo.lista.isEmpty
                ? [DatosTarjetaCompartible.valorSeguro(campo.valor) ?? TextosZona02a.t("zona02a.benchmarkstarjetabenchmarkdibujo.001")]
                : lineasLoras(campo.lista)
        } ?? []
        let celdas = campos.filter { $0.id != "loras" }
        let columnas = imagen == nil ? 3 : 2
        let separacion: CGFloat = 32
        let anchoColumna = (anchoContenido - separacion * CGFloat(columnas - 1)) / CGFloat(columnas)
        let filas = max(1, Int((Double(celdas.count) / Double(columnas)).rounded(.up)))
        // Presupuesto vertical: de la fila 214 al pie (616). Lo que ocupan LoRAs y prompt se resta antes de repartir filas.
        let presupuesto: CGFloat = 616 - 214
        let altoLoras: CGFloat = lineasLora.isEmpty ? 0 : 12 + 36 + 24 * CGFloat(lineasLora.count)
        let altoPrompt: CGFloat = hayPrompt ? 16 + 70 : 0
        let altoFila = min(120, max(48, (presupuesto - altoLoras - altoPrompt) / CGFloat(filas)))
        let tamanoValor: CGFloat = altoFila >= 70 ? 26 : 20
        let inicioCampos: CGFloat = 214

        for (indice, campo) in celdas.enumerated() {
            let x = margen + CGFloat(indice % columnas) * (anchoColumna + separacion)
            let y = inicioCampos + CGFloat(indice / columnas) * altoFila
            salida.append(.texto(linea(campo.titulo.uppercased(), fuente(.mono, 13), maximo: anchoColumna),
                                 CGPoint(x: x, y: y + 16), gris))
            let valor = DatosTarjetaCompartible.valorSeguro(campo.valor) ?? TextosZona02a.t("zona02a.benchmarkstarjetabenchmarkdibujo.006")
            salida.append(.texto(linea(valor, fuente(.lectura, tamanoValor), maximo: anchoColumna),
                                 CGPoint(x: x, y: y + 16 + tamanoValor + 6), valorTexto))
        }

        var cursor = inicioCampos + CGFloat(filas) * altoFila
        if !lineasLora.isEmpty {
            cursor += 12
            salida.append(.texto(linea(TextosZona02a.t("zona02a.benchmarkstarjetabenchmarkdibujo.009"), fuente(.mono, 13), maximo: anchoContenido),
                                 CGPoint(x: margen, y: cursor + 16), gris))
            for (indice, texto) in lineasLora.enumerated() {
                salida.append(.texto(linea(texto, fuente(.lectura, 18), maximo: anchoContenido),
                                     CGPoint(x: margen, y: cursor + 40 + 24 * CGFloat(indice)), valorTexto))
            }
            cursor += 36 + 24 * CGFloat(lineasLora.count)
        }

        if let prompt, hayPrompt {
            cursor += 16
            let (primera, resto) = partirPrompt(prompt, fuente: fuente(.lectura, 16), maximo: anchoContenido)
            salida.append(.texto(linea(TextosZona02a.t("zona02a.benchmarkstarjetabenchmarkdibujo.010"), fuente(.mono, 13), maximo: anchoContenido),
                                 CGPoint(x: margen, y: cursor + 16), gris))
            salida.append(.texto(linea(primera, fuente(.lectura, 16), maximo: anchoContenido),
                                 CGPoint(x: margen, y: cursor + 42), valorTexto))
            if !resto.isEmpty {
                salida.append(.texto(linea(resto, fuente(.lectura, 16), maximo: anchoContenido),
                                     CGPoint(x: margen, y: cursor + 66), valorTexto))
            }
        }

        salida.append(.texto(linea(TextosZona02a.t("zona02a.benchmarkstarjetabenchmarkdibujo.003"), fuente(.mono, 14), maximo: anchoContenido),
                             CGPoint(x: margen, y: 640), gris))
        return salida
    }

    /// Líneas visibles de las LoRAs: todas si son hasta tres; si no, las dos primeras y «+N» con las restantes.
    /// La lista completa sigue en los metadatos.
    static func lineasLoras(_ lista: [String]) -> [String] {
        guard lista.count > 3 else { return lista }
        return Array(lista.prefix(2)) + [TextosZona02a.t("zona02a.benchmarkstarjetabenchmarkdibujo.004", String(describing: (lista.count - 2)))]
    }

    /// Ancho que ocupa una línea de texto, para comprobar que cabe en su columna.
    static func anchoTexto(_ linea: CTLine) -> CGFloat {
        CGFloat(CTLineGetTypographicBounds(linea, nil, nil, nil))
    }

    // MARK: - Texto

    private static func fuente(_ familia: Estilo.Familia, _ puntos: CGFloat) -> NSFont {
        if let fuente = NSFont(name: familia.rawValue, size: puntos) { return fuente }
        return familia == .mono
            ? NSFont.monospacedSystemFont(ofSize: puntos, weight: .regular)
            : NSFont.systemFont(ofSize: puntos)
    }

    /// Línea de CoreText truncada con elipsis al final cuando no cabe en el ancho.
    private static func linea(_ texto: String, _ fuente: NSFont, maximo: CGFloat) -> CTLine {
        let atributos: [NSAttributedString.Key: Any] = [.font: fuente]
        let completa = CTLineCreateWithAttributedString(NSAttributedString(string: texto, attributes: atributos))
        guard anchoTexto(completa) > maximo else { return completa }
        let elipsis = CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: atributos))
        return CTLineCreateTruncatedLine(completa, Double(maximo), .end, elipsis) ?? completa
    }

    /// Primera línea con las palabras que caben y el resto para una segunda línea (máximo dos).
    private static func partirPrompt(_ texto: String, fuente: NSFont, maximo: CGFloat) -> (String, String) {
        var palabras = texto.split(whereSeparator: \.isWhitespace).map(String.init)[...]
        var primera = ""
        while let siguiente = palabras.first {
            let candidata = primera.isEmpty ? siguiente : TextosZona02a.t("zona02a.benchmarkstarjetabenchmarkdibujo.005", String(describing: (primera)), String(describing: (siguiente)))
            let medida = CTLineCreateWithAttributedString(NSAttributedString(string: candidata, attributes: [.font: fuente]))
            guard anchoTexto(medida) <= maximo else { break }
            primera = candidata
            palabras = palabras.dropFirst()
        }
        if primera.isEmpty, let palabra = palabras.first {
            primera = palabra
            palabras = palabras.dropFirst()
        }
        return (primera, palabras.joined(separator: " "))
    }

    // MARK: - Imágenes

    private static func recorte(_ imagen: CGImage, a tamano: CGSize) -> CGImage? {
        let escala = max(tamano.width / CGFloat(imagen.width), tamano.height / CGFloat(imagen.height))
        let ancho = tamano.width / escala, alto = tamano.height / escala
        let origen = CGPoint(x: (CGFloat(imagen.width) - ancho) / 2, y: (CGFloat(imagen.height) - alto) / 2)
        return imagen.cropping(to: CGRect(origin: origen, size: CGSize(width: ancho, height: alto)))
    }

    /// Marca oficial de `marca/` rasterizada a 4× para que el PNG y el SVG usen los mismos píxeles.
    private static func marcaRasterizada() -> CGImage? {
        guard let marca = MarcaBrida.wordmark(oscuro: false), marca.size.height > 0 else { return nil }
        let alto = 173, ancho = Int((CGFloat(alto) * marca.size.width / marca.size.height).rounded())
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: ancho, pixelsHigh: alto,
                                            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                            isPlanar: false, colorSpaceName: .deviceRGB,
                                            bytesPerRow: 0, bitsPerPixel: 0),
              let contexto = NSGraphicsContext(bitmapImageRep: bitmap) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = contexto
        marca.draw(in: NSRect(x: 0, y: 0, width: ancho, height: alto))
        NSGraphicsContext.restoreGraphicsState()
        return bitmap.cgImage
    }
}

/// Exportadores: los dos formatos salen de la misma disposición y de los mismos metadatos.
@MainActor
enum ExportadorTarjetaBenchmark {
    static func png(datos: DatosTarjetaCompartible, campos: [CampoTarjetaBenchmark],
                    incluirImagen: Bool, prompt: String?) throws -> Data {
        let primitivas = DisposicionTarjetaBenchmark.primitivas(datos: datos, campos: campos,
                                                                incluirImagen: incluirImagen, prompt: prompt)
        let ancho = Int(DisposicionTarjetaBenchmark.ancho * DisposicionTarjetaBenchmark.escalaPNG)
        let alto = Int(DisposicionTarjetaBenchmark.alto * DisposicionTarjetaBenchmark.escalaPNG)
        guard let contexto = CGContext(data: nil, width: ancho, height: alto, bitsPerComponent: 8, bytesPerRow: 0,
                                       space: CGColorSpaceCreateDeviceRGB(),
                                       bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw ErrorTarjetaBenchmark.renderizado
        }
        contexto.scaleBy(x: DisposicionTarjetaBenchmark.escalaPNG, y: DisposicionTarjetaBenchmark.escalaPNG)
        let altoLogico = DisposicionTarjetaBenchmark.alto
        for primitiva in primitivas {
            switch primitiva {
            case .rectangulo(let rect, let color):
                contexto.setFillColor(ColorTarjeta.cg(color))
                contexto.fill(CGRect(x: rect.minX, y: altoLogico - rect.maxY, width: rect.width, height: rect.height))
            case .texto(let linea, let origen, let color):
                contexto.setFillColor(ColorTarjeta.cg(color))
                contexto.textPosition = CGPoint(x: origen.x, y: altoLogico - origen.y)
                CTLineDraw(linea, contexto)
            case .imagen(let rect, let imagen):
                contexto.draw(imagen, in: CGRect(x: rect.minX, y: altoLogico - rect.maxY, width: rect.width, height: rect.height))
            }
        }
        guard let imagen = contexto.makeImage(),
              let datos = pngData(imagen, descripcion: metadatos(campos: campos)) else {
            throw ErrorTarjetaBenchmark.renderizado
        }
        return datos
    }

    static func svg(datos: DatosTarjetaCompartible, campos: [CampoTarjetaBenchmark],
                    incluirImagen: Bool, prompt: String?) -> String {
        let primitivas = DisposicionTarjetaBenchmark.primitivas(datos: datos, campos: campos,
                                                                incluirImagen: incluirImagen, prompt: prompt)
        var cuerpo = ""
        for primitiva in primitivas {
            switch primitiva {
            case .rectangulo(let rect, let color):
                cuerpo += "<rect x=\"\(numero(rect.minX))\" y=\"\(numero(rect.minY))\" width=\"\(numero(rect.width))\" height=\"\(numero(rect.height))\" fill=\"\(ColorTarjeta.hex(color))\"/>\n"
            case .texto(let linea, let origen, let color):
                cuerpo += "<path fill=\"\(ColorTarjeta.hex(color))\" d=\"\(trazos(linea, origen: origen))\"/>\n"
            case .imagen(let rect, let imagen):
                let base64 = pngData(imagen, descripcion: nil)?.base64EncodedString() ?? ""
                cuerpo += "<image x=\"\(numero(rect.minX))\" y=\"\(numero(rect.minY))\" width=\"\(numero(rect.width))\" height=\"\(numero(rect.height))\" preserveAspectRatio=\"none\" href=\"data:image/png;base64,\(base64)\"/>\n"
            }
        }
        return """
        <svg xmlns="http://www.w3.org/2000/svg" width="1200" height="675" viewBox="0 0 1200 675" role="img" aria-labelledby="titulo descripcion">
        <title id="titulo">Benchmark \(escapar(datos.titulo))</title>
        <desc id="descripcion">\(escapar(metadatos(campos: campos)))</desc>
        \(cuerpo)</svg>

        """
    }

    /// Lista completa de campos visibles, sin truncar y sin prompt: va a los metadatos.
    static func metadatos(campos: [CampoTarjetaBenchmark]) -> String {
        campos.map { TextosZona02a.t("zona02a.benchmarkstarjetabenchmarkdibujo.002", String(describing: ($0.titulo)), String(describing: (DatosTarjetaCompartible.valorSeguro($0.valor) ?? TextosZona02a.t("zona02a.benchmarkstarjetabenchmarkdibujo.007")))) }
            .joined(separator: "\n")
    }

    // MARK: - Serialización

    /// Contornos de glifo de la línea ya compuesta: el SVG no depende de fuentes instaladas.
    private static func trazos(_ linea: CTLine, origen: CGPoint) -> String {
        var d = ""
        for run in (CTLineGetGlyphRuns(linea) as? [CTRun]) ?? [] {
            let atributos = CTRunGetAttributes(run) as NSDictionary
            guard let fuente = atributos[kCTFontAttributeName as String] as? NSFont else { continue }
            let cuenta = CTRunGetGlyphCount(run)
            var glifos = [CGGlyph](repeating: 0, count: cuenta)
            var posiciones = [CGPoint](repeating: .zero, count: cuenta)
            CTRunGetGlyphs(run, CFRangeMake(0, 0), &glifos)
            CTRunGetPositions(run, CFRangeMake(0, 0), &posiciones)
            for indice in 0..<cuenta {
                var matriz = CGAffineTransform(a: 1, b: 0, c: 0, d: -1,
                                               tx: origen.x + posiciones[indice].x,
                                               ty: origen.y - posiciones[indice].y)
                guard let camino = CTFontCreatePathForGlyph(fuente as CTFont, glifos[indice], &matriz) else { continue }
                d += datosCamino(camino)
            }
        }
        return d
    }

    private static func datosCamino(_ camino: CGPath) -> String {
        var d = ""
        camino.applyWithBlock { elemento in
            let puntos = elemento.pointee.points
            switch elemento.pointee.type {
            case .moveToPoint: d += "M\(numero(puntos[0].x)) \(numero(puntos[0].y))"
            case .addLineToPoint: d += "L\(numero(puntos[0].x)) \(numero(puntos[0].y))"
            case .addQuadCurveToPoint:
                d += "Q\(numero(puntos[0].x)) \(numero(puntos[0].y)) \(numero(puntos[1].x)) \(numero(puntos[1].y))"
            case .addCurveToPoint:
                d += "C\(numero(puntos[0].x)) \(numero(puntos[0].y)) \(numero(puntos[1].x)) \(numero(puntos[1].y)) \(numero(puntos[2].x)) \(numero(puntos[2].y))"
            case .closeSubpath: d += "Z"
            @unknown default: break
            }
        }
        return d
    }

    private static func pngData(_ imagen: CGImage, descripcion: String?) -> Data? {
        let datos = NSMutableData()
        guard let destino = CGImageDestinationCreateWithData(datos, "public.png" as CFString, 1, nil) else { return nil }
        let propiedades: CFDictionary? = descripcion.map {
            [kCGImagePropertyPNGDictionary: [kCGImagePropertyPNGDescription: $0]] as CFDictionary
        }
        CGImageDestinationAddImage(destino, imagen, propiedades)
        guard CGImageDestinationFinalize(destino) else { return nil }
        return datos as Data
    }

    private static func numero(_ valor: CGFloat) -> String {
        String(format: "%.2f", Double(valor))
    }

    private static func escapar(_ valor: String) -> String {
        valor.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }
}

/// Colores de la tarjeta como 0xRRGGBB; fijos porque la tarjeta es un artefacto exportable, no UI.
private enum ColorTarjeta {
    static func cg(_ hex: Int) -> CGColor {
        CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }

    static func hex(_ valor: Int) -> String {
        String(format: "#%06X", valor)
    }
}
