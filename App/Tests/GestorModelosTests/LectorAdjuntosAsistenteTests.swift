//
//  LectorAdjuntosAsistenteTests.swift — qué se lee de un adjunto y qué se rechaza antes de abrirlo.
//

import ArbolPulsable
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
import zlib
@testable import GestorModelos
@testable import GestorModelosCore

@Suite("Lector de adjuntos", .estadoDePruebaPropio)
struct LectorAdjuntosAsistenteTests {
    // MARK: PDF que se leen

    @Test("Lee el texto de un PDF y dice de qué página es")
    func pdfConTexto() throws {
        let texto = try leer(pdf: Self.pdfDibujado([.texto("Factura de prueba 2041"), .texto("Segunda hoja")]))
        #expect(texto.contains("Factura de prueba 2041"))
        #expect(texto.contains("Segunda hoja"))
        #expect(texto.contains("2]"))
    }

    @Test("De una página escaneada se reconoce el texto de su imagen",
          .enabled(if: LectorDeImagenes.funciona, Comment(rawValue: LectorDeImagenes.motivo)))
    func pdfEscaneado() throws {
        let texto = try leer(pdf: Self.pdfDibujado([.imagen("CONTRATO ESCANEADO")]))
        #expect(texto.uppercased().contains("CONTRATO ESCANEADO"))
    }

    @Test("Abrir por una página concreta no es contenido activo")
    func destinoAlAbrir() throws {
        #expect(try leer(pdf: Self.pdf(catalogo: "/OpenAction [3 0 R /Fit]")).contains("Hola"))
    }

    @Test("Una etiqueta que solo empieza igual que otra peligrosa no se rechaza")
    func nombreParecido() throws {
        #expect(try leer(pdf: Self.pdf(catalogo: "/AAPL:Keywords [(uno)]")).contains("Hola"))
        #expect(try leer(pdf: Self.pdf(contenido: Self.dibujo("Uso de /JavaScript en PDF"))).contains("JavaScript"))
    }

    // MARK: PDF que se rechazan

    @Test("El contenido activo se rechaza esté donde esté", arguments: [
        "/OpenAction << /S /JavaScript /JS (app.alert(1)) >>", "/AA << /O 9 0 R >>", "/Names << /EmbeddedFiles 9 0 R >>",
        "/OpenAction << /S /Launch /F (x) >>", "/OpenAction << /S /J#61vaScript >>", "/AcroForm << /XFA 9 0 R >>",
    ])
    func contenidoActivo(_ catalogo: String) {
        #expect(throws: ErrorLecturaAdjunto.contenidoActivo) { try leer(pdf: Self.pdf(catalogo: catalogo)) }
    }

