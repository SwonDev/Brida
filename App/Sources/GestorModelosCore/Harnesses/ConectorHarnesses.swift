//
//  ConectorHarnesses.swift — un harness detectado queda conectado sin abrir Brida
//
//  Lo llama la barra en cada pasada. Es barato: mira si existen los ejecutables y lee dos archivos. Solo añade
//  lo que falta; ante una configuración ajena deja un aviso y no escribe.
//

import Foundation

public struct AvisoHarness: Identifiable, Sendable, Equatable {
    /// Clave estable: si la persona descarta el aviso, no vuelve a salir por el mismo motivo.
    public let id: String
    public let texto: String

    public init(id: String, texto: String) {
        self.id = id
        self.texto = texto
    }
}

public struct RevisionHarnesses: Sendable, Equatable {
    public struct Conectado: Sendable, Equatable {
        public let harness: String
        public let modelo: String

        public init(harness: String, modelo: String) {
            self.harness = harness
            self.modelo = modelo
        }
    }

    public var conectados: [Conectado] = []
    public var avisos: [AvisoHarness] = []

    public init(conectados: [Conectado] = [], avisos: [AvisoHarness] = []) {
        self.conectados = conectados
        self.avisos = avisos
    }
}

public struct ConectorHarnesses: Sendable {
    /// Su configuración ya la escribe el backend cada vez que cambia el catálogo de modelos.
    static let sincronizadosPorBackend: Set<String> = ["mcode", "omp", "gentle-shell"]

    let almacen: AlmacenPerfilesHarness
    private let localizador: LocalizadorHarness
    private let catalogoModelos: URL
    private let control: URL
    private let carpetaEstado: URL

    /// `control` es el `modelos-control` de la app y `carpetaEstado`, donde el backend publica el puerto de su API.
    public init(almacen: AlmacenPerfilesHarness, localizador: LocalizadorHarness, catalogoModelos: URL,
                control: URL, carpetaEstado: URL) {
        self.almacen = almacen
        self.localizador = localizador
        self.catalogoModelos = catalogoModelos
        self.control = control
        self.carpetaEstado = carpetaEstado
    }

    public func revisar() -> RevisionHarnesses {
        RegistroHarnesses.intentar("terminar de borrar una desconexión") { try almacen.limpiarRetiradas() }
        let modelos = leerModelos()
        guard let recomendado = modeloRecomendado(entre: modelos) else { return RevisionHarnesses() }
        let decisiones: DecisionesHarness
        do {
            decisiones = try almacen.decisiones()
        } catch {
            RegistroHarnesses.anotar("leer las conexiones guardadas", error)
            return RevisionHarnesses(avisos: [Self.avisoDecisionesIlegibles])
        }
        var revision = RevisionHarnesses()

        for harness in CatalogoHarnesses.todos where esCandidato(harness, decisiones: decisiones) {
            do {
                if try almacen.estaConectado(harness.id) {
                    guard let conexion = decisiones.conexiones[harness.id] else { continue }
                    if conexion.automatica, !modelos.contains(where: { $0.idBackend == conexion.modelo.idBackend }) {
                        try conectar(harness, con: recomendado, anterior: conexion.api, en: &revision)
                    } else if let anterior = conexion.api,
                              try ApiUnificadaHarness.vigente(control: control, carpetaEstado: carpetaEstado,
                                                              anterior: anterior) != anterior {
                        // Brida cambió de sitio o su API de puerto: el modelo y quién lo eligió siguen igual.
                        try escribir(harness, modelo: conexion.modelo, automatica: conexion.automatica, anterior: anterior)
                    } else if let mudado = try servidorMudado(harness, conexion: conexion) {
                        try escribir(harness, modelo: conexion.modelo, automatica: conexion.automatica, anterior: nil,
                                     servidor: mudado)
                    }
                } else if try yaLoConectaElBackend(harness) {
                    continue
                } else {
                    try conectar(harness, con: recomendado, en: &revision)
                }
            } catch ErrorConfiguracionReversible.noHayCambios, ErrorConfiguracionArchivoPerfil.sinCambios {
                continue
            } catch ErrorAlmacenPerfilesHarness.ocupado, ErrorConfiguracionReversible.cambioConcurrente,
                    ErrorConfiguracionArchivoPerfil.cambioConcurrente {
                continue // Otra escritura en curso: se vuelve a mirar en la próxima pasada.
            } catch {
                revision.avisos.append(avisoSinConectar(harness, error: error))
            }
        }
        revision.avisos.removeAll { decisiones.avisosDescartados.contains($0.id) }
        return revision
    }

    /// La persona ya lo sabe: el mismo aviso no vuelve a salir.
    public func descartar(_ aviso: String) throws { try almacen.descartarAviso(aviso) }

    // MARK: Decisiones

    private func esCandidato(_ harness: HarnessDefinicion, decisiones: DecisionesHarness) -> Bool {
        harness.conexion.esConectable && !Self.sincronizadosPorBackend.contains(harness.id)
            && !decisiones.omitidos.contains(harness.id) && estaInstalado(harness)
    }

