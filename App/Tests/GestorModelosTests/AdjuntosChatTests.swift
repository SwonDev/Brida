//
//  AdjuntosChatTests.swift — de punta a punta: cada adjunto llega al modelo o se explica por qué no.
//

import ArbolPulsable
import CoreGraphics
import Foundation
import GestorModelosCore
import ImageIO
import Synchronization
import Testing
import UniformTypeIdentifiers
import zlib
@testable import GestorModelos

private final class TransporteEcoAdjuntos: TransporteChat, @unchecked Sendable {
    private let guardada = Mutex<SolicitudChatVLM?>(nil)

    var ultimaSolicitud: SolicitudChatVLM? { guardada.withLock { $0 } }

    func responder(_ solicitud: SolicitudChatVLM) -> AsyncThrowingStream<EventoChatVLM, Error> {
        guardada.withLock { $0 = solicitud }
        let ultimo = solicitud.mensajes.last
        var eco = "Recibido: \(ultimo?.texto ?? "")"
        for uri in ultimo?.imagenes ?? [] {
            let partes = uri.split(separator: ",", maxSplits: 1)
            let cabecera = partes.first.map(String.init) ?? ""
            let datos = partes.count > 1 ? Data(base64Encoded: String(partes[1])) ?? Data() : Data()
            let inicio = datos.prefix(4).map { String(format: "%02X", $0) }.joined()
            eco += " [\(cabecera) \(datos.count) bytes \(inicio)]"
        }
        return AsyncThrowingStream { continuacion in
            continuacion.yield(.texto(eco))
            continuacion.yield(.fin(FinRespuestaChatVLM(texto: nil, razonamiento: nil, truncado: false, modelo: "modelo")))
            continuacion.finish()
        }
    }

    func detener() async {}
}

@Suite("Adjuntos del chat", .estadoDePruebaPropio)
@MainActor
struct AdjuntosChatTests {
    // MARK: Altas y envíos

    @Test("PDF, DOCX, Markdown y código llegan al modelo y el modelo devuelve lo recibido")
    func documentosLleganAlModelo() async throws {
        let carpeta = try carpetaTemporal("documentos")
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let pdf = try escribir(pdfConTexto("Texto PDF de prueba 2026"), como: "contrato.pdf", en: carpeta)
        let docx = try escribir(ZipPrueba.docx(textos: ["Acuerdo DOCX 7788"]), como: "acuerdo.docx", en: carpeta)
        let md = try escribir(Data("Contenido Markdown 9090".utf8), como: "notas.md", en: carpeta)
        let codigo = try escribir(Data("let saludo = \"hola\"".utf8), como: "saludo.swift", en: carpeta)

        let transporte = TransporteEcoAdjuntos()
        let almacen = try await hacerAlmacen(carpeta, transporte: transporte, vision: true)
        almacen.texto = "Resume los archivos"
        let aviso = await almacen.admitirAdjuntos([pdf, docx, md, codigo])
        #expect(aviso == nil)
        #expect(almacen.documentosAdjuntos.count == 4)
        #expect(almacen.documentosAdjuntos.map(\.tipo).contains(.pdf))
        #expect(almacen.documentosAdjuntos.map(\.tipo).contains(.docx))
        #expect(almacen.documentosAdjuntos.filter { $0.tipo == .texto }.count == 2)

        await almacen.enviar()
        let peticion = try #require(transporte.ultimaSolicitud?.mensajes.last)
        #expect(peticion.imagenes.isEmpty)
        #expect(peticion.texto.contains("Texto PDF de prueba 2026"))
        #expect(peticion.texto.contains("Acuerdo DOCX 7788"))
        #expect(peticion.texto.contains("Contenido Markdown 9090"))
        #expect(peticion.texto.contains("let saludo = \"hola\""))
        #expect(peticion.texto.contains(TextosZona02a.t("chat.documentos.son-datos")))
        let respuesta = try #require(almacen.conversacionActiva?.mensajes.last?.texto)
        #expect(respuesta.contains("Acuerdo DOCX 7788"))
    }

