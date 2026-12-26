//
//  ImportacionGaleria.swift — trae a la Galería una imagen o un vídeo de la persona
//
//  El archivo se copia, nunca se enlaza ni se mueve, y pasa las mismas comprobaciones que una
//  imagen adjunta en el Estudio: archivo normal, tamaño, firma real y contenido legible. Se
//  comprueba la copia, no el original, para que nadie pueda cambiarlo a mitad de camino.
//

import AppKit
import AVFoundation
import Foundation
import GestorModelosCore
import ImageIO
import UniformTypeIdentifiers

nonisolated enum ImportacionGaleria {
    static let maximoImagen = 32 * 1024 * 1024
    static let maximoVideo = 4 * 1024 * 1024 * 1024

    static let tiposVideo: [UTType] = [.mpeg4Movie, .quickTimeMovie]
    static let tipos: [UTType] = [.png, .jpeg, .webP] + tiposVideo

    enum Fallo: LocalizedError, Equatable, Sendable {
        case noRegular, formato, ilegible
        case tamano(maximo: Int)
        case sinAlmacenamiento

        var errorDescription: String? {
            switch self {
            case .noRegular: TextosZona02b.texto("zona02b.galeriaimportar.errornoregular")
            case .formato: TextosZona02b.texto("zona02b.galeriaimportar.errorformato")
            case .ilegible: TextosZona02b.texto("zona02b.galeriaimportar.errorilegible")
            case .tamano(let maximo):
                TextosZona02b.texto("zona02b.galeriaimportar.errortamano", [FormatoNumeros.bytes(maximo)])
            case .sinAlmacenamiento:
                TextosZona02b.texto("zona02b.galeriaimportar.errorsinalmacenamiento", [NombreAlmacenamiento.actual.alInicio])
            }
        }
    }

    struct Resultado: Equatable, Sendable {
        let jobId: String
        let tipo: String
        let salida: URL
    }

    /// Los archivos que elige la persona; vacío si cancela.
    @MainActor
    static func elegir(tipos: [UTType] = tipos, varios: Bool = true, ayuda: String) -> [URL] {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = tipos
        panel.allowsMultipleSelection = varios
        panel.message = ayuda
        panel.prompt = TextosZona02b.texto("zona02b.galeriaimportar.accion")
        return panel.runModal() == .OK ? panel.urls : []
    }

    /// Importa cada archivo por separado: uno que falla no impide los demás. `fallo` los explica, uno por línea.
    @MainActor
    static func importar(_ urls: [URL], raiz: URL) async -> (importados: [Resultado], fallo: String?) {
        var importados: [Resultado] = []
        var fallos: [String] = []
        for url in urls {
            do {
                importados.append(try await importar(url, raiz: raiz))
            } catch {
                fallos.append(TextosZona02b.texto("zona02b.galeriaimportar.fallo",
                                                  [url.lastPathComponent, ErrorLegible.causa(error)]))
            }
        }
        return (importados, fallos.isEmpty ? nil : fallos.joined(separator: "\n"))
    }

    private struct Formato {
        let tipo: String
        let mime: String
        let extensionArchivo: String
        var maximo: Int { tipo == "imagen" ? maximoImagen : maximoVideo }

        /// Por los primeros bytes; la extensión del nombre no cuenta.
        init?(cabecera: Data) {
            if let mime = FirmaImagenEntrada.mime(cabecera) {
                tipo = "imagen"
                self.mime = mime
                extensionArchivo = mime == "image/jpeg" ? "jpg" : mime == "image/webp" ? "webp" : "png"
                return
            }
            let b = [UInt8](cabecera)
            guard b.count >= 12, b[4..<8].elementsEqual(Array("ftyp".utf8)) else { return nil }
            tipo = "video"
            let quickTime = b[8..<12].elementsEqual(Array("qt  ".utf8))
            mime = quickTime ? "video/quicktime" : "video/mp4"
            extensionArchivo = quickTime ? "mov" : "mp4"
        }
    }

    /// Copia `origen` como una generación nueva y devuelve dónde quedó.
    @concurrent
    static func importar(_ origen: URL, raiz: URL, fecha: Date = Date()) async throws -> Resultado {
        let acceso = origen.startAccessingSecurityScopedResource()
        defer { if acceso { origen.stopAccessingSecurityScopedResource() } }
        // Antes de copiar nada: un enlace, una carpeta o un archivo enorme se rechazan en el origen.
        let formato = try comprobar(origen)
        let jobId = VideoEdicionNucleo.identificadorCaptura(
            origen: UUID().uuidString, fecha: fecha, nombre: "importado")
        let final = VideoEdicionNucleo.carpetaGeneracion(
            raiz: raiz, tipo: formato.tipo, fecha: fecha, identificador: jobId)
        let nombre = "salida.\(formato.extensionArchivo)"
        do {
            try await ArchivosGeneracion.publicar(en: final, prefijo: "importado") { temporal in
                let copia = temporal.appendingPathComponent(nombre)
                try FileManager.default.copyItem(at: origen, to: copia)
                guard try comprobar(copia).mime == formato.mime else { throw Fallo.formato }
                let medidas = try await medidas(de: copia, tipo: formato.tipo)
                if formato.tipo == "video" {
                    await ArchivosGeneracion.guardarMiniatura(
                        de: copia, en: temporal.appendingPathComponent("previas/primer-fotograma.jpg"))
                }
                let (bytes, sha256) = try ArchivosGeneracion.huella(copia)
                var receta: [String: Any] = [
                    "version_contrato": 1,
                    "tipo": formato.tipo,
                    "modo": "importado",
                    "terminada": VideoEdicionNucleo.sello(fecha: fecha),
                    "salidas": [["ruta": final.appendingPathComponent(nombre).path, "mime": formato.mime,
                                 "bytes": bytes, "sha256": sha256] as [String: Any]],
                    "metricas": medidas,
                    "parametros": [String: Any](),
                    "procedencia": ["fuente": "archivo", "operacion": "importado", "app": "Brida"],
                ]
                receta["duracion_s"] = medidas["duracion_clip_s"]
                let archivoReceta = temporal.appendingPathComponent("receta.json")
                try JSONSerialization.data(withJSONObject: receta, options: [.prettyPrinted, .sortedKeys])
                    .write(to: archivoReceta, options: .atomic)
                for archivo in [archivoReceta, copia] {
                    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: archivo.path)
                }
            }
        } catch let error as Fallo {
            throw error
        } catch where !GaleriaGeneraciones.accesible(raiz) {
            throw Fallo.sinAlmacenamiento
        }
        return Resultado(jobId: jobId, tipo: formato.tipo, salida: final.appendingPathComponent(nombre))
    }

    private static func comprobar(_ url: URL) throws -> Formato {
        // `attributesOfItem` no sigue enlaces: uno simbólico se ve como lo que es.
        let atributos = try FileManager.default.attributesOfItem(atPath: url.path)
        let bytes = (atributos[.size] as? NSNumber)?.intValue ?? 0
        guard atributos[.type] as? FileAttributeType == .typeRegular, bytes > 0 else { throw Fallo.noRegular }
        let lector = try FileHandle(forReadingFrom: url)
        let cabecera = try lector.read(upToCount: 12) ?? Data()
        try lector.close()
        guard let formato = Formato(cabecera: cabecera) else { throw Fallo.formato }
        guard bytes <= formato.maximo else { throw Fallo.tamano(maximo: formato.maximo) }
        return formato
    }

    /// Medidas reales del contenido. Si no se puede abrir, no entra en la Galería.
    private static func medidas(de url: URL, tipo: String) async throws -> [String: Any] {
        if tipo == "imagen" {
            guard let fuente = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let propiedades = CGImageSourceCopyPropertiesAtIndex(fuente, 0, nil) as? [CFString: Any],
                  let ancho = propiedades[kCGImagePropertyPixelWidth] as? Int,
                  let alto = propiedades[kCGImagePropertyPixelHeight] as? Int,
                  ancho > 0, alto > 0 else { throw Fallo.ilegible }
            // Una foto de móvil guarda el giro aparte: las medidas son las que se ven.
            let girada = (propiedades[kCGImagePropertyOrientation] as? Int ?? 1) >= 5
            return ["resolucion": girada ? "\(alto)x\(ancho)" : "\(ancho)x\(alto)"]
        }
        do {
            let asset = AVURLAsset(url: url)
            guard let pista = try await asset.loadTracks(withMediaType: .video).first else { throw Fallo.ilegible }
            let (natural, giro, fps) = try await pista.load(.naturalSize, .preferredTransform, .nominalFrameRate)
            let duracion = try await asset.load(.duration).seconds
            let lado = natural.applying(giro)
            guard duracion.isFinite, duracion > 0, lado.width != 0, lado.height != 0 else { throw Fallo.ilegible }
            return ["resolucion": "\(Int(abs(lado.width)))x\(Int(abs(lado.height)))",
                    "fps": Double(fps), "duracion_clip_s": duracion]
        } catch {
            throw Fallo.ilegible
        }
    }
}
