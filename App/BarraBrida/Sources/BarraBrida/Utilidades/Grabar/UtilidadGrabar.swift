//
//  UtilidadGrabar.swift — grabar una pantalla, una ventana, una app o una zona
//
//  El vídeo va a la carpeta que se elija, nunca a la de la utilidad: apagarla no borra ninguna grabación.
//

import AppKit
import AVFoundation
import GestorModelosCore
import Observation
import SwiftUI

struct AjustesGrabar: Codable, Equatable {
    var opciones = OpcionesGrabacion()
    /// `nil`: «Brida», en Películas.
    var carpeta: String?
}

struct GrabacionHecha: Equatable {
    let url: URL
    let segundos: Double
    let bytes: Int64
}

@MainActor
@Observable
final class UtilidadGrabar: UtilidadBarra {
    enum Fase: Equatable {
        case lista, eligiendo, empezando, cerrando
        case grabando(desde: Date)
    }

    let id = IdUtilidadBarra.grabar
    private(set) var fase = Fase.lista
    private(set) var ajustes = AjustesGrabar()
    private(set) var ultima: GrabacionHecha?
    private(set) var nota: String?
    private(set) var microfonoNegado = false
    /// Cambia cada segundo mientras se graba.
    private(set) var segundos = 0

    @ObservationIgnored private let archivo: URL
    @ObservationIgnored private let peliculas: URL
    @ObservationIgnored private let grabador: any GrabadorPantalla
    @ObservationIgnored private let selector: any SelectorZona
    @ObservationIgnored private let aviso: any AvisoGrabacion
    @ObservationIgnored private let microfono: () async -> Bool
    @ObservationIgnored private let libre: (URL) -> Int64
    @ObservationIgnored private let cerrarPanel: () -> Void
    @ObservationIgnored private var tarea: Task<Void, Never>?
    @ObservationIgnored private var reloj: Task<Void, Never>?
    @ObservationIgnored private var destino: URL?
    /// Se paró sola antes de terminar de empezar.
    @ObservationIgnored private var paradaTemprana: ErrorGrabacion?
    /// Para que Brida no se reinicie a media grabación.
    @ObservationIgnored private let enCurso: GrabacionEnCurso
    /// Con menos sitio que esto no se empieza, y si se llega a la mitad se para.
    static let minimoLibre: Int64 = 2_000_000_000

