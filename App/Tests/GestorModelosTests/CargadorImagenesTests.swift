//
//  CargadorImagenesTests — política de hosts, límites, cookies, cachés y
//  cancelación del cargador de imágenes. Sin red: un URLProtocol falso responde
//  a todo.
//

import CoreGraphics
import Foundation
@testable import GestorModelosCore
import ImageIO
import Synchronization
import Testing
import UniformTypeIdentifiers

/// Respuestas falsas por URL; registra cada petición que llega.
nonisolated final class ProtocoloFalso: URLProtocol, @unchecked Sendable {
    struct Respuesta: Sendable {
        var estado = 200
        var cabeceras: [String: String] = ["Content-Type": "image/png"]
        var cuerpo = Data()
        var redirigirA: URL?
        var retraso: Duration = .zero
        var esperarCancelacion = false
    }

    static let respuestas = Mutex<[String: Respuesta]>([:])
    static let recibidas = Mutex<[URLRequest]>([])
    static let detenidas = Mutex(0)

    static func reiniciar() {
        respuestas.withLock { $0 = [:] }
        recibidas.withLock { $0 = [] }
        detenidas.withLock { $0 = 0 }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.recibidas.withLock { $0.append(request) }
        guard let url = request.url,
              let respuesta = Self.respuestas.withLock({ $0[url.absoluteString] }) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
            return
        }
        if respuesta.esperarCancelacion { return }
        let enviar: @Sendable () -> Void = { [self] in
            if let destino = respuesta.redirigirA {
                let http = HTTPURLResponse(url: url, statusCode: 301, httpVersion: "HTTP/1.1",
                                           headerFields: ["Location": destino.absoluteString])!
                client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: destino), redirectResponse: http)
                client?.urlProtocolDidFinishLoading(self)
                return
            }
            let http = HTTPURLResponse(url: url, statusCode: respuesta.estado, httpVersion: "HTTP/1.1",
                                       headerFields: respuesta.cabeceras)!
            client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: respuesta.cuerpo)
            client?.urlProtocolDidFinishLoading(self)
        }
        if respuesta.retraso == .zero {
            enviar()
        } else {
            let segundos = Double(respuesta.retraso.components.seconds)
                + Double(respuesta.retraso.components.attoseconds) / 1e18
            DispatchQueue.global().asyncAfter(deadline: .now() + segundos) { enviar() }
        }
    }

    override func stopLoading() { Self.detenidas.withLock { $0 += 1 } }
}

nonisolated enum ImagenPrueba {
    /// PNG real de `ancho`×`alto` de un solo color.
    static func png(ancho: Int = 64, alto: Int = 48) -> Data {
        let contexto = CGContext(data: nil, width: ancho, height: alto, bitsPerComponent: 8, bytesPerRow: 0,
                                 space: CGColorSpaceCreateDeviceRGB(),
                                 bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        contexto.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.6, alpha: 1))
        contexto.fill(CGRect(x: 0, y: 0, width: ancho, height: alto))
        let datos = NSMutableData()
        let destino = CGImageDestinationCreateWithData(datos, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destino, contexto.makeImage()!, nil)
        CGImageDestinationFinalize(destino)
        return datos as Data
    }

    /// PNG gris de un solo tono: 48 Mpx que comprimen a pocos KB (tope de píxeles).
    static func pngGris(ancho: Int, alto: Int) -> Data {
        let contexto = CGContext(data: nil, width: ancho, height: alto, bitsPerComponent: 8, bytesPerRow: 0,
                                 space: CGColorSpaceCreateDeviceGray(),
                                 bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        contexto.setFillColor(gray: 0.5, alpha: 1)
        contexto.fill(CGRect(x: 0, y: 0, width: ancho, height: alto))
        let datos = NSMutableData()
        let destino = CGImageDestinationCreateWithData(datos, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destino, contexto.makeImage()!, nil)
        CGImageDestinationFinalize(destino)
        return datos as Data
    }
}

