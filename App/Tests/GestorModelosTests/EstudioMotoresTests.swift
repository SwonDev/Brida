//
//  EstudioMotoresTests.swift — ComfyUI por defecto y MFLUX para FLUX
//
//  Funciones puras y fixtures reales del inventario; ninguna prueba genera,
//  descarga ni arranca un motor.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("ComfyUI por defecto y MFLUX para FLUX", .estadoDePruebaPropio)
struct EstudioMotoresTests {
    @Test("Las familias de modelos se presentan con nombres legibles")
    func familiaVisible() {
        #expect(NombreFamiliaEstudio.visible("sd15") == "Stable Diffusion 1.5")
        #expect(NombreFamiliaEstudio.visible("sd15-txt2img") == "Stable Diffusion 1.5")
        #expect(NombreFamiliaEstudio.visible("sdxl") == "Stable Diffusion XL")
        #expect(NombreFamiliaEstudio.visible(" ") == nil)
    }

    private func real() throws -> RespuestaRecursosGenerar {
        try Fixture.decodificar(RespuestaRecursosGenerar.self, "generar_recursos_real")
    }

    /// Inventario real más un checkpoint ComfyUI de la familia `flux`. Con
    /// `pesoMFLUX` añade además el repo convertido para MFLUX, que es lo que
    /// publica el backend cuando esa familia está convertida.
    private func conCheckpointFlux(pesoMFLUX: Bool) throws -> RespuestaRecursosGenerar {
        var objeto = try Fixture.objeto("generar_recursos_real")
        var recs = try #require(objeto["recursos"] as? [[String: Any]])
        recs.append([
            "id": "checkpoints/flux/flux-dev.safetensors", "carpeta": "checkpoints",
            "motor": "comfyui", "nombre": "flux-dev.safetensors",
            "archivo": "flux-dev.safetensors", "bytes": 12_000_000_000,
            "sha256": "def", "familia": "flux", "verificado": true,
            "palabras": [], "plantillas": ["flux-txt2img@v1"],
        ])
        if pesoMFLUX {
            recs.append([
                "id": "hf:mflux-community/flux-dev-mflux-q4@abc", "carpeta": "huggingface",
                "motor": "mflux", "nombre": "mflux-community/flux-dev-mflux-q4",
                "bytes": 6_000_000_000, "revision": "abc", "familia": "flux",
                "verificado": true, "palabras": [], "plantillas": ["mflux-flux@v1"],
            ])
        }
        objeto["recursos"] = recs
        return try JSONDecoder().decode(RespuestaRecursosGenerar.self, from: Fixture.datos(objeto))
    }

    private func conPesoMFLUX() throws -> RespuestaRecursosGenerar {
        try conCheckpointFlux(pesoMFLUX: true)
    }

    private func sinPesoMFLUX() throws -> RespuestaRecursosGenerar {
        try conCheckpointFlux(pesoMFLUX: false)
    }

    @Test("La ficha muestra el motor que ejecutará el modelo, no su nombre de archivo")
    func motorVisible() throws {
        let r = try real()
        let comfy = try #require(PlanEstudio.modelos(r, modo: .txt2img).first { $0.motor == "comfyui" })
        #expect(PlanEstudio.motorVisible(comfy) == "ComfyUI")
        let mflux = try #require(PlanEstudio.modelos(r, modo: .txt2img).first { $0.motor == "mflux" })
        #expect(PlanEstudio.motorVisible(mflux) == "MFLUX")
    }

