//
//  PuestaEnMarcha.swift — contrato de `modelos-control autoaprovision plan|confirmar|estado|continuar|parar`
//

import Foundation

/// Lo que Brida puede hacer en este Mac, en el orden en que se instala.
public enum CapacidadBrida: String, Codable, Sendable, CaseIterable, Identifiable {
    case chat, vlm, imagen, video, tts, clonacion, stt, musica
    case tresD = "3d"
    case embeddings

    public var id: String { rawValue }
}

/// Qué falta para lo elegido, cuánto baja y ocupa y qué licencias hay que aceptar. Pedirlo no descarga nada.
public struct PlanPuestaEnMarcha: Decodable, Sendable, Equatable {
    public enum Situacion: String, Decodable, Sendable {
        case lista
        case porInstalar = "por_instalar"
        case noCabe = "no_cabe"
        case licenciaRechazada = "licencia_rechazada"
        /// La licencia del único modelo que cabe excluye la región leída del sistema.
        case noPermitidaEnRegion = "no_permitida_en_region"
    }

    /// El modelo más capaz que cabe o el que menos ocupa.
    public enum Preferencia: String, Decodable, Sendable {
        case capaz, ligera
    }

    public struct Opcion: Decodable, Sendable, Equatable {
        public let id: Preferencia
        public let modelo: String
        public let bytes: Int64
        public let elegida: Bool
    }

    public struct Capacidad: Decodable, Sendable, Equatable {
        public let id: CapacidadBrida
        public let modelo: String?
        public let estado: Situacion
        public let memoriaMinimaGiB: Double?
        /// Vacía si para este uso solo hay un modelo que quepa.
        public let opciones: [Opcion]

        private enum CodingKeys: String, CodingKey {
            case id, modelo, estado, opciones
            case memoriaMinimaGiB = "memoria_minima_gib"
        }
    }

    public struct Motor: Decodable, Sendable, Equatable {
        public let id: String
        public let nombre: String
        public let descargaBytes: Int64

        private enum CodingKeys: String, CodingKey {
            case id, nombre
            case descargaBytes = "descarga_bytes"
        }
    }

    public struct Modelo: Decodable, Sendable, Equatable, Identifiable {
        public let id: String
        public let nombre: String
        public let bytes: Int64
        public let faltaBytes: Int64
        public let reutilizadoBytes: Int64
        public let licencia: LicenciaModelo

        private enum CodingKeys: String, CodingKey {
            case id, nombre, bytes, licencia
            case faltaBytes = "falta_bytes"
            case reutilizadoBytes = "reutilizado_bytes"
        }
    }

    public struct LicenciaModelo: Decodable, Sendable, Equatable {
        public let nombre: String
        public let url: URL
        /// Aviso cuando la licencia restringe por territorio y la región de este Mac no se pudo leer.
        public let aviso: String?
    }

    /// Una licencia que exige el sí de la persona, con los modelos que la necesitan.
    public struct Licencia: Decodable, Sendable, Equatable, Identifiable {
        public let id: String
        public let nombre: String
        public let url: URL
        public let condicion: String
        public let modelos: [String]
        public let aceptada: Bool
    }

    public let error: ErrorContrato
    public let pendiente: Bool
    public let capacidades: [Capacidad]
    public let motores: [Motor]
    public let modelos: [Modelo]
    public let licencias: [Licencia]
    public let descargaBytes: Int64
    public let ocupaBytes: Int64
    public let disponibleBytes: Int64?
    /// Lo que hay que liberar para que quepa, contando el sitio que se deja libre para macOS.
    public let faltanBytes: Int64
    public let cabe: Bool
    /// `espacio` o `almacenamiento` cuando no cabe.
    public let motivo: String?
    /// La carpeta de este Mac que se crea con el sí, si la persona aún no ha elegido dónde guardar los modelos.
    public let bibliotecaPorCrear: String?
    public let huella: String

