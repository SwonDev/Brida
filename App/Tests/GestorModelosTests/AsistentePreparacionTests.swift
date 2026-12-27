// portabilidad: fixture sintético — servicio, modelos y conversaciones inventados en una carpeta temporal
import AppKit
import Foundation
@testable import GestorModelos
@testable import GestorModelosCore
import Synchronization
import Testing

/// Un servicio local que se queda esperando donde diga la prueba, y contesta en cuanto se le pregunta.
nonisolated private final class ServicioLento: TransporteChat, ServicioModeloVLM, Sendable {
    enum Punto { case estado, carga }
    private struct Dentro {
        var activo: String?
        var parado: Punto?
        var esperando = 0, cargas = 0
        var pedidos = 0
        var imagenes: [[String]] = []
        var falla = false
    }

    private let dentro: Mutex<Dentro>

    init(activo: String?) { dentro = Mutex(Dentro(activo: activo)) }

    var esperando: Int { dentro.withLock { $0.esperando } }
    var cargas: Int { dentro.withLock { $0.cargas } }
    /// Cuántas respuestas se han pedido.
    var pedidos: Int { dentro.withLock { $0.pedidos } }
    func parar(en punto: Punto) { dentro.withLock { $0.parado = punto } }
    var imagenes: [[String]] { dentro.withLock { $0.imagenes } }
    func fallar(_ falla: Bool) { dentro.withLock { $0.falla = falla } }
    func seguir() { dentro.withLock { $0.parado = nil } }

    /// No atiende a la cancelación, como un proceso que ya está cargando.
    private func esperar(en punto: Punto) async {
        guard dentro.withLock({ d in if d.parado == punto { d.esperando += 1 }; return d.parado == punto }) else { return }
        while dentro.withLock({ $0.parado }) == punto { await Task.detached { try? await Task.sleep(for: .milliseconds(2)) }.value }
        dentro.withLock { $0.esperando -= 1 }
    }

    private func estado() throws -> EstadoServicioVLM {
        let activo = dentro.withLock { $0.activo }
        var objeto: [String: Any] = [
            "version_contrato": 1, "estado": activo == nil ? "parado" : "activo", "url": "http://127.0.0.1:8765/v1/chat",
            "cabecera_token": "X-Gestor-Token", "token": "solo-pruebas", "guarda_contenido": false,
            "modelos": ["org/uno", "org/dos"].map { ["id": $0, "nombre": $0, "pico_gib": 2.0] },
        ]
        if let activo { objeto["modelo"] = activo }
        return try JSONDecoder().decode(EstadoServicioVLM.self, from: JSONSerialization.data(withJSONObject: objeto))
    }

    func estadoServicio() async throws -> EstadoServicioVLM {
        await esperar(en: .estado)
        return try estado()
    }

    func iniciarServicio(modelo: String) async throws -> EstadoServicioVLM {
        await esperar(en: .carga)
        if dentro.withLock({ $0.falla }) { throw ErrorChatVLM.ocupado }
        dentro.withLock { $0.activo = modelo; $0.cargas += 1 }
        return try estado()
    }

    func pararServicio() async throws -> EstadoServicioVLM {
        dentro.withLock { $0.activo = nil }
        return try estado()
    }

    func responder(_ solicitud: SolicitudChatVLM) -> AsyncThrowingStream<EventoChatVLM, Error> {
        dentro.withLock { $0.pedidos += 1; $0.imagenes.append(solicitud.mensajes.last?.imagenes ?? []) }
        return AsyncThrowingStream {
            $0.yield(.fin(FinRespuestaChatVLM(texto: "Respuesta", razonamiento: nil, truncado: false, modelo: nil)))
            $0.finish()
        }
    }

    func detener() async {}
}

@Suite("Asistente · mientras se prepara el modelo", .serialized, .estadoDePruebaPropio)
@MainActor
struct AsistentePreparacionTests {
    private let carpeta = FileManager.default.temporaryDirectory.appending(path: "preparacion-\(UUID().uuidString)")
    private var repositorio: DirectorioConversacionesVLM { DirectorioConversacionesVLM(directorio: carpeta) }
    private func limpiar() { try? FileManager.default.removeItem(at: carpeta) }

    enum Accion: String, CaseIterable { case enviar, regenerar, reintentar, continuar, confirmar }

    private static func conversacion(_ titulo: String, _ textos: [String], cortada: Bool = false) -> ConversacionVLM {
        ConversacionVLM(titulo: titulo, tituloManual: true, modelo: "org/uno", mensajes: textos.enumerated().map { n, texto in
            MensajeConversacionVLM(rol: n.isMultiple(of: 2) ? .usuario : .modelo, texto: texto, detenido: cortada && n == textos.count - 1)
        })
    }

