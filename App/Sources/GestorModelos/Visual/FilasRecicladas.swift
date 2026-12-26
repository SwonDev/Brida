//
//  FilasRecicladas.swift — listas y rejillas largas que no crean nada al desplazarse
//
//  Una pila perezosa construye cada fila que entra y tira la que sale. Con filas de tres botones eso pasaba de un
//  fotograma. Aquí hay tantos huecos como filas caben y alguno más: el que sale por un lado entra por el otro con el dato
//  que toca, y SwiftUI solo cambia lo que es distinto.
//
//  Todo sigue en el mismo árbol: el entorno, el foco y la accesibilidad funcionan como en cualquier pila. El hueco que
//  tiene el teclado no cambia de dato nunca, y los huecos se ordenan como la lista, que es el orden de Tab y de VoiceOver.
//
//  Lo que una fila guarde en `@State` pasa a la siguiente que use su hueco: lo que dependa del dato lleva `.id(…)` en esa
//  pieza o se apunta con `alCambiarDeDato`.
//

import AppKit
import SwiftUI
import Synchronization

// MARK: - Medidas

/// Dónde cae cada fila. Las que aún no se han puesto cuentan con el alto medio de las medidas. SwiftUI coloca y mide donde
/// le conviene, así que lleva su cerrojo.
nonisolated final class MedidasFilas: Sendable {
    private struct Estado {
        var espacio: CGFloat = 0
        var ancho: CGFloat = 0
        var altos: [CGFloat] = []
        var medidas: [Bool] = []
        /// `inicios[i]` es donde empieza la fila `i`; el último, donde acaba la lista.
        var inicios: [CGFloat] = [0]
        var validas = 0
        var estimado: CGFloat
        var suma: CGFloat = 0
        var cuantas = 0
        /// Aún no se ha medido nada: los altos salen de una suposición.
        var supuesto = true
        /// El tramo de la lista que se ve, cuánto se movió la última vez y cuánto se ha corrido por medir filas de más arriba.
        var visto: ClosedRange<CGFloat> = 0...0
        var paso: CGFloat = 0
        var corrido: CGFloat = 0

        /// `conocidos`: los altos de antes que siguen valiendo, con la fila que les toca ahora.
        mutating func empezar(filas: Int, espacio nuevo: CGFloat, conocidos: [Int: CGFloat] = [:]) {
            if cuantas > 0 { estimado = suma / CGFloat(cuantas) }
            espacio = nuevo
            altos = Array(repeating: estimado, count: filas)
            medidas = Array(repeating: false, count: filas)
            inicios = Array(repeating: 0, count: filas + 1)
            (validas, suma, cuantas, supuesto) = (0, 0, 0, conocidos.isEmpty)
            for (fila, alto) in conocidos where altos.indices.contains(fila) {
                (altos[fila], medidas[fila]) = (alto, true)
                suma += alto
                cuantas += 1
            }
        }

        mutating func poner(_ alto: CGFloat, fila: Int) {
            guard altos.indices.contains(fila) else { return }
            if medidas[fila] {
                guard abs(altos[fila] - alto) > 0.01 else { return }
                suma += alto - altos[fila]
            } else {
                medidas[fila] = true
                suma += alto
                cuantas += 1
                if supuesto, abs(estimado - alto) > 0.01 {
                    // La primera medida vale más que la suposición de partida.
                    estimado = alto
                    for otra in altos.indices where !medidas[otra] { altos[otra] = alto }
                    validas = 0
                }
                supuesto = false
            }
            altos[fila] = alto
            validas = min(validas, fila)
        }

        mutating func inicio(_ fila: Int) -> CGFloat {
            let hasta = min(max(fila, 0), altos.count)
            while validas < hasta {
                inicios[validas + 1] = inicios[validas] + altos[validas] + espacio
                validas += 1
            }
            return inicios[hasta]
        }

        mutating func filas(desde arriba: CGFloat, hasta abajo: CGFloat) -> Range<Int> {
            guard !altos.isEmpty else { return 0..<0 }
            _ = inicio(altos.count)
            func fila(en y: CGFloat) -> Int {
                var (bajo, alto) = (0, altos.count - 1)
                while bajo < alto {
                    let medio = (bajo + alto + 1) / 2
                    if inicios[medio] <= y { bajo = medio } else { alto = medio - 1 }
                }
                return bajo
            }
            let primera = fila(en: arriba)
            return primera..<max(primera, fila(en: abajo)) + 1
        }
    }

    private let estado: Mutex<Estado>

    init(estimado: CGFloat) { estado = Mutex(Estado(estimado: estimado)) }

    var filas: Int { estado.withLock { $0.altos.count } }
    var espacio: CGFloat { estado.withLock { $0.espacio } }
    var ancho: CGFloat { estado.withLock { $0.ancho } }
    var total: CGFloat { estado.withLock { $0.altos.isEmpty ? 0 : $0.inicio($0.altos.count) - $0.espacio } }

    /// Otras filas u otro orden. Lo que no esté en `conocidos` cuenta con la media de lo que había.
    func empezar(filas: Int, espacio: CGFloat, conocidos: [Int: CGFloat] = [:]) {
        estado.withLock { $0.empezar(filas: filas, espacio: espacio, conocidos: conocidos) }
    }

    /// Con otro ancho los textos parten de otra manera y hay que volver a medir. Hasta entonces cada fila cuenta con su alto
    /// de antes: con la media de todas, lo que se ve a media lista se iba a otro sitio.
    func cambiaElAncho(_ nuevo: CGFloat) {
        estado.withLock { estado in
            guard abs(nuevo - estado.ancho) > 0.5 else { return }
            estado.medidas = Array(repeating: false, count: estado.medidas.count)
            (estado.ancho, estado.suma, estado.cuantas) = (nuevo, 0, 0)
        }
    }

    func poner(_ alto: CGFloat, fila: Int) { estado.withLock { $0.poner(alto, fila: fila) } }

    /// Lo medido al colocar. Si por encima de lo que se ve algo no mide lo que se suponía, lo que se ve se corre: se apunta
    /// cuánto para mover la lista con ello.
    func medir(_ altos: [Int: CGFloat]) {
        estado.withLock { estado in
            let ancla = estado.filas(desde: estado.visto.lowerBound, hasta: estado.visto.upperBound).first { estado.medidas[$0] }
            let antes = ancla.map { estado.inicio($0) }
            for (fila, alto) in altos { estado.poner(alto, fila: fila) }
            if let ancla, let antes { estado.corrido += estado.inicio(ancla) - antes }
        }
    }

    /// Lo que se ve ahora: qué filas son y cuánto se ha corrido la lista hasta aquí.
    func mirar(desde arriba: CGFloat, hasta abajo: CGFloat) -> (filas: Range<Int>, corrido: CGFloat) {
        estado.withLock { estado in
            if arriba != estado.visto.lowerBound { estado.paso = abs(arriba - estado.visto.lowerBound) }
            estado.visto = arriba...max(arriba, abajo)
            return (estado.filas(desde: arriba, hasta: abajo), estado.corrido)
        }
    }

    /// Si a la velocidad que lleva la lista esa fila no puede verse en el fotograma siguiente.
    func tardaEnVerse(_ fila: Int) -> Bool {
        estado.withLock { estado in
            guard estado.altos.indices.contains(fila), estado.paso > 0 else { return false }
            let inicio = estado.inicio(fila)
            let falta = max(inicio - estado.visto.upperBound, estado.visto.lowerBound - inicio - estado.altos[fila])
            return falta > estado.paso * 1.25 + 8
        }
    }
    func inicio(_ fila: Int) -> CGFloat { estado.withLock { $0.inicio(fila) } }
    func alto(_ fila: Int) -> CGFloat { estado.withLock { $0.altos.indices.contains(fila) ? $0.altos[fila] : 0 } }

    /// Las filas que se han medido, con su alto.
    var medidas: [(fila: Int, alto: CGFloat)] {
        estado.withLock { estado in estado.medidas.indices.filter { estado.medidas[$0] }.map { ($0, estado.altos[$0]) } }
    }

    /// La primera fila de la que se ve al menos la mitad.
    func primeraALaVista(desde arriba: CGFloat, hasta abajo: CGFloat) -> Int? {
        estado.withLock { estado in
            let filas = estado.filas(desde: arriba, hasta: abajo)
            guard let primera = filas.first else { return nil }
            let seVe = estado.inicio(primera) + estado.altos[primera] - arriba
            return seVe * 2 >= estado.altos[primera] || filas.count == 1 ? primera : primera + 1
        }
    }

    /// Las filas que tocan ese tramo de la lista.
    func filas(desde arriba: CGFloat, hasta abajo: CGFloat) -> Range<Int> {
        estado.withLock { $0.filas(desde: arriba, hasta: abajo) }
    }
}

