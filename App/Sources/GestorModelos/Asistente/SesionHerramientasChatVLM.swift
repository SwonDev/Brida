//
//  SesionHerramientasChatVLM.swift — la sesión con las herramientas de Brida de un chat: prepararla, usarla y soltarla
//
//  Se prepara al abrir el Asistente, sin cargar el modelo, y se cierra al salir o tras un rato sin usarla. Si no se
//  puede, dice por qué: el chat contesta entonces sin herramientas y lo explica, y vuelve a ellas en cuanto están.
//

import Foundation
import GestorModelosCore
import Observation

/// Por qué el chat contesta sin las herramientas de Brida aunque la persona las tenga elegidas.
enum MotivoSinHerramientas: Equatable, Sendable {
    /// Aún se están preparando.
    case preparando
    /// Falta OMP, el programa que las usa.
    case faltaPrograma
    /// Esta copia de Brida no lleva su servidor de herramientas o no puede firmar.
    case faltaServidor
    /// El servidor de modelos no contesta o no tiene ninguno.
    case sinModelos
    /// OMP no arrancó o no llegó a tener las herramientas.
    case noArranca
    /// El modelo elegido no lo sirve el servidor de modelos.
    case modelo
    /// Esta copia de Brida no entiende su catálogo de herramientas.
    case catalogo

    private var clave: String {
        switch self {
        case .preparando: "preparando"
        case .faltaPrograma: "falta-programa"
        case .faltaServidor: "falta-servidor"
        case .sinModelos: "sin-modelos"
        case .noArranca: "no-arranca"
        case .modelo: "modelo"
        case .catalogo: "catalogo"
        }
    }

    /// Lo que lee la persona, en una línea.
    var texto: String { TextosZona02a.t("chat.sin-herramientas.\(clave)") }
    /// Lo mismo para el modelo, que tiene que saber decirlo si le preguntan.
    var paraElModelo: String { TextosZona02a.t("chat.sistema.motivo.\(clave)") }
}

/// Lo que hace falta para abrir la sesión de una conversación. Si cambia algo, la sesión se rehace.
struct PeticionSesionHerramientas: Equatable {
    let conversacion: UUID
    /// Modelo con el que arranca; cambiarlo después no rehace nada.
    let modelo: String
    /// Las de la persona elegida; `nil` son todas.
    let herramientas: [String]?
    let ajustes: AjustesSesionOmp
    /// Lo que ya ha entrado en la conversación. No rehace la sesión: se le anota.
    var marcas: Set<MarcaSesionAsistente> = []
    /// Ya se han dicho cosas: una sesión nueva las recibe reenviadas y no sabe si alguna es de la persona.
    var empezada = false
    /// Se está hablando y contesta Sherry, que tiene su propio servidor.
    var hablada: ModeloDeVoz?

    func pideLoMismo(que otra: Self) -> Bool {
        conversacion == otra.conversacion && herramientas == otra.herramientas && ajustes == otra.ajustes && hablada == otra.hablada
    }
}

@Observable
@MainActor
final class SesionHerramientasChatVLM {
    enum Estado: Equatable {
        case sinPreparar
        case preparando
        case listas
        case sin(MotivoSinHerramientas)
    }

    /// Quién dice qué modelos hay y cuánto se le espera.
    struct ServidorDeModelos {
        /// Los modelos que ofrece el servidor de esa dirección, o nada si no contesta.
        var modelos: (String?) async -> [String]? = { await SesionHerramientasChatVLM.modelosServidos(por: $0) }
        /// Lo que se le espera sin decir que no responde: al abrir Brida después de actualizarla siempre tarda unos segundos.
        var gracia = Duration.seconds(8)
        /// Entre un intento y el siguiente. Si sigue sin responder, cada vez más.
        var pausa = Duration.milliseconds(500)
    }

    /// De dónde sale todo lo que la sesión necesita del Mac.
    struct Entorno {
        /// Los programas que las pueden usar ahora: se mira cada vez, porque puede instalarse con el chat abierto.
        var aptos: () -> [HarnessChat] = { [] }
        /// Servidor local compatible con OpenAI. Se pregunta cada vez: puede cambiar de puerto con la app abierta.
        var endpoint: () -> String? = { nil }
        var servidorDeModelos = ServidorDeModelos()
        /// Lo que el catálogo dice de un modelo.
        var ficha: (String) -> ModeloSesionOmp = { ModeloSesionOmp(id: $0) }
        var servidor: ServidorMCPBrida?
        var programa: () -> CatalogoHarnessChat.ProgramaOmp? = { CatalogoHarnessChat.programaOmp() }
        /// Sustituye a la sesión y a sus modelos en pruebas y capturas.
        var inyectado: (any TransporteChat)?
        var modelosInyectados: [String] = []
        var marcasInyectadas: Set<MarcaSesionAsistente> = []
    }

