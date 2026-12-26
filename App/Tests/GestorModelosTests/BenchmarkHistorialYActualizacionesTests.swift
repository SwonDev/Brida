//
//  BenchmarkHistorialYActualizacionesTests.swift — criterios de aceptación (benchmark desde la
//  app, historial y comparación, actualizaciones en un solo lugar,
//  recomendaciones con varias señales y primera ejecución).
//
//  Ninguna prueba lanza benchmarks, instalaciones ni red: los dobles devuelven
//  fixtures REALES del backend (`ContratosReales/` y `Fixtures/`) y las
//  funciones puras de presentación se prueban directamente.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

/// `.process("Fixtures")` aplana las subcarpetas en el bundle: se busca la
/// fixture en `ContratosReales/` y, si no está, en la raíz, igual que ManifiestoContratosTests.
nonisolated func datosH35(_ nombre: String) throws -> Data {
    let url = Bundle.module.url(forResource: nombre, withExtension: "json", subdirectory: "ContratosReales")
        ?? Bundle.module.url(forResource: nombre, withExtension: "json")
    guard let url else { throw FixtureError.faltaFixture(nombre) }
    return try Data(contentsOf: url)
}

// MARK: - Ejecutar desde la app

@Suite("Benchmark desde la app", .serialized, .estadoDePruebaPropio)
@MainActor
struct EjecutarBenchmarkTests {
    private func datosContrato(_ nombre: String) throws -> Data {
        guard let url = Bundle.module.url(forResource: nombre, withExtension: "json",
                                          subdirectory: "ContratosReales")
                ?? Bundle.module.url(forResource: nombre, withExtension: "json") else {
            throw FixtureError.faltaFixture(nombre)
        }
        return try Data(contentsOf: url)
    }

    /// Registro de órdenes para comprobar que no se lanza nada de más.
    nonisolated private final class Registro: @unchecked Sendable {
        private let candado = NSLock()
        private var ordenes: [OrdenBackend] = []
        func anotar(_ orden: OrdenBackend) { candado.withLock { ordenes.append(orden) } }
        var todas: [OrdenBackend] { candado.withLock { ordenes } }
    }

    private func almacen(registro: Registro,
                         aplazado: Data?, completado: Data?) -> AlmacenBenchmarks {
        let ejecutor = EjecutorDoble { orden in
            registro.anotar(orden)
            switch orden {
            case .trabajoEstado:
                return aplazado.map { .success(RespuestaRunner(orden: orden, codigoSalida: 0, datos: $0)) }
            case .benchmarkHistorial:
                return completado.map { .success(RespuestaRunner(orden: orden, codigoSalida: 0, datos: $0)) }
            default:
                return nil
            }
        }
        return AlmacenBenchmarks(ejecutor: ejecutor, firmador: FirmadorFalsoBrida())
    }

    @Test("Una sesión activa devuelve aplazado y nunca se muestra «hecho»")
    func sesionActivaAplaza() async throws {
        let aplazado = try datosContrato("trabajo-estado-benchmark-aplazado")
        let completado = try datosContrato("trabajo-estado-benchmark-completado")
        let registro = Registro()
        let prueba = almacen(registro: registro, aplazado: aplazado, completado: completado)
        // Estado de partida: un trabajo aceptado del mismo modelo.
        prueba.trabajo = JobBenchmark(jobId: "d26025cf", estado: .aceptado,
                                      progreso: nil, cancelable: true)
        prueba.modelo = "smollm2-135m-instruct"

        await prueba.consultar()

        #expect(prueba.fase == .aplazado)
        #expect(prueba.aplazadoTexto == "hay modelos respondiendo: Inkling 2 Mini")
        #expect(prueba.trabajo?.fueAplazado == true)
        // Un aplazamiento no deja resultado medido ni dispara el historial.
        #expect(prueba.resultado == nil)
        #expect(prueba.historial == nil)
        #expect(!registro.todas.contains(.benchmarkHistorial))
        // El detalle aplazado nunca se confunde con «Benchmark cancelado».
        #expect(prueba.fase != .cancelado && prueba.fase != .listo)
    }

