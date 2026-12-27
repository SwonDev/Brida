//
//  AnalizadorGuardadosX.swift — entiende lo guardado de X sin que nadie lo pida
//
//  Cada publicación pasa por tres pasos:
//   1. sin red ni modelo, su tema y lo que enlaza;
//   2. en Hugging Face, GitHub, Civitai o arXiv, si lo enlazado existe y qué es;
//   3. con el modelo que ya esté encendido y libre, el resumen y lo que nombra sin enlazar.
//  Una sola pasada a la vez, que avanza de una en una: antes de cada paso mira qué hay guardado ahora, así que lo
//  nuevo no espera a las demás y lo que se quita ya no se lee. Lo averiguado se escribe por tandas, porque cada
//  escritura es del archivo entero.
//  Brida no enciende un modelo para esto ni se pone a la cola de uno ocupado: si puede atenderla lo dice el servicio
//  en el acto. Lo que falta queda pendiente y se reintenta solo.
//

import Foundation
import GestorModelosCore
import Observation

@MainActor
@Observable
final class AnalizadorGuardadosX {
    static let compartido = AnalizadorGuardadosX(categorias: AlmacenCategoriasX(archivo: ModeloX.archivoDeCategorias))

    /// Por qué no avanza lo pendiente.
    enum Espera: Equatable {
        case sinModelo, ocupado
        /// El motor falló con lo que está encendido y se le deja descansar.
        case averiado
    }

    /// La publicación que está leyendo el modelo ahora.
    private(set) var analizando: UUID?
    /// Hay una pasada leyendo con el modelo. Entre una publicación y la siguiente sigue siendo cierto.
    private(set) var leyendo = false
    private(set) var espera: Espera?
    /// La persona ha pedido que no siga leyendo. Dura hasta que lo cambie o cierre Brida.
    var enPausa = false {
        didSet { if !enPausa, oldValue { solicitar() } }
    }
    /// Aumenta cada vez que se guarda algo averiguado.
    private(set) var cambios = 0

    /// Con miles por leer, cada tantas se deja el modelo un momento a quien reparte en categorías.
    @ObservationIgnored var alLeerVarias: (() async -> Void)?
    private static let cadaCuantas = 50

    typealias Generar = @Sendable (_ modelo: String, _ sistema: String, _ prompt: String) async throws -> RespuestaTextoEstudio

    private static let maximoIntentos = 3
    /// Un sitio que no contesta no se vuelve a llamar hasta pasado este rato, y por la misma publicación, no más de
    /// estas veces hasta que se vuelva a abrir Brida.
    private static let descansoDelSitio: TimeInterval = 600
    private static let maximasLlamadas = 5
    /// Un modelo que falla tampoco se vuelve a llamar hasta pasado este rato, que se dobla con cada fallo seguido, o
    /// hasta que se apague y se encienda.
    private static let descansoDelModelo: TimeInterval = 300
    private static let descansoMaximo: TimeInterval = 3_600
    /// Delante del identificador de un modelo en `descansos`: el de un sitio es su host.
    private static let deModelo = "modelo:"

    @ObservationIgnored private let almacen: AlmacenColeccionesX
    /// Las categorías de la persona: el modelo pone en ellas lo que sus pistas no encuentran.
    @ObservationIgnored private let categorias: AlmacenCategoriasX?
    @ObservationIgnored private let investigador: InvestigadorX
    @ObservationIgnored private let generar: Generar
    @ObservationIgnored private let ahora: () -> Date
    /// Cada cuánto se escribe lo averiguado mientras dura una pasada.
    @ObservationIgnored private let cadencia: Duration
    /// Cuánto se espera para volver a intentar lo que no se pudo. No depende de que haya una ventana a la vista.
    @ObservationIgnored private let pausa: Duration

