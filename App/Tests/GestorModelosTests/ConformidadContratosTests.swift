//
//  ConformidadContratosTests.swift — conformidad de contratos con el backend real
//
//  Por qué existe: la app falló dos veces al decodificar respuestas REALES de
//  `modelos-control` (`memoria.presion` es un entero; `planificar.clasificacion`
//  es un objeto) porque sus fixtures eran «formas de contrato» escritas a mano.
//  Esta suite decodifica la salida real capturada de cada verbo con el mismo
//  `JSONDecoder()` y los mismos DTO que usan `BackendCliente` y los almacenes.
//
//  Qué comprueba, por cada fixture de `Fixtures/ContratosReales/`:
//   1. el sobre común (`SobreContratoComun`) que decodifica el runner antes de
//      entregar la respuesta, cuando la orden usa contrato común;
//   2. cada DTO con que la app decodifica ese verbo (varios verbos tienen más
//      de un DTO sobre la misma salida);
//   3. que una clave nueva y desconocida (cambio aditivo del backend) no rompe;
//   4. que el índice (`indice.json`) refleja el argv exacto de `OrdenBackend`.
//  Cuando algo falla, el mensaje nombra el verbo, el DTO y la RUTA del campo.
//
//  Las fixtures `origen: real` son salida literal del backend (solo lectura).
//  Las `origen: sintético` se construyen desde el código del backend (`_salida()`)
//  y están marcadas como tales en el índice: nunca cuentan como evidencia real.
//

import Foundation
import GestorModelosCore
import Testing

// MARK: - Índice de fixtures

nonisolated struct EntradaIndiceContrato: Decodable, Sendable {
    let fixture: String
    let verbo: String
    let argumentos: [String]
    let stdin: String?
    /// `real` (salida literal del backend) o `sintético` (construida desde su código).
    let origen: String
    let capturado: String
    let codigoSalida: Int
    /// Carpeta dentro de `Fixtures`; vacía para una fixture preexistente en la raíz.
    let carpeta: String?
    let nota: String?

    enum CodingKeys: String, CodingKey {
        case fixture, verbo, argumentos, stdin, origen, capturado, carpeta, nota
        case codigoSalida = "codigo_salida"
    }
}

nonisolated struct IndiceContratos: Decodable, Sendable {
    let version: Int
    let entradas: [EntradaIndiceContrato]
}

// MARK: - Decodificador nombrado

/// Un DTO con el que la app decodifica un verbo. Reproduce `JSONDecoder().decode`,
/// que es lo que hacen todos los clientes y almacenes (no hay estrategia propia).
nonisolated struct DecodificadorContrato: Sendable {
    let dto: String
    let decodificar: @Sendable (Data) throws -> Void

    init<T: Decodable & Sendable>(_ tipo: T.Type) {
        dto = String(describing: tipo)
        decodificar = { datos in _ = try JSONDecoder().decode(T.self, from: datos) }
    }
}

nonisolated struct CasoContrato: Sendable, CustomTestStringConvertible {
    let fixture: String
    /// La orden de la allowlist de la app que produce esta salida.
    let orden: OrdenBackend
    let decodificadores: [DecodificadorContrato]
    /// `false` si la raíz no es un objeto con claves propias sino un mapa de datos
    /// (`medidas`: modelo → motor → tipo): añadir una clave allí es añadir un modelo.
    let admiteClaveAditivaEnRaiz: Bool

    var testDescription: String { fixture }

    init(_ fixture: String, _ orden: OrdenBackend, _ decodificadores: [DecodificadorContrato],
         admiteClaveAditivaEnRaiz: Bool = true) {
        self.fixture = fixture
        self.orden = orden
        self.decodificadores = decodificadores
        self.admiteClaveAditivaEnRaiz = admiteClaveAditivaEnRaiz
    }
}

// MARK: - Lectura y diagnóstico

