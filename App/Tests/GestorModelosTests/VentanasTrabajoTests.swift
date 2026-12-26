//
//  VentanasTrabajoTests.swift — ventanas de Chat, Galería, Comparador y Estudio
//
//  Cubre la identidad por valor de cada ventana, la restauración con la sesión y el
//  descarte de valores no válidos o duplicados al leer la sesión guardada.
//

import Foundation
import GestorModelosCore
import SwiftUI
import Testing
@testable import GestorModelos

@Suite("Ventanas de trabajo", .estadoDePruebaPropio)
@MainActor
struct VentanasTrabajoTests {

    @Test("Dos chats nuevos tienen identidades distintas; una superficie única es siempre la misma")
    func identidadPorValor() {
        let chatA = IdVentanaTrabajo.nueva(.chat)
        let chatB = IdVentanaTrabajo.nueva(.chat)
        #expect(chatA != chatB)
        #expect(IdVentanaTrabajo.nueva(.galeria) == IdVentanaTrabajo(superficie: .galeria))
    }

    @Test("La sesión conserva las ventanas de trabajo abiertas tras codificar y decodificar")
    func idaYVuelta() throws {
        let chat = IdVentanaTrabajo.nueva(.chat)
        let original = EstadoRestauracion(trabajo: [chat, IdVentanaTrabajo(superficie: .comparador)])
        let datos = try #require(original.codificada())
        let restaurado = EstadoRestauracion.decodificar(datos)
        #expect(restaurado == original)
        #expect(restaurado.trabajo?.contains(chat) == true)
    }

    @Test("Al leer la sesión se descartan valores no válidos y duplicados")
    func saneado() {
        let galeria = IdVentanaTrabajo(superficie: .galeria)
        let invalida = IdVentanaTrabajo(superficie: .chat, instancia: "Con Espacios")
        let saneadas = IdVentanaTrabajo.saneadas([galeria, invalida, galeria])
        #expect(saneadas == [galeria])
    }

    @Test("Una sesión anterior sin ventanas de trabajo se lee sin perder el resto")
    func compatibilidadSinCampo() throws {
        let actual = EstadoRestauracion(seccion: "estudio", trabajo: [IdVentanaTrabajo(superficie: .galeria)])
        let datos = try #require(actual.codificada())
        var diccionario = try #require(JSONSerialization.jsonObject(with: datos) as? [String: Any])
        diccionario.removeValue(forKey: "trabajo")
        let sinCampo = try JSONSerialization.data(withJSONObject: diccionario)
        let restaurado = EstadoRestauracion.decodificar(sinCampo)
        #expect(restaurado.seccion == "estudio")
        #expect((restaurado.trabajo ?? []).isEmpty)
    }

    @Test("Registrar y cerrar una ventana actualiza la sesión persistida")
    func registrarYCerrar() throws {
        let defaults = DefaultsDePrueba.nuevo()
        let restauracion = RestauracionBrida(defaults: defaults)
        let galeria = IdVentanaTrabajo(superficie: .galeria)
        restauracion.registrarTrabajo(galeria)
        #expect(restauracion.trabajoAbierto == [galeria])
        #expect(RestauracionBrida(defaults: defaults).trabajoAbierto == [galeria])
        restauracion.cerrarTrabajo(galeria)
        #expect(RestauracionBrida(defaults: defaults).trabajoAbierto.isEmpty)
    }

    @Test("Cada ventana de Chat tiene su almacén: escribir o enviar en una no altera la otra")
    func almacenesDeChatIndependientes() async {
        let ventanaA = AlmacenChatVLM.paraVentana(
            transporte: TransporteVentanaFijo([.texto("Respuesta de A"), finVentana]),
            repositorio: RepositorioVentanaMemoria())
        let ventanaB = AlmacenChatVLM.paraVentana(
            transporte: TransporteVentanaFijo([]), repositorio: RepositorioVentanaMemoria())
        #expect(ventanaA !== ventanaB)
        ventanaA.texto = "Hola desde A"
        #expect(ventanaB.texto.isEmpty)
        ventanaA.modelo = "vlm-1"
        await ventanaA.enviar()
        #expect(ventanaA.conversaciones.count == 1)
        #expect(ventanaB.conversaciones.isEmpty)
        #expect(ventanaB.conversacionActivaID == nil)
        #expect(ventanaB.texto.isEmpty)
    }

