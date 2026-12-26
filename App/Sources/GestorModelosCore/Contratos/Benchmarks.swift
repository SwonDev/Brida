//
//  Benchmarks.swift — benchmark temporal con confirmación por huella
//
//  El backend acepta `benchmark-ejecutar --json-stdin` como trabajo de tipo
//  «benchmark»: sin confirmación válida no crea trabajo y devuelve la huella
//  pendiente, los efectos y el perfil del benchmark; con la huella del backend,
//  acepta el trabajo. La app nunca ejecuta un benchmark por sí misma.
//
//  El sobre de error es el mismo de `trabajo`: `error: null` es `.ninguno`, no
//  un código inventado.
//
//  Entrada y confirmación: ver `EntradaBenchmark` y `DatosConfirmacionHuella`.
//
import Foundation

/// Huella de la preparación: misma forma JSON que usan `benchmark-ejecutar`,
/// `actualizar-modelo` y `limpieza`. `requerida` es `true` en toda preparación;
/// el backend lo verifica como `confirmado` + `huella` y no mira `requerida` en
/// la confirmación.
public struct DatosConfirmacionHuella: Codable, Sendable, Equatable {
    public let requerida: Bool
    public let huella: String
    public let confirmado: Bool
    public let firma: DatosFirmaBrida?

    public init(huella: String, confirmado: Bool = false, firma: DatosFirmaBrida? = nil) {
        requerida = true
        self.huella = huella
        self.confirmado = confirmado
        self.firma = firma
    }

    enum Claves: String, CodingKey {
        case requerida, huella, confirmado, firma
    }

    public init(from decoder: Decoder) throws {
        let contenedor = try decoder.container(keyedBy: Claves.self)
        requerida = try contenedor.decode(Bool.self, forKey: .requerida)
        huella = try contenedor.decode(String.self, forKey: .huella)
        confirmado = try contenedor.decode(Bool.self, forKey: .confirmado)
        firma = try contenedor.decodeIfPresent(DatosFirmaBrida.self, forKey: .firma)
    }
}

public struct BenchmarkInfo: Codable, Sendable, Equatable {
    public let modelo: String
    public let motor: String
    public let medidas: [String]

    // Campos aditivos del backend (`benchmark-ejecutar` con perfil y
    // longitudes). Ausentes en las respuestas antiguas: nunca invalidan el
    // sobre.
    public let perfil: String?
    public let longitudesPrompt: [Int]?
    public let profundidadesGeneracion: [Int]?

    enum Claves: String, CodingKey {
        case modelo, motor, medidas, perfil
        case longitudesPrompt = "longitudes_prompt"
        case profundidadesGeneracion = "profundidades_generacion"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Claves.self)
        modelo = try c.decode(String.self, forKey: .modelo)
        motor = try c.decode(String.self, forKey: .motor)
        medidas = try c.decode([String].self, forKey: .medidas)
        perfil = try? c.decodeIfPresent(String.self, forKey: .perfil) ?? nil
        longitudesPrompt = try? c.decodeIfPresent([Int].self, forKey: .longitudesPrompt) ?? nil
        profundidadesGeneracion = try? c.decodeIfPresent([Int].self, forKey: .profundidadesGeneracion) ?? nil
    }
}

/// Previsión entregada por el backend; la vista no calcula ninguna cifra.
public struct PrevisionBenchmark: Codable, Sendable, Equatable {
    public struct Procedencia: Codable, Sendable, Equatable {
        public let duracion: String?
        public let memoria: String?
        public let carga: String?

        enum Claves: String, CodingKey { case duracion, memoria, carga }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Claves.self)
            duracion = try? c.decodeIfPresent(String.self, forKey: .duracion) ?? nil
            memoria = try? c.decodeIfPresent(String.self, forKey: .memoria) ?? nil
            carga = try? c.decodeIfPresent(String.self, forKey: .carga) ?? nil
        }
    }

    public let duracionEstimadaS: Double?
    public let memoriaEstimadaGib: Double?
    public let necesitaCarga: Bool?
    public let procedencia: Procedencia?

    enum Claves: String, CodingKey {
        case duracionEstimadaS = "duracion_estimada_s"
        case memoriaEstimadaGib = "memoria_estimada_gib"
        case necesitaCarga = "necesita_carga"
        case procedencia
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Claves.self)
        duracionEstimadaS = try? c.decodeIfPresent(Double.self, forKey: .duracionEstimadaS) ?? nil
        memoriaEstimadaGib = try? c.decodeIfPresent(Double.self, forKey: .memoriaEstimadaGib) ?? nil
        necesitaCarga = try? c.decodeIfPresent(Bool.self, forKey: .necesitaCarga) ?? nil
        procedencia = try? c.decodeIfPresent(Procedencia.self, forKey: .procedencia) ?? nil
    }
}

