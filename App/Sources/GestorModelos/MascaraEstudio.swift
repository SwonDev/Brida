//
//  MascaraEstudio.swift — máscara de repintado: trazos, goma, inversión e historial
//
//  La máscara es una lista ordenada de operaciones y se dibuja siempre con el mismo cálculo, en pantalla
//  y en el PNG: lo que se ve es lo que se exporta, y las mismas operaciones dan siempre el mismo archivo.
//  El blanco es lo que se repinta; el gris de un borde difuminado, lo que se mezcla. Si se parte de una
//  máscara ya guardada, las operaciones van encima de ella.
//

import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import Synchronization
import UniformTypeIdentifiers

/// Punto en coordenadas normalizadas de la imagen, con el origen arriba a la izquierda.
nonisolated struct PuntoMascara: Equatable, Sendable {
    var x: Double
    var y: Double
}

/// Una pasada de pincel o de goma, de pulsar a soltar.
nonisolated struct TrazoMascara: Equatable, Sendable {
    var puntos: [PuntoMascara]
    /// Radio respecto al lado corto de la imagen.
    let radio: Double
    /// Parte del radio que se difumina hacia fuera: 0 es un borde nítido y 1, difuminado desde el centro.
    let difuminado: Double
    let borra: Bool
}

nonisolated enum OperacionMascara: Equatable, Sendable {
    case trazo(TrazoMascara)
    case invertir
    case limpiar
}

/// La máscara guardada de la que se parte: la de una receta o la del borrador.
nonisolated final class PartidaMascara: Equatable, Sendable {
    static let ladoMuestra = 640

    let ruta: String
    private let muestraLeida = Mutex<CGImage?>(nil)

    init(ruta: String) { self.ruta = ruta }

    static func == (una: PartidaMascara, otra: PartidaMascara) -> Bool { una.ruta == otra.ruta }

    /// Reducida para la pantalla. Se lee una vez; conviene pedirla antes fuera del hilo principal.
    var muestra: CGImage? {
        if let leida = muestraLeida.withLock({ $0 }) { return leida }
        let leida = GaleriaGeneraciones.miniatura(URL(fileURLWithPath: ruta), lado: Self.ladoMuestra)
        muestraLeida.withLock { $0 = leida }
        return leida
    }

    func completa() throws -> CGImage {
        guard let fuente = CGImageSourceCreateWithURL(URL(fileURLWithPath: ruta) as CFURL, nil),
              let imagen = CGImageSourceCreateImageAtIndex(fuente, 0, nil) else { throw EntradaEstudioError.sinImagen }
        return imagen
    }
}

