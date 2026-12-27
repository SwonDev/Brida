//
//  ArranqueHarnessChat.swift — cableado real del chat: harnesses aptos, servidor MCP y decisor de confirmaciones.
//
//  Solo la vista del Asistente llama a `paraEsteMac()` (ventana principal) o `paraVentana()` (cada ventana de Chat). En compilaciones DEBUG hay ganchos de E2E
//  (argumentos de lanzamiento) para una instancia propia del gestor y un almacén de claves en fichero
//  de scratch. Fuera de DEBUG no existen: el arranque usa el Llavero y el endpoint de producción.
//

import Foundation
import GestorModelosCore

@MainActor
enum InstanciaCompartidaChatVLM {
    static var valor: AlmacenChatVLM?
}

extension ConfirmadorAccionAsistente {
    /// El de esta app, con su servidor de herramientas y la clave que solo tiene ella. Nil si esta copia no lo lleva o no puede firmar.
    @MainActor
    static func deEsteMac() -> ConfirmadorAccionAsistente? {
        var almacenClaves: any AlmacenClaveFirmaBrida = LlaveroDecisionEd25519.predeterminado()
        var recursos: URL? = Bundle.main.resourceURL
        #if DEBUG
        if let directorio = ModoE2EAsistente.almacenClaves { almacenClaves = AlmacenClavesArchivoE2E(directorio: directorio) }
        if let paquete = ModoE2EAsistente.recursosMCP { recursos = paquete }
        #endif
        var servidorBase = CatalogoHarnessChat.servidorMCPBrida(carpeta: CatalogoHarnessChat.carpetaPaqueteMCP(recursos: recursos))
        #if DEBUG
        // Un endpoint de prueba sin un almacén de ranura no arranca: evita que una E2E escriba en los datos reales.
        let directorioDatosE2E = ModoE2EAsistente.directorioDatos
        if ModoE2EAsistente.endpointOmp != nil && directorioDatosE2E == nil {
            servidorBase = nil
        } else if let base = servidorBase {
            var entorno = base.entorno
            if let directorioDatosE2E {
                entorno["BRIDA_ASISTENTE_DIR"] = directorioDatosE2E
            }
            // El abridor de E2E se fija a la app de pruebas para que cada brida:// llegue a esta ranura.
            if let abrir = ModoE2EAsistente.abrir {
                entorno["BRIDA_ABRIR"] = abrir
            }
            servidorBase = ServidorMCPBrida(python: base.python, carpetaPaquete: base.carpetaPaquete,
                                            entorno: entorno)
        }
        #endif
        guard let servidorBase else { return nil }
        let firmante = FirmanteDecisionEd25519(almacen: almacenClaves)
        if let clave = try? firmante.clavePublica() {
            return ConfirmadorAccionAsistente(firmante: firmante, servidor: servidorBase.conClavePublica(hex: FirmanteDecisionEd25519.hex(clave)))
        }
        return nil
    }
}

extension AlmacenChatVLM {
    /// Almacén de la ventana principal del chat: uno solo para toda la app.
    @MainActor
    static func paraEsteMac(casa: String = NSHomeDirectory()) -> AlmacenChatVLM {
        if casa == NSHomeDirectory(), let compartido = InstanciaCompartidaChatVLM.valor {
            return compartido
        }
        let almacen = construir(casa: casa)
        if casa == NSHomeDirectory() { InstanciaCompartidaChatVLM.valor = almacen }
        return almacen
    }

    /// Almacén propio de una ventana de Chat: escribir, enviar o cambiar de conversación en una
    /// ventana no altera las demás ni la principal.
    @MainActor
    static func paraVentana(transporte: (any TransporteChat)? = nil,
                            repositorio: (any RepositorioConversacionesVLM)? = nil) -> AlmacenChatVLM {
        // Dos ventanas con una conversación nueva no comparten lo que se escribe en ella.
        construir(casa: NSHomeDirectory(), transporte: transporte, repositorio: repositorio, claveNueva: "ventana-\(UUID().uuidString)")
    }

    @MainActor
    private static func construir(casa: String, transporte: (any TransporteChat)? = nil,
                                  repositorio: (any RepositorioConversacionesVLM)? = nil,
                                  claveNueva: String = BorradoresConversacionVLM.nueva) -> AlmacenChatVLM {
        let confirmador = ConfirmadorAccionAsistente.deEsteMac()
        var transporteDirecto: any TransporteChat = TransporteModeloDirectoVLM()
        if let transporte { transporteDirecto = transporte }
        #if DEBUG
        if transporte == nil, let modo = ModoE2EAsistente.servicioDirecto {
            transporteDirecto = TransporteServicioDirectoE2E(modo: modo)
        }
        #endif
        let repositorioConversaciones: any RepositorioConversacionesVLM = repositorio ?? DirectorioConversacionesVLM()
        let borradores: BorradoresConversacionVLM? = repositorio == nil ? .compartidos : nil
        // Con otro transporte no hay modelo de verdad al que pedirle un título.
        var titular: GeneradorTituloChat?
        if transporte == nil { titular = { peticion in try await TituloChat.pedir(peticion, endpoint: Self.endpointOmp()) } }
        return AlmacenChatVLM(transporte: transporteDirecto, repositorio: repositorioConversaciones,
                              harnessesAptos: CatalogoHarnessChat.aptos { _ in CatalogoHarnessChat.programaOmp() != nil },
                              modoDeSerie: { HarnessChat.deSerie(en: DefaultsDePrueba.paraProceso()) },
                              endpointOpenAIOmp: Self.endpointOmp(),
                              fichaOmp: { fichaOmp($0, casa: casa) },
                              confirmador: confirmador, servidorMCP: confirmador?.servidor, buscadorInternet: BackendCliente(),
                              borradores: borradores, claveNueva: claveNueva, titular: titular)
    }

