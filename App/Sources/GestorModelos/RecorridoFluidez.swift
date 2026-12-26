//
//  RecorridoFluidez.swift — cuánto tarda cada sección en enseñar algo, medido dentro de la app
//
//  `--recorrido-fluidez=<archivo JSON>` recorre las secciones como lo haría una persona y apunta, por visita, el
//  primer fotograma, el primero con contenido, cuándo queda quieta y cuánto se paró el hilo principal. No activa el
//  modo de captura: lo que se mide es la carga de verdad. Solo existe en las compilaciones de prueba y en un bundle
//  de pruebas; la app que se publica no lo lleva.
//

import AppKit
import GestorModelosCore
import QuartzCore
import SwiftUI

/// Lo que las vistas cuentan al medidor: qué sección se ha pintado y cuántos indicadores de carga hay a la vista.
/// En la app que se publica no hace nada.
@MainActor
enum SondaFluidez {
#if !BRIDA_SIN_CAPTURAS
    private(set) static var pintada: String?
    private(set) static var esqueletos = 0
    /// Indicadores de carga que han llegado a verse desde que arrancó el proceso.
    private(set) static var esqueletosVistos = 0

    /// Veces que se ha montado cada sección. Una visita la monta una vez.
    private(set) static var montajes: [String: Int] = [:]
    /// Veces que se ha evaluado el cuerpo de la ventana.
    private(set) static var ventana = 0

    static func seccion(_ id: String) {
        pintada = id
        montajes[id, default: 0] += 1
    }
    static func evaluaVentana() { ventana += 1 }
    /// Las piezas que se han montado desde el último aviso de la pantalla, para saber cuál cuesta.
    static var montadas: [String] = []
    static func monta(_ archivo: StaticString, _ linea: UInt, _ cual: Int) {
        montadas.append("\("\(archivo)".split(separator: "/").last ?? ""):\(linea)#\(cual)")
    }
    static func empiezaVisita() { pintada = nil }
    /// Lo que decían los que se han visto, para encontrarlos.
    private(set) static var ultimos: [String] = []

    static func esqueleto(_ aparece: Bool, _ nombre: String = "") {
        esqueletos += aparece ? 1 : -1
        guard aparece else { return }
        esqueletosVistos += 1
        ultimos = ultimos.suffix(20) + [nombre]
    }
#else
    static func seccion(_ id: String) {}
    static func monta(_ archivo: StaticString, _ linea: UInt, _ cual: Int) {}
    static func evaluaVentana() {}
    static func esqueleto(_ aparece: Bool, _ nombre: String = "") {}
#endif
}

#if !BRIDA_SIN_CAPTURAS
final class LatidoPantalla: NSObject {
    private let lista: NSScrollView
    private let recorrido: CGFloat
    private var continuacion: CheckedContinuation<Void, Never>?
    private var empezo: CFTimeInterval?
    private var anterior: CFTimeInterval = 0
    private var dura = 0.0
    private(set) var tocaban = 0
    private(set) var faltan = 0

    init(_ lista: NSScrollView, recorrido: CGFloat) {
        self.lista = lista
        self.recorrido = recorrido
    }

    /// Baja y sube a 4.000 puntos por segundo, colocando la lista donde toca en cada fotograma.
    func correr(segundos: Double) async {
        dura = segundos
        let enlace = lista.displayLink(target: self, selector: #selector(tic))
        enlace.preferredFrameRateRange = CAFrameRateRange(minimum: 120, maximum: 120, preferred: 120)
        enlace.add(to: .main, forMode: .common)
        await withCheckedContinuation { continuacion = $0 }
        enlace.invalidate()
    }

    @objc private func tic(_ enlace: CADisplayLink) {
        let ahora = enlace.timestamp
        guard let empezo else {
            (empezo, anterior) = (ahora, ahora)
            return
        }
        let pasados = Int(((ahora - anterior) * 120).rounded())
        anterior = ahora
        tocaban += pasados
        faltan += max(0, pasados - 1)
        let fase = enlace.targetTimestamp - empezo
        guard fase < dura else {
            continuacion?.resume()
            continuacion = nil
            return
        }
        let y = min(recorrido, 4_000 * (fase < dura / 2 ? fase : dura - fase))
        lista.contentView.scroll(to: NSPoint(x: lista.contentView.bounds.origin.x, y: y))
        lista.reflectScrolledClipView(lista.contentView)
    }
}

/// Las paradas de un gesto, con el reloj de la pantalla: cada aviso que llega tarde es un rato en que la app no pudo pintar.
/// Con la ventana quieta no falta ninguno, así que lo que falte es del gesto.
final class RelojParadas: NSObject {
    private var enlace: CADisplayLink?
    private var anterior: CFTimeInterval?
    private var cuenta: UInt64 = 0
    private var empezo: CFTimeInterval = 0
    /// Hueco entre un aviso y el siguiente, y lo que trabajó el hilo principal en él.
    private(set) var huecos: [(desde: Double, ms: Double, instrucciones: Double, piezas: String)] = []

