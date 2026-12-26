//
//  UtilidadPuertos.swift — abrir o cerrar el programa que escucha en un puerto
//
//  Se lee una vez al encender, cada vez que se abre su pantalla y al pulsar «Actualizar». Sin sondeos ni temporizador
//  propio. Entre ver un puerto y aceptar el cierre pueden pasar minutos: al aceptar se vuelve a leer todo, también qué es
//  de Brida, y solo se cierra si sigue siendo el mismo programa, escuchando en el mismo puerto.
//

import Foundation
import Observation
import SwiftUI

@MainActor
@Observable
final class UtilidadPuertos: UtilidadBarra {
    let id = IdUtilidadBarra.puertos
    /// `nil` hasta la primera lectura.
    private(set) var escuchas: [EscuchaPuerto]?
    private(set) var escaneando = false
    /// Se le ha pedido a un programa que se cierre y aún no se sabe si lo ha hecho.
    private(set) var cerrando = false
    private(set) var nota: String?
    private(set) var fallo: String?

    @ObservationIgnored private var clases: [Int32: ClaseEscucha] = [:]
    @ObservationIgnored private let fuente: any FuentePuertos
    @ObservationIgnored private let guarda: @Sendable () -> GuardaPuertos
    @ObservationIgnored private let control: any ControlPuertos
    @ObservationIgnored private let espera: Duration
    @ObservationIgnored private let preguntar: @MainActor (PreguntaUtilidad) -> Void
    @ObservationIgnored private var enMarcha = false
    @ObservationIgnored private var generacion = 0
    @ObservationIgnored private var trabajo: Task<Void, Never>?

    convenience init(_ entorno: EntornoUtilidad) {
        self.init(fuente: EscaneoPuertos(), guarda: { .actual() }, control: ControlPuertosSistema(), preguntar: entorno.preguntar)
    }

    /// `espera`: cuánto se le da a un programa para cerrarse antes de decir que sigue abierto.
    init(fuente: any FuentePuertos, guarda: @escaping @Sendable () -> GuardaPuertos, control: any ControlPuertos, espera: Duration = .seconds(3),
         preguntar: @escaping @MainActor (PreguntaUtilidad) -> Void = { _ in }) {
        self.fuente = fuente
        self.guarda = guarda
        self.control = control
        self.espera = espera
        self.preguntar = preguntar
    }

    var descripcion: String { TextosPuertos.t("puertos.descripcion") }

    var estado: String {
        guard let escuchas else { return TextosPuertos.t("puertos.estado.buscando") }
        guard !escuchas.isEmpty else { return TextosPuertos.t("puertos.estado.ninguno") }
        return TextosPuertos.t("puertos.estado.escuchas", escuchas.count)
    }

    var tono: TonoEstadoBarra { escuchas == nil ? .desconocido : .activo }
    var ocupada: Bool { escaneando || cerrando }

    func clase(_ escucha: EscuchaPuerto) -> ClaseEscucha { clases[escucha.pid] ?? .sinIdentificar }

    // MARK: Vida

    func arrancar() {
        enMarcha = true
        refrescar()
    }

    func parar() {
        enMarcha = false
        generacion += 1
        trabajo?.cancel()
        trabajo = nil
        escuchas = nil
        clases = [:]
        escaneando = false
        cerrando = false
        nota = nil
        fallo = nil
    }

    /// Volver a leer los puertos: al abrir la pantalla o al pulsar «Actualizar».
    func refrescar() {
        guard enMarcha, !cerrando else { return }
        nota = nil
        fallo = nil
        escaneando = true
        empezar { utilidad, pedida in
            _ = await utilidad.leer(pedida)
            if utilidad.generacion == pedida { utilidad.escaneando = false }
        }
    }

    private func empezar(_ tarea: @escaping @MainActor (UtilidadPuertos, Int) async -> Void) {
        trabajo?.cancel()
        generacion += 1
        let pedida = generacion
        trabajo = Task { [weak self] in
            guard let self else { return }
            await tarea(self, pedida)
            if generacion == pedida { trabajo = nil }
        }
    }

    /// Lee los puertos y qué es de Brida en este momento: puede haber arrancado un modelo desde la vez anterior. `false` si ya no hace falta.
    private func leer(_ pedida: Int) async -> Bool {
        let (lista, suyas) = await Task.detached(priority: .userInitiated) { [fuente, guarda] in
            let leidas = fuente.leer()
            return (Self.ordenar(leidas), guarda().clases(leidas))
        }.value
        guard enMarcha, generacion == pedida, !Task.isCancelled else { return false }
        clases = suyas
        escuchas = lista
        return true
    }

    func mirar(_ mirada: MiradaUtilidad) {
        if mirada == .pantalla { refrescar() }
    }

    func pantalla() -> AnyView { AnyView(VistaPuertos(utilidad: self)) }

    /// Espera a que acabe lo que haya en curso. Solo para las pruebas.
    func esperarEscaneo() async {
        while let actual = trabajo { await actual.value }
    }