// MARK: - Huecos

/// Una fila puesta: siempre la misma vista, con el dato que le toque.
@MainActor @Observable
final class HuecoFila: Identifiable {
    let id: Int
    fileprivate(set) var indice: Int
    fileprivate(set) var dato: String
    /// Ha cambiado de dato lejos de la vista y sus controles aún enseñan el anterior (`EnDosTiempos`).
    fileprivate(set) var aMedias = false
    /// El teclado está dentro: mientras lo esté, no cambia de dato.
    @ObservationIgnored var conFoco = false

    fileprivate init(id: Int, indice: Int, dato: String) {
        self.id = id
        self.indice = indice
        self.dato = dato
    }
}

/// Qué dato lleva cada hueco.
@MainActor @Observable
final class RepartoHuecos {
    /// Con la lista quieta, en su orden, que es el de Tab y VoiceOver. En marcha no se ordenan: costaba tanto como cambiar una fila.
    private(set) var huecos: [HuecoFila] = []
    @ObservationIgnored let medidas: MedidasFilas
    @ObservationIgnored private(set) var ids: [String] = []
    @ObservationIgnored private(set) var columnas = 1
    @ObservationIgnored private var visibles = 0..<0
    @ObservationIgnored private var cercanas = 0..<0
    @ObservationIgnored private var haciaArriba = false
    /// Lleva un rato sin moverse y ya tiene filas de más por los dos lados, para Tab y para VoiceOver.
    @ObservationIgnored private var quieta = false
    @ObservationIgnored private var relleno: Task<Void, Never>?
    @ObservationIgnored private var parada: Task<Void, Never>?
    @ObservationIgnored private var siguiente = 0
    /// Al abrir la sección la ventana se llena en varios fotogramas; después, lo que se ve se pone en el acto.
    @ObservationIgnored private var estrenado = false
    /// Al entrar en una sección, las filas se crean de dos en dos sin que se vean, y salen todas juntas cuando está puesto lo
    /// que cabe en la ventana: ni la app se para por crearlas de golpe ni se ve cómo se llena la lista.
    private(set) var aLaVista = true
    @ObservationIgnored private var plazo: Task<Void, Never>?

