//
//  CampoTextoNativoBrida.swift — campo de una línea que no pierde ningún cambio
//
//  `TextField` de SwiftUI no refleja en su binding un valor escrito por la API
//  de accesibilidad (`AXValue`): el campo mostraba la consulta y la búsqueda
//  salía vacía, con el catálogo por defecto como si respondiera a esa consulta.
//  Este campo publica todo cambio —tecleo, pegado o accesibilidad— antes de que
//  la vista lea el texto al enviar.
//

import AppKit
import SwiftUI

/// Decisión de reconciliación entre el texto que guarda la vista y el que muestra el campo nativo.
nonisolated enum DecisionTextoCampoNativo: Equatable {
    case sinCambios
    case escribirControl(String)
    case publicarEnBinding(String)
}

/// Manda la fuente que cambió desde la última pintura: un cambio externo (limpiar, restaurar,
/// enviar) se escribe en el control; mientras la vista repite su valor, el control es la verdad
/// (tecleo o borrado) y se publica en el binding. Así un binding atrasado no pierde la última
/// pulsación ni restaura una letra borrada.
nonisolated func decidirTextoCampoNativo(texto: String, textoAnterior: String?,
                                         valorControl: String) -> DecisionTextoCampoNativo {
    if texto != (textoAnterior ?? texto) {
        return valorControl == texto ? .sinCambios : .escribirControl(texto)
    }
    if valorControl != texto {
        return .publicarEnBinding(valorControl)
    }
    return .sinCambios
}

/// El texto con cada salto de línea cambiado por un espacio; `nil` si ya cabía en una línea. Mismo largo, para que el
/// cursor no se mueva. Función pura (pruebas).
func textoEnUnaLinea(_ texto: String) -> String? {
    let unidades = Array(texto.utf16)
    let saltos: Set<UInt16> = [0x0A, 0x0B, 0x0C, 0x0D, 0x85, 0x2028, 0x2029]
    guard unidades.contains(where: saltos.contains) else { return nil }
    return String(decoding: unidades.map { saltos.contains($0) ? 0x20 : $0 }, as: UTF16.self)
}

/// Puente hacia el control vivo: al enviar se lee lo que el campo muestra,
/// aunque el valor haya llegado por accesibilidad sin pasar por el binding.
final class PuenteCampoNativoBrida: @unchecked Sendable {
    weak var campo: NSTextField?

    /// Texto que el control muestra ahora; `nil` si aún no existe.
    @MainActor func valorActual() -> String? { campo?.stringValue }
}

struct CampoTextoNativoBrida: NSViewRepresentable {
    @Binding var texto: String
    let indicacion: String
    var identificador: String?
    var puente: PuenteCampoNativoBrida?
    /// Puntos base del rol; el tamaño efectivo sigue al ajuste de texto de la app.
    var tamano: CGFloat = 13
    /// Verdadero mientras la ayuda técnica pide el foco.
    var focoPedido: Bool = false
    var alCambiarFoco: ((Bool) -> Void)?
    var alEnviar: (() -> Void)?
    /// Escape en el campo: si se da, el campo se queda con la tecla y la acción decide.
    var alCancelar: (() -> Void)?
    /// Retorno con sus modificadores (Mayúsculas va hacia atrás). Si se da, manda sobre `alEnviar`.
    var alEnviarConModificadores: ((NSEvent.ModifierFlags) -> Void)?

    /// Un campo de una línea, sin adornos de macOS y con la letra centrada.
    static func preparar(_ campo: CampoNativoBrida) {
        // Antes que nada: cambiar la celda borra lo que ya se le hubiera dicho al campo.
        campo.cell = CeldaCentradaBrida(textCell: "")
        campo.isBordered = false
        campo.isBezeled = false
        campo.drawsBackground = false
        campo.focusRingType = .none
        campo.isEditable = true
        campo.isSelectable = true
        // Sin `usesSingleLineMode`: ese modo clava la línea de base a 13 puntos de arriba, sea cual sea la letra.
        campo.usesSingleLineMode = false
        campo.lineBreakMode = .byTruncatingTail
        campo.cell?.isScrollable = true
        campo.cell?.wraps = false
    }

