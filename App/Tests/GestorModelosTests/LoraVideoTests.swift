//
//  LoraVideoTests.swift — LoRAs en Vídeo, contrato y estado
//
//  Cubre lo que el usuario puede comprobar: la plantilla de Wan 2.2 A14B
//  publica fps, restricciones y destinos de LoRA; la petición lleva `modelo`
//  y `pasos_alto`; la duración usa los fps reales; la última LoRA compatible
//  añadida sigue en la pila y se puede pesar y quitar.
//

import Foundation
import Testing
@testable import GestorModelos
@testable import GestorModelosCore

@Suite("LoRAs en vídeo", .estadoDePruebaPropio)
struct LoraVideoTests {
    private func plantillaWan() throws -> PlantillaRecursoGenerar {
        let json = """
        {
          "id": "wan22-14b-t2v", "version": 1, "motor": "comfyui", "tipo": "video", "modo": "txt2vid",
          "familias": ["wan22_t2v_alto"], "fps": 16,
          "lora_modelos": {
            "alto": {"familias": ["wan22_t2v_alto", "wan22_t2v"]},
            "bajo": {"familias": ["wan22_t2v_bajo", "wan22_t2v"]}
          },
          "restricciones": [["pasos_alto", "<", "pasos"]],
          "parametros": {
            "pasos": {"tipo": "entero", "min": 2, "max": 50, "defecto": 20},
            "pasos_alto": {"tipo": "entero", "min": 1, "max": 49, "defecto": 10},
            "guia": {"tipo": "real", "min": 1, "max": 10, "defecto": 3.5}
          },
          "admite_loras": true, "carpeta_modelo": "diffusion_models",
          "requiere_modelo": true, "requiere_prompt": true
        }
        """
        return try JSONDecoder().decode(PlantillaRecursoGenerar.self, from: Data(json.utf8))
    }

    private func plantillaH3() throws -> PlantillaRecursoGenerar {
        let json = """
        {
          "id": "h3-t2v", "version": 1, "motor": "comfyui", "tipo": "video", "modo": "txt2vid",
          "familias": ["h3"], "fps": 24, "admite_loras": true,
          "carpeta_modelo": "diffusion_models", "requiere_modelo": true, "requiere_prompt": true,
          "parametros": {"fotogramas": {"tipo": "entero", "min": 22, "max": 362, "defecto": 124,
                                         "rejilla": [5, 17]}}
        }
        """
        return try JSONDecoder().decode(PlantillaRecursoGenerar.self, from: Data(json.utf8))
    }

    private func modelo(id: String, familia: String, carpeta: String = "diffusion_models",
                        plantillas: [String]) throws -> RecursoGenerar {
        let lista = try JSONSerialization.data(withJSONObject: plantillas)
        let json = """
        {"id": "\(id)", "carpeta": "\(carpeta)", "motor": "comfyui", "nombre": "Modelo \(familia)",
         "familia": "\(familia)", "sha256": "\(String(repeating: "a", count: 64))",
         "plantillas": \(String(data: lista, encoding: .utf8) ?? "[]")}
        """
        return try JSONDecoder().decode(RecursoGenerar.self, from: Data(json.utf8))
    }

    private func loraPila(familia: String, compatibleCon: [String]) -> LoRAEnPila {
        LoRAEnPila(id: "loras/huggingface/lightx2v.safetensors", nombre: "lightx2v",
                   familia: familia, base: nil, sha256: String(repeating: "b", count: 64),
                   plantillas: ["wan22-14b-t2v@v1"], bytes: 4_771_092_296,
                   compatibleCon: compatibleCon, motivoCompatibilidad: "Compatible según el backend.",
                   verificado: true, peso: 1, pesoClip: 1)
    }

    private func objeto(_ entrada: EntradaGenerar) throws -> [String: Any] {
        let datos = try JSONEncoder().encode(entrada)
        return try #require(JSONSerialization.jsonObject(with: datos) as? [String: Any])
    }

    @Test("La plantilla decodifica fps, destinos de LoRA y restricciones")
    func decodificaPlantilla() throws {
        let t = try plantillaWan()
        #expect(t.fps == 16)
        #expect(t.loraModelos?["alto"]?.familias == ["wan22_t2v_alto", "wan22_t2v"])
        #expect(t.loraModelos?["bajo"]?.familias == ["wan22_t2v_bajo", "wan22_t2v"])
        #expect(t.restricciones == [["pasos_alto", "<", "pasos"]])
        #expect(try plantillaH3().loraModelos == nil)
    }

    @Test("LoRAGenerar envía modelo solo cuando el flujo tiene dos expertos")
    func loraConModelo() throws {
        let conDestino = try JSONEncoder().encode(
            LoRAGenerar(id: "loras/x.safetensors", sha256: "c", pesoModelo: 0.8, modelo: "alto"))
        let objetoCon = try #require(JSONSerialization.jsonObject(with: conDestino) as? [String: Any])
        #expect(objetoCon["modelo"] as? String == "alto")

        let sinDestino = try JSONEncoder().encode(LoRAGenerar(id: "loras/x.safetensors", pesoModelo: 1))
        let objetoSin = try #require(JSONSerialization.jsonObject(with: sinDestino) as? [String: Any])
        #expect(objetoSin["modelo"] == nil)
    }

