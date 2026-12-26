//
//  ConfiguracionAlmacenamiento.swift — troncal, volúmenes adicionales y rutas derivadas
//
//  Capa propia sobre `rutas.py`: la configuración guarda identificadores de volumen y tipos de
//  biblioteca. Las rutas de `rutas.env` se derivan de aquí con `RutasEntorno`, así que adaptarse a
//  la API de rutas solo toca esta capa.
//

import Foundation

/// Tipos de biblioteca que pueden asignarse a un volumen adicional.
public enum TipoBiblioteca: String, Codable, CaseIterable, Sendable {
    case modelos, imagen, video, loras, datasets

    /// Nombre visible del tipo de contenido (Ajustes, barra y sección de almacenamiento).
    public var nombreVisible: String {
        switch self {
        case .modelos: TextosZona02e.t("core.configuracion-almacenamiento.modelos")
        case .imagen: TextosZona02e.t("core.configuracion-almacenamiento.imagenes")
        case .video: TextosZona02e.t("core.configuracion-almacenamiento.videos")
        case .loras: TextosZona02e.t("core.configuracion-almacenamiento.ajustes-modelos")
        case .datasets: TextosZona02e.t("core.configuracion-almacenamiento.conjuntos-datos")
        }
    }
}

/// Un volumen con su identificador y la última ruta conocida.
public struct AsignacionVolumen: Codable, Equatable, Sendable {
    public let uuid: String
    /// Último nombre visible, para mostrarlo cuando el volumen está desconectado.
    public var nombre: String
    /// Última ruta de montaje conocida.
    public var ruta: String
    public var esDeRed: Bool { uuid.hasPrefix("red:") }

    public init(uuid: String, nombre: String, ruta: String) {
        self.uuid = uuid
        self.nombre = nombre
        self.ruta = ruta
    }
}

/// Una biblioteca que se quedó en su sitio al cambiar de almacén: se sigue leyendo y no recibe nada nuevo.
public struct BibliotecaAnterior: Codable, Equatable, Sendable {
    public var raiz: String
    /// Su caché de modelos, si no está en `huggingface/hub`.
    public var hfHub: String?

    public init(raiz: String, hfHub: String? = nil) {
        self.raiz = raiz
        self.hfHub = hfHub
    }

    private enum CodingKeys: String, CodingKey {
        case raiz
        case hfHub = "hf_hub"
    }
}

/// Volumen adicional con los tipos de biblioteca que recibe y las bibliotecas anteriores que conserva. Sin ninguna de
/// las dos cosas, está declarado porque aloja otra carpeta de Brida, como la de los motores.
public struct VolumenAdicional: Codable, Equatable, Sendable {
    public var volumen: AsignacionVolumen
    public var tipos: Set<TipoBiblioteca>
    public var bibliotecas: [BibliotecaAnterior]

    public init(volumen: AsignacionVolumen, tipos: Set<TipoBiblioteca>, bibliotecas: [BibliotecaAnterior] = []) {
        self.volumen = volumen
        self.tipos = tipos
        self.bibliotecas = bibliotecas
    }

    public init(from decodificador: any Decoder) throws {
        let contenedor = try decodificador.container(keyedBy: CodingKeys.self)
        volumen = try contenedor.decode(AsignacionVolumen.self, forKey: .volumen)
        tipos = try contenedor.decode(Set<TipoBiblioteca>.self, forKey: .tipos)
        bibliotecas = try contenedor.decodeIfPresent([BibliotecaAnterior].self, forKey: .bibliotecas) ?? []
    }

    public func encode(to codificador: any Encoder) throws {
        var contenedor = codificador.container(keyedBy: CodingKeys.self)
        try contenedor.encode(volumen, forKey: .volumen)
        try contenedor.encode(tipos, forKey: .tipos)
        if !bibliotecas.isEmpty { try contenedor.encode(bibliotecas, forKey: .bibliotecas) }
    }

    private enum CodingKeys: String, CodingKey {
        case volumen, tipos, bibliotecas
    }
}

