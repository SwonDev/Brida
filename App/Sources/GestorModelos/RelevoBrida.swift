//
//  RelevoBrida.swift — cierra una versión de Brida, abre la siguiente y vuelve atrás si no se abre
//
//  Lo hace siempre el ejecutable de la versión anterior, que sigue entero junto a la nueva: si la nueva
//  no llega ni a empezar, quien lo arregla no depende de ella. La señal de que se ha abierto bien es
//  que cierra el diario del promotor.
//
//  Una versión lanza el relevo de otra, así que el argumento y sus valores no cambian (CONTRATOS.md).
//  Después del intercambio, los recursos que hay en la ruta de la app son ya los de la otra versión:
//  aquí no se lee ningún texto.
//

import AppKit
import Foundation
import GestorModelosCore
import os

nonisolated enum RelevoBrida {
    static let argumento = "--relevo-actualizacion"
    /// La nueva sabe por ella que ya hay quien la vigila.
    static let variable = "BRIDA_RELEVO"

    enum Orden: Equatable, Sendable {
        /// Espera a que se cierre ese proceso, abre la nueva y la vigila.
        case abrir(cerrandose: Int32, activa: Bool)
        /// La persona ha abierto la nueva: la vigila.
        case vigilar(Int32)
        /// Espera a que se cierre ese proceso, devuelve la anterior y la abre.
        case volver(cerrandose: Int32)

        var argumentos: [String] {
            switch self {
            case let .abrir(pid, activa): ["abrir", String(pid), activa ? "delante" : "detras"]
            case let .vigilar(pid): ["vigilar", String(pid)]
            case let .volver(pid): ["volver", String(pid)]
            }
        }

        init?(_ argumentos: ArraySlice<String>) {
            let partes = Array(argumentos)
            guard partes.count >= 2, let pid = Int32(partes[1]), pid > 0 else { return nil }
            switch partes[0] {
            case "abrir": self = .abrir(cerrandose: pid, activa: partes.dropFirst(2).first == "delante")
            case "vigilar": self = .vigilar(pid)
            case "volver": self = .volver(cerrandose: pid)
            default: return nil
            }
        }
    }

    /// Cuánto se espera a que la versión anterior termine de cerrarse y a que la nueva funcione.
    struct Plazos: Sendable {
        var cierre: TimeInterval = 60
        /// Lo que tarda en darse por buena (`OcupacionBrida.estreno`, que es de la versión nueva) y en comprobarse, con margen.
        var apertura: TimeInterval = 300
        var paso: TimeInterval = 0.25
    }

    private static let registro = Logger(subsystem: IdentidadBrida.aplicacion, category: "actualizacion")

    // MARK: Lanzarlo

    static func lanzar(_ orden: Orden, con anterior: URL, destino: URL) throws {
        let proceso = Process()
        proceso.executableURL = anterior.appendingPathComponent("Contents/MacOS/Brida")
        proceso.arguments = [argumento, destino.path] + orden.argumentos + CommandLine.arguments.filter { $0.hasPrefix("--almacen=") }
        proceso.standardInput = FileHandle.nullDevice
        proceso.standardOutput = FileHandle.nullDevice
        proceso.standardError = FileHandle.nullDevice
        try proceso.run()
    }

    @MainActor
    static func ejecutarSiSePide(_ argumentos: [String] = CommandLine.arguments) {
        guard argumentos.dropFirst().first == argumento else { return }
        guard argumentos.count > 4, let orden = Orden(argumentos[3...]),
              let identificador = Bundle.main.bundleIdentifier else { exit(2) }
        let destino = URL(fileURLWithPath: argumentos[2], isDirectory: true)
        let raiz = RegistroActualizacionBrida.raizDelMac(argumentos: argumentos)
        let promotor = PromotorVersionBrida(identificadorEsperado: identificador,
                                            argumentoAutocomprobacion: AutocomprobacionInstalacion.argumento, raiz: raiz)
        let abridor = AbridorBrida.deEstaCopia()
        Task.detached {
            await cumplir(orden, destino: destino, promotor: promotor, registro: RegistroActualizacionBrida(raiz: raiz),
                          abridor: abridor)
            exit(0)
        }
        RunLoop.main.run()
    }

    // MARK: Hacerlo

    static func cumplir(_ orden: Orden, destino: URL, promotor: PromotorVersionBrida, registro: RegistroActualizacionBrida,
                        abridor: AbridorBrida, plazos: Plazos = Plazos()) async {
        switch orden {
        case let .abrir(pid, activa):
            // Si no se cierra, sigue en marcha la de antes: la nueva se abrirá cuando la persona vuelva a abrirla.
            guard await acaba(pid, en: plazos.cierre, paso: plazos.paso) else { return }
            guard let nueva = await abridor.abrir(destino, activa) else {
                return await deshacer(destino, promotor, registro, abridor, activa: activa)
            }
            await vigilar(nueva, activa: activa, destino, promotor, registro, abridor, plazos)
        case let .vigilar(pid):
            await vigilar(pid, activa: true, destino, promotor, registro, abridor, plazos)
        case let .volver(pid):
            guard await acaba(pid, en: plazos.cierre, paso: plazos.paso) else { return }
            await deshacer(destino, promotor, registro, abridor, activa: true)
        }
    }

    /// La nueva cierra el diario cuando funciona. Si antes deja de existir o se agota el plazo, no sirve en este Mac.
    private static func vigilar(_ pid: Int32, activa: Bool, _ destino: URL, _ promotor: PromotorVersionBrida,
                                _ registro: RegistroActualizacionBrida, _ abridor: AbridorBrida, _ plazos: Plazos) async {
        let limite = BitacoraActualizacion.reloj.now + .seconds(plazos.apertura)
        while promotor.pendiente(destino: destino) != nil, BitacoraActualizacion.reloj.now < limite {
            guard existe(pid) else {
                // Pudo cerrarlo justo antes de terminar.
                await BitacoraActualizacion.pausa(.seconds(plazos.paso * 4))
                break
            }
            await BitacoraActualizacion.pausa(.seconds(plazos.paso))
        }
        guard promotor.pendiente(destino: destino) != nil else { return }
        if existe(pid) {
            kill(pid, SIGTERM)
            if !(await acaba(pid, en: 5, paso: plazos.paso)) { kill(pid, SIGKILL) }
        }
        await deshacer(destino, promotor, registro, abridor, activa: activa)
    }

    private static func deshacer(_ destino: URL, _ promotor: PromotorVersionBrida, _ registro: RegistroActualizacionBrida,
                                 _ abridor: AbridorBrida, activa: Bool) async {
        var abrir = destino
        let retirada: PromotorVersionBrida.Pendiente
        do {
            guard let vuelta = try promotor.volver(destino: destino) else { return }
            retirada = vuelta
        } catch {
            Self.registro.error("No se pudo volver a la versión anterior: \(String(describing: error), privacy: .public)")
            // Otro proceso la está devolviendo, y la abre él.
            guard error as? ErrorActualizacionBrida != .promocionEnCurso,
                  let pendiente = promotor.pendiente(destino: destino) else { return }
            // Abrir otra vez la que falla volvería aquí sin fin: se abre la anterior donde está. La próxima apertura lo reintenta.
            (retirada, abrir) = (pendiente, pendiente.anterior)
        }
        bitacora.intentar("anotar la versión retirada") {
            try registro.anotarRetirada(retirada.versionNueva, seSigueCon: retirada.versionAnterior)
        }
        _ = await abridor.abrir(abrir, activa)
    }

    private static func acaba(_ pid: Int32, en plazo: TimeInterval, paso: TimeInterval) async -> Bool {
        let limite = BitacoraActualizacion.reloj.now + .seconds(plazo)
        while existe(pid) {
            guard BitacoraActualizacion.reloj.now < limite else { return false }
            await BitacoraActualizacion.pausa(.seconds(paso))
        }
        return true
    }

    /// Un hijo que ya terminó sigue teniendo PID hasta que alguien recoge su resultado: no cuenta.
    private static func existe(_ pid: Int32) -> Bool {
        var info = kinfo_proc()
        var tamano = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, u_int(mib.count), &info, &tamano, nil, 0) == 0, tamano > 0 else { return false }
        return Int32(info.kp_proc.p_stat) != SZOMB
    }
}

