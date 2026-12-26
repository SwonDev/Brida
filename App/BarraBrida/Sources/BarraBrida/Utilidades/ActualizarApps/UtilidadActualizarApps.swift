//
//  UtilidadActualizarApps.swift — ver qué tiene versión nueva y actualizarlo
//
//  La red solo se usa al pulsar. Antes de actualizar se le pide a Homebrew el plan entero, también lo que arrastra, y se
//  enseña; al aceptar se vuelve a pedir y, si ha cambiado, se pregunta otra vez. Lo que necesita administrador no se intenta.
//

import Foundation
import GestorModelosCore
import Observation
import SwiftUI

enum FaseActualizarApps: Equatable, Sendable {
    case sinBuscar
    case buscando
    case alDia
    case pendientes
    /// Mirando qué más cambiaría.
    case preparando
    /// `turno`: cuál es, empezando por 1.
    case actualizando(turno: Int, total: Int, cual: String)
    case terminado(actualizadas: Int, total: Int)
    case fallo(String)
}

@MainActor
@Observable
final class UtilidadActualizarApps: UtilidadBarra {
    let id = IdUtilidadBarra.actualizarApps
    private(set) var fase = FaseActualizarApps.sinBuscar
    private(set) var busqueda = BusquedaApps()
    private(set) var seleccion: Set<String> = []
    private(set) var fallos: [String: String] = [:]
    /// Por qué no se ha podido preparar la actualización.
    private(set) var falloDelPlan: String?
    private(set) var nota: String?
    private(set) var instaladorEnCurso: String?

    @ObservationIgnored private let herramienta: any HerramientaApps
    @ObservationIgnored private let preguntar: @MainActor (PreguntaUtilidad) -> Void
    @ObservationIgnored private var enMarcha = false
    @ObservationIgnored private var generacion = 0
    @ObservationIgnored private var trabajo: Task<Void, Never>?

    convenience init(_ entorno: EntornoUtilidad) {
        self.init(herramienta: BrewSistema(), preguntar: entorno.preguntar)
    }

    init(herramienta: any HerramientaApps, preguntar: @escaping @MainActor (PreguntaUtilidad) -> Void = { _ in }) {
        self.herramienta = herramienta
        self.preguntar = preguntar
    }

    var descripcion: String { TextosActualizarApps.t("apps.descripcion") }
    var apps: [AppPendiente] { busqueda.apps }
    var elegidas: [AppPendiente] { apps.filter { seleccion.contains($0.id) } }

    /// Hay una búsqueda, una actualización o un instalador en marcha.
    var enCurso: Bool {
        switch fase {
        case .buscando, .preparando, .actualizando: true
        default: instaladorEnCurso != nil
        }
    }

    var estado: String {
        switch fase {
        case .sinBuscar: TextosActualizarApps.t("apps.estado.sin-buscar")
        case .buscando: TextosActualizarApps.t("apps.estado.buscando")
        case .alDia: TextosActualizarApps.t("apps.estado.al-dia")
        case .pendientes: TextosActualizarApps.t("apps.estado.pendientes", apps.count)
        case .preparando: TextosActualizarApps.t("apps.estado.preparando")
        case .actualizando: TextosActualizarApps.t("apps.estado.actualizando")
        case .terminado(0, _): TextosActualizarApps.t("apps.nota.resumen.ninguna")
        case let .terminado(hechas, total): hechas == total ? TextosActualizarApps.t("apps.nota.resumen.todas", hechas) : TextosActualizarApps.t("apps.nota.resumen.parcial", hechas, total)
        case .fallo: TextosActualizarApps.t("apps.estado.fallo")
        }
    }

    /// Apagarla no corta la que se está instalando: a medias podría quedarse sin la aplicación.
    var perdida: String? {
        guard case let .actualizando(_, _, cual) = fase else { return nil }
        return TextosActualizarApps.t("apps.apagar", cual)
    }

    // MARK: Vida

    func arrancar() { enMarcha = true }

