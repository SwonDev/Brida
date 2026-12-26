//
//  EnlaceTrabajar.swift — brida://trabajar: pedir desde fuera de la ventana que se abra «Trabajar»
//
//  Lo usan la barra de menús, el Asistente, los avisos y Atajos. Solo deja la petición escrita: qué se hace, y con qué
//  permiso, lo decide la persona en la pantalla.
//

import Foundation

public enum EnlaceTrabajar {
    public static let host = "trabajar"
    /// Una conversación: la que está abierta o una de antes.
    public static let sesion = "sesion"
    public static let modelo = "modelo"
    public static let carpeta = "carpeta"
    public static let encargo = "encargo"

    public static func url(modelo: String? = nil, carpeta: URL? = nil, encargo: String = "") -> URL? {
        url([(Self.modelo, modelo), (Self.carpeta, carpeta?.path), (Self.encargo, encargo.isEmpty ? nil : encargo)])
    }

    /// En el sitio de una conversación, el conjunto de las tareas.
    public static let tareas = "tareas"

    public static func urlTareas() -> URL? { url([(sesion, tareas)]) }

    public static func url(sesion id: UUID) -> URL? { url([(sesion, id.uuidString.lowercased())]) }

    /// Todo lo que no sea una letra o una cifra va codificado: el analizador no interpreta nada más.
    private static func url(_ datos: [(String, String?)]) -> URL? {
        let pares = datos.compactMap { nombre, valor in
            valor?.addingPercentEncoding(withAllowedCharacters: .alphanumerics).map { "\(nombre)=\($0)" }
        }
        return URL(string: "brida://\(host)" + (pares.isEmpty ? "" : "?" + pares.joined(separator: "&")))
    }
}
