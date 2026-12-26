//
//  ArteIconoEstilo.swift — el icono del Dock de cada tema completo, dibujado con sus propios valores
//
//  El fondo es el dibujo animado del tema, quieto, y encima va el símbolo de Brida con su material. Sale en un
//  cuadrado a sangre: la forma de icono de macOS la pone `IconoDock.conForma`.
//

import AppKit
import GestorModelosCore
import Metal

enum ArteIconoEstilo {
    private static let lado = 512

    /// Los temas de papel se reconocen en claro; los demás, en oscuro.
    private static func enOscuro(_ tema: TemaBrida) -> Bool {
        switch tema {
        case .rotativa, .cuaderno, .hormigon, .tinta, .sintonia, .carta, .cielo, .cartucho, .azulejo, .papiroflexia: false
        default: true
        }
    }

    static func imagen(_ tema: TemaBrida) -> NSImage? {
        let oscuro = enOscuro(tema)
        let ficha = tema.ficha
        let paleta = ficha.paletas[oscuro: oscuro]
        guard let dispositivo = MTLCreateSystemDefaultDevice(), let url = ShaderBrida.urlBiblioteca,
              let generador = GeneradorFotogramas(dispositivo: dispositivo, biblioteca: url),
              let mapa = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: lado, pixelsHigh: lado, bitsPerSample: 8, samplesPerPixel: 4,
                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let contexto = NSGraphicsContext(bitmapImageRep: mapa) else { return nil }
        // El fondo va más marcado que en la ventana: aquí no hay texto encima.
        let base = barraOFondo(paleta), tono = base.mezclado(con: paleta.acento, peso: oscuro ? 0.34 : 0.26)
        func vector(_ c: ColorTema) -> SIMD4<Float> { SIMD4(Float(c.rojo), Float(c.verde), Float(c.azul), 1) }
        guard let fondo = generador.imagen(ancho: lado, alto: lado, dibujo: ficha.dibujo, oscuro: oscuro,
                                           base: vector(base), tono: vector(tono), fase: 0.4, puntosPorPixel: 0.62),
              let svg = MarcaBrida.simbolo()
        else { return nil }
        let marco = NSRect(x: 0, y: 0, width: lado, height: lado)
        // El mismo hueco que en el icono de la marca: siete décimas del ancho.
        let ancho = marco.width * 0.7, alto = ancho * svg.size.height / svg.size.width
        let sitio = NSRect(x: marco.midX - ancho / 2, y: marco.midY - alto / 2, width: ancho, height: alto)
        let tinta = ficha.panel == .bloque ? ColorTema(0xFFD400) : paleta.acento

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = contexto
        contexto.cgContext.draw(fondo, in: marco)
        let macizo = tenido(svg, Paleta.nsColor(tinta.hex), sitio.size)
        switch ficha.panel {
        case .bloque, .escalon:
            tenido(svg, Paleta.nsColor(0x141413), sitio.size).draw(in: sitio.offsetBy(dx: 16, dy: -16))
            macizo.draw(in: sitio)
        case .regla, .tinta, .garabato, .caja, .cenefa:
            macizo.draw(in: sitio)
        case .cristal, .relieve, .laca, .suave, .pliegue:
            NSGraphicsContext.saveGraphicsState()
            let sombra = NSShadow()
            sombra.shadowColor = NSColor.black.withAlphaComponent(oscuro ? 0.55 : 0.3)
            sombra.shadowOffset = NSSize(width: 0, height: -12)
            sombra.shadowBlurRadius = 22
            sombra.set()
            macizo.draw(in: sitio)
            NSGraphicsContext.restoreGraphicsState()
            tenido(svg, degradado: [NSColor.white.withAlphaComponent(0.42), .white.withAlphaComponent(0)], sitio.size)
                .draw(in: sitio)
        }
        NSGraphicsContext.restoreGraphicsState()
        let imagen = NSImage(size: marco.size)
        imagen.addRepresentation(mapa)
        return imagen
    }

    private static func barraOFondo(_ p: PaletaTema) -> ColorTema { p.barra?.fondo ?? p.fondo }

    private static func tenido(_ forma: NSImage, _ color: NSColor, _ tamano: NSSize) -> NSImage {
        tenido(forma, degradado: [color, color], tamano)
    }

    private static func tenido(_ forma: NSImage, degradado: [NSColor], _ tamano: NSSize) -> NSImage {
        NSImage(size: tamano, flipped: false) { marco in
            forma.draw(in: marco)
            NSGraphicsContext.current?.compositingOperation = .sourceIn
            NSGradient(colors: degradado)?.draw(in: marco, angle: -90)
            return true
        }
    }
}
