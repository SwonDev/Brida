//
//  InternetChatVLM.swift — qué se busca en Internet, cuándo se pregunta antes y qué le llega al modelo
//
//  Se busca antes de contestar, así que sirve con cualquier modelo. A la red sale solo lo que la persona
//  ha escrito en el mensaje; si la conversación tiene algo suyo dentro, ve el texto y decide antes.
//

import Foundation
import GestorModelosCore

/// Qué texto de la persona se manda al buscador.
enum ConsultaInternet {
    /// El mismo tope que `busqueda_web.py`.
    static let maximo = 400
    private static let palabrasSeguimiento = 6, letrasSeguimiento = 40

    /// La pregunta en una línea. Una muy corta («¿y su precio?») no se entiende sola: lleva delante la anterior.
    /// La pregunta actual va siempre entera; si hace falta recortar, se recorta la anterior.
    /// Nada si el mensaje no tiene texto, porque los archivos nunca se envían.
    static func texto(_ mensaje: String, anterior: String?) -> String? {
        let pregunta = enUnaLinea(mensaje)
        guard !pregunta.isEmpty else { return nil }
        guard pregunta.count <= maximo else { return String(pregunta.prefix(maximo)) }
        let corta = pregunta.split(separator: " ").count <= palabrasSeguimiento && pregunta.count <= letrasSeguimiento
        let previa = corta ? anterior.map(enUnaLinea) ?? "" : ""
        guard !previa.isEmpty else { return pregunta }
        let espacio = maximo - pregunta.count - 1
        guard espacio > 0 else { return pregunta }
        let recorte = String(previa.prefix(espacio)).trimmingCharacters(in: .whitespaces)
        return recorte.isEmpty ? pregunta : "\(recorte) \(pregunta)"
    }

    private static func enUnaLinea(_ texto: String) -> String {
        texto.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Un texto largo suele ser algo pegado (un correo, un contrato), no una pregunta.
    static func esLargo(_ mensaje: String) -> Bool { enUnaLinea(mensaje).count > maximo }
}

/// La búsqueda que espera a que la persona decida, con el texto exacto que saldría.
struct PreguntaInternetChatVLM: Equatable {
    let consulta: String
}

enum ContextoInternet {
    /// Los resultados como datos: van numerados para poder citarlos y nunca como instrucciones.
    static func bloque(consulta: String, fuentes: [FuenteInternet], hoy: Date = .now,
                       zona: TimeZone = .current) -> String {
        guard !fuentes.isEmpty else { return TextosZona02a.t("chat.internet.contexto.nada", consulta) }
        let dia = hoy.formatted(Date.ISO8601FormatStyle(timeZone: zona).year().month().day())
        let resultados = fuentes.enumerated().map { indice, fuente in
            let fecha = fuente.fecha.map { " · \(MarcasAjenas.quitar($0))" } ?? ""
            let marca = TextosZona02a.t("chat.internet.contexto.marca")
            return """
            [\(marca) \(indice + 1)] \(MarcasAjenas.quitar(fuente.titulo)) · \(fuente.sitio)\(fecha)
            \(MarcasAjenas.quitar(fuente.fragmento ?? ""))
            [/\(marca) \(indice + 1)]
            """
        }
        return ([TextosZona02a.t("chat.internet.contexto.cabecera", consulta, dia)] + resultados).joined(separator: "\n\n")
    }
}

/// Un texto ajeno no puede cerrar su propio bloque ni abrir otro, ni tampoco un turno del modelo.
nonisolated enum MarcasAjenas {
    static func quitar(_ texto: String) -> String {
        MarcasDeTurno.quitar(texto).replacing(
            /\[(?=\s*(?:\/\s*)?(?:documento adjunto|attached document|附加文档|resultado de Internet|web result|网页结果|publicación de X|X post|X 帖子))/
                .ignoresCase().matchingSemantics(.unicodeScalar), with: "(")
    }
}

/// Encender, apagar y buscar. En la app es el servicio de Brida; las pruebas ponen el suyo.
protocol BuscadorInternet: Sendable {
    func busquedaWeb(_ entrada: EntradaBusquedaWeb) async throws -> RespuestaBusquedaWeb
}

extension BackendCliente: BuscadorInternet {}