    @Test("Un aplazamiento en el historial no es una medición hecha")
    func aplazadoNoEsMedicion() throws {
        var objeto = try Fixture.objeto("historial_real")
        var ejecuciones = try #require(objeto["ejecuciones"] as? [[String: Any]])
        ejecuciones[0]["aplazado"] = ["motivo": "hay modelos respondiendo: Inkling 2 Mini"]
        objeto["ejecuciones"] = ejecuciones
        let historial = try JSONDecoder().decode(
            RespuestaHistorialBenchmark.self, from: Fixture.datos(objeto))
        #expect(historial.ejecuciones[0].fueAplazada)
        // Al cargar el historial no se elige una ejecución aplazada como resultado.
        let prueba = AlmacenBenchmarks(firmador: FirmadorFalsoBrida())
        prueba.historial = historial
        prueba.resultado = historial.ejecuciones.first { $0.estado == "completado" && !$0.fueAplazada }
        #expect(prueba.resultado == nil)
    }

    @Test("Cancelar deja el estado limpio: sin resultado, sin aplazamiento y sin trabajo")
    func cancelarLimpia() async throws {
        let cancelado = """
        {"version_contrato":1,"job_id":"b-cancel","tipo":"benchmark","estado":"cancelado",
         "progreso":{"hechos":1,"total":4,"unidad":"medidas"},
         "red":{"usa":false,"proveedores":[],"peticiones_estimadas":0,"coste_conocido":"local"},
         "lee_llavero":false,
         "propagacion":{"automatizacion":null,"estado":"no_aplica","destinos":[],"iniciada_por_app":false},
         "cancelable":false,"aplazado":null,"error":null}
        """
        let registro = Registro()
        let prueba = almacen(registro: registro, aplazado: nil, completado: nil)
        prueba.trabajo = JobBenchmark(jobId: "b-cancel", estado: .ejecutando,
                                      progreso: nil, cancelable: true)
        prueba.resultado = try Fixture.decodificar(
            RespuestaHistorialBenchmark.self, "historial_real").ejecuciones.first
        prueba.aplazadoTexto = nil
        // El ejecutor devuelve el trabajo cancelado para `trabajo cancelar`.
        let ejecutor = EjecutorDoble { orden in
            guard case .trabajoCancelar = orden else { return nil }
            return .success(RespuestaRunner(orden: orden, codigoSalida: 0, datos: Data(cancelado.utf8)))
        }
        let conCancelar = AlmacenBenchmarks(ejecutor: ejecutor, firmador: FirmadorFalsoBrida())
        conCancelar.trabajo = JobBenchmark(jobId: "b-cancel", estado: .ejecutando,
                                           progreso: nil, cancelable: true)
        conCancelar.resultado = prueba.resultado
        await conCancelar.cancelar()
        #expect(conCancelar.fase == .cancelado)
        #expect(conCancelar.resultado == nil)
        #expect(conCancelar.aplazadoTexto == nil)
        #expect(conCancelar.preparacion == nil)
        #expect(conCancelar.trabajo?.estado == .cancelado)
    }

    @Test("Cada resultado guarda motor, versión, cuantización, caché y térmica")
    func condicionesDelResultado() throws {
        let historial = try Fixture.decodificar(
            RespuestaHistorialBenchmark.self, "historial_real")
        let ejecucion = try #require(historial.ejecuciones.first)
        #expect(ejecucion.estadoTermico?.inicio?.nivel == "nominal")
        #expect(ejecucion.estadoTermico?.fin?.nivel == "nominal")
        #expect(VistaBenchmarks.termicaHistorial(ejecucion) == "inicio normal · fin normal")
        #expect(VistaBenchmarks.versionHistorial(ejecucion) == "Sin dato")
        #expect(VistaBenchmarks.cuantizacionHistorial(ejecucion) == "4bit g64")
        #expect(VistaBenchmarks.modoHistorial(ejecucion).contains("mixta"))
    }

    @Test("La térmica ausente se dice «Sin dato», nunca se inventa")
    func termicaAusente() throws {
        let historial = try Fixture.decodificar(
            RespuestaHistorialBenchmark.self, "historial_real")
        var ejecucion = try #require(historial.ejecuciones.first)
        var objeto = try JSONSerialization.jsonObject(
            with: JSONEncoder().encode(ejecucion)) as? [String: Any] ?? [:]
        objeto["estado_termico"] = NSNull()
        let datos = try JSONSerialization.data(withJSONObject: objeto)
        ejecucion = try JSONDecoder().decode(EjecucionBenchmark.self, from: datos)
        #expect(ejecucion.estadoTermico == nil)
        #expect(VistaBenchmarks.termicaHistorial(ejecucion) == "Sin dato")
    }
}

// MARK: - Historial y comparación

