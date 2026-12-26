// portabilidad: fixture sintético — imágenes y vídeos generados en una carpeta temporal
//
//  ImportacionGaleriaTests — traer una imagen o un vídeo propio a la Galería
//

import Foundation
import GestorModelosCore
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import GestorModelos

@Suite("Importar en la Galería", .estadoDePruebaPropio)
struct ImportacionGaleriaTests {
    /// Carpeta de trabajo con una raíz de Galería y otra de archivos de la persona.
    private struct Entorno {
        let base: URL
        var raiz: URL { base.appendingPathComponent("generaciones") }
        var origen: URL { base.appendingPathComponent("mis archivos") }

        init() throws {
            base = FileManager.default.temporaryDirectory.appendingPathComponent("importar-\(UUID().uuidString)")
            for carpeta in [raiz, origen] {
                try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
            }
        }

        func retirar() {
            do { try FileManager.default.removeItem(at: base) } catch { Issue.record("No se pudo borrar el temporal") }
        }

        /// Imagen de 6 × 4; con `girada`, guardada como una foto vertical de móvil.
        func imagen(_ nombre: String, tipo: UTType = .png, girada: Bool = false) throws -> URL {
            let url = origen.appendingPathComponent(nombre)
            let lienzo = try #require(CGContext(
                data: nil, width: 6, height: 4, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            let destino = try #require(CGImageDestinationCreateWithURL(url as CFURL, tipo.identifier as CFString, 1, nil))
            CGImageDestinationAddImage(destino, try #require(lienzo.makeImage()),
                                       girada ? [kCGImagePropertyOrientation: 6] as CFDictionary : nil)
            #expect(CGImageDestinationFinalize(destino))
            return url
        }

        /// Nada a medias: ni generaciones ni carpetas temporales.
        func archivosEnGaleria() -> [String] {
            (FileManager.default.enumerator(at: raiz, includingPropertiesForKeys: nil)?
                .compactMap { ($0 as? URL) }.filter { !$0.hasDirectoryPath }.map(\.lastPathComponent) ?? []).sorted()
        }
    }

    @Test("Una imagen se copia, queda privada y sale en la Galería")
    func imagen() async throws {
        let entorno = try Entorno()
        defer { entorno.retirar() }
        let foto = try entorno.imagen("foto.png")
        let resultado = try await ImportacionGaleria.importar(foto, raiz: entorno.raiz)
        #expect(resultado.tipo == "imagen")
        #expect(FileManager.default.fileExists(atPath: foto.path))

        let entrada = try #require(GaleriaGeneraciones.leer(raiz: entorno.raiz).first)
        #expect(entrada.id == resultado.jobId)
        #expect(entorno.archivosEnGaleria() == ["receta.json", "salida.png"])
        let carpeta = entrada.carpeta
        for nombre in ["receta.json", "salida.png"] {
            let atributos = try FileManager.default.attributesOfItem(atPath: carpeta.appendingPathComponent(nombre).path)
            #expect(atributos[.posixPermissions] as? Int == 0o600)
        }
        // El nombre y la carpeta de la persona no se guardan.
        let receta = try String(contentsOf: carpeta.appendingPathComponent("receta.json"), encoding: .utf8)
        #expect(!receta.contains("foto") && !receta.contains("mis archivos"))
        #expect(receta.contains("6x4") && receta.contains(#""modo" : "importado""#))
    }

    @Test("Una foto girada enseña las medidas que se ven")
    func fotoGirada() async throws {
        let entorno = try Entorno()
        defer { entorno.retirar() }
        _ = try await ImportacionGaleria.importar(try entorno.imagen("movil.jpg", tipo: .jpeg, girada: true), raiz: entorno.raiz)
        let carpeta = try #require(GaleriaGeneraciones.leer(raiz: entorno.raiz).first).carpeta
        #expect(try String(contentsOf: carpeta.appendingPathComponent("receta.json"), encoding: .utf8).contains("4x6"))
    }

    @Test("Un vídeo entra con su primer fotograma y se puede suavizar o continuar")
    func video() async throws {
        let entorno = try Entorno()
        defer { entorno.retirar() }
        let clip = entorno.origen.appendingPathComponent("clip.mp4")
        try await escribirVideoDePrueba(clip, fps: 10, fotogramas: 5)
        let resultado = try await ImportacionGaleria.importar(clip, raiz: entorno.raiz)
        #expect(resultado.tipo == "video")
        let entrada = try #require(GaleriaGeneracionesVideo.leer(raiz: entorno.raiz).first)
        #expect(entrada.id == resultado.jobId)
        #expect(entorno.archivosEnGaleria() == ["primer-fotograma.jpg", "receta.json", "salida.mp4"])
    }

