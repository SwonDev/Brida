//
//  EstudioEtapa2Tests.swift — Estudio contra el contrato real de `generar`
//
//  El fixture es la salida real de `modelos-control generar-recursos --json`
//  leída en solo lectura. Ninguna prueba lanza una generación ni escribe en
//  la biblioteca: la máscara se exporta a un directorio temporal.
//

import Foundation
@testable import GestorModelos
import GestorModelosCore
import Testing

@Suite("Contrato `generar`", .estadoDePruebaPropio)
struct VideoContratoTests {
    private func recursos() throws -> RespuestaRecursosGenerar {
        try Fixture.decodificar(RespuestaRecursosGenerar.self, "generar_recursos_etapa2_real")
    }

    @Test("El inventario declara límites sin tope de LoRA, aplica_lora y los cuatro modos de imagen")
    func inventario() throws {
        let r = try recursos()
        #expect(r.limites?.lorasMax == nil)
        #expect(r.limites?.entradaBytesMax == 33_554_432)
        #expect(r.motores["comfyui"]?.aplicaLora == true)
        #expect(r.motores["mflux"]?.aplicaLora == true)
        let modos = Set(r.plantillas.filter { $0.tipo == .imagen }.map(\.modo))
        #expect(modos.isSuperset(of: [.txt2img, .img2img, .inpaint, .upscale]))
        let inpaint = try #require(r.plantilla("sdxl-inpaint@v1"))
        #expect(inpaint.entradasRequeridas == ["imagen", "mascara"])
        #expect(inpaint.requiereModelo && inpaint.requierePrompt && inpaint.admiteLoras)
        let simple = try #require(r.plantilla("upscale-simple@v1"))
        #expect(!simple.requiereModelo && !simple.requierePrompt && !simple.admiteLoras)
    }

    @Test("Los recursos se filtran por modo y la familia decide la compatibilidad LoRA")
    func modelosYLoRA() throws {
        let r = try recursos()
        #expect(PlanEstudio.modelos(r, modo: .img2img).contains { $0.familia == "sdxl" })
        #expect(PlanEstudio.modelos(r, modo: .upscale).contains { $0.carpeta == "upscale_models" })
        let plantilla = try #require(r.plantilla("sdxl-img2img@v1"))
        let modelo = try #require(PlanEstudio.modelos(r, modo: .img2img).first { $0.familia == "sdxl" })
        let compatibles = PlanEstudio.lorasCompatibles(para: plantilla, modeloId: modelo.id, en: r)
        #expect(compatibles.isEmpty, "Sin compatible_con publicado no se infiere compatibilidad por familia o plantilla.")
        #expect(PlanEstudio.lorasCompatibles(para: try #require(r.plantilla("upscale-simple@v1")),
                                             modeloId: modelo.id, en: r).isEmpty)
    }

    @Test("Los parámetros iniciales salen de la plantilla de cada modo")
    func parametrosPorModo() throws {
        let r = try recursos()
        let img2img = try #require(r.plantilla("sdxl-img2img@v1"))
        let p1 = PlanEstudio.inicial(img2img, perfil: nil)
        #expect(p1.denoise == 0.6)
        #expect(p1.ancho == 1024) // la plantilla no declara resolución: se conserva la reserva
        let simple = try #require(r.plantilla("upscale-simple@v1"))
        let p2 = PlanEstudio.inicial(simple, perfil: nil)
        #expect(p2.factor == 2 && p2.metodo == "lanczos")
    }

    @Test("La entrada serializa roles y rutas, pesos de LoRA y modelo null cuando no hace falta")
    func serializacion() throws {
        let r = try recursos()
        let plantilla = try #require(r.plantilla("upscale-simple@v1"))
        let entrada = PlanEstudio.entrada(
            modelo: nil, plantilla: plantilla, prompt: "", negativo: "",
            parametros: PlanEstudio.inicial(plantilla, perfil: nil), semilla: nil,
            loras: [], modo: .upscale,
            entradas: [EntradaImagenGenerar(rol: "imagen", ruta: "/volumen-simulado/AI/generaciones/entradas/x/imagen.png")]
        )
        let datos = try JSONEncoder().encode(entrada)
        let json = try #require(JSONSerialization.jsonObject(with: datos) as? [String: Any])
        #expect(json["modo"] as? String == "upscale")
        #expect(json["modelo"] is NSNull)
        let entradas = try #require(json["entradas"] as? [[String: Any]])
        #expect(entradas.count == 1)
        #expect(entradas.first?["rol"] as? String == "imagen")

        let imagen = try #require(PlanEstudio.modelos(r, modo: .img2img).first { $0.familia == "sdxl" })
        let plantillaImagen = try #require(PlanEstudio.plantilla(para: imagen, en: r, modo: .img2img))
        let conLoRA = PlanEstudio.entrada(
            modelo: imagen, plantilla: plantillaImagen, prompt: "un faro", negativo: "",
            parametros: PlanEstudio.inicial(plantillaImagen, perfil: nil), semilla: 7,
            loras: [LoRAEnPila(id: "lora", nombre: "XL", familia: "sdxl", base: "SDXL",
                               sha256: "abc", peso: 0.8, pesoClip: -0.5)],
            modo: .img2img, aplicaLoRA: true
        )
        let datos2 = try JSONEncoder().encode(conLoRA)
        let json2 = try #require(JSONSerialization.jsonObject(with: datos2) as? [String: Any])
        let loras = try #require(json2["loras"] as? [[String: Any]])
        #expect(loras.first?["peso_modelo"] as? Double == 0.8)
        #expect(loras.first?["peso_clip"] as? Double == -0.5)
        let parametros = try #require(json2["parametros"] as? [String: Any])
        #expect(parametros["denoise"] != nil)
        #expect(parametros["ancho"] == nil)
    }
}

