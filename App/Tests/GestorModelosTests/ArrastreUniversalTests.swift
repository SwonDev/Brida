//
//  ArrastreUniversalTests.swift — clasificación, destinos y UTI del arrastre
//
//  Comprueba el criterio: qué tipo se acepta en cada zona, que el destino
//  correcto se nombra en cada rechazo y que cada archivo se anuncia con su UTI
//  real (imagen, vídeo, audio o dato).
//

import AppKit
import Foundation
import Testing
import UniformTypeIdentifiers
@testable import GestorModelos

@Suite("Arrastre universal: clasificación y destinos", .estadoDePruebaPropio)
struct ArrastreUniversalTests {
    // MARK: - Utilidades

    private func carpetaTemporal() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("arrastre-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func crear(_ nombre: String, en carpeta: URL, bytes: Int = 16) throws -> URL {
        let url = carpeta.appendingPathComponent(nombre)
        try Data(repeating: 7, count: bytes).write(to: url)
        return url
    }

    private func elemento(_ texto: String) -> ElementoSoltarBrida {
        ClasificadorSoltarBrida.clasificar(texto)
    }

    private func plan(_ texto: String, _ contexto: ContextoSoltarBrida) -> PlanSoltarBrida {
        ClasificadorSoltarBrida.plan(para: [elemento(texto)], contexto: contexto)
    }

    // MARK: - Modelos

    @Test("Un .gguf y un .safetensors se dan de alta, también en mayúsculas")
    func modelosSeDanDeAlta() throws {
        let carpeta = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        for nombre in ["modelo.gguf", "LORA.SAFETENSORS"] {
            let url = try crear(nombre, en: carpeta)
            let clasificado = elemento(url.path)
            #expect(clasificado.tipo == .modelo)
            let resultado = plan(url.path, ContextoSoltarBrida(zona: .ventana))
            #expect(resultado.altas == [url])
            #expect(resultado.rechazos.isEmpty)
        }
    }

