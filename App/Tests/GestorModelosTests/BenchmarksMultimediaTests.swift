//
//  BenchmarksMultimediaTests.swift — contrato real, separación de series y confirmación.
//

import Foundation
import GestorModelosCore
@testable import GestorModelos
import Testing

@Suite("Benchmarks multimedia", .estadoDePruebaPropio)
struct BenchmarksMultimediaTests {
    @Test("La captura real conserva medidas, modalidades y series de `benchmark-multimedia`")
    func historialReal() throws {
        let respuesta = try Fixture.decodificar(RespuestaMedidaMultimedia.self, "benchmarks_real")
        #expect(respuesta.versionContrato.valor == 1)
        #expect(respuesta.error == .ninguno)
        #expect(respuesta.truncado == false)
        #expect(respuesta.medidas.count == 27)
        #expect(respuesta.series.count == 23)
        #expect(Set(respuesta.medidas.map(\.modalidad)) == Set(ModalidadBenchmarkMultimedia.allCases))

        let imagen = try #require(respuesta.medidas.first { $0.modalidad == .imagen })
        #expect(imagen.valor("segundos_por_imagen") == 25.26)
        #expect(imagen.condiciones.texto("motor_version") == "v0.46.0")
        #expect(imagen.condiciones.texto("resolucion") == "832x1024")
        #expect(imagen.condiciones.texto("pasos") == "6")
        #expect(imagen.cache["modelo_en_memoria"] == .booleano(false))

        let voz = try #require(respuesta.series.first { $0.modalidad == .audioVoz })
        #expect(voz.metrica == "rtf")
        #expect(voz.unidad == "s de cálculo por s de audio")
        #expect(voz.mejor == "menor")
    }

    @Test("La misma clave agrupa repeticiones y ninguna modalidad comparte su serie")
    func agrupacionExacta() throws {
        let respuesta = try Fixture.decodificar(RespuestaMedidaMultimedia.self, "benchmarks_real")
        let claveImagen = "sha256:fcb3beb079d487cdabe204144a0ccd10"
        let serie = try #require(respuesta.series.first { $0.claveComparacion == claveImagen })
        #expect(serie.modalidad == .imagen)
        #expect(serie.n == 2)
        #expect(serie.nConDato == 2)
        #expect(respuesta.medidas(modalidad: .imagen).filter { $0.claveComparacion == claveImagen }.count == 2)
        #expect(respuesta.series(modalidad: .audioVoz).contains { $0.claveComparacion == claveImagen } == false)
        #expect(Set(respuesta.series.map(\.id)).count == respuesta.series.count)
    }

