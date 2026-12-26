import Foundation
import GestorModelosCore
import Testing
@testable import GestorModelos

private actor EjecutorGrafoFicha: EjecutorBackend {
    private var respuestas: [Data]
    private(set) var ordenes: [OrdenBackend] = []
    private(set) var entradas: [Data?] = []

    init(_ respuestas: [Data]) { self.respuestas = respuestas }

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        ordenes.append(orden)
        entradas.append(jsonStdin)
        guard !respuestas.isEmpty else { throw ErrorBackend.datosNoValidos("sin respuesta de prueba") }
        let datos = respuestas.removeFirst()
        // Como la orden de verdad: un error sale con código 1.
        let esError = String(decoding: datos, as: UTF8.self).contains(#""estado":"error""#)
        return RespuestaRunner(orden: orden, codigoSalida: esError ? 1 : 0, datos: datos)
    }
}

/// Contesta cuando la prueba lo dice, para pedir otra lectura con la anterior a medias.
private actor EjecutorPausado: EjecutorBackend {
    private var respuestas: [Data]
    private var esperando: [CheckedContinuation<Void, Never>] = []
    private(set) var consultas = 0
    /// Una consulta que no llega hace fallar la prueba: las siguientes ya no esperan a nadie.
    private var rendido = false

    init(_ respuestas: [Data]) { self.respuestas = respuestas }

    func ejecutar(_ orden: OrdenBackend, jsonStdin: Data?) async throws -> RespuestaRunner {
        consultas += 1
        let datos = respuestas.isEmpty ? Data() : respuestas.removeFirst()
        if !rendido { await withCheckedContinuation { esperando.append($0) } }
        return RespuestaRunner(orden: orden, codigoSalida: 0, datos: datos)
    }

    /// Espera a que llegue la consulta `n`. Con el Mac cargado puede tardar varios segundos.
    func llega(_ n: Int) async {
        let limite = ContinuousClock.now + .seconds(300)
        while !rendido, consultas < n || esperando.isEmpty {
            if ContinuousClock.now > limite { rendido = true } else { try? await Task.sleep(for: .milliseconds(5)) }
        }
    }

    /// Espera a que llegue la consulta `n` y la contesta.
    func contestar(_ n: Int) async {
        await llega(n)
        if !esperando.isEmpty { esperando.removeFirst().resume() }
    }
}

