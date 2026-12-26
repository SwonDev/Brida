#if !BRIDA_SIN_CAPTURAS
//
//  SemillaCapturaBenchmarks.swift — estados forzados para capturas
//
//  Cifras sintéticas PROVISIONALES inspiradas en la fixture real
//  `historial_real.json` (capturada en solo lectura del backend). Solo se
//  aplican con `--benchmark=…`; nunca sustituyen a una lectura real y nunca
//  lanzan un benchmark.
//

import Foundation
import GestorModelosCore

enum SemillaCapturaBenchmarks {
    static func aplicar(_ modo: String?, en almacen: AlmacenBenchmarks) {
        guard let modo else { return }
        let modelo = "qwen2.5-0.5b-instruct-4bit"
        let motor = "mlx-serve"
        almacen.sembrarCaptura(modelo: modelo, motor: motor)
        if modo != "confirmacion",
           let preparacion = try? JSONDecoder().decode(RespuestaBenchmark.self, from: Data(Self.preparacion.utf8)) {
            almacen.preparacion = preparacion
        }
        switch modo {
        case "historial":
            guard let respuesta = decodificar(Self.historial) else { return }
            almacen.historial = respuesta
            almacen.resultado = nil
            almacen.seleccionados = Array(respuesta.ejecuciones.prefix(2).map(\.id))
        case "resultado":
            guard let respuesta = decodificar(Self.resultado) else { return }
            almacen.historial = respuesta
            almacen.resultado = respuesta.ejecuciones.first
        case "aplazado":
            guard let respuesta = decodificar(Self.aplazado) else { return }
            almacen.historial = respuesta
            almacen.resultado = respuesta.ejecuciones.first
        case "confirmacion":
            guard let preparacion = try? JSONDecoder().decode(
                RespuestaBenchmark.self, from: Data(Self.preparacion.utf8)
            ) else { return }
            almacen.preparacion = preparacion
            almacen.historial = nil
            almacen.resultado = nil
            almacen.fase = .esperandoConfirmacion
        case "comparador":
            guard let respuesta = decodificar(Self.historial) else { return }
            almacen.historial = respuesta
            almacen.resultado = nil
            almacen.seleccionados = ["e1cd9c38", "7b204fa1", "a19c7d02"]
        default:
            break
        }
    }

    private static func decodificar(_ texto: String) -> RespuestaHistorialBenchmark? {
        try? JSONDecoder().decode(RespuestaHistorialBenchmark.self, from: Data(texto.utf8))
    }

