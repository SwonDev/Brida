#if !BRIDA_SIN_CAPTURAS
//
//  SemillaCapturaVideo.swift — estados forzados para las capturas del Estudio de vídeo
//
//  Solo con `--estudio=video-*`. No lanza ninguna generación: las cifras son
//  una fixture con la forma real de `metricas_video` del backend. El MP4
//  mostrado en la captura es una muestra sintética pasada por `--video-fixture`,
//  nunca una salida de Brida.
//

import Foundation
import GestorModelosCore

enum SemillaCapturaVideo {
    /// Carpeta de fotogramas de una captura (`--flf2v-fotogramas=<dir>`).
    /// La crea y la borra el script que captura; la app no escribe nada en ella.
    nonisolated static func carpetaFotogramas(en argumentos: [String] = CommandLine.arguments) -> URL? {
        let prefijo = "--flf2v-fotogramas="
        guard AlmacenEstudio.capturaFLF2VActiva(en: argumentos),
              let ruta = argumentos.first(where: { $0.hasPrefix(prefijo) })?.dropFirst(prefijo.count),
              ruta.hasPrefix("/") else { return nil }
        return URL(fileURLWithPath: String(ruta), isDirectory: true).standardizedFileURL.resolvingSymlinksInPath()
    }

    /// `true` solo para un archivo de esa carpeta, ya resueltos los enlaces.
    nonisolated static func esRutaDeCaptura(_ ruta: String,
                                            en argumentos: [String] = CommandLine.arguments) -> Bool {
        guard ruta.hasPrefix("/"), let carpeta = carpetaFotogramas(en: argumentos) else { return false }
        let url = URL(fileURLWithPath: ruta).standardizedFileURL.resolvingSymlinksInPath()
        return url.path.hasPrefix(carpeta.path + "/")
    }

    static func fotograma(_ nombre: String) -> EntradaImagenEstudio? {
        guard let url = carpetaFotogramas()?.appendingPathComponent("\(nombre).png"),
              let bytes = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue
        else { return nil }
        return EntradaImagenEstudio(id: "captura-\(nombre)", ruta: url.path, nombre: url.lastPathComponent,
                                    bytes: bytes, mime: "image/png", desdeGaleria: false)
    }

    /// Métricas con la forma real de `metricas_video`, para las capturas.
    static var metricas: MetricasGenerar? {
        try? JSONDecoder().decode(MetricasGenerar.self, from: Data(metricasJSON.utf8))
    }

    /// LoRA de vídeo de muestra para `--estudio=video-lora`. Solo captura: no existe en el disco.
    static var loraMuestra: LoRAEnPila {
        var lora = LoRAEnPila(id: "captura-lora-video", nombre: "estilo-faro-video",
                              familia: nil, base: nil, sha256: nil)
        lora.bytes = 186_000_000
        return lora
    }

    static func aplicar(_ escenario: String, en almacen: AlmacenEstudio) {
        guard escenario.hasPrefix("video") else { return }
        guard let metricas = try? JSONDecoder().decode(
            MetricasGenerar.self, from: Data(metricasJSON.utf8)
        ) else { return }
        let mp4 = ArgumentosCaptura.valor("videoFixture") ?? ""
        let poster = almacen.galeria.first?.imagen.path ?? ""
        // La ruta se guarda en un campo exclusivo de captura: el reproductor
        // la usa solo en este modo, nunca en producción.
        switch escenario {
        case "video-resultado":
            almacen.trabajo = TrabajoEstudio(
                jobId: "b20-video-fixture", estado: .completado, paso: "completado",
                hechos: 20, total: 20, vistaPrevia: poster, salidas: [],
                semilla: 424_242, metricas: metricas, error: nil, cancelable: false, modalidad: .video)
            almacen.videoFixtureRuta = mp4
        case "video-cargando":
            almacen.trabajo = TrabajoEstudio(
                jobId: "b20-video-fixture", estado: .ejecutando, paso: "muestreando",
                hechos: 8, total: 20, vistaPrevia: poster, salidas: [],
                semilla: 424_242, metricas: nil, error: nil, cancelable: true, modalidad: .video)
        case "video-aplazado":
            almacen.motivoAplazadoVideo = "Hay 47 GB ocupados por otro modelo; espera memoria libre antes de cargar H3."
        case "video-error":
            almacen.errorEnvio = "El servicio local no pudo reservar memoria para los componentes H3."
        default:
            break
        }
    }

