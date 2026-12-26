//
//  LectorSalida.swift — stdout/stderr del hijo por Pipe, acumulados en memoria
//
//  Sustituye los ficheros temporales: cada flujo se lee desde un `Pipe` y se
//  vuelca en `ColectorSalida`, que impone un presupuesto AGREGADO y recorta
//  el exceso. Al superarse se pide terminar el hijo desde el propio handler.
//

import Foundation

public final class LectorSalida: @unchecked Sendable {
    private static let prefijoProgreso = Data("BRIDA_PROGRESS:".utf8)
    private let salida = Pipe()
    private let errores = Pipe()
    private let colector: ColectorSalida
    private let candado = NSLock()
    private var cerrados = 0
    private var lista = false
    private var continuacion: CheckedContinuation<Void, Never>?
    private var alExceder: (@Sendable () -> Void)?
    private let alProgreso: (@Sendable (ProgresoBackend) -> Void)?
    private var bytesProgreso = Data()

    public init(limite: Int, alProgreso: (@Sendable (ProgresoBackend) -> Void)? = nil) {
        colector = ColectorSalida(limite: limite)
        self.alProgreso = alProgreso
    }

    /// Conecta la lectura de los dos flujos antes del spawn. El hijo hereda los
    /// extremos de escritura mediante `descriptoresTuberias` (ver `ProcesoControl`).
    public func conectar(alExceder: @escaping @Sendable () -> Void) {
        self.alExceder = alExceder
        instalar(salida.fileHandleForReading, esError: false)
        instalar(errores.fileHandleForReading, esError: true)
    }

    /// Descriptores de las tuberías para cablear el spawn del hijo: la escritura
    /// de stdout y stderr (el hijo las hereda como fd 1 y 2) y la lectura (el
    /// padre drena). Los extremos opuestos se cierran en el hijo con addclose.
    public var descriptoresTuberias: (salidaLectura: Int32, salidaEscritura: Int32,
                                    erroresLectura: Int32, erroresEscritura: Int32) {
        (salida.fileHandleForReading.fileDescriptor, salida.fileHandleForWriting.fileDescriptor,
         errores.fileHandleForReading.fileDescriptor, errores.fileHandleForWriting.fileDescriptor)
    }

    /// El padre suelta su extremo de escritura para ver EOF al morir el hijo.
    public func soltarEscritura() {
        try? salida.fileHandleForWriting.close()
        try? errores.fileHandleForWriting.close()
    }

    private func instalar(_ manejador: FileHandle, esError: Bool) {
        manejador.readabilityHandler = { [weak self] handle in
            guard let self else { handle.readabilityHandler = nil; return }
            let datos = handle.availableData
            if datos.isEmpty {
                handle.readabilityHandler = nil
                self.marcarCierre()
            } else {
                if esError { self.leerProgreso(datos) }
                if self.colector.agregar(datos, esError: esError) { self.alExceder?() }
            }
        }
    }

    private func leerProgreso(_ datos: Data) {
        guard let alProgreso else { return }
        candado.lock()
        bytesProgreso.append(contentsOf: datos)
        var lineas: [Data] = []
        while let salto = bytesProgreso.firstIndex(of: 0x0A) {
            lineas.append(Data(bytesProgreso[..<salto]))
            bytesProgreso.removeSubrange(...salto)
        }
        // Una línea inválida o enorme no puede retener memoria de forma ilimitada.
        if bytesProgreso.count > 2048 { bytesProgreso.removeAll(keepingCapacity: true) }
        candado.unlock()

        for linea in lineas where linea.starts(with: Self.prefijoProgreso) {
            let json = linea.dropFirst(Self.prefijoProgreso.count)
            guard let evento = try? JSONDecoder().decode(ProgresoBackend.self, from: Data(json)),
                  ["preparando", "descargando", "configurando", "generando", "traduciendo", "completado"]
                    .contains(evento.fase),
                  evento.bytes.map({ $0 >= 0 }) ?? true,
                  evento.total.map({ $0 > 0 }) ?? true else { continue }
            alProgreso(evento)
        }
    }

    private func marcarCierre() {
        candado.lock()
        cerrados += 1
        let completo = cerrados == 2
        if completo { lista = true }
        let pendiente = completo ? continuacion : nil
        if completo { continuacion = nil }
        candado.unlock()
        pendiente?.resume()
    }

    public func esperar() async {
        await withCheckedContinuation { continuacion in
            candado.lock()
            if lista { candado.unlock(); continuacion.resume(); return }
            self.continuacion = continuacion
            candado.unlock()
        }
    }

    public var resultado: (datos: Data, errores: Data, excedido: Bool) { colector.resultado }

    public func cerrar() {
        salida.fileHandleForReading.readabilityHandler = nil
        errores.fileHandleForReading.readabilityHandler = nil
    }
}
