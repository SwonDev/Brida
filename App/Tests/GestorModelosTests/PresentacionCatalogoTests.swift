//
//  PresentacionCatalogoTests.swift — texto honesto del listado `explorar`
//
//  «Sin cabe_ahora» no se repite como interrogante, y las métricas y el tamaño
//  solo se muestren cuando el backend los entregó.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Presentación del listado del catálogo", .estadoDePruebaPropio)
struct PresentacionCatalogoTests {
    @Test("Desconocido se dice Sin calcular y lleva motivo")
    func cabeSinCalculo() throws {
        let respuesta = try Fixture.decodificar(RespuestaExplorar.self, "hf_buscar_exito")
        let item = try #require(respuesta.items.first)
        #expect(item.cabeAhora == nil)
        #expect(PresentacionCatalogo.cabe(item.cabeAhora) == "Sin calcular")
        #expect(PresentacionCatalogo.motivoCabe(item) != nil)
    }

    @Test("Con cabe_ahora conocido no se añade motivo")
    func cabeConocido() throws {
        var objeto = try Fixture.objeto("hf_buscar_exito")
        guard var items = objeto["items"] as? [[String: Any]], !items.isEmpty else {
            Issue.record("La fixture debía traer ítems")
            return
        }
        items[0]["cabe_ahora"] = true
        objeto["items"] = items
        let respuesta = try JSONDecoder().decode(
            RespuestaExplorar.self, from: try Fixture.datos(objeto)
        )
        let item = try #require(respuesta.items.first)
        #expect(PresentacionCatalogo.cabe(item.cabeAhora) == "Cabe en este Mac")
        #expect(PresentacionCatalogo.motivoCabe(item) == nil)
    }

    @Test("Métricas del listado: descargas, likes y fecha")
    func metricas() throws {
        let respuesta = try Fixture.decodificar(RespuestaExplorar.self, "hf_buscar_exito")
        let item = try #require(respuesta.items.first)
        let texto = try #require(PresentacionCatalogo.metricas(item))
        #expect(texto.contains("descargas"))
        #expect(texto.contains("me gusta"))
        #expect(texto.contains("2026"))
    }

