//
//  Sistema.swift — cuentas, motores, harnesses y actividad
//

import Foundation

public enum Proveedor: String, Codable, Sendable, Equatable { case hf, civitai }

public struct CuentaVinculada: Codable, Sendable, Equatable {
    public let vinculada: Bool
    @Requerido public var usuario: String?
    @Requerido public var fecha: String?
    /// CRED-AVISO: de dónde puede leer la clave el backend. Ausente en respuestas antiguas.
    public var origen: String?
    /// `true` si el archivo de secretos del usuario todavía entrega una clave.
    public var respaldoActivo: Bool?
    /// Ruta del archivo de secretos; solo llega cuando hay respaldo. Nunca es la clave.
    public var archivoSecretos: String?

    public enum CodingKeys: String, CodingKey {
        case vinculada, usuario, fecha, origen
        case respaldoActivo = "respaldo_activo"
        case archivoSecretos = "archivo_secretos"
    }
}

/// Los tres estados visibles de una clave: Llavero, archivo de secretos o ninguna.
public enum OrigenClaveCuenta: String, Sendable, Equatable {
    case llavero, archivo
    case sinClave = "sin_clave"

    public init(texto: String?) {
        switch (texto ?? "").lowercased() {
        case "llavero": self = .llavero
        case "archivo", "archivo_secretos": self = .archivo
        default: self = .sinClave
        }
    }

    public var etiqueta: String {
        switch self {
        case .llavero: return TextosZona02e.t("core.b6-sistema.llavero")
        case .archivo: return TextosZona02e.t("core.b6-sistema.archivo-secretos")
        case .sinClave: return TextosZona02e.t("core.b6-sistema.sin-clave")
        }
    }
}

public extension CuentaVinculada {
    /// Compatibilidad: una respuesta antigua sin `origen` solo tenía Llavero.
    var origenClave: OrigenClaveCuenta {
        if let origen, !origen.isEmpty { return OrigenClaveCuenta(texto: origen) }
        return vinculada ? .llavero : .sinClave
    }

    var usaArchivoSecretos: Bool {
        respaldoActivo == true || origenClave == .archivo
    }
}

public struct RespuestaCuentas: Codable, Sendable, Equatable {
    public let hf: CuentaVinculada?
    public let civitai: CuentaVinculada?
}

/// Formas JSON de vincular/desvincular: el token nunca aparece en la respuesta.
public struct RespuestaCuenta: Codable, Sendable, Equatable {
    public let versionContrato: VersionContrato
    @Requerido public var proveedor: Proveedor?
    public let vinculada: Bool
    @Requerido public var usuario: String?
    @Requerido public var fecha: String?
    @Requerido public var red: RedDeclarada?
    public var origen: String?
    public var respaldoActivo: Bool?
    public var archivoSecretos: String?
    public let error: ErrorContrato

    public enum CodingKeys: String, CodingKey {
        case proveedor, vinculada, usuario, fecha, red, origen, error
        case respaldoActivo = "respaldo_activo"
        case archivoSecretos = "archivo_secretos"
        case versionContrato = "version_contrato"
    }
}

public extension RespuestaCuenta {
    var origenClave: OrigenClaveCuenta {
        if let origen, !origen.isEmpty { return OrigenClaveCuenta(texto: origen) }
        return vinculada ? .llavero : .sinClave
    }

    var usaArchivoSecretos: Bool {
        respaldoActivo == true || origenClave == .archivo
    }
}

/// Resultado de `cuenta comprobar`. Estados cerrados por el backend; nunca trae la clave ni el
/// texto de error del proveedor.
public enum EstadoComprobacionCuenta: String, Codable, Sendable, Equatable {
    case valida, caducadaOInvalida = "caducada_o_invalida", sinRed = "sin_red", sinClave = "sin_clave"
    case errorServicio = "error_servicio"
}

public struct ComprobacionCuenta: Codable, Sendable, Equatable {
    public let estado: EstadoComprobacionCuenta
    @Requerido public var usuario: String?
    /// Rol del token en Hugging Face o nivel de la cuenta en Civitai, tal como lo informa el servicio.
    @Requerido public var alcance: String?
    public let comprobado: String
}