nonisolated struct MascaraEstudio: Equatable, Sendable {
    static let limiteHistorial = 50
    static let rangoRadio = 0.005...0.5
    static let rangoDifuminado = 0.0...1.0

    private(set) var partida: PartidaMascara?
    private(set) var operaciones: [OperacionMascara] = []
    private(set) var rehacibles: [OperacionMascara] = []
    private(set) var trazoAbierto: TrazoMascara?
    /// Nada en blanco: no hay zona que repintar.
    private(set) var estaVacia: Bool
    private var deshacibles = 0

    var radioPincel: Double = 0.06
    var difuminado: Double = 0
    var borrando = false

    init(base: String? = nil) {
        partida = base.map(PartidaMascara.init)
        estaVacia = base == nil
    }

    var base: String? { partida?.ruta }
    /// La máscara de partida sigue debajo de lo pintado.
    var seVeLaBase: Bool { partida != nil && !operaciones.contains(.limpiar) }
    var puedeDeshacer: Bool { trazoAbierto != nil || deshacibles > 0 }
    var puedeRehacer: Bool { trazoAbierto == nil && !rehacibles.isEmpty }

    /// Pasadas que cuentan en el dibujo actual.
    var trazos: Int {
        let desde = operaciones.lastIndex(of: .limpiar).map { $0 + 1 } ?? 0
        return operaciones[desde...].count { if case .trazo = $0 { true } else { false } } + (trazoAbierto == nil ? 0 : 1)
    }

    // MARK: Pintar

    /// Añade un punto a la pasada en curso, o la empieza.
    mutating func pintar(x: Double, y: Double) {
        let punto = PuntoMascara(x: min(1, max(0, x)), y: min(1, max(0, y)))
        if var trazo = trazoAbierto {
            // Un puntero quieto no añade puntos: el segmento entre dos ya cubre lo que hay en medio.
            guard let ultimo = trazo.puntos.last,
                  hypot(punto.x - ultimo.x, punto.y - ultimo.y) >= trazo.radio / 12 else { return }
            trazo.puntos.append(punto)
            trazoAbierto = trazo
        } else {
            trazoAbierto = TrazoMascara(puntos: [punto], radio: Self.rangoRadio.acotar(radioPincel),
                                        difuminado: Self.rangoDifuminado.acotar(difuminado), borra: borrando)
        }
        if !borrando { estaVacia = false }
    }

    /// Cierra la pasada: es un solo paso para deshacer.
    mutating func terminarTrazo() {
        guard let trazo = trazoAbierto else { return }
        trazoAbierto = nil
        registrar(.trazo(trazo))
    }

    mutating func invertir() {
        terminarTrazo()
        registrar(.invertir)
    }

    mutating func limpiar() {
        terminarTrazo()
        guard !operaciones.isEmpty || partida != nil, operaciones.last != .limpiar else { return }
        registrar(.limpiar)
    }

    /// Empieza de cero, sin historial, y conserva el pincel elegido.
    mutating func reiniciar() {
        var nueva = MascaraEstudio()
        nueva.radioPincel = radioPincel
        nueva.difuminado = difuminado
        nueva.borrando = borrando
        self = nueva
    }

    // MARK: Historial

    mutating func deshacer() {
        terminarTrazo()
        guard deshacibles > 0, let ultima = operaciones.popLast() else { return }
        deshacibles -= 1
        rehacibles.append(ultima)
        recalcularVacia()
    }

    mutating func rehacer() {
        guard puedeRehacer, let siguiente = rehacibles.popLast() else { return }
        operaciones.append(siguiente)
        deshacibles += 1
        recalcularVacia()
    }

    private mutating func registrar(_ operacion: OperacionMascara) {
        operaciones.append(operacion)
        rehacibles = []
        deshacibles = min(Self.limiteHistorial, deshacibles + 1)
        // Lo anterior a un «Limpiar» que ya no se puede deshacer no vuelve a verse.
        let firmes = operaciones.count - deshacibles
        if let limpieza = operaciones[..<firmes].lastIndex(of: .limpiar) {
            operaciones.removeFirst(limpieza + 1)
            partida = nil
        }
        switch operacion {
        case .limpiar: estaVacia = true
        case let .trazo(trazo) where !trazo.borra: estaVacia = false
        default: recalcularVacia()
        }
    }

    private mutating func recalcularVacia() {
        estaVacia = !LienzoMascara(mascara: self, ancho: 192, alto: 192).tieneBlanco
    }

    // MARK: PNG

    /// Todo lo que decide el dibujo, también la pasada que aún no se ha soltado.
    var operacionesConTrazoAbierto: [OperacionMascara] {
        operaciones + (trazoAbierto.map { [.trazo($0)] } ?? [])
    }

    /// PNG en escala de grises: las mismas operaciones dan siempre los mismos bytes.
    func png(ancho: Int, alto: Int) throws -> Data {
        guard ancho > 0, alto > 0 else { throw EntradaEstudioError.medidaInvalida }
        var lienzo = LienzoMascara(ancho: ancho, alto: alto)
        if seVeLaBase, let partida { try lienzo.cubrir(con: partida.completa()) }
        for operacion in operacionesConTrazoAbierto {
            try Task.checkCancellation()
            lienzo.aplicar(operacion)
        }
        guard let imagen = lienzo.imagen() else { throw EntradaEstudioError.sinImagen }
        let datos = NSMutableData()
        guard let destino = CGImageDestinationCreateWithData(datos, UTType.png.identifier as CFString, 1, nil) else {
            throw EntradaEstudioError.sinDestino
        }
        CGImageDestinationAddImage(destino, imagen, nil)
        guard CGImageDestinationFinalize(destino) else { throw EntradaEstudioError.sinDestino }
        return datos as Data
    }

    /// Guarda la máscara bajo `carpeta`. El nombre sale del contenido: guardar otra vez lo mismo no deja
    /// otro archivo.
    func guardar(medida: CGSize, en carpeta: URL) throws -> URL {
        let datos = try png(ancho: Int(medida.width), alto: Int(medida.height))
        let huella = SHA256.hash(data: datos).prefix(16).map { String(format: "%02x", $0) }.joined()
        let destino = carpeta.appendingPathComponent("mascara-\(huella)", isDirectory: true)
        let url = destino.appendingPathComponent("mascara.png")
        if FileManager.default.contents(atPath: url.path) == datos { return url }
        try FileManager.default.createDirectory(at: destino, withIntermediateDirectories: true)
        try datos.write(to: url, options: .atomic)
        return url
    }

    /// Medida en píxeles de una imagen tal como se ve, con su giro de cámara aplicado.
    static func medidaVisible(_ ruta: String) -> CGSize? {
        guard let fuente = CGImageSourceCreateWithURL(URL(fileURLWithPath: ruta) as CFURL, nil),
              let datos = CGImageSourceCopyPropertiesAtIndex(fuente, 0, nil) as? [CFString: Any],
              let ancho = datos[kCGImagePropertyPixelWidth] as? Int, ancho > 0,
              let alto = datos[kCGImagePropertyPixelHeight] as? Int, alto > 0 else { return nil }
        let girada = (datos[kCGImagePropertyOrientation] as? Int ?? 1) >= 5
        return girada ? CGSize(width: alto, height: ancho) : CGSize(width: ancho, height: alto)
    }
}

