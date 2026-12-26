//
//  DestinoAviso.swift — a dónde lleva un aviso del vigilante para resolverlo
//
//  El productor dice la acción si la conoce; si no, la clave dice de qué trata: un modelo, un motor o un disco. Lo que
//  no encaja en nada va a la lista de avisos, donde se le puede pedir el arreglo al Asistente. La barra y la app leen
//  esta misma tabla.
//

import Foundation

public enum DestinoAviso: Sendable, Equatable {
    /// La hoja que diagnostica y arregla ese problema concreto.
    case arreglar(instancia: String)
    /// `reparar-rutas`: se repara en el sitio, sin abrir nada.
    case repararRutas
    case modelo(String)
    case motor(String)
    case almacenamiento
    /// Dónde concede macOS el acceso a los discos: solo puede darlo la persona.
    case permisoDiscos
    case avisos

    public init(clave: String, accion: String? = nil) {
        if accion == "reparar-rutas" { self = .repararRutas; return }
        if accion == "permiso-discos" { self = .permisoDiscos; return }
        if let instancia = accion.flatMap({ Self.sujeto($0, tras: "arreglar:") }), Self.instanciaValida(instancia) {
            self = .arreglar(instancia: instancia)
            return
        }
        for prefijo in ["binario:", "caida:", "colgado:", "fallback:", "integridad:", "archivo_ilegible:"] {
            if let modelo = Self.sujeto(clave, tras: prefijo), Self.modeloValido(modelo) { self = .modelo(modelo); return }
        }
        for prefijo in ["motor-seguro:", "motor-cve:"] {
            // «motor-cve:<motor>:<versión>»
            if let motor = Self.sujeto(clave, tras: prefijo)?.split(separator: ":").first.map(String.init),
               EnlaceGeneracionBrida.url(motor: motor) != nil { self = .motor(motor); return }
        }
        if clave.hasPrefix("splash:") { self = .motor("splash"); return }
        if clave == "almacenamiento" || clave == "disco"
            || ["volumen:", "red-nueva:", "disco:"].contains(where: clave.hasPrefix) {
            self = .almacenamiento
            return
        }
        self = .avisos
    }

    /// `nil` si se resuelve sin abrir nada.
    public var enlace: URL? {
        switch self {
        case .repararRutas: nil
        case let .arreglar(instancia): URL(string: "brida://arreglar/\(instancia)")
        case let .modelo(id): URL(string: "brida://modelo/\(id)")
        case let .motor(id): EnlaceGeneracionBrida.url(motor: id)
        case .almacenamiento: URL(string: "brida://seccion/almacenamiento")
        case .permisoDiscos: URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders")
        case .avisos: URL(string: "brida://avisos")
        }
    }

    /// Lo que dice el botón: qué va a pasar o qué se va a ver.
    public var titulo: String {
        switch self {
        case .arreglar: TextosBrida.texto("aviso.destino.arreglar", respaldo: "Arreglar")
        case .repararRutas: TextosBrida.texto("aviso.destino.reparar", respaldo: "Reparar")
        case .modelo: TextosBrida.texto("aviso.destino.modelo", respaldo: "Ver el modelo")
        case .motor: TextosBrida.texto("aviso.destino.motor", respaldo: "Ver el motor")
        case .almacenamiento: TextosBrida.texto("aviso.destino.almacenamiento", respaldo: "Ver los discos")
        case .permisoDiscos: TextosBrida.texto("aviso.destino.permiso", respaldo: "Dar permiso")
        case .avisos: TextosBrida.texto("aviso.destino.avisos", respaldo: "Ver cómo arreglarlo")
        }
    }

    /// Si `url` es, letra por letra, uno de estos enlaces.
    static func esEnlace(_ url: URL) -> Bool {
        let texto = url.absoluteString
        if [almacenamiento, permisoDiscos, avisos].contains(where: { $0.enlace == url }) { return true }
        if let instancia = sujeto(texto, tras: "brida://arreglar/") { return instanciaValida(instancia) }
        if let modelo = sujeto(texto, tras: "brida://modelo/") { return modeloValido(modelo) }
        return false
    }

    /// Lo mismo que escribe el backend en un id de diagnóstico: `<código>:<clave>` en ASCII.
    public static func instanciaValida(_ texto: String) -> Bool {
        texto.range(of: #"^[A-Za-z0-9_]{1,60}:[A-Za-z0-9._:@-]{1,120}$"#, options: .regularExpression) != nil
    }

    /// El formato que admite `brida://modelo/<id>`.
    private static func modeloValido(_ texto: String) -> Bool {
        texto.count <= 128 && !texto.contains("..")
            && texto.range(of: #"^[a-z0-9]([a-z0-9.-]*[a-z0-9])?$"#, options: .regularExpression) != nil
    }

    private static func sujeto(_ texto: String, tras prefijo: String) -> String? {
        texto.hasPrefix(prefijo) ? String(texto.dropFirst(prefijo.count)) : nil
    }
}
