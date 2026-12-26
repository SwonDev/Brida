//
//  OrdenCopia.swift — lo que la app puede pedir de una copia y de la salida a internet de su tarea
//

import Foundation

public enum OrdenCopia: Sendable, Equatable {
    /// La copia con sus guardados. Una sola se lee al momento; la lista mide lo que ocupa cada una.
    case ficha(String)
    /// Todas, con lo que ocupan.
    case listar
    /// Borra una descartada y sus guardados. No se puede deshacer.
    case borrar(String)
    /// Quita lo que lleva 30 días descartado o en la carpeta de la persona.
    case limpiar
    /// Lo que ha pasado con todas, para Actividad.
    case sucesos
    /// Qué pasaría al llevar cada una de las de esa carpeta, sin hacerlo.
    case comprobar(carpeta: String)

    var argumentos: [String] {
        switch self {
        case .ficha(let id): ["copia", "ficha", id]
        case .listar: ["copia", "listar"]
        case .borrar(let id): ["copia", "borrar", id, "--confirmado"]
        case .limpiar: ["copia", "limpiar"]
        case .sucesos: ["copia", "sucesos"]
        case .comprobar(let carpeta): ["copia", "comprobar", "--carpeta", carpeta]
        }
    }

    var copia: String? {
        switch self {
        case .ficha(let id), .borrar(let id): id
        case .listar, .limpiar, .sucesos, .comprobar: nil
        }
    }

    var bienEscrita: Bool { if case .comprobar(let carpeta) = self { carpeta.hasPrefix("/") } else { true } }
}

/// A qué sitios puede salir una tarea.
public enum OrdenInternet: Sendable, Equatable {
    case ver(copia: String)
    case contestar(copia: String, destino: String, permitir: Bool, todoElProyecto: Bool)

    var argumentos: [String] {
        switch self {
        case .ver(let copia): ["internet", "ver", copia]
        case let .contestar(copia, destino, permitir, todoElProyecto):
            ["internet", permitir ? "permitir" : "negar", copia, destino] + (todoElProyecto ? ["--proyecto"] : [])
        }
    }

    var copia: String {
        switch self {
        case .ver(let copia), .contestar(let copia, _, _, _): copia
        }
    }

    /// El destino lo ha escrito un programa: solo puede ser un nombre de internet o una dirección, con su puerto.
    var bienEscrita: Bool {
        guard case .contestar(_, let destino, _, _) = self else { return true }
        return !destino.isEmpty && !destino.hasPrefix("-")
            && destino.unicodeScalars.allSatisfy { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || ".-:[]".unicodeScalars.contains($0)) }
    }
}

/// Lo que ha pedido una tarea de internet y lo que se le ha contestado.
public struct InternetTarea: Decodable, Sendable, Equatable {
    public struct Pregunta: Decodable, Sendable, Equatable, Identifiable {
        public let destino: String
        /// `esperando`, o `sin_respuesta` si se acabó el plazo.
        public let estado: String
        public let vence: Date
        public var id: String { destino }
        public var espera: Bool { estado == "esperando" }

        enum CodingKeys: CodingKey { case destino, estado, vence }

        public init(destino: String, estado: String = "esperando", vence: Date) {
            self.destino = destino
            self.estado = estado
            self.vence = vence
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.init(destino: try c.decode(String.self, forKey: .destino), estado: try c.decode(String.self, forKey: .estado),
                      vence: Date(timeIntervalSince1970: try c.decode(Double.self, forKey: .vence)))
        }
    }

    public struct Contestado: Decodable, Sendable, Equatable {
        public let permitidos: [String]
        public let negados: [String]

        public init(permitidos: [String] = [], negados: [String] = []) {
            self.permitidos = permitidos
            self.negados = negados
        }
    }

    public let preguntas: [Pregunta]
    public let tarea: Contestado
    public let proyecto: Contestado

    /// Puede salir a estos sitios.
    public var permitidos: [String] { (tarea.permitidos + proyecto.permitidos.filter { !tarea.permitidos.contains($0) }).filter { !tarea.negados.contains($0) } }

    public init(preguntas: [Pregunta] = [], tarea: Contestado = Contestado(), proyecto: Contestado = Contestado()) {
        self.preguntas = preguntas
        self.tarea = tarea
        self.proyecto = proyecto
    }
}

/// Las copias que hay en este Mac y lo que ocupan.
public struct CopiasEnDisco: Decodable, Sendable, Equatable {
    public struct Una: Decodable, Sendable, Equatable, Identifiable {
        public let id: String
        public let titulo: String
        public let estado: String
        public let carpeta: String
        public let ocupa: Int64
        public let enUso: Bool
        public let descartada: Date?

        public var activa: Bool { estado == "activa" }