    @Test("Texto plano, JSON y código con extensiones poco comunes llegan al modelo")
    func textoYJsonLleganAlModelo() async throws {
        let carpeta = try carpetaTemporal("texto")
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let txt = try escribir(Data("Actas de la reunión 31415".utf8), como: "acta.txt", en: carpeta)
        let json = try escribir(Data(#"{"clave":"valor 2718"}"#.utf8), como: "datos.json", en: carpeta)
        let rust = try escribir(Data("fn main() { println!(\"hola 1618\"); }".utf8), como: "main.rs", en: carpeta)

        let transporte = TransporteEcoAdjuntos()
        let almacen = try await hacerAlmacen(carpeta, transporte: transporte, vision: true)
        almacen.texto = "Lee esto"
        #expect(await almacen.admitirAdjuntos([txt, json, rust]) == nil)
        #expect(almacen.documentosAdjuntos.count == 3)
        await almacen.enviar()
        let peticion = try #require(transporte.ultimaSolicitud?.mensajes.last)
        #expect(peticion.texto.contains("Actas de la reunión 31415"))
        #expect(peticion.texto.contains("valor 2718"))
        #expect(peticion.texto.contains("hola 1618"))
    }

    @Test("Una imagen PNG y una HEIC llegan al modelo con visión; la HEIC se envía como JPEG")
    func imagenesPngYHeicLleganAlModelo() async throws {
        let carpeta = try carpetaTemporal("imagenes")
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let png = try escribir(try LectorAdjuntosAsistenteTests.imagen(.png, texto: "IMAGEN PNG 1111"), como: "foto.png", en: carpeta)
        let heic = try escribir(try LectorAdjuntosAsistenteTests.imagen(.heic, texto: "IMAGEN HEIC 2222"), como: "foto.heic", en: carpeta)

        let transporte = TransporteEcoAdjuntos()
        let almacen = try await hacerAlmacen(carpeta, transporte: transporte, vision: true)
        almacen.texto = "Mira las fotos"
        #expect(await almacen.admitirAdjuntos([png, heic]) == nil)
        #expect(almacen.adjuntos.count == 2)
        #expect(almacen.adjuntos[0].mime == "image/png")
        #expect(["image/heic", "image/heif"].contains(almacen.adjuntos[1].mime))

        await almacen.enviar()
        #expect(almacen.avisoAdjunto == nil)
        let peticion = try #require(transporte.ultimaSolicitud?.mensajes.last)
        #expect(peticion.imagenes.count == 2)
        let primera = peticion.imagenes[0]
        #expect(primera.hasPrefix("data:image/png;base64,"))
        let bytesPNG = try #require(Data(base64Encoded: String(primera.dropFirst("data:image/png;base64,".count))))
        #expect(Array(bytesPNG.prefix(4)) == [0x89, 0x50, 0x4E, 0x47])

        let segunda = peticion.imagenes[1]
        #expect(segunda.hasPrefix("data:image/jpeg;base64,"))
        let bytesJPEG = try #require(Data(base64Encoded: String(segunda.dropFirst("data:image/jpeg;base64,".count))))
        #expect(Array(bytesJPEG.prefix(3)) == [0xFF, 0xD8, 0xFF])
        #expect(almacen.conversacionActiva?.mensajes.first?.imagenes.count == 2)
    }

    @Test("Un modelo sin visión recibe el texto que se lee en la imagen",
          .enabled(if: LectorDeImagenes.funciona, Comment(rawValue: LectorDeImagenes.motivo)))
    func modeloSinVisionRecibeTextoDeLaImagen() async throws {
        let carpeta = try carpetaTemporal("sin-vision")
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let imagen = try escribir(try LectorAdjuntosAsistenteTests.imagen(.png, texto: "ERROR 4242 EN LA CARGA"), como: "captura.png", en: carpeta)
        let transporte = TransporteEcoAdjuntos()
        let almacen = try await hacerAlmacen(carpeta, transporte: transporte, vision: false)
        almacen.texto = "¿Qué dice la captura?"
        #expect(await almacen.admitirAdjuntos([imagen]) == nil)
        #expect(almacen.soloLeeImagenes)
        await almacen.enviar()
        #expect(almacen.avisoAdjunto == nil)
        let peticion = try #require(transporte.ultimaSolicitud?.mensajes.last)
        #expect(peticion.imagenes.isEmpty)
        #expect(peticion.texto.contains("4242"))
        #expect(almacen.conversacionActiva?.mensajes.first?.imagenes.count == 1)
        #expect(almacen.conversacionActiva?.mensajes.last?.texto.contains("4242") == true)
    }

    @Test("Un modelo sin visión no envía una imagen sin texto: lo dice, conserva el cuadro y no registra el mensaje",
          .enabled(if: LectorDeImagenes.funciona, Comment(rawValue: LectorDeImagenes.motivo)))
    func modeloSinVisionNoEnviaImagenSinTexto() async throws {
        let carpeta = try carpetaTemporal("sin-texto")
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let blanco = try escribir(try imagenEnBlancoPNG(), como: "blanco.png", en: carpeta)
        let transporte = TransporteEcoAdjuntos()
        let almacen = try await hacerAlmacen(carpeta, transporte: transporte, vision: false)
        almacen.texto = "Explica esta imagen"
        #expect(await almacen.admitirAdjuntos([blanco]) == nil)
        await almacen.enviar()

        #expect(transporte.ultimaSolicitud == nil)
        #expect(almacen.conversacionActiva == nil)
        #expect(almacen.texto == "Explica esta imagen")
        #expect(almacen.adjuntos.count == 1)
        #expect(almacen.avisoAdjunto == ErrorAdjuntoChatVLM.sinTextoNoVision("blanco.png").mensaje)
        #expect(almacen.avisoAdjunto?.contains("blanco.png") == true)
        #expect(TextosZona02a.t("chat.adjunto.sin-vision.sin-texto", "blanco.png",
                                locale: Locale(identifier: "es")).contains("modelo con visión"))
    }