nonisolated enum ConformidadContratos {
    /// SwiftPM puede empaquetar `.process` conservando la subcarpeta o aplanándola, según el
    /// constructor; se prueba con la subcarpeta y, si no existe, en la raíz del paquete.
    static func recurso(_ nombre: String, carpeta: String) -> URL? {
        if !carpeta.isEmpty,
           let url = Bundle.module.url(forResource: nombre, withExtension: "json", subdirectory: carpeta) {
            return url
        }
        return Bundle.module.url(forResource: nombre, withExtension: "json")
    }

    static func url(_ entrada: EntradaIndiceContrato) throws -> URL {
        let carpeta = entrada.carpeta ?? "ContratosReales"
        guard let url = recurso(entrada.fixture, carpeta: carpeta) else {
            throw FixtureError.faltaFixture("\(carpeta)/\(entrada.fixture)")
        }
        return url
    }

    static func indice() throws -> IndiceContratos {
        guard let url = recurso("indice", carpeta: "ContratosReales") else {
            throw FixtureError.faltaFixture("ContratosReales/indice")
        }
        return try JSONDecoder().decode(IndiceContratos.self, from: Data(contentsOf: url))
    }

    static func entrada(_ fixture: String) throws -> EntradaIndiceContrato {
        guard let entrada = try indice().entradas.first(where: { $0.fixture == fixture }) else {
            throw FixtureError.faltaFixture("indice.json no lista «\(fixture)»")
        }
        return entrada
    }

    /// `a.b[2].c`: la ruta del campo, tal como la ve la persona que arregla el DTO.
    static func ruta(_ camino: [any CodingKey]) -> String {
        camino.reduce("") { acumulada, clave in
            if let indice = clave.intValue { return acumulada + "[\(indice)]" }
            return acumulada.isEmpty ? clave.stringValue : acumulada + "." + clave.stringValue
        }
    }

    /// Descripción corta de un fallo de decodificación, con la ruta del campo.
    static func describir(_ error: any Error) -> String {
        guard let error = error as? DecodingError else { return String(describing: error) }
        switch error {
        case let .keyNotFound(clave, contexto):
            return "campo «\(ruta(contexto.codingPath + [clave]))»: falta la clave obligatoria"
        case let .typeMismatch(tipo, contexto):
            return "campo «\(ruta(contexto.codingPath))»: tipo distinto del esperado (\(tipo)); \(contexto.debugDescription)"
        case let .valueNotFound(tipo, contexto):
            return "campo «\(ruta(contexto.codingPath))»: valor nulo donde se esperaba \(tipo)"
        case let .dataCorrupted(contexto):
            return "campo «\(ruta(contexto.codingPath))»: dato no válido; \(contexto.debugDescription)"
        @unknown default:
            return String(describing: error)
        }
    }

    /// Ejecuta sobre y DTO; devuelve un mensaje por cada fallo (vacío si todo encaja).
    static func comprobar(_ caso: CasoContrato, datos: Data, verbo: String) -> [String] {
        var fallos: [String] = []
        if caso.orden.usaContratoComun {
            do { _ = try JSONDecoder().decode(SobreContratoComun.self, from: datos) }
            catch {
                fallos.append("[\(verbo)] sobre común (SobreContratoComun, el runner lo exige): \(describir(error))")
            }
        }
        for decodificador in caso.decodificadores {
            do { try decodificador.decodificar(datos) }
            catch { fallos.append("[\(verbo)] DTO \(decodificador.dto): \(describir(error))") }
        }
        return fallos
    }

    /// Añade una clave desconocida al objeto raíz: simula un campo aditivo del backend.
    static func conCampoAditivo(_ datos: Data) throws -> Data {
        var objeto = try #require(try JSONSerialization.jsonObject(with: datos) as? [String: Any])
        objeto["campo_futuro_aditivo"] = ["a": 1, "b": [true, NSNull()]]
        return try JSONSerialization.data(withJSONObject: objeto)
    }

    static func esObjetoRaiz(_ datos: Data) -> Bool {
        (try? JSONSerialization.jsonObject(with: datos)) is [String: Any]
    }
}

// MARK: - Catálogo: verbo → orden → DTO