    @Test("Una carpeta con config.json y pesos es MLX; sin config.json es carpeta de documentos")
    func carpetaMLX() throws {
        let raiz = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: raiz) }
        let mlx = raiz.appendingPathComponent("qwen-mlx", isDirectory: true)
        try FileManager.default.createDirectory(at: mlx, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: mlx.appendingPathComponent("config.json"))
        _ = try crear("pesos.safetensors", en: mlx)

        let documentos = raiz.appendingPathComponent("contratos", isDirectory: true)
        try FileManager.default.createDirectory(at: documentos, withIntermediateDirectories: true)

        #expect(elemento(mlx.path).tipo == .carpetaMLX)
        #expect(elemento(documentos.path).tipo == .carpeta)
        #expect(plan(documentos.path, ContextoSoltarBrida(zona: .ventana)).documentos == [documentos])
    }

    @Test("Un .pt no entra como modelo: el clasificador de modelos es la única puerta")
    func ptNoEsModelo() throws {
        let carpeta = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let url = try crear("pesos.pt", en: carpeta)
        guard case .tipoDesconocido(let ext) = elemento(url.path).tipo else {
            Issue.record("Un .pt no puede clasificarse como modelo")
            return
        }
        #expect(ext == "pt")
        let resultado = plan(url.path, ContextoSoltarBrida(zona: .ventana))
        #expect(resultado.altas.isEmpty)
        #expect(resultado.rechazos.first?.motivo == .tipoNoAdmitido)
        #expect(resultado.rechazos.first?.mensaje.contains("safetensors") == true)
    }

    @Test("Un modelo soltado en Documentos, Estudio o Galería se rechaza y se ofrece el alta")
    func modeloFueraDeSitio() {
        let elementos = [ElementoSoltarBrida(texto: "/x/modelo.gguf", nombre: "modelo.gguf",
                                             url: URL(fileURLWithPath: "/x/modelo.gguf"), tipo: .modelo)]
        for zona in [ZonaSoltarBrida.documentos, .estudio, .galeria] {
            let resultado = ClasificadorSoltarBrida.plan(para: elementos, contexto: ContextoSoltarBrida(zona: zona))
            #expect(resultado.altas.isEmpty)
            #expect(resultado.rechazos.first?.motivo == .modeloFueraDeSitio)
            #expect(resultado.rechazos.first?.sugerencia == .alta)
        }
    }

    // MARK: - Enlaces

    @Test("Hugging Face y Civitai se descargan; otro host se explica")
    func enlaces() {
        let hf = "https://huggingface.co/Qwen/Qwen3.6-27B"
        // El contrato exige la URL canónica /models/<id>; el slug se rechaza con su causa.
        let civitai = "https://civitai.com/models/1234"
        for enlace in [hf, civitai] {
            let clasificado = elemento(enlace)
            guard case .enlaceModelo = clasificado.tipo else {
                Issue.record("«\(enlace)» debe clasificarse como enlace de modelo")
                return
            }
            let resultado = plan(enlace, ContextoSoltarBrida(zona: .galeria))
            #expect(resultado.descargas.count == 1)
            #expect(resultado.rechazos.isEmpty)
        }
        let ajeno = elemento("https://example.com/modelo.gguf")
        guard case .enlaceWeb = ajeno.tipo else {
            Issue.record("Otro host https debe clasificarse como enlace web")
            return
        }
        let rechazo = plan("https://example.com/modelo.gguf", ContextoSoltarBrida(zona: .ventana)).rechazos.first
        #expect(rechazo?.motivo == .enlaceAjeno("example.com"))
        #expect(rechazo?.mensaje.contains("Civitai") == true)
    }

    @Test("Un esquema que no es https ni una ruta existente se rechaza con motivo")
    func esquemaNoAdmitido() {
        let clasificado = elemento("ftp://servidor/modelo.gguf")
        guard case .noAdmitido = clasificado.tipo else {
            Issue.record("ftp debe rechazarse")
            return
        }
        #expect(plan("ftp://servidor/modelo.gguf", ContextoSoltarBrida(zona: .ventana)).rechazos.count == 1)
        #expect(plan("/no/existe/modelo.gguf", ContextoSoltarBrida(zona: .ventana)).rechazos.count == 1)
    }

    // MARK: - Estudio

    @Test("Imagen, vídeo y audio van a su modalidad; en 3D la imagen abre el 3D")
    func mediosAlEstudio() throws {
        let carpeta = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let imagen = try crear("foto.PNG", en: carpeta)
        let video = try crear("clip.mp4", en: carpeta)
        let audio = try crear("tema.flac", en: carpeta)

        let ventana = ContextoSoltarBrida(zona: .ventana)
        #expect(plan(imagen.path, ventana).estudio == [EntradaEstudioSoltarBrida(url: imagen, destino: .imagen)])
        #expect(plan(video.path, ventana).estudio == [EntradaEstudioSoltarBrida(url: video, destino: .video)])

        let sinCover = ContextoSoltarBrida(zona: .estudio, modalidadEstudio: .musica, admiteAudioCover: false)
        #expect(plan(audio.path, sinCover).rechazos.first?.motivo == .audioSinCover)

        let conCover = ContextoSoltarBrida(zona: .estudio, modalidadEstudio: .musica, admiteAudioCover: true)
        #expect(plan(audio.path, conCover).estudio == [EntradaEstudioSoltarBrida(url: audio, destino: .musica)])

        let enTresD = ContextoSoltarBrida(zona: .estudio, modalidadEstudio: .tresD)
        #expect(plan(imagen.path, enTresD).estudio == [EntradaEstudioSoltarBrida(url: imagen, destino: .tresD)])
    }

    @Test("Un documento en el Estudio se rechaza y ofrece Documentos; un medio en Documentos, el Estudio")
    func documentosYMediosCruzados() throws {
        let carpeta = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let pdf = try crear("informe.pdf", en: carpeta)
        let imagen = try crear("foto.jpg", en: carpeta)

        let enEstudio = plan(pdf.path, ContextoSoltarBrida(zona: .estudio))
        #expect(enEstudio.documentos.isEmpty)
        #expect(enEstudio.rechazos.first?.sugerencia == .documentos)
        #expect(enEstudio.rechazos.first?.mensaje.contains("Documentos") == true)

        let enDocumentos = plan(imagen.path, ContextoSoltarBrida(zona: .documentos))
        #expect(enDocumentos.estudio.isEmpty)
        #expect(enDocumentos.rechazos.first?.motivo == .medioEnDocumentos("una imagen"))
        #expect(enDocumentos.rechazos.first?.sugerencia == .estudio)

        #expect(plan(pdf.path, ContextoSoltarBrida(zona: .documentos)).documentos == [pdf])
    }

    @Test("Una malla 3D no se importa y la Galería no recibe archivos")
    func mallaYGaleria() throws {
        let carpeta = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let malla = try crear("escena.ply", en: carpeta)
        let clasificada = elemento(malla.path)
        #expect(clasificada.tipo == .tresD)
        let resultado = plan(malla.path, ContextoSoltarBrida(zona: .ventana))
        #expect(resultado.rechazos.first?.motivo == .mallaSinUso)
        #expect(resultado.rechazos.first?.sugerencia == nil)

        let enGaleria = plan(malla.path, ContextoSoltarBrida(zona: .galeria))
        #expect(enGaleria.rechazos.first?.mensaje.contains("«escena.ply»") == true)
    }

    // MARK: - Límites y textos

    @Test("Se aceptan 20 elementos y se informa de los omitidos")
    func topeDeElementos() throws {
        let carpeta = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let urls = try (0..<25).map { try crear("doc\($0).txt", en: carpeta) }
        let elementos = urls.map { elemento($0.path) }
        let resultado = ClasificadorSoltarBrida.plan(para: elementos,
                                                     contexto: ContextoSoltarBrida(zona: .documentos))
        #expect(resultado.documentos.count == ClasificadorSoltarBrida.maximoElementos)
        #expect(resultado.omitidos == 5)
        let mensaje = MotivoRechazoBrida.exceso(5).mensaje(nombre: "")
        #expect(mensaje.contains("20"))
        #expect(mensaje.contains("5"))
    }

    @Test("Todo rechazo nombra el archivo, el destino correcto y no usa raya larga")
    func textosDeRechazo() {
        let casos: [(ElementoSoltarBrida, ZonaSoltarBrida, String)] = [
            (ElementoSoltarBrida(texto: "a.gguf", nombre: "a.gguf", url: URL(fileURLWithPath: "/a.gguf"), tipo: .modelo),
             .documentos, "Inventario"),
            (ElementoSoltarBrida(texto: "a.pdf", nombre: "a.pdf", url: URL(fileURLWithPath: "/a.pdf"), tipo: .documento),
             .estudio, "Documentos"),
            (ElementoSoltarBrida(texto: "a.png", nombre: "a.png", url: URL(fileURLWithPath: "/a.png"), tipo: .imagen),
             .documentos, "Estudio"),
        ]
        for (elemento, zona, destino) in casos {
            let resultado = ClasificadorSoltarBrida.plan(para: [elemento],
                                                         contexto: ContextoSoltarBrida(zona: zona))
            guard let rechazo = resultado.rechazos.first else {
                Issue.record("«\(elemento.nombre)» debía rechazarse en \(zona.rawValue)")
                continue
            }
            #expect(rechazo.mensaje.contains(elemento.nombre))
            #expect(rechazo.mensaje.contains(destino))
            #expect(!rechazo.mensaje.contains("—"))
        }
    }

    @Test("Un plan vacío no anuncia nada y no acepta nada")
    func planVacio() {
        let resultado = ClasificadorSoltarBrida.plan(para: [], contexto: ContextoSoltarBrida(zona: .ventana))
        #expect(resultado.vacio)
        #expect(resultado.omitidos == 0)
    }
}