    @ObservationIgnored private var encendidos: [ModeloEnMarcha] = []
    @ObservationIgnored private var arrancado = false
    @ObservationIgnored private var quedaTrabajo = true
    @ObservationIgnored private var enCurso: Task<Void, Never>?
    @ObservationIgnored private var otraPasada = false
    @ObservationIgnored private var reintento: Task<Void, Never>?

    /// Lo averiguado que aún no está escrito.
    @ObservationIgnored private var porGuardar: [UUID: ElementoX] = [:]
    /// Dónde quiere poner el modelo cada publicación, hasta que se escriba.
    @ObservationIgnored private var elegidas: [UUID: String] = [:]
    /// Las que van a una categoría que ya existe, por su publicación.
    @ObservationIgnored private var paraCategoria: [String: UUID] = [:]
    @ObservationIgnored private var ultimaEscritura: ContinuousClock.Instant?
    /// Lo que ya pasó por el primer paso, tal como estaba escrito.
    @ObservationIgnored private var clasificadas: [UUID: ElementoX] = [:]
    /// En cada pasada, cada publicación se comprueba y se lee una vez.
    @ObservationIgnored private var comprobadas = Set<UUID>()
    @ObservationIgnored private var leidas = Set<UUID>()
    /// Las que la persona ha pedido volver a leer, que van delante, y cuántas veces lo ha pedido de cada una.
    @ObservationIgnored private var pedidas = Set<UUID>()
    @ObservationIgnored private var repeticiones: [UUID: Int] = [:]

    @ObservationIgnored private var descansos: [String: Date] = [:]
    @ObservationIgnored private var llamadasSinRespuesta: [UUID: Int] = [:]
    /// Con qué modelo falló cada una. No se sabe de quién es la culpa hasta que ese modelo contesta a otra: si
    /// contesta, el fallo era de la publicación.
    @ObservationIgnored private var fallidas: [UUID: String] = [:]
    @ObservationIgnored private var culpas: [UUID: Int] = [:]
    @ObservationIgnored private var fallosSeguidos: [String: Int] = [:]

    init(almacen: AlmacenColeccionesX = AlmacenColeccionesX(archivo: ModeloX.archivoPorOmision), categorias: AlmacenCategoriasX? = nil,
         investigador: InvestigadorX = InvestigadorX(transporte: TransporteRedInvestigadorX()),
         generar: @escaping Generar = AnalizadorGuardadosX.generarConBrida,
         ahora: @escaping () -> Date = Date.init, cadencia: Duration = .seconds(2), pausa: Duration = .seconds(60)) {
        self.almacen = almacen
        self.categorias = categorias
        self.investigador = investigador
        self.generar = generar
        self.ahora = ahora
        self.cadencia = cadencia
        self.pausa = pausa
    }

    private nonisolated static let generarConBrida: Generar = { modelo, sistema, prompt in
        try await BackendCliente().generarTextoEstudio(
            modelo: modelo, prompt: prompt, sistema: sistema, temperatura: 0.1, topP: 0.9,
            maxTokens: ExtractoraX.maximoRespuesta, soloEncendido: true)
    }

    // MARK: - Cuándo

    func arrancar() {
        arrancado = true
        solicitar()
    }

    /// Qué hay encendido. Lo pendiente sigue solo.
    func modelos(_ enMarcha: ModelosEnMarcha) {
        encendidos = enMarcha.modelos.filter { $0.tipo == nil }
        // Apagarlo y encenderlo es la forma habitual de arreglarlo.
        let ids = Set(encendidos.map(\.id))
        descansos = descansos.filter { !$0.key.hasPrefix(Self.deModelo) || ids.contains(String($0.key.dropFirst(Self.deModelo.count))) }
        fallosSeguidos = fallosSeguidos.filter { ids.contains($0.key) }
        if arrancado, quedaTrabajo { solicitar() }
    }

    func solicitar() {
        Task { await analizar() }
    }

