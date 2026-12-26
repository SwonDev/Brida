//
//  RedBarra.swift — puertos y /health de los servidores locales
//
//  Es la misma comprobación barata que hace `estado_menu`: un connect a
//  127.0.0.1 y, solo si escucha, un GET a /health o /slots. Sin proceso hijo y
//  con plazos cortos: un modelo apagado no debe retrasar la pasada.
//

import Darwin
import Foundation

public struct SaludBarra: Sendable, Equatable {
    public let modelo: String?
    public let enVuelo: Bool
    /// Cuántas respuestas hay en marcha de cada modelo; nil si el gestor no lo dice.
    public var respuestas: [String: Int]? = nil

    /// Si está contestando con ese modelo. `enVuelo` cuenta también lo que espera a otro, así que solo vale sin el reparto.
    func contesta(_ id: String) -> Bool {
        guard let respuestas else { return modelo == id && enVuelo }
        return respuestas[id, default: 0] > 0
    }
}

public struct SlotsBarra: Sendable, Equatable {
    public let ocupado: Bool
}

public protocol RedBarra: Sendable {
    func escucha(_ puerto: Int) -> Bool
    func salud(_ puerto: Int) async -> SaludBarra?
    func slots(_ puerto: Int) async -> SlotsBarra?
    func modelosImagen(_ puerto: Int) async -> Bool
}

public struct RedLocalBarra: RedBarra {
    private let sesion: URLSession
    private let claves: URL

    /// `claves`: la carpeta con la clave de cada motor, que sin ella no dice ni si está encendido.
    public init(claves: URL) {
        self.claves = claves
        let configuracion = URLSessionConfiguration.ephemeral
        configuracion.timeoutIntervalForRequest = 2
        configuracion.timeoutIntervalForResource = 3
        configuracion.httpMaximumConnectionsPerHost = 8
        configuracion.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuracion.connectionProxyDictionary = [:]   // un proxy se quedaría con la clave
        sesion = URLSession(configuration: configuracion)
    }

    public func escucha(_ puerto: Int) -> Bool {
        guard (1...65_535).contains(puerto) else { return false }
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return false }
        defer { close(descriptor) }
        var si: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &si, socklen_t(MemoryLayout<Int32>.size))
        var direccion = sockaddr_in()
        direccion.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        direccion.sin_family = sa_family_t(AF_INET)
        direccion.sin_port = in_port_t(UInt16(puerto).bigEndian)
        direccion.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let resultado = withUnsafePointer(to: &direccion) { puntero in
            puntero.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddr in
                connect(descriptor, sockaddr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        return resultado == 0
    }

    public func salud(_ puerto: Int) async -> SaludBarra? {
        await json(puerto: puerto, ruta: "/health").map(Self.salud)
    }

    static func salud(_ objeto: [String: Any]) -> SaludBarra {
        let modelo = (objeto["modelo"] as? String) ?? (objeto["model"] as? String)
        // Es una cuenta: con dos peticiones a la vez vale 2, que no se deja leer como sí o no.
        let enVuelo = (JSONBarra.entero(objeto["en_vuelo"]) ?? 0) > 0 || objeto["en_vuelo"] as? Bool == true
        let respuestas = (objeto["respuestas"] as? [String: Any])?.compactMapValues { JSONBarra.entero($0) }
        return SaludBarra(modelo: modelo, enVuelo: enVuelo, respuestas: respuestas)
    }

    public func slots(_ puerto: Int) async -> SlotsBarra? {
        guard let valor = await jsonCrudo(puerto: puerto, ruta: "/slots"),
              let lista = valor as? [Any] else { return nil }
        let ocupado = lista.contains { elemento in
            guard let d = elemento as? [String: Any] else { return false }
            return (d["is_processing"] as? Bool) ?? false
        }
        return SlotsBarra(ocupado: ocupado)
    }

    public func modelosImagen(_ puerto: Int) async -> Bool {
        guard let valor = await jsonCrudo(puerto: puerto, ruta: "/v1/models"),
              let objeto = valor as? [String: Any],
              let datos = objeto["data"] as? [Any] else { return false }
        return !datos.isEmpty
    }

    private func json(puerto: Int, ruta: String) async -> [String: Any]? {
        (await jsonCrudo(puerto: puerto, ruta: ruta)) as? [String: Any]
    }

    private func jsonCrudo(puerto: Int, ruta: String) async -> Any? {
        guard (1...65_535).contains(puerto),
              let url = URL(string: "http://127.0.0.1:\(puerto)\(ruta)") else { return nil }
        var peticion = URLRequest(url: url)
        peticion.timeoutInterval = 2
        peticion.setValue("application/json", forHTTPHeaderField: "Accept")
        peticion.setValue("close", forHTTPHeaderField: "Connection")
        if let clave = try? String(contentsOf: claves.appendingPathComponent("\(puerto).token"), encoding: .ascii) {
            peticion.setValue("Bearer \(clave)", forHTTPHeaderField: "Authorization")
        }
        guard let (datos, respuesta) = try? await sesion.data(for: peticion, delegate: SinRedirecciones()),
              let http = respuesta as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              datos.count <= 4 * 1_048_576 else { return nil }
        return try? JSONSerialization.jsonObject(with: datos)
    }
}

/// La clave de un motor solo va a su puerto: una respuesta no puede mandarla a otro sitio.
private final class SinRedirecciones: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
