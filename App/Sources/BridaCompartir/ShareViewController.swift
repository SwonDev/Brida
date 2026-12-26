//
//  ShareViewController.swift — hoja «Guardar en Brida» del menú Compartir de macOS
//
//  Recibe el enlace y el texto que entrega otra app, comprueba que el enlace sea de una
//  publicación de X y lo deposita en el buzón del App Group. Brida lo recoge al arrancar o al
//  activarse. Sigue DESIGN.md: esquinas rectas, acento de Brida, Inter y OpenTUI Mono.
//

import AppKit
import CoreText

private enum TextosHoja {
    static func texto(_ clave: String) -> String {
        Bundle.main.localizedString(forKey: "compartir.\(clave)", value: nil, table: "Localizable")
    }
}

@MainActor
final class ShareViewController: NSViewController {
    /// Un envío normal trae uno o dos adjuntos; más allá de esto no se miran.
    private static let maximoAdjuntos = 10

    private let resumen = NSTextField(wrappingLabelWithString: TextosHoja.texto("leyendo"))
    private let enlace = NSTextField(labelWithString: "")
    // Se crean en loadView, con las fuentes ya registradas: su ancho se mide con la fuente real.
    private lazy var botonGuardar = BotonHojaCompartir(titulo: TextosHoja.texto("guardar"), rol: .primario)
    private lazy var botonCancelar = BotonHojaCompartir(titulo: TextosHoja.texto("cancelar"), rol: .secundario)
    private var envio: EnvioCompartidoX?

    override func loadView() {
        FuentesHojaCompartir.registrar()
        view = FondoHojaCompartir(frame: NSRect(x: 0, y: 0, width: 420, height: 128))
        resumen.maximumNumberOfLines = 2
        // Con `.byTruncatingTail` la etiqueta deja de partir líneas; el corte va solo en la última.
        resumen.lineBreakMode = .byWordWrapping
        resumen.preferredMaxLayoutWidth = 380
        resumen.cell?.truncatesLastVisibleLine = true
        resumen.font = TokensHoja.fuente(TokensHoja.lectura, 13)
        resumen.textColor = TokensHoja.texto
        enlace.lineBreakMode = .byTruncatingMiddle
        enlace.font = TokensHoja.fuente(TokensHoja.mono, 12)
        enlace.textColor = TokensHoja.textoSecundario
        enlace.isHidden = true
        for etiqueta in [resumen, enlace] {
            etiqueta.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        botonGuardar.target = self
        botonGuardar.action = #selector(guardar)
        botonGuardar.keyEquivalent = "\r"
        botonGuardar.isEnabled = false
        botonCancelar.target = self
        botonCancelar.action = #selector(cancelar)
        botonCancelar.keyEquivalent = "\u{1b}"
        // Cada botón reserva 3 pt alrededor de su caja para el aro de foco: 2 + 3 + 3 = 8 pt.
        let botones = NSStackView(views: [botonCancelar, botonGuardar])
        botones.spacing = 2
        let textos = NSStackView(views: [resumen, enlace])
        textos.orientation = .vertical
        textos.alignment = .leading
        textos.spacing = 8
        for vista in [textos, botones] {
            vista.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(vista)
        }
        NSLayoutConstraint.activate([
            view.widthAnchor.constraint(equalToConstant: 420),
            view.heightAnchor.constraint(equalToConstant: 128),
            textos.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            textos.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
            textos.topAnchor.constraint(equalTo: view.topAnchor, constant: 16),
            botones.topAnchor.constraint(greaterThanOrEqualTo: textos.bottomAnchor, constant: 8),
            botones.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -17),
            botones.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -13),
        ])
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        guard !BuzonCompartirX.esDePruebas(Bundle.main.bundleIdentifier) else {
            resumen.stringValue = TextosHoja.texto("copia-de-pruebas")
            return
        }
        let elementos = extensionContext?.inputItems as? [NSExtensionItem] ?? []
        let adjuntos = elementos.flatMap { $0.attachments ?? [] }.prefix(Self.maximoAdjuntos)
        Task {
            var url: String?
            var texto: String?
            for adjunto in adjuntos {
                if url == nil { url = await LecturaCompartidaX.url(adjunto) }
                if texto == nil { texto = await LecturaCompartidaX.texto(adjunto) }
            }
            mostrar(ValidadorCompartidoX.validar(url: url, texto: texto))
        }
    }

    private func mostrar(_ resultado: Result<EnvioCompartidoX, ValidadorCompartidoX.Fallo>) {
        switch resultado {
        case let .success(valido):
            envio = valido
            resumen.stringValue = valido.texto.isEmpty ? TextosHoja.texto("publicacion") : valido.texto
            enlace.stringValue = valido.url
        case .failure(.urlAusente):
            resumen.stringValue = TextosHoja.texto("sin-enlace")
        case .failure(.urlNoReconocida):
            resumen.stringValue = TextosHoja.texto("enlace-ajeno")
        }
        enlace.isHidden = envio == nil
        botonGuardar.isEnabled = envio != nil
    }

    @objc private func guardar() {
        guard let envio else { return }
        guard let contenedor = BuzonCompartirX.contenedorFirmado() else {
            resumen.stringValue = TextosHoja.texto("sin-buzon")
            return
        }
        do {
            try BuzonCompartirX.depositar(envio, en: BuzonCompartirX.directorio(en: contenedor))
            extensionContext?.completeRequest(returningItems: nil)
        } catch {
            resumen.stringValue = TextosHoja.texto("fallo")
        }
    }

    @objc private func cancelar() {
        extensionContext?.cancelRequest(withError: CocoaError(.userCancelled))
    }
}

