//
//  EditorRapidoImagen.swift — edición rápida no destructiva de imágenes
//
//  Recorte con proporción, giro de cuartos de vuelta, volteo, redimensión con
//  proporción, quitar fondo (Vision, en el equipo), exposición, contraste y
//  saturación. Cada guardado escribe una versión nueva en `ediciones/`, junto al
//  original, con su receta en un JSON hermano. El original no se toca nunca.
//  Solo PNG y JPEG; quitar fondo siempre guarda PNG para conservar el alfa.
//

import CoreImage
import Foundation
import GestorModelosCore
import ImageIO
import Vision

nonisolated enum ProporcionRecorte: String, CaseIterable, Codable, Sendable {
    case ninguna
    case cuadrado
    case cuatroTres
    case dieciseisNueve
    case tresDos

    /// Relación ancho / alto. Nil significa sin recorte.
    var relacion: CGFloat? {
        switch self {
        case .ninguna: return nil
        case .cuadrado: return 1
        case .cuatroTres: return 4.0 / 3.0
        case .dieciseisNueve: return 16.0 / 9.0
        case .tresDos: return 3.0 / 2.0
        }
    }
}

/// Tamaño final en píxeles, fijado por el usuario.
nonisolated struct DimensionSalida: Codable, Equatable, Sendable {
    var ancho: Int
    var alto: Int
}

/// Receta de edición. Los rangos se fuerzan con `normalizada`, nunca con errores.
nonisolated struct RecetaEdicionImagen: Codable, Equatable, Sendable {
    static let rangoExposicion: ClosedRange<Double> = -2...2
    static let rangoContraste: ClosedRange<Double> = -1...1
    static let rangoSaturacion: ClosedRange<Double> = 0...2
    static let rangoLado: ClosedRange<Int> = 16...8192

    var proporcion: ProporcionRecorte = .ninguna
    /// Cuartos de vuelta en sentido horario, de 0 a 3.
    var giros: Int = 0
    var volteoHorizontal = false
    var volteoVertical = false
    /// Nil conserva el tamaño tras recorte y giro.
    var dimension: DimensionSalida?
    var quitarFondo = false
    var exposicion: Double = 0
    var contraste: Double = 0
    var saturacion: Double = 1

    var esNeutra: Bool { self == RecetaEdicionImagen() }

    /// Receta desde una lista de claves separadas por comas, para capturas y pruebas:
    /// `16:9,giro,volteo-h,dimension=300x200,exposicion=0.25,saturacion=0.5,sinfondo`.
    /// Las claves desconocidas se ignoran y los valores se acotan con `normalizada`.
    static func desdeClaves(_ texto: String) -> RecetaEdicionImagen {
        var receta = RecetaEdicionImagen()
        for cruda in texto.lowercased().split(separator: ",") {
            let clave = cruda.trimmingCharacters(in: .whitespaces)
            switch clave {
            case "1:1", "cuadrado": receta.proporcion = .cuadrado
            case "4:3": receta.proporcion = .cuatroTres
            case "16:9": receta.proporcion = .dieciseisNueve
            case "3:2": receta.proporcion = .tresDos
            case "giro", "giro1": receta.giros = 1
            case "giro2": receta.giros = 2
            case "giro3": receta.giros = 3
            case "volteo-h": receta.volteoHorizontal = true
            case "volteo-v": receta.volteoVertical = true
            case "sinfondo": receta.quitarFondo = true
            default:
                let partes = clave.split(separator: "=", maxSplits: 1).map(String.init)
                guard partes.count == 2 else { continue }
                if partes[0] == "dimension" {
                    let lados = partes[1].split(separator: "x").compactMap { Int($0) }
                    guard lados.count == 2 else { continue }
                    receta.dimension = DimensionSalida(ancho: lados[0], alto: lados[1])
                    continue
                }
                guard let valor = Double(partes[1]) else { continue }
                switch partes[0] {
                case "exposicion": receta.exposicion = valor
                case "contraste": receta.contraste = valor
                case "saturacion": receta.saturacion = valor
                default: break
                }
            }
        }
        return receta.normalizada
    }

    var normalizada: RecetaEdicionImagen {
        var copia = self
        copia.giros = ((giros % 4) + 4) % 4
        copia.dimension = dimension.map {
            DimensionSalida(ancho: min(max($0.ancho, Self.rangoLado.lowerBound), Self.rangoLado.upperBound),
                            alto: min(max($0.alto, Self.rangoLado.lowerBound), Self.rangoLado.upperBound))
        }
        copia.exposicion = min(max(exposicion, Self.rangoExposicion.lowerBound), Self.rangoExposicion.upperBound)
        copia.contraste = min(max(contraste, Self.rangoContraste.lowerBound), Self.rangoContraste.upperBound)
        copia.saturacion = min(max(saturacion, Self.rangoSaturacion.lowerBound), Self.rangoSaturacion.upperBound)
        return copia
    }
}

