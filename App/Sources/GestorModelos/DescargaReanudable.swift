//
//  DescargaReanudable.swift — descarga de una versión que sigue donde se quedó
//
//  Lo recibido se guarda en `<archivo>.parcial` y su identidad en `<archivo>.parcial.json`. La
//  siguiente petición pide solo lo que falta, con la condición de que el archivo del servidor sea el
//  mismo: si cambió, empieza de cero y nunca mezcla dos.
//

import Foundation

nonisolated struct DescargaReanudable: Sendable {
    let sesion: URLSession
    let url: URL
    let destino: URL
    /// Lo que mide según la publicación. Nunca se guarda más.
    let tamano: Int?
    /// Sin que nadie la haya pedido: no gasta una conexión con datos reducidos ni la de un teléfono.
    let enSegundoPlano: Bool

    static let tamanoMaximo = 4 << 30

    private struct Identidad: Codable { let marca: String }

    private var parcial: URL { destino.appendingPathExtension("parcial") }
    private var ficha: URL { parcial.appendingPathExtension("json") }

    func descargar() async throws {
        let gestor = FileManager.default
        try gestor.createDirectory(at: destino.deletingLastPathComponent(), withIntermediateDirectories: true)
        let (hechos, marca) = loRecibido()
        var peticion = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
        peticion.allowsConstrainedNetworkAccess = !enSegundoPlano
        peticion.allowsExpensiveNetworkAccess = !enSegundoPlano
        if let marca {
            peticion.setValue("bytes=\(hechos)-", forHTTPHeaderField: "Range")
            peticion.setValue(marca, forHTTPHeaderField: "If-Range")
        }
        let recepcion = try Recepcion(archivo: parcial, ficha: ficha, hechos: marca == nil ? 0 : hechos,
                                      limite: tamano ?? Self.tamanoMaximo)
        let tarea = sesion.dataTask(with: peticion)
        tarea.delegate = recepcion
        let total = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuacion in
                recepcion.alTerminar(continuacion)
                tarea.resume()
            }
        } onCancel: { tarea.cancel() }
        guard tamano == nil || total == tamano else { throw ErrorActualizacionBrida.descargaFallida }
        TemporalesActualizacion.borrar(ficha)
        if gestor.fileExists(atPath: destino.path) { try gestor.removeItem(at: destino) }
        try gestor.moveItem(at: parcial, to: destino)
    }

    /// Cuánto hay ya y con qué comprobar que es del mismo archivo. Sin las dos cosas se empieza de cero.
    private func loRecibido() -> (Int, String?) {
        guard let datos = FileManager.default.contents(atPath: ficha.path) else { return (0, nil) }
        do {
            let medida = try FileManager.default.attributesOfItem(atPath: parcial.path)[.size] as? Int ?? 0
            guard medida > 0, medida < tamano ?? Self.tamanoMaximo else { return (0, nil) }
            return (medida, try JSONDecoder().decode(Identidad.self, from: datos).marca)
        } catch { return (0, nil) }
    }

    /// Escribe lo que llega. URLSession llama a su delegado desde una sola cola, así que su estado no se comparte.
    private final class Recepcion: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        private let archivo: FileHandle
        private let ruta: URL
        private let ficha: URL
        private var hechos: Int
        private let limite: Int
        private var continuacion: CheckedContinuation<Int, any Error>?
        private var fallo: (any Error)?

        init(archivo ruta: URL, ficha: URL, hechos: Int, limite: Int) throws {
            if !FileManager.default.fileExists(atPath: ruta.path) {
                guard FileManager.default.createFile(atPath: ruta.path, contents: nil, attributes: [.posixPermissions: 0o600])
                else { throw ErrorActualizacionBrida.descargaFallida }
            }
            archivo = try FileHandle(forWritingTo: ruta)
            (self.ruta, self.ficha, self.hechos, self.limite) = (ruta, ficha, hechos, limite)
        }

        func alTerminar(_ continuacion: CheckedContinuation<Int, any Error>) { self.continuacion = continuacion }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            guard let url = request.url, PoliticaURLActualizacion.admitida(url) else { return completionHandler(nil) }
            var siguiente = request
            for cabecera in ["Range", "If-Range"] {
                siguiente.setValue(task.originalRequest?.value(forHTTPHeaderField: cabecera), forHTTPHeaderField: cabecera)
            }
            completionHandler(siguiente)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
            do {
                try empezar(response)
                completionHandler(.allow)
            } catch {
                fallo = error
                completionHandler(.cancel)
            }
        }

        private func empezar(_ respuesta: URLResponse) throws {
            guard let http = respuesta as? HTTPURLResponse else { throw ErrorActualizacionBrida.respuestaInvalida }
            switch http.statusCode {
            case 206:
                guard hechos > 0, http.value(forHTTPHeaderField: "Content-Range")?.hasPrefix("bytes \(hechos)-") == true else {
                    borrar()
                    throw ErrorActualizacionBrida.descargaFallida
                }
            case 200:
                hechos = 0
                try archivo.truncate(atOffset: 0)
                try anotar(http)
            default:
                if http.statusCode == 416 { borrar() }
                throw ErrorActualizacionBrida.descargaFallida
            }
            try archivo.seek(toOffset: UInt64(hechos))
        }

        /// Solo una marca fuerte o la fecha del archivo permiten seguir después sin mezclar dos versiones.
        private func anotar(_ http: HTTPURLResponse) throws {
            let etiqueta = http.value(forHTTPHeaderField: "ETag").flatMap { $0.hasPrefix("\"") ? $0 : nil }
            guard let marca = etiqueta ?? http.value(forHTTPHeaderField: "Last-Modified") else {
                TemporalesActualizacion.borrar(ficha)
                return
            }
            try JSONEncoder().encode(Identidad(marca: marca)).write(to: ficha, options: .atomic)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            guard fallo == nil else { return }
            do {
                guard hechos + data.count <= limite else {
                    borrar()
                    throw ErrorActualizacionBrida.descargaFallida
                }
                try archivo.write(contentsOf: data)
                hechos += data.count
            } catch {
                fallo = Self.esFaltaDeSitio(error) ? ErrorActualizacionBrida.sinEspacio : error
                // Lo recibido no puede seguir ocupando un disco lleno.
                if fallo as? ErrorActualizacionBrida == .sinEspacio { borrar() }
                dataTask.cancel()
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
            bitacora.intentar("cerrar la descarga") { try archivo.close() }
            if let causa = fallo ?? error { continuacion?.resume(throwing: causa) } else { continuacion?.resume(returning: hechos) }
            continuacion = nil
        }

        private func borrar() {
            for resto in [ruta, ficha] { TemporalesActualizacion.borrar(resto) }
        }

        private static func esFaltaDeSitio(_ error: any Error) -> Bool {
            let error = error as NSError
            let origen = error.userInfo[NSUnderlyingErrorKey] as? NSError ?? error
            return error.code == NSFileWriteOutOfSpaceError
                || (origen.domain == NSPOSIXErrorDomain && [ENOSPC, EDQUOT].contains(Int32(origen.code)))
        }
    }
}