/// Cómo se abre Brida. macOS la abre como si la abriera la persona; una copia de la prueba de actualización ejecuta su
/// archivo, para no salir de su recinto.
nonisolated struct AbridorBrida: Sendable {
    /// Devuelve el PID de la que ha abierto, o `nil` si no se pudo.
    let abrir: @Sendable (_ app: URL, _ activa: Bool) async -> Int32?

    static func deEstaCopia() -> AbridorBrida { PruebaActualizacionBrida.actual == nil ? .sistema : .directo }

    static let sistema = AbridorBrida { app, activa in
        // macOS puede seguir con lo que sabía de la versión anterior: extensión, widget y tipos de documento.
        LSRegisterURL(app as CFURL, true)
        let configuracion = NSWorkspace.OpenConfiguration()
        configuracion.activates = activa
        configuracion.addsToRecentItems = false
        configuracion.createsNewApplicationInstance = true
        configuracion.environment = [RelevoBrida.variable: "1"]
        return await withCheckedContinuation { continuacion in
            NSWorkspace.shared.openApplication(at: app, configuration: configuracion) { abierta, _ in
                continuacion.resume(returning: abierta?.processIdentifier)
            }
        }
    }

    static let directo = AbridorBrida { app, _ in
        let proceso = Process()
        proceso.executableURL = app.appendingPathComponent("Contents/MacOS/Brida")
        proceso.environment = ProcessInfo.processInfo.environment.merging([RelevoBrida.variable: "1"]) { $1 }
        do { try proceso.run() } catch { return nil }
        return proceso.processIdentifier
    }
}

/// Lo que hace la app al empezar a abrirse, antes de crear nada, por si es la primera vez de una versión.
nonisolated enum EstrenoBrida {
    private static let registro = Logger(subsystem: IdentidadBrida.aplicacion, category: "actualizacion")

    @MainActor
    static func comprobar(destino: URL = Bundle.main.bundleURL, entorno: [String: String] = ProcessInfo.processInfo.environment) {
        guard !AlmacenBrida.esProcesoDePruebas(), !ArgumentosCaptura.esCaptura,
              let identificador = Bundle.main.bundleIdentifier else { return }
        let promotor = PromotorVersionBrida(identificadorEsperado: identificador,
                                            argumentoAutocomprobacion: AutocomprobacionInstalacion.argumento,
                                            raiz: RegistroActualizacionBrida.raizDelMac())
        do {
            switch try promotor.anotarApertura(destino: destino) {
            case .normal: return
            case .primera(let pendiente):
                guard entorno[RelevoBrida.variable] == nil else { return }
                try RelevoBrida.lanzar(.vigilar(getpid()), con: pendiente.anterior, destino: destino)
            case .fallida(let pendiente):
                try RelevoBrida.lanzar(.volver(cerrandose: getpid()), con: pendiente.anterior, destino: destino)
                exit(0)
            }
        } catch {
            // Sin vigilante se abre igual: si falla, la próxima apertura lo detecta.
            registro.error("Estreno de la versión sin vigilar: \(String(describing: error), privacy: .public)")
        }
    }
}
