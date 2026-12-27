//
//  ImportadorMarcadoresX.swift — trae los marcadores de X de la persona cuando ella lo pide
//
//  Abre su página de marcadores en el navegador de Brida, la lee por pasos y guarda cada paso: si algo se
//  corta, lo leído ya está en el Mac y se sigue más tarde. Se puede seguir usando Brida mientras tanto. Solo lee y baja por
//  la página; no toca nada de la cuenta. Tras la primera vez, `SincronizadorMarcadoresX` trae lo nuevo sin que se le pida.
//

import Foundation
import GestorModelosCore
import Observation

/// Lo que el importador necesita del navegador de X. Las pruebas ponen una página inventada.
@MainActor
protocol PaginaMarcadoresX: AnyObject {
    /// Se salió del navegador y la página se vació.
    var vaciada: Bool { get }
    var fallo: String? { get }
    /// La persona tiene el navegador delante en otra página.
    var enOtraCosa: Bool { get }
    func abrirMarcadores()
    /// Lee lo que hay a la vista y baja. `nil` si la página aún no responde.
    func paso() async -> Data?
    func pideEntrar() async -> Bool
}

extension PaginaMarcadoresX {
    var enOtraCosa: Bool { false }
}

@MainActor
@Observable
final class ImportadorMarcadoresX {
    static let compartido: ImportadorMarcadoresX = {
        let importador = ImportadorMarcadoresX(
            pagina: SesionWebX.compartida, almacen: AlmacenColeccionesX(archivo: ModeloX.archivoPorOmision))
        // Puede acabar con la sección X cerrada: lo que sigue no depende de que haya una vista.
        importador.alTerminar = {
            SesionWebX.compartida.importacionTerminada()
            AnalizadorGuardadosX.compartido.solicitar()
        }
        // Ya se ha entrado en X: lo que esperaba a que hubiera sesión puede seguir.
        SesionWebX.compartida.alEntrar = { [weak importador] in
            if importador?.estado == .terminado(.sinSesion) { importador?.descartar() }
        }
        return importador
    }()

    @ObservationIgnored var alTerminar: (() -> Void)?
    /// Mientras dura, macOS no duerme la app aunque nadie la mire.
    @ObservationIgnored private var actividad: (any NSObjectProtocol)?

    struct Cuenta: Equatable {
        var nuevas = 0
        var conocidas = 0
        /// Las había quitado la persona y no vuelven.
        var quitadas = 0
        var sinLeer = 0
        /// Traídas de X que ya no están en los marcadores; `nil` si no se ha mirado.
        var fuera: Int?
        var vistas: Int { nuevas + conocidas + quitadas + sinLeer }
    }

    enum Final: Equatable {
        case completa
        case parada
        /// X dejó de enseñar marcadores antes de llegar al final.
        case interrumpida
        /// Se salió de los marcadores o del navegador.
        case salio
        case sinSesion
        case vacia
        case estructura
        case sinRespuesta
        case fallo(String)
    }

    enum Estado: Equatable {
        case inactivo
        case abriendo
        case trayendo
        /// X ha dejado de mandar: se vuelve a intentar a esa hora.
        case esperando(Date)
        case terminado(Final)
    }

    private(set) var estado: Estado = .inactivo
    private(set) var cuenta = Cuenta()
    /// Aumenta cada vez que acaba habiendo leído algo.
    private(set) var pasadas = 0

    var enMarcha: Bool {
        switch estado {
        case .abriendo, .trayendo, .esperando: true
        case .inactivo, .terminado: false
        }
    }
    /// La ha empezado Brida para ver si hay algo nuevo.
    private(set) var automatica = false
    /// Se recorren todos para saber cuáles ya no están en X.
    private(set) var entera = false
    /// Cuándo acabó bien la última.
    private(set) var ultima: Date?

    /// Tras llegar una vez al final, basta con lo que haya delante de lo ya traído.
    static let claveCompleta = "x.marcadores.completa"
    /// Alguna vez se llegó al final, aunque después se haya cortado otra.
    static let claveHecha = "x.marcadores.hecha"
    static let claveUltima = "x.marcadores.ultima"
    private static let conocidasSeguidas = 30
    private static let pasosAlFinal = 3
    private static let pasosSinNada = 6
    /// Lo que tarda en irse solo el aviso de que ha ido bien.
    private static let avisoCompleta = Duration.seconds(10)