    @Test("El historial de una ventana se refresca cuando otra crea, renombra o borra")
    func historialSeRefrescaEntreVentanas() async throws {
        let raiz = FileManager.default.temporaryDirectory
            .appendingPathComponent("ventanas-historial-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: raiz, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: raiz) }
        let ventanaA = AlmacenChatVLM.paraVentana(
            transporte: TransporteVentanaFijo([.texto("Respuesta de A"), finVentana]),
            repositorio: DirectorioConversacionesVLM(directorio: raiz))
        let ventanaB = AlmacenChatVLM.paraVentana(
            transporte: TransporteVentanaFijo([]),
            repositorio: DirectorioConversacionesVLM(directorio: raiz))
        await ventanaA.cargar()
        await ventanaB.cargar()
        #expect(ventanaB.conversaciones.isEmpty)

        ventanaA.modelo = "vlm-1"
        ventanaA.texto = "Hola desde A"
        await ventanaA.enviar()
        #expect(ventanaA.conversaciones.count == 1)
        #expect(ventanaB.conversaciones.count == 1,
                "La ventana B debe ver la conversación que creó A sin recargar a mano")

        let id = try #require(ventanaB.conversaciones.first?.id)
        ventanaB.pedirRenombrado(id)
        ventanaB.tituloEdicion = "Renombrada en B"
        ventanaB.renombrarConfirmado()
        #expect(ventanaA.conversaciones.first(where: { $0.id == id })?.titulo == "Renombrada en B",
                "La ventana A debe ver el renombrado hecho en B")

