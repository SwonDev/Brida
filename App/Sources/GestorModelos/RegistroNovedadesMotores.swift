//
//  RegistroNovedadesMotores.swift — primera lectura y avisos nuevos
//

import CryptoKit
import Foundation
import GestorModelosCore

/// Guarda una línea base de `motores-descubrir` y devuelve solo motores
/// relevantes que aparecen después. Persiste hashes, no los nombres ni
/// repositorios descubiertos.
@MainActor
final class RegistroNovedadesMotores {
    private static let claveBase = "brida.motores.vistos.v1"
    private static let claveInicializada = "brida.motores.vistos.inicializado.v1"
    private static let limite = 10_000
    private static let categoriasMotor: Set<String> = [
        "motor_texto", "motor_imagen", "motor_audio", "motor_video",
    ]

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// La primera respuesta correcta establece la línea base sin avisar de todo
    /// el catálogo existente. Las lecturas posteriores anuncian IDs nuevos una vez.
    func registrar(_ novedades: [NovedadMotores]) -> [String] {
        let candidatos = novedades.compactMap(Self.candidato)
        var vistosEnRespuesta = Set<String>()
        let unicos = candidatos.filter { vistosEnRespuesta.insert($0.id).inserted }
        let inicializado = defaults.bool(forKey: Self.claveInicializada)
        let anteriores = defaults.stringArray(forKey: Self.claveBase) ?? []
        let conjuntoAnterior = Set(anteriores)
        let nuevos = unicos.filter { !conjuntoAnterior.contains($0.id) }

        var acumulados = anteriores
        var conjuntoAcumulado = conjuntoAnterior
        for candidato in unicos where conjuntoAcumulado.insert(candidato.id).inserted {
            acumulados.append(candidato.id)
        }
        if acumulados.count > Self.limite {
            acumulados.removeFirst(acumulados.count - Self.limite)
        }
        defaults.set(acumulados, forKey: Self.claveBase)
        defaults.set(true, forKey: Self.claveInicializada)

        guard inicializado else { return [] }
        return nuevos.filter(\.avisable).map { "motor-\($0.id)" }
    }

    private static func candidato(_ novedad: NovedadMotores) -> (id: String, avisable: Bool)? {
        guard let categoria = novedad.categoria,
              categoriasMotor.contains(categoria) else { return nil }
        let nombre = normalizar(novedad.nombre)
        guard !nombre.isEmpty else { return nil }

        let repo = normalizar(novedad.repo)
        let identidad = "\(categoria)|\(repo.isEmpty ? "nombre:\(nombre)" : "repo:\(repo)")"
        let hash = SHA256.hash(data: Data(identidad.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
        return (hash, novedad.yaGestionado == false)
    }

    private static func normalizar(_ valor: String?) -> String {
        (valor ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}