    @ObservationIgnored private let pagina: any PaginaMarcadoresX
    @ObservationIgnored private let almacen: AlmacenColeccionesX
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let pausa: Duration
    @ObservationIgnored private let plazo: Duration
    @ObservationIgnored private let esperas: [Duration]
    /// Cuántas veces seguidas se ha cortado, y lo que ya se ha contado: al seguir, X enseña otra vez lo primero.
    @ObservationIgnored private var cortes = 0
    @ObservationIgnored private var contadas = Set<String>()
    /// Cada importación tiene su turno: lo que llegue de una ya parada no cuenta.
    @ObservationIgnored private var turno = 0
    @ObservationIgnored private(set) var tarea: Task<Void, Never>?
    /// Al acabar: si espera a la persona, y si la empezó Brida.
    @ObservationIgnored var alAcabar: (_ pideAtencion: Bool, _ automatica: Bool) -> Void = { _, _ in }

    /// `pausa` entre pasos, para no apurar a X; `plazo`, lo que se espera a que la página responda; `esperas`, cuánto se
    /// descansa cada vez que X deja de mandar antes de seguir.
    init(pagina: any PaginaMarcadoresX, almacen: AlmacenColeccionesX, defaults: UserDefaults = .standard,
         pausa: Duration = .milliseconds(700), plazo: Duration = .seconds(30),
         esperas: [Duration] = [.seconds(120), .seconds(300), .seconds(900)]) {
        self.pagina = pagina
        self.almacen = almacen
        self.defaults = defaults
        self.pausa = pausa
        self.plazo = plazo
        self.esperas = esperas
        ultima = defaults.object(forKey: Self.claveUltima) as? Date
    }

    /// `entera`: recorre todos aunque ya se conozcan, para saber cuáles se han quitado en X.
    func empezar(automatica: Bool = false, entera: Bool = false) {
        guard !enMarcha else { return }
        self.entera = entera
        turno += 1
        self.automatica = automatica
        cuenta = Cuenta()
        contadas = []
        cortes = 0
        estado = .abriendo
        pagina.abrirMarcadores()
        actividad = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Marcadores de X")
        let mio = turno
        tarea = Task { await recorrer(mio) }
    }

    func parar() {
        guard enMarcha else { return }
        terminar(.parada)
    }

    /// Espera a que la persona haga algo: entrar en X, o saber que X ha cambiado su página.
    var pideAtencion: Bool { estado == .terminado(.sinSesion) || estado == .terminado(.estructura) }

    func descartar() {
        guard !enMarcha else { return }
        estado = .inactivo
    }

    private func terminar(_ final: Final) {
        if [.interrumpida, .sinRespuesta].contains(final), cuenta.vistas > 0, cortes < esperas.count { return seguirLuego() }
        turno += 1
        if final == .completa {
            defaults.set(true, forKey: Self.claveCompleta)
            defaults.set(true, forKey: Self.claveHecha)
            ultima = .now
            defaults.set(ultima, forKey: Self.claveUltima)
        }
        // Lo que Brida mira por su cuenta no pide atención si ha ido bien.
        estado = automatica && final == .completa ? .inactivo : .terminado(final)
        alAcabar(pideAtencion, automatica)
        if cuenta.vistas > 0 { pasadas += 1 }
        if let actividad { ProcessInfo.processInfo.endActivity(actividad) }
        actividad = nil
        alTerminar?()
        // Lo que se ha comprobado se queda a la vista hasta que la persona lo lea.
        if estado == .terminado(.completa), !entera {
            let mio = turno
            Task {
                await Self.dormir(Self.avisoCompleta)
                if turno == mio { descartar() }
            }
        }
    }

    /// X corta a quien baja muy deprisa. Lo leído ya está guardado: se descansa y se sigue desde donde se dejó.
    private func seguirLuego() {
        turno += 1
        let (mio, espera) = (turno, esperas[cortes])
        cortes += 1
        pasadas += 1
        estado = .esperando(Date.now.addingTimeInterval(espera / .seconds(1)))
        tarea = Task {
            await Self.dormir(espera)
            // No se le quita la página a quien la está usando: se mira otra vez al cabo de un minuto.
            while turno == mio, pagina.enOtraCosa {
                let rato = min(espera, .seconds(60))
                estado = .esperando(Date.now.addingTimeInterval(rato / .seconds(1)))
                await Self.dormir(rato)
            }
            guard turno == mio else { return }
            seguir()
            await tarea?.value
        }
    }

    /// Sigue ya, sin esperar a la hora.
    func seguir() {
        guard case .esperando = estado else { return }
        turno += 1
        let mio = turno
        estado = .trayendo
        pagina.abrirMarcadores()
        tarea = Task { await recorrer(mio) }
    }

