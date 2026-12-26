//
//  GaleriaNombreYRejillaTests.swift — nombre legible, rejilla y limpiar de la Galería
//

import Foundation
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Galería: nombre legible de tarjeta, rejilla de filtros y limpiar", .estadoDePruebaPropio)
struct GaleriaNombreYRejillaTests {
    @Test("El nombre de tarjeta quita la extensión y el hash, y lo humaniza igual que Inicio y Perfiles")
    func nombreLegibleSinExtensionNiHash() {
        #expect(TextosGaleria.nombreLegible(modeloId: "DreamShaper8_pruned.safetensors") == "DreamShaper8 Pruned")
        #expect(TextosGaleria.nombreLegible(modeloId: "RealESRGAN_x4plus_anime_6B.safetensors")
                == "RealESRGAN x4plus Anime 6B")
        #expect(TextosGaleria.nombreLegible(modeloId: "flux2-klein-4b-mflux-q4@794cd1ab9f") == "Flux2 Klein 4B MFLUX · Q4")
        #expect(TextosGaleria.nombreLegible(modeloId: "org/modelo.GGUF") == "Modelo")
        #expect(TextosGaleria.nombreLegible(modeloId: "v1.5") == "v1.5")
        #expect(TextosGaleria.nombreLegible(modeloId: "DreamShaper8_pruned.safetensors",
                                                nombreCatalogo: "DreamShaper 8") == "DreamShaper 8")
        #expect(TextosGaleria.nombreLegible(modeloId: "  ") == nil)
        #expect(TextosGaleria.nombreLegible(modeloId: nil) == nil)
    }

    @Test("Dos variantes que solo se distinguen por cuantización conservan su insignia: no hay tarjetas idénticas")
    func variantesPorCuantizacionDistinguibles() {
        let int4 = TextosGaleria.nombreLegible(modeloId: "minimax_h3_fl2va_pruned_int4_convrot")
        let int8 = TextosGaleria.nombreLegible(modeloId: "minimax_h3_fl2va_pruned_int8_convrot")
        #expect(int4 != nil && int8 != nil && int4 != int8)
        #expect(int4?.hasSuffix(" · INT4") == true)
        #expect(int8?.hasSuffix(" · INT8") == true)
        // La insignia sobrevive al truncado del menú de filtros (14 caracteres, centro).
        #expect(TextosGaleria.truncadoCentral(int4 ?? "", maximo: 14).hasSuffix("INT4"))
    }

    @Test("Las siglas de oMLX y el id Qwen3tts conservan su forma; las etiquetas de técnica no entran en el nombre")
    func siglasDeOmlxSinCapitalizar() {
        #expect(TextosGaleria.nombreLegible(modeloId: "Qwen3-8B-oQ8.gguf") == "Qwen3 8B · oQ8")
        #expect(TextosGaleria.nombreLegible(modeloId: "Qwen3tts") == "Qwen3 TTS")
        #expect(TextosGaleria.nombreLegible(modeloId: "krea2_turbo_int8_convrot.safetensors") == "Krea 2 Turbo · INT8")
    }

    @Test("El truncado central conserva el principio y el final, y cabe en el máximo")
    func truncadoCentral() {
        #expect(TextosGaleria.truncadoCentral("DreamShaper8_pruned", maximo: 16) == "DreamSh…8_pruned")
        #expect(TextosGaleria.truncadoCentral("corto", maximo: 16) == "corto")
        #expect(TextosGaleria.truncadoCentral("DreamShaper8_pruned", maximo: 16).count == 16)
    }

    @Test("El título de una tarjeta nunca muestra la extensión ni el hash")
    func tituloSinRuidoTecnico() {
        let titulo = TextosGaleria.titulo(modeloId: "flux2-klein-4b-mflux-q4@794cd1ab9f.safetensors", tipo: "imagen")
        #expect(titulo == "Flux2 Klein 4B MFLUX · Q4")
        #expect(TextosGaleria.tituloTarjeta(
            modeloId: "flux2-klein-4b-mflux-q4@794cd1ab9f.safetensors", tipo: "imagen"
        ) == "Flux2 Klein 4B")
        #expect(TextosGaleria.tituloTarjeta(
            modeloId: "Qwen-Image-2.1-INT8.safetensors", tipo: "imagen"
        ) == "Qwen Image 2.1")
        #expect(TextosGaleria.titulo(modeloId: nil, tipo: "imagen") == "Generación sin modelo")
    }

    @Test("Dos creaciones del mismo modelo se titulan con lo que se pidió en cada una")
    func titularConLoPedido() throws {
        let raiz = FileManager.default.temporaryDirectory.appendingPathComponent("titular-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: raiz) }
        func creacion(_ nombre: String, _ receta: String) throws -> String {
            let carpeta = raiz.appendingPathComponent(nombre)
            try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
            try Data(receta.utf8).write(to: carpeta.appendingPathComponent("receta.json"))
            return carpeta.path
        }
        let faro = try creacion("a", #"{"prompt":"Un faro\n al  amanecer","modelo":{"id":"krea2"}}"#)
        let gato = try creacion("b", #"{"prompt":"Un gato dormido","modelo":{"id":"krea2"}}"#)
        #expect(TitularGeneracion.titular(enCarpeta: faro) == "Un faro al amanecer")
        #expect(TitularGeneracion.titular(enCarpeta: gato) == "Un gato dormido")
        // Sin texto, con una receta rota o sin receta no se inventa nada: manda el modelo.
        #expect(TitularGeneracion.titular(enCarpeta: try creacion("c", #"{"prompt":"  "}"#)) == nil)
        #expect(TitularGeneracion.titular(enCarpeta: try creacion("d", "{")) == nil)
        #expect(TitularGeneracion.titular(enCarpeta: raiz.path) == nil)
        // Un enlace no lleva a leer otra carpeta.
        let enlazada = raiz.appendingPathComponent("e")
        try FileManager.default.createDirectory(at: enlazada, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: enlazada.appendingPathComponent("receta.json"),
                                                   withDestinationURL: URL(fileURLWithPath: faro + "/receta.json"))
        #expect(TitularGeneracion.titular(enCarpeta: enlazada.path) == nil)
    }

    @Test("Un texto largo se corta por una palabra entera")
    func titularLargo() throws {
        let largo = try #require(TitularGeneracion.enUnaLinea(Array(repeating: "palabra", count: 60).joined(separator: " ")))
        #expect(largo.hasSuffix("palabra…") && largo.count <= TitularGeneracion.maximoLetras + 1)
    }

    @Test("La rejilla de filtros tiene siempre cuatro columnas de ancho acotado")
    func rejillaCuatroColumnas() {
        #expect(LayoutFiltrosGaleria.columnas == 4)
        #expect(LayoutFiltrosGaleria.anchoMinimo == 180 && LayoutFiltrosGaleria.anchoMaximo == 260)
        // A 1100 pt el contenido útil mide unos 802 pt: cuatro celdas mínimas y sus separaciones caben.
        #expect(4 * LayoutFiltrosGaleria.anchoMinimo + 3 * 12 <= 802)
    }

    @Test("Limpiar filtros vuelve todos los filtros a su valor inicial")
    @MainActor
    func limpiarVuelveAlInicio() {
        let almacen = AlmacenGaleria()
        almacen.filtroModelo = "DreamShaper8"
        almacen.filtroTexto = "gato"
        almacen.orden = "antigua"
        almacen.filtroDuracionMinima = 5
        almacen.limpiarFiltros()
        #expect(almacen.filtroModelo == nil && almacen.filtroLoRa == nil && almacen.filtroFechaDesde == nil)
        #expect(almacen.filtroFechaHasta == nil && almacen.filtroTexto.isEmpty && almacen.orden == "reciente")
        #expect(almacen.filtroDuracionMinima == nil)
    }
}
