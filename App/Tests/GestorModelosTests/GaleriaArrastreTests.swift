//
//  GaleriaArrastreTests.swift — arrastre desde la Galería
//
//  Comprueba que el proveedor del gesto entrega el archivo real de la
//  generación (y no una cadena inventada), y que sin archivo degrada a la
//  carpeta del trabajo. No abre ventanas ni envía eventos; usa un archivo
//  temporal propio para no depender de la biblioteca.
//

import AppKit
import Foundation
import GestorModelosCore
import Testing
import UniformTypeIdentifiers
@testable import GestorModelos

@Suite("Arrastre desde la Galería", .estadoDePruebaPropio)
struct GaleriaArrastreTests {
    private func entrada(imagen: URL) -> EntradaGaleria {
        let base = SemillaCapturaVolumen.generaciones(1)[0]
        return EntradaGaleria(id: base.id, carpeta: imagen.deletingLastPathComponent(),
                              receta: base.receta, imagen: imagen)
    }

    private func elemento(carpeta: URL, salida: URL? = nil, miniatura: URL? = nil,
                          salidaExiste: Bool? = true) -> ElementoGaleria {
        ElementoGaleria(
            jobId: "s87-prueba", tipo: "imagen", carpeta: carpeta.path,
            salidas: salida.map { [SalidaGeneracion(ruta: $0.path, existe: salidaExiste)] } ?? [],
            miniatura: miniatura.map { MiniaturaGeneracion(ruta: $0.path) }
        )
    }

    private func urlCargada(_ proveedor: NSItemProvider) async -> URL? {
        await withCheckedContinuation { (cont: CheckedContinuation<URL?, Never>) in
            proveedor.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                if let url = item as? URL {
                    cont.resume(returning: url)
                } else if let datos = item as? Data {
                    cont.resume(returning: URL(dataRepresentation: datos, relativeTo: nil))
                } else {
                    cont.resume(returning: nil)
                }
            }
        }
    }

    @Test("La tarjeta entrega el archivo de la generación al arrastrarla")
    func entregaArchivo() async throws {
        let carpeta = FileManager.default.temporaryDirectory
            .appendingPathComponent("brida-s87-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let imagen = carpeta.appendingPathComponent("salida.png")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: imagen)

        let proveedor = GaleriaArrastre.proveedor(para: entrada(imagen: imagen))
        #expect(proveedor.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier))
        let url = try #require(await urlCargada(proveedor))
        #expect(url.standardizedFileURL == imagen.standardizedFileURL)
        // El gesto no copia ni mueve: el archivo sigue donde estaba.
        #expect(FileManager.default.fileExists(atPath: imagen.path))
    }

    @Test("Sin el archivo, el gesto entrega la carpeta del trabajo y no se inventa una ruta")
    func degradaACarpeta() async throws {
        let carpeta = FileManager.default.temporaryDirectory
            .appendingPathComponent("brida-s87-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let fantasma = carpeta.appendingPathComponent("no-existe.png")
        let proveedor = GaleriaArrastre.proveedor(para: entrada(imagen: fantasma))
        let url = try #require(await urlCargada(proveedor))
        #expect(url.standardizedFileURL == carpeta.standardizedFileURL)
    }

    @Test("La tarjeta de la Galería principal entrega la salida real antes que la miniatura")
    func elementoEntregaSalida() async throws {
        let carpeta = FileManager.default.temporaryDirectory
            .appendingPathComponent("brida-s87-principal-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let salida = carpeta.appendingPathComponent("salida.png")
        let miniatura = carpeta.appendingPathComponent("miniatura.jpg")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: salida)
        try Data([0xFF, 0xD8, 0xFF]).write(to: miniatura)

        let proveedor = GaleriaArrastre.proveedor(
            para: elemento(carpeta: carpeta, salida: salida, miniatura: miniatura), raiz: carpeta
        )
        #expect(proveedor.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier))
        let url = try #require(await urlCargada(proveedor))
        #expect(url.standardizedFileURL == salida.standardizedFileURL)
        #expect(FileManager.default.fileExists(atPath: salida.path))
    }

    @Test("La tarjeta principal usa la carpeta existente cuando sus salidas ya no están")
    func elementoDegradaACarpeta() async throws {
        let carpeta = FileManager.default.temporaryDirectory
            .appendingPathComponent("brida-s87-principal-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let fantasma = carpeta.appendingPathComponent("no-existe.png")

        let proveedor = GaleriaArrastre.proveedor(
            para: elemento(carpeta: carpeta, salida: fantasma, salidaExiste: false),
            raiz: carpeta.deletingLastPathComponent()
        )
        let url = try #require(await urlCargada(proveedor))
        #expect(url.standardizedFileURL == carpeta.standardizedFileURL)
    }

    @Test("Sin archivo ni carpeta existente no se inventa una URL arrastrable")
    func elementoSinRutaNoEntregaURL() {
        let fantasma = FileManager.default.temporaryDirectory
            .appendingPathComponent("brida-s87-inexistente-\(UUID().uuidString)", isDirectory: true)
        let proveedor = GaleriaArrastre.proveedor(para: elemento(carpeta: fantasma), raiz: fantasma.deletingLastPathComponent())
        #expect(!proveedor.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier))
    }

    @Test("Una ruta fuera del ámbito de generaciones no se comparte")
    func elementoFueraDeAmbitoNoEntregaURL() throws {
        let raiz = FileManager.default.temporaryDirectory
            .appendingPathComponent("brida-s87-raiz-\(UUID().uuidString)", isDirectory: true)
        let fuera = FileManager.default.temporaryDirectory
            .appendingPathComponent("brida-s87-fuera-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: raiz, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: fuera, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: raiz)
            try? FileManager.default.removeItem(at: fuera)
        }
        let archivo = fuera.appendingPathComponent("privado.png")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: archivo)

        let proveedor = GaleriaArrastre.proveedor(
            para: elemento(carpeta: fuera, salida: archivo), raiz: raiz
        )
        #expect(!proveedor.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier))
    }
}
