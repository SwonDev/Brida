//
//  AsistenteGestionTests.swift — regresión del Asistente
//
//  Cubre fijar conversaciones, persistencia, estado «no cargado» con carga
//  bajo demanda, etiquetas accesibles y copiado de texto/código.
//

import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

@MainActor
private final class ClienteServicioFalso: TransporteChat, ServicioModeloVLM {
    private var estado: EstadoServicioVLM
    private(set) var inicios = 0
    private(set) var consultas = 0

    init(estado: String = "parado", modelo: String? = nil) throws {
        let modeloCampo = modelo.map { ",\"modelo\":\"\($0)\"" } ?? ""
        let texto = """
        {"version_contrato":1,"estado":"\(estado)"\(modeloCampo),"url":"http://127.0.0.1:8765/v1/chat","cabecera_token":"X-Gestor-Token","token":"efimero","modelos":[{"id":"inkling-2-mini","nombre":"Inkling 2 Mini","pico_gib":18.2}],"defecto":"inkling-2-mini","guarda_contenido":false}
        """
        self.estado = try JSONDecoder().decode(EstadoServicioVLM.self, from: Data(texto.utf8))
    }

    func simularParada() throws {
        estado = try JSONDecoder().decode(EstadoServicioVLM.self, from: Data(
            #"{"version_contrato":1,"estado":"parado","modelos":[{"id":"inkling-2-mini","nombre":"Inkling 2 Mini","pico_gib":18.2}],"defecto":"inkling-2-mini","guarda_contenido":false}"#.utf8))
    }

    func estadoServicio() async throws -> EstadoServicioVLM {
        consultas += 1
        return estado
    }

    func iniciarServicio(modelo: String) async throws -> EstadoServicioVLM {
        inicios += 1
        let texto = """
        {"version_contrato":1,"estado":"activo","url":"http://127.0.0.1:8765/v1/chat","cabecera_token":"X-Gestor-Token","token":"efimero","modelo":"\(modelo)","modelos":[{"id":"inkling-2-mini","nombre":"Inkling 2 Mini","pico_gib":18.2}],"defecto":"inkling-2-mini","guarda_contenido":false}
        """
        estado = try JSONDecoder().decode(EstadoServicioVLM.self, from: Data(texto.utf8))
        return estado
    }

    nonisolated func responder(_ solicitud: SolicitudChatVLM) -> AsyncThrowingStream<EventoChatVLM, Error> {
        AsyncThrowingStream { continuacion in
            continuacion.yield(.texto("Listo."))
            continuacion.yield(.fin(FinRespuestaChatVLM(texto: nil, razonamiento: nil, truncado: false, modelo: "inkling-2-mini")))
            continuacion.finish()
        }
    }

    func detener() async {}

    func pararServicio() async throws -> EstadoServicioVLM { try simularParadaYDevolver() }

    private func simularParadaYDevolver() throws -> EstadoServicioVLM {
        try simularParada()
        return estado
    }
}

@Suite("Gestión y estado del Asistente", .estadoDePruebaPropio)
struct AsistenteGestionTests {
    private func carpeta(_ prefijo: String) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("\(prefijo)-\(UUID().uuidString)", isDirectory: true)
    }

    @Test("Las conversaciones fijadas se ordenan primero sin alterar la fecha")
    func ordenFijadasPrimero() throws {
        let fechaAntigua = Date(timeIntervalSince1970: 1_800_000_000)
        let fechaReciente = Date(timeIntervalSince1970: 1_800_000_100)
        let antigua = ConversacionVLM(titulo: "Antigua", actualizada: fechaAntigua, modelo: "qwen3.5-0.8b", fijada: true)
        let reciente = ConversacionVLM(titulo: "Reciente", actualizada: fechaReciente, modelo: "qwen3.5-0.8b")
        let ordenadas = OrdenConversacionesChatVLM.ordenadas([reciente, antigua])
        #expect(ordenadas.map(\.titulo) == ["Antigua", "Reciente"])
        #expect(ordenadas.first?.actualizada == fechaAntigua)
    }

    @Test("Un documento antiguo sin «fijada» se lee como no fijado y conserva el campo al guardar")
    func compatibilidadDocumentoAntiguo() throws {
        let raiz = carpeta("qa-fijada-json")
        defer { try? FileManager.default.removeItem(at: raiz) }
        try FileManager.default.createDirectory(at: raiz, withIntermediateDirectories: true)
        let id = UUID()
        let antiguo = """
        {"version":1,"conversacion":{"id":"\(id.uuidString.lowercased())","titulo":"Vieja","tituloManual":false,"creada":1800000000,"actualizada":1800000000,"modelo":"inkling-2-mini","razonamiento":"off","mensajes":[]}}
        """
        try Data(antiguo.utf8).write(to: raiz.appendingPathComponent("\(id.uuidString.lowercased()).json"))
        let repo = DirectorioConversacionesVLM(directorio: raiz)
        let leidas = try repo.cargar()
        #expect(leidas.count == 1)
        #expect(leidas.first?.fijada == false)
        try repo.guardar(leidas[0])
        let guardado = try String(contentsOf: raiz.appendingPathComponent("\(id.uuidString.lowercased()).json"), encoding: .utf8)
        #expect(guardado.contains("\"fijada\":false"))
    }

    @Test("La insignia distingue modelo no cargado de activo y aplazado")
    func insigniaServicio() {
        #expect(InsigniaServicioChatVLM.texto(estadoServicio: "parado", interaccion: .listo, modeloElegido: true)
                == "Modelo no cargado · se carga al enviar")
        #expect(InsigniaServicioChatVLM.esNoCargado(
            modelo: "a", estadoServicio: "parado", servido: nil, interaccion: .listo, cargados: []))
        #expect(InsigniaServicioChatVLM.texto(estadoServicio: "activo", interaccion: .listo, modeloElegido: true)
                == "Servicio local · activo")
        #expect(InsigniaServicioChatVLM.texto(estadoServicio: "activo", interaccion: .aplazado("sin memoria"), modeloElegido: true)
                == "Servicio local · aplazado")
        #expect(!InsigniaServicioChatVLM.esNoCargado(
            modelo: "a", estadoServicio: "activo", servido: "a", interaccion: .listo, cargados: []))
        #expect(InsigniaServicioChatVLM.texto(estadoServicio: "parado", interaccion: .listo, modeloElegido: false)
                == "Sin modelo elegido")
    }

    @Test("Un modelo ya encendido no se anuncia como «se carga al enviar», y uno apagado sí aunque el servicio atienda a otro")
    func cargaPorModelo() {
        let mistral = "mistral-5-nano-95b"
        // El servicio del chat está parado y el modelo lo tiene encendido su propio servidor.
        #expect(!InsigniaServicioChatVLM.esNoCargado(
            modelo: mistral, estadoServicio: "parado", servido: nil, interaccion: .listo, cargados: [mistral]))
        #expect(InsigniaServicioChatVLM.esNoCargado(
            modelo: mistral, estadoServicio: "activo", servido: "qwen4-35b-a3b", interaccion: .listo, cargados: ["qwen4-35b-a3b"]))
    }

    @Test("Copiar entrega el texto exacto, con el código y sus saltos de línea")
    func copiarCodigo() {
        let codigo = "func suma(_ a: Int, _ b: Int) -> Int {\n    a + b\n}"
        let mensaje = MensajeConversacionVLM(rol: .modelo, texto: codigo,
                                              razonamiento: "no se copia")
        #expect(ContenidoCopiableChatVLM.texto(mensaje) == codigo)
        #expect(!ContenidoCopiableChatVLM.texto(mensaje).contains("no se copia"))
    }

    @Test("Fijar sobrevive a reabrir la app y conserva el orden en el historial")
    @MainActor
    func fijacionPersistente() async throws {
        let raiz = carpeta("qa-fijada-persist")
        defer { try? FileManager.default.removeItem(at: raiz) }
        let repo = DirectorioConversacionesVLM(directorio: raiz)
        let vieja = ConversacionVLM(titulo: "Vieja", actualizada: Date(timeIntervalSince1970: 1_800_000_000), modelo: "qwen3.5-0.8b")
        var nueva = ConversacionVLM(titulo: "Nueva", actualizada: Date(timeIntervalSince1970: 1_800_000_100), modelo: "qwen3.5-0.8b")
        nueva.mensajes = [MensajeConversacionVLM(rol: .usuario, texto: "Hola")]
        try repo.guardar(vieja)
        try repo.guardar(nueva)

        let cliente = try ClienteServicioFalso(estado: "activo", modelo: "inkling-2-mini")
        let chat = AlmacenChatVLM(transporte: cliente, repositorio: repo)
        await chat.cargar()
        #expect(chat.conversaciones.map(\.titulo) == ["Nueva", "Vieja"])
        chat.alternarFijacion(vieja.id)
        #expect(chat.conversaciones.map(\.titulo) == ["Vieja", "Nueva"])
        #expect(chat.conversaciones.first?.fijada == true)

        let reabierto = AlmacenChatVLM(transporte: cliente, repositorio: repo)
        await reabierto.cargar()
        #expect(reabierto.conversaciones.map(\.titulo) == ["Vieja", "Nueva"])
        #expect(reabierto.conversaciones.first?.fijada == true)
        reabierto.alternarFijacion(vieja.id)
        #expect(reabierto.conversaciones.map(\.titulo) == ["Nueva", "Vieja"])
        #expect(try repo.cargar().first?.fijada == false)
    }

    @Test("Tras parar el servicio externo la insignia se corrige y el envío lo carga de nuevo")
    @MainActor
    func cargaBajoDemandaTrasParada() async throws {
        let raiz = carpeta("qa-recarga-servicio")
        defer { try? FileManager.default.removeItem(at: raiz) }
        let cliente = try ClienteServicioFalso(estado: "activo", modelo: "inkling-2-mini")
        let chat = AlmacenChatVLM(transporte: cliente, repositorio: DirectorioConversacionesVLM(directorio: raiz))
        await chat.cargar()
        #expect(chat.servicio?.estado == "activo")

        try cliente.simularParada()
        await chat.actualizarServicio()
        #expect(chat.servicio?.estado == "parado")
        #expect(InsigniaServicioChatVLM.texto(estadoServicio: chat.servicio?.estado,
                                              interaccion: chat.estado, modeloElegido: chat.modelo != nil)
                == "Modelo no cargado · se carga al enviar")

        chat.texto = "Prueba con el modelo no cargado"
        // Tras la parada simulada, enviar() autocarga sin confirmación previa.
        await chat.enviar()
        #expect(cliente.inicios == 1)
        #expect(chat.servicio?.estado == "activo")
        #expect(InsigniaServicioChatVLM.texto(estadoServicio: chat.servicio?.estado,
                                              interaccion: chat.estado, modeloElegido: chat.modelo != nil)
                == "Servicio local · activo")
        #expect(chat.conversacionActiva?.mensajes.last?.texto == "Listo.")
    }
}