nonisolated extension ConformidadContratos {
    private static func d<T: Decodable & Sendable>(_ tipo: T.Type) -> DecodificadorContrato { DecodificadorContrato(tipo) }

    /// Cada fixture con la orden de la app y TODOS los DTO con que la app la decodifica.
    static let casos: [CasoContrato] = [
        // Lecturas de estado y listados
        CasoContrato("estado-app", .estadoApp, [d(RespuestaEstadoApp.self)]),
        CasoContrato("medidas", .medidas, [d(RespuestaMedidas.self), d(RespuestaCurvas.self)],
                     admiteClaveAditivaEnRaiz: false),
        CasoContrato("benchmark-multimedia", .benchmarkMultimedia, [d(RespuestaBenchmarkMultimedia.self)]),
        CasoContrato("recomendaciones", .recomendaciones, [d(CacheRecomendaciones.self)]),
        // Refresco real con `alternativa_menor`, velocidad a 32K y medida de disco.
        CasoContrato("magnitude-recomendaciones", .recomendaciones, [d(CacheRecomendaciones.self)]),
        CasoContrato("catalogo-recomendados", .catalogoRecomendados, [d(RespuestaCatalogoMagnitude.self)]),
        CasoContrato("gguf-locales", .ggufLocales, [d(RespuestaGGUFLocales.self)]),
        // Capturas reales de `generar`.
        CasoContrato("muestra-recomendaciones-senales", .recomendaciones, [d(CacheRecomendaciones.self)]),
        CasoContrato("muestra-actualizaciones", .actualizaciones, [d(RespuestaActualizaciones.self)]),
        CasoContrato("muestra-inventario-manifiesto", .inventarioManifiesto, [d(RespuestaInventarioManifiesto.self)]),
        CasoContrato("uso", .uso, [d(RespuestaUso.self)]),
        CasoContrato("peticiones", .peticiones, [d(RespuestaPeticiones.self)]),
        CasoContrato("retencion", .retencion, [d(RespuestaRetencion.self)]),
        CasoContrato("prometheus", .prometheusEstado, [d(RespuestaPrometheus.self)]),
        CasoContrato("descargas", .descargas, [d([Descarga].self)]),
        CasoContrato("almacenamiento", .almacenamiento, [d(RespuestaAlmacenamiento.self)]),
        CasoContrato("cuentas", .cuentas, [d(RespuestaCuentas.self)]),
        CasoContrato("motores", .motores, [d(RespuestaMotores.self)]),
        CasoContrato("harnesses", .harnesses, [d(RespuestaHarnesses.self)]),
        CasoContrato("actividad", .actividad, [d(RespuestaActividad.self)]),
        CasoContrato("capacidad", .capacidad, [d(RespuestaCapacidad.self)]),
        CasoContrato("magnitude-capacidad", .capacidad, [d(RespuestaCapacidad.self)]),
        CasoContrato("motores-descubrir", .motoresDescubrir, [d(RespuestaMotoresDescubrir.self)]),
        CasoContrato("novedades-x", .novedadesX, [d(RespuestaNovedadesX.self)]),
        CasoContrato("actualizaciones", .actualizaciones, [d(RespuestaActualizaciones.self)]),
        CasoContrato("inventario-manifiesto", .inventarioManifiesto, [d(RespuestaInventarioManifiesto.self)]),
        CasoContrato("benchmark-historial", .benchmarkHistorial, [d(RespuestaHistorialBenchmark.self)]),
        CasoContrato("historial-operaciones", .historialOperaciones, [d(RespuestaHistorialOperaciones.self)]),
        // `generar-recursos` alimenta tres pantallas, cada una con su DTO sobre la misma salida.
        CasoContrato("generar-recursos", .generarRecursos,
                     [d(RespuestaRecursosGenerar.self), d(RespuestaRecursos3D.self), d(RespuestaRecursosVoz.self)]),
        CasoContrato("voz-servicio-estado", .vozServicioEstado, [d(EstadoServicioVoz.self)]),
        CasoContrato("haru-servicio-estado", .haruServicioEstado, [d(EstadoServicioVoz.self)]),
        CasoContrato("vlm-servicio-estado", .vlmServicioEstado, [d(EstadoServicioVLM.self)]),
        CasoContrato("autopiloto-estado", .autopilotoEstado, [d(RespuestaEstadoAutopiloto.self)]),
        CasoContrato("firma-estado", .firmaEstado, [d(RespuestaEstadoFirmaBrida.self)]),
        CasoContrato("limpieza-preparar", .limpiezaPreparar, [d(RespuestaLimpiezaPreparar.self)]),
        // Catálogo (HF y Civitai) y plan
        CasoContrato("explorar-hf-buscar", .explorar, [d(RespuestaExplorar.self)]),
        CasoContrato("explorar-hf-ficha", .explorar, [d(RespuestaExplorar.self)]),
        CasoContrato("explorar-civitai-buscar", .explorar, [d(RespuestaExplorar.self)]),
        CasoContrato("civitai-ficha-4384", .explorar, [d(RespuestaExplorar.self)]),
        CasoContrato("hf-ficha-qwen3-8b-gguf", .explorar, [d(RespuestaExplorar.self)]),
        CasoContrato("planificar-hf", .planificar(entrada: EntradaPlanCatalogo.hf(
            repo: "bartowski/SmolLM2-135M-Instruct-GGUF", revision: nil, archivo: nil).json), [d(RespuestaPlan.self)]),
        CasoContrato("planificar-hf-error", .planificar(entrada: EntradaPlanCatalogo.hf(
            repo: "Qwen/Qwen2.5-0.5B-Instruct-GGUF", revision: nil, archivo: nil).json), [d(RespuestaPlan.self)]),
        // GGUF de chat con archivo elegido: `referencia.hf.archivo` llega como texto.
        CasoContrato("planificar-hf-archivo", .planificar(entrada: EntradaPlanCatalogo.hf(
            repo: "bartowski/SmolLM2-135M-Instruct-GGUF", revision: nil,
            archivo: "SmolLM2-135M-Instruct-Q4_K_M.gguf").json), [d(RespuestaPlan.self)]),
        // Sondas y búsqueda con stdin
        CasoContrato("buscar-semantico", .buscarSemantico, [d(RespuestaBusquedaSemantica.self)]),
        CasoContrato("prever-memoria", .preverMemoria, [d(RespuestaPreverMemoria.self)]),
        CasoContrato("memoria-calibrar-preparar", .memoriaCalibrar, [d(RespuestaCalibracionMemoria.self)]),
        // Autopiloto (solo lectura y plan)
        CasoContrato("autopiloto-diagnosticar-modelo", .autopilotoDiagnosticar, [d(RespuestaDiagnosticoAutopiloto.self)]),
        CasoContrato("autopiloto-diagnosticar-motor", .autopilotoDiagnosticar, [d(RespuestaDiagnosticoAutopiloto.self)]),
        CasoContrato("autopiloto-plan-modelo", .autopilotoPlan, [d(PlanAutopiloto.self)]),
        CasoContrato("autopiloto-leer-logs", .autopilotoLeerLogs, [d(RespuestaLogsAutopiloto.self)]),
        // Preparaciones de solo lectura de verbos con efectos (la salida real, sin confirmación)
        CasoContrato("actualizar-modelo-preparar", .actualizarModelo, [d(RespuestaActualizarModelo.self)]),
        CasoContrato("actualizar-modelo-preparar-error", .actualizarModelo, [d(RespuestaActualizarModelo.self)]),
        CasoContrato("actualizar-modelo-borrar-anterior-preparar-error", .actualizarModeloBorrarAnterior,
                     [d(RespuestaBorrarAnterior.self)]),
        CasoContrato("benchmark-multimedia-preparar-error", .benchmarkMultimediaEjecutar,
                     [d(RespuestaPrepararBenchmarkMultimedia.self)]),
        CasoContrato("entrenamiento_lora_estado", .entrenamientoLoRAEstado, [d(RespuestaEstadoEntrenamientoLoRA.self)]),
    ] + sinteticas + estadosDeTrabajo

    /// Verbos con efectos o con un trabajo vivo: NO se ejecutan. Las fixtures se construyen con los
    /// constructores puros del backend (`_salida()`), que emiten todas las claves de su contrato, y
    /// quedan marcadas `sintético` en el índice. No sustituyen una captura real.
    private static let sinteticas: [CasoContrato] = [
        CasoContrato("sint-trabajo-iniciar-verificar", .trabajoIniciar, [d(RespuestaTrabajo.self)]),
        CasoContrato("sint-benchmark-ejecutar-aceptado", .benchmarkEjecutar, [d(RespuestaBenchmark.self)]),
        CasoContrato("sint-generar-aceptado", .generar, [d(RespuestaGenerar.self)]),
        CasoContrato("sint-generar-guardar-efimera", .generarGuardar, [d(EstadoGenerar.self)]),
        CasoContrato("sint-motor-instalar-estado", .motorInstalarEstado("5d2f9c1e"), [d(RespuestaInstalacion.self)]),
        CasoContrato("sint-voz-servicio-iniciar", .vozServicioIniciar, [d(EstadoServicioVoz.self)]),
        CasoContrato("sint-voz-servicio-medir", .vozServicioMedir, [d(RespuestaMedirVoz.self)]),
        CasoContrato("sint-voz-servicio-opciones", .vozServicioOpciones, [d(OpcionesVoz.self)]),
        CasoContrato("sint-haru-servicio-iniciar", .haruServicioIniciar, [d(EstadoServicioVoz.self)]),
        CasoContrato("sint-vlm-servicio-iniciar", .vlmServicioIniciar, [d(EstadoServicioVLM.self)]),
        CasoContrato("sint-autopiloto-ejecutar", .autopilotoEjecutar, [d(RespuestaEjecucionAutopiloto.self)]),
        CasoContrato("sint-modelo-probar-aceptado", .modeloProbar, [d(RespuestaPruebaModelo.self)]),
        CasoContrato("sint-motor-revertir-preparado", .motorRevertir, [d(RespuestaReversionHistorial.self)]),
        CasoContrato("sint-memoria-calibrar-aceptado", .memoriaCalibrar, [d(RespuestaCalibracionMemoria.self)]),
        CasoContrato("sint-plan-ejecutar-aceptado", .planEjecutar("pl4n1d"), [d(RespuestaEjecucion.self)]),
        CasoContrato("sint-modelo-cargar-preparado", .modeloCargar("qwen2.5-0.5b-instruct"), [d(RespuestaAccionLocal.self)]),
    ] + preexistentes

    /// Fixtures sueltos de `Fixtures/`, registrados para que cada verbo con efectos tenga su entrada en
    /// el índice. Las `real` son salidas capturadas; las `sintético` son formas de contrato escritas a
    /// mano y son la evidencia más débil de esta suite.
    private static let preexistentes: [CasoContrato] = [
        CasoContrato("iniciar_aceptado", .identificar, [d(RespuestaIdentificarIniciar.self)]),
        CasoContrato("resultado_exito_hf", .trabajoEstado("14789ce9"),
                     [d(EstadoIdentificar.self), d(RespuestaTrabajo.self)]),
        CasoContrato("importar_aceptado", .identificarImportar, [d(RespuestaImportar.self)]),
        CasoContrato("imagenes_similares_generaciones_ok", .imagenesSimilares, [d(RespuestaSimilares.self)]),
        CasoContrato("componentes_preparado_real", .generarComponentes, [d(RespuestaComponentes.self)]),
        CasoContrato("motor_propuesta", .motorInstalarPropuesta("sd-cpp"), [d(RespuestaInstalacion.self)]),
        CasoContrato("asistir_exito", .asistir, [d(RespuestaAsistencia.self)]),
        CasoContrato("ajuste_preparado", .ajuste(.contexto(ident: "qwen3-5-0-8b", tokens: 8192)),
                     [d(RespuestaAccionAjuste.self)]),
        CasoContrato("cuenta_vincular_exito", .cuentaVincular, [d(RespuestaCuenta.self)]),
        CasoContrato("cuenta_comprobar_valida", .cuentaComprobar(.hf), [d(RespuestaComprobacionCuenta.self)]),
        CasoContrato("cuenta_comprobar_caducada", .cuentaComprobar(.civitai),
                     [d(RespuestaComprobacionCuenta.self)]),
        CasoContrato("cuenta_comprobar_sin_red", .cuentaComprobar(.hf), [d(RespuestaComprobacionCuenta.self)]),
        CasoContrato("abortar_forma", .abortarPeticion(instancia: "omp", id: "a1b2c3d4e5f6"),
                     [d(RespuestaAbortarPeticion.self)]),
        CasoContrato("cambio_retencion_forma",
                     .retencionCambio(CambioRetencion(modelo: "modelo-1", campo: "ttl", valor: "3600")!),
                     [d(RespuestaCambioRetencion.self)]),
    ]

    /// `trabajo estado <id>`: la app lo decodifica como `RespuestaTrabajo` desde el Historial,
    /// la Actividad y cada observador, sea cual sea la familia del trabajo; además cada
    /// familia tiene su DTO propio (descarga → `RespuestaEjecucion`, generación → `EstadoGenerar`).
    private static let estadosDeTrabajo: [CasoContrato] = {
        func trabajo(_ fixture: String, _ id: String, _ propios: [DecodificadorContrato] = []) -> CasoContrato {
            CasoContrato(fixture, .trabajoEstado(id), [d(RespuestaTrabajo.self)] + propios)
        }
        return [
            trabajo("trabajo-estado-descarga-completado", "0ba774ed", [d(RespuestaEjecucion.self)]),
            trabajo("trabajo-estado-descarga-en-curso", "92a21b32", [d(RespuestaEjecucion.self)]),
            trabajo("trabajo-estado-descarga-fallido", "3230bb93", [d(RespuestaEjecucion.self)]),
            trabajo("trabajo-estado-descarga-cancelado", "16dd9910", [d(RespuestaEjecucion.self)]),
            trabajo("trabajo-estado-generacion-completado", "bd09f9f4", [d(EstadoGenerar.self)]),
            trabajo("trabajo-estado-generacion-aplazado", "b46369b2", [d(EstadoGenerar.self)]),
            trabajo("trabajo-estado-generacion-fallido", "4884ea74", [d(EstadoGenerar.self)]),
            trabajo("trabajo-estado-benchmark-completado", "7f1f5176"),
            trabajo("trabajo-estado-benchmark-aplazado", "d26025cf"),
            trabajo("trabajo-estado-benchmark-fallido", "153d69de"),
            trabajo("trabajo-estado-verificacion-completado", "dfba38b7"),
            trabajo("trabajo-estado-verificacion-fallido", "c6f29360"),
            trabajo("trabajo-estado-recomendaciones-completado", "b6a803d5"),
            trabajo("trabajo-estado-autopiloto-completado", "db86b845"),
            trabajo("trabajo-estado-migracion-completado", "bd9e3371"),
            trabajo("trabajo-estado-migracion-aplazado", "d62e7624"),
            trabajo("trabajo-estado-otro-completado", "fd377424"),
            trabajo("trabajo-estado-otro-fallido", "53c0713b"),
            trabajo("trabajo-estado-prueba-fallido", "c233797f"),
            trabajo("trabajo-estado-instalacion-motor-completado", "1ab0b3ee"),
        ]
    }()

    /// Verbos de LECTURA (argv sin valores) que la app usa y que deben tener fixture real.
    /// Los verbos con efectos no figuran aquí: se cubren con fixtures sintéticas marcadas.
    static let verbosDeLectura: [String] = [
        "estado-app", "medidas", "benchmark-multimedia", "recomendaciones", "catalogo-recomendados",
        "gguf-locales", "uso", "peticiones",
        "retencion", "prometheus", "descargas", "almacenamiento", "cuentas", "motores", "harnesses",
        "actividad", "capacidad", "motores-descubrir", "novedades-x", "actualizaciones",
        "inventario-manifiesto", "benchmark-historial", "historial-operaciones", "generar-recursos",
        "voz-servicio estado", "haru-servicio estado", "vlm-servicio estado", "autopiloto estado",
        "firma estado", "limpieza preparar", "explorar", "planificar", "buscar-semantico",
        "prever-memoria", "memoria calibrar", "autopiloto diagnosticar", "autopiloto plan",
        "autopiloto leer-logs-acotados", "trabajo estado", "actualizar-modelo",
        "actualizar-modelo borrar-anterior", "benchmark-multimedia ejecutar",
    ]

    /// Verbos con efectos de la app (sin captura real posible): cada uno debe figurar en el índice,
    /// al menos como `sintético`.
    static let verbosConEfectos: [String] = [
        "asistir", "ajuste contexto", "cuenta vincular", "abortar-peticion", "retencion cambio", "modelo cargar",
        "plan ejecutar", "trabajo iniciar", "benchmark-ejecutar", "generar", "generar guardar", "motor-instalar propuesta",
        "motor-instalar estado", "voz-servicio iniciar", "voz-servicio medir", "haru-servicio iniciar", "vlm-servicio iniciar",
        "autopiloto ejecutar", "modelo-probar", "motor-revertir", "memoria calibrar", "identificar",
        "identificar importar", "imagenes-similares", "generar componentes",
    ]
}