        ventanaB.conversacionParaBorrar = id
        ventanaB.borrarConfirmado()
        #expect(ventanaA.conversaciones.isEmpty, "La ventana A debe ver el borrado hecho en B")
    }

    @Test("Con un turno en curso, el historial ajeno se aplica al terminar el turno")
    func historialAplazadoDuranteTurno() async throws {
        let raiz = FileManager.default.temporaryDirectory
            .appendingPathComponent("ventanas-aplazado-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: raiz, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: raiz) }
        let bloqueante = TransporteVentanaBloqueante()
        let ventanaA = AlmacenChatVLM.paraVentana(
            transporte: TransporteVentanaFijo([.texto("Respuesta de A"), finVentana]),
            repositorio: DirectorioConversacionesVLM(directorio: raiz))
        let ventanaB = AlmacenChatVLM.paraVentana(
            transporte: bloqueante,
            repositorio: DirectorioConversacionesVLM(directorio: raiz))
        await ventanaA.cargar()
        await ventanaB.cargar()
        #expect(ventanaB.conversaciones.isEmpty)

        ventanaB.modelo = "vlm-1"
        ventanaB.texto = "Hola desde B"
        let turnoB = Task { await ventanaB.enviar() }
        await bloqueante.esperarSolicitud()
        #expect(ventanaB.estado == .enviando, "La ventana B debe estar en un turno")

        ventanaA.modelo = "vlm-1"
        ventanaA.texto = "Hola desde A"
        await ventanaA.enviar()
        let idA = try #require(ventanaA.conversaciones.first?.id)
        #expect(!ventanaB.conversaciones.contains { $0.id == idA },
                "Con un turno en curso, B no reemplaza su lista")
        #expect(ventanaB.refrescoPendienteParaPruebas,
                "El aviso ajeno debe quedar aplazado hasta el final del turno")

        bloqueante.liberarTurno()
        await turnoB.value
        #expect(ventanaB.conversaciones.contains { $0.id == idA },
                "Al terminar el turno, B relee el historial y ve la conversación de A")
        #expect(!ventanaB.refrescoPendienteParaPruebas)
    }

    @Test("Al cerrar una ventana de Chat, su almacén retira sus dos observadores: el historial y los prompts guardados")
    func observadorSeRetiraAlCerrar() {
        let centro = CentroNotificacionesEspia()
        var almacen: AlmacenChatVLM? = AlmacenChatVLM(
            transporte: TransporteVentanaFijo([]),
            repositorio: RepositorioVentanaMemoria(),
            centro: centro)
        #expect(almacen != nil)
        #expect(centro.altas == 2)

        almacen = nil
        #expect(centro.bajas == 2, "El cierre de la ventana debe retirar los observadores")
        #expect(centro.altas == centro.bajas, "No debe quedar ningún observador vivo")
    }

    @Test("Cada ventana de Chat recupera su conversación al restaurar la sesión")
    func conversacionPorVentana() throws {
        let defaults = DefaultsDePrueba.nuevo()
        let restauracion = RestauracionBrida(defaults: defaults)
        let chatA = IdVentanaTrabajo.nueva(.chat)
        let chatB = IdVentanaTrabajo.nueva(.chat)
        restauracion.registrarTrabajo(chatA)
        restauracion.registrarTrabajo(chatB)
        let conversacionA = UUID()
        let conversacionB = UUID()
        restauracion.vincularConversacion(conversacionA, de: chatA)
        restauracion.vincularConversacion(conversacionB, de: chatB)
        let restaurada = RestauracionBrida(defaults: defaults)
        #expect(restaurada.conversacionChat(de: chatA) == conversacionA)
        #expect(restaurada.conversacionChat(de: chatB) == conversacionB)
        restauracion.vincularConversacion(nil, de: chatA)
        #expect(RestauracionBrida(defaults: defaults).conversacionChat(de: chatA) == nil)
        #expect(RestauracionBrida(defaults: defaults).conversacionChat(de: chatB) == conversacionB)
    }

    @Test("Una ventana de Chat restaura su conversación al reabrir la app")
    func chatRestauraSuConversacion() async throws {
        let raiz = FileManager.default.temporaryDirectory
            .appendingPathComponent("ventanas-chat-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: raiz, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: raiz) }
        let repositorio = DirectorioConversacionesVLM(directorio: raiz)
        let creador = AlmacenChatVLM(transporte: TransporteVentanaFijo([.texto("Hola"), finVentana]),
                                     repositorio: repositorio)
        await creador.cargar()
        creador.modelo = "vlm-1"
        creador.texto = "Pregunta"
        await creador.enviar()
        let conversacion = try #require(creador.conversaciones.first)

        // Cierre: la sesión guarda la ventana de Chat y la conversación que mostraba.
        let defaults = DefaultsDePrueba.nuevo()
        let sesion = RestauracionBrida(defaults: defaults)
        let chat = IdVentanaTrabajo.nueva(.chat)
        sesion.registrarTrabajo(chat)
        sesion.vincularConversacion(conversacion.id, de: chat)

        // Reapertura: se lee la sesión y el almacén abre la conversación que quedó guardada.
        let reabierta = RestauracionBrida(defaults: defaults)
        #expect(reabierta.trabajoAbierto == [chat])
        let id = try #require(reabierta.conversacionChat(de: chat))
        #expect(id == conversacion.id)
        let restaurado = AlmacenChatVLM(transporte: TransporteVentanaFijo([]), repositorio: repositorio)
        await restaurado.cargar()
        restaurado.abrir(id)
        #expect(restaurado.conversacionActivaID == conversacion.id)
        #expect(restaurado.conversacionActiva?.mensajes.count == conversacion.mensajes.count)
    }

    @Test("Una conversación solo se conserva para una ventana de Chat abierta en la sesión")
    func conversacionHuerfanaDescartada() {
        let chat = IdVentanaTrabajo.nueva(.chat)
        let conversacion = UUID()
        let original = EstadoRestauracion(trabajo: [chat],
                                          conversacionesChat: [chat.instancia: conversacion, "cerrada": UUID()])
        let restaurado = EstadoRestauracion.decodificar(original.codificada())
        #expect(restaurado.conversacionesChat == [chat.instancia: conversacion])
    }

    @Test("Con ocho ventanas de trabajo abiertas, una novena no se registra")
    func topeDeVentanas() throws {
        let defaults = DefaultsDePrueba.nuevo()
        let restauracion = RestauracionBrida(defaults: defaults)
        let abiertas = (0..<IdVentanaTrabajo.maximo).map { _ in IdVentanaTrabajo.nueva(.chat) }
        abiertas.forEach { restauracion.registrarTrabajo($0) }
        restauracion.registrarTrabajo(IdVentanaTrabajo.nueva(.chat))
        #expect(restauracion.trabajoAbierto == abiertas)
        #expect(!restauracion.hayHuecoTrabajo)
    }

    @Test("La ventana de Chat monta su contenido inicial y crea el almacén")
    func ventanaDeChatArrancaSuAlmacen() throws {
        let defaults = DefaultsDePrueba.nuevo()
        let restauracion = RestauracionBrida(defaults: defaults)
        let chat = IdVentanaTrabajo.nueva(.chat)
        let almacen = AlmacenChatVLM(transporte: TransporteVentanaFijo([]),
                                     repositorio: RepositorioVentanaMemoria())
        let creados = ContadorDeAvisos()
        let vista = VentanaChatTrabajo(
            id: chat,
            crearAlmacen: { creados.valor += 1; return almacen },
            restauracion: restauracion,
            contenido: { _ in AnyView(Color.clear) })
        _ = try MedidorBrida.medir(vista, ancho: 600, alto: 400)
        #expect(creados.valor == 1,
                "Sin contenido inicial no se ejecuta .task y el almacén de la ventana no se crea")
    }

    @Test("El comparador de una ventana propia cabe en 980×760: se desplaza en vez de estirar la ventana")
    func comparadorCabeEnLaVentana() throws {
        let defaults = DefaultsDePrueba.nuevo()
        let almacen = ComparadorModelosAlmacen(defaults: defaults)
        for indice in 1...4 {
            almacen.añadir(ComparadorModelo(id: "modelo-\(indice)", nombre: "Modelo de prueba \(indice)", origen: .hf,
                modalidad: "texto", parametros: "30B", cuantizacion: "Q4_K_M", tamanoBytes: 18_000_000_000,
                contexto: "128.000 tokens", licencia: "apache-2.0", motorRecomendado: "MLX", motorInstalado: true,
                memoriaEstimadaGib: 20, ramTotalGib: 64, benchmarkTokS: 42, benchmarkFecha: "2026-11-30",
                veredictoGuardia: "Cabe en este Mac"))
        }
        #expect(almacen.fase == .listo)
        // Cuatro modelos con todos sus datos miden 563 pt de alto de forma natural. Con 500 pt disponibles,
        // el comparador debe desplazarse y ocupar 500 pt; si exige su altura natural, la ventana se estira.
        let tamano = try MedidorBrida.medir(
            VistaComparadorVentana().environment(EstadoSecciones(defaults: DefaultsDePrueba.nuevo())).environment(almacen),
            ancho: 980, alto: 500)
        #expect(tamano.height <= 500)
    }

    @Test("Con ocho ventanas de trabajo, la ventana muestra el aviso de tope; con siete, no")
    func avisoAlLlegarAlTope() throws {
        let defaults = DefaultsDePrueba.nuevo()
        let restauracion = RestauracionBrida(defaults: defaults)
        (0..<IdVentanaTrabajo.maximo - 1).forEach { _ in restauracion.registrarTrabajo(IdVentanaTrabajo.nueva(.chat)) }
        #expect(restauracion.avisoTopeTrabajo == nil)
        restauracion.registrarTrabajo(IdVentanaTrabajo.nueva(.chat))
        #expect(restauracion.avisoTopeTrabajo == "Máximo 8 ventanas: cierra una para abrir otra.")
    }

    @Test("La sesión guarda la Galería y la pareja A/B; ids repetidos o con control no sobreviven")
    func galeriaEnLaSesion() {
        let original = EstadoGaleriaGuardado(
            pestana: "imagen", filtroTexto: "  retrato  ", seleccion: ["a", "a", "b\u{0007}", "c"],
            elegidoId: "a", desplazamiento: "c", comparacion: ["a", "c"])
        let restaurado = EstadoRestauracion.decodificar(EstadoRestauracion(galeria: original).codificada())
        #expect(restaurado.galeria == EstadoGaleriaGuardado(
            pestana: "imagen", filtroTexto: "retrato", seleccion: ["a", "c"],
            elegidoId: "a", desplazamiento: "c", comparacion: ["a", "c"]))
        #expect(EstadoGaleriaGuardado(comparacion: ["a", "a"]).saneados().comparacion == nil)
    }

    @Test("Al restaurar la Galería, la selección y el elegido que ya no existen caen sin error")
    func galeriaRestauradaPodaAusentes() async throws {
        let datos = try Fixture.datos("generaciones_listar")
        let ejecutor = EjecutorDoble { (orden: OrdenBackend) -> EjecutorDoble.Respuesta? in
            guard orden == .generacionesListar else { return nil }
            return .success(RespuestaRunner(orden: orden, codigoSalida: 0, datos: datos))
        }
        let almacen = AlmacenGaleria(cliente: BackendCliente(ejecutor: ejecutor))
        await almacen.recargar()
        let presente = try #require(almacen.elementos.first?.jobId)
        almacen.restaurarSeleccion(EstadoGaleriaGuardado(seleccion: [presente, "ya-no-existe"], elegidoId: "ya-no-existe"))
        #expect(almacen.seleccion == Set([presente]))
        #expect(almacen.elegidoId == nil)
    }
}

