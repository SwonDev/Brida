//
//  AsistentePasosTests — lo que hizo el Asistente, en una línea y con su estado real, y cómo vuelve solo cuando el servidor contesta
//

import Foundation
@testable import GestorModelosCore
import Testing
@testable import GestorModelos

/// El servidor de modelos de la prueba: no contesta hasta que se le dice.
@MainActor final class ServidorQueTarda {
    var modelos: [String]?
    private(set) var preguntas = 0
    func preguntar() -> [String]? {
        preguntas += 1
        return modelos
    }
}

@Suite("Asistente · los pasos de una respuesta", .estadoDePruebaPropio, .serialized)
@MainActor
struct AsistentePasosTests {
    /// Una llamada con lo que contestó; sin ello, no ha vuelto.
    private func traza(_ nombre: String, _ resultado: String? = #"{"estado":"ejecutada"}"#, argumentos: String = "{}") -> TrazaHerramientaChat {
        var traza = TrazaHerramientaChat(nombre: "mcp__brida_\(nombre)", argumentos: argumentos)
        if let resultado { traza.registrarResultado(resultado) }
        return traza
    }

    private func pide(_ id: String) -> String {
        #"{"estado":"pendiente_confirmacion","confirmacion":{"id":"\#(id)","impacto":"Cambia algo"}}"#
    }

    private func frase(_ trazas: TrazaHerramientaChat..., acabada: Bool = true) -> String {
        ResumenPasosAsistente.frase(ResumenPasosAsistente.pasos(trazas, acabada: acabada))
    }

    private static func almacen(_ eventos: [EventoChatVLM], repositorio: any RepositorioConversacionesVLM =
                                    AsistenteSinModeloPorDefectoTests.RepositorioMemoria()) async -> AlmacenChatVLM {
        let muestra = ChatDeMuestra(eventos: eventos)
        let almacen = AlmacenChatVLM(transporte: muestra, repositorio: repositorio, harnessesAptos: [.omp], modoDeSerie: { .omp },
                                     transporteHarness: muestra, modelosHarness: [ChatDeMuestra.modelo], pararControlMac: {},
                                     centro: NotificationCenter())
        await almacen.cargar()
        almacen.modelo = ChatDeMuestra.modelo
        return almacen
    }

    // MARK: - Lo pedido de viva voz

    @Test("Lo pedido de viva voz pide el mismo permiso si se pulsa Terminar, si se repite y tras reabrir Brida; lo escrito después, no")
    func permisoDeLoDicho() async throws {
        let carpeta = FileManager.default.temporaryDirectory.appendingPathComponent("permiso-voz-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let repositorio = DirectorioConversacionesVLM(directorio: carpeta)
        func porVoz(_ almacen: AlmacenChatVLM) throws -> Bool {
            try #require(almacen.peticionHerramientas(almacen.conversacionActiva)).marcas.contains(.vivaVoz)
        }
        let almacen = await Self.almacen([.texto("Hecho."), ChatDeMuestra.fin], repositorio: repositorio)
        // «Terminar» apaga la voz antes de que llegue la última frase.
        almacen.enVozAlta = false
        await almacen.enviarDicho("Para la descarga")
        #expect(almacen.conversacionActiva?.mensajes.count == 2)
        #expect(try porVoz(almacen), "se envió cuando ya no se hablaba")
        await almacen.regenerar()
        #expect(try porVoz(almacen), "se ha repetido la respuesta")
        await almacen.enviarSeguimiento("Sigue")
        #expect(try porVoz(almacen), "lo que manda el chat sigue a lo que se pidió")

        let reabierto = await Self.almacen([.texto("Hecho."), ChatDeMuestra.fin], repositorio: repositorio)
        reabierto.abrir(try #require(almacen.conversacionActiva).id)
        reabierto.modelo = ChatDeMuestra.modelo
        #expect(try porVoz(reabierto), "se ha vuelto a abrir Brida")
        reabierto.texto = "Ahora, por escrito"
        await reabierto.enviar()
        #expect(try !porVoz(reabierto), "lo último ya no se pidió de viva voz")
    }

    // MARK: - La línea

    @Test("Dice en una línea lo que se hizo, sin repetirse ni contar que buscó la herramienta")
    func unaLinea() {
        #expect(frase(traza("abrir_area"), traza("disco_ver"), traza("limpieza_ver"), traza("abrir_area"), traza("personal_favorito"))
                == "Consultó el espacio y cambió tus favoritos")
        #expect(frase(traza("memoria_ver"), traza("disco_ver"), traza("motores_ver"), traza("salud_ver"))
                == "Consultó cómo está Brida, consultó el espacio y 2 cosas más")
        #expect(frase(traza("abrir_area")).isEmpty, "sin nada que contar no hay línea")
    }