    /// En la ventana de fábrica se ven dos filas de tarjetas, y de cuatro en cuatro la segunda llegaba después.
    private var alEstrenar: Int { !aLaVista ? 2 : columnas > 1 ? 8 : 4 }

    /// Qué espera entre una fila y la siguiente, y cuánto para dar la lista por parada. Las pruebas ponen los suyos: en un
    /// proceso con mil pruebas a la vez, la pantalla casi nunca descansa.
    @ObservationIgnored private let trasPintar: @MainActor () async -> Void
    @ObservationIgnored private let calma: Duration

    init(altoEstimado: CGFloat, calma: Duration = MovimientoLista.calma,
         trasPintar: @escaping @MainActor () async -> Void = { await FotogramaPintado.esperar() }) {
        medidas = MedidasFilas(estimado: altoEstimado)
        self.calma = calma
        self.trasPintar = trasPintar
    }

    /// La primera vez que se dibuja la lista. `aEscondidas`: entrando en una sección, que se monta por turnos.
    func estrenar(ids nuevos: [String], columnas: Int, espacio: CGFloat, aEscondidas: Bool = false) {
        guard huecos.isEmpty, ids.isEmpty else { return }
        if aEscondidas, nuevos.count > 2 {
            aLaVista = false
            // Si nadie dice qué se ve, porque no hay sitio o no hay desplazable, no se queda escondida.
            plazo = Task { [weak self] in
                do { try await Task.sleep(for: Self.maximoEscondida) } catch { return }
                self?.ensenar()
            }
        }
        poner(ids: nuevos, columnas: columnas, espacio: espacio)
    }

    static let maximoEscondida: Duration = .milliseconds(400)

    private func ensenar() {
        plazo?.cancel()
        plazo = nil
        if !aLaVista { aLaVista = true }
    }

