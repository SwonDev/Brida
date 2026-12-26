//
//  TemasBridaTests — contraste de todos los pares de tokens por tema,
//  persistencia del tema y del icono, variantes del icono y reflujo de Ajustes.
//  Solo valores puros: ningún test toca el tema global.
//

import AppKit
import Foundation
import SwiftUI
import GestorModelosCore
import Testing
@testable import GestorModelos

@Suite("Temas Brida", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct TemasBridaTests {
    static func canales(_ hex: UInt32) -> SIMD3<Double> {
        SIMD3(Double((hex >> 16) & 0xFF), Double((hex >> 8) & 0xFF), Double(hex & 0xFF)) / 255
    }

    static func luminancia(_ c: SIMD3<Double>) -> Double {
        func lin(_ v: Double) -> Double { v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * lin(c.x) + 0.7152 * lin(c.y) + 0.0722 * lin(c.z)
    }

    static func razon(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Double {
        let (la, lb) = (luminancia(a), luminancia(b))
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }

    // El contraste de los tokens reales de los seis temas vive en ContrasteTokensTests.swift.

    @Test("La paleta de alto contraste supera AA en estados, texto y acento; y 3:1 en controles",
          arguments: BaseEstilo.allCases)
    func contrasteAumentado(tema: BaseEstilo) {
        let alto = tema.acentoAltoContraste
        let paresTexto: [(UInt32, UInt32)] = [
            (PaletaAltaContraste.textoClaro, PaletaAltaContraste.superficieClaro),
            (PaletaAltaContraste.secundarioClaro, PaletaAltaContraste.superficieClaro),
            (PaletaAltaContraste.cuerpoClaro, PaletaAltaContraste.superficieClaro),
            (PaletaAltaContraste.textoOscuro, PaletaAltaContraste.superficieOscura),
            (PaletaAltaContraste.secundarioOscuro, PaletaAltaContraste.superficieOscura),
            (PaletaAltaContraste.cuerpoOscuro, PaletaAltaContraste.superficieOscura),
            (0xFFFFFF, alto.claro.hex), (0x000000, alto.oscuro.hex),
        ]
        let paresControl: [(UInt32, UInt32)] = [
            (PaletaAltaContraste.lineaClaro, PaletaAltaContraste.superficieClaro),
            (PaletaAltaContraste.lineaOscura, PaletaAltaContraste.superficieOscura),
            (PaletaAltaContraste.lineaFuerteClaro, PaletaAltaContraste.superficieClaro),
            (PaletaAltaContraste.lineaFuerteOscura, PaletaAltaContraste.superficieOscura),
            (alto.claro.hex, PaletaAltaContraste.superficieClaro),
            (alto.oscuro.hex, PaletaAltaContraste.superficieOscura),
        ]
        for (texto, fondo) in paresTexto {
            #expect(Self.razon(Self.canales(texto), Self.canales(fondo)) >= 4.5,
                    "\(String(texto, radix: 16)) sobre \(String(fondo, radix: 16))")
        }
        for (control, fondo) in paresControl {
            #expect(Self.razon(Self.canales(control), Self.canales(fondo)) >= 3,
                    "\(String(control, radix: 16)) sobre \(String(fondo, radix: 16))")
        }
    }

    /// Las vistas incorporadas hoy (Galería, Capacidad, Chat VLM, Historial y
    /// los componentes del Estudio) deben pintar con tokens de `Estilo`/Brida,
    /// que es por donde entra el tema vigente. Un color fijo del sistema las
    /// dejaría iguales en los seis temas.
    static let vistasConTema: [String] = [
        "GaleriaGeneraciones+Vista.swift",
        "Visual/VistaCapacidad.swift",
        "ChatVLM/VistaChatVLM.swift",
        "VistaHistorial.swift",
        "VistaEstudio.swift", "VistaEstudio+Controles.swift", "VistaEstudio+Entrada.swift", "EditorMascaraEstudio.swift",
        "VistaEstudio+Imagen.swift", "VistaEstudio+LoRA.swift", "VistaEstudio+Componentes.swift",
        "VistaEstudioVideo.swift", "VistaEstudioVideo+Resultado.swift",
        "VistaEstudioMusica.swift", "VistaEstudioMusica+Resultado.swift",
        "Voz/VistaEstudioVoz.swift", "Voz/VistaEstudioVoz+Resultado.swift",
        "TresD/VistaEstudio3D.swift", "TresD/VistaEstudio3D+Resultado.swift",
    ]

    /// Excepciones explícitas: transparentes usados como ancla/separador y
    /// negros de un lienzo de imagen/vídeo. Ninguno pinta interfaz tematizada.
    static let coloresPermitidos: [String: [String]] = [
        "GaleriaGeneraciones+Vista.swift": ["Color.clear"],
        "ChatVLM/VistaChatVLM.swift": ["Color.clear"],
        "VistaEstudio.swift": ["Color.clear"],
        "VistaEstudio+Controles.swift": ["Color.clear"],
        "EditorMascaraEstudio.swift": [".black"],
        "VistaEstudioVideo+Resultado.swift": ["Color.black"],
    ]

    static let tokensTema = [
        "Estilo.", ".buttonStyle(.bridaPrimario)", "InsigniaBrida(", "BarraCapacidad(",
        "MenuBrida(", "SelectorBrida(", "CampoBusquedaBrida(", "ContenedorSeccion",
        "PanelBrida(", "ListaBrida(", "CampoTextoBrida(", "InterruptorBrida(",
    ]

    /// Palabras completas: `.whitespaces` no es el color `.white`.
    static let patronColorFijo = #"\.(?:blue|red|green|orange|purple|yellow|teal|indigo|pink|mint|cyan|brown|gray|white|black)\b|#colorLiteral|\b(?:Color|NSColor)\("#

    @Test("Las vistas nuevas usan los tokens del tema, sin colores fijos")
    func vistasNuevasConTema() throws {
        let raiz = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/GestorModelos")
        #expect(Set(Self.vistasConTema).count == Self.vistasConTema.count)
        let patron = try NSRegularExpression(pattern: Self.patronColorFijo)
        for relativo in Self.vistasConTema {
            let archivo = raiz.appendingPathComponent(relativo)
            let codigo = try String(contentsOf: archivo, encoding: .utf8)
            let lineas = codigo.split(separator: "\n", omittingEmptySubsequences: false)
                .map(String.init).filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            #expect(Self.tokensTema.contains { codigo.contains($0) }, "\(relativo) no usa tokens de tema")
            for lineaOriginal in lineas {
                var linea = lineaOriginal
                for permitido in Self.coloresPermitidos[relativo] ?? [] {
                    linea = linea.replacingOccurrences(of: permitido, with: "")
                }
                for hallazgo in patron.matches(in: linea, range: NSRange(linea.startIndex..., in: linea)) {
                    let fijo = (linea as NSString).substring(with: hallazgo.range)
                    Issue.record("\(relativo): color fijo «\(fijo)» en «\(linea.trimmingCharacters(in: .whitespaces))»")
                }
            }
        }
        // El acento cambia con cada tema. Vidrio lleva en oscuro el de la marca, como Brida.
        let conAcentoPropio = BaseEstilo.allCases.filter { $0.tema != .vidrio }
        #expect(Set(BaseEstilo.allCases.map(\.ficha.paletas.claro.acento)).count == BaseEstilo.allCases.count)
        #expect(Set(conAcentoPropio.map(\.ficha.paletas.oscuro.acento)).count == conAcentoPropio.count)
    }

    @Test("El acento de cada tema resuelve a su hex en claro y oscuro")
    func acentoResuelto() throws {
        let previo = TemaActivo.compartido.aspecto
        defer { TemaActivo.compartido.aspecto = previo }
        for tema in BaseEstilo.allCases {
            TemaActivo.compartido.aspecto = AspectoBrida(base: tema, piezas: .init(cristal: 0))
            for oscuro in [false, true] {
                let apariencia = try #require(NSAppearance(named: oscuro ? .darkAqua : .aqua))
                var hex: UInt32 = 0
                apariencia.performAsCurrentDrawingAppearance {
                    let c = NSColor(Estilo.acento).usingColorSpace(.sRGB) ?? .black
                    hex = (UInt32((c.redComponent * 255).rounded()) << 16)
                        | (UInt32((c.greenComponent * 255).rounded()) << 8) | UInt32((c.blueComponent * 255).rounded())
                }
                #expect(hex == (oscuro ? tema.ficha.paletas.oscuro.acento.hex : tema.ficha.paletas.claro.acento.hex), "\(tema) \(oscuro)")
            }
        }
    }

    @Test("Tema e icono se guardan y se recuperan (dominio de prueba)")
    func persistencia() throws {
        let defaults = DefaultsDePrueba.nuevo()
        #expect(PreferenciasApp(defaults: defaults).tema == .deFabrica)
        let preferencias = PreferenciasApp(defaults: defaults)
        preferencias.elegir(.violeta)
        preferencias.iconoDock = .ambar
        let leidas = PreferenciasApp(defaults: defaults)
        #expect(leidas.aspecto.base == .violeta)
        #expect(leidas.iconoDock == .ambar)
        #expect(defaults.string(forKey: PreferenciasApp.claveTema) == "brida")
        TemaActivo.compartido.tema = .brida
    }

    @Test("Cada tema tiene su variante del icono: PNG de 1024 y 512 e .icns")
    func variantesIcono() throws {
        let raiz = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("marca/icono-final/variantes")
        for tema in BaseEstilo.allCases {
            guard tema.tema == .brida else {
                #expect(IconoDock.imagen(tema) != nil, "No se dibuja el icono de \(tema)")
                continue
            }
            for archivo in ["Brida-\(tema.rawValue).png", IconoDock.nombreArchivo(tema), "Brida-\(tema.rawValue).icns"] {
                let ruta = raiz.appendingPathComponent(tema.rawValue).appendingPathComponent(archivo).path
                #expect(FileManager.default.fileExists(atPath: ruta), "Falta \(tema.rawValue)/\(archivo)")
            }
            #expect(IconoDock.imagen(tema) != nil, "No carga la variante \(tema)")
        }
    }

    @Test("La app nunca escribe en su bundle: sin setIcon ni escritura de Info.plist")
    func sinTocarBundle() throws {
        let raiz = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/GestorModelos")
        let fuente = try String(contentsOf: raiz.appendingPathComponent("IconoDock.swift"), encoding: .utf8)
        #expect(!fuente.contains("setIcon("))
        #expect(!fuente.contains(".write("))
        #expect(fuente.contains("applicationIconImage"))
        #expect(IconoDock.duracion <= 0.4)
    }

    @Test("Ajustes apila etiqueta y control cuando no caben")
    func reflujoAjustes() throws {
        let raiz = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/GestorModelos")
        let tema = try String(contentsOf: raiz.appendingPathComponent("VistaAjustes+Tema.swift"), encoding: .utf8)
        #expect(tema.contains("ViewThatFits(in: .horizontal)"))
        let fondo = try String(contentsOf: raiz.appendingPathComponent("Visual/AjustesFondo.swift"), encoding: .utf8)
        #expect(!fondo.contains("HStack(alignment: .firstTextBaseline"), "Quedan filas de Fondo sin reflujo")
        #expect(fondo.components(separatedBy: "FilaAjusteBrida(").count - 1 == 2)
    }

    @Test("El icono del Dock cambia en vivo, también con el fundido de ≤ 400 ms")
    func iconoEnVivo() async throws {
        let app = NSApplication.shared
        let anterior = app.applicationIconImage
        defer { app.applicationIconImage = anterior }
        IconoDock.aplicar(.coral, animar: false)
        // El getter devuelve el objeto vivo del Dock: se guarda su huella, no la instancia.
        let coral = Self.huella(try #require(app.applicationIconImage))
        #expect(coral.distancia(Self.huella(try #require(IconoDock.imagen(.coral)))) < 0.02)
        IconoDock.aplicar(.bosque, animar: true)
        #expect(IconoDock.pasos > 1 && IconoDock.duracion <= 0.4)
        await IconoDock.tarea?.value
        let esperado = try #require(IconoDock.imagen(.bosque))
        let final = try #require(app.applicationIconImage)
        #expect(Self.huella(final).distancia(Self.huella(esperado)) < 0.02)
        #expect(Self.huella(final).distancia(coral) > 0.05)
        let mezcla = IconoDock.mezcla(try #require(IconoDock.imagen(.coral)), esperado, fraccion: 0.5)
        #expect(mezcla.representations.first?.pixelsWide == 512)
    }

    /// Color medio de una imagen (sRGB 0…1), para comparar iconos sin depender de la instancia.
    static func huella(_ imagen: NSImage) -> SIMD3<Double> {
        let mapa = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8, bitsPerSample: 8,
                                    samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                    bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: mapa)
        // El icono tiene esquinas transparentes (retícula de macOS): se compone sobre negro
        // opaco para que el color de los píxeles sin alfa no meta ruido en la media.
        NSColor.black.setFill()
        NSRect(x: 0, y: 0, width: 8, height: 8).fill()
        imagen.draw(in: NSRect(x: 0, y: 0, width: 8, height: 8))
        NSGraphicsContext.restoreGraphicsState()
        var suma = SIMD3<Double>(repeating: 0)
        for x in 0..<8 { for y in 0..<8 {
            let c = mapa.colorAt(x: x, y: y) ?? .black
            suma += SIMD3(Double(c.redComponent), Double(c.greenComponent), Double(c.blueComponent))
        } }
        return suma / 64
    }
}

extension SIMD3 where Scalar == Double {
    func distancia(_ otro: SIMD3<Double>) -> Double { ((self - otro) * (self - otro)).sum().squareRoot() }
}
