//
//  Tests.swift — regresiones del Estudio, Motores y Benchmarks
//
//  Solo lectura de fixtures reales del backend y de la capa pura de la app.
//  Ninguna prueba lanza generaciones, benchmarks ni medidas reales.
//

import Foundation
@testable import GestorModelos
@testable import GestorModelosCore
import Testing

@Suite("Regresiones del Estudio", .estadoDePruebaPropio)
struct EstudioRegresionesTests {
    private func recursos() throws -> RespuestaRecursosGenerar {
        try Fixture.decodificar(RespuestaRecursosGenerar.self, "generar_recursos_etapa2_real")
    }

    @Test("La pila de LoRA no tiene tope y solo requiere recursos compatibles disponibles")
    func pilaLoRAIluminada() throws {
        let r = try recursos()
        #expect(r.limites?.lorasMax == nil)
        #expect(PlanEstudio.textoLoRA(hayDisponibles: true) == "Sin LoRA en la pila")
        #expect(PlanEstudio.puedeAnadirLoRA(actuales: 1000, maximo: 0, hayDisponibles: true))
        #expect(!PlanEstudio.puedeAnadirLoRA(actuales: 0, maximo: 0, hayDisponibles: false))
    }

    @Test("Al elegir un modelo se cargan los defecto de la plantilla; el perfil Brida es explícito")
    @MainActor
    func valoresIniciales() throws {
        let r = try recursos()
        let almacen = AlmacenEstudio()
        almacen.recursos = r
        let modelo = try #require(PlanEstudio.modelos(r).first {
            PlanEstudio.plantilla(para: $0, en: r)?.id == "sdxl-txt2img"
        })
        // Este caso comprueba valores puros de plantilla; no debe lanzar el
        // resolver `componentes` ni consultar el backend real.
        almacen.sembrandoCapturaComponentes = true
        almacen.elegirModelo(modelo.id)
        let plantilla = try #require(almacen.plantilla)
        #expect(!almacen.usandoPerfilBrida)
        #expect(almacen.parametros.pasos == 28)
        #expect(almacen.parametros.cfg == 6.5)
        #expect(almacen.parametros.sampler == plantilla.parametros["sampler"]?.defecto?.texto)
        #expect(almacen.parametros.scheduler == plantilla.parametros["scheduler"]?.defecto?.texto)
        #expect(almacen.parametros.ancho == 1024 && almacen.parametros.alto == 1024)

        let perfil = try #require(almacen.perfil)
        almacen.aplicarPerfilBrida()
        #expect(almacen.usandoPerfilBrida)
        #expect(almacen.parametros.pasos == perfil.pasos)   // 20, del perfil de Brida
        #expect(almacen.parametros.cfg == perfil.cfg)       // 7, del perfil de Brida

        almacen.restablecerPlantilla()
        #expect(!almacen.usandoPerfilBrida)
        #expect(almacen.parametros.pasos == 28)
        #expect(almacen.parametros.cfg == 6.5)
    }
}

@Suite("Regresiones de Motores", .estadoDePruebaPropio)
struct MotoresRegresionesTests {
    private func hacerFila(instalada: String, disponible: String?, estado: String,
                      pendiente: Bool?) throws -> FilaMotor {
        let json = """
        {"id":"llamacpp","version_instalada":"\(instalada)",
         "version_disponible":\(disponible.map { "\"\($0)\"" } ?? "null"),
         "origen_oficial":null,"sha256":null,"estado":"\(estado)","salud":null,
         "modelos_compatibles":[],"modalidades":["texto"],
         "actualizacion_pendiente":\(pendiente.map { $0 ? "true" : "false" } ?? "null")}
        """
        return FilaMotor(try JSONDecoder().decode(MotorCatalogo.self, from: Data(json.utf8)))
    }

