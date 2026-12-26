//
//  ActualizacionGitHub/ProveedorAppcastGitHub.swift — appcast de GitHub
//
//  Lee el appcast firmado de GitHub Releases. Sesión efímera sin caché ni cookies,
//  invalidada al destruirla; redirecciones solo a HTTPS 443 o a la lista cerrada de
//  la CDN de GitHub; manifiesto ≤ 64 KiB y artefactos que solo llegan al destino con
//  el tamaño y la huella firmados, por movimiento atómico.
//

import Foundation

nonisolated final class ProveedorAppcastGitHub: ProveedorManifiestoRelease, @unchecked Sendable {
    let urlAppcast: URL
    private var base: URL { urlAppcast.deletingLastPathComponent() }
    private let sesion: URLSession
    /// Segundos sin recibir datos tras los que se abandona la lectura del appcast.
    private let plazoLectura: TimeInterval

    init(urlAppcast: URL, plazoLectura: TimeInterval = 20) {
        self.urlAppcast = urlAppcast
        self.plazoLectura = plazoLectura
        self.sesion = URLSession(configuration: Self.configuracion(plazo: 120),
                                 delegate: DelegadoMismoOrigen(base: urlAppcast.deletingLastPathComponent()),
                                 delegateQueue: nil)
    }

    deinit { sesion.finishTasksAndInvalidate() }

    static func configuracion(plazo: Int) -> URLSessionConfiguration {
        let configuracion = URLSessionConfiguration.ephemeral
        configuracion.urlCache = nil
        configuracion.httpCookieStorage = nil
        configuracion.httpShouldSetCookies = false
        configuracion.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuracion.timeoutIntervalForResource = TimeInterval(plazo)
        return configuracion
    }

    /// Plazo total coherente con el tamaño: 2 MB/s como mínimo, entre 60 y 3600 s.
    static func plazo(para maximo: Int) -> Int {
        min(3600, max(60, Int(ceil(Double(maximo) / (2 * 1024 * 1024)))))
    }

    func leerManifiesto() async throws -> Data {
        try await datosAcotados(urlAppcast, maximo: ManifiestoRelease.tope)
    }

    /// Falla cerrado: una huella sin verificar no puede convertirse en
    /// `ReleaseBrida`. El flujo debe verificar el manifiesto con `verificar(_:…)`.
    func ultimoRelease(_ configuracion: ConfiguracionActualizacionBrida) async throws -> ReleaseBrida {
        throw ErrorActualizacionBrida.sinVerificacion
    }

    func datos(_ url: URL) async throws -> Data {
        try await datosAcotados(url, maximo: ManifiestoRelease.tope)
    }

    func descargar(_ url: URL, a destino: URL) async throws {
        try await descargarAcotado(url, a: destino, maximo: Self.topeGenerico,
                                   exacto: false, sha256: nil)
    }

    /// El artefacto tiene que pertenecer al manifiesto ya verificado: ni el nombre,
    /// ni el tamaño ni la huella salen de fuera de esa atadura.
    func descargarArtefacto(_ nombre: String, a destino: URL,
                            en verificado: ManifiestoVerificado) async throws {
        guard let artefacto = verificado.manifiesto.artefactos.first(where: { $0.nombre == nombre }),
              VerificadorManifiestoRelease.nombrePermitido(artefacto.nombre) else {
            throw ErrorActualizacionBrida.destinoNoAdmitido
        }
        try await descargarAcotado(base.appendingPathComponent(artefacto.nombre), a: destino,
                                   maximo: artefacto.tamano, exacto: true, sha256: artefacto.sha256)
    }

    /// `@concurrent`: si leyera en el actor de quien llama, una interfaz ocupada agotaría el plazo de lectura.
    @concurrent
    private func datosAcotados(_ url: URL, maximo: Int) async throws -> Data {
        do {
            var peticion = try peticionPara(url)
            peticion.timeoutInterval = plazoLectura
            let (flujo, respuesta) = try await sesion.bytes(for: peticion)
            try exigirExito(respuesta)
            // Un origen que anuncia más de lo admitido se rechaza sin leer el cuerpo.
            if respuesta.expectedContentLength > Int64(maximo) {
                throw ErrorManifiestoRelease.tamanoNoCoincide
            }
            var datos = Data()
            for try await byte in flujo {
                datos.append(byte)
                if datos.count > maximo { throw ErrorManifiestoRelease.tamanoNoCoincide }
            }
            return datos
        } catch let error as ErrorManifiestoRelease { throw error }
        catch let error as ErrorActualizacionBrida { throw error }
        catch {
            // Cancelar no es un fallo de descarga: se propaga como tal.
            try Task.checkCancellation()
            throw ErrorActualizacionBrida.descargaFallida
        }
    }

    /// Recibe en un hermano del destino y solo lo publica, por movimiento atómico, con
    /// el tamaño admitido y la huella esperada; en cualquier error el hermano se borra
    /// y el destino queda como estaba. Fuera del actor de quien llama: la huella recorre el archivo entero.
    @concurrent
    private func descargarAcotado(_ url: URL, a destino: URL, maximo: Int, exacto: Bool,
                                  sha256: String?) async throws {
        do {
            var peticion = try peticionPara(url)
            peticion.timeoutInterval = 900
            // Sin compresión de transporte, `Content-Length` es el tamaño del archivo.
            peticion.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
            let gestor = FileManager.default
            try gestor.createDirectory(at: destino.deletingLastPathComponent(),
                                       withIntermediateDirectories: true)
            let hermano = TemporalesActualizacion.hermano(de: destino)
            defer { unlink(hermano.path) }
            try await DescargaAcotada.recibir(
                peticion, base: base, en: hermano, maximo: maximo, exacto: exacto,
                configuracion: Self.configuracion(plazo: Self.plazo(para: maximo)))
            if let sha256, try VerificadorReleaseBrida.huella(archivo: hermano) != sha256.lowercased() {
                throw ErrorManifiestoRelease.huellaNoCoincide
            }
            if gestor.fileExists(atPath: destino.path) {
                _ = try gestor.replaceItemAt(destino, withItemAt: hermano,
                                             backupItemName: nil, options: [])
            } else {
                try gestor.moveItem(at: hermano, to: destino)
            }
        } catch let error as ErrorManifiestoRelease { throw error }
        catch let error as ErrorActualizacionBrida { throw error }
        catch {
            // Cancelar no es un fallo de descarga: se propaga como tal.
            try Task.checkCancellation()
            throw ErrorActualizacionBrida.descargaFallida
        }
    }

    private func peticionPara(_ url: URL) throws -> URLRequest {
        guard PoliticaURLActualizacion.destinoPermitido(url, base: base)
        else { throw ErrorActualizacionBrida.destinoNoAdmitido }
        var peticion = URLRequest(url: url)
        // Genérico: el nombre del proyecto no viaja en las consultas externas.
        peticion.setValue("cliente-actualizaciones", forHTTPHeaderField: "User-Agent")
        return peticion
    }

    private func exigirExito(_ respuesta: URLResponse) throws {
        guard let http = respuesta as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let url = http.url, PoliticaURLActualizacion.destinoPermitido(url, base: base)
        else { throw ErrorActualizacionBrida.descargaFallida }
    }

    static let topeGenerico = 8 * 1024 * 1024 * 1024
}
