//
//  CatalogoHerramientasBrida.swift — herramientas del Asistente que la app nombra y valida
//
//  `herramientas-brida.json` se genera del catálogo de operaciones del backend con
//  `App/scripts/generar-catalogo-operaciones.py`: aquí no se declara ninguna herramienta a mano. La lista
//  que elige la persona viaja al entorno MCP de la sesión OMP como BRIDA_HERRAMIENTAS_PERSONA.
//

import Foundation
import OSLog

/// Una herramienta que la persona del Asistente puede permitir o no.
public struct HerramientaAsistente: Identifiable, Sendable, Equatable, Decodable {
    /// Nombre canónico en brida_mcp; además identifica a la herramienta.
    public var id: String { nombre }
    public let nombre: String
    /// Área del catálogo a la que pertenece: agrupa la lista de la persona.
    public let area: String
    /// Título breve en cada idioma de la app.
    let titulos: [String: String]
    /// Mínimo y máximo de cada argumento entero, los mismos que aplica el backend.
    let limites: [String: LimiteEntero]
    /// Las acciones del backend que esta herramienta puede pedir firmar.
    public let firma: [String]
    /// Si alguna de sus llamadas espera la decisión de la persona.
    public let pideAprobacion: Bool
    /// Solo la espera si lo preparado le quita algo a alguien, como apagar otro modelo.
    public let preguntaSegunElEfecto: Bool
    /// Mira y no cambia nada.
    public let soloConsulta: Bool
    /// Lo que devuelve puede haberlo escrito cualquiera.
    public let traeTextoDeFuera: Bool

    enum CodingKeys: String, CodingKey {
        case nombre, area, titulos, limites, firma
        case pideAprobacion = "pide_aprobacion"
        case preguntaSegunElEfecto = "pregunta_segun_el_efecto"
        case soloConsulta = "consulta"
        case traeTextoDeFuera = "de_fuera"
    }

    struct LimiteEntero: Sendable, Equatable, Decodable {
        let minimo: Int
        let maximo: Int
    }

    /// Título breve en el idioma activo.
    public var titulo: String { titulo(locale: IdiomaApp.localeActiva) }

    public func titulo(locale: Locale) -> String {
        titulos[IdiomaApp.codigoCatalogo(for: locale)] ?? titulos["es"] ?? nombre
    }

    /// Valores que admite un argumento entero; nil si la herramienta no lo limita.
    public func limite(de argumento: String) -> ClosedRange<Int>? {
        limites[argumento].map { $0.minimo...$0.maximo }
    }
}

/// Un grupo de herramientas con las que la persona puede contar.
public struct AreaHerramientasAsistente: Identifiable, Sendable, Equatable {
    public let id: String
    let titulos: [String: String]
    public let herramientas: [HerramientaAsistente]

    public var titulo: String { titulos[IdiomaApp.codigoCatalogo(for: IdiomaApp.localeActiva)] ?? titulos["es"] ?? id }
}

public enum CatalogoHerramientasBrida {
    /// Solo enseña al modelo las herramientas de un área: no hace nada por sí misma y nadie tiene que permitirla.
    private static let abrirArea = "abrir_area"

    struct Recurso: Decodable {
        struct Area: Decodable {
            let id: String
            let titulos: [String: String]
        }

        var areas: [Area] = []
        var herramientas: [HerramientaAsistente] = []
    }

    private static let leido = leer(url: Bundle.module.url(forResource: "herramientas-brida", withExtension: "json"))
    private static var recurso: Recurso { if case .success(let recurso) = leido { recurso } else { Recurso() } }

    public static var todas: [HerramientaAsistente] { recurso.herramientas }

    /// Si el catálogo se pudo leer. Si no, la app abre igual y el Asistente conversa sin herramientas.
    public static let seEntiende = comprobar(leido)

    static func comprobar(_ lectura: Result<Recurso, any Error>) -> Bool {
        guard case .failure(let error) = lectura else { return true }
        Logger(subsystem: IdentidadBrida.aplicacion, category: "asistente")
            .error("El catálogo de herramientas no se entiende: \(String(describing: error), privacy: .public)")
        return false
    }

    /// Las que elige la persona, por áreas y en el orden del catálogo.
    public static let elegibles: [AreaHerramientasAsistente] = recurso.areas.compactMap { area in
        let suyas = recurso.herramientas.filter { $0.area == area.id && $0.nombre != abrirArea }
        return suyas.isEmpty ? nil : AreaHerramientasAsistente(id: area.id, titulos: area.titulos, herramientas: suyas)
    }

    public static var nombres: [String] { todas.map(\.nombre) }

    /// Las que el Asistente usa por dentro para elegir otra: no son un paso de la persona.
    public static func esInterna(_ nombre: String) -> Bool {
        nombre == abrirArea
    }

    public static func herramienta(_ nombre: String) -> HerramientaAsistente? {
        todas.first { $0.nombre == nombre }
    }

    /// El recurso va dentro de la app. Si falta o no se entiende, la compilación está mal hecha, y aun así Brida tiene que abrirse.
    static func leer(url: URL?) -> Result<Recurso, any Error> {
        Result {
            guard let url else { throw CocoaError(.fileNoSuchFile) }
            return try JSONDecoder().decode(Recurso.self, from: Data(contentsOf: url))
        }
    }
}
