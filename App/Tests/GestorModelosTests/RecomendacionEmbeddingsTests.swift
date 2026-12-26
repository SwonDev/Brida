//
//  RecomendacionEmbeddingsTests.swift — contrato y helpers de la recomendación de embeddings.
//
//  Verifica que el struct Swift decodifica el `recomendacion_embeddings` que escribe el
//  backend (nombres de campo exactos) y que los helpers de presentación mapean estados,
//  títulos y métricas. No toca red, modelos ni el llavero real.
//

import Foundation
import SwiftUI
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Recomendación de embeddings", .serialized, .estadoCompartidoEnSerie)
struct RecomendacionEmbeddingsTests {
    @Test("El contrato decodifica el recomendacion_embeddings del backend")
    func decodificaContrato() throws {
        let json = """
        {"version": 1, "fixture_version": "1", "modalidades": {
          "texto_codigo": {"recomendado": {"modelo": "embeddinggemma-2", "motor": "egemma",
                                           "revision": "f9972ac", "cuantizacion": "bf16"},
                           "cambio": false, "motivo": "el modelo existente es el candidato medido",
                           "metricas": {"recall10": 1.0, "ndcg10": 0.9739, "latencia_p50_ms": 66.9,
                                        "memoria_pico_gib": 2.761, "revision": "f9972ac",
                                        "cuantizacion": "bf16"},
                           "baseline_metricas": {"recall10": 1.0, "ndcg10": 0.9739}},
          "audio": {"recomendado": {"modelo": "embeddinggemma-2", "motor": "egemma"},
                    "cambio": false, "motivo": "sin medida del candidato", "metricas": null,
                    "baseline_metricas": null}
        }}
        """
        let rec = try JSONDecoder().decode(RecomendacionEmbeddings.self, from: Data(json.utf8))
        #expect(rec.version == 1)
        #expect(rec.fixtureVersion == "1")
        let texto = rec.modalidades["texto_codigo"]
        #expect(texto?.cambio == false)
        #expect(texto?.recomendado?.modelo == "embeddinggemma-2")
        #expect(texto?.recomendado?.cuantizacion == "bf16")
        #expect(texto?.metricas?.recall10 == 1.0)
        #expect(texto?.metricas?.latenciaP50Ms == 66.9)
        #expect(texto?.metricas?.memoriaPicoGib == 2.761)
        #expect(rec.modalidades["audio"]?.metricas == nil)
        #expect(RecomendacionEmbeddings.ordenModalidades == ["texto_codigo", "imagen", "audio", "video"])
    }

    @Test("La caché completa adjunta la recomendación de embeddings")
    func decodificaCachéCompleta() throws {
        let json = """
        {"fecha": "2026-12-14 10:00", "chip": "doble", "ram_gib": 16.0, "techo_gib": 100.0,
         "calibracion": {}, "candidatos": [], "evaluados": 0, "descartes": {}, "con_token": false,
         "recomendacion_embeddings": {"version": 1, "modalidades": {
           "texto_codigo": {"recomendado": {"modelo": "embeddinggemma-2"}, "cambio": false,
                            "motivo": "se mantiene"}}}}
        """
        let cache = try JSONDecoder().decode(CacheRecomendaciones.self, from: Data(json.utf8))
        #expect(cache.recomendacionEmbeddings != nil)
        #expect(cache.recomendacionEmbeddings?.modalidades["texto_codigo"]?.cambio == false)
        // Una caché anterior sin el campo no falla: queda nil.
        let antigua = """
        {"fecha": "2026-12-14 10:00", "chip": "doble", "ram_gib": 16.0, "techo_gib": 100.0,
         "calibracion": {}, "candidatos": [], "evaluados": 0, "descartes": {}, "con_token": false}
        """
        let vieja = try JSONDecoder().decode(CacheRecomendaciones.self, from: Data(antigua.utf8))
        #expect(vieja.recomendacionEmbeddings == nil)
    }

    @Test("Los helpers mapean estados y títulos de modalidad")
    func helpersPresentacion() {
        let es = Locale(identifier: "es")
        let en = Locale(identifier: "en")
        let zh = Locale(identifier: "zh-Hans")
        #expect(VistaRecomendados.estadoEmbeddings(true, locale: es) == "Mejor que el que usas")
        #expect(VistaRecomendados.estadoEmbeddings(false, locale: es) == "Es el que ya usas")
        #expect(VistaRecomendados.estadoEmbeddings(nil, locale: es) == "Es el que ya usas")
        #expect(VistaRecomendados.tituloModalidadEmbeddings("texto_codigo", locale: es) == "Texto y código")
        #expect(VistaRecomendados.tituloModalidadEmbeddings("imagen", locale: es) == "Imagen")
        #expect(VistaRecomendados.tituloModalidadEmbeddings("audio", locale: es) == "Audio")
        #expect(VistaRecomendados.tituloModalidadEmbeddings("video", locale: es) == "Vídeo")
        #expect(VistaRecomendados.estadoEmbeddings(true, locale: en) == "Better than the one you use")
        #expect(VistaRecomendados.tituloModalidadEmbeddings("texto_codigo", locale: zh) == "文本和代码")
    }