    /// Una pasada. Lo que se pida mientras hay otra en marcha se atiende en ella o al acabar.
    func analizar() async {
        if let enCurso {
            otraPasada = true
            return await enCurso.value
        }
        reintento?.cancel()
        let tarea = Task {
            repeat {
                otraPasada = false
                await pasada()
            } while otraPasada
            enCurso = nil
            programarReintento()
        }
        enCurso = tarea
        await tarea.value
    }

    /// Lo que está encendido y ocupado, y los sitios y modelos que descansan, se vuelven a probar sin que nadie avise.
    private func programarReintento() {
        guard arrancado, quedaTrabajo, !enPausa, espera != .sinModelo else { return }
        reintento = Task { [weak self, pausa] in
            do { try await Task.sleep(for: pausa) } catch { return }
            self?.solicitar()
        }
    }

    /// Vuelve a leer una publicación desde el principio, antes que las demás.
    func repetir(_ elemento: ElementoX) async throws {
        repeticiones[elemento.id, default: 0] += 1
        // Lo que esté sin escribir se escribe antes: después pisaría lo que se pide aquí.
        try await guardar()
        let actual = try await almacen.todos().first { $0.id == elemento.id } ?? elemento
        var marcador = actual.marcador ?? .nuevo(ahora: ahora())
        marcador.investigacion = .pendiente
        marcador.intentos = 0
        marcador.sinComprobar = marcador.entidades.contains(where: \.enlazada)
        descansos = [:]
        fallosSeguidos = [:]
        llamadasSinRespuesta[elemento.id] = nil
        fallidas[elemento.id] = nil
        culpas[elemento.id] = nil
        clasificadas[elemento.id] = nil
        comprobadas.remove(elemento.id)
        leidas.remove(elemento.id)
        pedidas.insert(elemento.id)
        try await almacen.guardarAnalisis([actual.con(marcador, ahora: ahora())])
        cambios += 1
        await analizar()
    }

    // MARK: - Una pasada

    private func pasada() async {
        comprobadas = []
        leidas = []
        defer { leyendo = false }
        var seguidas = 0
        do {
            while true {
                let elementos = try await alDia()
                if let elemento = siguientePorComprobar(elementos) {
                    await comprobar(elemento)
                } else if !enPausa, let elemento = siguientePorLeer(elementos) {
                    guard await leer(elemento) else { break }
                    seguidas += 1
                    if seguidas.isMultiple(of: Self.cadaCuantas), let alLeerVarias {
                        try await guardar()
                        await alLeerVarias()
                    }
                } else {
                    break
                }
                if ultimaEscritura.map({ .now - $0 >= cadencia }) ?? true { try await guardar() }
            }
            try await guardar()
            quedaTrabajo = try await almacen.todos().contains {
                $0.marcador?.investigacion == .pendiente
                    || ($0.marcador?.sinComprobar == true && llamadasSinRespuesta[$0.id, default: 0] < Self.maximasLlamadas)
            }
        } catch {
            // La sección enseña por qué no se puede leer o escribir el archivo. Aquí queda para la próxima pasada.
            quedaTrabajo = true
        }
    }

    /// Lo guardado ahora mismo con lo averiguado encima. Lo que acaba de llegar sale ya con su tema y sus enlaces.
    private func alDia() async throws -> [ElementoX] {
        let guardados = try await conLoAveriguado()
        var hayNuevas = false
        for elemento in guardados {
            if let vista = clasificadas[elemento.id], vista.diceLoMismo(que: elemento), elemento.marcador?.tema != nil { continue }
            clasificadas[elemento.id] = elemento
            comprobadas.remove(elemento.id)
            leidas.remove(elemento.id)
            let (vez, instante) = (repeticiones[elemento.id], ahora())
            guard let marcador = await Self.fueraDelHiloPrincipal({ Self.clasificado(elemento, ahora: instante) }),
                  repeticiones[elemento.id] == vez else { continue }
            apuntar(marcador, de: elemento)
            hayNuevas = true
        }
        guard hayNuevas else { return guardados }
        try await guardar()
        return try await conLoAveriguado()
    }

