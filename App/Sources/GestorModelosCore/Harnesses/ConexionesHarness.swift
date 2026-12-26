//
//  ConexionesHarness.swift — conectar, cambiar de modelo y desconectar un harness porque lo pide la persona
//
//  Usa los mismos perfiles que la revisión automática y que Programas. Cada cambio se prepara antes
//  de escribir nada: dice qué archivo toca y lleva una huella, para aplicar justo lo que la persona aprobó.
//

import CryptoKit
import Foundation

public struct EstadoConexionPersona: Sendable, Equatable {
    public let harness: String
    public let nombre: String
    public let instalado: Bool
    public let conectado: Bool
    public let modelo: ModeloPerfilHarness?
    /// Lo eligió Brida al detectar el harness, y lo cambia sola si ese modelo desaparece.
    public let elegidoPorBrida: Bool
    /// Por qué no se puede conectar; nil si ya lo está o si se puede.
    public let impedimento: String?
    /// Cómo se abre con lo que preparó Brida, si es un perfil aparte. Nil: lo de Brida está en su propia configuración.
    public let inicio: InicioHarness?
    /// El modelo de Brida que el programa ya usa por su cuenta, según su configuración de siempre.
    public let modeloPropio: ModeloPerfilHarness?
    /// El modelo con el que se preparó ya no está instalado.
    public let faltaModelo: Bool
    /// El perfil aparte ya no usa un modelo de Brida: se cambió desde el programa o se borró. Va sin `modelo`.
    public let perfilCambiado: Bool

    public init(harness: String, nombre: String, instalado: Bool, conectado: Bool, modelo: ModeloPerfilHarness?,
                elegidoPorBrida: Bool, impedimento: String?, inicio: InicioHarness? = nil,
                modeloPropio: ModeloPerfilHarness? = nil, faltaModelo: Bool = false, perfilCambiado: Bool = false) {
        self.harness = harness
        self.nombre = nombre
        self.instalado = instalado
        self.conectado = conectado
        self.modelo = modelo
        self.elegidoPorBrida = elegidoPorBrida
        self.impedimento = impedimento
        self.inicio = inicio
        self.modeloPropio = modeloPropio
        self.faltaModelo = faltaModelo
        self.perfilCambiado = perfilCambiado
    }
}

public struct CambioConexionHarness: Sendable, Equatable {
    public enum Accion: String, Sendable, CaseIterable {
        case conectar, cambiarModelo = "cambiar_modelo", desconectar
    }

    public let accion: Accion
    public let harness: String
    public let nombre: String
    /// Ruta dentro de la carpeta personal.
    public let archivo: String
    /// El que tendrá después; nil al desconectar.
    public let modelo: ModeloPerfilHarness?
    public let modeloAnterior: ModeloPerfilHarness?
    /// Carpeta que se borra entera al desconectar, con las conversaciones que guardó ahí el harness.
    public let carpetaQueSeBorra: String?
    /// Con qué orden se abre el harness con este perfil, si no lo coge solo.
    public let comandoInicio: String?
    fileprivate let plan: PlanPerfilHarness?