    func makeNSView(context: Context) -> CampoNativoBrida {
        let campo = CampoNativoBrida()
        Self.preparar(campo)
        if let identificador { campo.identifier = NSUserInterfaceItemIdentifier(identificador) }
        campo.delegate = context.coordinator
        campo.setContentHuggingPriority(.defaultLow, for: .horizontal)
        campo.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        campo.stringValue = texto
        puente?.campo = campo
        let coordinador = context.coordinator
        coordinador.ultimoEscrito = texto
        coordinador.ultimoDelBinding = texto
        campo.alCambiarValor = { [weak coordinador] valor in
            guard let coordinador else { return }
            coordinador.ultimoEscrito = valor
            if coordinador.texto.wrappedValue != valor { coordinador.texto.wrappedValue = valor }
        }
        campo.alTomarElFoco = { [weak coordinador] in coordinador?.focoRecibido() }
        return campo
    }

    func updateNSView(_ campo: CampoNativoBrida, context: Context) {
        let coordinador = context.coordinator
        coordinador.texto = $texto
        coordinador.alCambiarFoco = alCambiarFoco
        coordinador.alEnviar = alEnviar
        coordinador.alCancelar = alCancelar
        coordinador.alEnviarConModificadores = alEnviarConModificadores
        campo.aplicarEstilo(indicacion: indicacion, tamano: tamano)
        puente?.campo = campo
        // Dos fuentes pueden cambiar el texto: la vista (borrar, restaurar, enviar) y el
        // propio control (tecleo o accesibilidad). Manda la que cambió desde la última
        // pintura: mientras la vista repite el mismo valor, el control es la verdad y no
        // se reescribe (reescribirlo con un binding atrasado perdía la última pulsación).
        let decision = decidirTextoCampoNativo(texto: texto,
                                               textoAnterior: coordinador.ultimoDelBinding,
                                               valorControl: campo.stringValue)
        coordinador.ultimoDelBinding = texto
        switch decision {
        case .sinCambios:
            break
        case .escribirControl(let nuevo):
            campo.stringValue = nuevo
            coordinador.ultimoEscrito = nuevo
        case .publicarEnBinding(let delCampo):
            coordinador.ultimoEscrito = delCampo
            DispatchQueue.main.async { [coordinador] in
                if coordinador.texto.wrappedValue != delCampo {
                    coordinador.texto.wrappedValue = delCampo
                }
            }
        }
        let ventana = campo.window
        let editor = campo.currentEditor()
        let yaEnFoco = editor != nil && ventana?.firstResponder === editor
        campo.focoPendiente = focoPedido && !yaEnFoco
        if focoPedido, let ventana, ventana.isKeyWindow, !yaEnFoco,
           ventana.makeFirstResponder(campo) {
            campo.focoPendiente = false
            campo.avisarSiTomaElTeclado()
        }
    }

    func makeCoordinator() -> Coordinador { Coordinador(texto: $texto) }

    @MainActor
    final class Coordinador: NSObject, NSTextFieldDelegate {
        var texto: Binding<String>
        /// Último valor del binding que vio `updateNSView`; distingue un cambio de la vista de un tecleo.
        var ultimoDelBinding: String?
        /// Último valor que esta vista escribió en el control.
        var ultimoEscrito = ""
        var alCambiarFoco: ((Bool) -> Void)?
        var alEnviar: (() -> Void)?
        var alCancelar: (() -> Void)?
        var alEnviarConModificadores: ((NSEvent.ModifierFlags) -> Void)?
        /// Flechas arriba y abajo cuando hay un menú de sugerencias abierto; devuelve true si lo usó.
        var alMoverSugerencia: ((Int) -> Bool)?
        /// Retorno con sugerencias abiertas; devuelve true si eligió una en vez de enviar.
        var alConfirmarSugerencia: (() -> Bool)?
        /// El compositor admite saltos de línea con ⇧Retorno y con ⌥Retorno.
        var permiteSaltoDeLinea = false
        /// Último foco avisado a la vista: evita avisar dos veces cuando AppKit
        /// también pasa por el delegado.
        private var ultimoFocoAvisado: Bool?

