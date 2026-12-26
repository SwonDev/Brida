//
//  PulidoVisualTests — nombres de presentación de motores con una única tabla,
//  capitalización de versiones, etiquetas accesibles y Actividad.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite(.estadoDePruebaPropio)
@MainActor
struct PulidoVisualTests {
    /// Salida escrita a mano para cada motor de la tabla única. Si se añade un motor a
    /// `NombreModelo.motoresConocidos` sin caso aquí, la prueba de cobertura falla.
    private static let nombresEsperados: [String: String] = [
        "omlx": "oMLX", "mtplx": "MTPLX", "mlx-serve": "MLX-Serve", "llamacpp": "llama.cpp", "qwegn": "Qwegn",
        "strata": "Strata", "sd-cpp": "stable-diffusion.cpp", "mlx-vlm": "MLX-VLM", "vllm-mlx": "vllm-mlx",
        "rapid-mlx": "Rapid-MLX", "sushi": "Sushi", "uzu": "uzu", "atomic": "Atomic Engine", "ollama": "Ollama",
        "splash": "Splash", "megakernel": "megakernel-zoo", "comfyui": "ComfyUI", "mflux": "MFLUX",
        "fastvideo": "FastVideo", "mlx-audio": "MLX-Audio", "acestep": "ACE-Step", "acemusic": "ACE Music",
        "yue": "YuE", "magenta-rt": "Magenta RealTime", "idol-sdk": "Idol",
        "trellis-silicon": "TRELLIS-Silicon", "sculta": "Sculta", "whisper-cpp": "whisper.cpp", "parakeet-mlx": "Parakeet MLX",
        "haru-mlx": "Haru", "seed-vc": "Seed-VC", "rvc": "RVC", "egemma": "EmbeddingGemma",
        "mlx-vlm-embed": "MLX-VLM Embed", "laya-mlx": "Laya",
        "magnitude": "Magnitude", "llamacpp-prism": "llama.cpp (PrismML)", "llamacpp-sherry": "llama.cpp (SherryOmni)", "nanoattention": "nanoattention",
        "llama-blood": "llama.blood",
        "transformers": "Transformers", "llama.cpp": "llama.cpp", "mlx": "MLX", "mlx-lm": "MLX-LM",
        "vllm": "vLLM", "rifemetal": "RifeMetal", "lmstudio": "LM Studio (externo)",
        "bionic": "LM Studio (externo)",
    ]

    // MARK: Motores: una tabla, todas las superficies

    @Test func tablaTieneCasoEscritoParaCadaMotorConocido() {
        #expect(Set(Self.nombresEsperados.keys) == Set(NombreModelo.motoresConocidos.keys))
        for (id, esperado) in Self.nombresEsperados {
            #expect(NombreModelo.motorPresentable(id) == esperado, "motor \(id)")
        }
    }