    @Test("La petición de Wan lleva pasos_alto, guía y el destino de la LoRA")
    func peticionWan() throws {
        let plantilla = try plantillaWan()
        let alto = try modelo(id: "diffusion_models/huggingface/wan_high.safetensors",
                              familia: "wan22_t2v_alto", plantillas: ["wan22-14b-t2v@v1"])
        let lora = loraPila(familia: "wan22_t2v", compatibleCon: [alto.id])
        var p = PlanEstudio.inicial(plantilla, perfil: nil)
        p.fotogramas = 81
        let entrada = PlanEstudio.entrada(
            modelo: alto, plantilla: plantilla, prompt: "un faro", negativo: "",
            parametros: p, semilla: 7, loras: [lora], modo: .txt2vid, aplicaLoRA: true)
        let json = try objeto(entrada)
        let parametros = try #require(json["parametros"] as? [String: Any])
        #expect(parametros["pasos_alto"] as? Int == 10)
        #expect((parametros["guia"] as? NSNumber)?.doubleValue == 3.5)
        let loras = try #require(json["loras"] as? [[String: Any]])
        #expect(loras.first?["modelo"] as? String == "alto")
        #expect(loras.first?["base_model"] == nil)
    }

    @Test("La petición de MiniMax H3 no envía modelo en la LoRA")
    func peticionH3() throws {
        let plantilla = try plantillaH3()
        let modeloH3 = try modelo(id: "diffusion_models/huggingface/minimax_h3_int8.safetensors",
                                  familia: "h3", plantillas: ["h3-t2v@v1"])
        let lora = loraPila(familia: "h3", compatibleCon: [modeloH3.id])
        let entrada = PlanEstudio.entrada(
            modelo: modeloH3, plantilla: plantilla, prompt: "un faro", negativo: "",
            parametros: PlanEstudio.inicial(plantilla, perfil: nil), semilla: 1, loras: [lora],
            modo: .txt2vid, aplicaLoRA: true)
        let json = try objeto(entrada)
        let loras = try #require(json["loras"] as? [[String: Any]])
        #expect(loras.first?["modelo"] == nil)
    }

    @Test("La duración usa los fps de la plantilla, no un 24 fijo")
    func duracionPorFPS() throws {
        let regla = ReglaParametroGenerar(tipo: .entero, min: 5, max: 161, multiplo: nil,
                                          defecto: .numero(81), valores: [], rejilla: [1, 4])
        #expect(PlanEstudio.fotogramas(segundos: 5, regla: regla, fps: 16) == 81)
        #expect(PlanEstudio.segundos(fotogramas: 81, fps: 16) == 81.0 / 16)
        #expect(PlanEstudio.ayudaDuracionVideo(plantilla: try plantillaWan()).contains("a 16 fps"))
        #expect(PlanEstudio.ayudaDuracionVideo(plantilla: try plantillaH3()).contains("a 24 fps"))
        #expect(PlanEstudio.fps(try plantillaWan()) == 16)
    }

