//
//  OrdenDeTabTests.swift — Tab recorre cada zona entera: la barra de arriba, la lateral y la sección
//
//  Se camina con lo que usa AppKit al pulsar Tab (`selectNextKeyView`) y sin rehacer antes el recorrido: rehacerlo tapa
//  justo el desorden que se busca.
//

import AppKit
@testable import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Tab recorre cada zona entera", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct OrdenDeTabTests {
    enum Zona: String { case arriba, lateral, seccion }

    @MainActor struct Paso {
        let zona: Zona
        let marco: CGRect
    }

    /// Una vuelta completa de Tab desde el principio, con la zona de cada parada.
    static func vuelta(_ escena: EscenaArmazon, limite: Int = 400) async -> [Paso] {
        let ventana = escena.ventana
        ventana.makeFirstResponder(nil)
        var pasos: [Paso] = []
        var primera: NSResponder?
        for _ in 0..<limite {
            ventana.selectNextKeyView(nil)
            guard let vista = (ventana.firstResponder as? NSTextView)?.delegate as? NSView ?? ventana.firstResponder as? NSView
            else { break }
            if primera == nil { primera = vista } else if primera === vista { break }
            await Task.yield()
            let marco = escena.marco(vista)
            guard marco.width < escena.ancho - 1 else { continue }
            let zona: Zona = marco.midY < Estilo.altoBarraSuperior ? .arriba
                : marco.maxX <= Estilo.anchoNavegador + 1 ? .lateral : .seccion
            pasos.append(Paso(zona: zona, marco: marco))
        }
        return pasos
    }

    /// Cuántas veces se cambia de zona: con tres zonas enteras, dos.
    static func cambios(_ pasos: [Paso]) -> Int { zip(pasos, pasos.dropFirst()).count { $0.zona != $1.zona } }

    @Test("En las 21 secciones, cada zona se recorre entera antes de pasar a la siguiente",
          arguments: Seccion.todas.map(\.id))
    func zonasEnteras(seccion: String) async {
        let escena = EscenaArmazon(seccion: seccion)
        defer { escena.cerrar() }
        for _ in 0..<8 {
            escena.host.layoutSubtreeIfNeeded()
            try? await Task.sleep(for: .milliseconds(50))
        }
        let pasos = await Self.vuelta(escena)
        let resumen = pasos.map { "\($0.zona.rawValue) \($0.marco.integral)" }.joined(separator: "\n")
        #expect(pasos.contains { $0.zona == .seccion }, "\(resumen)")
        #expect(Self.cambios(pasos) <= 2, "\(seccion): \(Self.cambios(pasos)) saltos entre zonas\n\(resumen)")
        #expect(pasos.count { $0.zona == .lateral } == 1, "La barra lateral es una sola parada: \(resumen)")
    }

    @Test("Con todos los grupos abiertos sigue siendo una parada, y el botón de plegar la barra recibe el foco")
    func gruposAbiertosYBotonDePlegar() async throws {
        // La ventana de la app: con sus botones de macOS y el contenido a sangre debajo.
        let escena = EscenaArmazon(seccion: "inventario", conTitulo: true)
        defer { escena.cerrar() }
        for grupo in GrupoSeccion.allCases where escena.estado.gruposPlegados.contains(grupo) { escena.estado.alternarGrupo(grupo) }
        for _ in 0..<8 {
            escena.host.layoutSubtreeIfNeeded()
            try? await Task.sleep(for: .milliseconds(50))
        }
        let pasos = await Self.vuelta(escena)
        let resumen = pasos.map { "\($0.zona.rawValue) \($0.marco.integral)" }.joined(separator: "\n")
        #expect(Self.cambios(pasos) <= 2 && pasos.count { $0.zona == .lateral } == 1, "\(resumen)")
        // El botón va a la izquierda de la marca, encima de la barra lateral.
        #expect(pasos.contains { $0.zona == .arriba && $0.marco.maxX < Estilo.anchoNavegador / 2 + 20 }, "\(resumen)")
    }

    @Test("Dentro de la barra lateral se va con las flechas, se pliega a los lados y se abre con Retorno")
    func flechasEnLaBarra() throws {
        let todas = ParadaNavegador.enOrden(plegados: [.sistema], compacta: false)
        #expect(todas.first == .seccion("inicio"))
        #expect(!todas.contains(.seccion("motores")) && todas.contains(.grupo(.sistema)), "un grupo plegado deja solo su título")
        let inicio = ParadaNavegador.seccion("inicio")
        #expect(inicio.tras(.upArrow, en: todas, plegados: [.sistema]) == .nada)
        #expect(inicio.tras(.downArrow, en: todas, plegados: [.sistema]) == .ir(.grupo(.crear)))
        #expect(inicio.tras(.end, en: todas, plegados: [.sistema]) == .ir(try #require(todas.last)))
        #expect(ParadaNavegador.grupo(.sistema).tras(.rightArrow, en: todas, plegados: [.sistema]) == .alternar(.sistema))
        #expect(ParadaNavegador.grupo(.sistema).tras(.leftArrow, en: todas, plegados: [.sistema]) == .nada)
        #expect(ParadaNavegador.seccion("estudio").tras(.leftArrow, en: todas, plegados: [.sistema]) == .ir(.grupo(.crear)))
        #expect(ParadaNavegador.seccion("estudio").tras(.return, en: todas, plegados: [.sistema]) == .abrir("estudio"))
        #expect(ParadaNavegador.seccion("estudio").tras("a", en: todas, plegados: [.sistema]) == nil, "escribir no es de la barra")
        // Con las flechas se llega a todo, de arriba abajo y sin repetir.
        var recorrido = [inicio]
        while case let .ir(siguiente)? = recorrido.last?.tras(.downArrow, en: todas, plegados: [.sistema]) { recorrido.append(siguiente) }
        #expect(recorrido == todas)
        // Estrecha, la barra no lleva títulos: son las 21 secciones.
        #expect(ParadaNavegador.enOrden(plegados: [.sistema], compacta: true).count == Seccion.todas.count)
    }

    @Test("Se entra en la barra por la sección abierta, y con su grupo plegado, por su título")
    func paradaDeEntrada() throws {
        let motores = try #require(Seccion.todasPorId["motores"])
        #expect(ParadaNavegador.vigente(nil, seccion: motores, en: ParadaNavegador.enOrden(plegados: [], compacta: false))
                == .seccion("motores"))
        #expect(ParadaNavegador.vigente(nil, seccion: motores, en: ParadaNavegador.enOrden(plegados: [.sistema], compacta: false))
                == .grupo(.sistema))
    }

    @Test("Con la letra y el aire de Tinta, las 21 secciones caben en la ventana de fábrica")
    func barraEnteraEnLaVentanaDeFabrica() {
        // 1.280 × 800: 760 pt de barra, 21 filas y 5 títulos.
        let aire = NavegadorBrida.aireFila(pedido: 4, alto: 760, filas: 21, titulos: 5)
        #expect(aire >= 0 && 21 * (28 + aire) + 5 * 28 + 28 <= 760, "\(aire)")
        #expect(NavegadorBrida.aireFila(pedido: 4, alto: 1_100, filas: 21, titulos: 5) == 4, "con sitio, el aire del estilo")
        #expect(NavegadorBrida.aireFila(pedido: -4, alto: 760, filas: 21, titulos: 5) == -4, "la densidad compacta no cambia")
    }

    @Test("En Tinta, con todos los grupos abiertos, las 21 secciones caben enteras en la ventana de fábrica")
    func tintaEntera() async throws {
        let escena = EscenaArmazon(seccion: "ajustes", ancho: 1280, alto: 800, tema: .tinta)
        defer { escena.cerrar() }
        for grupo in GrupoSeccion.allCases where escena.estado.gruposPlegados.contains(grupo) { escena.estado.alternarGrupo(grupo) }
        await escena.asentar(400)
        let nodos = escena.nodos().filter { $0.marco.maxX <= Estilo.anchoNavegador + 1 }
        for seccion in Seccion.todas {
            let fila = try #require(nodos.first {
                $0.texto == TextosZona02c.t("shell.seccion-accesible", seccion.titulo) && $0.marco.height > 20
            }, "\(seccion.id)")
            #expect(fila.visible.height >= fila.marco.height - 1 && fila.marco.minY >= 8, "\(seccion.id): \(fila.marco) \(fila.visible)")
        }
    }

    @Test("Al pasar de una muestra de estilo a otra con Tab se prueba la nueva, llegue antes o después el aviso de la vieja")
    func probarEstilosConTab() async {
        let previo = TemaActivo.compartido.enPrueba
        defer { TemaActivo.compartido.enPrueba = previo }
        let prueba = PruebaDeEstilo()
        defer { prueba.acabar() }
        prueba.atender(.teclado(true), AspectoBrida(tema: .rotativa))
        prueba.atender(.teclado(true), AspectoBrida(tema: .hormigon))
        prueba.atender(.teclado(false), AspectoBrida(tema: .rotativa))
        #expect(await esperarConPlazo(plazo: .seconds(10)) { TemaActivo.compartido.enPrueba?.tema == .hormigon })
        prueba.atender(.teclado(false), AspectoBrida(tema: .hormigon))
        #expect(await esperarConPlazo(plazo: .seconds(10)) { TemaActivo.compartido.enPrueba == nil })
    }
}
