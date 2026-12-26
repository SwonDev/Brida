//
//  ActualizacionGitHub/DescargaAcotada.swift — descarga por bloques
//
//  Escribe la respuesta en el archivo que indica quien llama: la rechaza por la
//  cabecera antes de aceptar el cuerpo y la corta en cuanto supera el tope. No usa
//  `download(for:)`: ante un corte o un fallo de transporte deja en el temporal del
//  sistema un `CFNetworkDownload_*.tmp` cuya ruta no llega a quien podría borrarlo.
//

import Darwin
import Foundation

/// El estado mutable solo se toca desde la cola serie de delegado de su sesión.
nonisolated final class DescargaAcotada: DelegadoMismoOrigen, URLSessionDataDelegate, @unchecked Sendable {
    private let archivo: FileHandle
    private let maximo: Int
    private let exacto: Bool
    private let fin: AsyncStream<Result<Void, any Error>>.Continuation
    private var recibidos = 0
    private var rechazo: (any Error)?

    private init(base: URL, archivo: FileHandle, maximo: Int, exacto: Bool,
                 fin: AsyncStream<Result<Void, any Error>>.Continuation) {
        self.archivo = archivo
        self.maximo = maximo
        self.exacto = exacto
        self.fin = fin
        super.init(base: base)
    }

    /// Crea `destino` (que no puede existir) con permisos 0600 y deja en él el cuerpo.
    /// Quien llama borra el archivo si esto falla.
    static func recibir(_ peticion: URLRequest, base: URL, en destino: URL, maximo: Int,
                        exacto: Bool, configuracion: URLSessionConfiguration) async throws {
        let descriptor = open(destino.path, O_WRONLY | O_CREAT | O_EXCL, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else { throw ErrorActualizacionBrida.descargaFallida }
        let archivo = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        let (finales, fin) = AsyncStream.makeStream(of: Result<Void, any Error>.self)
        let delegado = DescargaAcotada(base: base, archivo: archivo, maximo: maximo,
                                       exacto: exacto, fin: fin)
        let sesion = URLSession(configuration: configuracion, delegate: delegado, delegateQueue: nil)
        defer { sesion.invalidateAndCancel() }
        sesion.dataTask(with: peticion).resume()
        // Si se cancela la tarea de Swift, la secuencia termina sin resultado.
        var resultado: Result<Void, any Error>?
        for await final in finales { resultado = final }
        guard let resultado else { throw CancellationError() }
        try resultado.get()
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                    didReceive response: URLResponse,
                    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        rechazo = motivoDeRechazo(response)
        completionHandler(rechazo == nil ? .allow : .cancel)
    }

    private func motivoDeRechazo(_ respuesta: URLResponse) -> (any Error)? {
        guard let http = respuesta as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let url = http.url, PoliticaURLActualizacion.destinoPermitido(url, base: base)
        else { return ErrorActualizacionBrida.descargaFallida }
        // -1 si no se declara; entonces manda el tope durante la transferencia.
        let declarado = http.expectedContentLength
        if declarado >= 0, declarado > Int64(maximo) || (exacto && declarado != Int64(maximo)) {
            return ErrorManifiestoRelease.tamanoNoCoincide
        }
        return nil
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard rechazo == nil else { return }
        recibidos += data.count
        do {
            guard recibidos <= maximo else { throw ErrorManifiestoRelease.tamanoNoCoincide }
            try archivo.write(contentsOf: data)
        } catch {
            rechazo = error
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        if let rechazo {
            fin.yield(.failure(rechazo))
        } else if error != nil {
            fin.yield(.failure(ErrorActualizacionBrida.descargaFallida))
        } else if exacto, recibidos != maximo {
            fin.yield(.failure(ErrorManifiestoRelease.tamanoNoCoincide))
        } else {
            fin.yield(.success(()))
        }
        fin.finish()
    }
}
