//
//  CicloVidaEfecto.swift — condiciones compartidas de los efectos
//
//  Una pieza visual solo dibuja si está activa, visible y puede animarse.
//  La decisión es una función pura y se prueba sin AppKit; el controlador la
//  aplica y el programador solo recibe fotogramas en el modo `animado`.
//  En reposo no queda temporizador, ni lease de protagonismo ni muestra de
//  señal: el coste incremental del componente es 0,00 %.
//

import Foundation
import Observation
import AppKit
import SwiftUI

/// Resultado de aplicar las condiciones compartidas a una pieza visual.
enum ModoDibujoEfecto: String, Sendable, Equatable {
    /// Sin actividad, fuera de pantalla o sin protagonismo: cero fotogramas.
    case detenido
    /// Con Reducir movimiento: una única imagen estable, sin bucle.
    case estatico
    /// Activo, visible y con el protagonismo compartido.
    case animado

    /// Solo el modo animado programa fotogramas; el estático dibuja una vez.
    var programaFotogramas: Bool { self == .animado }

    var descripcion: String {
        switch self {
        case .detenido: TextosZona02d.t("ciclo.detenido")
        case .estatico: TextosZona02d.t("ciclo.estatico")
        case .animado: TextosZona02d.t("ciclo.animado")
        }
    }
}

/// Entradas que el anfitrión de la vista resuelve antes de dibujar.
struct CondicionesEfecto: Sendable, Equatable {
    var actividad: Bool
    var visible: Bool
    var reduceMovimiento: Bool
    var protagonista: Bool

    /// Resolución canónica, compartida por todos los efectos.
    var modo: ModoDibujoEfecto {
        guard actividad, visible else { return .detenido }
        if reduceMovimiento { return .estatico }
        return protagonista ? .animado : .detenido
    }
}

/// Frontera del bucle de dibujo. El controlador solo lo arranca en `animado`
/// y lo detiene en cuanto deja de serlo; las pruebas inyectan un doble que
/// cuenta arranques, paradas y fotogramas sin depender de AppKit.
@MainActor
protocol ProgramadorFotogramasEfecto: AnyObject {
    var enMarcha: Bool { get }
    func conectar(_ vista: NSView)
    func iniciar(ritmoHz: Double, paso: @escaping @MainActor () -> Void)
    func detener()
}

extension ProgramadorFotogramasEfecto {
    func conectar(_ vista: NSView) {}
}

/// Asegura que la inicialización de Metal termine antes de registrar el reloj
/// de pantalla. Crear el CADisplayLink antes del pipeline puede dejar su primer
/// vencimiento atrasado si la compilación síncrona ocupa el hilo principal.
@MainActor
enum OrdenConexionVistaEfecto {
    static func instalar(
        prepararMotor: () -> Void,
        precalentarMotor: @escaping () -> Void,
        diferir: (@escaping @MainActor () -> Void) -> Void,
        esperarPresentacion: @escaping (@escaping @MainActor () -> Void) -> Void,
        conectarCiclo: @escaping @MainActor () -> Void
    ) {
        prepararMotor()
        diferir {
            precalentarMotor()
            esperarPresentacion(conectarCiclo)
        }
    }
}

/// Programador real: un temporizador de `RunLoop.main` con destino débil.
/// El selector ya se ejecuta en el hilo principal, así que invoca el paso de
/// forma síncrona y evita crear una tarea Swift por cada fotograma. Nunca
/// retiene al controlador; el ritmo se limita a 120 Hz.
@MainActor
final class ProgramadorTemporizadorEfecto: ProgramadorFotogramasEfecto {
    private(set) var enMarcha = false
    private var temporizador: Timer?
    private var destino: DestinoFotograma?

    func iniciar(ritmoHz: Double, paso: @escaping @MainActor () -> Void) {
        detener()
        let destino = DestinoFotograma()
        destino.alPaso = paso
        let intervalo = 1 / min(120, max(1, ritmoHz))
        let temporizador = Timer.scheduledTimer(
            timeInterval: intervalo,
            target: destino,
            selector: #selector(DestinoFotograma.paso),
            userInfo: nil,
            repeats: true
        )
        // No permitir que el sistema acumule la tolerancia en el borde de 60 Hz:
        // el render debe poder seguir la cadencia de la pantalla.
        temporizador.tolerance = 0
        RunLoop.main.add(temporizador, forMode: .common)
        self.destino = destino
        self.temporizador = temporizador
        enMarcha = true
    }

    func detener() {
        temporizador?.invalidate()
        temporizador = nil
        destino?.alPaso = nil
        destino = nil
        enMarcha = false
    }