    @Test("Las métricas se muestran solo cuando hay medida")
    func metricasSoloConMedida() throws {
        #expect(VistaRecomendados.metricasEmbeddings(nil) == nil)
        let json = """
        {"version": 1, "modalidades": {"audio": {"recomendado": {"modelo": "embeddinggemma-2"},
         "cambio": false, "motivo": "m", "metricas": {"recall10": 0.87, "ndcg10": 0.5},
         "baseline_metricas": null}}}
        """
        let rec = try JSONDecoder().decode(RecomendacionEmbeddings.self, from: Data(json.utf8))
        let fila = rec.modalidades["audio"]
        #expect(VistaRecomendados.metricasEmbeddings(fila?.metricas) != nil)
        #expect(VistaRecomendados.metricasEmbeddings(fila?.baselineMetricas) == nil)
    }

    @MainActor
    @Test("El cableado de la vista muestra el módulo cuando la caché trae la recomendación")
    func elCableadoMuestraElModulo() async throws {
        // La prueba pasa por la vista real, no por el struct suelto: si se quita la llamada
        // a ModuloRecomendacionEmbeddings en VistaRecomendados, el módulo no se dibuja y las
        // dos alturas coinciden, así que esta comprobación falla.
        let defaults = DefaultsDePrueba.nuevo()
        let conModulo = try await alturaRecomendados(conEmbeddings: true, defaults: defaults)
        let sinModulo = try await alturaRecomendados(conEmbeddings: false, defaults: defaults)
        #expect(conModulo > sinModulo, "El módulo de embeddings debe añadir altura a la vista")
    }

    /// Altura natural de la vista real de Recomendados con la caché sembrada. Con
    /// `conEmbeddings` la caché trae `recomendacion_embeddings` y el módulo debe aparecer.
    /// Monta el mismo entorno que `RecomendadosTablaTests` (RaizConEntorno) para que la
    /// vista tenga todos los objetos de entorno que sus modificadores usan.
    @MainActor
    private func alturaRecomendados(conEmbeddings: Bool, defaults: UserDefaults) async throws -> CGFloat {
        var objeto = try Fixture.objeto("recomendaciones_exito")
        if conEmbeddings {
            let embeddings = """
            {"version": 1, "modalidades": {
              "texto_codigo": {"recomendado": {"modelo": "embeddinggemma-2"}, "cambio": false,
                               "motivo": "se mantiene", "metricas": null, "baseline_metricas": null},
              "imagen": {"recomendado": {"modelo": "embeddinggemma-2"}, "cambio": false,
                         "motivo": "se mantiene", "metricas": null, "baseline_metricas": null},
              "audio": {"recomendado": {"modelo": "embeddinggemma-2"}, "cambio": false,
                        "motivo": "se mantiene", "metricas": null, "baseline_metricas": null},
              "video": {"recomendado": {"modelo": "embeddinggemma-2"}, "cambio": false,
                        "motivo": "se mantiene", "metricas": null, "baseline_metricas": null}
            }}
            """
            objeto["recomendacion_embeddings"] = try JSONSerialization.jsonObject(with: Data(embeddings.utf8))
        }
        let cache = try JSONDecoder().decode(CacheRecomendaciones.self, from: try Fixture.datos(objeto))
        let almacenRec = AlmacenRecomendados(lector: LectorRecomendadosDoble(valor: cache, fallo: nil))
        await almacenRec.cargarCache()
        let almacenApp = AlmacenApp(
            cliente: BackendCliente(ejecutor: EjecutorDoble { _ in nil }),
            lector: LectorLocalDoble(discoDatos: nil, vigilanteDatos: nil),
            ahora: { ahoraFixtureGlobal }
        )
        let estado = EstadoSecciones(defaults: defaults)
        estado.seccion = try #require(Seccion.todasPorId["recomendados"])
        let descargas = AlmacenDescargas(cliente: almacenApp.clienteDescargas, firmador: almacenApp.firmador)
        let raiz = RaizConEntorno(
            almacen: almacenApp, primeraEjecucion: EstadoPrimeraEjecucion(), descargas: descargas,
            estado: estado, preferencias: PreferenciasApp(defaults: defaults), panel: PanelGlobal(),
            favoritos: AlmacenFavoritos(directorio: nil), comparador: ComparadorModelosAlmacen(defaults: DefaultsDePrueba.nuevo()),
            gestorFichas: GestorVentanasFicha(), explorador: AlmacenExplorador(),
            superposiciones: SuperposicionesBrida(), idioma: IdiomaApp(almacen: PreferenciasIdiomaEnMemoria())
        ) {
            VistaRecomendados(senales: nil, defaults: defaults, almacen: almacenRec)
        }
        let renderer = ImageRenderer(content: raiz.frame(width: 900).fixedSize(horizontal: false, vertical: true))
        renderer.scale = 1
        let imagen = try #require(renderer.nsImage)
        return imagen.size.height
    }
}