    private static let historial = """
    {
    "version_contrato": 1,
    "total": 3,
    "nota_cache": "cache «mixta»: el prefill mide en frío, en caliente y en incremental",
    "error": null,
    "ejecuciones": [
      {"job_id":"e1cd9c38","fecha":"2026-12-01 14:50:32","estado":"completado","modelo":"qwen2.5-0.5b-instruct-4bit","motor":"mlx-serve","version":null,"revision":"a5339a4131f135d0fdc6a5c8b5bbed2753bbe0f3","cuantizacion":"4bit g64","contexto":32768,"perfil":"completo","longitudes_prompt":null,"profundidades_generacion":null,"chip":"Apple M5 Max","ram_gib":128.0,"macos":"27.2.1","concurrente":false,"cache":"mixta","duracion_s":8.5,"medidas_pedidas":["ttft","prefill","decode","memoria"],"medidas_registradas":["benchmark","prefill","memoria"],"resultado":{"ttft_s":0.01,"prefill_tok_s":39371.4,"prefill_por_longitud":{"1024":30725.0,"8192":39371.4},"decode_tok_s":517.95,"memoria_gib":1.4,"carga_s":2.0},"aplazado":null,"error":null},
      {"job_id":"7b204fa1","fecha":"2026-12-01 14:31:10","estado":"completado","modelo":"qwen2.5-0.5b-instruct-4bit","motor":"mlx-serve","version":null,"revision":"a5339a4131f135d0fdc6a5c8b5bbed2753bbe0f3","cuantizacion":"4bit g64","contexto":32768,"perfil":"completo","longitudes_prompt":null,"profundidades_generacion":null,"chip":"Apple M5 Max","ram_gib":128.0,"macos":"27.2.1","concurrente":false,"cache":"mixta","duracion_s":8.1,"medidas_pedidas":["ttft","prefill","decode","memoria"],"medidas_registradas":["benchmark","prefill","memoria"],"resultado":{"ttft_s":0.012,"prefill_tok_s":38012.2,"prefill_por_longitud":{"1024":30110.0,"8192":38012.2},"decode_tok_s":501.4,"memoria_gib":1.4,"carga_s":1.9},"aplazado":null,"error":null},
      {"job_id":"a19c7d02","fecha":"2026-12-01 12:12:03","estado":"completado","modelo":"inkling-2-mini","motor":"omlx","version":"2","revision":"abc123","cuantizacion":"4bit","contexto":8192,"perfil":"rapido","longitudes_prompt":null,"profundidades_generacion":null,"chip":"Apple M5 Max","ram_gib":128.0,"macos":"27.2.1","concurrente":false,"cache":"caliente","duracion_s":5.2,"medidas_pedidas":["ttft","prefill"],"medidas_registradas":["prefill"],"resultado":{"ttft_s":0.02,"prefill_tok_s":12000.0,"prefill_por_longitud":{},"decode_tok_s":null,"memoria_gib":2.1,"carga_s":1.0},"aplazado":null,"error":null}
    ],
    "trabajos": [
      {"job_id":"e1cd9c38","tipo":"benchmark","estado":"completado","modalidad":"texto","modelo":"qwen2.5-0.5b-instruct-4bit","motor":"mlx-serve","fecha":"2026-12-01 14:50:32","paso":"completado","aplazado":null,"error":null},
      {"job_id":"g-img-fallida","tipo":"generar","estado":"fallido","modalidad":"imagen","modelo":"sdxl-base","motor":"comfyui","fecha":"2026-11-24 21:10:00","paso":"fallido","aplazado":null,"error":{"codigo":"ejecucion","mensaje":"sin memoria libre para el modelo"}},
      {"job_id":"b-voz-cancelada","tipo":"benchmark_multimedia","estado":"cancelado","modalidad":"audio_voz","modelo":"kokoro","motor":"mlx-audio","fecha":"2026-11-24 20:40:00","paso":"cancelado","aplazado":null,"error":null},
      {"job_id":"b-voz-medida","tipo":"benchmark_multimedia","estado":"completado","modalidad":"audio_voz","modelo":"kokoro-82m","motor":"mlx-audio","fecha":"2026-11-24 21:40:00","paso":"completado","hijos":2,"aplazado":null,"error":null}
    ]
    }
    """

    private static let resultado = """
    {
    "version_contrato": 1,
    "total": 1,
    "nota_cache": "cache «mixta»",
    "error": null,
    "ejecuciones": [
      {"job_id":"e1cd9c38","fecha":"2026-12-01 14:50:32","estado":"completado","modelo":"qwen2.5-0.5b-instruct-4bit","motor":"mlx-serve","version":null,"revision":"a5339a4131f135d0fdc6a5c8b5bbed2753bbe0f3","cuantizacion":"4bit g64","contexto":32768,"perfil":"completo","longitudes_prompt":null,"profundidades_generacion":null,"chip":"Apple M5 Max","ram_gib":128.0,"macos":"27.2.1","concurrente":false,"cache":"mixta","duracion_s":8.5,"medidas_pedidas":["ttft","prefill","decode","memoria"],"medidas_registradas":["benchmark","prefill","memoria"],"resultado":{"ttft_s":0.01,"prefill_tok_s":39371.4,"prefill_por_longitud":{"1024":30725.0,"8192":39371.4},"decode_tok_s":517.95,"memoria_gib":1.4,"carga_s":2.0},"aplazado":null,"error":null}
    ],
    "trabajos": [
      {"job_id":"e1cd9c38","tipo":"benchmark","estado":"completado","modalidad":"texto","modelo":"qwen2.5-0.5b-instruct-4bit","motor":"mlx-serve","fecha":"2026-12-01 14:50:32","paso":"completado","aplazado":null,"error":null},
      {"job_id":"g-img-fallida","tipo":"generar","estado":"fallido","modalidad":"imagen","modelo":"sdxl-base","motor":"comfyui","fecha":"2026-11-24 21:10:00","paso":"fallido","aplazado":null,"error":{"codigo":"ejecucion","mensaje":"sin memoria libre para el modelo"}},
      {"job_id":"b-voz-cancelada","tipo":"benchmark_multimedia","estado":"cancelado","modalidad":"audio_voz","modelo":"kokoro","motor":"mlx-audio","fecha":"2026-11-24 20:40:00","paso":"cancelado","aplazado":null,"error":null},
      {"job_id":"b-voz-medida","tipo":"benchmark_multimedia","estado":"completado","modalidad":"audio_voz","modelo":"kokoro-82m","motor":"mlx-audio","fecha":"2026-11-24 21:40:00","paso":"completado","hijos":2,"aplazado":null,"error":null}
    ]
    }
    """

