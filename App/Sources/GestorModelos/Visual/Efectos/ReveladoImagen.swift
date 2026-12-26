//
//  ReveladoImagen.swift — revelado por cuadros de una imagen recién hecha
//
//  La imagen la aporta quien ya gestiona el resultado de Estudio; aquí solo se revela una vez, cuando ya
//  está leída, y se queda quieta. Lo dibuja la tarjeta gráfica sobre la vista existente: no se guarda
//  ninguna copia ni queda nada en marcha al terminar.
//

import GestorModelosCore
import SwiftUI

/// Las que ya se han revelado: volver a la vista o filtrar la galería no lo repite.
@MainActor
final class RegistroRevelado {
    static let compartido = RegistroRevelado()
    static let maximo = 512

    private var vistas: Set<String> = []
    private var orden: [String] = []

    /// `true` solo la primera vez que se pregunta por esa imagen.
    func estrenar(_ clave: String) -> Bool {
        guard vistas.insert(clave).inserted else { return false }
        orden.append(clave)
        if orden.count > Self.maximo { vistas.remove(orden.removeFirst()) }
        return true
    }

    func yaVista(_ clave: String) -> Bool { vistas.contains(clave) }
}

/// Envuelve la vista real de la imagen. `clave` identifica su llegada: cambia solo con una salida nueva.
struct ReveladoImagen<Contenido: View>: View {
    /// Lado de cada cuadro, en puntos: el doble que el del fondo, porque una imagen llena más sitio.
    static var lado: Double { 8 }

    let clave: String
    private let registro: RegistroRevelado
    private let contenido: (_ alLeerse: @escaping () -> Void) -> Contenido

    @State private var progreso: Double
    @State private var clavePuesta: String
    @Environment(\.reducirMovimientoBrida) private var reducir

    init(clave: String, registro: RegistroRevelado = .compartido,
         @ViewBuilder contenido: @escaping (_ alLeerse: @escaping () -> Void) -> Contenido) {
        self.clave = clave
        self.registro = registro
        self.contenido = contenido
        // Tapada desde el primer fotograma: si empezara a la vista, se vería entera, desaparecería y volvería.
        _progreso = State(initialValue: registro.yaVista(clave) ? 1 : 0)
        _clavePuesta = State(initialValue: clave)
    }

    var body: some View {
        // Una clave nueva se tapa en este mismo fotograma, sin esperar a `onChange`.
        let avance = clavePuesta == clave || registro.yaVista(clave) ? progreso : 0
        contenido { revelar() }
            // Cada llegada es una vista nueva y avisa siempre; si no, la misma imagen con otra clave se quedaría tapada.
            .id(clave)
            .revelaPorCuadros(reducir ? 1 : avance, lado: Self.lado)
            .onChange(of: clave) { _, nueva in
                clavePuesta = nueva
                progreso = registro.yaVista(nueva) ? 1 : 0
            }
    }

    private func revelar() {
        guard registro.estrenar(clave), !reducir else { progreso = 1; return }
        progreso = 0
        withAnimation(MovimientoBrida.muelle(.entrada)) { progreso = 1 }
    }
}
