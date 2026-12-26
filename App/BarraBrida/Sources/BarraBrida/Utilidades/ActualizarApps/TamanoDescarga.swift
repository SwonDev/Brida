//
//  TamanoDescarga.swift — cuánto baja una actualización antes de aceptarla
//
//  Para una app se pregunta el tamaño al servidor de su descarga. Para una fórmula se lee el tamaño de su botella en
//  el índice público de Homebrew. Si no se puede medir, se dice y la actualización sigue disponible.
//

import Foundation

protocol MedidorDescarga: Sendable {
    func tamanoCask(_ url: URL) async -> Int64?
    func tamanoFormula(repositorio: String, version: String, etiqueta: String) async -> Int64?
}

enum TamanoBrew {
    static var arquitecturaActual: String {
        #if arch(arm64)
        return "arm64"
        #else
        return "x86_64"
        #endif
    }

    /// El repositorio de una botella a partir de su dirección: `homebrew/core/foo`.
    static func repositorioGhcr(_ url: URL) -> String? {
        guard let host = url.host?.lowercased(), host == "ghcr.io" else { return nil }
        let partes = url.path.split(separator: "/").map(String.init)
        guard let inicio = partes.firstIndex(of: "v2"), partes.count > inicio + 2 else { return nil }
        let resto = Array(partes[(inicio + 1)...])
        guard let corte = resto.firstIndex(where: { $0 == "blobs" || $0 == "manifests" }), corte >= 2 else { return nil }
        return resto[..<corte].joined(separator: "/")
    }

    /// La etiqueta de botella que sirve en este Mac: primero arm64 (o x86_64) y, dentro de esa arquitectura, la
    /// versión de macOS más nueva que tenga botella.
    static func etiquetaPreferida(_ claves: [String], arquitectura: String = TamanoBrew.arquitecturaActual) -> String? {
        let sistemas = ["golden_gate", "tahoe", "sequoia", "sonoma", "ventura", "monterey", "big_sur", "catalina",
                        "mojave", "high_sierra"]
        for sistema in sistemas {
            let etiqueta = "\(arquitectura)_\(sistema)"
            if claves.contains(etiqueta) { return etiqueta }
        }
        // La misma para todos, o la de un macOS que aún no se conoce. Nunca la de Linux, que también es arm64.
        return claves.contains("all") ? "all" : claves.sorted().first { $0.hasPrefix(arquitectura + "_") && !$0.hasSuffix("_linux") }
    }

    /// El tamaño de la botella que corresponde a la etiqueta, leído del índice o del manifiesto.
    static func manifiesto(_ datos: Data, etiqueta: String) -> Int64? {
        guard let raiz = try? JSONSerialization.jsonObject(with: datos) as? [String: Any] else { return nil }
        if let manifiestos = raiz["manifests"] as? [[String: Any]] {
            for manifiesto in manifiestos {
                // «2.98.0.arm64_tahoe» o, si se ha vuelto a empaquetar, «2.98.0.arm64_tahoe.1».
                let anotaciones = manifiesto["annotations"] as? [String: Any] ?? [:]
                guard let referencia = anotaciones["org.opencontainers.image.ref.name"] as? String, let sitio = referencia.range(of: ".\(etiqueta)") else { continue }
                let resto = referencia[sitio.upperBound...]
                if resto.isEmpty || (resto.first == "." && resto.dropFirst().allSatisfy(\.isNumber)) { return entero(anotaciones["sh.brew.bottle.size"]) }
            }
            return nil
        }
        if let capas = raiz["layers"] as? [[String: Any]] {
            let tamanos = capas.compactMap { entero($0["size"]) }
            guard !tamanos.isEmpty else { return nil }
            let total = tamanos.reduce(Int64(0), +)
            return total > 0 ? total : nil
        }
        return nil
    }

    private static func entero(_ valor: Any?) -> Int64? {
        if let numero = valor as? NSNumber {
            let doble = numero.doubleValue
            guard doble.isFinite, doble >= 0, doble == doble.rounded() else { return nil }
            return numero.int64Value
        }
        if let texto = valor as? String { return Int64(texto) }
        return nil
    }
}

actor MedidorDescargaURL: MedidorDescarga {
    private let sesion: URLSession
    private let tiempo: TimeInterval

    init(tiempo: TimeInterval = 8) {
        self.tiempo = tiempo
        let configuracion = URLSessionConfiguration.ephemeral
        configuracion.timeoutIntervalForRequest = tiempo
        configuracion.timeoutIntervalForResource = tiempo
        configuracion.httpCookieStorage = nil
        configuracion.urlCache = nil
        configuracion.requestCachePolicy = .reloadIgnoringLocalCacheData
        sesion = URLSession(configuration: configuracion)
    }

    func tamanoCask(_ url: URL) async -> Int64? {
        var peticion = URLRequest(url: url, timeoutInterval: tiempo)
        peticion.httpMethod = "HEAD"
        guard let (_, respuesta) = try? await sesion.data(for: peticion),
              let http = respuesta as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              // Una página de «elige tu descarga» también tiene tamaño, pero no es el de la aplicación.
              http.mimeType?.hasPrefix("text/") != true else { return nil }
        if http.expectedContentLength > 0 { return http.expectedContentLength }
        if let texto = http.value(forHTTPHeaderField: "Content-Length"), let tamano = Int64(texto), tamano > 0 { return tamano }
        return nil
    }

    func tamanoFormula(repositorio: String, version: String, etiqueta: String) async -> Int64? {
        guard let tokenURL = URL(string: "https://ghcr.io/token?service=ghcr.io&scope=repository:\(repositorio):pull") else { return nil }
        guard let (datosToken, respuestaToken) = try? await sesion.data(from: tokenURL),
              let httpToken = respuestaToken as? HTTPURLResponse, httpToken.statusCode == 200,
              let token = (try? JSONSerialization.jsonObject(with: datosToken)) as? [String: Any],
              let valor = token["token"] as? String, !valor.isEmpty else { return nil }
        guard let versionCodificada = version.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let manifiestoURL = URL(string: "https://ghcr.io/v2/\(repositorio)/manifests/\(versionCodificada)") else { return nil }
        var peticion = URLRequest(url: manifiestoURL, timeoutInterval: tiempo)
        peticion.setValue("Bearer \(valor)", forHTTPHeaderField: "Authorization")
        peticion.setValue("application/vnd.oci.image.index.v1+json, application/vnd.docker.distribution.manifest.list.v2+json, application/vnd.oci.image.manifest.v1+json, application/vnd.docker.distribution.manifest.v2+json", forHTTPHeaderField: "Accept")
        guard let (datos, respuesta) = try? await sesion.data(for: peticion),
              let http = respuesta as? HTTPURLResponse, http.statusCode == 200 else { return nil }
        return TamanoBrew.manifiesto(datos, etiqueta: etiqueta)
    }
}