@Suite("Arrastre fuera: archivos reales con su UTI", .estadoDePruebaPropio)
@MainActor
struct ArrastreSalidaTests {
    private func carpetaTemporal() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("salida-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func crear(_ nombre: String, en carpeta: URL) throws -> URL {
        let url = carpeta.appendingPathComponent(nombre)
        try Data(repeating: 9, count: 32).write(to: url)
        return url
    }

    @Test("Cada archivo viaja como public.file-url, lo que Finder espera")
    func utiDeArchivo() throws {
        let carpeta = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let png = try crear("salida.png", en: carpeta)
        let pb = NSPasteboard(name: NSPasteboard.Name("arrastre-\(UUID().uuidString)"))
        pb.clearContents()
        #expect(pb.writeObjects([png as NSURL]))
        #expect(pb.types?.contains(.fileURL) == true)
        #expect((pb.propertyList(forType: .fileURL) as? String)?.hasSuffix("salida.png") == true)
    }

    @Test("Una selección de dos viaja como dos elementos, no como uno")
    func dosArchivos() throws {
        let carpeta = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let a = try crear("a.png", en: carpeta)
        let b = try crear("b.png", en: carpeta)
        let pb = NSPasteboard(name: NSPasteboard.Name("arrastre-\(UUID().uuidString)"))
        pb.clearContents()
        #expect(pb.writeObjects([a as NSURL, b as NSURL]))
        #expect(pb.pasteboardItems?.count == 2)
        #expect(pb.types?.contains(.fileURL) == true)
    }
}

