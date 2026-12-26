//
//  NombreEIconoDeModeloTests.swift — nombres visibles con insignias, siglas que no se
//  estropean, y un icono propio por fabricante o familia (sin el mismo icono
//  para modelos distintos ni el logo de la plataforma de descarga).
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Nombre visible e icono por fabricante", .estadoDePruebaPropio)
struct NombreEIconoDeModeloTests {

    // MARK: Nombre visible

    @Test("El sufijo de repositorio sale del nombre y pasa a insignia GGUF")
    func sufijoDeRepositorio() {
        let v = NombreModelo.visible("Inkling-2-Mini-GSQ-RCO-GGUF")
        #expect(v.nombre == "Inkling 2 Mini")
        #expect(v.insignias == ["GGUF"])
        #expect(v.completo == "Inkling-2-Mini-GSQ-RCO-GGUF")
    }

    @Test("Las siglas MT3 y A3B conservan mayúsculas aunque el backend las publique en minúsculas")
    func siglasConservadas() {
        // El guion lo decide el patrón de la sigla, no el separador: «Hy-MT3», «30B-A3B» salen igual
        // venga el identificador con guiones o con espacios (el nombre que publica el backend).
        #expect(NombreModelo.visible("hy-mt3-30b-a3b").nombre == "Hy-MT3 30B-A3B")
        #expect(NombreModelo.visible("Hy Mt3 30B A3b").nombre == "Hy-MT3 30B-A3B")
    }

    @Test("La cuantización de GGUF pasa a insignia y el extensión .gguf no ensucia el nombre")
    func cuantizacionGguf() {
        let v = NombreModelo.visible("Qwen3.6-27B-Q4_K_M.gguf")
        #expect(v.nombre == "Qwen3.6 27B")
        #expect(v.insignias.contains("Q4_K_M"))
        #expect(v.insignias.contains("GGUF"))
    }

    @Test("El formato MLX y los bits se muestran como insignia")
    func mlxYBits() {
        let v = NombreModelo.visible("mlx-community/Qwen3-4B-4bit")
        #expect(v.nombre == "Qwen3 4B")
        #expect(v.insignias == ["4 bits"])
    }

    @Test("Un archivo sin formato conocido conserva su nombre y capitaliza la primera letra; una palabra de variante empieza con mayúscula")
    func sinFormato() {
        let v = NombreModelo.visible("ace_step_1.5_turbo_aio.safetensors")
        #expect(v.nombre == "ACE-Step 1.5 Turbo AIO")
        #expect(v.insignias == ["safetensors"])
    }

    // MARK: Icono por fabricante o familia

    /// Clave visual de un modelo: el logo empaquetado si hay uno; si no, su monograma.
    private func claveVisual(_ id: String, _ nombre: String) -> String {
        if let archivo = LogoProveedor.archivo(para: id) ?? LogoProveedor.archivo(para: nombre) {
            return "logo:\(archivo)"
        }
        return "monograma:\(NombreModelo.monograma(id: id, nombre: nombre) ?? "generico")"
    }

    @Test("Los modelos de una captura real no comparten icono entre fabricantes distintos")
    func sinIconosCompartidos() {
        let casos: [(id: String, nombre: String, fabricante: String)] = [
            ("diffusion_models/huggingface/flux1-krea-dev_fp8_scaled.safetensors", "flux1-krea-dev fp8 scaled", "bfl"),
            ("diffusion_models/huggingface/flux3-image-klein-base-int8-convrot.safetensors", "flux3-image-klein-base-int8-convrot", "bfl"),
            ("ace-step-1.5", "ace step 1.5 turbo aio", "ace"),
            ("embeddinggemma-2", "EmbeddingGemma 2", "gemma"),
            ("haru-4b", "Haru-4B", "haru"),
            ("hy-mt3-30b-a3b", "Hy Mt3 30B A3b", "tencent"),
            ("ternary-bonsai-2.5-27b", "Ternary Bonsai 2.5 27B", "orca"),
            ("idol", "IDOL", "idol"),
        ]
        let claves = casos.map { claveVisual($0.id, $0.nombre) }
        // Ningún modelo cae en el icono de la plataforma de descarga ni en el genérico.
        #expect(!claves.contains("logo:huggingface.png"))
        #expect(!claves.contains { $0.hasSuffix("generico") })
        // Familias distintas, iconos distintos.
        #expect(Set(claves).count == casos.count - 1, "solo flux1 y flux3 comparten fabricante")
        #expect(claveVisual(casos[0].id, casos[0].nombre) == claveVisual(casos[1].id, casos[1].nombre))
    }