    isolated deinit { temporizador?.invalidate() }
}

/// Intermediario débil: `Timer` retiene al destino, pero el destino no debe
/// retener al programador ni al controlador que dibuja.
@MainActor
private final class DestinoFotograma: NSObject {
    var alPaso: (@MainActor () -> Void)?

    @objc func paso() {
        guard let alPaso else { return }
        alPaso()
    }
}

/// Observa actividad, visibilidad, Reducir movimiento y protagonismo, y
/// mantiene el modo de dibujo. Sustituye el estado anterior al ocultarse para
/// que, al volver, no se muestre audio ni progreso antiguo.
@Observable
@MainActor
final class ControladorCicloEfecto {
    private(set) var actividad = false
    private(set) var visible = false
    private(set) var reduceMovimiento = false
    private(set) var ventanaVisible = true
    private(set) var modo: ModoDibujoEfecto = .detenido

    @ObservationIgnored private let anfitrion: AnfitrionEfectos
    @ObservationIgnored private let programador: any ProgramadorFotogramasEfecto
    @ObservationIgnored private var arrendamiento: ArrendamientoEfecto?
    @ObservationIgnored private var idEspera: UUID?
    @ObservationIgnored private var ritmoHz: Double = 60
    @ObservationIgnored private var paso: (@MainActor () -> Void)?

    init(anfitrion: AnfitrionEfectos = .compartido,
         programador: any ProgramadorFotogramasEfecto = ProgramadorTemporizadorEfecto()) {
        self.anfitrion = anfitrion
        self.programador = programador
    }

    /// Condiciones que se entregan a la vista para que pinte el estado
    /// accesible y la variante estática o animada correspondiente.
    var condiciones: CondicionesEfecto {
        CondicionesEfecto(
            actividad: actividad,
            visible: visible && ventanaVisible,
            reduceMovimiento: reduceMovimiento,
            protagonista: arrendamiento != nil
        )
    }

    /// Registra el cierre que dibuja un fotograma. Se llama al aparecer la
    /// vista; al desaparecer se suelta para no retener trabajo.
    func configurar(ritmoHz: Double = 60, paso: @escaping @MainActor () -> Void) {
        self.ritmoHz = ritmoHz
        self.paso = paso
        recalcular(forzar: true)
    }

    func aparecer() {
        visible = true
        recalcular()
    }

    func desaparecer() {
        visible = false
        actividad = false
        paso = nil
        recalcular()
    }

    func actualizar(actividad: Bool) {
        self.actividad = actividad
        recalcular()
    }

    /// Una pieza puede seguir montada en una vista con desplazamiento aunque
    /// ya no interseque la zona visible; el detector de la caja actualiza esta
    /// condición sin apagar la tarea anfitriona.
    func actualizar(visible: Bool) {
        self.visible = visible
        recalcular()
    }

    func actualizar(reduceMovimiento: Bool) {
        self.reduceMovimiento = reduceMovimiento
        recalcular()
    }

    /// Visibilidad de la ventana: oclusión, minimizado, app oculta o pantalla
    /// dormida. La decide el observador de AppKit o el `scenePhase`.
    func actualizar(ventanaVisible: Bool) {
        self.ventanaVisible = ventanaVisible
        recalcular()
    }

    /// Vincula el programador a la vista real para sincronizarlo con su pantalla.
    func conectar(_ vista: NSView) {
        programador.conectar(vista)
    }

    private func recalcular(forzar: Bool = false) {
        // El protagonismo se pide solo cuando haría falta animar. Con Reducir
        // movimiento basta un fotograma y no se ocupa el hueco compartido.
        let puedeAnimar = actividad && visible && ventanaVisible && !reduceMovimiento
        anfitrion.cancelarEspera(idEspera)
        idEspera = nil
        if puedeAnimar, arrendamiento == nil {
            if let conseguido = anfitrion.solicitarProtagonismo() {
                arrendamiento = conseguido
            } else {
                idEspera = anfitrion.registrarEspera { [weak self] in self?.recalcular() }
            }
        } else if !puedeAnimar {
            arrendamiento = nil
        }

        let nuevo = condiciones.modo
        if nuevo != modo || forzar {
            modo = nuevo
            aplicar(nuevo)
        }
    }

    private func aplicar(_ modo: ModoDibujoEfecto) {
        switch modo {
        case .animado:
            guard let paso else {
                programador.detener()
                return
            }
            programador.iniciar(ritmoHz: ritmoHz, paso: paso)
        case .estatico:
            programador.detener()
            paso?()
        case .detenido:
            programador.detener()
        }
    }
}
