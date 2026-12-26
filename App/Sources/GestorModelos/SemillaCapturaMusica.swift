#if !BRIDA_SIN_CAPTURAS
//
//  SemillaCapturaMusica.swift — métricas de fixture para las capturas de Música
//
//  Solo con `--estudio=musica-resultado`. El WAV es una muestra sintética
//  inyectada por `--audioFixture`, nunca una salida de Brida.
//

import Foundation
import GestorModelosCore

enum SemillaCapturaMusica {
    static let metricas: MetricasGenerar? = try? JSONDecoder().decode(
        MetricasGenerar.self, from: Data(metricasJSON.utf8))

    private static let metricasJSON = """
    {"tipo":"musica","duracion_s":56.5,"arranque_s":1.4,"carga_s":14.5,
     "generacion_s":41.9,"pasos":30,"duracion_audio_s":20.1,"factor_tiempo_real":0.48,
     "muestreo_hz":44100,"memoria_pico_gib":16.2,"bytes":3536642,
     "motor":"mlx-audio","motor_version":"0.6.8"}
    """
}
#endif
