//
//  EstudioDisponibilidadTests.swift — regresión del Estudio
//
//  Las pestañas deben anunciar disponibilidad según lo que publica el backend,
//  no según una lista escrita a mano. El fixture es la salida real de
//  `modelos-control generar-recursos --json` en este Mac.
//

import Foundation
import Testing
@testable import GestorModelos
@testable import GestorModelosCore

@Suite("Estudio · disponibilidad real por modalidad", .estadoDePruebaPropio)
struct EstudioDisponibilidadTests {
    private func recursosReales() throws -> RespuestaRecursosGenerar {
        let url = try #require(Bundle.module.url(forResource: "estudio_recursos_reales",
                                                 withExtension: "json"))
        let datos = try Data(contentsOf: url)
        return try JSONDecoder().decode(RespuestaRecursosGenerar.self, from: datos)
    }

    private func recursosWanCuantizados(q4Cabe: Bool, q5Cabe: Bool = false) throws -> RespuestaRecursosGenerar {
        let url = try #require(Bundle.module.url(forResource: "estudio_recursos_reales",
                                                 withExtension: "json"))
        var raiz = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        var inventario = try #require(raiz["recursos"] as? [[String: Any]])
        let sufijo = "GingerLabsPlatform/GingerLabs-Wan2.2-T2V-A14B"
        let variantes: [(String, String, String, Int, Bool)] = [
            ("HighNoise/GingerLabs_Wan2.2_T2V_A14B_High_Q5_K_M.gguf", "wan22_t2v_alto", "q5_k_m", 10_790_416_896, q5Cabe),
            ("HighNoise/GingerLabs_Wan2.2_T2V_A14B_High_Q4_K_M.gguf", "wan22_t2v_alto", "q4_k_m", 9_650_090_496, q4Cabe),
            ("LowNoise/GingerLabs_Wan2.2_T2V_A14B_Low_Q5_K_M.gguf", "wan22_t2v_bajo", "q5_k_m", 10_790_416_896, q5Cabe),
            ("LowNoise/GingerLabs_Wan2.2_T2V_A14B_Low_Q4_K_M.gguf", "wan22_t2v_bajo", "q4_k_m", 9_650_090_496, q4Cabe)
        ]
        for (indice, variante) in variantes.enumerated() {
            let (archivo, familia, cuantizacion, bytes, cabe) = variante
            let id = "diffusion_models/huggingface/\(sufijo)/\(archivo)"
            let esModelo = familia.hasSuffix("_alto")
            var recurso: [String: Any] = [
                "id": id,
                "carpeta": "diffusion_models",
                "motor": "comfyui",
                "nombre": archivo,
                "archivo": archivo,
                "bytes": bytes,
                "sha256": String(repeating: String(indice + 1), count: 64),
                "cuantizacion": cuantizacion,
                "familia": familia,
                "verificado": true,
                "plantillas": esModelo ? ["wan22-14b-t2v@v1"] : [],
                "componente_de": esModelo ? [] : [["plantilla": "wan22-14b-t2v@v1", "componente": "modelo_bajo"]]
            ]
            if esModelo {
                recurso["requisitos"] = ["cabe_ahora": cabe,
                                          "memoria_estimada_bytes": cabe ? 62_000_000_000 : 70_000_000_000]
            }
            inventario.append(recurso)
        }
        raiz["recursos"] = inventario
        return try JSONDecoder().decode(RespuestaRecursosGenerar.self, from: JSONSerialization.data(withJSONObject: raiz))
    }

    @Test("El inventario real publica los cinco motores y las cinco modalidades previas a SFX")
    func cincoModalidades() throws {
        let recursos = try recursosReales()
        #expect(recursos.error == .ninguno)
        for motor in ["comfyui", "mflux", "mlx-audio", "seed-vc", "idol-sdk"] {
            #expect(recursos.motores[motor]?.instalado == true, "motor \(motor)")
        }
        for modalidad in [ModalidadEstudio.imagen, .video, .voz, .musica, .tresD] {
            #expect(ModalidadEstudio.disponibilidad(modalidad, en: recursos) == .disponible,
                    "\(modalidad.titulo) debe estar disponible con datos reales")
        }
    }

    private func recursosAudio(plantillaPresente: Bool, comfyuiInstalado: Bool) throws -> RespuestaRecursosGenerar {
        try recursosConPlantilla(plantillaPresente: plantillaPresente, comfyuiInstalado: comfyuiInstalado,
                                 id: "stable-audio-3-small-audio", tipo: "audio", modo: "txt2audio")
    }

    private func recursosSFX(plantillaPresente: Bool, comfyuiInstalado: Bool) throws -> RespuestaRecursosGenerar {
        try recursosConPlantilla(plantillaPresente: plantillaPresente, comfyuiInstalado: comfyuiInstalado,
                                 id: "stable-audio-3-small-sfx", tipo: "sfx", modo: "txt2sfx")
    }

    private func recursosConPlantilla(plantillaPresente: Bool, comfyuiInstalado: Bool,
                                      id: String, tipo: String, modo: String) throws -> RespuestaRecursosGenerar {
        let url = try #require(Bundle.module.url(forResource: "estudio_recursos_reales", withExtension: "json"))
        var raiz = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        if plantillaPresente {
            var plantillas = try #require(raiz["plantillas"] as? [[String: Any]])
            plantillas.append([
                "id": id, "version": 1, "motor": "comfyui",
                "tipo": tipo, "modo": modo, "familias": ["stable_audio_3_sfx"],
                "requiere_modelo": true, "requiere_prompt": true
            ])
            raiz["plantillas"] = plantillas
        }
        var motores = try #require(raiz["motores"] as? [String: [String: Any]])
        var comfyui = try #require(motores["comfyui"])
        comfyui["instalado"] = comfyuiInstalado
        motores["comfyui"] = comfyui
        raiz["motores"] = motores
        let datos = try JSONSerialization.data(withJSONObject: raiz)
        return try JSONDecoder().decode(RespuestaRecursosGenerar.self, from: datos)
    }

    @Test("Audio solo está disponible con una plantilla de audio y ComfyUI instalado")
    func disponibilidadAudio() throws {
        #expect(ModalidadEstudio.disponibilidad(
            .audio, en: try recursosAudio(plantillaPresente: true, comfyuiInstalado: true)) == .disponible)
        #expect(ModalidadEstudio.disponibilidad(
            .audio, en: try recursosAudio(plantillaPresente: false, comfyuiInstalado: true)) == .sinMotor)
        #expect(ModalidadEstudio.disponibilidad(
            .audio, en: try recursosAudio(plantillaPresente: true, comfyuiInstalado: false)) == .sinMotor)
    }

    /// Los recursos del Estudio solo cuentan motores de generación: ninguno de los nueve de un Mac real escribe texto.
    @Test("Texto está disponible si hay un modelo de conversación instalado, digan lo que digan los recursos de generación")
    func disponibilidadTexto() throws {
        let recursos = try recursosReales()
        #expect(Set(recursos.motores.keys).isDisjoint(with: ModalidadEstudio.motoresTexto))
        #expect(ModalidadEstudio.disponibilidad(.texto, en: recursos, hayTexto: true) == .disponible)
        #expect(ModalidadEstudio.disponibilidad(.texto, en: recursos, hayTexto: false) == .sinMotor)
        #expect(ModalidadEstudio.disponibilidad(.texto, en: recursos) == .sinDato, "aún no se ha leído el Inventario")
        #expect(ModalidadEstudio.motoresTexto.contains("llamacpp"))
        #expect(ModalidadEstudio.motoresTexto.contains("omlx"))
        #expect(!ModalidadEstudio.motoresTexto.contains("comfyui"))
    }

    @Test("Audio y Texto se nombran y se resuelven por su clave")
    func nombreVisibleAudioTexto() {
        #expect(NombreTipoEstudio.visible(.audio) == "Ambientes")
        #expect(ModalidadEstudio.audio.titulo == "Ambientes")
        #expect(ModalidadEstudio.texto.titulo == "Texto")
        #expect(ModalidadEstudio(rawValue: "audio") == .audio)
        #expect(ModalidadEstudio(rawValue: "texto") == .texto)
        #expect(ModalidadEstudio.audio.tiposPublicados == [.audio])
        #expect(ModalidadEstudio.texto.tiposPublicados.isEmpty)
    }

    @Test("Los fixtures de captura de audio y texto describen metadatos y no cargan pesos")
    func fixtureCapturaAudioTexto() throws {
        let recursos = try SemillaCapturaAudioTexto.respuesta()
        #expect(recursos.motores["comfyui"]?.instalado == true)
        #expect(recursos.recursos.filter { $0.familia == "stable_audio_3_sfx" }.count == 1)
        #expect(recursos.recursos.filter { $0.familia == "t5gemma" }.count == 1)
        #expect(recursos.plantillas.contains { $0.tipo == .audio && $0.modo == .txt2audio })
        #expect(recursos.plantillas.contains { $0.tipo == .audio && $0.modo == .audio2audio })
        #expect(recursos.plantillas.compactMap(\.modeloRecomendado).allSatisfy { $0.registroComercial == true })
        let modelos = SemillaCapturaTexto.modelos()
        #expect(modelos.count == 2)
        #expect(modelos.first?.cargado == true)
        #expect(modelos.allSatisfy { $0.instalado })
        #expect(SemillaCapturaTexto.parametros()["temperatura"]?.defecto == 0.7)
    }

    @Test("SFX solo está disponible con una plantilla SFX y ComfyUI instalado")
    func disponibilidadSFX() throws {
        #expect(ModalidadEstudio.disponibilidad(
            .sfx, en: try recursosSFX(plantillaPresente: true, comfyuiInstalado: true)) == .disponible)
        #expect(ModalidadEstudio.disponibilidad(
            .sfx, en: try recursosSFX(plantillaPresente: false, comfyuiInstalado: true)) == .sinMotor)
        #expect(ModalidadEstudio.disponibilidad(
            .sfx, en: try recursosSFX(plantillaPresente: true, comfyuiInstalado: false)) == .sinMotor)
    }

    @Test("Sin lectura del backend se dice «sin dato», nunca «sin motor instalado»; la voz del Mac no la necesita")
    func sinDato() {
        #expect(ModalidadEstudio.disponibilidad(.voz, en: nil) == .disponible)
        for modalidad in ModalidadEstudio.allCases where modalidad != .voz {
            let estado = ModalidadEstudio.disponibilidad(modalidad, en: nil)
            #expect(estado == .sinDato)
            #expect(estado.textoAccesible == "sin dato")
            #expect(!estado.activa)
        }
    }

    @Test("Si no queda ningún motor instalado, todas las pestañas lo anuncian salvo Voz, que tiene las de macOS")
    func sinMotores() throws {
        let url = try #require(Bundle.module.url(forResource: "estudio_recursos_reales",
                                                 withExtension: "json"))
        var objeto = try JSONSerialization.jsonObject(with: try Data(contentsOf: url)) as! [String: Any]
        var motores = objeto["motores"] as! [String: [String: Any]]
        for clave in motores.keys { motores[clave]?["instalado"] = false }
        objeto["motores"] = motores
        let recursos = try JSONDecoder().decode(
            RespuestaRecursosGenerar.self, from: try JSONSerialization.data(withJSONObject: objeto))
        #expect(ModalidadEstudio.disponibilidad(.voz, en: recursos) == .disponible)
        for modalidad in ModalidadEstudio.allCases where modalidad != .voz {
            #expect(ModalidadEstudio.disponibilidad(modalidad, en: recursos, hayTexto: false) == .sinMotor,
                    "\(modalidad.titulo)")
            #expect(ModalidadEstudio.disponibilidad(modalidad, en: recursos, hayTexto: false).textoAccesible
                    == "sin motor instalado")
        }
    }

    @Test("El vídeo ofrece todos los modelos publicados, no solo MiniMax H3")
    func modelosVideoReales() throws {
        let recursos = try recursosReales()
        let modelos = PlanEstudio.modelosVideo(recursos, modo: .txt2vid).map(\.id)
        #expect(modelos.contains { $0.contains("wan2.2_ti2v_5B") })
        #expect(modelos.contains { $0.contains("wan2.2_t2v_high_noise_14B") })
        #expect(modelos.contains { $0.contains("minimax_h3_fl2va") })
    }

    @Test("Los componentes siguen las claves de la plantilla: Wan usa vae, MiniMax H3 usa vae_video y vae_audio")
    func componentesPorPlantilla() throws {
        let recursos = try recursosReales()
        let wan = try #require(recursos.plantillas.first { $0.id == "wan22-5b-t2v" })
        let componentesWan = try #require(PlanEstudio.componentesVideo(
            plantilla: wan, en: recursos, elegidos: [:]))
        #expect(componentesWan.codificador != nil)
        #expect(componentesWan.vae != nil)
        #expect(componentesWan.vaeVideo == nil)
        #expect(componentesWan.vaeAudio == nil)
        let h3 = try #require(recursos.plantillas.first { $0.id == "h3-t2v" })
        let componentesH3 = try #require(PlanEstudio.componentesVideo(
            plantilla: h3, en: recursos, elegidos: [:]))
        #expect(componentesH3.codificador != nil)
        #expect(componentesH3.vaeVideo != nil)
        #expect(componentesH3.vaeAudio != nil)
        #expect(componentesH3.vae == nil)
    }

    @Test("El preflight elige Q4 si Q5 no cabe y empareja ambos expertos por cuantización")
    func varianteWanQueCabeYPareja() throws {
        let recursos = try recursosWanCuantizados(q4Cabe: true)
        let modelo = try #require(PlanEstudio.modelosVideo(recursos, modo: .txt2vid)
            .first { $0.familia == "wan22_t2v_alto" })
        #expect(modelo.cuantizacion == "q4_k_m")
        #expect(modelo.requisitos?.cabeAhora == true)

        let plantilla = try #require(recursos.plantilla("wan22-14b-t2v@v1"))
        let componentes = try #require(PlanEstudio.componentesVideo(
            plantilla: plantilla, en: recursos, elegidos: [:], modelo: modelo))
        #expect(componentes.modeloBajo?.id.contains("Low_Q4_K_M.gguf") == true)
        #expect(PlanEstudio.avisoPoliticaComponenteVideo(
            "modelo_bajo", modelo: modelo,
            candidatos: PlanEstudio.candidatosComponente("modelo_bajo", plantilla: plantilla,
                                                         en: recursos, modelo: modelo)
        )?.contains("no se mezclan variantes") == true)

        let ambasCaben = try recursosWanCuantizados(q4Cabe: true, q5Cabe: true)
        let mejor = try #require(PlanEstudio.modelosVideo(ambasCaben, modo: .txt2vid)
            .first { $0.familia == "wan22_t2v_alto" })
        #expect(mejor.cuantizacion == "q5_k_m")
    }

    @Test("Wan A14B explica el bloqueo si falta el experto bajo de la misma cuantización")
    func parejaWanFaltanteVisible() throws {
        let completa = try recursosWanCuantizados(q4Cabe: true)
        var raiz = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(completa)) as? [String: Any])
        var inventario = try #require(raiz["recursos"] as? [[String: Any]])
        inventario.removeAll { ($0["id"] as? String)?.contains("Low_Q4_K_M.gguf") == true }
        raiz["recursos"] = inventario
        let recursos = try JSONDecoder().decode(RespuestaRecursosGenerar.self,
                                                 from: JSONSerialization.data(withJSONObject: raiz))
        let plantilla = try #require(recursos.plantilla("wan22-14b-t2v@v1"))
        let modelo = try #require(PlanEstudio.modelosVideo(recursos, modo: .txt2vid)
            .first { $0.familia == "wan22_t2v_alto" && $0.cuantizacion == "q4_k_m" })
        let candidatos = PlanEstudio.candidatosComponente("modelo_bajo", plantilla: plantilla,
                                                          en: recursos, modelo: modelo)

        #expect(candidatos.isEmpty)
        #expect(PlanEstudio.avisoPoliticaComponenteVideo("modelo_bajo", modelo: modelo,
                                                          candidatos: candidatos)?.contains("cuantización q4_k_m") == true)
        #expect(PlanEstudio.motivoComponenteVideoFaltante("modelo_bajo", modelo: modelo)
                .contains("no tiene un experto de bajo ruido verificado"))
    }

    @Test("La clave real de voz del backend se identifica y se nombra «Voz»")
    func claveVoz() throws {
        let tipo = try JSONDecoder().decode(TipoGeneracion.self, from: Data("\"audio_voz\"".utf8))
        #expect(tipo == .audioVoz)
        #expect(NombreTipoEstudio.visible(tipo) == "Voz")
        let recursos = try recursosReales()
        #expect(recursos.plantillas.contains { $0.tipo == .audioVoz && $0.motor == "mlx-audio" })
    }

    @Test("La modalidad SFX se nombra en español en los resultados del Estudio")
    func nombreVisibleSFX() {
        #expect(NombreTipoEstudio.visible(.sfx) == "Efectos de sonido")
        #expect(ReglasObjetivoModelo.objetivos(modalidad: "sfx") == [.generar])
        #expect(ModalidadEstudio.desde(.sfx) == .sfx)
    }

    @Test("El fixture de captura SFX describe metadatos y no carga pesos")
    func fixtureCapturaSFX() throws {
        let recursos = try SemillaCapturaSFX.respuesta()
        #expect(recursos.motores["comfyui"]?.instalado == true)
        #expect(recursos.recursos.filter { $0.familia == "stable_audio_3_sfx" }.count == 1)
        #expect(recursos.recursos.filter { $0.familia == "t5gemma" }.count == 1)
        #expect(recursos.recursos.allSatisfy { $0.bytes == nil })
    }

    @Test("El hueco del vídeo describe la plantilla elegida: MiniMax H3 crea audio y Wan no")
    func textoVacioVideoPorPlantilla() throws {
        let recursos = try recursosReales()
        let h3 = try #require(recursos.plantillas.first { $0.id == "h3-t2v" })
        let wan5 = try #require(recursos.plantillas.first { $0.id == "wan22-5b-t2v" })
        let wan14 = try #require(recursos.plantillas.first { $0.id == "wan22-14b-t2v" })

        #expect(PlanEstudio.textoVacioVideo(plantilla: h3)
                == "Escribe lo que pasa y pulsa Generar para crear un vídeo con sonido.")
        for wan in [wan5, wan14] {
            #expect(PlanEstudio.textoVacioVideo(plantilla: wan)
                    == "Escribe lo que pasa y pulsa Generar para crear un vídeo sin sonido.")
        }
        let neutro = PlanEstudio.textoVacioVideo(plantilla: nil)
        #expect(neutro == "Escribe lo que pasa y pulsa Generar para crear un vídeo.")
        #expect(PlanEstudio.textoNegativoVideo(nil)
                == "Elige un modelo de vídeo para ver si admite decir lo que no debe aparecer.")
        #expect(PlanEstudio.textoNegativoVideo(h3) == "Este modelo no admite decir lo que no debe aparecer.")
        #expect(PlanEstudio.plantillaProduceAudio(h3))
        #expect(!PlanEstudio.plantillaProduceAudio(wan5))
        #expect(!PlanEstudio.plantillaProduceAudio(nil))
        // Ninguna variante nombra una familia escrita a mano.
        for texto in [PlanEstudio.textoVacioVideo(plantilla: h3),
                      PlanEstudio.textoVacioVideo(plantilla: wan5), neutro] {
            #expect(!texto.contains("H3"))
            #expect(!texto.contains("Wan"))
        }
    }

    @Test("La ayuda de duración usa la rejilla de la plantilla, no una escrita a mano")
    func ayudaDuracionPorPlantilla() throws {
        let recursos = try recursosReales()
        let h3 = try #require(recursos.plantillas.first { $0.id == "h3-t2v" })
        let wan5 = try #require(recursos.plantillas.first { $0.id == "wan22-5b-t2v" })
        #expect(PlanEstudio.ayudaDuracionVideo(plantilla: h3).contains("5 + 17k"))
        #expect(PlanEstudio.ayudaDuracionVideo(plantilla: wan5).contains("1 + 4k"))
        #expect(!PlanEstudio.ayudaDuracionVideo(plantilla: wan5).contains("H3"))
        #expect(!PlanEstudio.ayudaDuracionVideo(plantilla: nil).contains("H3"))
    }
}