@Suite("Ficha · consulta del grafo", .serialized, .estadoDePruebaPropio)
struct GrafoFichaTests {
    private let respuesta = Data(#"{"version_contrato":1,"estado":"ok","error":null,"id":"modelo:org/modelo","nodo":{"id":"modelo:org/modelo","tipo":"modelo","etiqueta":"Modelo"},"relaciones":[{"tipo":"harness","sentido":"saliente","nodo":{"id":"harness:codex","tipo":"harness","etiqueta":"Codex"},"estado":"verificado","evidencia":"catalogo.harnesses","habilita_descarga":false},{"tipo":"generacion","sentido":"entrante","nodo":{"id":"generacion:job-a","tipo":"generacion","etiqueta":"Generación de imagen"},"estado":"desconocido","evidencia":"generaciones.listar","habilita_descarga":false}],"siguiente_cursor":null}"#.utf8)

    private let primeraPagina = Data(#"{"version_contrato":1,"estado":"ok","error":null,"id":"modelo:org/modelo","nodo":{"id":"modelo:org/modelo","tipo":"modelo","etiqueta":"Modelo"},"relaciones":[{"tipo":"extra","sentido":"saliente","nodo":{"id":"extra:lora-a","tipo":"extra","etiqueta":"LoRA A"},"estado":"verificado"}],"siguiente_cursor":1}"#.utf8)
    private let segundaPagina = Data(#"{"version_contrato":1,"estado":"ok","error":null,"id":"modelo:org/modelo","nodo":{"id":"modelo:org/modelo","tipo":"modelo","etiqueta":"Modelo"},"relaciones":[{"tipo":"extra","sentido":"saliente","nodo":{"id":"extra:lora-a","tipo":"extra","etiqueta":"LoRA A"},"estado":"verificado"},{"tipo":"extra","sentido":"saliente","nodo":{"id":"extra:lora-b","tipo":"extra","etiqueta":"LoRA B"},"estado":"verificado"},{"tipo":"extra","sentido":"saliente","nodo":{"id":"extra:lora-b","tipo":"extra","etiqueta":"LoRA B"},"estado":"verificado"}],"siguiente_cursor":null}"#.utf8)

    @Test("Consulta por ID estable y conserva relaciones salientes y entrantes")
    func consultaGrafo() async throws {
        let ejecutor = EjecutorGrafoFicha([respuesta])
        let grafo = try await BackendCliente(ejecutor: ejecutor).consultarGrafo("modelo:org/modelo")
        let ordenes = await ejecutor.ordenes
        let entradas = await ejecutor.entradas
        let solicitud = try #require(entradas.first.flatMap { $0 })
        let objeto = try #require(JSONSerialization.jsonObject(with: solicitud) as? [String: Any])

        #expect(ordenes == [.grafoConsultar])
        #expect(objeto["version_contrato"] as? Int == 1)
        #expect(objeto["id"] as? String == "modelo:org/modelo")
        #expect(objeto["limite"] as? Int == 500)
        #expect(grafo.relaciones?.map(\.sentido) == ["saliente", "entrante"])
        #expect(grafo.relaciones?.contains { $0.nodo.tipo == "harness" } == true)
        #expect(grafo.relaciones?.last?.estado == "desconocido")
    }

    @Test("Que Brida no conozca una entidad no se enseña como un fallo de lectura, y se puede volver a mirar")
    @MainActor
    func errorDeGrafoSePuedeReintentar() async {
        let error = Data(#"{"estado":"error","error":{"codigo":"no_encontrado","mensaje":"No existe el nodo"}}"#.utf8)
        let ejecutor = EjecutorGrafoFicha([error, respuesta])
        let estado = EstadoGrafoFicha(cliente: BackendCliente(ejecutor: ejecutor))

        await estado.cargar("modelo:org/modelo")
        #expect(estado.desconocidas == ["modelo:org/modelo"])
        #expect(estado.faseVisible("modelo:org/modelo") == .sinConsultar)
        await estado.reintentar("modelo:org/modelo")
        #expect(estado.erroresGrafo["modelo:org/modelo"] == nil)
        #expect(estado.grafos["modelo:org/modelo"]?.relaciones?.count == 2)
        #expect(await ejecutor.ordenes == [.grafoConsultar, .grafoConsultar])
    }

    @Test("Los errores del grafo no muestran el diagnóstico interno y ofrecen reintento")
    func errorDeGrafoLegibleEnTresIdiomas() {
        let causaInterna = "No existe el nodo"
        let casos = [
            ("es", "No se pudieron leer las relaciones. Inténtalo de nuevo.",
             "No se pudieron cargar más relaciones. Inténtalo de nuevo.", "Reintentar"),
            ("en", "Couldn’t load the relationships. Try again.",
             "Couldn’t load more relationships. Try again.", "Retry"),
            ("zh-Hans", "无法读取关联信息，请重试。", "无法加载更多关联信息，请重试。", "重试")
        ]

        for (idioma, mensaje, mensajeMas, accion) in casos {
            let locale = Locale(identifier: idioma)
            let error = PresentacionGrafoFicha.errorVisible(causaInterna, locale: locale)
            let errorDePagina = PresentacionGrafoFicha.errorVisible(causaInterna, cargarMas: true, locale: locale)
            #expect(error.mensaje == mensaje)
            #expect(error.accion == accion)
            #expect(errorDePagina.mensaje == mensajeMas)
            #expect(errorDePagina.accion == accion)
            #expect(!error.mensaje.localizedCaseInsensitiveContains(causaInterna))
            #expect(!errorDePagina.mensaje.localizedCaseInsensitiveContains(causaInterna))
        }
    }

    @Test("La ficha lee todas las páginas sin repetir relaciones: los recuentos cuentan todo")
    @MainActor
    func leeTodasLasPaginas() async throws {
        let ejecutor = EjecutorGrafoFicha([primeraPagina, segundaPagina])
        let estado = EstadoGrafoFicha(cliente: BackendCliente(ejecutor: ejecutor))

        await estado.cargar("modelo:org/modelo")

        #expect(estado.relacionesGrafo["modelo:org/modelo"]?.map(\.nodo.id) == ["extra:lora-a", "extra:lora-b"])
        #expect(estado.siguientesCursores["modelo:org/modelo"] == nil)
        let entradas = await ejecutor.entradas.compactMap { $0 }
        let cursores = try entradas.map { datos -> Int in
            let objeto = try #require(JSONSerialization.jsonObject(with: datos) as? [String: Any])
            return try #require(objeto["cursor"] as? Int)
        }
        #expect(cursores == [0, 1])
    }

    @Test("Un fallo en otra página conserva las relaciones y permite reintentar")
    @MainActor
    func reintentoDePagina() async {
        let error = Data(#"{"estado":"error","error":{"codigo":"temporal","mensaje":"No se pudo consultar"}}"#.utf8)
        let ejecutor = EjecutorGrafoFicha([primeraPagina, error, segundaPagina])
        let estado = EstadoGrafoFicha(cliente: BackendCliente(ejecutor: ejecutor))

        await estado.cargar("modelo:org/modelo")
        #expect(estado.relacionesGrafo["modelo:org/modelo"]?.map(\.nodo.id) == ["extra:lora-a"])
        #expect(estado.erroresMasGrafo["modelo:org/modelo"] != nil)
        #expect(estado.faseVisible("modelo:org/modelo") == .error)

        await estado.cargarMas("modelo:org/modelo")
        #expect(estado.erroresMasGrafo["modelo:org/modelo"] == nil)
        #expect(estado.relacionesGrafo["modelo:org/modelo"]?.map(\.nodo.id) == ["extra:lora-a", "extra:lora-b"])
    }

    @Test("Tras un cambio se vuelve a leer sin vaciar lo que se ve, y un fallo lo conserva")
    @MainActor
    func refrescaSinVaciar() async {
        let ejecutor = EjecutorGrafoFicha([primeraPagina, segundaPagina, respuesta])
        let estado = EstadoGrafoFicha(cliente: BackendCliente(ejecutor: ejecutor))
        await estado.cargar("modelo:org/modelo")
        await estado.refrescar("modelo:org/modelo")
        #expect(estado.relacionesGrafo["modelo:org/modelo"]?.count == 2)
        #expect(estado.relacionesGrafo["modelo:org/modelo"]?.first?.tipo == "harness")
        await estado.refrescar("modelo:org/modelo")   // ya no hay respuestas: falla
        #expect(estado.erroresGrafo["modelo:org/modelo"] == nil)
        #expect(estado.relacionesGrafo["modelo:org/modelo"]?.count == 2)
    }

    @Test("Un cambio con la lectura a medias se vuelve a leer al acabar", arguments: ["primera", "segunda-pagina", "refresco"])
    @MainActor
    func noPierdeLaRelectura(_ momento: String) async throws {
        let id = "modelo:org/modelo"
        let antes = momento == "segunda-pagina" ? [primeraPagina, segundaPagina] : [primeraPagina.sinCursor]
        let ejecutor = EjecutorPausado((momento == "refresco" ? [respuesta] : []) + antes + [respuesta])
        let estado = EstadoGrafoFicha(cliente: BackendCliente(ejecutor: ejecutor))
        var consulta = 0
        var lectura = Task { await estado.cargar(id) }
        if momento != "primera" {
            consulta = 1
            await ejecutor.contestar(1)
            if momento == "refresco" {
                await lectura.value
                lectura = Task { await estado.refrescar(id) }
            }
        }
        await ejecutor.llega(consulta + 1)
        await estado.refrescar(id)   // cambia el motor con la lectura en curso
        lectura.cancel()             // y se cierra la vista que la empezó
        await ejecutor.contestar(consulta + 1)
        await ejecutor.contestar(consulta + 2)
        _ = await esperarConPlazo(cada: .milliseconds(5)) {
            !estado.cargandoGrafo.contains(id) && estado.relacionesGrafo[id]?.first?.tipo == "harness"
        }
        #expect(estado.relacionesGrafo[id]?.map(\.tipo) == ["harness", "generacion"], "se queda lo de antes del cambio")
        #expect(await ejecutor.consultas == consulta + 2)
        #expect(estado.erroresGrafo[id] == nil && estado.faseVisible(id) == .consultado)
    }

    @Test("La ficha genérica conserva el ID estable de cada nodo relacionado")
    func navegacionDeNodoRelacionada() {
        for id in ["extra:lora-x", "harness:codex", "generacion:job-a"] {
            let ficha = IdFichaUniversal(tipo: .grafo, referencia: id, titulo: "Entidad relacionada")
            #expect(ficha.idGrafo == id)
            #expect(ficha.valido)
        }
    }

    @Test("La ficha de grafo muestra relaciones una sola vez")
    func relacionesSinDuplicar() {
        #expect(PresentacionFichaUniversal.muestraRelacionesEnContenedor(tipo: .motor))
        #expect(!PresentacionFichaUniversal.muestraRelacionesEnContenedor(tipo: .grafo))
    }

    @Test("Un estado o dirección desconocidos no se convierten en hechos")
    func estadoYDireccionDesconocidos() {
        let es = Locale(identifier: "es")
        #expect(PresentacionGrafoFicha.estado("verificado", locale: es) == "Verificada")
        #expect(PresentacionGrafoFicha.estado("no_verificado", locale: es) == "No verificada")
        #expect(PresentacionGrafoFicha.estado("desconocido", locale: es) == "Estado desconocido")
        #expect(PresentacionGrafoFicha.direccion("entrante", locale: es) == "Entrante")
        #expect(PresentacionGrafoFicha.direccion("saliente", locale: es) == "Saliente")
        #expect(PresentacionGrafoFicha.direccion("lateral", locale: es) == "Dirección desconocida")
    }

    @Test("Los títulos vacíos o iguales al ID usan una etiqueta legible")
    func etiquetaNodoSinIdInterno() {
        let reserva = "Elemento relacionado"
        for etiqueta in [nil, "", "  ", "harness:codex", " HARNESS:CODEX "] {
            #expect(PresentacionGrafoFicha.etiquetaNodo(etiqueta, id: "harness:codex", reserva: reserva) == reserva)
        }
        #expect(PresentacionGrafoFicha.etiquetaNodo("Codex", id: "harness:codex", reserva: reserva) == "Codex")
    }

    @Test("La identidad comunica el estado real de consulta del grafo")
    func fasesGrafoLocalizadas() {
        let casos: [(FasePresentadaGrafo, String, String, String)] = [
            (.sinConsultar, "Sin consultar", "Not queried", "尚未查询"),
            (.cargando, "Cargando", "Loading", "正在加载"),
            (.error, "Error", "Error", "错误"),
            (.consultado, "Consultado", "Queried", "已查询")
        ]
        let idiomas = ["es", "en", "zh-Hans"]
        for (fase, es, en, zh) in casos {
            #expect(fase.etiqueta(locale: Locale(identifier: idiomas[0])) == es)
            #expect(fase.etiqueta(locale: Locale(identifier: idiomas[1])) == en)
            #expect(fase.etiqueta(locale: Locale(identifier: idiomas[2])) == zh)
        }
        #expect(FasePresentadaGrafo.resolver(cargando: true, tieneError: true, consultado: true) == .cargando)
        #expect(FasePresentadaGrafo.resolver(cargando: false, tieneError: true, consultado: true) == .error)
        #expect(FasePresentadaGrafo.resolver(cargando: false, tieneError: false, consultado: true) == .consultado)
        #expect(FasePresentadaGrafo.resolver(cargando: false, tieneError: false, consultado: false) == .sinConsultar)
    }

    @Test("Las etiquetas de relaciones tienen traducción en los tres idiomas")
    func etiquetasRelacionLocalizadas() {
        let idiomas = [
            ("es", "Estado desconocido", "Dirección desconocida"),
            ("en", "Unknown status", "Unknown direction"),
            ("zh-Hans", "状态未知", "方向未知")
        ]
        for (idioma, estado, direccion) in idiomas {
            let locale = Locale(identifier: idioma)
            #expect(PresentacionGrafoFicha.estado("desconocido", locale: locale) == estado)
            #expect(PresentacionGrafoFicha.direccion("incierto", locale: locale) == direccion)
        }
    }
}

private extension Data {
    /// La misma página, sin más detrás.
    var sinCursor: Data { Data(String(decoding: self, as: UTF8.self).replacing(#""siguiente_cursor":1"#, with: #""siguiente_cursor":null"#).utf8) }
}