    // MARK: Rechazos explicados

    @Test("Una carpeta, un formato no admitido y una imagen falsa se explican sin perder los archivos buenos")
    func carpetaNoAdmitidoEImagenFalsa() async throws {
        let carpeta = try carpetaTemporal("mixto")
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let subcarpeta = carpeta.appendingPathComponent("documentos", isDirectory: true)
        try FileManager.default.createDirectory(at: subcarpeta, withIntermediateDirectories: true)
        let buenoTxt = try escribir(Data("Válido 1001".utf8), como: "válido.txt", en: carpeta)
        let buenoMd = try escribir(Data("También válido 1002".utf8), como: "otro.md", en: carpeta)
        let zip = try escribir(Data("PK\u{3}\u{4}no importa".utf8), como: "paquete.zip", en: carpeta)
        let falsa = try escribir(Data("no soy una imagen".utf8), como: "falsa.png", en: carpeta)

        let transporte = TransporteEcoAdjuntos()
        let almacen = try await hacerAlmacen(carpeta, transporte: transporte, vision: true)
        let aviso = await almacen.admitirAdjuntos([subcarpeta, buenoTxt, zip, falsa, buenoMd])
        let mensaje = try #require(aviso)
        #expect(almacen.documentosAdjuntos.count == 2)
        #expect(almacen.documentosAdjuntos.map(\.contenido).contains("Válido 1001"))
        #expect(almacen.documentosAdjuntos.map(\.contenido).contains("También válido 1002"))
        #expect(mensaje.contains(TextosZona02a.t("chat.adjunto.es-carpeta", "documentos")))
        #expect(mensaje.contains(TextosZona02a.t("chat.adjunto.tipo-no-admitido", "paquete.zip")))
        #expect(mensaje.contains(TextosZona02a.t("chat.adjunto.imagen-invalida", "falsa.png")))
        #expect(TextosZona02a.t("chat.adjunto.es-carpeta", "x", locale: Locale(identifier: "es")).contains("archivos"))
        #expect(TextosZona02a.t("chat.adjunto.tipo-no-admitido", "x", locale: Locale(identifier: "es")).contains("DOCX"))
        #expect(TextosZona02a.t("chat.adjunto.imagen-invalida", "x", locale: Locale(identifier: "es")).contains("HEIC"))
    }

