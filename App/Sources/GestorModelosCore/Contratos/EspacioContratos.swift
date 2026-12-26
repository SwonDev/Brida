//
//  EspacioContratos.swift — desinstalar motores, conversaciones guardadas y espacio retenido
//
//  Tres órdenes del gestor sobre lo que ocupa sitio. La previa de desinstalar solo lee; confirmarla lleva la huella
//  de lo que se enseñó y la firma. Las otras dos informan, salvo el límite de las conversaciones, que es un ajuste.
//

import Foundation

/// Un motor que la persona desinstaló, tal como llega en su fila de `motores --json`.
public struct DesinstalacionMotor: Codable, Sendable, Equatable {
    @Tolerante public var fecha: String?
    /// Lo que ocupaba: lo que volverá a ocupar si se instala.
    @Tolerante public var bytes: Int64?
    /// `esperando` a que deje de usarse, `borrando`, `desinstalado` o `volviendo` mientras se devuelven sus modelos.
    public let estado: String

    public var esperando: Bool { estado == "esperando" }
    public var terminado: Bool { estado == "desinstalado" }
}

/// Un modelo que usa hoy el motor y con cuál seguiría. Sin `motorDespues` se queda sin ninguno.
public struct ModeloAlDesinstalar: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    @Tolerante public var nombre: String?
    @Tolerante public var motorDespues: String?
    @Tolerante public var nombreMotorDespues: String?

    enum CodingKeys: String, CodingKey {
        case id, nombre
        case motorDespues = "motor_despues"
        case nombreMotorDespues = "nombre_motor_despues"
    }
}

/// `motor-desinstalar <id> --json`, `motor-desinstalar --json-stdin` y `motor-desinstalar cancelar <id> --json`.
public struct RespuestaDesinstalarMotor: Codable, Sendable, Equatable {
    public let versionContrato: VersionContrato
    public let motor: String
    /// `preparado`, `esperando`, `desinstalado`, `cancelado` o `error`.
    public let estado: String
    public let error: ErrorContrato
    @Tolerante public var nombre: String?
    @Tolerante public var version: String?
    @Tolerante public var bytes: Int64?
    /// Lo que de verdad se ganó, medido en el disco antes y después.
    @Tolerante public var liberados: Int64?
    @Tolerante public var modelos: [ModeloAlDesinstalar]?
    /// Lo que ningún otro motor instalado sabe hacer, ya en palabras.
    @Tolerante public var dejaDePoderse: [String]?
    /// Carpetas suyas que no puso Brida y no se tocan.
    @Tolerante public var seQueda: [String]?
    @Tolerante public var enUso: Bool?
    /// Segundos desde 1970; ausente si no consta ningún uso.
    @Tolerante public var ultimoUso: Double?
    @Tolerante public var confirmacion: DatosConfirmacionHuella?

    enum CodingKeys: String, CodingKey {
        case motor, estado, error, nombre, version, bytes, liberados, modelos, confirmacion
        case versionContrato = "version_contrato"
        case dejaDePoderse = "deja_de_poderse"
        case seQueda = "se_queda"
        case enUso = "en_uso"
        case ultimoUso = "ultimo_uso"
    }
}

/// Cuerpo de `motor-desinstalar --json-stdin`.
public struct EntradaDesinstalarMotor: Encodable, Sendable, Equatable {
    public let versionContrato = 1
    public let motor: String
    public let confirmacion: DatosConfirmacionHuella

    enum CodingKeys: String, CodingKey {
        case motor, confirmacion
        case versionContrato = "version_contrato"
    }
}

/// Lo que un modelo tiene guardado en disco para no releer una conversación entera.
public struct ConversacionesDeModelo: Codable, Sendable, Equatable, Identifiable {
    public let ruta: String
    public let motor: String
    @Tolerante public var nombreMotor: String?
    /// Ausente si el motor guarda las de todos sus modelos juntas.
    @Tolerante public var modelo: String?
    @Tolerante public var nombre: String?
    public let bytes: Int64
    /// Su parte del límite total, en GiB.
    @Tolerante public var limiteGiB: Double?
    /// La fijó la persona en los ajustes del modelo: Brida no la cambia.
    @Tolerante public var fijado: Bool?
    /// De un modelo que ya no está.
    @Tolerante public var sinModelo: Bool?
    /// De otra versión del motor o de otro motor: ya no la lee nadie y Brida la quita sola.
    @Tolerante public var huerfana: Bool?
    /// Nadie sabe de qué programa son: no cuentan en el límite y solo las quita la persona.
    @Tolerante public var ajena: Bool?
    @Tolerante public var enMarcha: Bool?
    /// Se vaciará sola en cuanto el modelo se apague.
    @Tolerante public var porVaciar: Bool?

    public var id: String { ruta }

    enum CodingKeys: String, CodingKey {
        case ruta, motor, modelo, nombre, bytes, fijado, huerfana, ajena
        case nombreMotor = "nombre_motor"
        case limiteGiB = "limite_gib"
        case sinModelo = "sin_modelo"
        case enMarcha = "en_marcha"
        case porVaciar = "por_vaciar"
    }
}

public struct DiscoConversaciones: Codable, Sendable, Equatable {
    public let bytes: Int64
    public let libre: Int64
}

/// `conversaciones --json` y `conversaciones limite <auto|GiB> --json`.
public struct RespuestaConversaciones: Codable, Sendable, Equatable {
    public let versionContrato: VersionContrato
    public let estado: String
    public let error: ErrorContrato
    @Tolerante public var limiteGiB: Double?
    /// `true` si el límite lo calcula Brida según el disco.
    @Tolerante public var automatico: Bool?
    @Tolerante public var bytes: Int64?
    @Tolerante public var disco: DiscoConversaciones?
    @Tolerante public var conversaciones: [ConversacionesDeModelo]?

    enum CodingKeys: String, CodingKey {
        case estado, error, automatico, bytes, disco, conversaciones
        case versionContrato = "version_contrato"
        case limiteGiB = "limite_gib"
    }
}

/// Un programa que mantiene abiertos archivos ya borrados: su espacio no vuelve hasta que los suelte.
public struct ProgramaQueRetiene: Codable, Sendable, Equatable, Identifiable {
    public let programa: String
    public let pid: Int
    public let bytes: Int64
    @Tolerante public var modelo: String?
    @Tolerante public var nombreModelo: String?
    @Tolerante public var queHacer: String?

    public var id: Int { pid }

    enum CodingKeys: String, CodingKey {
        case programa, pid, bytes, modelo
        case nombreModelo = "nombre_modelo"
        case queHacer = "que_hacer"
    }
}

/// `espacio-retenido --json`. Con `avisar`, falta por explicar bastante espacio como para contarlo.
public struct RespuestaEspacioRetenido: Codable, Sendable, Equatable {
    public let versionContrato: VersionContrato
    public let estado: String
    public let error: ErrorContrato
    public let bytes: Int64
    public let avisar: Bool
    public let programas: [ProgramaQueRetiene]

    enum CodingKeys: String, CodingKey {
        case estado, error, bytes, avisar, programas
        case versionContrato = "version_contrato"
    }
}
