import Foundation
import Testing
@testable import GestorModelos
@testable import GestorModelosCore

@Suite("Estudio — ajustes de aceleradoras LoRA", .estadoDePruebaPropio)
struct EstudioLoRAAcceleratorTests {
    private func respuestaVideo() throws -> RespuestaRecursosGenerar {
        var raiz = try Fixture.objeto("generar_recursos_video_real")
        var recursos = try #require(raiz["recursos"] as? [[String: Any]])
        let modelo = "diffusion_models/huggingface/minimax_h3_fl2va_pruned_int8_convrot.safetensors"
        let ids = [
            "loras/huggingface/H3_Motion_BoosterV2.safetensors",
            "loras/huggingface/minimax_h3_fl2v_turbo_8step_v1.0_comfyui_bf16.safetensors"
        ]
        for indice in recursos.indices where ids.contains(recursos[indice]["id"] as? String ?? "") {
            recursos[indice]["compatible_con"] = [[
                "modelo": modelo, "familia": "h3", "motivo": "Compatibilidad declarada para H3."
            ]]
            if recursos[indice]["id"] as? String == ids[1] {
                recursos[indice]["aceleradora"] = true
                recursos[indice]["pasos_sugeridos"] = 8
            }
        }
        raiz["recursos"] = recursos
        var plantillas = try #require(raiz["plantillas"] as? [[String: Any]])
        let boosterID = "loras/huggingface/H3_Motion_BoosterV2.safetensors"
        let turboID = ids[1]
        let hashBooster = try #require(recursos.first { $0["id"] as? String == boosterID }?["sha256"] as? String)
        let hashTurbo = try #require(recursos.first { $0["id"] as? String == turboID }?["sha256"] as? String)
        for indice in plantillas.indices where plantillas[indice]["id"] as? String == "h3-t2v" {
            plantillas[indice]["loras_obligatorias"] = [[
                "id": boosterID, "nombre": "H3 Motion Booster", "base": "MiniMaxAI/MiniMax-H3",
                "sha256": hashBooster, "peso_recomendado": 0.9,
                "motivo": "Obligatoria en la plantilla de prueba."
            ]]
            plantillas[indice]["loras_recomendadas"] = [[
                "id": turboID, "nombre": "Turbo H3", "base": "MiniMaxAI/MiniMax-H3",
                "sha256": hashTurbo, "peso_recomendado": 0.75, "pasos_sugeridos": 8,
                "motivo": "Recomendada en la plantilla de prueba."
            ]]
        }
        raiz["plantillas"] = plantillas
        return try JSONDecoder().decode(RespuestaRecursosGenerar.self, from: Fixture.datos(raiz))
    }