/// Estado de una asignación frente a los volúmenes montados ahora.
public enum EstadoAsignacion: Equatable, Sendable {
    case montado(VolumenMontado)
    /// No se borra nada: la asignación se conserva y se recupera al volver el volumen.
    case desconectado(AsignacionVolumen)
    /// Hay un montaje de red en su ruta, pero su sonda no está permitida: ni accesible ni desconectado.
    case sinComprobar(AsignacionVolumen)
}

/// Configuración completa. Versionada para migraciones futuras.
public struct ConfiguracionAlmacenamiento: Codable, Equatable, Sendable {
    public static let versionActual = 1

    public var version: Int
    /// Volumen troncal: raíz de Brida, cachés y temporales. `nil` si aún no se ha elegido.
    public var troncal: AsignacionVolumen?
    public var adicionales: [VolumenAdicional]
    /// Si está activo, el disco interno del Mac no puede ser el troncal ni recibir datos.
    /// Por defecto está desactivado: en una instalación nueva, el disco interno es una opción válida.
    public var protegerDiscoInterno: Bool

    public init(version: Int = ConfiguracionAlmacenamiento.versionActual,
                troncal: AsignacionVolumen? = nil,
                adicionales: [VolumenAdicional] = [],
                protegerDiscoInterno: Bool = false) {
        self.version = version
        self.troncal = troncal
        self.adicionales = adicionales
        self.protegerDiscoInterno = protegerDiscoInterno
    }

    /// Un archivo sin el campo nuevo se lee con el valor por defecto.
    public init(from decodificador: any Decoder) throws {
        let contenedor = try decodificador.container(keyedBy: Claves.self)
        version = try contenedor.decode(Int.self, forKey: .version)
        troncal = try contenedor.decodeIfPresent(AsignacionVolumen.self, forKey: .troncal)
        adicionales = try contenedor.decodeIfPresent([VolumenAdicional].self, forKey: .adicionales) ?? []
        protegerDiscoInterno = try contenedor.decodeIfPresent(Bool.self, forKey: .protegerDiscoInterno) ?? false
    }

    private enum Claves: String, CodingKey {
        case version, troncal, adicionales, protegerDiscoInterno
    }

    /// Si el volumen puede ser el troncal con esta configuración.
    public func puedeSerTroncal(_ volumen: VolumenMontado) -> Bool {
        let biblioteca = volumen.raizModelos(carpetaPersonal: FileManager.default.homeDirectoryForCurrentUser)
        return RaizModelos.rechazo(biblioteca: biblioteca.path, protegido: protegerDiscoInterno) == nil
    }

    /// Volumen que el asistente propone en una instalación nueva: el externo con más espacio libre;
    /// si no hay externos, el interno, salvo que esté protegido.
    /// Un volumen de red nunca se propone: depende de otro equipo y solo entra si la persona lo elige.
    public static func recomendado(entre montados: [VolumenMontado], protegerDiscoInterno: Bool) -> VolumenMontado? {
        let locales = montados.filter { !$0.esDeRed }
        let externos = locales.filter(\.externo).sorted { $0.libreBytes > $1.libreBytes }
        if let externo = externos.first { return externo }
        let configuracion = ConfiguracionAlmacenamiento(protegerDiscoInterno: protegerDiscoInterno)
        return locales.filter(configuracion.puedeSerTroncal).max { $0.libreBytes < $1.libreBytes }
    }

    /// Estado del troncal. `nil` si no hay troncal configurado.
    public func estadoTroncal(entre montados: [VolumenMontado]) -> EstadoAsignacion? {
        guard let troncal else { return nil }
        return estado(de: troncal, entre: montados)
    }

    /// Estados de los volúmenes adicionales, en el mismo orden que `adicionales`.
    public func estadosAdicionales(entre montados: [VolumenMontado]) -> [EstadoAsignacion] {
        adicionales.map { estado(de: $0.volumen, entre: montados) }
    }