    private enum CodingKeys: String, CodingKey {
        case bibliotecaPorCrear = "biblioteca_por_crear"
        case error, estado, capacidades, motores, modelos, licencias, cabe, motivo, huella
        case descargaBytes = "descarga_bytes"
        case ocupaBytes = "ocupa_bytes"
        case disponibleBytes = "disponible_bytes"
        case faltanBytes = "faltan_bytes"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        error = try c.decode(ErrorContrato.self, forKey: .error)
        pendiente = try c.decode(String.self, forKey: .estado) == "pendiente"
        capacidades = try c.decode([Capacidad].self, forKey: .capacidades)
        motores = try c.decode([Motor].self, forKey: .motores)
        modelos = try c.decode([Modelo].self, forKey: .modelos)
        licencias = try c.decode([Licencia].self, forKey: .licencias)
        descargaBytes = try c.decode(Int64.self, forKey: .descargaBytes)
        ocupaBytes = try c.decode(Int64.self, forKey: .ocupaBytes)
        disponibleBytes = try c.decodeIfPresent(Int64.self, forKey: .disponibleBytes)
        faltanBytes = try c.decode(Int64.self, forKey: .faltanBytes)
        cabe = try c.decode(Bool.self, forKey: .cabe)
        bibliotecaPorCrear = try c.decodeIfPresent(String.self, forKey: .bibliotecaPorCrear)
        motivo = try c.decodeIfPresent(String.self, forKey: .motivo)
        huella = try c.decode(String.self, forKey: .huella)
    }
}

/// Cómo va lo que la persona aceptó.
public struct EstadoPuestaEnMarcha: Decodable, Sendable, Equatable {
    public enum Situacion: String, Decodable, Sendable {
        case sinPlan = "sin_plan"
        case enMarcha = "en_marcha"
        case pendiente
        case requiereConfirmacion = "requiere_confirmacion"
        case terminado
    }

    /// Fase de una capacidad, ya agrupada para enseñarla.
    public enum Fase: Sendable, Equatable {
        case enCola, motor, descarga, preparacion, prueba, lista
        case detenida(motivo: String)

        init(estado: String, motivo: String?) {
            self = switch estado {
            case "planificada": .enCola
            case "instalando": .motor
            case "descargando": .descarga
            case "configurando", "promoviendo": .preparacion
            case "smoke": .prueba
            case "lista": .lista
            default: .detenida(motivo: motivo ?? estado)
            }
        }

        public var detenida: Bool { if case .detenida = self { true } else { false } }
    }

    /// Lo que salió de la primera prueba: un archivo de la biblioteca o un texto.
    public struct Resultado: Decodable, Sendable, Equatable {
        public let tipo: String
        public let ruta: String?
        public let texto: String?
        public let prompt: String?
        /// La generación de la que salió, para abrirla en la Galería.
        public let jobId: String?
        /// El modelo que contestó, para seguir la conversación con él.
        public let modelo: String?

        private enum CodingKeys: String, CodingKey {
            case tipo, ruta, texto, prompt, modelo
            case jobId = "job_id"
        }
    }

    /// La memoria que falta ahora mismo; sin cifras cuando el Mac va justo sin que una sola cuenta lo explique.
    public struct Memoria: Decodable, Sendable, Equatable {
        public let necesitaGiB: Double?
        public let hayGiB: Double?

        private enum CodingKeys: String, CodingKey {
            case necesitaGiB = "necesita_gib"
            case hayGiB = "hay_gib"
        }
    }

    /// El modelo que daría mejores resultados que el ligero que ya funciona.
    public struct MasCapaz: Decodable, Sendable, Equatable {
        public let modelo: String
        public let repo: String
        public let revision: String
        public let bytes: Int64
    }

