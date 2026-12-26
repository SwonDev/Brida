//
//  ExportadorVideoFFmpeg.swift — FFmpeg como proceso controlado
//
//  Solo se usa el FFmpeg ya instalado en el Mac; nunca se descarga nada. La
//  salida de progreso (`-progress pipe:1`) se lee línea a línea y se convierte
//  en fracción; la cancelación termina el proceso y, si no muere, lo mata.
//  Sin shell: los argumentos van en array y las rutas no se interpretan.
//

import Foundation
#if canImport(Darwin)
import Darwin
#endif

public enum ErrorExportacionVideo: Error, Equatable, Sendable {
    case ffmpegNoEncontrado
    case noSePudoIniciar(String)
    case cancelado
    case salida(codigo: Int32, mensaje: String)
}

public final class ExportadorVideoFFmpeg: @unchecked Sendable {
    private let proceso = Process()
    private let candado = NSLock()
    private let salida = Pipe()
    private let errores = Pipe()
    private let duracion: Double
    private let alProgreso: @Sendable (Double) -> Void

    private var cancelado = false
    private var terminado = false
    private var finResuelto = false
    private var cierres = 0
    private var continuacion: CheckedContinuation<Int32, Never>?
    private var lineaProgreso = Data()
    private var textoErrores = Data()
    private var ultimaFraccion: Double = -1
    private var muerteProgramada = false
    /// Marca de arranque del hijo: macOS reutiliza los PID y el plazo de gracia da tiempo a que cambie de dueño.
    private var inicioProceso: UInt64?

    public init(ejecutable: URL, argumentos: [String], duracionSalida: Double,
                alProgreso: @escaping @Sendable (Double) -> Void) {
        self.duracion = duracionSalida
        self.alProgreso = alProgreso
        proceso.executableURL = ejecutable
        proceso.arguments = argumentos
        proceso.standardInput = FileHandle.nullDevice
        proceso.standardOutput = salida
        proceso.standardError = errores
        instalarLectura(salida.fileHandleForReading, esError: false)
        instalarLectura(errores.fileHandleForReading, esError: true)
        proceso.terminationHandler = { [weak self] _ in self?.terminar() }
    }

    /// Ejecuta FFmpeg y devuelve el código de salida. Lanza si no puede
    /// arrancar, si lo cancelaron o si FFmpeg termina con error.
    public func ejecutar() async throws {
        TrabajoPropioBrida.empieza()
        defer { TrabajoPropioBrida.acaba() }
        do {
            try proceso.run()
        } catch {
            throw ErrorExportacionVideo.noSePudoIniciar(error.localizedDescription)
        }
        let inicio = ArchivoSesionControlMac.Supervisor.marcaDeInicio(proceso.processIdentifier)
        conCandado { inicioProceso = inicio }
        let codigo = await esperar()
        let mensaje = mensajeErrores()
        let fueCancelado: Bool = conCandado { cancelado }
        if fueCancelado { throw ErrorExportacionVideo.cancelado }
        guard codigo == 0 else {
            throw ErrorExportacionVideo.salida(codigo: codigo, mensaje: mensaje)
        }
    }

    /// Cancela: SIGTERM y, si en 2 s sigue vivo, SIGKILL.
    public func cancelar() {
        let vivo: Bool = conCandado {
            cancelado = true
            return !terminado
        }
        guard vivo else { return }
        if proceso.isRunning { proceso.terminate() }
        programarMuerte()
    }

    /// Texto de error acumulado, acotado; útil para el detalle de la hoja.
    public func detalleErrores() -> String { mensajeErrores() }

    /// Código real con el que terminó el hijo. 9 es SIGKILL; solo es válido
    /// después de que `ejecutar()` haya lanzado o vuelto.
    public var codigoTerminacion: Int32 { conCandado { proceso.terminationStatus } }

    /// `true` cuando el Process ya observó la terminación del hijo.
    public var procesoTerminado: Bool { conCandado { terminado } }

    // MARK: - Espera

    /// Envoltorio síncrono: `NSLock` no se puede usar directamente desde un
    /// contexto async (macOS 27), y el estado se toca desde ambos.
    private func conCandado<T>(_ cuerpo: () -> T) -> T {
        candado.lock()
        defer { candado.unlock() }
        return cuerpo()
    }

    private func esperar() async -> Int32 {
        await withCheckedContinuation { continuacion in
            let yaResuelto: Bool = conCandado {
                if finResuelto { return true }
                self.continuacion = continuacion
                return false
            }
            if yaResuelto {
                continuacion.resume(returning: proceso.terminationStatus)
            }
        }
    }