    /// Volumen adicional que aloja un tipo de biblioteca, si hay alguno montado.
    public func volumenParaTipo(_ tipo: TipoBiblioteca, entre montados: [VolumenMontado]) -> VolumenMontado? {
        for adicional in adicionales where adicional.tipos.contains(tipo) {
            if case let .montado(volumen) = estado(de: adicional.volumen, entre: montados) {
                return volumen
            }
        }
        return nil
    }

    private func estado(de asignacion: AsignacionVolumen, entre montados: [VolumenMontado]) -> EstadoAsignacion {
        if let volumen = montados.first(where: { IdentificadorVolumen.mismo($0.uuid, asignacion.uuid) }) {
            return volumen.sinComprobar ? .sinComprobar(asignacion) : .montado(volumen)
        }
        return .desconectado(asignacion)
    }

    /// Lectura tolerante: un JSON ausente o inválido devuelve la configuración vacía.
    /// Nunca se reescribe por eso: la copia dañada se aparta antes de guardar algo nuevo.
    public static func cargar(de url: URL) -> ConfiguracionAlmacenamiento {
        guard let datos = try? Data(contentsOf: url),
              let configuracion = try? JSONDecoder().decode(ConfiguracionAlmacenamiento.self, from: datos),
              configuracion.version <= versionActual
        else { return ConfiguracionAlmacenamiento() }
        return configuracion
    }

    public func codificar() throws -> Data {
        let codificador = JSONEncoder()
        codificador.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try codificador.encode(self)
    }
}

/// Rutas que `rutas.env` y la configuración de Brida derivan del troncal.
/// Las mismas variables que ya usan el resto de herramientas locales.
public struct RutasEntorno: Equatable, Sendable {
    public let valores: [(clave: String, ruta: String)]

    /// `hfHub` es la caché de modelos que la persona eligió fuera del almacén, si la hay.
    public static func derivar(desde raizTroncal: String, hfHub: String? = nil) -> RutasEntorno {
        let raiz = raizTroncal.hasSuffix("/") ? String(raizTroncal.dropLast()) : raizTroncal
        return RutasEntorno(valores: [
            ("MODELOS_LOCALES", "\(raiz)/AI/models"),
            ("HF_HUB_CACHE", hfHub ?? "\(raiz)/AI/huggingface/hub"),
            ("HF_ASSETS_CACHE", "\(raiz)/AI/huggingface/assets"),
            ("HF_XET_CACHE", "\(raiz)/AI/huggingface/xet"),
            ("LLAMA_CACHE", "\(raiz)/AI/llama.cpp"),
            ("TORCH_HOME", "\(raiz)/AI/torch"),
            ("UV_CACHE_DIR", "\(raiz)/AI/cache/uv"),
        ])
    }

    /// Contenido de `rutas.env`, con el mismo formato y cabecera que ya usa el gestor.
    public func contenidoRutasEnv() -> String {
        var lineas = ["# Rutas únicas de modelos locales, generadas por Brida.",
                      "# No editar a mano: el volumen troncal se cambia en Ajustes → Almacenamiento."]
        lineas += valores.map { "export \($0.clave)=\"\($0.ruta)\"" }
        return lineas.joined(separator: "\n") + "\n"
    }

    public static func == (izquierda: RutasEntorno, derecha: RutasEntorno) -> Bool {
        izquierda.valores.map(\.clave) == derecha.valores.map(\.clave)
            && izquierda.valores.map(\.ruta) == derecha.valores.map(\.ruta)
    }
}

/// Punto único de lectura para las vistas y futuras integraciones con motores.
/// En pruebas y ranuras aisladas nunca consulta la configuración real del usuario.
public enum AlmacenamientoConfig {
    /// Instancia aislada: pruebas, ranura (`--almacen`), bundle de pruebas o render sin pantalla.
    /// Una instancia aislada nunca lee ni escribe `~/.config`.
    public static func esInstanciaAislada(
        argumentos: [String] = CommandLine.arguments,
        entorno: [String: String] = ProcessInfo.processInfo.environment,
        identificadorBundle: String? = Bundle.main.bundleIdentifier,
        incluirBundles: Bool = true
    ) -> Bool {
        AlmacenBrida.esProcesoDePruebas(argumentos: argumentos, entorno: entorno, incluirBundles: incluirBundles)
            || AlmacenBrida.valor(en: argumentos, entorno: entorno) != nil
            || AlmacenBrida.esBundleDePruebas(identificadorBundle)
            || argumentos.contains { $0.hasPrefix("--render-sin-pantalla=") }
    }

