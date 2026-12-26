//
//  MontajePorTandas.swift — una sección se monta de arriba abajo, una pieza por fotograma
//
//  Montar una sección de golpe paraba la ventana entre 40 y 270 ms: SwiftUI crea, mide y dibuja todo lo que contiene en la
//  misma vuelta. Aquí cada pieza espera su turno y el reloj de la pantalla reparte uno por fotograma, así que entre pieza y
//  pieza la app atiende al puntero, a las teclas y a la animación de entrada. No hay esqueletos: lo que ya se sabe se ve
//  mientras la sección termina de aparecer.
//

import AppKit
import QuartzCore
import SwiftUI

/// Los turnos de toda la app. Uno por aviso del reloj de la pantalla; si lo montado ha costado poco, dos, cuatro u ocho.
@MainActor
final class TurnosMontaje: NSObject {
    static let compartido = TurnosMontaje()

    private final class Espera {
        let nivel: Int
        var seguir: CheckedContinuation<Void, Never>?
        init(nivel: Int) { self.nivel = nivel }
    }

    /// Con menos que esto por fotograma, cabe otra pieza.
    private static let holgura = 3.0

    /// Cuándo empezó a montarse la sección que se ve.
    private var estreno: CFTimeInterval = 0
    private var cola: [Espera] = []
    private var enlace: CADisplayLink?
    private var respaldo: Task<Void, Never>?
    private var ultimoAviso: CFTimeInterval = 0
    private var procesador = 0.0
    private var porAviso = 1
    /// Cuántas pilas se están llenando en cada profundidad.
    private var llenando: [Int: Int] = [:]

    /// Vuelve cuando le toca. Lo que va dentro de una pieza ya montada (`nivel` mayor) pasa antes que la pieza siguiente:
    /// así se llena de arriba abajo.
    func esperar(nivel: Int = 0) async {
        let espera = Espera(nivel: nivel)
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuacion in
                guard !Task.isCancelled else { return continuacion.resume() }
                espera.seguir = continuacion
                cola.append(espera)
                arrancar()
            }
        } onCancel: {
            Task { @MainActor in self.soltar(espera) }
        }
    }

    /// Mientras una pila se llena, lo de fuera espera: entre pieza y pieza no está en la cola, y sin esto se le colaban.
    func empiezaPila(nivel: Int) { llenando[nivel, default: 0] += 1 }

    func acabaPila(nivel: Int) {
        llenando[nivel, default: 1] -= 1
        if llenando[nivel] == 0 { llenando[nivel] = nil }
    }

    func empiezaSeccion() { estreno = CACurrentMediaTime() }

    /// Lo que sale porque la persona acaba de pulsar algo en una sección ya abierta sale entero: es la respuesta a su gesto.
    var deUnaVez: Bool {
        guard CACurrentMediaTime() - estreno > 0.8, let evento = NSApp?.currentEvent,
              [.keyDown, .leftMouseDown, .leftMouseUp].contains(evento.type) else { return false }
        return ProcessInfo.processInfo.systemUptime - evento.timestamp < 0.3
    }

    private func soltar(_ espera: Espera) {
        cola.removeAll { $0 === espera }
        espera.seguir?.resume()
        espera.seguir = nil
    }

    private func arrancar() {
        guard respaldo == nil else { return }
        porAviso = 1
        procesador = Self.procesadorDelHilo()
        ultimoAviso = CACurrentMediaTime()
        if enlace == nil {
            enlace = NSScreen.main?.displayLink(target: self, selector: #selector(avisar))
            enlace?.add(to: .main, forMode: .common)
        }
        enlace?.isPaused = false
        // Con la pantalla apagada o sin pantalla no hay reloj, y la sección tiene que montarse igual.
        respaldo = Task { [weak self] in
            while let self, !cola.isEmpty {
                try? await Task.sleep(for: .milliseconds(100))
                guard CACurrentMediaTime() - ultimoAviso > 0.09 else { continue }
                repartir()
            }
            self?.parar()
        }
    }

    private func parar() {
        respaldo = nil
        enlace?.isPaused = true
        if !cola.isEmpty { arrancar() }
    }

    @objc private func avisar() { repartir() }

    private func repartir() {
        let ahora = Self.procesadorDelHilo()
        porAviso = ahora - procesador < Self.holgura ? min(8, porAviso * 2) : 1
        procesador = ahora
        ultimoAviso = CACurrentMediaTime()
        // Los de más adentro y, entre iguales, los que llegaron primero. Los de fuera esperan aunque sobre sitio.
        guard let nivel = cola.map(\.nivel).max(), nivel >= llenando.keys.max() ?? 0 else { return }
        for _ in 0..<porAviso {
            guard let sitio = cola.firstIndex(where: { $0.nivel == nivel }) else { return }
            let espera = cola.remove(at: sitio)
            espera.seguir?.resume()
            espera.seguir = nil
        }
    }

    /// Milisegundos que lleva gastados el hilo principal: no crecen porque el Mac esté ocupado con otra cosa.
    private static func procesadorDelHilo() -> Double {
        Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1e6
    }
}