    @Test("Un FLUX compatible declara MFLUX y la ruta se ofrece con peso instalado")
    func rutaMFLUXCompatible() throws {
        let r = try conPesoMFLUX()
        let comfy = try #require(PlanEstudio.modelos(r, modo: .txt2img)
            .first { $0.motor == "comfyui" && $0.familia == "flux" })
        let alternativa = PlanEstudio.recursoMFLUX(paraFamilia: comfy.familia, modo: .txt2img,
                                                   en: r, distintosDe: comfy.id)
        let mflux = try #require(alternativa)
        #expect(mflux.motor == "mflux")
        #expect(mflux.familia == "flux")
        #expect(PlanEstudio.motivoSinMFLUX(comfy, modo: .txt2img, en: r) == nil)
        let nota = try #require(PlanEstudio.notaMotorAlternativo(comfy, modo: .txt2img, en: r))
        // El texto visible no muestra el nombre técnico del motor ni de la plantilla.
        #expect(nota.contains("generación rápida"))
        #expect(!nota.contains("MFLUX") && !nota.contains("mflux-flux@v1"))
    }

    @Test("Un FLUX no declarado por MFLUX no ofrece el botón y explica el motivo")
    func familiaSinMFLUX() throws {
        let r = try real()
        // sdxl no la declara MFLUX: no hay botón ni nota de alternativa.
        let sdxl = try #require(PlanEstudio.modelos(r, modo: .txt2img).first { $0.familia == "sdxl" })
        #expect(PlanEstudio.recursoMFLUX(paraFamilia: sdxl.familia, modo: .txt2img, en: r,
                                        distintosDe: sdxl.id) == nil)
        let motivo = try #require(PlanEstudio.motivoSinMFLUX(sdxl, modo: .txt2img, en: r))
        #expect(motivo.contains("No hay una vía alternativa compatible"))
        #expect(PlanEstudio.notaMotorAlternativo(sdxl, modo: .txt2img, en: r) == nil)
    }

    @Test("Sin peso MFLUX instalado se explica y no hay botón; nunca se descarga")
    func familiaSinPesoMFLUX() throws {
        let r = try sinPesoMFLUX()
        let comfy = try #require(PlanEstudio.modelos(r, modo: .txt2img)
            .first { $0.motor == "comfyui" && $0.familia == "flux" })
        #expect(PlanEstudio.recursoMFLUX(paraFamilia: comfy.familia, modo: .txt2img, en: r,
                                        distintosDe: comfy.id) == nil)
        let motivo = try #require(PlanEstudio.motivoSinMFLUX(comfy, modo: .txt2img, en: r))
        #expect(motivo.contains("No hay un modelo alternativo instalado"))
        #expect(motivo.contains("no descarga componentes sin confirmación"))
    }

    @Test("La compatibilidad se lee de plantillas y recursos, con su runtime")
    func compatibilidadDeclarada() throws {
        let r = try conPesoMFLUX()
        let motores = PlanEstudio.compatibilidadMotores(paraFamilia: "flux", modo: .txt2img, en: r)
        let ids = motores.map(\.motor)
        #expect(ids.contains("comfyui"))
        #expect(ids.contains("mflux"))
        let mflux = try #require(motores.first { $0.motor == "mflux" })
        #expect(mflux.plantillas == ["mflux-flux@v1"])
        #expect(mflux.tienePesoInstalado)
        // Una familia sin plantilla no inventa compatibilidad.
        #expect(PlanEstudio.compatibilidadMotores(paraFamilia: "inexistente", modo: .txt2img, en: r).isEmpty)
        #expect(PlanEstudio.compatibilidadMotores(paraFamilia: nil, modo: .txt2img, en: r).isEmpty)
    }

    @Test("La cuantización llega del backend o dice «sin dato»; jamás del nombre")
    func cuantizacionHonesta() throws {
        let real = try real()
        let modelo = try #require(PlanEstudio.modelos(real, modo: .txt2img).first { $0.motor == "comfyui" })
        #expect(PlanEstudio.textoCuantizacion(modelo) == "sin dato")
        #expect(PlanEstudio.cuantizacionDeclarada(modelo) == nil)
        let sintetico = try Fixture.decodificar(
            RespuestaRecursosGenerar.self, "generar_recursos_video_lora_incompatible")
        let conDato = try #require(PlanEstudio.modelosVideo(sintetico, modo: .txt2vid).first)
        #expect(PlanEstudio.textoCuantizacion(conDato) == "int8")
    }

    @Test("Elegir la alternativa MFLUX no instala ni cambia la plantilla de otro motor")
    @MainActor
    func cambioDeMotor() throws {
        let almacen = AlmacenEstudio()
        almacen.recursos = try conPesoMFLUX()
        let comfy = try #require(PlanEstudio.modelos(almacen.recursos!, modo: .txt2img)
            .first { $0.motor == "comfyui" && $0.familia == "flux" })
        almacen.elegirModelo(comfy.id)
        #expect(almacen.modelo?.motor == "comfyui")
        let alternativa = try #require(almacen.alternativaMFLUX)
        almacen.elegirModelo(alternativa.id)
        #expect(almacen.modelo?.motor == "mflux")
        // La identidad que exige MFLUX es revisión, no sha256.
        let plantilla = try #require(almacen.plantilla)
        #expect(plantilla.motor == "mflux")
        let entrada = PlanEstudio.entrada(modelo: almacen.modelo, plantilla: plantilla,
                                          prompt: "un faro", negativo: "",
                                          parametros: almacen.parametros, semilla: nil, loras: [])
        let datos = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(entrada)) as? [String: Any])
        let modeloJson = try #require(datos["modelo"] as? [String: Any])
        #expect(modeloJson["revision"] as? String == "abc")
        #expect(modeloJson["sha256"] == nil)
    }

    @Test("La salida sigue siendo efímera hasta guardar y no desplaza una sesión activa")
    func efimeraYGuardar() throws {
        let r = try real()
        let modelo = try #require(PlanEstudio.modelos(r, modo: .txt2img).first { $0.motor == "mflux" })
        let plantilla = try #require(PlanEstudio.plantilla(para: modelo, en: r, modo: .txt2img))
        let entrada = PlanEstudio.entrada(modelo: modelo, plantilla: plantilla, prompt: "x", negativo: "",
                                          parametros: PlanEstudio.inicial(plantilla, perfil: nil),
                                          semilla: nil, loras: [])
        let json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(entrada)) as? [String: Any])
        #expect(json["efimero"] as? Bool == true)
        // Guardar y descartar siguen siendo acciones firmadas separadas de
        // `generar`.
        #expect(OrdenBackend.generarGuardar.argumentos == ["generar", "guardar", "--json-stdin"])
        #expect(OrdenBackend.generarDescartar.argumentos == ["generar", "descartar", "--json-stdin"])
    }
}