// MARK: - Pruebas

@Suite("Conformidad de contratos con el backend real", .estadoDePruebaPropio)
struct ConformidadContratosTests {
    @Test("Cada fixture se decodifica con su sobre y sus DTO", arguments: ConformidadContratos.casos)
    func decodificaLaSalidaReal(caso: CasoContrato) throws {
        let entrada = try ConformidadContratos.entrada(caso.fixture)
        let datos = try Data(contentsOf: ConformidadContratos.url(entrada))
        for fallo in ConformidadContratos.comprobar(caso, datos: datos, verbo: entrada.verbo) {
            Issue.record("\(fallo) — fixture \(entrada.origen) «\(caso.fixture)»")
        }
    }

    @Test("Un campo nuevo y desconocido del backend no rompe la decodificación",
          arguments: ConformidadContratos.casos)
    func toleraCamposAditivos(caso: CasoContrato) throws {
        let entrada = try ConformidadContratos.entrada(caso.fixture)
        let datos = try Data(contentsOf: ConformidadContratos.url(entrada))
        guard caso.admiteClaveAditivaEnRaiz, ConformidadContratos.esObjetoRaiz(datos) else { return }
        let ampliados = try ConformidadContratos.conCampoAditivo(datos)
        for fallo in ConformidadContratos.comprobar(caso, datos: ampliados, verbo: entrada.verbo) {
            Issue.record("\(fallo) — con un campo aditivo en la raíz")
        }
    }

