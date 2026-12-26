//
//  UtilidadMantenerActivo.swift — que el Mac no se duerma durante un rato
//
//  No hay temporizador que mire la hora: el límite lo lleva macOS y aquí solo se espera una vez a que acabe. Lo que está en
//  marcha se apunta en su carpeta, porque la barra se relanza sola al actualizarse y no debe dejar dormir el Mac por eso.
//

import AppKit
import GestorModelosCore
import Observation
import SwiftUI

struct TurnoDespierto: Codable, Equatable, Sendable {
    var hasta: Date?
    /// Se acaba cuando se cierre esta app.
    var app: String?
    var nombreApp: String?
}

struct AjustesMantenerActivo: Codable, Equatable, Sendable {
    /// `nil`: sin límite.
    var minutos: Int? = 60
    /// También la pantalla, no solo el Mac.
    var pantalla = true
    static let duraciones: [Int?] = [30, 60, 120, 480, nil]
    /// Por debajo se deja dormir el Mac: mejor eso que quedarse sin batería a medias.
    static let bateriaMinima = 20
}

@MainActor
@Observable
final class UtilidadMantenerActivo: UtilidadBarra {
    let id = IdUtilidadBarra.mantenerActivo
    private(set) var turno: TurnoDespierto?
    private(set) var ajustes = AjustesMantenerActivo()
    /// Por qué se paró solo o no se pudo empezar.
    private(set) var nota: String?

    @ObservationIgnored private let carpeta: URL
    @ObservationIgnored private let energia: any EnergiaMac
    @ObservationIgnored private let abiertas: @MainActor () -> [AppAbierta]
    @ObservationIgnored private let ahora: @MainActor () -> Date
    @ObservationIgnored private var fin: Task<Void, Never>?
    @ObservationIgnored private var observador: NSObjectProtocol?

    convenience init(_ entorno: EntornoUtilidad) {
        self.init(carpeta: entorno.carpeta, energia: EnergiaSistema())
    }

    init(carpeta: URL, energia: any EnergiaMac, abiertas: @escaping @MainActor () -> [AppAbierta] = AppAbierta.todas,
         ahora: @escaping @MainActor () -> Date = { Date() }) {
        self.carpeta = carpeta
        self.energia = energia
        self.abiertas = abiertas
        self.ahora = ahora
    }

    var descripcion: String { TextosMantenerActivo.t("despierto.descripcion") }
    var tieneBateria: Bool { energia.tieneBateria }

    var estado: String {
        guard let turno else { return nota ?? TextosMantenerActivo.t("despierto.estado.no") }
        if let nombre = turno.nombreApp { return TextosMantenerActivo.t("despierto.estado.app", nombre) }
        guard let hasta = turno.hasta else { return TextosMantenerActivo.t("despierto.estado.siempre") }
        return Self.texto(hasta: hasta, ahora: ahora())
    }

    static func texto(hasta: Date, ahora: Date) -> String {
        // «Hasta las 2:30» de mañana no se entiende sin el día.
        Calendar.current.isDate(hasta, inSameDayAs: ahora)
            ? TextosMantenerActivo.t("despierto.estado.hasta", FormatoNumeros.hora(hasta))
            : TextosMantenerActivo.t("despierto.estado.hasta-manana", FormatoNumeros.hora(hasta))
    }

    // MARK: Vida

    func arrancar() {
        ajustes = leer("ajustes") ?? AjustesMantenerActivo()
        guard let anterior: TurnoDespierto = leer("turno") else { return }
        let sigue = anterior.app.map { app in abiertas().contains { $0.id == app } } ?? (anterior.hasta.map { $0 > ahora() } ?? true)
        if sigue { empezar(anterior) } else { olvidarTurno() }
    }

    func parar() {
        soltar()
        turno = nil
        nota = nil
    }

    func mando() -> AnyView? { AnyView(MandoMantenerActivo(utilidad: self)) }
    func pantalla() -> AnyView { AnyView(VistaMantenerActivo(utilidad: self)) }

    // MARK: Empezar y acabar

    func empezar(minutos: Int?) {
        ajustes.minutos = minutos
        guardar(ajustes, "ajustes")
        empezar(TurnoDespierto(hasta: minutos.map { ahora().addingTimeInterval(Double($0) * 60) }))
    }

    func empezar(hastaCerrar app: AppAbierta) {
        empezar(TurnoDespierto(app: app.id, nombreApp: app.nombre))
    }

    func conPantalla(_ si: Bool) {
        ajustes.pantalla = si
        guardar(ajustes, "ajustes")
        if let turno { empezar(turno) }
    }

    func acabar(porque motivo: String? = nil) {
        soltar()
        olvidarTurno()
        turno = nil
        nota = motivo
    }

    private func empezar(_ nuevo: TurnoDespierto) {
        soltar()
        nota = nil
        if sinBateria() { return acabar(porque: TextosMantenerActivo.t("despierto.nota.bateria", AjustesMantenerActivo.bateriaMinima)) }
        let quedan = nuevo.hasta.map { $0.timeIntervalSince(ahora()) }
        guard energia.mantener(pantalla: ajustes.pantalla, segundos: quedan, motivo: TextosMantenerActivo.t("despierto.motivo")) else {
            return acabar(porque: TextosMantenerActivo.t("despierto.nota.fallo"))
        }
        turno = nuevo
        guardar(nuevo, "turno")
        if let quedan {
            fin = Task { [weak self] in
                // Con el reloj del Mac y no con el de la CPU: si el Mac se duerme a mano, el turno acaba igual a su hora.
                try? await Task.sleep(until: .now + .seconds(max(0, quedan)), tolerance: .seconds(1), clock: .continuous)
                if !Task.isCancelled { self?.acabar() }
            }
        }
        if let app = nuevo.app {
            observador = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main
            ) { [weak self] nota in
                let cerrada = (nota.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
                MainActor.assumeIsolated { if cerrada == app { self?.acabar() } }
            }
        }
        if energia.tieneBateria {
            energia.vigilarBateria { [weak self] in
                guard let self, sinBateria() else { return }
                acabar(porque: TextosMantenerActivo.t("despierto.nota.bateria", AjustesMantenerActivo.bateriaMinima))
            }
        }
    }

    private func sinBateria() -> Bool { energia.bateria.map { $0 < AjustesMantenerActivo.bateriaMinima } ?? false }

    private func soltar() {
        fin?.cancel()
        fin = nil
        if let observador { NSWorkspace.shared.notificationCenter.removeObserver(observador) }
        observador = nil
        energia.vigilarBateria(nil)
        energia.soltar()
    }

    // MARK: Archivos

    private func url(_ nombre: String) -> URL { carpeta.appendingPathComponent("\(nombre).json") }

    private func leer<T: Decodable>(_ nombre: String) -> T? {
        (try? Data(contentsOf: url(nombre))).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }

    /// Si no se puede apuntar, el turno sigue igual: solo se pierde al relanzarse la barra.
    private func guardar(_ valor: some Encodable, _ nombre: String) {
        try? FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        try? JSONEncoder().encode(valor).write(to: url(nombre), options: .atomic)
    }

    private func olvidarTurno() { try? FileManager.default.removeItem(at: url("turno")) }

    // MARK: Apps

    var apps: [AppAbierta] { abiertas() }
}

enum TextosMantenerActivo: TextosDeUtilidad {
    static let tabla = "UtilidadMantenerActivo"
}