        init(texto: Binding<String>) {
            self.texto = texto
        }

        nonisolated static func saltaDeLinea(_ teclas: NSEvent.ModifierFlags) -> Bool {
            !teclas.isDisjoint(with: [.shift, .option])
        }

        func controlTextDidChange(_ aviso: Notification) {
            guard let campo = aviso.object as? NSTextField else { return }
            if !permiteSaltoDeLinea, let editor = campo.currentEditor(), let corrido = textoEnUnaLinea(editor.string) {
                // Lo pegado con saltos se queda en una línea, con el cursor donde estaba.
                let cursor = editor.selectedRange
                editor.string = corrido
                editor.selectedRange = cursor
            }
            ultimoEscrito = campo.stringValue
            // Un campo que crece hasta N líneas recalcula su alto con cada cambio.
            campo.invalidateIntrinsicContentSize()
            if texto.wrappedValue != campo.stringValue { texto.wrappedValue = campo.stringValue }
        }

        func controlTextDidBeginEditing(_ aviso: Notification) { avisarFoco(true) }

        /// El campo tomó el foco por código: AppKit no llama a `controlTextDidBeginEditing`.
        func focoRecibido() { avisarFoco(true) }

        private func avisarFoco(_ activo: Bool) {
            guard ultimoFocoAvisado != activo else { return }
            ultimoFocoAvisado = activo
            alCambiarFoco?(activo)
        }

        func controlTextDidEndEditing(_ aviso: Notification) {
            // Cierra la edición con lo que el campo muestra: un último cambio puede no haber
            // llegado al binding y la búsqueda guardada no coincidiría con el texto visible.
            if let campo = aviso.object as? NSTextField, texto.wrappedValue != campo.stringValue {
                texto.wrappedValue = campo.stringValue
            }
            avisarFoco(false)
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            if selector == #selector(NSResponder.cancelOperation(_:)) {
                guard let alCancelar else { return false }
                alCancelar()
                return true
            }
            if selector == #selector(NSResponder.moveUp(_:)) {
                return alMoverSugerencia?(-1) == true
            }
            if selector == #selector(NSResponder.moveDown(_:)) {
                return alMoverSugerencia?(1) == true
            }
            guard selector == #selector(NSResponder.insertNewline(_:)) else { return false }
            // ⇧Retorno y ⌥Retorno añaden una línea; solo Retorno envía o elige la sugerencia resaltada.
            if permiteSaltoDeLinea, Self.saltaDeLinea(NSApp?.currentEvent?.modifierFlags ?? []) {
                textView.insertNewlineIgnoringFieldEditor(nil)
                return true
            }
            if alConfirmarSugerencia?() == true { return true }
            if let alEnviarConModificadores {
                alEnviarConModificadores(NSApp?.currentEvent?.modifierFlags ?? [])
            } else {
                alEnviar?()
            }
            return true
        }
    }
}

