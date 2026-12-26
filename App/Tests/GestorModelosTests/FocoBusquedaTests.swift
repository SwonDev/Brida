import Testing
@testable import GestorModelos

/// «Escribir en el buscador» tiene que dejar el foco en el campo de búsqueda.
/// Se comprueba sobre el estado de la petición de foco —la misma que consume
/// `CampoBusquedaBrida`—, no buscando texto en el código.
@Suite("Foco del campo de búsqueda", .estadoDePruebaPropio)
struct FocoBusquedaExploradorTests {
    @Test("La petición externa de «Escribir en el buscador» pide el foco del campo")
    func peticionExternaPideFoco() {
        let pedido = PedidoFocoCampo(externo: true)
        #expect(pedido.pideFoco, "con la petición externa activa el campo pide el foco")
    }

    @Test("La petición interna del menú de edición también pide el foco")
    func peticionInternaPideFoco() {
        let pedido = PedidoFocoCampo(interno: true)
        #expect(pedido.pideFoco)
    }

    @Test("Sin petición el campo no roba el foco")
    func sinPedidoNoPideFoco() {
        #expect(!PedidoFocoCampo().pideFoco, "sin petición el campo no fuerza el foco")
    }

    @Test("La petición llega, se consume al enfocar y una segunda pulsación la vuelve a pedir")
    func cicloDeFoco() {
        var ciclo = CicloFocoCampo()
        ciclo.externo = true  // «Escribir en el buscador»
        #expect(ciclo.pideFoco, "la petición externa pide el foco")
        ciclo.alCambiarFoco(false)  // pérdida prematura: no consume
        #expect(ciclo.pideFoco, "una pérdida prematura no consume la petición")
        ciclo.alCambiarFoco(true)   // el campo recibe el foco
        #expect(!ciclo.pideFoco, "al enfocar, la petición se consume")
        ciclo.externo = true        // segunda pulsación
        #expect(ciclo.pideFoco, "una segunda pulsación vuelve a pedir el foco")
    }
}
