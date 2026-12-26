//
//  RegistroCentroAvisos.swift — historial acotado del centro de avisos
//
//  Guarda lo que Brida ya avisó para que el centro muestre lo mismo que el
//  sistema, sin releer cada almacén ni duplicar lógica de backend. La
//  deduplicación es por trabajo y tipo, igual que la del sistema; descartar
//  solo oculta del centro y nunca toca los datos del trabajo.
//

import Foundation

public struct EntradaCentroAviso: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let tipo: TipoAvisoBrida
    public let titulo: String
    public let cuerpo: String
    public let fecha: TimeInterval
    public var descartada: Bool

    public init(id: String, tipo: TipoAvisoBrida, titulo: String, cuerpo: String,
                fecha: TimeInterval, descartada: Bool = false) {
        self.id = id
        self.tipo = tipo
        self.titulo = titulo
        self.cuerpo = cuerpo
        self.fecha = fecha
        self.descartada = descartada
    }
}

@MainActor
public final class RegistroCentroAvisos {
    public static let clave = "brida.centro.avisos.v1"

    private let defaults: UserDefaults
    private let limite: Int

    public init(defaults: UserDefaults = .standard, limite: Int = 100) {
        self.defaults = defaults
        self.limite = max(1, limite)
    }

    /// Reclama una entrada antes de publicar. Solo la primera vez devuelve
    /// `true`; el resto de transiciones del mismo trabajo no se duplica.
    /// `id` es el id lógico del trabajo o «resumen»; el identificador estable
    /// lo pone el mapa, igual que en las notificaciones del sistema.
    @discardableResult
    public func registrar(tipo: TipoAvisoBrida, id: String, titulo: String, cuerpo: String,
                          fecha: TimeInterval) -> Bool {
        let identificador = NotificacionesBridaMapa.identificador(tipo: tipo, id: id)
        var lista = leer(de: defaults)
        if let indice = lista.firstIndex(where: { $0.id == identificador }) {
            // Una entrada descartada no vuelve a aparecer sola; una viva se
            // actualiza para que el centro no muestre una cuenta vieja.
            guard !lista[indice].descartada else { return false }
            let actualizada = EntradaCentroAviso(id: identificador, tipo: tipo, titulo: titulo,
                                                 cuerpo: cuerpo, fecha: fecha)
            guard actualizada != lista[indice] else { return false }
            lista[indice] = actualizada
            escribir(lista, en: defaults)
            return true
        }
        lista.append(EntradaCentroAviso(id: identificador, tipo: tipo, titulo: titulo,
                                       cuerpo: cuerpo, fecha: fecha))
        lista.sort { $0.fecha > $1.fecha }
        if lista.count > limite { lista.removeLast(lista.count - limite) }
        escribir(lista, en: defaults)
        return true
    }

    public func entradas() -> [EntradaCentroAviso] {
        leer(de: defaults).sorted { izquierda, derecha in
            izquierda.fecha == derecha.fecha ? izquierda.id < derecha.id : izquierda.fecha > derecha.fecha
        }
    }

    public func pendientes() -> [EntradaCentroAviso] {
        entradas().filter { !$0.descartada }
    }

    public func descartar(id: String) {
        var lista = leer(de: defaults)
        guard let indice = lista.firstIndex(where: { $0.id == id }) else { return }
        lista[indice].descartada = true
        escribir(lista, en: defaults)
    }

    public func descartarTodas() {
        var lista = leer(de: defaults)
        for indice in lista.indices { lista[indice].descartada = true }
        escribir(lista, en: defaults)
    }

    /// Retira una entrada para que una causa nueva vuelva a avisar.
    public func olvidar(id: String) {
        escribir(leer(de: defaults).filter { $0.id != id }, en: defaults)
    }

    public func olvidar(tipo: TipoAvisoBrida, id: String) {
        olvidar(id: NotificacionesBridaMapa.identificador(tipo: tipo, id: id))
    }

    public func olvidarTodas() {
        escribir([], en: defaults)
    }

    private func leer(de defaults: UserDefaults) -> [EntradaCentroAviso] {
        guard let datos = defaults.data(forKey: Self.clave) else { return [] }
        return (try? JSONDecoder().decode([EntradaCentroAviso].self, from: datos)) ?? []
    }

    private func escribir(_ lista: [EntradaCentroAviso], en defaults: UserDefaults) {
        guard let datos = try? JSONEncoder().encode(lista) else { return }
        defaults.set(datos, forKey: Self.clave)
    }
}