private struct ClaveNivelMontaje: EnvironmentKey {
    static let defaultValue: Int? = nil
}

extension EnvironmentValues {
    /// A qué profundidad se está dentro de una sección que se monta por piezas. `nil`: fuera de ella, todo va de una vez.
    var nivelMontaje: Int? {
        get { self[ClaveNivelMontaje.self] }
        set { self[ClaveNivelMontaje.self] = newValue }
    }
}

/// Sustituye a la pila que apila las piezas de una sección: las coloca igual, pero las monta por turnos. La primera va con
/// quien la contiene.
struct PorPiezas<Colocacion: Layout, Contenido: View>: View {
    private final class Cuenta {
        var total = 0
        var deUnaVez: Bool?
    }

    private let colocacion: Colocacion
    private let contenido: Contenido
    private let alAcabar: () -> Void
    private let sitio: (StaticString, UInt)
    @State private var puestas = 1
    @State private var cuenta = Cuenta()
    @Environment(\.nivelMontaje) private var nivel

    init(en colocacion: Colocacion, alAcabar: @escaping () -> Void = {}, archivo: StaticString = #fileID, linea: UInt = #line,
         @ViewBuilder contenido: () -> Contenido) {
        sitio = (archivo, linea)
        self.colocacion = colocacion
        self.alAcabar = alAcabar
        self.contenido = contenido()
    }

    var body: some View {
        if let nivel {
            Group(subviews: contenido) { piezas in
                colocacion { ForEach(piezas.prefix(caben(piezas.count))) { $0 } }
            }
            .environment(\.nivelMontaje, nivel + 1)
            .task {
                guard await llenar(nivel) else { return }
                // Ya están todas: lo que se añada después entra en el acto y no quita a nadie de su sitio.
                puestas = .max
                alAcabar()
            }
        } else {
            colocacion { contenido }.onAppear(perform: alAcabar)
        }
    }
}

extension PorPiezas {
    /// Pone las piezas que faltan. `false` si la pila se ha quitado antes de acabar.
    private func llenar(_ nivel: Int) async -> Bool {
        TurnosMontaje.compartido.empiezaPila(nivel: nivel)
        defer { TurnosMontaje.compartido.acabaPila(nivel: nivel) }
        while puestas < cuenta.total, cuenta.deUnaVez != true {
            // La pieza recién puesta pide turno para lo suyo al aparecer: que llegue antes que la siguiente.
            await FotogramaPintado.esperar()
            await TurnosMontaje.compartido.esperar(nivel: nivel)
            if Task.isCancelled { return false }
            puestas += 1
            SondaFluidez.monta(sitio.0, sitio.1, puestas)
        }
        return true
    }

    private func caben(_ total: Int) -> Int {
        cuenta.total = total
        let deUnaVez = cuenta.deUnaVez ?? TurnosMontaje.compartido.deUnaVez
        cuenta.deUnaVez = deUnaVez
        return deUnaVez ? total : puestas
    }
}

