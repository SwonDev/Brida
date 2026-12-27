// portabilidad: fixture sintético — conversaciones inventadas en una carpeta temporal
import AppKit
import Foundation
@testable import GestorModelos
@testable import GestorModelosCore
import SwiftUI
import Testing

@Suite("Historial del chat · borrar, recuperar y ordenar", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct HistorialConversacionesTests {
    private let carpeta = FileManager.default.temporaryDirectory.appending(path: "historial-\(UUID().uuidString)")
    private var repositorio: DirectorioConversacionesVLM { DirectorioConversacionesVLM(directorio: carpeta) }

    private static func conversacion(_ titulo: String, hace dias: Double = 0, texto: String = "Hola", desde ahora: Date = .now) -> ConversacionVLM {
        ConversacionVLM(titulo: titulo, tituloManual: true, creada: ahora.addingTimeInterval(-86_400 * dias), actualizada: ahora.addingTimeInterval(-86_400 * dias),
                        modelo: "org/prueba", mensajes: [MensajeConversacionVLM(rol: .modelo, texto: texto, creado: ahora)])
    }

    private func almacen(_ conversaciones: [ConversacionVLM]) async throws -> AlmacenChatVLM {
        for conversacion in conversaciones { try repositorio.guardar(conversacion) }
        let almacen = AlmacenChatVLM(repositorio: repositorio, centro: NotificationCenter())
        await almacen.cargar()
        return almacen
    }

    @Test("Varias se borran a la vez del disco, y se recuperan con su identidad hasta que se cierra el historial")
    func borrarYRecuperar() async throws {
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let todas = ["Uno", "Dos", "Tres"].map { Self.conversacion($0) }
        let almacen = try await almacen(todas)
        almacen.abrir(todas[0].id)
        almacen.conversacionesParaBorrar = [todas[0].id, todas[1].id]
        almacen.borrarVariasConfirmado()

        #expect(almacen.conversaciones.map(\.id) == [todas[2].id])
        #expect(try repositorio.cargar().map(\.id) == [todas[2].id])
        #expect(almacen.conversacionActivaID == nil && almacen.conversacionesParaBorrar.isEmpty)

        almacen.recuperarBorradas()
        #expect(Set(try repositorio.cargar().map(\.id)) == Set(todas.map(\.id)))
        #expect(almacen.borradasHacePoco.isEmpty)

        // Dos borrados seguidos se recuperan los dos.
        for id in [todas[2].id, todas[1].id] {
            almacen.conversacionParaBorrar = id
            almacen.borrarConfirmado()
        }
        #expect(almacen.borradasHacePoco.map(\.id) == [todas[2].id, todas[1].id])
        almacen.olvidarBorradas()
        almacen.recuperarBorradas()
        #expect(try repositorio.cargar().count == 1)
    }

    @Test("Se agrupan por cuándo se habló, con las fijadas delante")
    func tramos() throws {
        var calendario = Calendar(identifier: .gregorian)
        calendario.timeZone = try #require(TimeZone(identifier: "Europe/Madrid"))
        let ahora = try #require(calendario.date(from: DateComponents(year: 2026, month: 12, day: 27, hour: 0, minute: 30)))
        var fijada = Self.conversacion("Fijada", hace: 90, desde: ahora)
        fijada.fijada = true
        let lista = [fijada, Self.conversacion("Futuro", hace: -2, desde: ahora), Self.conversacion("Hace una hora", hace: 1.0 / 24, desde: ahora),
                     Self.conversacion("Semana", hace: 7, desde: ahora), Self.conversacion("Mes", hace: 20, desde: ahora), Self.conversacion("Lejos", hace: 60, desde: ahora)]
        let grupos = GrupoHistorialChat.agrupar(lista, ahora: ahora, calendario: calendario)
        #expect(grupos.map(\.id) == [.fijadas, .hoy, .ayer, .semana, .mes, .antes])
        #expect(grupos.flatMap(\.conversaciones) == lista)
    }

    @Test("La frase de la fila va sin marcas de Markdown")
    func extracto() {
        let mensajes = Self.conversacion("x", texto: "Puedes recuperar **24,5 GB**:\n\n- `caché` de [Brida](https://example.com)").mensajes
        #expect(ExtractoConversacion.texto(mensajes) == "Puedes recuperar 24,5 GB: caché de Brida")
        #expect(ExtractoConversacion.texto(Self.conversacion("x", texto: String(repeating: "palabra ", count: 900)).mensajes).count <= ExtractoConversacion.limite)
    }

    @Test("La papelera y el menú de cada fila se ven sin pasar el puntero, y piden confirmación")
    func papelera() async throws {
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let almacen = try await almacen([Self.conversacion("Faro")])
        let arbol = ArbolAccesible(VistaHistorialChatVLM(almacen: almacen, nuevaCarpeta: {}), ancho: 1100, alto: 700)
        defer { arbol.cerrar() }
        ArbolAccesible.pulsar(try await arbol.nodo(TextosZona02a.t("chat.borrar.accesible", "Faro")))
        #expect(almacen.conversacionParaBorrar == almacen.conversaciones.first?.id)
        #expect(almacen.conversaciones.count == 1)
    }

    nonisolated private static let capturas = ProcessInfo.processInfo.environment["BRIDA_CAPTURAS_INTERFAZ"]

    @Test("Capturas del historial", .enabled(if: Self.capturas != nil), arguments: ["es", "en", "zh-Hans"])
    func fotos(codigo: String) async throws {
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let salida = URL(fileURLWithPath: try #require(Self.capturas), isDirectory: true)
        try FileManager.default.createDirectory(at: salida, withIntermediateDirectories: true)
        let registro = RegistroIdiomaActivo()
        registro.poner(try #require(SeleccionIdiomaApp(rawValue: codigo)))
        try await RegistroIdiomaActivo.$compartido.withValue(registro) {
            var fijada = Self.conversacion("Paleta de la web", hace: 3, texto: "Prueba con **verde salvia** y `#1b2127` de fondo.")
            fijada.fijada = true
            let almacen = try await almacen([fijada, Self.conversacion("¿Qué puedo quitar para ganar espacio?", texto: "Puedes recuperar **24,5 GB**: tres descargas a medias."),
                                             Self.conversacion("Última versión de llama.cpp", hace: 1, texto: "La última estable es **llama.cpp v1.2.0** [1]."),
                                             Self.conversacion("Modelos encendidos", hace: 12, texto: "**Modelos encendidos:**\n- Qwen4 35B")])
            _ = almacen.crearCarpeta("Brida")
            for oscuro in [false, true] {
                for ancho in [800, 1_200] as [CGFloat] {
                    try await CapturasInterfazTests.fotografiar(VistaHistorialChatVLM(almacen: almacen, nuevaCarpeta: {}), ancho: ancho, alto: 680, oscuro: oscuro,
                                                                en: salida.appending(path: "hc-lista-\(codigo)-\(Int(ancho))-\(oscuro ? "oscuro" : "claro").png"))
                    try await CapturasInterfazTests.fotografiar(VistaHistorialChatVLM(almacen: almacen, nuevaCarpeta: {}, elegidas: Set(almacen.conversaciones.prefix(2).map(\.id))),
                                                                ancho: ancho, alto: 680, oscuro: oscuro,
                                                                en: salida.appending(path: "hc-varias-\(codigo)-\(Int(ancho))-\(oscuro ? "oscuro" : "claro").png"))
                }
            }
        }
    }
}
