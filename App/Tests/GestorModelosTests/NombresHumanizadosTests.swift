//
//  NombresHumanizadosTests — los ids crudos de modelo no se muestran como título.
//
//  Cubre la etiqueta de título y ayuda que usan Recomendados, Planificar, Magnitude,
//  Harnesses, Retención, Chat y Voz; el título de un favorito (los guardados antiguos
//  se humanizan al mostrarlos); y los nombres de Servidores, que deben distinguirse
//  cuando dos endpoints comparten modelo y motor.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Ids crudos humanizados", .estadoDePruebaPropio)
struct NombresHumanizadosTests {
    /// El título nunca es el id crudo y el id completo queda en la ayuda emergente.
    @Test(arguments: [
        "mlx-community/Qwen3-TTS-12Hz-1.7B-Base-bf16",
        "hy-mt3-30b-a3b",
        "inkling-2-mini-afinado",
        "ternary-bonsai-2.5-27b",
        "wan2.2-t2v-a14b",
    ])
    func etiquetaNoMuestraElIdCrudo(id: String) {
        let etiqueta = NombreModelo.etiqueta(id)
        #expect(etiqueta.titulo != id)
        #expect(etiqueta.titulo == NombreModelo.presentable(id))
        #expect(etiqueta.ayuda == id)
    }

    /// Los nombres que trae el catálogo de un Mac con tres modelos instalados, y uno que solo se distingue por su variante.
    @Test(arguments: [
        ("Explora 2 30B sin censura (local, visión, ISTA GSQ-RCO, 512K)", "Explora 2 30B sin censura"),
        ("Mistral 5 Nano 95B (local, visión, MLX lossless, 512K)", "Mistral 5 Nano 95B"),
        ("ISTA-DASLab/Qwen4-35B-A3B GSQ-RCO Q4_K_S", "Qwen4 35B-A3B"),
        ("Explora 2 30B (local, sin censura, 512K)", "Explora 2 30B sin censura"),
    ])
    func elNombreDelCatalogoSaleSinColetilla(bruto: String, visible: String) {
        #expect(NombreModelo.visible(bruto).nombre == visible)
        #expect(NombreModelo.visible(bruto).completo == bruto)
    }

