#if !BRIDA_SIN_CAPTURAS
//
//  SemillaCapturaServicios.swift — resultados reales para capturas de la ficha
//
//  Solo con `--prueba=embeddings|decision`. Las cifras son las publicadas por
//  el backend en los trabajos b6d69e51 y 1266505c; nunca se lanza una prueba.
//

import Foundation
import GestorModelosCore

enum SemillaCapturaServicios {
    static func aplicar(_ modo: String?, en almacen: AlmacenPrueba) {
        guard let modo else { return }
        switch modo {
        case "embeddings":
            guard let sobre = decodificar(embeddings) else { return }
            almacen.jobId = "b6d69e51"
            almacen.resultado = sobre.resultado
            almacen.fase = .listo
        case "decision":
            guard let sobre = decodificar(decision) else { return }
            almacen.jobId = "1266505c"
            almacen.resultado = sobre.resultado
            almacen.fase = .listo
        default:
            break
        }
    }

    private static func decodificar(_ texto: String) -> RespuestaPruebaModelo? {
        try? JSONDecoder().decode(RespuestaPruebaModelo.self, from: Data(texto.utf8))
    }

    private static let embeddings = """
    {"version_contrato":1,"job_id":"b6d69e51","tipo":"probar_modelo","estado":"completado",
     "resultado":{"tipo":"embeddings","accion":"benchmark","dimension":768,"vector_norm_media":1.0,
     "similitud_positiva":0.9044,"similitud_negativa":0.586,"margen":0.3184,"acierto":1.0,"casos":6,
     "batch_size":18,"tokens_entrada":195,"latencia_primera_ms":190.0,"latencia_p50_ms":185.05,
     "latencia_p95_ms":189.64,"textos_s":98.2,"tokens_s":1064.3,"repeticiones":5,
     "modelo":"embeddinggemma-2","motor":"embeddinggemma","prueba_id":"embedding-pares-v1"},
     "error":null}
    """

    private static let decision = """
    {"version_contrato":1,"job_id":"1266505c","tipo":"probar_modelo","estado":"completado",
     "resultado":{"tipo":"decision","accion":"benchmark","casos":9,"acierto":0.5556,
     "acierto_por_idioma":{"en":0.5,"es":0.6},"cobertura":0.0,"acierto_cubiertos":null,
     "abstencion":1.0,"latencia_primera_ms":2598.0,"latencia_p50_ms":38.56,"latencia_p95_ms":44.62,
     "inferencia_p50_ms":8.64,"ece":null,"brier":null,
     "motivo_sin_calibracion":"route solo devuelve la probabilidad calibrada de la etiqueta elegida, no la distribución completa",
     "repeticiones":3,"modelo":"laya-multilingual","motor":"laya-mlx","prueba_id":"decision-ruta-v1"},
     "error":null}
    """
}
#endif
