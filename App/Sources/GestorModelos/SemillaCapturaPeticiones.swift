#if !BRIDA_SIN_CAPTURAS
//
//  SemillaCapturaPeticiones.swift — peticiones activas para capturas
//
//  Una petición en curso solo existe mientras un modelo responde; para capturar
//  Actividad › Peticiones con motor y modelo sin depender de que haya una activa,
//  `--peticiones=b5` aplica una petición sintética PROVISIONAL. Solo lectura: no
//  lanza nada ni toca el backend. Las capturas que la usan se etiquetan.
//

import Foundation
import GestorModelosCore

enum SemillaCapturaPeticiones {
    static func peticiones(_ modo: String?) -> [PeticionActiva]? {
        guard modo == "b5" else { return nil }
        let sobre = #"{"version_contrato": 1, "error": null, "peticiones": [{"id": "b5-peticion-1", "modelo": "inkling-2-mini", "motor": "llamacpp", "instancia": "omp", "stream": true, "inicio": 1795520380.5, "fase": "prefill", "bytes_peticion": 414501, "trozos": 1, "ttft_s": null, "transcurrido_s": 0.6, "prompt_tokens_estimados": 125606, "prefill_pct_estimado": 1, "prefill_fuente": "barrido de prefill en frío (sin caché: cota baja)"}]}"#
        return try? JSONDecoder().decode(RespuestaPeticiones.self, from: Data(sobre.utf8)).peticiones
    }
}
#endif
