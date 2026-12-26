//
//  NombresSiglasTests — siglas y tamaños en los nombres de modelo y de motor, y los
//  ganchos de captura de la Ficha y del editor de Perfiles.
//
//  Los casos salen del catálogo real (Tests/Fixtures/inventario/inventario-real.json,
//  ContratosReales/motores.json y muestra_motores_descubrir.json), no se inventan. Una
//  sigla (MT3, A3B, MLX, LM, GGUF, TTS, VL, MoE…) conserva sus mayúsculas, un tamaño
//  (30B, 0.5B) queda en mayúscula y un guion que une una sigla a la palabra anterior se
//  conserva («Hy-MT3», «30B-A3B», «MLX-LM»).
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

/// Un identificador del catálogo y el nombre visible que debe mostrar.
struct CasoNombre: Sendable {
    let entrada: String
    let nombre: String
}

nonisolated(unsafe) private let casosNombreP3: [CasoNombre] = [
    // Siglas de familia y variante: el guion une MT3, VL y MoE a la palabra anterior, y A3B a un tamaño.
    CasoNombre(entrada: "hy-mt3-30b-a3b", nombre: "Hy-MT3 30B-A3B"),
    CasoNombre(entrada: "Hy Mt3 30B A3b", nombre: "Hy-MT3 30B-A3B"),
    CasoNombre(entrada: "Hy-MT3 30B-A3B (traducción)", nombre: "Hy-MT3 30B-A3B (traducción)"),
    CasoNombre(entrada: "Qwen3-VL-8B-Instruct", nombre: "Qwen3-VL 8B Instruct"),
    CasoNombre(entrada: "Qwen3-MoE-30B-A3B", nombre: "Qwen3-MoE 30B-A3B"),
    // TTS y XL nunca llevan guion: el guion solo une las siglas de familia y variante.
    CasoNombre(entrada: "mlx-community/Qwen3-TTS-12Hz-1.7B-Base-bf16", nombre: "Qwen3 TTS 12Hz 1.7B Base"),
    CasoNombre(entrada: "Kokoro-TTS", nombre: "Kokoro TTS"),
    CasoNombre(entrada: "stable-diffusion-xl-base", nombre: "Stable Diffusion XL Base"),
    CasoNombre(entrada: "sd-xl-base", nombre: "SD XL Base"),
    CasoNombre(entrada: "dreamshaper-xl", nombre: "DreamShaper XL"),
    CasoNombre(entrada: "wan2.2-t2v-a14b", nombre: "Wan2.2 T2V A14B"),
    CasoNombre(entrada: "mlx-community/Kokoro-82M-bf16", nombre: "Kokoro 82M"),
    // Familia y variante sin siglas: el guion pasa a espacio y cada palabra empieza con mayúscula.
    CasoNombre(entrada: "hy4-flash", nombre: "Hy4 Flash"),
    CasoNombre(entrada: "inkling-2-mini-afinado", nombre: "Inkling 2 Mini Afinado"),
    CasoNombre(entrada: "ternary-bonsai-2.5-27b", nombre: "Ternary Bonsai 2.5 27B"),
    CasoNombre(entrada: "qwen3.8-flash-next", nombre: "Qwen3.8 Flash Next"),
    CasoNombre(entrada: "qwen3.5-0.8b", nombre: "Qwen3.5 0.8B"),
    CasoNombre(entrada: "Haru-4B", nombre: "Haru 4B"),
    CasoNombre(entrada: "z-image-turbo", nombre: "Z Image Turbo"),
    CasoNombre(entrada: "whisper-large-v3-turbo", nombre: "Whisper Large v3 Turbo"),
    CasoNombre(entrada: "ace-step-1.5-turbo-aio", nombre: "ACE-Step 1.5 Turbo AIO"),
    CasoNombre(entrada: "Comfy-Org/ACE-Step-1.5", nombre: "ACE-Step 1.5"),
    CasoNombre(entrada: "flux3-image-klein-base-int8-convrot", nombre: "Flux 3 Image Klein Base"),
    CasoNombre(entrada: "mlx-community/MiniMax-Music3-mxfp8", nombre: "MiniMax Music 3"),
    CasoNombre(entrada: "krea2-turbo-convrot", nombre: "Krea 2 Turbo"),
    // Tamaño con decimales: «0.5b» pasa a «0.5B». Una cuantización no ensucia el nombre.
    CasoNombre(entrada: "qwen2.5-0.5b-instruct", nombre: "Qwen2.5 0.5B Instruct"),
    CasoNombre(entrada: "qwen2.5-0.5b-instruct-4bit", nombre: "Qwen2.5 0.5B Instruct"),
    CasoNombre(entrada: "Qwen2.5-0.5B-Instruct-GGUF", nombre: "Qwen2.5 0.5B Instruct"),
    CasoNombre(entrada: "Qwen2.5 0.5B Instruct 4bit", nombre: "Qwen2.5 0.5B Instruct"),
    CasoNombre(entrada: "mlx-community/Qwen3-4B-4bit", nombre: "Qwen3 4B"),
    CasoNombre(entrada: "Inkling 2 Mini", nombre: "Inkling 2 Mini"),
    // GGUF con cuantización del tipo UD: el sufijo no entra en el nombre (regresión).
    CasoNombre(entrada: "Qwen3-8B-UD-Q4_K_XL.gguf", nombre: "Qwen3 8B"),
    CasoNombre(entrada: "Qwen3-8B-UD-Q2_K_XL.gguf", nombre: "Qwen3 8B"),
    CasoNombre(entrada: "Qwen3-8B-UD-Q3_K_XL.gguf", nombre: "Qwen3 8B"),
    CasoNombre(entrada: "Qwen3-8B-UD-Q5_K_XL.gguf", nombre: "Qwen3 8B"),
    CasoNombre(entrada: "Qwen3-8B-UD-Q6_K_XL.gguf", nombre: "Qwen3 8B"),
    CasoNombre(entrada: "Qwen3-8B-UD-Q8_K_XL.gguf", nombre: "Qwen3 8B"),
    CasoNombre(entrada: "Qwen3.6-27B-Q4_K_M.gguf", nombre: "Qwen3.6 27B"),
    // Archivos de pesos con cuantización técnica y formato: la etiqueta sale del nombre.
    CasoNombre(entrada: "krea2_turbo_int8_convrot.safetensors", nombre: "Krea 2 Turbo"),
    CasoNombre(entrada: "flux1-krea-dev_fp8_scaled.safetensors", nombre: "Flux1 Krea Dev"),
    CasoNombre(entrada: "ace_step_1.5_turbo_aio.safetensors", nombre: "ACE-Step 1.5 Turbo AIO"),
    CasoNombre(entrada: "Inkling-2-Mini-GSQ-RCO-GGUF", nombre: "Inkling 2 Mini"),
    // La precisión de oMLX (oQ8, oQ4h) es una insignia, como las demás; x4plus es parte del nombre y va sin capitalizar.
    CasoNombre(entrada: "Qwen3-8B-oQ8", nombre: "Qwen3 8B"),
    CasoNombre(entrada: "Qwen3-8B-oQ4h", nombre: "Qwen3 8B"),
    CasoNombre(entrada: "RealESRGAN_x4plus_anime_6B", nombre: "RealESRGAN x4plus Anime 6B"),
    // Qwen3 TTS y Qwen3-VL: la sigla pegada al número se separa, como las demás siglas de familia.
    CasoNombre(entrada: "qwen3tts", nombre: "Qwen3 TTS"),
    CasoNombre(entrada: "Qwen3vl 32B", nombre: "Qwen3-VL 32B"),
]

