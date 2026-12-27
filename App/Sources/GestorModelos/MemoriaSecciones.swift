//
//  MemoriaSecciones.swift — lo que cada sección ya ha leído, mientras la ventana viva
//
//  SwiftUI destruye el estado de una sección al salir de ella. Si sus almacenes son suyos, volver es empezar de cero:
//  indicador de carga y los mismos datos otra vez. Aquí se guardan los almacenes, no las vistas: una sección que no se
//  ve no observa ni sondea nada, y al volver pinta lo último que leyó y lo refresca detrás.
//

import Foundation
import GestorModelosCore

@MainActor
final class MemoriaSecciones {
    private let cliente: BackendCliente
    private let firmador: any FirmadorConfirmacionesBrida

    init(cliente: BackendCliente = BackendCliente(), firmador: any FirmadorConfirmacionesBrida = FirmaBrida.compartida) {
        self.cliente = cliente
        self.firmador = firmador
    }

    /// Otra sin nada leído, que pregunta al mismo sitio.
    func vacia() -> MemoriaSecciones { MemoriaSecciones(cliente: cliente, firmador: firmador) }

    // Motores, servicios y actualizaciones: los comparten varias secciones.
    let servicios = AlmacenServicios()
    private(set) lazy var actualizacionesModelos = AlmacenActualizaciones(cliente: cliente, firmador: firmador)
    private(set) lazy var actualizacionesInventario = AlmacenActualizacionesElemento(cliente: cliente, firmador: firmador)
    private(set) lazy var actualizacionesMotores = AlmacenActualizacionesElemento(cliente: cliente, firmador: firmador)

    /// Lo último que dijo el centro de salud de Inicio.
    var salud: InstantaneaSalud?
    /// Lo último que se creó y el último chat, para «Retomar».
    var recientes: RecientesInicio?
    /// Qué programas hay instalados y a qué modelo está conectado cada uno.
    var conexiones: [EstadoConexionPersona]?

    /// La lista de Inventario ya ordenada, con sus índices y sus recuentos.
    var inventario: ListaInventario?

    private(set) lazy var historial = AlmacenHistorial(cliente: cliente, firmador: firmador)
    private(set) lazy var centroAvisos = AlmacenCentroAvisos(cliente: cliente)
    let registro = CalculoRegistro()
    private(set) lazy var desgloseEstudio = DesgloseEstudioCarga(cliente: cliente)
    private(set) lazy var indiceSemantico = EstadoIndiceSemantico(cliente: cliente)
    private(set) lazy var galeria = AlmacenGaleria(cliente: cliente, firmador: firmador)
    private(set) lazy var artefactos = AlmacenArtefactosBusqueda(cliente: cliente)
    private(set) lazy var x = ModeloX(porSignificado: ModeloX.enElServicio)
    private(set) lazy var documentos = AlmacenDocumentos(cliente: cliente, espera: .compartida)
    lazy var resultadosProyecto = AlmacenResultadosProyecto(cliente: cliente)
    private(set) lazy var limpieza = AlmacenLimpieza(cliente: cliente, firmador: firmador)
    private(set) lazy var espacio = AlmacenEspacio(cliente: cliente)

    // Paneles de Ajustes que preguntan al servicio o al disco.
    private(set) lazy var cache = AlmacenCacheAjustes()
    private(set) lazy var tareas = AlmacenTareasSegundoPlano(cliente: cliente)
    private(set) lazy var puertos = AlmacenPuertos(cliente: cliente)
    private(set) lazy var redLocal = AlmacenRedLocal(cliente: cliente)
    private(set) lazy var rendimiento = AlmacenPerfilesRendimiento(cliente: cliente)
    private(set) lazy var actualizacionesAjustes = AlmacenActualizacionesElemento(cliente: cliente, firmador: firmador)
    private(set) lazy var almacenamientoAjustes = AlmacenamientoAjustesModelo()
    private(set) lazy var importacion = AlmacenImportacion()
}

/// La lectura que hace una sección al entrar. No es de la vista: salir a medias no la corta, porque dejaría guardado un
/// error para la próxima visita. Quien llega mientras tanto espera a la misma, y lo leído hace un momento no se repite.
@MainActor
enum LecturaAlEntrar {
    /// Tiempo en que lo leído sirve sin preguntar otra vez: ir y volver entre secciones no repite las consultas.
    static var vigencia: Duration = .seconds(5)

    private final class Registro {
        var enMarcha: [String: Task<Void, Never>] = [:]
        var leidas: [String: ContinuousClock.Instant] = [:]
    }

    /// Por almacén y sin retenerlo: cada uno lleva la cuenta de lo suyo.
    private static let registros = NSMapTable<AnyObject, Registro>.weakToStrongObjects()

    /// `clave` distingue las lecturas de un mismo almacén. Con `forzar`, lee aunque lo de antes siga valiendo.
    static func leer(_ almacen: AnyObject, _ clave: String = "", forzar: Bool = false, _ lectura: @escaping @MainActor () async -> Void) async {
        let registro = registros.object(forKey: almacen) ?? Registro()
        registros.setObject(registro, forKey: almacen)
        if let tarea = registro.enMarcha[clave] { return await tarea.value }
        if !forzar, let ultima = registro.leidas[clave], ultima.duration(to: .now) < vigencia { return }
        let tarea = Task {
            await lectura()
            registro.enMarcha[clave] = nil
            registro.leidas[clave] = .now
        }
        registro.enMarcha[clave] = tarea
        await tarea.value
    }
}

/// Una respuesta del servicio que piden varias pantallas. Quien pregunta mientras llega espera a la misma, y lo de hace
/// un momento se da por bueno.
@MainActor
final class LecturaReciente<Valor: Sendable> {
    private var ultima: (valor: Valor, cuando: ContinuousClock.Instant)?
    private var enCurso: Task<Valor, any Error>?

    func deAhora(_ leer: @escaping @MainActor () async throws -> Valor) async throws -> Valor {
        if let enCurso { return try await enCurso.value }
        if let ultima, ultima.cuando.duration(to: .now) < LecturaAlEntrar.vigencia { return ultima.valor }
        return try await nueva(leer)
    }

    /// Pregunta siempre. Es lo que hace «Actualizar».
    func nueva(_ leer: @escaping @MainActor () async throws -> Valor) async throws -> Valor {
        let tarea = Task { try await leer() }
        enCurso = tarea
        defer { if enCurso == tarea { enCurso = nil } }
        let valor = try await tarea.value
        ultima = (valor, .now)
        return valor
    }

    func olvidar() { ultima = nil }
}