    func empezar(en vista: NSView) {
        huecos = []
        anterior = nil
        empezo = CACurrentMediaTime()
        let nuevo = vista.displayLink(target: self, selector: #selector(tic))
        nuevo.preferredFrameRateRange = CAFrameRateRange(minimum: 120, maximum: 120, preferred: 120)
        nuevo.add(to: .main, forMode: .common)
        enlace = nuevo
    }

    /// El gesto empieza ahora: lo de antes solo servía para tener el reloj en marcha.
    func marcar() {
        huecos = []
        empezo = CACurrentMediaTime()
    }

    func parar() { enlace?.invalidate() }

    @objc private func tic(_ enlace: CADisplayLink) {
        let ahora = CACurrentMediaTime(), llevadas = RecorridoFluidez.cuentaDelHilo().instrucciones
        if let anterior {
            huecos.append(((anterior - empezo) * 1000, (ahora - anterior) * 1000, Double(llevadas &- cuenta) / 1e6,
                           SondaFluidez.montadas.joined(separator: "+")))
            SondaFluidez.montadas = []
        }
        (anterior, cuenta) = (ahora, llevadas)
    }

    var paradaMaxima: Double { huecos.map(\.ms).max() ?? 0 }
    var faltan: Int { huecos.reduce(0) { $0 + max(0, Int(($1.ms * 0.12).rounded()) - 1) } }
    var tocaban: Int { huecos.reduce(0) { $0 + max(1, Int(($1.ms * 0.12).rounded())) } }
}

@MainActor
final class RecorridoFluidez {
    /// Un gesto medido con el reloj de la pantalla.
    struct Parada: Encodable {
        let gesto: String
        let pase: Int
        let paradaMs: Double
        let faltan: Int
        let tocaban: Int
        /// Millones de instrucciones del hilo principal: en todo el gesto y en su hueco más caro. No dependen de la carga.
        let instrucciones: Double
        let instruccionesPeor: Double
        /// Los huecos más caros: cuándo empiezan, cuánto duran y cuánto trabajo llevan.
        let peores: String
    }

    struct Visita: Encodable {
        let seccion: String
        let pase: Int
        /// Reloj de pared, para cruzarlo con lo que registra el servicio.
        let empieza: Double
        var acaba = 0.0
        var primerFotogramaMs: Double?
        var conContenidoMs: Double?
        /// Procesador que gastó el hilo principal hasta ese fotograma: no depende de lo ocupado que esté el Mac.
        var cpuMs: Double?
        var quietaMs = 0.0
        var bloqueoMaximoMs = 0.0
        var bloqueosDe50 = 0
        var ocupadoMs = 0.0
        var esqueletos = 0
        var indicadores: [String] = []
    }

    struct Tramo: Encodable {
        let seccion: String
        let prueba: String
        let muestras: Int
        let p95Ms: Double
        let maximoMs: Double
        /// Vueltas del hilo principal que no caben en un fotograma a 120 Hz.
        let perdidos: Int
        /// Lo mismo contando solo el procesador que gastó el hilo principal: no depende de lo ocupado que esté el Mac.
        var cpuP95Ms = 0.0
        var cpuMaximoMs = 0.0
        var perdidosCpu = 0
        /// Al desplazar, lo que cuesta de media avanzar un fotograma, y cuántas vistas de AppKit hay en la ventana.
        var cpuMedioMs = 0.0
        var cpuP10Ms = 0.0
        var cpuP50Ms = 0.0
        /// Ciclos e instrucciones, en millones: a diferencia del tiempo, no crecen porque el Mac esté ocupado con otra cosa.
        var ciclosMedia = 0.0
        var ciclosP95 = 0.0
        var ciclosMaximo = 0.0
        var instruccionesMedia = 0.0
        /// Pasos que no caben en un fotograma con el procesador libre.
        var perdidosLibre = 0
        /// Con el reloj de la pantalla: fotogramas que tocaban y los que no llegaron.
        var fotogramas = 0
        var faltan = 0
        /// Los pasos más caros: cuál y cuánto.
        var picos = ""
        /// Pasos en que la lista sabía que se estaba moviendo.
        var enMarcha = 0
        var vistas = 0
        var clases: [String: Int] = [:]
    }

    /// Lo que cambia en la pantalla después de enseñar una sección: cada vez, cuándo y qué.
    struct Cambio: Encodable {
        let seccion: String
        let pase: Int
        let ms: Double
        let nuevo: [String]
        let ido: [String]
    }

    struct Informe: Encodable {
        var hercios = 0
        var arranqueMs = 0.0
        var visitas: [Visita] = []
        var tramos: [Tramo] = []
        var cambios: [Cambio] = []
        var paradas: [Parada] = []
        var reposoCpu: Double?
    }

