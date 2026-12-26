//
//  UtilidadSonido.swift — el volumen de cada app y por dónde suena el Mac
//
//  Solo pasa por Brida el sonido de las apps a las que se les ha cambiado el volumen, y solo mientras suenan. Con todas al 100 %
//  no hay nada montado.
//

import Foundation
import GestorModelosCore
import Observation
import SwiftUI

@MainActor
@Observable
final class UtilidadSonido: UtilidadBarra {
    let id = IdUtilidadBarra.sonido
    private(set) var salidas: [AparatoAudio] = []
    private(set) var entradas: [AparatoAudio] = []
    private(set) var salida: String?
    private(set) var entrada: String?
    private(set) var volumen: Float?
    private(set) var mudo: Bool?
    /// Las que suenan y las que tienen un volumen propio.
    private(set) var apps: [AppSonora] = []
    /// El volumen de cada app que no va al 100 %.
    private(set) var volumenes: [String: Float] = [:]
    private(set) var fases: [String: FaseMezcla] = [:]
    /// Apps que suenan y de las que no llega nada: casi siempre, porque falta el permiso.
    private(set) var sinOir: Set<String> = []

    static let maximo: Float = 1.5

    @ObservationIgnored private let archivo: URL
    @ObservationIgnored private let mac: any SonidoMac
    @ObservationIgnored private let permisos: any ServicioPermisosUtilidad
    @ObservationIgnored private let preguntar: @MainActor (PreguntaUtilidad) -> Void
    @ObservationIgnored private let paciencia: Duration
    @ObservationIgnored private var mezclas: [String: any MezclaAudio] = [:]
    /// Cuál es la mezcla de ahora de cada app.
    @ObservationIgnored private var turnos: [String: UUID] = [:]
    @ObservationIgnored private var esperas: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var mirada = MiradaUtilidad.nadie
    @ObservationIgnored private var encendida = false
    /// Se ha oído alguna app desde que se abrió la barra: el permiso está.
    @ObservationIgnored private var probado = false

    convenience init(_ entorno: EntornoUtilidad) {
        self.init(carpeta: entorno.carpeta, mac: SonidoSistema(), permisos: entorno.permisos, preguntar: entorno.preguntar)
    }

    init(carpeta: URL, mac: any SonidoMac, permisos: any ServicioPermisosUtilidad, preguntar: @escaping @MainActor (PreguntaUtilidad) -> Void = { _ in },
         paciencia: Duration = .seconds(4)) {
        archivo = carpeta.appendingPathComponent("volumenes.json")
        self.mac = mac
        self.permisos = permisos
        self.preguntar = preguntar
        self.paciencia = paciencia
        mac.alCambiar = { [weak self] in self?.ponerAlDia() }
    }

    var descripcion: String { TextosSonido.t("sonido.descripcion") }

    var estado: String {
        let nombre = salidas.first { $0.id == salida }?.nombre ?? TextosSonido.t("sonido.sin-salida")
        if mudo == true { return TextosSonido.t("sonido.estado.mudo", nombre) }
        return volumen.map { TextosSonido.t("sonido.estado", nombre, Self.porcentaje($0)) } ?? nombre
    }

    static func porcentaje(_ volumen: Float) -> String { FormatoNumeros.porcentaje(Double(volumen), decimales: 0...0) }

    // MARK: Vida

    func arrancar() {
        encendida = true
        volumenes = (try? Data(contentsOf: archivo)).flatMap { try? JSONDecoder().decode([String: Float].self, from: $0) } ?? [:]
        volumenes = volumenes.filter { $0.value.isFinite && (0...Self.maximo).contains($0.value) }
        ajustarVigilancia()
    }

    func parar() {
        encendida = false
        mac.vigilar(false)
        mezclas.values.forEach { $0.parar() }
        mezclas = [:]
        turnos = [:]
        esperas.values.forEach { $0.cancel() }
        esperas = [:]
        fases = [:]
        sinOir = []
        volumenes = [:]
        apps = []
    }

    func mirar(_ nueva: MiradaUtilidad) {
        mirada = nueva
        ajustarVigilancia()
    }

    /// Con todo al 100 % y nadie mirando no se escucha nada.
    private func ajustarVigilancia() {
        let hace = encendida && (mirada != .nadie || !volumenes.isEmpty)
        mac.vigilar(hace)
        if hace { ponerAlDia() }
    }

    func mando() -> AnyView? { volumen == nil ? nil : AnyView(MandoSonido(utilidad: self)) }
    func pantalla() -> AnyView { AnyView(VistaSonido(utilidad: self)) }

    // MARK: Al día

