//
//  ImagenBarra.swift — el icono de la barra: glifo, memoria frente al techo y estado
//
//  Se dibuja con color propio, sin ser plantilla, para llevar el punto de estado:
//  el glifo y la cifra se tiñen según la apariencia de la barra y el punto usa el
//  color del estado de `DESIGN.md`. La barra lo redibuja al cambiar de apariencia
//  y en cada lectura de estado.
//

import AppKit

public enum ImagenBarra {
    public static func iconoEstado(indicador: IndicadorMemoriaBarra, descarga: Bool,
                                   tono: TonoEstadoBarra, esOscuro: Bool) -> NSImage {
        let colorTexto = colorGlifo(esOscuro: esOscuro)
        let fuente = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        let atributos: [NSAttributedString.Key: Any] = [
            .font: fuente, .foregroundColor: colorTexto,
        ]
        let texto = indicador.textoIcono
        let anchoTexto = (texto as NSString?)?.size(withAttributes: atributos).width ?? 0
        let ladoGlifo: CGFloat = 15
        let ladoDescarga: CGFloat = 9
        let ladoPunto: CGFloat = 6
        let ancho = 2 + ladoGlifo
            + (texto == nil ? 0 : 4 + anchoTexto)
            + (descarga ? 4 + ladoDescarga : 0)
            + 4 + ladoPunto
        let alto: CGFloat = 18
        let imagen = NSImage(size: NSSize(width: ancho, height: alto), flipped: false) { _ in
            // El trazo mide hacia abajo y este lienzo, hacia arriba: se voltea y se centra en el alto de la barra.
            let glifo = RutaSVGBarra.path(IconoBarra.glifo.trazos, lado: ladoGlifo)
                .applying(CGAffineTransform(translationX: 1, y: (alto + ladoGlifo) / 2).scaledBy(x: 1, y: -1))
            colorTexto.setFill()
            NSBezierPath(cgPath: glifo.cgPath).fill()
            var x = 2 + ladoGlifo
            if let texto {
                let altoTexto = (texto as NSString).size(withAttributes: atributos).height
                (texto as NSString).draw(
                    at: NSPoint(x: x + 4, y: (alto - altoTexto) / 2 + 0.5),
                    withAttributes: atributos
                )
                x += 4 + anchoTexto
            }
            if descarga {
                let flecha = RutaSVGBarra.path(IconoBarra.descarga.trazos, lado: ladoDescarga)
                let transformada = flecha.applying(
                    CGAffineTransform(translationX: x + 4, y: (alto - ladoDescarga) / 2)
                )
                colorTexto.setFill()
                NSBezierPath(cgPath: transformada.cgPath).fill()
                x += 4 + ladoDescarga
            }
            let punto = NSBezierPath(ovalIn: NSRect(x: x + 4, y: (alto - ladoPunto) / 2,
                                                   width: ladoPunto, height: ladoPunto))
            colorEstado(tono: tono, esOscuro: esOscuro).setFill()
            punto.fill()
            return true
        }
        imagen.isTemplate = false
        imagen.accessibilityDescription = indicador.descripcionAccesible
        return imagen
    }

    /// El glifo y la cifra se leen según la apariencia: tinta sobre la barra clara,
    /// casi blanca sobre la barra oscura (los tokens `texto` de `DESIGN.md`).
    static func colorGlifo(esOscuro: Bool) -> NSColor {
        let valor = esOscuro ? 0xFAFAFA : 0x161616
        return NSColor(srgbRed: CGFloat((valor >> 16) & 0xFF) / 255,
                       green: CGFloat((valor >> 8) & 0xFF) / 255,
                       blue: CGFloat(valor & 0xFF) / 255, alpha: 1)
    }

    /// El punto de estado usa los tokens de estado de `DESIGN.md`, con su par
    /// claro y oscuro. Siempre acompaña a texto o cifra, nunca es la única señal.
    static func colorEstado(tono: TonoEstadoBarra, esOscuro: Bool) -> NSColor {
        func hex(_ claro: UInt32, _ oscuro: UInt32) -> NSColor {
            let valor = esOscuro ? oscuro : claro
            return NSColor(srgbRed: CGFloat((valor >> 16) & 0xFF) / 255,
                           green: CGFloat((valor >> 8) & 0xFF) / 255,
                           blue: CGFloat(valor & 0xFF) / 255, alpha: 1)
        }
        switch tono {
        case .activo: return hex(0x187539, 0x6EE7A0)
        case .trabajando: return hex(0x9A5B00, 0xFFB454)
        case .error: return hex(0xB3261E, 0xFF9B95)
        case .desconocido: return hex(0x595959, 0xA1A1A6)
        }
    }
}