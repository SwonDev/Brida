#if !BRIDA_SIN_CAPTURAS
// Inventario sintético exclusivo de capturas; no descarga ni carga pesos de modelos.
#if DEBUG
import Foundation
import GestorModelosCore

@MainActor
enum SemillaCapturaAudioTexto {
    private static let json = #"""
    {
      "version_contrato": 1,
      "recursos": [
        {
          "id": "checkpoints/stable_audio_3_small_sfx.safetensors",
          "carpeta": "checkpoints",
          "motor": "comfyui",
          "nombre": "Stable Audio 3 Small",
          "archivo": "stable_audio_3_small_sfx.safetensors",
          "familia": "stable_audio_3_sfx",
          "plantillas": [
            "stable-audio-3-small-audio@v1",
            "stable-audio-3-small-audio-transform@v1"
          ],
          "verificado": true
        },
        {
          "id": "text_encoders/t5gemma_b_b_ul2.safetensors",
          "carpeta": "text_encoders",
          "motor": "comfyui",
          "nombre": "T5Gemma B-B UL2",
          "archivo": "t5gemma_b_b_ul2.safetensors",
          "familia": "t5gemma",
          "componente_de": [
            {"plantilla": "stable-audio-3-small-audio@v1", "componente": "codificador"},
            {"plantilla": "stable-audio-3-small-audio-transform@v1", "componente": "codificador"}
          ],
          "verificado": true
        }
      ],
      "plantillas": [
        {
          "id": "stable-audio-3-small-audio",
          "version": 1,
          "motor": "comfyui",
          "tipo": "audio",
          "modo": "txt2audio",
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
          "descripcion": "Fixture de captura de audio; no representa una instalación real.",
          "descripcion_en": "Audio capture fixture; it does not represent a real installation.",
          "descripcion_zh": "音频截图测试数据，不代表真实安装。",
          "requiere_modelo": true,
          "requiere_prompt": true,
          "componentes": {
            "codificador": {
              "carpeta": "text_encoders",
              "familia": "t5gemma"
            }
          },
          "entradas_requeridas": [],
          "parametros": {
            "duracion": {"tipo": "real", "min": 1, "max": 120, "defecto": 8.0},
            "pasos": {"tipo": "entero", "min": 1, "max": 30, "defecto": 8},
            "seed": {"tipo": "semilla"}
          }
        },
        {
          "id": "stable-audio-3-small-audio-transform",
          "version": 1,
          "motor": "comfyui",
          "tipo": "audio",
          "modo": "audio2audio",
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
          "descripcion": "Fixture de captura de transformación de audio; no representa una instalación real.",
          "descripcion_en": "Audio transformation capture fixture; it does not represent a real installation.",
          "descripcion_zh": "音频转换截图测试数据，不代表真实安装。",
          "requiere_modelo": true,
          "requiere_prompt": true,
          "componentes": {
            "codificador": {
              "carpeta": "text_encoders",
              "familia": "t5gemma"
            }
          },
          "entradas_requeridas": ["audio"],
          "parametros": {
            "duracion": {"tipo": "real", "min": 1, "max": 120, "defecto": 8.0},
            "pasos": {"tipo": "entero", "min": 1, "max": 30, "defecto": 8},
            "denoise": {"tipo": "real", "min": 0.05, "max": 1.0, "defecto": 0.6},
            "seed": {"tipo": "semilla"}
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
            almacen.carga = .error("No se pudo preparar el inventario de audio de captura.")
            return false
        }
    }
}

/// Inventario sintético de LLM locales para las capturas de la modalidad Texto.
enum SemillaCapturaTexto {
    static let textoMuestra = """
    Aquí tienes tres ideas para ahorrar batería en un portátil:
    1. Baja el brillo de la pantalla y activa el modo oscuro.
    2. Cierra las aplicaciones que no estés usando en segundo plano.
    3. Limita el rendimiento máximo del procesador cuando trabajes con batería.
    """

    private static let jsonModelos = #"""
    [
      {
        "ident": "qwen3-8b-4bit",
        "nombre": "Qwen3 8B 4-bit",
        "motor": "mlx-serve",
        "motores": ["mlx-serve", "mtplx"],
        "puerto": 8080,
        "cargado": true,
        "en_vuelo": 0,
        "instalado": true,
        "vision": false,
        "contexto": 32768,
        "pesos_gib": 4.5
      },
      {
        "ident": "llama-3.1-8b-q4",
        "nombre": "Llama 3.1 8B Q4",
        "motor": "llamacpp",
        "motores": ["llamacpp"],
        "puerto": 8081,
        "cargado": false,
        "en_vuelo": 0,
        "instalado": true,
        "vision": false,
        "contexto": 8192,
        "pesos_gib": 4.9
      }
    ]
    """#

    static func modelos() -> [ModeloTextoLocal] {
        do {
            return try JSONDecoder().decode([ModeloTextoLocal].self, from: Data(jsonModelos.utf8))
        } catch {
            return []
        }
    }

    static func parametros() -> [String: ReglaParametroTexto] {
        [
            "temperatura": ReglaParametroTexto(min: 0, max: 2, defecto: 0.7, paso: 0.1, tipo: "real"),
            "top_p": ReglaParametroTexto(min: 0, max: 1, defecto: 0.95, paso: 0.05, tipo: "real"),
            "max_tokens": ReglaParametroTexto(min: 1, max: 4096, defecto: 512, paso: 1, tipo: "entero"),
        ]
    }
}
#endif
#endif
