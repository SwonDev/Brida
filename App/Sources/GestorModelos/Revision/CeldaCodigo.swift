//
//  CeldaCodigo.swift — dibuja una línea de código, o dos lado a lado
//
//  Se dibuja a mano porque son miles y tienen que pasar sin tirones: una vista de SwiftUI por línea no llega.
//

import AppKit
import GestorModelosCore
import SwiftUI

/// La letra de código y las medidas que salen de ella.
struct MedidasCodigo: Equatable {
    let fuente: NSFont
    /// Lo que avanza cada letra.
    let avance: CGFloat
    let alto: CGFloat
    /// De la parte de arriba del renglón a la línea sobre la que se escribe.
    let base: CGFloat
    /// Las cifras del número más alto del archivo.
    let cifras: Int

    static let margen: CGFloat = 12
    static let hueco: CGFloat = 8

    init(cifras: Int) {
        let puntos = Estilo.tamanoActual.puntos(base: 12)
        fuente = NSFont(name: Estilo.Familia.mono.rawValue, size: puntos) ?? .monospacedSystemFont(ofSize: puntos, weight: .regular)
        avance = ("0" as NSString).size(withAttributes: [.font: fuente]).width
        alto = (puntos * 1.6).rounded()
        base = ((alto - (fuente.ascender - fuente.descender)) / 2 + fuente.ascender).rounded()
        self.cifras = max(3, cifras)
    }

    private var numero: CGFloat { (CGFloat(cifras) * avance).rounded(.up) }

    /// Dónde empieza el signo, y dónde el código. Seguido van los dos números, el de antes y el de ahora; lado a lado,
    /// cada versión lleva el suyo.
    func signo(numeros: Int) -> CGFloat { Self.margen + CGFloat(numeros) * (numero + Self.hueco) }
    func codigo(numeros: Int) -> CGFloat { signo(numeros: numeros) + avance.rounded(.up) + Self.hueco }

    /// Dónde acaba cada número, que va arrimado a la derecha.
    func finDeNumero(_ n: Int) -> CGFloat { Self.margen + CGFloat(n) * (numero + Self.hueco) + numero }

    /// Las columnas de código que caben en una franja de `ancho` puntos.
    func columnas(_ ancho: CGFloat, numeros: Int) -> Int {
        max(12, Int((ancho - codigo(numeros: numeros) - Self.margen) / avance))
    }
}

/// Los colores de la tabla en el estilo y la apariencia con los que se está dibujando, ya resueltos: se usan cientos de
/// veces en cada fotograma.
@MainActor
struct TintasCodigo {
    let texto, fondo, renglon, aviso, marco, hallado, sobreHallado: NSColor
    /// Los signos, que se leen, y el tinte que llevan detrás sus líneas.
    let mas, menos, tinteMas, tinteMenos: NSColor
    private let sintaxis: [CategoriaSintaxis: NSColor]

    func color(_ categoria: CategoriaSintaxis) -> NSColor { sintaxis[categoria] ?? texto }