    /// Lo que hay que enseñar ha cambiado. Quien sigue en la lista conserva su hueco, aunque esté en otro sitio.
    /// Devuelve si alguna fila puesta ha pasado a llevar otro dato.
    @discardableResult
    func poner(ids nuevos: [String], columnas nuevas: Int, espacio: CGFloat) -> Bool {
        guard nuevos != ids || nuevas != columnas || medidas.espacio != espacio else { return false }
        var cambian = false
        // Más filas al final, como una página nueva, no cambia nada de lo que ya se ve.
        let soloCrece = nuevas == columnas && medidas.espacio == espacio && nuevos.count > ids.count && nuevos.starts(with: ids)
        let medidos = nuevas == columnas ? altosMedidos() : [:]
        ids = nuevos
        columnas = max(1, nuevas)
        let filas = (ids.count + columnas - 1) / columnas
        // En una rejilla el alto es de la fila entera: solo vale si la abre el mismo dato.
        let conocidos = medidos.isEmpty ? [] : (0..<filas).compactMap { fila in medidos[ids[fila * columnas]].map { (fila, $0) } }
        medidas.empezar(filas: filas, espacio: espacio, conocidos: Dictionary(uniqueKeysWithValues: conocidos))
        if visibles.upperBound > filas {
            // Se ha quedado más corta de donde se estaba: lo que se verá es su final.
            visibles = max(0, filas - visibles.count)..<filas
            cercanas = visibles
        }
        if !soloCrece {
            let sitios = Dictionary(ids.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { primero, _ in primero })
            var ocupados = Set<Int>()
            var sinSitio: [HuecoFila] = []
            for hueco in huecos {
                if let indice = sitios[hueco.dato], ocupados.insert(indice).inserted {
                    if hueco.indice != indice { hueco.indice = indice }
                } else {
                    sinSitio.append(hueco)
                }
            }
            // Los que se quedan sin dato toman uno libre de los que se ven; si no hay, sobran.
            var libres = indices(visibles.isEmpty ? 0..<alEstrenar : cercanas).filter { !ocupados.contains($0) }[...]
            var sobran = Set<Int>()
            for hueco in sinSitio {
                if let indice = libres.popFirst() {
                    asignar(indice, a: hueco)
                    cambian = true
                } else {
                    sobran.insert(hueco.id)
                }
            }
            huecos.removeAll { sobran.contains($0.id) }
        }
        if huecos.isEmpty { colocar(Array(ids.indices.prefix(alEstrenar))) }
        mostrar(filas: visibles)
        ordenar()
        return cambian
    }

    /// El alto de cada fila ya medida, con el dato que la abre: al ordenar, borrar o llegar algo, lo que sigue en la lista mide lo mismo.
    private func altosMedidos() -> [String: CGFloat] {
        Dictionary(medidas.medidas.map { (ids[$0.fila * columnas], $0.alto) }, uniquingKeysWith: { primero, _ in primero })
    }

    /// La lista se ha movido, o ha cambiado de sitio o de tamaño.
    func seVe(desde arriba: CGFloat, hasta abajo: CGFloat) { seVen(medidas.mirar(desde: arriba, hasta: abajo).filas) }
    func seVen(_ filas: Range<Int>) { if filas != visibles { mostrar(filas: filas) } }

    /// Lo que se ve se pone ya; una fila más por cada lado, de una en una y entre fotogramas.
    func mostrar(filas: Range<Int>) {
        let antes = visibles
        visibles = filas.clamped(to: 0..<max(medidas.filas, 0))
        if visibles.lowerBound != antes.lowerBound { haciaArriba = visibles.lowerBound < antes.lowerBound }
        quieta = false
        parada?.cancel()
        // Cada fila puesta se repasa en cada fotograma, se vea o no: en marcha, las de más van solo por donde se avanza.
        let margen = self.margen(columnas)
        cercanas = haciaArriba ? max(0, visibles.lowerBound - margen)..<visibles.upperBound
            : visibles.lowerBound..<min(medidas.filas, visibles.upperBound + margen)
        guard !visibles.isEmpty else { return }
        if estrenado {
            colocar(faltan(en: visibles))
            let vistos = indices(visibles)
            for hueco in huecos where hueco.aMedias && vistos.contains(hueco.indice) { hueco.aMedias = false }
        }
        rellenar()
    }

    /// Una rejilla cambia muchas tarjetas de golpe, pero cada fila suya es alta y da tiempo; las listas llevan dos de más.
    /// Con VoiceOver, unas cuantas más: él solo conoce las filas puestas, y pasa de una a otra más deprisa que un fotograma.
    private func margen(_ columnas: Int) -> Int {
        if NSWorkspace.shared.isVoiceOverEnabled { return columnas > 1 ? 2 : 7 }
        return columnas > 1 ? 1 : 2
    }

