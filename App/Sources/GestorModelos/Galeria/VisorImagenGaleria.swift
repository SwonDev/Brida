import AppKit
import Foundation
import SwiftUI

/// Visor local con zoom y desplazamiento nativos de macOS.
struct VisorImagenGaleria: View {
    let ruta: String
    let descripcion: String

    @State private var imagen: NSImage?
    @State private var fallo = false
    @State private var siguienteId = 0
    @State private var comando: ComandoZoomGaleria?

    var body: some View {
        VStack(spacing: 0) {
            barraZoom
            ReglaBrida(color: Estilo.linea)
            contenido
                .frame(maxWidth: .infinity)
                .frame(height: 440)
                .background(Estilo.relleno)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(TextosZona02b.texto("zona02b.galeriavisorimagengaleriaswift.001"))
        .task(id: ruta) { await cargarImagen() }
    }

    private var barraZoom: some View {
        HStack(spacing: Estilo.espacioControl) {
            Button { enviar(.alejar) } label: { IconoPixel(.alejar) }
                .buttonStyle(.bridaSecundario)
                .accessibilityLabel(TextosZona02b.texto("zona02b.galeriavisorimagengaleriaswift.002"))
                .tooltipBrida(TextosZona02b.texto("zona02b.galeriavisorimagengaleriaswift.002"))
                .disabled(imagen == nil)
            Button { enviar(.acercar) } label: { IconoPixel(.acercar) }
                .buttonStyle(.bridaSecundario)
                .accessibilityLabel(TextosZona02b.texto("zona02b.galeriavisorimagengaleriaswift.003"))
                .tooltipBrida(TextosZona02b.texto("zona02b.galeriavisorimagengaleriaswift.003"))
                .disabled(imagen == nil)
            Button(TextosZona02b.texto("zona02b.galeriavisorimagengaleriaswift.004")) { enviar(.encajar) }
                .buttonStyle(.bridaSecundario)
                .accessibilityLabel(TextosZona02b.texto("zona02b.galeriavisorimagengaleriaswift.005"))
                .tooltipBrida(TextosZona02b.texto("zona02b.galeriavisorimagengaleriaswift.006"))
                .disabled(imagen == nil)
            Spacer(minLength: Estilo.espacioControl)
            Text(TextosZona02b.texto("zona02b.galeriavisorimagengaleriaswift.007"))
                .font(Estilo.ayuda)
                .foregroundStyle(Estilo.textoSecundario)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, Estilo.espacioControl)
        .padding(.vertical, 6)
        .background(Estilo.superficie)
    }

    @ViewBuilder
    private var contenido: some View {
        if let imagen {
            VisorImagenAppKit(ruta: ruta, imagen: imagen, descripcion: descripcion, comando: comando)
                .accessibilityLabel(descripcion)
        } else if fallo {
            VStack(spacing: Estilo.espacioControl) {
                IconoPixel(.imagenNoDisponible, tamano: .grande)
                    .foregroundStyle(Estilo.iconoTerciario)
                Text(TextosZona02b.texto("zona02b.galeriavisorimagengaleriaswift.008"))
                    .font(Estilo.cuerpo)
                    .foregroundStyle(Estilo.textoSecundario)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            Text(TextosZona02b.texto("zona02b.galeriavisorimagengaleriaswift.009"))
                .font(Estilo.ayuda)
                .foregroundStyle(Estilo.textoSecundario)
                .accessibilityAddTraits(.updatesFrequently)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func enviar(_ tipo: TipoComandoZoomGaleria) {
        siguienteId += 1
        comando = ComandoZoomGaleria(id: siguienteId, tipo: tipo)
    }

    private func cargarImagen() async {
        imagen = nil
        fallo = false
        let ruta = self.ruta
        let miniatura = await Task.detached(priority: .userInitiated) {
            GaleriaGeneraciones.miniatura(URL(fileURLWithPath: ruta), lado: 4096)
        }.value
        guard !Task.isCancelled else { return }
        if let miniatura {
            imagen = NSImage(cgImage: miniatura, size: NSSize(width: miniatura.width, height: miniatura.height))
        } else {
            fallo = true
        }
    }
}

private enum TipoComandoZoomGaleria: Equatable {
    case acercar
    case alejar
    case encajar
}

private struct ComandoZoomGaleria: Equatable {
    let id: Int
    let tipo: TipoComandoZoomGaleria
}

/// Reglas compartidas por los controles, los gestos y las pruebas.
enum ZoomGaleria {
    static let minimo: CGFloat = 0.01
    static let maximo: CGFloat = 8
    static let factor: CGFloat = 1.25
    static let teclaCero: UInt16 = 29
    static let teclaCeroNumerica: UInt16 = 82

    static func limitar(_ escala: CGFloat) -> CGFloat {
        guard escala.isFinite else { return 1 }
        return min(maximo, max(minimo, escala))
    }

    static func escalaDeEncaje(contenido: CGSize, visor: CGSize) -> CGFloat {
        guard contenido.width > 0, contenido.height > 0,
              visor.width > 0, visor.height > 0 else { return 1 }
        return limitar(min(visor.width / contenido.width, visor.height / contenido.height))
    }

    static func cambio(actual: CGFloat, acercar: Bool) -> CGFloat {
        limitar(acercar ? actual * factor : actual / factor)
    }

    static func escalaTrasDobleToque(actual: CGFloat, encaje: CGFloat) -> CGFloat {
        if abs(actual - encaje) <= 0.02 {
            return limitar(max(1, encaje * 2))
        }
        return limitar(encaje)
    }

    static func estaEncajada(actual: CGFloat, encaje: CGFloat) -> Bool {
        abs(actual - encaje) <= 0.02
    }

    static func esAtajoEncajar(caracteres: String?, tecla: UInt16) -> Bool {
        caracteres == "0" || tecla == teclaCero || tecla == teclaCeroNumerica
    }
}

private struct VisorImagenAppKit: NSViewRepresentable {
    let ruta: String
    let imagen: NSImage
    let descripcion: String
    let comando: ComandoZoomGaleria?

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> ScrollImagenGaleria {
        let scrollView = ScrollImagenGaleria(frame: .zero)
        let imageView = ImagenArrastrableGaleria(frame: .zero)
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.isEditable = false
        scrollView.documentView = imageView
        context.coordinator.imageView = imageView
        instalarImagen(imageView, en: scrollView, coordinator: context.coordinator)
        return scrollView
    }

    func updateNSView(_ scrollView: ScrollImagenGaleria, context: Context) {
        guard let imageView = context.coordinator.imageView else { return }
        if context.coordinator.ruta != ruta || context.coordinator.imagen !== imagen {
            instalarImagen(imageView, en: scrollView, coordinator: context.coordinator)
        }
        if let comando, context.coordinator.ultimoComando != comando.id {
            context.coordinator.ultimoComando = comando.id
            scrollView.aplicar(comando.tipo)
        }
    }

    private func instalarImagen(_ imageView: ImagenArrastrableGaleria,
                                en scrollView: ScrollImagenGaleria,
                                coordinator: Coordinator) {
        imageView.image = imagen
        imageView.setAccessibilityLabel(descripcion)
        let tamano = imagen.size
        imageView.setFrameSize(tamano)
        imageView.setBoundsSize(tamano)
        coordinator.ruta = ruta
        coordinator.imagen = imagen
        scrollView.reiniciarEncaje()
    }

    @MainActor
    final class Coordinator {
        var imageView: ImagenArrastrableGaleria?
        var ruta: String?
        var imagen: NSImage?
        var ultimoComando = 0
    }
}

@MainActor
private final class ScrollImagenGaleria: NSScrollView {
    private(set) var escalaEncaje: CGFloat = 1
    private(set) var estaEncajada = true
    private var tamanoVisor: CGSize = .zero

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configurar()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configurar()
    }

    private func configurar() {
        let clip = ClipCentradoImagenGaleria()
        clip.drawsBackground = false
        contentView = clip
        allowsMagnification = true
        minMagnification = ZoomGaleria.minimo
        maxMagnification = ZoomGaleria.maximo
        hasHorizontalScroller = true
        hasVerticalScroller = true
        autohidesScrollers = true
        scrollerStyle = .overlay
        drawsBackground = false
        NotificationCenter.default.addObserver(
            self, selector: #selector(inicioMagnificacion),
            name: NSScrollView.willStartLiveMagnifyNotification, object: self)
        NotificationCenter.default.addObserver(
            self, selector: #selector(finMagnificacion),
            name: NSScrollView.didEndLiveMagnifyNotification, object: self)
    }

    override func layout() {
        super.layout()
        guard let documentView,
              documentView.frame.width > 0, documentView.frame.height > 0 else { return }
        let tamano = contentView.frame.size
        guard tamano.width > 0, tamano.height > 0, tamano != tamanoVisor else { return }
        let conservarEncaje = estaEncajada
        tamanoVisor = tamano
        actualizarEscalaEncaje()
        if conservarEncaje { encajar() }
    }

    func reiniciarEncaje() {
        estaEncajada = true
        escalaEncaje = 1
        tamanoVisor = .zero
        needsLayout = true
    }

    func aplicar(_ tipo: TipoComandoZoomGaleria) {
        switch tipo {
        case .acercar:
            cambiarZoom(acercar: true)
        case .alejar:
            cambiarZoom(acercar: false)
        case .encajar:
            encajar()
        }
    }

    func encajar() {
        guard let documentView,
              documentView.frame.width > 0, documentView.frame.height > 0,
              contentView.frame.width > 0, contentView.frame.height > 0 else { return }
        magnify(toFit: documentView.bounds)
        escalaEncaje = magnification
        estaEncajada = true
        centrarContenido()
    }

    private func centrarContenido() {
        let ajustado = contentView.constrainBoundsRect(contentView.bounds)
        contentView.scroll(to: ajustado.origin)
        reflectScrolledClipView(contentView)
    }

    func alternarDobleToque(en puntoVentana: NSPoint, desde imageView: NSView) {
        let escala = ZoomGaleria.escalaTrasDobleToque(actual: magnification, encaje: escalaEncaje)
        if ZoomGaleria.estaEncajada(actual: escala, encaje: escalaEncaje) {
            encajar()
            return
        }
        let punto = imageView.convert(puntoVentana, from: nil)
        setMagnification(escala, centeredAt: punto)
        estaEncajada = false
    }

    @objc private func inicioMagnificacion(_ notificacion: Notification) {
        estaEncajada = false
    }

    @objc private func finMagnificacion(_ notificacion: Notification) {
        estaEncajada = ZoomGaleria.estaEncajada(actual: magnification, encaje: escalaEncaje)
    }

    private func cambiarZoom(acercar: Bool) {
        let escala = ZoomGaleria.cambio(actual: magnification, acercar: acercar)
        guard abs(escala - magnification) > 0.001 else { return }
        setMagnification(escala, centeredAt: puntoCentral)
        estaEncajada = ZoomGaleria.estaEncajada(actual: escala, encaje: escalaEncaje)
    }

    private var puntoCentral: NSPoint {
        guard let documentView else { return .zero }
        return NSPoint(x: documentView.bounds.midX, y: documentView.bounds.midY)
    }

    private func actualizarEscalaEncaje() {
        guard let documentView else { return }
        escalaEncaje = ZoomGaleria.escalaDeEncaje(contenido: documentView.frame.size,
                                                  visor: contentView.frame.size)
    }
}

/// ClipView que centra la imagen en el área disponible cuando cabe entera (p. ej. al «Encajar»).
@MainActor
private final class ClipCentradoImagenGaleria: NSClipView {
    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var rect = super.constrainBoundsRect(proposedBounds)
        guard let doc = documentView else { return rect }
        if rect.width > doc.frame.width {
            rect.origin.x = (doc.frame.width - rect.width) / 2
        }
        if rect.height > doc.frame.height {
            rect.origin.y = (doc.frame.height - rect.height) / 2
        }
        return rect
    }
}

@MainActor
private final class ImagenArrastrableGaleria: NSImageView {
    private var puntoInicial: NSPoint?
    private var origenInicial: NSPoint?
    private var cursorCerrado = false

    override var acceptsFirstResponder: Bool { true }

    override func mouseDown(with event: NSEvent) {
        guard let visor = enclosingScrollView as? ScrollImagenGaleria else {
            super.mouseDown(with: event)
            return
        }
        window?.makeFirstResponder(self)
        if event.clickCount == 2 {
            visor.alternarDobleToque(en: event.locationInWindow, desde: self)
            return
        }

        puntoInicial = event.locationInWindow
        origenInicial = visor.contentView.bounds.origin
        if visor.magnification > visor.escalaEncaje + 0.02 {
            NSCursor.closedHand.push()
            cursorCerrado = true
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let visor = enclosingScrollView as? ScrollImagenGaleria,
              visor.magnification > visor.escalaEncaje + 0.02,
              let puntoInicial, let origenInicial,
              let documentView = visor.documentView else { return }
        let escala = max(ZoomGaleria.minimo, visor.magnification)
        let deltaX = (event.locationInWindow.x - puntoInicial.x) / escala
        let deltaY = (event.locationInWindow.y - puntoInicial.y) / escala
        let visible = visor.contentView.bounds.size
        let maxX = max(0, documentView.frame.width - visible.width)
        let maxY = max(0, documentView.frame.height - visible.height)
        let origen = NSPoint(x: min(max(0, origenInicial.x - deltaX), maxX),
                             y: min(max(0, origenInicial.y - deltaY), maxY))
        visor.contentView.scroll(to: origen)
        visor.reflectScrolledClipView(visor.contentView)
    }

    override func mouseUp(with event: NSEvent) {
        if cursorCerrado {
            NSCursor.pop()
            cursorCerrado = false
        }
        puntoInicial = nil
        origenInicial = nil
    }

    override func smartMagnify(with event: NSEvent) {
        (enclosingScrollView as? ScrollImagenGaleria)?
            .alternarDobleToque(en: event.locationInWindow, desde: self)
    }

    override func keyDown(with event: NSEvent) {
        if ZoomGaleria.esAtajoEncajar(caracteres: event.charactersIgnoringModifiers, tecla: event.keyCode) {
            (enclosingScrollView as? ScrollImagenGaleria)?.encajar()
        } else {
            super.keyDown(with: event)
        }
    }
}