    init(_ colores: ColoresEstilo, oscuro: Bool, alto: Bool) {
        let suyos = colores.sintaxis(oscuro: oscuro, alto: alto)
        func color(_ tono: ColorTema) -> NSColor { Paleta.nsColor(tono.hex) }
        /// El de un token, en esta apariencia.
        func token(_ color: Color) -> NSColor {
            var hecho = NSColor(color)
            NSAppearance(named: oscuro ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance {
                hecho = NSColor(cgColor: hecho.cgColor) ?? hecho
            }
            return hecho
        }
        texto = color(suyos.texto)
        renglon = color(suyos.renglon)
        aviso = color(suyos.aviso)
        fondo = token(colores.superficieOpaca)
        marco = color(suyos.marco)
        (hallado, sobreHallado) = (color(suyos.hallado), color(suyos.sobreHallado))
        (mas, menos) = (color(suyos.mas), color(suyos.menos))
        (tinteMas, tinteMenos) = (token(colores.activo), token(colores.error))
        sintaxis = [.palabraClave: color(suyos.clave), .funcion: color(suyos.funcion), .tipo: color(suyos.tipo),
                    .cadena: color(suyos.cadena), .numero: color(suyos.numero), .comentario: color(suyos.comentario)]
    }

    private static var ultimas: (colores: ColoresEstilo, oscuro: Bool, alto: Bool, tintas: TintasCodigo)?

    /// Las de lo que se está dibujando ahora.
    static var vigentes: TintasCodigo {
        let tema = TemaActivo.compartido, alto = tema.contrasteAlto
        let oscuro = NSAppearance.currentDrawing().bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        if let ultimas, ultimas.colores === tema.colores, ultimas.oscuro == oscuro, ultimas.alto == alto { return ultimas.tintas }
        let tintas = TintasCodigo(tema.colores, oscuro: oscuro, alto: alto)
        ultimas = (tema.colores, oscuro, alto, tintas)
        return tintas
    }

    func signo(_ tipo: LineaCambio.Tipo) -> NSColor { tipo == .mas ? mas : menos }
    func tinte(_ tipo: LineaCambio.Tipo) -> NSColor? {
        switch tipo {
        case .igual: nil
        case .mas: tinteMas
        case .menos: tinteMenos
        }
    }
}

/// Lo que la tabla sabe de una línea para pintarla: sus colores de sintaxis y, si se está buscando, dónde están las
/// coincidencias en caracteres del texto visible.
struct PinturaCodigo: Equatable {
    var colores: [TramoColor] = []
    var rangos: [Range<Int>] = []
    var actual: Range<Int>?
}

/// Lo que VoiceOver ofrece hacer con una línea.
enum AccionCelda { case comentar, copiar }

final class CeldaCodigo: NSView {
    static let identificador = NSUserInterfaceItemIdentifier("codigo")

    weak var coordinador: TablaCambios.Coordinador?
    /// Si la fila es un hueco que se ha pedido ver, cómo va.
    var hueco: AlmacenRevision.Hueco?
    private var fila = FilaRevision.salto(lineas: nil, dentroDe: "", hueco: 0)
    private var medidas = MedidasCodigo(cifras: 3)
    /// Los números de cada línea: uno lado a lado, dos seguido.
    private var numeros = 2
    private var senalada = false
    private var actual = false
    private var encima = false
    /// Los colores y las coincidencias del lado de ahora (o de la única línea).
    private(set) var pintura = PinturaCodigo()
    /// Los del lado de antes en una pareja.
    private(set) var pinturaAntes = PinturaCodigo()

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("no se usa desde un archivo de interfaz") }