    /// Lo que se espera antes de contestar sin herramientas si aún se están preparando; suele bastar con dos segundos.
    static let paciencia = Duration.seconds(6)
    /// Lo mismo si lo que falta es que conteste el servidor de modelos: sin él no hay nadie que pueda responder.
    static let pacienciaServidor = Duration.seconds(20)
    static let normal = Duration.seconds(4)
    private static let pausaMaxima = Duration.seconds(15)
    /// Sin usarla este rato, se cierra: volver a prepararla cuesta dos segundos y tenerla abierta, memoria.
    static let reposo = Duration.seconds(600)

    private(set) var estado: Estado = .sinPreparar
    /// Lleva preparándose más de lo normal: solo entonces se le dice a la persona.
    private(set) var tarda = false
    @ObservationIgnored private var esperandoServidor = false
    /// Los modelos que se pueden usar con herramientas: los que sirve el servidor de modelos de Brida.
    private(set) var modelos: [String] = []
    private(set) var aptos: [HarnessChat]

    @ObservationIgnored private let entorno: Entorno
    @ObservationIgnored private var sesion: TransporteSesionHarness?
    @ObservationIgnored private var peticion: PeticionSesionHerramientas?
    @ObservationIgnored private var carpeta: RutaDeBrida?
    @ObservationIgnored private var preparacion: Task<Void, Never>?
    @ObservationIgnored private var tareaReposo: Task<Void, Never>?
    @ObservationIgnored private var cierre: Task<Void, Never>?

    init(_ entorno: Entorno) {
        self.entorno = entorno
        aptos = entorno.aptos()
    }

    /// Si a ese modelo se le pueden enseñar imágenes.
    func ve(_ modelo: String) -> Bool { entorno.ficha(modelo).vision }

    /// Los tokens que caben en su ventana, si el catálogo lo dice.
    func contexto(_ modelo: String) -> Int? { entorno.ficha(modelo).contexto }

    var motivo: MotivoSinHerramientas? { if case let .sin(motivo) = estado { motivo } else { nil } }

    // MARK: - Preparar

    /// Lee qué modelos hay y deja abierta la sesión que se pida; se pregunta cuál cuando ya se sabe con qué modelos se
    /// cuenta. Repetirlo con lo mismo no hace nada.
    func preparar(_ pedir: @escaping () -> PeticionSesionHerramientas?) async {
        if let preparacion { await preparacion.value }
        if estado == .listas, let pedida = pedir(), vale(para: pedida) { return }
        guard !Task.isCancelled else { return }
        let tarea = Task { await prepararAhora(pedir) }
        preparacion = tarea
        let aviso = Task {
            do { try await Task.sleep(for: Self.normal) } catch { return }
            tarda = true
        }
        await tarea.value
        aviso.cancel()
        tarda = false
        if preparacion == tarea { preparacion = nil }
    }

    /// Lo mismo, pero sin hacer esperar más de la cuenta a quien ya ha pulsado Enviar: si tarda, sigue por detrás.
    func prepararConPaciencia(_ pedir: @escaping () -> PeticionSesionHerramientas?) async {
        let (fin, avisa) = AsyncStream<Void>.makeStream()
        Task { await preparar(pedir); avisa.finish() }
        let plazo = Task {
            try? await Task.sleep(for: Self.paciencia)
            if esperandoServidor { try? await Task.sleep(for: Self.pacienciaServidor - Self.paciencia) }
            avisa.finish()
        }
        for await _ in fin {}
        plazo.cancel()
    }

    private func prepararAhora(_ pedir: () -> PeticionSesionHerramientas?) async {
        if estado != .listas || modelos.isEmpty { estado = .preparando }
        aptos = entorno.aptos()
        guard aptos.contains(.omp) else { return fallar(.faltaPrograma) }
        guard entorno.inyectado == nil else {
            modelos = entorno.modelosInyectados
            estado = modelos.isEmpty ? .sin(.sinModelos) : .listas
            return
        }
        modelos = await esperarModelos()
        // Se ha cerrado el chat: no se sabe si el servidor contesta, así que no se dice que no.
        guard !Task.isCancelled else { return estado = .sinPreparar }
        guard !modelos.isEmpty else { return fallar(.sinModelos) }
        guard entorno.servidor != nil else { return fallar(.faltaServidor) }
        guard let nueva = pedir() else { return estado = .sinPreparar }
        do {
            try await abrir(nueva).preparar()
            estado = .listas
            programarReposo()
        } catch {
            soltar()
            guard !Task.isCancelled else { return estado = .sinPreparar }
            fallar(.noArranca)
        }
    }