    private func conLoAveriguado() async throws -> [ElementoX] {
        try await almacen.todos().map { guardado in
            guard let averiguado = porGuardar[guardado.id], averiguado.diceLoMismo(que: guardado) else { return guardado }
            var copia = guardado
            copia.marcador = averiguado.marcador
            return copia
        }
    }

    /// Una publicación de la que sale algo que no se puede guardar se queda sin ello y en error: no frena a las demás.
    private func apuntar(_ marcador: MarcadorBridaX, de elemento: ElementoX) {
        guard marcador != elemento.marcador else { return }
        var marcador = marcador
        if !marcador.esValido {
            marcador.entidades.removeAll { !$0.esValido }
            marcador.resumen = nil
            marcador.sinComprobar = false
            marcador.investigacion = .error
        }
        porGuardar[elemento.id] = elemento.con(marcador, ahora: ahora())
    }

    private func guardar() async throws {
        guard !porGuardar.isEmpty else { return }
        let tanda = porGuardar
        let guardados = try await almacen.guardarAnalisis(Array(tanda.values), colecciones: elegidas)
        for (id, elemento) in tanda where porGuardar[id] == elemento {
            porGuardar[id] = nil
            elegidas[id] = nil
        }
        await repartirEnCategorias()
        ultimaEscritura = .now
        if !guardados.isEmpty { cambios += 1 }
    }

    /// Que no se pueda no frena lo averiguado: queda para la próxima escritura.
    private func repartirEnCategorias() async {
        guard let categorias else { return }
        for (id, suyas) in Dictionary(grouping: paraCategoria.keys, by: { paraCategoria[$0]! }) {
            do {
                try await categorias.poner(suyas, en: id, true)
                for una in suyas { paraCategoria[una] = nil }
            } catch { continue }
        }
    }

    /// Las categorías de la persona. Si su archivo no se entiende, la sección ya lo dice.
    private func categoriasHechas() async -> [CategoriaX] {
        guard let categorias else { return [] }
        do { return try await categorias.todas() } catch { return [] }
    }

    /// Lo que se calcula sobre el texto de otra persona no puede parar la ventana, tarde lo que tarde.
    @concurrent
    nonisolated static func fueraDelHiloPrincipal<T: Sendable>(_ calculo: @Sendable () -> T) async -> T { calculo() }

    /// El tema y lo que enlaza, o `nil` si ya se sabía.
    private nonisolated static func clasificado(_ elemento: ElementoX, ahora: Date) -> MarcadorBridaX? {
        let anterior = elemento.marcador
        guard anterior?.tema == nil || anterior?.investigacion == .pendiente else { return nil }
        var marcador = anterior ?? .nuevo(ahora: ahora)
        if marcador.resumen == nil { marcador.tema = ExtractoraX.tema(elemento) }
        let nuevas = ExtractoraX.enlazadas(elemento, ahora: ahora).filter { nueva in
            !marcador.entidades.contains { $0.clave == nueva.clave }
        }
        if !nuevas.isEmpty {
            marcador.entidades = Array((marcador.entidades + nuevas).prefix(EntidadX.maximoEntidades))
            marcador.sinComprobar = true
        }
        // Solo el enlace: no hay nada que darle a leer a un modelo.
        if elemento.soloEnlace, marcador.investigacion == .pendiente { marcador.investigacion = .completa }
        return marcador == anterior ? nil : marcador
    }

    // MARK: - Comprobar lo que enlaza