/// Forma JSON de `cuenta comprobar`: la cuenta guardada no cambia y la clave no aparece.
public struct RespuestaComprobacionCuenta: Codable, Sendable, Equatable {
    public let versionContrato: VersionContrato
    @Requerido public var proveedor: Proveedor?
    public let vinculada: Bool
    @Requerido public var usuario: String?
    @Requerido public var fecha: String?
    @Requerido public var red: RedDeclarada?
    public let comprobacion: ComprobacionCuenta?
    public let error: ErrorContrato

    public enum CodingKeys: String, CodingKey {
        case proveedor, vinculada, usuario, fecha, red, comprobacion, error
        case versionContrato = "version_contrato"
    }
}

/// Por qué Brida frena un motor o una versión. Una causa que la app no conoce se trata como desconocida.
public enum CausaVetoMotor: String, Codable, Sendable, Equatable, CaseIterable {
    case bloqueo, cve, version, persona, entorno, desconocida, ilegible

    public init(from decoder: Decoder) throws {
        self = CausaVetoMotor(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .desconocida
    }
}

/// Un freno de un motor: el que está en pie (`decidida == false`) o el que la persona decidió ignorar.
/// Sin `version`, el freno es del motor entero.
public struct FrenoMotor: Codable, Sendable, Equatable {
    public let version: String?
    public let causa: CausaVetoMotor
    public let motivo: String?
    public let cves: [String]
    public let decidida: Bool
    /// Brida puede proponer usarlo igualmente.
    public let ofrecible: Bool

    public init(version: String?, causa: CausaVetoMotor, motivo: String?, cves: [String] = [],
                decidida: Bool = false, ofrecible: Bool = false) {
        self.version = version
        self.causa = causa
        self.motivo = motivo
        self.cves = cves
        self.decidida = decidida
        self.ofrecible = ofrecible
    }
}

public struct MotorCatalogo: Codable, Sendable, Equatable {
    public let id: String
    @Requerido public var versionInstalada: String?
    @Requerido public var versionDisponible: String?
    @Requerido public var origenOficial: String?
    @Requerido public var sha256: String?
    public let estado: String
    @Requerido public var salud: String?
    public let modelosCompatibles: [String]

