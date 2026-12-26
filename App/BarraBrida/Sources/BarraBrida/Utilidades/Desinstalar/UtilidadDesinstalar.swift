//
//  UtilidadDesinstalar.swift — quitar una app con lo que dejó
//
//  Primero se mueve la app y, solo si se pudo, lo suyo. Una app abierta se cierra antes, pidiéndoselo: nunca a la fuerza.
//

import AppKit
import GestorModelosCore
import Observation
import SwiftUI

@MainActor
@Observable
final class UtilidadDesinstalar: UtilidadBarra {
    enum Fase: Equatable { case lista, mirando, elegida, moviendo }
    enum Fin: Equatable {
        case hecho(app: String, bytes: Int64, quedadas: [ResultadoMudanza.Quedado], homebrew: String?)
        case noSePudo(app: String, ruta: String, veto: VetoEspacio)
    }

    let id = IdUtilidadBarra.desinstalar
    private(set) var fase = Fase.lista
    private(set) var apps: [AppInstalada] = []
    private(set) var cargadas = false
    /// Lo que ocupa cada app, según se va midiendo.
    private(set) var tamanos: [String: MedidaEspacio] = [:]
    private(set) var elegida: AppInstalada?
    private(set) var restos: [RestoApp] = []
    private(set) var marcados: Set<String> = []
    private(set) var fin: Fin?
    /// No se sabe qué es de Brida: no se quita nada.
    private(set) var sinProteger = false
    /// La carpeta personal.
    let casa: String
    var busqueda = ""

    /// Se vuelve a leer al abrir la lista y antes de mover: el almacenamiento de Brida puede haber cambiado.
    @ObservationIgnored private let lugares: @Sendable () -> LugaresMac?
    @ObservationIgnored private var guardas: GuardasEspacio?
    @ObservationIgnored private let mac: any AppsDelMac
    @ObservationIgnored private let abiertos: any LectorAbiertos
    @ObservationIgnored private let papelera: any PapeleraMac
    @ObservationIgnored private let arranques: any ArranquesDelMac
    @ObservationIgnored private let permisos: any ServicioPermisosUtilidad
    @ObservationIgnored private let preguntar: @MainActor (PreguntaUtilidad) -> Void
    @ObservationIgnored private var tarea: Task<Void, Never>?
    @ObservationIgnored private var medicion: Task<Void, Never>?

    convenience init(_ entorno: EntornoUtilidad) {
        self.init(casa: RutasBarra().home.path, lugares: { LugaresMac(rutas: RutasBarra()) }, mac: AppsDelMacReal(), abiertos: LectorLsof(), papelera: PapeleraDelSistema(), arranques: ArranquesMac(),
                  permisos: entorno.permisos, preguntar: entorno.preguntar)
    }

    init(casa: String, lugares: @escaping @Sendable () -> LugaresMac?, mac: any AppsDelMac, abiertos: any LectorAbiertos, papelera: any PapeleraMac, arranques: any ArranquesDelMac,
         permisos: any ServicioPermisosUtilidad, preguntar: @escaping @MainActor (PreguntaUtilidad) -> Void) {
        self.casa = LugaresMac.real(casa) ?? casa
        self.lugares = lugares
        self.mac = mac
        self.abiertos = abiertos
        self.papelera = papelera
        self.arranques = arranques
        self.permisos = permisos
        self.preguntar = preguntar
    }

    var descripcion: String { TextosDesinstalar.t("desinstalar.descripcion") }
    var estado: String {
        switch fase {
        case .moviendo: TextosDesinstalar.t("desinstalar.estado.moviendo", elegida?.nombre ?? "")
        default: cargadas ? TextosDesinstalar.t("desinstalar.estado.apps", apps.count) : TextosDesinstalar.t("desinstalar.estado")
        }
    }

    // MARK: Vida

    func arrancar() {}

    func parar() {
        tarea?.cancel()
        soltar()
        volver()
    }

