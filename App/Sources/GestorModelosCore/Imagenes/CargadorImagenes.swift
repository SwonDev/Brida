//
//  CargadorImagenes.swift — único cargador de imágenes de Brida
//
//  URLSession efímera, sin cookies ni caché HTTP. Solo hosts de
//  `PoliticaImagenes`, también tras cada redirección. Máximo 2 MiB por
//  imagen (se corta mientras llega) y 40 Mpx antes de decodificar. Se
//  decodifica reducido con ImageIO al tamaño pedido. Los vuelos iguales se
//  comparten y se cancelan cuando nadie los espera.
//

import CoreGraphics
import Foundation
import ImageIO
import Synchronization

public actor CargadorImagenes {
    public static let compartido = CargadorImagenes()

    public struct Pedido: Hashable, Sendable {
        public let url: URL
        public let maxPixel: Int
    }

    private struct Vuelo {
        let ficha: UInt64
        let tarea: Task<CGImage, Error>
        var interesados: Int
    }

    private var memoria: CacheLRU<Pedido, CGImage>
    private let disco: CacheDiscoImagenes?
    private let sesion: URLSession
    private var vuelos: [Pedido: Vuelo] = [:]
    private var siguienteFicha: UInt64 = 0

    /// - Parameters:
    ///   - configuracion: base de la sesión (las pruebas registran un `URLProtocol`).
    ///   - disco: caché de disco; por defecto la biblioteca o ninguna si no está montado.
    public init(
        configuracion: URLSessionConfiguration = .ephemeral,
        disco: CacheDiscoImagenes? = CacheDiscoImagenes.porOmision(),
        limiteMemoria: Int = 64 * 1024 * 1024
    ) {
        let c = configuracion
        c.httpCookieStorage = nil
        c.httpShouldSetCookies = false
        c.httpCookieAcceptPolicy = .never
        c.urlCache = nil
        c.urlCredentialStorage = nil
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.timeoutIntervalForRequest = 20
        c.timeoutIntervalForResource = 40
        // Se probó a subir de 6 a 12 conexiones por host. El p95 de las
        // miniaturas frías mejoraba, pero la mediana empeoraba en la misma
        // sesión (A/B en `mediciones/ab-conexiones.log`), así que se conserva el
        // valor de la base, sin ganchos de medida en el código de entrega.
        c.httpMaximumConnectionsPerHost = 6
        c.waitsForConnectivity = false
        sesion = URLSession(configuration: c)
        self.disco = disco
        memoria = CacheLRU(limite: limiteMemoria)
    }

    /// Lado máximo redondeado a 64 px: mismos pedidos comparten caché.
    public static func cubeta(_ maxPixel: Int) -> Int {
        let acotado = min(max(maxPixel, 64), 4096)
        return (acotado + 63) / 64 * 64
    }

    public var costeMemoria: Int { memoria.costeTotal }
    public var vuelosActivos: Int { vuelos.count }
    /// Cuántas vistas esperan los vuelos en curso.
    var interesadosActivos: Int { vuelos.values.reduce(0) { $0 + $1.interesados } }

    /// Imagen decodificada como máximo a `maxPixel` en su lado mayor. `maxBytes`
    /// permite exigir un tope propio (p. ej. 150 KB por miniatura de galería); por
    /// defecto se aplica el general de 2 MiB.
    public func imagen(_ url: URL, maxPixel: Int,
                       maxBytes: Int = PoliticaImagenes.maxBytes,
                       seccion: String = "") async throws -> CGImage {
        guard PoliticaImagenes.permiteInicial(url) else { throw ErrorImagen.hostNoPermitido }
        let inicio = Date()
        let pedido = Pedido(url: url, maxPixel: Self.cubeta(maxPixel))
        if let guardada = memoria.valor(pedido) {
            MedicionArranque.registrar(
                "miniatura-memoria", seccion: seccion, origen: "memoria",
                duracionMs: MedicionArranque.milisegundos(desde: inicio))
            return guardada
        }
        let tarea: Task<CGImage, Error>
        if var vuelo = vuelos[pedido] {
            vuelo.interesados += 1
            vuelos[pedido] = vuelo
            tarea = vuelo.tarea
        } else {
            siguienteFicha += 1
            let ficha = siguienteFicha
            tarea = Task {
                try await self.producir(pedido, ficha: ficha, maxBytes: maxBytes, seccion: seccion)
            }
            vuelos[pedido] = Vuelo(ficha: ficha, tarea: tarea, interesados: 1)
        }
        return try await withTaskCancellationHandler {
            try await tarea.value
        } onCancel: {
            Task { await self.abandonar(pedido) }
        }
    }

    public func vaciarMemoria() { memoria.vaciar() }

    /// Caché de miniaturas en disco que usa este cargador (la del panel de Caché la mide y la purga).
    public nonisolated var discoMiniaturas: CacheDiscoImagenes? { disco }

    private func abandonar(_ pedido: Pedido) {
        guard var vuelo = vuelos[pedido] else { return }
        vuelo.interesados -= 1
        if vuelo.interesados <= 0 {
            vuelo.tarea.cancel()
            vuelos[pedido] = nil
        } else {
            vuelos[pedido] = vuelo
        }
    }

    private func producir(_ pedido: Pedido, ficha: UInt64,
                          maxBytes: Int = PoliticaImagenes.maxBytes,
                          seccion: String = "") async throws -> CGImage {
        defer { if vuelos[pedido]?.ficha == ficha { vuelos[pedido] = nil } }
        let datos: Data
        let inicioDisco = Date()
        let enDisco = await disco?.leer(pedido.url)
        if let enDisco {
            datos = enDisco
            MedicionArranque.registrar(
                "miniatura-disco", seccion: seccion, origen: "disco",
                duracionMs: MedicionArranque.milisegundos(desde: inicioDisco))
        } else {
            let inicioRed = Date()
            datos = try await Self.descargar(pedido.url, sesion: sesion, maxBytes: maxBytes)
            MedicionArranque.registrar(
                "miniatura-red", seccion: seccion, origen: "red",
                duracionMs: MedicionArranque.milisegundos(desde: inicioRed))
            try Task.checkCancellation()
            await disco?.guardar(datos, para: pedido.url)
        }
        // El tope se aplica también a lo que ya estaba en disco: una miniatura
        // cacheada por encima del límite tampoco se sirve.
        if datos.count > maxBytes { throw ErrorImagen.demasiadoGrande }
        try Task.checkCancellation()
        let inicioDecodificacion = Date()
        let imagen = try await Self.decodificar(datos, maxPixel: pedido.maxPixel)
        MedicionArranque.registrar(
            "miniatura-decode", seccion: seccion, origen: "decode",
            duracionMs: MedicionArranque.milisegundos(desde: inicioDecodificacion))
        memoria.guardar(imagen, coste: imagen.bytesPerRow * imagen.height, para: pedido)
        return imagen
    }

    /// Bytes de un vídeo de muestra (mp4 de 450 px), con la misma política de
    /// hosts y redirecciones. No se guarda en disco: vive lo que viva el reproductor.
    public func datosVideo(_ url: URL) async throws -> Data {
        guard PoliticaImagenes.permiteInicial(url) else { throw ErrorImagen.hostNoPermitido }
        return try await Self.descargar(url, sesion: sesion, tipo: "video/", maxBytes: PoliticaImagenes.maxBytesVideo)
    }

    // MARK: - Red

    @concurrent
    static func descargar(
        _ url: URL, sesion: URLSession, tipo: String = "image/", maxBytes: Int = PoliticaImagenes.maxBytes
    ) async throws -> Data {
        var peticion = URLRequest(url: url)
        peticion.httpShouldHandleCookies = false
        peticion.setValue(tipo == "image/" ? "image/webp,image/jpeg,image/png,image/*;q=0.8" : "\(tipo)*",
                          forHTTPHeaderField: "Accept")
        let delegado = DelegadoRedirecciones()
        let (bytes, respuesta): (URLSession.AsyncBytes, URLResponse)
        do {
            (bytes, respuesta) = try await sesion.bytes(for: peticion, delegate: delegado)
        } catch {
            // Una redirección rechazada puede llegar como error de la sesión.
            if delegado.rechazada { throw ErrorImagen.redireccionNoPermitida }
            throw error
        }
        guard let http = respuesta as? HTTPURLResponse else { throw ErrorImagen.respuesta(0) }
        if (300..<400).contains(http.statusCode) || delegado.rechazada {
            throw ErrorImagen.redireccionNoPermitida
        }
        guard let final = http.url, PoliticaImagenes.permiteRedireccion(final) else {
            throw ErrorImagen.redireccionNoPermitida
        }
        guard http.statusCode == 200 else { throw ErrorImagen.respuesta(http.statusCode) }
        if let recibido = http.mimeType?.lowercased(), !recibido.hasPrefix(tipo) {
            throw ErrorImagen.noEsImagen
        }
        if http.expectedContentLength > Int64(maxBytes) { throw ErrorImagen.demasiadoGrande }
        var datos = Data()
        datos.reserveCapacity(Int(min(max(http.expectedContentLength, 0), Int64(maxBytes))))
        for try await byte in bytes {
            datos.append(byte)
            if datos.count > maxBytes { throw ErrorImagen.demasiadoGrande }
        }
        // Solo host, bytes y hora; la URL con consulta nunca se guarda.
        RegistroPrivacidad.compartido.registrar(host: http.url?.host, bytes: datos.count)
        return datos
    }

    // MARK: - Decodificación

    /// Ancho × alto ≤ 40 Mpx; un desbordamiento de la multiplicación también se rechaza.
    public static func dentroDelTope(ancho: Int, alto: Int) -> Bool {
        guard ancho > 0, alto > 0 else { return false }
        let (pixeles, desborda) = ancho.multipliedReportingOverflow(by: alto)
        return !desborda && pixeles <= PoliticaImagenes.maxPixeles
    }

    /// Lee las dimensiones antes de decodificar y crea una miniatura con ImageIO.
    @concurrent
    public static func decodificar(_ datos: Data, maxPixel: Int) async throws -> CGImage {
        let opcionesFuente = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let fuente = CGImageSourceCreateWithData(datos as CFData, opcionesFuente),
              CGImageSourceGetCount(fuente) > 0 else { throw ErrorImagen.ilegible }
        let propiedades = CGImageSourceCopyPropertiesAtIndex(fuente, 0, nil) as? [CFString: Any]
        guard let ancho = propiedades?[kCGImagePropertyPixelWidth] as? Int,
              let alto = propiedades?[kCGImagePropertyPixelHeight] as? Int, ancho > 0, alto > 0
        else { throw ErrorImagen.ilegible }
        guard Self.dentroDelTope(ancho: ancho, alto: alto) else { throw ErrorImagen.demasiadosPixeles }
        let opciones = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: min(max(maxPixel, 1), max(ancho, alto)),
        ] as CFDictionary
        guard let imagen = CGImageSourceCreateThumbnailAtIndex(fuente, 0, opciones) else {
            throw ErrorImagen.ilegible
        }
        return imagen
    }
}

/// Solo deja seguir redirecciones https a hosts de la lista y como mucho tres.
final class DelegadoRedirecciones: NSObject, URLSessionTaskDelegate, Sendable {
    private let estado = Mutex((saltos: 0, rechazada: false))

    var rechazada: Bool { estado.withLock { $0.rechazada } }

    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        let permitida = estado.withLock { valor -> Bool in
            valor.saltos += 1
            let ok = valor.saltos <= PoliticaImagenes.maxRedirecciones
                && request.url.map(PoliticaImagenes.permiteRedireccion) == true
            if !ok { valor.rechazada = true }
            return ok
        }
        guard permitida else { completionHandler(nil); return }
        var siguiente = request
        siguiente.httpShouldHandleCookies = false
        siguiente.setValue(nil, forHTTPHeaderField: "Cookie")
        siguiente.setValue(nil, forHTTPHeaderField: "Authorization")
        completionHandler(siguiente)
    }
}