    // Campos aditivos publicados por `motores`. Opcionales sin `@Requerido`
    // para conservar los fixtures anteriores: lo que no llega se muestra como
    // «sin dato», nunca se infiere.
    public let canal: String?
    public let canalMotivo: String?
    /// Por qué el motor no sigue la última versión estable; `nil` si la sigue.
    @Tolerante public var motivoFijacion: String? = nil
    /// Por qué se puede instalar pero todavía no sirve para conversar; `nil` si sirve.
    @Tolerante public var sinServidor: String? = nil
    @Tolerante public var modelosEnVersionAnterior: [String]? = nil
    public let verificacion: String?
    public let comprobado: String?
    public let actualizacionPendiente: Bool?
    // Gestión «servicio»/«experimental» y estado real del servicio.
    public let gestion: String?
    public let estadoServicio: String?
    public let estadoB21: String?
    /// Modalidades declaradas por el backend (p. ej. `embeddings`, `decision`).
    /// Aditivo: ausente en catálogos anteriores; nunca se infiere del nombre.
    public let modalidades: [String]?
    // Tipo del motor, alias y modelos (instalados y conocidos).
    public let tipo: String?
    public let alias: [String]?
    public let modelos: [ModeloMotor]?
    public let modelosConocidos: [ModeloMotor]?
    /// El gestor declara si puede instalar o actualizar este motor por `motor instalar`. Ausente en
    /// catálogos anteriores: sin dato, y entonces la app no ofrece una propuesta que el backend rechazaría.
    public let instalable: Bool?
    /// Solo viaja cuando no se puede instalar: la causa, para explicarla en Motores.
    public let motivoNoInstalable: String?
    // Motor externo de última prioridad (LM Studio/Bionic).
    // Solo llegan en su fila; en los demás motores faltan y no se infiere nada.
    /// `true` si Brida solo detecta el motor y nunca lo instala ni lo arranca.
    public let externo: Bool?
    /// `"ultima"`: jamás por defecto ni elegido por el autoajuste.
    public let prioridad: String?
    /// Carpeta donde el motor externo guarda sus modelos.
    public let modelosDir: String?
    /// La carpeta de modelos vive en el almacenamiento troncal (la biblioteca).
    public let modelosEnTroncal: Bool?
    /// Bundle `.app` que abriría el botón explícito; nunca se abre solo.
    public let appRuta: String?
    /// Aviso cuando la carpeta de modelos está en el disco interno del Mac.
    public let avisoAlmacenamiento: String?
    /// Qué abre exactamente el botón «Abrir LM Studio».
    public let avisoAbrir: String?
    /// El backend declara una app que el usuario puede abrir con un clic.
    public let abrirApp: Bool?
    /// Explicación en español del estado externo (apagado, sin modelos, error…).
    public let mensaje: String?
    /// Texto de la release que el backend haya resuelto; puede faltar en
    /// catálogos anteriores o cuando el origen no publica notas.
    @Tolerante public var notasRelease: String? = nil
    @Tolerante public var releaseNotes: String? = nil
    /// Aditivo: aviso de rendimiento por falta de memoria para los modelos instalados de este motor. Ausente
    /// en catálogos anteriores; `nil` significa que no hay aviso, no que no se sepa.
    @Tolerante public var avisoMemoria: String? = nil
    /// Avisos de seguridad anotados al instalar la versión actual.
    @Tolerante public var avisosSeguridad: [String]? = nil
    @Tolerante public var frenos: [FrenoMotor]? = nil
    /// Si la persona puede desinstalarlo; con `false` y el motor instalado, `motivoNoDesinstalable` dice por qué.
    @Tolerante public var desinstalable: Bool? = nil
    @Tolerante public var motivoNoDesinstalable: String? = nil
    /// Lo desinstaló la persona: nada lo reinstala hasta que ella lo pida.
    @Tolerante public var desinstalado: DesinstalacionMotor? = nil
    /// Versión sin frenos ya disponible; solo llega mientras se usa otra por decisión de la persona.
    @Tolerante public var versionSegura: String? = nil
    /// `en_uso`, `instalado`, `actualizacion`, `no_instalado` o `problema`, y por qué en una frase. `estado` es lo que anotó
    /// su actualizador para el registro.
    @Tolerante public var situacion: String? = nil
    @Tolerante public var situacionDetalle: String? = nil
    /// Lo que hay en su carpeta cuando ninguna versión está activa: está en el disco, pero nada lo usa.
    @Tolerante public var versionEnDisco: String? = nil
    /// La versión en uso la puso la persona: Brida no la cambia si ella no lo pide.
    @Tolerante public var versionPropia: Bool? = nil