    @Test("El índice refleja el argv y el stdin exactos de la orden de la app",
          arguments: ConformidadContratos.casos)
    func indiceCoincideConLaOrden(caso: CasoContrato) throws {
        let entrada = try ConformidadContratos.entrada(caso.fixture)
        #expect(entrada.argumentos == caso.orden.argumentos,
                "«\(caso.fixture)»: el argv del índice no coincide con OrdenBackend (deriva de la allowlist)")
        #expect(caso.orden.usaStdinJSON == (entrada.stdin != nil),
                "«\(caso.fixture)»: el índice y OrdenBackend discrepan sobre si la orden lleva stdin")
        if let stdin = entrada.stdin {
            let objeto = try #require(try JSONSerialization.jsonObject(with: Data(stdin.utf8)) as? [String: Any])
            if !caso.orden.stdinSinVersionContrato {
                #expect(objeto["version_contrato"] as? Int == 1, "«\(caso.fixture)»: el stdin no lleva version_contrato 1")
            }
            #expect(Data(stdin.utf8).count <= caso.orden.limiteStdin, "«\(caso.fixture)»: el stdin excede el límite")
        }
        #expect(entrada.origen == "real" || entrada.origen == "sintético",
                "«\(caso.fixture)»: origen no válido «\(entrada.origen)»")
    }

    @Test("Todo verbo de lectura que usa la app tiene al menos una fixture real")
    func cadaVerboDeLecturaTieneFixtureReal() throws {
        let reales = try ConformidadContratos.indice().entradas.filter { $0.origen == "real" }
        let cubiertos = Set(reales.map(\.verbo))
        for verbo in ConformidadContratos.verbosDeLectura {
            #expect(cubiertos.contains(verbo), "el verbo de lectura «\(verbo)» no tiene fixture real en indice.json")
        }
    }

    @Test("Todo verbo con efectos que usa la app figura en el índice (real o sintético)")
    func cadaVerboConEfectosTieneFixture() throws {
        let todos = Set(try ConformidadContratos.indice().entradas.map(\.verbo))
        for verbo in ConformidadContratos.verbosConEfectos {
            #expect(todos.contains(verbo), "el verbo con efectos «\(verbo)» no figura en indice.json")
        }
    }

    @Test("Índice y catálogo describen exactamente las mismas fixtures")
    func indiceYCatalogoCoinciden() throws {
        let enIndice = Set(try ConformidadContratos.indice().entradas.map(\.fixture))
        let enCatalogo = Set(ConformidadContratos.casos.map(\.fixture))
        #expect(enIndice.subtracting(enCatalogo).isEmpty,
                "fixtures en el índice sin caso de prueba: \(enIndice.subtracting(enCatalogo).sorted())")
        #expect(enCatalogo.subtracting(enIndice).isEmpty,
                "casos sin entrada en el índice: \(enCatalogo.subtracting(enIndice).sorted())")
    }

    @Test("Ninguna fixture contiene secretos")
    func sinSecretos() throws {
        let patrones = [#"hf_[A-Za-z0-9]{20,}"#, #"Bearer\s+[A-Za-z0-9._~+/=-]{8,}"#,
                        #"sk-[A-Za-z0-9]{16,}"#, #"gh[pousr]_[A-Za-z0-9]{20,}"#,
                        #"-----BEGIN [A-Z ]*PRIVATE KEY-----"#]
        for entrada in try ConformidadContratos.indice().entradas {
            let texto = try String(contentsOf: ConformidadContratos.url(entrada), encoding: .utf8)
            for patron in patrones {
                #expect(texto.range(of: patron, options: .regularExpression) == nil,
                        "«\(entrada.fixture)» parece contener un secreto (\(patron))")
            }
            let claves = try #require(try JSONSerialization.jsonObject(with: Data(texto.utf8)) as Any?)
            #expect(!Self.tieneClaveSecreta(claves), "«\(entrada.fixture)» tiene una clave de token/secreto con valor")
        }
    }

    /// Clave llamada token/secreto/contraseña con un texto no vacío (excluye contadores como `tokens`).
    private static func tieneClaveSecreta(_ valor: Any) -> Bool {
        if let objeto = valor as? [String: Any] {
            for (clave, interior) in objeto {
                let nombre = clave.lowercased()
                // `cabecera_token` es el NOMBRE de la cabecera HTTP, no un secreto.
                let sospechosa = !nombre.hasPrefix("cabecera_")
                    && ["token", "secret", "password", "contrasena", "api_key", "apikey", "authorization"]
                        .contains { nombre == $0 || nombre.hasSuffix("_" + $0) }
                if sospechosa, let texto = interior as? String, !texto.isEmpty { return true }
                if tieneClaveSecreta(interior) { return true }
            }
        } else if let lista = valor as? [Any] {
            return lista.contains { tieneClaveSecreta($0) }
        }
        return false
    }
}

