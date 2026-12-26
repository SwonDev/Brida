//
//  EstadoApp.swift — snapshot barato `modelos-control estado-app --json`
//

import Foundation

public struct ModeloSnapshot: Codable, Sendable, Equatable, Identifiable {
    /// `id` del backend es estable y sirve de identidad en tablas y listas.
    public var id: String { idBackend }

    public let idBackend: String
    public let nombre: String
    @Requerido public var motor: String?
    public let servidorPropio: Bool
    public let activo: Bool
    public let trabajando: Bool
    @Requerido public var ramGib: Double?
    public let usuarios: [String]
    @Requerido public var contexto: Int?
    public let vision: Bool
    public let opcionesContexto: [Int]
    @Requerido public var razonamiento: String?
    public let razonamientoForzar: Bool
    public let nivelesRazonamiento: [[String]]
    public let motores: [String]
    @Requerido public var motorElegido: String?
    @Requerido public var tokS: Double?
    /// Motores no utilizables para este modelo con su motivo literal.
    public var motoresBloqueados: [String: String]?
    /// Aditivo: `on`, `off` o `auto` si el modelo lo fija; `nil` si usa el valor del lanzador.
    public var flashAttn: String?
    /// Aditivo: capas en la GPU fijadas para el modelo; `nil` si usa el valor del lanzador (todas).
    public var capasGPU: Int?
    /// Aditivo: el motor del modelo lee los ajustes de carga (hoy solo llama.cpp). `nil`: servicio antiguo.
    public var cargaAjustable: Bool?
    /// Aditivos: el puerto de su servidor y si lo fijó el usuario; `nil` si no tiene servidor propio.
    public var puerto: Int?
    public var puertoFijo: Bool?
    /// Aditivos: el máximo que admite el modelo y, si está en marcha, con cuánto contexto arrancó y desde cuándo.
    public var contextoMax: Int?
    public var contextoCargado: Int?
    public var cargadoDesde: Int?
    /// Aditivos: si ha soltado sus pesos hasta que alguien lo use, lo que puede llegar a ocupar al contestar y con qué versión de
    /// su motor está en marcha, que puede no ser la instalada.
    public var enReposo: Bool?
    public var alUsarGib: Double?
    public var versionMotor: String?

    public enum CodingKeys: String, CodingKey {
        case idBackend = "id"
        case nombre, motor, usuarios, contexto, vision, motores
        case servidorPropio = "servidor_propio"
        case activo, trabajando
        case ramGib = "ram_gib"
        case opcionesContexto = "opciones_contexto"
        case razonamiento
        case razonamientoForzar = "razonamiento_forzar"
        case nivelesRazonamiento = "niveles_razonamiento"
        case motorElegido = "motor_elegido"
        case tokS = "tok_s"
        case motoresBloqueados = "motores_bloqueados"
        case flashAttn = "flash_attn"
        case capasGPU = "n_gpu_layers"
        case cargaAjustable = "carga_ajustable"
        case puerto
        case puertoFijo = "puerto_fijo"
        case contextoMax = "contexto_max"
        case contextoCargado = "contexto_cargado"
        case cargadoDesde = "cargado_desde"
        case enReposo = "en_reposo"
        case alUsarGib = "al_usar_gib"
        case versionMotor = "version_motor"
    }
    /// Fila sintética del inventario para un modelo que no sirve el catálogo de chat
    /// (imagen, vídeo, voz, música, embeddings, 3D). Conserva la forma de `estado-app`
    /// para que las vistas reutilicen el mismo camino; lo que no declara el backend
    /// queda nulo.
    public init(idBackend: String, nombre: String, motor: String?, servidorPropio: Bool,
                activo: Bool, trabajando: Bool, ramGib: Double?, usuarios: [String],
                contexto: Int?, vision: Bool, opcionesContexto: [Int],
                razonamiento: String?, razonamientoForzar: Bool,
                nivelesRazonamiento: [[String]], motores: [String],
                motorElegido: String?, tokS: Double?,
                motoresBloqueados: [String: String]? = nil,
                flashAttn: String? = nil, capasGPU: Int? = nil, cargaAjustable: Bool? = nil,
                puerto: Int? = nil, puertoFijo: Bool? = nil,
                contextoMax: Int? = nil, contextoCargado: Int? = nil, cargadoDesde: Int? = nil,
                enReposo: Bool? = nil, alUsarGib: Double? = nil, versionMotor: String? = nil) {
        self.idBackend = idBackend
        self.nombre = nombre
        self.motor = motor
        self.servidorPropio = servidorPropio
        self.activo = activo
        self.trabajando = trabajando
        self.ramGib = ramGib
        self.usuarios = usuarios
        self.contexto = contexto
        self.vision = vision
        self.opcionesContexto = opcionesContexto
        self.razonamiento = razonamiento
        self.razonamientoForzar = razonamientoForzar
        self.nivelesRazonamiento = nivelesRazonamiento
        self.motores = motores
        self.motorElegido = motorElegido
        self.tokS = tokS
        self.motoresBloqueados = motoresBloqueados
        self.flashAttn = flashAttn
        self.capasGPU = capasGPU
        self.cargaAjustable = cargaAjustable
        self.puerto = puerto
        self.puertoFijo = puertoFijo
        self.contextoMax = contextoMax
        self.contextoCargado = contextoCargado
        self.cargadoDesde = cargadoDesde
        self.enReposo = enReposo
        self.alUsarGib = alUsarGib
        self.versionMotor = versionMotor
    }
}

