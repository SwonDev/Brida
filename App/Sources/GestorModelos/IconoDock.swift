//
//  IconoDock.swift — color del icono del Dock en vivo
//
//  Aquí solo se toca `NSApp.applicationIconImage`, que dura lo que la app abierta.
//  El del Finder, que es también el del Dock con la app cerrada, lo pone
//  `IconoFinder`. Para que una variante de color salga de fábrica se reempaqueta con
//  `empaquetar.sh ICONO=<tema>`, que copia `marca/icono-final/variantes/<tema>/
//  Brida-<tema>.icns`, escribe `BridaIconoVariante` en Info.plist y vuelve a firmar.
//  El símbolo de la barra de menús no cambia.
//

import AppKit
import GestorModelosCore

enum IconoDock {
    /// Fundido cruzado: 5 pasos en 300 ms (el límite son 400 ms). Se dispara
    /// solo al elegir otra variante en Ajustes; con Reducir movimiento, cambio
    /// seco.
    static let pasos = 5
    static let duracion: Double = 0.3

    /// `--icono=<id>` (capturas): vale solo para esta ejecución.
    static var argumento: BaseEstilo? {
        ArgumentosCaptura.valor("icono").flatMap { BaseEstilo(rawValue: $0.lowercased()) }
    }

    /// Variante con la que se empaquetó el .app (`BridaIconoVariante`); Brida si no consta.
    static var empaquetada: BaseEstilo {
        (Bundle.main.object(forInfoDictionaryKey: "BridaIconoVariante") as? String)
            .flatMap(BaseEstilo.init(rawValue:)) ?? .brida
    }

    /// Lo que se ve en el Dock: el icono del estilo o uno de la colección.
    enum Elegido: Hashable, Sendable {
        case estilo(BaseEstilo)
        case coleccion(String)
    }

    /// Nombre del PNG de 512 px de cada variante, en recursos o en `marca/`.
    static func nombreArchivo(_ tema: BaseEstilo) -> String { "Brida-\(tema.rawValue)-512.png" }

    private static var cache: [BaseEstilo: NSImage] = [:]
    private static var cacheColeccion: [String: NSImage] = [:]

    /// Variante a 512 px; se lee una vez y se reutiliza.
    static func imagen(_ tema: BaseEstilo) -> NSImage? {
        if let guardada = cache[tema] { return guardada }
        let imagen = cargar(tema)
        cache[tema] = imagen
        return imagen
    }

    private static func cargar(_ tema: BaseEstilo) -> NSImage? {
        // Vidrio es el estilo de fábrica: lleva el icono de la marca. «Brida» tiene uno por acento; los demás, el suyo.
        if tema.tema == .vidrio { return cargar(.brida) }
        if tema.tema != .brida { return ArteIconoEstilo.imagen(tema.tema).map(conForma) }
        let nombre = nombreArchivo(tema)
        if let url = Bundle.main.url(forResource: nombre, withExtension: nil, subdirectory: "IconosDock")
            ?? RecursosBrida.url(nombre), let imagen = NSImage(contentsOf: url) {
            return conForma(imagen)
        }
#if DEBUG
        // Sin empaquetar (swift run): la variante del repositorio. En la app sería la ruta del Mac que la compiló.
        let raiz = #filePath.split(separator: "/", omittingEmptySubsequences: false).dropLast(4).joined(separator: "/")
        return NSImage(contentsOfFile: raiz + "/marca/icono-final/variantes/\(tema.rawValue)/\(nombre)").map(conForma)
#else
        return nil
#endif
    }

    /// Icono de la colección a 512 px, con la forma de macOS; se lee una vez y se reutiliza.
    static func imagen(_ icono: IconoColeccion) -> NSImage? {
        let clave = "\(icono.carpeta?.path ?? "-")|\(icono.id)"
        if let guardada = cacheColeccion[clave] { return guardada }
        guard let url = icono.urlImagen(), let arte = NSImage(contentsOf: url) else { return nil }
        let imagen = conForma(arte)
        for url in icono.urlsMiniaturas() {
            guard let miniatura = NSImageRep(contentsOf: url) else { continue }
            miniatura.size = NSSize(width: miniatura.pixelsWide, height: miniatura.pixelsHigh)
            imagen.addRepresentation(miniatura)
        }
        cacheColeccion[clave] = imagen
        return imagen
    }

