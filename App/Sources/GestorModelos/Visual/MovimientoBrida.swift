//
//  MovimientoBrida.swift — lenguaje de movimiento de Brida
//
//  Único sitio donde se escriben duraciones y curvas. El resto de archivos
//  pide un token («rápido», «estándar», «entrada», «salida») y la variante
//  con Reducir movimiento: fundido o nada. La curva la pone el carácter del
//  tema (`CaracterMovimiento`), siempre sin rebote, por debajo de 300 ms y
//  retomando desde el valor actual si se interrumpe.
//
//  Solo se anima ante eventos (hover, pulsación, cambio de estado). En
//  reposo no queda ninguna animación activa: lo comprueba el contador de
//  depuración, que solo dibuja su lectura con `--contador-movimiento`.
//

import AppKit
import GestorModelosCore
import OSLog
import SwiftUI

enum MovimientoBrida {
    /// Cómo se mueve el tema actual. Es el único punto donde un tema elige su movimiento.
    static var caracter: CaracterMovimiento { Estilo.ficha.movimiento }

    // MARK: - Tokens (segundos)

    /// Hover, pulsación y fundidos de contenido.
    static var rapido: Double { Token.rapido.duracion }
    /// Cambios de estado en el sitio: indicador de selección.
    static var estandar: Double { Token.estandar.duracion }
    /// Algo que aparece o se despliega.
    static var entrada: Double { Token.entrada.duracion }
    /// Algo que se va o se pliega: más corto que la entrada.
    static var salida: Double { Token.salida.duracion }

    /// Escala de la pulsación en filas y botones.
    static var escalaPulsacion: CGFloat { caracter.escalaPulsacion }
    /// Puntos que recorre algo al entrar.
    static var recorrido: CGFloat { caracter.recorrido }

    enum Token: CaseIterable, Sendable {
        case rapido, estandar, entrada, salida

        /// Segundos antes de aplicar el ritmo del carácter.
        var base: Double {
            switch self {
            case .rapido: TiemposMovimiento.rapido
            case .estandar: TiemposMovimiento.estandar
            case .entrada: TiemposMovimiento.entrada
            case .salida: TiemposMovimiento.salida
            }
        }

        var duracion: Double { MovimientoBrida.caracter.duracion(base) }
    }

    /// La curva del token: sin rebote y a la duración de su carácter.
    static func muelle(_ token: Token, caracter: CaracterMovimiento = MovimientoBrida.caracter) -> Animation {
        caracter.animacion(token.base)
    }

    /// Movimiento (posición, tamaño, escala): con Reducir movimiento, nada.
    static func movimiento(_ token: Token, reducir: Bool,
                           caracter: CaracterMovimiento = MovimientoBrida.caracter) -> Animation? {
        reducir ? nil : muelle(token, caracter: caracter)
    }

    /// Fundido (opacidad o color): se conserva con Reducir movimiento, corto.
    static func fundido(_ token: Token, reducir: Bool,
                        caracter: CaracterMovimiento = MovimientoBrida.caracter) -> Animation {
        reducir ? .easeOut(duration: TiemposMovimiento.rapido) : muelle(token, caracter: caracter)
    }

    /// Un gesto protagonista entero, ida y vuelta. Avanza por igual: la forma la da cada gesto.
    static var gesto: Animation { .linear(duration: CaracterMovimiento.maximo) }

    /// `true` si lo que pasa ahora lo ha causado una tecla: lo del teclado no se anima.
    static var desdeTeclado: Bool {
        guard let evento = NSApp?.currentEvent, evento.type == .keyDown else { return false }
        // `currentEvent` guarda el último evento aunque ya se haya atendido.
        return ProcessInfo.processInfo.systemUptime - evento.timestamp < 0.25
    }

    /// Cambia sin animar lo propio, pero deja que quien escucha el cambio anime lo suyo.
    static func sinAnimar(_ cambios: () -> Void) {
        withTransaction(Transaction(animation: nil), cambios)
    }

    /// Ida y vuelta sin fin, para lo que está cargando. Solo se aplica a la opacidad (`.animation(_:body:)`).
    static func pulso(semiciclo: Double) -> Animation { .easeInOut(duration: semiciclo).repeatForever(autoreverses: true) }

    // MARK: - Ejecución contada

    /// Aplica `cambios` con la animación dada y la cuenta como activa hasta
    /// que SwiftUI la retira. Con `nil` el cambio es instantáneo y no cuenta.
    static func animar(_ animacion: Animation?, _ cambios: () -> Void, alTerminar: @escaping @MainActor () -> Void = {}) {
        guard let animacion else {
            var sin = Transaction(animation: nil)
            sin.disablesAnimations = true
            withTransaction(sin, cambios)
            alTerminar()
            return
        }
        ContadorMovimiento.compartido.empieza()
        withAnimation(animacion, completionCriteria: .removed, cambios) {
            ContadorMovimiento.compartido.termina()
            alTerminar()
        }
    }
}