    /// Inventario sintético mínimo para las capturas de dos fotogramas.
    ///
    /// Publica una sola plantilla `h3-fl2va` (modo `flf2vid`, dos fotogramas), su
    /// modelo MiniMax H3, los componentes que la plantilla declara y la LoRA
    /// obligatoria con su `compatible_con`. Sin red ni pesos reales: solo permite
    /// que el Estudio muestre las dos ranuras en vez del bloqueo de inventario
    /// vacío.
    static func inventarioFLF2V(conModelos: Bool = true) -> RespuestaRecursosGenerar? {
        let modeloId = "diffusion_models/huggingface/minimax_h3_fl2va_pruned_int8_convrot.safetensors"
        let loraId = "loras/huggingface/s3_raw_lora.safetensors"
        let objeto: [String: Any] = [
            "version_contrato": 1,
            "motores": [
                "comfyui": ["instalado": true, "version": "v0.46.0", "aplica_lora": true],
            ],
            "plantillas": [[
                "id": "h3-fl2va", "version": 1, "motor": "comfyui", "tipo": "video", "modo": "flf2vid",
                "familias": ["h3"],
                "descripcion": "MiniMax H3 (fl2va): primer y último fotograma a vídeo con audio.",
                "admite_negativo": false,
                "parametros": [
                    "ancho": ["tipo": "entero", "min": 256, "max": 1344, "multiplo": 32, "defecto": 832],
                    "alto": ["tipo": "entero", "min": 256, "max": 1344, "multiplo": 32, "defecto": 480],
                    "fotogramas": ["tipo": "entero", "min": 22, "max": 362, "rejilla": [5, 17], "defecto": 124],
                    "pasos": ["tipo": "entero", "min": 1, "max": 50, "defecto": 8],
                    "seed": ["tipo": "semilla"],
                ],
                "entradas_requeridas": ["imagen", "imagen_final"],
                "requiere_modelo": true, "requiere_prompt": true, "admite_loras": true,
                "carpeta_modelo": "diffusion_models",
                "componentes": [
                    "codificador": ["carpeta": "text_encoders", "familia": "h3"],
                    "vae_video": ["carpeta": "vae", "familia": "h3", "contiene": "video"],
                    "vae_audio": ["carpeta": "vae", "familia": "h3", "contiene": "audio"],
                ],
                "lora_clase": "LoraLoaderModelOnly",
                "restricciones": [],
                "fps": 24,
                "loras_obligatorias": [[
                    "id": loraId, "nombre": "Sulphur-3 · s3_raw_lora",
                    "archivo": "s3_raw_lora.safetensors", "base": "MiniMaxAI/MiniMax-H3",
                    "motivo": "LoRA Sulphur-3 obligatoria para las plantillas MiniMax H3.",
                ]],
                "loras_recomendadas": [],
            ]],
            "recursos": [
                [
                    "id": modeloId, "carpeta": "diffusion_models", "motor": "comfyui",
                    "nombre": "minimax_h3_fl2va_pruned_int8_convrot.safetensors",
                    "archivo": "minimax_h3_fl2va_pruned_int8_convrot.safetensors",
                    "bytes": 20_970_379_616,
                    "sha256": "e889202c41dafb67b10d67b97f0d8541508036a6090af23425a5c2615d03c47a",
                    "familia": "h3", "origen": "huggingface", "verificado": true,
                    "plantillas": ["h3-fl2va@v1"], "componente_de": [],
                ],
                [
                    "id": "text_encoders/huggingface/qwen3vl_32b_minimax_h3_int8_convrot.safetensors",
                    "carpeta": "text_encoders", "motor": "comfyui",
                    "nombre": "qwen3vl_32b_minimax_h3_int8_convrot.safetensors",
                    "archivo": "qwen3vl_32b_minimax_h3_int8_convrot.safetensors",
                    "bytes": 27_141_342_152,
                    "sha256": "bc2ced0fbea64757fa9acddccfc0b3f4819d1dcf1da6c124d690d368be283923",
                    "familia": "h3", "origen": "huggingface", "verificado": true,
                    "plantillas": [],
                    "componente_de": [["plantilla": "h3-fl2va@v1", "componente": "codificador"]],
                ],
                [
                    "id": "vae/huggingface/minimax_h3_video_vae_fp16.safetensors",
                    "carpeta": "vae", "motor": "comfyui",
                    "nombre": "minimax_h3_video_vae_fp16.safetensors",
                    "archivo": "minimax_h3_video_vae_fp16.safetensors",
                    "bytes": 5_207_808_496,
                    "sha256": "7c1f131492e7eddacaac9069a61b81bdd39de5cc96561e677c5eab1cdce5e522",
                    "familia": "h3", "origen": "huggingface", "verificado": true,
                    "plantillas": [],
                    "componente_de": [["plantilla": "h3-fl2va@v1", "componente": "vae_video"]],
                ],
                [
                    "id": "vae/huggingface/minimax_h3_audio_vae_fp32.safetensors",
                    "carpeta": "vae", "motor": "comfyui",
                    "nombre": "minimax_h3_audio_vae_fp32.safetensors",
                    "archivo": "minimax_h3_audio_vae_fp32.safetensors",
                    "bytes": 605_254_808,
                    "sha256": "8e505d95dd1561d47abd43d4238fd40d9bb1ae9e147ed0a4cba778d76ae4db48",
                    "familia": "h3", "origen": "huggingface", "verificado": true,
                    "plantillas": [],
                    "componente_de": [["plantilla": "h3-fl2va@v1", "componente": "vae_audio"]],
                ],
                [
                    "id": loraId, "carpeta": "loras", "motor": "comfyui",
                    "nombre": "s3_raw_lora.safetensors", "archivo": "s3_raw_lora.safetensors",
                    "bytes": 184_000_000,
                    "sha256": "9ecc541adf8f09ca21dbea44d00ffa39d9376aee5b4bc8aa25aa60ba7eedb50f",
                    "familia": "h3", "origen": "huggingface", "verificado": true,
                    "plantillas": [], "componente_de": [],
                    "compatible_con": [["modelo": modeloId, "familia": "h3"]],
                ],
            ],
        ]
        var publicado = objeto
        if !conModelos { publicado["recursos"] = [[String: Any]]() }
        guard let datos = try? JSONSerialization.data(withJSONObject: publicado) else { return nil }
        return try? JSONDecoder().decode(RespuestaRecursosGenerar.self, from: datos)
    }

    /// Forma real de `metricas_video`, con cifras de la prueba de humo. No se
    /// presenta como medida de una generación de esta sesión.
    private static let metricasJSON = """
    {"tipo":"video","duracion_s":96.4,"arranque_s":1.2,"carga_s":22.6,"generacion_s":68.1,
     "pasos":6,"segundos_por_paso":11.35,"fotogramas":124,"fps":24,
     "duracion_clip_s":5.17,"segundos_por_segundo_de_video":13.1,
     "resolucion":"832x480","bytes":1843200,"motor":"comfyui","motor_version":"v0.46.0"}
    """
}
#endif
