#if !BRIDA_SIN_CAPTURAS
//
//  SemillaCapturaSimilares.swift — estados forzados para capturas
//
//  Datos de fixtures REALES de `imagenes-similares` (mismo JSON que
//  `Tests/GestorModelosTests/Fixtures/imagenes_similares_*_ok.json`: ids, rutas
//  y consultas del volumen de datos). Solo se aplican con
//  `--similares=listo|aplazado|error`; nunca lanzan nada, nunca tocan el
//  backend y nunca lo sustituyen en uso normal. Las capturas muestran el
//  distintivo de demostración automáticamente por `--similares`.
//

import Foundation
import GestorModelosCore

enum SemillaCapturaSimilares {
    static var modo: String? {
        guard ArgumentosCaptura.esCaptura else { return nil }
        guard let valor = ArgumentosCaptura.valor("similares")?.lowercased() else { return nil }
        return ["listo", "aplazado", "error"].contains(valor) ? valor : nil
    }

    /// Aplica el estado forzado al store (sin llamada al backend).
    static func aplicar(_ store: BusquedaSimilares) {
        guard let modo = modo else { return }
        switch modo {
        case "listo":
            let json = store.ambitosActuales.contains("catalogo") ? Self.catalogo : Self.generaciones
            store.fijarResultadoSemilla(json: json)
        case "aplazado":
            store.fijarAplazadoSemilla(motivo: "la búsqueda por significado (127.0.0.1:8737) no responde")
        case "error":
            store.fijarErrorSemilla(mensaje: "texto debe ser un texto")
        default:
            break
        }
    }

    private static let generaciones = """
    {"version_contrato": 1, "estado": "ok", "consulta": {"texto": "un faro sobre el mar"}, "resultados": [{"ambito": "generaciones", "ruta": "/volumen-simulado/AI/generaciones/imagen/2026-11-24/3db6209c/salida.png", "clave": null, "job_id": "3db6209c", "tipo": "imagen", "similitud": 0.7706}, {"ambito": "generaciones", "ruta": "/volumen-simulado/AI/generaciones/imagen/2026-11-25/4daf6812/salida_00001_.png", "clave": null, "job_id": "4daf6812", "tipo": "imagen", "similitud": 0.7677}, {"ambito": "generaciones", "ruta": "/volumen-simulado/AI/generaciones/imagen/2026-11-24/2140e3b8/salida.png", "clave": null, "job_id": "2140e3b8", "tipo": "imagen", "similitud": 0.7668}], "indexadas": 969, "nuevas": 0, "pendientes": 0, "dimensiones": 256, "modelo": "embeddinggemma-2", "red": {"usa": false, "local": "http://127.0.0.1:8737"}, "lee_llavero": false, "error": null}
    """

    private static let catalogo = """
    {"version_contrato": 1, "estado": "ok", "consulta": {"clave": "00256234c1086b80d666836eda273f33d292039b57ae38528867ef64fcfee0fc"}, "resultados": [{"ambito": "catalogo", "ruta": "/volumen-simulado/AI/cache/brida-miniaturas/80a7997371a609a3668b435106351f24797cd607476fb7e5df598c976d91f1d3", "clave": "80a7997371a609a3668b435106351f24797cd607476fb7e5df598c976d91f1d3", "job_id": null, "tipo": null, "similitud": 0.8859}, {"ambito": "catalogo", "ruta": "/volumen-simulado/AI/cache/brida-miniaturas/58765240ec0c97a930d3811e4ee0db6b11858a3e24cdd343fbec4cda77e49f02", "clave": "58765240ec0c97a930d3811e4ee0db6b11858a3e24cdd343fbec4cda77e49f02", "job_id": null, "tipo": null, "similitud": 0.8675}, {"ambito": "catalogo", "ruta": "/volumen-simulado/AI/cache/brida-miniaturas/0746c982343a430c1aa52d80d6b365844f5132882e8c9aae1d02fbdabd0db968", "clave": "0746c982343a430c1aa52d80d6b365844f5132882e8c9aae1d02fbdabd0db968", "job_id": null, "tipo": null, "similitud": 0.8658}], "indexadas": 969, "nuevas": 0, "pendientes": 0, "dimensiones": 256, "modelo": "embeddinggemma-2", "red": {"usa": false, "local": "http://127.0.0.1:8737"}, "lee_llavero": false, "error": null}
    """
}
#endif
