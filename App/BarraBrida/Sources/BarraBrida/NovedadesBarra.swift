//
//  NovedadesBarra.swift — motores nuevos en la barra, anunciados por
//  `motores-descubrir`
//
//  La barra lee el mismo `motores-descubrir --json` que la app. Sin `--refrescar`,
//  el backend responde desde su caché (24 h) y solo busca en red cuando esa caché
//  caduca; la barra nunca pide `--refrescar`. La lectura va aparte de la pasada de
//  estado: si `motores-descubrir` tarda, la barra no espera. Anuncia una sola vez
//  cada motor avisable nuevo (`ya_gestionado == false`) y no instala, descarga ni
//  reintenta.
//

import Foundation

/// Un motor de la respuesta `motores-descubrir`: su identidad y si la barra
/// puede avisar de él.
public struct CandidatoNovedad: Sendable, Equatable {
    public let id: String
    public let avisable: Bool

    public init(id: String, avisable: Bool) {
        self.id = id
        self.avisable = avisable
    }
}

public enum NovedadesMotoresBarra {
    /// Categorías de motor de `motores-descubrir`. Mismo criterio que
    /// `RegistroNovedadesMotores` de la app.
    static let categoriasMotor: Set<String> = ["motor_texto", "motor_imagen", "motor_audio", "motor_video"]

    /// Función pura sobre la respuesta de `motores-descubrir --json`. Nil si la respuesta trae error:
    /// en ese caso no se observa nada y el último resultado válido se conserva.
    public static func candidatos(json: [String: Any]) -> [CandidatoNovedad]? {
        if let error = json["error"], !(error is NSNull) { return nil }
        guard let novedades = json["novedades"] as? [[String: Any]] else { return nil }
        var vistos = Set<String>()
        var resultado: [CandidatoNovedad] = []
        for novedad in novedades {
            guard let categoria = novedad["categoria"] as? String, categoriasMotor.contains(categoria) else { continue }
            let nombre = normalizar(novedad["nombre"] as? String)
            guard !nombre.isEmpty else { continue }
            let repo = normalizar(novedad["repo"] as? String)
            let id = "\(categoria)|\(repo.isEmpty ? "nombre:\(nombre)" : "repo:\(repo)")"
            guard vistos.insert(id).inserted else { continue }
            resultado.append(CandidatoNovedad(id: id, avisable: (novedad["ya_gestionado"] as? Bool) == false))
        }
        return resultado
    }

    private static func normalizar(_ valor: String?) -> String {
        (valor ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}

/// Registra todos los motores vistos y devuelve solo los avisables nuevos, una vez cada uno. La
/// primera observación fija la línea base y no anuncia nada. Un motor que desaparece y vuelve no se
/// anuncia otra vez. Esta memoria vive en la barra: al reiniciarla se fija una línea base nueva.
public struct ObservadorNovedades: Sendable {
    private var vistos: Set<String> = []
    private var primera = true

    public init() {}

    public mutating func observar(_ candidatos: [CandidatoNovedad]) -> [String] {
        var nuevos: [String] = []
        for candidato in candidatos where !vistos.contains(candidato.id) {
            vistos.insert(candidato.id)
            if candidato.avisable && !nuevos.contains(candidato.id) { nuevos.append(candidato.id) }
        }
        defer { primera = false }
        return primera ? [] : nuevos
    }
}

/// Fuente: consulta `motores-descubrir` como mucho una vez por `intervalo` y conserva el último resultado
/// válido.
public actor FuenteNovedadesBarra {
    private let ejecutor: EjecutorBarra
    private let intervalo: TimeInterval
    private let ahora: @Sendable () -> Date
    private var ultimo: [CandidatoNovedad]?
    private var ultimoIntento: Date?
    private var enCurso = false
    /// Depuración de capturas (`--depuracion-s120`, apagada por defecto): sin consultar
    /// `motores-descubrir` ni esperar el intervalo, la primera lectura es vacía (línea base) y la
    /// siguiente trae un motor de prueba. Pasa por el mismo observador y la misma barra que una
    /// lectura real.
    private let depuracion: Bool

    public init(ejecutor: EjecutorBarra,
                intervalo: TimeInterval = 3600,
                ahora: @escaping @Sendable () -> Date = { Date() },
                depuracion: Bool = false) {
        self.ejecutor = ejecutor
        self.intervalo = intervalo
        self.ahora = ahora
        self.depuracion = depuracion
    }

    /// Motor de prueba que sirve el modo de depuración. No es un dato real de
    /// `motores-descubrir`.
    public static let motorDePrueba = CandidatoNovedad(id: "motor_texto|repo:fixture/motor-de-prueba", avisable: true)

    /// Último resultado válido. Nil si nunca hubo uno. No lanza ningún proceso.
    public func ultimoConocido() -> [CandidatoNovedad]? { ultimo }

    /// Lanza la consulta a `motores-descubrir` solo si el intervalo venció y no hay otra en curso. Un fallo
    /// cuenta como intento.
    public func actualizarSiVence() async {
        if depuracion {
            ultimo = ultimo == nil ? [] : [Self.motorDePrueba]
            return
        }
        guard !enCurso else { return }
        let momento = ahora()
        if let intento = ultimoIntento, momento.timeIntervalSince(intento) < intervalo { return }
        enCurso = true
        ultimoIntento = momento
        defer { enCurso = false }
        guard let resultado = try? await ejecutor.motoresDescubrir(), resultado.correcto,
              let datos = resultado.salida.data(using: .utf8),
              let json = (try? JSONSerialization.jsonObject(with: datos)) as? [String: Any],
              let candidatos = NovedadesMotoresBarra.candidatos(json: json) else { return }
        ultimo = candidatos
    }
}
