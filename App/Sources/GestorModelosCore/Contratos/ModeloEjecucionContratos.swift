//
//  ModeloEjecucionContratos.swift — contrato de `modelos-control modelo-ejecucion`
//
//  Espejo de `modelo_ejecutable.py` (si un modelo se puede ejecutar, con qué y por qué no) y de
//  `ejecutar_modelo.py` (una ejecución y su resultado). Un `error` del backend es un dato válido:
//  las respuestas se decodifican aunque lo traigan.
//

import Foundation

public struct ErrorModeloEjecucion: Codable, Sendable, Equatable {
    public let codigo: String
    public let mensaje: String

    public init(codigo: String, mensaje: String) {
        self.codigo = codigo
        self.mensaje = mensaje
    }
}

/// Lo que impide o permite ejecutar un modelo. Un valor que esta versión no conoce cuenta como «no compatible».
public enum EstadoEjecutable: String, Codable, Sendable, Equatable {
    case motorHabitual = "motor_habitual"
    case lista
    case faltaMotor = "falta_motor"
    /// Solo quedan en el disco su configuración o las piezas que lo acompañan: se arregla descargándolo.
    case faltanPesos = "faltan_pesos"
    /// No es un modelo: es el borrador que acelera a otro o lo que le da la visión.
    case pieza
    case faltaAutorizacion = "falta_autorizacion"
    case cuarentena
    case noCompatible = "no_compatible"
    /// Ahora no se puede mirar si está entero: su disco no está o no hay permiso. Ni «está» ni «falta».
    case sinComprobar = "no_se_sabe"

    public init(from decoder: any Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .noCompatible
    }
}

public struct MotorEjecucion: Codable, Sendable, Equatable {
    public let id: String
    public let nombre: String
    public let instalado: Bool

    public init(id: String, nombre: String, instalado: Bool) {
        self.id = id
        self.nombre = nombre
        self.instalado = instalado
    }
}

public enum TipoEntradaModelo: String, Codable, Sendable, Equatable {
    case texto, imagen, audio
    case listaTextos = "lista_textos"
}

/// A qué modelos del catálogo acompaña una pieza; vacío si ninguno la declara.
public struct PiezaDeModelo: Codable, Sendable, Equatable {
    public let papel: String
    public let de: [String]

    public init(papel: String, de: [String]) {
        self.papel = papel
        self.de = de
    }
}

/// Una entrada que pide el modelo: su tipo decide qué control la recoge.
public struct EntradaModelo: Codable, Sendable, Equatable, Identifiable {
    public let nombre: String
    public let tipo: TipoEntradaModelo
    public let obligatoria: Bool
    public let maximo: Int
    /// Tipos MIME admitidos por una imagen o un audio.
    public let formatos: [String]

    public var id: String { nombre }

    public init(nombre: String, tipo: TipoEntradaModelo, obligatoria: Bool = true, maximo: Int, formatos: [String] = []) {
        self.nombre = nombre
        self.tipo = tipo
        self.obligatoria = obligatoria
        self.maximo = maximo
        self.formatos = formatos
    }
}

/// El código que trae el repositorio, para que la persona lo vea antes de permitirlo. Sin archivos, lo único que hay
/// que permitir es que un modelo en cuarentena vuelva a ejecutarse.
public struct CodigoModelo: Codable, Sendable, Equatable {
    public struct Archivo: Codable, Sendable, Equatable {
        public let ruta: String
        public let sha256: String
        public let bytes: Int

        public init(ruta: String, sha256: String, bytes: Int) {
            self.ruta = ruta
            self.sha256 = sha256
            self.bytes = bytes
        }
    }

    public let archivos: [Archivo]
    /// Archivos que nadie puede leer (binarios, enormes o que no son lo que dice su extensión): el código tampoco los abre.
    public let cerrados: [String]
    public let carpeta: String
    /// Identifica esa revisión y esos archivos: es lo que se firma al permitirlo.
    public let huella: String
    public let autorizado: Bool

    public init(archivos: [Archivo], cerrados: [String] = [], carpeta: String, huella: String, autorizado: Bool) {
        self.archivos = archivos
        self.cerrados = cerrados
        self.carpeta = carpeta
        self.huella = huella
        self.autorizado = autorizado
    }
}