    @Test("El estado histórico del backend ya no produce una actualización fantasma")
    func estadoHistoricoNoEsBandera() throws {
        let respuesta = try Fixture.decodificar(RespuestaMotores.self, "modelos_servicios_motores")
        let motor = try #require(respuesta.motores.first { $0.id == "llamacpp" })
        #expect(motor.estado == "b12707 → b12716 (la anterior queda de respaldo)")
        #expect(motor.actualizacionPendiente == false)
        let fila = FilaMotor(motor)
        #expect(!fila.actualizacionDisponible)
        #expect(fila.textoVersion == "b12716")
        #expect(fila.textoActualizacion == nil)
        #expect(fila.versionRespaldo == "b12707")
    }

    @Test("Con la misma versión no hay nada que actualizar aunque la bandera lo diga; la versión nueva basta")
    func banderaYComparacion() throws {
        let pendiente = try hacerFila(instalada: "b12716", disponible: "b12716",
                                 estado: "al día", pendiente: true)
        #expect(!pendiente.actualizacionDisponible)
        let nueva = try hacerFila(instalada: "b12716", disponible: "b12717",
                             estado: "al día", pendiente: nil)
        #expect(nueva.actualizacionDisponible)
        #expect(nueva.textoVersion == "b12716 → b12717")
        let igual = try hacerFila(instalada: "0.1.0", disponible: "0.1.0",
                             estado: "al día", pendiente: false)
        #expect(!igual.actualizacionDisponible)
        #expect(igual.textoVersion == "0.1.0")
        let noComparable = try hacerFila(instalada: "rama abc", disponible: "rama def",
                                    estado: "al día", pendiente: nil)
        #expect(!noComparable.actualizacionDisponible)
    }

    @Test("El respaldo se aísla en su campo y el salto histórico nunca se usa como destino")
    func respaldoEnCampoPropio() throws {
        let fila = try hacerFila(instalada: "b12716", disponible: "b12716",
                            estado: "b12707 → b12716 (la anterior queda de respaldo)",
                            pendiente: false)
        #expect(fila.versionRespaldo == "b12707")
        #expect(!fila.actualizacionDisponible)
        #expect(fila.textoVersion == "b12716")
        let sinRespaldo = try hacerFila(instalada: "b12716", disponible: "b12717",
                                   estado: "b12716 → b12717 (actualización en cola)",
                                   pendiente: true)
        #expect(sinRespaldo.versionRespaldo == nil)
        #expect(sinRespaldo.textoVersion == "b12716 → b12717")
    }
}

@Suite("Regresiones de Benchmarks", .estadoDePruebaPropio)
struct BenchmarksRegresionesTests {
    @Test("Cada fila del historial lleva métrica, unidad, modo y perfil; se agrupa por métrica")
    func historialAgrupado() throws {
        let historial = try Fixture.decodificar(RespuestaHistorialBenchmark.self, "historial_real")
        let grupos = VistaBenchmarks.filasPorMetrica(historial.ejecuciones)
        #expect(grupos.map(\.metrica.titulo) == [
            "Velocidad al leer", "Velocidad al escribir", "Primera respuesta", "Memoria pico", "Carga temporal",
        ])
        #expect(grupos.map(\.metrica.unidad) == ["tok/s", "tok/s", "s", "GB", "s"])
        #expect(grupos.allSatisfy { $0.filas.count == historial.ejecuciones.count })

        let lectura = try #require(grupos.first?.filas.first)
        #expect(lectura.metrica == .lecturaPrompt)
        #expect(lectura.modo.contains("mixta"))
        #expect(lectura.perfil == "Completo")
        let texto = VistaBenchmarks.textoMetrica(lectura)
        #expect(texto.contains("39") && texto.contains("tok/s"))

        let generacion = try #require(grupos[1].filas.first)
        #expect(generacion.valor == 517.95)
        let primerToken = try #require(grupos[2].filas.first)
        #expect(primerToken.valor == 0.01)
        #expect(VistaBenchmarks.textoMetrica(primerToken).contains("s"))

        let sinDato = try #require(grupos[1].filas.last)
        #expect(sinDato.valor == nil)
        #expect(VistaBenchmarks.textoMetrica(sinDato) == "No medido")
    }

    @Test("Sin caché ni perfil se dice sin dato en lugar de inventar un modo")
    func modoYPerfilSinDato() throws {
        let datos = Data("{}".utf8)
        let ejecucion = try JSONDecoder().decode(EjecucionBenchmark.self, from: datos)
        #expect(VistaBenchmarks.modoHistorial(ejecucion) == "modo sin dato")
        #expect(VistaBenchmarks.perfilHistorial(ejecucion) == "Sin dato")
    }
}

