//
//  EstudioGenerarTests.swift — DTO, cliente y modelo puro del Estudio
//
//  Fixtures sintéticos marcados como «provisional»: el backend publica
//  `generar` por etapas y estas respuestas todavía no vienen de una captura
//  real.
//

import Foundation
import GestorModelosCore
import Testing

@Suite("Capa de datos del Estudio", .estadoDePruebaPropio)
struct EstudioGenerarTests {
    private func objeto(_ datos: Data) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: datos) as? [String: Any])
    }

    @Test("La entrada es una unión por tipo y contenido adultos va por defecto")
    func entrada() throws {
        let entrada = EntradaGenerar(
            tipo: .imagen, modo: .txt2img, motorId: "comfyui-local",
            plantilla: PlantillaGenerar(id: "sdxl-txt2img", version: 3),
            modelo: ModeloGenerar(id: "asset-local-123", sha256: "abc"),
            prompt: "un gato", negativo: "borroso",
            parametros: ParametrosGeneracion(ancho: 1024, alto: 1024, pasos: 20, cfg: 7, seed: nil, lote: 1),
            loras: [LoRAGenerar(id: "lora-1", sha256: "def", baseModel: "sdxl",
                                pesoModelo: 0.8, pesoClip: 0.65)]
        )
        let json = try objeto(JSONEncoder().encode(entrada))
        #expect(json["version_contrato"] as? Int == 1)
        #expect(json["tipo"] as? String == "imagen")
        #expect(json["modo"] as? String == "txt2img")
        #expect(json["motor_id"] as? String == "comfyui-local")
        #expect(json["contenido_adultos"] as? Bool == true)
        let plantilla = try #require(json["plantilla"] as? [String: Any])
        #expect(plantilla["version"] as? Int == 3)
        let parametros = try #require(json["parametros"] as? [String: Any])
        #expect(parametros["ancho"] as? Int == 1024 && parametros["pasos"] as? Int == 20)
        let loras = try #require(json["loras"] as? [[String: Any]])
        #expect(loras.first?["peso_modelo"] as? Double == 0.8)
        #expect(loras.first?["sha256"] as? String == "def")
        #expect(loras.first?["peso_clip"] as? Double == 0.65)
        #expect(loras.first?["base_model"] == nil)

        let video = EntradaGenerar(tipo: .video, modo: .txt2vid, motorId: "fastvideo",
                                   plantilla: PlantillaGenerar(id: "fasth3-v1"),
                                   modelo: ModeloGenerar(id: "h3-v1"))
        #expect(try objeto(JSONEncoder().encode(video))["tipo"] as? String == "video")
        let entradaContinuada = EntradaImagenGenerar(
            rol: "imagen", ruta: "/volumen-simulado/AI/generaciones/entradas/x/imagen.png",
            origenJobId: "616a4c12")
        #expect(try objeto(JSONEncoder().encode(entradaContinuada))["origen_job_id"] as? String == "616a4c12")
        let tresD = EntradaGenerar(tipo: .tresD, modo: .imageToGaussianSplat, motorId: "idol",
                                   plantilla: PlantillaGenerar(id: "idol-splat"),
                                   modelo: ModeloGenerar(id: "idol"))
        #expect(try objeto(JSONEncoder().encode(tresD))["tipo"] as? String == "3d")
    }

    @Test("El verbo generar entra en la allowlist y es `trabajo` con stdin")
    func verbo() {
        #expect(OrdenBackend(argv: ["generar", "--json-stdin"]) == .generar)
        #expect(OrdenBackend.generar.argumentos == ["generar", "--json-stdin"])
        #expect(OrdenBackend.generar.usaStdinJSON)
        #expect(OrdenBackend.generar.limiteStdin > 0)
        #expect(OrdenBackend.generar.familiaTrabajo == "B10")
    }

    @Test("Enums desconocidos y claves ausentes no invalidan el contrato")
    func tolerancia() throws {
        #expect(try JSONDecoder().decode(TipoGeneracion.self, from: Data("\"futuro\"".utf8)) == .desconocido)
        #expect(try JSONDecoder().decode(ModoGeneracion.self, from: Data("\"otro\"".utf8)) == .desconocido)
        let datos = try Fixture.datos("generar_estado_provisional")
        let estado = try JSONDecoder().decode(EstadoGenerar.self, from: datos)
        #expect(estado.jobId == "gen-91")
        #expect(estado.progreso?.hechos == 10)
        #expect(estado.vistaPrevia?.paso == "10")
        #expect(estado.salidas.isEmpty)
    }

    @Test("Aceptación, aplazamiento y error.contenido se leen del sobre `trabajo`")
    func respuestas() throws {
        let aceptado = try Fixture.decodificar(RespuestaGenerar.self, "generar_aceptado_provisional")
        #expect(aceptado.estado == .aceptado && aceptado.jobId == "gen-91")
        #expect(aceptado.cancelable == true)
        let aplazado = try Fixture.decodificar(EstadoGenerar.self, "generar_aplazado_provisional")
        #expect(aplazado.aplazado?.motivo == "esperando memoria o motor libre")
        #expect(aplazado.salidas.count == 1)
        #expect(aplazado.error?.esContenido == true)
    }

    @Test("El cliente usa generar y reutiliza trabajo estado para la lectura")
    func cliente() async throws {
        let registro = Registro()
        let aceptado = try Fixture.datos("generar_aceptado_provisional")
        let estado = try Fixture.datos("generar_estado_provisional")
        let cliente = BackendCliente(ejecutor: EjecutorRegistro(registro: registro) { orden in
            switch orden {
            case .generar: return RespuestaRunner(orden: orden, codigoSalida: 0, datos: aceptado)
            case .trabajoEstado: return RespuestaRunner(orden: orden, codigoSalida: 0, datos: estado)
            default: throw DobleAlmacenError.sinRespuesta(orden)
            }
        })
        let entrada = EntradaGenerar(tipo: .imagen, modo: .txt2img, motorId: "comfyui-local",
                                     plantilla: PlantillaGenerar(id: "sdxl-txt2img", version: 3),
                                     modelo: ModeloGenerar(id: "asset-local-123"))
        let sal = try await cliente.generar(entrada)
        #expect(sal.jobId == "gen-91")
        let consultado = try await cliente.estadoGenerar(jobId: "gen-91")
        #expect(consultado.estado == .ejecutando)
        let ordenes = registro.snapshot().ordenes
        #expect(ordenes.count == 2 && ordenes.first == .generar)
    }
}

