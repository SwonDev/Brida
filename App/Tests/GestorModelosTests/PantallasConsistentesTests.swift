//
//  PantallasConsistentesTests.swift — lo que se repite en todas las pantallas está en el mismo sitio y es lo mismo
//

import AppKit
@testable import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Pantallas consistentes", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct PantallasConsistentesTests {
    @Test("El título de las 21 secciones está a la misma altura, y debajo dice qué hay")
    func cabecerasIguales() async throws {
        var alturas: [String: CGFloat] = [:]
        for seccion in Seccion.todas {
            let escena = EscenaArmazon(seccion: seccion.id, ancho: 1280, alto: 800)
            defer { escena.cerrar() }
            await escena.asentar(250)
            let titulo = escena.nodos().filter { $0.texto == seccion.titulo && $0.marco.minX > Estilo.anchoNavegador }
                .max { $0.marco.maxY < $1.marco.maxY }
            let marco = try #require(titulo, "\(seccion.id) no enseña su título").marco
            alturas[seccion.id] = marco.midY.rounded()
            // Debajo va qué hay en la sección, en el hueco que se le guarda: vacío se nota. Estudio lo lleva al lado.
            #expect(seccion.id == "estudio" || escena.nodos().contains {
                !$0.texto.trimmingCharacters(in: .whitespaces).isEmpty && abs($0.marco.minX - marco.minX) < 4
                    && $0.marco.maxY <= marco.minY + 2 && $0.marco.maxY > marco.minY - 24
            }, "\(seccion.id) deja vacía la línea de debajo del título")
        }
        #expect(Set(alturas.values).count == 1, "\(alturas.sorted { $0.key < $1.key })")
    }

    @Test("En una ventana grande, el nombre no se queda todo lo que sobra en Inventario")
    func columnasDeInventario() {
        func fijas(_ tabla: CGFloat) -> CGFloat {
            [ColumnasInventarioVista.Repartida.tipo, .motor, .memoria, .estado].reduce(0) { $0 + ColumnasInventarioVista.ancho($1, tabla: tabla) }
        }
        #expect(fijas(900) == fijas(1_000), "en ventana normal no cambian")
        let sobra: CGFloat = 1_600 - 1_000
        let delNombre = sobra - (fijas(1_600) - fijas(1_000))
        #expect(delNombre > 0 && delNombre < sobra * 0.4, "\(delNombre) de \(sobra)")
    }

    @Test("Un favorito conserva el nombre que le puso la persona y lo que no se sabe no se da por hecho")
    func favoritoComoResultado() async throws {
        let explorador = AlmacenExplorador(cliente: ClienteCatalogo(ejecutor: EjecutorDoble { _ in nil }))
        let favorito = FavoritoBrida(proveedor: .hf, modeloId: "Qwen/Qwen3.5-9B", titulo: "El de las descripciones", modalidad: "texto")
        let sinMirar = explorador.item(de: favorito, instalados: nil)
        #expect(sinMirar.id == favorito.modeloId)
        #expect(sinMirar.instaladoItem == nil, "sin mirar el inventario no se dice que falte")
        #expect(sinMirar.descargas == nil && sinMirar.bytesTotal == nil)
        #expect(explorador.item(de: favorito, instalados: [favorito.modeloId]).instaladoItem == true)
        #expect(explorador.item(de: favorito, instalados: []).instaladoItem == false)
        // Sin servicio, la fila dice que no se ha podido comprobar y se puede volver a intentar.
        await explorador.completarFavoritos([favorito])
        let encaje = try #require(explorador.favoritos[favorito.modeloId]?.encaje)
        #expect(encaje.sePuedeReintentar)
    }

    @Test("Las tarjetas de una ficha en su ventana se distinguen del papel en todos los estilos", arguments: BaseEstilo.allCases)
    func tarjetasSobreElPapel(tema: BaseEstilo) throws {
        try LoElegidoTests.conEstilo(tema) {
            for oscuro in [false, true] {
                let vista = TarjetaFicha(titulo: "Medidas") { Text("73,7 tok/s") }.frame(width: 260).padding(20)
                    .ventanaDeFicha(titulo: "", cerrar: {}) { EmptyView() }
                let mapa = try LoElegidoTests.pintar(vista, oscuro: oscuro, ancho: 300, alto: 200)
                // De arriba abajo por el centro, del papel a la tarjeta: en algún punto cambia el color.
                let papel = try LoElegidoTests.color(mapa, 4, 190)
                let corte = try (44..<120).map { try LoElegidoTests.color(mapa, 250, $0) }
                #expect(corte.contains { LoElegidoTests.Tokens.razon($0, papel) > 1.03 }, "\(tema.rawValue) \(oscuro ? "oscuro" : "claro")")
            }
        }
    }

    @Test("Favoritos enseña la misma fila que Hugging Face")
    func mismaFila() throws {
        let raiz = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/GestorModelos")
        for archivo in ["VistaFavoritos.swift", "ExploradorHFResultados.swift"] {
            #expect(try String(contentsOf: raiz.appendingPathComponent(archivo), encoding: .utf8).contains("FilaResultadoHF("), "\(archivo)")
        }
    }
}
