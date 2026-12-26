// portabilidad: fixture sintético — repositorio de conversaciones vacío y aviso de carpeta inventado
import AppKit
import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Accesibilidad · aviso del historial del chat", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct AccesibilidadChatHistorialTests {
    private struct RepositorioVacio: RepositorioConversacionesVLM {
        func cargar() throws -> [ConversacionVLM] { [] }
        func guardar(_ conversacion: ConversacionVLM) throws {}
        func borrar(id: UUID) throws {}
    }

    @Test("Con el historial abierto, los avisos aparecen y se cierran, y se puede buscar por significado")
    func historialSigueAlAlmacen() async throws {
        let almacen = AlmacenChatVLM(repositorio: RepositorioVacio(), centro: NotificationCenter())
        let vista = ZStack {
            VistaChatVLM(almacen: almacen)
            CapaSuperposiciones()
        }
        .environment(SuperposicionesBrida())
        let arbol = ArbolAccesible(vista, ancho: 1200, alto: 760)
        defer { arbol.cerrar() }
        let cerrar = TextosZona02a.t("comun.cerrar")
        // Leer el historial del disco limpia el aviso: se provoca cuando esa lectura ya ha pasado.
        try await arbol.esperar("El chat no llega a cargar") { almacen.estado != .inicial }
        almacen.mostrandoHistorial = true
        _ = try await arbol.nodo(cerrar)
        #expect(arbol.nodos(cerrar).count == 1)

        almacen.busquedaConversaciones = "faro"
        let buscar = TextosZona02a.t("chat.buscar-significado")
        try await arbol.esperar("«\(buscar)» sigue apagado con texto en el buscador") {
            arbol.nodos(buscar).contains(where: ArbolAccesible.habilitado)
        }

        #expect(almacen.crearCarpeta("") == false)
        let aviso = try #require(almacen.mensajeHistorial)
        try await arbol.esperar("El aviso no aparece en la hoja abierta") { arbol.nodos(cerrar).count == 2 }
        #expect(arbol.textos.contains(aviso))
        ArbolAccesible.pulsar(try #require(arbol.nodos(cerrar).last))
        #expect(almacen.mensajeHistorial == nil)
        try await arbol.esperar("«Cerrar» no retira el aviso") { arbol.nodos(cerrar).count == 1 }
    }

    @Test("El resultado de exportar o importar se ve aunque llegue con la hoja ya abierta")
    func resultadoDeExportar() async throws {
        let arbol = ArbolAccesible(ZStack { Presentador(); CapaSuperposiciones() }
            .environment(SuperposicionesBrida()), ancho: 800, alto: 400)
        defer { arbol.cerrar() }
        ArbolAccesible.pulsar(try await arbol.nodo("Exportar"))
        _ = try await arbol.nodo(TextosZona02a.t("comun.cerrar"))
        #expect(arbol.textos.contains("Guardado"))
        ArbolAccesible.pulsar(try await arbol.nodo(TextosZona02a.t("comun.cerrar")))
        try await arbol.esperar("El aviso sigue tras cerrarlo") { !arbol.textos.contains("Guardado") }
    }

    /// Como el chat: el estado es de quien abre la hoja y la acción está dentro de ella.
    private struct Presentador: View {
        @State private var abierta = true
        @State private var texto: String?
        @State private var esError = false

        var body: some View {
            Color.clear.hojaBrida(isPresented: $abierta) {
                VStack {
                    Button("Exportar") { texto = "Guardado" }
                    AvisoExportacionHistorial(texto: $texto, esError: $esError)
                }
            }
        }
    }
}
