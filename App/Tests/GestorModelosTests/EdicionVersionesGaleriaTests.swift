import CoreGraphics
import CoreImage
import Foundation
import Testing
import UniformTypeIdentifiers
@testable import GestorModelos

@Suite("Galería: volteo, tamaño, quitar fondo y versiones", .estadoDePruebaPropio)
struct EdicionVersionesGaleriaTests {
    private func carpetaTemporal() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("versiones-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func escribirPNG(en url: URL, ancho: Int, alto: Int) throws {
        guard let contexto = CGContext(data: nil, width: ancho, height: alto, bitsPerComponent: 8, bytesPerRow: 0,
                                       space: CGColorSpaceCreateDeviceRGB(),
                                       bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let imagen = contexto.makeImage(),
              let destino = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { throw Fallo() }
        contexto.setFillColor(red: 0.5, green: 0.5, blue: 0.5, alpha: 1)
        contexto.fill(CGRect(x: 0, y: 0, width: ancho, height: alto))
        CGImageDestinationAddImage(destino, imagen, nil)
        guard CGImageDestinationFinalize(destino) else { throw Fallo() }
    }

    private struct Fallo: Error {}

    /// Rojo a la izquierda, azul a la derecha; devuelve el componente rojo y azul del píxel (x, y) renderizado.
    private func colorEn(_ imagen: CIImage, x: Int, y: Int) throws -> (rojo: CGFloat, azul: CGFloat) {
        let contexto = CIContext()
        guard let cg = contexto.createCGImage(imagen, from: imagen.extent) else { throw Fallo() }
        var pixel = [UInt8](repeating: 0, count: 4)
        guard let espacio = Optional(CGColorSpaceCreateDeviceRGB()),
              let lienzo = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                     space: espacio, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw Fallo() }
        lienzo.draw(cg, in: CGRect(x: -CGFloat(x), y: -CGFloat(y), width: CGFloat(cg.width), height: CGFloat(cg.height)))
        return (CGFloat(pixel[0]) / 255, CGFloat(pixel[2]) / 255)
    }

    @Test("El volteo horizontal intercambia los lados; sin volteo, el lado izquierdo queda como estaba")
    func volteoHorizontal() throws {
        let izquierda = CIImage(color: .red).cropped(to: CGRect(x: 0, y: 0, width: 50, height: 20))
        let derecha = CIImage(color: .blue).cropped(to: CGRect(x: 50, y: 0, width: 50, height: 20))
        let entrada = derecha.composited(over: izquierda).cropped(to: CGRect(x: 0, y: 0, width: 100, height: 20))

        let normal = EditorRapidoImagen.editar(entrada, RecetaEdicionImagen())
        let antes = try colorEn(normal, x: 5, y: 10)
        #expect(antes.rojo > 0.9 && antes.azul < 0.1)

        var receta = RecetaEdicionImagen()
        receta.volteoHorizontal = true
        let volteada = EditorRapidoImagen.editar(entrada, receta)
        #expect(volteada.extent.size == CGSize(width: 100, height: 20))
        let despues = try colorEn(volteada, x: 5, y: 10)
        #expect(despues.azul > 0.9 && despues.rojo < 0.1)
    }

