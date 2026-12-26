//
//  DecisionEmbeddingsTests.swift — contratos y presentación
//  `modelos-servicios` y `motores`
//
//  Fixtures capturadas de la salida real del backend; no se lanza ninguna
//  prueba GPU ni se arranca ningún servicio.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Decisión, embeddings y servicios", .estadoDePruebaPropio)
struct DecisionEmbeddingsTests {

    @Test("estado-app publica los modelos de servicio con dimensión y estado")
    func serviciosReales() throws {
        let estado = try Fixture.decodificar(RespuestaEstadoApp.self, "estado_app")
        #expect(estado.serviciosB21.count == 2)
        let embedding = try #require(estado.serviciosB21.first { $0.id == "embeddinggemma-2" })
        #expect(embedding.modalidad == "embeddings")
        #expect(embedding.subtipo == "embedding")
        #expect(embedding.dimension == 768)
        #expect(embedding.activoAlLeer == true)
        #expect(embedding.estadoTexto(enMarcha: true) == "activo")
        let laya = try #require(estado.serviciosB21.first { $0.id == "laya-multilingual" })
        #expect(laya.modalidad == "decision")
        #expect(laya.motores == ["laya-mlx"])
        #expect(laya.estadoTexto(enMarcha: false) == "bajo demanda")
    }

    @Test("explorar publica subtipo y evidencia con lo no verificado")
    func evidenciaReal() throws {
        let page = try Fixture.decodificar(RespuestaExplorar.self, "explorar_embeddings")
        let primero = try #require(page.items.first)
        #expect(primero.modalidad == "embeddings")
        #expect(primero.subtipoB21 == "embedding")
        let evidencia = try #require(primero.evidenciaB21)
        #expect(evidencia.pipelineTag == "feature-extraction")
        #expect(evidencia.lineas.contains { $0.hasPrefix("Sin verificar:") })

        let decision = try Fixture.decodificar(RespuestaExplorar.self, "explorar_decision")
        #expect(decision.items.contains { $0.modalidad == "decision" && $0.subtipoB21 == "clasificador" })
        #expect(decision.items.contains { $0.modalidad == "embeddings" && $0.subtipoB21 == "reranker" })
    }

    @Test("motores publica tipo `motores`, alias y modelos; resuelve alias antiguos")
    func motoresB23() throws {
        let respuesta = try Fixture.decodificar(RespuestaMotores.self, "modelos_servicios_motores")
        let egemma = try #require(respuesta.motores.first { $0.id == "egemma" })
        #expect(egemma.tipoB23 == .runtimeDedicado)
        #expect(egemma.aliasB23.contains("embeddinggemma"))
        #expect(egemma.modelosInstaladosB23.first?.id == "embeddinggemma-2")
        #expect(egemma.etiquetaTipoB23 == "Runtime propio")
        #expect(MotorCatalogo.resolverAlias("embeddinggemma", en: respuesta.motores) == "egemma")
        #expect(MotorCatalogo.resolverAlias("egemma", en: respuesta.motores) == "egemma")
        let magnitude = try #require(respuesta.motores.first { $0.id == "magnitude" })
        #expect(magnitude.tipoB23 == .motor)
        #expect(magnitude.versionInstalada == "0.3.2")
    }

    @Test("los resultados reales de embeddings y decisión decodifican todas las cifras")
    func resultadosReales() throws {
        let embeddings = try Fixture.decodificar(RespuestaPruebaModelo.self, "resultado_embeddings")
        let resultadoE = try #require(embeddings.resultado)
        #expect(resultadoE.dimension == 768)
        #expect(resultadoE.similitudPositiva == 0.9044)
        #expect(resultadoE.similitudNegativa == 0.586)
        #expect(resultadoE.acierto == 1.0)
        #expect(resultadoE.textosS == 98.2)
        #expect(resultadoE.tokensS == 1064.3)

        let decision = try Fixture.decodificar(RespuestaPruebaModelo.self, "resultado_decision")
        let resultadoD = try #require(decision.resultado)
        #expect(resultadoD.aciertoPorIdioma?["es"] == 0.6)
        #expect(resultadoD.cobertura == 0.0)
        #expect(resultadoD.ece == nil)
        #expect(resultadoD.brier == nil)
        #expect(resultadoD.motivoSinCalibracion?.contains("route") == true)
    }