    func parar() {
        enMarcha = false
        generacion += 1
        trabajo?.cancel()
        trabajo = nil
        fase = .sinBuscar
        busqueda = BusquedaApps()
        seleccion = []
        olvidarAvisos()
        instaladorEnCurso = nil
    }

    private func olvidarAvisos() {
        fallos = [:]
        falloDelPlan = nil
        nota = nil
    }

    func pantalla() -> AnyView { AnyView(VistaActualizarApps(utilidad: self)) }

    /// Una tarea a la vez. Lo que conteste después de apagarla o de empezar otra no se mira.
    private func empezar(_ tarea: @escaping @MainActor (UtilidadActualizarApps, _ sigue: () -> Bool) async -> Void) {
        generacion += 1
        let pedida = generacion
        trabajo = Task { [weak self] in
            guard let self else { return }
            await tarea(self) { self.enMarcha && self.generacion == pedida && !Task.isCancelled }
            if generacion == pedida { trabajo = nil }
        }
    }

    /// Espera a que termine lo que haya en marcha. Solo para las pruebas.
    func esperar() async {
        while let actual = trabajo { await actual.value }
    }

    // MARK: Buscar

    func buscar() {
        guard enMarcha, !enCurso else { return }
        fase = .buscando
        busqueda = BusquedaApps()
        seleccion = []
        olvidarAvisos()
        empezar { utilidad, sigue in
            do {
                let encontrado = try await utilidad.herramienta.buscar()
                guard sigue() else { return }
                utilidad.busqueda = encontrado
                utilidad.seleccion = Set(encontrado.apps.filter(\.seElige).map(\.id))
                utilidad.fase = encontrado.apps.isEmpty ? .alDia : .pendientes
            } catch {
                guard sigue() else { return }
                utilidad.fase = .fallo(Self.mensaje(error, siNo: "apps.fallo.buscar"))
            }
        }
    }

    private static func mensaje(_ error: any Error, siNo clave: String) -> String {
        let mensaje = (error as? ErrorBrew)?.mensaje ?? ""
        return mensaje.isEmpty ? TextosActualizarApps.t(clave) : mensaje
    }

    // MARK: Elegir y actualizar

    func alternar(_ app: AppPendiente) {
        guard app.seElige, !enCurso, apps.contains(where: { $0.id == app.id }) else { return }
        if seleccion.contains(app.id) { seleccion.remove(app.id) } else { seleccion.insert(app.id) }
    }

    func pedirActualizar() {
        let elegidas = self.elegidas
        guard enMarcha, !enCurso, !elegidas.isEmpty else { return }
        preparar(elegidas, aceptado: nil)
    }

    /// Pide el plan y lo pregunta. Si es el que ya se aceptó, lo hace.
    private func preparar(_ elegidas: [AppPendiente], aceptado: PlanApps?) {
        fase = .preparando
        olvidarAvisos()
        empezar { utilidad, sigue in
            do {
                let plan = try await utilidad.herramienta.planear(elegidas)
                guard sigue() else { return }
                if plan == aceptado { return await utilidad.actualizar(elegidas, sigue) }
                utilidad.fase = .pendientes
                let titulo = TextosActualizarApps.t(aceptado == nil ? "apps.confirmar.titulo" : "apps.confirmar.titulo.otra-vez", elegidas.count)
                utilidad.preguntar(PreguntaUtilidad(titulo: titulo, texto: Self.texto(elegidas, plan), boton: TextosActualizarApps.t("apps.confirmar.boton"),
                                                    destructiva: false) { [weak utilidad] in
                    guard let utilidad, utilidad.enMarcha, !utilidad.enCurso else { return }
                    utilidad.preparar(elegidas, aceptado: plan)
                })
            } catch {
                guard sigue() else { return }
                utilidad.fase = .pendientes
                utilidad.falloDelPlan = Self.mensaje(error, siNo: "apps.error.ilegible")
            }
        }
    }