/// Servidor vivo con su URL base compatible con OpenAI. El puerto viene del
/// registro real de `modelos-control`; nunca se compone ni se estima en la app.
public struct EndpointServidor: Codable, Sendable, Equatable, Identifiable {
    public var id: String { "\(puerto)-\(idModelo)" }

    public let idModelo: String
    public let puerto: Int
    public let baseUrl: String
    @Requerido public var motor: String?
    public let origen: String
    @Requerido public var instancia: String?

    public enum CodingKeys: String, CodingKey {
        case idModelo = "id"
        case puerto
        case baseUrl = "base_url"
        case motor, origen, instancia
    }

    public init(idModelo: String, puerto: Int, baseUrl: String, motor: String?,
                origen: String, instancia: String?) {
        self.idModelo = idModelo
        self.puerto = puerto
        self.baseUrl = baseUrl
        self.motor = motor
        self.origen = origen
        self.instancia = instancia
    }

    public var nombreOrigen: String {
        switch origen {
        case "propio": TextosZona02e.t("core.b1-estado-app.servidor-propio")
        case "compartido": TextosZona02e.t("core.b1-estado-app.instancia-compartida")
        default: origen
        }
    }

    /// Texto listo para pegar en `curl`. Sin claves: el endpoint es local. El id
    /// viaja en JSON codificado y dentro de comillas simples de shell: una
    /// comilla en el id no puede romper ni el comando ni el cuerpo.
    public var ejemploCurl: String {
        EjemploApiLocal.curl(baseUrl: baseUrl, modelo: idModelo)
    }

    /// Ejemplo mínimo en Python con el cliente compatible con OpenAI usando los
    /// valores reales de este servidor.
    public var ejemploPython: String {
        EjemploApiLocal.python(baseUrl: baseUrl, modelo: idModelo)
    }

    /// Configuración mínima para un harness compatible con OpenAI, codificada
    /// con `JSONEncoder` para que el id con comillas siga siendo JSON válido.
    public var configHarness: String {
        struct Configuracion: Encodable {
            let baseUrl: String
            let model: String
            enum CodingKeys: String, CodingKey {
                case baseUrl = "base_url", model
            }
        }
        let codificador = JSONEncoder()
        codificador.outputFormatting = [.prettyPrinted, .sortedKeys]
        let datos = (try? codificador.encode(
            Configuracion(baseUrl: baseUrl, model: idModelo)
        )) ?? Data("{}".utf8)
        return String(decoding: datos, as: UTF8.self)
    }
}

public struct SueltoSnapshot: Codable, Sendable, Equatable {
    public let pid: Int
    public let ramGib: Double
    public let orden: String
    public let puertos: [Int]

    public enum CodingKeys: String, CodingKey {
        case pid, orden, puertos
        case ramGib = "ram_gib"
    }
}

/// Un programa con un modelo en la memoria que no es un modelo de Brida. El servicio da solo nombres: ni su orden ni sus rutas.
public struct OtroProgramaSnapshot: Codable, Sendable, Equatable {
    public let pid: Int
    /// Medida ahora, con los pesos que mapea.
    public let ramGib: Double
    public let programa: String
    public let modelo: String?
    /// Lo abrió Brida para otra cosa: una imagen, un vídeo, un entrenamiento.
    public let deBrida: Bool

    public enum CodingKeys: String, CodingKey {
        case pid, programa, modelo
        case ramGib = "ram_gib", deBrida = "de_brida"
    }
}

public struct RespuestaEstadoApp: Codable, Sendable, Equatable {
    public let versionContrato: VersionContrato
    public let capturado: String
    @Requerido public var sueltosCapturado: String?
    public let fuente: String
    public let wiredGib: Double
    /// La memoria en uso de todo el Mac, como la cuenta el Monitor de Actividad; nil si no se pudo leer.
    @Tolerante public var memoriaUsadaGib: Double? = nil
    /// El nivel de presión del núcleo al contestar: 1 normal, 2 aviso, 4 crítica.
    @Tolerante public var presion: Int? = nil
    public let ramTotalGib: Double
    public let modelos: [ModeloSnapshot]
    public let sueltos: [SueltoSnapshot]
    /// Todo lo que ocupa sitio con un modelo y no sale en `modelos` ni en `modelosServicio`, mirado al contestar.
    @ListaTolerante public var otrosProgramas: [OtroProgramaSnapshot]? = nil
    public let error: ErrorContrato
    /// Modelos de servicio (EmbeddingGemma, Laya). Aditivo y tolerante.
    @ListaTolerante public var modelosServicio: [ModeloServicio]? = nil
    /// Endpoints vivos; ausente en contratos anteriores.
    @ListaTolerante public var endpoints: [EndpointServidor]? = nil

    public enum CodingKeys: String, CodingKey {
        case capturado, fuente, modelos, sueltos, error
        case versionContrato = "version_contrato"
        case sueltosCapturado = "sueltos_capturado"
        case wiredGib = "wired_gib"
        case ramTotalGib = "ram_total_gib"
        case memoriaUsadaGib = "memoria_usada_gib"
        case presion
        case modelosServicio = "modelos_servicio"
        case otrosProgramas = "otros_programas"
        case endpoints
    }
}

extension RespuestaEstadoApp {
    /// Servicios declarados por el backend; vacío en estados anteriores.
    public var serviciosB21: [ModeloServicio] { modelosServicio ?? [] }
    /// Endpoints publicados por el backend; vacío si el gestor es anterior.
    public var endpointsVivos: [EndpointServidor] { endpoints ?? [] }
}
