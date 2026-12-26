#if !BRIDA_SIN_CAPTURAS
// Inventario sintético exclusivo de capturas; no descarga ni carga pesos de modelos.
#if DEBUG
import Foundation
import GestorModelosCore

@MainActor
enum SemillaCapturaSFX {
    private static let json = #"""
    {
      "version_contrato": 1,
      "recursos": [
        {
          "id": "checkpoints/stable_audio_3_small_sfx.safetensors",
          "carpeta": "checkpoints",
          "motor": "comfyui",
          "nombre": "Stable Audio 3 Small-SFX",
          "archivo": "stable_audio_3_small_sfx.safetensors",
          "familia": "stable_audio_3_sfx",
          "plantillas": ["stable-audio-3-small-sfx@v1"],
          "verificado": true
        },
        {
          "id": "text_encoders/t5gemma_b_b_ul2.safetensors",
          "carpeta": "text_encoders",
          "motor": "comfyui",
          "nombre": "T5Gemma B-B UL2",
          "archivo": "t5gemma_b_b_ul2.safetensors",
          "familia": "t5gemma",
          "componente_de": [{
            "plantilla": "stable-audio-3-small-sfx@v1",
            "componente": "codificador"
          }],
          "verificado": true
        }
      ],
      "plantillas": [
        {
          "id": "stable-audio-3-small-sfx",
          "version": 1,
          "motor": "comfyui",
          "tipo": "sfx",
          "modo": "txt2sfx",
          "familias": ["stable_audio_3_sfx"],
          "modelo_recomendado": {
            "repositorio": "Comfy-Org/stable-audio-3",
            "archivo": "checkpoints/stable_audio_3_small_sfx.safetensors",
            "licencia": "Stability Community License",
            "licencia_url": "https://stability.ai/community-license-agreement",
            "terminos_previos": false,
            "registro_comercial": true,
            "limite_ingresos_anuales_usd": 1000000
          },
          "descripcion": "Fixture de captura SFX; no representa una instalación real.",
          "componentes": {
            "codificador": {
              "carpeta": "text_encoders",
              "familia": "t5gemma"
            }
          }
        }
      ],
      "motores": {
        "comfyui": {
          "instalado": true,
          "version": "fixture"
        }
      }
    }
    """#

    static func respuesta() throws -> RespuestaRecursosGenerar {
        try JSONDecoder().decode(RespuestaRecursosGenerar.self, from: Data(json.utf8))
    }

    static func aplicar(en almacen: AlmacenEstudio) -> Bool {
        guard ArgumentosCaptura.entornoDeRanura(), ArgumentosCaptura.esCaptura else { return false }
        do {
            almacen.recursos = try respuesta()
            almacen.carga = .listo
            return true
        } catch {
            almacen.carga = .error("No se pudo preparar el inventario SFX de captura.")
            return false
        }
    }
}
#endif
#endif
