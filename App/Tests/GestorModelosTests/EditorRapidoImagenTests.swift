import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import GestorModelos

@Suite("Galería: editor rápido no destructivo", .estadoDePruebaPropio)
struct EditorRapidoImagenTests {
    private func carpetaTemporal() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("editor-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Fixture real: PNG o JPEG de un color sólido con el tamaño pedido.
    private func escribirFixture(en url: URL, ancho: Int, alto: Int, tipo: UTType) throws {
        guard let contexto = CGContext(data: nil, width: ancho, height: alto, bitsPerComponent: 8, bytesPerRow: 0,
                                       space: CGColorSpaceCreateDeviceRGB(),
                                       bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw FalloFixture()
        }
        contexto.setFillColor(red: 0.8, green: 0.3, blue: 0.2, alpha: 1)
        contexto.fill(CGRect(x: 0, y: 0, width: ancho, height: alto))
        guard let imagen = contexto.makeImage(),
              let destino = CGImageDestinationCreateWithURL(url as CFURL, tipo.identifier as CFString, 1, nil) else {
            throw FalloFixture()
        }
        CGImageDestinationAddImage(destino, imagen, nil)
        guard CGImageDestinationFinalize(destino) else { throw FalloFixture() }
    }

    private struct FalloFixture: Error {}

    @Test("El recorte 16:9 centrado conserva píxeles enteros dentro de la imagen")
    func recorteCentrado() {
        let rectangulo = EditorRapidoImagen.recorteCentrado(extent: CGRect(x: 0, y: 0, width: 100, height: 100),
                                                            relacion: 16.0 / 9.0)
        #expect(rectangulo == CGRect(x: 0, y: 22, width: 100, height: 56))
    }

    @Test("Girar un cuarto de vuelta intercambia ancho y alto; el recorte se aplica antes")
    func giroYRecorte() {
        let entrada = CIImage(color: .red).cropped(to: CGRect(x: 0, y: 0, width: 200, height: 100))
        var receta = RecetaEdicionImagen()
        receta.giros = 1
        let girada = EditorRapidoImagen.editar(entrada, receta)
        #expect(girada.extent.size == CGSize(width: 100, height: 200))
        receta.proporcion = .cuadrado
        let recortadaYGirada = EditorRapidoImagen.editar(entrada, receta)
        #expect(recortadaYGirada.extent.size == CGSize(width: 100, height: 100))
    }

    @Test("La receta fuerza sus rangos y la receta neutra no cambia la imagen")
    func rangosYNeutra() {
        var receta = RecetaEdicionImagen()
        receta.giros = 5
        receta.exposicion = 9
        receta.contraste = -4
        receta.saturacion = -1
        let normal = receta.normalizada
        #expect(normal.giros == 1)
        #expect(normal.exposicion == 2)
        #expect(normal.contraste == -1)
        #expect(normal.saturacion == 0)
        #expect(RecetaEdicionImagen().esNeutra)
        let entrada = CIImage(color: .blue).cropped(to: CGRect(x: 0, y: 0, width: 64, height: 32))
        #expect(EditorRapidoImagen.editar(entrada, RecetaEdicionImagen()).extent == entrada.extent)
    }

    @Test("Guardar un PNG escribe una versión nueva, deja el original intacto y enlaza su receta")
    func guardarPNGNoDestructivo() throws {
        let carpeta = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let origen = carpeta.appendingPathComponent("foto.png")
        try escribirFixture(en: origen, ancho: 120, alto: 80, tipo: .png)
        let bytesAntes = try Data(contentsOf: origen)

        var receta = RecetaEdicionImagen()
        receta.proporcion = .cuatroTres
        receta.giros = 1
        receta.exposicion = 0.5
        let version = try EditorRapidoImagen.guardarVersion(origen: origen, receta: receta,
                                                            jobIdOriginal: "job-42", fecha: Date(timeIntervalSince1970: 0))

        #expect(try Data(contentsOf: origen) == bytesAntes)
        #expect(version.jobIdOriginal == "job-42")
        #expect(version.rutaOriginal == origen.path)
        #expect(version.ruta.contains("/ediciones/foto-editada-"))
        #expect(version.ruta.hasSuffix(".png"))
        let salida = try #require(CIImage(contentsOf: URL(fileURLWithPath: version.ruta)))
        #expect(salida.extent.size == CGSize(width: 80, height: 106))

        let datos = try Data(contentsOf: URL(fileURLWithPath: version.recetaRuta))
        let decodificada = try JSONDecoder.iso8601.decode(VersionEditadaGaleria.self, from: datos)
        #expect(decodificada.receta == receta.normalizada)
        #expect(decodificada.rutaOriginal == origen.path)
    }

    @Test("Guardar un JPEG conserva su formato")
    func guardarJPEG() throws {
        let carpeta = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let origen = carpeta.appendingPathComponent("retrato.jpeg")
        try escribirFixture(en: origen, ancho: 90, alto: 60, tipo: .jpeg)
        var receta = RecetaEdicionImagen()
        receta.saturacion = 0.4
        let version = try EditorRapidoImagen.guardarVersion(origen: origen, receta: receta, jobIdOriginal: "j")
        #expect(version.ruta.hasSuffix(".jpeg"))
        #expect(CIImage(contentsOf: URL(fileURLWithPath: version.ruta))?.extent.size == CGSize(width: 90, height: 60))
    }

    @Test("El historial permite deshacer cada cambio sin alterar el original")
    func deshacerReceta() {
        var historial = HistorialEdicionImagen()
        var editada = RecetaEdicionImagen()
        editada.giros = 1
        historial.registrar(RecetaEdicionImagen(), comoAnteriorDe: editada)
        var siguiente = editada
        siguiente.exposicion = 0.25
        historial.registrar(editada, comoAnteriorDe: siguiente)

        #expect(historial.deshacer() == editada)
        #expect(historial.deshacer() == RecetaEdicionImagen())
        #expect(historial.deshacer() == nil)
    }

    @Test("Dos guardados seguidos no se pisan y los formatos ajenos se rechazan")
    func noPisaYRechazaFormatos() throws {
        let carpeta = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let origen = carpeta.appendingPathComponent("a.png")
        try escribirFixture(en: origen, ancho: 16, alto: 16, tipo: .png)
        var receta = RecetaEdicionImagen()
        receta.giros = 2
        let fecha = Date(timeIntervalSince1970: 0)
        let primera = try EditorRapidoImagen.guardarVersion(origen: origen, receta: receta, jobIdOriginal: "j", fecha: fecha)
        let segunda = try EditorRapidoImagen.guardarVersion(origen: origen, receta: receta, jobIdOriginal: "j", fecha: fecha)
        #expect(primera.ruta != segunda.ruta)

        let webp = carpeta.appendingPathComponent("b.webp")
        try Data("x".utf8).write(to: webp)
        do {
            _ = try EditorRapidoImagen.guardarVersion(origen: webp, receta: receta, jobIdOriginal: "j")
            Issue.record("un WebP debía rechazarse")
        } catch let fallo as EditorRapidoImagen.Fallo {
            #expect(fallo == .formatoNoSoportado("webp"))
        }
    }
}

private extension JSONDecoder {
    static var iso8601: JSONDecoder {
        let decodificador = JSONDecoder()
        decodificador.dateDecodingStrategy = .iso8601
        return decodificador
    }
}

@Suite("Galería: receta de captura y deshacer del editor", .estadoDePruebaPropio)
struct RecetaCapturaEditorTests {
    @Test("La receta de captura interpreta las claves y acota los valores")
    func recetaDesdeClaves() {
        let receta = RecetaEdicionImagen.desdeClaves(
            "16:9, giro, volteo-h, volteo-v, sinfondo, dimension=300x200, exposicion=9, contraste=-4, saturacion=-1, desconocida=7")
        #expect(receta.proporcion == .dieciseisNueve)
        #expect(receta.giros == 1)
        #expect(receta.volteoHorizontal && receta.volteoVertical)
        #expect(receta.quitarFondo)
        #expect(receta.dimension == DimensionSalida(ancho: 300, alto: 200))
        #expect(receta.exposicion == RecetaEdicionImagen.rangoExposicion.upperBound)
        #expect(receta.contraste == RecetaEdicionImagen.rangoContraste.lowerBound)
        #expect(receta.saturacion == RecetaEdicionImagen.rangoSaturacion.lowerBound)
    }

    @Test("Las claves vacías o desconocidas no alteran la receta neutra")
    func recetaNeutraSinClaves() {
        #expect(RecetaEdicionImagen.desdeClaves("").esNeutra)
        #expect(RecetaEdicionImagen.desdeClaves("otra-cosa, =, giro9").esNeutra)
    }

    @Test("Deshacer vuelve a la receta anterior y vacía el historial al final")
    func deshacerEnOrden() {
        var historial = HistorialEdicionImagen()
        var recetas: [RecetaEdicionImagen] = []
        var actual = RecetaEdicionImagen()
        recetas.append(actual)
        actual.proporcion = .dieciseisNueve
        historial.registrar(recetas.last!, comoAnteriorDe: actual)
        recetas.append(actual)
        actual.giros = 1
        historial.registrar(recetas.last!, comoAnteriorDe: actual)

        #expect(historial.deshacer()?.proporcion == .dieciseisNueve)
        #expect(historial.deshacer()?.esNeutra == true)
        #expect(historial.deshacer() == nil)
    }
}