    private func indices(_ filas: Range<Int>) -> Range<Int> {
        min(ids.count, filas.lowerBound * columnas)..<min(ids.count, filas.upperBound * columnas)
    }

    private func faltan(en filas: Range<Int>) -> [Int] {
        let puestos = Set(huecos.map(\.indice))
        return indices(filas).filter { !puestos.contains($0) }
    }

    private func rellenar() {
        guard relleno == nil else { return }
        relleno = Task { [weak self] in
            while true {
                guard let espera = self?.trasPintar, let aLaVista = self?.aLaVista else { return }
                if aLaVista { await espera() } else { await TurnosMontaje.compartido.esperar(nivel: .max) }
                guard let self, !Task.isCancelled else { return }
                let urgentes = faltan(en: visibles)
                if urgentes.isEmpty {
                    estrenado = true
                    ensenar()
                }
                if urgentes.isEmpty, let hueco = huecos.first(where: \.aMedias) {
                    hueco.aMedias = false
                    continue
                }
                let pendientes = urgentes.isEmpty ? faltan(en: cercanas) : urgentes
                guard !pendientes.isEmpty else { break }
                colocar(Array(pendientes.prefix(urgentes.isEmpty ? 1 : alEstrenar)), aMedias: urgentes.isEmpty)
            }
            self?.relleno = nil
            self?.recoger()
            self?.esperarAQuePare()
        }
    }

    /// Con la lista quieta, una fila lejos de las demás es un salto de Tab y de VoiceOver a miles de puntos: solo se queda la
    /// que tiene el teclado.
    private func recoger() {
        guard quieta else { return }
        ordenar()
        let utiles = indices(cercanas)
        func sobra(_ hueco: HuecoFila) -> Bool { !utiles.contains(hueco.indice) && !hueco.conFoco }
        if huecos.contains(where: sobra) { huecos.removeAll(where: sobra) }
    }

    /// Las filas puestas con la lista quieta: las de más por cada lado y, seguidas, las que den los huecos que ya hay.
    private var alrededor: Range<Int> {
        let deMas = max(2 * margen(columnas), huecos.count { !$0.conFoco } / columnas - visibles.count)
        let arriba = max(0, visibles.lowerBound - (deMas + 1) / 2)
        let abajo = min(medidas.filas, arriba + visibles.count + deMas)
        return max(0, min(arriba, abajo - visibles.count - deMas))..<abajo
    }

    /// Cuando lleva un rato en el mismo sitio, pone también las filas del otro lado.
    private func esperarAQuePare() {
        guard !quieta else { return }
        parada?.cancel()
        parada = Task { [weak self] in
            guard let calma = self?.calma else { return }
            do { try await Task.sleep(for: calma) } catch { return }
            guard let self else { return }
            quieta = true
            cercanas = alrededor
            rellenar()
        }
    }

    /// No queda nada por poner (pruebas).
    var asentado: Bool { quieta && relleno == nil }

    private func colocar(_ nuevos: [Int], aMedias: Bool = false) {
        guard !nuevos.isEmpty else { return }
        let utiles = indices(cercanas)
        // Los más alejados de lo que se ve, primero.
        let centro = (utiles.lowerBound + utiles.upperBound) / 2
        var libres = huecos.filter { !utiles.contains($0.indice) && !nuevos.contains($0.indice) && !$0.conFoco }
            .sorted { abs($0.indice - centro) < abs($1.indice - centro) }
        for indice in nuevos {
            if let hueco = libres.popLast() {
                hueco.aMedias = aMedias && medidas.tardaEnVerse(indice / columnas)
                asignar(indice, a: hueco)
            } else {
                huecos.append(HuecoFila(id: siguiente, indice: indice, dato: ids[indice]))
                siguiente += 1
            }
        }
    }

    private func asignar(_ indice: Int, a hueco: HuecoFila) {
        hueco.dato = ids[indice]
        if hueco.indice != indice { hueco.indice = indice }
    }

    private func ordenar() {
        let ordenados = huecos.sorted { $0.indice < $1.indice }
        if !ordenados.elementsEqual(huecos, by: ===) { huecos = ordenados }
    }

    /// Dónde está un dato, en las coordenadas de la lista.
    func marco(_ id: String) -> CGRect? {
        guard let indice = ids.firstIndex(of: id) else { return nil }
        let fila = indice / columnas
        return CGRect(x: 0, y: medidas.inicio(fila), width: medidas.ancho, height: medidas.alto(fila))
    }
}