    @Test("Mostrar el tamaño natural no fija la receta; escribir otro lado sí")
    func textoDeTamanoNoFijaLaReceta() {
        let base = CGSize(width: 512, height: 512)
        let neutra = RecetaEdicionImagen()
        #expect(EditorRapidoImagen.dimensionAlEscribir("512", lado: .ancho, receta: neutra,
                                                       bloquearProporcion: true, tamanoBase: base) == nil)
        #expect(EditorRapidoImagen.dimensionAlEscribir("512", lado: .alto, receta: neutra,
                                                       bloquearProporcion: true, tamanoBase: base) == nil)

        var receta = RecetaEdicionImagen()
        receta.proporcion = .dieciseisNueve
        receta.giros = 1
        let actual = EditorRapidoImagen.tamanoSalida(de: base, receta)
        #expect(actual == CGSize(width: 288, height: 512))
        #expect(EditorRapidoImagen.dimensionAlEscribir("288", lado: .ancho, receta: receta,
                                                       bloquearProporcion: true, tamanoBase: base) == nil)
        #expect(EditorRapidoImagen.dimensionAlEscribir("300", lado: .ancho, receta: receta,
                                                       bloquearProporcion: true, tamanoBase: base)
                == DimensionSalida(ancho: 300, alto: 533))
        #expect(EditorRapidoImagen.dimensionAlEscribir("300", lado: .ancho, receta: receta,
                                                       bloquearProporcion: false, tamanoBase: base)
                == DimensionSalida(ancho: 300, alto: 512))
        #expect(EditorRapidoImagen.dimensionAlEscribir("2", lado: .ancho, receta: receta,
                                                       bloquearProporcion: true, tamanoBase: base) == nil)
    }

    @Test("Con proporción bloqueada, cambiar un lado recalcula el otro")
    func proporcionBloqueada() {
        let actual = CGSize(width: 200, height: 100)
        let ancho = EditorRapidoImagen.dimensionConProporcion(cambiando: .ancho, a: 100, tamanoActual: actual)
        #expect(ancho == DimensionSalida(ancho: 100, alto: 50))
        let alto = EditorRapidoImagen.dimensionConProporcion(cambiando: .alto, a: 25, tamanoActual: actual)
        #expect(alto == DimensionSalida(ancho: 50, alto: 25))
    }

    @Test("La redimensión fija el tamaño de salida y el cálculo previo coincide con la edición real")
    func redimension() {
        let entrada = CIImage(color: .green).cropped(to: CGRect(x: 0, y: 0, width: 200, height: 100))
        var receta = RecetaEdicionImagen()
        receta.dimension = DimensionSalida(ancho: 100, alto: 50)
        #expect(EditorRapidoImagen.tamanoSalida(de: CGSize(width: 200, height: 100), receta) == CGSize(width: 100, height: 50))
        #expect(EditorRapidoImagen.editar(entrada, receta).extent.size == CGSize(width: 100, height: 50))
        receta.giros = 1
        receta.dimension = nil
        #expect(EditorRapidoImagen.tamanoSalida(de: CGSize(width: 200, height: 100), receta) == CGSize(width: 100, height: 200))
        #expect(EditorRapidoImagen.editar(entrada, receta).extent.size == CGSize(width: 100, height: 200))
    }

    @Test("Quitar fondo sin sujeto detectable devuelve un error tipado y no crea nada")
    func quitarFondoSinSujeto() {
        let plano = CIImage(color: .gray).cropped(to: CGRect(x: 0, y: 0, width: 64, height: 64))
        #expect(throws: EditorRapidoImagen.Fallo.sinSujeto) {
            try EditorRapidoImagen.quitarFondo(plano)
        }
    }

    @MainActor
    @Test("Ampliar en Estudio carga la imagen real en el modo de ampliación existente")
    func preparaAmpliacionEnEstudio() throws {
        let raiz = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: raiz) }
        let archivo = raiz.appendingPathComponent("foto.png")
        try escribirPNG(en: archivo, ancho: 64, alto: 48)
        let estudio = AlmacenEstudio()
        let imagen = ImagenEditableGaleria(jobId: "job-7", ruta: archivo.path)

        #expect(PreparacionUpscaleGaleria.preparar(imagen, en: estudio, raiz: raiz))
        #expect(estudio.modalidad == .imagen)
        #expect(estudio.modoImagen == .upscale)
        #expect(estudio.entradaImagen?.id == "job-7")
        #expect(estudio.entradaImagen?.ruta == archivo.path)
        #expect(estudio.entradaImagen?.desdeGaleria == true)
        let atributos = try FileManager.default.attributesOfItem(atPath: archivo.path)
        let bytes = try #require((atributos[.size] as? NSNumber)?.intValue)
        #expect(estudio.entradaImagen?.bytes == bytes)
    }

    @MainActor
    @Test("Ampliar rechaza una ruta que no es de la Galería o está vacía")
    func rechazaAmpliacionFueraDeLaGaleria() throws {
        let raiz = try carpetaTemporal()
        let fuera = try carpetaTemporal()
        defer {
            try? FileManager.default.removeItem(at: raiz)
            try? FileManager.default.removeItem(at: fuera)
        }
        let archivo = fuera.appendingPathComponent("fuera.png")
        try escribirPNG(en: archivo, ancho: 32, alto: 32)
        let estudio = AlmacenEstudio()
        #expect(!PreparacionUpscaleGaleria.preparar(
            ImagenEditableGaleria(jobId: "j", ruta: archivo.path), en: estudio, raiz: raiz))
        #expect(estudio.entradaImagen == nil)
        #expect(estudio.modoImagen == .txt2img)
    }

    @Test("Eliminar una edición borra su archivo y su receta; el original queda intacto")
    func eliminarSoloEdicion() throws {
        let carpeta = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let origen = carpeta.appendingPathComponent("foto.png")
        try escribirPNG(en: origen, ancho: 40, alto: 40)
        let bytesOriginal = try Data(contentsOf: origen)
        var receta = RecetaEdicionImagen()
        receta.giros = 1
        let version = try EditorRapidoImagen.guardarVersion(origen: origen, receta: receta, jobIdOriginal: "j")

        try EditorRapidoImagen.eliminarVersion(version)

        #expect(!FileManager.default.fileExists(atPath: version.ruta))
        #expect(!FileManager.default.fileExists(atPath: version.recetaRuta))
        #expect(try Data(contentsOf: origen) == bytesOriginal)
    }

    @Test("Un original jamás se puede eliminar como si fuera una edición")
    func noBorraElOriginal() throws {
        let carpeta = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let origen = carpeta.appendingPathComponent("foto.png")
        try escribirPNG(en: origen, ancho: 20, alto: 20)
        let falsa = VersionEditadaGaleria(id: "x", jobIdOriginal: "j", rutaOriginal: origen.path, ruta: origen.path,
                                          recetaRuta: origen.path, receta: RecetaEdicionImagen(), fecha: Date())
        #expect(throws: EditorRapidoImagen.Fallo.noEsVersion(origen.path)) {
            try EditorRapidoImagen.eliminarVersion(falsa)
        }
        #expect(FileManager.default.fileExists(atPath: origen.path))
    }

    @Test("Una edición en la carpeta ediciones de otra generación no se borra")
    func rechazaEdicionDeOtraGeneracion() throws {
        let carpeta = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let original = carpeta.appendingPathComponent("original.png")
        try escribirPNG(en: original, ancho: 16, alto: 16)
        let otra = carpeta.appendingPathComponent("otra/ediciones", isDirectory: true)
        try FileManager.default.createDirectory(at: otra, withIntermediateDirectories: true)
        let archivo = otra.appendingPathComponent("copia.png")
        try escribirPNG(en: archivo, ancho: 8, alto: 8)
        let receta = archivo.deletingPathExtension().appendingPathExtension("receta.json")
        try Data("{}".utf8).write(to: receta)
        let version = VersionEditadaGaleria(
            id: "copia.png", jobIdOriginal: "otra", rutaOriginal: original.path,
            ruta: archivo.path, recetaRuta: receta.path,
            receta: RecetaEdicionImagen(), fecha: Date())

        #expect(throws: EditorRapidoImagen.Fallo.noEsVersion(archivo.path)) {
            try EditorRapidoImagen.eliminarVersion(version)
        }
        #expect(FileManager.default.fileExists(atPath: archivo.path))
        #expect(FileManager.default.fileExists(atPath: receta.path))
    }

    @Test("No borra archivos en otra carpeta ediciones con un original ajeno")
    func rechazaEdicionFueraDelOriginal() throws {
        let carpeta = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let origen = carpeta.appendingPathComponent("original.png")
        try escribirPNG(en: origen, ancho: 16, alto: 16)
        let carpetaAjena = carpeta.appendingPathComponent("ajena/ediciones", isDirectory: true)
        try FileManager.default.createDirectory(at: carpetaAjena, withIntermediateDirectories: true)
        let ajena = carpetaAjena.appendingPathComponent("archivo.png")
        try Data("no borrar".utf8).write(to: ajena)
        let versionFalsa = VersionEditadaGaleria(
            id: ajena.lastPathComponent, jobIdOriginal: "job-original",
            rutaOriginal: origen.path, ruta: ajena.path,
            recetaRuta: ajena.deletingPathExtension().appendingPathExtension("receta.json").path,
            receta: RecetaEdicionImagen(), fecha: Date())

        #expect(throws: EditorRapidoImagen.Fallo.noEsVersion(ajena.path)) {
            try EditorRapidoImagen.eliminarVersion(versionFalsa)
        }
        #expect(try Data(contentsOf: ajena) == Data("no borrar".utf8))
    }

    @Test("El resumen de la receta nombra solo lo que cambia")
    func resumenDeReceta() {
        #expect(EditorRapidoImagen.resumen(RecetaEdicionImagen()) == "Sin cambios")
        var receta = RecetaEdicionImagen()
        receta.proporcion = .dieciseisNueve
        receta.volteoVertical = true
        receta.saturacion = 0
        #expect(EditorRapidoImagen.resumen(receta) == "Recorte 16:9 · Volteo vertical · Saturación 0,00")
    }

    @MainActor
    @Test("Quitar una versión del store no toca las demás ni al original")
    func quitarVersionDelStore() {
        var estado = OrganizacionGaleria()
        let receta = RecetaEdicionImagen()
        estado.registrarVersion(VersionEditadaGaleria(id: "1", jobIdOriginal: "j", rutaOriginal: "/o", ruta: "/1",
                                                     recetaRuta: "/1.json", receta: receta, fecha: Date()))
        estado.registrarVersion(VersionEditadaGaleria(id: "2", jobIdOriginal: "j", rutaOriginal: "/o", ruta: "/2",
                                                     recetaRuta: "/2.json", receta: receta, fecha: Date()))
        estado.eliminarVersion("1", de: "j")
        #expect(estado.versionesDe("j").map(\.id) == ["2"])
        estado.eliminarVersion("2", de: "j")
        #expect(estado.versionesDe("j").isEmpty)
    }
}