    @Test("En el Estudio, un vídeo propio queda listo para suavizar y se suaviza")
    func suavizarPropio() async throws {
        let entorno = try Entorno()
        defer { entorno.retirar() }
        let clip = entorno.origen.appendingPathComponent("vacaciones.mp4")
        try await escribirVideoDePrueba(clip, fps: 10, fotogramas: 5)
        let elegido = try await VideoPorSuavizar.importar(clip, raiz: entorno.raiz)
        #expect(abs(elegido.fps - 10) < 0.5 && abs(elegido.duracion - 0.5) < 0.11)
        #expect(elegido.video.titulo == "vacaciones.mp4" && elegido.video.ruta.path.hasPrefix(entorno.raiz.path))
        let guardado = try #require(GaleriaGeneracionesVideo.leer(raiz: entorno.raiz).first)
        #expect(guardado.id == elegido.video.id && guardado.video.path == elegido.video.ruta.path)
        await #expect(throws: ImportacionGaleria.Fallo.formato) {
            let nota = entorno.origen.appendingPathComponent("nota.mp4")
            try Data("no es un vídeo".utf8).write(to: nota)
            _ = try await VideoPorSuavizar.importar(nota, raiz: entorno.raiz)
        }
        #expect(ImportacionGaleria.tiposVideo.allSatisfy { $0.conforms(to: .movie) })
    }

    @Test("Con varios archivos, uno que falla no impide los demás")
    func varios() async throws {
        let entorno = try Entorno()
        defer { entorno.retirar() }
        let nota = entorno.origen.appendingPathComponent("nota.png")
        try Data("esto no es una imagen".utf8).write(to: nota)
        let (importados, fallo) = await ImportacionGaleria.importar(
            [nota, try entorno.imagen("foto.png")], raiz: entorno.raiz)
        #expect(importados.map(\.tipo) == ["imagen"])
        #expect(fallo?.hasPrefix("nota.png") == true)
    }

    @Test("La extensión no engaña: manda el contenido")
    func formatoFalso() async throws {
        let entorno = try Entorno()
        defer { entorno.retirar() }
        let texto = entorno.origen.appendingPathComponent("nota.png")
        try Data("esto no es una imagen".utf8).write(to: texto)
        await #expect(throws: ImportacionGaleria.Fallo.formato) {
            try await ImportacionGaleria.importar(texto, raiz: entorno.raiz)
        }
        let rota = entorno.origen.appendingPathComponent("rota.mp4")
        try (Data([0, 0, 0, 16]) + Data("ftypisom".utf8) + Data(count: 64)).write(to: rota)
        await #expect(throws: ImportacionGaleria.Fallo.ilegible) {
            try await ImportacionGaleria.importar(rota, raiz: entorno.raiz)
        }
        #expect(entorno.archivosEnGaleria().isEmpty)
    }

    @Test("Los enlaces, las carpetas y los archivos enormes no se copian")
    func rechazados() async throws {
        let entorno = try Entorno()
        defer { entorno.retirar() }
        let enlace = entorno.origen.appendingPathComponent("enlace.png")
        try FileManager.default.createSymbolicLink(at: enlace, withDestinationURL: try entorno.imagen("real.png"))
        for url in [enlace, entorno.origen] {
            await #expect(throws: ImportacionGaleria.Fallo.noRegular) {
                try await ImportacionGaleria.importar(url, raiz: entorno.raiz)
            }
        }
        // Archivo disperso: pesa más del límite sin ocuparlo en disco.
        let enorme = try entorno.imagen("enorme.png")
        let editor = try FileHandle(forWritingTo: enorme)
        try editor.truncate(atOffset: UInt64(ImportacionGaleria.maximoImagen) + 1)
        try editor.close()
        await #expect(throws: ImportacionGaleria.Fallo.tamano(maximo: ImportacionGaleria.maximoImagen)) {
            try await ImportacionGaleria.importar(enorme, raiz: entorno.raiz)
        }
        #expect(entorno.archivosEnGaleria().isEmpty)
    }

    @Test("Sin el almacenamiento elegido se dice, en vez de un error del sistema")
    func sinAlmacenamiento() async throws {
        let entorno = try Entorno()
        defer { entorno.retirar() }
        let foto = try entorno.imagen("foto.png")
        await #expect(throws: ImportacionGaleria.Fallo.sinAlmacenamiento) {
            try await ImportacionGaleria.importar(foto, raiz: URL(fileURLWithPath: "/dev/null/generaciones"))
        }
    }

    @Test("Una imagen de la Galería abre el Estudio como primer fotograma")
    @MainActor
    func usarComoFotograma() async throws {
        let entorno = try Entorno()
        defer { entorno.retirar() }
        let foto = try entorno.imagen("foto.png")
        let estudio = AlmacenEstudio()
        let elemento = ElementoGaleria(jobId: "importada", tipo: "imagen", estado: "Completada",
                                       textos: TextosGeneracion(prompt: ""))
        try ContinuacionVideoGaleria.preparar(estudio: estudio, imagen: elemento, ruta: foto)
        #expect(estudio.modalidad == .video)
        #expect(estudio.entradaVideo?.id == "importada")
        #expect(estudio.entradaVideo?.mime == "image/png")
        #expect(estudio.entradaVideo?.desdeGaleria == true)
        #expect(estudio.entradaVideoFinal == nil)
    }

    @Test("Importar solo se ofrece donde se verá lo importado")
    @MainActor
    func pestanas() {
        #expect(PestanaGaleria.allCases.filter(\.admiteImportar) == [.imagen, .video])
    }
}
