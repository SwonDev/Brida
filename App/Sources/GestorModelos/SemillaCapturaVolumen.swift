#if !BRIDA_SIN_CAPTURAS
//
//  SemillaCapturaVolumen.swift — datos sintéticos de volumen
//
//  Solo se activa con `--volumen=<zona>|todo` dentro de una captura. Nunca lee
//  ni escribe datos reales: construye DTO a partir de diccionarios acotados y
//  los inyecta en el estado en memoria. Los ids son estables y consecutivos.
//

import AVFoundation
import CoreVideo
import Foundation
import GestorModelosCore

enum SemillaCapturaVolumen {
    /// Cantidades pedidas; se pueden acotar con `--volumen-n=<n>`.
    static let filasPorZona = 10_000
    static let tarjetasPorZona = 1_000

    static func incluye(_ zona: String, en argumentos: [String] = CommandLine.arguments) -> Bool {
        guard ArgumentosCaptura.valor("seccion", en: argumentos) != nil,
              let solicitada = ArgumentosCaptura.valor("volumen", en: argumentos)?.lowercased() else { return false }
        return solicitada == "todo" || solicitada == zona
    }

    static var cantidadFilas: Int {
        let pedida = ArgumentosCaptura.valor("volumen-n").flatMap(Int.init) ?? 0
        return (1...filasPorZona).contains(pedida) ? pedida : filasPorZona
    }

    static var cantidadTarjetas: Int { cantidadTarjetas(en: CommandLine.arguments) }

    static func cantidadTarjetas(en argumentos: [String]) -> Int {
        let pedida = ArgumentosCaptura.valor("volumen-n", en: argumentos).flatMap(Int.init) ?? 0
        return (1...tarjetasPorZona).contains(pedida) ? pedida : tarjetasPorZona
    }

    private static func decodificar<T: Decodable>(_ objeto: [String: Any]) -> T? {
        guard let datos = try? JSONSerialization.data(withJSONObject: objeto) else { return nil }
        return try? JSONDecoder().decode(T.self, from: datos)
    }

    // MARK: - Generación pura

    static func inventario(_ cantidad: Int = cantidadFilas) -> [FilaModelo] {
        (0..<cantidad).compactMap { indice in
            let id = "volumen-modelo-\(String(format: "%05d", indice))"
            let modelo: ModeloSnapshot? = decodificar([
                "id": id, "nombre": "Modelo de volumen \(indice + 1)",
                "motor": "mlx-lm", "motor_elegido": "mlx-lm", "motores": ["mlx-lm"],
                "servidor_propio": false, "activo": false, "trabajando": false,
                "ram_gib": 4.0, "usuarios": [], "contexto": 8192, "vision": false,
                "opciones_contexto": [], "razonamiento": "off", "razonamiento_forzar": false,
                "niveles_razonamiento": [], "tok_s": 0.0,
            ])
            return modelo.map { FilaModelo(modelo: $0, medicion: nil) }
        }
    }

    static func actividad(_ cantidad: Int = cantidadFilas) -> ActividadSistema {
        let eventos: [EventoActividad] = (0..<cantidad).compactMap { indice in
            decodificar([
                "id": "motor-volumen-\(String(format: "%05d", indice))",
                "fecha": "2026-11-25T07:00:00Z", "fuente": "volumen",
                "severidad": "info", "tipo": "modelo",
                "resumen": "Evento sintético de volumen \(indice + 1)",
                "detalle_redactado": NSNull(),
            ])
        }
        return ActividadSistema(
            eventos: eventos, avisos: [], vigilante: nil,
            marca: MarcaFrescura(capturado: Date(timeIntervalSince1970: 0),
                                 fuente: "semilla de volumen", tipo: .archivoGuardado)
        )
    }

    static func civitai(_ cantidad: Int = cantidadTarjetas) -> [ItemCatalogo] {
        let permisos: [String: Any] = [
            "allow_no_credit": true, "allow_commercial_use": [],
            "allow_derivatives": true, "allow_different_license": true,
        ]
        return (0..<cantidad).compactMap { indice in
            decodificar([
                "id": "volumen-civitai-\(String(format: "%05d", indice))",
                "revision": "r1", "nombre": "Tarjeta de volumen \(indice + 1)",
                "tipo": "Checkpoint", "tarea": "image", "modalidad": "imagen",
                "descargas": 1000 + indice, "likes": indice,
                "formatos": [], "cuantizaciones": [], "parametros_por_tipo": [],
                "metadatos_completos": false, "tags": [], "base_models": ["SDXL 1.0"],
                "gated": false, "archivos": [], "availability": "public", "nsfw": false,
                "actualizado": "2026-11-25T07:00:00Z", "licencia_hf": "mit",
                "library_name": "diffusers", "permisos_civitai": permisos,
                "gguf_architecture": "", "gguf_context_length": 0,
                "gguf_total_file_size": 0, "bytes_total": 0, "cabe_ahora": false,
                "compatibilidad_motivo": "", "compatibilidad_fuente": "",
                "model_card_markdown": "",
            ])
        }
    }