// MARK: - Colocación

private nonisolated struct IndiceDeFila: LayoutValueKey {
    static let defaultValue = 0
}

/// Pone cada hueco en la fila y la columna de su dato. Las tarjetas de una fila miden todas lo que la más alta.
private nonisolated struct ColocaHuecos: Layout {
    let medidas: MedidasFilas
    let columnas: Int
    let espacioColumnas: CGFloat
    let anchoMaximo: CGFloat
    /// Cuántos datos hay: con otro número, la lista mide otra cosa aunque los huecos sean los mismos.
    let total: Int

    private func anchoColumna(_ ancho: CGFloat) -> CGFloat {
        let columnas = CGFloat(columnas)
        return min(anchoMaximo, max(0, (ancho - espacioColumnas * (columnas - 1)) / columnas))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let ancho = proposal.width, ancho.isFinite, ancho > 0 else {
            return CGSize(width: proposal.width == 0 ? 0 : 600, height: medidas.total)
        }
        medidas.cambiaElAncho(ancho)
        let columna = ProposedViewSize(width: anchoColumna(ancho), height: nil)
        var altos: [Int: CGFloat] = [:]
        for vista in subviews {
            let fila = vista[IndiceDeFila.self] / columnas
            altos[fila] = max(altos[fila] ?? 0, vista.sizeThatFits(columna).height)
        }
        medidas.medir(altos)
        return CGSize(width: ancho, height: medidas.total)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let ancho = anchoColumna(bounds.width)
        for vista in subviews {
            let indice = vista[IndiceDeFila.self]
            let (fila, columna) = (indice / columnas, indice % columnas)
            vista.place(at: CGPoint(x: bounds.minX + CGFloat(columna) * (ancho + espacioColumnas),
                                    y: bounds.minY + medidas.inicio(fila)),
                        anchor: .topLeading, proposal: ProposedViewSize(width: ancho, height: medidas.alto(fila)))
        }
    }

    // La lista no pide aire a quien tiene al lado: preguntárselo a cada fila costaba tanto como colocarlas.
    func spacing(subviews: Subviews, cache: inout ()) -> ViewSpacing { ViewSpacing() }

    // Nadie alinea la lista por lo que hay dentro de sus filas.
    func explicitAlignment(of guide: HorizontalAlignment, in bounds: CGRect, proposal: ProposedViewSize,
                           subviews: Subviews, cache: inout ()) -> CGFloat? { nil }
    func explicitAlignment(of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize,
                           subviews: Subviews, cache: inout ()) -> CGFloat? { nil }
}

// MARK: - Lista

/// Lista o rejilla que se desplaza con la sección, para usar en lugar de `LazyVStack` y `LazyVGrid` cuando las filas
/// llevan botones. `id` es el dato, no el sitio: de él depende que cada hueco sepa que ha cambiado.
struct FilasRecicladas<Dato, Contenido: View>: View {
    let datos: [Dato]
    let id: (Dato) -> String
    var columnas = 1
    var espacio: CGFloat = 0
    var espacioColumnas: CGFloat = 0
    var anchoMaximo: CGFloat = .infinity
    /// Se llama con el primer dato que queda a la vista al desplazarse, para volver luego al mismo sitio.
    var alVer: ((String) -> Void)?
    let contenido: (Dato, Int) -> Contenido

    @State private var reparto: RepartoHuecos
    @Environment(\.desplazadorFocoFilas) private var desplazador
    @Environment(\.nivelMontaje) private var nivel

    init(_ datos: [Dato], id: @escaping (Dato) -> String, columnas: Int = 1, espacio: CGFloat = 0, espacioColumnas: CGFloat = 0,
         anchoMaximo: CGFloat = .infinity, altoEstimado: CGFloat = 72, alVer: ((String) -> Void)? = nil,
         @ViewBuilder contenido: @escaping (Dato, Int) -> Contenido) {
        self.datos = datos
        self.id = id
        self.columnas = columnas
        self.espacio = espacio
        self.espacioColumnas = espacioColumnas
        self.anchoMaximo = anchoMaximo
        self.alVer = alVer
        self.contenido = contenido
        _reparto = State(initialValue: RepartoHuecos(altoEstimado: altoEstimado))
    }