    private static var compartido: RecorridoFluidez?
    private static let fotograma = 1000.0 / 120

    private let estado: EstadoSecciones
    private let panel: PanelGlobal
    private let salida: URL
    private var informe = Informe()
    private var observador: CFRunLoopObserver?
    private var vuelta = CACurrentMediaTime()
    private var visita: Visita?
    private var inicioVisita = 0.0
    private var cpuVisita = 0.0
    private var vueltas: [Double] = []
    private var cpuVueltas: [Double] = []
    private var cpuVuelta = 0.0

    static func empezarSiSePide(estado: EstadoSecciones, panel: PanelGlobal) {
        guard compartido == nil, let ruta = ArgumentosCaptura.valor("recorrido-fluidez"),
              AlmacenBrida.esBundleDePruebas(Bundle.main.bundleIdentifier) else { return }
        let recorrido = RecorridoFluidez(estado: estado, panel: panel, salida: URL(filePath: ruta))
        compartido = recorrido
        Task { await recorrido.correr() }
    }

    private init(estado: EstadoSecciones, panel: PanelGlobal, salida: URL) {
        self.estado = estado
        self.panel = panel
        self.salida = salida
    }

    // MARK: - Guion

    private func correr() async {
        informe.arranqueMs = MedicionArranque.desdeArranqueMs
        informe.hercios = NSScreen.main?.maximumFramesPerSecond ?? 0
        observar()
        NSApp.windows.first { $0.isVisible }?.orderFrontRegardless()
        let guion = (ArgumentosCaptura.valor("recorrido-guion") ?? "frio,caliente,caliente").split(separator: ",")
        let pedidas = ArgumentosCaptura.valor("recorrido-secciones")?.split(separator: ",").map(String.init)
        // Se empieza y se acaba en Inicio, que ya está abierto: su primera visita es la del arranque.
        let secciones = Seccion.todas.filter { pedidas?.contains($0.id) ?? true }
        await pausa(ArgumentosCaptura.valor("recorrido-espera").flatMap(Double.init) ?? 1.5)
        if guion.contains("piezas") { await pesarPiezas() }
        for (pase, paso) in guion.enumerated() {
            for seccion in secciones {
                switch paso {
                case "frio": await visitar(seccion, pase: pase, tope: 5, calma: 0.25)
                case "caliente": await visitar(seccion, pase: pase, tope: 0.4, calma: 0.12)
                case "desplazar": await desplazar(seccion)
                case "asentar": await asentar(seccion, pase: pase)
                case "paradas": await paradas(en: seccion, pase: pase)
                case "plegar": await plegar(seccion, pase: pase)
                case "paleta": await paleta(seccion, pase: pase)
                case "alternar": await alternar(seccion)
                case "paletas": await alternarPaleta(seccion)
                case "teclear": await teclear(seccion)
                case "abrir": await abrir(seccion)
                case "reposo": await reposar(seccion, oculta: false)
                case "oculta": await reposar(seccion, oculta: true)
                default: break
                }
            }
        }
        guardar()
        NSApp.terminate(nil)
    }

    private func visitar(_ seccion: Seccion, pase: Int, tope: Double, calma: Double) async {
        if estado.seccion == seccion {
            estado.seleccionar(Seccion.todas.first { $0 != seccion }!)
            await pausa(0.3)
        }
        SondaFluidez.empiezaVisita()
        let vistos = SondaFluidez.esqueletosVistos
        await alEmpezarVuelta()
        inicioVisita = CACurrentMediaTime()
        cpuVisita = Self.cpuDelHilo()
        visita = Visita(seccion: seccion.id, pase: pase, empieza: Date().timeIntervalSince1970)
        estado.seleccionar(seccion)
        let limite = inicioVisita + tope
        repeat {
            await pausa(0.05)
            let ultima = inicioVisita + (visita?.quietaMs ?? 0) / 1000
            if !TrabajoPropioBrida.hay, CACurrentMediaTime() - ultima > calma { break }
        } while CACurrentMediaTime() < limite
        visita?.acaba = Date().timeIntervalSince1970
        visita?.esqueletos = SondaFluidez.esqueletosVistos - vistos
        visita?.indicadores = Array(SondaFluidez.ultimos.suffix(SondaFluidez.esqueletosVistos - vistos))
        if let visita { informe.visitas.append(visita) }
        visita = nil
        guardar()
    }