@Suite("Servicios de macOS: la selección se valida antes de entregar", .estadoDePruebaPropio)
@MainActor
struct ServiciosBridaTests {
    private func carpetaTemporal() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("servicios-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func crear(_ nombre: String, en carpeta: URL) throws -> URL {
        let url = carpeta.appendingPathComponent(nombre)
        try Data(repeating: 3, count: 8).write(to: url)
        return url
    }

    private func portapapeles(_ urls: [URL]) -> NSPasteboard {
        let pb = NSPasteboard(name: NSPasteboard.Name("brida-prueba-\(UUID().uuidString)"))
        pb.clearContents()
        pb.writeObjects(urls.map { $0 as NSURL })
        return pb
    }

    @Test("Abrir en el Estudio acepta una imagen y rechaza un PDF con su causa")
    func abrirEnElEstudioValida() throws {
        let carpeta = try carpetaTemporal()
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let imagen = try crear("foto.png", en: carpeta)
        let documento = try crear("informe.pdf", en: carpeta)
        let servicios = ServiciosBrida.compartido

        var error: NSString?
        servicios.abrirEnElEstudio(portapapeles([imagen]), userData: nil, error: &error)
        #expect(error == nil)

        error = nil
        servicios.abrirEnElEstudio(portapapeles([documento]), userData: nil, error: &error)
        #expect(error?.contains("informe.pdf") == true)
        #expect(error?.contains("Estudio") == true)
    }

    @Test("Abrir en el Estudio rechaza un enlace con el nombre del enlace, no vacío")
    func enlaceEnElEstudio() {
        let pb = NSPasteboard(name: NSPasteboard.Name("brida-prueba-\(UUID().uuidString)"))
        pb.clearContents()
        pb.writeObjects([URL(string: "https://example.com/foto.png")! as NSURL])
        var error: NSString?
        ServiciosBrida.compartido.abrirEnElEstudio(pb, userData: nil, error: &error)
        #expect(error?.contains("example.com") == true)
        #expect(error?.contains("Estudio") == true)
        #expect(error?.contains("«»") == false)
    }

    @Test("Enviar a Brida rechaza una selección vacía")
    func seleccionVacia() {
        var error: NSString?
        let pb = NSPasteboard(name: NSPasteboard.Name("brida-prueba-\(UUID().uuidString)"))
        pb.clearContents()
        ServiciosBrida.compartido.enviarABrida(pb, userData: nil, error: &error)
        #expect(error != nil)
    }
}