    /// Cambia si cambia cualquier cosa de las que se enseñaron.
    public var huella: String {
        let partes = [accion.rawValue, harness, archivo, modelo?.idBackend, modeloAnterior?.idBackend, carpetaQueSeBorra]
            .map { $0 ?? "" } + (plan?.lineasDiff ?? [])
        return SHA256.hash(data: Data(partes.joined(separator: "\n").utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

public enum ErrorConexionHarness: Error, Sendable, Equatable, LocalizedError {
    case desconocido(String)
    case noSePuede(String)
    case yaConectado(nombre: String, modelo: String)
    case sinConectar(String)
    case modeloDesconocido(String)
    case sinModelos
    case mismoModelo(nombre: String, modelo: String)
    case editadoPorLaPersona(String)
    case cambioDesdeLaAprobacion

    public var errorDescription: String? {
        switch self {
        case let .desconocido(id):
            TextosBrida.texto("harness.persona.desconocido", respaldo: "Brida no conoce el programa «%@».", causa: id)
        case let .noSePuede(motivo): motivo
        case let .yaConectado(nombre, modelo):
            TextosBrida.texto("harness.persona.ya-conectado", respaldo: "%@ ya está preparado para usar %@.",
                              argumentos: [nombre, modelo])
        case let .sinConectar(nombre):
            TextosBrida.texto("harness.persona.sin-conectar", respaldo: "Brida no ha preparado %@.", causa: nombre)
        case let .modeloDesconocido(id):
            TextosBrida.texto("harness.persona.modelo-desconocido",
                              respaldo: "«%@» no es un modelo de chat instalado en Brida.", causa: id)
        case .sinModelos:
            TextosBrida.texto("harness.persona.sin-modelos",
                              respaldo: "Aún no hay ningún modelo de chat instalado en Brida.")
        case let .mismoModelo(nombre, modelo):
            TextosBrida.texto("harness.persona.mismo-modelo", respaldo: "%@ ya está preparado para usar %@.", argumentos: [nombre, modelo])
        case let .editadoPorLaPersona(nombre):
            TextosBrida.texto(
                "harness.persona.editado",
                respaldo: "Los ajustes de %@ tienen cambios hechos a mano. Revísalos en Programas antes de seguir.",
                causa: nombre)
        case .cambioDesdeLaAprobacion:
            TextosBrida.texto("harness.persona.cambio",
                              respaldo: "Los ajustes han cambiado desde que se preparó. No se ha tocado nada.")
        }
    }
}

extension ConectorHarnesses {
    /// Primero los conectados y después los que se pueden conectar.
    public func conexiones() throws -> [EstadoConexionPersona] {
        let decisiones = try almacen.decisiones()
        // El nombre es el de ahora: el que se guardó al conectar puede ser de otra versión del catálogo.
        let instalados = Dictionary(leerModelos().map { ($0.idBackend, $0) }, uniquingKeysWith: { uno, _ in uno })
        let estados = try CatalogoHarnesses.todos.map { harness in
            let conectado = try almacen.estaConectado(harness.id)
            let conexion = conectado ? decisiones.conexiones[harness.id] : nil
            let modelo = try conexion.flatMap { try modeloDeAhora(harness, conexion: $0, instalados: instalados) }
            return EstadoConexionPersona(
                harness: harness.id, nombre: harness.nombre, instalado: estaInstalado(harness), conectado: conectado,
                modelo: modelo,
                elegidoPorBrida: conexion?.automatica == true,
                impedimento: conectado ? nil : try impedimento(para: harness),
                inicio: conectado ? ConstructorPerfilHarness.inicios[harness.id] : nil,
                modeloPropio: ConfiguracionPropiaHarness.modelo(de: harness.id, hogar: almacen.hogar).flatMap { instalados[$0] },
                faltaModelo: modelo.map { !instalados.isEmpty && instalados[$0.idBackend] == nil } ?? false,
                perfilCambiado: conexion != nil && modelo == nil)
        }
        func orden(_ estado: EstadoConexionPersona) -> Int {
            estado.conectado ? 0 : estado.impedimento == nil ? 1 : estado.instalado ? 2 : 3
        }
        return estados.enumerated().sorted { (orden($0.element), $0.offset) < (orden($1.element), $1.offset) }.map(\.element)
    }

    /// Lo que dice el perfil aparte manda sobre lo que se anotó al conectar: el programa puede haberlo cambiado desde dentro.
    /// Nil si ya no usa un modelo de Brida.
    private func modeloDeAhora(
        _ harness: HarnessDefinicion, conexion: ConexionHarness, instalados: [String: ModeloPerfilHarness]
    ) throws -> ModeloPerfilHarness? {
        var escrito = conexion.modelo.idBackend
        if ConstructorPerfilHarness.inicios[harness.id] != nil, let archivo = try almacen.archivo(de: harness.id) {
            switch ConfiguracionPropiaHarness.perfil(de: harness.id, archivo: archivo, hogar: almacen.hogar) {
            case let .modelo(id): escrito = id
            case .otraCosa: return nil
            case .sinLector: break
            }
        }
        if escrito == conexion.modelo.idBackend { return instalados[escrito] ?? conexion.modelo }
        return instalados[escrito] ?? ModeloPerfilHarness(idBackend: escrito, nombre: escrito,
                                                          contexto: conexion.modelo.contexto, vision: false)
    }

    /// Sin `modelo`, conectar usa el recomendado. No escribe nada.
    public func preparar(
        _ accion: CambioConexionHarness.Accion, harness id: String, modelo pedido: String? = nil
    ) throws -> CambioConexionHarness {
        guard let harness = CatalogoHarnesses.buscar(id: id) else { throw ErrorConexionHarness.desconocido(id) }
        let conectado = try almacen.estaConectado(id)
        let conexion = conectado ? try almacen.decisiones().conexiones[id] : nil
        switch accion {
        case .conectar:
            if conectado {
                throw ErrorConexionHarness.yaConectado(nombre: harness.nombre, modelo: conexion.map { NombreModelo.presentable($0.modelo.nombre) } ?? "—")
            }
            if let motivo = try impedimento(para: harness) { throw ErrorConexionHarness.noSePuede(motivo) }
        case .cambiarModelo, .desconectar:
            guard conectado else { throw ErrorConexionHarness.sinConectar(harness.nombre) }
        }
        guard accion != .desconectar else {
            return CambioConexionHarness(
                accion: accion, harness: id, nombre: harness.nombre, archivo: try almacen.archivo(de: id) ?? "",
                modelo: nil, modeloAnterior: conexion?.modelo, carpetaQueSeBorra: try almacen.carpetaPropia(de: id),
                comandoInicio: nil, plan: nil)
        }
        let modelo = try modeloElegido(pedido)
        guard let perfil = try perfil(de: harness, modelo: modelo, anterior: conexion?.api) else {
            throw ErrorConexionHarness.noSePuede(TextosBrida.texto(
                "harness.persona.sin-perfil", respaldo: "Brida no sabe conectar %@ con %@.",
                argumentos: [harness.nombre, NombreModelo.presentable(modelo.nombre)]))
        }
        return CambioConexionHarness(
            accion: accion, harness: id, nombre: harness.nombre, archivo: perfil.archivoRelativo, modelo: modelo,
            modeloAnterior: conexion?.modelo, carpetaQueSeBorra: nil, comandoInicio: perfil.comandoInicio,
            plan: try plan(harness, perfil: perfil, eligioBrida: conexion?.automatica == true))
    }

    /// Aplica el cambio si sigue siendo el que se preparó con esa `huella`.
    @discardableResult
    public func aplicar(
        _ accion: CambioConexionHarness.Accion, harness: String, modelo: String? = nil, huella: String
    ) throws -> CambioConexionHarness {
        let cambio = try preparar(accion, harness: harness, modelo: modelo)
        guard cambio.huella == huella else { throw ErrorConexionHarness.cambioDesdeLaAprobacion }
        if let plan = cambio.plan {
            try almacen.aplicar(plan, automatica: false)
        } else {
            try almacen.deshacer(harnessID: harness)
        }
        return cambio
    }

    private func plan(
        _ harness: HarnessDefinicion, perfil: PerfilConfiguracionHarness, eligioBrida: Bool
    ) throws -> PlanPerfilHarness {
        do {
            return try almacen.preparar(harnessID: harness.id, perfil: perfil, respetandoEdiciones: true)
        } catch ErrorConfiguracionReversible.noHayCambios, ErrorConfiguracionArchivoPerfil.sinCambios {
            guard eligioBrida else {
                throw ErrorConexionHarness.mismoModelo(nombre: harness.nombre, modelo: NombreModelo.presentable(perfil.modelo.nombre))
            }
            // El archivo no cambia: solo queda apuntado que ese modelo lo quiere la persona.
            return try almacen.preparar(harnessID: harness.id, perfil: perfil)
        } catch ErrorConfiguracionArchivoPerfil.perfilModificado, ErrorConfiguracionReversible.configuracionModificada {
            throw ErrorConexionHarness.editadoPorLaPersona(harness.nombre)
        }
    }

    /// El que se pide, si está instalado; sin pedir ninguno, el recomendado.
    public func modeloElegido(_ pedido: String?) throws -> ModeloPerfilHarness {
        let modelos = leerModelos()
        if let pedido {
            guard let modelo = modelos.first(where: { $0.idBackend == pedido }) else {
                throw ErrorConexionHarness.modeloDesconocido(pedido)
            }
            return modelo
        }
        guard let recomendado = modeloRecomendado(entre: modelos) else { throw ErrorConexionHarness.sinModelos }
        return recomendado
    }

    private func impedimento(para harness: HarnessDefinicion) throws -> String? {
        let sincronizado = harness.conexion == .gestionadoPorBrida || Self.sincronizadosPorBackend.contains(harness.id)
        if try sincronizado || yaLoConectaElBackend(harness) {
            return TextosBrida.texto(
                "harness.persona.sincronizado",
                respaldo: "Brida ya le pasa todos tus modelos a %@: el modelo se elige dentro de él.", causa: harness.nombre)
        }
        if let causa = harness.conexion.causaIncompatibilidadLocal { return causa }
        guard !estaInstalado(harness) else { return nil }
        return TextosBrida.texto(
            "harness.persona.sin-instalar",
            respaldo: "%@ no está instalado. Se instala desde Programas.", causa: harness.nombre)
    }
}
