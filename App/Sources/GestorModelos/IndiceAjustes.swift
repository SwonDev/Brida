//
//  IndiceAjustes.swift — buscador declarativo de Ajustes
//
//  Cada panel publica su ficha en su propio archivo con `.fichaAjustes(_:)`:
//  título, controles y palabras clave. La pantalla compone el índice con las
//  fichas que registran sus paneles, así que añadir un panel con su ficha no
//  toca el buscador. El resultado lleva al ancla del control y lo resalta.
//

import GestorModelosCore
import SwiftUI

/// Un control concreto dentro de un panel de Ajustes.
struct EntradaIndiceAjustes: Identifiable, Hashable, Sendable {
    /// Ancla estable: es el id del control que se resalta.
    let id: String
    /// Nombre corto del control, tal y como lo lee la persona.
    let control: String
    /// Palabras y sinónimos que llevan hasta él. La búsqueda ignora tildes y mayúsculas.
    let terminos: [String]
    /// Destino del desplazamiento cuando no es el propio control (p. ej. el
    /// panel, para no dejar su título fuera de la vista). Si falta, se usa `id`.
    var ancla: String? = nil
}

/// Lo que cada panel declara junto a su vista.
struct FichaIndiceAjustes: Identifiable, Hashable, Sendable {
    /// Identificador del panel, estable entre versiones.
    let id: String
    /// Título visible del panel; se muestra como procedencia del resultado.
    let titulo: String
    let entradas: [EntradaIndiceAjustes]
}

/// Resultado ya situado en su panel.
struct ResultadoIndiceAjustes: Identifiable, Hashable, Sendable {
    let entrada: EntradaIndiceAjustes
    let panel: String

    var id: String { entrada.id }
    /// A dónde se desplaza: el panel si la entrada lo pide, si no el control.
    var ancla: String { entrada.ancla ?? entrada.id }
}

enum IndiceAjustes {
    /// Minúsculas, sin tildes y con un solo espacio entre palabras.
    nonisolated static func normalizar(_ texto: String) -> String {
        let plegado = texto.folding(
            options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive],
            locale: Locale(identifier: "es"))
        let separado = plegado.lowercased().map { caracter -> Character in
            caracter.isLetter || caracter.isNumber ? caracter : " "
        }
        return String(separado).split(separator: " ").joined(separator: " ")
    }

    /// Entradas cuyo control, panel o términos contienen todos los tokens de la
    /// consulta como principio de palabra. Primero las coincidencias exactas,
    /// después el control o el panel y al final los sinónimos; a igualdad,
    /// el orden en que la pantalla registró los paneles.
    static func buscar(_ consulta: String, en fichas: [FichaIndiceAjustes],
                       limite: Int? = nil) -> [ResultadoIndiceAjustes] {
        let consultaNormalizada = normalizar(consulta)
        guard !consultaNormalizada.isEmpty else { return [] }
        let tokens = consultaNormalizada.split(separator: " ").map(String.init)

        var puntuadas: [(resultado: ResultadoIndiceAjustes, puntos: Int, orden: Int)] = []
        var vistos: Set<String> = []
        var orden = 0
        for ficha in fichas {
            let titulo = normalizar(ficha.titulo)
            for entrada in ficha.entradas {
                orden += 1
                guard vistos.insert(entrada.id).inserted else { continue }
                let control = normalizar(entrada.control)
                let terminos = entrada.terminos.map(normalizar)
                let palabras = (control + " " + titulo + " " + terminos.joined(separator: " "))
                    .split(separator: " ").map(String.init)
                guard tokens.allSatisfy({ token in
                    palabras.contains { $0.hasPrefix(token) }
                }) else { continue }

                let puntos: Int
                if control == consultaNormalizada || titulo == consultaNormalizada
                    || terminos.contains(consultaNormalizada) {
                    puntos = 0
                } else if control.hasPrefix(consultaNormalizada)
                            || titulo.hasPrefix(consultaNormalizada) {
                    puntos = 1
                } else if terminos.contains(where: { $0.hasPrefix(consultaNormalizada) }) {
                    puntos = 2
                } else {
                    puntos = 3
                }
                puntuadas.append((
                    ResultadoIndiceAjustes(entrada: entrada, panel: ficha.titulo),
                    puntos, orden
                ))
            }
        }

        let ordenadas = puntuadas.sorted {
            $0.puntos != $1.puntos ? $0.puntos < $1.puntos : $0.orden < $1.orden
        }.map(\.resultado)
        if let limite { return Array(ordenadas.prefix(max(0, limite))) }
        return ordenadas
    }
}

// MARK: - Registro de fichas

/// Las fichas que la pantalla compone en su rejilla. Se acumulan en orden de
/// lectura para que, a igualdad de puntuación, el resultado siga ese orden.
struct ClaveIndiceAjustes: PreferenceKey {
    static let defaultValue: [FichaIndiceAjustes] = []

    static func reduce(value: inout [FichaIndiceAjustes], nextValue: () -> [FichaIndiceAjustes]) {
        value.append(contentsOf: nextValue())
    }
}

extension View {
    /// Declara la ficha de búsqueda de este panel. Vive junto al panel, no en
    /// una lista central: el buscador solo ve lo que la pantalla registra.
    func fichaAjustes(_ ficha: FichaIndiceAjustes) -> some View {
        preference(key: ClaveIndiceAjustes.self, value: [ficha])
    }

    /// Ancla de un control: destino del desplazamiento y del resaltado temporal.
    func anclaAjuste(_ id: String) -> some View {
        self.id(id).modifier(ResaltadoAjusteBrida(id: id))
    }
}

/// Resaltado temporal del control encontrado: relleno discreto y el mismo
/// borde de foco de 2 pt que usa la app. No mueve nada ni cambia el tamaño.
private struct ResaltadoAjusteBrida: ViewModifier {
    let id: String
    @Environment(\.ajusteResaltado) private var resaltado
    @Environment(\.reducirMovimientoBrida) private var reducir

    private var activo: Bool { resaltado == id }

    func body(content: Content) -> some View {
        content
            .background(activo ? Estilo.relleno : Color.clear, in: Estilo.forma(.control))
            .overlay {
                if activo {
                    Estilo.forma(.control)
                        .strokeBorder(Estilo.acento, lineWidth: Estilo.grosorFoco)
                        .padding(-3)
                        .allowsHitTesting(false)
                }
            }
            .animation(MovimientoBrida.fundido(.estandar, reducir: reducir), value: activo)
    }
}

extension EnvironmentValues {
    /// Ancla que el buscador acaba de encontrar; el control con ese id se resalta.
    @Entry var ajusteResaltado: String? = nil
}