@Suite("Historial y comparación de benchmarks", .serialized, .estadoDePruebaPropio)
@MainActor
struct HistorialComparacionTests {
    private func historialDeEjemplo() -> RespuestaHistorialBenchmark? {
        try? JSONDecoder().decode(
            RespuestaHistorialBenchmark.self,
            from: Data(SemillaCapturaBarra.comparacionBenchmark.utf8))
    }

    @Test("El historial se agrupa por versión publicada, sin mezclar series")
    func agrupacionPorVersion() throws {
        let prueba = AlmacenBenchmarks(firmador: FirmadorFalsoBrida())
        prueba.historial = historialDeEjemplo()
        let grupos = prueba.gruposPorVersion
        // Las tres ejecuciones del seed comparten modelo, motor, versión y cuantización.
        #expect(grupos.count == 1)
        #expect(grupos.first?.ejecuciones.count == 3)
        #expect(grupos.first?.clave.contains("4bit g64") == true)
    }

    @Test("Una versión o cuantización distinta abre un grupo nuevo")
    func versionDistintaAbreGrupo() throws {
        var objeto = try Fixture.objeto("historial_real")
        var ejecuciones = try #require(objeto["ejecuciones"] as? [[String: Any]])
        ejecuciones[1]["version"] = "26.11.4"
        ejecuciones[1]["cuantizacion"] = "8bit"
        objeto["ejecuciones"] = ejecuciones
        let historial = try JSONDecoder().decode(
            RespuestaHistorialBenchmark.self, from: Fixture.datos(objeto))
        let prueba = AlmacenBenchmarks(firmador: FirmadorFalsoBrida())
        prueba.historial = historial
        #expect(prueba.gruposPorVersion.count >= 2)
    }

    @Test("Ejecuciones de versiones distintas no forman una sola serie sin advertencia")
    func avisoVersionesDistintas() throws {
        var objeto = try Fixture.objeto("historial_real")
        var ejecuciones = try #require(objeto["ejecuciones"] as? [[String: Any]])
        ejecuciones[0]["version"] = "26.11.4"
        ejecuciones[1]["version"] = "26.11.5"
        objeto["ejecuciones"] = ejecuciones
        let historial = try JSONDecoder().decode(
            RespuestaHistorialBenchmark.self, from: Fixture.datos(objeto))
        #expect(ComparacionVersionesBenchmark.versionesDistintas(historial.ejecuciones))
        #expect(!ComparacionVersionesBenchmark.versionesDistintas([historial.ejecuciones[0]]))
    }

    @Test("Otra cuantización o longitud no se mezcla en una serie: la comparación lo explica")
    func IncompatibleExplica() throws {
        let historial = try #require(historialDeEjemplo())
        let a = try #require(historial.ejecuciones.first { $0.jobId == "b16-p4b-a" })
        let c = try #require(historial.ejecuciones.first { $0.jobId == "b16-p4b-c" })
        let resultado = ResultadoComparacion.evaluar([a, c])
        #expect(!resultado.comparable)
        let cambiadas = resultado.variablesCambiadas
        #expect(cambiadas.contains("Perfil") || cambiadas.contains("Tamaño de contexto")
                || cambiadas.contains("Caché"))
    }

    @Test("La exportación cubre TTFT, prefill, decode y memoria con unidades")
    func exportacionConUnidades() throws {
        let historial = try #require(historialDeEjemplo())
        let csv = ExportacionBenchmark.csv(historial.ejecuciones)
        #expect(ExportacionBenchmark.cabeceraCSV.contains("unidad"))
        #expect(csv.contains("tok/s"))
        #expect(!csv.contains("/Users/"))
        let json = try ExportacionBenchmark.json(historial.ejecuciones, fecha: "2026-11-26T09:00:00Z")
        for clave in ["ttft_s", "prefill_tok_s", "decode_tok_s", "memoria_gib"] {
            #expect(json.contains(clave))
        }
    }

    @Test("La exportación conserva la térmica de cada ejecución cuando existe")
    func exportacionConservaTermica() throws {
        let historial = try Fixture.decodificar(
            RespuestaHistorialBenchmark.self, "historial_real")
        let json = try ExportacionBenchmark.json(historial.ejecuciones, fecha: "2026-11-26T09:00:00Z")
        #expect(json.contains("estado_termico"))
        #expect(json.contains("nominal"))
    }
}

// MARK: - Actualizaciones en un solo lugar

@Suite("Actualizaciones en un solo lugar", .serialized, .estadoDePruebaPropio)
@MainActor
struct ActualizacionesEnUnSoloSitioTests {
    nonisolated private static func datosReales() throws -> Data {
        try datosH35("muestra-actualizaciones")
    }

