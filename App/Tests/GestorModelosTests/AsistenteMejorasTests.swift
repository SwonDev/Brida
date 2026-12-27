// portabilidad: fixture sintético — conversaciones, modelos y rutas inventados en una carpeta temporal
import AppKit
import Foundation
@testable import GestorModelos
@testable import GestorModelosCore
import SwiftUI
import Testing

/// Contesta lo que la prueba diga y cuando lo diga.
nonisolated private final class TransporteAMano: TransporteChat, @unchecked Sendable {
    private(set) var solicitudes: [SolicitudChatVLM] = []
    private(set) var flujo: AsyncThrowingStream<EventoChatVLM, Error>.Continuation?

    func responder(_ solicitud: SolicitudChatVLM) -> AsyncThrowingStream<EventoChatVLM, Error> {
        solicitudes.append(solicitud)
        return AsyncThrowingStream { self.flujo = $0 }
    }

    func detener() async {}

    func acabar(_ texto: String, truncado: Bool = false, modelo: String? = nil) {
        flujo?.yield(.fin(FinRespuestaChatVLM(texto: texto, razonamiento: nil, truncado: truncado, modelo: modelo)))
        flujo?.finish()
    }
}

private struct FalloDeDisco: Error {}

/// El disco de verdad, salvo que no deja borrar una.
nonisolated private struct RepositorioTerco: RepositorioConversacionesVLM {
    let base: DirectorioConversacionesVLM
    let intocable: UUID
    func cargar() throws -> [ConversacionVLM] { try base.cargar() }
    func guardar(_ conversacion: ConversacionVLM) throws { try base.guardar(conversacion) }
    func borrar(id: UUID) throws {
        if id == intocable { throw FalloDeDisco() }
        try base.borrar(id: id)
    }
}

@Suite("Asistente · versiones, borradores, continuar y títulos", .serialized, .estadoCompartidoEnSerie)
@MainActor
struct AsistenteMejorasTests {
    private let carpeta = FileManager.default.temporaryDirectory.appending(path: "mejoras-\(UUID().uuidString)")
    private let centro = NotificationCenter()
    private let transporte = TransporteAMano()
    private var repositorio: DirectorioConversacionesVLM { DirectorioConversacionesVLM(directorio: carpeta.appending(path: "chats")) }

    private static func mensaje(_ rol: RolConversacionVLM, _ texto: String, detenido: Bool = false, truncado: Bool = false,
                                modelo: String? = nil) -> MensajeConversacionVLM {
        MensajeConversacionVLM(rol: rol, texto: texto, truncado: truncado, detenido: detenido, modelo: modelo)
    }

    private static func conversacion(_ titulo: String = "Faro", modelo: String = "org/uno", _ mensajes: [MensajeConversacionVLM]? = nil) -> ConversacionVLM {
        ConversacionVLM(titulo: titulo, tituloManual: true, modelo: modelo,
                        mensajes: mensajes ?? [mensaje(.usuario, "¿Qué es un faro?"), mensaje(.modelo, "Una torre con luz.", modelo: modelo)])
    }

    private func almacen(_ conversaciones: [ConversacionVLM] = [], borradores: BorradoresConversacionVLM? = nil,
                         otro transporte: (any TransporteChat)? = nil, repositorio terco: (any RepositorioConversacionesVLM)? = nil,
                         titular: GeneradorTituloChat? = nil) async throws -> AlmacenChatVLM {
        for conversacion in conversaciones { try repositorio.guardar(conversacion) }
        let almacen = AlmacenChatVLM(transporte: transporte ?? self.transporte, repositorio: terco ?? repositorio, borradores: borradores,
                                     imagenesPegadas: ImagenesPegadasChat(directorio: carpeta.appending(path: "pegadas")), titular: titular,
                                     centro: centro, anunciar: { _ in })
        await almacen.cargar()
        return almacen
    }

    private func limpiar() { try? FileManager.default.removeItem(at: carpeta) }

    /// Lanza `accion`, espera a que el modelo reciba el turno, hace `durante` y espera a que acabe.
    private func turno(_ almacen: AlmacenChatVLM, _ accion: @escaping @MainActor () async -> Void, durante: () async -> Void) async {
        let antes = transporte.solicitudes.count
        let tarea = Task { await accion() }
        _ = await esperarConPlazo(cada: .milliseconds(2)) { transporte.solicitudes.count > antes }
        #expect(transporte.solicitudes.count == antes + 1)
        await durante()
        await tarea.value
    }

    // MARK: - Regenerar

