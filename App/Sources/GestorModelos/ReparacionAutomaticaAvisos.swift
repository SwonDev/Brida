//
//  ReparacionAutomaticaAvisos.swift — los avisos se autorreparan
//
//  Los avisos se reparan solos. Cada aviso del vigilante tiene una clase:
//
//  - «autoreparable»: trae una acción real (`reintentar:<caso>` o
//    `recargar:<chat>`). Brida la ejecuta sola con plazo (máximo de intentos
//    dentro de una ventana) y el usuario solo ve el resultado ya reparado, como
//    aviso informativo.
//  - «informeReparado»: `revertido:`/`cambio:` — el backend ya aplicó la
//    reversión al motor que respondía. Es un resultado, no una tarea.
//  - «requiereUsuario»: el resto. Se presenta con una acción clara y su motivo,
//    nunca como texto muerto.
//
//  El registro de intentos y el de reparados viven en las preferencias de la
//  app (aisladas en las pruebas), acotados como el registro del centro.
//

import Foundation
import GestorModelosCore

/// La clase de un aviso del vigilante decide quién lo repara.
enum ClaseAvisoVigilante: String, Sendable, Equatable, CaseIterable {
    /// Trae acción real: Brida reintenta solo, con plazo.
    case autoreparable
    /// El backend ya revirtió/cambió solo: es un resultado informativo.
    case informeReparado
    /// No hay reparación automática: acción clara y motivo para la persona.
    case requiereUsuario

    static func clasificar(_ aviso: AvisoVigilante) -> ClaseAvisoVigilante {
        if aviso.casoReintento != nil || aviso.chatRecarga != nil { return .autoreparable }
        if aviso.id.hasPrefix("revertido:") || aviso.id.hasPrefix("cambio:") { return .informeReparado }
        return .requiereUsuario
    }
}

/// Un aviso ya reparado automáticamente: el resultado que ve la persona, como
/// información, no como tarea.
struct AvisoReparadoAutomatico: Codable, Sendable, Equatable, Identifiable {
    let id: String
    let texto: String
    let fecha: TimeInterval
    var descartada: Bool

    init(id: String, texto: String, fecha: TimeInterval, descartada: Bool = false) {
        self.id = id
        self.texto = texto
        self.fecha = fecha
        self.descartada = descartada
    }
}

/// El plazo del reintento automático por aviso: máximo de intentos dentro de
/// una ventana desde el primer intento.
struct PoliticaReparacionAutomatica: Sendable, Equatable {
    var intentosMaximos: Int
    var plazoSegundos: TimeInterval

    init(intentosMaximos: Int = 3, plazoSegundos: TimeInterval = 24 * 3600) {
        self.intentosMaximos = intentosMaximos
        self.plazoSegundos = plazoSegundos
    }
}

/// Intento de un aviso: cuántas veces se reintenta solo y desde cuándo.
struct IntentoReparacion: Codable, Sendable, Equatable {
    let id: String
    var intentos: Int
    var primero: TimeInterval
    var ultimo: TimeInterval
}

/// Registro acotado de los avisos ya reparados automáticamente (el resultado
/// informativo que ve la persona).
@MainActor
final class RegistroReparadosAvisos {
    static let clave = "brida.centro.avisos.reparados.v1"

    private let defaults: UserDefaults
    private let limite: Int

    init(defaults: UserDefaults = .standard, limite: Int = 20) {
        self.defaults = defaults
        self.limite = limite
    }

    @discardableResult
    func registrar(_ aviso: AvisoReparadoAutomatico) -> Bool {
        var lista = leer()
        guard !lista.contains(where: { $0.id == aviso.id }) else { return false }
        lista.append(aviso)
        lista.sort { $0.fecha > $1.fecha }
        if lista.count > limite { lista.removeLast(lista.count - limite) }
        escribir(lista)
        return true
    }

    func entradas() -> [AvisoReparadoAutomatico] {
        leer().sorted { izquierda, derecha in
            izquierda.fecha == derecha.fecha ? izquierda.id < derecha.id : izquierda.fecha > derecha.fecha
        }
    }

    func descartar(id: String) {
        var lista = leer()
        guard let indice = lista.firstIndex(where: { $0.id == id }) else { return }
        lista[indice].descartada = true
        escribir(lista)
    }

    /// Retira la entrada para que una causa nueva vuelva a reparar y a avisar.
    func olvidar(id: String) {
        escribir(leer().filter { $0.id != id })
    }

    private func leer() -> [AvisoReparadoAutomatico] {
        guard let datos = defaults.data(forKey: Self.clave) else { return [] }
        return (try? JSONDecoder().decode([AvisoReparadoAutomatico].self, from: datos)) ?? []
    }

    private func escribir(_ lista: [AvisoReparadoAutomatico]) {
        guard let datos = try? JSONEncoder().encode(lista) else { return }
        defaults.set(datos, forKey: Self.clave)
    }
}

/// Registro de intentos del reintento automático: acota cada aviso a un máximo
/// de intentos dentro del plazo; vencido, la tarea vuelve a la persona.
@MainActor
final class RegistroIntentosReparacion {
    static let clave = "brida.centro.avisos.intentos.v1"

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// ¿Este aviso sigue dentro de su ventana de reparación automática?
    func puedeReintentar(id: String, ahora: TimeInterval,
                          politica: PoliticaReparacionAutomatica) -> Bool {
        guard let entrada = intentosDe(id: id) else { return true }
        if ahora - entrada.primero >= politica.plazoSegundos { return true }
        return entrada.intentos < politica.intentosMaximos
    }

    func registrarIntento(id: String, ahora: TimeInterval,
                          politica: PoliticaReparacionAutomatica) {
        let vigente = intentosDe(id: id).flatMap {
            ahora - $0.primero < politica.plazoSegundos ? $0 : nil
        }
        let entrada = IntentoReparacion(id: id, intentos: (vigente?.intentos ?? 0) + 1,
                                        primero: vigente?.primero ?? ahora, ultimo: ahora)
        var todos = leer()
        todos[entrada.id] = entrada
        escribir(todos)
    }

    func intentosDe(id: String) -> IntentoReparacion? {
        leer()[id]
    }

    /// Reinicia la ventana de un aviso (resuelto por la persona o por una
    /// reparación completada): una causa nueva vuelve a tener plazo automático.
    func olvidar(id: String) {
        var todos = leer()
        guard todos.removeValue(forKey: id) != nil else { return }
        escribir(todos)
    }

    private func leer() -> [String: IntentoReparacion] {
        guard let datos = defaults.data(forKey: Self.clave) else { return [:] }
        return (try? JSONDecoder().decode([String: IntentoReparacion].self, from: datos)) ?? [:]
    }

    private func escribir(_ intentos: [String: IntentoReparacion]) {
        guard let datos = try? JSONEncoder().encode(intentos) else { return }
        defaults.set(datos, forKey: Self.clave)
    }
}