    static func generaciones(_ cantidad: Int = cantidadTarjetas) -> [EntradaGaleria] {
        (0..<cantidad).compactMap { indice in
            let id = "volumen-job-\(String(format: "%05d", indice))"
            guard let receta: RecetaGenerar = decodificar([
                "tipo": "imagen", "modo": "txt2img", "motor_id": "comfyui",
                "modelo": ["id": "volumen-modelo-00000"],
                "terminada": "2026-11-25 07:00:00",
                "salidas": [["ruta": "/volumen-simulado/AI/generaciones/imagen/2026-11-25/\(id)/salida.png",
                             "mime": "image/png"]],
            ]) else { return nil }
            return EntradaGaleria(
                id: id,
                carpeta: GaleriaGeneraciones.raiz.appendingPathComponent("imagen/2026-11-25/\(id)"),
                receta: receta,
                imagen: GaleriaGeneraciones.raiz.appendingPathComponent("imagen/2026-11-25/\(id)/salida.png")
            )
        }
    }

    /// DTO del contrato `generaciones` para la sección principal «Galería».
    /// Estas filas no referencian archivos ni consultan el backend: solo
    /// prueban el costo de la rejilla perezosa con identidades estables.
    static func elementosGaleria(_ cantidad: Int = cantidadTarjetas, carpetaImagenes: String? = nil) -> [ElementoGaleria] {
        let archivosReales: [(ruta: String, mime: String)] = carpetaImagenes.map { dir in
            let urlDir = URL(fileURLWithPath: dir, isDirectory: true)
            let nombres = (try? FileManager.default.contentsOfDirectory(atPath: dir))?.sorted() ?? []
            let soportados = nombres.compactMap { nombre -> (ruta: String, mime: String)? in
                let ext = URL(fileURLWithPath: nombre).pathExtension.lowercased()
                switch ext {
                case "jpg", "jpeg":
                    return (urlDir.appendingPathComponent(nombre).path, "image/jpeg")
                case "png":
                    return (urlDir.appendingPathComponent(nombre).path, "image/png")
                default:
                    return nil
                }
            }
            return soportados
        } ?? []

        return (0..<cantidad).map { indice in
            let miniatura: MiniaturaGeneracion? = {
                if !archivosReales.isEmpty {
                    let item = archivosReales[indice % archivosReales.count]
                    return MiniaturaGeneracion(ruta: item.ruta, mime: item.mime, bytes: nil)
                }
                return carpetaImagenes.map { dir in
                    let ruta = URL(fileURLWithPath: dir, isDirectory: true)
                        .appendingPathComponent(String(format: "img-%03d.png", indice % 120)).path
                    return MiniaturaGeneracion(ruta: ruta, mime: "image/png", bytes: nil)
                }
            }()
            return ElementoGaleria(
                jobId: "volumen-job-\(String(format: "%05d", indice))",
                tipo: "imagen",
                modo: "txt2img",
                motorId: "comfyui",
                estado: "completado",
                fecha: "2026-11-25 07:00:00",
                creada: "2026-11-25 07:00:00",
                terminada: "2026-11-25 07:00:00",
                miniatura: miniatura
            )
        }
    }