    @Test("Si nada salió, lo dice; y mientras contesta, dice qué está haciendo ahora")
    func loQueNoSalio() {
        #expect(frase(traza("personal_favorito", #"{"estado":"error","motivo":"No se pudo"}"#)) == "No pudo cambiar tus favoritos")
        #expect(frase(traza("disco_ver"), traza("limpieza_ver", nil), acabada: false) == "Ahora: consultar qué se puede limpiar")
        #expect(frase(traza("modelo_borrar", pide("abcdefghijklmnop"))) == "Espera tu permiso para borrar un modelo")
    }

    @Test("La línea no esconde un fallo, un permiso que falta ni un cambio, por muchas consultas que haya")
    func nadaEscondido() {
        let error = #"{"estado":"error","motivo":"No se pudo"}"#
        #expect(frase(traza("disco_ver"), traza("personal_favorito", error)) == "Consultó el espacio · No pudo cambiar tus favoritos")
        #expect(frase(traza("disco_ver"), traza("modelo_borrar", pide("abcdefghijklmnop")))
                == "Consultó el espacio · Espera tu permiso para borrar un modelo")
        #expect(frase(traza("disco_ver"), traza("modelo_borrar", nil)) == "Consultó el espacio · Sin terminar: borrar un modelo")
        #expect(frase(traza("memoria_ver"), traza("disco_ver"), traza("motores_ver"), traza("salud_ver"), traza("modelo_borrar"),
                      traza("modelo_borrar")) == "Consultó cómo está Brida, borró un modelo ×2 y 3 cosas más")
        // Un intento que corrigió a la siguiente no es un fallo.
        #expect(frase(traza("personal_favorito", error), traza("personal_favorito")) == "Cambió tus favoritos")
    }

    @Test("Cada herramienta tiene su frase, y ninguna la comparte", arguments: ["es", "en", "zh-Hans"])
    func cadaHerramientaTieneSuFrase(idioma: String) {
        let locale = Locale(identifier: idioma)
        var deQuien: [String: String] = [:]
        for herramienta in CatalogoHerramientasBrida.todas {
            // Lo que cambia algo se dice igual en el chat y en Actividad. Una consulta puede ir por su área en el chat, no en Actividad.
            let claves = ["pasos.hizo.\(herramienta.nombre)"] + (herramienta.soloConsulta ? ["pasos.miro.\(herramienta.nombre)"] : [])
            guard let frase = claves.map({ ($0, TextosZona02a.t($0, locale: locale)) }).first(where: { $0.0 != $0.1 })?.1 else {
                Issue.record("«\(herramienta.nombre)» no tiene frase en \(idioma): añade \(claves.joined(separator: " o "))")
                continue
            }
            #expect(deQuien.updateValue(herramienta.nombre, forKey: frase) == nil, "«\(frase)» vale para más de una herramienta")
        }
        #expect(deQuien.count > 200)
    }

    @Test("Cada área del catálogo tiene su frase en los tres idiomas para consultar", arguments: ["es", "en", "zh-Hans"])
    func frasesDeCadaArea(idioma: String) {
        for herramienta in CatalogoHerramientasBrida.todas where herramienta.soloConsulta && herramienta.nombre != "abrir_area" {
            let clave = "pasos.consulto.\(herramienta.area)"
            #expect(TextosZona02a.t(clave, locale: Locale(identifier: idioma)) != clave, "\(clave), por \(herramienta.nombre)")
        }
    }

    // MARK: - El estado de cada paso

    @Test("Al acabar no queda nada en curso, y lo que omp no aceptó cuenta como que no salió")
    func estadoReal() {
        let rechazada = #"Validation failed for tool "mcp__brida_personal_favorito": accion: must be one of the allowed enum values"#
        let trazas = [traza("disco_ver"), traza("personal_favorito", rechazada), traza("limpieza_ver", nil)]
        #expect(ResumenPasosAsistente.pasos(trazas, acabada: true).map(\.estado) == [.hecho, .fallo, .sinTerminar])
        #expect(ResumenPasosAsistente.pasos(trazas, acabada: false).map(\.estado) == [.hecho, .fallo, .enCurso])
        let leidos = ResumenPasosAsistente.pasos(trazas, acabada: true).map(PresentacionAsistente.etiqueta)
        #expect(!leidos.contains { $0.contains("En curso") }, "tampoco en el lector de pantalla")
    }

    @Test("Pedir permiso y hacerlo es un solo paso, aunque la segunda vez llame al modelo de otra manera")
    func permisoYHecho() {
        let id = "abcdefghijklmnop"
        let hecho = traza("personal_alias", argumentos: #"{"modelo":"Muse Glimmer 1.5","confirmacion_id":"\#(id)"}"#)
        let pedido = traza("personal_alias", pide(id), argumentos: #"{"modelo":"Glimmer"}"#)
        #expect(ResumenPasosAsistente.pasos([pedido, hecho], acabada: true).map(\.estado) == [.hecho])
        let deOtra = traza("personal_alias", argumentos: #"{"modelo":"Glimmer","confirmacion_id":"zzzzzzzzzzzzzzzz"}"#)
        #expect(ResumenPasosAsistente.pasos([pedido, deOtra], acabada: true).map(\.estado) == [.esperaPermiso, .hecho])
    }

    @Test("Se guardan con la respuesta, y un permiso dado, negado o caducado se ve como lo que es")
    func seGuardan() async throws {
        let id = "abcdefghijklmnop", carpeta = FileManager.default.temporaryDirectory.appendingPathComponent("pasos-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: carpeta) }
        let repositorio = DirectorioConversacionesVLM(directorio: carpeta)
        let almacen = await Self.almacen([
            .llamadaHerramienta(nombre: "mcp__brida_disco_ver", argumentos: "{}"),
            .resultadoHerramienta(nombre: "mcp__brida_disco_ver", resultado: #"{"estado":"ejecutada"}"#),
            .llamadaHerramienta(nombre: "mcp__brida_modelo_borrar", argumentos: "{}"),
            .resultadoHerramienta(nombre: "mcp__brida_modelo_borrar", resultado: pide(id)), .texto("Falta tu permiso."), ChatDeMuestra.fin],
            repositorio: repositorio)
        almacen.texto = "Borra ese modelo"
        await almacen.enviar()
        let guardada = try #require(try repositorio.cargar().first?.mensajes.last?.pasos)
        #expect(guardada.pasos.map(\.estado) == [.hecho, .esperaPermiso] && guardada.segundos >= 0)
        #expect(ResumenPasosAsistente.alDia(guardada.pasos, vigentes: [id]).map(\.estado) == [.hecho, .esperaPermiso])
        #expect(ResumenPasosAsistente.alDia(guardada.pasos, vigentes: []).map(\.estado) == [.hecho, .sinTerminar], "su tarjeta ya no está")
    }

    // MARK: - Lo que dice al acabar

    @Test("Preguntar cuál de varios no se tapa con un aviso de Brida, y una consulta fallida tampoco si otra contestó")
    func noTapaLaPregunta() {
        func respuesta(_ trazas: TrazaHerramientaChat...) -> String {
            PresentacionAsistente.respuestaFinal(textoModelo: "¿Cuál de los dos?", herramientas: trazas)
        }
        #expect(respuesta(traza("modelo_borrar", #"{"estado":"denegada","motivo":"x","varios":["a","b"]}"#)) == "¿Cuál de los dos?")
        #expect(respuesta(traza("disco_ver"), traza("memoria_ver", #"{"estado":"error"}"#)) == "¿Cuál de los dos?")
        #expect(respuesta(traza("modelo_borrar", #"{"estado":"denegada","motivo":"x"}"#)) != "¿Cuál de los dos?")
        #expect(respuesta(traza("personal_favorito", "Validation failed")) != "¿Cuál de los dos?", "decía que sí y no se hizo")
    }

    // MARK: - El servidor de modelos aún no contesta

    private func sesion(_ servidor: ServidorQueTarda, gracia: Duration) -> SesionHerramientasChatVLM {
        SesionHerramientasChatVLM(.init(aptos: { [.omp] }, endpoint: { "http://127.0.0.1:9/v1" }, servidorDeModelos: .init(
            modelos: { _ in servidor.preguntar() }, gracia: gracia, pausa: .milliseconds(10))))
    }

    @Test("Si contesta en unos segundos, no se dice que no responde")
    func contestaATiempo() async {
        let servidor = ServidorQueTarda(), sesion = sesion(servidor, gracia: .seconds(30))
        let preparacion = Task { await sesion.preparar { nil } }
        _ = await esperarConPlazo { servidor.preguntas > 2 }
        #expect(sesion.estado == .preparando && sesion.motivo == nil)
        servidor.modelos = ["m"]
        await preparacion.value
        #expect(sesion.modelos == ["m"] && sesion.motivo != .sinModelos)
    }

    @Test("Si tarda más, lo dice y vuelve solo en cuanto contesta, sin tocar lo que se está escribiendo")
    func vuelveSolo() async {
        let servidor = ServidorQueTarda()
        let almacen = AlmacenChatVLM(transporte: ChatDeMuestra(), repositorio: AsistenteSinModeloPorDefectoTests.RepositorioMemoria(),
                                     harnessesAptos: [.omp], modoDeSerie: { .omp }, endpointOpenAIOmp: "http://127.0.0.1:9/v1",
                                     servidorDeModelos: .init(modelos: { _ in servidor.preguntar() }, gracia: .milliseconds(20),
                                                              pausa: .milliseconds(10)),
                                     pararControlMac: {}, centro: NotificationCenter())
        await almacen.cargar()
        almacen.texto = "Lo que iba a preguntar"
        await almacen.abrirHerramientas()
        #expect(almacen.sinHerramientas == .sinModelos)
        servidor.modelos = [ChatDeMuestra.modelo]
        #expect(await esperarConPlazo { almacen.herramientas.modelos == [ChatDeMuestra.modelo] }, "nadie ha pulsado nada")
        #expect(almacen.sinHerramientas != .sinModelos && almacen.texto == "Lo que iba a preguntar")

        // Con el chat cerrado no se sigue preguntando.
        servidor.modelos = nil
        await almacen.cerrarSesion()
        let preguntas = servidor.preguntas
        try? await Task.sleep(for: .milliseconds(120))
        #expect(servidor.preguntas == preguntas)
    }

    @Test("Volver al Asistente mientras se cierra el de antes no lo deja diciendo que el servidor no responde", arguments: [true, false])
    func cierreAtrasado(mientrasSePara: Bool) async {
        let servidor = ServidorQueTarda(), parada = AsyncStream<Void>.makeStream()
        let almacen = AlmacenChatVLM(transporte: ChatDeMuestra(), repositorio: AsistenteSinModeloPorDefectoTests.RepositorioMemoria(),
                                     harnessesAptos: [.omp], modoDeSerie: { .omp }, endpointOpenAIOmp: "http://127.0.0.1:9/v1",
                                     servidorDeModelos: .init(modelos: { _ in servidor.preguntar() }, gracia: .seconds(30),
                                                              pausa: .milliseconds(10)),
                                     pararControlMac: { for await _ in parada.stream {} }, centro: NotificationCenter())
        await almacen.cargar()
        let anterior = UUID(), nueva = UUID()
        almacen.presencia.aparece(anterior)
        if !mientrasSePara { almacen.presencia.aparece(nueva) }
        // SwiftUI avisa tarde de que la primera se ha ido, o avisa a tiempo y lo que tarda es el cierre.
        let eraLaUltima = almacen.presencia.desaparece(anterior)
        #expect(eraLaUltima == mientrasSePara)
        let cierre = Task { await almacen.cerrarSesion() }
        await Task.yield()
        if mientrasSePara { almacen.presencia.aparece(nueva) }
        let apertura = Task { await almacen.abrirHerramientas() }
        _ = await esperarConPlazo { servidor.preguntas > 2 }
        parada.continuation.finish()
        await cierre.value
        #expect(almacen.sinHerramientas == .preparando, "el cierre atrasado no corta lo que prepara la pantalla nueva")
        servidor.modelos = [ChatDeMuestra.modelo]
        await apertura.value
        #expect(almacen.herramientas.modelos == [ChatDeMuestra.modelo])
    }

    @Test("Cerrar el chat mientras se pregunta al servidor no cuenta como que no responde")
    func cerrarNoEsNoResponder() async {
        let servidor = ServidorQueTarda(), sesion = sesion(servidor, gracia: .seconds(30))
        let preparacion = Task { await sesion.preparar { nil } }
        _ = await esperarConPlazo { servidor.preguntas > 2 }
        await sesion.cerrar()
        await preparacion.value
        #expect(sesion.estado == .sinPreparar)
    }
}
