import AppKit
import CoreGraphics
import CoreImage
import Foundation
@testable import BarraBrida

@MainActor
final class SalidaFalsa: SalidaPortapapeles {
    var copiados: [String] = []
    var acepta = true

    @discardableResult
    func copiar(_ texto: String) -> Bool {
        if acepta { copiados.append(texto) }
        return acepta
    }
}

@MainActor
final class SelectorFalso: SelectorZona {
    var instrucciones: [String] = []
    private(set) var cancelaciones = 0
    private var pendiente: (@MainActor (CGRect?) -> Void)?

    var hayPendiente: Bool { pendiente != nil }

    func elegir(instruccion: String, alTerminar: @escaping @MainActor (CGRect?) -> Void) {
        instrucciones.append(instruccion)
        pendiente = alTerminar
    }

    func cancelar() {
        cancelaciones += 1
        pendiente = nil
    }

    func responder(_ rect: CGRect?) {
        let aviso = pendiente
        pendiente = nil
        aviso?(rect)
    }
}

@MainActor
final class CapturadorFalso: CapturadorZona {
    struct Fallo: Error {}
    var imagen: CGImage?
    var falla = false
    var rectangulos: [CGRect] = []

    func capturar(_ rect: CGRect) async throws -> CGImage {
        rectangulos.append(rect)
        if falla { throw Fallo() }
        guard let imagen else { throw Fallo() }
        return imagen
    }
}

@MainActor
final class CapturadorLento: CapturadorZona {
    var rectangulos: [CGRect] = []
    private var espera: CheckedContinuation<CGImage, Error>?

    var enMarcha: Bool { espera != nil }

    func capturar(_ rect: CGRect) async throws -> CGImage {
        rectangulos.append(rect)
        return try await withCheckedThrowingContinuation { continuacion in
            espera = continuacion
        }
    }

    func soltar(_ imagen: CGImage) {
        let continuacion = espera
        espera = nil
        continuacion?.resume(returning: imagen)
    }
}

@MainActor
final class MuestreadorFalso: MuestreadorColor {
    var pedidos = 0
    private var pendiente: (@MainActor (NSColor?) -> Void)?

    var hayPendiente: Bool { pendiente != nil }

    func muestrear(_ alTerminar: @escaping @MainActor (NSColor?) -> Void) {
        pedidos += 1
        pendiente = alTerminar
    }

    func responder(_ color: NSColor?) {
        let aviso = pendiente
        pendiente = nil
        aviso?(color)
    }
}

extension ColorBarra {
    /// Con sus tres canales de 0 a 255.
    static func de8(_ rojo: UInt8, _ verde: UInt8, _ azul: UInt8) -> ColorBarra {
        ColorBarra(rojo: Double(rojo) / 255, verde: Double(verde) / 255, azul: Double(azul) / 255)
    }
}

/// Cuántas veces se ha abierto el panel solo.
@MainActor
final class MuestrasDePrueba { var veces = 0 }

/// Apunta con qué argumento se ha cerrado el panel.
@MainActor
final class CierresDePrueba {
    var valores: [Bool] = []

    var acciones: AccionesUtilidades {
        AccionesUtilidades(cerrar: { [weak self] pegando in self?.valores.append(pegando) })
    }
}

/// Imágenes sintéticas en memoria: así Vision se prueba de verdad sin tocar la pantalla ni el ratón.
@MainActor
enum ImagenesDePrueba {
    static func texto(_ lineas: [String], tamano: CGSize = CGSize(width: 1100, height: 260)) -> CGImage? {
        let ancho = Int(tamano.width), alto = Int(tamano.height)
        guard let mapa = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: ancho, pixelsHigh: alto, bitsPerSample: 8,
                                          samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                          bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        guard let contexto = NSGraphicsContext(bitmapImageRep: mapa) else {
            NSGraphicsContext.restoreGraphicsState()
            return nil
        }
        NSGraphicsContext.current = contexto
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: ancho, height: alto).fill()
        let fuente = NSFont(name: "PingFang SC", size: 40) ?? NSFont.systemFont(ofSize: 40)
        let atributos: [NSAttributedString.Key: Any] = [.font: fuente, .foregroundColor: NSColor.black]
        let paso = (fuente.ascender - fuente.descender) * 1.5
        for (indice, linea) in lineas.enumerated() {
            let y = CGFloat(alto) - 50 - paso * CGFloat(indice + 1)
            (linea as NSString).draw(at: NSPoint(x: 40, y: y), withAttributes: atributos)
        }
        NSGraphicsContext.restoreGraphicsState()
        return mapa.cgImage
    }

    static func liso(tamano: CGSize = CGSize(width: 320, height: 200), color: NSColor = .white) -> CGImage? {
        let ancho = Int(tamano.width), alto = Int(tamano.height)
        guard let mapa = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: ancho, pixelsHigh: alto, bitsPerSample: 8,
                                          samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                          bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        guard let contexto = NSGraphicsContext(bitmapImageRep: mapa) else {
            NSGraphicsContext.restoreGraphicsState()
            return nil
        }
        NSGraphicsContext.current = contexto
        color.setFill()
        NSRect(x: 0, y: 0, width: ancho, height: alto).fill()
        NSGraphicsContext.restoreGraphicsState()
        return mapa.cgImage
    }

    /// Un QR ampliado sobre blanco, con margen, como se ve en una pantalla.
    static func qr(_ contenido: String, lado: CGFloat = 320) -> CGImage? {
        guard let filtro = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filtro.setValue(Data(contenido.utf8), forKey: "inputMessage")
        filtro.setValue("M", forKey: "inputCorrectionLevel")
        guard let codigo = filtro.outputImage else { return nil }
        let ladoCodigo = max(codigo.extent.width, codigo.extent.height)
        let margen: CGFloat = 24
        let escala = max(1, floor((lado - margen * 2) / ladoCodigo))
        let ampliado = codigo.transformed(by: CGAffineTransform(scaleX: escala, y: escala)).samplingNearest()
        let lienzo = CIImage(color: CIColor.white).cropped(to: CGRect(x: 0, y: 0, width: lado, height: lado))
        let x = (lado - ampliado.extent.width) / 2
        let y = (lado - ampliado.extent.height) / 2
        let colocado = ampliado.transformed(by: CGAffineTransform(translationX: x, y: y))
        let compuesto = colocado.composited(over: lienzo)
        return CIContext().createCGImage(compuesto, from: compuesto.extent)
    }
}