    private func recorrer(_ mio: Int) async {
        let hastaLoConocido = !entera && defaults.bool(forKey: Self.claveCompleta)
        let reloj = ContinuousClock()
        let inicio = reloj.now
        var ultimaRespuesta = inicio
        var haLlegado = false
        var seguidas = 0, sinNada = 0, fuera = 0, sinEntender = 0
        var siguiente = Date.now

        while turno == mio {
            if pagina.vaciada { return terminar(.salio) }
            if let causa = pagina.fallo { return terminar(.fallo(causa)) }
            let leido = await pagina.paso().flatMap(ValidadorCapturaX.validarPaso)
            guard turno == mio else { return }
            if pagina.vaciada { return terminar(.salio) }

            guard let leido else {
                if ultimaRespuesta.duration(to: reloj.now) > plazo {
                    return await terminarSinPagina(.sinRespuesta, mio)
                }
                await descansar()
                continue
            }
            ultimaRespuesta = reloj.now

            guard leido.enMarcadores else {
                fuera += 1
                if haLlegado {
                    if fuera >= Self.pasosAlFinal { return await terminarSinPagina(.salio, mio) }
                } else {
                    // Mientras carga la suya, responde la página de antes: no es que la persona se haya ido.
                    if fuera >= Self.pasosAlFinal, await pagina.pideEntrar() {
                        guard turno == mio else { return }
                        return terminar(.sinSesion)
                    }
                    guard turno == mio else { return }
                    if inicio.duration(to: reloj.now) > plazo {
                        // Si X la ha llevado a otra página suya, es que la ha movido; si no, es que no carga.
                        return terminar(leido.ruta.hasPrefix("/i/") ? .estructura : .sinRespuesta)
                    }
                }
                await descansar()
                continue
            }
            fuera = 0
            haLlegado = true

            sinEntender = leido.estructuraCambiada ? sinEntender + 1 : 0
            if sinEntender >= Self.pasosAlFinal { return terminar(.estructura) }

            do {
                let lote = try await almacen.guardarLote(leido.capturas, origen: .marcadorX, ahora: siguiente,
                                                         trasLoConocido: !hastaLoConocido)
                siguiente = lote.siguiente
                // Antes de mirar el turno: lo guardado, guardado está, aunque se acabe de parar.
                let repetidas = leido.capturas.count { !contadas.insert($0.raiz.identificador).inserted }
                cuenta.nuevas += lote.nuevas
                cuenta.quitadas += lote.quitadas
                cuenta.conocidas += max(0, lote.conocidas + lote.enConflicto - repetidas)
                cuenta.sinLeer += leido.ilegibles
                if lote.nuevas > 0 { cortes = 0 }
                guard turno == mio else { pasadas += 1; return }
                if lote.nuevas > 0 {
                    // Si se corta a medias queda un hueco: la próxima vez habrá que llegar otra vez al final.
                    defaults.set(false, forKey: Self.claveCompleta)
                    seguidas = 0
                } else {
                    seguidas += lote.conocidas + lote.quitadas
                }
            } catch {
                guard turno == mio else { return }
                return terminar(.fallo(ModeloX.causa(de: error)))
            }
            if cuenta.vistas > 0 { estado = .trayendo }
            if hastaLoConocido, seguidas >= Self.conocidasSeguidas { return terminar(.completa) }

            sinNada = leido.capturas.isEmpty && leido.ilegibles == 0 ? sinNada + 1 : 0
            if cuenta.vistas > 0, sinNada >= Self.pasosAlFinal, leido.alFinal, !leido.cargando {
                // Con alguna que no se pudo leer no se sabe si falta: no se apunta nada.
                if entera, cuenta.sinLeer == 0 {
                    do { cuenta.fuera = try await almacen.contrastar(con: contadas) } catch { return terminar(.fallo(ModeloX.causa(de: error))) }
                    guard turno == mio else { return }
                }
                return terminar(.completa)
            }
            if sinNada >= Self.pasosSinNada {
                return cuenta.vistas > 0 ? terminar(.interrumpida) : await terminarSinPagina(.vacia, mio)
            }
            await descansar()
        }
    }

    /// Lo que falla sin haber leído nada suele ser que no hay sesión: se pregunta a la página antes de decir otra cosa.
    private func terminarSinPagina(_ final: Final, _ mio: Int) async {
        let entrar = await pagina.pideEntrar()
        guard turno == mio else { return }
        terminar(entrar ? .sinSesion : final)
    }

    private func descansar() async { await Self.dormir(pausa) }

    private static func dormir(_ rato: Duration) async {
        do { try await Task.sleep(for: rato) } catch { /* Nadie cancela esta tarea: el turno decide si sigue. */ }
    }
}