    func estaInstalado(_ harness: HarnessDefinicion) -> Bool {
        if let ejecutable = localizador.ejecutable(de: harness) {
            if harness.id == "pi-puro" { return !LocalizadorHarness.esPiDeGentleShell(ejecutable) }
            // El perfil de Gentle AI vive en el Pi que administra: sin ese Pi no hay dónde ponerlo.
            if harness.id == "gentle-ai" { return existe(".pi/agent") }
            return true
        }
        // El perfil de un agente se abre desde el terminal; en un editor, la app lee su propio archivo de ajustes.
        return harness.grupo == .editor && localizador.aplicacion(de: harness) != nil
    }

    /// Quien usaba Brida antes puede tener los modelos en OpenCode bajo el proveedor que mantiene el backend: otra
    /// conexión los repetiría. El backend ya no lo añade a nadie más.
    func yaLoConectaElBackend(_ harness: HarnessDefinicion) throws -> Bool {
        let ajustes = ".config/opencode/opencode.json"
        guard harness.id == "opencode", existe(ajustes) else { return false }
        let datos = try Data(contentsOf: almacen.hogar.appending(path: ajustes))
        do {
            let raiz = try JSONSerialization.jsonObject(with: datos, options: .json5Allowed) as? [String: Any]
            return (raiz?["provider"] as? [String: Any])?["local-herdr"] != nil
        } catch {
            return false // Un archivo que no se entiende lo rechaza y lo explica el intento de conexión.
        }
    }

    /// Dónde está ahora el gestor al que apunta la conexión, si ya no es donde dice el archivo.
    private func servidorMudado(_ harness: HarnessDefinicion, conexion: ConexionHarness) throws -> ServidorGestor? {
        guard conexion.api == nil else { return nil }
        let escrito: ServidorGestor
        if let guardado = conexion.servidor {
            escrito = guardado
        } else {
            // Una conexión anterior no dice a qué servidor iba: solo se sigue la que lleva escrito el común de fábrica.
            escrito = ServidorGestor(instancia: ServidorGestor.comun, puerto: ServidorGestor.deFabrica[ServidorGestor.comun]!.puerto)
            guard try yaEsta(harness, modelo: conexion.modelo, en: escrito) else { return nil }
        }
        let vigente = ServidorGestor.vigente(escrito.instancia, hogar: almacen.hogar)
        return vigente == escrito ? nil : vigente
    }

    /// ¿Dice el archivo justo lo que Brida escribiría para ese servidor?
    private func yaEsta(_ harness: HarnessDefinicion, modelo: ModeloPerfilHarness, en servidor: ServidorGestor) throws -> Bool {
        guard let perfil = try perfil(de: harness, modelo: modelo, anterior: nil, servidor: servidor) else { return false }
        do {
            _ = try almacen.preparar(harnessID: harness.id, perfil: perfil, respetandoEdiciones: true)
            return false
        } catch ErrorConfiguracionReversible.noHayCambios, ErrorConfiguracionArchivoPerfil.sinCambios {
            return true
        }
    }

    private func conectar(
        _ harness: HarnessDefinicion, con modelo: ModeloPerfilHarness, anterior: ApiUnificadaHarness? = nil,
        en revision: inout RevisionHarnesses
    ) throws {
        guard try escribir(harness, modelo: modelo, automatica: true, anterior: anterior) else { return }
        revision.conectados.append(.init(harness: harness.nombre, modelo: NombreModelo.presentable(modelo.nombre)))
    }

    @discardableResult
    private func escribir(
        _ harness: HarnessDefinicion, modelo: ModeloPerfilHarness, automatica: Bool, anterior: ApiUnificadaHarness?,
        servidor: ServidorGestor? = nil
    ) throws -> Bool {
        guard let perfil = try perfil(de: harness, modelo: modelo, anterior: anterior, servidor: servidor) else { return false }
        let plan = try almacen.preparar(harnessID: harness.id, perfil: perfil, respetandoEdiciones: true)
        try almacen.aplicar(plan, automatica: automatica)
        return true
    }

    /// `anterior` es lo que la conexión que se cambia lleva escrito de la API unificada. Sin `servidor`, va al común.
    func perfil(
        de harness: HarnessDefinicion, modelo: ModeloPerfilHarness, anterior: ApiUnificadaHarness?,
        servidor: ServidorGestor? = nil
    ) throws -> PerfilConfiguracionHarness? {
        let api = ApiUnificadaHarness.atiende(harness.protocolo)
            ? try ApiUnificadaHarness.vigente(control: control, carpetaEstado: carpetaEstado, anterior: anterior) : nil
        let servidor = servidor ?? ServidorGestor.vigente(hogar: almacen.hogar)
        return ConstructorPerfilHarness.construir(harness: harness, modelo: modelo, endpoint: servidor.url,
                                                  api: api, admiteHerramientas: true)
    }