    /// Archivos de configuración que cambian juntos al cambiar el troncal (ver `CambioTroncal`).
    public static var destinos: DestinosConfiguracion {
        esInstanciaAislada()
            ? .aisladas(en: AlmacenBrida.base())
            : .reales(carpetaPersonal: FileManager.default.homeDirectoryForCurrentUser)
    }

    public static var urlConfiguracion: URL { destinos.almacenamiento }

    /// ¿Hay un disco troncal elegido en la configuración? (esté montado o no)
    public static var hayTroncalConfigurado: Bool {
        ConfiguracionAlmacenamiento.cargar(de: urlConfiguracion).troncal != nil
    }

    /// Raíz montada del volumen troncal. Una carpeta con el mismo nombre que el
    /// volumen no basta: la ruta y el identificador deben coincidir con un montaje actual.
    public static var raizTroncal: URL? {
        raizTroncal(detector: DetectorVolumenesSistema(), configuracionURL: urlConfiguracion)
    }

    /// Igual que `raizTroncal`, con el detector y el archivo inyectados (las pruebas y las ranuras).
    /// Resolver la raíz es un uso real del almacenamiento: autoriza su destino de red para poder sondearlo.
    static func raizTroncal(detector: any DetectorVolumenes, configuracionURL: URL,
                            acceso: AccesoMontajes = .compartido) -> URL? {
        let configuracion = ConfiguracionAlmacenamiento.cargar(de: configuracionURL)
        guard let asignacion = configuracion.troncal,
              let volumen = detector.montados().first(where: { IdentificadorVolumen.mismo($0.uuid, asignacion.uuid) }),
              configuracion.puedeSerTroncal(volumen)
        else { return nil }
        return raizMontada(asignacion, detector: detector, acceso: acceso)
    }

    /// Raíz asignada al tipo; si no tiene volumen adicional, usa el troncal.
    /// Una asignación adicional desconectada falla cerrada y no deriva al troncal.
    public static func raiz(_ tipo: TipoBiblioteca) -> URL? {
        raiz(tipo, detector: DetectorVolumenesSistema(), configuracionURL: urlConfiguracion)
    }

    static func raiz(_ tipo: TipoBiblioteca, detector: any DetectorVolumenes, configuracionURL: URL,
                     acceso: AccesoMontajes = .compartido) -> URL? {
        let configuracion = ConfiguracionAlmacenamiento.cargar(de: configuracionURL)
        if let adicional = configuracion.adicionales.first(where: { $0.tipos.contains(tipo) }) {
            guard let volumen = detector.montados().first(where: { IdentificadorVolumen.mismo($0.uuid, adicional.volumen.uuid) }),
                  VerificacionMontaje.comprobar(ruta: adicional.volumen.ruta,
                                                uuidEsperado: adicional.volumen.uuid,
                                                detector: detector, acceso: acceso, autorizar: true) == .montado,
                  configuracion.puedeSerTroncal(volumen)
            else { return nil }
            return URL(fileURLWithPath: adicional.volumen.ruta, isDirectory: true).standardizedFileURL
        }
        return raizTroncal(detector: detector, configuracionURL: configuracionURL, acceso: acceso)
    }

    /// Carpeta del troncal donde Brida puede escribir: la del contrato (`<casa>/Brida` con el troncal en el
    /// volumen de sistema; la raíz del volumen si es externo). Lo que no son modelos ni cachés vive aquí.
    public static var raizEscribibleTroncal: URL? {
        guard let raiz = raizTroncal else { return nil }
        return RaizModelos.raizEscribible(raizVolumen: raiz.path,
                                          carpetaPersonal: FileManager.default.homeDirectoryForCurrentUser)
    }