    /// `actual` es la línea en la que está el teclado, cuando está aquí.
    func poner(_ fila: FilaRevision, medidas: MedidasCodigo, numeros: Int, senalada: Bool, actual: Bool, encima: Bool,
               pintura: PinturaCodigo = PinturaCodigo(), pinturaAntes: PinturaCodigo = PinturaCodigo()) {
        self.fila = fila
        self.medidas = medidas
        self.numeros = numeros
        self.senalada = senalada
        self.actual = actual
        self.encima = encima
        self.pintura = pintura
        self.pinturaAntes = pinturaAntes
        needsDisplay = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func setFrameSize(_ nuevo: NSSize) {
        if nuevo != frame.size { needsDisplay = true }
        super.setFrameSize(nuevo)
    }

    /// Dónde sale el botón de comentar al pasar el ratón.
    func zonaDeComentar() -> NSRect {
        let inicio = ladoDeComentar == .ahora && partida ? bounds.midX : 0
        let signo = medidas.signo(numeros: numeros)
        return NSRect(x: inicio + signo - 5, y: 0, width: medidas.codigo(numeros: numeros) - signo + 2, height: medidas.alto)
    }

    private var partida: Bool { if case .pareja = fila { true } else { false } }
    private var ladoDeComentar: LadoRevision { fila.sitio?.lado ?? .ahora }

    // MARK: Dibujar

    override func draw(_ sucio: NSRect) {
        guard let contexto = NSGraphicsContext.current?.cgContext else { return }
        let tintas = TintasCodigo.vigentes
        NSColor(Estilo.superficie).setFill()
        bounds.fill()
        switch fila {
        case .linea(let linea):
            dibujar(linea, en: bounds, contexto, tintas, pintura: pintura)
        case .pareja(let antes, let ahora):
            let mitad = (bounds.width / 2).rounded()
            let izquierda = NSRect(x: 0, y: 0, width: mitad, height: bounds.height)
            let derecha = NSRect(x: mitad, y: 0, width: bounds.width - mitad, height: bounds.height)
            for (linea, zona, esAntes) in [(antes, izquierda, true), (ahora, derecha, false)] {
                if let linea {
                    dibujar(linea, en: zona, contexto, tintas, soloAntes: esAntes, pintura: esAntes ? pinturaAntes : pintura)
                } else {
                    NSColor(Estilo.relleno).setFill()
                    zona.fill()
                }
            }
            NSColor(Estilo.linea).setFill()
            NSRect(x: mitad - 1, y: 0, width: 1, height: bounds.height).fill()
        case .salto(let lineas, let dentroDe, _):
            dibujarSalto(lineas, dentroDe, contexto, tintas)
        default:
            break
        }
        if encima, fila.sitio != nil { dibujarComentar(tintas) }
        if actual {
            NSColor(Estilo.acento).setStroke()
            let aro = NSBezierPath(rect: bounds.insetBy(dx: 1, dy: 1))
            aro.lineWidth = 2
            aro.stroke()
        }
    }

    private func dibujar(_ linea: LineaRevision, en zona: NSRect, _ contexto: CGContext, _ tintas: TintasCodigo, soloAntes: Bool = false,
                         pintura: PinturaCodigo) {
        if let tinte = tintas.tinte(linea.tipo) {
            tinte.withAlphaComponent(SintaxisTema.suave).setFill()
            zona.fill(using: .sourceOver)
        }
        // El número y el signo, al revés en lo señalado: el código conserva su color.
        if senalada {
            tintas.texto.setFill()
            NSRect(x: zona.minX, y: 0, width: medidas.codigo(numeros: numeros) - MedidasCodigo.hueco / 2, height: zona.height).fill()
        }
        if !linea.sigue {
            let suyos = partida ? [soloAntes ? linea.antes : linea.ahora] : [linea.antes, linea.ahora]
            for (n, numero) in suyos.enumerated() {
                guard let texto = numero.map(String.init) else { continue }
                escribir(texto, x: zona.minX + medidas.finDeNumero(n) - CGFloat(texto.count) * medidas.avance, y: 0,
                         senalada ? tintas.fondo : tintas.renglon, contexto)
            }
            if linea.tipo != .igual {
                escribir(linea.tipo == .mas ? "+" : "\u{2212}", x: zona.minX + medidas.signo(numeros: numeros), y: 0,
                         senalada ? tintas.fondo : tintas.signo(linea.tipo), contexto)
            }
        }
        dibujarCodigo(linea, en: zona, contexto, tintas, pintura: pintura)
    }

    private func dibujarCodigo(_ linea: LineaRevision, en zona: NSRect, _ contexto: CGContext, _ tintas: TintasCodigo, pintura: PinturaCodigo) {
        let visible = linea.visible
        let letras = visible.texto
        for (n, tramo) in visible.renglones(ancho: medidas.columnas(zona.width, numeros: numeros)).enumerated() {
            let inicio = letras.index(letras.startIndex, offsetBy: tramo.lowerBound)
            let fin = letras.index(inicio, offsetBy: tramo.count)
            let trozo = String(letras[inicio..<fin])
            let x = zona.minX + medidas.codigo(numeros: numeros) + (n == 0 ? 0 : medidas.avance * 2)
            let escrito = Self.enOrden(trozo, fuente: medidas.fuente, color: tintas.texto)
            let y = CGFloat(n) * medidas.alto
            func rango(_ letras: Range<Int>) -> NSRange? {
                let dentro = letras.clamped(to: tramo)
                guard !dentro.isEmpty else { return nil }
                let desde = trozo.index(trozo.startIndex, offsetBy: dentro.lowerBound - tramo.lowerBound)
                return NSRange(desde..<trozo.index(desde, offsetBy: dentro.count), in: trozo)
            }
            func colorear(_ letras: Range<Int>, _ color: NSColor) {
                if let suyo = rango(letras) { escrito.addAttribute(.foregroundColor, value: color.cgColor, range: suyo) }
            }
            // Manda lo último: el código, la coincidencia que se mira y, por encima de todo, lo que engaña.
            for tramo in pintura.colores { colorear(tramo.rango, tintas.color(tramo.categoria)) }
            if let actual = pintura.actual { colorear(actual, tintas.sobreHallado) }
            for marca in visible.marcas { colorear(marca, marca == visible.nota ? tintas.aviso : tintas.fondo) }
            let renglon = CTLineCreateWithAttributedString(escrito)
            func caja(_ letras: Range<Int>) -> NSRect? {
                guard let suyo = rango(letras) else { return nil }
                let desde = CTLineGetOffsetForStringIndex(renglon, suyo.location, nil)
                let hasta = CTLineGetOffsetForStringIndex(renglon, suyo.upperBound, nil)
                // Con letras que se leen al revés, el final puede quedar antes que el principio.
                return NSRect(x: x + min(desde, hasta), y: y, width: max(2, abs(hasta - desde)), height: medidas.alto)
            }
            if let cambio = linea.cambio, let tinte = tintas.tinte(linea.tipo), let suya = caja(cambio) {
                tinte.withAlphaComponent(SintaxisTema.fuerte).setFill()
                suya.fill(using: .sourceOver)
            }
            if let suya = pintura.actual.flatMap(caja) {
                tintas.hallado.setFill()
                suya.fill()
            }
            // Relleno y no solo de otro color: el código también lleva colores.
            for marca in visible.marcas where marca != visible.nota {
                guard let suya = caja(marca) else { continue }
                tintas.aviso.setFill()
                suya.insetBy(dx: 0, dy: 1).fill()
            }
            pintar(renglon, x: x, y: y + medidas.base, contexto)
            for otra in pintura.rangos {
                guard let suya = caja(otra) else { continue }
                tintas.marco.setStroke()
                NSBezierPath(rect: suya.insetBy(dx: 0.5, dy: 1.5)).stroke()
            }
        }
    }

    private static let sentido = NSAttributedString.Key(kCTWritingDirectionAttributeName as String)
    private static func aLaDerecha(_ como: NSWritingDirectionFormatType) -> NSNumber {
        NSNumber(value: NSWritingDirection.leftToRight.rawValue | como.rawValue)
    }

    /// El código con cada cosa en su sitio: solo las palabras hebreas o árabes se leen de derecha a izquierda.
    static func enOrden(_ trozo: String, fuente: NSFont, color: NSColor) -> NSMutableAttributedString {
        let escrito = NSMutableAttributedString(string: trozo, attributes: [
            .font: fuente, .foregroundColor: color.cgColor, .ligature: 0,
        ])
        let tramos = LineaVisible.deIzquierdaADerecha(trozo)
        guard !tramos.isEmpty else { return escrito }
        // El renglón entero va de izquierda a derecha y, dentro de él, se fuerza lo que no son esas letras. Con un solo
        // nivel, CoreText pone los tramos en el orden contrario.
        escrito.addAttribute(sentido, value: [aLaDerecha(.embedding)], range: NSRange(location: 0, length: escrito.length))
        for tramo in tramos {
            let desde = trozo.index(trozo.startIndex, offsetBy: tramo.lowerBound)
            let suyo = NSRange(desde..<trozo.index(desde, offsetBy: tramo.count), in: trozo)
            escrito.addAttribute(sentido, value: [aLaDerecha(.override), aLaDerecha(.override)], range: suyo)
        }
        return escrito
    }

    private func dibujarSalto(_ lineas: Int?, _ dentroDe: String, _ contexto: CGContext, _ tintas: TintasCodigo) {
        NSColor(Estilo.relleno).setFill()
        bounds.fill()
        var x = medidas.codigo(numeros: numeros)
        let y = ((bounds.height - medidas.alto) / 2).rounded()
        // Se abre al pulsarlo, y se escribe como los demás enlaces.
        let renglon = escribir(PresentacionFila.hueco(lineas, hueco), x: x, y: y,
                               hueco == .abriendo ? NSColor(Estilo.textoSecundario) : NSColor(Estilo.acento), contexto, subrayado: encima)
        x += CTLineGetTypographicBounds(renglon, nil, nil, nil) + medidas.avance * 2
        let cabe = Int((bounds.width - x - MedidasCodigo.margen) / medidas.avance)
        let apartado = LineaVisible(dentroDe.prefix(LineaVisible.tope))
        guard cabe > 3, !apartado.texto.isEmpty else { return }
        let texto = apartado.texto.count > cabe ? apartado.texto.prefix(cabe - 1) + "…" : apartado.texto[...]
        escribir(String(texto), x: x, y: y, NSColor(Estilo.textoSecundario), contexto)
    }

    /// Un cuadrado con un más, como los demás botones de icono.
    private func dibujarComentar(_ tintas: TintasCodigo) {
        let zona = zonaDeComentar()
        let lado: CGFloat = 16
        let cuadro = NSRect(x: zona.midX - lado / 2, y: zona.midY - lado / 2, width: lado, height: lado).integral
        tintas.texto.setFill()
        cuadro.fill()
        tintas.fondo.setFill()
        NSRect(x: cuadro.midX - 4, y: cuadro.midY - 1, width: 8, height: 2).fill()
        NSRect(x: cuadro.midX - 1, y: cuadro.midY - 4, width: 2, height: 8).fill()
    }

    @discardableResult
    private func escribir(_ texto: String, x: CGFloat, y: CGFloat, _ color: NSColor, _ contexto: CGContext, subrayado: Bool = false) -> CTLine {
        let linea = CTLineCreateWithAttributedString(NSAttributedString(
            string: texto, attributes: [.font: medidas.fuente, .foregroundColor: color.cgColor]))
        pintar(linea, x: x, y: y + medidas.base, contexto)
        if subrayado {
            color.setFill()
            NSRect(x: x, y: y + medidas.base + 2, width: CTLineGetTypographicBounds(linea, nil, nil, nil), height: 1).fill()
        }
        return linea
    }

    private func pintar(_ linea: CTLine, x: CGFloat, y: CGFloat, _ contexto: CGContext) {
        contexto.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        contexto.textPosition = CGPoint(x: x, y: y)
        CTLineDraw(linea, contexto)
    }

    // MARK: Accesibilidad

    private var esHueco: Bool { if case .salto = fila { true } else { false } }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { esHueco ? .button : .staticText }
    /// Un texto se lee por su valor y un botón por su nombre: con los dos, VoiceOver lo diría dos veces.
    override func accessibilityValue() -> Any? { esHueco ? nil : PresentacionFila.leida(fila, hueco) }
    override func accessibilityLabel() -> String? { esHueco ? PresentacionFila.leida(fila, hueco) : nil }
    override func accessibilityPerformPress() -> Bool {
        guard esHueco else { return false }
        coordinador?.hacer(.comentar, en: self)
        return true
    }

    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        guard fila.sitio != nil else { return nil }
        return [(TextosRevision.t("comentar"), AccionCelda.comentar), (TextosRevision.t("copiar"), .copiar)].map { nombre, que in
            NSAccessibilityCustomAction(name: nombre) { [weak self] in
                guard let self else { return false }
                coordinador?.hacer(que, en: self)
                return true
            }
        }
    }
}