    @Test("Un botón que solo es un atajo responde a sus teclas sin ocupar sitio, y desactivado no")
    func soloAtajo() async throws {
        for activo in [true, false] {
            var veces = 0
            let ventana = VentanaFoco(ZStack {
                Color.clear
                BotonSoloAtajo("Buscar") { veces += 1 }.keyboardShortcut("f", modifiers: .command).disabled(!activo)
            }, ancho: 200, alto: 100)
            try await ventana.asentar()
            let tecla = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: ventana.window.windowNumber,
                context: nil, characters: "f", charactersIgnoringModifiers: "f", isARepeat: false, keyCode: 3))
            _ = ventana.window.performKeyEquivalent(with: tecla)
            try await ventana.asentar()
            #expect(veces == (activo ? 1 : 0))
        }
    }

    @Test("Detener una regeneración sin texto deja la respuesta que había, también en el disco")
    func detenerSinTexto() async throws {
        defer { limpiar() }
        let faro = Self.conversacion()
        let almacen = try await almacen([faro])
        almacen.abrir(faro.id)
        await turno(almacen, { await almacen.regenerar() }) {
            await almacen.detener()
            transporte.flujo?.finish()
        }
        #expect(almacen.conversacionActiva?.mensajes.map(\.id) == faro.mensajes.map(\.id))
        #expect(almacen.conversacionActiva?.mensajes.last?.versiones == nil)
        #expect(try repositorio.cargar().first?.mensajes.map(\.texto) == faro.mensajes.map(\.texto))
    }

    @Test("Detenerla a medias guarda lo que llegó y la anterior, y se va de una a otra")
    func detenerConTexto() async throws {
        defer { limpiar() }
        let faro = Self.conversacion()
        let almacen = try await almacen([faro])
        almacen.abrir(faro.id)
        await turno(almacen, { await almacen.regenerar() }) {
            transporte.flujo?.yield(.texto("Un edificio que"))
            _ = await esperarConPlazo(cada: .milliseconds(2)) { !almacen.respuestaEnCurso.isEmpty }
            await almacen.detener()
            transporte.flujo?.finish()
        }
        let ultima = try #require(almacen.conversacionActiva?.mensajes.last)
        #expect(ultima.texto == "Un edificio que" && ultima.detenido && ultima.sePuedeContinuar)
        #expect(ultima.versiones?.total == 2)
        #expect(almacen.mostrarVersion(0, de: ultima.id))
        #expect(almacen.conversacionActiva?.mensajes.last?.texto == "Una torre con luz.")
        #expect(try repositorio.cargar().first?.mensajes.last?.versiones?.otras.first?.first?.texto == "Un edificio que")
    }

    @Test("Un fallo al regenerar tampoco se lleva la anterior")
    func fallarAlRegenerar() async throws {
        defer { limpiar() }
        let faro = Self.conversacion()
        let almacen = try await almacen([faro])
        almacen.abrir(faro.id)
        await turno(almacen, { await almacen.regenerar() }) { transporte.flujo?.finish(throwing: ErrorChatVLM.detalle("sin memoria")) }
        #expect(almacen.conversacionActiva?.mensajes.map(\.texto) == faro.mensajes.map(\.texto))
        #expect(try repositorio.cargar().first?.mensajes.last?.texto == "Una torre con luz.")
    }

    @Test("Regenerar y reintentar usan el modelo elegido ahora, y cada respuesta recuerda el suyo", arguments: [true, false])
    func modeloElegido(regenerar: Bool) async throws {
        defer { limpiar() }
        var faro = Self.conversacion()
        if !regenerar { faro.mensajes.removeLast() }
        let almacen = try await almacen([faro])
        almacen.abrir(faro.id)
        #expect(almacen.modelo == "org/uno")
        almacen.modelo = "org/dos"
        await turno(almacen, { regenerar ? await almacen.regenerar() : await almacen.reintentar() }) { transporte.acabar("Otra") }
        let ultima = try #require(try repositorio.cargar().first?.mensajes.last)
        #expect(ultima.texto == "Otra" && ultima.modelo == "org/dos")
        #expect(ultima.versiones?.otras.first?.first?.modelo == (regenerar ? "org/uno" : nil))
        #expect(almacen.modelo == "org/dos", "el elegido no cambia")
    }

    // MARK: - Versiones

    @Test("Editar conserva la rama anterior entera y se vuelve a ella tras recargar del disco")
    func versionesAlEditar() async throws {
        defer { limpiar() }
        let faro = Self.conversacion("Faro", [Self.mensaje(.usuario, "Uno"), Self.mensaje(.modelo, "R1"),
                                                     Self.mensaje(.usuario, "Dos"), Self.mensaje(.modelo, "R2")])
        let almacen = try await almacen([faro])
        almacen.abrir(faro.id)
        almacen.iniciarEdicion(faro.mensajes[0].id)
        almacen.texto = "Uno, mejor"
        await turno(almacen, { await almacen.enviar() }) { transporte.acabar("R1 nueva") }
        #expect(almacen.conversacionActiva?.mensajes.map(\.texto) == ["Uno, mejor", "R1 nueva"])

        let otro = try await self.almacen()
        otro.abrir(faro.id)
        let primero = try #require(otro.conversacionActiva?.mensajes.first)
        #expect(primero.versiones?.total == 2 && primero.versiones?.actual == 1)
        #expect(otro.mostrarVersion(0, de: primero.id))
        #expect(otro.conversacionActiva?.mensajes.map(\.texto) == ["Uno", "R1", "Dos", "R2"])
        let vuelta = try #require(otro.conversacionActiva?.mensajes.first)
        #expect(otro.mostrarVersion(1, de: vuelta.id))
        #expect(otro.conversacionActiva?.mensajes.map(\.texto) == ["Uno, mejor", "R1 nueva"])
    }

    @Test("Tres versiones se recorren sin cambiar de orden ni perder ninguna")
    func tresVersiones() throws {
        var conversacion = Self.conversacion()
        for texto in ["B", "C"] {
            let anterior = conversacion.mensajes[1...]
            conversacion.mensajes = [conversacion.mensajes[0], ConversacionVLM.conVersion(Self.mensaje(.modelo, texto), detrasDe: anterior)]
        }
        var vistos: [String] = []
        for indice in [0, 1, 2, 0, 2, 1] {
            let id = try #require(conversacion.mensajes.last?.id)
            _ = conversacion.mostrarVersion(indice, de: id)
            #expect(conversacion.mensajes[1].versiones?.total == 3 && conversacion.mensajes[1].versiones?.actual == indice)
            vistos.append(conversacion.mensajes[1].texto)
        }
        #expect(vistos == ["Una torre con luz.", "B", "C", "Una torre con luz.", "C", "B"])
        let ultima = conversacion.mensajes[1].id
        let noExiste = conversacion.mostrarVersion(3, de: ultima)
        #expect(!noExiste)
        #expect(TextosZona02a.t("chat.version.cuenta", "2", "3") == "2/3")
    }

    @Test("Un archivo de antes, sin modelo ni versiones, se lee; y unas versiones estropeadas no se llevan el mensaje")
    func archivosAnteriores() throws {
        let mensaje = Self.mensaje(.modelo, "Hola", modelo: "org/uno")
        var campos = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(mensaje)) as? [String: Any])
        campos["modelo"] = nil
        let antiguo = try JSONDecoder().decode(MensajeConversacionVLM.self, from: JSONSerialization.data(withJSONObject: campos))
        #expect(antiguo.texto == "Hola" && antiguo.modelo == nil && antiguo.versiones == nil)
        campos["versiones"] = ["otras": [[]], "actual": 7]
        let roto = try JSONDecoder().decode(MensajeConversacionVLM.self, from: JSONSerialization.data(withJSONObject: campos))
        #expect(roto.texto == "Hola" && roto.versiones == nil)
    }

    // MARK: - Continuar

    @Test("Continúa la respuesta cortada por el límite y la detenida, y no la que acabó")
    func continuar() async throws {
        defer { limpiar() }
        let acabada = Self.conversacion()
        let detenida = Self.conversacion("Corte", [Self.mensaje(.usuario, "Cuenta"), Self.mensaje(.modelo, "Érase", detenido: true)])
        let almacen = try await almacen([acabada, detenida])
        almacen.abrir(acabada.id)
        await almacen.continuarRespuesta()
        #expect(transporte.solicitudes.isEmpty)
        almacen.abrir(detenida.id)
        await turno(almacen, { await almacen.continuarRespuesta() }) { transporte.acabar(" una vez", truncado: true) }
        let mensajes = try #require(almacen.conversacionActiva?.mensajes)
        #expect(mensajes.filter(\.visibleEnChat).map(\.texto) == ["Cuenta", "Érase", " una vez"])
        #expect(mensajes.last?.sePuedeContinuar == true)
    }

    // MARK: - Borradores

    @Test("Cada conversación y la nueva guardan lo suyo sin enviar, también al volver a abrir Brida")
    func borradoresPorConversacion() async throws {
        defer { limpiar() }
        let archivo = carpeta.appending(path: "borradores.json")
        let a = Self.conversacion("A"), b = Self.conversacion("B")
        let borradores = BorradoresConversacionVLM(modoSeguro: { false }, archivo: { archivo })
        let almacen = try await almacen([a, b], borradores: borradores)
        almacen.texto = "para la nueva"
        almacen.abrir(a.id)
        #expect(almacen.texto.isEmpty)
        almacen.texto = "para A"
        almacen.agregarDocumentos([AdjuntoDocumentoConversacionVLM(nombre: "notas.txt", tipo: .texto, contenido: "x")])
        almacen.abrir(b.id)
        #expect(almacen.texto.isEmpty && almacen.documentosAdjuntos.isEmpty)
        almacen.abrir(a.id)
        #expect(almacen.texto == "para A" && almacen.documentosAdjuntos.map(\.nombre) == ["notas.txt"])
        #expect(almacen.tieneBorrador(a.id) && !almacen.tieneBorrador(b.id))
        borradores.escribir()
        #expect(try FileManager.default.attributesOfItem(atPath: archivo.path)[.posixPermissions] as? Int == 0o600)

        let otro = try await self.almacen(borradores: BorradoresConversacionVLM(modoSeguro: { false }, archivo: { archivo }))
        otro.retomarBorrador()
        #expect(otro.conversacionActivaID == a.id && otro.texto == "para A")
        otro.nuevaConversacion()
        #expect(otro.texto == "para la nueva")
        // El borrador único de antes se suma, no pisa.
        otro.adoptarBorrador("el de antes")
        #expect(otro.texto == "para la nueva\n\nel de antes")
        await turno(otro, { otro.modelo = "org/uno"; await otro.enviar() }) { transporte.acabar("Vale") }
        #expect(otro.texto.isEmpty)
        otro.nuevaConversacion()
        #expect(otro.texto.isEmpty, "lo enviado deja de ser borrador")
    }

    // MARK: - Teclado, textos largos y pegar

    @Test("Mayúsculas u opción con Retorno saltan de línea; solo Retorno envía")
    func retorno() {
        let salta = CampoTextoNativoBrida.Coordinador.saltaDeLinea
        #expect(salta(.shift) && salta(.option) && salta([.shift, .option]))
        #expect(!salta([]) && !salta(.command))
    }

    @Test("Un texto de más de 8.000 letras se envía como adjunto, y el tope sigue a la ventana del modelo")
    func textoLargo() async throws {
        defer { limpiar() }
        let almacen = try await almacen()
        almacen.modelo = "org/uno"
        let largo = String(repeating: "palabra ", count: 1_200)
        almacen.texto = largo
        await turno(almacen, { await almacen.enviar() }) { transporte.acabar("Leído") }
        let pregunta = try #require(almacen.conversacionActiva?.mensajes.first)
        #expect(pregunta.documentos.count == 1 && pregunta.texto.count < 8_000)
        #expect(pregunta.documentos.first?.contenido.trimmingCharacters(in: .whitespaces) == largo.trimmingCharacters(in: .whitespaces))
        #expect(LimitesTextoChatVLM.porAdjunto(contexto: nil) == LimitesTextoChatVLM.sinContexto)
        #expect(LimitesTextoChatVLM.porAdjunto(contexto: 32_000) == 48_000)
        #expect(LimitesTextoChatVLM.porAdjunto(contexto: .max) == LimitesTextoChatVLM.maximo)
        #expect(LimitesTextoChatVLM.porAdjunto(contexto: 512) == LimitesTextoChatVLM.enMensaje)
    }

    @Test("Una imagen pegada queda en una carpeta privada y se borra cuando su conversación ya no se puede recuperar")
    func imagenPegada() async throws {
        defer { limpiar() }
        let almacen = try await almacen()
        almacen.modelo = "org/uno"
        let mapa = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8, bitsPerSample: 8, samplesPerPixel: 4,
                                                 hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        #expect(await almacen.admitirPegado(.imagen(try #require(mapa.tiffRepresentation))) == nil)
        let ruta = try #require(almacen.adjuntos.first?.ruta), gestor = FileManager.default
        #expect(try gestor.attributesOfItem(atPath: ruta)[.posixPermissions] as? Int == 0o600)
        #expect(try gestor.attributesOfItem(atPath: (ruta as NSString).deletingLastPathComponent)[.posixPermissions] as? Int == 0o700)
        #expect(await almacen.admitirPegado(.imagen(Data("no es una imagen".utf8))) != nil)

        almacen.texto = "Mira"
        await turno(almacen, { await almacen.enviar() }) { transporte.acabar("Un cuadro") }
        almacen.conversacionParaBorrar = almacen.conversacionActivaID
        almacen.borrarConfirmado()
        #expect(gestor.fileExists(atPath: ruta), "aún se puede recuperar")
        almacen.olvidarBorradas()
        #expect(!gestor.fileExists(atPath: ruta))
    }

    // MARK: - Títulos

    @Test("Tras la primera respuesta pone un título corto; el escrito a mano, el que falla y el que es un párrafo no cambian nada",
          arguments: ["corto", "a mano", "falla", "parrafo"])
    func titulos(caso: String) async throws {
        defer { limpiar() }
        var peticiones: [PeticionTituloChat] = []
        let almacen = try await almacen(titular: { peticion in
            peticiones.append(peticion)
            if caso == "falla" { throw FalloDeDisco() }
            return caso == "parrafo" ? String(repeating: "largo ", count: 40) : "<think>a ver</think>\nTítulo: «Qué es un faro»."
        })
        almacen.presencia.aparece(UUID())
        almacen.modelo = "org/uno"
        almacen.texto = "Explícame qué es un faro y para qué sirve"
        await turno(almacen, { await almacen.enviar() }) {
            if caso == "a mano" {
                almacen.pedirRenombrado(almacen.conversacionActivaID ?? UUID())
                almacen.tituloEdicion = "El mío"
                almacen.renombrarConfirmado()
            }
            transporte.acabar("Una torre con luz")
        }
        if caso == "corto" {
            _ = await esperarConPlazo(cada: .milliseconds(5)) { almacen.conversacionActiva?.titulo == "Qué es un faro" }
            #expect(almacen.conversacionActiva?.tituloManual == false)
        } else {
            for _ in 0..<20 { await Task.yield() }
        }
        #expect(almacen.conversacionActiva?.titulo == (caso == "corto" ? "Qué es un faro" : caso == "a mano" ? "El mío" : "Explícame qué es un faro y para qué sirve"))
        #expect(peticiones.count == (caso == "a mano" ? 0 : 1))
        #expect(peticiones.allSatisfy { $0.modelo == "org/uno" })
    }

    // MARK: - Contexto

    @Test("Avisa cuando la conversación ya no cabe entera, y deja de avisar en otra")
    func contextoLleno() async throws {
        defer { limpiar() }
        let larga = Self.conversacion("Larga", (0..<44).map { Self.mensaje($0.isMultiple(of: 2) ? .usuario : .modelo, "m\($0)") })
        let corta = Self.conversacion("Corta")
        let almacen = try await almacen([larga, corta])
        almacen.abrir(larga.id)
        #expect(almacen.contextoLleno)
        almacen.abrir(corta.id)
        #expect(!almacen.contextoLleno)
    }

    // MARK: - Borrar

    @Test("La que se borra en una ventana no vuelve aunque otra la esté contestando")
    func borradaEnOtraVentana() async throws {
        defer { limpiar() }
        let faro = Self.conversacion()
        let una = try await almacen([faro]), otra = try await almacen()
        otra.abrir(faro.id)
        await turno(otra, { await otra.regenerar() }) {
            una.conversacionParaBorrar = faro.id
            una.borrarConfirmado()
            transporte.acabar("Tarde")
        }
        #expect(try repositorio.cargar().isEmpty)
        #expect(una.conversaciones.isEmpty && otra.conversaciones.isEmpty)
        // Y recuperarla la devuelve a las dos.
        una.recuperarBorradas()
        #expect(try repositorio.cargar().map(\.id) == [faro.id])
        #expect(otra.conversaciones.map(\.id) == [faro.id])
    }

    @Test("Si falla borrar una de varias dice cuántas, y recuperar la abierta devuelve su borrador")
    func borradoAMedias() async throws {
        defer { limpiar() }
        let a = Self.conversacion("A"), b = Self.conversacion("B"), c = Self.conversacion("C")
        for conversacion in [a, b, c] { try repositorio.guardar(conversacion) }
        let almacen = try await almacen(repositorio: RepositorioTerco(base: repositorio, intocable: b.id))
        almacen.abrir(a.id)
        almacen.texto = "a medio escribir"
        almacen.conversacionesParaBorrar = [a.id, b.id, c.id]
        almacen.borrarVariasConfirmado()
        #expect(almacen.conversaciones.map(\.id) == [b.id])
        let aviso = try #require(almacen.mensajeHistorial)
        #expect(aviso.contains("1") && aviso.contains("3"), "\(aviso)")
        #expect(almacen.texto.isEmpty)
        almacen.recuperarBorradas()
        #expect(almacen.conversacionActivaID == a.id && almacen.texto == "a medio escribir")
    }

    // MARK: - Hilo

    @Test("El hilo deja de bajar cuando la persona sube, no cuando la respuesta crece")
    func seguirElHilo() {
        func medida(_ bajado: CGFloat, _ contenido: CGFloat) -> PlegadoCabecera.Medida {
            PlegadoCabecera.Medida(bajado: bajado, contenido: contenido, visible: 500)
        }
        #expect(SeguimientoHilo.siguiente(true, de: medida(500, 1_000), a: medida(500, 1_300), aMano: false))
        #expect(!SeguimientoHilo.siguiente(true, de: medida(500, 1_000), a: medida(300, 1_000), aMano: true))
        #expect(!SeguimientoHilo.siguiente(false, de: medida(300, 1_000), a: medida(300, 1_300), aMano: false))
        #expect(SeguimientoHilo.siguiente(false, de: medida(300, 1_000), a: medida(490, 1_000), aMano: true))
    }

    @Test("Buscar en el hilo no distingue tildes ni mayúsculas y no enseña lo interno")
    func buscarEnElHilo() {
        let mensajes = [Self.mensaje(.usuario, "¿Dónde está el FARO?"), Self.mensaje(.modelo, "En la península"),
                        MensajeConversacionVLM(rol: .usuario, texto: "faro interno", interno: true)]
        #expect(BusquedaHiloChatVLM.hallados("faro", en: mensajes) == [mensajes[0].id])
        #expect(BusquedaHiloChatVLM.hallados("PENINSULA", en: mensajes) == [mensajes[1].id])
        #expect(BusquedaHiloChatVLM.hallados("  ", en: mensajes).isEmpty)
    }

    @Test("Los recientes son los ocho últimos, y el buscador de Brida abre por título")
    func recientesYPaleta() {
        let todas = (0..<11).map { ConversacionVLM(titulo: "Charla \($0)", creada: .now, actualizada: Date(timeIntervalSince1970: Double($0)), modelo: "m") }
        #expect(MenuRecientesVLM.recientes(todas).map(\.titulo) == (3...10).reversed().map { "Charla \($0)" })
        #expect(CatalogoPaleta.conversaciones(todas).first?.destino == .accion(.conversacion(todas[0].id)))
    }

    // MARK: - Dos ventanas

    @Test("Mientras una ventana responde, la otra no envía, ni edita, ni cambia de versión, y luego sigue sobre lo último")
    func dosVentanasUnaResponde() async throws {
        defer { limpiar() }
        var faro = Self.conversacion()
        faro.mensajes[1] = ConversacionVLM.conVersion(faro.mensajes[1], detrasDe: [Self.mensaje(.modelo, "Un edificio.")][...])
        let borradores = BorradoresConversacionVLM(modoSeguro: { false })
        let una = try await almacen([faro], borradores: borradores), otra = try await almacen(borradores: borradores)
        una.abrir(faro.id)
        otra.abrir(faro.id)
        una.texto = "¿Y el más alto?"
        await turno(una, { await una.enviar() }) {
            #expect(otra.respondeOtraVentana && !una.respondeOtraVentana)
            otra.texto = "Desde la otra"
            await otra.enviar()
            otra.iniciarEdicion(faro.mensajes[0].id)
            #expect(otra.mensajeEnEdicion == nil && otra.texto == "Desde la otra")
            #expect(!otra.mostrarVersion(0, de: faro.mensajes[1].id))
            await otra.regenerar()
            #expect(transporte.solicitudes.count == 1)
            // Cambiar aquí lo que no es el hilo no devuelve al disco la copia de antes.
            otra.alternarFijacion(faro.id)
            #expect(try! repositorio.cargar().first?.mensajes.count == 3)
            transporte.acabar("El de Yeda.")
        }
        #expect(!otra.respondeOtraVentana && otra.conversacionActiva?.mensajes.count == 4)
        await turno(otra, { await otra.enviar() }) { transporte.acabar("Dime.") }
        let final = try #require(try repositorio.cargar().first)
        #expect(final.mensajes.map(\.texto).suffix(4) == ["¿Y el más alto?", "El de Yeda.", "Desde la otra", "Dime."])
        #expect(final.fijada && una.conversacionActiva?.mensajes.count == 6)
    }

    @Test("Responder en dos conversaciones a la vez no pierde nada, y un cambio de la otra ventana no se pisa")
    func dosVentanasDosConversaciones() async throws {
        defer { limpiar() }
        let faro = Self.conversacion(), puerto = Self.conversacion("Puerto")
        let una = try await almacen([faro, puerto]), segundo = TransporteAMano()
        let otra = try await almacen(otro: segundo)
        una.abrir(faro.id)
        otra.abrir(puerto.id)
        una.texto = "Uno"
        otra.texto = "Dos"
        await turno(una, { await una.enviar() }) {
            #expect(!otra.respondeOtraVentana)
            let tarea = Task { await otra.enviar() }
            _ = await esperarConPlazo(cada: .milliseconds(2)) { !segundo.solicitudes.isEmpty }
            // Ocupada con lo suyo, conoce lo que la otra acaba de guardar.
            #expect(una.conversaciones.first { $0.id == puerto.id }?.mensajes.last?.texto == "Dos")
            una.alternarFijacion(puerto.id)
            #expect(try! repositorio.cargar().first { $0.id == puerto.id }?.mensajes.last?.texto == "Dos")
            segundo.acabar("Respuesta dos")
            await tarea.value
            transporte.acabar("Respuesta uno")
        }
        let disco = try repositorio.cargar()
        #expect(disco.first { $0.id == faro.id }?.mensajes.last?.texto == "Respuesta uno")
        #expect(disco.first { $0.id == puerto.id }?.mensajes.last?.texto == "Respuesta dos")
    }

    @Test("Cada ventana tiene su borrador: escribir, salir o enviar en una no toca el de la otra")
    func dosVentanasDosBorradores() async throws {
        defer { limpiar() }
        let faro = Self.conversacion(), puerto = Self.conversacion("Puerto")
        let archivo = carpeta.appending(path: "borradores.json")
        let borradores = BorradoresConversacionVLM(modoSeguro: { false }, archivo: { archivo })
        let una = try await almacen([faro, puerto], borradores: borradores), otra = try await almacen(borradores: borradores)
        una.abrir(faro.id)
        otra.abrir(faro.id)
        una.texto = "De la primera"
        otra.texto = "De la segunda"
        una.abrir(puerto.id)
        #expect(una.texto.isEmpty && otra.texto == "De la segunda")
        una.abrir(faro.id)
        #expect(una.texto == "De la primera")
        await turno(una, { await una.enviar() }) { transporte.acabar("Vale.") }
        #expect(una.texto.isEmpty && otra.texto == "De la segunda")
        #expect(una.tieneBorrador(faro.id))
        otra.nuevaConversacion()
        una.abrir(puerto.id)
        una.abrir(faro.id)
        #expect(una.texto == "De la segunda")
    }

    @Test("Abrir otra ventana no estropea Recuperar, ni lo de una conversación dañada que se apartó")
    func otraVentanaYRecuperar() async throws {
        defer { limpiar() }
        let pegadas = carpeta.appending(path: "pegadas")
        try FileManager.default.createDirectory(at: pegadas, withIntermediateDirectories: true)
        func pegar(_ nombre: String) throws -> URL {
            let imagen = pegadas.appending(path: nombre)
            try Data([1]).write(to: imagen)
            try FileManager.default.setAttributes([.modificationDate: Date.now.addingTimeInterval(-200_000)], ofItemAtPath: imagen.path)
            return imagen
        }
        let imagen = try pegar("uno.png"), suelta = try pegar("nadie.png")
        var faro = Self.conversacion()
        faro.mensajes[0].imagenes = [ReferenciaImagenConversacionVLM(ruta: imagen.path, nombre: "uno.png", mime: "image/png")]
        let borradores = BorradoresConversacionVLM(modoSeguro: { false })
        let una = try await almacen([faro], borradores: borradores)
        una.abrir(faro.id)
        una.texto = "Sin enviar"
        una.conversacionParaBorrar = faro.id
        una.borrarConfirmado()
        _ = try await almacen(borradores: borradores)
        #expect(FileManager.default.fileExists(atPath: imagen.path) && !FileManager.default.fileExists(atPath: suelta.path))
        una.recuperarBorradas()
        una.abrir(faro.id)
        #expect(una.texto == "Sin enviar")

        // Apartada por dañada: su imagen y su borrador esperan.
        let chats = repositorio.directorio
        let archivo = try #require(try FileManager.default.contentsOfDirectory(at: chats, includingPropertiesForKeys: nil)
            .first { $0.lastPathComponent.lowercased() == "\(faro.id.uuidString.lowercased()).json" })
        try Data("{".utf8).write(to: archivo)
        let tras = try await almacen(borradores: borradores)
        #expect(!tras.conversaciones.contains { $0.id == faro.id })
        #expect(FileManager.default.fileExists(atPath: imagen.path) && tras.tieneBorrador(faro.id))
    }

    // MARK: - Lo que no se pierde

    @Test("Un mensaje larguísimo viaja en el archivo exportado; un documento adjunto, no")
    func exportarMensajeLargo() async throws {
        defer { limpiar() }
        let faro = Self.conversacion(), largo = String(repeating: "faro ", count: 2_000) + "fin"
        let almacen = try await almacen([faro])
        almacen.abrir(faro.id)
        almacen.documentosAdjuntos = [AdjuntoDocumentoConversacionVLM(nombre: "nota.txt", tipo: .texto, contenido: "privado")]
        almacen.texto = largo
        await turno(almacen, { await almacen.enviar() }) { transporte.acabar("Leído.") }
        let datos = try ExportadorHistorialChatVLM.json(conversaciones: [try #require(almacen.conversacionActiva)])
        #expect(!String(decoding: datos, as: UTF8.self).contains("privado"))
        let vuelta = try #require(ExportadorHistorialChatVLM.conversacionesImportadas(
            desde: ExportadorHistorialChatVLM.decodificar(datos), carpetaID: nil).first)
        #expect(vuelta.mensajes[2].documentos.map(\.contenido) == [largo] && vuelta.mensajes[2].documentos.first?.esMensaje == true)
        // Lo guardado antes de la marca se sigue abriendo.
        let viejo = #"{"id":"00000000-0000-4000-8000-000000000001","nombre":"a.txt","tipo":"texto","contenido":"b"}"#
        #expect(try JSONDecoder().decode(AdjuntoDocumentoConversacionVLM.self, from: Data(viejo.utf8)).esMensaje == nil)
    }

    @Test("Las imágenes pegadas van en la copia y vuelven en otro Mac; la que no cabe se cuenta")
    func imagenesEnLaCopia() async throws {
        defer { limpiar() }
        let mapa = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4, bitsPerSample: 8, samplesPerPixel: 4,
                                                 hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let png = try #require(mapa.representation(using: .png, properties: [:]))
        let origen = RepositorioRespaldoBrida(directorioBase: carpeta.appending(path: "a"))
        let destino = RepositorioRespaldoBrida(directorioBase: carpeta.appending(path: "b"))
        let archivo = try ImagenesPegadasChat(directorio: origen.directorioBase.appending(path: "imagenes-pegadas")).guardar(png, nombre: "Imagen")
        let guardados = try Data(contentsOf: archivo)
        var faro = Self.conversacion()
        faro.mensajes[0].imagenes = [ReferenciaImagenConversacionVLM(ruta: archivo.path, nombre: "../../fuera.png", mime: "image/png"),
                                     ReferenciaImagenConversacionVLM(ruta: "/tmp/mia.png", nombre: "mia.png", mime: "image/png")]
        let (imagenes, fuera) = await origen.imagenesPegadas(de: [faro])
        #expect(imagenes.map(\.datos) == [guardados] && fuera == 0)
        #expect(await origen.imagenesPegadas(de: [faro], tope: 10).fuera == 1)

        var documento = DocumentoBrida(version: DocumentoBrida.versionConImagenes, conversaciones: [RepositorioRespaldoBrida.paraCopia(faro)],
                                       carpetasConversaciones: [])
        documento.imagenesConversaciones = imagenes
        documento.imagenesFuera = 2
        let paquete = try ExportadorBrida.construirPaquete(desde: documento, seleccion: [.conversaciones], consentimientoCuentas: false)
        #expect(AlmacenImportacion.avisosDeCopia(paquete, elegidas: [.conversaciones]).contains("2"))
        let leida = try ExportadorBrida.importar(paquete.codificada()).get()
        try destino.restaurarConversaciones(leida.conversaciones ?? [], modo: .fusionar, imagenes: leida.imagenesConversaciones ?? [])
        let vuelta = try #require(destino.leerConversacionesOriginales().first)
        let ruta = vuelta.mensajes[0].imagenes[0].ruta
        #expect(try Data(contentsOf: URL(fileURLWithPath: ruta)) == guardados)
        #expect(ImagenesPegadasChat(directorio: destino.directorioBase.appending(path: "imagenes-pegadas")).esSuya(ruta))
        #expect(vuelta.mensajes[0].imagenes[1].ruta.isEmpty)
        // Sin elegir los chats, tampoco van sus imágenes. Y lo que no es una imagen no entra.
        #expect(try ExportadorBrida.construirPaquete(desde: documento, seleccion: [.favoritos], consentimientoCuentas: false).imagenesConversaciones == nil)
        #expect(throws: ErrorImagenPegada.noEsImagen) { try ImagenesPegadasChat(directorio: carpeta).restaurar(Data("#!/bin/sh".utf8), nombre: "x") }
    }

    @Test("Cambiar de conversación a media edición guarda lo editado, y al volver se sigue editando")
    func edicionAMedias() async throws {
        defer { limpiar() }
        let faro = Self.conversacion(), puerto = Self.conversacion("Puerto")
        let archivo = carpeta.appending(path: "borradores.json")
        let almacen = try await almacen([faro, puerto], borradores: BorradoresConversacionVLM(modoSeguro: { false }, archivo: { archivo }))
        almacen.abrir(faro.id)
        almacen.texto = "Lo de antes"
        almacen.iniciarEdicion(faro.mensajes[0].id)
        almacen.texto = "¿Qué es un faro antiguo?"
        almacen.abrir(puerto.id)
        #expect(almacen.texto.isEmpty && almacen.mensajeEnEdicion == nil && almacen.tieneBorrador(faro.id))
        almacen.abrir(faro.id)
        #expect(almacen.mensajeEnEdicion == faro.mensajes[0].id && almacen.texto == "¿Qué es un faro antiguo?")
        almacen.cancelarEdicion()
        #expect(almacen.texto == "Lo de antes" && almacen.mensajeEnEdicion == nil)
        // Mirar un mensaje sin tocarlo no deja nada que guardar.
        almacen.texto = ""
        almacen.iniciarEdicion(faro.mensajes[0].id)
        almacen.abrir(puerto.id)
        #expect(!almacen.tieneBorrador(faro.id))
    }

    @Test("Borrada desde el chat, se recupera en el propio chat hasta que se envía otro mensaje")
    func recuperarEnElChat() async throws {
        defer { limpiar() }
        let faro = Self.conversacion(), puerto = Self.conversacion("Puerto")
        let almacen = try await almacen([faro, puerto])
        almacen.abrir(faro.id)
        almacen.conversacionParaBorrar = faro.id
        almacen.borrarConfirmado()
        let arbol = ArbolAccesible(VistaChatVLM(almacen: almacen).environment(SuperposicionesBrida()), ancho: 900, alto: 700)
        defer { arbol.cerrar() }
        ArbolAccesible.pulsar(try await arbol.nodo(TextosZona02a.t("chat.borradas.recuperar")))
        #expect(almacen.conversaciones.contains { $0.id == faro.id } && almacen.borradasHacePoco.isEmpty)
        almacen.conversacionParaBorrar = faro.id
        almacen.borrarConfirmado()
        almacen.abrir(puerto.id)
        #expect(almacen.borradasHacePoco.count == 1)
        almacen.texto = "Sigo"
        await turno(almacen, { await almacen.enviar() }) { transporte.acabar("Vale.") }
        #expect(almacen.borradasHacePoco.isEmpty)
    }

    @Test("La respuesta es de quien la escribió, aunque a media respuesta se elija otro modelo")
    func modeloDelTurno() async throws {
        defer { limpiar() }
        let faro = Self.conversacion()
        let almacen = try await almacen([faro])
        almacen.abrir(faro.id)
        almacen.texto = "Otra"
        await turno(almacen, { await almacen.enviar() }) {
            transporte.flujo?.yield(.texto("A medias"))
            _ = await esperarConPlazo(cada: .milliseconds(2)) { !almacen.respuestaEnCurso.isEmpty }
            almacen.modelo = "org/dos"
            await almacen.detener()
            transporte.flujo?.finish()
        }
        #expect(almacen.conversacionActiva?.mensajes.last?.modelo == "org/uno")
    }

    @Test("Al cambiar de versión el teclado sigue en las flechas, y al cerrar la búsqueda vuelve al cuadro")
    func elTecladoNoSePierde() async throws {
        defer { limpiar() }
        _ = NSApplication.shared
        ClienteAccesibilidadPrueba.declarar(true)
        defer { ClienteAccesibilidadPrueba.declarar(false) }
        let previos = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        UserDefaults.standard.setVolatileDomain(previos.merging(["AppleKeyboardUIMode": 2]) { $1 }, forName: UserDefaults.argumentDomain)
        defer { UserDefaults.standard.setVolatileDomain(previos, forName: UserDefaults.argumentDomain) }
        var faro = Self.conversacion()
        faro.mensajes[1] = ConversacionVLM.conVersion(faro.mensajes[1], detrasDe: [Self.mensaje(.modelo, "Un edificio.")][...])
        let almacen = try await almacen([faro]), interfaz = InterfazChatVLM()
        almacen.abrir(faro.id)
        let ventana = VentanaArmazon(contentRect: NSRect(x: -30_000, y: -30_000, width: 900, height: 700), styleMask: [.borderless],
                                     backing: .buffered, defer: false)
        ventana.isReleasedWhenClosed = false
        let raiz = NSHostingView(rootView: VistaChatVLM(almacen: almacen, interfaz: interfaz).environment(SuperposicionesBrida()))
        ventana.contentView = raiz
        ventana.orderBack(nil)
        defer { ventana.close() }

        /// Las paradas de Tab del tamaño de una flecha, de izquierda a derecha y dentro del hilo.
        func flechas() -> [NSView] {
            raiz.layoutSubtreeIfNeeded()
            ventana.recalculateKeyViewLoop()
            var salida: [NSView] = [], vistas: Set<ObjectIdentifier> = [], cursor = raiz.nextKeyView
            while let vista = cursor, vistas.insert(ObjectIdentifier(vista)).inserted {
                if vista.acceptsFirstResponder, abs(vista.bounds.width - Estilo.altoControl) < 1, abs(vista.bounds.height - Estilo.altoControl) < 1 {
                    salida.append(vista)
                }
                cursor = vista.nextKeyView
            }
            return salida.sorted { $0.convert($0.bounds, to: raiz).minX < $1.convert($1.bounds, to: raiz).minX }
        }
        // SwiftUI deja de primer respondedor a la vista entera cuando el foco lo mueve el código: quién lo tiene lo dice la accesibilidad.
        func enfocada() -> String? {
            (raiz.accessibilityFocusedUIElement as? NSObject).flatMap { FichaOffscreenCapturasTests.textoAccesible($0, "accessibilityLabel") }
        }
        func version() -> Int? { almacen.conversacionActiva?.mensajes.last?.versiones?.actual }
        #expect(version() == 1)
        _ = await esperarConPlazo(cada: .milliseconds(20)) { !flechas().isEmpty }
        // El cuadro toma el foco al aparecer: hasta entonces se lo quitaría a la flecha.
        _ = await esperarConPlazo(cada: .milliseconds(20), plazo: .seconds(5)) { ventana.firstResponder is NSText }
        ventana.makeFirstResponder(try #require(flechas().first))
        try await Task.sleep(for: .milliseconds(100))
        // De la 2 a la 1 y de vuelta: el foco pasa a la flecha que aún lleva a algún sitio. La barra espaciadora no llega a una ventana de prueba.
        for (clave, esperada) in [("chat.version.anterior", 0), ("chat.version.siguiente", 1)] {
            let flecha = try #require(FichaOffscreenCapturasTests.descendientes(raiz).first {
                FichaOffscreenCapturasTests.textoAccesible($0, "accessibilityLabel") == TextosZona02a.t(clave) })
            ArbolAccesible.pulsar(flecha)
            #expect(version() == esperada)
            let sigue = await esperarConPlazo(cada: .milliseconds(20), plazo: .seconds(20)) {
                enfocada() == TextosZona02a.t(esperada == 0 ? "chat.version.siguiente" : "chat.version.anterior")
            }
            #expect(sigue, "El foco no está en la flecha que queda, sino en \(String(describing: enfocada()))")
        }

        interfaz.buscarEnHilo()
        _ = await esperarConPlazo(cada: .milliseconds(20), plazo: .seconds(5)) { ventana.firstResponder is NSText }
        (ventana.firstResponder as? NSTextView)?.insertText("faro", replacementRange: NSRange(location: NSNotFound, length: 0))
        _ = await esperarConPlazo(cada: .milliseconds(20), plazo: .seconds(5)) { interfaz.consultaHilo == "faro" }
        #expect(interfaz.consultaHilo == "faro" && almacen.texto.isEmpty)
        interfaz.dejarDeBuscarEnHilo()
        let vuelve = await esperarConPlazo(cada: .milliseconds(20), plazo: .seconds(5)) {
            (ventana.firstResponder as? NSTextView)?.insertText("h", replacementRange: NSRange(location: NSNotFound, length: 0))
            return !almacen.texto.isEmpty
        }
        #expect(vuelve)
    }

    @Test("Una imagen copiada con su dirección se pega como imagen; con texto de verdad, manda el texto")
    func pegarConDireccion() {
        let portapapeles = NSPasteboard(name: .init("brida-pruebas-\(UUID().uuidString)"))
        defer { portapapeles.releaseGlobally() }
        func leer(_ texto: String) -> PegadoChatVLM? {
            portapapeles.clearContents()
            portapapeles.setData(Data([1, 2]), forType: .png)
            portapapeles.setString(texto, forType: .string)
            return PegadoChatVLM.leer(portapapeles)
        }
        #expect(leer("https://ejemplo.com/faro.png") == .imagen(Data([1, 2])))
        #expect(leer("Mira https://ejemplo.com") == nil)
    }

    @Test("Un enlace a algo guardado de X da su ficha; si no está, nada")
    func enlaceGuardadoDeX() async throws {
        defer { limpiar() }
        let archivo = carpeta.appending(path: "x.json")
        let publicacion = PublicacionX(usuario: "faro", identificador: "1234567890", urlCanonica: "https://x.com/faro/status/1234567890",
                                       texto: "Un faro", fecha: nil, medios: [], enlaces: [], cita: nil)
        let elemento = ElementoX(id: UUID(), clave: publicacion.urlCanonica, coleccion: ColeccionX.porOmision, raiz: publicacion, respuestas: [],
                                 procedencia: ProcedenciaX(origen: .enlaceCopiado, capturadaEn: .now, paginaOrigen: "https://x.com", versionSelectores: "1"))
        try await AlmacenColeccionesX(archivo: archivo).reemplazarTodos([elemento])
        let secciones = EstadoSecciones(defaults: DefaultsDePrueba.nuevo())
        let suya = try #require(URLCanonicaX.tweet(de: "https://x.com/faro/status/1234567890"))
        let ajena = try #require(URLCanonicaX.tweet(de: "https://x.com/faro/status/99"))
        #expect(await secciones.guardadoDeX(suya, archivo: archivo) == elemento.id)
        #expect(await secciones.guardadoDeX(ajena, archivo: archivo) == nil)
        // El buscador de Brida lo encuentra por su texto y por quien lo escribió, aunque la sección X no se haya abierto.
        let paleta = CatalogoPaleta.guardadosX(await secciones.todoLoGuardadoDeX(archivo: archivo))
        for consulta in ["un faro", "@faro", "FARO"] {
            #expect(CatalogoPaleta.filtrar(consulta, en: paleta).map(\.destino) == [.accion(.guardadoX(elemento.id))], "\(consulta)")
        }
        #expect(CatalogoPaleta.filtrar("puerto", en: paleta).isEmpty)
        secciones.abrirGuardadoDeX(elemento.id)
        #expect(secciones.seccion.id == "x" && secciones.solicitudControlUI?.consulta == elemento.id.uuidString)
    }

    // MARK: - Capturas

    nonisolated private static let capturas = ProcessInfo.processInfo.environment["BRIDA_CAPTURAS_INTERFAZ"]

    @Test("Capturas del hilo, la cabecera, los recientes y la búsqueda", .enabled(if: Self.capturas != nil))
    func fotos() async throws {
        defer {
            RegistroIdiomaActivo.compartido.restablecer()
            limpiar()
        }
        _ = NSApplication.shared
        _ = FuentesBrida.registrar()
        TemaActivo.compartido.tema = .brida
        for icono in IconoBrida.allCases {
            for lado in [24, 48] { await AlmacenIconoRaster.compartido.asegurar(.init(icono: icono, lado: lado)) }
        }
        let salida = URL(fileURLWithPath: try #require(Self.capturas), isDirectory: true)
        try FileManager.default.createDirectory(at: salida, withIntermediateDirectories: true)
        var faro = Self.conversacion("Cómo funciona un faro", modelo: "Qwen/Qwen3.5-9B", [
            Self.mensaje(.usuario, "¿Cómo funciona un faro?"),
            Self.mensaje(.modelo, "Un faro proyecta luz con una **lente de Fresnel**, que la concentra en un haz.\n\n- La lámpara va en el centro.\n- La lente gira y crea los destellos.",
                         modelo: "google/gemma-4-12b"),
        ])
        faro.mensajes[0] = ConversacionVLM.conVersion(faro.mensajes[0], detrasDe: [Self.mensaje(.usuario, "¿Qué es un faro?"), Self.mensaje(.modelo, "Una torre.")][...])
        faro.mensajes += [Self.mensaje(.usuario, "¿Y por qué cada faro parpadea distinto?"),
                          ConversacionVLM.conVersion(
                            Self.mensaje(.modelo, "Cada faro tiene su propia secuencia de destellos. Quien navega la compara con la carta y sabe", detenido: true,
                                         modelo: "Qwen/Qwen3.5-9B"),
                            detrasDe: [ConversacionVLM.conVersion(Self.mensaje(.modelo, "Para distinguirlos."), detrasDe: [Self.mensaje(.modelo, "No lo sé.")][...])][...])]
        let otras = ["Paleta de la web", "Qué quitar para ganar espacio", "Última versión de llama.cpp", "Correo para la imprenta de la calle Mayor con el pedido"]
            .map { Self.conversacion($0) }
        let almacen = try await almacen(otras + [faro], otro: AsistenteSinModeloPorDefectoTests.ServicioFalso(
            modeloServido: nil, instalados: ["google/gemma-4-12b", "Qwen/Qwen3.5-9B"]))
        almacen.abrir(otras[1].id)
        almacen.texto = "Y además"
        almacen.abrir(faro.id)
        let ejecutor = EjecutorDoble { _ in nil }
        for (idioma, codigo) in [(SeleccionIdiomaApp.espanol, "es"), (.ingles, "en")] {
            let entorno = CapturasInterfazTests.Entorno(idioma: idioma, carpeta: carpeta.appending(path: codigo), ejecutor: ejecutor)
            for oscuro in [false, true] {
                for ancho in [800, 1_200] as [CGFloat] {
                    let cola = "\(codigo)-\(Int(ancho))-\(oscuro ? "oscuro" : "claro").png"
                    try await CapturasInterfazTests.fotografiar(entorno.raiz { VistaAsistente(almacenChat: almacen) }, ancho: ancho, alto: 760,
                                                                oscuro: oscuro, en: salida.appending(path: "asistente-\(cola)"))
                    try await CapturasInterfazTests.fotografiar(
                        entorno.raiz { VistaChatVLM(almacen: almacen) }, ancho: ancho, alto: 760, oscuro: oscuro,
                        en: salida.appending(path: "hilo-\(cola)"))
                    let interfaz = InterfazChatVLM()
                    interfaz.buscarEnHilo()
                    interfaz.consultaHilo = "faro"
                    interfaz.halladoEnHilo = faro.mensajes[1].id
                    try await CapturasInterfazTests.fotografiar(
                        entorno.raiz { VistaChatVLM(almacen: almacen, interfaz: interfaz) }, ancho: ancho, alto: 760, oscuro: oscuro,
                        en: salida.appending(path: "buscar-\(cola)"))
                    try await CapturasInterfazTests.fotografiar(
                        entorno.raiz { CabeceraConversacion(almacen: almacen, pestana: .constant(.chat)).padding(Estilo.espacioMargen) },
                        ancho: ancho, alto: 90, oscuro: oscuro, en: salida.appending(path: "cabecera-\(cola)"))
                }
                // La fila normal con una conversación abierta, y lo recién borrado desde el chat.
                let abierta = ConversacionVLM(titulo: "Sin empezar", tituloManual: true, modelo: "Qwen/Qwen3.5-9B")
                let borrada = Self.conversacion("Borrada")
                let otro = try await self.almacen([abierta, borrada], otro: AsistenteSinModeloPorDefectoTests.ServicioFalso(
                    modeloServido: nil, instalados: ["google/gemma-4-12b", "Qwen/Qwen3.5-9B"]))
                otro.abrir(abierta.id)
                otro.conversacionParaBorrar = borrada.id
                otro.borrarConfirmado()
                for ancho in [800, 1_200] as [CGFloat] {
                    let cola = "\(codigo)-\(Int(ancho))-\(oscuro ? "oscuro" : "claro").png"
                    try await CapturasInterfazTests.fotografiar(entorno.raiz { VistaAsistente(almacenChat: otro) }, ancho: ancho, alto: 760,
                                                                oscuro: oscuro, en: salida.appending(path: "borrada-\(cola)"))
                }
                let ventana = NSWindow(contentRect: NSRect(x: -30_000, y: -30_000, width: 400, height: 300), styleMask: [.borderless],
                                       backing: .buffered, defer: false)
                ventana.isReleasedWhenClosed = false
                ventana.appearance = NSAppearance(named: oscuro ? .darkAqua : .aqua)
                let menu = PresentadorMenuBrida()
                menu.mostrarEnPantalla = false
                menu.abrir(dueno: UUID(), titulo: "", acciones: MenuRecientesVLM(almacen: almacen).acciones, ancla: ventana.frame, ventana: ventana)
                try await CapturasInterfazTests.fotografiar(VistaMenuDesplegableBrida(presentador: menu), ancho: 420, alto: 150, oscuro: oscuro,
                                                            en: salida.appending(path: "recientes-\(codigo)-\(oscuro ? "oscuro" : "claro").png"))
                menu.cerrar(animar: false)
                ventana.close()
            }
        }
    }
}
