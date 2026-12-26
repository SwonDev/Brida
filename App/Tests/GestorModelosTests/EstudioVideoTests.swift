//
//  EstudioVideoTests.swift — pestaña Vídeo contra el contrato real de `generar`
//
//  El fixture es la salida real de `generar-recursos --json`. Ninguna prueba
//  lanza un vídeo ni escribe en la biblioteca.
//

import Foundation
@testable import GestorModelos
import GestorModelosCore
import Testing

@Suite("Vídeo con MiniMax H3: contrato y lógica pura", .estadoDePruebaPropio)
struct P2dVideoTests {
    private func recursos() throws -> RespuestaRecursosGenerar {
        try Fixture.decodificar(RespuestaRecursosGenerar.self, "generar_recursos_video_real")
    }

    @Test("Las plantillas MiniMax H3 declaran modo, rejilla, componentes y LoRA de modelo")
    func contrato() throws {
        let r = try recursos()
        let t2v = try #require(r.plantilla("h3-t2v@v1"))
        let i2v = try #require(r.plantilla("h3-i2v@v1"))
        #expect(t2v.tipo == .video && t2v.modo == .txt2vid)
        #expect(i2v.modo == .img2vid && i2v.entradasRequeridas == ["imagen"])
        #expect(!t2v.admiteNegativo)
        #expect(t2v.loraClase == "LoraLoaderModelOnly")
        #expect(t2v.parametros["fotogramas"]?.rejilla == [5, 17])
        #expect(t2v.parametros["ancho"]?.multiplo == 32)
        #expect(t2v.componentes?["vae_audio"]?.contiene == "audio")
        #expect(r.motores["comfyui"]?.aplicaLora == true)
    }

    @Test("Fotogramas siguen la rejilla 5 + 17k a 24 fps")
    func rejilla() throws {
        let r = try recursos()
        let regla = try #require(r.plantilla("h3-t2v@v1")).parametros["fotogramas"]
        #expect(PlanEstudio.fotogramasRejilla(120, regla: regla) == 124)
        #expect(PlanEstudio.fotogramasRejilla(10, regla: regla) == 22)
        #expect(PlanEstudio.fotogramas(segundos: 5, regla: regla) == 124)
        #expect(PlanEstudio.segundos(fotogramas: 124) == 124.0 / 24)
        #expect(PlanEstudio.pasosVideo(nombreLoRA: "minimax_h3_turbo.safetensors", modo: .txt2vid) == 6)
        #expect(PlanEstudio.pasosVideo(nombreLoRA: "minimax_h3_turbo.safetensors", modo: .img2vid) == 8)
        #expect(PlanEstudio.pasosVideo(nombreLoRA: "minimax_h3_turbo_8step.safetensors",
                                       modo: .txt2vid, verificado: true) == 8)
        #expect(PlanEstudio.pasosVideo(nombreLoRA: "minimax_h3_turbo_4step.safetensors",
                                       modo: .img2vid, verificado: true) == 4)
        #expect(PlanEstudio.pasosVideo(nombreLoRA: "minimax_h3_turbo_4step.safetensors",
                                       modo: .txt2vid, verificado: false) == 6)
        #expect(!PlanEstudio.esTurbo("h3_style_8steps.safetensors"))
        #expect(PlanEstudio.pasosVideo(nombreLoRA: "h3_style_8steps.safetensors", modo: .txt2vid) == 20)
        #expect(PlanEstudio.pasosVideo(nombreLoRA: nil, modo: .txt2vid) == 20)
    }

    @Test("Ajustar resolución a la proporción respeta múltiplo de 32")
    func proporcion() {
        let cuadrada = PlanEstudio.resolucion(proporcion: 1, ancho: nil, alto: nil)
        #expect(cuadrada.ancho == cuadrada.alto)
        #expect(cuadrada.ancho % 32 == 0)
        let ancha = PlanEstudio.resolucion(proporcion: 16.0 / 9, ancho: nil, alto: nil)
        #expect(ancha.ancho > ancha.alto)
        #expect(ancha.ancho % 32 == 0 && ancha.alto % 32 == 0)
    }

    @Test("La entrada de vídeo envía componentes, fotogramas y peso de modelo")
    func serializacion() throws {
        let r = try recursos()
        let modelo = try #require(PlanEstudio.modelosVideo(r, modo: .txt2vid).first)
        let plantilla = try #require(r.plantilla("h3-t2v@v1"))
        var p = PlanEstudio.inicial(plantilla, perfil: nil)
        p.fotogramas = 124
        let componentes = ComponentesGenerar(
            codificador: ComponenteGenerar(id: "cod", sha256: "a"),
            vaeVideo: ComponenteGenerar(id: "video", sha256: "b"),
            vaeAudio: ComponenteGenerar(id: "audio", sha256: "c"))
        let entrada = PlanEstudio.entrada(
            modelo: modelo, plantilla: plantilla, prompt: "faro", negativo: "",
            parametros: p, semilla: 1, loras: [], modo: .txt2vid,
            aplicaLoRA: false, componentes: componentes)
        let datos = try JSONEncoder().encode(entrada)
        let json = try #require(JSONSerialization.jsonObject(with: datos) as? [String: Any])
        #expect(json["tipo"] as? String == "video")
        #expect(json["componentes"] is [String: Any])
        let parametros = try #require(json["parametros"] as? [String: Any])
        #expect(parametros["fotogramas"] as? Int == 124)
        #expect(parametros["ancho"] as? Int == 832)
    }

    @Test("La memoria de MiniMax H3 no se inventa cuando falta un componente")
    func memoria() {
        let completo = PlanEstudio.estimacionMemoriaVideo(
            modelo: 20_000_000_000, componentes: [25_000_000_000, 5_000_000_000, 600_000_000], loras: [])
        #expect(completo?.hasPrefix("≈ ") == true)
        #expect(PlanEstudio.estimacionMemoriaVideo(
            modelo: 20_000_000_000, componentes: [nil, 5_000_000_000, 600_000_000], loras: []) == nil)
    }

    @Test("El bloqueo de vídeo explica prompt, primer fotograma y componentes")
    func motivos() throws {
        let almacen = AlmacenEstudio()
        almacen.recursos = try recursos()
        almacen.elegirModoVideo(.txt2vid)
        #expect(almacen.motivoBloqueoVideo == "Escribe lo que pasa en el vídeo.")
        almacen.prompt = "un faro con audio"
        #expect(almacen.motivoBloqueoVideo == nil)
        almacen.elegirModoVideo(.img2vid)
        almacen.prompt = "un faro con audio"
        #expect(almacen.motivoBloqueoVideo == "Elige el primer fotograma.")
    }
}

@Suite("Vídeo: métricas `benchmark-multimedia`", .estadoDePruebaPropio)
struct MetricasVideoTests {
    @Test("Las métricas de vídeo se leen con todos sus campos")
    func metricas() {
        let m = SemillaCapturaVideo.metricas
        #expect(m?.tipo == "video")
        #expect(m?.fps == 24)
        #expect(m?.fotogramas == 124)
        #expect(m?.duracionClipS == 5.17)
        #expect(m?.pasos == 6)
        #expect(m?.segundosPorPaso == 11.35)
        #expect(m?.motor == "comfyui")
    }
}
