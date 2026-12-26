//
//  LectorLineasProceso.swift — líneas de la salida de un proceso, con un cierre seguro
//
//  `FileHandle.bytes` encola sus lecturas y no se puede cerrar con una pendiente: la lectura se
//  ejecuta después sobre el número de descriptor ya reutilizado y se lleva datos de otra tubería, y
//  empezar a leer un `FileHandle` cerrado lanza una excepción que termina la app. Aquí el
//  descriptor es propio y solo se cierra cuando la fuente confirma que nadie más va a leerlo.
//

import Foundation

nonisolated final class LectorLineasProceso: Sendable {
    /// Líneas sin su salto final; las vacías se omiten. Termina al cerrarse la salida o el lector.
    let lineas: AsyncThrowingStream<String, Error>
    private let fuente: any DispatchSourceRead
    private let cola: DispatchQueue
    private let cierre = DispatchGroup()

    /// Duplica el descriptor de `salida` y cierra el original: desde aquí el lector es su único dueño.
    init(salida: FileHandle) throws {
        let descriptor = fcntl(salida.fileDescriptor, F_DUPFD_CLOEXEC, 0)
        guard descriptor >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EBADF) }
        do { try salida.close() } catch { Darwin.close(descriptor); throw error }
        _ = fcntl(descriptor, F_SETFL, fcntl(descriptor, F_GETFL) | O_NONBLOCK)

        let cola = DispatchQueue(label: "brida.asistente.lector-lineas")
        let fuente = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: cola)
        let (lineas, continuacion) = AsyncThrowingStream.makeStream(of: String.self)
        self.lineas = lineas
        self.fuente = fuente
        self.cola = cola

        // Solo se toca desde `cola`.
        nonisolated(unsafe) var pendiente = Data()
        fuente.setEventHandler {
            var bloque = [UInt8](repeating: 0, count: 65_536)
            let leidos = Darwin.read(descriptor, &bloque, bloque.count)
            if leidos > 0 {
                pendiente.append(contentsOf: bloque[..<leidos])
                Self.extraerLineas(de: &pendiente).forEach { continuacion.yield($0) }
            } else if leidos == 0 {
                if let ultima = Self.texto(pendiente) { continuacion.yield(ultima) }
                continuacion.finish()
                fuente.cancel()
            } else {
                let codigo = errno
                guard codigo != EAGAIN, codigo != EINTR else { return }
                continuacion.finish(throwing: POSIXError(.init(rawValue: codigo) ?? .EIO))
                fuente.cancel()
            }
        }
        cierre.enter()
        fuente.setCancelHandler { [cierre] in
            Darwin.close(descriptor)
            continuacion.finish()
            cierre.leave()
        }
        fuente.resume()
    }

    deinit { fuente.cancel() }

    /// Deja de leer. El descriptor se cierra en cuanto termina la lectura en curso, si la hay.
    func cancelar() { fuente.cancel() }

    /// Espera a que el descriptor esté cerrado de verdad.
    func esperarCierre() async {
        await withCheckedContinuation { continuacion in
            cierre.notify(queue: cola) { continuacion.resume() }
        }
    }

    private static func extraerLineas(de datos: inout Data) -> [String] {
        guard let ultimo = datos.lastIndex(of: 0x0A) else { return [] }
        let completas = datos[..<ultimo].split(separator: 0x0A).compactMap { texto(Data($0)) }
        datos = Data(datos[datos.index(after: ultimo)...])
        return completas
    }

    private static func texto(_ linea: Data) -> String? {
        let limpia = linea.last == 0x0D ? linea.dropLast() : linea
        return limpia.isEmpty ? nil : String(decoding: limpia, as: UTF8.self)
    }
}