    private func ponerAlDia() {
        guard encendida else { return }
        let antes = salida
        salida = mac.salida
        // Cada mezcla va atada a una salida: al cambiarla se montan de nuevo.
        if antes != nil, salida != antes { for id in Array(mezclas.keys) { quitarMezcla(id) } }
        if mirada != .nadie {
            salidas = mac.salidas
            entradas = mac.entradas
            entrada = mac.entrada
            volumen = mac.volumen
            mudo = mac.mudo
        }
        let todas = mac.apps()
        apps = todas.filter { $0.suena || volumenes[$0.id] != nil }
        for id in mezclas.keys where !todas.contains(where: { $0.id == id }) { quitarMezcla(id) }
        for app in todas { ajustarMezcla(app) }
    }

    private func ajustarMezcla(_ app: AppSonora) {
        guard let pedido = volumenes[app.id], let salida else { return quitarMezcla(app.id) }
        // Una que ha fallado no se reintenta sola: se vuelve a probar al tocar su volumen.
        guard fases[app.id] != .fallo else { return }
        if mezclas[app.id] == nil {
            guard app.suena else { return }
            // Al cambiar de salida se monta otra: lo que aún diga la de antes ya no cuenta.
            let turno = UUID()
            turnos[app.id] = turno
            mezclas[app.id] = mac.mezclar(app, salida: salida, ganancia: pedido, probado: probado) { [weak self] fase in
                if let self, turnos[app.id] == turno { haCambiado(app.id, fase) }
            }
        }
        mezclas[app.id]?.ganancia = pedido
        mezclas[app.id]?.seguir(app.procesos)
        mezclas[app.id]?.sonando(app.suena)
        esperarSonido(app)
    }

    /// macOS no dice si el permiso falta: entrega silencio. Si la app suena y no llega nada en un rato, se explica.
    private func esperarSonido(_ app: AppSonora) {
        guard app.suena, fases[app.id] != .alMando else {
            esperas.removeValue(forKey: app.id)?.cancel()
            sinOir.remove(app.id)
            return
        }
        guard esperas[app.id] == nil else { return }
        esperas[app.id] = Task { [weak self, paciencia] in
            try? await Task.sleep(for: paciencia)
            guard !Task.isCancelled, let self, fases[app.id] != .alMando else { return }
            sinOir.insert(app.id)
        }
    }

    private func haCambiado(_ id: String, _ fase: FaseMezcla) {
        guard mezclas[id] != nil else { return }
        fases[id] = fase
        switch fase {
        case .alMando:
            probado = true
            esperas.removeValue(forKey: id)?.cancel()
            sinOir.remove(id)
        case .fallo:
            mezclas[id] = nil
            esperas.removeValue(forKey: id)?.cancel()
        case .esperando:
            break
        }
    }

    private func quitarMezcla(_ id: String) {
        mezclas.removeValue(forKey: id)?.parar()
        turnos[id] = nil
        esperas.removeValue(forKey: id)?.cancel()
        fases[id] = nil
        sinOir.remove(id)
    }

    // MARK: Lo que hace la persona

    func volumen(de app: AppSonora) -> Float { volumenes[app.id] ?? 1 }

    /// La primera vez dice para qué es el permiso, antes de que macOS lo pida.
    func ponerVolumen(_ nuevo: Float, a app: AppSonora) {
        guard probado || FileManager.default.fileExists(atPath: archivo.path) else {
            return preguntar(PreguntaUtilidad(titulo: TextosSonido.t("sonido.permiso.titulo"), texto: TextosSonido.t("sonido.permiso.motivo"),
                                              boton: TextosUtilidades.t("utilidades.permiso.dar"), destructiva: false) { [weak self] in
                self?.guardar()
                self?.ponerVolumen(nuevo, a: app)
            })
        }
        let redondo = (min(Self.maximo, max(0, nuevo)) * 100).rounded() / 100
        // Cerca del 100 % se queda en él: es el único punto en el que la app no pasa por Brida.
        let guardado = abs(redondo - 1) < 0.03 ? nil : redondo
        // Al arrastrar llegan muchos avisos con el mismo valor.
        guard guardado != volumenes[app.id] || fases[app.id] == .fallo else { return }
        volumenes[app.id] = guardado
        if fases[app.id] == .fallo { fases[app.id] = nil }
        guardar()
        ajustarMezcla(app)
        ajustarVigilancia()
    }

    private func guardar() {
        // Si no se puede guardar, el volumen vale igual hasta que se cierre la barra.
        try? FileManager.default.createDirectory(at: archivo.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(volumenes).write(to: archivo, options: .atomic)
    }

    func ponerVolumenGeneral(_ nuevo: Float) {
        if mudo == true, nuevo > 0 { mac.ponerMudo(false) }
        mac.ponerVolumen(min(1, max(0, nuevo)))
        volumen = min(1, max(0, nuevo))
        mudo = mac.mudo
    }

    func callar(_ si: Bool) {
        mac.ponerMudo(si)
        mudo = mac.mudo
    }

    func elegirSalida(_ id: String) { mac.elegirSalida(id) }
    func elegirEntrada(_ id: String) { mac.elegirEntrada(id) }
    func abrirPermiso() { permisos.pedir(.audioSistema) }
}

enum TextosSonido: TextosDeUtilidad {
    static let tabla = "UtilidadSonido"
}