    public enum CodingKeys: String, CodingKey {
        case id, sha256, estado, salud, canal
        case versionInstalada = "version_instalada"
        case versionEnDisco = "version_en_disco"
        case situacion
        case situacionDetalle = "situacion_detalle"
        case versionDisponible = "version_disponible"
        case origenOficial = "origen_oficial"
        case modelosCompatibles = "modelos_compatibles"
        case canalMotivo = "canal_motivo"
        case motivoFijacion = "motivo_fijacion"
        case sinServidor = "sin_servidor"
        case modelosEnVersionAnterior = "modelos_en_version_anterior"
        case verificacion, comprobado, gestion
        case actualizacionPendiente = "actualizacion_pendiente"
        case modalidades
        case estadoServicio = "estado_servicio"
        case estadoB21 = "estado_b21"
        case tipo, alias, modelos
        case modelosConocidos = "modelos_conocidos"
        case instalable
        case motivoNoInstalable = "motivo_no_instalable"
        case externo, prioridad, mensaje
        case modelosDir = "modelos_dir"
        case modelosEnTroncal = "modelos_en_troncal"
        case appRuta = "app_ruta"
        case avisoAlmacenamiento = "aviso_almacenamiento"
        case avisoAbrir = "aviso_abrir"
        case abrirApp = "abrir_app"
        case notasRelease = "notas_release"
        case releaseNotes = "release_notes"
        case avisoMemoria = "aviso_memoria"
        case desinstalable, desinstalado
        case motivoNoDesinstalable = "motivo_no_desinstalable"
        case avisosSeguridad = "avisos_seguridad"
        case frenos
        case versionSegura = "version_segura"
        case versionPropia = "version_propia"
    }
}

extension MotorCatalogo {
    public var textoNotasRelease: String? { notasRelease ?? releaseNotes }
    /// Etiqueta honesta del motor: lo que publica el backend, sin inferir.
    public var gestionB21: String { gestion ?? tipoB23?.titulo ?? TextosZona02e.t("barra.modelo.sin-dato") }
    public var estadoServicioB21: String { estadoServicio ?? estado }
    public var esServicioB21: Bool { gestion == "servicio" }
    /// Motor externo que Brida solo detecta y reenvía.
    public var esExternoUltimaPrioridad: Bool { externo == true || prioridad == "ultima" }
    public var esExperimentalB21: Bool { gestion == "experimental" || canal == "experimental" }
    /// Modalidades declaradas, sin inferirlas del nombre del motor.
    public var modalidadesDeclaradas: [String] { modalidades ?? [] }
    /// `true` solo si todas las modalidades declaradas carecen de tokens.
    /// `nil` en el catálogo → `false`: no se decide por el nombre.
    public var soloSinTokens: Bool {
        let modos = modalidadesDeclaradas
        return !modos.isEmpty && modos.allSatisfy { $0 == "embeddings" || $0 == "decision" }
    }

    /// Código de reparación que corresponde al estado publicado del servicio, o `nil`
    /// si está sano. Se deriva de cláusulas completas (`instalado, parado`), nunca de
    /// una subcadena: «instalado, 0 errores» no ofrece reparación.
    public var codigoReparacionServicio: String? {
        EstadoServicio.codigoReparacion(estadoServicioB21)
    }
}

/// Lectura estructural del estado de `modelos-servicios` de un servicio. Es la
/// fuente del botón «Arreglar con el Asistente»: el texto se compara por
/// cláusulas enteras.
public enum EstadoServicio {
    /// Cláusulas del estado, en minúsculas y sin espacios sobrantes.
    public static func clausulas(_ estado: String) -> [String] {
        estado.lowercased()
            .split(whereSeparator: { $0 == "," || $0 == ";" || $0 == "·" })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    /// El servicio lo dice en español en cualquier idioma: «no instalado» contiene «instalado», y manda el «no».
    public static func instalado(_ estado: String) -> Bool {
        let texto = estado.lowercased()
        guard !texto.contains("no instalado") else { return false }
        return ["instalado", "activa", "al día", "al dia"].contains(where: texto.contains)
    }

    /// `motor_colgado` si está en marcha sin salud; `motor_caido` si está parado,
    /// detenido o con error; `nil` si está sano o no está instalado.
    public static func codigoReparacion(_ estado: String) -> String? {
        let partes = clausulas(estado)
        guard !partes.contains("no instalado") else { return nil }
        if partes.contains("sin salud") || partes.contains("no responde") { return "motor_colgado" }
        let caido: Set<String> = ["parado", "detenido", "error", "fallo", "caído", "caido", "sin respuesta"]
        return partes.contains(where: caido.contains) ? "motor_caido" : nil
    }
}

public struct RespuestaMotores: Codable, Sendable, Equatable {
    public let versionContrato: VersionContrato
    public let capturado: String
    public let motores: [MotorCatalogo]
    public let error: ErrorContrato