    private func medirParada(_ gesto: String, pase: Int, dura: Double = 0.7, _ accion: () -> Void) async {
        guard let vista = NSApp.windows.first(where: \.isVisible)?.contentView else { return }
        let reloj = RelojParadas()
        reloj.empezar(en: vista)
        await pausa(0.15)
        await alEmpezarVuelta()
        reloj.marcar()
        accion()
        await pausa(dura)
        reloj.parar()
        let caros = reloj.huecos.sorted { $0.instrucciones > $1.instrucciones }
        informe.paradas.append(Parada(
            gesto: gesto, pase: pase, paradaMs: reloj.paradaMaxima, faltan: reloj.faltan, tocaban: reloj.tocaban,
            instrucciones: reloj.huecos.reduce(0) { $0 + $1.instrucciones }, instruccionesPeor: caros.first?.instrucciones ?? 0,
            peores: caros.prefix(6).map { "\(Int($0.desde)):\(Int($0.ms))ms/\(Int($0.instrucciones))M[\($0.piezas)]" }.joined(separator: " ")))
        guardar()
    }

    /// Se llega desde Cuentas, que es de las que menos tienen: lo que cuesta es entrar en esta, no salir de otra.
    private func paradas(en seccion: Seccion, pase: Int) async {
        guard let otra = Seccion.todas.first(where: { $0.id == (seccion.id == "cuentas" ? "perfiles" : "cuentas") }) else { return }
        estado.seleccionar(otra)
        await pausa(0.9)
        await medirParada(seccion.id, pase: pase) { estado.seleccionar(seccion) }
    }

    private func plegar(_ seccion: Seccion, pase: Int) async {
        estado.seleccionar(seccion)
        await pausa(1.5)
        await medirParada("plegar \(seccion.id)", pase: pase) { estado.seleccionarColumnas(.detailOnly) }
        await pausa(0.5)
        await medirParada("desplegar \(seccion.id)", pase: pase) { estado.seleccionarColumnas(.all) }
        await pausa(0.3)
    }

    private func paleta(_ seccion: Seccion, pase: Int) async {
        estado.seleccionar(seccion)
        await pausa(1.5)
        await medirParada("paleta \(seccion.id)", pase: pase) { panel.abrir() }
        await medirParada("cerrar paleta \(seccion.id)", pase: pase) { panel.abierto = false }
    }

    /// Entra y sale muchas veces, para tomar muestras desde fuera de lo que cuesta montarla.
    private func alternar(_ seccion: Seccion) async {
        guard let otra = Seccion.todas.first(where: { $0.id == (seccion.id == "cuentas" ? "perfiles" : "cuentas") }) else { return }
        for _ in 0..<(ArgumentosCaptura.valor("recorrido-veces").flatMap(Int.init) ?? 30) {
            estado.seleccionar(seccion)
            await pausa(0.45)
            estado.seleccionar(otra)
            await pausa(0.25)
        }
    }

    private func alternarPaleta(_ seccion: Seccion) async {
        estado.seleccionar(seccion)
        for _ in 0..<(ArgumentosCaptura.valor("recorrido-veces").flatMap(Int.init) ?? 30) {
            panel.abrir()
            await pausa(0.4)
            panel.abierto = false
            await pausa(0.3)
        }
    }

    /// Baja y sube por la lista más larga de la sección a la velocidad de un gesto rápido.
    private func desplazar(_ seccion: Seccion) async {
        estado.seleccionar(seccion)
        await pausa(2)
        // Actividad enseña unas pocas y guarda el resto detrás de un botón.
        if let boton = ArgumentosCaptura.valor("recorrido-desplegar")?.split(separator: ":").map(String.init),
           boton.first == seccion.id, let ultimo = boton.last, alto(vistas(NSScrollView.self).max { alto($0) < alto($1) }) < 1000 {
            await construirArbol()
            _ = pulsable(ultimo)?.perform(NSSelectorFromString("accessibilityPerformPress"))
            // Con la accesibilidad encendida cada fotograma lleva más trabajo: solo hacía falta para pulsar.
            _ = NSApp.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"),
                              with: NSNumber(value: false), with: "AXEnhancedUserInterface")
            await pausa(3)
        }
        guard let lista = vistas(NSScrollView.self).max(by: { alto($0) < alto($1) }), alto(lista) > 0 else {
            informe.tramos.append(Tramo(seccion: seccion.id, prueba: "desplazar", muestras: 0, p95Ms: 0, maximoMs: 0, perdidos: 0))
            return
        }
        vueltas = []
        cpuVueltas = []
        // Siempre los mismos pasos: con el Mac ocupado, avanzar según el reloj da saltos mayores y monta más filas de golpe.
        let pasos = 120
        var enMarcha = 0
        var costes: [Double] = [], ciclos: [Double] = [], instrucciones: [Double] = []
        for paso in 1...pasos * 2 {
            let recorrido = min(alto(lista), 4000 / 120 * CGFloat(paso <= pasos ? paso : pasos * 2 - paso))
            let antes = Self.cpuDelHilo(), cuenta = Self.cuentaDelHilo()
            lista.contentView.scroll(to: NSPoint(x: lista.contentView.bounds.origin.x, y: recorrido))
            lista.reflectScrolledClipView(lista.contentView)
            await pausa(0.008)
            costes.append(Self.cpuDelHilo() - antes)
            let ahora = Self.cuentaDelHilo()
            if lista.window?.isMovable == false { enMarcha += 1 }
            instrucciones.append(Double(ahora.instrucciones &- cuenta.instrucciones) / 1e6)
            ciclos.append(Double(ahora.ciclos &- cuenta.ciclos) / 1e6)
        }
        let tiempos = vueltas.sorted(), orden = costes.sorted()
        await pausa(0.5)
        let latido = LatidoPantalla(lista, recorrido: alto(lista))
        await latido.correr(segundos: 2)
        informe.tramos.append(Tramo(
            seccion: seccion.id, prueba: "desplazar", muestras: costes.count,
            p95Ms: tiempos[tiempos.count * 95 / 100], maximoMs: tiempos.last ?? 0, perdidos: tiempos.count { $0 > Self.fotograma },
            cpuP95Ms: orden[orden.count * 95 / 100], cpuMaximoMs: orden.last ?? 0, perdidosCpu: costes.count { $0 > Self.fotograma },
            cpuMedioMs: costes.reduce(0, +) / Double(costes.count), cpuP10Ms: orden[orden.count / 10], cpuP50Ms: orden[orden.count / 2],
            ciclosMedia: ciclos.reduce(0, +) / Double(ciclos.count), ciclosP95: ciclos.sorted()[ciclos.count * 95 / 100],
            ciclosMaximo: ciclos.max() ?? 0, instruccionesMedia: instrucciones.reduce(0, +) / Double(instrucciones.count),
            perdidosLibre: ciclos.count { $0 > Self.ciclosPorFotograma }, fotogramas: latido.tocaban, faltan: latido.faltan, picos: costes.enumerated().sorted { $0.element > $1.element }.prefix(8).map { "\($0.offset):\(Int($0.element))" }.joined(separator: " "),
            enMarcha: enMarcha, vistas: clases().values.reduce(0, +), clases: clases()))
        guardar()
    }