    private func fallar(_ motivo: MotivoSinHerramientas) { estado = .sin(motivo) }

    /// Los modelos del servidor. Si aún no contesta, le da un rato antes de darlo por parado.
    private func esperarModelos() async -> [String] {
        esperandoServidor = true
        defer { esperandoServidor = false }
        let limite = ContinuousClock.now + entorno.servidorDeModelos.gracia
        while true {
            if let servidos = await entorno.servidorDeModelos.modelos(entorno.endpoint()) { return servidos }
            guard ContinuousClock.now < limite else { return [] }
            do { try await Task.sleep(for: entorno.servidorDeModelos.pausa) } catch { return [] }
        }
    }

    /// Espera a que el servidor vuelva a tener modelos, cada vez con más calma. Falso si se deja de esperar.
    func vuelveElServidor() async -> Bool {
        var pausa = entorno.servidorDeModelos.pausa
        while true {
            pausa = min(pausa * 2, Self.pausaMaxima)
            do { try await Task.sleep(for: pausa) } catch { return false }
            if await entorno.servidorDeModelos.modelos(entorno.endpoint())?.isEmpty == false { return !Task.isCancelled }
        }
    }

    private func vale(para nueva: PeticionSesionHerramientas) -> Bool {
        if entorno.inyectado != nil { return true }
        return sesion != nil && peticion?.pideLoMismo(que: nueva) == true && carpeta?.seHaMudado == false
    }

    /// La sesión de esa conversación: la que hay si pide lo mismo, o una nueva. La anterior se cierra: cada conversación
    /// tiene la suya y no comparte contexto con otra.
    private func abrir(_ nueva: PeticionSesionHerramientas) throws -> TransporteSesionHarness {
        if let sesion, vale(para: nueva) { return sesion }
        guard let servidorBase = entorno.servidor else { throw ErrorSesionHarness.sinHerramientas }
        guard let endpoint = nueva.hablada?.url ?? entorno.endpoint() else { throw ErrorSesionHarness.sinHerramientas }
        guard CatalogoHarnessChat.esLoopback(endpoint) else { throw ErrorSesionHarness.sinHerramientas }
        guard let programa = entorno.programa() else { throw ErrorSesionHarness.arranqueFallido }
        soltar()
        _ = Self.barrido
        let fichas = nueva.hablada.map { [ModeloSesionOmp(id: $0.id, contexto: $0.contexto)] }
            ?? (modelos.contains(nueva.modelo) ? modelos : modelos + [nueva.modelo]).map(entorno.ficha)
        let destino = AgenteOmpAislado.carpetaSesion(base: Self.baseAgentes)
        let instrucciones = try AgenteOmpAislado.preparar(
            en: destino, servidor: servidorBase.conHerramientasPersona(nueva.herramientas), urlModelo: endpoint,
            modelos: fichas, ajustes: nueva.ajustes)
        if nueva.empezada { try MarcaSesionAsistente.privado.poner(en: destino) }
        let abierta = TransporteSesionHarness(configuracion: ConfiguracionSesionOmp(
            binario: programa.ruta, carpetaTrabajo: destino.path, modelo: nueva.modelo,
            entorno: ArgumentosSesionOmp.entorno(origen: ProcessInfo.processInfo.environment, agenteDir: destino.path,
                                                 carpetaOmp: AgenteOmpAislado.carpetaOmp(base: Self.baseAgentes).path,
                                                 dirBun: programa.dirBun),
            instrucciones: instrucciones?.path, contexto: fichas.first { $0.id == nueva.modelo }?.contexto,
            razonan: Set(fichas.filter(\.razona).map(\.id)), conHerramientas: nueva.herramientas != []))
        sesion = abierta
        peticion = nueva
        carpeta = RutaDeBrida(destino)
        return abierta
    }