    @Test("Un archivo enorme, uno sin permiso y uno con demasiado texto dicen cuánto ocupa y qué hacer")
    func enormeSinPermisoYDemasiadoTexto() async throws {
        let carpeta = try carpetaTemporal("limites")
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let enorme = carpeta.appendingPathComponent("enorme.txt")
        FileManager.default.createFile(atPath: enorme.path, contents: nil)
        let manejador = try FileHandle(forWritingTo: enorme)
        try manejador.truncate(atOffset: 9_000_000)
        try manejador.close()

        let secreto = try escribir(Data("privado".utf8), como: "secreto.txt", en: carpeta)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: secreto.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: secreto.path) }
        let largo = try escribir(Data(String(repeating: "a", count: 40_000).utf8), como: "largo.txt", en: carpeta)

        let transporte = TransporteEcoAdjuntos()
        let almacen = try await hacerAlmacen(carpeta, transporte: transporte, vision: true)
        let aviso = await almacen.admitirAdjuntos([enorme, secreto, largo])
        let mensaje = try #require(aviso)
        #expect(almacen.documentosAdjuntos.isEmpty && almacen.adjuntos.isEmpty)
        let esperadoEnorme = TextosZona02a.t("chat.adjunto.demasiado-grande", "enorme.txt",
                                             FormatoNumeros.bytes(9_000_000), FormatoNumeros.bytes(8 * 1024 * 1024))
        #expect(mensaje.contains(esperadoEnorme))
        #expect(mensaje.contains(TextosZona02a.t("chat.adjunto.sin-permiso", "secreto.txt")))
        #expect(mensaje.contains(ErrorLecturaAdjunto.demasiadoTexto.mensaje("largo.txt")))
        #expect(TextosZona02a.t("chat.adjunto.demasiado-grande", "x", "1 MB", "8 MB",
                                locale: Locale(identifier: "es")).contains("más pequeña"))
        #expect(TextosZona02a.t("chat.adjunto.sin-permiso", "x",
                                locale: Locale(identifier: "es")).contains("permiso de lectura"))
    }

    @Test("Si una imagen admitida pierde el permiso antes de enviar, no se envía sin el adjunto")
    func imagenSinPermisoAlEnviar() async throws {
        let carpeta = try carpetaTemporal("permiso-envio")
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let imagen = try escribir(try LectorAdjuntosAsistenteTests.imagen(.png, texto: "HOLA 5050"), como: "captura.png", en: carpeta)
        let transporte = TransporteEcoAdjuntos()
        let almacen = try await hacerAlmacen(carpeta, transporte: transporte, vision: true)
        almacen.texto = "Mira esto"
        #expect(await almacen.admitirAdjuntos([imagen]) == nil)
        #expect(almacen.adjuntos.count == 1)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: imagen.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: imagen.path) }

        await almacen.enviar()
        #expect(transporte.ultimaSolicitud == nil)
        #expect(almacen.conversacionActiva == nil)
        #expect(almacen.texto == "Mira esto")
        #expect(almacen.adjuntos.count == 1)
        #expect(almacen.avisoAdjunto == ErrorAdjuntoChatVLM.sinPermiso("captura.png").mensaje)
    }

    @Test("El tope de cuatro no descarta en silencio: dice el nombre de lo que sobra")
    func topeDeCuatro() async throws {
        let carpeta = try carpetaTemporal("tope")
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let nombres = ["uno.txt", "dos.txt", "tres.txt", "cuatro.txt", "cinco.txt"]
        let urls = try nombres.enumerated().map { indice, nombre in
            try escribir(Data("Contenido \(indice + 1)".utf8), como: nombre, en: carpeta)
        }
        let transporte = TransporteEcoAdjuntos()
        let almacen = try await hacerAlmacen(carpeta, transporte: transporte, vision: true)
        let aviso = await almacen.admitirAdjuntos(urls)
        #expect(almacen.documentosAdjuntos.count == 4)
        #expect(almacen.documentosAdjuntos.map(\.nombre) == Array(nombres.prefix(4)))
        let nombreCinco = TextosZona02a.t("chat.adjunto.nombre", "cinco.txt")
        #expect(aviso == TextosZona02a.t("chat.adjunto.sobran", nombreCinco))
        #expect(TextosZona02a.t("chat.adjunto.sobran", nombreCinco,
                                locale: Locale(identifier: "es")).contains("otro mensaje"))
    }

    @Test("Una imagen repetida se dice y no se añade dos veces")
    func imagenDuplicada() async throws {
        let carpeta = try carpetaTemporal("duplicada")
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let imagen = try escribir(try LectorAdjuntosAsistenteTests.imagen(.png, texto: "HOLA 6060"), como: "foto.png", en: carpeta)
        let transporte = TransporteEcoAdjuntos()
        let almacen = try await hacerAlmacen(carpeta, transporte: transporte, vision: true)
        let aviso = await almacen.admitirAdjuntos([imagen, imagen])
        #expect(almacen.adjuntos.count == 1)
        #expect(aviso == ErrorAdjuntoChatVLM.duplicado("foto.png").mensaje)
    }

    @Test("Un DOCX con demasiado texto se rechaza antes de enviarlo")
    func docxDemasiadoTextoEnChat() async throws {
        let carpeta = try carpetaTemporal("docx-largo")
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let docx = try escribir(ZipPrueba.docx(textos: [String(repeating: "a", count: 40_000)]), como: "largo.docx", en: carpeta)
        let transporte = TransporteEcoAdjuntos()
        let almacen = try await hacerAlmacen(carpeta, transporte: transporte, vision: true)
        let aviso = await almacen.admitirAdjuntos([docx])
        #expect(almacen.documentosAdjuntos.isEmpty)
        #expect(aviso == ErrorLecturaAdjunto.demasiadoTexto.mensaje("largo.docx"))
    }

    // MARK: Ayudas

    private func hacerAlmacen(_ carpeta: URL, transporte: TransporteEcoAdjuntos, vision: Bool) async throws -> AlmacenChatVLM {
        let almacen = AlmacenChatVLM(
            repositorio: DirectorioConversacionesVLM(directorio: carpeta.appendingPathComponent("chats", isDirectory: true)),
            harnessesAptos: [.omp],
            fichaOmp: { ModeloSesionOmp(id: $0, vision: vision) },
            transporteHarness: transporte,
            modelosHarness: ["modelo"],
            repositorioBiblioteca: DirectorioBibliotecaChatVLM(directorio: carpeta.appendingPathComponent("biblioteca", isDirectory: true))
        )
        await almacen.elegirHarness(.omp)
        almacen.modelo = "modelo"
        return almacen
    }

    private func carpetaTemporal(_ nombre: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("adjuntos-chat-\(nombre)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func escribir(_ datos: Data, como nombre: String, en carpeta: URL) throws -> URL {
        let url = carpeta.appendingPathComponent(nombre)
        try datos.write(to: url)
        return url
    }

    private func imagenEnBlancoPNG() throws -> Data {
        let lienzo = try #require(CGContext(data: nil, width: 320, height: 200, bitsPerComponent: 8, bytesPerRow: 0,
                                            space: CGColorSpaceCreateDeviceRGB(),
                                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        lienzo.setFillColor(CGColor(gray: 1, alpha: 1))
        lienzo.fill(CGRect(x: 0, y: 0, width: 320, height: 200))
        let imagen = try #require(lienzo.makeImage())
        let salida = NSMutableData()
        let destino = try #require(CGImageDestinationCreateWithData(salida, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destino, imagen, nil)
        #expect(CGImageDestinationFinalize(destino))
        return salida as Data
    }

    private func pdfConTexto(_ texto: String) -> Data {
        let flujo = "BT /F1 14 Tf 36 240 Td (\(texto)) Tj ET"
        let objetos = [
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 300] /Resources << /Font << /F1 4 0 R >> >> /Contents 5 0 R >>",
            "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
            "<< /Length \(flujo.utf8.count) >>\nstream\n\(flujo)\nendstream",
        ]
        var pdf = "%PDF-1.4\n"
        var offsets = [0]
        for (indice, objeto) in objetos.enumerated() {
            offsets.append(pdf.utf8.count)
            pdf += "\(indice + 1) 0 obj\n\(objeto)\nendobj\n"
        }
        let inicioXref = pdf.utf8.count
        pdf += "xref\n0 6\n0000000000 65535 f \n"
        for offset in offsets.dropFirst() {
            pdf += String(format: "%010d 00000 n \n", offset)
        }
        pdf += "trailer\n<< /Size 6 /Root 1 0 R >>\nstartxref\n\(inicioXref)\n%%EOF\n"
        return Data(pdf.utf8)
    }
}