    /// Sin nadie delante no se mide nada ni se guarda la lista.
    func mirar(_ mirada: MiradaUtilidad) {
        if mirada == .pantalla { cargar() } else if fase != .moviendo { soltar() }
    }

    private func soltar() {
        medicion?.cancel()
        medicion = nil
        apps = []
        tamanos = [:]
        cargadas = false
        if fase == .mirando || fase == .elegida { volver() }
    }

    func pantalla() -> AnyView { AnyView(VistaDesinstalar(utilidad: self)) }

    /// Para las pruebas: espera a lo que esté en marcha.
    func terminar() async {
        await tarea?.value
        await medicion?.value
    }

    // MARK: La lista

    private func cargar() {
        guard medicion == nil else { return }
        medicion = Task { [weak self] in
            guard let guardas = await self?.alDia(), !Task.isCancelled else { return }
            let carpetas = guardas.lugares.apps
            let todas = await enSegundoPlano {
                BuscadorApps.buscar(en: carpetas).filter { !$0.deApple && !$0.deBrida }.map { app in
                    var app = app
                    app.ultimoUso = BuscadorApps.ultimoUso(app.ruta)
                    return app
                }.sorted { $0.nombre.localizedStandardCompare($1.nombre) == .orderedAscending }
            }
            guard let self, !Task.isCancelled else { return }
            apps = todas
            cargadas = true
            await MedidorEspacio.medir(todas.map(\.ruta)) { indice, medida in
                await MainActor.run { if let medida { self.tamanos[todas[indice].ruta] = medida } }
            }
        }
    }

    /// Vuelve a leer qué es de Brida, fuera del hilo principal. `nil` si no se sabe.
    private func alDia() async -> GuardasEspacio? {
        let lugares = lugares
        guardas = await enSegundoPlano { lugares().map(GuardasEspacio.init) }
        sinProteger = guardas == nil
        return guardas
    }

    var visibles: [AppInstalada] {
        let texto = busqueda.trimmingCharacters(in: .whitespaces)
        return texto.isEmpty ? apps : apps.filter { $0.nombre.localizedStandardContains(texto) }
    }

    func abierta(_ app: AppInstalada) -> Bool { mac.enMarcha().contains { $0.id == app.id } }
    func cerrar(_ app: AppInstalada) { mac.cerrar(app.id) }

    // MARK: Una app

    func elegir(_ app: AppInstalada) {
        guard tarea == nil, let guardas else { return }
        elegida = app
        fin = nil
        fase = .mirando
        let buscador = BuscadorRestosApp(guardas: guardas, app: app, otras: apps.filter { $0.ruta != app.ruta }, copias: mac.copias, conTodo: permisos.estado(.discoEntero) == .concedido)
        tarea = Task { [weak self] in
            var suyos = await enSegundoPlano {
                buscador.buscar().compactMap { resto -> RestoApp? in
                    var resto = resto
                    guard let medida = MedidorEspacio.medir(resto.pieza.ruta) else { return nil }
                    resto.pieza.bytes = medida.bytes
                    resto.completa = medida.completa
                    if resto.duda == nil, medida.repositorios + medida.bibliotecas + medida.modelos > 0 { resto.duda = .documentos }
                    return resto
                }
            }
            guard let self else { return }
            tarea = nil
            guard fase == .mirando, elegida == app else { return }
            suyos.sort { ($0.duda == nil ? 0 : 1, -$0.pieza.bytes) < ($1.duda == nil ? 0 : 1, -$1.pieza.bytes) }
            restos = suyos
            marcados = Set(suyos.filter { $0.duda == nil }.map(\.id))
            fase = .elegida
        }
    }

    var dentro: PantallaInterior? {
        elegida.map { app in PantallaInterior(titulo: app.nombre) { [weak self] in if self?.fase != .moviendo { self?.volver() } } }
    }