    private func respuestaImagen() throws -> RespuestaRecursosGenerar {
        var raiz = try Fixture.objeto("generar_recursos_real")
        var recursos = try #require(raiz["recursos"] as? [[String: Any]])
        var motores = try #require(raiz["motores"] as? [String: [String: Any]])
        var comfy = try #require(motores["comfyui"])
        comfy["aplica_lora"] = true
        motores["comfyui"] = comfy
        raiz["motores"] = motores
        var plantillas = try #require(raiz["plantillas"] as? [[String: Any]])
        for indice in plantillas.indices where plantillas[indice]["id"] as? String == "sdxl-txt2img" {
            plantillas[indice]["admite_loras"] = true
        }
        raiz["plantillas"] = plantillas
        let modelo = try #require(recursos.first { $0["familia"] as? String == "sdxl" &&
                                                    ($0["carpeta"] as? String == "checkpoints" ||
                                                     $0["carpeta"] as? String == "diffusion_models") }?["id"] as? String)
        let lora = "loras/SD 1.5/add_detail.safetensors"
        for indice in recursos.indices where recursos[indice]["id"] as? String == lora {
            recursos[indice]["familia"] = "sdxl"
            recursos[indice]["base"] = "SDXL 1.0"
            recursos[indice]["plantillas"] = ["sdxl-txt2img@v1"]
            recursos[indice]["compatible_con"] = [[
                "modelo": modelo, "familia": "sdxl", "motivo": "Compatibilidad declarada para SDXL."
            ]]
            recursos[indice]["aceleradora"] = true
            recursos[indice]["pasos_sugeridos"] = 8
            recursos[indice]["cfg_sugerido"] = 1.0
        }
        raiz["recursos"] = recursos
        return try JSONDecoder().decode(RespuestaRecursosGenerar.self, from: Fixture.datos(raiz))
    }

    @MainActor
    @Test("Al elegir MiniMax H3 se añaden una vez la LoRA obligatoria y la recomendada disponibles")
    func seleccionH3AnadeObligatoriaYRecomendada() throws {
        let almacen = AlmacenEstudio()
        almacen.recursos = try respuestaVideo()
        almacen.elegirModoVideo(.txt2vid)
        let modelo = "diffusion_models/huggingface/minimax_h3_fl2va_pruned_int8_convrot.safetensors"
        almacen.elegirModeloVideo(modelo)

        #expect(almacen.lorasVideo.map { $0.id } == [
            "loras/huggingface/H3_Motion_BoosterV2.safetensors",
            "loras/huggingface/minimax_h3_fl2v_turbo_8step_v1.0_comfyui_bf16.safetensors"
        ])
        #expect(almacen.lorasVideo.map { $0.peso } == [0.9, 0.75])
    }

    @MainActor
    @Test("Añadir o quitar una LoRA normal no pisa pasos; Turbo conserva la edición manual al quitarse")
    func videoNoTurboRespetaPasosYTurboRestauraEdicion() throws {
        let almacen = AlmacenEstudio()
        almacen.recursos = try respuestaVideo()
        almacen.elegirModoVideo(.txt2vid)
        let modelo = "diffusion_models/huggingface/minimax_h3_fl2va_pruned_int8_convrot.safetensors"
        almacen.elegirModeloVideo(modelo)

        let turboID = "loras/huggingface/minimax_h3_fl2v_turbo_8step_v1.0_comfyui_bf16.safetensors"
        let normalID = "loras/huggingface/H3_Motion_BoosterV2.safetensors"
        // MiniMax H3 añade automáticamente sus LoRA requeridas y recomendadas al elegir
        // modelo. Se retiran aquí para probar después el recorrido de alta manual de
        // cada una.
        almacen.quitarLoRAVideo(normalID)
        almacen.quitarLoRAVideo(turboID)
        let turbo = try #require(almacen.lorasVideoDisponibles.first { $0.id == turboID })
        almacen.anadirLoRAVideo(turbo)
        #expect(almacen.parametrosVideo.pasos == 8)

        almacen.cambiarPasosVideo(12)
        let normal = try #require(almacen.lorasVideoDisponibles.first { $0.id == normalID })
        almacen.anadirLoRAVideo(normal)
        #expect(almacen.parametrosVideo.pasos == 12)
        almacen.quitarLoRAVideo(normalID)
        #expect(almacen.parametrosVideo.pasos == 12)
        almacen.quitarLoRAVideo(turboID)
        #expect(almacen.parametrosVideo.pasos == 12)
    }

    @MainActor
    @Test("La aceleradora de Imagen aplica pasos y CFG al añadir y devuelve los valores elegidos")
    func imagenAceleradoraConservaPasosYCFGManual() throws {
        let almacen = AlmacenEstudio()
        almacen.recursos = try respuestaImagen()
        let modelo = try #require(almacen.modelos.first { $0.familia == "sdxl" })
        almacen.elegirModelo(modelo.id)
        almacen.cambiarPasosImagen(30)
        almacen.cambiarCFGImagen(6.5)

        let id = "loras/SD 1.5/add_detail.safetensors"
        let turbo = try #require(almacen.lorasDisponibles.first { $0.id == id })
        almacen.anadirLoRA(turbo)
        #expect(almacen.parametros.pasos == 8)
        #expect(almacen.parametros.cfg == 1.0)

        almacen.cambiarPasosImagen(12)
        almacen.cambiarCFGImagen(4.5)
        almacen.quitarLoRA(id)
        #expect(almacen.parametros.pasos == 12)
        #expect(almacen.parametros.cfg == 4.5)
    }
}
