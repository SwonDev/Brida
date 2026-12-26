#if !BRIDA_SIN_CAPTURAS
//
//  SemillaCapturaDescargas.swift — cola de descargas de ejemplo SOLO para capturas
//
//  Con `--descargas-semilla=real` la cola se llena con seis trabajos de muestra
//  (repos públicos reales, estados distintos) en lugar de leer `modelos-control`;
//  con `--descargas-semilla=vacia`, sin ninguno (estado vacío).
//  Sin ese argumento no hace nada: la app normal nunca usa esta semilla.
//

import Foundation
import GestorModelosCore

enum SemillaCapturaDescargas {
    static func activa(en argumentos: [String] = CommandLine.arguments) -> Bool {
        ArgumentosCaptura.valor("descargas-semilla", en: argumentos) != nil
    }

    /// Cola de muestra y velocidad de la fila en curso. `nil` fuera de capturas.
    static func cola(en argumentos: [String] = CommandLine.arguments) -> (filas: [Descarga], velocidades: [String: Double])? {
        guard activa(en: argumentos) else { return nil }
        // Medición de rendimiento: `--descargas-n=<n>` genera n trabajos pausados.
        if let n = ArgumentosCaptura.valor("descargas-n", en: argumentos).flatMap(Int.init), n > 0 {
            let entradas = (1...n).map {
                "{\"id\":\"d\($0)\",\"entrada\":\"hf:volumen/m\($0)\",\"resumen\":\"modelo-\($0)\",\"estado\":\"pausada\",\"mensaje\":\"pausada\",\"bytes_total\":1000,\"bytes_hechos\":500,\"creado\":1795880000,\"actualizado\":1795880000,\"pausable\":true}"
            }.joined(separator: ",")
            guard let generadas = try? JSONDecoder().decode([Descarga].self, from: Data("[\(entradas)]".utf8)) else { return nil }
            return (generadas, [:])
        }
        if ArgumentosCaptura.valor("descargas-semilla", en: argumentos) == "vacia" { return ([], [:]) }
        guard let filas = try? JSONDecoder().decode([Descarga].self, from: Data(json.utf8)) else { return nil }
        return (filas, ["c1a0e4f2": 52.0 * 1_048_576])
    }

    private static let json = """
    [
      {"id":"c1a0e4f2","entrada":"hf:Qwen/Qwen3-8B-GGUF","resumen":"Qwen/Qwen3-8B-GGUF","estado":"descargando",
       "mensaje":"descargando tramos","bytes_total":5368709120,"bytes_hechos":3435973836,
       "creado":1795880000,"actualizado":1795889000,"pausable":true,
       "archivos":[{"nombre":"Qwen3-8B-Q4_K_M.gguf","bytes_total":5368709120,"bytes_hechos":3435973836,
                    "sha256_esperado":null,"sha256_verificado":false,"reanudable":true,"trozo_bytes":8388608,"transferencia":"rangos"}]},
      {"id":"b48e2a10","entrada":"hf:bartowski/Llama-3.2-3B-Instruct-GGUF","resumen":"bartowski/Llama-3.2-3B-Instruct-GGUF",
       "estado":"pausada","mensaje":"pausada; los tramos descargados se conservan","bytes_total":2147483648,
       "bytes_hechos":1181116006,"creado":1795879000,"actualizado":1795888000,"pausable":true},
      {"id":"d7b9031e","entrada":"civitai:4384","resumen":"DreamShaper XL","estado":"descargando",
       "mensaje":"descargando","bytes_total":2254857830,"bytes_hechos":771751936,
       "creado":1795878000,"actualizado":1795888500,"pausable":false,
       "motivo_no_pausable":"Civitai no admite pausar una descarga en curso"},
      {"id":"e93f6c07","entrada":"hf:unsloth/gemma-3-4b-it-GGUF","resumen":"unsloth/gemma-3-4b-it-GGUF",
       "estado":"en cola","mensaje":"en cola","bytes_total":null,"bytes_hechos":0,
       "creado":1795877000,"actualizado":1795877000,"pausable":false,
       "motivo_no_pausable":"Solo se puede pausar una descarga que esté descargando"},
      {"id":"4a2fd918","entrada":"hf:mlx-community/Qwen2.5-VL-7B-Instruct-4bit","resumen":"mlx-community/Qwen2.5-VL-7B-Instruct-4bit",
       "estado":"fallido","mensaje":"Hugging Face no encuentra lo pedido (404)","bytes_total":null,"bytes_hechos":0,
       "creado":1795876000,"actualizado":1795876500,"pausable":false,
       "motivo_no_pausable":"Solo se puede pausar una descarga que esté descargando"},
      {"id":"7f10c3ab","entrada":"hf:mlx-community/whisper-large-v3-turbo","resumen":"mlx-community/whisper-large-v3-turbo",
       "estado":"hecho","mensaje":"completada y verificada","bytes_total":1620000000,"bytes_hechos":1620000000,
       "creado":1795870000,"actualizado":1795871000,"pausable":false,
       "motivo_no_pausable":"Solo se puede pausar una descarga que esté descargando"}
    ]
    """
}
#endif
