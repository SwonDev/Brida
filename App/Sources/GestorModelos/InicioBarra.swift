//
//  InicioBarra.swift — que la barra de menús se abra al iniciar sesión, y saber si de verdad lo hará
//
//  Hay dos vías y solo se usa una. La primera es el elemento de inicio de macOS (`SMAppService`), que puede rechazar una
//  app sin equipo de Apple. Si lo hace, Brida deja en `~/Library/LaunchAgents` un agente que abre la misma barra. No lo
//  carga: launchd lee esa carpeta al iniciar sesión, y macOS daría de baja lo que se cargara desde aquí al cerrar Brida.
//

import Foundation
import GestorModelosCore
import os
import ServiceManagement

/// El elemento de inicio de macOS. Las pruebas usan otro: el de verdad cambia la sesión de quien las ejecuta.
@MainActor
protocol ElementoInicio {
    var estado: SMAppService.Status { get }
    func registrar() throws
    func darDeBaja() throws
}

@MainActor
struct ElementoInicioMacOS: ElementoInicio {
    let identificador: String
    private var servicio: SMAppService { .loginItem(identifier: identificador) }
    var estado: SMAppService.Status { servicio.status }
    func registrar() throws { try servicio.register() }
    func darDeBaja() throws { try servicio.unregister() }
}

/// El agente propio: un archivo que launchd lee al iniciar sesión.
struct AgenteBarra {
    static let etiqueta = "\(IdentidadBrida.aplicacion).abrir-barra"
    let carpeta: URL
    let ejecutable: URL
    /// Con esto, Ajustes del Sistema lo enseña con el nombre de Brida.
    var aplicacion = IdentidadBrida.aplicacion

    var archivo: URL { carpeta.appending(path: "\(Self.etiqueta).plist") }

    private var contenido: [String: Any] {
        ["Label": Self.etiqueta, "ProgramArguments": [ejecutable.path], "RunAtLoad": true,
         "ProcessType": "Interactive", "LimitLoadToSessionType": "Aqua", "AssociatedBundleIdentifiers": [aplicacion]]
    }

    var puesto: Bool { FileManager.default.fileExists(atPath: archivo.path) }

    /// Abre la barra de esta app y launchd lo aceptará.
    var alDia: Bool {
        guard let datos = FileManager.default.contents(atPath: archivo.path), !Cuarentena.tiene(archivo),
              let leido = (try? PropertyListSerialization.propertyList(from: datos, format: nil)) as? NSDictionary
        else { return false }
        return leido.isEqual(to: contenido)
    }

    /// Uno idéntico no se reescribe: macOS avisa a la persona cada vez que cambia.
    func escribir() throws {
        guard !alDia else { return }
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        // Atómico: es un archivo nuevo, sin los atributos del que hubiera.
        try PropertyListSerialization.data(fromPropertyList: contenido, format: .xml, options: 0).write(to: archivo, options: .atomic)
        try Cuarentena.quitar(archivo)
    }

    func quitar() throws {
        if puesto { try FileManager.default.removeItem(at: archivo) }
    }
}

@MainActor
struct InicioBarra {
    enum Situacion: Equatable {
        /// La barra se abrirá al iniciar sesión.
        case activo
        /// La persona no quiere.
        case apagado
        /// Está apagado en Ajustes del Sistema, y eso no lo cambia Brida.
        case bloqueado
        /// Brida se ha abierto desde una ruta que no existirá en la próxima sesión.
        case ubicacion
        case fallo(String)
    }

    private static let registro = Logger(subsystem: IdentidadBrida.aplicacion, category: "barra")
    private static let claveApagado = "barraAlIniciarSesionApagada"
    private static let claveRechazo = "barraElementoDeInicioRechazado"

    let elemento: any ElementoInicio
    let agente: AgenteBarra
    let app: URL
    let preferencias: UserDefaults
    /// La compilación de esta Brida: un rechazo vale hasta que cambia.
    let version: String
    var carpetasDeAplicaciones: [URL]
    /// Lo que dice macOS de un agente de `LaunchAgents`.
    var estadoAgente: (URL) -> SMAppService.Status = { SMAppService.statusForLegacyPlist(at: $0) }
    /// Si hay una barra abierta.
    let barraViva: () -> Bool
    var esperar: (Duration) async -> Void = { try? await Task.sleep(for: $0) }

