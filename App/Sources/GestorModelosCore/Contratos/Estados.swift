//
//  Estados.swift — estado observable de Asistente, búsqueda y Uso
//
//  Tipos de valor en el núcleo para que las vistas solo las proyecten. La
//  salida del asistente se conserva como propuesta no confiable: nunca se
//  usa para ejecutar nada sin la revisión y confirmación de la persona.
//

import Foundation

public struct EstadoAsistente: Sendable, Equatable {
    public enum Fase: Sendable, Equatable {
        case inactivo, consultando, proponiendo, listo, error(String)
    }

    public var fase: Fase = .inactivo
    public var entrada: String = ""
    public var tarea: TareaAsistencia = .muestreoFicha
    public var respuesta: RespuestaAsistencia?
    /// URL recibida por un evento externo: se conserva para que una acción
    /// explícita del usuario confirme su enrutado.
    public var entradaExternaPendiente = false
    public var plan: RespuestaPlan?
    public var guardia: RespuestaPreverMemoria?
    public var mensaje: String?

    // Autopiloto. El plan es efímero; la ejecución exige clic.
    public enum FaseAutopiloto: Sendable, Equatable {
        case inactivo, diagnosticando, preparando, listo, aplicando, enCurso, error(String)

        /// Hay un plan preparándose o aplicándose: otro lo taparía.
        public var trabajando: Bool { [.preparando, .aplicando, .enCurso].contains(self) }
    }

    public var faseAutopiloto: FaseAutopiloto = .inactivo
    public var modeloConversacion: String = ""
    public var herramienta: HerramientaAutopiloto = .diagnosticar
    public var objetivoAutopiloto: ObjetivoAutopiloto?
    public var diagnostico: RespuestaDiagnosticoAutopiloto?
    public var estadoAutopiloto: RespuestaEstadoAutopiloto?
    public var planAutopiloto: PlanAutopiloto?
    public var jobAutopiloto: String?
    public var progresoAutopiloto: RespuestaTrabajo?
    public var mensajeAutopiloto: String?
    public var confirmacionPlan = false
    public var herramientasUsadas = 0
    /// Adjuntos ya validados. Su contenido se lee al enviar la consulta.
    public var adjuntos: [AdjuntoAsistente] = []

    public init() {}
}

public struct EstadoBusqueda: Sendable, Equatable {
    public enum Fase: Sendable, Equatable {
        case inactivo, buscando, listo, error(String)
    }

    /// Lista cerrada que publica `busqueda_semantica`; la interfaz ofrece todos
    /// los ámbitos autorizados, sin inventar uno nuevo.
    public static let ambitos: [String] = [
        "catalogo", "inventario", "recomendaciones", "descargas", "actividad",
        "detectados", "fichas",
    ]

    public var fase: Fase = .inactivo
    public var consulta: String = ""
    public var ambitos: [String] = ["catalogo", "inventario", "recomendaciones"]
    public var limite: Int = 8
    /// Facetas que el usuario fija explícitamente; se suman a la consulta interpretada.
    public var filtros = FiltrosFacetas()
    public var respuesta: RespuestaBusquedaSemantica?
    public var mensaje: String?

    public init() {}

    /// Rechazo de validación (sin ámbitos, consulta demasiado larga): se
    /// explica el motivo y se retiran los resultados anteriores, que ya no
    /// responden a lo que hay escrito.
    public mutating func rechazar(_ motivo: String) {
        respuesta = nil
        mensaje = nil
        fase = .error(motivo)
    }
}

/// Modelo y motor propuestos por el backend, saneados para la sonda. El texto
/// del usuario nunca se interpreta como una orden ni como una ruta.
public struct ReferenciaSonda: Sendable, Equatable {
    public let modelo: String?
    public let motor: String?
    public let contexto: Int?

    public init(modelo: String?, motor: String?, contexto: Int?) {
        self.modelo = modelo
        self.motor = motor
        self.contexto = contexto
    }

    /// Un identificador seguro para `prever-memoria`: la última parte del
    /// repositorio, en minúsculas y con guiones en lugar de caracteres raros.
    public static func modelo(seguroDesde texto: String?) -> String? {
        guard let texto else { return nil }
        let ultima = texto.split(separator: "/").last.map(String.init) ?? texto
        var id = ultima.lowercased().map { caracter -> Character in
            (caracter.isLetter || caracter.isNumber || caracter == "-" || caracter == "_" || caracter == ".")
                ? caracter : "-"
        }
        while id.first == "-" || id.first == "." { id.removeFirst() }
        while id.last == "-" || id.last == "." { id.removeLast() }
        return id.isEmpty || id.count > 128 ? nil : String(id)
    }
}
