//
//  Trabajos.swift — `modelos-control trabajo iniciar|estado|cancelar --json`
//

import Foundation

public enum TipoMantenimiento: String, Codable, Sendable, Equatable {
    case verificarModelo = "verificar_modelo"
    case refrescarRecomendaciones = "refrescar_recomendaciones"
    case probarPendientes = "probar_pendientes"
    /// El backend lo emite como `tipo: "benchmark"` (`mantenimiento_app.TIPOS`).
    case benchmark
    case generar
    case benchmarkMultimedia = "benchmark_multimedia"
    /// Calibración firmada de memoria por contexto.
    case calibrarMemoria = "calibrar_memoria"
    /// SHA-256 local de los candidatos sueltos; progreso en bytes.
    case verificarDuplicados = "verificar_duplicados"
    /// Otras familias del registro común de trabajos, que `trabajo estado` también devuelve
    /// y que el Historial y la Actividad consultan por su `job_id`.
    case autopiloto, almacenamiento, identificar, importar
    case probarModelo = "probar_modelo"
    case revertirMotor = "revertir_motor"
    case revertirActualizacion = "revertir_actualizacion"
    /// `modelo` con ejecución: cargar, parar o reiniciar un modelo (trabajo
    /// consultable).
    case cargaModelo = "carga_modelo"

    /// Los tipos que emite `mantenimiento_app` (`trabajo` propiamente dicho): su contrato
    /// declara siempre `progreso`, `red`, `lee_llavero` y `propagacion`.
    static let familiaB10: Set<String> = [
        "verificar_modelo", "refrescar_recomendaciones", "probar_pendientes", "benchmark", "verificar_duplicados",
    ]
}

/// Estado de un trabajo según el contrato: vocabulario cerrado. La tolerancia a las fases internas
/// que el backend publica a veces como `estado` vive solo en `RespuestaTrabajo`; el resto de DTO que
/// usan este enum conservan su comportamiento.
public enum EstadoTrabajo: String, Codable, Sendable, Equatable {
    case aceptado, ejecutando, completado, fallido, cancelando, cancelado
    /// Envolvente real del despachador cuando la orden no es permitida.
    case error
}

/// Motivo de un aplazamiento del backend. Un trabajo aplazado termina como
/// «completado» con este motivo: nunca cuenta como resultado válido.
public struct AplazadoTrabajo: Codable, Sendable, Equatable {
    public let motivo: String

    enum Claves: String, CodingKey { case motivo }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Claves.self)
        motivo = (try? c.decodeIfPresent(String.self, forKey: .motivo)) ?? ""
    }
}

/// Lectura de `trabajo estado` de cualquier familia del registro común. Las claves `progreso`,
/// `red`, `lee_llavero` y `propagacion` son obligatorias solo para los trabajos de
/// `mantenimiento_app` (como declara su contrato); las demás familias (descarga de `plan
/// ejecutar`, motor `motor instalar`, generación `generar`, autopiloto, almacenamiento…) no
/// las emiten todas y se leen igualmente.
public struct RespuestaTrabajo: Codable, Sendable, Equatable {
    public let versionContrato: VersionContrato
    @Requerido public var jobId: String?
    /// Texto del backend; ausente en las familias que no lo declaran.
    public let tipoTexto: String?
    public let estado: EstadoTrabajo
    public let progreso: ProgresoTrabajo?
    public let red: RedDeclarada?
    public let leeLlavero: Bool?
    public let propagacion: Propagacion?
    /// La envolvente mínima de error del despachador no incluye este campo.
    @Requerido public var cancelable: Bool?
    /// IDs de trabajos secundarios que publica `benchmark-multimedia` para el
    /// padre multimedia.
    public let hijos: [String]?
    public let paso: String?
    /// Un aplazamiento no es un estado final nuevo; llega como `completado` con este
    /// motivo. Las familias que no lo emiten lo dejan en `nil`.
    public let aplazado: AplazadoTrabajo?
    public let error: ErrorContrato
    /// `modelo` con ejecución: los efectos comprobados del trabajo de carga (los demás no lo
    /// emiten).
    public let efectos: [String]?
    /// «Usé X porque Y»: solo en cargas y reinicios que acabaron con otro motor.
    public let veredicto: String?
    /// Identidad de la operación que comparte este trabajo con sus etapas.
    public let operacionId: String?

    /// El tipo conocido; `nil` si la familia no lo declara o la app aún no lo conoce.
    public var tipo: TipoMantenimiento? { tipoTexto.flatMap(TipoMantenimiento.init(rawValue:)) }

    public enum CodingKeys: String, CodingKey {
        case estado, progreso, red, propagacion, cancelable, error, hijos, paso, aplazado, efectos, veredicto
        case operacionId = "operacion_id"
        case tipoTexto = "tipo"
        case versionContrato = "version_contrato"
        case jobId = "job_id"
        case leeLlavero = "lee_llavero"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        versionContrato = try c.decode(VersionContrato.self, forKey: .versionContrato)
        _jobId = try c.decode(Requerido<String>.self, forKey: .jobId)
        tipoTexto = try c.decodeIfPresent(String.self, forKey: .tipoTexto)
        // El backend real publica la fase interna de un trabajo en curso (`hasheando`, `descargando`,
        // `probando`…) como `estado`, aunque el contrato cierra el vocabulario. Un valor desconocido es
        // un trabajo que sigue en marcha, nunca un final: la lectura no falla a mitad de camino.
        estado = EstadoTrabajo(rawValue: try c.decode(String.self, forKey: .estado)) ?? .ejecutando
        progreso = try c.decodeIfPresent(ProgresoTrabajo.self, forKey: .progreso)
        red = try c.decodeIfPresent(RedDeclarada.self, forKey: .red)
        leeLlavero = try c.decodeIfPresent(Bool.self, forKey: .leeLlavero)
        propagacion = try c.decodeIfPresent(Propagacion.self, forKey: .propagacion)
        _cancelable = try c.decode(Requerido<Bool>.self, forKey: .cancelable)
        hijos = try c.decodeIfPresent([String].self, forKey: .hijos)
        paso = try c.decodeIfPresent(String.self, forKey: .paso)
        aplazado = try? c.decodeIfPresent(AplazadoTrabajo.self, forKey: .aplazado) ?? nil
        error = try c.decode(ErrorContrato.self, forKey: .error)
        efectos = try c.decodeIfPresent([String].self, forKey: .efectos)
        veredicto = try c.decodeIfPresent(String.self, forKey: .veredicto)
        operacionId = try c.decodeIfPresent(String.self, forKey: .operacionId)
        if let tipoTexto, TipoMantenimiento.familiaB10.contains(tipoTexto) {
            for clave in [CodingKeys.progreso, .red, .leeLlavero, .propagacion] where !c.contains(clave) {
                throw DecodingError.keyNotFound(clave, .init(
                    codingPath: decoder.codingPath,
                    debugDescription: "El trabajo de vídeo debe declarar «\(clave.stringValue)»"))
            }
        }
    }
}