    /// Todo lo que cambia, sin resumirlo: lo elegido, lo que arrastra, cuánto baja y lo que conviene saber.
    static func texto(_ elegidas: [AppPendiente], _ plan: PlanApps) -> String {
        func linea(_ nombre: String, _ version: String, _ bytes: Int64?) -> String {
            TextosActualizarApps.t("apps.confirmar.linea", nombre, version, bytes.map { FormatoNumeros.bytes($0) } ?? TextosActualizarApps.t("apps.tamano.sin-medir"))
        }
        let arrastra = plan.arrastra(elegidas)
        let tamanos = elegidas.map { app in app.tamanoDescarga ?? plan.cambio(de: app)?.bytes } + arrastra.map(\.bytes)
        var bloques = [zip(elegidas, tamanos).map { app, bytes in
            linea(app.titulo, TextosActualizarApps.t("apps.version", app.versionInstalada, app.versionNueva), bytes)
        }.joined(separator: "\n")]
        if !arrastra.isEmpty {
            bloques.append(([TextosActualizarApps.t("apps.confirmar.arrastra")] + arrastra.map { linea($0.nombre, $0.version, $0.bytes) }).joined(separator: "\n"))
        }
        let conocidos = tamanos.compactMap(\.self), total = FormatoNumeros.bytes(conocidos.reduce(0, +)), faltan = tamanos.count - conocidos.count
        bloques.append(faltan == 0 ? TextosActualizarApps.t("apps.confirmar.total", total)
            : conocidos.isEmpty ? TextosActualizarApps.t("apps.confirmar.total.sin-medir") : TextosActualizarApps.t("apps.confirmar.total.parcial", total, faltan))
        if !plan.compila.isEmpty { bloques.append(TextosActualizarApps.t("apps.confirmar.compila", plan.compila.joined(separator: ", "))) }
        if elegidas.contains(where: { $0.clase == .formula }) { bloques.append(TextosActualizarApps.t("apps.confirmar.dependientes")) }
        if elegidas.contains(where: { $0.clase == .cask }) { bloques.append(TextosActualizarApps.t("apps.confirmar.abiertas")) }
        return bloques.joined(separator: "\n\n")
    }

    private func actualizar(_ elegidas: [AppPendiente], _ sigue: () -> Bool) async {
        var hechas = 0
        for (indice, app) in elegidas.enumerated() {
            fase = .actualizando(turno: indice + 1, total: elegidas.count, cual: app.titulo)
            let resultado = await herramienta.actualizar(app)
            guard sigue() else { return }
            switch resultado {
            case .exito:
                hechas += 1
                busqueda.apps.removeAll { $0.id == app.id }
                seleccion.remove(app.id)
            case .requiereAdministrador:
                marcarAdministrador(app)
            case let .fallo(detalle):
                fallos[app.id] = detalle.isEmpty ? TextosActualizarApps.t("apps.fallo.actualizar", app.titulo) : detalle
            }
        }
        fase = .terminado(actualizadas: hechas, total: elegidas.count)
    }

    private func marcarAdministrador(_ app: AppPendiente) {
        guard let indice = apps.firstIndex(where: { $0.id == app.id }) else { return }
        busqueda.apps[indice].requiereAdministrador = true
        seleccion.remove(app.id)
        fallos[app.id] = TextosActualizarApps.t("apps.fallo.administrador", app.titulo)
    }

    // MARK: Instalador

    func abrirInstalador(_ app: AppPendiente) {
        guard enMarcha, !enCurso else { return }
        instaladorEnCurso = app.id
        fallos[app.id] = nil
        nota = nil
        empezar { utilidad, sigue in
            let resultado = await utilidad.herramienta.abrirInstalador(app)
            guard sigue() else { return }
            utilidad.instaladorEnCurso = nil
            switch resultado {
            case .abierto: utilidad.nota = TextosActualizarApps.t("apps.instalador.abierto", app.titulo)
            case .revelado: utilidad.nota = TextosActualizarApps.t("apps.instalador.revelado", app.titulo)
            case let .fallo(detalle):
                // La fila ya dice de cuál es.
                utilidad.fallos[app.id] = detalle.isEmpty ? TextosActualizarApps.t("apps.instalador.fallo", app.titulo) : detalle
            }
        }
    }
}

enum TextosActualizarApps: TextosDeUtilidad {
    static let tabla = "UtilidadActualizarApps"
}