/// Respuesta de `benchmark-ejecutar`, incluida la preparación fallida con la
/// huella pendiente (`estado` nulo → error «confirmacion»).
public struct RespuestaBenchmark: Codable, Sendable, Equatable {
    public let versionContrato: VersionContrato
    public let jobId: String?
    public let tipo: String
    public let estado: String
    public let progreso: ProgresoTrabajo
    public let red: RedDeclarada
    public let leeLlavero: Bool
    public let propagacion: Propagacion
    public let cancelable: Bool
    public let efectos: [String]?
    public let confirmacion: DatosConfirmacionHuella?
    public let benchmark: BenchmarkInfo?
    public let error: ErrorContrato
    /// Aditivo: el backend lo envía en la preparación; ausente en
    /// `benchmark-ejecutar` anterior.
    public let prevision: PrevisionBenchmark?

    enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato"
        case estado, cancelable, efectos, error, benchmark, confirmacion, progreso, red, propagacion
        case jobId = "job_id"
        case leeLlavero = "lee_llavero"
        case tipo, prevision
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        versionContrato = try c.decode(VersionContrato.self, forKey: .versionContrato)
        jobId = try c.decodeIfPresent(String.self, forKey: .jobId) ?? nil
        tipo = try c.decode(String.self, forKey: .tipo)
        estado = try c.decode(String.self, forKey: .estado)
        progreso = try c.decode(ProgresoTrabajo.self, forKey: .progreso)
        red = try c.decode(RedDeclarada.self, forKey: .red)
        leeLlavero = try c.decode(Bool.self, forKey: .leeLlavero)
        propagacion = try c.decode(Propagacion.self, forKey: .propagacion)
        cancelable = try c.decode(Bool.self, forKey: .cancelable)
        efectos = try c.decodeIfPresent([String].self, forKey: .efectos) ?? nil
        confirmacion = try c.decodeIfPresent(DatosConfirmacionHuella.self, forKey: .confirmacion) ?? nil
        benchmark = try c.decodeIfPresent(BenchmarkInfo.self, forKey: .benchmark) ?? nil
        error = try c.decode(ErrorContrato.self, forKey: .error)
        prevision = try c.decodeIfPresent(PrevisionBenchmark.self, forKey: .prevision) ?? nil
    }
}

/// Cuerpo EXACTO de stdin de `benchmark-ejecutar --json-stdin`. `medidas` es
/// opcional y, si se omite, el backend midiendo sus propias medidas.
public struct EntradaBenchmark: Encodable, Sendable, Equatable {
    public let versionContrato = 1
    public let modeloId: String
    public let motor: String
    public let medidas: [String]?
    public let confirmacion: DatosConfirmacionHuella?
    /// Aditivo: se envía solo si el perfil está disponible en el contrato.
    public let perfil: String?
    /// Opciones cerradas de `benchmark-ejecutar`; vacías se omiten y el backend
    /// aplica el perfil.
    public let longitudesPrompt: [Int]?
    public let profundidadesGeneracion: [Int]?
    /// Contexto del servidor de prueba; `nil` deja el del catálogo.
    public let contexto: Int?
    /// Medir aunque otro modelo esté respondiendo, con la marca del backend.
    public let concurrente: Bool?

    public init(modeloId: String, motor: String, medidas: [String]? = nil,
                huella: String? = nil, confirmado: Bool = false, perfil: String? = nil,
                longitudesPrompt: [Int]? = nil, profundidadesGeneracion: [Int]? = nil,
                contexto: Int? = nil, concurrente: Bool? = nil,
                firma: DatosFirmaBrida? = nil) {
        self.modeloId = modeloId
        self.motor = motor
        self.medidas = medidas?.isEmpty == true ? nil : medidas
        self.confirmacion = huella.map {
            DatosConfirmacionHuella(huella: $0, confirmado: confirmado, firma: firma)
        }
        self.perfil = perfil?.isEmpty == true ? nil : perfil
        self.longitudesPrompt = longitudesPrompt?.isEmpty == true ? nil : longitudesPrompt
        self.profundidadesGeneracion = profundidadesGeneracion?.isEmpty == true ? nil : profundidadesGeneracion
        self.contexto = contexto
        self.concurrente = concurrente
    }

    enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato"
        case modeloId = "modelo_id"
        case motor, medidas, confirmacion, perfil, contexto, concurrente
        case longitudesPrompt = "longitudes_prompt"
        case profundidadesGeneracion = "profundidades_generacion"
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(versionContrato, forKey: .versionContrato)
        try c.encode(modeloId, forKey: .modeloId)
        try c.encode(motor, forKey: .motor)
        try c.encodeIfPresent(medidas, forKey: .medidas)
        try c.encodeIfPresent(confirmacion, forKey: .confirmacion)
        try c.encodeIfPresent(perfil, forKey: .perfil)
        try c.encodeIfPresent(longitudesPrompt, forKey: .longitudesPrompt)
        try c.encodeIfPresent(profundidadesGeneracion, forKey: .profundidadesGeneracion)
        try c.encodeIfPresent(contexto, forKey: .contexto)
        try c.encodeIfPresent(concurrente, forKey: .concurrente)
    }

    /// Serialización determinista (claves ordenadas, sin escapar `/`).
    public func datosJSON() throws -> Data {
        let codificador = JSONEncoder()
        codificador.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try codificador.encode(self)
    }
}

// MARK: - Historial de `benchmark-ejecutar` (lectura aditiva)

/// Resultados publicados por `benchmark-ejecutar`. Lo que no llegó es `nil` o
/// un mapa vacío.
public struct ResultadoBenchmark: Codable, Sendable, Equatable {
    public let ttftS: Double?
    public let prefillTokS: Double?
    public let prefillPorLongitud: [String: Double]
    public let decodeTokS: Double?
    public let memoriaGib: Double?
    public let cargaS: Double?

    enum Claves: String, CodingKey {
        case ttftS = "ttft_s"
        case prefillTokS = "prefill_tok_s"
        case prefillPorLongitud = "prefill_por_longitud"
        case decodeTokS = "decode_tok_s"
        case memoriaGib = "memoria_gib"
        case cargaS = "carga_s"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Claves.self)
        ttftS = try? c.decodeIfPresent(Double.self, forKey: .ttftS) ?? nil
        prefillTokS = try? c.decodeIfPresent(Double.self, forKey: .prefillTokS) ?? nil
        prefillPorLongitud = (try? c.decodeIfPresent([String: Double].self,
                                                     forKey: .prefillPorLongitud)) ?? [:]
        decodeTokS = try? c.decodeIfPresent(Double.self, forKey: .decodeTokS) ?? nil
        memoriaGib = try? c.decodeIfPresent(Double.self, forKey: .memoriaGib) ?? nil
        cargaS = try? c.decodeIfPresent(Double.self, forKey: .cargaS) ?? nil
    }
}

/// Aplazamiento real del backend: nunca se cuenta como medición terminada.
public struct AplazadoBenchmark: Codable, Sendable, Equatable {
    public let motivo: String

    enum Claves: String, CodingKey { case motivo }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Claves.self)
        motivo = (try? c.decodeIfPresent(String.self, forKey: .motivo)) ?? ""
    }
}

/// Estado térmico que el backend guarda con la ejecución. Cada nivel llega tal
/// cual; lo que no se informó queda en `nil`.
public struct NivelTermicoBenchmark: Codable, Sendable, Equatable {
    public let nivel: String?
    public let limiteCpuPct: Int?

    enum Claves: String, CodingKey {
        case nivel
        case limiteCpuPct = "limite_cpu_pct"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Claves.self)
        nivel = try? c.decodeIfPresent(String.self, forKey: .nivel) ?? nil
        limiteCpuPct = try? c.decodeIfPresent(Int.self, forKey: .limiteCpuPct) ?? nil
    }
}

public struct EstadoTermicoBenchmark: Codable, Sendable, Equatable {
    public let inicio: NivelTermicoBenchmark?
    public let fin: NivelTermicoBenchmark?

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Claves.self)
        inicio = try? c.decodeIfPresent(NivelTermicoBenchmark.self, forKey: .inicio) ?? nil
        fin = try? c.decodeIfPresent(NivelTermicoBenchmark.self, forKey: .fin) ?? nil
    }

    enum Claves: String, CodingKey { case inicio, fin }
}

