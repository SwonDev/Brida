//
//  RetencionBarra.swift — la retención real de los modelos, para el pie de la barra
//
//  Lee `retencion.json` (el formato de `gestor_modelos/retencion.py`) sin modificarlo. Sin entrada para
//  un modelo rige lo de siempre: un servicio propio se apaga tras 30 min quieto; los demás los descarga
//  el gestor al cerrarse su última sesión, con un plazo que depende del cliente, así que no se cita.
//

import Foundation
import GestorModelosCore

public struct RetencionBarra: Sendable, Equatable {
    /// Límites de `retencion.TTL_MIN` y `TTL_MAX`: fuera de ellos el backend ignora el valor.
    static let ttlValido = 30...(7 * 86_400)
    /// `retencion.REPOSO_SERVICIO_MIN`.
    static let reposoServicioS = 30 * 60

    public struct Ajuste: Sendable, Equatable {
        public let ttlS: Int?
        public let mantener: Bool
    }

    public enum Plazo: Sendable, Hashable {
        case segundos(Int)
        case mantener
        /// Lo decide el gestor según el cliente: no hay una cifra única.
        case variable
    }

    public let ajustes: [String: Ajuste]

    public init(ajustes: [String: Ajuste] = [:]) {
        self.ajustes = ajustes
    }

    /// `nil` si el archivo existe pero no se puede leer: entonces no se cita ninguna cifra.
    /// Sin archivo, nadie cambió nada y rige lo de siempre.
    public static func leer(_ url: URL) -> RetencionBarra? {
        guard FileManager.default.fileExists(atPath: url.path) else { return RetencionBarra() }
        guard let datos = try? Data(contentsOf: url),
              let raiz = (try? JSONSerialization.jsonObject(with: datos)) as? [String: Any] else { return nil }
        var ajustes: [String: Ajuste] = [:]
        for (id, valor) in raiz {
            guard let d = valor as? [String: Any] else { continue }
            let ttl = JSONBarra.entero(d["ttl_s"]).flatMap { ttlValido.contains($0) ? $0 : nil }
            let mantener = JSONBarra.booleano(d["mantener"]) == true
            if ttl != nil || mantener { ajustes[id] = Ajuste(ttlS: ttl, mantener: mantener) }
        }
        return RetencionBarra(ajustes: ajustes)
    }

    public func plazo(modelo id: String, servidorPropio: Bool) -> Plazo {
        if let ajuste = ajustes[id] {
            if ajuste.mantener { return .mantener }
            if let ttl = ajuste.ttlS { return .segundos(ttl) }
        }
        return servidorPropio ? .segundos(Self.reposoServicioS) : .variable
    }

    /// Texto del pie. Usa los modelos cargados; si no hay, todos los del catálogo.
    public static func textoPie(retencion: RetencionBarra?, cargados: [ModeloBarra],
                                todos: [ModeloBarra]) -> String {
        let generico = TextosZona02e.t("barra.retencion.sin-uso-auto")
        guard let retencion else { return generico }
        let grupo = cargados.isEmpty ? todos : cargados
        let plazos = Set(grupo.map { retencion.plazo(modelo: $0.id, servidorPropio: $0.servidorPropio) })
        guard !plazos.isEmpty, !plazos.contains(.variable) else { return generico }
        if plazos == [.mantener] {
            return cargados.isEmpty ? TextosZona02e.t("barra.retencion.mantener")
                : TextosZona02e.t("barra.retencion.mantener-memoria")
        }
        let segundos = plazos.compactMap { plazo -> Int? in
            if case let .segundos(valor) = plazo { return valor }
            return nil
        }
        guard segundos.count == plazos.count, let minimo = segundos.min(), let maximo = segundos.max() else {
            return TextosZona02e.t("barra.retencion.segun-ajuste")
        }
        if minimo == maximo { return TextosZona02e.t("barra.retencion.plazo", duracion(minimo)) }
        return TextosZona02e.t("barra.retencion.entre-plazos", duracion(minimo), duracion(maximo))
    }

    /// 60 s · 30 min · 2 h.
    public static func duracion(_ segundos: Int) -> String {
        if segundos < 120 { return "\(segundos) s" }
        if segundos % 3600 == 0 { return "\(segundos / 3600) h" }
        return "\(Int((Double(segundos) / 60).rounded())) min"
    }
}