/// Motores del catálogo real y motores desconocidos que deben humanizarse sin id crudo.
struct CasoMotor: Sendable {
    let id: String
    let nombre: String
}

nonisolated(unsafe) private let casosMotorP3: [CasoMotor] = [
    CasoMotor(id: "mlx-lm", nombre: "MLX-LM"),
    CasoMotor(id: "omlx", nombre: "oMLX"),
    CasoMotor(id: "mlx-serve", nombre: "MLX-Serve"),
    CasoMotor(id: "llamacpp", nombre: "llama.cpp"),
    CasoMotor(id: "vllm-mlx", nombre: "vllm-mlx"),
    CasoMotor(id: "laya-mlx", nombre: "Laya"),
    CasoMotor(id: "nuevo-lm", nombre: "Nuevo LM"),
    CasoMotor(id: "nuevo-vl", nombre: "Nuevo VL"),
]

@MainActor
@Suite("Siglas y tamaños en nombres de modelo y de motor", .estadoDePruebaPropio)
struct NombresSiglasTests {

    @Test("La app, Python y Rust llaman igual a un modelo")
    func casosCompartidos() throws {
        let repo = (0..<4).reduce(URL(fileURLWithPath: #filePath)) { ruta, _ in ruta.deletingLastPathComponent() }
        let casos = try JSONDecoder().decode([[String]].self, from: Data(
            contentsOf: repo.appending(path: "backend/gestor_modelos/fixtures_prueba/nombres-modelo.json")))
        #expect(!casos.isEmpty)
        for caso in casos { #expect(NombreModelo.visible(caso[0]).nombre == caso[1], "\(caso[0])") }
    }

    @Test("Cada identificador del catálogo real se muestra con sus siglas, tamaños y guiones", arguments: casosNombreP3)
    func nombreDelCatalogo(_ caso: CasoNombre) {
        #expect(NombreModelo.visible(caso.entrada).nombre == caso.nombre)
    }

    @Test("Un formato y una cuantización del catálogo pasan a insignia y no ensucian el nombre")
    func insigniasDelCatalogo() {
        #expect(NombreModelo.visible("qwen2.5-0.5b-instruct-4bit").insignias == ["4 bits"])
        #expect(NombreModelo.visible("Qwen2.5-0.5B-Instruct-GGUF").insignias == ["GGUF"])
        #expect(NombreModelo.visible("mlx-community/Qwen3-TTS-12Hz-1.7B-Base-bf16").insignias == ["BF16"])
    }

    @Test("Cada motor del catálogo y cada motor desconocido se muestra con su nombre presentable", arguments: casosMotorP3)
    func nombreDeMotor(_ caso: CasoMotor) {
        #expect(NombreModelo.motorPresentable(caso.id) == caso.nombre)
    }

    @Test("En un texto libre, MLX-LM se muestra con su nombre y no con el id crudo")
    func motorEnTextoLibre() {
        #expect(NombreModelo.textoConMotores("mlx-lm activo") == "MLX-LM activo")
        #expect(NombreModelo.textoConMotores("mlx-community/modelo") == "mlx-community/modelo")
    }

    @Test("El nombre del catálogo y el del id dan el mismo nombre visible: Inicio y Perfiles coinciden")
    func unaSolaFuenteParaElNombre() {
        #expect(PresentacionEvento.nombreDeModelo(nombre: "Hy Mt3 30B A3b", id: "hy-mt3-30b-a3b") == "Hy-MT3 30B-A3B")
        #expect(PresentacionEvento.nombreDeModelo(nombre: nil, id: "hy-mt3-30b-a3b") == "Hy-MT3 30B-A3B")
        #expect(PresentacionEvento.nombreDeModelo(nombre: "MiniMax Music 3", id: "x") == "MiniMax Music 3")
    }

    @Test("«MFLUX» y «Ternary Bonsai» conservan su grafía de marca, venga el id en minúsculas o con el nombre del catálogo")
    func marcasDeFabricanteYMotor() {
        #expect(NombreModelo.visible("flux2-klein-4b-mflux").nombre == "Flux2 Klein 4B MFLUX")
        #expect(NombreModelo.visible("Flux2 Klein 4B MFLUX").nombre == "Flux2 Klein 4B MFLUX")
        #expect(NombreModelo.visible("mflux-community/flux2-klein-4b-mflux-q4").nombre == "Flux2 Klein 4B MFLUX")
        #expect(NombreModelo.visible("mflux-community/flux2-klein-4b-mflux-q4").insignias == ["Q4"])
        #expect(NombreModelo.visible("ternary-bonsai-2.5-27b").nombre == "Ternary Bonsai 2.5 27B")
        #expect(NombreModelo.visible("Ternary Bonsai 2.5 27B").nombre == "Ternary Bonsai 2.5 27B")
    }

    @Test("Dos variantes del mismo modelo se distinguen por su insignia de formato: no hay filas idénticas")
    func variantesDistinguibles() {
        let base = NombreModelo.visible("qwen2.5-0.5b-instruct")
        let cuantizada = NombreModelo.visible("qwen2.5-0.5b-instruct-4bit")
        #expect(base.nombre == cuantizada.nombre)
        #expect(base.insignias != cuantizada.insignias)
    }

    // MARK: Ganchos de captura

    @Test("--editar=<id> abre el editor de Perfiles de ese modelo")
    func ganchoEditorPerfiles() {
        let argumentos = ["--seccion=perfiles", "--editar=hy4-flash"]
        #expect(ArgumentosCaptura.valor("editar", en: argumentos) == "hy4-flash")
        #expect(ArgumentosCaptura.valor("editar", en: ["--seccion=perfiles"]) == nil)
    }

    @Test("--ficha=<id> abre la Ficha de ese modelo; --inspector=cerrado la oculta")
    func ganchoFicha() {
        #expect(ArgumentosCaptura.fichaInicial(en: ["--seccion=inventario", "--ficha=hy4-flash"]) == "hy4-flash")
        #expect(ArgumentosCaptura.fichaInicial(en: ["--ficha=hy4-flash", "--inspector=cerrado"]) == nil)
    }
}