    @Test("La ficha de MiniMax H3 cita la licencia regional y su definición literal de Model Derivatives")
    func avisoLicenciaH3() throws {
        var hf = try Fixture.objeto("hf_buscar_exito")
        var hfItems = try #require(hf["items"] as? [[String: Any]])
        hfItems[0]["id"] = "MiniMaxAI/MiniMax-H3"
        hf["items"] = hfItems
        let hfItem = try #require(JSONDecoder().decode(
            RespuestaExplorar.self, from: Fixture.datos(hf)
        ).items.first)
        let avisoHF = try #require(PresentacionCatalogo.avisoLicenciaH3(hfItem, proveedor: .hf))
        #expect(avisoHF.contains("Unión Europea"))
        #expect(avisoHF.contains("Corea del Sur"))
        #expect(avisoHF.contains("Model Derivatives"))
        #expect(avisoHF.contains("any modification of MiniMax H3"))
        #expect(!avisoHF.contains("LoRA"))
        #expect(PresentacionCatalogo.enlaceLicenciaH3?.absoluteString.contains("b8b09e34f8d2b9d1b7a51982ccb26ae2b8b9ef08") == true)

        var derivado = try Fixture.objeto("hf_buscar_exito")
        var derivados = try #require(derivado["items"] as? [[String: Any]])
        derivados[0]["id"] = "comunidad/MiniMax-H3-INT4"
        derivados[0]["base_models"] = ["MiniMaxAI/MiniMax-H3"]
        derivados[0]["licencia_hf"] = "other"
        derivado["items"] = derivados
        let derivadoH3 = try #require(JSONDecoder().decode(
            RespuestaExplorar.self, from: Fixture.datos(derivado)
        ).items.first)
        #expect(PresentacionCatalogo.avisoLicenciaH3(derivadoH3, proveedor: .hf) != nil)

        var civitai = try Fixture.objeto("civitai_buscar_exito")
        var civitaiItems = try #require(civitai["items"] as? [[String: Any]])
        civitaiItems[0]["base_models"] = ["MiniMax H3"]
        civitai["items"] = civitaiItems
        let civitaiItem = try #require(JSONDecoder().decode(
            RespuestaExplorar.self, from: Fixture.datos(civitai)
        ).items.first)
        #expect(PresentacionCatalogo.avisoLicenciaH3(civitaiItem, proveedor: .civitai) != nil)

        let normal = try #require(Fixture.decodificar(RespuestaExplorar.self, "hf_buscar_exito").items.first)
        #expect(PresentacionCatalogo.avisoLicenciaH3(normal, proveedor: .hf) == nil)
    }

    @Test("Las licencias con condiciones se avisan antes de descargar")
    func avisoLicenciasConCondiciones() throws {
        func item(_ licencia: String) throws -> ItemCatalogo {
            var objeto = try Fixture.objeto("hf_buscar_exito")
            var items = try #require(objeto["items"] as? [[String: Any]])
            items[0]["licencia_hf"] = licencia
            objeto["items"] = items
            return try #require(JSONDecoder().decode(
                RespuestaExplorar.self, from: Fixture.datos(objeto)
            ).items.first)
        }
        let qwenResearch = try #require(PresentacionCatalogo.avisoLicenciaModelo(
            item("qwen-research"), proveedor: .hf))
        #expect(qwenResearch.contains("no comercial"))
        let qwenCommunity = try #require(PresentacionCatalogo.avisoLicenciaModelo(
            item("qwen-community-1.0"), proveedor: .hf))
        #expect(qwenCommunity.contains("Apache-2.0"))
        let tencentHy = try #require(PresentacionCatalogo.avisoLicenciaModelo(
            item("tencent-hy-license"), proveedor: .hf))
        #expect(tencentHy.contains("Tencent Hy"))
        let music3 = try #require(PresentacionCatalogo.avisoLicenciaModelo(
            item("minimax-music3-community-license"), proveedor: .hf))
        #expect(music3.contains("MiniMax-Music3"))
        #expect(PresentacionCatalogo.avisoLicenciaModelo(try item("apache-2.0"), proveedor: .hf) == nil)
        #expect(PresentacionCatalogo.avisoLicenciaModelo(try item("qwen-research"), proveedor: .civitai) == nil)
        #expect(PresentacionCatalogo.enlaceLicenciaModelo(try item("qwen-research"), proveedor: .hf)?.absoluteString
            == "https://huggingface.co/Qwen/Qwen-Image-2.1/blob/main/LICENSE")
        #expect(PresentacionCatalogo.enlaceLicenciaModelo(try item("tencent-hy-license"), proveedor: .hf)?.absoluteString
            == "https://huggingface.co/Jundot/Hy4-flash-oQ4h-mtp/blob/main/LICENSE")
    }

    @Test("Los repositorios que heredan licencia avisan aunque su ficha diga Apache-2.0 o nada")
    func avisoLicenciasPorRepositorioYModeloBase() throws {
        func conCambios(_ cambios: [String: Any]) throws -> ItemCatalogo {
            var objeto = try Fixture.objeto("hf_buscar_exito")
            var items = try #require(objeto["items"] as? [[String: Any]])
            for (clave, valor) in cambios { items[0][clave] = valor }
            objeto["items"] = items
            return try #require(JSONDecoder().decode(
                RespuestaExplorar.self, from: Fixture.datos(objeto)
            ).items.first)
        }
        let ist = try conCambios(["id": "ISTA-DASLab/Qwen3.8-Flash-Next-GSQ-RCO-GGUF",
                                  "licencia_hf": "apache-2.0", "base_models": []])
        #expect(PresentacionCatalogo.avisoLicenciaModelo(ist, proveedor: .hf) != nil)
        #expect(PresentacionCatalogo.enlaceLicenciaModelo(ist, proveedor: .hf)?.absoluteString
            == "https://huggingface.co/Qwen/Qwen3.8-Flash-Next/blob/main/LICENSE")

        let music3 = try conCambios(["id": "MiniMaxAI/MiniMax-Music3",
                                     "licencia_hf": NSNull(), "base_models": []])
        #expect(PresentacionCatalogo.avisoLicenciaModelo(music3, proveedor: .hf) != nil)
        #expect(PresentacionCatalogo.enlaceLicenciaModelo(music3, proveedor: .hf)?.absoluteString
            == "https://huggingface.co/MiniMaxAI/MiniMax-Music3/blob/main/LICENSE")

        let baseMusic3 = try conCambios(["id": "comunidad/music3-ajustada",
                                         "licencia_hf": NSNull(), "base_models": ["MiniMaxAI/MiniMax-Music3"]])
        #expect(PresentacionCatalogo.avisoLicenciaModelo(baseMusic3, proveedor: .hf) != nil)

        let baseImage = try conCambios(["id": "comunidad/qwen-image-ajustado",
                                        "licencia_hf": "other", "base_models": ["Qwen/Qwen-Image-2.1"]])
        #expect(PresentacionCatalogo.enlaceLicenciaModelo(baseImage, proveedor: .hf)?.absoluteString
            == "https://huggingface.co/Qwen/Qwen-Image-2.1/blob/main/LICENSE")

        #expect(PresentacionCatalogo.avisoLicenciaModelo(music3, proveedor: .civitai) == nil)
        #expect(PresentacionCatalogo.enlaceLicenciaModelo(music3, proveedor: .civitai) == nil)
    }

    @Test("El contrato de puesta en marcha entiende la región excluida y el aviso de licencia")
    func contratoRegionExcluidaYAviso() throws {
        var plan = try Fixture.objeto("puesta-en-marcha-plan-catalogo")
        var capacidades = try #require(plan["capacidades"] as? [[String: Any]])
        capacidades[0]["estado"] = "no_permitida_en_region"
        capacidades[0].removeValue(forKey: "modelo")
        plan["capacidades"] = capacidades
        var modelos = try #require(plan["modelos"] as? [[String: Any]])
        var licencia = try #require(modelos[0]["licencia"] as? [String: Any])
        licencia["aviso"] = "La región de este Mac no se pudo leer."
        modelos[0]["licencia"] = licencia
        plan["modelos"] = modelos
        let decodificado = try JSONDecoder().decode(PlanPuestaEnMarcha.self, from: try Fixture.datos(plan))
        #expect(decodificado.capacidades.first?.estado == .noPermitidaEnRegion)
        #expect(decodificado.capacidades.first?.modelo == nil)
        #expect(decodificado.modelos.first?.licencia.aviso == "La región de este Mac no se pudo leer.")
    }
}