/// Valores de DESIGN.md. La extensión no enlaza la app, así que no puede usar su `Estilo`.
enum TokensHoja {
    /// OpenTUI Mono (OpenMono 1.000 de Anomaly): botones y URL.
    static let mono = "OpenMonoNerd-Regular"
    /// Inter 4.1: lectura del resumen.
    static let lectura = "Inter-Regular"

    static func color(_ clara: UInt32, _ oscura: UInt32) -> NSColor {
        NSColor(name: nil) { apariencia in
            let claro = NSColor(srgbRed: CGFloat((clara >> 16) & 0xFF) / 255,
                                green: CGFloat((clara >> 8) & 0xFF) / 255,
                                blue: CGFloat(clara & 0xFF) / 255, alpha: 1)
            let oscuro = NSColor(srgbRed: CGFloat((oscura >> 16) & 0xFF) / 255,
                                 green: CGFloat((oscura >> 8) & 0xFF) / 255,
                                 blue: CGFloat(oscura & 0xFF) / 255, alpha: 1)
            return apariencia.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? oscuro : claro
        }
    }

    static func fuente(_ familia: String, _ tamaño: CGFloat) -> NSFont {
        NSFont(name: familia, size: tamaño) ?? NSFont.systemFont(ofSize: tamaño)
    }

    static var fondo: NSColor { color(0xFBFBFB, 0x0C0C0C) }
    static var texto: NSColor { color(0x161616, 0xFAFAFA) }
    static var textoSecundario: NSColor { color(0x6B6B6B, 0x8F8F8F) }
    static var textoSobreAcento: NSColor { color(0xFFFFFF, 0x0C0C0C) }
    static var acento: NSColor { color(0x0B6E77, 0x7FD8D0) }
    static var bordeControl: NSColor { color(0x767676, 0x8A8A8A) }
    static var relleno: NSColor { color(0xF5F5F5, 0x1A1A1A) }
    static var rellenoHover: NSColor { color(0xEEEEEE, 0x242424) }
}

/// Fondo de la hoja: sigue la apariencia del sistema.
final class FondoHojaCompartir: NSView {
    override func draw(_ dirtyRect: NSRect) {
        TokensHoja.fondo.setFill()
        bounds.fill()
    }
}

/// Botón de DESIGN.md: rectangular, el primario con relleno del acento y el secundario con borde.
/// Su caja deja 3 pt alrededor para el aro de foco.
final class BotonHojaCompartir: NSButton {
    enum Rol: Sendable { case primario, secundario }

    private let rol: Rol
    private var bajoCursor = false { didSet { needsDisplay = true } }

    init(titulo: String, rol: Rol) {
        self.rol = rol
        super.init(frame: .zero)
        title = titulo
        font = TokensHoja.fuente(TokensHoja.mono, 12)
        isBordered = false
        focusRingType = .none
        setButtonType(.momentaryPushIn)
        translatesAutoresizingMaskIntoConstraints = false
        let ancho = (titulo as NSString).size(withAttributes: [.font: TokensHoja.fuente(TokensHoja.mono, 12)]).width
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 34),
            widthAnchor.constraint(equalToConstant: ceil(ancho) + 30),
        ])
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                                       owner: self))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("La hoja se construye en código") }

    override var acceptsFirstResponder: Bool { isEnabled }

    override func becomeFirstResponder() -> Bool {
        needsDisplay = true
        return super.becomeFirstResponder()
    }

    override func resignFirstResponder() -> Bool {
        needsDisplay = true
        return super.resignFirstResponder()
    }

    override func mouseEntered(with event: NSEvent) { bajoCursor = true }
    override func mouseExited(with event: NSEvent) { bajoCursor = false }

    override func draw(_ dirtyRect: NSRect) {
        let caja = bounds.insetBy(dx: 3, dy: 3)
        if isEnabled, rol == .primario {
            TokensHoja.acento.withAlphaComponent(bajoCursor && !isHighlighted ? 0.9 : 1).setFill()
            caja.fill()
            if isHighlighted {
                NSColor.black.withAlphaComponent(0.14).setFill()
                caja.fill(using: .sourceOver)
            }
        } else {
            if !isEnabled || isHighlighted || bajoCursor {
                (isEnabled ? TokensHoja.rellenoHover : TokensHoja.relleno).setFill()
                caja.fill()
            }
            TokensHoja.bordeControl.setStroke()
            NSBezierPath(rect: caja.insetBy(dx: 0.5, dy: 0.5)).stroke()
        }
        if window?.firstResponder === self {
            TokensHoja.acento.setStroke()
            let aro = NSBezierPath(rect: bounds.insetBy(dx: 1, dy: 1))
            aro.lineWidth = 2
            aro.stroke()
        }
        let color = isEnabled
            ? (rol == .primario ? TokensHoja.textoSobreAcento : TokensHoja.texto)
            : TokensHoja.textoSecundario
        let rotulo = NSAttributedString(string: title, attributes: [
            .font: TokensHoja.fuente(TokensHoja.mono, 12), .foregroundColor: color,
        ])
        let tamaño = rotulo.size()
        rotulo.draw(at: NSPoint(x: caja.midX - tamaño.width / 2, y: caja.midY - tamaño.height / 2))
    }
}

/// La extensión lleva su propia copia de las fuentes y las registra solo para su proceso.
enum FuentesHojaCompartir {
    private static let archivos = ["OpenTUIMono-Regular.ttf", "Inter-Regular.ttf"]

    static func registrar() {
        for archivo in archivos {
            let nombre = String(archivo.dropLast(4))
            guard let url = Bundle.main.url(forResource: nombre, withExtension: "ttf") else { continue }
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
    }
}
