//
//  MemoriaUnificadaTests.swift — memoria unificada y `componentes` en Vídeo
//
//  Imagen y Vídeo suman modelo, componentes reales de la plantilla (incluido
//  `modelo_bajo` en Wan 2.2 A14B) y solo las LoRAs activas. El panel
//  `componentes` de Vídeo tiene su propia hoja de confirmación. Las lecturas
//  parten del inventario real de `estudio_recursos_reales.json`; solo se inyecta
//  el codificador de texto instalado que falta para Wan 2.2 A14B.
//

import Foundation
import Testing
@testable import GestorModelos
@testable import GestorModelosCore

@Suite("Memoria unificada y `componentes` en Vídeo", .estadoDePruebaPropio)
@MainActor
struct MemoriaUnificadaTests {
    private let gib = 1024 * 1024 * 1024
    private let wanAltoId = "diffusion_models/huggingface/wan2.2_t2v_high_noise_14B_fp8_scaled.safetensors"

    private func inventarioReal() throws -> [String: Any] {
        let url = try #require(Bundle.module.url(forResource: "estudio_recursos_reales", withExtension: "json"))
        return try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    /// Inventario real más el codificador de texto de Wan 2.2 A14B instalado.
    private func recursosWanInstalado() throws -> RespuestaRecursosGenerar {
        var raiz = try inventarioReal()
        var inventario = try #require(raiz["recursos"] as? [[String: Any]])
        inventario.append([
            "id": "text_encoders/huggingface/umt5_xxl_fp8_e4m3fn_scaled.safetensors",
            "carpeta": "text_encoders",
            "motor": "comfyui",
            "nombre": "umt5_xxl_fp8_e4m3fn_scaled.safetensors",
            "archivo": "umt5_xxl_fp8_e4m3fn_scaled.safetensors",
            "bytes": 6_700_000_000,
            "sha256": String(repeating: "a", count: 64),
            "componente_de": [["plantilla": "wan22-14b-t2v@v1", "componente": "codificador"]]
        ])
        raiz["recursos"] = inventario
        return try JSONDecoder().decode(RespuestaRecursosGenerar.self,
                                        from: JSONSerialization.data(withJSONObject: raiz))
    }

    private func almacenWan() throws -> AlmacenEstudio {
        let almacen = AlmacenEstudio()
        almacen.recursos = try recursosWanInstalado()
        // Sin tareas `componentes` de red en la prueba: el estado se fija a
        // mano.
        almacen.sembrandoCapturaComponentes = true
        almacen.elegirModeloVideo(wanAltoId)
        return almacen
    }

    private func loraPila(bytes: Int) -> LoRAEnPila {
        var lora = LoRAEnPila(id: "loras/prueba/estilo.safetensors", nombre: "estilo",
                              familia: nil, base: nil, sha256: nil)
        lora.bytes = bytes
        return lora
    }

    @Test("La memoria de la receta suma modelo, todos los componentes incluido modelo_bajo y las LoRAs")
    func sumaPiezasYLoras() throws {
        let requisitos = try JSONDecoder().decode(RequisitosMemoriaGenerar.self, from: Data("""
        {"memoria_base_bytes": \(2 * gib), "factor_pesos": 1.0, "memoria_por_mpx_bytes": 0, "cabe_ahora": true}
        """.utf8))
        func pieza(_ bytes: Int, id: String) throws -> RecursoGenerar {
            try JSONDecoder().decode(RecursoGenerar.self, from: Data("""
            {"id": "\(id)", "bytes": \(bytes), "motor": "comfyui"}
            """.utf8))
        }
        let modelo = try pieza(10 * gib, id: "modelo")
        let codificador = try pieza(4 * gib, id: "codificador")
        let modeloBajo = try pieza(9 * gib, id: "modelo_bajo")
        let texto = PlanEstudio.estimacionMemoriaReceta(
            requisitos: requisitos, modelo: modelo, componentes: [codificador, modeloBajo],
            loras: [gib, 2 * gib], ancho: 1024, alto: 1024, esVideo: true)
        // base 2 + pesos (10 + 4 + 9) + LoRAs (1 + 2), en GiB; el modelo_bajo cuenta.
        #expect(texto == "≈ \(FormatoNumeros.memoria(Int64(28 * gib)))")
        let sinBajo = PlanEstudio.estimacionMemoriaReceta(
            requisitos: requisitos, modelo: modelo, componentes: [codificador],
            loras: [gib, 2 * gib], ancho: 1024, alto: 1024, esVideo: true)
        #expect(sinBajo == "≈ \(FormatoNumeros.memoria(Int64(19 * gib)))")
    }

    @Test("Si falta una pieza medida, la memoria dice «sin dato» y no inventa cifra")
    func sinPiezaMedida() throws {
        let requisitos = try JSONDecoder().decode(RequisitosMemoriaGenerar.self, from: Data("""
        {"memoria_base_bytes": \(2 * gib), "factor_pesos": 1.0, "memoria_por_mpx_bytes": 0, "cabe_ahora": true}
        """.utf8))
        let modelo = try JSONDecoder().decode(RecursoGenerar.self, from: Data("""
        {"id": "modelo", "bytes": \(10 * gib), "motor": "comfyui"}
        """.utf8))
        let texto = PlanEstudio.estimacionMemoriaReceta(
            requisitos: requisitos, modelo: modelo, componentes: [nil], loras: [],
            ancho: 1024, alto: 1024, esVideo: false)
        #expect(texto == nil)
    }

    @Test("Wan 2.2 A14B con sus componentes instalados muestra una cifra, no «sin dato»")
    func wanA14BConComponentes() throws {
        let almacen = try almacenWan()
        let memoria = almacen.memoriaEstimadaVideo
        #expect(memoria?.hasPrefix("≈ ") == true)
    }

    @Test("Una LoRA de vídeo desactivada no suma memoria y una activa sí")
    func lorasSoloActivas() throws {
        let almacen = try almacenWan()
        let base = almacen.memoriaEstimadaVideo
        #expect(base != nil)

        almacen.lorasVideo = [loraPila(bytes: 3 * gib)]
        let conLora = almacen.memoriaEstimadaVideo
        #expect(conLora != base)

        almacen.lorasVideo[0].activo = false
        #expect(almacen.memoriaEstimadaVideo == base)
    }

    @Test("«Descargar lo que falta» abre la hoja de la modalidad del panel y no la de la otra")
    func confirmacionDeSuModalidad() throws {
        let almacen = try almacenWan()
        almacen.abrirConfirmacionComponentes(.video)
        #expect(almacen.estadoComponentesVideo.mostrandoConfirmacion)
        #expect(!almacen.estadoComponentesImagen.mostrandoConfirmacion)

        almacen.abrirConfirmacionComponentes(.imagen)
        #expect(almacen.estadoComponentesImagen.mostrandoConfirmacion)
    }

    @Test("Resolver los componentes de Vídeo no reinicia la revisión de Imagen")
    func revisionesB29PorModalidad() throws {
        let almacen = try almacenWan()
        let revisionImagen = almacen.estadoComponentesImagen.revision
        let revisionVideo = almacen.estadoComponentesVideo.revision
        almacen.resolverComponentesVideoSeleccionados()
        #expect(almacen.estadoComponentesVideo.revision == revisionVideo + 1)
        #expect(almacen.estadoComponentesImagen.revision == revisionImagen)
    }

    // En Imagen, MiniMax H3 no puede leer el veredicto ni la familia de su plantilla de
    // vídeo.

    private let h3Id = "diffusion_models/huggingface/minimax_h3_fl2va_pruned_int8_convrot.safetensors"

    /// Inventario real con los requisitos de memoria de MiniMax H3 que indique
    /// `editar`.
    private func recursosH3(_ editar: (inout [String: Any]) -> Void) throws -> RespuestaRecursosGenerar {
        var raiz = try inventarioReal()
        var inventario = try #require(raiz["recursos"] as? [[String: Any]])
        let indice = try #require(inventario.firstIndex { $0["id"] as? String == h3Id })
        editar(&inventario[indice])
        raiz["recursos"] = inventario
        return try JSONDecoder().decode(RespuestaRecursosGenerar.self,
                                        from: JSONSerialization.data(withJSONObject: raiz))
    }

    /// Requisitos de vídeo del MiniMax H3 (plantilla `h3-i2v`): faltan piezas de vídeo y no valen para
    /// Imagen.
    private var requisitosVideoH3: [String: Any] {
        ["plantilla": "h3-i2v", "familia_memoria": "sin-medir-video", "factor_pesos": 1.15,
         "memoria_base_bytes": 2_147_483_648, "memoria_por_mpx_bytes": 730_144_440,
         "cabe_ahora": false, "motivo_cabe": "faltan componentes: codificador, vae_audio, vae_video",
         "con_componentes": []]
    }

    @Test("Imagen no hereda el veredicto ni los requisitos de la plantilla de vídeo de MiniMax H3")
    func imagenNoHeredaRequisitosDeVideo() throws {
        let almacen = AlmacenEstudio()
        almacen.recursos = try recursosH3 { $0["requisitos"] = requisitosVideoH3 }
        almacen.sembrandoCapturaComponentes = true
        almacen.elegirModelo(h3Id)
        #expect(almacen.plantilla?.id == "h3-txt2img")
        #expect(almacen.cabeAhoraImagen == nil)
        #expect(almacen.motivoCabeImagen == nil)
        #expect(almacen.memoriaEstimadaImagen == nil)
    }

    @Test("Imagen usa los requisitos que el backend publica para su plantilla de imagen")
    func imagenUsaSusRequisitos() throws {
        let almacen = AlmacenEstudio()
        almacen.recursos = try recursosH3 {
            $0["requisitos"] = requisitosVideoH3
            $0["requisitos_por_plantilla"] = ["h3-txt2img": [
                "plantilla": "h3-txt2img", "familia_memoria": "h3-imagen", "factor_pesos": 0.3727,
                "memoria_base_bytes": 1_073_741_824, "memoria_por_mpx_bytes": 6_442_450_944,
                "cabe_ahora": true, "motivo_cabe": "sobra memoria para esta receta", "con_componentes": []
            ]]
        }
        almacen.sembrandoCapturaComponentes = true
        almacen.elegirModelo(h3Id)
        #expect(almacen.cabeAhoraImagen == true)
        #expect(almacen.motivoCabeImagen == "sobra memoria para esta receta")
        #expect(!(almacen.motivoCabeImagen ?? "").contains("vae_audio"))
    }

    // El botón «Descargar lo que falta» del panel abre la hoja de la modalidad con la que se creó el panel.

    @Test("El botón del panel de Vídeo abre la hoja de Vídeo, no la de Imagen")
    func botonDelPanelDeVideoAbreSuHoja() throws {
        let almacen = try almacenWan()
        FaltaDelModelo(almacen: almacen, modalidad: .video).pedirDescargaFaltan()
        #expect(almacen.estadoComponentesVideo.mostrandoConfirmacion)
        #expect(!almacen.estadoComponentesImagen.mostrandoConfirmacion)
    }
}