    @Test("la entrada de modelo-probar es cerrada y usa el contrato 1")
    func entradaCerrada() throws {
        let entrada = EntradaPruebaModelo(tipo: "embeddings", accion: "benchmark",
                                          motorId: "egemma", pruebaId: "embedding-pares-v1",
                                          modelo: "embeddinggemma-2",
                                          opciones: OpcionesPrueba(repeticiones: 5))
        let texto = String(decoding: try entrada.datosJSON(), as: UTF8.self)
        #expect(texto.contains(#""version_contrato":1"#))
        #expect(texto.contains(#""motor_id":"egemma""#))
        #expect(texto.contains(#""prueba_id":"embedding-pares-v1""#))
        #expect(texto.contains(#""repeticiones":5"#))
    }

    @Test("el verbo modelo-probar entra en la allowlist solo con stdin exacto")
    func allowlist() {
        #expect(OrdenBackend(argv: ["modelo-probar", "--json-stdin"]) == .modeloProbar)
        #expect(OrdenBackend.modeloProbar.argumentos == ["modelo-probar", "--json-stdin"])
        #expect(OrdenBackend.modeloProbar.usaStdinJSON)
        for argv in [["modelo-probar"], ["modelo-probar", "--json"],
                     ["modelo-probar", "--json-stdin", "extra"]] {
            #expect(OrdenBackend(argv: argv) == nil)
        }
    }

    @Test("el filtro `modelos-servicios` y las etiquetas son cerrados y no inventan modalidades")
    func presentacion() throws {
        #expect(ModalidadServicio.embeddings.subtipos == ["embedding", "reranker"])
        #expect(ModalidadServicio.decision.subtipos == ["clasificador", "zero_shot", "router"])
        #expect(ModalidadServicio.decision.etiqueta("zero_shot") == "Cero disparos")
        let page = try Fixture.decodificar(RespuestaExplorar.self, "explorar_decision")
        let filtrados = page.items.filtradosB21(modalidad: "decision", subtipo: "clasificador")
        #expect(!filtrados.isEmpty)
        #expect(filtrados.allSatisfy { $0.modalidad == "decision" && $0.subtipoB21 == "clasificador" })
    }

    @Test("la propuesta de novedades resuelve alias y rechaza substrings")
    func aliasEnNovedades() throws {
        let respuesta = try Fixture.decodificar(RespuestaMotores.self, "modelos_servicios_motores")
        let datos = Data(#"{"nombre":"embeddinggemma"}"#.utf8)
        let novedad = try JSONDecoder().decode(NovedadMotores.self, from: datos)
        // Un catálogo anterior (sin `instalable`) no ofrece una propuesta que `motor
        // instalar` rechazaría.
        #expect(VistaNovedadesMotores.idGestionable(novedad, motores: respuesta.motores) == nil)
        // Con el backend declarándolo instalable, el alias resuelve al id canónico.
        var objeto = try Fixture.objeto("modelos_servicios_motores")
        var motores = try #require(objeto["motores"] as? [[String: Any]])
        if let indice = motores.firstIndex(where: { ($0["id"] as? String) == "egemma" }) {
            motores[indice]["instalable"] = true
        }
        objeto["motores"] = motores
        let declarado = try JSONDecoder().decode(RespuestaMotores.self, from: Fixture.datos(objeto))
        #expect(VistaNovedadesMotores.idGestionable(novedad, motores: declarado.motores) == "egemma")
        let otro = try JSONDecoder().decode(NovedadMotores.self,
                                            from: Data(#"{"nombre":"gemma"}"#.utf8))
        #expect(VistaNovedadesMotores.idGestionable(otro, motores: declarado.motores) == nil)
    }
}