// MARK: - Contador de depuración

/// Animaciones de interfaz en curso (el fondo de Metal no cuenta). Cada
/// `MovimientoBrida.animar` suma al empezar y resta cuando SwiftUI retira la
/// animación. En reposo debe ser 0; al volver a 0 se anota en el registro.
@Observable
@MainActor
final class ContadorMovimiento {
    static var compartido: ContadorMovimiento { EstadoPorTarea.dePrueba?.contadorMovimiento ?? base }
    private static let base = ContadorMovimiento()

    private(set) var activas = 0
    /// Total desde el arranque, para ver que las interacciones sí se cuentan.
    private(set) var total = 0

    @ObservationIgnored
    private let registro = Logger(subsystem: "Brida", category: "movimiento")

    func empieza() {
        activas += 1
        total += 1
    }

    func termina() {
        activas = max(0, activas - 1)
        if activas == 0 { registro.debug("Movimiento en reposo tras \(self.total) animaciones") }
    }

    /// Solo con `--contador-movimiento`: la lectura no se dibuja en uso normal.
    static let visible = CommandLine.arguments.contains("--contador-movimiento")
}

/// Lectura del contador en una esquina, sin recibir clics.
struct LecturaContadorMovimiento: View {
    private let contador = ContadorMovimiento.compartido

    var body: some View {
        Text(TextosZona02d.t("movimiento.anim-total", "\(contador.activas)", "\(contador.total)"))
            .font(Estilo.mono(11))
            .monospacedDigit()
            .foregroundStyle(contador.activas == 0 ? Estilo.textoSecundario : Estilo.acento)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Estilo.fondo)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

// MARK: - Pulsación y hover del armazón

/// Botón plano del armazón: relleno de hover con fundido rápido y pulsación
/// a 0,98. Pulsar es rápido; soltar, estándar. Sin escala con Reducir
/// movimiento. El estilo no dibuja fondo propio si `rellenoHover` es falso
/// (las filas de navegación pintan el suyo).
struct EstiloPulsacionBrida: PrimitiveButtonStyle {
    var rellenoHover = true
    var mostrarFoco = true

    func makeBody(configuration: Configuration) -> some View {
        BotonConFocoBrida(configuration: configuration) { interior, enfocado in
            CuerpoPulsacion(configuration: interior, rellenoHover: rellenoHover, conAro: enfocado && mostrarFoco)
        }
    }
}

struct CuerpoPulsacion: View {
    let configuration: ButtonStyleConfiguration
    let rellenoHover: Bool
    let conAro: Bool
    @Environment(\.reducirMovimientoBrida) private var reducir
    @Environment(\.bordesVisiblesBrida) private var bordesVisibles
    @Environment(\.isEnabled) private var activo
    @State private var encima = false

    var body: some View {
        configuration.label
            .fondoDeFila(rellenoHover && encima && activo)
            // El aro o el borde, nunca los dos: una sola capa.
            .overlay {
                if conAro {
                    AnilloFocoBrida(visible: true)
                } else if bordesVisibles {
                    // Un botón sin caja propia solo se distingue de un texto por este borde.
                    Estilo.forma(.control).strokeBorder(Estilo.bordeControl, lineWidth: 1)
                        .allowsHitTesting(false)
                }
            }
            .pulsacionBrida(configuration.isPressed && activo)
            .onHover { dentro in
                guard rellenoHover else { return }
                MovimientoBrida.animar(MovimientoBrida.fundido(.rapido, reducir: reducir)) { encima = dentro }
            }
    }
}

// MARK: - Piezas compartidas

private struct PulsacionBrida: ViewModifier {
    let pulsado: Bool
    @Environment(\.reducirMovimientoBrida) private var reducir

    func body(content: Content) -> some View {
        content
            .scaleEffect(pulsado && !reducir ? MovimientoBrida.escalaPulsacion : 1)
            .animation(MovimientoBrida.movimiento(pulsado ? .rapido : .estandar, reducir: reducir), value: pulsado)
    }
}

private struct CifraViva<Valor: Equatable>: ViewModifier {
    let valor: Valor
    let numero: Double?
    @Environment(\.reducirMovimientoBrida) private var reducir

    func body(content: Content) -> some View {
        content
            .contentTransition(reducir ? .identity : numero.map { .numericText(value: $0) } ?? .numericText())
            .animation(MovimientoBrida.movimiento(.estandar, reducir: reducir), value: valor)
    }
}

private struct CambioDeEstado<Valor: Equatable>: ViewModifier {
    let valor: Valor
    @Environment(\.reducirMovimientoBrida) private var reducir

    func body(content: Content) -> some View {
        content
            .contentTransition(.opacity)
            .animation(MovimientoBrida.fundido(.estandar, reducir: reducir), value: valor)
    }
}

private struct ReordenBrida<Orden: Equatable>: ViewModifier {
    let orden: Orden
    @Environment(\.reducirMovimientoBrida) private var reducir