nonisolated private final class RepositorioVentanaMemoria: RepositorioConversacionesVLM, @unchecked Sendable {
    private var guardadas: [ConversacionVLM] = []
    var directorioBusquedaSemantica: URL? { nil }
    func cargar() throws -> [ConversacionVLM] { guardadas }
    func guardar(_ conversacion: ConversacionVLM) throws {
        guardadas.removeAll { $0.id == conversacion.id }
        guardadas.append(conversacion)
    }
    func borrar(id: UUID) throws { guardadas.removeAll { $0.id == id } }
    func cargarCarpetas() throws -> [CarpetaConversacionesVLM] { [] }
    func guardarCarpetas(_ carpetas: [CarpetaConversacionesVLM]) throws {}
}

nonisolated private final class TransporteVentanaFijo: TransporteChat, @unchecked Sendable {
    let eventos: [EventoChatVLM]
    init(_ eventos: [EventoChatVLM]) { self.eventos = eventos }

    func responder(_ solicitud: SolicitudChatVLM) -> AsyncThrowingStream<EventoChatVLM, Error> {
        AsyncThrowingStream { continuacion in
            for evento in eventos { continuacion.yield(evento) }
            continuacion.finish()
        }
    }

    func detener() async {}
}

/// Retiene la respuesta hasta que la prueba llama a `liberarTurno`, para observar la ventana
/// receptora con un turno en curso.
nonisolated private final class TransporteVentanaBloqueante: TransporteChat, @unchecked Sendable {
    private let espera: AsyncStream<Void>
    private let continuacion: AsyncStream<Void>.Continuation
    private let peticiones: AsyncStream<Void>
    private let senalPeticion: AsyncStream<Void>.Continuation

    init() {
        let turno = AsyncStream<Void>.makeStream()
        espera = turno.stream
        continuacion = turno.continuation
        let peticion = AsyncStream<Void>.makeStream()
        peticiones = peticion.stream
        senalPeticion = peticion.continuation
    }

    /// Espera a que el turno haya llegado al transporte, sin sondear el estado.
    func esperarSolicitud() async {
        var iterador = peticiones.makeAsyncIterator()
        _ = await iterador.next()
    }

    func liberarTurno() { continuacion.yield(()) }

    func responder(_ solicitud: SolicitudChatVLM) -> AsyncThrowingStream<EventoChatVLM, Error> {
        AsyncThrowingStream { salida in
            senalPeticion.yield(())
            Task {
                var iterador = espera.makeAsyncIterator()
                _ = await iterador.next()
                salida.yield(.texto("Respuesta de B"))
                salida.yield(finVentana)
                salida.finish()
            }
        }
    }

    func detener() async {
        continuacion.finish()
        senalPeticion.finish()
    }
}

@MainActor
private final class ContadorDeAvisos {
    var valor = 0
}

/// Centro de notificaciones que cuenta altas y bajas para comprobar que el cierre de una
/// ventana retira su observador.
nonisolated private final class CentroNotificacionesEspia: NotificationCenter, @unchecked Sendable {
    private(set) var altas = 0
    private(set) var bajas = 0

    override func addObserver(forName name: NSNotification.Name?, object obj: Any?,
                              queue: OperationQueue?,
                              using block: @escaping @Sendable (Notification) -> Void) -> NSObjectProtocol {
        altas += 1
        return super.addObserver(forName: name, object: obj, queue: queue, using: block)
    }

    override func removeObserver(_ observer: Any) {
        bajas += 1
        super.removeObserver(observer)
    }
}

private let finVentana = EventoChatVLM.fin(FinRespuestaChatVLM(texto: nil, razonamiento: nil, truncado: false, modelo: nil))