/// `NSTextField` que avisa al modelo también cuando el valor llega por
/// accesibilidad: AppKit aplica `AXValue` con `setStringValue:`, sin delegado.
@MainActor
class CampoNativoBrida: NSTextField {
    var alCambiarValor: ((String) -> Void)?
    /// Avisa que el campo tomó el foco por código, cuando AppKit no pasa por el delegado.
    var alTomarElFoco: (() -> Void)?
    /// Se pidió el foco y el control aún no estaba en una ventana. Al montarse,
    /// `viewDidMoveToWindow` lo reclama: en una hoja superpuesta el primer
    /// `updateNSView` llega antes de que exista la ventana.
    var focoPendiente = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard focoPendiente, let ventana = window, ventana.isKeyWindow else { return }
        if let editor = currentEditor(), ventana.firstResponder === editor {
            focoPendiente = false
            return
        }
        if ventana.makeFirstResponder(self) {
            focoPendiente = false
            avisarSiTomaElTeclado()
        }
    }

    /// Avisa del foco en el siguiente giro del bucle principal: se llama desde
    /// `updateNSView`, y cambiar estado de SwiftUI durante la actualización no se admite.
    /// Comprueba que el campo siga con el teclado antes de avisar.
    func avisarSiTomaElTeclado() {
        DispatchQueue.main.async { [weak self] in
            guard let self, let ventana = self.window, let editor = self.currentEditor(),
                  ventana.firstResponder === editor else { return }
            self.alTomarElFoco?()
        }
    }

    /// El cursor, en el acento del estilo: el de macOS es el de la app y en casi ningún estilo casa.
    override func becomeFirstResponder() -> Bool {
        let recibe = super.becomeFirstResponder()
        (currentEditor() as? NSTextView)?.insertionPointColor = NSColor(Estilo.acento)
        return recibe
    }

    override var stringValue: String {
        get { super.stringValue }
        set {
            let previo = super.stringValue
            super.stringValue = newValue
            guard previo != newValue else { return }
            invalidateIntrinsicContentSize()
            alCambiarValor?(newValue)
        }
    }

    /// AppKit entrega `AXValue` por aquí. En un campo con ajuste de línea no
    /// toca `stringValue`: el texto quedaba solo en la capa de accesibilidad y
    /// el modelo seguía viendo el campo vacío. Se escribe en el control para
    /// que lo que se ve, lo que se anuncia y lo que se envía sean lo mismo.
    override func setAccessibilityValue(_ accessibilityValue: Any?) {
        super.setAccessibilityValue(accessibilityValue)
        guard let valor = accessibilityValue as? String, stringValue != valor else { return }
        stringValue = valor
    }

    func aplicarEstilo(indicacion: String, tamano: CGFloat) {
        let fuente = Estilo.nsMono(tamano)
        font = fuente
        textColor = NSColor(Estilo.texto)
        // Un punto y medio más allá del cursor, que si no pisa la primera letra.
        let parrafo = NSMutableParagraphStyle()
        parrafo.firstLineHeadIndent = 1.5
        parrafo.lineBreakMode = .byTruncatingTail
        placeholderAttributedString = NSAttributedString(
            string: indicacion,
            attributes: [.font: Estilo.nsEjemplo(tamano), .foregroundColor: NSColor(Estilo.textoSecundario),
                         .paragraphStyle: parrafo]
        )
    }
}

/// Celda de una línea que centra lo que se ve de la letra, no su caja: cada familia reparte de otra manera el aire de
/// arriba y de abajo, y con letra grande el texto quedaba más alto que el icono de al lado.
final class CeldaCentradaBrida: NSTextFieldCell {
    private var colocada = false

    /// Dónde empieza la línea para que el centro de las mayúsculas caiga en el del campo. Función pura (pruebas).
    nonisolated static func inicio(alto: CGFloat, ascendente: CGFloat, mayuscula: CGFloat) -> CGFloat {
        (alto / 2 - ascendente + mayuscula / 2).rounded()
    }

    private func centrado(_ marco: NSRect) -> NSRect {
        guard let font else { return marco }
        var centrado = marco
        centrado.origin.y += Self.inicio(alto: marco.height, ascendente: font.ascender, mayuscula: font.capHeight)
        centrado.size.height = ceil(font.ascender - font.descender + font.leading)
        return centrado
    }

    override func drawingRect(forBounds marco: NSRect) -> NSRect {
        colocada ? marco : centrado(super.drawingRect(forBounds: marco))
    }