    private func siguientePorComprobar(_ elementos: [ElementoX]) -> ElementoX? {
        let enDescanso = sitiosEnDescanso
        return elementos.filter { elemento in
            guard let marcador = elemento.marcador, marcador.sinComprobar, !comprobadas.contains(elemento.id),
                  llamadasSinRespuesta[elemento.id, default: 0] < Self.maximasLlamadas else { return false }
            let sitios = marcador.entidades.filter { !$0.comprobada }.compactMap(\.sitio)
            return sitios.isEmpty || !sitios.allSatisfy(enDescanso.contains)
        }.max { una, otra in
            let (pedida, tambien) = (pedidas.contains(una.id), pedidas.contains(otra.id))
            return pedida == tambien ? una.procedencia.capturadaEn < otra.procedencia.capturadaEn : tambien
        }
    }

    private var sitiosEnDescanso: Set<String> { Set(descansos.filter { $0.value > ahora() }.keys) }

    /// Cada publicación por separado: una fuente caída o una respuesta que no vale no frenan a las demás.
    private func comprobar(_ elemento: ElementoX) async {
        comprobadas.insert(elemento.id)
        guard var marcador = elemento.marcador else { return }
        let vez = repeticiones[elemento.id]
        let enDescanso = sitiosEnDescanso
        let (entidades, sinContestar) = await investigador.investigar(marcador.entidades, evitando: enDescanso, ahora: ahora())
        for sitio in sinContestar { descansos[sitio] = ahora().addingTimeInterval(Self.descansoDelSitio) }
        guard repeticiones[elemento.id] == vez else { return }
        if !sinContestar.isEmpty { llamadasSinRespuesta[elemento.id, default: 0] += 1 }
        marcador.entidades = entidades
        let porLlamar = enDescanso.union(sinContestar)
        marcador.sinComprobar = entidades.contains { !$0.comprobada && $0.sitio.map(porLlamar.contains) == true }
        if marcador.investigacion == .completa || marcador.investigacion == .parcial {
            marcador.investigacion = Self.terminada(marcador)
        }
        apuntar(marcador, de: elemento)
    }

    // MARK: - Leer con el modelo

    /// Primero lo que se ha pedido volver a leer; al final, lo que ya falló; y dentro de eso, lo último guardado.
    private func siguientePorLeer(_ elementos: [ElementoX]) -> ElementoX? {
        espera = nil
        func orden(_ elemento: ElementoX) -> (Int, Int, TimeInterval) {
            (pedidas.contains(elemento.id) ? 0 : 1, culpas[elemento.id, default: 0] + (fallidas[elemento.id] == nil ? 0 : 1),
             -elemento.procedencia.capturadaEn.timeIntervalSince1970)
        }
        return elementos.filter { $0.marcador?.investigacion == .pendiente && !leidas.contains($0.id) }.min { orden($0) < orden($1) }
    }

    private enum Respuesta {
        case propuesta(PropuestaX)
        /// Contestó algo que no sirve.
        case ilegible
        /// Las reglas de contenido no dejan leerla. No llega al modelo.
        case rechazada
        case ocupado
        case apagado
        /// El motor falló.
        case averia
    }

