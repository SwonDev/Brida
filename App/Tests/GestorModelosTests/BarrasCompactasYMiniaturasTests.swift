//
//  BarrasCompactasYMiniaturasTests.swift — pruebas de comportamiento:
//  1. Barras compactas (Galería, X, Semántica, Servidores y Uso) ≤ 2 filas con ViewThatFits y «Más».
//  2. Semilla de Galería con miniaturas JPEG reales (no placeholders).
//

import AppKit
import Foundation
import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Barras compactas y miniaturas JPEG", .estadoDePruebaPropio)
@MainActor
struct BarrasCompactasYMiniaturasTests {
    private struct BarraGaleriaPrueba: View {
        @State private var consulta = ""
        @State private var plegada = false
        @State private var orden = "reciente"

        var body: some View {
            BarraFiltrosBrida(
                consulta: $consulta,
                indicacion: "Buscar generación…",
                seccion: "Galería",
                activos: [
                    FiltroActivoBrida(id: "modelo", titulo: "Modelo: DreamShaper8") {},
                    FiltroActivoBrida(id: "lora", titulo: "LoRA: detalle") {},
                ],
                vista: .constant(.rejilla),
                plegada: $plegada,
                mostrarBusqueda: true,
                mostrarVista: false,
                mostrarMenuFiltros: true,
                limpiar: {},
                orden: {
                    MenuBrida("Orden", opciones: [("reciente", "Recientes"), ("antigua", "Antiguos")], seleccion: $orden)
                },
                filtros: { EmptyView() }
            )
        }
    }

    private struct BarraUsoPrueba: View {
        @State private var rango = 7
        @State private var plegada = false

        var body: some View {
            let selector = SelectorBrida(
                opciones: [(1, "Hoy"), (7, "7 días"), (30, "30 días"), (90, "90 días")],
                seleccion: $rango,
                etiquetaAccesible: "Rango de fechas"
            )
            BarraFiltrosBrida(
                consulta: .constant(""),
                seccion: "Uso",
                activos: [FiltroActivoBrida(id: "motor", titulo: "MLX") {}],
                vista: .constant(.lista),
                recuento: "42 registros",
                plegada: $plegada,
                mostrarBusqueda: false,
                mostrarVista: false,
                orden: { selector },
                filtros: { EmptyView() }
            )
        }
    }

    private func altoUnaFila<V: View>(_ vista: V) throws -> CGFloat {
        try MedidorBrida.medir(vista, ancho: 4000).height
    }

    @Test("La barra de Galería compactada nunca supera dos filas y cabe en una a 1440 pt")
    func galeriaCompactaDosFilasMaximo() throws {
        let fila = try altoUnaFila(BarraGaleriaPrueba())
        let topeDosFilas = 2 * fila + Estilo.espacioControl + 1
        for ancho in [420, 700, 820, 1100, 1440] {
            let alto = try MedidorBrida.medir(BarraGaleriaPrueba(), ancho: CGFloat(ancho)).height
            #expect(alto <= topeDosFilas,
                    "Galería a \(ancho) pt mide \(alto) pt; dos filas son como máximo \(topeDosFilas) pt")
        }
        let altoAncho = try MedidorBrida.medir(BarraGaleriaPrueba(), ancho: 1380).height
        #expect(altoAncho <= fila + 1, "Galería a 1380 pt debería caber en una sola fila (\(altoAncho) > \(fila + 1))")
    }

    @Test("La barra de Uso con selector de rango integrado nunca supera dos filas")
    func usoCompactoDosFilasMaximo() throws {
        let fila = try altoUnaFila(BarraUsoPrueba())
        let topeDosFilas = 2 * fila + Estilo.espacioControl + 1
        for ancho in [360, 420, 700, 1100, 1440] {
            let alto = try MedidorBrida.medir(BarraUsoPrueba(), ancho: CGFloat(ancho)).height
            #expect(alto <= topeDosFilas,
                    "Uso a \(ancho) pt mide \(alto) pt; dos filas son como máximo \(topeDosFilas) pt")
        }
        let altoAncho = try MedidorBrida.medir(BarraUsoPrueba(), ancho: 1100).height
        #expect(altoAncho <= fila + 1, "Uso a 1100 pt debería caber en una sola fila (\(altoAncho) > \(fila + 1))")
    }

    @Test("SemillaCapturaVolumen detecta miniaturas JPEG reales en carpeta y conserva mime image/jpeg")
    func semillaDetectaJpegReales() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("brida-p11-jpeg-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        for i in 0..<3 {
            let url = tmp.appendingPathComponent(String(format: "img-%03d.jpg", i))
            try Data([0xFF, 0xD8, 0xFF, 0xD9]).write(to: url)
        }

        let elementos = SemillaCapturaVolumen.elementosGaleria(6, carpetaImagenes: tmp.path)
        #expect(elementos.count == 6)
        for (idx, elemento) in elementos.enumerated() {
            let mini = try #require(elemento.miniatura)
            #expect(mini.mime == "image/jpeg")
            #expect(try #require(mini.ruta).hasSuffix(String(format: "img-%03d.jpg", idx % 3)))
        }
    }
}
