//
//  ProgramaAjeno.swift — qué programa tiene un modelo dentro sin ser un modelo de Brida
//
//  El servicio da el nombre del programa y el del modelo. La orden con la que se abrió nunca llega: la escribió otro y puede
//  llevar una clave o una ruta personal.
//

import Foundation

public struct ProgramaAjeno: Sendable, Equatable {
    /// «LM Studio», «llama.cpp»…
    public let nombre: String
    /// El modelo que lleva dentro, si se sabe.
    public let modelo: String?
    public let memoriaGib: Double
    /// Lo abrió Brida para crear algo; no es un modelo con el que se hable.
    public let deBrida: Bool

    public init(nombre: String, modelo: String? = nil, memoriaGib: Double, deBrida: Bool = false) {
        self.nombre = nombre
        self.modelo = modelo
        self.memoriaGib = memoriaGib
        self.deBrida = deBrida
    }

    public init(_ programa: OtroProgramaSnapshot, modelos: [ModeloSnapshot]) {
        self.init(nombre: Self.motor(programa.programa) ?? programa.programa,
                  modelo: programa.modelo.map { dicho in
                      NombreModelo.visible(modelos.first { $0.idBackend == dicho }?.nombre ?? dicho).nombre
                  },
                  memoriaGib: programa.ramGib, deBrida: programa.deBrida)
    }

    /// Cómo se reconoce cada motor en una línea de órdenes, del más concreto al más general.
    private static let motores: [(marca: String, id: String)] = [
        ("llama-server", "llamacpp"), ("omlx", "omlx"), ("mlx_vlm", "mlx-vlm"), ("mlx_lm", "mlx-lm"), ("mlx-serve", "mlx-serve"),
        ("mtplx", "mtplx"), ("qwg serve", "qwegn"), ("strata serve", "strata"), ("sd-server", "sd-cpp"), ("ollama", "ollama"),
        ("nanoattention", "nanoattention"), ("nano session", "nanoattention"),
    ]

    /// La app que lo lleva dentro; si no es de ninguna, su motor, y si tampoco se conoce, el nombre del archivo.
    public static func programa(_ orden: String) -> String {
        if let app = orden.firstMatch(of: /\/([^\/]+)\.app\/Contents\//).map({ String($0.output.1) }), app != "Python" { return app }
        if let motor = motor(orden) { return motor }
        return orden.split(separator: " ").first?.split(separator: "/").last.map(String.init) ?? orden
    }

    /// El nombre del motor que lanza esa orden; nil si no es ninguno de los que se reconocen.
    public static func motor(_ orden: String) -> String? {
        motores.first { orden.contains($0.marca) }.map { NombreModelo.motorPresentable($0.id) ?? $0.id }
    }
}