/// Una ejecución del historial. Las condiciones de comparación viajan tal
/// cual; la vista decide si son compatibles, sin normalizarlas.
public struct EjecucionBenchmark: Codable, Sendable, Equatable, Identifiable {
    public let jobId: String
    public let fecha: String?
    public let estado: String
    public let modelo: String
    public let motor: String
    public let version: String?
    public let revision: String?
    public let cuantizacion: String?
    public let contexto: Int?
    public let perfil: String?
    public let longitudesPrompt: [Int]?
    public let profundidadesGeneracion: [Int]?
    /// Hardware y sistema con los que se midió. Ausentes en el historial antiguo.
    public let chip: String?
    public let ramGib: Double?
    public let macos: String?
    /// El backend midió con la marca de concurrencia (otro modelo respondiendo).
    public let concurrente: Bool?
    public let cache: String?
    /// `benchmark-ejecutar` guarda la térmica de inicio y fin con la ejecución.
    public let estadoTermico: EstadoTermicoBenchmark?
    public let duracionS: Double?
    public let medidasPedidas: [String]
    public let medidasRegistradas: [String]
    public let resultado: ResultadoBenchmark?
    public let aplazado: AplazadoBenchmark?
    public let error: ErrorContrato

    public var id: String { jobId }

    /// Un aplazamiento nunca es una medición hecha: el backend lo termina en
    /// «completado» con `aplazado.motivo` y `resultado` vacío.
    public var fueAplazada: Bool {
        guard let motivo = aplazado?.motivo else { return false }
        return !motivo.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Clave de agrupación por versión publicada: dos ejecuciones con el mismo
    /// modelo, motor, versión y cuantización pertenecen a la misma serie.
    public var claveVersion: String {
        [modelo.isEmpty ? "sin modelo" : modelo,
         motor.isEmpty ? "sin motor" : motor,
         version ?? "sin versión",
         cuantizacion ?? "sin cuantización"]
            .joined(separator: " · ")
    }

    /// Condiciones que deben coincidir para superponer dos ejecuciones.
    public var condiciones: String {
        [modelo, revision ?? "sin revisión", cuantizacion ?? "sin cuantización",
         contexto.map { "ctx \($0)" } ?? "sin contexto",
         perfil ?? "sin perfil", cache ?? "sin caché",
         chip ?? "sin chip", ramGib.map { "\($0) GiB" } ?? "sin RAM", macos ?? "sin macOS",   // unidad-literal: solo se compara
         concurrente.map { "concurrente \($0 ? "sí" : "no")" } ?? "sin concurrencia",
         medidasPedidas.sorted().joined(separator: ","),
         longitudesPrompt?.map(String.init).sorted().joined(separator: ",") ?? "sin longitudes",
         profundidadesGeneracion?.map(String.init).sorted().joined(separator: ",") ?? "sin profundidades"]
            .joined(separator: " · ")
    }

    enum Claves: String, CodingKey {
        case jobId = "job_id", fecha, estado, modelo, motor, version, revision
        case cuantizacion, contexto, perfil
        case longitudesPrompt = "longitudes_prompt"
        case profundidadesGeneracion = "profundidades_generacion"
        case chip, macos, concurrente
        case ramGib = "ram_gib"
        case cache
        case estadoTermico = "estado_termico"
        case duracionS = "duracion_s"
        case medidasPedidas = "medidas_pedidas"
        case medidasRegistradas = "medidas_registradas"
        case resultado, aplazado, error
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Claves.self)
        jobId = (try? c.decodeIfPresent(String.self, forKey: .jobId)) ?? ""
        fecha = try? c.decodeIfPresent(String.self, forKey: .fecha) ?? nil
        estado = (try? c.decodeIfPresent(String.self, forKey: .estado)) ?? ""
        modelo = (try? c.decodeIfPresent(String.self, forKey: .modelo)) ?? ""
        motor = (try? c.decodeIfPresent(String.self, forKey: .motor)) ?? ""
        version = try? c.decodeIfPresent(String.self, forKey: .version) ?? nil
        revision = try? c.decodeIfPresent(String.self, forKey: .revision) ?? nil
        cuantizacion = try? c.decodeIfPresent(String.self, forKey: .cuantizacion) ?? nil
        contexto = try? c.decodeIfPresent(Int.self, forKey: .contexto) ?? nil
        perfil = try? c.decodeIfPresent(String.self, forKey: .perfil) ?? nil
        longitudesPrompt = try? c.decodeIfPresent([Int].self, forKey: .longitudesPrompt) ?? nil
        profundidadesGeneracion = try? c.decodeIfPresent([Int].self, forKey: .profundidadesGeneracion) ?? nil
        chip = try? c.decodeIfPresent(String.self, forKey: .chip) ?? nil
        ramGib = try? c.decodeIfPresent(Double.self, forKey: .ramGib) ?? nil
        macos = try? c.decodeIfPresent(String.self, forKey: .macos) ?? nil
        concurrente = try? c.decodeIfPresent(Bool.self, forKey: .concurrente) ?? nil
        cache = try? c.decodeIfPresent(String.self, forKey: .cache) ?? nil
        estadoTermico = try? c.decodeIfPresent(EstadoTermicoBenchmark.self, forKey: .estadoTermico) ?? nil
        duracionS = try? c.decodeIfPresent(Double.self, forKey: .duracionS) ?? nil
        medidasPedidas = (try? c.decodeIfPresent([String].self, forKey: .medidasPedidas)) ?? []
        medidasRegistradas = (try? c.decodeIfPresent([String].self, forKey: .medidasRegistradas)) ?? []
        resultado = try? c.decodeIfPresent(ResultadoBenchmark.self, forKey: .resultado) ?? nil
        aplazado = try? c.decodeIfPresent(AplazadoBenchmark.self, forKey: .aplazado) ?? nil
        error = (try? c.decodeIfPresent(ErrorContrato.self, forKey: .error)) ?? .ninguno
    }
}