nonisolated final class PuertaEnumeracionCache: @unchecked Sendable {
    let liberar = DispatchSemaphore(value: 0)
    private let inicio = Mutex(false)
    private let fin = Mutex(false)

    func sincronizar(_ directorio: URL) {
        inicio.withLock { $0 = true }
        liberar.wait()
        fin.withLock { $0 = true }
    }

    func esperaInicio() async -> Bool {
        await esperarConPlazo(cada: .milliseconds(10)) { inicio.withLock { $0 } }
    }

    func esperaFin() async -> Bool {
        await esperarConPlazo(cada: .milliseconds(10)) { fin.withLock { $0 } }
    }
}

@Suite("Cargador de imágenes", .serialized, .estadoDePruebaPropio)
struct CargadorImagenesTests {
    private let base = "https://image.civitai.com/a/width=450/"

    private func cargador(disco: CacheDiscoImagenes? = nil, memoria: Int = 64 << 20) -> CargadorImagenes {
        let configuracion = URLSessionConfiguration.ephemeral
        configuracion.protocolClasses = [ProtocoloFalso.self]
        return CargadorImagenes(configuracion: configuracion, disco: disco, limiteMemoria: memoria)
    }

    @Test("La política admite Civitai y avatares HF; blobs-b2 solo como redirección")
    func politica() throws {
        let validas = ["https://image.civitai.com/x.jpeg", "https://imagecache.civitai.com/x.jpeg",
                       "https://IMAGE.civitai.com:443/x.jpeg", "https://cdn-avatars.huggingface.co/a.png"]
        for texto in validas { #expect(PoliticaImagenes.permiteInicial(try #require(URL(string: texto))), "\(texto)") }
        let invalidas = ["http://image.civitai.com/x.jpeg", "https://civitai.com/x.jpeg",
                         "https://image.civitai.com.evil.io/x.jpeg", "https://evil.io/image.civitai.com",
                         "https://u:p@image.civitai.com/x.jpeg", "https://image.civitai.com:8443/x.jpeg",
                         "https://cdn-avatars.huggingface.co.evil.io/a.png",
                         "https://blobs-b2.civitai.com/x.jpeg", "file:///etc/passwd"]
        for texto in invalidas { #expect(!PoliticaImagenes.permiteInicial(try #require(URL(string: texto))), "\(texto)") }
        #expect(PoliticaImagenes.permiteRedireccion(try #require(URL(string: "https://blobs-b2.civitai.com/f/x.jpg"))))
        #expect(!PoliticaImagenes.permiteRedireccion(try #require(URL(string: "https://evil.io/x.jpg"))))
        #expect(PoliticaImagenes.url("javascript:alert(1)") == nil)
    }

    @Test("Un host fuera de la lista se rechaza sin hacer ninguna petición")
    func hostRechazado() async throws {
        ProtocoloFalso.reiniciar()
        let url = try #require(URL(string: "https://evil.io/x.png"))
        await #expect(throws: ErrorImagen.hostNoPermitido) { _ = try await cargador().imagen(url, maxPixel: 100) }
        #expect(ProtocoloFalso.recibidas.withLock { $0.isEmpty })
    }

    @Test("Sigue la redirección del CDN a blobs-b2, decodifica reducido y no envía cookies")
    func redireccionPermitida() async throws {
        ProtocoloFalso.reiniciar()
        let origen = try #require(URL(string: base + "ok.png"))
        let destino = try #require(URL(string: "https://blobs-b2.civitai.com/file/ok.png"))
        ProtocoloFalso.respuestas.withLock {
            $0[origen.absoluteString] = .init(redirigirA: destino)
            $0[destino.absoluteString] = .init(cabeceras: ["Content-Type": "image/png", "Set-Cookie": "a=b"],
                                               cuerpo: ImagenPrueba.png(ancho: 640, alto: 480))
        }
        let imagen = try await cargador().imagen(origen, maxPixel: 128)
        #expect(max(imagen.width, imagen.height) == 128)
        let peticiones = ProtocoloFalso.recibidas.withLock { $0 }
        #expect(peticiones.count == 2)
        #expect(peticiones.allSatisfy { $0.value(forHTTPHeaderField: "Cookie") == nil })
        #expect(peticiones.allSatisfy { !$0.httpShouldHandleCookies })
    }

    @Test("Una redirección fuera de la lista se corta")
    func redireccionRechazada() async throws {
        ProtocoloFalso.reiniciar()
        let origen = try #require(URL(string: base + "malo.png"))
        let destino = try #require(URL(string: "https://evil.io/robado.png"))
        ProtocoloFalso.respuestas.withLock {
            $0[origen.absoluteString] = .init(redirigirA: destino)
            $0[destino.absoluteString] = .init(cuerpo: ImagenPrueba.png())
        }
        await #expect(throws: ErrorImagen.redireccionNoPermitida) {
            _ = try await cargador().imagen(origen, maxPixel: 100)
        }
        #expect(!ProtocoloFalso.recibidas.withLock { $0 }.contains { $0.url == destino })
    }

    @Test("Más de 2 MB se corta al llegar aunque no haya Content-Length; lo que no es imagen se rechaza")
    func limites() async throws {
        ProtocoloFalso.reiniciar()
        let grande = try #require(URL(string: base + "grande.png"))
        let texto = try #require(URL(string: base + "texto.png"))
        ProtocoloFalso.respuestas.withLock {
            $0[grande.absoluteString] = .init(cuerpo: Data(count: PoliticaImagenes.maxBytes + 1))
            $0[texto.absoluteString] = .init(cabeceras: ["Content-Type": "text/html"], cuerpo: Data("<b>".utf8))
        }
        let c = cargador()
        await #expect(throws: ErrorImagen.demasiadoGrande) { _ = try await c.imagen(grande, maxPixel: 100) }
        await #expect(throws: ErrorImagen.noEsImagen) { _ = try await c.imagen(texto, maxPixel: 100) }
    }

    @Test("Más de 40 Mpx se rechaza antes de decodificar")
    func pixeles() async throws {
        await #expect(throws: ErrorImagen.demasiadosPixeles) {
            _ = try await CargadorImagenes.decodificar(ImagenPrueba.pngGris(ancho: 8000, alto: 6000), maxPixel: 450)
        }
        let imagen = try await CargadorImagenes.decodificar(ImagenPrueba.png(ancho: 900, alto: 600), maxPixel: 450)
        #expect(imagen.width == 450 && imagen.height == 300)
    }

