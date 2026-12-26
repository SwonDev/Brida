import Foundation

/// Resuelve el endpoint servido para el modelo elegido a partir del inventario
/// vivo de instancias `motores`. No supone que mcode use un puerto fijo.
public enum ResolverEndpointHarness {
    public static func endpoint(modelo: ModeloSnapshot?, instancias: [InstanciaHarness]) -> URL? {
        guard let modelo else { return nil }
        let identidades = Set([modelo.idBackend, modelo.idBackend.split(separator: "/").last.map(String.init) ?? "",
                               modelo.nombre].map(normalizar).filter { !$0.isEmpty })
        guard let instancia = instancias.first(where: { instancia in
            guard instancia.estado == .activo,
                  let puerto = instancia.puerto, (1...65535).contains(puerto) else { return false }
            let nombres = [instancia.modelo, instancia.ultimoModelo].compactMap { $0 }.map(normalizar)
            return nombres.contains(where: { identidades.contains($0) })
        }), let puerto = instancia.puerto else { return nil }

        var componentes = URLComponents()
        componentes.scheme = "http"
        componentes.host = "127.0.0.1"
        componentes.port = puerto
        componentes.path = "/v1"
        return componentes.url
    }

    private static func normalizar(_ valor: String) -> String {
        valor.lowercased().filter { $0.isLetter || $0.isNumber }
    }
}