    @Test("Tampoco pasa escondido en un flujo de objetos comprimido, aunque diga ser otra cosa",
          arguments: ["", "/Length1 40", "/Subtype /Image", "/Subtype /Type1C"])
    func contenidoActivoComprimido(_ disfraz: String) throws {
        let objetos = "9 0 << /S /JavaScript /JS (app.alert(1)) >>"
        #expect(throws: ErrorLecturaAdjunto.contenidoActivo) {
            try leer(pdf: Self.pdf(flujoExtra: ("/Type /ObjStm /N 1 /First 4 \(disfraz) /Filter /FlateDecode", Self.comprimir(Data(objetos.utf8)))))
        }
    }

    @Test("Un PDF con contraseña pide una copia sin ella")
    func cifrado() {
        #expect(throws: ErrorLecturaAdjunto.cifrado) { try leer(pdf: Self.pdf(trailer: "/Encrypt 9 0 R")) }
    }

    @Test("Un flujo pequeño que se expande sin medida se corta")
    func bomba() {
        let bomba = Self.comprimir(Data(count: 80 * 1024 * 1024))
        #expect(bomba.count < 200_000)
        #expect(throws: ErrorLecturaAdjunto.demasiadoGrande) {
            try leer(pdf: Self.pdf(flujoExtra: ("/Filter /FlateDecode", bomba)))
        }
    }

    @Test("Lo que no se puede comprobar no se abre", arguments: ["dos-flujos", "corrupto", "filtro"])
    func noComprobable(_ caso: String) {
        let bueno = Self.comprimir(Data("BT ET".utf8))
        let (diccionario, datos): (String, Data) = switch caso {
        case "dos-flujos": ("/Filter /FlateDecode", bueno + bueno)
        case "corrupto": ("/Filter /FlateDecode", Data([0x78, 0x9C, 0xFF, 0xFF, 0xFF, 0x00]))
        default: ("/Filter /Desconocido", Data("abc".utf8))
        }
        #expect(throws: ErrorLecturaAdjunto.danado) { try leer(pdf: Self.pdf(flujoExtra: (diccionario, datos))) }
    }

    @Test("Un archivo que no es PDF no pasa por tener su extensión")
    func pdfFalso() {
        #expect(throws: (any Error).self) { try leer(pdf: Data("no soy un pdf".utf8)) }
    }

    // MARK: Imágenes

    @Test("Lee el texto de una imagen",
          .enabled(if: LectorDeImagenes.funciona, Comment(rawValue: LectorDeImagenes.motivo)))
    func imagenConTexto() throws {
        let png = try Self.imagen(.png, texto: "ERROR 4242 EN LA CARGA")
        #expect(try LectorAdjuntosAsistente.leer(.pegado(png), tipo: .captura).contains("4242"))
    }

    @Test("Una imagen cortada no se lee a medias, sea del tipo que sea",
          arguments: [UTType.png, .jpeg, .heic, .tiff, .gif, .bmp])
    func imagenCortada(_ tipo: UTType) throws {
        let entera = try Self.imagen(tipo, texto: "hola")
        #expect(try leer(imagen: entera) == "x")
        #expect(throws: ErrorLecturaAdjunto.danado) { try leer(imagen: entera.prefix(entera.count / 2)) }
    }

    @Test("Una imagen dañada, disfrazada o enorme no se abre")
    func imagenesRechazadas() throws {
        let png = try Self.imagen(.png, texto: "hola")
        #expect(throws: ErrorLecturaAdjunto.danado) { try leer(imagen: png.prefix(8) + Data(repeating: 7, count: 400)) }
        let ancha = try Self.imagen(.png, texto: "hola", ancho: 9000)
        #expect(throws: ErrorLecturaAdjunto.imagenDemasiadoGrande) { try leer(imagen: ancha) }

        let ruta = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).jpg")
        defer { try? FileManager.default.removeItem(at: ruta) }
        try png.write(to: ruta)
        #expect(throws: ErrorLecturaAdjunto.noCoincide) {
            try LectorAdjuntosAsistente.leer(.archivo(ruta), tipo: .captura) { _, _ in "x" }
        }
    }

    // MARK: Texto

    @Test("El texto largo se rechaza o se recorta avisando de cuánto falta")
    func recorte() throws {
        let largo = Data(("INICIO" + String(repeating: "a", count: 5000) + "FINAL").utf8)
        var limites = LimitesLecturaAdjunto()
        limites.caracteres = 1000
        #expect(throws: ErrorLecturaAdjunto.demasiadoTexto) {
            try LectorAdjuntosAsistente.leer(.pegado(largo), tipo: .log, limites: limites)
        }
        limites.recorta = true
        let texto = try LectorAdjuntosAsistente.leer(.pegado(largo), tipo: .log, limites: limites)
        #expect(texto.hasPrefix("INICIO"))
        #expect(texto.hasSuffix("FINAL"))
        #expect(texto.filter(\.isNumber) == "4011")
    }

    @Test("Un binario con extensión de texto se rechaza y un ajuste binario de macOS se lee")
    func binarios() throws {
        #expect(throws: ErrorLecturaAdjunto.noCoincide) {
            try LectorAdjuntosAsistente.leer(.pegado(Data([0x41, 0, 0x42])), tipo: .texto)
        }
        let ajustes = try PropertyListSerialization.data(fromPropertyList: ["Puerto": 4100], format: .binary, options: 0)
        #expect(try LectorAdjuntosAsistente.leer(.pegado(ajustes), tipo: .configuracion).contains("4100"))
    }

    @Test("Entre todos los adjuntos de una consulta no pasan del tope y ninguno lleva su ruta")
    func repartoDeLaConsulta() async throws {
        let carpeta = FileManager.default.temporaryDirectory.appendingPathComponent("lector-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let rutas = try (0..<3).map { indice in
            let ruta = carpeta.appendingPathComponent("registro\(indice).log")
            try Data(String(repeating: "línea \(indice)\n", count: 4000).utf8).write(to: ruta)
            return ruta
        }
        var estado = EstadoAdjuntosAsistente()
        estado.agregar(archivos: rutas)
        let leidos = try await LectorAdjuntosAsistente.leerTodos(estado.adjuntos)
        #expect(leidos.map(\.nombre) == ["registro0.log", "registro1.log", "registro2.log"])
        #expect(leidos.map(\.texto.count).reduce(0, +) < LectorAdjuntosAsistente.caracteresPorConsulta + 300)
        let enviado = try String(decoding: JSONEncoder().encode(leidos), as: UTF8.self)
        #expect(!enviado.contains(carpeta.lastPathComponent))
    }

    // MARK: Ayudas

    private func leer(pdf: Data) throws(ErrorLecturaAdjunto) -> String {
        try LectorAdjuntosAsistente.leer(.pegado(pdf), tipo: .informeCierre)
    }

    private func leer(imagen: Data) throws(ErrorLecturaAdjunto) -> String {
        try LectorAdjuntosAsistente.leer(.pegado(imagen), tipo: .captura) { _, _ in "x" }
    }

    private static func comprimir(_ datos: Data) -> Data {
        var tamano = compressBound(uLong(datos.count))
        var salida = Data(count: Int(tamano))
        _ = salida.withUnsafeMutableBytes { destino in
            datos.withUnsafeBytes { origen in
                compress2(destino.bindMemory(to: Bytef.self).baseAddress, &tamano,
                          origen.bindMemory(to: Bytef.self).baseAddress, uLong(datos.count), 9)
            }
        }
        return salida.prefix(Int(tamano))
    }

    private static func dibujo(_ texto: String) -> String { "BT /F1 14 Tf 36 240 Td (\(texto)) Tj ET" }

    /// Un PDF escrito a mano, para poder colocar cualquier cosa en cualquier sitio.
    private static func pdf(catalogo: String = "", contenido: String = dibujo("Hola"), trailer: String = "",
                            flujoExtra: (String, Data)? = nil) -> Data {
        func flujo(_ diccionario: String, _ datos: Data) -> Data {
            Data("<< /Length \(datos.count) \(diccionario) >>\nstream\n".utf8) + datos + Data("\nendstream".utf8)
        }
        var objetos = [
            Data("<< /Type /Catalog /Pages 2 0 R \(catalogo) >>".utf8),
            Data("<< /Type /Pages /Kids [3 0 R] /Count 1 >>".utf8),
            Data("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 300] /Resources << /Font << /F1 4 0 R >> >> /Contents 5 0 R >>".utf8),
            Data("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>".utf8),
            flujo("", Data(contenido.utf8)),
        ]
        if let flujoExtra { objetos.append(flujo(flujoExtra.0, flujoExtra.1)) }
        var salida = Data("%PDF-1.7\n".utf8)
        var posiciones: [Int] = []
        for (indice, objeto) in objetos.enumerated() {
            posiciones.append(salida.count)
            salida += Data("\(indice + 1) 0 obj\n".utf8) + objeto + Data("\nendobj\n".utf8)
        }
        let tabla = salida.count
        salida += Data("xref\n0 \(objetos.count + 1)\n0000000000 65535 f \n".utf8)
        for posicion in posiciones { salida += Data(String(format: "%010d 00000 n \n", posicion).utf8) }
        salida += Data("trailer\n<< /Size \(objetos.count + 1) /Root 1 0 R \(trailer) >>\nstartxref\n\(tabla)\n%%EOF\n".utf8)
        return salida
    }

    private enum Pagina { case texto(String), imagen(String) }

    /// Un PDF como los que genera macOS, con su fuente incrustada y sus flujos comprimidos.
    private static func pdfDibujado(_ paginas: [Pagina]) throws -> Data {
        let salida = NSMutableData()
        var caja = CGRect(x: 0, y: 0, width: 595, height: 842)
        let destino = try #require(CGDataConsumer(data: salida))
        let lienzo = try #require(CGContext(consumer: destino, mediaBox: &caja, nil))
        for pagina in paginas {
            lienzo.beginPDFPage(nil)
            switch pagina {
            case let .texto(texto): escribir(texto, en: lienzo, cuerpo: 24, en: CGPoint(x: 60, y: 700))
            case let .imagen(texto): lienzo.draw(try dibujada(texto), in: CGRect(x: 40, y: 500, width: 500, height: 125))
            }
            lienzo.endPDFPage()
        }
        lienzo.closePDF()
        return salida as Data
    }

    private static func escribir(_ texto: String, en lienzo: CGContext, cuerpo: CGFloat, en punto: CGPoint) {
        let fuente = CTFontCreateWithName("Helvetica" as CFString, cuerpo, nil)
        let atributos = [kCTFontAttributeName: fuente] as CFDictionary
        lienzo.textPosition = punto
        CTLineDraw(CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, texto as CFString, atributos)), lienzo)
    }

    private static func dibujada(_ texto: String, ancho: Int = 1200) throws -> CGImage {
        let lienzo = try #require(CGContext(data: nil, width: ancho, height: 300, bitsPerComponent: 8, bytesPerRow: 0,
                                            space: CGColorSpaceCreateDeviceRGB(),
                                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        lienzo.setFillColor(CGColor(gray: 1, alpha: 1))
        lienzo.fill(CGRect(x: 0, y: 0, width: ancho, height: 300))
        lienzo.setFillColor(CGColor(gray: 0, alpha: 1))
        escribir(texto, en: lienzo, cuerpo: 72, en: CGPoint(x: 40, y: 120))
        return try #require(lienzo.makeImage())
    }

    static func imagen(_ tipo: UTType, texto: String, ancho: Int = 1200) throws -> Data {
        let salida = NSMutableData()
        let destino = try #require(CGImageDestinationCreateWithData(salida, tipo.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destino, try dibujada(texto, ancho: ancho), nil)
        #expect(CGImageDestinationFinalize(destino))
        return salida as Data
    }
}
