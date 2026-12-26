//
//  SistemaBarra.swift — lo que no pasa por `modelos-control`
//
//  Abrir Brida, abrir OMP en su terminal y abrir un enlace son acciones del
//  sistema. Se aíslan tras un protocolo para que el panel se pruebe sin abrir
//  ventanas ni terminales.
//

import AppKit
import Foundation
import GestorModelosCore

public enum ErrorSistemaBarra: LocalizedError, Sendable, Equatable {
    case bridaNoEncontrada
    case enlaceNoValido
    case noSePudoAbrir

    public var errorDescription: String? {
        switch self {
        case .bridaNoEncontrada: return TextosZona02e.t("barra.error.app-no-encontrada")
        case .enlaceNoValido: return TextosZona02e.t("barra.error.enlace-no-valido")
        case .noSePudoAbrir: return TextosZona02e.t("barra.error.no-se-pudo-abrir")
        }
    }
}

@MainActor
public protocol SistemaBarra: AnyObject {
    func abrirBrida() throws
    /// OMP se abre dentro de Brida, que lo instala si falta.
    var trabajaEnBrida: Bool { get }
    func trabajarEnBrida(modelo: String) async throws
    /// OMP es un programa aparte: sin él, el menú ofrece instalarlo.
    var ompInstalado: Bool { get }
    /// Abre OMP con ese modelo, con lo que ha contestado `base preparar omp`.
    func abrirOMP(modelo: String, preparado: RespuestaInstalarPieza) async throws -> AperturaPrograma.Sitio
    func abrirURL(_ url: URL) throws
    func cerrarPanel()
}

@MainActor
public final class SistemaRealBarra: SistemaBarra {
    private let apertura: @MainActor () -> AperturaPrograma
    private let cerrar: () -> Void

    /// `apertura` se rehace cada vez: el terminal se elige en Ajustes con la barra en marcha.
    public init(apertura: @escaping @MainActor () -> AperturaPrograma = {
                    AperturaPrograma(localizador: LocalizadorHarness(hogar: RutasBarra().home),
                                     terminal: .guardado(en: PreferenciasIdiomaUsuario.principales()))
                },
                cerrar: @escaping () -> Void) {
        self.apertura = apertura
        self.cerrar = cerrar
    }

    public func abrirBrida() throws {
        let app = try appContenedora()
        NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration()) { _, _ in }
        cerrar()
    }

    public var trabajaEnBrida: Bool { TerminalElegido.guardado(en: PreferenciasIdiomaUsuario.principales()) == .brida }

    public func trabajarEnBrida(modelo: String) async throws {
        _ = try await apertura().abrirEnBrida(EnlaceTrabajar.url(modelo: modelo))
        cerrar()
    }

    public var ompInstalado: Bool { apertura().principalInstalado }

    public func abrirOMP(modelo: String, preparado: RespuestaInstalarPieza) async throws -> AperturaPrograma.Sitio {
        let sitio = try await apertura().abrirPrincipal(modelo: modelo, preparado: preparado)
        // Si no ha sido en el terminal elegido, el panel se queda para decir por qué.
        if [.tern, .macOS].contains(sitio) { cerrar() }
        return sitio
    }

    public func abrirURL(_ url: URL) throws {
        if url.scheme?.lowercased() == "brida" {
            // Solo la lista blanca de la Galería; se abre con la app contenedora, no con
            // LaunchServices, para que una copia de pruebas registrada no reciba el enlace.
            guard EnlaceGeneracionBrida.esAbrirDesdeBarra(url) else {
                throw ErrorSistemaBarra.enlaceNoValido
            }
            NSWorkspace.shared.open([url], withApplicationAt: try appContenedora(),
                                    configuration: NSWorkspace.OpenConfiguration()) { _, _ in }
            cerrar()
            return
        }
        guard url.scheme?.lowercased() == "https" && url.host != nil || url == DestinoAviso.permisoDiscos.enlace else {
            throw ErrorSistemaBarra.enlaceNoValido
        }
        guard NSWorkspace.shared.open(url) else { throw ErrorSistemaBarra.noSePudoAbrir }
        cerrar()
    }

    private func appContenedora() throws -> URL {
        let app = RutasBarra.appContenedora()
            ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: IdentidadBrida.aplicacion)
            ?? Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().deletingLastPathComponent()
        guard app.pathExtension == "app", FileManager.default.fileExists(atPath: app.path) else {
            throw ErrorSistemaBarra.bridaNoEncontrada
        }
        return app
    }

    public func cerrarPanel() {
        cerrar()
    }
}