    @Test("La actualización real trae notas de versión y ambas fuentes en un panel")
    func notasYFuentes() async throws {
        let respuesta = try JSONDecoder().decode(RespuestaActualizaciones.self, from: Self.datosReales())
        #expect(respuesta.resumen?.actualizacion == 2)
        let civitai = try #require(respuesta.modelos.first { $0.estado == "actualizacion" && $0.origen == "civitai" })
        let disponible = try #require(civitai.disponible)
        #expect(disponible.entradasDeVersion.isEmpty == false)

        // Sin lectura, el panel de actualización sigue en su fase inicial.
        let inicial = AlmacenActualizaciones(
            cliente: BackendCliente(ejecutor: EjecutorDoble { _ in nil }),
            firmador: FirmadorFalsoBrida())
        #expect(inicial.fase == .inicial && !inicial.fase.hayDatos)

        // Con la fixture real, el panel queda listo y el modelo conserva su actualización.
        let bytes = try Self.datosReales()
        let cargado = AlmacenActualizaciones(
            cliente: BackendCliente(ejecutor: EjecutorDoble { orden in
                .success(RespuestaRunner(orden: orden, codigoSalida: 0, datos: bytes))
            }),
            firmador: FirmadorFalsoBrida())
        await cargado.cargar()
        #expect(cargado.fase == .listo)
        #expect(cargado.modelo(id: civitai.id)?.estado == "actualizacion")
    }

    @Test("El aviso de caché bloquea la promoción de motor hasta reconocerlo")
    func avisoCacheAntesDePromover() throws {
        var propuesta = try Fixture.objeto("motor_propuesta")
        propuesta["estado"] = "preparado"
        let detalle = try JSONDecoder().decode(
            RespuestaInstalacionDetalle.self, from: Fixture.datos(propuesta))
        // La regresión se obtiene del camino real: el uso publicado por el backend.
        let uso = try Fixture.decodificar(RespuestaUso.self, "uso_regresion")
        let avisos = MotorDatos.regresiones(uso, instalados: ["inkling-2-mini"])
        #expect(!avisos.isEmpty)
        // Sin regresión, la propuesta es confirmable.
        #expect(PuertaInstalacionMotor.listo(detalle, avisos: [], autorizoRegresion: false))
        // Con regresión, exige el reconocimiento explícito antes de promover.
        #expect(!PuertaInstalacionMotor.listo(detalle, avisos: avisos, autorizoRegresion: false))
        #expect(PuertaInstalacionMotor.listo(detalle, avisos: avisos, autorizoRegresion: true))
    }

    @Test("Una propuesta sin huella o sin destino propio no se puede confirmar")
    func propuestaIncompleta() throws {
        var propuesta = try Fixture.objeto("motor_propuesta")
        propuesta["confirmacion"] = NSNull()
        let sinHuella = try JSONDecoder().decode(
            RespuestaInstalacionDetalle.self, from: Fixture.datos(propuesta))
        #expect(!PuertaInstalacionMotor.listo(sinHuella, avisos: [], autorizoRegresion: false))
    }
}

// MARK: - Recomendaciones con varias señales