    private func chat(_ servicio: ServicioLento, _ conversaciones: [ConversacionVLM]) async throws -> AlmacenChatVLM {
        for conversacion in conversaciones { try repositorio.guardar(conversacion) }
        let chat = AlmacenChatVLM(transporte: servicio, repositorio: repositorio)
        await chat.cargar()
        return chat
    }

    private func hacer(_ accion: Accion, en chat: AlmacenChatVLM) async {
        switch accion {
        case .enviar: await chat.enviar()
        case .regenerar: await chat.regenerar()
        case .reintentar: await chat.reintentar()
        case .continuar: await chat.continuarRespuesta()
        case .confirmar:
            await chat.enviar()
            await chat.confirmarPreparacionServicio()?.value
        }
    }

    /// Dos conversaciones, la acción parada donde toque en la primera, y lo que la prueba haga entre medias.
    private func conAccionParada(_ accion: Accion, _ entreMedias: (AlmacenChatVLM, _ otra: UUID) async -> Void,
                                 despues: (AlmacenChatVLM, ServicioLento, _ una: ConversacionVLM, _ otra: ConversacionVLM) throws -> Void) async throws {
        defer { limpiar() }
        let servicio = ServicioLento(activo: accion == .confirmar ? "org/dos" : accion == .enviar ? "org/uno" : nil)
        let una = Self.conversacion("Faro", accion == .reintentar ? ["¿Qué es un faro?"] : ["¿Qué es un faro?", "Una torre"], cortada: accion == .continuar)
        let otra = Self.conversacion("Puerto", ["¿Y un puerto?", "Un abrigo", "¿Más?", "No"])
        let chat = try await chat(servicio, [una, otra])
        chat.abrir(una.id)
        chat.texto = accion == .enviar || accion == .confirmar ? "¿Y el más alto?" : ""
        servicio.parar(en: accion == .enviar ? .estado : .carga)
        let tarea = Task { await hacer(accion, en: chat) }
        _ = await esperarConPlazo(cada: .milliseconds(2), plazo: .seconds(20)) { servicio.esperando == 1 }
        await entreMedias(chat, otra.id)
        servicio.seguir()
        await tarea.value
        _ = await esperarConPlazo(cada: .milliseconds(2), plazo: .seconds(20)) { servicio.esperando == 0 && !chat.ocupado }
        try despues(chat, servicio, una, otra)
    }

    @Test("Pasar a otra conversación mientras se prepara no escribe ni contesta en ella", arguments: Accion.allCases)
    func cambiarDeConversacion(accion: Accion) async throws {
        try await conAccionParada(accion) { chat, otra in
            chat.abrir(otra)
            #expect(!chat.ocupado && chat.texto.isEmpty, "\(accion)")
        } despues: { chat, servicio, una, otra in
            #expect(chat.conversacionActivaID == otra.id && chat.estado == .listo && !chat.streaming)
            #expect(servicio.pedidos == 0)
            let disco = try repositorio.cargar()
            #expect(disco.first { $0.id == otra.id }?.mensajes.map(\.texto) == otra.mensajes.map(\.texto))
            #expect(disco.first { $0.id == una.id }?.mensajes.map(\.texto) == una.mensajes.map(\.texto))
            chat.abrir(una.id)
            #expect(chat.texto == (accion == .enviar || accion == .confirmar ? "¿Y el más alto?" : ""), "lo escrito sigue en la suya")
        }
    }

    @Test("Detener mientras se prepara no deja que conteste después", arguments: [Accion.enviar, .regenerar, .reintentar, .continuar])
    func detener(accion: Accion) async throws {
        try await conAccionParada(accion) { chat, _ in
            await chat.detener()
            #expect(!chat.ocupado)
        } despues: { chat, servicio, una, _ in
            #expect(servicio.pedidos == 0 && chat.estado == .detenido)
            #expect(chat.conversacionActiva?.mensajes.map(\.texto) == una.mensajes.map(\.texto))
        }
    }

    @Test("Retorno dos veces mientras se prepara envía una")
    func dobleRetorno() async throws {
        try await conAccionParada(.enviar) { chat, _ in
            #expect(chat.ocupado)
            await chat.enviar()
        } despues: { chat, servicio, _, _ in
            #expect(servicio.pedidos == 1)
            #expect(chat.conversacionActiva?.mensajes.map(\.texto) == ["¿Qué es un faro?", "Una torre", "¿Y el más alto?", "Respuesta"])
        }
    }