    @Test("Dos vistas que piden lo mismo comparten un solo vuelo; la segunda vez sale de memoria")
    func deduplicacion() async throws {
        ProtocoloFalso.reiniciar()
        let url = try #require(URL(string: base + "dedup.png"))
        ProtocoloFalso.respuestas.withLock {
            $0[url.absoluteString] = .init(cuerpo: ImagenPrueba.png(), retraso: .milliseconds(150))
        }
        let c = cargador()
        async let a = c.imagen(url, maxPixel: 100)
        async let b = c.imagen(url, maxPixel: 90)
        _ = try await (a, b)
        _ = try await c.imagen(url, maxPixel: 100)
        #expect(ProtocoloFalso.recibidas.withLock { $0.count } == 1)
        #expect(await c.vuelosActivos == 0)
    }

    @Test("Si la vista desaparece, el vuelo se cancela")
    func cancelacion() async throws {
        ProtocoloFalso.reiniciar()
        let url = try #require(URL(string: base + "lento.png"))
        ProtocoloFalso.respuestas.withLock {
            $0[url.absoluteString] = .init(cuerpo: ImagenPrueba.png(), esperarCancelacion: true)
        }
        let c = cargador()
        let tarea = Task { try await c.imagen(url, maxPixel: 100) }
        // La respuesta no llega hasta que se cancele: el vuelo sigue activo aunque
        // el turno tarde en volver al hilo principal.
        #expect(await esperarConPlazo(cada: .milliseconds(25)) { await c.vuelosActivos == 1 })
        tarea.cancel()
        #expect(await esperarConPlazo(cada: .milliseconds(25)) { await c.vuelosActivos == 0 })
        #expect(await esperarConPlazo(cada: .milliseconds(25)) {
            ProtocoloFalso.detenidas.withLock { $0 } >= 1
        })
        #expect(await c.costeMemoria == 0)
    }

    @Test("La caché en memoria no pasa de su límite tras 2.000 imágenes")
    func limiteMemoria() {
        var cache = CacheLRU<Int, Int>(limite: 64 << 20)
        for i in 0..<2000 { cache.guardar(i, coste: 90_000 + (i % 7) * 1000, para: i) }
        #expect(cache.costeTotal <= 64 << 20)
        #expect(cache.valor(1999) == 1999)
        #expect(cache.valor(0) == nil)
    }

    @Test("La caché de disco no pasa de su límite tras 2.000 imágenes y aprovecha lo guardado")
    func limiteDisco() async throws {
        let carpeta = URL(fileURLWithPath: rutaReal(NSTemporaryDirectory()), isDirectory: true)
            .appendingPathComponent("brida-cache-\(UUID().uuidString)", isDirectory: true)
        let directorio = carpeta.appendingPathComponent("cache/miniaturas", isDirectory: true)
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let disco = CacheDiscoImagenes(directorio: directorio, limite: 512 * 1024) { true }
        // Esta prueba mide el LRU, así que prepara el índice antes de llenar la caché.
        _ = await disco.bytesTotales
        let bloque = Data(count: 1024)
        for i in 0..<2000 {
            await disco.guardar(bloque, para: try #require(URL(string: base + "\(i).png")))
        }
        #expect(await disco.bytesTotales <= 512 * 1024)
        let enDisco = try FileManager.default.contentsOfDirectory(atPath: directorio.path).count
        #expect(enDisco * 1024 <= 512 * 1024)
        #expect(await disco.leer(try #require(URL(string: base + "1999.png"))) != nil)
        #expect(await disco.leer(try #require(URL(string: base + "0.png"))) == nil)

        // Una imagen guardada en disco no vuelve a la red.
        ProtocoloFalso.reiniciar()
        let url = try #require(URL(string: base + "disco.png"))
        await disco.guardar(ImagenPrueba.png(), para: url)
        _ = try await cargador(disco: disco).imagen(url, maxPixel: 64)
        #expect(ProtocoloFalso.recibidas.withLock { $0.isEmpty })
    }

    @Test("La descarga y decodificación no esperan a enumerar el índice de disco")
    func imagenDuranteIndiceDisco() async throws {
        ProtocoloFalso.reiniciar()
        let url = try #require(URL(string: base + "indice-bloqueado.png"))
        ProtocoloFalso.respuestas.withLock { $0[url.absoluteString] = .init(cuerpo: ImagenPrueba.png()) }

        let carpeta = URL(fileURLWithPath: rutaReal(NSTemporaryDirectory()), isDirectory: true)
            .appendingPathComponent("brida-cache-indice-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let puerta = PuertaEnumeracionCache()
        let disco = CacheDiscoImagenes(
            directorio: carpeta.appendingPathComponent("cache/miniaturas", isDirectory: true),
            limite: 1 << 20,
            disponible: { true },
            sincronizar: { directorio in puerta.sincronizar(directorio) }
        )
        let carga = Task { try await cargador(disco: disco).imagen(url, maxPixel: 128) }

        #expect(await puerta.esperaInicio(), "debe iniciar la preparación del índice")
        let terminoAntesDeLiberar = await withTaskGroup(of: Bool.self) { grupo in
            grupo.addTask { (try? await carga.value.width) != nil }
            grupo.addTask {
                try? await Task.sleep(for: .seconds(120))
                return false
            }
            let primero = await grupo.next() ?? false
            puerta.liberar.signal()
            grupo.cancelAll()
            return primero
        }
        #expect(await puerta.esperaFin(), "la enumeración de prueba debe poder continuar")
        let imagen = try await carga.value
        #expect(imagen.width == 64)
        #expect(terminoAntesDeLiberar, "la imagen debe llegar mientras la caché termina su índice")
    }

    @Test("Una miniatura ya guardada se lee mientras se termina de indexar el disco")
    func aciertoDiscoDuranteIndice() async throws {
        let url = try #require(URL(string: base + "miniatura-caliente.png"))
        let carpeta = URL(fileURLWithPath: rutaReal(NSTemporaryDirectory()), isDirectory: true)
            .appendingPathComponent("brida-cache-hit-indice-\(UUID().uuidString)", isDirectory: true)
        let directorio = carpeta.appendingPathComponent("cache/miniaturas", isDirectory: true)
        try FileManager.default.createDirectory(at: directorio, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let datos = ImagenPrueba.png()
        try datos.write(to: directorio.appendingPathComponent(CacheDiscoImagenes.nombre(url)))

        let puerta = PuertaEnumeracionCache()
        let disco = CacheDiscoImagenes(
            directorio: directorio,
            limite: 1 << 20,
            disponible: { true },
            sincronizar: { carpeta in puerta.sincronizar(carpeta) }
        )
        let lectura = Task { await disco.leer(url) }
        #expect(await puerta.esperaInicio(), "debe comenzar la indexación")
        let guardada = await lectura.value
        puerta.liberar.signal()
        #expect(await puerta.esperaFin())
        #expect(guardada == datos, "el índice frío no debe convertir una miniatura persistida en un fallo de caché")
    }

    @Test("Una carpeta /Volumes sin volumen montado no se usa: nunca se escribe en el disco interno")
    func sinVolumen() async throws {
        let falso = FileManager.default.temporaryDirectory
            .appendingPathComponent("DiscoTrabajo-falso-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: falso.appendingPathComponent("AI"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: falso) }
        #expect(CacheDiscoImagenes.directorioAlmacenamiento(volumen: falso.path) == nil)
        #expect(CacheDiscoImagenes.directorioAlmacenamiento(volumen: "/no/existe") == nil)

        // Si deja de estar disponible, la caché no crea nada.
        let destino = falso.appendingPathComponent("AI/cache/brida-miniaturas")
        let disco = CacheDiscoImagenes(directorio: destino, limite: 1 << 20) { false }
        await disco.guardar(Data(count: 10), para: try #require(URL(string: "https://image.civitai.com/x")))
        #expect(!FileManager.default.fileExists(atPath: falso.appendingPathComponent("AI/cache").path))
    }

    @Test("La caché de imagen de una ranura permanece dentro de su almacén y no usa el disco interno")
    func cacheDeImagenesDeRanuraAislada() {
        let almacen = FileManager.default.temporaryDirectory
            .appendingPathComponent("brida-perf-ranura", isDirectory: true)
        let esperado = almacen.appendingPathComponent("cache/brida-miniaturas", isDirectory: true)
        #expect(CacheDiscoImagenes.directorioDeAlmacen(almacen) == esperado)
        #expect(CacheDiscoImagenes.paraAlmacen(almacen) == nil)
    }
}

// Misma suite serializada: comparten el URLProtocol falso.
extension CargadorImagenesTests {
    @Test("Cancelar una vista no cancela el vuelo que otra vista sigue esperando")
    func soloLaPropia() async throws {
        ProtocoloFalso.reiniciar()
        let url = try #require(URL(string: "https://image.civitai.com/a/width=450/compartida.png"))
        ProtocoloFalso.respuestas.withLock {
            $0[url.absoluteString] = .init(cuerpo: ImagenPrueba.png(), retraso: .milliseconds(400))
        }
        let c = cargador()
        let primera = Task { try await c.imagen(url, maxPixel: 100) }
        let segunda = Task { try await c.imagen(url, maxPixel: 100) }
        let compartido = await esperarConPlazo(cada: .milliseconds(5), plazo: .seconds(10)) {
            await c.interesadosActivos == 2
        }
        #expect(compartido, "las dos vistas deben esperar el mismo vuelo antes de cancelar")
        primera.cancel()
        let imagen = try await segunda.value
        #expect(imagen.width > 0)
        #expect(ProtocoloFalso.recibidas.withLock { $0.count } == 1)
    }

    @Test("El vídeo usa la misma política: host, tipo y tope de tamaño")
    func video() async throws {
        ProtocoloFalso.reiniciar()
        let url = try #require(URL(string: "https://image.civitai.com/a/transcode=true,width=450/v.mp4"))
        let falso = try #require(URL(string: "https://image.civitai.com/a/transcode=true,width=450/html.mp4"))
        ProtocoloFalso.respuestas.withLock {
            $0[url.absoluteString] = .init(cabeceras: ["Content-Type": "video/mp4"], cuerpo: Data(count: 4096))
            $0[falso.absoluteString] = .init(cabeceras: ["Content-Type": "text/html"], cuerpo: Data("x".utf8))
        }
        let c = cargador()
        #expect(try await c.datosVideo(url).count == 4096)
        await #expect(throws: ErrorImagen.noEsImagen) { _ = try await c.datosVideo(falso) }
        await #expect(throws: ErrorImagen.hostNoPermitido) {
            _ = try await c.datosVideo(try #require(URL(string: "https://evil.io/v.mp4")))
        }
    }
}