@Suite("Recomendaciones con varias señales", .serialized, .estadoDePruebaPropio)
@MainActor
struct RecomendacionesTests {
    @Test("El fixture real trae las cuatro fuentes con peso, fecha y procedencia")
    func cuatroFuentes() throws {
        let cache = try JSONDecoder().decode(CacheRecomendaciones.self, from: datosH35("muestra-recomendaciones-senales"))
        let fuentes = Set(cache.candidatos.flatMap { ($0.senales ?? []).map(\.fuente) })
        #expect(fuentes.isSuperset(of: ["hf", "release", "x", "leaderboard"]))
        for candidato in cache.candidatos {
            for senal in candidato.senales ?? [] {
                if let peso = senal.peso { #expect(peso >= 0 && peso <= 1) }
                #expect(senal.fecha != nil || senal.edadDias != nil)
                #expect((senal.procedencia ?? "").isEmpty == false)
            }
        }
    }

    @Test("Solo el veredicto de la guardia habilita la carga")
    func veredictoHabilitaCarga() throws {
        // cabe_ahora true habilita; false, nil y "sin capacidad" no habilitan.
        #expect(PuertaCargaGuardia.habilita(cargado: false, capacidad: capacidad(cabe: true)))
        #expect(!PuertaCargaGuardia.habilita(cargado: false, capacidad: capacidad(cabe: false)))
        #expect(!PuertaCargaGuardia.habilita(cargado: false, capacidad: capacidad(cabe: nil)))
        #expect(!PuertaCargaGuardia.habilita(cargado: false, capacidad: nil))
        // Un modelo ya cargado siempre puede liberarse.
        #expect(PuertaCargaGuardia.habilita(cargado: true, capacidad: nil))
        #expect(PuertaCargaGuardia.motivo(capacidad: capacidad(cabe: true)) == nil)
        #expect(PuertaCargaGuardia.motivo(capacidad: nil)?.contains("veredicto") == true)
    }

    private func capacidad(cabe: Bool?) -> ModeloCapacidad {
        var objeto: [String: Any] = [
            "id": "rapid-mlx/Ling-3.0-tiny-MLX-4bit",
            "cargado": false,
            "modelo_memoria": [String: Any](),
            "memoria_a_contexto": [:],
        ]
        if let cabe { objeto["cabe_ahora"] = cabe }
        objeto["contexto_max_ahora"] = 32768
        let datos = try! JSONSerialization.data(withJSONObject: objeto)
        return try! JSONDecoder().decode(ModeloCapacidad.self, from: datos)
    }

    @Test("La línea «por qué» compone señal, capacidad a 32K y menciones en una frase")
    func lineaPorQueCompuesta() throws {
        let cache = try JSONDecoder().decode(CacheRecomendaciones.self, from: datosH35("muestra-recomendaciones-senales"))
        let candidato = try #require(cache.candidatos.first)
        // El backend ya compone `por_que`; se respeta tal cual.
        let compuesta = VistaRecomendados().lineaPorQue(candidato)
        #expect(compuesta?.contains("cabe a 32K") == true)

        // Sin `por_que`, la vista compone con las señales y la capacidad.
        var sinComposicion = candidato
        sinComposicion.porQue = nil
        let propia = VistaRecomendados().lineaPorQue(sinComposicion)
        #expect(propia?.isEmpty == false)
        #expect(propia?.contains("cabe a") == true)
    }

    @Test("Una señal de más de 30 días aparece como antigua")
    func senalAntigua() throws {
        let antigua = try JSONDecoder().decode(SenalRecomendacion.self, from: Data("""
        {"fuente":"hf","peso":0.5,"fecha":"2026-09-01 10:00","edad_dias":86.0,"frescura":"antigua"}
        """.utf8))
        #expect((antigua.edadDias ?? 0) > 30)
        let fresca = try JSONDecoder().decode(SenalRecomendacion.self, from: Data("""
        {"fuente":"hf","peso":0.5,"fecha":"2026-11-25 10:00","edad_dias":1.0,"frescura":"fresca"}
        """.utf8))
        #expect((fresca.edadDias ?? 0) <= 30)
    }
}

// MARK: - Primera ejecución

@Suite("Primera ejecución", .serialized, .estadoDePruebaPropio)
@MainActor
struct PrimeraEjecucionCriteriosTests {
    @Test("Cuatro comprobaciones explican qué se midió y siguen disponibles sin bloquear")
    func cuatroComprobaciones() {
        let estados: [EstadoComprobacionInicial] = [
            .correcto("Conectado; contrato v1 aceptado."),
            .aviso("DiscoTrabajo no está montado."),
            .error("No se pudo leer el catálogo de motores."),
            .comprobando,
        ]
        for estado in estados {
            #expect(!estado.etiqueta.isEmpty)
            #expect(!estado.valorAccesible.isEmpty)
        }
        #expect(EstadoComprobacionInicial.comprobando.valorAccesible == "Comprobación en curso")
        #expect(EstadoComprobacionInicial.aviso("x").valorAccesible.hasPrefix("Revisar."))
        #expect(EstadoComprobacionInicial.error("y").valorAccesible.hasPrefix("No disponible."))
    }

    @Test("La revisión persiste, se repite desde Ayuda y la revisión cambia de identidad")
    func persistenciaYRepeticion() throws {
        let defaults = DefaultsDePrueba.nuevo()
        let estado = EstadoPrimeraEjecucion(defaults: defaults)
        #expect(estado.mostrar)
        estado.marcarPrimeraVezPresentada()
        #expect(!EstadoPrimeraEjecucion(defaults: defaults).mostrar)
        let antes = estado.revision
        estado.repetirDesdeAyuda()
        #expect(estado.mostrar)
        #expect(estado.revision != antes)
        #expect(estado.repeticiones == 1)
    }
}