    @Test("Tras dejar una a medias, la otra envía con normalidad")
    func laOtraSigue() async throws {
        defer { limpiar() }
        let servicio = ServicioLento(activo: nil)
        let una = Self.conversacion("Faro", ["¿Qué es un faro?", "Una torre"]), otra = Self.conversacion("Puerto", ["¿Y un puerto?", "Un abrigo"])
        let chat = try await chat(servicio, [una, otra])
        chat.abrir(una.id)
        servicio.parar(en: .carga)
        let primera = Task { await chat.regenerar() }
        _ = await esperarConPlazo(cada: .milliseconds(2), plazo: .seconds(20)) { servicio.esperando == 1 }
        chat.abrir(otra.id)
        chat.texto = "¿Cuál es el mayor?"
        let segunda = Task { await chat.enviar() }
        _ = await esperarConPlazo(cada: .milliseconds(2), plazo: .seconds(20)) { servicio.esperando == 2 }
        servicio.seguir()
        await primera.value
        await segunda.value
        #expect(servicio.pedidos == 1)
        #expect(chat.conversacionActiva?.mensajes.map(\.texto) == ["¿Y un puerto?", "Un abrigo", "¿Cuál es el mayor?", "Respuesta"])
        #expect(chat.conversaciones.first { $0.id == una.id }?.mensajes.map(\.texto) == ["¿Qué es un faro?", "Una torre"])
    }

    @Test("Una imagen pegada se encuentra tras llevar los archivos de Brida a otro disco")
    func imagenTrasMudar() throws {
        defer { limpiar() }
        let antes = carpeta.appending(path: "a/imagenes-pegadas"), ahora = carpeta.appending(path: "b/imagenes-pegadas")
        try FileManager.default.createDirectory(at: ahora, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: ahora.appending(path: "Imagen 1.png"))
        let pegadas = ImagenesPegadasChat(directorio: ahora)
        let vieja = antes.appending(path: "Imagen 1.png").path
        #expect(pegadas.esSuya(pegadas.actual(vieja)))
        // Ni la que no está, ni un archivo de la persona que se llame igual, ni la que sigue en su sitio.
        for ruta in [antes.appending(path: "Otra.png").path, carpeta.appending(path: "Fotos/Imagen 1.png").path] {
            #expect(pegadas.actual(ruta) == ruta)
        }
        try FileManager.default.createDirectory(at: antes, withIntermediateDirectories: true)
        try Data("y".utf8).write(to: URL(fileURLWithPath: vieja))
        #expect(pegadas.actual(vieja) == vieja)
        #expect(pegadas.propia(vieja) == nil && pegadas.propia(ahora.appending(path: "Imagen 1.png").path) != nil)
    }

    private func imagen(_ nombre: String, gris: CGFloat) throws -> URL {
        let mapa = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4, bitsPerSample: 8, samplesPerPixel: 4,
                                                 hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        for x in 0..<4 { for y in 0..<4 { mapa.setColor(NSColor(deviceWhite: gris, alpha: 1), atX: x, y: y) } }
        let url = carpeta.appending(path: nombre)
        try FileManager.default.createDirectory(at: carpeta, withIntermediateDirectories: true)
        try #require(mapa.representation(using: .png, properties: [:])).write(to: url)
        return url
    }

    @Test("La foto de un envío que falló no se contesta en otra conversación")
    func fotoDeOtra() async throws {
        defer { limpiar() }
        let clara = try imagen("clara.png", gris: 1), oscura = try imagen("oscura.png", gris: 0)
        let servicio = ServicioLento(activo: nil)
        var otra = Self.conversacion("Puerto", ["¿Qué se ve?", "Un puerto"])
        otra.mensajes[0].imagenes = [ReferenciaImagenConversacionVLM(ruta: oscura.path, nombre: "oscura.png", mime: "image/png")]
        let una = Self.conversacion("Faro", ["Hola", "Hola"])
        let chat = try await chat(servicio, [una, otra])
        chat.abrir(una.id)
        #expect(await chat.admitirAdjuntos([clara]) == nil)
        chat.texto = "¿Y esto?"
        servicio.fallar(true)
        await chat.enviar()
        #expect(servicio.pedidos == 0)
        servicio.fallar(false)
        chat.abrir(otra.id)
        await chat.regenerar()
        let suya = try Data(contentsOf: oscura).base64EncodedString()
        #expect(servicio.imagenes.count == 1 && servicio.imagenes.first?.count == 1)
        #expect(servicio.imagenes.first?.first?.hasSuffix(suya) == true)
    }

    @Test("Lo que se suelta en una conversación se queda en ella aunque se abra otra antes de terminar de leerlo")
    func adjuntoLento() async throws {
        defer { limpiar() }
        let una = Self.conversacion("Faro", ["Hola", "Hola"]), otra = Self.conversacion("Puerto", ["Hola", "Hola"])
        let chat = try await chat(ServicioLento(activo: "org/uno"), [una, otra])
        let nota = carpeta.appending(path: "nota.txt")
        try Data("Texto de la nota".utf8).write(to: nota)
        chat.abrir(una.id)
        async let aviso = chat.admitirAdjuntos([nota])
        await Task.yield()
        chat.abrir(otra.id)
        #expect(await aviso == nil)
        #expect(chat.documentosAdjuntos.isEmpty)
        chat.abrir(una.id)
        #expect(chat.documentosAdjuntos.map(\.contenido) == ["Texto de la nota"])
    }
}
