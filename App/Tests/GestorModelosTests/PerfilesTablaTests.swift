//
//  PerfilesTablaTests — rejilla de la tabla de perfiles
//
//  Comprueba en render que la cabecera y las filas comparten columna y línea base
//  a 1100, 1440 y 1920 pt, con los mismos tipos de dato que ve la persona.
//

import AppKit
import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Rejilla de perfiles", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct PerfilesTablaTests {
    private static let columnas = ColumnasPerfil.todas(compacta: false)
    private static let filas: [FilaPerfilInferencia] = [
        FilaPerfilInferencia(id: "m1", nombre: "Hy Mt3 30B A3b", motor: "llamacpp", modalidad: "texto",
                             perfil: PerfilInferenciaBrida(temperatura: 0.2, contexto: 8_192, maxTokens: 2_048,
                                                           motor: "llamacpp", contextoModelo: 8_192),
                             personalizado: false, activo: true),
        FilaPerfilInferencia(id: "m2", nombre: "Inkling 2 Mini con un nombre largo que se trunca",
                             motor: "omlx", modalidad: "texto",
                             perfil: PerfilInferenciaBrida(temperatura: 0.85, contexto: 262_144, maxTokens: 4_096,
                                                           origen: "preset:creativo", motor: "omlx",
                                                           contextoModelo: 262_144),
                             personalizado: true, activo: false),
    ]

    private struct Tabla: View {
        let ancho: CGFloat
        var body: some View {
            TablaBrida(tabla: "perfiles", columnas: PerfilesTablaTests.columnas,
                       datos: PerfilesTablaTests.filas) { fila in
                FilaPerfilTabla(fila: fila, nombre: fila.nombre, contexto: fila.perfil.contexto, compacta: false, editar: {}, activar: {})
            }
            .frame(width: ancho)
        }
    }

    private static func hospedar(_ vista: some View, ancho: CGFloat) -> NSWindow {
        let ventana = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: ancho, height: 500),
                               styleMask: [.borderless], backing: .buffered, defer: false)
        ventana.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: vista)
        host.frame = NSRect(x: 0, y: 0, width: ancho, height: 500)
        ventana.contentView = host
        ventana.orderBack(nil)
        return ventana
    }

    @Test("El ancho mínimo de las columnas cabe en la rejilla")
    func anchoMinimo() {
        let ancho = GeometriaTablaBrida.anchoMinimo(
            Self.columnas.map(\.ancho), espacio: Estilo.espacioGrupo)
        #expect(ancho < 900, "la tabla debe caber en una ventana estrecha sin solapes")
    }

    @Test("Cabecera y filas comparten borde de columna y línea base",
          arguments: [1100.0, 1440.0, 1920.0])
    func alineacionEnRender(ancho: CGFloat) async throws {
        let sonda = SondaTablaBrida()
        let ventana = Self.hospedar(Tabla(ancho: ancho).environment(\.sondaTablaBrida, sonda), ancho: ancho)
        let contenido = try #require(ventana.contentView)
        await TablasSeccionesTests.asentar(contenido, sonda: sonda)

        let medidas = sonda.ultimos.values.filter(\.contenido)
        let cabeceras = medidas.filter(\.cabecera)
        let filas = medidas.filter { !$0.cabecera }
        #expect(cabeceras.count == Self.columnas.count)
        #expect(filas.count == Self.columnas.count * Self.filas.count)

        for columna in Self.columnas {
            let id = "\(columna.clave)"
            let cabecera = try #require(cabeceras.first { $0.columna == id }).marco
            for celda in filas.filter({ $0.columna == id }) {
                switch columna.alineacion {
                case .inicio:
                    #expect(abs(cabecera.minX - celda.marco.minX) <= 1, "\(id) a \(ancho) pt")
                case .fin:
                    #expect(abs(cabecera.maxX - celda.marco.maxX) <= 1, "\(id) a \(ancho) pt")
                }
            }
        }
        for filaId in Set(filas.map(\.fila)) {
            let bases = try filas.filter { $0.fila == filaId }.map { try #require(sonda.lineasBase[$0.clave]) }
            #expect((bases.max() ?? 0) - (bases.min() ?? 0) <= 1, "fila \(filaId) a \(ancho) pt")
        }
    }
}
