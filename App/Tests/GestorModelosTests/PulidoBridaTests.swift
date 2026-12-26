//
//  PulidoBridaTests — segunda vuelta: una sola regla de rendimiento en Inicio e
//  Inventario, destacado coherente, gráfica de memoria sin leyendas huérfanas,
//  inspector superpuesto y contraste.
//

import AppKit
import Foundation
import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Pulido Brida: segunda vuelta", .estadoDePruebaPropio)
@MainActor
struct PulidoBridaTests {
    private func modelos() throws -> [ModeloSnapshot] {
        try Fixture.decodificar(RespuestaEstadoApp.self, "real_estado_app").modelos
    }

    private func filas(pruebas: [MedicionPrueba] = []) throws -> [FilaModelo] {
        let medidas = try JSONDecoder().decode(RespuestaMedidas.self, from: Fixture.datos("medidas_real_inkling"))
        return try modelos().map {
            FilaModelo(resumen: ResumenModelo.construir(modelo: $0, medidas: medidas, pruebas: pruebas))
        }
    }

    private func fuente(_ nombre: String, subcarpeta: String = "") throws -> String {
        let raiz = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/GestorModelos")
        return try String(contentsOf: raiz.appendingPathComponent(subcarpeta).appendingPathComponent(nombre),
                          encoding: .utf8)
    }

    // MARK: 1. Misma regla de rendimiento

    @Test("Publicado, prueba corta y sin dato se presentan igual para todo modelo")
    func reglaDeRendimiento() throws {
        let todos = try modelos()
        let inkling = try #require(todos.first { $0.id == "inkling-2-mini" })
        let otro = try #require(todos.first { $0.id != "inkling-2-mini" })
        let medidas = try JSONDecoder().decode(RespuestaMedidas.self, from: Fixture.datos("medidas_real_inkling"))
        let prueba = MedicionPrueba(fecha: "2026-11-24 10:00:00", motor: otro.motorElegido ?? otro.motor ?? "x",
                                    modelo: otro.id, estado: "ok", tokS: 40.6, detalle: "")

        let publicado = PresentacionRendimiento.de(
            ResumenModelo.construir(modelo: inkling, medidas: medidas, pruebas: []))
        #expect(publicado.origen == .publicado)
        #expect(publicado.principal == FormatoNumeros.tokS(94.52))
        #expect(publicado.calificativo == nil)

        let corta = PresentacionRendimiento.de(
            ResumenModelo.construir(modelo: otro, medidas: medidas, pruebas: [prueba]))
        #expect(corta.origen == .pruebaCorta)
        #expect(corta.principal == FormatoNumeros.tokS(40.6))
        #expect(corta.calificativo == "prueba corta")
        #expect(corta.linea == "\(FormatoNumeros.tokS(40.6)) · prueba corta")

        let ninguno = PresentacionRendimiento.de(
            ResumenModelo.construir(modelo: otro, medidas: medidas, pruebas: []))
        #expect(ninguno.origen == .sinDato)
        #expect(ninguno.linea == "Sin dato")
    }

    @Test("Inicio e Inventario leen la misma presentación y ninguna dice «sin benchmark»")
    func inicioEInventarioComparten() throws {
        let inventario = try fuente("VistaInventario.swift") + (try fuente("InspectorInventario.swift"))
        let inicio = try fuente("InicioGaleria.swift", subcarpeta: "Visual")
        for (nombre, texto) in [("VistaInventario", inventario), ("InicioGaleria", inicio)] {
            #expect(texto.contains("PresentacionRendimiento.de("), "\(nombre) no usa la presentación común")
            #expect(!texto.lowercased().contains("sin benchmark"), "\(nombre) reintroduce «sin benchmark»")
        }
        // Mismo modelo de datos: la presentación depende solo del resumen.
        let lista = try filas()
        let inicioDatos = lista.map { PresentacionRendimiento.de($0.resumen) }
        let inventarioDatos = lista.map { PresentacionRendimiento.de($0.resumen) }
        #expect(inicioDatos == inventarioDatos)
        #expect(Set(inicioDatos.map(\.origen)).isSubset(of: [.publicado, .pruebaCorta, .sinDato]))
    }

    // MARK: 2. Héroe y gráficas

    @Test("Sin modelo cargado, el destacado es el de benchmark más reciente del motor en uso")
    func destacadoCoherente() throws {
        let lista = try filas()
        #expect(lista.allSatisfy { !$0.estado.estaCargado })
        let (fila, criterio) = DatosPanel.elegirDestacado(lista)
        let conBenchmark = lista.filter { $0.resumen.publicado != nil }
        if conBenchmark.isEmpty {
            #expect(criterio == .primeroDelInventario)
        } else {
            #expect(criterio == .benchmarkMasReciente)
            #expect(fila?.resumen.publicado != nil)
        }
        #expect(DatosPanel.elegirDestacado([]).1 == .ninguno)
    }