@Suite("Imagen de entrada, firma y máscara", .estadoDePruebaPropio)
struct EntradaTests {
    private func inyectarComponentesCompletos(_ almacen: AlmacenEstudio) throws {
        var objeto = try Fixture.objeto("componentes_completo_real")
        let flujo = try #require(almacen.plantilla?.id)
        objeto["modelo"] = almacen.modeloId
        objeto["flujo"] = flujo
        objeto["plantillas"] = [flujo]
        almacen.respuestaComponentes = try JSONDecoder().decode(
            RespuestaComponentes.self, from: Fixture.datos(objeto))
    }

    @Test("La firma decide el mime, no la extensión")
    func firma() {
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        let jpg = Data([0xFF, 0xD8, 0xFF, 0xE0])
        let webp = Data([0x52, 0x49, 0x46, 0x46, 0x00, 0x00, 0x00, 0x00, 0x57, 0x45, 0x42, 0x50])
        #expect(FirmaImagenEntrada.mime(png) == "image/png")
        #expect(FirmaImagenEntrada.mime(jpg) == "image/jpeg")
        #expect(FirmaImagenEntrada.mime(webp) == "image/webp")
        #expect(FirmaImagenEntrada.mime(Data([1, 2, 3])) == nil)
    }

    @Test("El bloqueo explica qué falta en cada modo")
    func motivos() throws {
        let almacen = AlmacenEstudio()
        almacen.recursos = try Fixture.decodificar(
            RespuestaRecursosGenerar.self, "generar_recursos_etapa2_real")
        let recursos = try #require(almacen.recursos)
        almacen.modoImagen = .txt2img
        let modelo = try #require(almacen.modelos.first {
            PlanEstudio.plantilla(para: $0, en: recursos, modo: .txt2img) != nil
        })
        // Este caso prueba bloqueos de prompt y máscara; los componentes
        // `componentes` completos proceden de la fixture real, sin consultar el
        // backend.
        almacen.sembrandoCapturaComponentes = true
        almacen.elegirModelo(modelo.id)
        try inyectarComponentesCompletos(almacen)
        #expect(almacen.motivoBloqueo == "Escribe lo que quieres ver.")
        almacen.prompt = "un faro"
        #expect(almacen.motivoBloqueo == nil)
        almacen.elegirModo(.inpaint)
        try inyectarComponentesCompletos(almacen)
        #expect(almacen.motivoBloqueo == "Elige una imagen de entrada.")
        almacen.entradaImagen = EntradaImagenEstudio(
            id: "x", ruta: "/volumen-simulado/AI/generaciones/imagen/x.png",
            nombre: "x.png", bytes: 1024, mime: "image/png", desdeGaleria: true)
        #expect(almacen.motivoBloqueo == "Pinta la zona que quieres repintar.")
        almacen.mascara.pintar(x: 0.5, y: 0.5)
        #expect(almacen.motivoBloqueo == nil)
    }
}