    /// Clips cortos y reales para probar la vista previa del editor durante las capturas.
    static func elementosVideoGaleria(_ cantidad: Int = 3, carpeta: String) -> [ElementoGaleria] {
        let nombres = ["Plano de apertura.mp4", "Plano medio.mp4", "Cierre al atardecer.mp4",
                       "Plano detalle.mp4", "Contrapicado.mp4"]
        guard let solicitada = carpetaBRIDATmp(carpeta) else { return [] }
        let carpetaCaptura = solicitada.appendingPathComponent("video-demo-\(UUID().uuidString)",
                                                               isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: carpetaCaptura, withIntermediateDirectories: true)
            var elementos: [ElementoGaleria] = []
            for indice in 0..<min(5, max(2, cantidad)) {
                let id = String(format: "volumen-video-%05d", indice)
                let generacion = carpetaCaptura.appendingPathComponent(id, isDirectory: true)
                try FileManager.default.createDirectory(at: generacion, withIntermediateDirectories: true)
                let salida = generacion.appendingPathComponent(nombres[indice % nombres.count])
                try escribirVideoDemo(en: salida, variacion: indice)
                guard FileManager.default.fileExists(atPath: salida.path),
                      ((try FileManager.default.attributesOfItem(atPath: salida.path)[.size] as? NSNumber)?.intValue ?? 0) > 0 else {
                    throw NSError(domain: "SemillaCapturaVolumen", code: 1)
                }
                elementos.append(ElementoGaleria(
                    jobId: id, tipo: "video", modo: "txt2video", motorId: "comfyui",
                    estado: "completado", fecha: "2026-12-08 10:0\(indice % 10):00",
                    creada: "2026-12-08 10:0\(indice % 10):00", terminada: "2026-12-08 10:0\(indice % 10):00",
                    carpeta: generacion.path,
                    salidas: [SalidaGeneracion(ruta: salida.path, mime: "video/mp4", existe: true)],
                    duracionS: 4.0))
            }
            return elementos
        } catch {
            try? FileManager.default.removeItem(at: carpetaCaptura)
            return []
        }
    }

    private static func carpetaBRIDATmp(_ solicitada: String) -> URL? {
        guard let temporal = ProcessInfo.processInfo.environment["BRIDA_TMP"], !temporal.isEmpty else {
            return nil
        }
        let raiz = URL(fileURLWithPath: temporal, isDirectory: true).standardizedFileURL
        let destino = URL(fileURLWithPath: solicitada, isDirectory: true).standardizedFileURL
        let raizReal = raiz.resolvingSymlinksInPath().path
        let destinoReal = destino.resolvingSymlinksInPath().path
        guard destinoReal.hasPrefix(raizReal.hasSuffix("/") ? raizReal : raizReal + "/") else { return nil }
        return destino
    }

    private static func escribirVideoDemo(en salida: URL, variacion: Int) throws {
        let ancho = 640
        let alto = 360
        let fps: Int32 = 15
        let cantidadFotogramas = 60
        let writer = try AVAssetWriter(outputURL: salida, fileType: .mp4)
        let entrada = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: ancho,
            AVVideoHeightKey: alto,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: 450_000,
                AVVideoExpectedSourceFrameRateKey: fps,
                AVVideoMaxKeyFrameIntervalKey: fps,
            ],
        ])
        entrada.expectsMediaDataInRealTime = false
        let atributos: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
            kCVPixelBufferWidthKey as String: ancho,
            kCVPixelBufferHeightKey as String: alto,
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
        ]
        let adaptador = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: entrada, sourcePixelBufferAttributes: atributos)
        guard writer.canAdd(entrada) else { throw writer.error ?? NSError(domain: "SemillaCapturaVolumen", code: 2) }
        writer.add(entrada)
        guard writer.startWriting() else { throw writer.error ?? NSError(domain: "SemillaCapturaVolumen", code: 3) }
        writer.startSession(atSourceTime: .zero)
        let limite = Date(timeIntervalSinceNow: 20)
        for numero in 0..<cantidadFotogramas {
            while !entrada.isReadyForMoreMediaData && Date() < limite {
                Thread.sleep(forTimeInterval: 0.005)
            }
            guard entrada.isReadyForMoreMediaData,
                  let pool = adaptador.pixelBufferPool else {
                writer.cancelWriting()
                throw writer.error ?? NSError(domain: "SemillaCapturaVolumen", code: 4)
            }
            var opcional: CVPixelBuffer?
            guard CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &opcional) == kCVReturnSuccess,
                  let buffer = opcional else {
                writer.cancelWriting()
                throw writer.error ?? NSError(domain: "SemillaCapturaVolumen", code: 5)
            }
            CVPixelBufferLockBaseAddress(buffer, [])
            if let base = CVPixelBufferGetBaseAddress(buffer)?.assumingMemoryBound(to: UInt8.self) {
                let bytesPorFila = CVPixelBufferGetBytesPerRow(buffer)
                for y in 0..<alto {
                    for x in 0..<ancho {
                        let posicion = y * bytesPorFila + x * 4
                        base[posicion] = UInt8((x + numero * 3 + variacion * 37) % 256)
                        base[posicion + 1] = UInt8((y * 2 + variacion * 53) % 256)
                        base[posicion + 2] = UInt8((x / 2 + y / 2 + numero * 2) % 256)
                        base[posicion + 3] = 255
                    }
                }
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            guard adaptador.append(buffer, withPresentationTime: CMTime(value: Int64(numero), timescale: fps)) else {
                writer.cancelWriting()
                throw writer.error ?? NSError(domain: "SemillaCapturaVolumen", code: 6)
            }
        }
        entrada.markAsFinished()
        let terminado = DispatchSemaphore(value: 0)
        writer.finishWriting { terminado.signal() }
        guard terminado.wait(timeout: .now() + 20) == .success, writer.status == .completed else {
            writer.cancelWriting()
            throw writer.error ?? NSError(domain: "SemillaCapturaVolumen", code: 7)
        }
    }

    static func elementosGaleriaSolicitados(en argumentos: [String]) -> [ElementoGaleria]? {
        if ArgumentosCaptura.valor("seccion", en: argumentos) == "galeria",
           let video = ArgumentosCaptura.valor("galeria-video", en: argumentos), !video.isEmpty {
            return [elementoVideo(ruta: video)]
        }
        guard incluye("generaciones", en: argumentos) else { return nil }
        if ArgumentosCaptura.valor("volumen-video", en: argumentos) == "1" {
            let pedida = ArgumentosCaptura.valor("volumen-n", en: argumentos).flatMap(Int.init) ?? 3
            let carpeta = ArgumentosCaptura.valor("volumen-video-carpeta", en: argumentos)
                ?? URL(fileURLWithPath: ArgumentosCaptura.valor("almacen", en: argumentos) ?? NSTemporaryDirectory(),
                       isDirectory: true).appendingPathComponent("volumen-video", isDirectory: true).path
            return elementosVideoGaleria(min(5, max(2, pedida)), carpeta: carpeta)
        }
        let carpeta = ArgumentosCaptura.valor("volumen-imagenes", en: argumentos)
        return elementosGaleria(cantidadTarjetas(en: argumentos), carpetaImagenes: carpeta)
    }

    static let idVideoCaptura = "video-captura"

    /// Un vídeo real para capturar la ficha y sus acciones.
    /// Solo lee el mp4 indicado por `--galeria-video`; no genera ni descarga nada.
    static func elementoVideo(ruta: String) -> ElementoGaleria {
        let url = URL(fileURLWithPath: ruta)
        let bytes = (try? FileManager.default.attributesOfItem(atPath: ruta)[.size] as? NSNumber)?.intValue
        return ElementoGaleria(
            jobId: idVideoCaptura,
            tipo: "video",
            modo: "flf2vid",
            motorId: "comfyui",
            estado: "completado",
            fecha: "2026-12-08 11:00:00",
            creada: "2026-12-08 11:00:00",
            terminada: "2026-12-08 11:00:00",
            bytes: bytes,
            salidas: [SalidaGeneracion(ruta: url.path, mime: "video/mp4", bytes: bytes, sha256: nil)],
            miniatura: nil)
    }

    // MARK: - Inyección en el estado de la app

    static func aplicarInventario(_ almacen: AlmacenApp) {
        guard incluye("inventario") else { return }
        almacen.inventario.valor = inventario()
        almacen.inventario.fase = .listo
        almacen.inventario.marca = MarcaFrescura(
            capturado: Date(timeIntervalSince1970: 0), fuente: "semilla de volumen", tipo: .archivoGuardado)
    }

    static func aplicarActividad(_ almacen: AlmacenApp) {
        guard incluye("actividad") else { return }
        almacen.actividadSistema.valor = actividad()
        almacen.actividadSistema.fase = .listo
        almacen.actividadSistema.marca = almacen.actividadSistema.valor?.marca
    }

    static func aplicarCivitai(_ almacen: AlmacenExplorador) {
        guard incluye("civitai") else { return }
        almacen.civitai.items = civitai()
        almacen.civitai.fase = .listo
    }

    @discardableResult
    static func aplicarGeneraciones(_ almacen: AlmacenEstudio,
                                   argumentos: [String] = CommandLine.arguments) -> Bool {
        guard incluye("generaciones", en: argumentos) else { return false }
        almacen.galeria = generaciones(cantidadTarjetas(en: argumentos))
        almacen.galeriaLeida = true
        return true
    }
}
#endif
