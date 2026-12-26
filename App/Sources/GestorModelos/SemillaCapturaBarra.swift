#if !BRIDA_SIN_CAPTURAS
//
//  SemillaCapturaBarra.swift — estados forzados de la barra para capturas
//
//  Solo se aplican con `--p4b=<modo>`. Son datos sintéticos marcados como
//  demostración; nunca sustituyen una lectura del backend ni lanzan trabajos.
//

import Foundation
import GestorModelosCore

enum SemillaCapturaBarra {
    static func aplicarRegistroMotor(_ instalacion: AlmacenInstalacionMotor) {
        guard ArgumentosCaptura.valor("p4b") == "motor-registro",
              let datos = registroMotor.data(using: .utf8),
              let job = try? JSONDecoder().decode(RespuestaInstalacionDetalle.self, from: datos) else { return }
        instalacion.job = job
        instalacion.fase = .ejecutando
    }

    static func aplicarComparacionBenchmark(_ almacen: AlmacenBenchmarks) {
        let modo = ArgumentosCaptura.valor("p4b") ?? ""
        guard modo.hasPrefix("benchmark-"),
              let datos = comparacionBenchmark.data(using: .utf8),
              let historial = try? JSONDecoder().decode(RespuestaHistorialBenchmark.self, from: datos) else { return }
        almacen.historial = historial
        almacen.resultado = nil
        almacen.seleccionados = modo == "benchmark-no-comparable"
            ? ["b16-p4b-a", "b16-p4b-c"] : ["b16-p4b-a", "b16-p4b-b"]
    }

    static let comparacionBenchmark = """
    {
      "version_contrato": 1,
      "total": 3,
      "nota_cache": "caché «mixta» informada por el servicio local",
      "error": null,
      "ejecuciones": [
        {"job_id":"b16-p4b-a","fecha":"2026-11-25 09:00:00","estado":"completado","modelo":"qwen2.5-0.5b-instruct-4bit","motor":"mlx-serve","version":"26.11.4","revision":"a5339a4131f135d0fdc6a5c8b5bbed2753bbe0f3","cuantizacion":"4bit g64","contexto":32768,"perfil":"completo","longitudes_prompt":[8192],"profundidades_generacion":null,"cache":"mixta","duracion_s":8.5,"medidas_pedidas":["ttft","prefill","decode","memoria"],"medidas_registradas":["prefill"],"resultado":{"ttft_s":null,"prefill_tok_s":39371.4,"prefill_por_longitud":{"8192":39371.4},"decode_tok_s":null,"memoria_gib":null,"carga_s":null},"aplazado":null,"error":null},
        {"job_id":"b16-p4b-b","fecha":"2026-11-25 09:10:00","estado":"completado","modelo":"qwen2.5-0.5b-instruct-4bit","motor":"mlx-serve","version":"26.11.4","revision":"a5339a4131f135d0fdc6a5c8b5bbed2753bbe0f3","cuantizacion":"4bit g64","contexto":32768,"perfil":"completo","longitudes_prompt":[8192],"profundidades_generacion":null,"cache":"mixta","duracion_s":8.1,"medidas_pedidas":["ttft","prefill","decode","memoria"],"medidas_registradas":["prefill"],"resultado":{"ttft_s":null,"prefill_tok_s":38012.2,"prefill_por_longitud":{"8192":38012.2},"decode_tok_s":null,"memoria_gib":null,"carga_s":null},"aplazado":null,"error":null},
        {"job_id":"b16-p4b-c","fecha":"2026-11-25 09:20:00","estado":"completado","modelo":"qwen2.5-0.5b-instruct-4bit","motor":"mlx-serve","version":"26.11.4","revision":"a5339a4131f135d0fdc6a5c8b5bbed2753bbe0f3","cuantizacion":"4bit g64","contexto":8192,"perfil":"rapido","longitudes_prompt":null,"profundidades_generacion":null,"cache":"caliente","duracion_s":5.2,"medidas_pedidas":["ttft","prefill","decode","memoria"],"medidas_registradas":["prefill"],"resultado":{"ttft_s":null,"prefill_tok_s":12000.0,"prefill_por_longitud":{},"decode_tok_s":null,"memoria_gib":null,"carga_s":null},"aplazado":null,"error":null}
      ]
    }
    """

    static let registroMotor = """
    {
      "version_contrato": 1,
      "job_id": "job-b9-p4b",
      "motor": "comfyui",
      "estado": "probando",
      "version": "v0.46.0",
      "origen_oficial": "https://github.com/Comfy-Org/ComfyUI",
      "sha256_esperado": "9f2c41d0b7e6a38542ff1b6b7c8d9e0f1122334455667788aabbccddeeff00",
      "sha256_verificado": true,
      "paso": "prueba real en un turno separado",
      "cancelable": true,
      "rollback": {"disponible": true, "estado": "versión anterior conservada"},
      "red": {"usa": false, "proveedores": [], "peticiones_estimadas": 0, "coste_conocido": "local"},
      "confirmacion": {"requerida": true, "huella": "huella-b9-sintetica", "confirmado": true},
      "destino": {"ruta": "/volumen-simulado/AI/runtimes/comfyui", "staging_nvme": false},
      "compilacion": {"max_jobs": 2, "makeflags": "-j2", "cmake_build_parallel_level": "2"},
      "prueba": {"turno_separado": true, "estado": "en curso", "detalle": "sin salida todavía"},
      "progreso": {
        "fases": ["descargando", "verificando", "compilando", "probando"],
        "pasos": ["hash verificado", "compilación con dos trabajos", "prueba real en curso"]
      },
      "error": null
    }
    """
}
#endif