/// Historial acotado de recetas para deshacer cambios del editor.
nonisolated struct HistorialEdicionImagen: Sendable {
    private(set) var anteriores: [RecetaEdicionImagen] = []
    static let maximoCambios = 100

    var estaVacio: Bool { anteriores.isEmpty }

    mutating func registrar(_ anterior: RecetaEdicionImagen, comoAnteriorDe nueva: RecetaEdicionImagen) {
        guard anterior != nueva else { return }
        anteriores.append(anterior)
        if anteriores.count > Self.maximoCambios { anteriores.removeFirst(anteriores.count - Self.maximoCambios) }
    }

    mutating func deshacer() -> RecetaEdicionImagen? {
        anteriores.popLast()
    }
}

/// Versión editada enlazada a la generación original y a su receta.
nonisolated struct VersionEditadaGaleria: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let jobIdOriginal: String
    let rutaOriginal: String
    let ruta: String
    let recetaRuta: String
    let receta: RecetaEdicionImagen
    let fecha: Date
}

nonisolated enum EditorRapidoImagen {
    enum Fallo: Error, Equatable {
        case formatoNoSoportado(String)
        case noSeLee(String)
        case noSeGuarda(String)
        case sinSujeto
        case noEsVersion(String)
    }

    static let extensionesSoportadas: Set<String> = ["png", "jpg", "jpeg"]
    static let carpetaVersiones = "ediciones"
    static let calidadJPEG = 0.92

    /// Aplica la receta a una imagen ya orientada. Recorte, giro, volteo, tamaño, color, en ese orden.
    static func editar(_ entrada: CIImage, _ receta: RecetaEdicionImagen) -> CIImage {
        let receta = receta.normalizada
        var imagen = entrada
        if let relacion = receta.proporcion.relacion {
            let rectangulo = recorteCentrado(extent: imagen.extent, relacion: relacion)
            imagen = desplazarAlOrigen(imagen.cropped(to: rectangulo))
        }
        for _ in 0..<receta.giros {
            imagen = desplazarAlOrigen(imagen.transformed(by: CGAffineTransform(rotationAngle: -.pi / 2)))
        }
        if receta.volteoHorizontal {
            imagen = desplazarAlOrigen(imagen.transformed(by: CGAffineTransform(scaleX: -1, y: 1)))
        }
        if receta.volteoVertical {
            imagen = desplazarAlOrigen(imagen.transformed(by: CGAffineTransform(scaleX: 1, y: -1)))
        }
        if let dimension = receta.dimension, dimension.ancho != Int(imagen.extent.width.rounded()) || dimension.alto != Int(imagen.extent.height.rounded()) {
            let extent = imagen.extent
            let escalada = CGAffineTransform(scaleX: CGFloat(dimension.ancho) / extent.width,
                                             y: CGFloat(dimension.alto) / extent.height)
            imagen = desplazarAlOrigen(imagen.transformed(by: escalada))
        }
        if receta.exposicion != 0,
           let filtro = CIFilter(name: "CIExposureAdjust") {
            filtro.setValue(imagen, forKey: kCIInputImageKey)
            filtro.setValue(receta.exposicion, forKey: kCIInputEVKey)
            imagen = filtro.outputImage ?? imagen
        }
        if receta.contraste != 0 || receta.saturacion != 1,
           let filtro = CIFilter(name: "CIColorControls") {
            filtro.setValue(imagen, forKey: kCIInputImageKey)
            filtro.setValue(1 + receta.contraste * 0.5, forKey: kCIInputContrastKey)
            filtro.setValue(receta.saturacion, forKey: kCIInputSaturationKey)
            imagen = filtro.outputImage ?? imagen
        }
        return imagen
    }

    /// Tamaño en píxeles que produce la receta sobre una imagen de `tamanoEntrada`. Sigue la misma lógica que `editar`.
    static func tamanoSalida(de tamanoEntrada: CGSize, _ receta: RecetaEdicionImagen) -> CGSize {
        let receta = receta.normalizada
        var tamano = CGRect(origin: .zero, size: tamanoEntrada)
        if let relacion = receta.proporcion.relacion {
            tamano = recorteCentrado(extent: tamano, relacion: relacion)
        }
        var tamanoRecortado = tamano.size
        if receta.giros % 2 == 1 {
            tamanoRecortado = CGSize(width: tamanoRecortado.height, height: tamanoRecortado.width)
        }
        if let dimension = receta.dimension {
            return CGSize(width: dimension.ancho, height: dimension.alto)
        }
        return tamanoRecortado
    }

    /// Dimensión con la proporción del tamaño actual: al cambiar un lado, el otro sigue la relación.
    static func dimensionConProporcion(cambiando lado: Lado, a valor: Int, tamanoActual: CGSize) -> DimensionSalida {
        let ancho = max(tamanoActual.width, 1)
        let alto = max(tamanoActual.height, 1)
        switch lado {
        case .ancho:
            let nuevoAncho = valor
            return DimensionSalida(ancho: nuevoAncho, alto: max(Int((CGFloat(nuevoAncho) * alto / ancho).rounded()), 1))
        case .alto:
            let nuevoAlto = valor
            return DimensionSalida(ancho: max(Int((CGFloat(nuevoAlto) * ancho / alto).rounded()), 1), alto: nuevoAlto)
        }
    }

    /// Dimensión que debe fijar el texto escrito por la persona. Devuelve nil si el
    /// valor no es válido o coincide con el tamaño que ya produce la receta: mostrar
    /// el tamaño natural no debe fijarlo en la receta ni desactivar «receta neutra».
    static func dimensionAlEscribir(_ texto: String, lado: Lado, receta: RecetaEdicionImagen,
                                    bloquearProporcion: Bool, tamanoBase: CGSize) -> DimensionSalida? {
        guard let valor = Int(texto), RecetaEdicionImagen.rangoLado.contains(valor) else { return nil }
        let actual = tamanoSalida(de: tamanoBase, receta)
        let ladoActual = lado == .ancho ? Int(actual.width.rounded()) : Int(actual.height.rounded())
        guard valor != ladoActual else { return nil }
        if bloquearProporcion {
            return dimensionConProporcion(cambiando: lado, a: valor, tamanoActual: actual)
        }
        return DimensionSalida(ancho: lado == .ancho ? valor : Int(actual.width.rounded()),
                               alto: lado == .alto ? valor : Int(actual.height.rounded()))
    }

    enum Lado { case ancho, alto }

    /// Mayor rectángulo con la relación pedida, centrado en `extent`, en píxeles enteros.
    static func recorteCentrado(extent: CGRect, relacion: CGFloat) -> CGRect {
        var ancho = extent.width
        var alto = extent.height
        if ancho / alto > relacion {
            ancho = (alto * relacion).rounded(.down)
        } else {
            alto = (ancho / relacion).rounded(.down)
        }
        return CGRect(x: extent.minX + ((extent.width - ancho) / 2).rounded(.down),
                      y: extent.minY + ((extent.height - alto) / 2).rounded(.down),
                      width: ancho, height: alto)
    }

    /// Quita el fondo con Vision, en el equipo. Sin sujeto detectable lanza `sinSujeto`.
    static func quitarFondo(_ entrada: CIImage) throws -> CIImage {
        let peticion = VNGenerateForegroundInstanceMaskRequest()
        let manejador = VNImageRequestHandler(ciImage: entrada, options: [:])
        try manejador.perform([peticion])
        guard let observacion = peticion.results?.first, !observacion.allInstances.isEmpty else {
            throw Fallo.sinSujeto
        }
        let mascara = try observacion.generateScaledMaskForImage(forInstances: observacion.allInstances,
                                                                 from: manejador)
        guard let filtro = CIFilter(name: "CIBlendWithMask") else { throw Fallo.sinSujeto }
        filtro.setValue(entrada, forKey: kCIInputImageKey)
        filtro.setValue(CIImage.empty(), forKey: kCIInputBackgroundImageKey)
        filtro.setValue(CIImage(cvPixelBuffer: mascara), forKey: kCIInputMaskImageKey)
        guard let salida = filtro.outputImage else { throw Fallo.sinSujeto }
        return salida
    }

    /// Previa a escala reducida para la vista. El tamaño final se calcula igual que al guardar.
    static func previa(de entrada: CIImage, _ receta: RecetaEdicionImagen, lado maximo: CGFloat) -> CIImage {
        let mayor = max(entrada.extent.width, entrada.extent.height)
        let escala = mayor > maximo ? maximo / mayor : 1
        let reducida = escala < 1 ? entrada.transformed(by: CGAffineTransform(scaleX: escala, y: escala)) : entrada
        return editar(desplazarAlOrigen(reducida), receta)
    }

    /// Escribe la versión en `<carpeta>/ediciones/` con su receta en un JSON hermano. Nunca toca el original.
    static func guardarVersion(origen: URL, receta: RecetaEdicionImagen, jobIdOriginal: String,
                               fecha: Date = Date(), contexto: CIContext = CIContext()) throws -> VersionEditadaGaleria {
        let extensionOriginal = origen.pathExtension.lowercased()
        guard extensionesSoportadas.contains(extensionOriginal) else {
            throw Fallo.formatoNoSoportado(extensionOriginal)
        }
        guard let original = CIImage(contentsOf: origen, options: [.applyOrientationProperty: true]) else {
            throw Fallo.noSeLee(origen.lastPathComponent)
        }
        let receta = receta.normalizada
        let base = try receta.quitarFondo ? quitarFondo(original) : original
        let salida = editar(base, receta)
        let extensionSalida = receta.quitarFondo ? "png" : extensionOriginal
        let carpeta = origen.deletingLastPathComponent().appendingPathComponent(carpetaVersiones, isDirectory: true)
        let gestor = FileManager.default
        do {
            try gestor.createDirectory(at: carpeta, withIntermediateDirectories: true)
        } catch {
            throw Fallo.noSeGuarda(carpeta.path)
        }
        let marca = marcaTiempo(fecha)
        let stem = origen.deletingPathExtension().lastPathComponent
        let baseNombre = "\(stem)-editada-\(marca)-\(UUID().uuidString.prefix(8))"
        let destino = carpeta.appendingPathComponent("\(baseNombre).\(extensionSalida)")
        let recetaRuta = destino.deletingPathExtension().appendingPathExtension("receta.json")
        let temporalImagen = carpeta.appendingPathComponent(".\(UUID().uuidString).\(extensionSalida)")
        let temporalReceta = carpeta.appendingPathComponent(".\(UUID().uuidString).receta.json")
        var imagenPromovida = false
        var recetaPromovida = false
        defer {
            try? gestor.removeItem(at: temporalImagen)
            try? gestor.removeItem(at: temporalReceta)
            if imagenPromovida && !recetaPromovida { try? gestor.removeItem(at: destino) }
        }
        let espacio = salida.colorSpace ?? CGColorSpaceCreateDeviceRGB()
        do {
            if extensionSalida == "png" {
                try contexto.writePNGRepresentation(of: salida, to: temporalImagen, format: .RGBA8,
                                                    colorSpace: espacio, options: [:])
            } else {
                try contexto.writeJPEGRepresentation(of: salida, to: temporalImagen, colorSpace: espacio,
                                                     options: [CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): calidadJPEG])
            }
        } catch {
            throw Fallo.noSeGuarda(temporalImagen.lastPathComponent)
        }
        let version = VersionEditadaGaleria(id: destino.lastPathComponent, jobIdOriginal: jobIdOriginal,
                                            rutaOriginal: origen.path, ruta: destino.path,
                                            recetaRuta: recetaRuta.path, receta: receta, fecha: fecha)
        do {
            try escribirReceta(version, en: temporalReceta)
            try gestor.moveItem(at: temporalImagen, to: destino)
            imagenPromovida = true
            try gestor.moveItem(at: temporalReceta, to: recetaRuta)
            recetaPromovida = true
        } catch {
            throw Fallo.noSeGuarda(destino.lastPathComponent)
        }
        return version
    }

    /// Borra una edición y su receta. Rechaza cualquier ruta que no sea una edición: el original nunca se borra.
    static func eliminarVersion(_ version: VersionEditadaGaleria) throws {
        let ruta = URL(fileURLWithPath: version.ruta)
        let original = URL(fileURLWithPath: version.rutaOriginal).standardizedFileURL.resolvingSymlinksInPath()
        let carpetaEsperada = original.deletingLastPathComponent()
            .appendingPathComponent(carpetaVersiones, isDirectory: true)
            .standardizedFileURL.resolvingSymlinksInPath()
        let carpetaVersion = ruta.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath()
        let recetaEsperada = ruta.deletingPathExtension().appendingPathExtension("receta.json")
            .standardizedFileURL.resolvingSymlinksInPath()
        let recetaRecibida = URL(fileURLWithPath: version.recetaRuta).standardizedFileURL.resolvingSymlinksInPath()
        guard carpetaVersion == carpetaEsperada,
              ruta.lastPathComponent == version.id,
              recetaRecibida == recetaEsperada,
              ruta.standardizedFileURL.resolvingSymlinksInPath() != original else {
            throw Fallo.noEsVersion(version.ruta)
        }
        try FileManager.default.removeItem(at: ruta)
        let receta = recetaRecibida
        if FileManager.default.fileExists(atPath: receta.path) {
            try FileManager.default.removeItem(at: receta)
        }
    }

    /// Resumen corto de la receta para las listas: solo lo que cambia respecto a la imagen original.
    static func resumen(_ receta: RecetaEdicionImagen) -> String {
        let receta = receta.normalizada
        var partes: [String] = []
        if receta.proporcion != .ninguna {
            partes.append(TextosZona02b.texto("zona02b.galeriaeditorrapidoimagenswift.001", [String(describing: (textoProporcion(receta.proporcion)))]))
        }
        if receta.giros > 0 { partes.append(TextosZona02b.texto("zona02b.galeriaeditorrapidoimagenswift.002", [String(describing: (receta.giros * 90))])) }
        if receta.volteoHorizontal { partes.append(TextosZona02b.texto("zona02b.galeriaeditorrapidoimagenswift.003")) }
        if receta.volteoVertical { partes.append(TextosZona02b.texto("zona02b.galeriaeditorrapidoimagenswift.004")) }
        if let dimension = receta.dimension { partes.append("\(dimension.ancho) × \(dimension.alto)") }
        if receta.quitarFondo { partes.append(TextosZona02b.texto("zona02b.galeriaeditorrapidoimagenswift.005")) }
        if receta.exposicion != 0 { partes.append(TextosZona02b.texto("zona02b.galeriaeditorrapidoimagenswift.006", [String(describing: (FormatoNumeros.decimal(receta.exposicion, fraccion: 2...2)))])) }
        if receta.contraste != 0 { partes.append(TextosZona02b.texto("zona02b.galeriaeditorrapidoimagenswift.007", [String(describing: (FormatoNumeros.decimal(receta.contraste, fraccion: 2...2)))])) }
        if receta.saturacion != 1 { partes.append(TextosZona02b.texto("zona02b.galeriaeditorrapidoimagenswift.008", [String(describing: (FormatoNumeros.decimal(receta.saturacion, fraccion: 2...2)))])) }
        return partes.isEmpty ? TextosZona02b.texto("zona02b.galeriaeditorrapidoimagenswift.009") : partes.joined(separator: " · ")
    }

    private static func textoProporcion(_ proporcion: ProporcionRecorte) -> String {
        switch proporcion {
        case .ninguna: return TextosZona02b.texto("zona02b.galeriaeditorrapidoimagenswift.010")
        case .cuadrado: return "1:1"
        case .cuatroTres: return "4:3"
        case .dieciseisNueve: return "16:9"
        case .tresDos: return "3:2"
        }
    }

    /// Miniatura del archivo, decodificada a un lado máximo sin cargar la imagen completa.
    static func miniatura(de ruta: String, lado: Int) -> CGImage? {
        guard let fuente = CGImageSourceCreateWithURL(URL(fileURLWithPath: ruta) as CFURL, nil) else { return nil }
        let opciones: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: lado,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(fuente, 0, opciones as CFDictionary)
    }

    /// Tamaño en píxeles del archivo, sin decodificarlo.
    static func tamanoArchivo(_ ruta: String) -> CGSize? {
        guard let fuente = CGImageSourceCreateWithURL(URL(fileURLWithPath: ruta) as CFURL, nil),
              let propiedades = CGImageSourceCopyPropertiesAtIndex(fuente, 0, nil) as? [CFString: Any],
              let ancho = propiedades[kCGImagePropertyPixelWidth] as? Int,
              let alto = propiedades[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return CGSize(width: ancho, height: alto)
    }

    private static func escribirReceta(_ version: VersionEditadaGaleria, en url: URL) throws {
        let codificador = JSONEncoder()
        codificador.dateEncodingStrategy = .iso8601
        codificador.outputFormatting = [.prettyPrinted, .sortedKeys]
        let datos = try codificador.encode(version)
        try datos.write(to: url, options: .atomic)
    }

    private static func desplazarAlOrigen(_ imagen: CIImage) -> CIImage {
        let extent = imagen.extent
        guard extent.minX != 0 || extent.minY != 0 else { return imagen }
        return imagen.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
    }

    private static func marcaTiempo(_ fecha: Date) -> String {
        let formato = DateFormatter()
        formato.locale = Locale(identifier: "en_US_POSIX")
        formato.dateFormat = "yyyyMMdd-HHmmss"
        return formato.string(from: fecha)
    }
}