@Suite("Regresiones de las curvas", .estadoDePruebaPropio)
struct CurvasTests {
    private func curvasDesde(_ json: String) throws -> RespuestaCurvas {
        try JSONDecoder().decode(RespuestaCurvas.self, from: Data(json.utf8))
    }

    @Test("Sin selección no hay resultado: hace falta modelo y motor elegidos")
    func sinSeleccion() throws {
        let curvas = try curvasDesde("""
        {"inkling-2-mini":{"llamacpp":{"benchmark":{"estado":"ok","pared_s":0.0}}}}
        """)
        #expect(!CurvasMotorVista.haySeleccion(modelo: "", motorA: "llamacpp"))
        #expect(!CurvasMotorVista.haySeleccion(modelo: "inkling-2-mini", motorA: ""))
        #expect(CurvasMotorVista.haySeleccion(modelo: "inkling-2-mini", motorA: "llamacpp"))
        #expect(CurvasMotorVista.modalidadSinTokens(curvas: curvas, motores: [],
                                                     modelo: "inkling-2-mini", motor: "llamacpp") == nil)
    }

    @Test("Embeddings y decisión no ofrecen comparar tok/s")
    func modalidadesSinTokens() throws {
        let respuesta = try Fixture.decodificar(RespuestaMotores.self, "modelos_servicios_motores")
        let motores = respuesta.motores
        let curvas = try curvasDesde("""
        {"embeddinggemma-2":{"embeddinggemma":{"embeddings":{"estado":"ok","pared_s":0.0}}},
         "laya-multilingual":{"laya-mlx":{"decision":{"estado":"ok","pared_s":0.0}}}}
        """)
        #expect(CurvasMotorVista.modalidadSinTokens(curvas: curvas, motores: motores,
                                                     modelo: "embeddinggemma-2", motor: "embeddinggemma") == "embeddings")
        #expect(CurvasMotorVista.modalidadSinTokens(curvas: curvas, motores: motores,
                                                     modelo: "laya-multilingual", motor: "laya-mlx") == "decision")
        // Sin las hojas medidas, la modalidad declarada por el motor decide.
        let vacias = try curvasDesde("{}")
        #expect(CurvasMotorVista.modalidadSinTokens(curvas: vacias, motores: motores,
                                                     modelo: "embeddinggemma-2", motor: "embeddinggemma") == "embeddings")
    }

    @Test("`motores` ya cerrado: versión del runtime, modelo y repo/revisión son campos distintos")
    func b23YaCerrado() throws {
        let respuesta = try Fixture.decodificar(RespuestaMotores.self, "modelos_servicios_motores")
        let egemma = try #require(respuesta.motores.first { $0.id == "egemma" })
        #expect(egemma.versionInstalada == "0.1.0")
        #expect(egemma.modalidades == ["embeddings"])
        let modelo = try #require(egemma.modelosInstaladosB23.first)
        #expect(modelo.id == "embeddinggemma-2")
        #expect(modelo.modalidad == "embeddings")
        #expect(modelo.repo == nil)
        let fila = FilaMotor(egemma)
        #expect(fila.versionInstalada == "0.1.0")
        #expect(fila.nombresModelosB23 == ["EmbeddingGemma 2"])
    }
}