    @Test("Hy resuelve a Tencent y EmbeddingGemma a Gemma")
    func fabricantesConocidos() {
        #expect(LogoProveedor.archivo(para: "hy-mt3-30b-a3b") == "tencent")
        #expect(LogoProveedor.archivo(para: "embeddinggemma-2") == "gemma")
        #expect(LogoProveedor.archivo(para: "diffusion_models/huggingface/flux1-krea-dev.safetensors") == "bfl")
    }

    @Test("La carpeta de descarga no decide el fabricante")
    func origenNoEsFabricante() {
        #expect(LogoProveedor.archivo(para: "hf:mlx-community/unknown-model") == nil)
        #expect(NombreModelo.iniciales(de: "diffusion_models/huggingface/ace.safetensors") == nil)
    }

    @Test("El monograma de familia usa las iniciales de sus palabras o las dos primeras letras")
    func monogramaDeFamilia() {
        #expect(NombreModelo.monograma(id: "ace-step-1.5", nombre: "ace step 1.5 turbo aio") == "AS")
        #expect(NombreModelo.monograma(id: "haru-4b", nombre: "Haru-4B") == "HA")
        #expect(NombreModelo.monograma(id: "idol", nombre: "IDOL") == "ID")
        #expect(NombreModelo.monograma(id: "krea2-turbo-convrot", nombre: "Krea2 turbo convrot") == "KR")
        #expect(NombreModelo.monograma(id: "OsaurusAI/Inkling-2-Mini", nombre: nil) == "OA")
    }

    // MARK: Recorte, contexto e inspector

    @Test("El nombre largo se recorta con «…» y conserva el completo para el tooltip")
    func recorteConElipsis() {
        let v = NombreModelo.visible("flux3-image-klein-base-int8-convrot.safetensors")
        let corto = v.recortado(maximo: 20)
        #expect(corto.hasSuffix("…"))
        #expect(corto.count == 20)
        #expect(v.completo == "flux3-image-klein-base-int8-convrot.safetensors")
        #expect(NombreModelo.visible("Qwen").recortado(maximo: 20) == "Qwen")
    }

    @Test("El contexto lleva su unidad y el modo de razonamiento se lee en español")
    func valoresPresentables() {
        #expect(PresentacionInspector.razonamiento("auto") == "Automático")
        #expect(PresentacionInspector.razonamiento("off") == "Desactivado")
        #expect(PresentacionInspector.razonamiento(nil) == "Sin dato")
        #expect(PresentacionInspector.razonamiento("modo-raro") == "modo-raro")
    }

    @Test("Las carpetas con espacios son familias: DreamShaper tiene el mismo monograma en SD 1.5 y en SDXL")
    func familiaDreamShaper() {
        let sd15 = "checkpoints/SD 1.5/DreamShaper8_pruned.safetensors"
        let xl = "checkpoints/SDXL Lightning/DreamShaperXL_Turbo-Lightning.safetensors"
        #expect(NombreModelo.iniciales(de: sd15) == nil)
        #expect(NombreModelo.iniciales(de: xl) == nil)
        #expect(NombreModelo.monograma(id: sd15, nombre: "DreamShaper8 pruned") == "DS")
        #expect(NombreModelo.monograma(id: xl, nombre: "DreamShaper XL Turbo Lightning") == "DS")
    }
}