    /// El servidor común de chat de Brida: carga el modelo que se le pide sin cortar a otro que esté respondiendo.
    /// La copia de pruebas nunca habla con él: usa el suyo o se queda sin sesión de omp.
    static func endpointOmp(bundle: String = Bundle.main.bundleIdentifier ?? "",
                            argumentos: [String] = CommandLine.arguments) -> String? {
        guard GuardiaUI.esBundleDePruebas(bundle) else { return ServidorGestor.vigente().url.absoluteString }
        #if DEBUG
        return ModoE2EAsistente.endpointOmpE2E(bundle: bundle, argumentos: argumentos)
        #else
        return nil
        #endif
    }

    /// Lo que el catálogo de Brida dice de `modelo`: su ventana, si ve imágenes y si se le puede decir cuánto pensar.
    static func fichaOmp(_ modelo: String, casa: String) -> ModeloSesionOmp {
        let catalogo = URL(fileURLWithPath: casa, isDirectory: true).appending(path: ".minimax/modelos-locales.json")
        let suya = ConectorHarnesses.modelos(en: catalogo).first { $0.idBackend == modelo }
        return ModeloSesionOmp(id: modelo, contexto: suya?.contexto, vision: suya?.vision ?? false,
                               razona: ConectorHarnesses.conNivelDeRazonamiento(en: catalogo).contains(modelo))
    }
}

#if DEBUG
/// Ganchos de E2E. Existen solo en DEBUG y, además, solo si el bundle es de pruebas (`GuardiaUI`).
/// Un debug normal ignora `--e2e-*`: un argumento no puede apuntar a un paquete ajeno ni a un almacén de claves.
enum ModoE2EAsistente {
    /// Valor de un argumento `--clave=valor`, solo si el bundle es de pruebas. Pura: se prueba sin lanzar la app.
    static func valor(_ clave: String, bundle: String = Bundle.main.bundleIdentifier ?? "",
                      argumentos: [String] = CommandLine.arguments) -> String? {
        guard GuardiaUI.esBundleDePruebas(bundle) else { return nil }
        return ArgumentosCaptura.valor(clave, en: argumentos)
    }

    /// El endpoint de omp de E2E solo puede ser local: nunca se envía una petición fuera de este Mac.
    static func endpointOmpE2E(bundle: String = Bundle.main.bundleIdentifier ?? "",
                               argumentos: [String] = CommandLine.arguments) -> String? {
        guard let endpoint = valor("e2e-endpoint-omp", bundle: bundle, argumentos: argumentos),
              CatalogoHarnessChat.esLoopback(endpoint) else { return nil }
        return endpoint
    }

    static var endpointOmp: String? { endpointOmpE2E() }
    static var servicioDirecto: ModoServicioDirectoE2E? {
        servicioDirecto(bundle: Bundle.main.bundleIdentifier ?? "", argumentos: CommandLine.arguments)
    }

    static func servicioDirecto(bundle: String, argumentos: [String]) -> ModoServicioDirectoE2E? {
        guard GuardiaUI.esBundleDePruebas(bundle),
              let valor = ArgumentosCaptura.valor("e2e-servicio-directo", en: argumentos) else { return nil }
        return ModoServicioDirectoE2E(rawValue: valor)
    }

    static var almacenClaves: URL? {
        valor("e2e-almacen-claves").map { URL(fileURLWithPath: $0, isDirectory: true) }
    }
    static var recursosMCP: URL? {
        valor("e2e-recursos-mcp").map { URL(fileURLWithPath: $0, isDirectory: true) }
    }
    static var directorioDatos: String? { directorioDatosE2E() }