    func volver() {
        elegida = nil
        restos = []
        marcados = []
        fin = nil
        fase = .lista
    }

    func marcar(_ resto: RestoApp, _ si: Bool) { if si { marcados.insert(resto.id) } else { marcados.remove(resto.id) } }

    var bytesElegidos: Int64 {
        (elegida.flatMap { tamanos[$0.ruta]?.bytes } ?? 0) + restos.filter { marcados.contains($0.id) }.reduce(0) { $0 + $1.pieza.bytes }
    }

    func pedirQuitar() {
        guard let app = elegida, fase == .elegida else { return }
        let suyos = restos.filter { marcados.contains($0.id) }
        let texto = suyos.isEmpty ? TextosDesinstalar.t("desinstalar.pregunta.sola") : TextosDesinstalar.t("desinstalar.pregunta.texto", suyos.count)
        preguntar(PreguntaUtilidad(titulo: TextosDesinstalar.t("desinstalar.pregunta.titulo", app.nombre, FormatoNumeros.bytes(bytesElegidos)), texto: texto,
                                   boton: TextosDesinstalar.t("desinstalar.pregunta.boton")) { [weak self] in self?.quitar(app, suyos) })
    }

    private func quitar(_ app: AppInstalada, _ suyos: [RestoApp]) {
        guard tarea == nil, fase == .elegida, elegida == app else { return }
        guard !abierta(app) else { return fin = .noSePudo(app: app.nombre, ruta: app.ruta, veto: .appAbierta) }
        fase = .moviendo
        tarea = Task { [weak self] in
            await self?.mover(app, suyos)
            self?.tarea = nil
        }
    }

    private func mover(_ app: AppInstalada, _ suyos: [RestoApp]) async {
        guard let guardas = await alDia() else { return fase = .elegida }
        let mudanza = MudanzaPapelera(guardas: guardas, abiertos: abiertos, papelera: papelera)
        let homebrew = HomebrewApps.nombre(de: app.ruta), bytes = tamanos[app.ruta]?.bytes ?? 0
        let arranques = suyos.map(\.pieza.ruta).filter { $0.contains("/Library/LaunchAgents/") }
        var hecho = ResultadoMudanza(quedadas: [.init(ruta: app.ruta, veto: .cambiado)])
        if let pieza = PiezaEspacio(app.ruta, bytes: bytes), AppInstalada(en: app.ruta)?.id == app.id {
            let ambito = guardas.lugares.apps.map(\.path)
            hecho = await mudanza.mover([pieza], ambito: ambito)
            // Puede ser su propio ayudante quien la tiene abierta: se para y se prueba otra vez.
            if hecho.quedadas.first?.veto == .abierto, !arranques.isEmpty {
                await pararArranques(arranques)
                hecho = await mudanza.mover([pieza], ambito: ambito)
                if hecho.movidas.isEmpty { for uno in arranques { await self.arranques.volver(uno) } }
            }
        }
        // Apagada a medias: la app se queda y no hay nadie a quien decírselo.
        if Task.isCancelled, hecho.movidas.isEmpty { return }
        guard hecho.movidas == [app.ruta] else {
            fase = .elegida
            fin = .noSePudo(app: app.nombre, ruta: app.ruta, veto: hecho.quedadas.first?.veto ?? .noSePudo)
            return
        }
        await pararArranques(arranques)
        apps.removeAll { $0.ruta == app.ruta }
        let total = hecho + (await mudanza.mover(suyos.map(\.pieza), ambito: BuscadorRestosApp.ambito(guardas)))
        guard !Task.isCancelled else { return }
        volver()
        fin = .hecho(app: app.nombre, bytes: total.bytes, quedadas: total.quedadas, homebrew: homebrew)
    }

    private func pararArranques(_ lista: [String]) async { for uno in lista { await arranques.parar(uno) } }
}

enum TextosDesinstalar: TextosDeUtilidad { static let tabla = "UtilidadDesinstalar" }