    convenience init(_ entorno: EntornoUtilidad) {
        self.init(carpeta: entorno.carpeta, peliculas: FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask)[0], grabador: GrabadorSistema(),
                  selector: SelectorZonaSistema(), aviso: AvisoGrabacionBarra(), microfono: { await AVCaptureDevice.requestAccess(for: .audio) },
                  libre: { url in (try? url.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity).map(Int64.init) ?? .max },
                  cerrarPanel: { entorno.acciones.cerrar(false) })
    }

    init(carpeta: URL, peliculas: URL, grabador: any GrabadorPantalla, selector: any SelectorZona, aviso: any AvisoGrabacion, microfono: @escaping () async -> Bool,
         libre: @escaping (URL) -> Int64, cerrarPanel: @escaping () -> Void) {
        archivo = carpeta.appendingPathComponent("ajustes.json")
        enCurso = GrabacionEnCurso(carpeta: carpeta)
        self.peliculas = peliculas
        self.grabador = grabador
        self.selector = selector
        self.aviso = aviso
        self.microfono = microfono
        self.libre = libre
        self.cerrarPanel = cerrarPanel
        grabador.alDetenerse = { [weak self] in self?.seHaParado($0) }
        aviso.alPulsar = { [weak self] in self?.dejarDeGrabar() }
    }

    var descripcion: String { TextosGrabar.t("grabar.descripcion") }
    var estado: String {
        switch fase {
        case .lista: ultima.map { TextosGrabar.t("grabar.estado.ultima", Self.tiempo(Int($0.segundos.rounded()))) } ?? TextosGrabar.t("grabar.estado.lista")
        case .eligiendo, .empezando: TextosGrabar.t("grabar.estado.eligiendo")
        case .grabando: TextosGrabar.t("grabar.estado.grabando", Self.tiempo(segundos))
        case .cerrando: TextosGrabar.t("grabar.estado.cerrando")
        }
    }

    /// Un atajo para empezar y parar sin abrir el panel.
    var accionesConAtajo: [AccionConAtajo] { [AccionConAtajo(clave: "empezar-parar", nombre: TextosGrabar.t("grabar.accion"))] }

    func hacer(_ accion: String) {
        guard accion == "empezar-parar" else { return }
        if grabando { dejarDeGrabar() } else { empezar(conZona: false) }
    }

    var grabando: Bool { if case .grabando = fase { true } else { false } }
    var carpeta: URL { ajustes.carpeta.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? peliculas.appendingPathComponent("Brida", isDirectory: true) }

    static func tiempo(_ segundos: Int) -> String {
        let horas = segundos / 3600, resto = String(format: "%02d:%02d", segundos / 60 % 60, segundos % 60)
        return horas > 0 ? "\(horas):\(resto)" : resto
    }

    // MARK: Vida

    func arrancar() { ajustes = (try? Data(contentsOf: archivo)).flatMap { try? JSONDecoder().decode(AjustesGrabar.self, from: $0) } ?? AjustesGrabar() }

    func parar() {
        tarea?.cancel()
        tarea = nil
        acabarReloj()
        selector.cancelar()
        grabador.soltar()
        fase = .lista
        ultima = nil
        nota = nil
        microfonoNegado = false
        ajustes = AjustesGrabar()
    }

    func mando() -> AnyView? { AnyView(MandoGrabar(utilidad: self)) }
    func pantalla() -> AnyView { AnyView(VistaGrabar(utilidad: self)) }

    /// Para las pruebas: espera a lo que esté en marcha.
    func terminar() async { await tarea?.value }

    // MARK: Ajustes

    func ponerOpciones(_ opciones: OpcionesGrabacion) {
        let pideMicrofono = opciones.microfono && !ajustes.opciones.microfono
        ajustes.opciones = opciones
        guardar()
        guard pideMicrofono else { return }
        Task {
            microfonoNegado = !(await microfono())
            if microfonoNegado {
                ajustes.opciones.microfono = false
                guardar()
            }
        }
    }

    func ponerCarpeta(_ url: URL) {
        ajustes.carpeta = url.path
        guardar()
    }

    private func guardar() {
        do {
            try FileManager.default.createDirectory(at: archivo.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try JSONEncoder().encode(ajustes).write(to: archivo, options: .atomic)
        } catch {
            nota = TextosGrabar.t("grabar.nota.ajustes")
        }
    }

    // MARK: Grabar

    func empezar(conZona: Bool) {
        guard fase == .lista, tarea == nil else { return }
        nota = nil
        do { try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true) } catch { return nota = TextosGrabar.t("grabar.nota.carpeta") }
        guard libre(carpeta) >= Self.minimoLibre else { return nota = TextosGrabar.t("grabar.nota.sin-sitio") }
        fase = .eligiendo
        cerrarPanel()
        tarea = Task { [weak self] in
            await self?.preparar(conZona: conZona)
            guard !Task.isCancelled, let self else { return }
            tarea = nil
            if grabando, let paradaTemprana { seHaParado(paradaTemprana) }
        }
    }

    private func preparar(conZona: Bool) async {
        do {
            let fuente = try await grabador.elegir()
            var zona: CGRect?
            if conZona {
                zona = await marcar()
                guard let marcada = zona, !marcada.intersection(fuente.marco).isEmpty else { throw ErrorGrabacion.cancelada }
            }
            try Task.checkCancellation()
            fase = .empezando
            let url = Self.nombreLibre(en: carpeta)
            destino = url
            paradaTemprana = nil
            try await grabador.empezar(fuente, zona: zona, opciones: ajustes.opciones, en: url)
            try Task.checkCancellation()
            fase = .grabando(desde: Date())
            contar()
            enCurso.apuntar()
        } catch {
            // Apagada a medias: si nadie ha empezado otra, que no quede nada en marcha.
            guard !Task.isCancelled else { return tarea == nil ? grabador.soltar() : () }
            grabador.soltar()
            fase = .lista
            if case let ErrorGrabacion.fallo(motivo) = error { nota = TextosGrabar.t("grabar.nota.fallo", motivo) }
            else if error as? ErrorGrabacion != .cancelada { nota = TextosGrabar.t("grabar.nota.fallo", error.localizedDescription) }
        }
    }

    private func marcar() async -> CGRect? {
        await withCheckedContinuation { sigue in selector.elegir(instruccion: TextosGrabar.t("grabar.zona.instruccion")) { sigue.resume(returning: $0) } }
    }

    /// El nombre lleva la fecha; si ya hay uno igual, un número.
    static func nombreLibre(en carpeta: URL, ahora: Date = Date()) -> URL {
        let hora = ahora.formatted(Date.VerbatimFormatStyle(format: "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)).\(minute: .twoDigits).\(second: .twoDigits)",
                                                            timeZone: .current, calendar: Calendar(identifier: .gregorian)))
        let base = TextosGrabar.t("grabar.archivo", hora)
        var url = carpeta.appendingPathComponent(base + ".mov"), numero = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = carpeta.appendingPathComponent("\(base) \(numero).mov")
            numero += 1
        }
        return url
    }

    /// Solo corre mientras se graba.
    private func contar() {
        segundos = 0
        aviso.poner(Self.tiempo(0))
        reloj = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, !Task.isCancelled, case let .grabando(desde) = fase else { return }
                segundos = Int(Date().timeIntervalSince(desde))
                aviso.poner(Self.tiempo(segundos))
                // Lleno del todo, macOS se resiente entero: se para antes.
                if segundos % 10 == 0, libre(carpeta) < Self.minimoLibre / 2 { return seHaParado(.sinSitio) }
            }
        }
    }

    private func acabarReloj() {
        reloj?.cancel()
        reloj = nil
        aviso.poner(nil)
        enCurso.quitar()
    }

    func dejarDeGrabar() { cerrar(motivo: nil) }

    private func seHaParado(_ error: ErrorGrabacion) {
        if fase == .empezando { return paradaTemprana = error }
        let motivo = switch error {
        case .sinSitio: TextosGrabar.t("grabar.nota.lleno")
        case let .fallo(motivo): TextosGrabar.t("grabar.nota.fallo", motivo)
        default: TextosGrabar.t("grabar.nota.detenida")
        }
        cerrar(motivo: motivo)
    }

    private func cerrar(motivo: String?) {
        guard case let .grabando(desde) = fase, let destino else { return }
        let duracion = Date().timeIntervalSince(desde)
        fase = .cerrando
        acabarReloj()
        tarea = Task { [weak self] in
            guard let self else { return }
            let hay = await grabador.parar()
            tarea = nil
            guard !Task.isCancelled else { return }
            fase = .lista
            nota = motivo
            if hay {
                let bytes = (try? destino.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                ultima = GrabacionHecha(url: destino, segundos: duracion, bytes: Int64(bytes))
            } else {
                nota = motivo ?? TextosGrabar.t("grabar.nota.vacia")
            }
        }
    }

    // MARK: La última

    func ensenar() { if let ultima { NSWorkspace.shared.activateFileViewerSelecting([ultima.url]) } }
    func abrir() { if let ultima { NSWorkspace.shared.open(ultima.url) } }

    func tirar() {
        guard let ultima else { return }
        do {
            try FileManager.default.trashItem(at: ultima.url, resultingItemURL: nil)
            self.ultima = nil
        } catch {
            nota = TextosGrabar.t("grabar.nota.tirar")
        }
    }
}

enum TextosGrabar: TextosDeUtilidad { static let tabla = "UtilidadGrabar" }