    @Test func cadaViaDeNombreDeMotorDevuelveLoMismoQueLaTabla() {
        for (id, esperado) in Self.nombresEsperados {
            #expect(PlanEstudio.nombreMotor(id) == esperado, "PlanEstudio \(id)")
            #expect(PresentacionEvento.motorPresentado(id) == esperado, "PresentacionEvento \(id)")
            // El Estudio muestra la función del motor, no su nombre técnico.
            #expect(NombreMotorEstudio.visible(id) == (Self.visiblesEnEstudio[id] ?? esperado),
                    "NombreMotorEstudio \(id)")
            #expect(Plan3D.motorVisible(id) == esperado, "Plan3D \(id)")
        }
    }

    private static let visiblesEnEstudio: [String: String] = [
        "idol-sdk": "Generación 3D", "seed-vc": "Conversión de voz",
        "mlx-audio": "Generación de audio", "mflux": "Imagen acelerada",
    ]

    @Test func motorConMayusculasOEspaciosSeNormaliza() {
        #expect(NombreModelo.motorPresentable("  YUE ") == "YuE")
        #expect(NombreModelo.motorPresentable("OMLX") == "oMLX")
        #expect(PresentacionEvento.motorPresentado(" mtplx") == "MTPLX")
    }

    @Test func motorVacioONuloNoTieneNombre() {
        #expect(NombreModelo.motorPresentable(nil) == nil)
        #expect(NombreModelo.motorPresentable("") == nil)
        #expect(NombreModelo.motorPresentable("   ") == nil)
        #expect(PresentacionEvento.motorPresentado(nil) == nil)
    }

    /// Motor fuera de la tabla: nunca el id crudo. Se separa por `-` y `_`, cada palabra con
    /// mayúscula inicial y las siglas conocidas (MLX, GGUF, TTS, LLM) en mayúsculas.
    @Test func motorDesconocidoSeHumanizaSinMostrarElIdCrudo() {
        #expect(NombreModelo.motorPresentable("motor-nuevo-x") == "Motor Nuevo X")
        #expect(PresentacionEvento.motorPresentado("motor-nuevo-x") == "Motor Nuevo X")
        #expect(NombreModelo.motorPresentable("gemma_gguf-tts") == "Gemma GGUF TTS")
        #expect(NombreModelo.motorPresentable("nuevo-llm-mlx") == "Nuevo LLM MLX")
    }

    @Test func laYaMlxEstaEnLaTablaYNoSeHumanizaPorCasualidad() {
        #expect(NombreModelo.motorPresentable("laya-mlx") == "Laya")
        #expect(PresentacionEvento.motorPresentado("laya-mlx") == "Laya")
    }

    // MARK: Texto libre: sustitución de motores con límites de palabra

    @Test func textoLibreSustituyeTodosLosMotoresConocidos() {
        #expect(NombreModelo.textoConMotores("comfyui, wan22") == "ComfyUI, wan22")
        #expect(NombreModelo.textoConMotores("omlx y mtplx") == "oMLX y MTPLX")
        #expect(NombreModelo.textoConMotores("mlx-serve activo y mlx listo") == "MLX-Serve activo y MLX listo")
        #expect(NombreModelo.textoConMotores("fastvideo, atomic y yue") == "FastVideo, Atomic Engine y YuE")
    }

    @Test func textoLibreNoTocaIdentificadoresQueContienenUnMotor() {
        #expect(NombreModelo.textoConMotores("haru-mlx cargado") == "Haru cargado")
        #expect(NombreModelo.textoConMotores("mlx-community/modelo") == "mlx-community/modelo")
        #expect(NombreModelo.textoConMotores("sin motores aquí") == "sin motores aquí")
        #expect(PlanEstudio.textoConNombresMotor("llamacpp-prism listo") == "llama.cpp (PrismML) listo")
    }

    // MARK: Actividad: el texto de cada evento se compone con la tabla y el catálogo

    @Test func actividadSustituyeElIdDeModeloPorSuNombreDelCatalogo() {
        let nombres = ["inkling-2-mini": "Inkling 2 Mini"]
        #expect(PresentacionEvento.detalleActividad("inkling-2-mini listo", nombres: nombres)
                == "Inkling 2 Mini listo")
    }

    @Test func actividadReconoceUnIdConOrganizacionPorSuUltimoSegmento() {
        let nombres = ["org/inkling-2-mini": "Inkling 2 Mini"]
        #expect(PresentacionEvento.detalleActividad("inkling-2-mini listo", nombres: nombres)
                == "Inkling 2 Mini listo")
    }

    @Test func actividadNoSustituyeUnIdQueSoloEsPrefijoDeOtro() {
        let nombres = ["inkling-2": "Inkling 2"]
        #expect(PresentacionEvento.detalleActividad("inkling-2-mini listo", nombres: nombres)
                == "inkling-2-mini listo")
    }

    @Test func actividadArchivoConCoincidenciaUsaElNombreDelModelo() {
        let nombres = ["wan22-14b-t2v-fp8": "Wan 2.2 14B T2V"]
        #expect(PresentacionEvento.detalleActividad("comfyui, wan22_14b_t2v_fp8.safetensors", nombres: nombres)
                == "ComfyUI, Wan 2.2 14B T2V")
    }

    /// Contrato de un archivo de pesos sin nombre presentable: dato preciso, marcado como
    /// archivo («Archivo: …») para que la vista lo pinte en mono secundario.
    @Test func actividadArchivoSinCoincidenciaSeMuestraComoArchivoSecundario() {
        let archivo = "minimax_h3_fl2va_pruned_int8_convrot.safetensors"
        let segmentos = PresentacionEvento.segmentosDetalleActividad("comfyui · \(archivo)", nombres: [:])
        #expect(segmentos == [.texto("ComfyUI · "), .archivo(archivo)])
        #expect(PresentacionEvento.detalleActividad("comfyui · \(archivo)", nombres: [:])
                == "ComfyUI · Archivo: \(archivo)")
    }

    /// Archivo de pesos y motor en el mismo texto: el nombre del motor no se toca dentro del archivo.
    @Test func actividadArchivoNoSeTroceaPorSuMotor() {
        let archivo = "wan2.2_t2v_high_noise_14B_fp8_scaled.safetensors"
        #expect(PresentacionEvento.detalleActividad("omlx carga \(archivo)", nombres: [:])
                == "oMLX carga Archivo: \(archivo)")
    }

    @Test func actividadMotorYModeloEnElMismoDetalle() {
        let nombres = ["inkling-2-mini": "Inkling 2 Mini"]
        #expect(PresentacionEvento.detalleActividad("mtplx, inkling-2-mini", nombres: nombres)
                == "MTPLX, Inkling 2 Mini")
    }

    // MARK: Etiquetas de accesibilidad: el motor con su nombre de presentación

    @Test func etiquetaDelRegistroUsaElNombreDePresentacion() {
        #expect(RegistroOperacionVista.etiquetaAccesible(motor: "llamacpp") == "Registro de la operación de llama.cpp")
        #expect(RegistroOperacionVista.etiquetaAccesible(motor: nil)
                == "Registro de la operación de paquete sin dato")
    }

    @Test func etiquetasDeLaCurvaUsanElNombreDePresentacion() {
        #expect(EtiquetaCurva.punto(motor: "mtplx", tokens: 4096) == "MTPLX, 4096 tokens")
        #expect(EtiquetaCurva.leyenda(motor: "fastvideo") == "Motor FastVideo")
    }

    // MARK: Rótulo de menús: «Título: valor» como el resto de menús

    @Test func menuFiltradoConservaElPrefijoDeSuTitulo() {
        #expect(MenuBrida<String>.etiquetaBoton(titulo: "Modelo", actual: "volume…o-00000", mostrarEtiqueta: true)
                == "Modelo: volume…o-00000")
    }

    @Test func menuSinEtiquetaMuestraSoloElValor() {
        #expect(MenuBrida<String>.etiquetaBoton(titulo: "Modelo", actual: "Todos", mostrarEtiqueta: false) == "Todos")
    }

    // MARK: Avisos del vigilante: mismos nombres que el detalle

    @Test func avisoConIdDeModeloUsaSuNombreDelCatalogo() {
        let nombres = ["inkling-2-mini": "Inkling 2 Mini"]
        #expect(PresentacionEvento.textoPlano(PresentacionEvento.segmentosAviso(
            "Comparativa de motores de inkling-2-mini…", nombres: nombres))
                == "Comparativa de motores de Inkling 2 Mini…")
        #expect(PresentacionEvento.textoPlano(PresentacionEvento.segmentosAviso(
            "inkling-2-mini: cargó en 63 s y generó 48 tokens", nombres: nombres))
                == "Inkling 2 Mini: cargó en 63 s y generó 48 tokens")
    }

    @Test func avisoConArchivoSinNombreMuestraElArchivoComoDatoPreciso() {
        let archivo = "minimax_h3_fl2va_pruned_int8_convrot.safetensors"
        #expect(PresentacionEvento.segmentosAviso("Pesos en uso: \(archivo)", nombres: [:])
                == [.texto("Pesos en uso: "), .archivo(archivo)])
    }

    @Test func avisoBloqueadoSigueLaFormaDeLaTabla() {
        #expect(PresentacionEvento.textoPlano(PresentacionEvento.segmentosAviso(
            "bloqueado por fallo (llamacpp b12832)", nombres: [:]))
                == "Bloqueado por el fabricante (llama.cpp b12832)")
    }

    // MARK: Perfiles: presets, origen de los valores y parámetros no admitidos

    @Test func presetsConMayusculaInicialYAcentoDeCodigo() {
        #expect(PresentacionPerfiles.preset("preciso") == "Preciso")
        #expect(PresentacionPerfiles.preset("creativo") == "Creativo")
        #expect(PresentacionPerfiles.preset("codigo") == "Código")
        #expect(PresentacionPerfiles.preset("equilibrado") == "Equilibrado")
        #expect(PresentacionPerfiles.preset("personal") == "Personal")
    }

    @Test func origenDeLosValoresConcuerdaConLaCabecera() {
        #expect(PresentacionPerfiles.valores(origen: "recomendado") == "valores de partida")
        #expect(PresentacionPerfiles.valores(origen: "medido") == "valores medidos")
        #expect(PresentacionPerfiles.valores(origen: "editado") == "valores editados")
        #expect(PresentacionPerfiles.valores(origen: "preciso") == "valores del preajuste Preciso")
    }

    @Test func motorQueNoAdmiteNadaSeResumeEnUnaSolaLinea() {
        #expect(PresentacionPerfiles.lineaNoAdmite(topK: false, minP: false, repeticion: false,
                                                  semilla: false, penalizaciones: false)
                == "Este motor no admite: top-k, min-p, repetición, semilla, penalizaciones")
    }

    @Test func motorQueAdmiteParteSoloNombraLoQueNoAdmite() {
        #expect(PresentacionPerfiles.lineaNoAdmite(topK: true, minP: false, repeticion: true,
                                                  semilla: false, penalizaciones: true)
                == "Este motor no admite: min-p, semilla")
    }

    @Test func motorQueAdmiteTodoNoTieneAviso() {
        #expect(PresentacionPerfiles.lineaNoAdmite(topK: true, minP: true, repeticion: true,
                                                  semilla: true, penalizaciones: true) == nil)
    }

    // MARK: Ficha, Recomendados, Música y Capacidad: texto compuesto con su motor presentado

    @Test func fichaPresentaElMotorDelBenchmarkYDeLaMedicion() {
        #expect(FichaModelo.textoBenchmarkPublicado(motor: "laya-mlx", fecha: "23/11/26")
                == "Benchmark publicado · Laya · 23/11/26")
        #expect(FichaModelo.textoBenchmarkPublicado(motor: "mtplx", fecha: "23/11/26")
                == "Benchmark publicado · MTPLX · 23/11/26")
        #expect(FichaModelo.textoMedicion(motor: "motor-nuevo-x", fecha: "1/12/26") == "Motor Nuevo X · 1/12/26")
    }

    @Test func recomendadoMuestraElMotorPresentadoEnSuDetalle() throws {
        let json = #"""
        {"repo":"org/modelo","formato":"GGUF","vision":false,"motor":"laya-mlx","bytes":1024,
         "cuantizacion":null,"parametros":null,"licencia":null,
         "contexto":4096,"memoria_gib":1,"tok_s":80,"descargas":10,"motivo":"cabe",
         "puntuacion":0.8,"senales":[]}
        """#
        let candidato = try JSONDecoder().decode(CandidatoRecomendacion.self, from: Data(json.utf8))
        let detalle = VistaRecomendados.detalle(candidato, tokS: candidato.tokS, verMotor: false, verRendimiento: true)
        #expect(detalle.contains("Laya"))
        #expect(!detalle.contains("laya-mlx"))
    }

    @Test func laCapacidadNombraElMotorSinIdCrudo() {
        #expect(PanelCapacidad.lineaMotorKV(motor: "mtplx", kv: "KV en uso: sin dato")
                == "MTPLX · KV en uso: sin dato")
        #expect(PanelCapacidad.lineaMotorKV(motor: nil, kv: "KV en uso: sin dato")
                == "Motor sin dato · KV en uso: sin dato")
    }

    @Test func tooltipsDeMotorUsanElNombrePresentado() {
        #expect(PresentacionEvento.motorPresentado("laya-mlx") == "Laya")
        #expect(PresentacionEvento.motorPresentado("mlx-vlm") == "MLX-VLM")
        #expect(PresentacionEvento.motorPresentado(nil) == nil)
    }
}
