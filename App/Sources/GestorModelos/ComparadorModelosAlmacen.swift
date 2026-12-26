//
//  ComparadorModelosAlmacen.swift — bandeja persistente del comparador
//
//  Guarda hasta cuatro entradas en `UserDefaults` como JSON versionado. Nunca
//  guarda rutas de usuario, credenciales ni prompts: cada entrada es un snapshot
//  de datos ya publicados por el backend o por el inventario.
//

import Foundation
import GestorModelosCore
import Observation

enum FaseComparador: Sendable, Equatable {
    case inicial, cargando, listo, vacio, error
}

@Observable
@MainActor
final class ComparadorModelosAlmacen {
    private static let clave = "comparador.modelos.v1"
    @ObservationIgnored private let defaults: UserDefaults

    var fase: FaseComparador = .inicial
    var modelos: [ComparadorModelo] = []
    var errorTexto: String?
    /// `nil` hasta que la persona pulsa «Comparar» en una ficha.
    var abierto = false

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        cargar()
    }

    func cargar() {
        fase = .cargando
        errorTexto = nil
        guard let datos = defaults.data(forKey: Self.clave) else {
            modelos = []
            fase = .vacio
            return
        }
        do {
            let descodificado = try JSONDecoder().decode([ComparadorModelo].self, from: datos)
            modelos = Array(descodificado.prefix(4))
            fase = modelos.isEmpty ? .vacio : .listo
        } catch {
            modelos = []
            errorTexto = TextosZona02a.t("zona02a.comparadormodelosalmacenswift.001", String(describing: (ErrorLegible.causaEnFrase(error))))
            fase = .error
        }
    }

    /// Añade o sustituye por id. Nunca supera los cuatro modelos.
    func añadir(_ modelo: ComparadorModelo) {
        errorTexto = nil
        if let indice = modelos.firstIndex(where: { $0.id == modelo.id }) {
            modelos[indice] = modelo
        } else if modelos.count < 4 {
            modelos.append(modelo)
        }
        guardar()
        fase = modelos.isEmpty ? .vacio : .listo
        abierto = true
    }

    func quitar(_ id: String) {
        modelos.removeAll { $0.id == id }
        guardar()
        fase = modelos.isEmpty ? .vacio : .listo
    }

    func vaciar() {
        modelos = []
        guardar()
        fase = .vacio
    }

    private func guardar() {
        guard let datos = try? JSONEncoder().encode(modelos) else {
            errorTexto = TextosZona02a.t("zona02a.comparadormodelosalmacenswift.002")
            fase = .error
            return
        }
        defaults.set(datos, forKey: Self.clave)
    }
}