    public struct Capacidad: Decodable, Sendable, Equatable {
        public let id: CapacidadBrida
        public let modelo: String?
        public let motor: String?
        public let fase: Fase
        public let detalle: String?
        /// Solo si se detuvo por falta de memoria.
        public let memoria: Memoria?
        /// Las descargas que la persona dejó en pausa y la detienen.
        public let enPausa: [String]
        public let hechosBytes: Int64
        public let totalBytes: Int64
        public let resultado: Resultado?
        /// Solo si se detuvo por falta de sitio: lo que hay que liberar ahora, 0 si ya cabe. `nil`, si no se sabe.
        public let faltanBytes: Int64?
        /// Lo que se quedó a medio descargar y se borra al descartarla.
        public let aMediasBytes: Int64
        /// Lo que bajó entero de un modelo que no llegó a terminar: al descartarla se queda en el disco.
        public let enterosBytes: Int64
        /// Solo si ya se conversa con el modelo ligero y hay otro mejor que cabe en este Mac.
        public let masCapaz: MasCapaz?

        private enum CodingKeys: String, CodingKey {
            case id, modelo, motor, estado, motivo, detalle, memoria, resultado
            case faltanBytes = "faltan_bytes"
            case aMediasBytes = "a_medias_bytes"
            case enterosBytes = "enteros_bytes"
            case masCapaz = "mas_capaz"
            case enPausa = "en_pausa"
            case hechosBytes = "hechos_bytes"
            case totalBytes = "total_bytes"
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(CapacidadBrida.self, forKey: .id)
            modelo = try c.decodeIfPresent(String.self, forKey: .modelo)
            motor = try c.decodeIfPresent(String.self, forKey: .motor)
            fase = Fase(estado: try c.decode(String.self, forKey: .estado),
                        motivo: try c.decodeIfPresent(String.self, forKey: .motivo))
            detalle = try c.decodeIfPresent(String.self, forKey: .detalle)
            memoria = try c.decodeIfPresent(Memoria.self, forKey: .memoria)
            enPausa = try c.decode([String].self, forKey: .enPausa)
            hechosBytes = try c.decode(Int64.self, forKey: .hechosBytes)
            totalBytes = try c.decode(Int64.self, forKey: .totalBytes)
            resultado = try c.decodeIfPresent(Resultado.self, forKey: .resultado)
            faltanBytes = try c.decodeIfPresent(Int64.self, forKey: .faltanBytes)
            aMediasBytes = try c.decodeIfPresent(Int64.self, forKey: .aMediasBytes) ?? 0
            enterosBytes = try c.decodeIfPresent(Int64.self, forKey: .enterosBytes) ?? 0
            masCapaz = try c.decodeIfPresent(MasCapaz.self, forKey: .masCapaz)
        }
    }

    public let error: ErrorContrato
    public let estado: Situacion
    public let capacidades: [Capacidad]
    /// Avance de todo lo aceptado, por bytes de modelo; `nil` si no hay nada que medir.
    public var fraccion: Double? {
        let total = capacidades.reduce(0) { $0 + $1.totalBytes }
        guard total > 0 else { return nil }
        return Double(capacidades.reduce(0) { $0 + $1.hechosBytes }) / Double(total)
    }
}

/// El sí de la persona a un plan: lo que eligió, en qué prefiere un modelo ligero, las licencias que aceptó y las que no quiere.
public struct ConfirmacionPuestaEnMarcha: Encodable, Sendable, Equatable {
    private struct Firmada: Encodable, Equatable {
        let confirmado = true
        let huella: String
        let firma: DatosFirmaBrida
    }

    private let versionContrato = 1
    private let capacidades: [CapacidadBrida]
    private let rechazadas: [String]
    private let ligeras: [CapacidadBrida]
    private let licencias: [String]
    private let confirmacion: Firmada

    public init(capacidades: [CapacidadBrida], rechazadas: [String], ligeras: [CapacidadBrida] = [], licencias: [String],
                huella: String, firma: DatosFirmaBrida) {
        self.capacidades = capacidades
        self.rechazadas = rechazadas
        self.ligeras = ligeras
        self.licencias = licencias
        confirmacion = Firmada(huella: huella, firma: firma)
    }

    private enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato"
        case capacidades, rechazadas, ligeras, licencias, confirmacion
    }
}