@Suite("Lector DOCX", .estadoDePruebaPropio)
struct LectorDOCXTests {
    @Test("Lee párrafos y tablas de un DOCX comprimido con deflate")
    func parrafosYTablas() throws {
        let cuerpo = """
        <w:p><w:r><w:t>Primer párrafo 1234</w:t></w:r></w:p>
        <w:p><w:r><w:t>Segundo </w:t></w:r><w:r><w:t>párrafo</w:t></w:r></w:p>
        <w:tbl><w:tr>
        <w:tc><w:p><w:r><w:t>Celda A</w:t></w:r></w:p></w:tc>
        <w:tc><w:p><w:r><w:t>Celda B</w:t></w:r></w:p></w:tc>
        </w:tr></w:tbl>
        """
        let datos = ZipPrueba.docx(contenido: ZipPrueba.documentoXML(cuerpo), metodo: 8)
        let texto = try LectorDOCX.leer(.pegado(datos))
        #expect(texto.contains("Primer párrafo 1234"))
        #expect(texto.contains("Segundo párrafo"))
        #expect(texto.contains("Celda A"))
        #expect(texto.contains("Celda B"))
    }

    @Test("Lee también un DOCX sin comprimir y lo extrae como documento del chat")
    func docxSinComprimir() async throws {
        let carpeta = try carpetaTemporal("docx-sin-comprimir")
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let url = carpeta.appendingPathComponent("simple.docx")
        try ZipPrueba.docx(textos: ["Texto guardado 5555"], metodo: 0).write(to: url)
        let documento = try await ExtractorAdjuntoChatVLM.extraer(url)
        #expect(documento.tipo == .docx)
        #expect(documento.nombre == "simple.docx")
        #expect(documento.contenido.contains("Texto guardado 5555"))
        #expect(documento.etiquetaTipo == "DOCX")
    }

