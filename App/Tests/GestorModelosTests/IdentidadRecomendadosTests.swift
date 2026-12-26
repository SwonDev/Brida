//
//  IdentidadRecomendadosTests.swift — cuándo un modelo instalado es un repo de Hugging Face
//
//  Solo cuentan identidades fiables; lo demás es «sin repo», nunca un repo inventado.
//

import Foundation
import GestorModelosCore
import Testing

@Suite("Identidad de modelos instalados", .estadoDePruebaPropio)
struct IdentidadRecomendadosTests {
    @Test("Un id con prefijo hf: o con forma org/nombre es un repo")
    func idsFiables() {
        #expect(IdentidadModeloRecomendados.repo(deId: "hf:mlx-community/Kokoro-82M-bf16@a71e4d38") == "mlx-community/Kokoro-82M-bf16")
        #expect(IdentidadModeloRecomendados.repo(deId: "Edge0/Edge0-8B-A1B-preview") == "Edge0/Edge0-8B-A1B-preview")
        #expect(IdentidadModeloRecomendados.repo(deId: " org/nombre.v2 ") == "org/nombre.v2")
    }

    @Test("Un nombre suelto, una ruta o un archivo de pesos no son un repo")
    func idsNoFiables() {
        for id in ["inkling-2-mini", "Qwen3-8B", "", "a/b/c", "org/", "/nombre",
                   "checkpoints/modelo", "loras/detalle", "org/modelo.safetensors",
                   "checkpoints/SDXL Lightning/DreamShaperXL_Turbo-Lightning.safetensors",
                   "hf:", "hf:nombre-suelto@rev", "org/con espacio"] {
            #expect(IdentidadModeloRecomendados.repo(deId: id) == nil, "«\(id)» no debería ser un repo")
        }
    }

    private func recurso(_ id: String, procedencia: [String: Any]?) throws -> RecursoGenerar {
        var objeto: [String: Any] = ["id": id, "carpeta": "checkpoints", "motor": "comfyui"]
        if let procedencia { objeto["procedencia"] = procedencia }
        return try JSONDecoder().decode(RecursoGenerar.self,
                                         from: JSONSerialization.data(withJSONObject: objeto))
    }

    @Test("La procedencia de Hugging Face de un recurso local da su repo")
    func recursoConProcedenciaHF() throws {
        let ruta = "checkpoints/huggingface/ace_step.safetensors"
        let recurso = try recurso(ruta, procedencia: ["fuente": "huggingface", "repo": "Comfy-Org/ACE-Step-1.5"])
        #expect(IdentidadModeloRecomendados.repo(de: recurso) == "Comfy-Org/ACE-Step-1.5")
    }

    @Test("Civitai y los recursos sin origen no tienen repo")
    func recursoSinRepo() throws {
        let ruta = "checkpoints/SDXL/DreamShaper.safetensors"
        #expect(IdentidadModeloRecomendados.repo(
            de: try recurso(ruta, procedencia: ["fuente": "civitai", "modelo_id": 112902])) == nil)
        #expect(IdentidadModeloRecomendados.repo(de: try recurso(ruta, procedencia: nil)) == nil)
        // Una procedencia de Hugging Face con un repo mal formado tampoco vale.
        #expect(IdentidadModeloRecomendados.repo(
            de: try recurso(ruta, procedencia: ["fuente": "huggingface", "repo": "sin-organizacion"])) == nil)
    }

    @Test("Un recurso cuyo id es hf: aporta su repo aunque no traiga procedencia")
    func recursoConIdHF() throws {
        let recurso = try recurso("hf:mflux-community/flux2-klein-4b-mflux-q4@794cd159", procedencia: nil)
        #expect(IdentidadModeloRecomendados.repo(de: recurso) == "mflux-community/flux2-klein-4b-mflux-q4")
    }

    @Test("La clave de comparación no distingue mayúsculas ni espacios")
    func claveSinMayusculas() {
        #expect(IdentidadModeloRecomendados.clave(" Org/Modelo ") == "org/modelo")
    }
}