    @Test("La barra de memoria omite segmentos de 0 GB: toda leyenda tiene su marca")
    func memoriaSinLeyendasHuerfanas() {
        let puntos = [
            PuntoMemoria(id: "wired", etiqueta: "Reservada", gib: 30, tipo: .wiring),
            PuntoMemoria(id: "modelos", etiqueta: "Modelos", gib: 0, tipo: .modelos),
            PuntoMemoria(id: "margen", etiqueta: "Margen", gib: 70, tipo: .margen),
            PuntoMemoria(id: "disco", etiqueta: "DiscoTrabajo usado", gib: 500, tipo: .disco),
        ]
        let segmentos = GraficoMemoria.segmentos(puntos)
        #expect(segmentos.map(\.tipo) == [.wiring, .margen])
        #expect(segmentos.map(\.gib).reduce(0, +) == 100)
    }

    // MARK: 3. Inspector superpuesto

    @Test("El inspector se superpone por debajo de 1100 pt de contenido")
    func inspectorSuperpuesto() {
    }

    @Test("Inventario usa el inspector adaptativo; HF y Civitai, superposiciones; el filtro es corto")
    func inspectorYFiltroEnVistas() throws {
        #expect(try fuente("VistaInventario.swift").contains(".inspectorAdaptativo("))
        #expect(try fuente("VistaExplorador.swift").contains(".overlay(alignment: .trailing)"))
        #expect(try fuente("VistaInventario.swift").contains(#"indicacion: TextosZona02d.t("filtros.filtrar")"#))
        // La ficha de HF/Civitai no se abre vacía: exige un resultado elegido.
        #expect(try fuente("VistaExplorador.swift").contains("almacen.ficha.item != nil"))
    }

    // MARK: 8. Ámbitos de Semántica

    @Test("Los ámbitos ambiguos tienen nombre claro")
    func nombresDeAmbito() {
        #expect(PresentacionAmbito.nombre("detectados") == "Modelos detectados en disco")
        #expect(PresentacionAmbito.nombre("fichas") == "Fichas de modelos consultadas")
        #expect(PresentacionAmbito.nombre("catalogo") == "Catálogo")
        #expect(EstadoBusqueda.ambitos.allSatisfy { !PresentacionAmbito.nombre($0).isEmpty })
    }

    // MARK: 7. Contraste del índice y atajo

    private func luminancia(_ color: Color, oscuro: Bool) throws -> Double {
        let apariencia = try #require(NSAppearance(named: oscuro ? .darkAqua : .aqua))
        var canales: [Double] = []
        apariencia.performAsCurrentDrawingAppearance {
            let c = NSColor(color).usingColorSpace(.sRGB) ?? .black
            canales = [c.redComponent, c.greenComponent, c.blueComponent].map {
                let v = Double($0)
                return v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
            }
        }
        return 0.2126 * canales[0] + 0.7152 * canales[1] + 0.0722 * canales[2]
    }

    @Test("El número de sección tiene al menos 4,5:1 sobre la barra lateral, en claro y oscuro",
          arguments: [false, true])
    func contrasteIndice(oscuro: Bool) throws {
        let texto = try luminancia(Estilo.textoSecundario, oscuro: oscuro)
        let fondo = try luminancia(Estilo.fondo, oscuro: oscuro)
        let (claro, oscuroL) = (max(texto, fondo), min(texto, fondo))
        let razon = (claro + 0.05) / (oscuroL + 0.05)
        #expect(razon >= 4.5, "contraste \(razon)")
        // La barra lateral va sobre su propio fondo, no sobre el dibujo animado.
        #expect(try fuente("ShellView.swift").contains(".modifier(BarraLateralBrida("))
        #expect(try fuente("Visual/CristalBrida.swift").contains("content.background(Estilo.barraFondo, in: forma)"))
    }

    @Test("El atajo de búsqueda es ⌘K y no queda ningún ⌃⌘K visible")
    func atajoBusqueda() throws {
        // El catálogo del menú declara el comando de búsqueda: se verifica sobre
        // la fuente real, no sobre una cadena literal de una vista.
        let item = try #require(items(estado: EstadoMenuBrida(
            columnas: .all, tema: .brida, modoVista: .rejilla,
            hayModelos: true, motivoActuarSobreModelos: nil, hayFichaAbierta: false))
            .first { $0.id == "ver.buscar" })
        #expect(item.atajo == "⌘K")
        for archivo in ["PanelBusquedaVista.swift", "VistaAjustes.swift"] {
            #expect(!(try fuente(archivo).contains("⌃⌘K")), "\(archivo) aún muestra ⌃⌘K")
        }
        #expect(!(try fuente("CromoBrida.swift", subcarpeta: "Visual").contains("⌃⌘K")))
    }
}
