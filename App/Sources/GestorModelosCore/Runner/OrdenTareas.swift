//
//  OrdenTareas.swift — lo que la app puede pedir de las tareas
//

import Foundation

/// Lo que se cuenta de la sesión de una tarea al ponerlas al día.
public struct SesionDeTarea: Encodable, Sendable, Equatable {
    public enum Senal: String, Encodable, Sendable {
        case libre, trabajando, terminado, error
        case esperaPermiso = "espera_permiso"
        case esperaPregunta = "espera_pregunta"
        case esperaCuenta = "espera_cuenta"
    }

    public let viva: Bool
    public let senal: Senal?

    public init(viva: Bool, senal: Senal?) {
        self.viva = viva
        self.senal = senal
    }
}

/// Una tarea por crear. El encargo va por la entrada estándar: en los argumentos lo vería cualquier programa del Mac.
public struct TareaNueva: Encodable, Sendable, Equatable {
    public var carpeta: String
    public var encargo: String
    /// Vacío si la hace un programa con la cuenta de la persona.
    public var modelo: String
    public var programa: ProgramaTrabajo
    public var titulo: String?
    public var tras: [UUID] = []
    public var minutos: Int?
    public var tokens: Int?
    /// Que lea también las instrucciones que la persona tiene escritas para OMP.
    public var instrucciones = false
    /// Empieza desde la copia acabada de la de `tras`, sin esperar a que esté en la carpeta.
    public var seguirSola = false
    /// Si se comprueba al acabar. Sin decirlo, lo que valga para esa carpeta.
    public var conRepaso: Bool?
    /// El modelo que la repasa. Sin decirlo, lo elige Brida.
    public var repasa: String?

    enum CodingKeys: String, CodingKey {
        case carpeta, encargo, modelo, programa, titulo, tras, minutos, tokens, instrucciones, repasa
        case seguirSola = "seguir_sola"
        case conRepaso = "con_repaso"
    }

    public init(carpeta: String, encargo: String, modelo: String, programa: ProgramaTrabajo = .omp) {
        self.carpeta = carpeta
        self.encargo = encargo
        self.modelo = programa.esDeCuenta ? "" : modelo
        self.programa = programa
    }
}

/// Lo que la persona escribe junto a unas líneas al revisar.
public struct ComentarioArreglo: Encodable, Sendable, Equatable {
    /// El mismo cada vez que se mande: uno que ya se mandó no se repite.
    public let id: UUID
    public let archivo: String
    public let linea: Int?
    public let hasta: Int?
    /// Lo que decían esas líneas.
    public let cita: String?
    public let texto: String

    public init(id: UUID, archivo: String, linea: Int? = nil, hasta: Int? = nil, cita: String? = nil, texto: String) {
        self.id = id
        self.archivo = archivo
        self.linea = linea
        self.hasta = hasta
        self.cita = cita
        self.texto = texto
    }
}

public enum OrdenTareas: Sendable, Equatable {
    /// Lo que se hace con una tarea y no lleva más datos.
    public enum Gesto: String, Sendable {
        case parar, seguir, confirmar, recuperar, deshacer, preparar
        /// Comprobarla ahora, aunque ya se hiciera.
        case repasar
        /// Traerle lo que ha cambiado en la carpeta para que el agente una lo que choca. Vale con su programa abierto.
        case resolver
        /// Da el paso de la comprobación en el que está. Puede tardar.
        case repaso
    }