    var body: some View {
        let ids = datos.map(id)
        // Las primeras filas van ya en el primer dibujo. Aún no lo observa nadie, así que no vuelve a dibujar.
        let _ = reparto.estrenar(ids: ids, columnas: columnas, espacio: espacio,
                                 aEscondidas: nivel != nil && !TurnosMontaje.compartido.deUnaVez)
        HuecosPuestos(reparto: reparto, datos: datos, ids: ids, columnas: max(1, columnas), espacioColumnas: espacioColumnas,
                      anchoMaximo: anchoMaximo, contenido: contenido)
        .modifier(QuietaAlDesplazar(movimiento: desplazador?.movimiento))
        .onChange(of: Forma(ids: ids, columnas: columnas, espacio: espacio)) { _, forma in
            guard reparto.poner(ids: forma.ids, columnas: forma.columnas, espacio: forma.espacio) else { return }
            // Bajo un puntero quieto puede haber ahora otra fila en la misma vista: fuera la ayuda de la anterior, y se vuelve a
            // mirar quién tiene el puntero, como al acabar de desplazar.
            GestorTooltipBrida.compartido.cerrar()
            desplazador?.movimiento.pulso()
        }
        .onGeometryChange(for: TramoVisto.self) { [medidas = reparto.medidas] geometria in
            // Fuera de un `ScrollView` se ve todo.
            let visto = geometria.bounds(of: .scrollView) ?? CGRect(origin: .zero, size: geometria.size)
            let ahora = medidas.mirar(desde: visto.minY, hasta: visto.maxY)
            return TramoVisto(filas: ahora.filas, corrido: ahora.corrido)
        } action: { antes, ahora in
            if ahora.corrido != antes.corrido { desplazador?.correr(ahora.corrido - antes.corrido) }
            reparto.seVen(ahora.filas)
        }
        .modifier(PrimeraALaVista(reparto: reparto, avisar: alVer))
        .background {
            GeometryReader { espacio in
                Color.clear
                    .onAppear { desplazador?.apuntar(reparto) { espacio.frame(in: .named(DesplazadorFocoFilasBrida.contenido)).minY } }
                    .onDisappear { desplazador?.olvidar(reparto) }
            }
        }
    }

    private struct Forma: Equatable {
        let ids: [String]
        let columnas: Int
        let espacio: CGFloat
    }
}

private nonisolated struct TramoVisto: Equatable {
    let filas: Range<Int>
    let corrido: CGFloat
}

/// Va aparte de la lista: que se ponga un hueco más no vuelve a recorrer los datos.
private struct HuecosPuestos<Dato, Contenido: View>: View {
    let reparto: RepartoHuecos
    let datos: [Dato]
    let ids: [String]
    let columnas: Int
    let espacioColumnas: CGFloat
    let anchoMaximo: CGFloat
    let contenido: (Dato, Int) -> Contenido

    var body: some View {
        ColocaHuecos(medidas: reparto.medidas, columnas: columnas, espacioColumnas: espacioColumnas, anchoMaximo: anchoMaximo,
                     total: datos.count) {
            ForEach(reparto.huecos) { hueco in
                FilaDeHueco(hueco: hueco, datos: datos, ids: ids, contenido: contenido)
            }
        }
        .modifier(SaleEntera(reparto: reparto))
    }
}

private struct SaleEntera: ViewModifier {
    let reparto: RepartoHuecos

    /// No llega a cero: lo del todo transparente no se dibuja, y dibujarlo al salir devolvía la parada que se quitaba.
    func body(content: Content) -> some View { content.opacity(reparto.aLaVista ? 1 : 0.004) }
}

private struct PrimeraALaVista: ViewModifier {
    let reparto: RepartoHuecos
    let avisar: ((String) -> Void)?

    func body(content: Content) -> some View {
        if let avisar {
            content.onGeometryChange(for: Int?.self) { [medidas = reparto.medidas] geometria in
                geometria.bounds(of: .scrollView).flatMap { medidas.primeraALaVista(desde: $0.minY, hasta: $0.maxY) }
            } action: { fila in
                if let indice = fila.map({ $0 * reparto.columnas }), reparto.ids.indices.contains(indice) { avisar(reparto.ids[indice]) }
            }
        } else {
            content
        }
    }
}

/// Lo último que se enseñó en un hueco. No lo observa nadie.
@MainActor private final class UltimaFila<Dato> { var fila: (dato: Dato, indice: Int)? }