/// Un job del registro común `trabajo` con su modalidad, no una medida de
/// `benchmark-ejecutar`. El historial de benchmarks cubre texto y el resto de
/// modalidades con esta lectura; los fallidos, cancelados y aplazados no se
/// esconden.
public struct TrabajoHistorialBenchmark: Codable, Sendable, Equatable, Identifiable {
    public let jobId: String
    public let tipo: String
    public let estado: String
    public let modalidad: String?
    public let modelo: String?
    public let motor: String?
    public let fecha: String?
    public let paso: String?
    public let aplazado: String?
    /// Generaciones internas que lanzó una medida multimedia; la medida las
    /// representa y el historial no las publica como trabajos aparte.
    public let hijos: Int
    public let error: ErrorContrato

    public var id: String { jobId }

    enum Claves: String, CodingKey {
        case jobId = "job_id", tipo, estado, modalidad, modelo, motor, fecha, paso, aplazado, hijos, error
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Claves.self)
        jobId = (try? c.decodeIfPresent(String.self, forKey: .jobId)) ?? ""
        tipo = (try? c.decodeIfPresent(String.self, forKey: .tipo)) ?? ""
        estado = (try? c.decodeIfPresent(String.self, forKey: .estado)) ?? ""
        modalidad = try? c.decodeIfPresent(String.self, forKey: .modalidad) ?? nil
        modelo = try? c.decodeIfPresent(String.self, forKey: .modelo) ?? nil
        motor = try? c.decodeIfPresent(String.self, forKey: .motor) ?? nil
        fecha = try? c.decodeIfPresent(String.self, forKey: .fecha) ?? nil
        paso = try? c.decodeIfPresent(String.self, forKey: .paso) ?? nil
        aplazado = try? c.decodeIfPresent(String.self, forKey: .aplazado) ?? nil
        hijos = (try? c.decodeIfPresent(Int.self, forKey: .hijos)) ?? 0
        error = (try? c.decodeIfPresent(ErrorContrato.self, forKey: .error)) ?? .ninguno
    }
}

public struct RespuestaHistorialBenchmark: Codable, Sendable, Equatable {
    public let versionContrato: VersionContrato
    public let ejecuciones: [EjecucionBenchmark]
    public let trabajos: [TrabajoHistorialBenchmark]
    public let total: Int
    public let totalTrabajos: Int
    public let notaCache: String?
    public let error: ErrorContrato

    enum Claves: String, CodingKey {
        case versionContrato = "version_contrato", ejecuciones, trabajos, total, error
        case totalTrabajos = "total_trabajos"
        case notaCache = "nota_cache"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Claves.self)
        versionContrato = try c.decode(VersionContrato.self, forKey: .versionContrato)
        ejecuciones = (try? c.decodeIfPresent([EjecucionBenchmark].self, forKey: .ejecuciones)) ?? []
        trabajos = (try? c.decodeIfPresent([TrabajoHistorialBenchmark].self, forKey: .trabajos)) ?? []
        total = (try? c.decodeIfPresent(Int.self, forKey: .total)) ?? ejecuciones.count
        totalTrabajos = (try? c.decodeIfPresent(Int.self, forKey: .totalTrabajos)) ?? trabajos.count
        notaCache = try? c.decodeIfPresent(String.self, forKey: .notaCache) ?? nil
        error = (try? c.decodeIfPresent(ErrorContrato.self, forKey: .error)) ?? .ninguno
    }
}
