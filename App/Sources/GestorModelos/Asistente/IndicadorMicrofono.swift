//
//  IndicadorMicrofono.swift — en la barra de menús, que el micrófono está abierto
//
//  Con otra app delante, la conversación sigue: aquí se ve y con un clic se termina. Lo pone la propia Brida, que es quien tiene el
//  micrófono, y no el ayudante de la barra: si Brida se cae, macOS lo retira con ella y nunca queda diciendo que escucha.
//

import AppKit
import GestorModelosCore

/// Quién enseña que el micrófono está abierto.
protocol IndicadorMicrofono: AnyObject {
    func mostrar(alPulsar: @escaping () -> Void)
    func quitar()
}

final class IndicadorMicrofonoBarra: NSObject, IndicadorMicrofono {
    private var elemento: NSStatusItem?
    private var alPulsar: () -> Void = {}

    func mostrar(alPulsar: @escaping () -> Void) {
        self.alPulsar = alPulsar
        let elemento = elemento ?? NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        self.elemento = elemento
        guard let boton = elemento.button else { return }
        Self.vestir(boton)
        boton.target = self
        boton.action = #selector(pulsado)
    }

    func quitar() {
        if let elemento { NSStatusBar.system.removeStatusItem(elemento) }
        elemento = nil
        alPulsar = {}
    }

    @objc private func pulsado() { alPulsar() }

    /// El icono y las palabras. macOS los pinta del color de la barra, clara u oscura.
    static func vestir(_ boton: NSButton) {
        boton.image = icono(Estilo.ficha.iconos)
        boton.imagePosition = .imageLeading
        boton.title = TextosZona02a.t("voz.asistente.barra.rotulo")
        boton.font = NSStatusBarButton().font   // la de la barra de menús
        boton.toolTip = TextosZona02a.t("voz.asistente.barra.terminar")
        boton.setAccessibilityLabel(TextosZona02a.t("voz.asistente.barra.escuchando"))
        boton.setAccessibilityHelp(TextosZona02a.t("voz.asistente.barra.terminar"))
    }

    /// El micrófono del juego de iconos elegido, al tamaño en que cada uno se dibuja junto a un texto.
    static func icono(_ estilo: EstiloIconos) -> NSImage? {
        let lado = estilo == .pixel ? 12 : 16
        // De uno a tres píxeles por punto: nítido en cualquier pantalla.
        guard let datos = IconoRaster.leerDatosDesdeBundle(para: .generarVoz, estilo: estilo) else { return nil }
        let imagen = NSImage(size: NSSize(width: lado, height: lado))
        for escala in 1...3 {
            guard let dibujo = IconoRaster.rasterizar(datos: datos, lado: lado * escala) else { continue }
            let copia = NSBitmapImageRep(cgImage: dibujo)
            copia.size = imagen.size
            imagen.addRepresentation(copia)
        }
        guard !imagen.representations.isEmpty else { return nil }
        imagen.isTemplate = true
        return imagen
    }
}