    /// Transporte del turno, con el modelo elegido ya puesto.
    func transporte(_ nueva: PeticionSesionHerramientas) async throws -> any TransporteChat {
        if let inyectado = entorno.inyectado { return inyectado }
        let suya = try abrir(nueva)
        // Antes de mandar nada: si no se pueden anotar, no se usan las herramientas.
        if let carpeta {
            for marca in nueva.marcas { try marca.poner(en: carpeta.wrappedValue) }
            if !nueva.marcas.contains(.vivaVoz) { try MarcaSesionAsistente.vivaVoz.quitar(en: carpeta.wrappedValue) }
        }
        await suya.usar(modelo: nueva.modelo)
        programarReposo()
        return suya
    }

    /// Si la conversación ya tiene esa marca; también la pone el servidor.
    func tiene(_ marca: MarcaSesionAsistente) -> Bool {
        entorno.marcasInyectadas.contains(marca) || carpeta.map { marca.puesta(en: $0.wrappedValue) } ?? false
    }

    /// Deja leído lo que es igual en todas las conversaciones; con el modelo apagado, lo enciende. Dice si ha contestado.
    @discardableResult
    func calentar(modelo: String, razonamiento: RazonamientoVLM) async -> Bool {
        guard estado == .listas, modelos.contains(modelo) || peticion?.hablada?.id == modelo else { return false }
        return await sesion?.calentar(modelo: modelo, razonamiento: razonamiento) ?? false
    }

    /// La sesión falló a mitad: se cierra y se cuenta como que no arranca hasta volver a prepararla.
    func anotarFallo() {
        soltar()
        fallar(.noArranca)
    }

    #if DEBUG
    /// Para fotografiar una preparación que tarda.
    func mostrarPreparando() {
        estado = .preparando
        tarda = true
    }
    #endif

    // MARK: - Soltar

    /// Desvincula la sesión de forma síncrona y la cierra en segundo plano. Así una nueva, creada enseguida, nunca puede
    /// ser cerrada por error por la antigua.
    func soltar() {
        tareaReposo?.cancel()
        guard let anterior = sesion else { return }
        let suya = carpeta?.wrappedValue
        sesion = nil
        peticion = nil
        carpeta = nil
        if estado == .listas { estado = .sinPreparar }
        cierre = Task {
            await anterior.cerrar()
            // Guarda las instrucciones de la persona y no sirve para la siguiente: cada sesión escribe la suya.
            if let suya { try? FileManager.default.removeItem(at: suya) }
        }
    }

    func cerrar() async {
        preparacion?.cancel()
        soltar()
        await cierre?.value
    }

    private func programarReposo() {
        tareaReposo?.cancel()
        tareaReposo = Task { [weak self] in
            guard await Self.reposar(Self.reposo, trabaja: { await self?.sesion?.trabajando ?? false }) else { return }
            self?.soltar()
        }
    }

    /// Espera ese rato sin uso. Una respuesta larga, con una carga o una generación por medio, puede durar más y no se corta.
    static func reposar(_ rato: Duration, trabaja: () async -> Bool) async -> Bool {
        repeat {
            do { try await Task.sleep(for: rato) } catch { return false }
        } while await trabaja()
        return !Task.isCancelled
    }

    // MARK: - Mac

    /// Raíz de la instancia (`AlmacenBrida.base`): en producción es Application Support/Brida;
    /// en ranuras y pruebas, su propio contenedor. Así ninguna prueba escribe en el almacén real.
    private static var baseAgentes: URL {
        #if DEBUG
        if let directorioDatos = ModoE2EAsistente.directorioDatos {
            return URL(fileURLWithPath: directorioDatos, isDirectory: true).appendingPathComponent("agente-omp", isDirectory: true)
        }
        #endif
        return AlmacenBrida.base().appendingPathComponent("asistente/agente-omp", isDirectory: true)
    }

    /// Una vez por Brida abierta, antes de su primera sesión.
    private static let barrido: Void = AgenteOmpAislado.barrerAbandonadas(base: baseAgentes)

    /// Modelos que ofrece el servidor de chat (`GET /v1/models`). Nada si no contesta.
    private nonisolated static func modelosServidos(por endpoint: String?) async -> [String]? {
        guard let endpoint, let url = URL(string: endpoint + "/models") else { return nil }
        var peticion = URLRequest(url: url)
        peticion.timeoutInterval = 3
        do {
            let (datos, respuesta) = try await URLSession.shared.data(for: peticion)
            guard (respuesta as? HTTPURLResponse)?.statusCode == 200,
                  let objeto = try JSONSerialization.jsonObject(with: datos) as? [String: Any],
                  let lista = objeto["data"] as? [[String: Any]] else { return nil }
            return lista.compactMap { $0["id"] as? String }
        } catch { return nil }
    }
}