extension PorPiezas where Colocacion == VStackLayout {
    /// Una pila vertical alineada a la izquierda.
    init(espacio: CGFloat, alAcabar: @escaping () -> Void = {}, archivo: StaticString = #fileID, linea: UInt = #line,
         @ViewBuilder contenido: () -> Contenido) {
        self.init(en: VStackLayout(alignment: .leading, spacing: espacio), alAcabar: alAcabar, archivo: archivo, linea: linea,
                  contenido: contenido)
    }
}

/// Una pieza que espera su turno. Fuera de una sección se monta en el acto.
struct EnSuTurno<Contenido: View>: View {
    @ViewBuilder let contenido: () -> Contenido
    @State private var puesta = false
    @Environment(\.nivelMontaje) private var nivel

    var body: some View {
        ZStack(alignment: .topLeading) {
            if puesta || nivel == nil { contenido().environment(\.nivelMontaje, nivel.map { $0 + 1 }) }
        }
        .task {
            guard let nivel, !puesta else { return }
            if nivel == 0 { TurnosMontaje.compartido.empiezaSeccion() }
            await TurnosMontaje.compartido.esperar(nivel: nivel)
            if !Task.isCancelled {
                puesta = true
                SondaFluidez.monta("turno", 0, nivel)
            }
        }
    }
}

extension View {
    /// Sube `montadas` de una en una hasta `total`, un turno entre tanda y tanda. Con otra `vez`, vuelve a empezar desde
    /// donde esté.
    func montaPorTandas(_ montadas: Binding<Int>, total: Int, vez: Int = 0) -> some View {
        modifier(MontajePorTandas(montadas: montadas, total: total, vez: vez))
    }
}

/// Contenido que recibe por qué tanda va. Quien lo pone no se vuelve a calcular con cada una.
struct PorTandas<Contenido: View>: View {
    let total: Int
    var alAcabar: () -> Void = {}
    @ViewBuilder let contenido: (Int) -> Contenido
    @State private var tanda = 1

    var body: some View {
        contenido(tanda)
            .montaPorTandas($tanda, total: total)
            .onChange(of: tanda) { if tanda >= total { alAcabar() } }
    }
}

private struct MontajePorTandas: ViewModifier {
    @Binding var montadas: Int
    let total: Int
    let vez: Int
    @Environment(\.nivelMontaje) private var nivel

    func body(content: Content) -> some View {
        content.task(id: vez) {
            while montadas < total {
                await TurnosMontaje.compartido.esperar(nivel: nivel ?? 0)
                if Task.isCancelled { return }
                montadas += 1
                SondaFluidez.monta("tanda", 0, montadas)
            }
        }
    }
}

@MainActor
enum FotogramaPintado {
    /// Core Animation entrega el fotograma en un observador de orden 2.000.000, justo antes de que el hilo descanse.
    private static let trasEntregar: CFIndex = 2_000_001

    /// Vuelve cuando lo pendiente ya se ha entregado a la pantalla.
    static func esperar() async {
        await withCheckedContinuation { continuacion in
            let observador = CFRunLoopObserverCreateWithHandler(
                nil, CFRunLoopActivity.beforeWaiting.rawValue, false, trasEntregar) { _, _ in continuacion.resume() }
            CFRunLoopAddObserver(CFRunLoopGetMain(), observador, .commonModes)
            CFRunLoopWakeUp(CFRunLoopGetMain())
        }
    }
}

enum TandaMontaje {
    /// Con la última están todas: para entonces ya se ha llenado la ventana.
    static let ultima = 9
}

extension RandomAccessCollection {
    /// Las que toca tener puestas: `paso` más en cada tanda, y todas en la última.
    func montadas(_ tanda: Int, de paso: Int = 2) -> [Element] {
        tanda >= TandaMontaje.ultima ? Array(self) : Array(prefix(tanda * paso))
    }
}

/// Lo que queda bajo el pliegue: se monta cuando lo de arriba ya se ha pintado.
struct DespuesDePintar<Contenido: View>: View {
    @ViewBuilder let contenido: () -> Contenido
    @State private var tanda = 1

    var body: some View {
        ZStack(alignment: .topLeading) {
            if tanda > 1 { contenido() }
        }
        .montaPorTandas($tanda, total: 2)
    }
}