    /// La lee el primer modelo encendido que atiende. Falso si ninguno puede ahora: `espera` dice por qué.
    private func leer(_ elemento: ElementoX) async -> Bool {
        guard !encendidos.isEmpty else {
            espera = .sinModelo
            return false
        }
        let candidatos = encendidos.filter { descansos[Self.deModelo + $0.id].map { $0 <= ahora() } ?? true }
            .sorted { ($0.trabajando ? 1 : 0, -($0.memoriaGib ?? 0)) < ($1.trabajando ? 1 : 0, -($1.memoriaGib ?? 0)) }
        guard !candidatos.isEmpty else {
            espera = .averiado
            return false
        }
        leidas.insert(elemento.id)
        let vez = repeticiones[elemento.id]
        analizando = elemento.id
        leyendo = true
        defer { analizando = nil }
        var (ocupado, averiado) = (false, false)
        let hechas = await categoriasHechas()
        for modelo in candidatos {
            let respuesta = await preguntar(a: modelo.id, por: elemento, categorias: hechas.map(\.nombre))
            switch respuesta {
            case .ocupado: ocupado = true
            case .apagado: continue
            case .averia:
                averiado = true
                let descanso = min(Self.descansoDelModelo * pow(2, Double(fallosSeguidos[modelo.id, default: 0])), Self.descansoMaximo)
                descansos[Self.deModelo + modelo.id] = ahora().addingTimeInterval(descanso)
                fallosSeguidos[modelo.id, default: 0] += 1
                fallidas[elemento.id] = modelo.id
            case .propuesta, .ilegible, .rechazada:
                if case .rechazada = respuesta {} else { contesto(modelo.id) }
                fallidas[elemento.id] = nil
                culpas[elemento.id] = nil
                if repeticiones[elemento.id] == vez {
                    pedidas.remove(elemento.id)
                    if case let .propuesta(propuesta) = respuesta, let nombre = propuesta.coleccion,
                       let categoria = hechas.first(where: { $0.nombre == nombre }), !BuscableX(elemento).casa(con: categoria) {
                        paraCategoria[elemento.raiz.identificador] = categoria.id
                    }
                    apuntar(anotado(respuesta, en: elemento, categorias: hechas.map(\.nombre)), de: elemento)
                }
                return true
            }
        }
        if averiado, culpas[elemento.id, default: 0] >= Self.maximoIntentos - 1, repeticiones[elemento.id] == vez {
            fallidas[elemento.id] = nil
            culpas[elemento.id] = nil
            apuntar(conError(elemento), de: elemento)
        }
        // Si nadie la ha leído sigue delante; si el motor falló con ella, que pasen las demás.
        if averiado { pedidas.remove(elemento.id) }
        espera = ocupado ? .ocupado : averiado ? .averiado : .sinModelo
        return false
    }

    /// Ese modelo funciona: si antes falló con otras, era por ellas.
    private func contesto(_ modelo: String) {
        fallosSeguidos[modelo] = nil
        for (id, culpable) in fallidas where culpable == modelo {
            fallidas[id] = nil
            culpas[id, default: 0] += 1
        }
    }

    private func preguntar(a modelo: String, por elemento: ElementoX, categorias: [String]) async -> Respuesta {
        do {
            let colecciones = Array((categorias + (try await coleccionesEnUso()).filter { !categorias.contains($0) }).prefix(ExtractoraX.maximoColecciones))
            let etiquetas = try await etiquetasEnUso()
            let mensaje = await Self.fueraDelHiloPrincipal { ExtractoraX.mensaje(elemento, colecciones: colecciones, etiquetas: etiquetas) }
            let respuesta = try await generar(modelo, ExtractoraX.instrucciones(idioma: IdiomaApp.localeActiva.identifier), mensaje)
            switch respuesta.error?.codigo {
            case "sin-modelo": return .apagado
            case "ocupado": return .ocupado
            case "contenido": return .rechazada
            case "salida-vacia": return .ilegible
            case nil where respuesta.estado == "ok":
                let (texto, instante) = (respuesta.texto ?? "", ahora())
                return await Self.fueraDelHiloPrincipal { ExtractoraX.leer(texto, de: elemento, colecciones: colecciones, etiquetas: etiquetas, ahora: instante) }.map(Respuesta.propuesta) ?? .ilegible
            default: return .averia
            }
        } catch {
            return .averia
        }
    }

    enum Consulta { case texto(String), espera(Espera) }

    /// Una pregunta suelta al primer modelo encendido que atienda.
    func consultar(sistema: String, _ mensaje: String) async -> Consulta {
        var espera = Espera.sinModelo
        for modelo in encendidos.sorted(by: { ($0.trabajando ? 1 : 0, -($0.memoriaGib ?? 0)) < ($1.trabajando ? 1 : 0, -($1.memoriaGib ?? 0)) }) {
            do {
                let respuesta = try await generar(modelo.id, sistema, mensaje)
                if respuesta.estado == "ok", let texto = respuesta.texto { return .texto(texto) }
                if respuesta.error?.codigo == "ocupado" { espera = .ocupado } else if respuesta.error?.codigo != "sin-modelo" { espera = .averiado }
            } catch {
                espera = .averiado
            }
        }
        return .espera(espera)
    }