// MARK: - Tolerancia acotada de `RespuestaTrabajo`

/// `RespuestaTrabajo` lee `trabajo estado` de cualquier familia, pero solo relaja lo que el
/// backend real demuestra que varía. Estas pruebas fijan los límites de esa tolerancia.
@Suite("RespuestaTrabajo: tolerancia acotada a la salida real", .estadoDePruebaPropio)
struct ToleranciaRespuestaTrabajoTests {
    private func objeto(_ fixture: String) throws -> [String: Any] {
        let entrada = try ConformidadContratos.entrada(fixture)
        let datos = try Data(contentsOf: ConformidadContratos.url(entrada))
        return try #require(try JSONSerialization.jsonObject(with: datos) as? [String: Any])
    }

    private func decodificar<T: Decodable>(_ tipo: T.Type, _ objeto: [String: Any]) throws -> T {
        try JSONDecoder().decode(tipo, from: JSONSerialization.data(withJSONObject: objeto))
    }

    @Test("Un trabajo sigue exigiendo progreso, red, lee_llavero y propagacion")
    func b10ConservaSusClavesObligatorias() throws {
        for clave in ["progreso", "red", "lee_llavero", "propagacion"] {
            var json = try objeto("trabajo-estado-verificacion-completado")
            json.removeValue(forKey: clave)
            #expect(throws: DecodingError.self, "sin «\(clave)» un trabajo debe fallar") {
                try decodificar(RespuestaTrabajo.self, json)
            }
        }
    }

    @Test("Una generación real no trae propagacion y se lee igualmente")
    func otraFamiliaSinPropagacion() throws {
        let json = try objeto("trabajo-estado-generacion-completado")
        #expect(json["propagacion"] == nil)
        let trabajo = try decodificar(RespuestaTrabajo.self, json)
        #expect(trabajo.tipo == .generar)
        #expect(trabajo.propagacion == nil)
    }

    @Test("La descarga real no declara tipo: queda nil, no falla")
    func descargaSinTipo() throws {
        let trabajo = try decodificar(RespuestaTrabajo.self, try objeto("trabajo-estado-descarga-completado"))
        #expect(trabajo.tipo == nil)
        #expect(trabajo.tipoTexto == nil)
    }

    @Test("Un tipo que la app aún no conoce se conserva como texto y no rompe")
    func tipoDesconocido() throws {
        var json = try objeto("trabajo-estado-benchmark-completado")
        json["tipo"] = "familia_futura"
        let trabajo = try decodificar(RespuestaTrabajo.self, json)
        #expect(trabajo.tipo == nil)
        #expect(trabajo.tipoTexto == "familia_futura")
    }

    @Test("Una fase interna como estado es un trabajo en marcha, nunca un final")
    func faseInternaComoEstado() throws {
        var json = try objeto("trabajo-estado-benchmark-completado")
        for fase in ["hasheando", "descargando", "leyendo carpeta/archivo.gguf"] {
            json["estado"] = fase
            #expect(try decodificar(RespuestaTrabajo.self, json).estado == .ejecutando, "estado «\(fase)»")
        }
        json["estado"] = "fallido"
        #expect(try decodificar(RespuestaTrabajo.self, json).estado == .fallido)
    }

    @Test("La tolerancia no se extiende a los demás DTO que usan EstadoTrabajo")
    func otrosDTOConservanSuSemantica() throws {
        // Un estado inventado sigue siendo `.error`, como antes de relajar RespuestaTrabajo.
        var generacion = try objeto("trabajo-estado-generacion-completado")
        generacion["estado"] = "estado_inventado"
        #expect(try decodificar(EstadoGenerar.self, generacion).estado == .error)
        // `benchmark-multimedia` padre: sigue fallando ante un estado fuera del
        // contrato.
        var padre: [String: Any] = ["version_contrato": 1, "job_id": "abc12345", "tipo": "benchmark_multimedia",
                                    "estado": "ejecutando", "hijos": [String](), "error": NSNull()]
        #expect(try decodificar(EstadoTrabajoBenchmarkMultimedia.self, padre).estado == .ejecutando)
        padre["estado"] = "estado_inventado"
        #expect(throws: DecodingError.self) { try decodificar(EstadoTrabajoBenchmarkMultimedia.self, padre) }
    }
}
