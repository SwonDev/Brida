import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Compatibilidad y memoria publicada", .estadoDePruebaPropio)
struct CompatibilidadRecursosTests {
    @Test("las LoRA de imagen se incluyen solo para el ID exacto de compatible_con")
    func filtraLoRAPorModeloExacto() throws {
        let modeloID = "checkpoints/SDXL Lightning/DreamShaperXL_Turbo-Lightning.safetensors"
        let objetivo = "loras/SDXL 1.0/add-detail-xl.safetensors"
        let recursos = try recursosConMetadatos(
            "generar_recursos_etapa2_real",
            compatibles: [objetivo: modeloID,
                          "loras/SD 1.5/add_detail.safetensors": "checkpoints/otro-modelo.safetensors"]
        )
        let plantilla = try #require(recursos.plantilla("sdxl-img2img@v1"))
        let candidatas = PlanEstudio.lorasCompatibles(para: plantilla, modeloId: modeloID, en: recursos)
        #expect(candidatas.map(\.id) == [objetivo])
        #expect(PlanEstudio.lorasCompatibles(para: plantilla, modeloId: "checkpoints/otro-modelo.safetensors",
                                             en: recursos).map(\.id)
                == ["loras/SD 1.5/add_detail.safetensors"])
    }

    @Test("las LoRA de vídeo no se infieren por familia cuando el modelo no coincide")
    func filtraLoRAVideoPorModeloExacto() throws {
        let modeloID = "huggingface:comfyui/h3-t2v"
        let objetivo = "loras/huggingface/H3_Motion_BoosterV2.safetensors"
        let recursos = try recursosConMetadatos(
            "generar_recursos_video_real",
            compatibles: [objetivo: modeloID,
                          "loras/huggingface/minimax_h3_fl2v_turbo_8step_v1.0_comfyui_bf16.safetensors": "modelo-h3-ajeno"]
        )
        let plantilla = try #require(recursos.plantilla("h3-t2v@v1"))
        let candidatas = PlanEstudio.lorasVideo(para: plantilla, modeloId: modeloID, en: recursos)
        #expect(candidatas.map(\.id) == [objetivo])
    }

    @Test("la estimación de memoria conserva el valor publicado y no usa el peso del archivo")
    func memoriaPublicada() throws {
        let modeloID = "checkpoints/SDXL Lightning/DreamShaperXL_Turbo-Lightning.safetensors"
        let recursos = try recursosConMetadatos(
            "generar_recursos_etapa2_real", memorias: [modeloID: 68_719_476_736]
        )
        let modelo = try #require(recursos.recursos.first { $0.id == modeloID })
        #expect(modelo.bytes == 6_939_220_250)
        #expect(modelo.requisitos?.memoriaEstimadaBytes == 68_719_476_736)
        #expect(PlanEstudio.memoriaDeclaradaBackend(modelo) == "64 GB")

        let sinDato = try Fixture.decodificar(RespuestaRecursosGenerar.self, "generar_recursos_etapa2_real")
        let modeloSinDato = try #require(sinDato.recursos.first { $0.id == modeloID })
        #expect(PlanEstudio.memoriaDeclaradaBackend(modeloSinDato) == nil)
    }

    private func recursosConMetadatos(_ fixture: String, compatibles: [String: String] = [:],
                                      memorias: [String: Int64] = [:]) throws -> RespuestaRecursosGenerar {
        var raiz = try #require(JSONSerialization.jsonObject(with: Fixture.datos(fixture)) as? [String: Any])
        var recursos = try #require(raiz["recursos"] as? [[String: Any]])
        for indice in recursos.indices {
            guard let id = recursos[indice]["id"] as? String else { continue }
            if let modelo = compatibles[id] {
                recursos[indice]["compatible_con"] = [["modelo": modelo]]
            } else if recursos[indice]["carpeta"] as? String == "loras" {
                recursos[indice]["compatible_con"] = []
            }
            if let bytes = memorias[id] {
                recursos[indice]["requisitos"] = ["memoria_estimada_bytes": bytes]
            }
        }
        raiz["recursos"] = recursos
        let datos = try JSONSerialization.data(withJSONObject: raiz)
        return try JSONDecoder().decode(RespuestaRecursosGenerar.self, from: datos)
    }
}
