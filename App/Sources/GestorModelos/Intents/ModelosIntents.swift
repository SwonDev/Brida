//
//  ModelosIntents.swift — tipos puros de App Intents, Spotlight y Atajos
//
//  Las intenciones devuelven valores `Sendable` y no ejecutan cargas: la
//  guardia de memoria es la misma que la del Asistente y solo se consulta. Así
//  el criterio («cargar un modelo que no cabe devuelve el motivo sin cargar
//  nada») se comprueba sin abrir Atajos ni lanzar Brida.
//

import Foundation
import GestorModelosCore

/// Sección disponible para «Abrir sección».
nonisolated struct SeccionIntentsBrida: Equatable, Sendable, Identifiable {
    let id: String
    let titulo: String
    let atajo: String?
}

/// Modelo expuesto a Atajos y Spotlight. Solo datos de lectura del inventario.
nonisolated struct ModeloIntentsBrida: Equatable, Sendable, Identifiable {
    let id: String
    let nombre: String
    let motor: String?
    let estado: String

    /// Segunda línea de la representación: estado y motor, sin inventar datos.
    var descripcion: String {
        [estado, motor.map { TextosZona02e.t("app.modelos-intents.motor", PlanEstudio.nombreMotor($0)) }]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }
}

/// Resumen que devuelve «Estado de Brida».
nonisolated struct EstadoIntentsBrida: Equatable, Sendable {
    let resumen: String
    let modeloCargado: String?
    let memoriaTexto: String?
    let alertas: Int

    /// Sin lectura: la app no está abierta o aún no ha consultado nada.
    static var sinLectura: EstadoIntentsBrida {
        EstadoIntentsBrida(
            resumen: TextosZona02b.texto("zona02b.intentsmodelosintentsswift.001"),
            modeloCargado: nil, memoriaTexto: nil, alertas: 0)
    }

    var dialogo: String {
        var partes = [resumen]
        partes.append(modeloCargado.map { TextosZona02b.texto("zona02b.intentsmodelosintentsswift.002", [String(describing: ($0))]) } ?? TextosZona02b.texto("zona02b.intentsmodelosintentsswift.003"))
        if let memoriaTexto { partes.append(TextosZona02b.texto("zona02b.intentsmodelosintentsswift.004", [String(describing: (memoriaTexto))])) }
        if alertas > 0 {
            partes.append(FormatoNumeros.plural(alertas, TextosZona02b.texto("zona02b.intentsmodelosintentsswift.005"), TextosZona02b.texto("zona02b.intentsmodelosintentsswift.006")) + ".")
        }
        return partes.joined(separator: " ")
    }
}

/// Destino de «Abrir sección o modelo». Solo produce rutas `brida://` cerradas
/// y validadas por el mismo parser.
nonisolated enum DestinoIntentsBrida: Equatable, Sendable {
    case seccion(String)
    case modelo(String)

    @MainActor var url: URL? { url(anteriores: .deEstaApp) }

    @MainActor func url(anteriores: NombresAnteriores) -> URL? {
        let texto: String
        switch self {
        case .seccion(let guardado):
            let id = anteriores.seccionVigente(guardado)
            guard Seccion.todasPorId[id] != nil else { return nil }
            texto = "brida://seccion/\(id)"
        case .modelo(let id):
            texto = "brida://modelo/\(id)"
        }
        guard case .success = EnlaceBrida.parsear(texto) else { return nil }
        return URL(string: texto)
    }
}

/// Veredicto de la guardia de memoria para «Cargar modelo».
nonisolated enum VeredictoIntentsBrida: Equatable, Sendable {
    case cabe(detalle: String)
    case noCabe(motivo: String)
    case sinVeredicto(motivo: String)

    var permiteCarga: Bool {
        if case .cabe = self { return true }
        return false
    }

    /// Texto que ve Atajos. Deja explícito que la intención no cargó nada.
    var dialogo: String {
        switch self {
        case .cabe(let detalle):
            let acabado = detalle.isEmpty ? "" : " \(detalle)"
            return TextosZona02b.texto("zona02b.intentsmodelosintentsswift.007", [String(describing: (acabado))])
        case .noCabe(let motivo):
            return TextosZona02b.texto("zona02b.intentsmodelosintentsswift.008", [String(describing: (motivo))])
        case .sinVeredicto(let motivo):
            return TextosZona02b.texto("zona02b.intentsmodelosintentsswift.009", [String(describing: (motivo))])
        }
    }
}

/// Traduce la respuesta de `prever_memoria` a un veredicto legible. Función
/// pura: sin red, sin estado y sin efectos.
nonisolated enum GuardiaIntentsBrida {
    static func veredicto(
        _ respuesta: RespuestaPreverMemoria, contexto: Int? = nil
    ) -> VeredictoIntentsBrida {
        if respuesta.arranqueBloqueado?.bloqueado == true {
            return .noCabe(motivo: respuesta.arranqueBloqueado?.motivo ?? TextosZona02b.texto("zona02b.intentsmodelosintentsswift.010"))
        }
        if case let .fallo(_, mensaje) = respuesta.error {
            return .sinVeredicto(motivo: mensaje)
        }
        guard !respuesta.evaluaciones.isEmpty else {
            return .sinVeredicto(motivo: TextosZona02b.texto("zona02b.intentsmodelosintentsswift.011"))
        }
        let elegida: EvaluacionMemoria?
        if let contexto {
            elegida = respuesta.evaluaciones.first { $0.contexto == contexto }
        } else if let configurada = respuesta.evaluaciones.first(where: { $0.configurado == true }) {
            elegida = configurada
        } else if let configurado = respuesta.contextoConfigurado {
            elegida = respuesta.evaluaciones.first { $0.contexto == configurado }
        } else {
            elegida = nil
        }
        guard let elegida else {
            guard let objetivo = contexto ?? respuesta.contextoConfigurado else {
                return .sinVeredicto(motivo: TextosZona02b.texto("zona02b.intentsmodelosintentsswift.011"))
            }
            return .sinVeredicto(motivo: TextosZona02b.texto(
                "zona02b.intentsmodelosintentsswift.015", [FormatoNumeros.contexto(objetivo)]))
        }

        if elegida.puedeCargar == false || elegida.cabeAhora == false {
            return .noCabe(motivo: elegida.motivo
                ?? TextosZona02b.texto("zona02b.intentsmodelosintentsswift.012", [FormatoNumeros.contexto(elegida.contexto)]))
        }

        var detalle = [TextosZona02b.texto("zona02b.intentsmodelosintentsswift.013", [FormatoNumeros.contexto(elegida.contexto)])]
        if let pedira = elegida.pediraGib {
            detalle.append(TextosZona02b.texto("zona02b.intentsmodelosintentsswift.014", [FormatoNumeros.gib(pedira)]))
        }
        if let motivo = elegida.motivo, !motivo.isEmpty { detalle.append(motivo) }
        return .cabe(detalle: detalle.joined(separator: " "))
    }
}

/// Resumen que acompaña a la confirmación de «Ejecutar benchmark».
nonisolated struct ResultadoBenchmarkIntentsBrida: Equatable, Sendable {
    let resumen: String
}