/// Una máscara y la imagen que cubre, tal como estaban al pedir que se guarde.
nonisolated struct MascaraPorGuardar: Sendable {
    let mascara: MascaraEstudio
    let imagen: String
}

/// Escribe las máscaras fuera del hilo principal: a la resolución de una foto grande, dibujar y codificar
/// dura segundos. Mientras el dibujo no cambie devuelve el archivo que ya escribió.
actor ArchivoMascara {
    private var ultimo: (base: String?, operaciones: [OperacionMascara], medida: CGSize, url: URL)?
    private(set) var dibujadas = 0
    private(set) var dibujadasEnElHiloPrincipal = 0

    /// Al tamaño con que se ve la imagen. Con la tarea cancelada deja de dibujar y no escribe nada. Una
    /// máscara recuperada de esa medida y sin cambios es su propio archivo.
    func guardar(_ mascara: MascaraEstudio, para rutaImagen: String, en carpeta: URL) throws -> URL {
        try Task.checkCancellation()
        guard let medida = MascaraEstudio.medidaVisible(rutaImagen) else { throw EntradaEstudioError.medidaInvalida }
        let operaciones = mascara.operacionesConTrazoAbierto
        if operaciones.isEmpty, let base = mascara.base, MascaraEstudio.medidaVisible(base) == medida {
            return URL(fileURLWithPath: base)
        }
        if let ultimo, ultimo.base == mascara.base, ultimo.operaciones == operaciones, ultimo.medida == medida,
           FileManager.default.fileExists(atPath: ultimo.url.path) { return ultimo.url }
        dibujadas += 1
        if pthread_main_np() != 0 { dibujadasEnElHiloPrincipal += 1 }
        let url = try mascara.guardar(medida: medida, en: carpeta)
        ultimo = (mascara.base, operaciones, medida, url)
        return url
    }
}