    private static let aplazado = """
    {
    "version_contrato": 1,
    "total": 1,
    "nota_cache": null,
    "error": null,
    "ejecuciones": [
      {"job_id":"d3a1b0c4","fecha":"2026-12-01 13:02:18","estado":"completado","modelo":"qwen2.5-0.5b-instruct-4bit","motor":"mlx-serve","version":null,"revision":"a5339a4131f135d0fdc6a5c8b5bbed2753bbe0f3","cuantizacion":"4bit g64","contexto":32768,"perfil":"completo","longitudes_prompt":null,"profundidades_generacion":null,"chip":"Apple M5 Max","ram_gib":128.0,"macos":"27.2.1","concurrente":false,"cache":"mixta","duracion_s":null,"medidas_pedidas":["ttft","prefill","decode","memoria"],"medidas_registradas":[],"resultado":{"ttft_s":null,"prefill_tok_s":null,"prefill_por_longitud":{},"decode_tok_s":null,"memoria_gib":null,"carga_s":null},"aplazado":{"motivo":"hay modelos en uso; se reintentará cuando quede memoria libre"},"error":null}
    ]
    }
    """
}

extension SemillaCapturaBenchmarks {
    /// Preparación sintética PROVISIONAL con la forma exacta de la fixture real
    /// `preparacion_real.json` (huella del backend, nunca calculada aquí).
    static let preparacion = """
    {
      "version_contrato": 1,
      "job_id": null,
      "tipo": "benchmark",
      "estado": "fallido",
      "progreso": {"hechos": null, "total": null, "unidad": null},
      "red": {"usa": false, "proveedores": [], "peticiones_estimadas": 0, "coste_conocido": "local: sin red ni coste de API"},
      "lee_llavero": false,
      "propagacion": {"automatizacion": null, "estado": "no_aplica", "destinos": [], "iniciada_por_app": false},
      "cancelable": false,
      "error": {"codigo": "confirmacion", "mensaje": "confirme la carga temporal del modelo y la medida antes de empezar"},
      "confirmacion": {"requerida": true, "huella": "6644ca02a678f101b0dc146634c416f4a9eb92ca8d899d54ba75701b3eca63b4", "confirmado": false},
      "efectos": [
        "carga temporal del modelo en un puerto de prueba; se descarga al terminar",
        "se aplaza si hay modelos en uso, si no cabe sin desplazar a otro o (Ollama, Atomic, megakernel) si hay algo cargado",
        "registro local de la medida en medidas.jsonl"
      ],
      "benchmark": {"modelo": "qwen2.5-0.5b-instruct-4bit", "motor": "mlx-serve", "medidas": ["ttft", "prefill", "decode", "memoria"], "perfil": "completo"},
      "prevision": {"duracion_estimada_s": 8.5, "memoria_estimada_gib": 1.4, "necesita_carga": true, "procedencia": {"duracion": "mediana de 1 ejecuciones iguales (la última, 2026-12-01 14:50:32)", "memoria": "medida del 2026-12-01 14:50:30", "carga": "arranca su propio servidor en un puerto de prueba"}}
    }
    """
}
#endif