    /// El editor de texto recibe el mismo sitio que ocupa la letra cuando no se edita: al enfocar no salta.
    private func conSitio(_ marco: NSRect, _ hacer: (NSRect) -> Void) {
        let sitio = drawingRect(forBounds: marco)
        colocada = true
        hacer(sitio)
        colocada = false
    }

    override func edit(withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText, delegate: Any?, event: NSEvent?) {
        conSitio(rect) { super.edit(withFrame: $0, in: controlView, editor: textObj, delegate: delegate, event: event) }
    }

    override func select(withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText, delegate: Any?,
                         start selStart: Int, length selLength: Int) {
        conSitio(rect) {
            super.select(withFrame: $0, in: controlView, editor: textObj, delegate: delegate, start: selStart, length: selLength)
        }
    }

    /// Aire para que ninguna familia pierda un acento ni una cola al centrarla.
    override func cellSize(forBounds rect: NSRect) -> NSSize {
        var medida = super.cellSize(forBounds: rect)
        medida.height += 4
        return medida
    }
}

/// `NSTextField` multilínea del compositor: crece hasta `maximoLineas` y
/// publica cada cambio por el mismo camino que el campo de búsqueda.
@MainActor
final class CampoNativoMultilineaBrida: CampoNativoBrida {
    var maximoLineas = 4
    /// Lo que se pega y no es un texto que quepa. Devuelve true si se ha hecho cargo.
    var alPegar: (() -> Bool)?
    private var ultimoAncho: CGFloat = 0

    /// El editor de una línea solo sabe pegar texto: ⌘V se mira antes de que le llegue.
    override func performKeyEquivalent(with evento: NSEvent) -> Bool {
        if let alPegar, evento.type == .keyDown, evento.charactersIgnoringModifiers?.lowercased() == "v",
           evento.modifierFlags.intersection([.command, .shift, .option, .control]) == .command,
           let editor = currentEditor(), window?.firstResponder === editor, alPegar() { return true }
        return super.performKeyEquivalent(with: evento)
    }

    override var intrinsicContentSize: NSSize {
        let altoLinea = ceil(font?.boundingRectForFont.height ?? 16)
        let ancho = ultimoAncho > 4 ? ultimoAncho : bounds.width
        guard let cell, ancho > 4 else {
            return NSSize(width: NSView.noIntrinsicMetric, height: altoLinea + 2)
        }
        let medida = cell.cellSize(forBounds: NSRect(x: 0, y: 0, width: ancho,
                                                     height: .greatestFiniteMagnitude))
        let maximo = altoLinea * CGFloat(maximoLineas) + 4
        return NSSize(width: NSView.noIntrinsicMetric,
                      height: min(max(ceil(medida.height) + 2, altoLinea + 2), maximo))
    }

    override func setFrameSize(_ nuevo: NSSize) {
        let cambiaAncho = abs(nuevo.width - ultimoAncho) > 0.5
        super.setFrameSize(nuevo)
        guard cambiaAncho else { return }
        ultimoAncho = nuevo.width
        invalidateIntrinsicContentSize()
    }

    override func layout() {
        super.layout()
        guard abs(bounds.width - ultimoAncho) > 0.5 else { return }
        ultimoAncho = bounds.width
        invalidateIntrinsicContentSize()
    }
}

/// Campo multilínea del compositor. Publica cada cambio —tecleo, pegado o
/// accesibilidad— en el binding antes de que la vista decida si puede enviar:
/// con `TextField(axis: .vertical)`, un valor escrito por `AXValue` quedaba a
/// la vista y «Pedir a Brida» seguía desactivado.
struct CampoTextoMultilineaNativoBrida: NSViewRepresentable {
    @Binding var texto: String
    let indicacion: String
    var puente: PuenteCampoNativoBrida?
    /// Puntos base del rol; el tamaño efectivo sigue al ajuste de texto de la app.
    var tamano: CGFloat = 13
    var maximoLineas = 4
    /// Verdadero mientras el menú de edición pide el foco.
    var focoPedido = false
    var alCambiarFoco: ((Bool) -> Void)?
    var alEnviar: (() -> Void)?
    var alMoverSugerencia: ((Int) -> Bool)?
    var alConfirmarSugerencia: (() -> Bool)?
    var alPegar: (() -> Bool)?

