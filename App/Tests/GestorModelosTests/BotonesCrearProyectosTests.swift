import Foundation
import Testing
@testable import GestorModelos

@Suite("Botones crear · quitar enlaces de un proyecto", .estadoDePruebaPropio)
@MainActor
struct BotonesCrearProyectosTests {
    @Test("Quitar un chat, una colección o un resultado se deshace y vuelve con sus fuentes adjuntas",
          arguments: ["chat", "coleccion", "resultado"])
    func quitarSeDeshace(enlace: String) async throws {
        let carpeta = FileManager.default.temporaryDirectory.appendingPathComponent("proyectos-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let pila = PilaDeshacer()
        let almacen = AlmacenProyectos(
            repositorio: RepositorioProyectosLocal(archivo: carpeta.appendingPathComponent("proyectos.json")), deshacer: pila)
        let proyecto = try almacen.crear(nombre: "Prueba").id
        let chat = UUID()
        try almacen.asociarConversacion(chat, a: proyecto)
        try almacen.asociarColeccion("coleccion-a", a: proyecto)
        try almacen.fijarFuentesAdjuntas(["coleccion-a"], conversacion: chat, en: proyecto)
        try almacen.asociarResultado("trabajo-a", tipos: [.receta, .artefacto], a: proyecto)
        let antes = almacen.proyectos

        switch enlace {
        case "chat": try almacen.desasociarConversacion(chat, de: proyecto)
        case "coleccion": try almacen.desasociarColeccion("coleccion-a", de: proyecto)
        default: try almacen.desasociarResultado("trabajo-a", de: proyecto)
        }
        #expect(almacen.proyectos != antes)
        #expect(pila.tituloDeshacer?.hasPrefix("Deshacer quitar") == true)
        #expect(await pila.deshacer())
        #expect(almacen.proyectos == antes)
    }
}