    @Test func unaFraseDelServicioNombraAlModeloSinColetilla() {
        #expect(TextoLegible.limpiar("Espera: Explora 2 30B sin censura (local, visión, ISTA GSQ-RCO, 512K) responde")
                == "Espera: Explora 2 30B sin censura responde")
        #expect(TextoLegible.limpiar("Modelo (edición de prueba)") == "Modelo (edición de prueba)")
    }

    @Test func etiquetaRecortaEspaciosDelIdEnLaAyuda() {
        let etiqueta = NombreModelo.etiqueta("  hy4-flash \n")
        #expect(etiqueta.titulo == "Hy4 Flash")
        #expect(etiqueta.ayuda == "hy4-flash")
    }

    @Test func favoritoGuardadoConIdCrudoSeHumanizaAlMostrarlo() {
        let antiguo = FavoritoBrida(proveedor: .hf, modeloId: "mlx-community/Kokoro-82M-bf16",
                                    titulo: "mlx-community/Kokoro-82M-bf16")
        #expect(antiguo.tituloVisible == "Kokoro 82M")
    }

    @Test func favoritoYaHumanizadoNoSeTocaOtraVez() {
        let nuevo = FavoritoBrida(proveedor: .hf, modeloId: "mlx-community/Kokoro-82M-bf16",
                                  titulo: "Kokoro 82M")
        #expect(nuevo.tituloVisible == "Kokoro 82M")
    }

    @Test func tituloDeCivitaiSeConservaTalCual() {
        let civitai = FavoritoBrida(proveedor: .civitai, modeloId: "12345", titulo: "Foo ABC")
        #expect(civitai.tituloVisible == "Foo ABC")
    }

    @Test func dosEndpointsConMismoModeloYMotorSeDistinguenPorPuerto() {
        let uno = EndpointServidor(idModelo: "inkling-2-mini", puerto: 8080,
                                   baseUrl: "http://127.0.0.1:8080/v1", motor: "llamacpp",
                                   origen: "propio", instancia: nil)
        let dos = EndpointServidor(idModelo: "inkling-2-mini", puerto: 8081,
                                   baseUrl: "http://127.0.0.1:8081/v1", motor: "llamacpp",
                                   origen: "propio", instancia: nil)
        let nombres = NombreEndpoint.nombres([uno, dos])
        #expect(nombres[uno.id] == "Inkling 2 Mini · :8080")
        #expect(nombres[dos.id] == "Inkling 2 Mini · :8081")
        #expect(nombres.values.allSatisfy { !$0.contains("inkling-2-mini") })
    }

    @Test func endpointUnicoConservaSuNombreSinSufijo() {
        let unico = EndpointServidor(idModelo: "inkling-2-mini", puerto: 8080,
                                     baseUrl: "http://127.0.0.1:8080/v1", motor: "llamacpp",
                                     origen: "propio", instancia: nil)
        #expect(NombreEndpoint.nombres([unico])[unico.id] == "Inkling 2 Mini")
    }

    @Test func confirmacionMuestraNombreVisibleYDejaElIdEnLaAyuda() {
        let linea = ConfirmacionAperturaVista.lineaInstancia(instancia: "fixture", modelo: "inkling-2-mini")
        #expect(linea.texto == "Instancia fixture · modelo Inkling 2 Mini")
        #expect(!linea.texto.contains("inkling-2-mini"))
        #expect(linea.ayuda == "inkling-2-mini")
    }

    @Test func resultadoDeLaPruebaMuestraNombreVisibleYDejaElIdEnLaAyuda() {
        let linea = TextoResultadoPruebaHarness.linea(herramienta: "omp", modelo: "ternary-bonsai-2.5-27b")
        #expect(linea.texto == "omp · Ternary Bonsai 2.5 27B")
        #expect(linea.ayuda == "ternary-bonsai-2.5-27b")
    }

    @Test func duplicadosConPrecisionDistintaSeSeparanPorInsignia() {
        let cuatro = EndpointServidor(idModelo: "qwen2.5-0.5b-instruct-4bit", puerto: 8080,
                                      baseUrl: "http://127.0.0.1:8080/v1", motor: "omlx",
                                      origen: "propio", instancia: nil)
        let base = EndpointServidor(idModelo: "qwen2.5-0.5b-instruct", puerto: 8081,
                                    baseUrl: "http://127.0.0.1:8081/v1", motor: "omlx",
                                    origen: "propio", instancia: nil)
        let nombres = NombreEndpoint.nombres([cuatro, base])
        #expect(nombres[cuatro.id] == "Qwen2.5 0.5B Instruct · 4 bits")
        #expect(nombres[base.id] == "Qwen2.5 0.5B Instruct")
    }

    /// «Perfil activo de …» usa el nombre visible; el id completo queda solo en la ayuda emergente.
    @Test func perfilActivoMuestraNombreVisibleYDejaElIdEnLaAyuda() {
        let perfil = ParametrosChatPerfil(modelo: "inkling-2-mini", motor: "omlx",
                                          temperatura: 0.1, topP: 0.8,
                                          minP: nil, semilla: nil, presencia: nil, frecuencia: nil,
                                          maxTokens: 2_048, sistema: "", plantilla: "")
        let linea = ConfirmacionAperturaVista.textoPerfilActivo(perfil)
        #expect(linea.texto.hasPrefix("Perfil activo de Inkling 2 Mini: "))
        #expect(!linea.texto.contains("inkling-2-mini"))
        #expect(linea.ayuda == "inkling-2-mini")
    }

    /// Si la petición no trae nombre visible, el aborto humaniza el id en vez de mostrarlo crudo.
    @Test func abortoSinNombreVisibleHumanizaElId() {
        #expect(ConfirmacionAbortoVista.nombreDelModelo(nombreModelo: nil, modeloId: "inkling-2-mini") == "Inkling 2 Mini")
        #expect(ConfirmacionAbortoVista.nombreDelModelo(nombreModelo: "Inkling 2 Mini", modeloId: "inkling-2-mini") == "Inkling 2 Mini")
        #expect(ConfirmacionAbortoVista.nombreDelModelo(nombreModelo: nil, modeloId: nil) == "Sin dato")
    }
}