    /// Las variantes son arte cuadrado a sangre. macOS recorta el icono del bundle,
    /// pero no `applicationIconImage`, así que aquí se aplica la retícula de icono de
    /// macOS: contenido de 824/1024 centrado, esquinas de 185/1024 y sombra suave.
    static func conForma(_ arte: NSImage) -> NSImage {
        let lado = 512
        guard let mapa = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: lado, pixelsHigh: lado, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0), let contexto = NSGraphicsContext(bitmapImageRep: mapa)
        else { return arte }
        let escala = CGFloat(lado) / 1024
        let marco = NSRect(x: 100 * escala, y: 100 * escala, width: 824 * escala, height: 824 * escala)
        let forma = NSBezierPath(roundedRect: marco, xRadius: 185 * escala, yRadius: 185 * escala)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = contexto
        let sombra = NSShadow()
        sombra.shadowColor = NSColor.black.withAlphaComponent(0.3)
        sombra.shadowOffset = NSSize(width: 0, height: -10 * escala)
        sombra.shadowBlurRadius = 20 * escala
        NSGraphicsContext.saveGraphicsState()
        sombra.set()
        NSColor.black.setFill()
        forma.fill()
        NSGraphicsContext.restoreGraphicsState()
        forma.addClip()
        arte.draw(in: marco)
        NSGraphicsContext.restoreGraphicsState()
        let resultado = NSImage(size: NSSize(width: lado, height: lado))
        resultado.addRepresentation(mapa)
        return resultado
    }

    private static var mostrada: Elegido?
    /// Fundido en curso (visible para las pruebas).
    private(set) static var tarea: Task<Void, Never>?

    /// Cambia el icono del Dock sin relanzar. Si la variante pedida es la del
    /// bundle, devuelve el icono del bundle (`nil`) en vez de una copia.
    static func aplicar(_ tema: BaseEstilo, animar: Bool = true) {
        aplicar(.estilo(tema), animar: animar)
    }

    /// Cambia el icono del Dock por el del estilo o por uno de la colección,
    /// con el mismo fundido cruzado de siempre.
    static func aplicar(_ elegido: Elegido, animar: Bool = true, coleccion: ColeccionIconos = .compartida) {
        guard let app = NSApp else { return }
        let finder = IconoFinder.compartido
        let llevabaPropio = finder.puesto
        if elegido != mostrada || (animar && finder.rechazado) {
            finder.aplicar(elegido, coleccion: coleccion, aPeticion: animar)
        }
        guard elegido != mostrada else { return }
        let enPaquete = Bundle.main.bundleURL.pathExtension == "app"
        let destino: NSImage
        let restaurarBundle: Bool
        switch elegido {
        case .estilo(let tema):
            restaurarBundle = enPaquete && (tema == empaquetada || (tema.tema == .vidrio && empaquetada == .brida))
            guard let imagen = restaurarBundle && !llevabaPropio
                ? NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath) : imagen(tema) else { return }
            destino = imagen
        case .coleccion(let id):
            guard let icono = coleccion.icono(id), let imagen = imagen(icono) else { return }
            destino = imagen
            restaurarBundle = enPaquete && id == ColeccionIconos.deFabrica && empaquetada == .brida
        }
        tarea?.cancel()
        let origen = app.applicationIconImage
        mostrada = elegido
        let reducir = MovimientoActivo.reducirAhora
        // Sin imagen propia, la app abierta enseña el icono de su archivo: antes hay que haberle quitado el elegido.
        let esperaFinder = restaurarBundle && llevabaPropio
        guard (animar && !reducir) || esperaFinder, let origen else {
            app.applicationIconImage = restaurarBundle ? nil : destino
            return
        }
        let fotogramas = animar && !reducir
            ? (1..<pasos).map { mezcla(origen, destino, fraccion: CGFloat($0) / CGFloat(pasos)) } : []
        tarea = Task { @MainActor in
            for fotograma in fotogramas {
                app.applicationIconImage = fotograma
                try? await Task.sleep(for: .seconds(duracion / Double(pasos)))
                if Task.isCancelled { return }
            }
            if esperaFinder {
                app.applicationIconImage = destino
                await finder.tarea?.value
                if Task.isCancelled { return }
            }
            app.applicationIconImage = restaurarBundle ? nil : destino
        }
    }

    /// Fotograma intermedio a 512 px: el destino encima del origen con opacidad `fraccion`.
    /// Se compone ya en un mapa de bits para no redibujar en cada paso del Dock.
    static func mezcla(_ origen: NSImage, _ destino: NSImage, fraccion: CGFloat) -> NSImage {
        let lado = 512
        let resultado = NSImage(size: NSSize(width: lado, height: lado))
        guard let mapa = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: lado, pixelsHigh: lado, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0), let contexto = NSGraphicsContext(bitmapImageRep: mapa)
        else { return destino }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = contexto
        let rect = NSRect(x: 0, y: 0, width: lado, height: lado)
        origen.draw(in: rect)
        destino.draw(in: rect, from: .zero, operation: .sourceOver, fraction: fraccion)
        NSGraphicsContext.restoreGraphicsState()
        resultado.addRepresentation(mapa)
        return resultado
    }
}