    @Test("Los null declarados como sin_dato siguen vacíos, nunca se vuelven cero")
    func datosAusentes() throws {
        let respuesta = try Fixture.decodificar(RespuestaMedidaMultimedia.self, "benchmarks_real")
        let musica = try #require(respuesta.medidas.first {
            $0.modalidad == .musica && $0.sinDato.contains("rtf")
        })
        #expect(musica.valor("rtf") == nil)
        #expect(musica.sinDato.contains("rtf"))
        #expect(musica.metricas["rtf"] != nil)
        #expect(respuesta.unidades["rtf"]?.mejor == "menor")
    }

    @Test("Las medidas 3D conservan métricas, caché y condiciones sin inventar datos")
    func metricasTresD() throws {
        let respuesta = try Fixture.decodificar(RespuestaMedidaMultimedia.self, "benchmarks_real")
        let medida = try #require(respuesta.medidas.first { $0.modalidad == .tresD })

        #expect(respuesta.principal[ModalidadBenchmarkMultimedia.tresD.rawValue] == "generacion_s")
        #expect(medida.valor("generacion_s") == 86.97)
        #expect(medida.valor("artefacto_bytes") == 4_456_863)
        #expect(medida.valor("gaussianos") == 65_536)
        #expect(medida.condiciones.texto("motor_version") == "c-8db7003")
        #expect(medida.condiciones.texto("loras") == "Ninguno")
        #expect(medida.condiciones.texto("revision") == nil)
        #expect(medida.cache["modelo_en_memoria"] == .booleano(false))
        #expect(medida.cache["carga_s"] == .numero(8.23))
        #expect(medida.estadoTermico == nil)
    }

    @Test("Una serie ignora medidas de otra clave y no duplica sus IDs")
    @MainActor
    func medidasNoMezclanClaves() throws {
        var raiz = try #require(JSONSerialization.jsonObject(with: Fixture.datos("benchmarks_real")) as? [String: Any])
        var medidas = try #require(raiz["medidas"] as? [[String: Any]])
        var series = try #require(raiz["series"] as? [[String: Any]])
        let indiceSerie = try #require(series.firstIndex {
            $0["modalidad"] as? String == "3d" && (($0["medidas"] as? [String])?.isEmpty == false)
        })
        var serieJSON = series[indiceSerie]
        let idsOriginales = try #require(serieJSON["medidas"] as? [String])
        let idOriginal = try #require(idsOriginales.first)
        var medidaAjena = try #require(medidas.first { $0["id"] as? String == idOriginal })
        medidaAjena["id"] = "medida-otra-clave"
        medidaAjena["clave_comparacion"] = "sha256:otra-clave"
        medidas.append(medidaAjena)
        serieJSON["medidas"] = idsOriginales + ["medida-otra-clave", idOriginal]
        series[indiceSerie] = serieJSON
        raiz["medidas"] = medidas
        raiz["series"] = series

        let datos = try JSONSerialization.data(withJSONObject: raiz, options: [.sortedKeys])
        let respuesta = try JSONDecoder().decode(RespuestaMedidaMultimedia.self, from: datos)
        let clave = try #require(serieJSON["clave_comparacion"] as? String)
        let serie = try #require(respuesta.series.first { $0.claveComparacion == clave })
        let almacen = AlmacenBenchmarksMultimedia()
        almacen.respuesta = respuesta

        #expect(almacen.medidas(para: serie).map(\.id) == idsOriginales)
    }

    @Test("Un ID repetido en el historial se omite sin tumbar la serie")
    @MainActor
    func idMedidaAmbiguo() throws {
        var raiz = try #require(JSONSerialization.jsonObject(with: Fixture.datos("benchmarks_real")) as? [String: Any])
        var medidas = try #require(raiz["medidas"] as? [[String: Any]])
        let original = try #require(medidas.first { $0["modalidad"] as? String == "3d" })
        medidas.append(original)
        raiz["medidas"] = medidas

        let datos = try JSONSerialization.data(withJSONObject: raiz, options: [.sortedKeys])
        let respuesta = try JSONDecoder().decode(RespuestaMedidaMultimedia.self, from: datos)
        let serie = try #require(respuesta.series.first { $0.modalidad == .tresD })
        let almacen = AlmacenBenchmarksMultimedia()
        almacen.respuesta = respuesta

        #expect(almacen.medidas(para: serie).isEmpty)
    }

    @Test("La entrada de preparación y ejecución respeta el stdin JSON `benchmark-multimedia`")
    func stdinB26() throws {
        let preparada = EntradaBenchmarkMultimedia(modalidad: .imagen, modelo: "sdxl/modelo", repeticiones: 2)
        #expect(String(decoding: try preparada.datosJSON(), as: UTF8.self) ==
                #"{"modalidad":"imagen","modelo":"sdxl/modelo","repeticiones":2,"version_contrato":1}"#)

        let firma = DatosFirmaBrida(fecha: "1970-01-01T00:00:00Z", nonce: "nonce-prueba-0001", valor: "Zg==")
        let confirmada = EntradaBenchmarkMultimedia(
            modalidad: .audioVoz, modelo: "kokoro", repeticiones: 3,
            confirmacion: DatosConfirmacionHuella(huella: "H", confirmado: true, firma: firma))
        let json = String(decoding: try confirmada.datosJSON(), as: UTF8.self)
        #expect(!json.contains("\"accion\":"))
        #expect(json.contains("\"confirmado\":true"))
        #expect(json.contains("\"huella\":\"H\""))
        #expect(json.contains("\"modalidad\":\"audio_voz\""))
    }

    @Test("Vídeo se mide con la medida estándar; 3D necesita una imagen de entrada")
    func modalidadesMedibles() {
        #expect(ModalidadBenchmarkMultimedia.imagen.admiteMedicionEstandar)
        #expect(ModalidadBenchmarkMultimedia.video.admiteMedicionEstandar)
        #expect(ModalidadBenchmarkMultimedia.audioVoz.admiteMedicionEstandar)
        #expect(ModalidadBenchmarkMultimedia.musica.admiteMedicionEstandar)
        #expect(!ModalidadBenchmarkMultimedia.tresD.admiteMedicionEstandar)
        #expect(!ModalidadBenchmarkMultimedia.embeddings.admiteMedicionEstandar)
        #expect(!ModalidadBenchmarkMultimedia.decision.admiteMedicionEstandar)
    }

    @Test("La entrada multimedia lleva motor, versión y parámetros aplicables")
    func entradaConMotorYParametros() throws {
        let entrada = EntradaBenchmarkMultimedia(
            modalidad: .imagen, modelo: "sdxl/modelo", repeticiones: 2,
            motor: "comfyui", motorVersion: "v0.46.0", pasos: 12,
            resolucion: "768x1024", concurrencia: 2
        )
        let json = String(decoding: try entrada.datosJSON(), as: UTF8.self)
        #expect(json.contains("\"motor\":\"comfyui\""))
        #expect(json.contains("\"motor_version\":\"v0.46.0\""))
        #expect(json.contains("\"pasos\":12"))
        #expect(json.contains("\"resolucion\":\"768x1024\""))
        #expect(json.contains("\"concurrencia\":2"))
        let sinExtras = EntradaBenchmarkMultimedia(modalidad: .imagen, modelo: "m")
        #expect(String(decoding: try sinExtras.datosJSON(), as: UTF8.self) ==
                #"{"modalidad":"imagen","modelo":"m","version_contrato":1}"#)
    }

    @Test("Las condiciones `benchmark-multimedia` publican chip, RAM y macOS cuando existen")
    func condicionesHardware() throws {
        let json = #"{"motor":"comfyui","chip":"Apple M4 Max","ram_gib":128,"macos":"15.6","modelo":"sdxl"}"#
        let condiciones = try JSONDecoder().decode(CondicionesMedidaMultimedia.self, from: Data(json.utf8))
        #expect(condiciones.chip == "Apple M4 Max")
        #expect(condiciones.ramGib == 128)
        #expect(condiciones.macos == "15.6")
        let vista = PresentacionSeries.condiciones(condiciones)
        #expect(vista.informadas.contains { $0.titulo == "Chip" })
        #expect(vista.informadas.contains { $0.titulo == "RAM (GB)" })
        #expect(vista.informadas.contains { $0.titulo == "macOS" })
    }

    @Test("Los motores y parámetros de la medida salen de las plantillas del recurso")
    @MainActor
    func motorYParametrosDelRecurso() async throws {
        let historial = try Fixture.datos("benchmarks_real")
        let recursos = Data("""
        {"version_contrato":1,
         "recursos":[{"id":"sdxl/x.safetensors","carpeta":"checkpoints","motor":"comfyui",
                      "nombre":"X","familia":"sdxl","plantillas":["sdxl-txt2img@v1"]}],
         "plantillas":[{"id":"sdxl-txt2img","version":1,"motor":"comfyui","tipo":"imagen",
                        "modo":"txt2img","familias":["sdxl"],"admite_negativo":true,
                        "parametros":{"ancho":{"tipo":"entero","min":512,"max":2048,"multiplo":64,"defecto":1024},
                                      "alto":{"tipo":"entero","min":512,"max":2048,"multiplo":64,"defecto":1024},
                                      "pasos":{"tipo":"entero","min":1,"max":50,"defecto":20},
                                      "seed":{"tipo":"semilla"}},
                        "entradas_requeridas":[],"requiere_modelo":true,"requiere_prompt":true,"admite_loras":true}],
         "motores":{"comfyui":{"instalado":true,"version":"v0.46.0","aplica_lora":true}},
         "error":null}
        """.utf8)
        let ejecutor = EjecutorDoble { orden in
            switch orden {
            case .benchmarkMultimedia:
                return .success(RespuestaRunner(orden: orden, codigoSalida: 0, datos: historial))
            case .generarRecursos:
                return .success(RespuestaRunner(orden: orden, codigoSalida: 0, datos: recursos))
            default:
                return nil
            }
        }
        let almacen = AlmacenBenchmarksMultimedia(ejecutor: ejecutor)
        await almacen.cargar(modeloFijado: "sdxl/x.safetensors")
        #expect(almacen.modelo == "sdxl/x.safetensors")
        #expect(almacen.motoresMedicion.map { $0.0 } == ["comfyui"])
        #expect(almacen.motoresMedicion.first?.1 == "comfyui · v0.46.0")
        #expect(almacen.versionMedicion == "v0.46.0")
        #expect(almacen.pasos == 20)
        #expect(almacen.resolucion == "1024x1024")
        #expect(almacen.pasosDisponibles.contains(20))
        #expect(almacen.resolucionesDisponibles.contains("1024x1024"))
    }

    @Test("Las dos órdenes `benchmark-multimedia` son cerradas y la ejecución queda clasificada como `trabajo`")
    func allowlistB26() throws {
        let lectura = try #require(OrdenBackend(argv: ["benchmark-multimedia", "--json"]))
        #expect(lectura == .benchmarkMultimedia)
        #expect(lectura.usaStdinJSON == false)
        #expect(lectura.argumentos == ["benchmark-multimedia", "--json"])

        let ejecucion = try #require(OrdenBackend(argv: ["benchmark-multimedia", "ejecutar", "--json-stdin"]))
        #expect(ejecucion == .benchmarkMultimediaEjecutar)
        #expect(ejecucion.usaStdinJSON)
        #expect(ejecucion.limiteStdin == 64 * 1024)
        #expect(ejecucion.familiaTrabajo == "B10")
        #expect(ejecucion.argumentos == ["benchmark-multimedia", "ejecutar", "--json-stdin"])
        #expect(OrdenBackend(argv: ["benchmark-multimedia", "ejecutar", "--json"]) == nil)
        #expect(OrdenBackend(argv: ["benchmark-multimedia", "--json", "--refrescar"]) == nil)
    }

    @Test("El estado del padre de `benchmark-multimedia` expone hijos y no ofrece cancelar el padre")
    func estadoPadre() throws {
        let json = #"{"version_contrato":1,"job_id":"bm-01","tipo":"benchmark_multimedia","estado":"ejecutando","paso":"medida 1 de 2","progreso":null,"aplazado":null,"vista_previa":null,"salidas":[],"hijos":["gen-01"],"cancelable":false,"error":null}"#
        let estado = try JSONDecoder().decode(EstadoTrabajoBenchmarkMultimedia.self, from: Data(json.utf8))
        #expect(estado.estado == .ejecutando)
        #expect(estado.hijos == ["gen-01"])
        #expect(estado.cancelable == false)
        #expect(estado.error == .ninguno)
    }

    @Test("Los filtros del historial aparecen antes de terminar la lectura de recursos")
    @MainActor
    func filtrosAntesDeRecursos() async throws {
        let historial = try Fixture.datos("benchmarks_real")
        let respuesta = try JSONDecoder().decode(RespuestaMedidaMultimedia.self, from: historial)
        let modelo = try #require(respuesta.medidas.first { $0.modalidad == .imagen }?.condiciones.modelo)
        let recursos = Data(#"{"version_contrato":1,"recursos":[],"plantillas":[],"motores":{},"error":null}"#.utf8)
        let puerta = PuertaRecursosBenchmark(datos: recursos)
        let ejecutor = EjecutorBenchmarkPendiente(historial: historial, puerta: puerta)
        let almacen = AlmacenBenchmarksMultimedia(ejecutor: ejecutor)

        let carga = Task { await almacen.cargar() }
        await puerta.esperarInicio()
        #expect(almacen.fase == .cargando)
        #expect(almacen.modelo == modelo)
        #expect(almacen.modelosDisponibles.contains(modelo))

        await puerta.abrir()
        await carga.value
        #expect(almacen.fase == .listo)
    }

    @Test("La medida de voz lista el modelo cuya plantilla publica audio_voz")
    @MainActor
    func medidaVozUsaLaPlantillaAudioVoz() throws {
        let recursos = Data("""
        {"version_contrato":1,
         "recursos":[{"id":"kokoro-82m","carpeta":"tts","motor":"mlx-audio","nombre":"Kokoro 82M",
                      "plantillas":["kokoro-tts@v1"],"verificado":true}],
         "plantillas":[{"id":"kokoro-tts","version":1,"motor":"mlx-audio","tipo":"audio_voz",
                        "modo":"tts","familias":["kokoro"],"requiere_modelo":true,"requiere_prompt":true}],
         "motores":{"mlx-audio":{"instalado":true}},
         "error":null}
        """.utf8)
        let almacen = AlmacenBenchmarksMultimedia()
        almacen.recursos = try JSONDecoder().decode(RespuestaRecursosGenerar.self, from: recursos)
        almacen.modalidad = .audioVoz
        almacen.modelo = "kokoro-82m"
        #expect(almacen.modeloPuedeMedirse,
                "las plantillas de voz publican audio_voz; con la clave de galería «voz» no habría modelo medible")
    }
}

private struct EjecutorBenchmarkPendiente: EjecutorBackend, Sendable {
    let historial: Data
    let puerta: PuertaRecursosBenchmark

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        let datos: Data
        if orden == .benchmarkMultimedia {
            datos = historial
        } else if orden == .generarRecursos {
            datos = await puerta.leer()
        } else {
            throw DobleAlmacenError.sinRespuesta(orden)
        }
        return RespuestaRunner(orden: orden, codigoSalida: 0, datos: datos)
    }
}

private actor PuertaRecursosBenchmark {
    private let datos: Data
    private var lecturaIniciada = false
    private var esperandoInicio: [CheckedContinuation<Void, Never>] = []
    private var continuarLectura: CheckedContinuation<Void, Never>?

    init(datos: Data) { self.datos = datos }

    func leer() async -> Data {
        lecturaIniciada = true
        esperandoInicio.forEach { $0.resume() }
        esperandoInicio.removeAll()
        await withCheckedContinuation { continuarLectura = $0 }
        return datos
    }

    func esperarInicio() async {
        guard !lecturaIniciada else { return }
        await withCheckedContinuation { esperandoInicio.append($0) }
    }

    func abrir() {
        continuarLectura?.resume()
        continuarLectura = nil
    }
}
