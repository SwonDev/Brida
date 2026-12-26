//
//  AutocomprobacionInstalacion.swift — comprobación sin interfaz del bundle instalado
//
//  `scripts/instalar.sh` la ejecuta justo después de copiar la app nueva: si el
//  ejecutable no arranca, no encuentra sus recursos o Metal no puede compilar
//  el fondo, la instalación se revierte sola. No abre ventana, no escribe
//  preferencias y no toca red, llavero ni archivos del usuario.
//

import AppKit
import Foundation
import GestorModelosCore
import Metal

enum AutocomprobacionInstalacion {
    static let argumento = "--autocomprobacion-instalacion"

    /// Recursos que empaquetar.sh garantiza y que la app necesita para
    /// dibujar el fondo, las fuentes y los iconos.
    static let recursosRequeridos = [
        "Brida.icns",
        "default.metallib",
        "Fuentes/OpenTUIMono-Regular.ttf",
        "Fuentes/Inter-Regular.ttf",
        "Fuentes/DepartureMono-Regular.otf",
        "Fuentes/OpenTUIMono-OFL.txt",
        "Fuentes/Inter-OFL.txt",
        "Fuentes/DepartureMono-OFL.txt",
        "Iconos/px-home.svg",
        "Iconos/brida-comparar.svg",
        "Iconos/brida-distinto.svg",
        "Iconos/pixelarticons-LICENSE.txt",
        "IconosDock",
        "IconosColeccion/coleccion.json",
        "Marca/Brida-wordmark.svg",
        "Marca/Brida-wordmark-mono.svg",
        "Marca/Brida-simbolo-mono.svg",
        "MANUAL.md",
        "Brida.help/Contents/Info.plist",
        "GestorModelos_GestorModelosCore.bundle",
    ]

    /// Punto de entrada del modo desatendido. Sin el argumento no hace nada.
    static func ejecutarSiSePide(_ argumentos: [String] = CommandLine.arguments) {
        guard argumentos.contains(argumento) else { return }
        // Aunque esta ruta no lee el llavero, se declara el aislamiento antes de
        // crear cualquier componente de la app: una autocomprobación nunca debe
        // poder abrir un diálogo de Inicio de sesión.
        _ = setenv(SeleccionAlmacenFirmaBrida.variableEntornoAislado, "1", 1)
        let fallos = comprobar()
        guard fallos.isEmpty else {
            for fallo in fallos {
                FileHandle.standardError.write(Data(TextosZona02a.t("zona02a.autocomprobacioninstalacionswift.001", String(describing: (fallo))).utf8))
            }
            exit(1)
        }
        print(TextosZona02a.t("zona02a.autocomprobacioninstalacionswift.002", String(describing: (VersionBrida.visible))))
        exit(0)
    }

    static func comprobar() -> [String] {
        var fallos = comprobarMetadatosYRecursos(
            info: Bundle.main.infoDictionary ?? [:],
            recursos: Bundle.main.resourceURL
        )
        fallos += comprobarAyudanteBarra(app: Bundle.main.bundleURL)
        fallos += comprobarManifiesto()
        fallos += comprobarMetal()
        fallos += comprobarNucleo()
        fallos += comprobarVentana()
        return fallos
    }