    /// El almacén E2E solo puede apuntar a la carpeta `almacen` de una ranura de pruebas existente.
    static func directorioDatosE2E(
        bundle: String = Bundle.main.bundleIdentifier ?? "",
        argumentos: [String] = CommandLine.arguments,
        entorno: [String: String] = ProcessInfo.processInfo.environment
    ) -> String? {
        guard let ruta = valor("e2e-directorio-datos", bundle: bundle, argumentos: argumentos) else { return nil }
        let url = URL(fileURLWithPath: ruta, isDirectory: true).standardizedFileURL
        let raizRanuras = URL(fileURLWithPath: AlmacenBrida.prefijoDeRanuras(entorno: entorno),
                              isDirectory: true).standardizedFileURL
        let carpetaRanura = url.deletingLastPathComponent()
        guard ruta == url.path,
              carpetaRanura.deletingLastPathComponent() == raizRanuras,
              let ranura = Int(carpetaRanura.lastPathComponent), (1...12).contains(ranura),
              url.lastPathComponent == "almacen" else { return nil }
        return ruta
    }
    static var abrir: String? { valor("e2e-abrir") }
}

/// Almacén de claves en ficheros 0600 dentro de un directorio de scratch. Solo para E2E en DEBUG.
nonisolated struct AlmacenClavesArchivoE2E: AlmacenClaveFirmaBrida {
    let directorio: URL

    func leer(slot: String) throws -> Data? {
        let archivo = directorio.appendingPathComponent(slot)
        guard FileManager.default.fileExists(atPath: archivo.path) else { return nil }
        return try Data(contentsOf: archivo)
    }

    func leerConAutorizacion(slot: String) async throws -> Data? { try leer(slot: slot) }

    func guardar(_ datos: Data, slot: String) throws {
        try FileManager.default.createDirectory(at: directorio, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let archivo = directorio.appendingPathComponent(slot)
        try datos.write(to: archivo, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: archivo.path)
    }

    func borrar(slot: String) throws {
        try? FileManager.default.removeItem(at: directorio.appendingPathComponent(slot))
    }
}

enum ModoServicioDirectoE2E: String, Sendable, Equatable {
    case error
    case iniciando
}

/// Transporte directo de prueba para estados visuales. Solo se construye en DEBUG y en un bundle de
/// pruebas, anuncia un único modelo pequeño y solo contacta el servicio de arranque fijado a loopback.
actor TransporteServicioDirectoE2E: TransporteChat, ServicioModeloVLM {
    private let modo: ModoServicioDirectoE2E
    private let sesion: URLSession

    init(modo: ModoServicioDirectoE2E) {
        self.modo = modo
        let configuracion = URLSessionConfiguration.ephemeral
        configuracion.connectionProxyDictionary = [:]
        configuracion.httpCookieStorage = nil
        configuracion.httpShouldSetCookies = false
        configuracion.httpCookieAcceptPolicy = .never
        configuracion.urlCache = nil
        configuracion.urlCredentialStorage = nil
        configuracion.requestCachePolicy = .reloadIgnoringLocalCacheData
        sesion = URLSession(configuration: configuracion)
    }

    nonisolated static func modeloPermitido(_ modelo: String) -> Bool { modelo == "qwen3.5-0.8b" }

    func estadoServicio() async throws -> EstadoServicioVLM {
        try Self.decodificarEstado(#"{"version_contrato":1,"estado":"parado","modelos":[{"id":"qwen3.5-0.8b","nombre":"Qwen3.5 0.8B"}]}"#)
    }

    func iniciarServicio(modelo: String) async throws -> EstadoServicioVLM {
        guard Self.modeloPermitido(modelo) else {
            throw ErrorChatVLM.detalle(TextosZona02a.t("zona02a.asistentearranqueharnesschatswif.001"))
        }
        guard let url = URL(string: "http://127.0.0.1:62128/v1/servicio/iniciar") else {
            throw ErrorChatVLM.detalle(TextosZona02a.t("zona02a.asistentearranqueharnesschatswif.002"))
        }
        var peticion = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData,
                                  timeoutInterval: modo == .error ? 5 : 180)
        peticion.httpMethod = "POST"
        peticion.httpBody = try JSONEncoder().encode(EntradaIniciarVLM(modelo: modelo))
        peticion.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let (datos, respuesta) = try await sesion.data(for: peticion)
        guard (respuesta as? HTTPURLResponse)?.statusCode == 200 else {
            throw ErrorChatVLM.detalle(TextosZona02a.t("zona02a.asistentearranqueharnesschatswif.003"))
        }
        return try JSONDecoder().decode(EstadoServicioVLM.self, from: datos)
    }

    func pararServicio() async throws -> EstadoServicioVLM { try await estadoServicio() }

    nonisolated func responder(_ solicitud: SolicitudChatVLM) -> AsyncThrowingStream<EventoChatVLM, Error> {
        AsyncThrowingStream { continuacion in
            continuacion.finish(throwing: ErrorChatVLM.detalle(TextosZona02a.t("zona02a.asistentearranqueharnesschatswif.004")))
        }
    }

    func detener() async { sesion.invalidateAndCancel() }

    nonisolated private static func decodificarEstado(_ json: String) throws -> EstadoServicioVLM {
        try JSONDecoder().decode(EstadoServicioVLM.self, from: Data(json.utf8))
    }
}
#endif