    func makeNSView(context: Context) -> CampoNativoMultilineaBrida {
        let campo = CampoNativoMultilineaBrida()
        campo.delegate = context.coordinator
        campo.isBordered = false
        campo.isBezeled = false
        campo.drawsBackground = false
        campo.focusRingType = .none
        campo.isEditable = true
        campo.isSelectable = true
        campo.usesSingleLineMode = false
        campo.lineBreakMode = .byWordWrapping
        campo.maximumNumberOfLines = maximoLineas
        campo.cell?.wraps = true
        campo.cell?.isScrollable = false
        campo.cell?.usesSingleLineMode = false
        campo.cell?.truncatesLastVisibleLine = false
        campo.setContentHuggingPriority(.defaultLow, for: .horizontal)
        campo.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        campo.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        campo.stringValue = texto
        puente?.campo = campo
        let coordinador = context.coordinator
        coordinador.permiteSaltoDeLinea = true
        coordinador.ultimoEscrito = texto
        coordinador.ultimoDelBinding = texto
        campo.alCambiarValor = { [weak coordinador] valor in
            guard let coordinador else { return }
            coordinador.ultimoEscrito = valor
            if coordinador.texto.wrappedValue != valor { coordinador.texto.wrappedValue = valor }
        }
        campo.alTomarElFoco = { [weak coordinador] in coordinador?.focoRecibido() }
        return campo
    }

    func updateNSView(_ campo: CampoNativoMultilineaBrida, context: Context) {
        let coordinador = context.coordinator
        coordinador.texto = $texto
        coordinador.alCambiarFoco = alCambiarFoco
        coordinador.alEnviar = alEnviar
        coordinador.alMoverSugerencia = alMoverSugerencia
        coordinador.alConfirmarSugerencia = alConfirmarSugerencia
        coordinador.permiteSaltoDeLinea = true
        campo.maximoLineas = maximoLineas
        campo.alPegar = alPegar
        campo.aplicarEstilo(indicacion: indicacion, tamano: tamano)
        puente?.campo = campo
        // Igual que el campo de búsqueda: manda la fuente que cambió desde la última
        // pintura. Mientras el binding repite su valor, el control es la verdad y no se
        // reescribe (un binding atrasado perdía la última pulsación al teclear).
        let decision = decidirTextoCampoNativo(texto: texto,
                                               textoAnterior: coordinador.ultimoDelBinding,
                                               valorControl: campo.stringValue)
        coordinador.ultimoDelBinding = texto
        switch decision {
        case .sinCambios:
            break
        case .escribirControl(let nuevo):
            campo.stringValue = nuevo
            coordinador.ultimoEscrito = nuevo
        case .publicarEnBinding(let delCampo):
            coordinador.ultimoEscrito = delCampo
            DispatchQueue.main.async { [coordinador] in
                if coordinador.texto.wrappedValue != delCampo {
                    coordinador.texto.wrappedValue = delCampo
                }
            }
        }
        campo.invalidateIntrinsicContentSize()
        let ventana = campo.window
        let editor = campo.currentEditor()
        let yaEnFoco = editor != nil && ventana?.firstResponder === editor
        campo.focoPendiente = focoPedido && !yaEnFoco
        if focoPedido, let ventana, ventana.isKeyWindow, !yaEnFoco,
           ventana.makeFirstResponder(campo) {
            campo.focoPendiente = false
            campo.avisarSiTomaElTeclado()
        }
    }

    func makeCoordinator() -> CampoTextoNativoBrida.Coordinador {
        CampoTextoNativoBrida.Coordinador(texto: $texto)
    }
}