    /// Parte comprobable con un directorio cualquiera: metadatos del bundle y
    /// presencia de los recursos que el empaquetado copia.
    static func comprobarMetadatosYRecursos(info: [String: Any], recursos: URL?) -> [String] {
        var fallos: [String] = []
        let identificador = (info["CFBundleIdentifier"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !identificador.hasPrefix(IdentidadBrida.aplicacion) {
            fallos.append(TextosZona02a.t("zona02a.autocomprobacioninstalacionswift.003", String(describing: (identificador))))
        }
        for clave in ["CFBundleShortVersionString", "CFBundleVersion"] {
            let valor = (info[clave] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if valor.isEmpty { fallos.append(TextosZona02a.t("zona02a.autocomprobacioninstalacionswift.011", String(describing: (clave)))) }
        }
        guard let recursos else {
            fallos.append(TextosZona02a.t("zona02a.autocomprobacioninstalacionswift.012"))
            return fallos
        }
        let gestor = FileManager.default
        for relativo in recursosRequeridos {
            let url = recursos.appendingPathComponent(relativo)
            if !gestor.fileExists(atPath: url.path) { fallos.append(TextosZona02a.t("zona02a.autocomprobacioninstalacionswift.013", String(describing: (relativo)))) }
        }
        return fallos
    }

    /// Textos que el ayudante de la barra carga al abrir su panel: si falta uno,
    /// macOS lo cierra con el primer clic en su icono.
    static let recursosAyudanteBarra = ["GestorModelosCore", "BarraBrida", "BridaBarra"].map {
        "GestorModelos_\($0).bundle/Contents/Resources/es.lproj/Localizable.strings"
    }

    static func comprobarAyudanteBarra(app: URL) -> [String] {
        let recursos = app.appendingPathComponent("Contents/Library/LoginItems/BridaBarra.app/Contents/Resources")
        return recursosAyudanteBarra
            .filter { !FileManager.default.fileExists(atPath: recursos.appendingPathComponent($0).path) }
            .map { TextosZona02a.t("zona02a.autocomprobacioninstalacionswift.013", "BridaBarra.app/\($0)") }
    }

    /// App, backend y MCP tienen que ser de la misma versión y estar enteros.
    static func comprobarManifiesto(info: [String: Any] = Bundle.main.infoDictionary ?? [:],
                                    recursos: URL? = Bundle.main.resourceURL) -> [String] {
        guard let recursos else { return [] }
        return ManifiestoPaqueteBrida.fallos(
            recursos: recursos, versionApp: info["CFBundleShortVersionString"] as? String ?? "")
    }

    /// Metal debe poder crear el dispositivo y compilar las dos funciones del
    /// fondo; si el `.metallib` falta o está dañado, la app abre sin fondo.
    static func comprobarMetal() -> [String] {
        guard let dispositivo = MTLCreateSystemDefaultDevice() else {
            return [TextosZona02a.t("zona02a.autocomprobacioninstalacionswift.004")]
        }
        guard let url = ShaderBrida.urlBiblioteca else {
            return [TextosZona02a.t("zona02a.autocomprobacioninstalacionswift.014")]
        }
        do {
            let biblioteca = try dispositivo.makeLibrary(URL: url)
            let faltan = ["verticeFondo", "fragmentoFondo"].filter {
                biblioteca.makeFunction(name: $0) == nil
            }
            return faltan.map { TextosZona02a.t("zona02a.autocomprobacioninstalacionswift.005", String(describing: ($0))) }
        } catch {
            return [TextosZona02a.t("zona02a.autocomprobacioninstalacionswift.006", String(describing: (error.localizedDescription)))]
        }
    }

    /// Recurso del catálogo de cadenas del núcleo dentro del bundle de recursos
    /// de la app (SwiftPM compila el .xcstrings a es.lproj/Localizable.strings).
    static let recursoNucleo = "GestorModelos_GestorModelosCore.bundle/Contents/Resources/es.lproj/Localizable.strings"

    /// El catálogo de cadenas del núcleo: un recurso que un bundle incompleto
    /// pierde aunque el ejecutable arranque.
    static func comprobarNucleo(recursos: URL? = Bundle.main.resourceURL) -> [String] {
        var fallos: [String] = []
        // archivos lee conteo.archivos.otros del catálogo del núcleo; se compara
        // con el plural equivalente de la zona para comprobar que cargan los dos.
        if FormatoNumeros.archivos(2) != TextosZona02a.t("zona02a.autocomprobacioninstalacionswift.007") {
            fallos.append(TextosZona02a.t("zona02a.autocomprobacioninstalacionswift.008"))
        }
        guard let raiz = recursos else {
            fallos.append(TextosZona02a.t("zona02a.autocomprobacioninstalacionswift.012"))
            return fallos
        }
        let recurso = raiz.appendingPathComponent(recursoNucleo)
        guard let datos = try? Data(contentsOf: recurso), !datos.isEmpty else {
            fallos.append(TextosZona02a.t("zona02a.autocomprobacioninstalacionswift.010"))
            return fallos
        }
        return fallos
    }

    /// Crear una ventana comprueba la conexión con el servidor de ventanas. No
    /// se ordena al frente: no aparece nada en pantalla.
    static func comprobarVentana() -> [String] {
        _ = NSApplication.shared
        let ventana = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 200),
            styleMask: [.borderless],
            backing: .buffered,
            defer: true
        )
        ventana.isReleasedWhenClosed = false
        ventana.close()
        return []
    }
}