    var querido: Bool { !preferencias.bool(forKey: Self.claveApagado) }

    private var rutaPasajera: Bool { app.pathComponents.contains("AppTranslocation") }
    private var enAplicaciones: Bool {
        let carpeta = app.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path
        return carpetasDeAplicaciones.contains { $0.resolvingSymlinksInPath().standardizedFileURL.path == carpeta }
    }
    private var rechazado: Bool { preferencias.string(forKey: Self.claveRechazo) == version }

    /// Solo mira: lo que pasará en el próximo inicio de sesión.
    var situacion: Situacion {
        guard querido else { return .apagado }
        if rutaPasajera { return .ubicacion }
        switch elemento.estado {
        case .enabled: return .activo
        case .requiresApproval: return .bloqueado
        default: break
        }
        if agente.alDia { return estadoAgente(agente.archivo) == .requiresApproval ? .bloqueado : .activo }
        return enAplicaciones ? .fallo("") : .ubicacion
    }

    /// Deja una vía puesta, y solo una. Repetirlo no cambia nada.
    func poner() async -> Situacion {
        guard querido else { return .apagado }
        guard !rutaPasajera else { return .ubicacion }
        if elemento.estado == .notRegistered || elemento.estado == .notFound, !rechazado { await registrar() }
        switch elemento.estado {
        case .enabled:
            // Las dos a la vez abrirían dos barras.
            do { try agente.quitar() } catch { Self.apuntar(.quitarAgente, error) }
            return .activo
        case .requiresApproval:
            // Lo apagó la persona en Ajustes del Sistema: abrirla por otra vía sería saltárselo.
            do { try agente.quitar() } catch { Self.apuntar(.quitarAgente, error) }
            return .bloqueado
        default:
            break
        }
        guard enAplicaciones else { return .ubicacion }
        do { try agente.escribir() } catch {
            Self.apuntar(.escribirAgente, error)
            return .fallo(error.localizedDescription)
        }
        return situacion
    }

    /// Quien lo apaga no lo encuentra encendido la próxima vez. Con `recordar` a `false` (al desinstalar) no se guarda.
    /// Devuelve si ya no queda ninguna vía puesta.
    func quitar(recordar: Bool = true) -> Bool {
        if recordar { preferencias.set(true, forKey: Self.claveApagado) }
        var hecho = true
        if elemento.estado == .enabled || elemento.estado == .requiresApproval {
            do { try elemento.darDeBaja() } catch {
                Self.apuntar(.darDeBaja, error)
                hecho = false
            }
        }
        do { try agente.quitar() } catch {
            Self.apuntar(.quitarAgente, error)
            hecho = false
        }
        return hecho
    }

    func querer() { preferencias.removeObject(forKey: Self.claveApagado); preferencias.removeObject(forKey: Self.claveRechazo) }

    /// Registrarlo abre la barra enseguida. Si macOS lo acepta y luego no la abre, tampoco la abriría al iniciar sesión.
    private func registrar() async {
        let habia = barraViva()
        do { try elemento.registrar() } catch {
            Self.apuntar(.registrar, error)
            if elemento.estado != .enabled, elemento.estado != .requiresApproval { preferencias.set(version, forKey: Self.claveRechazo) }
            return
        }
        guard elemento.estado != .requiresApproval else { return }
        if elemento.estado == .enabled {
            guard !habia else { return }
            for _ in 0..<50 {
                if barraViva() { return }
                await esperar(.milliseconds(100))
            }
            Self.registro.error("macOS aceptó el elemento de inicio, pero no abrió la barra")
            do { try elemento.darDeBaja() } catch { return Self.apuntar(.darDeBaja, error) }
        }
        preferencias.set(version, forKey: Self.claveRechazo)
    }

    private enum Paso: String { case registrar, darDeBaja, escribirAgente, quitarAgente }

    private static func apuntar(_ paso: Paso, _ error: any Error) {
        let detalle = error as NSError
        registro.error("la barra al iniciar sesión, \(paso.rawValue, privacy: .public): \(detalle.domain, privacy: .public) \(detalle.code) \(detalle.localizedDescription, privacy: .public)")
    }
}