    case ver
    case verUna(UUID)
    case crear(TareaNueva)
    /// Todas las de un plan que la persona ha aceptado, o ninguna.
    case crearVarias(PlanReparto, comun: TareaNueva)
    /// Pide a un modelo que parta un encargo. No crea nada.
    case repartir(carpeta: String, encargo: String, modelo: String)
    case prever(carpeta: String, modelo: String, programa: ProgramaTrabajo = .omp)
    case conciliar([UUID: SesionDeTarea])
    case gesto(Gesto, UUID)
    /// Delante de otra o, sin ella, la última.
    case mover(UUID, antes: UUID?)
    case tras(UUID, [UUID], sola: Bool = false)
    /// A un guardado. Vale con su programa abierto: se cierra antes, y queda parada.
    case volver(UUID, guardado: Int)
    case contestar(UUID, pregunta: Int, respuesta: String)
    case arreglos(UUID, texto: String, comentarios: [ComentarioArreglo])
    case verProyecto(carpeta: String)
    /// `pruebas` nil quita la orden de la persona: vuelve a usarse la del proyecto.
    case ponerProyecto(carpeta: String, pruebas: String?, conRepaso: Bool)
    case modelo(UUID, String)
    /// Que siga con otro programa. `modelo`, solo para OMP.
    case programa(UUID, ProgramaTrabajo, modelo: String)
    case topes(UUID, minutos: Int?, tokens: Int?)
    /// Solo si la copia sigue como en la foto que ha visto la persona.
    case llevar(UUID, foto: String)
    case descartar(UUID, confirmado: Bool)
    /// Quita de la lista tareas acabadas, sin borrar nada. Con `confirmado`, aunque su copia tenga algo sin llevar.
    case quitar([UUID], confirmado: Bool)
    /// Las devuelve a la lista como estaban.
    case devolver([UUID])
    case caben([String])

    var argumentos: [String] {
        func id(_ uuid: UUID) -> String { uuid.uuidString.lowercased() }
        return switch self {
        case .ver: ["tareas", "ver"]
        case let .verUna(tarea): ["tareas", "ver", id(tarea)]
        case .crear: ["tareas", "crear", "--json-stdin"]
        case .crearVarias: ["tareas", "crear-varias", "--json-stdin"]
        case .repartir: ["tareas", "repartir", "--json-stdin"]
        case .prever: ["tareas", "prever", "--json-stdin"]
        case .conciliar: ["tareas", "conciliar", "--json-stdin"]
        case let .gesto(gesto, tarea): ["tareas", gesto.rawValue, id(tarea)]
        case let .mover(tarea, antes): ["tareas", "mover", id(tarea)] + (antes.map { ["--antes", id($0)] } ?? [])
        case let .tras(tarea, otras, sola): ["tareas", "tras", id(tarea)] + otras.map(id) + (sola ? ["--sola"] : [])
        case let .volver(tarea, guardado): ["tareas", "volver", id(tarea), String(guardado)]
        case let .contestar(tarea, _, _): ["tareas", "contestar", id(tarea), "--json-stdin"]
        case let .arreglos(tarea, _, _): ["tareas", "arreglos", id(tarea), "--json-stdin"]
        case .verProyecto: ["tareas", "proyecto", "ver", "--json-stdin"]
        case .ponerProyecto: ["tareas", "proyecto", "poner", "--json-stdin"]
        case let .modelo(tarea, modelo): ["tareas", "modelo", id(tarea), modelo]
        case let .programa(tarea, programa, modelo): ["tareas", "programa", id(tarea), programa.rawValue] + (programa.esDeCuenta ? [] : [modelo])
        case let .topes(tarea, minutos, tokens):
            ["tareas", "topes", id(tarea)] + (minutos.map { ["--minutos", String($0)] } ?? [])
                + (tokens.map { ["--tokens", String($0)] } ?? [])
        case let .llevar(tarea, foto): ["tareas", "llevar", id(tarea), "--esperada", foto]
        case let .descartar(tarea, confirmado): ["tareas", "descartar", id(tarea)] + (confirmado ? ["--confirmado"] : [])
        case let .quitar(tareas, confirmado): ["tareas", "quitar"] + tareas.map(id) + (confirmado ? ["--confirmado"] : [])
        case let .devolver(tareas): ["tareas", "devolver"] + tareas.map(id)
        case let .caben(modelos): ["caben"] + modelos
        }
    }