    /// Las que hay, con las que se acaban de elegir y aún no se han escrito.
    private func coleccionesEnUso() async throws -> [String] {
        let todas = try await almacen.todos().map(\.coleccion).filter { !ColeccionX.esPorOmision($0) } + elegidas.values
        return Dictionary(grouping: todas) { $0 }.sorted { ($1.value.count, $0.key) < ($0.value.count, $1.key) }
            .prefix(ExtractoraX.maximoColecciones).map(\.key)
    }

    /// Las más usadas, para que lo parecido lleve la misma.
    private func etiquetasEnUso() async throws -> [String] {
        let todas = try await conLoAveriguado().flatMap { $0.marcador?.etiquetas ?? [] }
        return Dictionary(grouping: todas) { $0 }.sorted { ($1.value.count, $0.key) < ($0.value.count, $1.key) }
            .prefix(ExtractoraX.maximoEtiquetasEnUso).map(\.key)
    }

    private func anotado(_ respuesta: Respuesta, en elemento: ElementoX, categorias: [String]) -> MarcadorBridaX {
        var marcador = elemento.marcador ?? .nuevo(ahora: ahora())
        switch respuesta {
        case let .propuesta(propuesta):
            marcador.tema = propuesta.tema
            marcador.resumen = propuesta.resumen
            if !marcador.etiquetasDePersona { marcador.etiquetas = propuesta.etiquetas }
            // Si ha elegido una categoría, va a ella: una colección con el mismo nombre sería la misma cosa dos veces.
            elegidas[elemento.id] = categorias.contains { $0 == propuesta.coleccion } ? nil : propuesta.coleccion
            marcador.entidades = propuesta.entidades.map { nueva in
                guard let previa = marcador.entidades.first(where: { $0.clave == nueva.clave }), previa.comprobada else { return nueva }
                // Lo que ya confirmó su fuente manda sobre lo que diga el modelo. GitHub no distingue un motor de otro
                // programa: ahí sí lo precisa él.
                var entidad = previa
                entidad.evidencia = nueva.evidencia
                if entidad.tipo != .tecnica { entidad.nombre = nueva.nombre }
                if entidad.tipo == .herramienta { entidad.tipo = nueva.tipo }
                return entidad
            }
            marcador.intentos = 0
            marcador.investigacion = Self.terminada(marcador)
        case .rechazada:
            marcador.investigacion = .descartada
        case .ilegible:
            marcador.intentos += 1
            if marcador.intentos >= Self.maximoIntentos { marcador.investigacion = .error }
        case .ocupado, .apagado, .averia:
            break
        }
        return marcador
    }

    private func conError(_ elemento: ElementoX) -> MarcadorBridaX {
        var marcador = elemento.marcador ?? .nuevo(ahora: ahora())
        marcador.investigacion = .error
        return marcador
    }

    /// Completa si todo lo que enlaza existe; a medias si algo no se encontró o aún no se ha podido comprobar.
    private static func terminada(_ marcador: MarcadorBridaX) -> EstadoInvestigacion {
        marcador.entidades.allSatisfy { !$0.enlazada || $0.comprobada } ? .completa : .parcial
    }
}

private extension ElementoX {
    /// Las mismas publicaciones, con el mismo texto y los mismos enlaces.
    func diceLoMismo(que otro: ElementoX) -> Bool { raiz == otro.raiz && respuestas == otro.respuestas }

    func con(_ marcador: MarcadorBridaX, ahora: Date) -> ElementoX {
        var copia = self
        copia.marcador = marcador
        copia.marcador?.actualizado = ahora
        return copia
    }
}
