//
//  ContrasteTokensTests — contraste WCAG de los tokens que Brida pinta de
//  verdad, en todos los temas, claro y oscuro.
//
//  Lee los colores de `Estilo` y `TemaBrida` resueltos por AppKit en cada
//  apariencia; no copia tablas de hex. Así un cambio en Estilo.swift o en
//  TemasBrida.swift se evalúa sin tocar esta prueba, y un defecto como el del
//  atajo «⌘ Retorno» (texto fijo sobre un botón desactivado) queda en rojo.
//
//  Umbrales (DESIGN.md, «Color»): texto ≥ 4,5:1; iconos, controles y bordes
//  de control ≥ 3:1. `lineaFuerte` es separador decorativo y no entra.
//

import AppKit
import Foundation
import SwiftUI
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Contraste de tokens reales por tema", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct ContrasteTokensTests {
    typealias RGB = SIMD3<Double>

    /// Color tal como lo pinta AppKit en la apariencia indicada, en sRGB.
    static func rgb(_ color: Color, oscuro: Bool) -> RGB {
        var resultado = RGB(0, 0, 0)
        let apariencia = NSAppearance(named: oscuro ? .darkAqua : .aqua) ?? NSAppearance.currentDrawing()
        apariencia.performAsCurrentDrawingAppearance {
            let ns = NSColor(color).usingColorSpace(.sRGB) ?? .black
            resultado = RGB(Double(ns.redComponent), Double(ns.greenComponent), Double(ns.blueComponent))
        }
        return resultado
    }

    static func hex(_ valor: UInt32) -> RGB {
        RGB(Double((valor >> 16) & 0xFF), Double((valor >> 8) & 0xFF), Double(valor & 0xFF)) / 255
    }

    static func luminancia(_ c: RGB) -> Double {
        func lin(_ v: Double) -> Double { v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * lin(c.x) + 0.7152 * lin(c.y) + 0.0722 * lin(c.z)
    }

    static func razon(_ a: RGB, _ b: RGB) -> Double {
        let (la, lb) = (luminancia(a), luminancia(b))
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }

    /// Compone `sobre` con opacidad `alfa` sobre `bajo`, como SwiftUI en sRGB.
    static func componer(_ sobre: RGB, _ bajo: RGB, alfa: Double) -> RGB {
        sobre * alfa + bajo * (1 - alfa)
    }

    struct Par: CustomStringConvertible {
        let nombre: String
        let texto: RGB
        let fondo: RGB
        let nombreFondo: String
        let minimo: Double

        var razon: Double { ContrasteTokensTests.razon(texto, fondo) }

        var description: String {
            "\(nombre) sobre \(nombreFondo) = \(String(format: "%.2f", razon)) < \(minimo)"
        }
    }

    /// Fondos sobre los que se pinta algo: la escala, el tono del tema y los
    /// fotogramas del fondo animado (± ½/255 de ruido) en esa apariencia.
    static func fondos(_ tema: BaseEstilo, oscuro: Bool) -> [(String, RGB)] {
        var lista: [(String, RGB)] = [
            ("fondo", rgb(Estilo.fondo, oscuro: oscuro)),
            ("superficie", rgb(Estilo.superficie, oscuro: oscuro)),
            ("relleno", rgb(Estilo.relleno, oscuro: oscuro)),
            ("rellenoHover", rgb(Estilo.rellenoHover, oscuro: oscuro)),
            ("tono", hex(oscuro ? tema.ficha.paletas.oscuro.tono.hex : tema.ficha.paletas.claro.tono.hex)),
        ]
        let ruido = (oscuro ? 0.5 : -0.5) / 255
        for estilo in DibujoFondo.allCases {
            let t = ShaderBrida.colores(oscuro: oscuro, dibujo: estilo, tema: tema).tono
            let c = RGB(Double(t.x), Double(t.y), Double(t.z)) + RGB(repeating: ruido)
            lista.append(("fotograma \(estilo.rawValue)", c))
        }
        return lista
    }

    /// Todos los pares de texto, icono, control y botón de un tema y apariencia.
    /// Debe llamarse con `TemaActivo` ya fijado en `tema`, porque el acento se lee de él.
    static func pares(_ tema: BaseEstilo, oscuro: Bool) -> [Par] {
        func c(_ color: Color) -> RGB { rgb(color, oscuro: oscuro) }
        let listaFondos = fondos(tema, oscuro: oscuro)
        let acento = c(Estilo.acento)
        let sobreAcento = c(Estilo.textoSobreAcento)
        let velo = EstiloBotonBrida.veloPulsado
        var r: [Par] = []

        let textos: [(String, Color)] = [
            ("texto", Estilo.texto), ("textoEnfasis", Estilo.textoEnfasis),
            ("textoCuerpo", Estilo.textoCuerpo), ("textoSecundario", Estilo.textoSecundario),
            ("estadoActivo", Estilo.estadoActivo), ("estadoTrabajando", Estilo.estadoTrabajando),
            ("estadoError", Estilo.estadoError), ("estadoDesconocido", Estilo.estadoDesconocido),
        ]
        for (fn, fv) in listaFondos {
            for (nombre, token) in textos {
                r.append(Par(nombre: nombre, texto: c(token), fondo: fv, nombreFondo: fn, minimo: 4.5))
            }
            r.append(Par(nombre: "iconoTerciario", texto: c(Estilo.iconoTerciario), fondo: fv, nombreFondo: fn, minimo: 3))
            r.append(Par(nombre: "bordeControl", texto: c(Estilo.bordeControl), fondo: fv, nombreFondo: fn, minimo: 3))
            // El acento se pinta también como texto (26 usos de foregroundStyle(Estilo.acento)).
            r.append(Par(nombre: "acento · texto", texto: acento, fondo: fv, nombreFondo: fn, minimo: 4.5))
            r.append(Par(nombre: "acento · control y foco", texto: acento, fondo: fv, nombreFondo: fn, minimo: 3))
            // Desactivado: un único lenguaje para botones, casillas y menús (texto secundario y borde de control).
            r.append(Par(nombre: "desactivado · texto", texto: c(Estilo.textoDesactivado), fondo: fv, nombreFondo: fn, minimo: 4.5))
            r.append(Par(nombre: "desactivado · borde", texto: c(Estilo.bordeDesactivado), fondo: fv, nombreFondo: fn, minimo: 3))
        }

        // Primario: texto sobre acento en reposo, en hover (90 %) y pulsado (velo negro).
        r.append(Par(nombre: "primario · texto (reposo)", texto: sobreAcento, fondo: acento,
                     nombreFondo: "acento", minimo: 4.5))
        for (fn, fv) in listaFondos where fn == "fondo" || fn == "tono" {
            r.append(Par(nombre: "primario · texto (hover)", texto: sobreAcento,
                         fondo: componer(acento, fv, alfa: 0.9), nombreFondo: "acento hover sobre \(fn)", minimo: 4.5))
        }
        r.append(Par(nombre: "primario · texto (pulsado)", texto: sobreAcento,
                     fondo: acento * (1 - velo), nombreFondo: "acento pulsado", minimo: 4.5))

        // Atajo «⌘ Retorno» hereda el color del botón: activo y desactivado.
        r.append(Par(nombre: "atajo ⌘ Retorno (activo)", texto: sobreAcento, fondo: acento,
                     nombreFondo: "acento", minimo: 4.5))
        r.append(Par(nombre: "atajo ⌘ Retorno (desactivado)", texto: c(Estilo.textoSecundario),
                     fondo: c(Estilo.relleno), nombreFondo: "relleno", minimo: 4.5))

        // Destructivo: texto sobre estado de error, en reposo y pulsado.
        let error = c(Estilo.estadoError)
        r.append(Par(nombre: "destructivo · texto (reposo)", texto: sobreAcento, fondo: error,
                     nombreFondo: "estadoError", minimo: 4.5))
        r.append(Par(nombre: "destructivo · texto (pulsado)", texto: sobreAcento, fondo: error * (1 - velo),
                     nombreFondo: "estadoError pulsado", minimo: 4.5))

        // Secundario: texto sobre fondo, hover y pulsado.
        r.append(Par(nombre: "secundario · texto", texto: c(Estilo.texto), fondo: c(Estilo.fondo),
                     nombreFondo: "fondo", minimo: 4.5))
        r.append(Par(nombre: "secundario · texto (hover)", texto: c(Estilo.texto), fondo: c(Estilo.rellenoHover),
                     nombreFondo: "rellenoHover", minimo: 4.5))
        r.append(Par(nombre: "secundario · texto (pulsado)", texto: c(Estilo.texto), fondo: c(Estilo.rellenoPulsado),
                     nombreFondo: "rellenoPulsado", minimo: 4.5))

        // Fila seleccionada: invertida, fondo sobre texto.
        r.append(Par(nombre: "fila elegida (fondo sobre texto)", texto: c(Estilo.fondo), fondo: c(Estilo.texto),
                     nombreFondo: "texto", minimo: 4.5))
        return r
    }

    @Test("Contraste AA de texto, iconos, controles y botones con tokens reales, en todos los temas",
          arguments: BaseEstilo.allCases)
    func contrasteTemasAA(tema: BaseEstilo) {
        let previo = TemaActivo.compartido.aspecto
        TemaActivo.compartido.aspecto = AspectoBrida(base: tema)
        defer { TemaActivo.compartido.aspecto = previo }
        var fallos: [String] = []
        for oscuro in [false, true] {
            for par in Self.pares(tema, oscuro: oscuro) where par.razon < par.minimo {
                fallos.append("\(tema.rawValue) \(oscuro ? "oscuro" : "claro"): \(par)")
            }
        }
        #expect(fallos.isEmpty, "\(fallos)")
    }

    @Test("El aro de foco de fila (acento, 2 pt) supera 3:1 (WCAG 1.4.11) sobre fondo y superficie en todos los temas, claro y oscuro",
          arguments: BaseEstilo.allCases)
    func aroFocoContraste(tema: BaseEstilo) {
        let previo = TemaActivo.compartido.aspecto
        TemaActivo.compartido.aspecto = AspectoBrida(base: tema)
        defer { TemaActivo.compartido.aspecto = previo }
        var fallos: [String] = []
        for oscuro in [false, true] {
            let acento = Self.rgb(Estilo.acento, oscuro: oscuro)
            let hex = String(format: "#%02X%02X%02X", Int((acento.x * 255).rounded()),
                             Int((acento.y * 255).rounded()), Int((acento.z * 255).rounded()))
            print("acento \(tema.rawValue) \(oscuro ? "oscuro" : "claro") = \(hex)")
            for (nombre, token) in [("fondo", Estilo.fondo), ("superficie", Estilo.superficie)] {
                let razon = Self.razon(acento, Self.rgb(token, oscuro: oscuro))
                print("aro \(tema.rawValue) \(oscuro ? "oscuro" : "claro") sobre \(nombre) = \(String(format: "%.2f", razon)):1")
                if razon < 3.0 { fallos.append("\(oscuro ? "oscuro" : "claro") sobre \(nombre): \(String(format: "%.2f", razon)):1") }
            }
        }
        #expect(fallos.isEmpty, "\(tema.rawValue): el aro de foco debe superar 3:1 → \(fallos)")
    }

    @Test("El selector desactivado se pinta con los tokens de desactivado, sin atenuar", arguments: [false, true])
    func selectorDesactivado(oscuro: Bool) async throws {
        // La muestra de la derecha pasa por el mismo mapa de bits: se compara color pintado con color pintado.
        let raiz = NSHostingView(rootView: HStack(spacing: 0) {
            SelectorBrida(opciones: [(1, "Ondas"), (2, "Seda")], seleccion: .constant(1), etiquetaAccesible: "Estilo")
                .disabled(true).frame(width: 160, height: 40, alignment: .topLeading)
            Rectangle().fill(Estilo.textoDesactivado).frame(width: 40, height: 40)
        })
        let ventana = NSWindow(contentRect: NSRect(x: -30_000, y: -30_000, width: 200, height: 40),
                               styleMask: [.borderless], backing: .buffered, defer: false)
        ventana.isReleasedWhenClosed = false
        ventana.appearance = NSAppearance(named: oscuro ? .darkAqua : .aqua)
        ventana.contentView = raiz
        defer { ventana.close() }
        var pintada: NSBitmapImageRep?
        let pintado = await esperarConPlazo(cada: .milliseconds(10), plazo: .seconds(10)) {
            raiz.layoutSubtreeIfNeeded()
            guard let rep = raiz.bitmapImageRepForCachingDisplay(in: raiz.bounds) else { return false }
            raiz.cacheDisplay(in: raiz.bounds, to: rep)
            let escala = rep.pixelsWide / 200
            guard let muestra = rep.colorAt(x: 180 * escala, y: 20 * escala),
                  muestra.alphaComponent > 0.99 else { return false }
            pintada = rep
            return true
        }
        #expect(pintado, "SwiftUI debe haber pintado el selector")
        let mapa = try #require(pintada)
        // El borde izquierdo del bloque elegido, antes de que empiece su texto.
        let escala = mapa.pixelsWide / 200
        let elegida = try #require(mapa.colorAt(x: 6 * escala, y: 20 * escala))
        let muestra = try #require(mapa.colorAt(x: 180 * escala, y: 20 * escala))
        #expect(abs(elegida.redComponent - muestra.redComponent) < 0.01,
                "Pintado \(elegida) y el token es \(muestra)")
    }

    /// Fondos con Aumentar contraste: la escala de alto contraste y los tonos de cada tema
    /// (el tono se acerca al fondo lo que haga falta; el fotograma suma el mismo ruido de ½/255).
    static func fondosAltoContraste(_ tema: BaseEstilo, oscuro: Bool) -> [(String, RGB)] {
        let tono = hex(PaletaAltaContraste.tono(tema.ficha.paletas[oscuro: oscuro].tono, oscuro: oscuro).hex)
        var lista: [(String, RGB)] = [
            ("fondo", hex(oscuro ? PaletaAltaContraste.fondoOscuro : PaletaAltaContraste.fondoClaro)),
            ("superficie", hex(oscuro ? PaletaAltaContraste.superficieOscura : PaletaAltaContraste.superficieClaro)),
            ("relleno", hex(oscuro ? PaletaAltaContraste.rellenoOscuro : PaletaAltaContraste.rellenoClaro)),
            ("rellenoHover", hex(oscuro ? PaletaAltaContraste.hoverOscuro : PaletaAltaContraste.hoverClaro)),
            ("tono", tono),
        ]
        let ruido = (oscuro ? 0.5 : -0.5) / 255
        let fotograma = tono + RGB(repeating: ruido)
        lista.append(("fotograma \(tema.rawValue)", fotograma))
        return lista
    }

    /// Todos los pares con Aumentar contraste en un tema y apariencia.
    static func paresAltoContraste(_ tema: BaseEstilo, oscuro: Bool) -> [Par] {
        func hc(_ claro: UInt32, _ oscuroHex: UInt32) -> RGB { hex(oscuro ? oscuroHex : claro) }
        let fondos = fondosAltoContraste(tema, oscuro: oscuro)
        let acento = hex(oscuro ? tema.acentoAltoContraste.oscuro.hex : tema.acentoAltoContraste.claro.hex)
        let sobreAcento = hc(PaletaAltaContraste.sobreAcentoClaro, PaletaAltaContraste.sobreAcentoOscuro)
        let velo = EstiloBotonBrida.veloPulsado
        let textos: [(String, RGB)] = [
            ("texto", hc(PaletaAltaContraste.textoClaro, PaletaAltaContraste.textoOscuro)),
            ("textoEnfasis", hc(PaletaAltaContraste.enfasisClaro, PaletaAltaContraste.enfasisOscuro)),
            ("textoCuerpo", hc(PaletaAltaContraste.cuerpoClaro, PaletaAltaContraste.cuerpoOscuro)),
            ("textoSecundario", hc(PaletaAltaContraste.secundarioClaro, PaletaAltaContraste.secundarioOscuro)),
            ("estadoActivo", hc(PaletaAltaContraste.activoClaro, PaletaAltaContraste.activoOscuro)),
            ("estadoTrabajando", hc(PaletaAltaContraste.trabajandoClaro, PaletaAltaContraste.trabajandoOscuro)),
            ("estadoError", hc(PaletaAltaContraste.errorClaro, PaletaAltaContraste.errorOscuro)),
            ("estadoDesconocido", hc(PaletaAltaContraste.desconocidoClaro, PaletaAltaContraste.desconocidoOscuro)),
        ]
        var r: [Par] = []
        for (fn, fv) in fondos {
            for (nombre, token) in textos {
                r.append(Par(nombre: nombre, texto: token, fondo: fv, nombreFondo: fn, minimo: 4.5))
            }
            r.append(Par(nombre: "iconoTerciario", texto: hc(PaletaAltaContraste.secundarioClaro, PaletaAltaContraste.secundarioOscuro),
                         fondo: fv, nombreFondo: fn, minimo: 3))
            r.append(Par(nombre: "bordeControl", texto: hc(PaletaAltaContraste.bordeControlClaro, PaletaAltaContraste.bordeControlOscuro),
                         fondo: fv, nombreFondo: fn, minimo: 3))
            r.append(Par(nombre: "acento · texto", texto: acento, fondo: fv, nombreFondo: fn, minimo: 4.5))
            r.append(Par(nombre: "acento · control y foco", texto: acento, fondo: fv, nombreFondo: fn, minimo: 3))
        }
        r.append(Par(nombre: "primario · texto (reposo)", texto: sobreAcento, fondo: acento,
                     nombreFondo: "acento alto contraste", minimo: 4.5))
        for (fn, fv) in fondos where fn == "fondo" || fn == "tono" {
            r.append(Par(nombre: "primario · texto (hover)", texto: sobreAcento,
                         fondo: componer(acento, fv, alfa: 0.9), nombreFondo: "acento hover sobre \(fn)", minimo: 4.5))
        }
        r.append(Par(nombre: "primario · texto (pulsado)", texto: sobreAcento,
                     fondo: acento * (1 - velo), nombreFondo: "acento pulsado", minimo: 4.5))
        let error = hc(PaletaAltaContraste.errorClaro, PaletaAltaContraste.errorOscuro)
        r.append(Par(nombre: "destructivo · texto (reposo)", texto: sobreAcento, fondo: error,
                     nombreFondo: "estadoError alto contraste", minimo: 4.5))
        r.append(Par(nombre: "destructivo · texto (pulsado)", texto: sobreAcento, fondo: error * (1 - velo),
                     nombreFondo: "estadoError pulsado", minimo: 4.5))
        return r
    }

    @Test("Con Aumentar contraste, textos, iconos, controles y acento superan AA en todos los temas",
          arguments: BaseEstilo.allCases)
    func contrasteAltoContrasteAA(tema: BaseEstilo) {
        var fallos: [String] = []
        for oscuro in [false, true] {
            for par in Self.paresAltoContraste(tema, oscuro: oscuro) where par.razon < par.minimo {
                fallos.append("\(tema.rawValue) \(oscuro ? "oscuro" : "claro"): \(par)")
            }
        }
        #expect(fallos.isEmpty, "\(fallos)")
    }

    @Test("La lectura de tokens es real: cambia entre claro y oscuro, y el acento cambia con el tema")
    func lecturaReal() {
        #expect(Self.rgb(Estilo.fondo, oscuro: false) != Self.rgb(Estilo.fondo, oscuro: true))
        #expect(Self.rgb(Estilo.texto, oscuro: false) != Self.rgb(Estilo.texto, oscuro: true))
        let previo = TemaActivo.compartido.aspecto
        defer { TemaActivo.compartido.aspecto = previo }
        TemaActivo.compartido.aspecto = AspectoBrida(tema: .brida)
        let brida = Self.rgb(Estilo.acento, oscuro: false)
        TemaActivo.compartido.aspecto = AspectoBrida(base: .violeta)
        #expect(Self.rgb(Estilo.acento, oscuro: false) != brida)
    }

    @Test("Ningún texto usa `Estilo.fondo` como color fijo: lo rompe sobre un botón desactivado")
    func sinFondoComoTexto() throws {
        let raiz = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/GestorModelos")
        let enumerador = FileManager.default.enumerator(at: raiz, includingPropertiesForKeys: nil)
        var infractores: [String] = []
        while let url = enumerador?.nextObject() as? URL {
            guard url.pathExtension == "swift" else { continue }
            let texto = try String(contentsOf: url, encoding: .utf8)
            if texto.contains("foregroundStyle(Estilo.fondo)") {
                infractores.append(url.lastPathComponent)
            }
        }
        #expect(infractores.isEmpty, "\(infractores)")
    }

    @Test("Los controles de Brida no usan .buttonStyle(.plain): SwiftUI atenúa su etiqueta desactivada y anula los tokens")
    func sinEstiloPlainEnControles() throws {
        let archivo = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/GestorModelos/Visual/ControlesBrida.swift")
        let texto = try String(contentsOf: archivo, encoding: .utf8)
        let apariciones = texto.components(separatedBy: ".buttonStyle(.plain)").count - 1
        #expect(apariciones == 0, "ControlesBrida.swift tiene \(apariciones) .buttonStyle(.plain)")
    }

    /// Color con su alfa compuesto sobre el fondo, como lo pinta AppKit.
    static func rgbSobre(_ color: Color, fondo: RGB, oscuro: Bool) -> RGB {
        var resultado = RGB(0, 0, 0)
        let apariencia = NSAppearance(named: oscuro ? .darkAqua : .aqua) ?? NSAppearance.currentDrawing()
        apariencia.performAsCurrentDrawingAppearance {
            let ns = NSColor(color).usingColorSpace(.sRGB) ?? .black
            let alfa = Double(ns.alphaComponent)
            let propio = RGB(Double(ns.redComponent), Double(ns.greenComponent), Double(ns.blueComponent))
            resultado = propio * alfa + fondo * (1 - alfa)
        }
        return resultado
    }

    @Test("El gris secundario del sistema se queda corto en claro; el token de Brida sí llega")
    func secundarioDelSistema() {
        let fondo = Self.rgb(Estilo.superficie, oscuro: false)
        let sistema = Self.rgbSobre(Color(nsColor: .secondaryLabelColor), fondo: fondo, oscuro: false)
        let token = Self.rgb(Estilo.textoSecundario, oscuro: false)
        print("SECUNDARIO sistema en claro = \(String(format: "%.2f", Self.razon(sistema, fondo))):1")
        #expect(Self.razon(sistema, fondo) < 4.5)
        #expect(Self.razon(token, fondo) >= 4.5)
    }

    @Test("Ninguna vista usa el gris secundario del sistema, que en claro no llega a 4,5:1")
    func sinSecundarioDelSistema() throws {
        let base = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        var infractores: [String] = []
        for carpeta in ["Sources/GestorModelos", "Sources/BarraBrida"] {
            let raiz = base.appendingPathComponent(carpeta)
            let enumerador = FileManager.default.enumerator(at: raiz, includingPropertiesForKeys: nil)
            while let url = enumerador?.nextObject() as? URL {
                guard url.pathExtension == "swift" else { continue }
                let texto = try String(contentsOf: url, encoding: .utf8)
                if texto.contains("foregroundStyle(.secondary)") || texto.contains("foregroundColor(.secondary)") {
                    infractores.append("\(carpeta)/\(url.lastPathComponent)")
                }
            }
        }
        #expect(infractores.isEmpty, "\(infractores)")
    }

    @Test("Ningún control atenúa lo desactivado con opacidad: usa los tokens de desactivado")
    func sinOpacidadDesactivado() throws {
        let raiz = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/GestorModelos")
        let enumerador = FileManager.default.enumerator(at: raiz, includingPropertiesForKeys: nil)
        let patrones = [".opacity(habilitado", ".opacity(activo", ".opacity(isEnabled"]
        var infractores: [String] = []
        while let url = enumerador?.nextObject() as? URL {
            guard url.pathExtension == "swift" else { continue }
            let texto = try String(contentsOf: url, encoding: .utf8)
            // Además de los nombres conocidos, cualquier atenuación condicional entre 0,1 y 0,6 (p. ej. `? 1 : 0.45`).
            let atenuacion = try NSRegularExpression(pattern: #"\.opacity\([^)]*\?\s*(1(\.0)?\s*:\s*0?\.[1-6]\d*|0?\.[1-6]\d*\s*:\s*1(\.0)?)\s*\)"#)
            let rango = NSRange(texto.startIndex..., in: texto)
            if patrones.contains(where: texto.contains) || atenuacion.firstMatch(in: texto, range: rango) != nil {
                infractores.append(url.lastPathComponent)
            }
        }
        #expect(infractores.isEmpty, "\(infractores)")
    }
}
