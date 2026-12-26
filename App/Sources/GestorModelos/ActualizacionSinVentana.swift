//
//  ActualizacionSinVentana.swift — la actualización con Brida cerrada
//
//  La barra de menús ejecuta de vez en cuando el archivo de la app con este argumento. Consulta como
//  mucho una vez al día, o antes si hay una versión a medio descargar, y termina sin crear ninguna
//  ventana. La versión nueva queda instalada y se estrena la próxima vez que alguien abra Brida.
//

import BarraBrida
import Foundation
import GestorModelosCore

enum ActualizacionSinVentana {
    static let argumento = "--actualizar-sola"
    private static let cadencia: TimeInterval = 86_400

    static func ejecutarSiSePide(_ argumentos: [String] = CommandLine.arguments) {
        guard argumentos.dropFirst().first == argumento else { return }
        IdiomaApp(almacen: PreferenciasIdiomaUsuario(defaults: .standard)).activarParaProceso()
        let desenlace = bitacora.intentar("actualizar sin ventana") { try esperar { await actualizar() } } ?? "error"
        print(desenlace)
        exit(0)
    }

    /// Sin ventana no hay nada que cerrar ni que preguntar. Pero la barra se releva a sí misma al acabar, y puede estar grabando.
    @MainActor
    static func ocupacion(grabando: Bool = GrabacionEnCurso().hay) -> MotivoEsperaActualizacion? { grabando ? .creacion : nil }

    /// Devuelve en una palabra en qué ha quedado: la barra necesita saber si tiene que relevarse a sí misma.
    static func actualizar(destino: URL = Bundle.main.bundleURL, almacen inyectado: AlmacenActualizacionBrida? = nil) async -> String {
        guard !InstanciasBrida.hayOtra(en: destino) else { return "abierta" }
        let almacen: AlmacenActualizacionBrida
        if let inyectado {
            almacen = inyectado
        } else {
            var colaboradores = ColaboradoresActualizacion.reales(destino: destino)
            colaboradores.ocupacion = { _ in ocupacion() }
            colaboradores.relevar = { _ in }
            almacen = AlmacenActualizacionBrida(preferencias: AlmacenActualizacionBrida.preferenciasDelProceso, argumentos: [],
                                                colaboradores: colaboradores)
        }
        guard almacen.automatica, almacen.configuracion.estaConfigurada else { return "apagada" }
        guard let turno = CandadoActualizacion(almacen.raiz, "sola") else { return "en-curso" }
        defer { turno.soltar() }
        guard almacen.consultaVencida(cadencia) || (almacen.aMedias && !almacen.retenida) else { return "al-dia" }
        await almacen.comprobar()
        await almacen.avanzarSola()
        switch almacen.fase {
        case .instalada: return "instalada"
        case .alDia: return "al-dia"
        case .fallo:
            // Lo que no se ha podido instalar fallaría igual en la vuelta siguiente: se vuelve a mirar mañana.
            almacen.retenida = true
            return "fallo"
        default:
            // Hay una versión nueva y algo la retiene: se vuelve a mirar en una hora, no mañana.
            almacen.consultarDentro(de: 3_600, cadencia: cadencia)
            // Una descarga cortada sigue en la vuelta siguiente; lo demás no cambia en unos minutos, y volver a extraerlo gasta disco.
            almacen.retenida = ![nil, .red].contains(almacen.espera)
            return almacen.espera.map { "espera:\($0.rawValue)" } ?? "pendiente"
        }
    }

}

/// Una sola a la vez en todo el Mac, aunque la barra la pida dos veces o alguien abra Brida entre medias.
nonisolated struct CandadoActualizacion {
    private let descriptor: Int32

    init?(_ raiz: URL, _ nombre: String) {
        do { try FileManager.default.createDirectory(at: raiz, withIntermediateDirectories: true) } catch { return nil }
        descriptor = open(raiz.appendingPathComponent(".\(nombre).lock").path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { return nil }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            close(descriptor)
            return nil
        }
    }

    func soltar() { close(descriptor) }
}

extension AlmacenActualizacionBrida {
    /// Hay una versión descargada, entera o en parte, que aún no se ha instalado.
    var aMedias: Bool {
        let descargas = raiz.appendingPathComponent("descargas", isDirectory: true)
        guard let archivos = FileManager.default.enumerator(at: descargas, includingPropertiesForKeys: nil) else { return false }
        return archivos.contains { !(($0 as? URL)?.hasDirectoryPath ?? true) }
    }

    /// La última vez se quedó esperando a algo que no es la conexión.
    var retenida: Bool {
        get { preferencias.bool(forKey: Self.claveRetenida) }
        set { preferencias.set(newValue, forKey: Self.claveRetenida) }
    }

    func consultarDentro(de segundos: TimeInterval, cadencia: TimeInterval, ahora: Date = Date()) {
        preferencias.set(ahora.timeIntervalSince1970 - cadencia + segundos, forKey: Self.claveConsultada)
    }

    func consultaVencida(_ cadencia: TimeInterval, ahora: Date = Date()) -> Bool {
        let ultima = preferencias.double(forKey: Self.claveConsultada)
        return abs(ahora.timeIntervalSince1970 - ultima) >= cadencia
    }
}