    /// Ruta hija bajo la carpeta escribible del troncal. Los segmentos deben ser relativos y no pueden subir.
    public static func rutaEscribibleTroncal(componentes: [String]) -> URL? {
        guard componentes.allSatisfy({ !$0.isEmpty && !$0.hasPrefix("/") && !$0.split(separator: "/").contains("..") }),
              let raiz = raizEscribibleTroncal else { return nil }
        return componentes.reduce(raiz) { $0.appendingPathComponent($1) }
    }

    /// Raíz de modelos y cachés del troncal: la MISMA que deriva el backend y la que se escribe como `nvme`.
    /// Nunca una ruta en la raíz del sistema.
    public static var raizModelos: URL? {
        raizModelos(detector: DetectorVolumenesSistema(), configuracionURL: urlConfiguracion,
                    carpetaPersonal: FileManager.default.homeDirectoryForCurrentUser)
    }

    static func raizModelos(detector: any DetectorVolumenes, configuracionURL: URL,
                            carpetaPersonal: URL) -> URL? {
        guard let raiz = raizTroncal(detector: detector, configuracionURL: configuracionURL) else { return nil }
        return RaizModelos.modelos(raizVolumen: raiz.path, carpetaPersonal: carpetaPersonal)
    }

    /// Raíz de modelos del volumen asignado al tipo (el troncal si no tiene adicional).
    public static func raizModelos(de tipo: TipoBiblioteca) -> URL? {
        guard let raiz = raiz(tipo) else { return nil }
        return RaizModelos.modelos(raizVolumen: raiz.path,
                                   carpetaPersonal: FileManager.default.homeDirectoryForCurrentUser)
    }

    /// Ruta hija dentro de la raíz de modelos del tipo.
    public static func rutaModelos(de tipo: TipoBiblioteca, componentes: [String]) -> URL? {
        guard componentes.allSatisfy({ !$0.isEmpty && !$0.hasPrefix("/") && !$0.split(separator: "/").contains("..") }),
              let raiz = raizModelos(de: tipo) else { return nil }
        return componentes.reduce(raiz) { $0.appendingPathComponent($1) }
    }

    /// Ruta hija dentro de la raíz de modelos del troncal.
    public static func rutaModelosTroncal(componentes: [String]) -> URL? {
        guard componentes.allSatisfy({ !$0.isEmpty && !$0.hasPrefix("/") && !$0.split(separator: "/").contains("..") }),
              let raiz = raizModelos else { return nil }
        return componentes.reduce(raiz) { $0.appendingPathComponent($1) }
    }

    /// Ruta hija bajo el volumen asignado. Los segmentos deben ser relativos y
    /// no pueden subir por encima de la raíz.
    public static func ruta(_ tipo: TipoBiblioteca, componentes: [String]) -> URL? {
        guard componentes.allSatisfy({ !$0.isEmpty && !$0.hasPrefix("/") && !$0.split(separator: "/").contains("..") }),
              let raiz = raiz(tipo) else { return nil }
        return componentes.reduce(raiz) { $0.appendingPathComponent($1) }
    }

    public static func rutaTroncal(componentes: [String]) -> URL? {
        guard componentes.allSatisfy({ !$0.isEmpty && !$0.hasPrefix("/") && !$0.split(separator: "/").contains("..") }),
              let raiz = raizTroncal else { return nil }
        return componentes.reduce(raiz) { $0.appendingPathComponent($1) }
    }

    private static func raizMontada(_ asignacion: AsignacionVolumen, detector: any DetectorVolumenes,
                                    acceso: AccesoMontajes = .compartido) -> URL? {
        guard detector.montados().contains(where: { IdentificadorVolumen.mismo($0.uuid, asignacion.uuid) }),
              VerificacionMontaje.comprobar(ruta: asignacion.ruta,
                                            uuidEsperado: asignacion.uuid,
                                            detector: detector, acceso: acceso, autorizar: true) == .montado
        else { return nil }
        return URL(fileURLWithPath: asignacion.ruta, isDirectory: true).standardizedFileURL
    }
}
