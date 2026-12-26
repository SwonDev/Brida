//
//  ContratosRealesTests.swift — fallos del usuario
//
//  La caché real de recomendaciones trae `cuantizaciones_evaluadas[].cuantizacion`
//  nula (pesos partidos sin cuantización declarada) y el contrato la exigía. El
//  inventario debe clasificar por la modalidad que declara el backend y no perder
//  ningún modelo instalado de otra modalidad.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Contratos reales de inventario y recomendaciones", .estadoDePruebaPropio)
struct ContratosRealesTests {
    @Test("La caché real actual decodifica, con cuantizaciones sin clave")
    func cacheRecomendacionesRealActual() throws {
        let cache = try Fixture.decodificar(CacheRecomendaciones.self, "recomendaciones_cache_real")
        #expect(cache.candidatos.count == 12)
        #expect(cache.descartes.count > 0)
        let partido = try #require(cache.candidatos.first {
            $0.repo == "AtomicChat/Ternary-Bonsai-2.5-27B-Uncensored-GGUF"
        })
        #expect(partido.cuantizacion == nil)
        let evaluada = try #require(partido.cuantizacionesEvaluadas?.first)
        #expect(evaluada.cuantizacion == nil)
        #expect(evaluada.partes == ["Ternary-Bonsai-2.5-27B-Uncensored-PTQ1_0.gguf"])
        #expect(evaluada.cabe == true)
        // El identificador de una cuantización sin clave no colisiona dentro de su candidato.
        for candidato in cache.candidatos {
            let identificadores = (candidato.cuantizacionesEvaluadas ?? []).map(\.id)
            #expect(Set(identificadores).count == identificadores.count)
        }
    }

    /// Composición real: un estado, los motores con sus modelos declarados,
    /// `capacidad` y `benchmark-multimedia`.
    private func fuentes() throws -> FuentesInventario {
        let estado = try Fixture.decodificar(RespuestaEstadoApp.self, "muestra_estado_app_real")
        let motores = try Fixture.decodificar(RespuestaMotores.self, "motores_real")
        let capacidad = try Fixture.decodificar(RespuestaCapacidad.self, "capacidad_real")
        let multimedia = try Fixture.decodificar(RespuestaMedidaMultimedia.self,
                                                 "benchmark_multimedia_real")
        let medidas = try Fixture.decodificar(RespuestaMedidas.self, "medidas_real")
        return FuentesInventario(estado: estado, motores: motores.motores, capacidad: capacidad,
                                 multimedia: multimedia, medidas: medidas)
    }

    @Test("Aparecen todos los modelos instalados y ninguno queda sin clasificar")
    func inventarioCompleto() throws {
        let filas = InventarioModelos.construir(try fuentes())
        #expect(filas.count == 33)
        #expect(Set(filas.map(\.id)).count == filas.count)
        #expect(filas.allSatisfy { !$0.modalidades.isEmpty })

        // Recuentos por la modalidad declarada por el backend (un modelo puede declarar varias).
        var recuentos: [String: Int] = [:]
        for fila in filas {
            for clave in Set(fila.modalidades) { recuentos[clave, default: 0] += 1 }
        }
        #expect(recuentos["texto"] == 9)
        #expect(recuentos["multimodal"] == 6)
        #expect(recuentos["imagen"] == 9)
        #expect(recuentos["video"] == 3)
        #expect(recuentos["audio_voz"] == 7)
        #expect(recuentos["musica"] == 3)
        #expect(recuentos["embeddings"] == 1)
        #expect(recuentos["decision"] == 1)
        #expect(recuentos["3d"] == 1)
        #expect(recuentos["otro"] == nil)
        #expect(recuentos["codigo"] == nil)
    }

    @Test("Memoria prevista de `capacidad` y velocidad real de benchmarks por modalidad")
    func memoriaYRendimiento() throws {
        let filas = InventarioModelos.construir(try fuentes())
        let porId = Dictionary(filas.map { ($0.id, $0) }, uniquingKeysWith: { primero, _ in primero })

        // Memoria prevista real de `capacidad` al contexto configurado, no «sin
        // dato».
        let hy4 = try #require(porId["hy4-flash"])
        #expect(hy4.memoriaPrevistaGib != nil)
        #expect((hy4.memoriaPrevistaGib ?? 0) > 90)
        let inkling = try #require(porId["inkling-2-mini"])
        #expect(inkling.tokS != nil)                         // benchmark publicado del motor actual
        #expect(inkling.repo == "thinkingmachines/Inkling-2-Mini") // ficha exacta del modelo que `motores`
                                                                   // da por conocido

        // Imagen: memoria de la puerta del Estudio y velocidad de
        // `benchmark-multimedia` por imagen.
        let flux = try #require(porId["diffusion_models/huggingface/flux1-krea-dev_fp8_scaled.safetensors"])
        #expect(flux.modalidades == ["imagen"])
        #expect((flux.memoriaPrevistaGib ?? 0) > 30)
        let imagen = try #require(flux.rendimientoPublicado)
        #expect(imagen.texto.hasSuffix(" por imagen"))
        #expect(imagen.detalle.contains("Benchmark multimedia"))

        // Música: la métrica principal de su modalidad es cuánto tarda por segundo de audio, medida con el modelo concreto.
        let musica = try #require(porId["hf:mlx-community/MiniMax-Music3-mxfp8@d00a12c3c7f80eb66379dd02dd0f30ed0ce2d96e"])
        #expect(musica.modalidades == ["musica"])
        #expect(musica.rendimientoPublicado?.texto.hasSuffix(" por segundo de audio") == true)

        // 3D: IDOL es un modelo instalado y su tiempo de generación está medido.
        let idol = try #require(porId["idol"])
        #expect(idol.modalidades == ["3d"])
        #expect(idol.rendimientoPublicado?.texto.hasSuffix(" en crear un resultado") == true)
        #expect((idol.memoriaPrevistaGib ?? 0) > 30)        // pico medido por `benchmark-multimedia`

        // Servicios: embeddings declara su modalidad y su benchmark.
        let embeddings = try #require(porId["embeddinggemma-2"])
        #expect(embeddings.modalidades == ["embeddings"])
        #expect(embeddings.rendimientoPublicado != nil)
        #expect(embeddings.repo == "google/embeddinggemma-2")
        #expect(embeddings.estado == .activo)
    }

    @Test("Una caché que aún no existe es un estado vacío, no un error de formato")
    @MainActor
    func cacheAusenteEsVacio() async throws {
        let almacen = AlmacenRecomendados(
            lector: LectorRecomendadosDoble(valor: nil, fallo: .ausente("recomendaciones.json")),
            ejecutor: EjecutorRecomendados(registro: RegistroRecomendados()) { orden in
                RespuestaRunner(orden: orden, codigoSalida: 0, datos: Data())
            },
            ahora: { Date() })
        await almacen.cargarCache()
        #expect(almacen.cache.fase == .vacio)
        #expect(almacen.cache.detalle?.contains("ausente") == true)
    }

    @Test("Un inventario sin motores no pierde los modelos de lenguaje")
    func sinMotoresSigueLaListaDeLenguaje() throws {
        let fuentes = try fuentes()
        let filas = InventarioModelos.construir(FuentesInventario(
            estado: fuentes.estado, motores: [], capacidad: nil, multimedia: nil,
            medidas: nil, pruebas: []))
        #expect(filas.count == fuentes.estado.modelos.count)
        #expect(filas.allSatisfy { $0.modalidades.isEmpty })   // sin declaración no se inventa
    }
}