    // MARK: Avisos

    private static var avisoDecisionesIlegibles: AvisoHarness {
        AvisoHarness(id: "decisiones", texto: TextosBrida.texto(
            "harness.aviso.decisiones-ilegibles",
            respaldo: "Brida no puede leer qué programas conectaste, así que no cambia ninguno."))
    }

    private func avisoSinConectar(_ harness: HarnessDefinicion, error: any Error) -> AvisoHarness {
        let esAjena: Bool = switch error {
        case ErrorFusionJSONC.claveOcupada, ErrorFusionJSONC.rutaIntermediaNoEsObjeto,
             ErrorConfiguracionArchivoPerfil.archivoAjeno, ErrorConfiguracionArchivoPerfil.perfilModificado,
             ErrorConfiguracionReversible.configuracionModificada: true
        default: false
        }
        return esAjena
            ? AvisoHarness(id: "ajena:\(harness.id)", texto: TextosBrida.texto(
                "harness.aviso.configuracion-propia",
                respaldo: "%@ ya tiene una configuración tuya. Brida no la ha tocado.", causa: harness.nombre))
            : AvisoHarness(id: "error:\(harness.id)", texto: TextosBrida.texto(
                "harness.aviso.sin-conectar",
                respaldo: "%@ no se ha podido conectar: %@",
                argumentos: [harness.nombre, error.localizedDescription]))
    }

    // MARK: Modelo recomendado

    /// El que la persona usa en OMP o, sin él, el que Brida usa cuando nadie ha elegido (`modelo_omision` en el backend):
    /// el de más peso, que es el más capaz de los que se instalaron porque caben; a igual peso, el primero por id.
    func modeloRecomendado(entre modelos: [ModeloPerfilHarness]) -> ModeloPerfilHarness? {
        if let id = modeloDeOMP(), let modelo = modelos.first(where: { $0.idBackend == id }) { return modelo }
        let pesos = Self.fichas(en: catalogoModelos).mapValues { ($0["pesos_gib"] as? NSNumber)?.doubleValue ?? 0 }
        return modelos.min { (-pesos[$0.idBackend, default: 0], $0.idBackend) < (-pesos[$1.idBackend, default: 0], $1.idBackend) }
    }

    /// `modelRoles.default` de OMP cuando apunta a un modelo local (`local-mcode/<id>[:<esfuerzo>]`).
    private func modeloDeOMP() -> String? {
        let ajustes = ".omp/agent/config.yml"
        guard existe(ajustes) else { return nil }
        let texto: String
        do {
            texto = try String(contentsOf: almacen.hogar.appending(path: ajustes), encoding: .utf8)
        } catch {
            RegistroHarnesses.anotar("leer el modelo elegido en OMP", error)
            return nil
        }
        guard let valor = ConfiguracionPropiaHarness.valor("default", delBloque: "modelRoles", yaml: texto),
              valor.hasPrefix("local-mcode/") else { return nil }
        return valor.dropFirst("local-mcode/".count).split(separator: ":").first.map(String.init)
    }

    func leerModelos() -> [ModeloPerfilHarness] { Self.modelos(en: catalogoModelos) }

    /// Los modelos de chat que sirve el gestor común, con la ventana de contexto que les da.
    public static func modelos(en catalogo: URL) -> [ModeloPerfilHarness] {
        fichas(en: catalogo).compactMap { id, ficha in
            guard ficha["ambiguo"] as? Bool != true,
                  let contexto = (ficha["ventana_harness"] ?? ficha["contexto"]) as? Int, contexto > 0 else { return nil }
            let nombre = (ficha["nombre"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? NombreModelo.visible(id).nombre
            return ModeloPerfilHarness(idBackend: id, nombre: nombre, contexto: contexto,
                                       vision: ficha["vision"] as? Bool ?? false)
        }.sorted { $0.idBackend < $1.idBackend }
    }

    /// Los modelos a los que se les puede decir cuánto pensar: el catálogo sabe cómo se le pide a cada uno.
    public static func conNivelDeRazonamiento(en catalogo: URL) -> Set<String> {
        Set(fichas(en: catalogo).filter { $0.value["razonamiento_plantilla"] is [String: Any] }.keys)
    }

    private static func fichas(en catalogo: URL) -> [String: [String: Any]] {
        guard FileManager.default.fileExists(atPath: catalogo.path) else { return [:] }
        do {
            let raiz = try JSONSerialization.jsonObject(with: Data(contentsOf: catalogo)) as? [String: Any] ?? [:]
            return ((raiz["modelos"] as? [String: Any]) ?? raiz).compactMapValues { $0 as? [String: Any] }
        } catch {
            RegistroHarnesses.anotar("leer el catálogo de modelos", error)
            return [:]
        }
    }

    private func existe(_ relativo: String) -> Bool {
        FileManager.default.fileExists(atPath: almacen.hogar.appending(path: relativo).path)
    }
}