    /// Lo que va por la entrada estándar.
    var entrada: Data? {
        get throws {
            switch self {
            case let .crear(nueva): try JSONEncoder().encode(nueva)
            case let .crearVarias(plan, comun): try JSONEncoder().encode(Varias(comun: comun, tareas: plan.tareas))
            case let .repartir(carpeta, encargo, modelo): try JSONEncoder().encode(["carpeta": carpeta, "encargo": encargo, "modelo": modelo])
            case let .prever(carpeta, modelo, programa):
                try JSONEncoder().encode(["carpeta": carpeta, "modelo": programa.esDeCuenta ? "" : modelo, "programa": programa.rawValue])
            case let .conciliar(sesiones):
                try JSONEncoder().encode(["sesiones": Dictionary(uniqueKeysWithValues: sesiones.map { ($0.key.uuidString.lowercased(), $0.value) })])
            case let .contestar(_, pregunta, respuesta): try JSONEncoder().encode(Respuesta(pregunta: pregunta, respuesta: respuesta))
            case let .arreglos(_, texto, comentarios): try JSONEncoder().encode(Arreglos(texto: texto, comentarios: comentarios))
            case let .verProyecto(carpeta): try JSONEncoder().encode(["carpeta": carpeta])
            case let .ponerProyecto(carpeta, pruebas, conRepaso):
                try JSONEncoder().encode(Proyecto(carpeta: carpeta, pruebas: pruebas, con_repaso: conRepaso))
            default: nil
            }
        }
    }

    private struct Varias: Encodable { let comun: TareaNueva; let tareas: [PlanReparto.Parte] }
    private struct Respuesta: Encodable { let pregunta: Int; let respuesta: String }
    private struct Arreglos: Encodable { let texto: String; let comentarios: [ComentarioArreglo] }
    private struct Proyecto: Encodable {
        let carpeta: String
        let pruebas: String?
        let con_repaso: Bool

        enum CodingKeys: CodingKey { case carpeta, pruebas, con_repaso }

        /// Lo que falta se queda como estaba: para quitar la orden hay que mandar un `null`.
        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(carpeta, forKey: .carpeta)
            try c.encode(pruebas, forKey: .pruebas)
            try c.encode(con_repaso, forKey: .con_repaso)
        }
    }

    /// Un modelo no puede pasar por una opción. Lo demás son identificadores y cifras, que ya lo son por su tipo.
    var bienEscrita: Bool {
        let modelos: [String] = switch self {
        case let .modelo(_, modelo): [modelo]
        case let .programa(_, programa, modelo): programa.esDeCuenta ? [] : [modelo]
        case let .caben(modelos): modelos
        default: []
        }
        return modelos.allSatisfy { !$0.isEmpty && !$0.hasPrefix("-") && !$0.contains("\0") }
    }
}

extension AgentesCliente {
    public func tareas(_ orden: OrdenTareas) async throws -> ListaTareas { try await pedir(.tareas(orden)) }
    public func hacer(_ orden: OrdenTareas) async throws -> HechoTarea { try await pedir(.tareas(orden)) }

    public func prever(carpeta: String, modelo: String, programa: ProgramaTrabajo = .omp) async throws -> PrevisionTarea {
        try await pedir(.tareas(.prever(carpeta: carpeta, modelo: modelo, programa: programa)))
    }

    /// Sin modelos, los encendidos o, si no hay ninguno, el que usa Brida.
    public func caben(_ modelos: [String] = []) async throws -> CabidaTareas { try await pedir(.tareas(.caben(modelos))) }

    /// Tarda lo que tarde en copiarse la carpeta.
    public func preparar(_ tarea: UUID) async throws {
        let _: Preparada = try await pedir(.tareas(.gesto(.preparar, tarea)))
    }

    private struct Preparada: Decodable, Sendable { let copia: String }

    /// Tarda lo que tarden sus pruebas o quien la lee. Lo que salga queda en la tarea.
    public func darPasoDelRepaso(_ tarea: UUID) async throws {
        let _: Vacia = try await pedir(.tareas(.gesto(.repaso, tarea)))
    }

    private struct Vacia: Decodable, Sendable {}

    public func comprobacion(_ orden: OrdenTareas) async throws -> ComprobacionCarpeta { try await pedir(.tareas(orden)) }
}