/// El veredicto de un modelo. `listar` solo trae los campos de la fila; `ver` añade lo que recibe, lo que
/// devuelve, sus licencias y su código.
public struct ModeloEjecutable: Codable, Sendable, Equatable {
    public let repo: String
    public let nombre: String
    public var revision: String?
    public var tarea: String?
    public var modalidad: String?
    public let ejecutable: Bool
    public let estado: EstadoEjecutable
    public var motor: MotorEjecucion?
    /// Por qué no se puede ejecutar, ya redactado en el idioma de la app.
    public var motivo: String?
    /// `verificada` cuando el modelo ya se ha ejecutado bien en este Mac.
    public var prueba: String?
    public var pieza: PiezaDeModelo?
    /// El modelo del que este repositorio es una versión: dos con el mismo son el mismo modelo.
    public var origen: String?
    public var entradas: [EntradaModelo]?
    public var licencia: String?
    public var licenciaMotor: String?
    public var memoriaGib: Double?
    public var codigo: CodigoModelo?
    /// La descarga conjunta que completa la función de Brida que lo usa, si le falta algo: trae solo eso.
    public var lote: String?
    /// Qué función de Brida lo usa (`asistente`, `dictado`…): dice para qué sirve mejor que su modalidad.
    public var funcion: String?

    enum CodingKeys: String, CodingKey {
        case repo, nombre, revision, tarea, modalidad, ejecutable, estado, motor, motivo, prueba, pieza, origen, entradas, licencia
        case codigo, lote, funcion
        case licenciaMotor = "licencia_motor"
        case memoriaGib = "memoria_gib"
    }

    public init(repo: String, nombre: String, revision: String? = nil, tarea: String? = nil, modalidad: String? = nil,
                ejecutable: Bool, estado: EstadoEjecutable, motor: MotorEjecucion? = nil, motivo: String? = nil,
                prueba: String? = nil, pieza: PiezaDeModelo? = nil, origen: String? = nil, entradas: [EntradaModelo]? = nil, licencia: String? = nil,
                licenciaMotor: String? = nil, memoriaGib: Double? = nil, codigo: CodigoModelo? = nil,
                lote: String? = nil, funcion: String? = nil) {
        self.repo = repo
        self.nombre = nombre
        self.revision = revision
        self.tarea = tarea
        self.modalidad = modalidad
        self.ejecutable = ejecutable
        self.estado = estado
        self.motor = motor
        self.motivo = motivo
        self.prueba = prueba
        self.pieza = pieza
        self.origen = origen
        self.entradas = entradas
        self.licencia = licencia
        self.licenciaMotor = licenciaMotor
        self.memoriaGib = memoriaGib
        self.codigo = codigo
        self.lote = lote
        self.funcion = funcion
    }
}

public struct RespuestaModelosEjecutables: Decodable, Sendable {
    public let versionContrato: VersionContrato
    public let modelos: [ModeloEjecutable]
    public let error: ErrorModeloEjecucion?

    enum CodingKeys: String, CodingKey {
        case modelos, error
        case versionContrato = "version_contrato"
    }
}

public struct RespuestaModeloEjecutable: Decodable, Sendable {
    public let versionContrato: VersionContrato
    public let modelo: ModeloEjecutable?
    /// Su última ejecución, si sigue en marcha o conserva el resultado.
    public let trabajo: TrabajoModelo?
    public let error: ErrorModeloEjecucion?

    public init(modelo: ModeloEjecutable?, trabajo: TrabajoModelo? = nil, error: ErrorModeloEjecucion? = nil) {
        versionContrato = VersionContrato()
        self.modelo = modelo
        self.trabajo = trabajo
        self.error = error
    }

    enum CodingKeys: String, CodingKey {
        case modelo, trabajo, error
        case versionContrato = "version_contrato"
    }
}

/// Lo que devolvió el modelo, con un caso por tipo de resultado: la vista los cubre todos.
public enum ResultadoModelo: Decodable, Sendable, Equatable {
    public struct Elemento: Decodable, Sendable, Equatable {
        public let etiqueta: String
        public let puntuacion: Double?
        /// Solo en entidades: el fragmento del texto.
        public let texto: String?
        /// Solo en regiones: `[izquierda, arriba, derecha, abajo]` entre 0 y 1.
        public let caja: [Double]?

        public init(etiqueta: String, puntuacion: Double?, texto: String? = nil, caja: [Double]? = nil) {
            self.etiqueta = etiqueta
            self.puntuacion = puntuacion
            self.texto = texto
            self.caja = caja
        }
    }

    public struct Zona: Decodable, Sendable, Equatable {
        public let etiqueta: String
        public let color: String

        public init(etiqueta: String, color: String) {
            self.etiqueta = etiqueta
            self.color = color
        }
    }

    case texto(String, puntuacion: Double?)
    case etiquetas([Elemento])
    case entidades([Elemento])
    case regiones([Elemento])
    case vector([Double])
    case imagen(archivo: String, zonas: [Zona])
    case audio(archivo: String)

    private enum CodingKeys: String, CodingKey { case tipo, texto, puntuacion, elementos, valores, archivo, zonas }

