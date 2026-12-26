import AppKit
import Foundation
import Testing
@testable import BarraBrida

@Suite("Icono de la barra", .estadoDePruebaPropio)
struct ImagenBarraTests {
    @Test func elIconoNoEsPlantillaCreceConLaCifraYLlevaDescarga() {
        let vacio = ImagenBarra.iconoEstado(
            indicador: IndicadorMemoriaBarra.resolver(instantanea: instantanea(modelos: [])),
            descarga: false, tono: .activo, esOscuro: false
        )
        let conMemoria = ImagenBarra.iconoEstado(
            indicador: IndicadorMemoriaBarra.resolver(instantanea: instantanea(modelos: [modelo(55.6)])),
            descarga: false, tono: .activo, esOscuro: false
        )
        let aproximada = ImagenBarra.iconoEstado(
            indicador: IndicadorMemoriaBarra.resolver(instantanea: nil, lecturaDirectaGib: 55.6),
            descarga: false, tono: .activo, esOscuro: false
        )
        let conDescarga = ImagenBarra.iconoEstado(
            indicador: IndicadorMemoriaBarra.resolver(instantanea: nil, lecturaDirectaGib: 55.6),
            descarga: true, tono: .activo, esOscuro: false
        )

        // Ya no es plantilla: lleva el punto de estado coloreado, así que se tiñe
        // a mano según la apariencia y no hereda el color del sistema.
        #expect(vacio.isTemplate == false)
        #expect(conMemoria.isTemplate == false)
        #expect(aproximada.isTemplate == false)
        #expect(conDescarga.isTemplate == false)
        #expect(vacio.size.width > 0)
        #expect(conMemoria.size.width > vacio.size.width)
        #expect(aproximada.size.width > conMemoria.size.width)
        #expect(conDescarga.size.width > aproximada.size.width)
        #expect(vacio.size.height == 18)
        #expect(conMemoria.accessibilityDescription?.contains("en modelos cargados") == true)
        #expect(aproximada.accessibilityDescription?.contains("todo el Mac") == true)
    }

    @Test func conTechoLaCifraEsUsoYTechoJuntos() {
        var instantanea = instantanea(modelos: [modelo(55.6)])
        instantanea.paraModelosGib = 104
        let indicador = IndicadorMemoriaBarra.resolver(instantanea: instantanea)
        #expect(indicador.textoIcono == "55,6 / 104 GB")
        let icono = ImagenBarra.iconoEstado(indicador: indicador, descarga: false,
                                            tono: .activo, esOscuro: false)
        #expect(icono.accessibilityDescription?.contains("en modelos cargados") == true)
    }

    @Test func sinTechoLaCifraEsLaCompactaDeSiempre() {
        let indicador = IndicadorMemoriaBarra.resolver(instantanea: instantanea(modelos: [modelo(55.6)]))
        #expect(indicador.textoIcono == "56 GB")
    }