    // MARK: Abrir y cerrar

    func abrir(_ escucha: EscuchaPuerto) {
        let abierto = control.abrir(escucha)
        nota = abierto ? TextosPuertos.t("puertos.nota.abierto", escucha.puerto) : nil
        fallo = abierto ? nil : TextosPuertos.t("puertos.fallo.abrir", escucha.puerto)
    }

    func pedirCerrar(_ escucha: EscuchaPuerto) {
        guard enMarcha, !ocupada else { return }
        nota = nil
        fallo = Self.veto(clase(escucha))
        guard fallo == nil else { return }
        let puertos = Set((escuchas ?? []).filter { $0.pid == escucha.pid }.map(\.puerto) + [escucha.puerto]).sorted()
        let texto = TextosPuertos.t(puertos.count > 1 ? "puertos.cerrar.texto.varios" : "puertos.cerrar.texto", puertos.map(String.init).joined(separator: ", "))
            + " " + TextosPuertos.t(control.esApp(escucha.pid) ? "puertos.cerrar.app" : "puertos.cerrar.programa")
        preguntar(PreguntaUtilidad(titulo: TextosPuertos.t("puertos.cerrar.titulo", escucha.nombre), texto: texto,
                                   boton: TextosPuertos.t("puertos.cerrar.boton")) { [weak self] in self?.cerrar(escucha) })
    }

    private static func veto(_ clase: ClaseEscucha) -> String? {
        switch clase {
        case .privado: nil
        case .deBrida: TextosPuertos.t("puertos.protegido.brida")
        case .delSistema: TextosPuertos.t("puertos.protegido.sistema")
        case .sinIdentificar: TextosPuertos.t("puertos.protegido.sin-identificar")
        case .sinComprobar: TextosPuertos.t("puertos.protegido.sin-comprobar")
        }
    }

    private func cerrar(_ vista: EscuchaPuerto) {
        guard enMarcha, !cerrando else { return }
        escaneando = false
        cerrando = true
        empezar { utilidad, pedida in
            await utilidad.cerrar(vista, pedida)
            if utilidad.generacion == pedida { utilidad.cerrando = false }
        }
    }

    private func cerrar(_ vista: EscuchaPuerto, _ pedida: Int) async {
        guard await leer(pedida) else { return }
        let suyas = (escuchas ?? []).filter { $0.pid == vista.pid }
        if let otra = suyas.first, !otra.esElMismo(que: vista) { return fallo = TextosPuertos.t("puertos.fallo.cambio", vista.nombre) }
        guard let ahora = suyas.first(where: { $0.puerto == vista.puerto }) else {
            return nota = TextosPuertos.t("puertos.nota.ya-no-escucha", vista.nombre, vista.puerto)
        }
        if let veto = Self.veto(clase(ahora)) { return fallo = veto }
        switch control.cerrar(ahora) {
        case .pedido:
            await comprobarCierre(ahora, pedida)
        case .yaNoEstaba:
            guard await leer(pedida) else { return }
            nota = TextosPuertos.t("puertos.nota.ya-no-escucha", vista.nombre, vista.puerto)
        case .cambioDeProceso: fallo = TextosPuertos.t("puertos.fallo.cambio", vista.nombre)
        case .sinPermiso: fallo = TextosPuertos.t("puertos.fallo.permiso", vista.nombre)
        case .rechazado: fallo = TextosPuertos.t("puertos.fallo.cerrar", vista.nombre)
        case let .fallo(detalle): fallo = TextosPuertos.t("puertos.fallo.cerrar.detalle", vista.nombre, detalle)
        }
    }

    /// Pedirlo no es haberlo hecho: se mira un momento si se ha ido de verdad, y se dice lo que haya.
    private func comprobarCierre(_ escucha: EscuchaPuerto, _ pedida: Int) async {
        let tope = ContinuousClock.now + espera
        var sigue = true
        while sigue, ContinuousClock.now < tope {
            try? await Task.sleep(for: min(espera / 10, .milliseconds(200)))
            guard enMarcha, generacion == pedida, !Task.isCancelled else { return }
            sigue = fuente.programa(escucha.pid)?.esElMismo(que: escucha) ?? false
        }
        guard await leer(pedida) else { return }
        nota = TextosPuertos.t(sigue ? "puertos.nota.sigue" : "puertos.nota.cerrado", escucha.nombre)
    }

    nonisolated static func ordenar(_ lista: [EscuchaPuerto]) -> [EscuchaPuerto] {
        lista.sorted {
            if $0.puerto != $1.puerto { return $0.puerto < $1.puerto }
            if $0.nombre != $1.nombre { return $0.nombre.localizedCaseInsensitiveCompare($1.nombre) == .orderedAscending }
            return $0.pid < $1.pid
        }
    }
}

enum TextosPuertos: TextosDeUtilidad {
    static let tabla = "UtilidadPuertos"
}