        enum CodingKeys: String, CodingKey {
            case id, titulo, estado, carpeta, ocupa, descartada
            case enUso = "en_uso"
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id)
            titulo = try c.decodeIfPresent(String.self, forKey: .titulo) ?? ""
            estado = try c.decode(String.self, forKey: .estado)
            carpeta = try c.decode(String.self, forKey: .carpeta)
            ocupa = try c.decodeIfPresent(Int64.self, forKey: .ocupa) ?? 0
            enUso = try c.decodeIfPresent(Bool.self, forKey: .enUso) ?? false
            descartada = try c.decodeIfPresent(Double.self, forKey: .descartada).map { Date(timeIntervalSince1970: $0) }
        }
    }

    /// Los guardados de todas las copias de una carpeta, que se comparten.
    public struct Almacen: Decodable, Sendable, Equatable {
        public let carpeta: String
        public let ocupa: Int64
    }

    public let copias: [Una]
    public let almacenes: [Almacen]

    public var ocupa: Int64 { copias.reduce(0) { $0 + $1.ocupa } + almacenes.reduce(0) { $0 + $1.ocupa } }
}

/// Algo que ha pasado con la copia de una tarea.
public struct SucesoCopia: Decodable, Sendable, Equatable {
    /// `llevada`, `descartada` o `internet`.
    public let que: String
    public let cuando: Date
    public let copia: String
    public let titulo: String
    public let carpeta: String
    /// De una que se llevó: se deshizo después.
    public let deshecha: Bool
    /// De internet: a dónde, qué se contestó (`permitidos`, `negados` o `sin_respuesta`) y si vale para todo el proyecto.
    public let destino: String?
    public let respuesta: String?
    public let ambito: String?

    enum CodingKeys: CodingKey { case que, cuando, copia, titulo, carpeta, deshecha, destino, respuesta, ambito }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        que = try c.decode(String.self, forKey: .que)
        cuando = Date(timeIntervalSince1970: try c.decode(Double.self, forKey: .cuando))
        copia = try c.decode(String.self, forKey: .copia)
        titulo = try c.decode(String.self, forKey: .titulo)
        carpeta = try c.decode(String.self, forKey: .carpeta)
        deshecha = try c.decodeIfPresent(Bool.self, forKey: .deshecha) ?? false
        destino = try c.decodeIfPresent(String.self, forKey: .destino)
        respuesta = try c.decodeIfPresent(String.self, forKey: .respuesta)
        ambito = try c.decodeIfPresent(String.self, forKey: .ambito)
    }
}

extension AgentesCliente {
    private struct ConFicha: Decodable, Sendable { let copia: CopiaTrabajo }
    private struct Sucesos: Decodable, Sendable { let sucesos: [SucesoCopia] }
    private struct Hecho: Decodable, Sendable {}

    public func copia(_ id: String) async throws -> CopiaTrabajo {
        let hecho: ConFicha = try await pedir(.copia(.ficha(id)))
        return hecho.copia
    }

    public func copiasEnDisco() async throws -> CopiasEnDisco { try await pedir(.copia(.listar)) }

    public func borrarCopia(_ id: String) async throws { let _: Hecho = try await pedir(.copia(.borrar(id))) }

    public func limpiarCopias() async throws { let _: Hecho = try await pedir(.copia(.limpiar)) }

    public func sucesosDeCopias() async throws -> [SucesoCopia] {
        let hecho: Sucesos = try await pedir(.copia(.sucesos))
        return hecho.sucesos
    }

    /// Por copia. De la que no se ha podido saber no se dice nada.
    public func comprobarCopias(carpeta: String) async throws -> [String: PruebaLlevar] {
        let hecho: Comprobadas = try await pedir(.copia(.comprobar(carpeta: carpeta)))
        return Dictionary(hecho.copias.compactMap { una in una.prueba.map { (una.id, $0) } }) { primera, _ in primera }
    }

    private struct Comprobadas: Decodable, Sendable {
        struct Una: Decodable, Sendable {
            let id: String
            let prueba: PruebaLlevar?

            enum CodingKeys: CodingKey { case id }

            init(from decoder: Decoder) throws {
                id = try decoder.container(keyedBy: CodingKeys.self).decode(String.self, forKey: .id)
                do { prueba = try PruebaLlevar(from: decoder) } catch { prueba = nil }
            }
        }

        let copias: [Una]
    }

    public func internet(copia: String) async throws -> InternetTarea { try await pedir(.internet(.ver(copia: copia))) }

    public func contestarInternet(copia: String, destino: String, permitir: Bool, todoElProyecto: Bool) async throws {
        let _: Hecho = try await pedir(.internet(.contestar(copia: copia, destino: destino, permitir: permitir, todoElProyecto: todoElProyecto)))
    }
}
