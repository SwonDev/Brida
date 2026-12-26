//
//  EstadosRendererTests.swift — capturas fuera de pantalla de los estados
//  compartidos con el contrato aplicado (después).
//
//  Complementa `RendererTests` (que se ejecuta también en el árbol
//  anterior): aquí se fotografían el vacío, el error y la divulgación abierta
//  con el copy real de la matriz y del catálogo. Solo escribe con
//  `UX01A_RENDER_DIR`.
//

import AppKit
import Foundation
import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Capturas de estados del renderer", .estadoCompartidoEnSerie)
struct EstadosRendererTests {
    private static let secciones = ["galeria", "descargas", "harnesses", "cuentas", "semantica", "perfiles"]

    @Test("Renderiza vacío, error y detalle abierto con el contrato aplicado")
    @MainActor
    func estadosPorSeccion() async throws {
        guard let carpeta = ProcessInfo.processInfo.environment["UX01A_RENDER_DIR"] else { return }
        _ = FuentesBrida.registrar()
        let salida = URL(fileURLWithPath: carpeta, isDirectory: true)
        try FileManager.default.createDirectory(at: salida, withIntermediateDirectories: true)
        await AlmacenIconoRaster.compartido.precargar(iconos: IconoBrida.allCases, lados: [12, 24])

        for id in Self.secciones {
            guard let celda = MatrizEstados.celda(id) else {
                Issue.record("Falta la celda \(id)")
                continue
            }
            for ancho in [1100, 1440, 1920] {
                for esquema in [ColorScheme.light, .dark] {
                    let apariencia = esquema == .dark ? "oscuro" : "claro"
                    try render(
                        estadoVacio(celda),
                        nombre: "\(id)-vacio-\(ancho)-\(apariencia).png",
                        ancho: ancho, alto: 360, esquema: esquema, salida: salida)
                    try render(
                        estadoError(celda),
                        nombre: "\(id)-error-\(ancho)-\(apariencia).png",
                        ancho: ancho, alto: 390, esquema: esquema, salida: salida)
                    try render(
                        detalleAbierto(celda),
                        nombre: "\(id)-detalle-\(ancho)-\(apariencia).png",
                        ancho: ancho, alto: 240, esquema: esquema, salida: salida)
                }
            }
        }
    }

    /// La cabecera real usa la descripción de la sección, no la causa del vacío.
    private func ayudaCabecera(_ celda: CeldaMatriz) -> String {
        Seccion.todasPorId[celda.seccionId]?.vacioDescripcion ?? celda.causaVacia
    }

    /// Si el vacío ya dice lo mismo, la cabecera no lo repite.
    private func ayudaSinRepetir(_ celda: CeldaMatriz) -> String? {
        let ayuda = ayudaCabecera(celda)
        return ayuda.localizedCaseInsensitiveCompare(celda.causaVacia) == .orderedSame ? nil : ayuda
    }

    @MainActor
    private func estadoVacio(_ celda: CeldaMatriz) -> some View {
        let contrato = ContratoVacioBrida(
            titulo: celda.tituloVacio ?? ContratoUX.sinDatos,
            ayuda: celda.causaVacia,
            icono: celda.iconoVacio,
            accion: AccionEstadoBrida(celda.accionVaciaEfectiva ?? ContratoUX.volverALeer) {},
            detalleProgresivo: "La sección vuelve a leer sus datos cuando lo pidas."
        )
        return VStack(alignment: .leading, spacing: 0) {
            CabeceraSeccion(
                titulo: celda.titulo,
                datos: DatosCabecera(subtitulo: ayudaSinRepetir(celda), lectura: "en vivo · 09:00")
            )
            EstadoSinDatos(vacio: contrato)
                .centrado()
                .padding(.horizontal, Estilo.espacioMargen)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Estilo.fondo)
    }

    @MainActor
    private func estadoError(_ celda: CeldaMatriz) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            CabeceraSeccion(
                titulo: celda.titulo,
                datos: DatosCabecera(subtitulo: ayudaSinRepetir(celda), lectura: "en vivo · 09:00")
            )
            EstadoSinDatos(
                titulo: "No se pudo leer «\(celda.titulo)»",
                causa: celda.causaError,
                esError: true,
                accion: ContratoUX.reintentar,
                detalle: celda.detalleError,
                refrescar: {}
            )
            .centrado()
            .padding(.horizontal, Estilo.espacioMargen)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Estilo.fondo)
    }

    @MainActor
    private func detalleAbierto(_ celda: CeldaMatriz) -> some View {
        VStack(alignment: .leading, spacing: Estilo.espacioGrupo) {
            DivulgacionProgresivaBrida(celda.detalleError, abierto: true)
            Spacer(minLength: 0)
        }
        .padding(Estilo.espacioMargen)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Estilo.fondo)
    }

    @MainActor
    private func render<V: View>(
        _ vista: V, nombre: String, ancho: Int, alto: Int,
        esquema: ColorScheme, salida: URL
    ) throws {
        let destino = salida.appending(path: nombre)
        try RendererTests.render(
            vista
                .frame(width: CGFloat(ancho), height: CGFloat(alto), alignment: .topLeading)
                .environment(\.colorScheme, esquema),
            ancho: ancho, destino: destino, alto: alto
        )
    }
}