    /// El proceso terminó. Se cierran los extremos del padre y se espera a que
    /// los dos lectores vean EOF: así la última línea de progreso o de error no
    /// se pierde. Si un nieto retuviera la tubería, un plazo corto desbloquea.
    private func terminar() {
        let listo: Bool = conCandado {
            terminado = true
            candidoSuelta()
            return cierres >= 2 && !finResuelto
        }
        if listo {
            resolverFin()
        } else {
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.5) { [weak self] in
                self?.resolverFin()
            }
        }
    }

    /// Un lector llegó a EOF; cuando están los dos, se resuelve la espera.
    private func marcarCierre() {
        let listo: Bool = conCandado {
            cierres += 1
            return terminado && cierres >= 2 && !finResuelto
        }
        if listo { resolverFin() }
    }

    private func resolverFin() {
        let pendiente: CheckedContinuation<Int32, Never>? = conCandado {
            guard !finResuelto else { return nil }
            finResuelto = true
            let pendiente = continuacion
            continuacion = nil
            return pendiente
        }
        pendiente?.resume(returning: proceso.terminationStatus)
    }

    /// Suelta los extremos del padre para que los lectores vean EOF.
    private func candidoSuelta() {
        try? salida.fileHandleForWriting.close()
        try? errores.fileHandleForWriting.close()
    }

    private func programarMuerte() {
        let yaProgramada: Bool = conCandado {
            if muerteProgramada || terminado { return true }
            muerteProgramada = true
            return false
        }
        guard !yaProgramada else { return }
        // El plazo de seguridad va en un hilo propio, no en la cola global ni
        // en el ejecutor cooperativo: con la máquina cargada, una cola puede
        // retrasar el SIGKILL y la cancelación dejaría de ser inmediata.
        Thread.detachNewThread { [weak self] in
            Thread.sleep(forTimeInterval: 2)
            guard let self else { return }
            let inicio: UInt64? = self.conCandado {
                !self.terminado && self.proceso.isRunning ? self.inicioProceso : nil
            }
            guard let inicio else { return }
            Self.matar(self.proceso.processIdentifier, inicio: inicio)
        }
    }

    /// SIGKILL solo si el PID sigue siendo el proceso que arrancó en `inicio`. Devuelve si envió la señal.
    @discardableResult
    static func matar(_ pid: pid_t, inicio: UInt64) -> Bool {
        guard pid > 1, ArchivoSesionControlMac.Supervisor.marcaDeInicio(pid) == inicio else { return false }
        return kill(pid, SIGKILL) == 0
    }

    // MARK: - Lectura de progreso y errores

    private func instalarLectura(_ manejador: FileHandle, esError: Bool) {
        manejador.readabilityHandler = { [weak self] handle in
            guard let self else {
                handle.readabilityHandler = nil
                return
            }
            let datos = handle.availableData
            if datos.isEmpty {
                handle.readabilityHandler = nil
                self.marcarCierre()
                return
            }
            if esError {
                self.acumularError(datos)
            } else {
                self.consumirProgreso(datos)
            }
        }
    }

    private func acumularError(_ datos: Data) {
        candado.lock()
        textoErrores.append(datos)
        if textoErrores.count > 16_384 {
            textoErrores = textoErrores.suffix(16_384)
        }
        candado.unlock()
    }

    private func consumirProgreso(_ datos: Data) {
        candado.lock()
        lineaProgreso.append(datos)
        if lineaProgreso.count > 8192 { lineaProgreso.removeAll(keepingCapacity: true) }
        var lineas: [String] = []
        while let salto = lineaProgreso.firstIndex(of: 0x0A) {
            let cruda = lineaProgreso[..<salto]
            lineaProgreso.removeSubrange(...salto)
            if let texto = String(data: Data(cruda), encoding: .utf8) {
                lineas.append(texto)
            }
        }
        candado.unlock()

        for linea in lineas {
            guard let segundos = VideoEdicionNucleo.segundosDeProgreso(linea) else { continue }
            let fraccion = VideoEdicionNucleo.fraccionProgreso(
                segundos: segundos, rango: nil, duracionTotal: duracion)
            candado.lock()
            let avanzar = fraccion > ultimaFraccion + 0.005
            if avanzar { ultimaFraccion = fraccion }
            candado.unlock()
            if avanzar { alProgreso(fraccion) }
        }
    }

    private func mensajeErrores() -> String {
        candado.lock()
        let datos = textoErrores
        candado.unlock()
        let texto = String(data: datos, encoding: .utf8) ?? ""
        return texto
            .split(separator: "\n")
            .suffix(6)
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