    public init(from decoder: any Decoder) throws {
        let campos = try decoder.container(keyedBy: CodingKeys.self)
        let tipo = try campos.decode(String.self, forKey: .tipo)
        switch tipo {
        case "texto":
            self = .texto(try campos.decode(String.self, forKey: .texto),
                          puntuacion: try campos.decodeIfPresent(Double.self, forKey: .puntuacion))
        case "etiquetas": self = .etiquetas(try campos.decode([Elemento].self, forKey: .elementos))
        case "entidades": self = .entidades(try campos.decode([Elemento].self, forKey: .elementos))
        case "regiones": self = .regiones(try campos.decode([Elemento].self, forKey: .elementos))
        case "vector": self = .vector(try campos.decode([Double].self, forKey: .valores))
        case "imagen":
            self = .imagen(archivo: try campos.decode(String.self, forKey: .archivo),
                           zonas: try campos.decodeIfPresent([Zona].self, forKey: .zonas) ?? [])
        case "audio": self = .audio(archivo: try campos.decode(String.self, forKey: .archivo))
        default:
            throw DecodingError.dataCorruptedError(forKey: .tipo, in: campos, debugDescription: "resultado «\(tipo)»")
        }
    }
}

/// Una ejecución: en qué va y, al acabar, su resultado.
public struct TrabajoModelo: Decodable, Sendable, Equatable {
    public let id: String
    public let estado: String
    /// `cargando` mientras el modelo entra en memoria; `ejecutando` después.
    public var fase: String?
    public var mensaje: String?
    public var dispositivo: String?
    public var segundos: Double?
    public var memoriaGib: Double?
    public var resultado: ResultadoModelo?

    public var terminado: Bool { ["completado", "fallido", "cancelado"].contains(estado) }

    enum CodingKeys: String, CodingKey {
        case id, estado, fase, mensaje, dispositivo, segundos, resultado
        case memoriaGib = "memoria_gib"
    }

    public init(id: String, estado: String, fase: String? = nil, mensaje: String? = nil, dispositivo: String? = nil,
                segundos: Double? = nil, memoriaGib: Double? = nil, resultado: ResultadoModelo? = nil) {
        self.id = id
        self.estado = estado
        self.fase = fase
        self.mensaje = mensaje
        self.dispositivo = dispositivo
        self.segundos = segundos
        self.memoriaGib = memoriaGib
        self.resultado = resultado
    }
}

public struct RespuestaTrabajoModelo: Decodable, Sendable {
    public let versionContrato: VersionContrato
    public let trabajo: TrabajoModelo?
    public let error: ErrorModeloEjecucion?

    public init(trabajo: TrabajoModelo?, error: ErrorModeloEjecucion? = nil) {
        versionContrato = VersionContrato()
        self.trabajo = trabajo
        self.error = error
    }

    enum CodingKeys: String, CodingKey {
        case trabajo, error
        case versionContrato = "version_contrato"
    }
}

public enum ValorEntradaModelo: Encodable, Sendable, Equatable {
    /// Un texto o la ruta absoluta de una imagen o un audio.
    case texto(String)
    case lista([String])

    public func encode(to encoder: any Encoder) throws {
        var contenedor = encoder.singleValueContainer()
        switch self {
        case let .texto(valor): try contenedor.encode(valor)
        case let .lista(valores): try contenedor.encode(valores)
        }
    }
}

/// Cuerpo de `iniciar`: el repositorio y cada entrada por su nombre, todo en el primer nivel.
public struct PeticionEjecucionModelo: Encodable, Sendable, Equatable {
    public let repo: String
    public let entradas: [String: ValorEntradaModelo]

    public init(repo: String, entradas: [String: ValorEntradaModelo]) {
        self.repo = repo
        self.entradas = entradas
    }

    private struct Clave: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }
        init(_ valor: String) { stringValue = valor }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    public func encode(to encoder: any Encoder) throws {
        var contenedor = encoder.container(keyedBy: Clave.self)
        try contenedor.encode(repo, forKey: Clave("repo"))
        for (nombre, valor) in entradas { try contenedor.encode(valor, forKey: Clave(nombre)) }
    }
}

/// Cuerpo de `autorizar`: la persona ha visto el código y lo permite.
public struct PeticionAutorizarCodigo: Encodable, Sendable, Equatable {
    public let repo: String
    public let confirmacion: Confirmacion

    public struct Confirmacion: Encodable, Sendable, Equatable {
        public let confirmado: Bool
        public let huella: String
        public let firma: DatosFirmaBrida
    }

    public init(repo: String, huella: String, firma: DatosFirmaBrida) {
        self.repo = repo
        confirmacion = Confirmacion(confirmado: true, huella: huella, firma: firma)
    }
}