    @Test func elPuntoYElGlifoCambianConLaApariencia() {
        // Tono activo claro #187539 y oscuro #6EE7A0: distintos, según DESIGN.md.
        #expect(ImagenBarra.colorEstado(tono: .activo, esOscuro: false)
            != ImagenBarra.colorEstado(tono: .activo, esOscuro: true))
        // Tintes distintos por tono.
        #expect(ImagenBarra.colorEstado(tono: .activo, esOscuro: false)
            != ImagenBarra.colorEstado(tono: .error, esOscuro: false))
        // El glifo es tinta clara en modo claro y casi blanca en modo oscuro.
        #expect(ImagenBarra.colorGlifo(esOscuro: false) != ImagenBarra.colorGlifo(esOscuro: true))
    }

    /// contraste del icono: el icono en claro tiene que ser claro de verdad y llevar cifra
    /// y punto, igual que el oscuro. Se rasteriza el mismo estado en ambos temas y se
    /// comprueban los píxeles; con `BRIDA_CAPTURA_ICONOS` se escriben los PNG de evidencia.
    @Test("El icono lleva glifo, cifra y punto en claro y en oscuro")
    func ambosTemasConGlifoCifraYPunto() throws {
        var instancia = instantanea(modelos: [modelo(96.7)])
        instancia.paraModelosGib = 104
        instancia.presionMemoria = 2
        let indicador = IndicadorMemoriaBarra.resolver(instantanea: instancia)
        #expect(indicador.textoIcono == "96,7 / 104 GB")
        let tono = EstadoGlobalBarra.resolver(estado: .viva(instancia), instantanea: instancia,
                                              obsoleta: false, indicador: indicador).tono
        #expect(tono == .trabajando)
        let claro = ImagenBarra.iconoEstado(indicador: indicador, descarga: false, tono: tono, esOscuro: false)
        let oscuro = ImagenBarra.iconoEstado(indicador: indicador, descarga: false, tono: tono, esOscuro: true)
        let pixelesClaro = Self.pixeles(Self.dibuja(claro, fondo: 0xEDEDED), ancho: Int(claro.size.width.rounded()),
                                        alto: Int(claro.size.height.rounded()))
        let pixelesOscuro = Self.pixeles(Self.dibuja(oscuro, fondo: 0x242424),
                                         ancho: Int(oscuro.size.width.rounded()), alto: Int(oscuro.size.height.rounded()))
        // Claro: tinta #161616 (glifo y cifra) y punto ámbar #9A5B00; nada de tinta oscura.
        #expect(pixelesClaro.contains { $0.hex == 0x161616 })
        #expect(pixelesClaro.contains { $0.hex == 0x9A5B00 })
        #expect(!pixelesClaro.contains { $0.hex == 0xFAFAFA })
        // La cifra se pinta después del glifo (x ≥ 21): tinta ahí es la cifra.
        #expect(pixelesClaro.contains { $0.x >= 21 && $0.hex == 0x161616 })
        // Oscuro: tinta casi blanca #FAFAFA y punto #FFB454; nada de tinta clara.
        #expect(pixelesOscuro.contains { $0.hex == 0xFAFAFA })
        #expect(pixelesOscuro.contains { $0.hex == 0xFFB454 })
        #expect(!pixelesOscuro.contains { $0.hex == 0x161616 })
        #expect(pixelesOscuro.contains { $0.x >= 21 && $0.hex == 0xFAFAFA })
        try Self.escribeEvidencia(claro: claro, oscuro: oscuro)
    }

    @Test("El símbolo sale derecho: la cinta baja de izquierda a derecha")
    func simboloDerecho() {
        let imagen = ImagenBarra.iconoEstado(indicador: IndicadorMemoriaBarra.resolver(instantanea: instantanea(modelos: [])),
                                             descarga: false, tono: .activo, esOscuro: false)
        let escala = 8, ancho = Int(imagen.size.width.rounded()) * escala, alto = Int(imagen.size.height.rounded()) * escala
        let pixeles = Self.pixeles(Self.dibuja(imagen, fondo: 0xFFFFFF, escala: escala), ancho: ancho, alto: alto)
        /// Altura media de los huecos que separan la cinta del pilar en una columna (0 arriba).
        func hueco(_ x: CGFloat) -> CGFloat {
            let columna = pixeles.filter { $0.x == Int(x * CGFloat(escala)) }
            let tinta = columna.filter { $0.hex == 0x161616 }.map(\.y)
            let claros = columna.filter { $0.hex == 0xFFFFFF && $0.y > tinta.min()! && $0.y < tinta.max()! }.map(\.y)
            return CGFloat(claros.reduce(0, +)) / CGFloat(claros.count)
        }
        #expect(hueco(5) < hueco(13.5) - CGFloat(escala))
    }

    private func modelo(_ ram: Double) -> ModeloBarra {
        ModeloBarra(
            id: "modelo", nombre: "Modelo", identificadorCompleto: "modelo", motor: "splash",
            motorElegido: nil, servidorPropio: true, activo: true, trabajando: false, ramGib: ram,
            usuarios: [], contexto: nil, contextoMax: nil, vision: false, opcionesContexto: [],
            razonamiento: "auto", razonamientoForzar: false, nivelesRazonamiento: [], motores: [],
            tokS: nil
        )
    }

    private func instantanea(modelos: [ModeloBarra]) -> InstantaneaBarra {
        InstantaneaBarra(
            capturado: Date(timeIntervalSince1970: 0), modelos: modelos, sueltos: [],
            wiredGib: 68.4, ramTotalGib: 128, descargas: [], avisos: [], historialAvisos: [],
            detectados: [], modelosImagen: [],
            cuentas: [], discoLibreGib: nil, discoTotalGib: nil,
            actualizandoMotores: false, vigilanteUltima: nil
        )
    }

    /// Dibuja el icono sobre un fondo neutro de captura en un contexto sRGB: los tintes
    /// de `DESIGN.md` salen exactos, sin conversión de pantalla. Con `escala: 2` escribe
    /// la evidencia nítida al doble; las comprobaciones de píxeles usan escala 1.
    private static func dibuja(_ imagen: NSImage, fondo: UInt32, escala: Int = 1) -> CGContext {
        let anchoPt = max(1, Int(imagen.size.width.rounded()))
        let altoPt = max(1, Int(imagen.size.height.rounded()))
        let ancho = anchoPt * escala
        let alto = altoPt * escala
        let espacio = CGColorSpace(name: CGColorSpace.sRGB)!
        let contexto = CGContext(data: nil, width: ancho, height: alto, bitsPerComponent: 8,
                                 bytesPerRow: ancho * 4, space: espacio,
                                 bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let r = CGFloat((fondo >> 16) & 0xFF) / 255
        let g = CGFloat((fondo >> 8) & 0xFF) / 255
        let b = CGFloat(fondo & 0xFF) / 255
        contexto.setFillColor(CGColor(colorSpace: espacio, components: [r, g, b, 1])!)
        contexto.fill(CGRect(x: 0, y: 0, width: CGFloat(ancho), height: CGFloat(alto)))
        if escala > 1 { contexto.scaleBy(x: CGFloat(escala), y: CGFloat(escala)) }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: contexto, flipped: false)
        imagen.draw(in: NSRect(x: 0, y: 0, width: CGFloat(anchoPt), height: CGFloat(altoPt)))
        NSGraphicsContext.restoreGraphicsState()
        return contexto
    }

    /// Los píxeles opacos del contexto, con su hex sRGB.
    private static func pixeles(_ contexto: CGContext, ancho: Int, alto: Int) -> [(x: Int, y: Int, hex: UInt32)] {
        var pixeles: [(x: Int, y: Int, hex: UInt32)] = []
        let datos = contexto.data!.assumingMemoryBound(to: UInt8.self)
        for y in 0..<alto {
            for x in 0..<ancho {
                let base = (y * ancho + x) * 4
                guard datos[base + 3] == 255 else { continue }
                let hex = (UInt32(datos[base]) << 16) | (UInt32(datos[base + 1]) << 8) | UInt32(datos[base + 2])
                pixeles.append((x, y, hex))
            }
        }
        return pixeles
    }

    /// Escribe los PNG de evidencia si `BRIDA_CAPTURA_ICONOS` apunta a una carpeta.
    /// Sin la variable, la prueba solo comprueba.
    private static func escribeEvidencia(claro: NSImage, oscuro: NSImage) throws {
        guard let destino = ProcessInfo.processInfo.environment["BRIDA_CAPTURA_ICONOS"], !destino.isEmpty else {
            return
        }
        for (nombre, imagen, fondo) in [("icono-claro", claro, UInt32(0xEDEDED)),
                                        ("icono-oscuro", oscuro, UInt32(0x242424))] {
            let contexto = dibuja(imagen, fondo: fondo, escala: 2)
            let imagenCG = try #require(contexto.makeImage())
            let rep = NSBitmapImageRep(cgImage: imagenCG)
            let datos = try #require(rep.representation(using: .png, properties: [:]))
            try datos.write(to: URL(fileURLWithPath: destino).appendingPathComponent("\(nombre).png"),
                            options: .atomic)
        }
    }
}