    @Test("Pasos alto y guía se inicializan y la restricción se explica")
    func pasosAltoYGuia() throws {
        let plantilla = try plantillaWan()
        let p = PlanEstudio.inicial(plantilla, perfil: nil)
        #expect(p.pasos == 20)
        #expect(p.pasosAlto == 10)
        #expect(p.guia == 3.5)
        #expect(PlanEstudio.motivoRestricciones(plantilla, parametros: p) == nil)
        var malo = p
        malo.pasosAlto = 20
        #expect(PlanEstudio.motivoRestricciones(plantilla, parametros: malo)
                == "«Pasos alto» debe ser menor que «Pasos».")
    }

    @Test("El destino de la LoRA sale del experto elegido")
    func destinoPorExperto() throws {
        let plantilla = try plantillaWan()
        let alto = try modelo(id: "diffusion_models/wan_high.safetensors",
                              familia: "wan22_t2v_alto", plantillas: ["wan22-14b-t2v@v1"])
        let bajo = try modelo(id: "diffusion_models/wan_low.safetensors",
                              familia: "wan22_t2v_bajo", plantillas: [])
        let lora = loraPila(familia: "wan22_t2v", compatibleCon: [alto.id, bajo.id])
        #expect(PlanEstudio.destinoLoRA(lora, plantilla: plantilla, modelo: alto) == "alto")
        #expect(PlanEstudio.destinoLoRA(lora, plantilla: plantilla, modelo: bajo) == "bajo")
        let h3 = try plantillaH3()
        #expect(PlanEstudio.destinoLoRA(lora, plantilla: h3, modelo: alto) == nil)
    }

    @Test("Una LoRA de Wan vale para los dos expertos y el vacío dice con qué modelo no hay compatibilidad")
    func compatibilidadWan() throws {
        let plantilla = try plantillaWan()
        let alto = try modelo(id: "diffusion_models/wan_high.safetensors",
                              familia: "wan22_t2v_alto", plantillas: ["wan22-14b-t2v@v1"])
        let bajo = try modelo(id: "diffusion_models/wan_low.safetensors",
                              familia: "wan22_t2v_bajo", plantillas: [])
        let loraID = "loras/huggingface/lightx2v.safetensors"
        let raiz: [String: Any] = [
            "version_contrato": 1,
            "recursos": [
                ["id": alto.id, "carpeta": "diffusion_models", "motor": "comfyui",
                 "nombre": alto.nombre, "familia": alto.familia ?? "", "plantillas": ["wan22-14b-t2v@v1"]],
                ["id": bajo.id, "carpeta": "diffusion_models", "motor": "comfyui",
                 "nombre": bajo.nombre, "familia": bajo.familia ?? ""],
                ["id": loraID, "carpeta": "loras", "motor": "comfyui", "nombre": "lightx2v",
                 "familia": "wan22_t2v", "bytes": 4_771_092_296,
                 "compatible_con": [["modelo": alto.id, "familia": "wan22_t2v"],
                                    ["modelo": bajo.id, "familia": "wan22_t2v"]]]
            ],
            "plantillas": [
                ["id": "wan22-14b-t2v", "version": 1, "motor": "comfyui", "tipo": "video",
                 "modo": "txt2vid", "familias": ["wan22_t2v_alto"], "fps": 16,
                 "admite_loras": true, "carpeta_modelo": "diffusion_models",
                 "lora_modelos": ["alto": ["familias": ["wan22_t2v_alto", "wan22_t2v"]],
                                  "bajo": ["familias": ["wan22_t2v_bajo", "wan22_t2v"]]]]
            ],
            "motores": ["comfyui": ["instalado": true, "aplica_lora": true]],
            "error": NSNull()
        ]
        let r = try JSONDecoder().decode(RespuestaRecursosGenerar.self, from: JSONSerialization.data(withJSONObject: raiz))
        #expect(PlanEstudio.lorasVideo(para: plantilla, modeloId: alto.id, en: r).map(\.id) == [loraID])
        #expect(PlanEstudio.lorasVideo(para: plantilla, modeloId: bajo.id, en: r).map(\.id) == [loraID])
        #expect(PlanEstudio.textoLoRA(hayDisponibles: false, modelo: "Wan 2.2 A14B")
                == "Sin LoRAs compatibles con Wan 2.2 A14B")
        let lora = try #require(r.recursos.first { $0.id == loraID })
        let pila = loraPila(familia: "wan22_t2v", compatibleCon: [alto.id, bajo.id])
        #expect(PlanEstudio.compatibilidad(pila, con: alto) == .compatible)
        #expect(PlanEstudio.textoTamanoLoRA(pila) != "sin dato")
        #expect(PlanEstudio.textoTamanoLoRA(LoRAEnPila(
            id: "x", nombre: "x", familia: nil, base: nil, sha256: nil, peso: 1, pesoClip: 1)) == "sin dato")
        #expect(lora.bytes == 4_771_092_296)
    }

    @Test("Añadir la única LoRA compatible no vacía la pila; se pesa y se quita")
    func ultimaLoRAVisible() throws {
        var raiz = try Fixture.objeto("generar_recursos_video_real")
        var recursos = try #require(raiz["recursos"] as? [[String: Any]])
        let idModelo = "diffusion_models/huggingface/minimax_h3_fl2va_pruned_int8_convrot.safetensors"
        let idLoRA = "loras/huggingface/H3_Motion_BoosterV2.safetensors"
        for indice in recursos.indices where (recursos[indice]["id"] as? String) == idLoRA {
            recursos[indice]["compatible_con"] = [[
                "modelo": idModelo, "familia": "h3", "motivo": "Compatibilidad publicada para el modelo local H3."
            ]]
        }
        raiz["recursos"] = recursos
        let r = try JSONDecoder().decode(RespuestaRecursosGenerar.self, from: Fixture.datos(raiz))
        let almacen = AlmacenEstudio()
        almacen.recursos = r
        almacen.elegirModoVideo(.txt2vid)
        almacen.elegirModeloVideo(idModelo)
        #expect(almacen.admiteLoRAVideo)
        let lora = try #require(almacen.lorasVideoDisponibles.first { $0.id == idLoRA })
        #expect(almacen.lorasVideoDisponibles.count == 1)
        almacen.anadirLoRAVideo(lora)
        #expect(almacen.lorasVideo.count == 1)
        #expect(almacen.lorasVideoDisponibles.isEmpty)
        almacen.pesoLoRAVideo(lora.id, 0.7)
        #expect(almacen.lorasVideo.first?.peso == 0.7)
        almacen.quitarLoRAVideo(lora.id)
        #expect(almacen.lorasVideo.isEmpty)
    }
}