private struct FilaDeHueco<Dato, Contenido: View>: View {
    let hueco: HuecoFila
    let datos: [Dato]
    let ids: [String]
    let contenido: (Dato, Int) -> Contenido
    @State private var ultima = UltimaFila<Dato>()
    @Environment(\.espacioRotorLista) private var rotor

    /// Cuando llegan otros datos, la lista se dibuja una vez antes de repartir los huecos. Hasta entonces cada uno sigue con
    /// su dato, esté donde esté, y el que ya no está se despide con lo último que enseñó: con el dato que hubiera ahora en
    /// su sitio, el teclado pasaba a otra fila y lo apuntado con su nombre (`alCambiarDeDato`) se perdía.
    private var fila: (dato: Dato, indice: Int)? {
        let indice = hueco.indice, dato = hueco.dato
        if let sitio = indice < ids.count && ids[indice] == dato ? indice : ids.firstIndex(of: dato) {
            ultima.fila = (datos[sitio], sitio)
        }
        return ultima.fila
    }

    var body: some View {
        ArribaIzquierda {
            if let (dato, indice) = fila {
                if let rotor {
                    contenido(dato, indice).accessibilityRotorEntry(id: hueco.dato, in: rotor)
                } else {
                    contenido(dato, indice)
                }
            }
        }
        .environment(\.huecoDeFila, hueco)
        // Al moverse la lista se mueve cada fila entera, no una por una todas sus piezas.
        .geometryGroup()
        .modifier(SabeSiTieneElFoco(hueco: hueco))
        // Otro dato no es un cambio de este: nada de fundidos ni cifras que ruedan.
        .transaction(value: hueco.dato) { transaccion in
            transaccion.animation = nil
            transaccion.disablesAnimations = true
        }
        .layoutValue(key: IndiceDeFila.self, value: hueco.indice)
    }
}

/// Va aparte de la fila: con el `@FocusState` dentro de ella, cada cambio de dato volvía a calcular el foco de toda la app.
private struct SabeSiTieneElFoco: ViewModifier {
    let hueco: HuecoFila
    @FocusState private var dentro: Bool

    func body(content: Content) -> some View {
        content.focused($dentro).onChange(of: dentro) { _, tiene in hueco.conFoco = tiene }
    }
}

/// Una pieza en su esquina, sin responder por sus guías: nadie alinea una fila entera, y buscarlas recorría todos sus textos.
private nonisolated struct ArribaIzquierda: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews.first?.sizeThatFits(proposal) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading, proposal: proposal)
    }

    func explicitAlignment(of guide: HorizontalAlignment, in bounds: CGRect, proposal: ProposedViewSize,
                           subviews: Subviews, cache: inout ()) -> CGFloat? { nil }
    func explicitAlignment(of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize,
                           subviews: Subviews, cache: inout ()) -> CGFloat? { nil }
}

extension EnvironmentValues {
    @Entry var huecoDeFila: HuecoFila? = nil
}

/// Los controles de una fila reciclada, que son lo que más cuesta cambiar. Cuando la fila cambia de dato lejos de la vista,
/// ellos lo hacen en el fotograma siguiente: así ninguno carga con la fila entera. Si puede verse antes, cambia todo a la vez.
struct EnDosTiempos<Contenido: View>: View {
    @ViewBuilder let contenido: () -> Contenido
    @Environment(\.huecoDeFila) private var hueco
    @State private var ultimo = Ultimo()

    /// Lo último que se enseñó. No lo observa nadie.
    private final class Ultimo { var valor: Contenido? }

    /// Siempre la misma rama: con dos, pasar de una a otra rehacía los controles, que es lo que se evita.
    var body: Contenido {
        if hueco?.aMedias == true, let valor = ultimo.valor { return valor }
        let nuevo = contenido()
        ultimo.valor = nuevo
        return nuevo
    }
}

extension View {
    /// Como `onAppear` y `onDisappear`, para lo que se apunta en otro sitio con el nombre del dato: en una fila reciclada la
    /// vista no aparece ni desaparece, cambia de dato.
    func alCambiarDeDato(_ id: String, poner: @escaping (String) -> Void, quitar: @escaping (String) -> Void) -> some View {
        onChange(of: id, initial: true) { anterior, nuevo in
            if anterior != nuevo { quitar(anterior) }
            poner(nuevo)
        }
        .onDisappear { quitar(id) }
    }
}