@Suite("Perfiles y validación pura", .estadoDePruebaPropio)
struct EstudioPresentacionTests {
    @Test("Los siete perfiles iniciales están presentes y la variante manda")
    func perfiles() {
        let nombres = ["Krea 2 Turbo", "Krea 2 RAW", "Qwen Image 2.1", "Qwen Image 2.1 Turbo",
                       "FLUX.3 Klein destilado", "FLUX.3 Klein base", "H3 Image",
                       "SDXL", "Pony", "Illustrious"]
        let perfiles = nombres.compactMap(PresentacionEstudio.perfil(modelo:))
        #expect(perfiles.count == nombres.count)
        #expect(perfiles.count == PresentacionEstudio.perfiles.count)
        #expect(PresentacionEstudio.perfil(modelo: "Krea 2")?.pasos == 8)
        #expect(PresentacionEstudio.perfil(modelo: "Qwen Image 2.1")?.pasos == 25)
        #expect(PresentacionEstudio.perfil(modelo: "FLUX.3 Klein") == nil)
        #expect(PresentacionEstudio.perfil(modelo: "modelo inventado") == nil)
        let klein = try? JSONDecoder().decode(ModoGeneracion.self, from: Data("\"txt2img\"".utf8))
        #expect(klein == .txt2img)
    }

    @Test("Los rangos rechazan cifras imposibles y aceptan la receta de perfil")
    func validacion() {
        let malos = ParametrosGeneracion(ancho: 8, alto: 8193, pasos: 0, cfg: 99, seed: -1,
                                         lote: 99, fps: 999, fotogramas: 999, denoise: 2)
        let fallos = PresentacionEstudio.validar(malos)
        #expect(fallos.count >= 9)
        #expect(fallos.allSatisfy { !$0.isEmpty })
        let buenos = ParametrosGeneracion(ancho: 1024, alto: 1024, pasos: 20, cfg: 7, seed: 8123,
                                          lote: 1, fps: 24, denoise: 0.7)
        #expect(PresentacionEstudio.validar(buenos).isEmpty)
    }

    @Test("Compatibilidad de LoRA por base_model, nunca silenciosa")
    func loras() {
        let sdxl = PresentacionEstudio.perfil(modelo: "SDXL")
        let compatible = LoRAGenerar(id: "a", baseModel: "SDXL 1.0", pesoModelo: 1)
        let incompatible = LoRAGenerar(id: "b", baseModel: "flux3", pesoModelo: 1)
        let sinBase = LoRAGenerar(id: "c", pesoModelo: 1)
        #expect(PresentacionEstudio.compatibilidad(compatible, con: sdxl) == .compatible)
        #expect(PresentacionEstudio.compatibilidad(incompatible, con: sdxl) == .incompatible)
        #expect(PresentacionEstudio.compatibilidad(sinBase, con: sdxl) == .sinConfirmar)
        #expect(PresentacionEstudio.pesoValido(1))
        #expect(!PresentacionEstudio.pesoValido(3))
        #expect(!PresentacionEstudio.pesoValido(.nan))
    }
}
