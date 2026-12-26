// Uso: recolorear <entrada.png> <salida.png> <tono_grados> <saturacion_objetivo>
// Conserva la luminosidad HSL de cada píxel; cambia el tono y escala la saturación
// por objetivo / saturación del acento Brida (#0B6E77).
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let a = CommandLine.arguments
let entrada = URL(fileURLWithPath: a[1]), salida = URL(fileURLWithPath: a[2])
let tonoObjetivo = Double(a[3])! / 360, satObjetivo = Double(a[4])!
let satBrida = 0.830

func rgb2hsl(_ r: Double, _ g: Double, _ b: Double) -> (Double, Double, Double) {
    let mx = max(r, g, b), mn = min(r, g, b), l = (mx + mn) / 2
    guard mx != mn else { return (0, 0, l) }
    let d = mx - mn
    let s = l > 0.5 ? d / (2 - mx - mn) : d / (mx + mn)
    var h: Double
    if mx == r { h = (g - b) / d + (g < b ? 6 : 0) } else if mx == g { h = (b - r) / d + 2 } else { h = (r - g) / d + 4 }
    return (h / 6, s, l)
}
func hue(_ p: Double, _ q: Double, _ t0: Double) -> Double {
    var t = t0; if t < 0 { t += 1 }; if t > 1 { t -= 1 }
    if t < 1.0/6 { return p + (q - p) * 6 * t }
    if t < 0.5 { return q }
    if t < 2.0/3 { return p + (q - p) * (2.0/3 - t) * 6 }
    return p
}
func hsl2rgb(_ h: Double, _ s: Double, _ l: Double) -> (Double, Double, Double) {
    guard s > 0 else { return (l, l, l) }
    let q = l < 0.5 ? l * (1 + s) : l + s - l * s, p = 2 * l - q
    return (hue(p, q, h + 1.0/3), hue(p, q, h), hue(p, q, h - 1.0/3))
}

let fuente = CGImageSourceCreateWithURL(entrada as CFURL, nil)!
let img = CGImageSourceCreateImageAtIndex(fuente, 0, nil)!
let w = img.width, h = img.height
var px = [UInt8](repeating: 0, count: w * h * 4)
let cs = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: cs,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
for i in stride(from: 0, to: px.count, by: 4) {
    let al = Double(px[i + 3]) / 255; guard al > 0 else { continue }
    let (r, g, b) = (Double(px[i]) / 255 / al, Double(px[i + 1]) / 255 / al, Double(px[i + 2]) / 255 / al)
    let (_, s, l) = rgb2hsl(min(r, 1), min(g, 1), min(b, 1))
    let (nr, ng, nb) = hsl2rgb(tonoObjetivo, min(1, s * satObjetivo / satBrida), l)
    px[i] = UInt8(max(0, min(255, (nr * al * 255).rounded())))
    px[i + 1] = UInt8(max(0, min(255, (ng * al * 255).rounded())))
    px[i + 2] = UInt8(max(0, min(255, (nb * al * 255).rounded())))
}
let out = ctx.makeImage()!
let dest = CGImageDestinationCreateWithURL(salida as CFURL, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(dest, out, nil)
CGImageDestinationFinalize(dest)
