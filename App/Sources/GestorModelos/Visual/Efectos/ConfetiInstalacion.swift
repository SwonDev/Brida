//
//  ConfetiInstalacion.swift — confirmación única y silenciosa
//
//  Solo se dispara cuando un trabajo pasa, con la fila ya en pantalla, de «en
//  curso» a instalación terminada y verificada: nunca al abrir, refrescar o
//  reconstruir la fila. El estallido lo mide el reloj (TimelineView), no un
//  contador de fotogramas: si la ventana deja de dibujar, al volver ya ha
//  terminado y no queda ninguna partícula congelada sobre la barra.
//  Diez cuadrados con trayectorias predefinidas, 0,28 s y sin física; con
//  Reducir movimiento no se dibuja ninguna partícula.
//

import GestorModelosCore
import SwiftUI

enum EstadoDescarga {
    /// Transferencia al 100 % no basta: hace falta estado terminal y hash
    /// verificado para celebrar algo que el backend ya confirmó.
    static func instalacionVerificada(_ descarga: Descarga) -> Bool {
        guard PresentacionDescargas.esCompletada(descarga.estado), !descarga.archivos.isEmpty else { return false }
        return descarga.archivos.allSatisfy { archivo in
            archivo.sha256Esperado == nil || archivo.sha256Verificado
        }
    }
}

/// Una pieza del estallido, en fracciones del tamaño de la capa.
struct ParticulaConfeti: Equatable {
    let fraccionX: CGFloat
    let fraccionY: CGFloat
    /// Caída extra en puntos (gravedad del estallido).
    let caida: CGFloat
    let lado: CGFloat
    let opacidad: Double
}

/// Trayectorias fijas, sin azar ni aleatoriedad por fotograma.
enum ConfetiInicio {
    static let cuadrados: [(x: CGFloat, y: CGFloat, lado: CGFloat)] = [
        (-0.42, -0.38, 3), (-0.24, -0.52, 4), (-0.08, -0.44, 3), (0.12, -0.55, 4),
        (0.32, -0.40, 3), (0.46, -0.28, 4), (0.26, -0.18, 3), (-0.34, -0.14, 4),
        (-0.14, -0.24, 3), (0.08, -0.12, 3)
    ]
    /// Duración del estallido, en segundos.
    static let duracion: TimeInterval = 0.28
    /// Caída total al final del estallido, en puntos.
    static let caidaTotal: CGFloat = 18

    /// Fracción de tiempo transcurrida (0...1) para un instante dado. El
    /// margen absorbe el redondeo de `Date` en el borde de la ventana.
    static func avance(desde inicio: Date, ahora: Date) -> CGFloat {
        let transcurrido = ahora.timeIntervalSince(inicio)
        if transcurrido <= 0 { return 0 }
        if transcurrido >= duracion - 1e-6 { return 1 }
        return CGFloat(transcurrido / duracion)
    }

    /// Piezas que se pintan en un instante. Fuera de la ventana del estallido
    /// no hay ninguna: la barra queda quieta y no aparecen cuadrados sueltos
    /// encima de los bloques.
    static func piezas(desde inicio: Date, ahora: Date, reduceMovimiento: Bool) -> [ParticulaConfeti] {
        guard !reduceMovimiento, ahora >= inicio else { return [] }
        let t = avance(desde: inicio, ahora: ahora)
        guard t < 1 else { return [] }
        return cuadrados.map { pieza in
            ParticulaConfeti(
                fraccionX: pieza.x * (0.4 + t),
                fraccionY: pieza.y * (0.4 + t),
                caida: t * t * caidaTotal,
                lado: pieza.lado,
                opacidad: 1 - Double(t)
            )
        }
    }
}

/// Registro de la sesión: qué trabajos ya se vieron y cuáles ya celebraron.
/// Evita que al abrir o reconstruir la fila se repita un estallido que ocurrió
/// antes de mirar («no se vuelve a disparar al navegar o refrescar»).
@Observable
@MainActor
final class Celebraciones {
    static let compartida = Celebraciones()

    /// Último estado visto de cada trabajo: solo un `false → true` celebra.
    private var observadas: [String: Bool] = [:]
    private var celebradas: Set<String> = []
    /// Tope de memoria: una sesión larga no acumula identificadores sin fin.
    private var orden: [String] = []
    static let maximo = 4096

    /// `true` solo en el tránsito de un trabajo ya visto sin verificar a
    /// verificado, y una única vez por trabajo.
    func debeCelebrar(clave: String, verificado: Bool) -> Bool {
        let anterior = observadas[clave]
        registrar(clave, verificado: verificado)
        guard verificado, anterior == false, !celebradas.contains(clave) else { return false }
        celebradas.insert(clave)
        return true
    }

    /// Las pruebas parten de un registro limpio.
    func reiniciar() {
        observadas.removeAll()
        celebradas.removeAll()
        orden.removeAll()
    }

    private func registrar(_ clave: String, verificado: Bool) {
        if observadas[clave] == nil {
            orden.append(clave)
        }
        observadas[clave] = verificado
        if orden.count > Self.maximo {
            let vieja = orden.removeFirst()
            observadas.removeValue(forKey: vieja)
            celebradas.remove(vieja)
        }
    }
}

/// Programa del estallido: 30 Hz mientras dura y pausado en reposo. Se
/// construye aquí para no repartir curvas de animación por las vistas.
private enum ProgramaConfeti {
    static func pausado(_ pausado: Bool) -> AnimationTimelineSchedule {
        AnimationTimelineSchedule(minimumInterval: 1.0 / 30.0, paused: pausado)
    }
}

struct ConfetiInstalacion: View {
    let clave: String
    let verificado: Bool

    @State private var inicio: Date?

    /// También cuenta el paso a verificado con la fila ya delante, que es cuando se celebra.
    private struct Momento: Hashable { let clave: String; let verificado: Bool }
    @Environment(\.reducirMovimientoBrida) private var reducir

    var body: some View {
        // Sin disparo no hay capa ni fotograma: en reposo el coste es cero.
        let desde = inicio
        return TimelineView(ProgramaConfeti.pausado(desde == nil)) { contexto in
            if let desde {
                let piezas = ConfetiInicio.piezas(desde: desde, ahora: contexto.date, reduceMovimiento: reducir)
                if !piezas.isEmpty {
                    Canvas { contexto, tamano in
                        let centro = CGPoint(x: tamano.width / 2, y: tamano.height / 2)
                        for pieza in piezas {
                            let x = centro.x + pieza.fraccionX * tamano.width
                            let y = centro.y + pieza.fraccionY * tamano.height + pieza.caida
                            let rect = CGRect(x: x - pieza.lado / 2, y: y - pieza.lado / 2,
                                              width: pieza.lado, height: pieza.lado)
                            contexto.fill(Path(rect), with: .color(Estilo.estadoActivo.opacity(pieza.opacidad)))
                        }
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
        }
        .task(id: Momento(clave: clave, verificado: verificado)) {
            guard Celebraciones.compartida.debeCelebrar(clave: clave, verificado: verificado),
                  !reducir else { return }
            inicio = Date()
            // El reloj manda: aunque este `sleep` llegue tarde, `piezas`
            // devuelve vacío al pasar la ventana y el lienzo se retira.
            try? await Task.sleep(for: .seconds(ConfetiInicio.duracion + 0.05))
            inicio = nil
        }
    }
}