    func body(content: Content) -> some View {
        content.animation(MovimientoBrida.movimiento(.estandar, reducir: reducir), value: orden)
    }
}

extension View {
    /// Cede un poco mientras se pulsa y vuelve al soltar.
    func pulsacionBrida(_ pulsado: Bool) -> some View { modifier(PulsacionBrida(pulsado: pulsado)) }

    /// Una cifra que cambia rueda hasta la nueva; solo se mueven los dígitos que cambian.
    func cifraViva<Valor: Equatable>(_ valor: Valor, numero: Double? = nil) -> some View {
        modifier(CifraViva(valor: valor, numero: numero))
    }

    /// Texto, icono o color que pasan de un estado a otro sin saltar.
    func cambioDeEstado<Valor: Equatable>(_ valor: Valor) -> some View { modifier(CambioDeEstado(valor: valor)) }

    /// Las filas van a su sitio nuevo cuando cambia el orden. Para listas cortas o por tramos visibles.
    func reordenBrida<Orden: Equatable>(_ orden: Orden) -> some View { modifier(ReordenBrida(orden: orden)) }
}

/// Cuándo merece la pena mover las filas de una lista larga. Solo existen las que se ven: si el orden nuevo trae
/// otras, no hay recorrido que enseñar, y la lista se vaciaba y volvía a aparecer. Entonces cambia en seco.
enum RecolocacionLista {
    static let aLaVista = 12

    /// `true` si al menos la mitad de lo que se veía sigue a la vista.
    static func seSigue(de antes: [String], a despues: [String]) -> Bool {
        guard !antes.isEmpty else { return false }
        return Set(antes).intersection(despues).count * 2 >= antes.count
    }
}

// MARK: - Entradas y salidas
//
// Con «Reducir movimiento» en macOS, SwiftUI cambia por un fundido toda transición que declare moverse, y lo
// declaran todas por defecto. Quien elige «Completo» en Brida se quedaría sin ellas. Las de aquí dicen que no
// se mueven y cada vista decide con `reducirMovimientoBrida`; `.move`, `.scale`, `.slide` y `.push` no se usan.

/// Lo que se va deja de verse en el primer fotograma. `.identity` no sirve: conserva la vista hasta que
/// acaba la animación de lo que entra, y se leen las dos a la vez.
struct SaleEnSeco: Transition {
    static let properties = TransitionProperties(hasMotion: false)

    func body(content: Content, phase: TransitionPhase) -> some View {
        content.modifier(TodoONada(presencia: phase == .didDisappear ? 0 : 1))
    }
}

/// Entera o nada: en cuanto la animación se aparta de 1, deja de verse. Quitar la animación de la
/// transacción no basta, porque una transición lleva la suya.
private struct TodoONada: ViewModifier, Animatable {
    var presencia: Double
    var animatableData: Double {
        get { presencia }
        set { presencia = newValue }
    }

    func body(content: Content) -> some View { content.opacity(presencia >= 1 ? 1 : 0) }
}

/// Entra fundiéndose desde unos puntos de distancia; el sentido dice de dónde viene.
struct EntraDesde: Transition {
    static let properties = TransitionProperties(hasMotion: false)

    let desplazamiento: CGSize

    func body(content: Content, phase: TransitionPhase) -> some View {
        content
            .opacity(phase.isIdentity ? 1 : 0)
            .offset(phase.isIdentity ? .zero : desplazamiento)
    }
}

/// Aparece creciendo un poco desde su centro: para lo que no sale de ningún botón, como una hoja.
struct CreceAlAparecer: Transition {
    static let properties = TransitionProperties(hasMotion: false)

    static let escalaInicial: CGFloat = 0.98

    func body(content: Content, phase: TransitionPhase) -> some View {
        content
            .opacity(phase.isIdentity ? 1 : 0)
            .scaleEffect(phase.isIdentity ? 1 : Self.escalaInicial)
    }
}

extension AnyTransition {
    static func entraDesde(_ borde: Edge, reducir: Bool) -> AnyTransition {
        guard !reducir else { return .opacity }
        let puntos = MovimientoBrida.recorrido
        let desplazamiento = switch borde {
        case .top: CGSize(width: 0, height: -puntos)
        case .bottom: CGSize(width: 0, height: puntos)
        case .leading: CGSize(width: -puntos, height: 0)
        case .trailing: CGSize(width: puntos, height: 0)
        }
        return AnyTransition(EntraDesde(desplazamiento: desplazamiento))
    }

    /// Aviso que sube desde el borde de abajo y se va fundiéndose.
    static func aviso(reducir: Bool) -> AnyTransition {
        .asymmetric(insertion: .entraDesde(.bottom, reducir: reducir), removal: .opacity)
    }
}
