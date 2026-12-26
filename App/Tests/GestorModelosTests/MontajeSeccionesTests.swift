//
//  MontajeSeccionesTests.swift — la cabecera recuerda qué disposición cupo y lo de abajo se monta por tandas
//

import AppKit
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Montaje de las secciones", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct MontajeSeccionesTests {
    private final class Construidas { var variantes: [Int] = [] }

    /// Tres disposiciones de 600, 400 y 200 puntos.
    private func cabecera(_ clave: String, _ construidas: Construidas) -> some View {
        VariantesPorAncho(clave, total: 3) { variante in
            let _ = construidas.variantes.append(variante)
            Color.clear.frame(width: [600, 400, 200][variante], height: 20)
        }
    }

    private func escena(_ clave: String, _ construidas: Construidas, ancho: CGFloat) async throws {
        let escena = EscenaArbol(AnyView(cabecera(clave, construidas).environment(\.nivelMontaje, 0)), ancho: ancho, alto: 100)
        defer { escena.cerrar() }
        try await escena.asentar(12)
    }

    @Test("Prueba las disposiciones de una en una hasta la que cabe, y al volver construye solo esa")
    func variantesRecordadas() async throws {
        MedidaVariante.recordadas = [:]
        let clave = "prueba-\(UUID().uuidString)"
        let primera = Construidas()
        try await escena(clave, primera, ancho: 500)
        #expect(primera.variantes.last == 1)
        // La de 200 no hizo falta construirla.
        #expect(Set(primera.variantes) == [0, 1])

        let segunda = Construidas()
        try await escena(clave, segunda, ancho: 500)
        #expect(Set(segunda.variantes) == [1])
    }

    @Test("La disposición que no cabe no ensancha el sitio de la sección, aunque se estire hasta llenarlo")
    func varianteQueNoCabe() async throws {
        MedidaVariante.recordadas = [:]
        var puesta = -1
        var anchos: [CGFloat] = []
        let vista = VStack(spacing: 0) {
            VariantesPorAncho("prueba-\(UUID().uuidString)", total: 2) { variante in
                HStack(spacing: 0) {
                    Color.clear.frame(width: variante == 0 ? 600 : 300, height: 20)
                    Spacer(minLength: 0)
                }
                .onAppear { puesta = variante }
            }
            Color.clear.frame(height: 10).onGeometryChange(for: CGFloat.self) { $0.size.width } action: { anchos.append($0) }
        }
        let escena = EscenaArbol(AnyView(vista.environment(\.nivelMontaje, 0)), ancho: 500, alto: 100)
        defer { escena.cerrar() }
        try await escena.asentar(12)
        #expect(puesta == 1)
        #expect(Set(anchos) == [500])
    }

    @Test("Entre disposiciones de las mismas piezas, las piezas se mueven y no se rehacen")
    func variantesConLasMismasPiezas() async throws {
        MedidaVariante.recordadas = [:]
        var montadas = 0, disposicion = -1
        let vista = VariantesPorAncho("prueba-\(UUID().uuidString)", total: 3, mismasPiezas: true) { variante in
            let colocacion = variante == 0 ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
            let _ = disposicion = variante
            colocacion {
                Color.clear.frame(width: 300, height: 20).onAppear { montadas += 1 }
                Color.clear.frame(width: 300, height: 20)
            }
        }
        let escena = EscenaArbol(AnyView(vista.environment(\.nivelMontaje, 0)), ancho: 500, alto: 100)
        defer { escena.cerrar() }
        try await escena.asentar(12)
        #expect(disposicion == 1)
        #expect(montadas == 1)
    }

    @Test("Con otro sitio elige por lo que mide cada una: la más ancha que cabe, y la última si no cabe ninguna")
    func variantePorMedida() {
        var anchos = MedidaVariante.Anchos()
        #expect(anchos.toca(en: 300, total: 3) == 0)
        anchos.mide = [0: 600, 1: 400]
        #expect(anchos.toca(en: 700, total: 3) == 0)
        #expect(anchos.toca(en: 500, total: 3) == 1)
        // De la tercera no se sabe lo que mide: hay que probarla.
        #expect(anchos.toca(en: 300, total: 3) == 2)
        anchos.mide[2] = 200
        #expect(anchos.toca(en: 100, total: 3) == 2)
    }

    private struct PorTandas: View {
        let alMontar: (Int) -> Void
        @State private var montadas = 1

        var body: some View {
            let _ = alMontar(montadas)
            Color.clear.montaPorTandas($montadas, total: 4)
        }
    }

    @Test("Las tandas llegan de una en una y acaban todas")
    func tandas() async throws {
        var vistas: [Int] = []
        let escena = EscenaArbol(AnyView(PorTandas { vistas.append($0) }), ancho: 200, alto: 200)
        defer { escena.cerrar() }
        for _ in 0..<20 where vistas.last != 4 { try await escena.asentar(2) }
        #expect(vistas.reduce(into: [Int]()) { if $0.last != $1 { $0.append($1) } } == [1, 2, 3, 4])
    }

    /// Tres piezas, y la segunda con otras tres dentro.
    private struct Seccion: View {
        let alAparecer: (String) -> Void
        let alAcabar: () -> Void

        private func pieza(_ nombre: String) -> some View {
            Color.clear.frame(height: 10).onAppear { alAparecer(nombre) }
        }

        var body: some View {
            PorPiezas(espacio: 0, alAcabar: alAcabar) {
                pieza("1")
                PorPiezas(espacio: 0) {
                    pieza("2a")
                    pieza("2b")
                    pieza("2c")
                }
                pieza("3")
            }
        }
    }

    @Test("Una sección se monta de arriba abajo, y lo de dentro de una pieza va antes que la siguiente")
    func piezasEnOrden() async throws {
        var orden: [String] = []
        var acabada = false
        let seccion = Seccion(alAparecer: { orden.append($0) }, alAcabar: { acabada = true }).environment(\.nivelMontaje, 0)
        let escena = EscenaArbol(AnyView(seccion), ancho: 200, alto: 200)
        defer { escena.cerrar() }
        #expect(orden.count < 5)
        for _ in 0..<40 where !acabada { try await escena.asentar(2) }
        #expect(acabada)
        #expect(orden == ["1", "2a", "2b", "2c", "3"])
    }

    @Test("Fuera de una sección, las piezas salen todas a la vez")
    func piezasDeUnaVez() async throws {
        var orden: [String] = []
        let escena = EscenaArbol(AnyView(Seccion(alAparecer: { orden.append($0) }, alAcabar: {})), ancho: 200, alto: 200)
        defer { escena.cerrar() }
        try await escena.asentar(1)
        #expect(Set(orden) == ["1", "2a", "2b", "2c", "3"])
    }

    @Test("Quien se va mientras espera su turno no se queda esperando", .timeLimit(.minutes(1)))
    func turnoAnulado() async {
        let espera = Task { await TurnosMontaje.compartido.esperar() }
        espera.cancel()
        await espera.value
        // Y los siguientes siguen teniendo el suyo.
        await TurnosMontaje.compartido.esperar()
    }

    private struct Fila: Identifiable { let id: Int }

    @Test("Una lista de mil filas se abre con unas pocas y acaba con todas a su alcance")
    func listaLarga() async throws {
        var construidas: Set<Int> = []
        let filas = (0..<1_000).map(Fila.init)
        #expect(filas.montadas(1).count == 2)
        #expect(filas.montadas(TandaMontaje.ultima).count == 1_000)
        let lista = ScrollView {
            ListaBrida(filas) { fila in
                let _ = construidas.insert(fila.id)
                Color.clear.frame(height: 10)
            }
        }
        let escena = EscenaArbol(AnyView(lista), ancho: 300, alto: 900)
        defer { escena.cerrar() }
        for _ in 0..<20 where construidas.count <= 16 { try await escena.asentar(2) }
        // Pasa de la octava tanda, que son 16: ya están todas, y solo se construye lo que cabe.
        #expect(construidas.count > 16)
        #expect(construidas.count < 100)
    }
}
