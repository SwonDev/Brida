//
//  RegresionesMotoresYEstudioTests.swift — regresiones de la interfaz
//
//  Ninguna prueba lanza red, benchmarks ni generación: solo lecturas de
//  fixture, dobles inyectados y funciones puras de presentación.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@MainActor
@Suite("Regresiones de la interfaz", .estadoDePruebaPropio)
struct RegresionesMotoresYEstudioTests {

    // MARK: - 1. Distintivo de datos de demostración

    @Test("El distintivo aparece solo con semilla o fixture; nunca en uso normal")
    func distintivoDemostracion() {
        let normal = ["Brida", "--seccion=motores", "--apariencia=claro", "--desplazar=400"]
        #expect(!ArgumentosCaptura.hayDatosDemostracion(en: normal))
        #expect(!ArgumentosCaptura.hayDatosDemostracion(en: []))
        for sembrado in ["--estado=vacio", "--semilla=42", "--benchmark=historial",
                         "--novedades=aviso", "--prueba=embeddings", "--modalidad=decision",
                         "--curvas=embeddings", "--favoritos=semilla", "--videoFixture=a.mp4",
                         "--audioFixture=voz.wav", "--volumen=inventario", "--comparar=3",
                         "--escenaCaptura=semilla",
                         "--estudio=video-resultado", "--escaneo-simulado=1", "--planificar=x",
                         "--actualizacion-motor=egemma", "--respaldo-motor=llamacpp",
                         "--termica=critica", "--condicion=red", "--tooltip-forzado=descargar"] {
            #expect(ArgumentosCaptura.hayDatosDemostracion(en: ["Brida", sembrado]),
                    "Falta el distintivo para \(sembrado)")
        }
        #expect(ArgumentosCaptura.etiquetaDatosDemostracion == "Datos de demostración")
        let cabecera = DatosCabecera(subtitulo: "sub", lectura: nil, demostracion: true)
        #expect(cabecera.demostracion)
    }

    // MARK: - 2. Señales desde caché local sin red

    private struct LectorSenalesDoble: LectorSenalesRecomendaciones {
        let datos: Data?
        func leer() async throws -> CacheRecomendaciones {
            guard let datos else { throw ErrorLocal.archivoNoLegible("senales.json") }
            return try JSONDecoder().decode(CacheRecomendaciones.self, from: datos)
        }
    }

    private struct EjecutorSinOrdenes: EjecutorBackend, Sendable {
        func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
            throw ErrorBackend.datosNoValidos("La prueba no debe lanzar órdenes")
        }
    }

    private func respuestaConSenales() throws -> Data {
        var objeto = try Fixture.objeto("recomendaciones_exito")
        var candidatos = objeto["candidatos"] as? [[String: Any]] ?? []
        guard !candidatos.isEmpty else { throw FixtureError.faltaFixture("candidatos") }
        candidatos[0]["senales"] = [
            ["fuente": "hf", "peso": 0.0, "modalidad": "texto", "fecha": "2026-12-01 14:16",
             "edad_dias": 0.4, "frescura": "fresca", "procedencia": "Hugging Face", "resumen": "10 likes"],
            ["fuente": "release", "peso": 0.946, "modalidad": "texto",
             "fecha": "2026-11-23T17:03:20+00:00", "edad_dias": 1.6,
             "frescura": "fresca", "procedencia": "motores-descubrir", "resumen": "actividad del motor"]
        ]
        candidatos[0]["a_32k"] = [
            "contexto": 32768, "memoria_gib": 6.7, "margen_gib": 93.0, "cabe": true
        ]
        candidatos[0]["por_que"] =
            "cabe a 32K con 6,7 GB (margen 93,0 GB) · ~144 tok/s · motor con release reciente (0,94)"
        candidatos[0]["evaluaciones"] = [
            "repo": "Qwen/Qwen3.8-27B", "propio": false, "verificados": 1,
            "resultados": [
                ["dataset": "swe", "tarea": "pass@1", "valor": 42.0, "verificado": true],
                ["dataset": "terminal", "tarea": "pass@1", "valor": 35.0, "verificado": false],
            ] as [[String: Any]],
        ]
        objeto["candidatos"] = candidatos
        objeto["frescura"] = ["hf": ["capturado": "2026-12-01 14:16", "edad_h": 10.0]]
        objeto["pesos_regla"] = ["hf": "trendingScore entre candidatos"]
        return try Fixture.datos(objeto)
    }

    @Test("Las señales se leen en local y conservan fuente, peso y fecha")
    func senalesLocales() async throws {
        let cache = try RecomendadosDoble.cache()
        let almacen = AlmacenRecomendados(
            lector: LectorRecomendadosDoble(valor: cache, fallo: nil),
            lectorSenales: LectorSenalesDoble(datos: try respuestaConSenales()),
            ejecutor: EjecutorSinOrdenes()
        )
        await almacen.cargarCache()
        let fila = try #require(almacen.cache.valor?.candidatos.first)
        let senales = try #require(fila.senales)
        #expect(senales.count == 2)
        #expect(senales[0].fuente == "hf")
        #expect(senales[0].peso == 0.0)
        #expect(senales[0].fecha == "2026-12-01 14:16")
        #expect(senales[1].fuente == "release")
        #expect(senales[1].peso == 0.946)
        #expect(almacen.senalesDisponibles)
        #expect(almacen.cache.valor?.frescura?["hf"]?.capturado == "2026-12-01 14:16")
        #expect(VistaRecomendados.textoSinSenales == "La caché guardada no incluye señales")
        #expect(fila.a32K?.contexto == 32768)
        #expect(fila.a32K?.memoriaGib == 6.7)
        #expect(fila.porQue?.contains("cabe a 32K") == true)
        #expect(fila.evaluaciones?.cantidadResultados == 2)
        #expect(fila.evaluaciones?.cantidadVerificada == 1)
        let capacidad = try #require(fila.a32K)
        let resumenCapacidad = VistaRecomendados.resumen32K(capacidad)
        #expect(resumenCapacidad.contains("A 32K: cabe"))
        #expect(resumenCapacidad.contains("6,7 GB de memoria"))
        #expect(resumenCapacidad.contains("margen 93 GB"))
        let resumenEvaluaciones = VistaRecomendados.resumenEvaluaciones(try #require(fila.evaluaciones))
        #expect(resumenEvaluaciones == "Evaluaciones de su autor: 2 · 1 verificada")
        #expect(VistaRecomendados.textoUtil(fila.porQue)?.contains("cabe a 32K") == true)
        #expect(!resumenCapacidad.localizedCaseInsensitiveContains("sin dato"))
        #expect(!resumenEvaluaciones.localizedCaseInsensitiveContains("sin dato"))
        #expect(almacen.cache.valor?.candidatos.first?.senales?.isEmpty == false)
        let señalSinPeso = try JSONDecoder().decode(
            SenalRecomendacion.self,
            from: Data(#"{"fuente":"hf","modalidad":"texto"}"#.utf8)
        )
        #expect(!VistaRecomendados.tooltipDe(señalSinPeso).localizedCaseInsensitiveContains("sin dato"))
    }

    @Test("Sin señales se dice la caché no las incluye, no «Sin dato»")
    func sinSenales() async throws {
        let cache = try RecomendadosDoble.cache()
        let almacen = AlmacenRecomendados(
            lector: LectorRecomendadosDoble(valor: cache, fallo: nil),
            lectorSenales: LectorSenalesDoble(datos: nil),
            ejecutor: EjecutorSinOrdenes()
        )
        await almacen.cargarCache()
        #expect(!almacen.senalesDisponibles)
        #expect(almacen.cache.valor?.candidatos.first?.senales == nil)
        #expect(VistaRecomendados.textoSinSenales == "La caché guardada no incluye señales")
        #expect(!VistaRecomendados.textoSinSenales.localizedCaseInsensitiveContains("sin dato"))
    }

    @Test("La orden de señales nunca pide refresco ni red")
    func ordenSinRed() {
        #expect(OrdenBackend.recomendaciones.argumentos == ["recomendaciones", "--json"])
        #expect(!OrdenBackend.recomendaciones.argumentos.contains("--refrescar"))
        #expect(OrdenBackend(argv: ["recomendaciones", "--json"]) == .recomendaciones)
        #expect(OrdenBackend.esDenegada(["recomendaciones", "--json", "--refrescar"]))
        #expect(!OrdenBackend.recomendaciones.usaContratoComun)
    }

    // MARK: - 3. Mejor medida por modalidad

    private func benchmarkMultimediaB26() throws -> RespuestaBenchmarkMultimedia {
        let json = """
        {
          "version_contrato": 1, "capturado": "2026-11-25 05:16:00",
          "unidades": {}, "metricas_por_modalidad": {}, "principal": {},
          "medidas": [], "truncado": false, "error": null,
          "series": [
            {
              "clave_comparacion": "sha256:embedding-old",
              "modalidad": "embeddings",
              "condiciones": {"motor": "embeddinggemma", "motor_version": "2.0",
                              "modelo": "embeddinggemma-2", "cuantizacion": "bf16"},
              "metrica": "elementos_por_s", "unidad": "elementos/s", "mejor": "mayor",
              "n": 6, "n_con_dato": 6, "mediana": 120.0, "minimo": 110.0, "maximo": 130.0,
              "ultima": "2026-12-01 11:08:27", "medidas": ["old"]
            },
            {
              "clave_comparacion": "sha256:embedding-current",
              "modalidad": "embeddings",
              "condiciones": {"motor": "embeddinggemma", "motor_version": "2.1",
                              "modelo": "embeddinggemma-2", "cuantizacion": "int8"},
              "metrica": "elementos_por_s", "unidad": "elementos/s", "mejor": "mayor",
              "n": 6, "n_con_dato": 6, "mediana": 98.2, "minimo": 90.0, "maximo": 104.0,
              "ultima": "2026-12-02 11:08:27", "medidas": ["current"]
            },
            {
              "clave_comparacion": "sha256:decision",
              "modalidad": "decision",
              "condiciones": {"motor": "laya-mlx", "motor_version": "1.4",
                              "modelo": "laya-multilingual"},
              "metrica": "latencia_p50_ms", "unidad": "ms", "mejor": "menor",
              "n": 9, "n_con_dato": 9, "mediana": 38.56, "minimo": 36.0, "maximo": 44.62,
              "ultima": "2026-12-02 11:15:33", "medidas": ["decision"]
            }
          ]
        }
        """
        return try JSONDecoder().decode(RespuestaBenchmarkMultimedia.self, from: Data(json.utf8))
    }

    @Test("`benchmark-multimedia` muestra métrica, modalidad, unidad y fecha sin mezclar series")
    func medidasPorModalidad() throws {
        let motores = try Fixture.decodificar(RespuestaMotores.self, "modelos_servicios_motores")
        let filas = MotorDatos.filas(motores, benchmarkMultimedia: try benchmarkMultimediaB26())
        let egemma = try #require(filas.first { $0.id == "egemma" })
        let medidaE = try #require(egemma.mejorMedida)
        #expect(medidaE.modalidad == .embeddings)
        #expect(medidaE.rotulo == "Búsqueda por significado · elementos/s")
        #expect(medidaE.cifra == "98,2 elementos/s")
        #expect(!medidaE.cifra.contains("tok/s"))
        #expect(medidaE.procedencia.contains("02/12/26 11:08"))
        #expect(medidaE.procedencia.contains("6 medidas, 6 con dato"))
        #expect(medidaE.procedencia.contains("int8"))
        #expect(medidaE.procedencia.contains("mayor es mejor"))

        let laya = try #require(filas.first { $0.id == "laya-mlx" })
        let medidaD = try #require(laya.mejorMedida)
        #expect(medidaD.modalidad == .decision)
        #expect(medidaD.rotulo == "Decisión")
        #expect(medidaD.cifra == "39 ms")
        #expect(medidaD.pie?.isEmpty == false, "un tiempo a secas no dice de qué es")
        #expect(!medidaD.cifra.contains("tok/s"))
        #expect(medidaD.procedencia.contains("02/12/26 11:15"))
        #expect(medidaD.procedencia.contains("9 medidas, 9 con dato"))
        #expect(medidaD.procedencia.contains("menor es mejor"))

        #expect(ListaMotores.rotuloEscalaMedida == "Modalidad · métrica")
        #expect(medidaE.rotulo != ListaMotores.rotuloEscalaMedida)
        #expect(medidaD.rotulo != ListaMotores.rotuloEscalaMedida)
    }

    @Test("Sin medida comparable no se inventa ninguna cifra")
    func sinMedida() throws {
        let motores = try Fixture.decodificar(RespuestaMotores.self, "modelos_servicios_motores")
        let filas = MotorDatos.filas(motores, curvas: nil)
        #expect(filas.allSatisfy { $0.mejorMedida == nil })
    }

    // MARK: - 4. Resumen explícito de Harnesses

    @Test("El resumen separa activas confirmadas de sin confirmar")
    func resumenHarnesses() throws {
        func instancia(_ id: String, estado: String, trabajando: Bool?) throws -> InstanciaHarness {
            let json = """
            {"id":"\(id)","backend":null,"puerto":1,"pid":null,"pid_archivo":null,"socket":null,"log":null,
             "estado":"\(estado)","modelo":null,"trabajando":\(trabajando.map(String.init) ?? "null"),
             "slots_activos":null,"conexiones":null,"registro_mtime":null,"ultima_actividad":null}
            """
            return try JSONDecoder().decode(InstanciaHarness.self, from: Data(json.utf8))
        }
        let seisSinConfirmar = try (0..<6).map { indice in
            try instancia("h\(indice)", estado: "desconocido", trabajando: nil)
        }
        #expect(ResumenHarnesses.texto(seisSinConfirmar)
                == "6 instancias · 0 activas confirmadas · 6 sin confirmar")
        let mixtas = [
            try instancia("omp", estado: "desconocido", trabajando: true),
            try instancia("dsh", estado: "desconocido", trabajando: nil),
            try instancia("inactiva", estado: "inactivo", trabajando: nil),
        ]
        #expect(ResumenHarnesses.texto(mixtas)
                == "3 instancias · 1 activa confirmada · 1 sin confirmar · 1 inactiva")
    }

    // MARK: - 5. Cabecera del Estudio: no instalados con motivo

    @Test("El Estudio indica qué modalidad requiere cada motor no instalado")
    func cabeceraEstudio() throws {
        var objeto = try Fixture.objeto("generar_recursos_real")
        var motores = objeto["motores"] as? [String: Any] ?? [:]
        motores["seed-vc"] = ["instalado": false, "version": NSNull(), "aplica_lora": false]
        motores["mlx-audio"] = ["instalado": true, "version": "0.6.8", "aplica_lora": false]
        objeto["motores"] = motores
        var plantillas = objeto["plantillas"] as? [[String: Any]] ?? []
        plantillas.append([
            "id": "seed-vc-tts", "version": 1, "motor": "seed-vc",
            "tipo": "voz", "modo": "tts",
        ])
        objeto["plantillas"] = plantillas
        let recursos = try JSONDecoder().decode(
            RespuestaRecursosGenerar.self, from: try Fixture.datos(objeto))
        let lectura = try #require(VistaEstudio.resumenMotores(recursos))
        #expect(lectura.contains("ComfyUI Instalado"))
        #expect(lectura.contains("Generación de audio Instalado"))
        #expect(lectura.contains("Conversión de voz no instalado"))
        #expect(!lectura.contains("0.46.0") && !lectura.contains("0.6.8"))
        #expect(!lectura.localizedCaseInsensitiveContains("seed-vc"))
        #expect(lectura.contains("Voz"))
        #expect(lectura.contains("falta el motor local"))
        #expect(!lectura.localizedCaseInsensitiveContains("sin versión"))
        #expect(!lectura.localizedCaseInsensitiveContains("idol"))
        #expect(VistaEstudio.resumenMotores(nil) == nil)

        // El detalle va en filas sin recorte.
        let filas = VistaEstudio.filasMotores(recursos)
        #expect(!filas.isEmpty)
        #expect(filas.filter(\.instalado).allSatisfy { $0.detalle != "no instalado" })
        #expect(VistaEstudio.filasMotores(nil).isEmpty)
    }
}