/// Cómo se lee una fila en voz alta.
enum PresentacionFila {
    /// Lo que se lee en un hueco de líneas iguales: qué se verá al abrirlo, o cómo va.
    static func hueco(_ lineas: Int?, _ estado: AlmacenRevision.Hueco?) -> String {
        switch estado {
        case .abriendo: TextosRevision.t("diff.abriendo")
        case .fallo: TextosRevision.t("diff.no-se-abre")
        case .abierto, nil:
            lineas.map { TextosRevision.t("diff.salto", FormatoNumeros.entero($0)) } ?? TextosRevision.t("diff.hasta-el-final")
        }
    }

    static func leida(_ fila: FilaRevision, _ estado: AlmacenRevision.Hueco? = nil) -> String {
        switch fila {
        case .linea(let linea): leida(linea)
        case .pareja(let antes, let ahora):
            if let antes, let ahora, antes != ahora { "\(leida(antes)). \(leida(ahora))" } else { (ahora ?? antes).map(leida) ?? "" }
        case .salto(let lineas, let dentroDe, _):
            [hueco(lineas, estado), dentroDe.isEmpty ? nil : LineaVisible(dentroDe.prefix(LineaVisible.tope)).texto]
                .compactMap(\.self).joined(separator: ". ")
        default: ""
        }
    }

    private static func leida(_ linea: LineaRevision) -> String {
        let numero = FormatoNumeros.entero(linea.ahora ?? linea.antes ?? 0)
        let texto = linea.visible.texto.trimmingCharacters(in: .whitespaces)
        let dice = texto.isEmpty ? TextosRevision.t("diff.vacia") : texto
        return switch linea.tipo {
        case .igual: TextosRevision.t("diff.leida-igual", numero, dice)
        case .mas: TextosRevision.t("diff.leida-mas", numero, dice)
        case .menos: TextosRevision.t("diff.leida-menos", numero, dice)
        }
    }
}