    @Test("Lo que no es un DOCX o está dañado no se abre")
    func rechazos() throws {
        #expect(throws: ErrorLecturaAdjunto.noCoincide) {
            try LectorDOCX.leer(.pegado(Data("no soy un zip".utf8)))
        }
        #expect(throws: ErrorLecturaAdjunto.cifrado) {
            try LectorDOCX.leer(.pegado(Data([0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1, 0, 0])))
        }
        let sinDocumento = ZipPrueba.zip(entradas: [("docProps/app.xml", Data("<a/>".utf8), 0)])
        #expect(throws: ErrorLecturaAdjunto.noCoincide) {
            try LectorDOCX.leer(.pegado(sinDocumento))
        }
        let demasiadoGrande = ZipPrueba.zip(entradas: [("word/document.xml",
                                                        Data(ZipPrueba.documentoXML("<w:p><w:r><w:t>x</w:t></w:r></w:p>").utf8), 8)],
                                            declarandoSinComprimir: 17 * 1024 * 1024)
        #expect(throws: ErrorLecturaAdjunto.demasiadoGrande) {
            try LectorDOCX.leer(.pegado(demasiadoGrande))
        }
        let dañado = ZipPrueba.zip(entradas: [("word/document.xml", Data([0xFF, 0xFF, 0xFF, 0x00]), 8)],
                                   sinComprimirDeclarado: Data(ZipPrueba.documentoXML("<w:p><w:r><w:t>x</w:t></w:r></w:p>").utf8).count)
        #expect(throws: ErrorLecturaAdjunto.danado) {
            try LectorDOCX.leer(.pegado(dañado))
        }
    }

    @Test("Un DOCX con demasiado texto se rechaza con qué hacer")
    func demasiadoTexto() throws {
        let datos = ZipPrueba.docx(textos: [String(repeating: "b", count: 40_000)])
        #expect(throws: ErrorLecturaAdjunto.demasiadoTexto) {
            try LectorDOCX.leer(.pegado(datos))
        }
    }

    private func carpetaTemporal(_ nombre: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("lector-docx-\(nombre)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

private enum ZipPrueba {
    static func documentoXML(_ cuerpo: String) -> String {
        """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body>\(cuerpo)</w:body></w:document>
        """
    }

    static func parrafos(_ textos: [String]) -> String {
        textos.map { "<w:p><w:r><w:t>\(escapar($0))</w:t></w:r></w:p>" }.joined()
    }

    static func docx(textos: [String], metodo: Int = 8) -> Data {
        docx(contenido: documentoXML(parrafos(textos)), metodo: metodo)
    }

    static func docx(contenido: String, metodo: Int = 8) -> Data {
        zip(entradas: [("word/document.xml", Data(contenido.utf8), metodo)])
    }

    static func zip(entradas: [(nombre: String, datos: Data, metodo: Int)],
                    declarandoSinComprimir: Int? = nil,
                    sinComprimirDeclarado: Int? = nil) -> Data {
        var salida = Data()
        var central = Data()
        var offset = 0
        for (indice, entrada) in entradas.enumerated() {
            let comprimido = entrada.metodo == 0 ? entrada.datos : comprimirDeflate(entrada.datos)
            let tamano = indice == 0 ? (declarandoSinComprimir ?? sinComprimirDeclarado ?? entrada.datos.count) : entrada.datos.count
            let nombre = Data(entrada.nombre.utf8)
            salida.u32(0x04034B50)
            salida.u16(20); salida.u16(0); salida.u16(entrada.metodo)
            salida.u16(0); salida.u16(0)
            salida.u32(0); salida.u32(comprimido.count); salida.u32(tamano)
            salida.u16(nombre.count); salida.u16(0)
            salida.append(nombre); salida.append(comprimido)

            central.u32(0x02014B50)
            central.u16(20); central.u16(20); central.u16(0); central.u16(entrada.metodo)
            central.u16(0); central.u16(0); central.u32(0)
            central.u32(comprimido.count); central.u32(tamano)
            central.u16(nombre.count); central.u16(0); central.u16(0)
            central.u16(0); central.u16(0); central.u32(0); central.u32(offset)
            central.append(nombre)
            offset = salida.count
        }
        let inicioCentral = salida.count
        salida.append(central)
        salida.u32(0x06054B50)
        salida.u16(0); salida.u16(0); salida.u16(entradas.count); salida.u16(entradas.count)
        salida.u32(central.count); salida.u32(inicioCentral); salida.u16(0)
        return salida
    }

    private static func escapar(_ texto: String) -> String {
        texto.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    private static func comprimirDeflate(_ datos: Data) -> Data {
        var flujo = z_stream()
        guard deflateInit2_(&flujo, Z_DEFAULT_COMPRESSION, Z_DEFLATED, -15, 8, Z_DEFAULT_STRATEGY,
                            ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else { return Data() }
        defer { deflateEnd(&flujo) }
        var entrada = [UInt8](datos)
        var tramo = [UInt8](repeating: 0, count: 32 * 1024)
        var salida = Data()
        entrada.withUnsafeMutableBufferPointer { origen in
            flujo.next_in = origen.baseAddress
            flujo.avail_in = uInt(origen.count)
            while true {
                var codigo: Int32 = Z_OK
                var escritos = 0
                tramo.withUnsafeMutableBufferPointer { destino in
                    flujo.next_out = destino.baseAddress
                    flujo.avail_out = uInt(destino.count)
                    codigo = deflate(&flujo, Z_FINISH)
                    escritos = destino.count - Int(flujo.avail_out)
                }
                if escritos > 0 { salida.append(contentsOf: tramo.prefix(escritos)) }
                if codigo == Z_STREAM_END { break }
                if codigo != Z_OK && codigo != Z_BUF_ERROR { break }
                if codigo == Z_BUF_ERROR && escritos == 0 { break }
            }
        }
        return salida
    }
}

private extension Data {
    mutating func u16(_ valor: Int) {
        append(UInt8(valor & 0xFF))
        append(UInt8((valor >> 8) & 0xFF))
    }

    mutating func u32(_ valor: Int) {
        append(UInt8(valor & 0xFF))
        append(UInt8((valor >> 8) & 0xFF))
        append(UInt8((valor >> 16) & 0xFF))
        append(UInt8((valor >> 24) & 0xFF))
    }
}