/// Dibujo de la máscara a un tamaño dado, en memoria y sin aceleración: el resultado no depende del equipo.
nonisolated struct LienzoMascara: Sendable {
    let ancho: Int
    let alto: Int
    private(set) var valores: [Float]

    init(ancho: Int, alto: Int) {
        self.ancho = max(1, ancho)
        self.alto = max(1, alto)
        valores = [Float](repeating: 0, count: self.ancho * self.alto)
    }

    /// Para la pantalla y las cuentas rápidas: la máscara de partida va reducida.
    init(mascara: MascaraEstudio, ancho: Int, alto: Int) {
        self.init(partida: mascara.seVeLaBase ? mascara.partida : nil, ancho: ancho, alto: alto)
        for operacion in mascara.operacionesConTrazoAbierto { aplicar(operacion) }
    }

    init(partida: PartidaMascara?, ancho: Int, alto: Int) {
        self.init(ancho: ancho, alto: alto)
        if let muestra = partida?.muestra { cubrir(con: muestra) }
    }

    /// Empieza por los grises de esa imagen, ajustada al lienzo.
    mutating func cubrir(con imagen: CGImage) {
        var bytes = [UInt8](repeating: 0, count: ancho * alto)
        bytes.withUnsafeMutableBytes { memoria in
            CGContext(data: memoria.baseAddress, width: ancho, height: alto, bitsPerComponent: 8, bytesPerRow: ancho,
                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)?
                .draw(imagen, in: CGRect(x: 0, y: 0, width: ancho, height: alto))
        }
        valores = bytes.map { Float($0) / 255 }
    }

    var tieneBlanco: Bool { valores.contains { $0 >= 0.5 / 255 } }

    mutating func aplicar(_ operacion: OperacionMascara) {
        switch operacion {
        case .limpiar: valores = [Float](repeating: 0, count: valores.count)
        case .invertir: for i in valores.indices { valores[i] = 1 - valores[i] }
        case let .trazo(trazo): aplicar(trazo)
        }
    }

    /// La pasada se compone entera y después se suma o se resta: repasar la misma zona sin soltar no
    /// endurece el borde difuminado.
    private mutating func aplicar(_ trazo: TrazoMascara) {
        guard let primero = trazo.puntos.first else { return }
        let radio = Float(trazo.radio) * Float(min(ancho, alto))
        let exterior = radio + 0.5
        let borde = max(1, radio * Float(trazo.difuminado) + 0.5)
        let puntos = trazo.puntos.map { (x: Float($0.x) * Float(ancho), y: Float($0.y) * Float(alto)) }
        // Solo se trabaja en el rectángulo que toca la pasada.
        let zonaX = max(0, Int(puntos.map(\.x).min()! - exterior))...max(0, min(ancho - 1, Int(puntos.map(\.x).max()! + exterior)))
        let zonaY = max(0, Int(puntos.map(\.y).min()! - exterior))...max(0, min(alto - 1, Int(puntos.map(\.y).max()! + exterior)))
        let anchoZona = zonaX.count
        var cubierto = [Float](repeating: 0, count: anchoZona * zonaY.count)
        var anterior = (x: Float(primero.x) * Float(ancho), y: Float(primero.y) * Float(alto))
        for punto in puntos {
            let dx = punto.x - anterior.x, dy = punto.y - anterior.y
            let largo2 = dx * dx + dy * dy
            let x0 = max(0, Int(min(anterior.x, punto.x) - exterior)), y0 = max(0, Int(min(anterior.y, punto.y) - exterior))
            let x1 = min(ancho - 1, Int(max(anterior.x, punto.x) + exterior))
            let y1 = min(alto - 1, Int(max(anterior.y, punto.y) + exterior))
            if x0 <= x1, y0 <= y1 {
                for y in y0...y1 {
                    let py = Float(y) + 0.5
                    for x in x0...x1 {
                        let i = (y - zonaY.lowerBound) * anchoZona + x - zonaX.lowerBound
                        // Un punto ya cubierto del todo no puede cambiar: así un radio grande no cuesta más.
                        guard cubierto[i] < 1 else { continue }
                        let px = Float(x) + 0.5
                        let t = largo2 > 0
                            ? min(1, max(0, ((px - anterior.x) * dx + (py - anterior.y) * dy) / largo2)) : 0
                        let ex = px - anterior.x - t * dx, ey = py - anterior.y - t * dy
                        let distancia = (ex * ex + ey * ey).squareRoot()
                        guard distancia < exterior else { continue }
                        let u = min(1, (exterior - distancia) / borde)
                        cubierto[i] = max(cubierto[i], u * u * (3 - 2 * u))
                    }
                }
            }
            anterior = punto
        }
        for (fila, y) in zonaY.enumerated() {
            for (columna, x) in zonaX.enumerated() {
                let c = cubierto[fila * anchoZona + columna], i = y * ancho + x
                valores[i] = trazo.borra ? valores[i] * (1 - c) : max(valores[i], c)
            }
        }
    }

    /// La máscara en grises. Con `transparente`, el negro deja ver lo que hay debajo: así tiñe la imagen
    /// en pantalla.
    func imagen(transparente: Bool = false) -> CGImage? {
        let canales = transparente ? 2 : 1
        let bytes = Data(valores.flatMap { repeatElement(UInt8(($0 * 255).rounded()), count: canales) })
        guard let proveedor = CGDataProvider(data: bytes as CFData) else { return nil }
        let alfa: CGImageAlphaInfo = transparente ? .premultipliedLast : .none
        return CGImage(width: ancho, height: alto, bitsPerComponent: 8, bitsPerPixel: 8 * canales,
                       bytesPerRow: ancho * canales, space: CGColorSpaceCreateDeviceGray(),
                       bitmapInfo: CGBitmapInfo(rawValue: alfa.rawValue),
                       provider: proveedor, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

/// Dibujo en pantalla mientras se pinta: conserva lo ya cerrado y solo recalcula la pasada en curso.
@MainActor
final class VistaPreviaMascara {
    private var hechas: [OperacionMascara] = []
    private var partida: PartidaMascara?
    private var base = LienzoMascara(ancho: 1, alto: 1)

    func imagen(de mascara: MascaraEstudio, ancho: Int, alto: Int) -> CGImage? {
        let continua = base.ancho == ancho && base.alto == alto && partida == mascara.partida
            && hechas.count <= mascara.operaciones.count
            && hechas.elementsEqual(mascara.operaciones.prefix(hechas.count))
        if !continua {
            hechas = []
            partida = mascara.partida
            base = LienzoMascara(partida: mascara.seVeLaBase ? partida : nil, ancho: ancho, alto: alto)
        }
        for operacion in mascara.operaciones.dropFirst(hechas.count) { base.aplicar(operacion) }
        hechas = mascara.operaciones
        guard let trazo = mascara.trazoAbierto else { return base.imagen(transparente: true) }
        var conTrazo = base
        conTrazo.aplicar(.trazo(trazo))
        return conTrazo.imagen(transparente: true)
    }
}

nonisolated extension ClosedRange where Bound == Double {
    fileprivate func acotar(_ valor: Double) -> Double { Swift.min(upperBound, Swift.max(lowerBound, valor)) }
}