    /// Escribe en el primer buscador de la sección, tecla a tecla.
    private func teclear(_ seccion: Seccion) async {
        estado.seleccionar(seccion)
        await pausa(2)
        guard let campo = vistas(NSTextField.self).first(where: { $0.isEditable && !$0.isHiddenOrHasHiddenAncestor }),
              let ventana = campo.window else { return }
        ventana.makeFirstResponder(campo)
        await pausa(0.3)
        vueltas = []
        cpuVueltas = []
        var teclas: [Double] = []
        var cpuTeclas: [Double] = []
        for letra in "modelo qwen instruct" {
            let antes = vueltas.count
            if let evento = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: ventana.windowNumber, context: nil, characters: String(letra),
                charactersIgnoringModifiers: String(letra), isARepeat: false, keyCode: 0) {
                ventana.sendEvent(evento)
            }
            await pausa(0.08)
            teclas.append(vueltas[min(antes, vueltas.count)...].max() ?? 0)
            cpuTeclas.append(cpuVueltas[min(antes, cpuVueltas.count)...].max() ?? 0)
        }
        vueltas = teclas
        cpuVueltas = cpuTeclas
        apuntar(seccion, "teclear")
        campo.stringValue = ""
        ventana.makeFirstResponder(nil)
    }

    /// Pulsa lo que se pida con `--recorrido-pulsar=<sección>:<parte de su etiqueta>` y mide hasta que lo abierto queda
    /// quieto. Una pulsación por cada texto; entre una y otra se cierra con Escape.
    private func abrir(_ seccion: Seccion) async {
        let pedidos = CommandLine.arguments.compactMap { argumento -> String? in
            let prefijo = "--recorrido-pulsar=\(seccion.id):"
            return argumento.hasPrefix(prefijo) ? String(argumento.dropFirst(prefijo.count)) : nil
        }
        guard !pedidos.isEmpty else { return }
        estado.seleccionar(seccion)
        await pausa(2.5)
        await construirArbol()
        for pedido in pedidos {
            await pausa(0.6)
            // «Orden>Motor»: abre el menú y mide lo que tarda la opción.
            let pasos = pedido.split(separator: ">").map(String.init)
            for previo in pasos.dropLast() {
                _ = pulsable(previo)?.perform(NSSelectorFromString("accessibilityPerformPress"))
                await pausa(0.6)
            }
            guard let boton = pasos.last.flatMap(pulsable) else {
                informe.tramos.append(Tramo(seccion: seccion.id, prueba: "abrir «\(pedido)»: no está", muestras: 0, p95Ms: 0, maximoMs: 0, perdidos: 0))
                continue
            }
            await alEmpezarVuelta()
            vueltas = []
            let empieza = CACurrentMediaTime()
            _ = boton.perform(NSSelectorFromString("accessibilityPerformPress"))
            var quieta = 0.0
            var vistas = 0
            while CACurrentMediaTime() - empieza < 0.7 {
                await pausa(0.004)
                if vueltas.count > vistas, vueltas[vistas...].contains(where: { $0 > 4 }) {
                    quieta = (CACurrentMediaTime() - empieza) * 1000
                }
                vistas = vueltas.count
            }
            informe.tramos.append(Tramo(seccion: seccion.id, prueba: "abrir «\(pedido)»", muestras: vueltas.count, p95Ms: quieta,
                                        maximoMs: vueltas.max() ?? 0, perdidos: vueltas.count { $0 > Self.fotograma }))
            guardar()
            if let ventana = NSApp.windows.first(where: \.isVisible),
               let escape = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                             windowNumber: ventana.windowNumber, context: nil, characters: "\u{1B}",
                                             charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53) {
                ventana.sendEvent(escape)
            }
        }
    }

    private static func texto(_ nodo: NSObject, _ clave: String) -> String? {
        nodo.responds(to: NSSelectorFromString(clave)) ? nodo.value(forKey: clave) as? String : nil
    }

    private func nodos(_ nodo: NSObject, profundidad: Int = 0) -> [NSObject] {
        guard profundidad < 40, nodo.responds(to: NSSelectorFromString("accessibilityChildren")) else { return [nodo] }
        return [nodo] + (nodo.value(forKey: "accessibilityChildren") as? [NSObject] ?? []).flatMap { nodos($0, profundidad: profundidad + 1) }
    }

    /// Vuelve a la sección y apunta todo lo que cambia en ella después de pintarse: textos, valores y sitios.
    private func asentar(_ seccion: Seccion, pase: Int) async {
        await construirArbol()
        if let otra = Seccion.todas.first(where: { $0.id == (seccion.id == "cuentas" ? "ajustes" : "cuentas") }) { estado.seleccionar(otra) }
        // Lo leído deja de valer a los cinco segundos: así se ve lo que pasa al volver de verdad.
        await pausa(6)
        estado.seleccionar(seccion)
        let empieza = CACurrentMediaTime()
        await pausa(0.25)
        var antes = pantalla()
        while CACurrentMediaTime() - empieza < 5 {
            await pausa(0.1)
            let ahora = pantalla()
            guard ahora != antes else { continue }
            informe.cambios.append(Cambio(seccion: seccion.id, pase: pase, ms: (CACurrentMediaTime() - empieza) * 1000,
                                          nuevo: Array(ahora.subtracting(antes).sorted().prefix(12)),
                                          ido: Array(antes.subtracting(ahora).sorted().prefix(12))))
            antes = ahora
        }
        guardar()
    }

    private func pantalla() -> Set<String> {
        Set(NSApp.windows.filter(\.isVisible).compactMap(\.contentView).flatMap { nodos($0) }.map { nodo in
            let marco = nodo.responds(to: NSSelectorFromString("accessibilityFrame"))
                ? (nodo.value(forKey: "accessibilityFrame") as? NSValue)?.rectValue ?? .zero : .zero
            let valor = nodo.responds(to: NSSelectorFromString("accessibilityValue")) ? nodo.value(forKey: "accessibilityValue") : nil
            return [Self.texto(nodo, "accessibilityRole") ?? "", Self.texto(nodo, "accessibilityLabel") ?? "", valor.map { "\($0)" } ?? "",
                    // Lo que no está colocado da un marco infinito, que no cabe en un entero.
                    [marco.minX, marco.minY, marco.width, marco.height].map { String(format: "%.0f", $0) }.joined(separator: " ")].joined(separator: " | ")
        })
    }

    /// CPU de la app y de lo que lanza con la sección quieta a la vista.
    private func reposar(_ seccion: Seccion, oculta: Bool) async {
        estado.seleccionar(seccion)
        await pausa(2)
        if oculta { NSApp.hide(nil) }
        defer { if oculta { NSApp.unhideWithoutActivation() } }
        await pausa(2)
        let antes = Self.cpu()
        await pausa(10)
        let porcentaje = (Self.cpu() - antes) / 10 * 100
        informe.tramos.append(Tramo(seccion: seccion.id, prueba: oculta ? "oculta" : "reposo", muestras: 1, p95Ms: porcentaje, maximoMs: porcentaje, perdidos: 0))
        guardar()
    }

    /// Lo que cuesta montar, colocar y dibujar una pieza de las que forman las filas: procesador del hilo principal, en
    /// milisegundos por unidad y sin contar el hueco que ocupa. Decide qué merece la pena aligerar.
    private func pesarPiezas() async {
        let texto = "Qwen4 35B A3B Instruct"
        let piezas: [(String, () -> AnyView)] = [
            ("nada", { AnyView(Color.clear.frame(width: 200, height: 20)) }),
            ("texto", { AnyView(Text(texto).font(Estilo.mono(13)).foregroundStyle(Estilo.texto)) }),
            ("texto que crece", { AnyView(Text(texto).font(Estilo.mono(13)).lineLimit(2).fixedSize(horizontal: false, vertical: true)) }),
            ("texto con ayuda", { AnyView(Text(texto).font(Estilo.mono(13)).tooltipBrida(texto)) }),
            ("texto con etiqueta", { AnyView(Text(texto).font(Estilo.mono(13)).accessibilityLabel(texto)) }),
            ("al pasar el ratón", { AnyView(Color.clear.frame(width: 200, height: 20).onHover { _ in }) }),
            ("icono", { AnyView(IconoPixel(.filtrar)) }),
            ("logo", { AnyView(IconoModelo(id: "Qwen/Qwen4-35B", tamano: 32)) }),
            ("insignia", { AnyView(InsigniaBrida("Cargado", tono: .activo)) }),
            ("dato", { AnyView(EtiquetaDatoModelo("4 bits")) }),
            ("botón", { AnyView(Button("Cargar") {}.buttonStyle(.bridaSecundario)) }),
            ("botón plano", { AnyView(Button("Cargar") {}.buttonStyle(EstiloBotonPlanoBrida())) }),
            ("menú contextual", { AnyView(Text(texto).font(Estilo.mono(13)).menuContextualBrida([AccionMenuBrida(titulo: "Abrir") {}])) }),
            ("menú de acciones", { AnyView(MenuAccionesBrida("Más", acciones: [AccionMenuBrida(titulo: "Abrir") {}])) }),
            ("encaje", { AnyView(EncajeVista(encaje: nil)) }),
            ("borde", { AnyView(Color.clear.frame(width: 200, height: 20).overlay { Rectangle().strokeBorder(Estilo.linea, lineWidth: 1) }) }),
        ]
        let cuantas = 60
        for (nombre, pieza) in piezas {
            var medidas: [Double] = []
            for _ in 0..<4 {
                let antes = Self.cpuDelHilo()
                let host = NSHostingView(rootView: VStack(spacing: 0) { ForEach(0..<cuantas, id: \.self) { _ in pieza() } }
                    .frame(width: 600, alignment: .leading))
                host.frame = NSRect(x: 0, y: 0, width: 600, height: 2_400)
                let ventana = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
                ventana.isReleasedWhenClosed = false
                ventana.contentView = host
                host.layoutSubtreeIfNeeded()
                host.displayIfNeeded()
                medidas.append((Self.cpuDelHilo() - antes) / Double(cuantas))
                ventana.contentView = nil
                await pausa(0.02)
            }
            informe.tramos.append(Tramo(seccion: nombre, prueba: "pieza", muestras: cuantas, p95Ms: medidas.min() ?? 0,
                                        maximoMs: medidas.max() ?? 0, perdidos: 0))
        }
        guardar()
    }

    /// La primera vez que se recorre el árbol de accesibilidad, SwiftUI lo construye entero: no es parte de lo que se mide.
    private func construirArbol() async {
        _ = NSApp.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"),
                          with: NSNumber(value: true), with: "AXEnhancedUserInterface")
        for _ in 0..<2 {
            _ = NSApp.windows.first(where: \.isVisible)?.contentView.map { nodos($0) }
            await pausa(0.5)
        }
    }

    private func pulsable(_ etiqueta: String) -> NSObject? {
        NSApp.windows.filter(\.isVisible).compactMap(\.contentView).flatMap { nodos($0) }.last { nodo in
            [NSAccessibility.Role.button.rawValue, NSAccessibility.Role.menuItem.rawValue]
                .contains(Self.texto(nodo, "accessibilityRole") ?? "")
                && Self.texto(nodo, "accessibilityLabel")?.contains(etiqueta) == true
        }
    }

    // MARK: - Medida

    /// Cada vuelta del bucle principal, desde que empieza a trabajar hasta que lo suelta. La última orden del
    /// observador va detrás de la de Core Animation, así que al medirla el fotograma ya está entregado.
    private func observar() {
        let actividades: CFRunLoopActivity = [.beforeTimers, .beforeWaiting, .afterWaiting]
        observador = CFRunLoopObserverCreateWithHandler(nil, actividades.rawValue, true, CFIndex.max) { [weak self] _, actividad in
            MainActor.assumeIsolated { self?.anotar(actividad) }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observador, .commonModes)
    }

    private func anotar(_ actividad: CFRunLoopActivity) {
        let ahora = CACurrentMediaTime()
        let cpu = Self.cpuDelHilo()
        defer {
            vuelta = ahora
            cpuVuelta = cpu
        }
        guard actividad != .afterWaiting else { return }
        let ms = (ahora - vuelta) * 1000
        vueltas.append(ms)
        cpuVueltas.append(cpu - cpuVuelta)
        guard var actual = visita, ahora > inicioVisita else { return }
        let desde = (ahora - inicioVisita) * 1000
        actual.ocupadoMs += ms
        actual.bloqueoMaximoMs = max(actual.bloqueoMaximoMs, ms)
        if ms > 50 { actual.bloqueosDe50 += 1 }
        if actividad == .beforeWaiting, SondaFluidez.pintada == actual.seccion {
            if actual.primerFotogramaMs == nil { actual.primerFotogramaMs = desde }
            // Un indicador que sale después del primer fotograma también cuenta: el contenido llega cuando se va.
            if SondaFluidez.esqueletos > 0 { (actual.conContenidoMs, actual.cpuMs) = (nil, nil) }
            if actual.conContenidoMs == nil, SondaFluidez.esqueletos == 0 {
                actual.conContenidoMs = desde
                actual.cpuMs = Self.cpuDelHilo() - cpuVisita
            }
        }
        if ms > 6 { actual.quietaMs = desde }
        visita = actual
    }

    private func apuntar(_ seccion: Seccion, _ prueba: String) {
        let orden = vueltas.sorted()
        guard !orden.isEmpty else { return }
        let cpu = cpuVueltas.sorted()
        informe.tramos.append(Tramo(
            seccion: seccion.id, prueba: prueba, muestras: orden.count,
            p95Ms: orden[min(orden.count - 1, orden.count * 95 / 100)], maximoMs: orden[orden.count - 1],
            perdidos: orden.count { $0 > Self.fotograma }, cpuP95Ms: cpu.isEmpty ? 0 : cpu[min(cpu.count - 1, cpu.count * 95 / 100)],
            cpuMaximoMs: cpu.last ?? 0, perdidosCpu: cpu.count { $0 > Self.fotograma }))
        guardar()
    }

    private static func cpuDelHilo() -> Double {
        Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1e6
    }

    private static func cpu() -> Double {
        var propio = rusage(), hijos = rusage()
        getrusage(RUSAGE_SELF, &propio)
        getrusage(RUSAGE_CHILDREN, &hijos)
        func s(_ t: timeval) -> Double { Double(t.tv_sec) + Double(t.tv_usec) / 1e6 }
        return s(propio.ru_utime) + s(propio.ru_stime) + s(hijos.ru_utime) + s(hijos.ru_stime)
    }

    // MARK: - Utilidades

    private func pausa(_ segundos: Double) async {
        try? await Task.sleep(for: .seconds(segundos))
    }

    /// La visita empieza en una vuelta limpia: lo que quedara de la sección anterior no se le apunta a esta.
    private func alEmpezarVuelta() async {
        await withCheckedContinuation { continuacion in
            RunLoop.main.perform { continuacion.resume() }
        }
    }

    private func alto(_ lista: NSScrollView?) -> CGFloat {
        guard let lista, let documento = lista.documentView, !lista.isHiddenOrHasHiddenAncestor else { return 0 }
        return max(0, documento.frame.height - lista.contentView.bounds.height)
    }

    /// Un núcleo rápido de este Mac, sin nadie más, da unos 4.000 millones de ciclos por segundo.
    private static let ciclosPorFotograma = 4_000.0 / 120

    private typealias Contadores = @convention(c) (Int32, UnsafeMutableRawPointer, Int) -> Int32
    private static let contadores = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "thread_selfcounts")
        .map { unsafeBitCast($0, to: Contadores.self) }

    /// Lo que lleva hecho este hilo desde que nació.
    static func cuentaDelHilo() -> (instrucciones: UInt64, ciclos: UInt64) {
        var cuentas: (UInt64, UInt64) = (0, 0)
        guard let contadores, contadores(1, &cuentas, MemoryLayout.size(ofValue: cuentas)) == 0 else { return (0, 0) }
        return (cuentas.0, cuentas.1)
    }

    private func clases() -> [String: Int] {
        func contar(_ vista: NSView, _ cuentas: inout [String: Int]) {
            cuentas[String(String(describing: type(of: vista)).prefix(60)), default: 0] += 1
            for hija in vista.subviews { contar(hija, &cuentas) }
        }
        var cuentas: [String: Int] = [:]
        for ventana in NSApp.windows where ventana.isVisible { if let vista = ventana.contentView { contar(vista, &cuentas) } }
        return cuentas
    }

    private func vistas<V: NSView>(_ tipo: V.Type) -> [V] {
        func bajar(_ vista: NSView) -> [V] { (vista as? V).map { [$0] } ?? [] + vista.subviews.flatMap(bajar) }
        return NSApp.windows.filter(\.isVisible).compactMap(\.contentView).flatMap(bajar)
    }

    private func guardar() {
        let codificador = JSONEncoder()
        codificador.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            try codificador.encode(informe).write(to: salida, options: .atomic)
        } catch {
            FileHandle.standardError.write(Data("No se pudo guardar el recorrido: \(error)\n".utf8))
        }
    }
}
#endif
