//
//  BrewSistema.swift — hablar con Homebrew sin pedir permisos de administrador
//
//  Solo se usa la red en «Buscar actualizaciones», al preparar y hacer una actualización y al abrir un instalador. `brew` se
//  lanza sin shell, con un entorno propio y sin preguntas. Las consultas tienen plazo y se pueden cortar; una instalación, no.
//  De lo que contesta, solo vuelven a `brew` los nombres con forma de nombre, y solo se abre un instalador de su propia caché.
//

import AppKit
import Foundation
import GestorModelosCore

protocol HerramientaApps: Actor {
    func buscar() async throws -> BusquedaApps
    /// Todo lo que cambiaría, sin tocar nada.
    func planear(_ apps: [AppPendiente]) async throws -> PlanApps
    func actualizar(_ app: AppPendiente) async -> ResultadoApp
    func abrirInstalador(_ app: AppPendiente) async -> ResultadoInstalador
}

struct ResultadoBrew: Equatable, Sendable {
    let codigo: Int32
    let salida: String
    let error: String

    var correcto: Bool { codigo == 0 }
}

actor BrewSistema: HerramientaApps {
    private let brew: URL?
    private let medidor: any MedidorDescarga
    private let abrir: @MainActor @Sendable (URL) -> Bool
    private let revelar: @MainActor @Sendable (URL) -> Void
    private let limiteSalida: Int
    private let entorno: [String: String]

    init(brew: URL? = BrewSistema.localizarBrew(),
         medidor: any MedidorDescarga = MedidorDescargaURL(),
         limiteSalida: Int = 8_388_608,
         base: [String: String] = ProcessInfo.processInfo.environment,
         abrir: @escaping @MainActor @Sendable (URL) -> Bool = { NSWorkspace.shared.open($0) },
         revelar: @escaping @MainActor @Sendable (URL) -> Void = { NSWorkspace.shared.activateFileViewerSelecting([$0]) }) {
        self.brew = brew
        self.medidor = medidor
        self.limiteSalida = limiteSalida
        self.entorno = BrewSistema.entorno(desde: base)
        self.abrir = abrir
        self.revelar = revelar
    }

    static func localizarBrew() -> URL? {
        for ruta in ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"] {
            if FileManager.default.isExecutableFile(atPath: ruta) { return URL(fileURLWithPath: ruta) }
        }
        return nil
    }

    static func entorno(desde base: [String: String]) -> [String: String] {
        var salida: [String: String] = [:]
        for clave in ["HOME", "USER", "LOGNAME", "TMPDIR"] {
            if let valor = base[clave], !valor.isEmpty { salida[clave] = valor }
        }
        salida["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        salida["LANG"] = "en_US.UTF-8"
        salida["LC_ALL"] = "en_US.UTF-8"
        // Se instala lo que se enseñó: el catálogo solo se refresca al buscar.
        salida["HOMEBREW_NO_AUTO_UPDATE"] = "1"
        salida["HOMEBREW_NO_SUDO"] = "1"
        salida["HOMEBREW_NO_UPGRADE_QUIT_CASKS"] = "1"
        salida["HOMEBREW_NO_ANALYTICS"] = "1"
        salida["HOMEBREW_NO_ENV_HINTS"] = "1"
        salida["HOMEBREW_NO_INSTALL_CLEANUP"] = "1"
        salida["HOMEBREW_NO_COLOR"] = "1"
        salida["HOMEBREW_NO_EMOJI"] = "1"
        salida["NONINTERACTIVE"] = "1"
        salida["GIT_TERMINAL_PROMPT"] = "0"
        return salida
    }

    // MARK: Buscar

    func buscar() async throws -> BusquedaApps {
        // Sin refrescar el catálogo, Homebrew compararía con el de la última vez y diría que todo está al día.
        let salida = try await correr(["outdated", "--json=v2"], plazo: .seconds(180), refrescando: true)
        guard salida.correcto else { throw ErrorBrew.fallo(BrewJSON.motivo(salida.salida, salida.error)) }
        // Sin red contesta igual, con lo que tenía guardado.
        if salida.error.contains("falling back to cached version") { throw ErrorBrew.sinRed }
        guard var busqueda = BrewJSON.pendientes(salida.salida) else { throw ErrorBrew.ilegible }
        let tomas = try await correr(["tap"], plazo: .seconds(30))
        busqueda.tomas = tomas.salida.split(whereSeparator: \.isNewline).map(String.init).filter { !$0.hasPrefix("homebrew/") && AppPendiente.nombreValido($0) }
        let validas = busqueda.apps.filter { !$0.sinDetalles }
        let formulas = BrewJSON.formulas(try await info(validas.filter { $0.clase == .formula }))
        var casks = BrewJSON.casks(try await info(validas.filter { $0.clase == .cask }))
        // Uno que Homebrew no entienda deja sin respuesta a todos: se pregunta por cada uno de los que faltan.
        for app in validas where app.clase == .cask && casks[app.nombre] == nil {
            casks.merge(BrewJSON.casks(try await info([app]))) { $1 }
        }
        for indice in busqueda.apps.indices {
            let nombre = busqueda.apps[indice].nombre
            switch busqueda.apps[indice].clase {
            case .formula:
                guard let info = formulas[nombre] else { continue }
                busqueda.apps[indice].descripcion = info.descripcion
                busqueda.apps[indice].botellas = info.botellas
                busqueda.apps[indice].revisionBotella = info.revision
            case .cask:
                // Sin sus detalles no se sabe si necesita administrador: no se intenta.
                guard let info = casks[nombre] else { busqueda.apps[indice].sinDetalles = true; continue }
                busqueda.apps[indice].titulo = info.nombre
                busqueda.apps[indice].descripcion = info.descripcion
                busqueda.apps[indice].requiereAdministrador = info.requiereAdministrador
                busqueda.apps[indice].urlCask = info.url
            }
        }
        await medir(&busqueda.apps)
        if Task.isCancelled { throw ErrorBrew.cancelado }
        return busqueda
    }

    /// Lo que Homebrew sabe de ellas. Vacío si no lo dice.
    private func info(_ apps: [AppPendiente]) async throws -> String {
        guard let clase = apps.first?.clase else { return "" }
        do {
            let salida = try await correr(["info", "--json=v2", clase.opcion] + apps.map(\.nombre), plazo: .seconds(60))
            return salida.correcto ? salida.salida : ""
        } catch ErrorBrew.tiempoAgotado, ErrorBrew.salidaExcesiva {
            return ""
        }
    }

    /// De ocho en ocho: con cien pendientes no se abren cien conexiones.
    private func medir(_ apps: inout [AppPendiente]) async {
        let lista = apps, medidor = self.medidor
        await withTaskGroup(of: (Int, Int64?).self) { grupo in
            var siguiente = 0
            func otra() {
                guard siguiente < lista.count, !Task.isCancelled else { return }
                let indice = siguiente
                siguiente += 1
                grupo.addTask { (indice, await Self.medir(lista[indice], medidor: medidor)) }
            }
            for _ in 0..<8 { otra() }
            for await (indice, tamano) in grupo {
                apps[indice].tamanoDescarga = tamano
                otra()
            }
        }
    }

    private static func medir(_ app: AppPendiente, medidor: any MedidorDescarga) async -> Int64? {
        switch app.clase {
        case .cask:
            guard let url = app.urlCask else { return nil }
            return await medidor.tamanoCask(url)
        case .formula:
            guard let etiqueta = TamanoBrew.etiquetaPreferida(Array(app.botellas.keys)),
                  let url = app.botellas[etiqueta], let repositorio = TamanoBrew.repositorioGhcr(url) else { return nil }
            let version = app.versionNueva + (app.revisionBotella > 0 ? "-\(app.revisionBotella)" : "")
            return await medidor.tamanoFormula(repositorio: repositorio, version: version, etiqueta: etiqueta)
        }
    }

    // MARK: Actualizar

    func planear(_ apps: [AppPendiente]) async throws -> PlanApps {
        var plan = PlanApps()
        for clase in [ClaseApp.formula, .cask] {
            let suyas = apps.filter { $0.clase == clase }
            guard !suyas.isEmpty else { continue }
            guard suyas.allSatisfy(\.seElige) else { throw ErrorBrew.ilegible }
            let salida = try await correr(["upgrade", "--dry-run", clase.opcion] + suyas.map(\.nombre), plazo: .seconds(180))
            guard salida.correcto else { throw ErrorBrew.fallo(BrewJSON.motivo(salida.salida, salida.error)) }
            let suyo = PlanApps.leer(salida.salida)
            // Si alguna no sale, o sale con otra versión, el plan no es el de lo que se ha enseñado.
            guard suyas.allSatisfy({ suyo.cambio(de: $0) != nil }) else { throw ErrorBrew.haCambiado }
            plan.cambios += suyo.cambios
            plan.compila += suyo.compila
        }
        return plan
    }

    func actualizar(_ app: AppPendiente) async -> ResultadoApp {
        if app.requiereAdministrador { return .requiereAdministrador }
        guard app.seElige else { return .fallo(detalle: ErrorBrew.ilegible.mensaje) }
        guard let brew else { return .fallo(detalle: ErrorBrew.sinBrew.mensaje) }
        guard let salida = await OrdenSuelta.correr(brew, ["upgrade", app.clase.opcion, app.nombre], entorno: entorno) else {
            return .fallo(detalle: ErrorBrew.noArranco.mensaje)
        }
        if salida.codigo == 0 { return .exito }
        if app.clase == .cask, BrewJSON.pareceSudo(salida.salida) { return .requiereAdministrador }
        return .fallo(detalle: BrewJSON.motivo("", salida.salida))
    }

    // MARK: Instalador

    func abrirInstalador(_ app: AppPendiente) async -> ResultadoInstalador {
        guard app.clase == .cask, app.requiereAdministrador, AppPendiente.nombreValido(app.nombre) else { return .fallo(TextosActualizarApps.t("apps.instalador.solo-cask")) }
        do {
            let descarga = try await correr(["fetch", "--cask", app.nombre], plazo: .seconds(3600))
            guard descarga.correcto else { return .fallo(BrewJSON.motivo(descarga.salida, descarga.error)) }
            let cache = try await correr(["--cache", "--cask", app.nombre], plazo: .seconds(30))
            guard cache.correcto else { return .fallo(BrewJSON.motivo(cache.salida, cache.error)) }
            guard let url = instalador(cache.salida) else { return .fallo(TextosActualizarApps.t("apps.instalador.no-esta")) }
            if ["pkg", "mpkg"].contains(url.pathExtension.lowercased()) {
                return await abrir(url) ? .abierto : .fallo(TextosActualizarApps.t("apps.instalador.no-abre"))
            }
            await revelar(url)
            return .revelado
        } catch let error as ErrorBrew {
            return .fallo(error.mensaje)
        } catch {
            return .fallo("")
        }
    }

    /// El archivo descargado, solo si está de verdad en la caché de Homebrew: la ruta la escribe otro programa.
    private func instalador(_ salida: String) -> URL? {
        let lineas = salida.split(whereSeparator: \.isNewline).map(String.init)
        guard lineas.count == 1, let casa = entorno["HOME"], let cache = LugaresMac.real(casa + "/Library/Caches/Homebrew"),
              let real = LugaresMac.real(lineas[0].trimmingCharacters(in: .whitespaces)), real != cache, estaDentro(real, de: cache),
              let identidad = IdentidadArchivo(real), identidad.tipo == S_IFREG else { return nil }
        return URL(fileURLWithPath: real)
    }

    // MARK: Lanzar brew

    private func correr(_ argumentos: [String], plazo: Duration, refrescando: Bool = false) async throws -> ResultadoBrew {
        guard let brew else { throw ErrorBrew.sinBrew }
        var entorno = self.entorno
        if refrescando { entorno["HOMEBREW_FORCE_API_AUTO_UPDATE"] = "1" }
        let control: ProcesoControl
        do {
            control = try ProcesoControl(binario: brew, argumentos: argumentos, entorno: entorno, entrada: nil,
                                         limiteSalida: limiteSalida, gracia: .seconds(1))
        } catch {
            throw ErrorBrew.noArranco
        }
        let marca = MarcaPlazoBrew()
        return try await withTaskCancellationHandler {
            do {
                guard try control.iniciar() else { throw ErrorBrew.cancelado }
            } catch let error as ErrorBrew {
                throw error
            } catch {
                throw Task.isCancelled ? ErrorBrew.cancelado : ErrorBrew.noArranco
            }
            let vigilante = Task {
                try? await Task.sleep(for: plazo)
                guard !Task.isCancelled else { return }
                await marca.vencida()
                control.terminar()
            }
            await control.esperarAsync()
            vigilante.cancel()
            let recolectado = await control.salida()
            let codigo = control.codigoSalida
            control.cerrar()
            if Task.isCancelled { throw ErrorBrew.cancelado }
            if await marca.estaVencida { throw ErrorBrew.tiempoAgotado }
            guard !recolectado.excedido else { throw ErrorBrew.salidaExcesiva }
            return ResultadoBrew(codigo: codigo, salida: String(decoding: recolectado.datos, as: UTF8.self),
                                 error: String(decoding: recolectado.errores, as: UTF8.self))
        } onCancel: {
            control.terminar()
        }
    }
}

private actor MarcaPlazoBrew {
    private(set) var estaVencida = false

    func vencida() { estaVencida = true }
}
