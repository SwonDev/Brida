//
//  PlanVideoTests.swift — plan de vídeo MiniMax H3 con cuantización honesta
//
//  Fixtures reales de `generar`; ninguna prueba genera vídeo ni descarga.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Plan de vídeo MiniMax H3", .estadoDePruebaPropio)
struct PlanVideoTests {
    private func real() throws -> RespuestaRecursosGenerar {
        try Fixture.decodificar(RespuestaRecursosGenerar.self, "generar_recursos_video_real")
    }

    private func sintetico() throws -> RespuestaRecursosGenerar {
        try Fixture.decodificar(RespuestaRecursosGenerar.self,
                                "generar_recursos_video_lora_incompatible")
    }

    @Test("La ficha del plan identifica modelo base, LoRA, cuantización, motor y memoria")
    func fichaCompleta() throws {
        let r = try real()
        let modelo = try #require(PlanEstudio.modelosVideo(r, modo: .txt2vid).first)
        let ficha = PlanEstudio.fichaPlanVideo(modelo: modelo, loras: ["H3 turbo"],
                                               limiteMemoria: nil)
        #expect(ficha.modeloBase == modelo.nombre)
        #expect(ficha.loras == "H3 turbo")
        #expect(ficha.motor == "ComfyUI")
        #expect(ficha.cuantizacion == "sin dato",
                "El fixture real no publica cuantización: no se deduce del nombre")
        #expect(ficha.limiteMemoria == "sin dato")
    }

    @Test("La cuantización declarada se presenta; el nombre no se usa como fuente")
    func cuantizacionDeclarada() throws {
        let r = try sintetico()
        let modelo = try #require(PlanEstudio.modelosVideo(r, modo: .txt2vid).first)
        let ficha = PlanEstudio.fichaPlanVideo(modelo: modelo, loras: [], limiteMemoria: "≈ 40 GB")
        #expect(ficha.cuantizacion == "int8")
        #expect(ficha.motor == "ComfyUI")
        #expect(ficha.loras == "Ninguna")
    }

    @Test("Sin modelo no hay datos inventados: todo «sin dato»")
    func sinModelo() {
        let ficha = PlanEstudio.fichaPlanVideo(modelo: nil, loras: [], limiteMemoria: nil)
        #expect(ficha.modeloBase == "sin dato")
        #expect(ficha.cuantizacion == "sin dato")
        #expect(ficha.motor == "sin dato")
    }

    @Test("Un fixture compatible habilita el flujo; uno incompatible lo explica")
    func compatibilidadPareja() throws {
        let real = try real()
        let t2v = try #require(real.plantilla("h3-t2v@v1"))
        let modelo = try #require(PlanEstudio.modelosVideo(real, modo: .txt2vid).first)
        #expect(PlanEstudio.lorasVideo(para: t2v, modeloId: modelo.id, en: real).isEmpty)
        #expect(PlanEstudio.textoLoRA(hayDisponibles: false)
                == "Sin LoRAs compatibles con este modelo")

        let incompatible = try sintetico()
        let plantilla = try #require(incompatible.plantilla("h3-t2v@v1"))
        let otro = try #require(PlanEstudio.modelosVideo(incompatible, modo: .txt2vid).first)
        let lora = try #require(incompatible.recursos.first { $0.esLoRA })
        #expect(lora.compatibleCon.map(\.modelo) == ["otro/checkpoint"])
        #expect(PlanEstudio.lorasVideo(para: plantilla, modeloId: otro.id, en: incompatible).isEmpty)
    }

    @Test("El límite de memoria declarado por el backend se prefiere a la estimación")
    func memoriaDeclarada() throws {
        var objeto = try Fixture.objeto("generar_recursos_video_real")
        var recs = try #require(objeto["recursos"] as? [[String: Any]])
        let indice = try #require(recs.firstIndex { ($0["familia"] as? String) == "h3" && $0["carpeta"] as? String == "diffusion_models" })
        recs[indice]["requisitos"] = ["memoria_estimada_bytes": 30 * 1_073_741_824, "plantilla": "h3-t2v@v1"]
        objeto["recursos"] = recs
        let r = try JSONDecoder().decode(RespuestaRecursosGenerar.self, from: Fixture.datos(objeto))
        let modelo = try #require(PlanEstudio.modelosVideo(r, modo: .txt2vid).first)
        let declarada = try #require(PlanEstudio.memoriaDeclaradaBackend(modelo))
        #expect(declarada.contains("GB"))
        let ficha = PlanEstudio.fichaPlanVideo(modelo: modelo, loras: [], limiteMemoria: declarada)
        #expect(ficha.limiteMemoria == declarada)
    }

    @Test("La rejilla y la duración no dependen del tamaño del archivo")
    func rejillaIndependiente() throws {
        let r = try real()
        let regla = try #require(r.plantilla("h3-t2v@v1")?.parametros["fotogramas"])
        #expect(PlanEstudio.fotogramas(segundos: 5, regla: regla) == 124)
        #expect(PlanEstudio.segundos(fotogramas: 124) == 124.0 / 24)
        // Nunca se afirma que «cabe en M5 Max»: la memoria sale del backend o «sin dato».
        #expect(PlanEstudio.estimacionMemoriaVideo(modelo: nil, componentes: [], loras: []) == nil)
    }
}