    public enum CodingKeys: String, CodingKey {
        case capturado, motores, error
        case versionContrato = "version_contrato"
    }
}

public enum EstadoInstancia: String, Codable, Sendable, Equatable {
    case activo, inactivo, desconocido
}

public struct InstanciaHarness: Codable, Sendable, Equatable {
    public let id: String
    @Requerido public var backend: String?
    @Requerido public var puerto: Int?
    @Requerido public var pid: Int?
    @Requerido public var pidArchivo: String?
    @Requerido public var socket: String?
    @Requerido public var log: String?
    public let estado: EstadoInstancia
    @Requerido public var modelo: String?
    @Requerido public var trabajando: Bool?
    @Requerido public var slotsActivos: Int?
    @Requerido public var conexiones: Int?
    @Requerido public var registroMtime: String?
    @Requerido public var ultimaActividad: String?
    /// Campos aditivos del backend: pueden faltar en respuestas anteriores.
    public var ultimoModelo: String?
    /// `en_curso`, `peticion` o `gestor`; texto abierto por si el backend añade valores.
    public var actividadFuente: String?

    public enum CodingKeys: String, CodingKey {
        case id, backend, puerto, pid, socket, log, estado, modelo, trabajando, conexiones
        case ultimoModelo = "ultimo_modelo"
        case actividadFuente = "actividad_fuente"
        case pidArchivo = "pid_archivo"
        case slotsActivos = "slots_activos"
        case registroMtime = "registro_mtime"
        case ultimaActividad = "ultima_actividad"
    }
}

public struct RespuestaHarnesses: Codable, Sendable, Equatable {
    public let versionContrato: VersionContrato
    public let capturado: String
    public let instancias: [InstanciaHarness]
    public let error: ErrorContrato

    public enum CodingKeys: String, CodingKey {
        case capturado, instancias, error
        case versionContrato = "version_contrato"
    }
}

public enum SeveridadEvento: String, Codable, Sendable, Equatable { case info, aviso, error }

public struct EventoActividad: Codable, Sendable, Equatable {
    public let id: String
    public let fecha: String
    public let fuente: String
    public let severidad: SeveridadEvento
    /// Cómo acabó la operación que lo produjo; `nil` en avisos y lecturas, que no acaban de ninguna manera.
    public let resultado: String?
    public let tipo: String
    public let resumen: String
    /// Identidad estable de la operación que produjo este evento, cuando existe.
    public let operacionId: String?
    @Requerido public var detalleRedactado: String?
    /// Qué pasó, a qué y cómo acabó, en una frase. Sin ella, el resumen ya es una frase para la persona.
    public let frase: String?
    /// Lo que cuenta («descarga», «carga») y si es otro intento de lo mismo. Lo dice el servicio: el resumen llega traducido.
    public let etapas: [String]?
    public let reintento: Bool?

    public enum CodingKeys: String, CodingKey {
        case id, fecha, fuente, severidad, resultado, tipo, resumen, frase, etapas, reintento
        case operacionId = "operacion_id"
        case detalleRedactado = "detalle_redactado"
    }

    public init(id: String, fecha: String, fuente: String, severidad: SeveridadEvento,
                resultado: String? = nil, tipo: String, resumen: String, operacionId: String? = nil,
                detalleRedactado: String? = nil, frase: String? = nil, etapas: [String]? = nil, reintento: Bool? = nil) {
        self.id = id
        self.fecha = fecha
        self.fuente = fuente
        self.severidad = severidad
        self.resultado = resultado
        self.tipo = tipo
        self.resumen = resumen
        self.operacionId = operacionId
        self.detalleRedactado = detalleRedactado
        self.frase = frase
        self.etapas = etapas
        self.reintento = reintento
    }
}

public struct RespuestaActividad: Codable, Sendable, Equatable {
    public let versionContrato: VersionContrato
    public let capturado: String
    public let eventos: [EventoActividad]
    public let error: ErrorContrato

    public enum CodingKeys: String, CodingKey {
        case capturado, eventos, error
        case versionContrato = "version_contrato"
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        versionContrato = try c.decode(VersionContrato.self, forKey: .versionContrato)
        capturado = try c.decode(String.self, forKey: .capturado)
        // En un Mac recién estrenado no ha pasado nada, y el servicio lo cuenta como un suceso más: no lo es.
        eventos = try c.decode([EventoActividad].self, forKey: .eventos).filter { $0.tipo != "sin_fuentes" }
        error = try c.decode(ErrorContrato.self, forKey: .error)
    }
}
