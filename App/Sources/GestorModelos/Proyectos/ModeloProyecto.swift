import Foundation
import GestorModelosCore

enum ColorProyecto: String, Codable, CaseIterable, Sendable, Identifiable {
    case grafito
    case musgo
    case arcilla
    case tinta

    var id: String { rawValue }

    var titulo: String {
        switch self {
        case .grafito: TextosZona02b.texto("zona02b.proyectosmodeloproyectoswift.001")
        case .musgo: TextosZona02b.texto("zona02b.proyectosmodeloproyectoswift.002")
        case .arcilla: TextosZona02b.texto("zona02b.proyectosmodeloproyectoswift.003")
        case .tinta: TextosZona02b.texto("zona02b.proyectosmodeloproyectoswift.004")
        }
    }
}

/// Preferencias elegidas expresamente al preparar un proyecto. Guardarlas nunca
/// altera el modelo, el harness ni el perfil que usa el chat actual.
struct PreferenciasProyecto: Codable, Sendable, Equatable {
    var modelo: String?
    var harness: String?
    var perfil: String?

    init(modelo: String? = nil, harness: String? = nil, perfil: String? = nil) {
        self.modelo = modelo
        self.harness = harness
        self.perfil = perfil
    }
}

struct PreferenciasChatActivasProyecto: Equatable, Sendable {
    let modelo: String?
    let harness: String?
    let perfil: String?
}

enum EvaluacionPreferenciasProyecto: Equatable, Sendable {
    case sinCambios
    case requiereConfirmacion
}

enum EvaluadorPreferenciasProyecto {
    static func evaluar(proyecto: PreferenciasProyecto,
                        activas: PreferenciasChatActivasProyecto) -> EvaluacionPreferenciasProyecto {
        let cambios = (proyecto.modelo != nil && proyecto.modelo != activas.modelo)
            || (proyecto.harness != nil && proyecto.harness != activas.harness)
            || (proyecto.perfil != nil && proyecto.perfil != activas.perfil)
        return cambios ? .requiereConfirmacion : .sinCambios
    }
}

/// Recuentos visibles con singular y plural correctos.
enum RecuentoProyecto {
    /// «3 recetas»: `clave` es una de `zona02b.proyectos.recuento.*`.
    static func cantidad(_ valor: Int, _ clave: String) -> String {
        TextosZona02b.texto("zona02b.proyectos.recuento.\(clave)-\(valor == 1 ? "uno" : "otros")", [FormatoNumeros.entero(valor)])
    }
}

/// Elige cómo se abre un proyecto en el Asistente: su primer chat disponible o uno nuevo.
enum PlanAperturaProyecto: Equatable, Sendable {
    case abrirChat(UUID)
    case crearChat

    static func elegir(conversaciones: [UUID], disponibles: Set<UUID>) -> PlanAperturaProyecto {
        guard let primera = conversaciones.first(where: disponibles.contains) else { return .crearChat }
        return .abrirChat(primera)
    }
}

/// Las instrucciones se ofrecen una sola vez, al abrir el primer chat del proyecto,
/// y nunca sustituyen un mensaje que la persona ya esté escribiendo.
enum MensajeConInstruccionesProyecto {
    static func preparar(instrucciones: String, mensajeActual: String) -> String? {
        guard !instrucciones.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              mensajeActual.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return instrucciones
    }
}

struct RegistroInstruccionesProyecto: Equatable, Sendable {
    private(set) var proyectos: Set<UUID> = []

    /// Verdadero solo la primera vez que se abre un chat de ese proyecto.
    mutating func reclamar(_ proyectoID: UUID) -> Bool {
        proyectos.insert(proyectoID).inserted
    }
}

/// Un perfil pertenece al modelo con el que se creó: su identificador es el del modelo.
enum PerfilPreferidoProyecto {
    static func resolver(perfil: String?, modeloPreferido: String?, modeloActivo: String?) -> String? {
        guard let perfil, !perfil.isEmpty else { return nil }
        let modelo = modeloPreferido.flatMap { $0.isEmpty ? nil : $0 } ?? modeloActivo
        return perfil == modelo ? perfil : nil
    }
}

/// Nombre del motor tal como lo ve la persona; nunca el identificador crudo del catálogo.
enum NombreMotorProyecto {
    static func titulo(_ id: String?) -> String {
        guard let id, !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return TextosZona02b.texto("zona02b.proyectosmodeloproyectoswift.005") }
        if id == "directo" { return HarnessChat.titulo(nil) }
        return HarnessChat(rawValue: id)?.titulo ?? TextosZona02b.texto("zona02b.proyectosmodeloproyectoswift.007")
    }
}

/// Chats que el duplicado copiará. El historial se lee del disco antes de
/// contar: si se entra directo a Proyectos, aún no está cargado y el duplicado
/// copiaría el proyecto sin sus chats.
enum ChatsDuplicadoProyecto {
    static func cargarYFiltrar(_ proyecto: ProyectoLocal, chat: AlmacenChatVLM) async -> [ConversacionVLM] {
        await chat.cargar()
        return disponibles(proyecto, en: chat)
    }

    static func disponibles(_ proyecto: ProyectoLocal, en chat: AlmacenChatVLM) -> [ConversacionVLM] {
        let ids = Set(proyecto.conversaciones.map(\.conversacionID))
        return chat.conversaciones.filter { ids.contains($0.id) }
    }
}

/// Recarga el historial después de duplicar un proyecto. `cargar()` no basta:
/// con el historial ya cargado no vuelve a leer el disco y las copias no
/// aparecerían hasta reiniciar.
enum RefrescoHistoricoDuplicadoProyecto {
    static func recargar(_ chat: AlmacenChatVLM, copias: Int) async {
        guard copias > 0 else { return }
        await chat.cargar(forzar: true)
    }
}

enum TituloPrimerChatProyecto {
    static func titulo(nombre: String) -> String { TextosZona02b.texto("zona02b.proyectosmodeloproyectoswift.008", [String(describing: (nombre))]) }
}

/// Copia conversaciones con identificadores nuevos y deshace lo escrito si una
/// copia falla a mitad, para no dejar conversaciones huérfanas en el historial.
enum CopiadorConversacionesProyecto {
    static func copias(_ originales: [ConversacionVLM]) -> (copias: [ConversacionVLM], mapa: [UUID: UUID]) {
        var mapa: [UUID: UUID] = [:]
        let copias = originales.map { original -> ConversacionVLM in
            var copia = original
            copia.id = UUID()
            let base = original.titulo.trimmingCharacters(in: .whitespacesAndNewlines)
            let sufijo = TextosZona02b.texto("zona02b.proyectosmodeloproyectoswift.086")
            let titulo = base.isEmpty ? TextosZona02b.texto("zona02b.proyectosmodeloproyectoswift.009") : base
            copia.titulo = String(titulo.prefix(ConversacionVLM.limiteTitulo - sufijo.count)) + sufijo
            copia.tituloManual = true
            copia.fijada = false
            copia.carpetaID = nil
            copia.actualizada = .now
            mapa[original.id] = copia.id
            return copia
        }
        return (copias, mapa)
    }

    static func copiar(_ originales: [ConversacionVLM],
                       guardar: (ConversacionVLM) throws -> Void,
                       borrar: (UUID) throws -> Void) throws -> [UUID: UUID] {
        let (copias, mapa) = copias(originales)
        var escritas: [UUID] = []
        do {
            for copia in copias {
                try guardar(copia)
                escritas.append(copia.id)
            }
        } catch {
            for id in escritas { try? borrar(id) }
            throw error
        }
        return mapa
    }
}

enum TipoResultadoProyecto: String, Codable, CaseIterable, Sendable, Hashable {
    case receta
    case trabajo
    case artefacto
}

/// Modalidad a la que apunta una receta del proyecto. No genera nada por sí
/// misma: ordena la biblioteca del proyecto para que el Estudio correcto esté a mano.
enum ModalidadRecetaProyecto: String, Codable, CaseIterable, Sendable, Identifiable {
    case imagen = "imagen"
    case video = "video"
    case chat = "chat"
    case documentos = "documentos"
    case audio = "audio"
    case tresD = "3d"

    var id: String { rawValue }

    var titulo: String {
        switch self {
        case .imagen: TextosZona02b.texto("zona02b.proyectosmodeloproyectoswift.010")
        case .video: TextosZona02b.texto("zona02b.proyectosmodeloproyectoswift.011")
        case .chat: TextosZona02b.texto("zona02b.proyectosmodeloproyectoswift.012")
        case .documentos: TextosZona02b.texto("zona02b.proyectosmodeloproyectoswift.013")
        case .audio: TextosZona02b.texto("zona02b.proyectosmodeloproyectoswift.014")
        case .tresD: "3D"
        }
    }
}

/// Receta propia del proyecto: un nombre, la modalidad de destino y el texto
/// listo para pegar en el Estudio o en el chat. No copia resultados ni archivos.
struct RecetaProyecto: Codable, Sendable, Equatable, Identifiable {
    static let limiteNombre = 80
    static let limiteIndicacion = 4000
    static let limiteRecetas = 50

    var id: UUID
    var nombre: String
    var modalidad: ModalidadRecetaProyecto
    var indicacion: String

    init(id: UUID = UUID(), nombre: String, modalidad: ModalidadRecetaProyecto, indicacion: String) {
        self.id = id
        self.nombre = nombre
        self.modalidad = modalidad
        self.indicacion = indicacion
    }
}

/// Plantilla de proyecto: lo que se repite entre espacios del mismo tipo.
/// `usaModeloActivo` deja el modelo sin fijar para que se resuelva con el que
/// esté en uso al crear; una plantilla propia conserva el modelo concreto.
struct PlantillaProyecto: Codable, Sendable, Equatable, Identifiable {
    enum Origen: String, Codable, Sendable {
        case integrada
        case propia
    }

    static let limiteNombre = 60
    static let limitePropias = 50

    var id: String
    var nombre: String
    var detalle: String
    var color: ColorProyecto
    var preferencias: PreferenciasProyecto
    var usaModeloActivo: Bool
    var instrucciones: String
    var recetas: [RecetaProyecto]
    var origen: Origen
}

enum CatalogoPlantillasProyecto {
    static var integradas: [PlantillaProyecto] {
        [
            PlantillaProyecto(
                id: "integrada/imagen",
                nombre: TextosZona02b.texto("zona02b.proyectosmodeloproyectoswift.015"),
                detalle: TextosZona02b.texto("zona02b.proyectosmodeloproyectoswift.016"),
                color: .arcilla,
                preferencias: PreferenciasProyecto(),
                usaModeloActivo: true,
                instrucciones: TextosZona02b.texto("zona02b.proyectosmodeloproyectoswift.017"),
                recetas: [
                    RecetaProyecto(
                        nombre: TextosZona02b.texto("zona02b.proyectosmodeloproyectoswift.018"),
                        modalidad: .imagen,
                        indicacion: TextosZona02b.texto("zona02b.proyectosmodeloproyectoswift.019")),
                    RecetaProyecto(
                        nombre: TextosZona02b.texto("zona02b.proyectosmodeloproyectoswift.020"),
                        modalidad: .imagen,
                        indicacion: TextosZona02b.texto("zona02b.proyectosmodeloproyectoswift.021")),
                    RecetaProyecto(
                        nombre: TextosZona02b.texto("zona02b.proyectosmodeloproyectoswift.022"),
                        modalidad: .imagen,
                        indicacion: TextosZona02b.texto("zona02b.proyectosmodeloproyectoswift.023")),
                ],
                origen: .integrada
            ),
            PlantillaProyecto(
                id: "integrada/video",
                nombre: TextosZona02b.texto("zona02b.proyectosmodeloproyectoswift.024"),
                detalle: TextosZona02b.texto("zona02b.proyectosmodeloproyectoswift.025"),
                color: .tinta,
                preferencias: PreferenciasProyecto(),
                usaModeloActivo: true,
                instrucciones: TextosZona02b.texto("zona02b.proyectosmodeloproyectoswift.026"),
                recetas: [
                    RecetaProyecto(
                        nombre: TextosZona02b.texto("zona02b.proyectosmodeloproyectoswift.027"),
                        modalidad: .video,
                        indicacion: TextosZona02b.texto("zona02b.proyectosmodeloproyectoswift.028")),
                    RecetaProyecto(
                        nombre: TextosZona02b.texto("zona02b.proyectosmodeloproyectoswift.029"),
                        modalidad: .video,
                        indicacion: TextosZona02b.texto("zona02b.proyectosmodeloproyectoswift.030")),
                    RecetaProyecto(
                        nombre: TextosZona02b.texto("zona02b.proyectosmodeloproyectoswift.031"),
                        modalidad: .video,
                        indicacion: TextosZona02b.texto("zona02b.proyectosmodeloproyectoswift.032")),
                ],
                origen: .integrada
            ),
            PlantillaProyecto(
                id: "integrada/documentos",
                nombre: TextosZona02b.texto("zona02b.proyectosmodeloproyectoswift.033"),
                detalle: TextosZona02b.texto("zona02b.proyectosmodeloproyectoswift.034"),
                color: .musgo,
                preferencias: PreferenciasProyecto(),
                usaModeloActivo: true,
                instrucciones: TextosZona02b.texto("zona02b.proyectosmodeloproyectoswift.035"),
                recetas: [
                    RecetaProyecto(
                        nombre: TextosZona02b.texto("zona02b.proyectosmodeloproyectoswift.036"),
                        modalidad: .chat,
                        indicacion: TextosZona02b.texto("zona02b.proyectosmodeloproyectoswift.037")),
                    RecetaProyecto(
                        nombre: TextosZona02b.texto("zona02b.proyectosmodeloproyectoswift.038"),
                        modalidad: .documentos,
                        indicacion: TextosZona02b.texto("zona02b.proyectosmodeloproyectoswift.039")),
                ],
                origen: .integrada
            ),
            PlantillaProyecto(
                id: "integrada/investigacion",
                nombre: TextosZona02b.texto("zona02b.proyectosmodeloproyectoswift.040"),
                detalle: TextosZona02b.texto("zona02b.proyectosmodeloproyectoswift.041"),
                color: .grafito,
                preferencias: PreferenciasProyecto(),
                usaModeloActivo: false,
                instrucciones: TextosZona02b.texto("zona02b.proyectosmodeloproyectoswift.042"),
                recetas: [
                    RecetaProyecto(
                        nombre: TextosZona02b.texto("zona02b.proyectosmodeloproyectoswift.043"),
                        modalidad: .chat,
                        indicacion: TextosZona02b.texto("zona02b.proyectosmodeloproyectoswift.044")),
                    RecetaProyecto(
                        nombre: TextosZona02b.texto("zona02b.proyectosmodeloproyectoswift.045"),
                        modalidad: .documentos,
                        indicacion: TextosZona02b.texto("zona02b.proyectosmodeloproyectoswift.046")),
                ],
                origen: .integrada
            ),
            PlantillaProyecto(
                id: "integrada/audio",
                nombre: TextosZona02b.texto("zona02b.proyectosmodeloproyectoswift.047"),
                detalle: TextosZona02b.texto("zona02b.proyectosmodeloproyectoswift.048"),
                color: .arcilla,
                preferencias: PreferenciasProyecto(),
                usaModeloActivo: true,
                instrucciones: TextosZona02b.texto("zona02b.proyectosmodeloproyectoswift.049"),
                recetas: [
                    RecetaProyecto(
                        nombre: TextosZona02b.texto("zona02b.proyectosmodeloproyectoswift.050"),
                        modalidad: .audio,
                        indicacion: TextosZona02b.texto("zona02b.proyectosmodeloproyectoswift.051")),
                    RecetaProyecto(
                        nombre: TextosZona02b.texto("zona02b.proyectosmodeloproyectoswift.052"),
                        modalidad: .audio,
                        indicacion: TextosZona02b.texto("zona02b.proyectosmodeloproyectoswift.053")),
                ],
                origen: .integrada
            ),
            PlantillaProyecto(
                id: "integrada/tres-d",
                nombre: TextosZona02b.texto("zona02b.proyectosmodeloproyectoswift.054"),
                detalle: TextosZona02b.texto("zona02b.proyectosmodeloproyectoswift.055"),
                color: .tinta,
                preferencias: PreferenciasProyecto(),
                usaModeloActivo: true,
                instrucciones: TextosZona02b.texto("zona02b.proyectosmodeloproyectoswift.056"),
                recetas: [
                    RecetaProyecto(
                        nombre: TextosZona02b.texto("zona02b.proyectosmodeloproyectoswift.057"),
                        modalidad: .tresD,
                        indicacion: TextosZona02b.texto("zona02b.proyectosmodeloproyectoswift.058")),
                    RecetaProyecto(
                        nombre: TextosZona02b.texto("zona02b.proyectosmodeloproyectoswift.059"),
                        modalidad: .tresD,
                        indicacion: TextosZona02b.texto("zona02b.proyectosmodeloproyectoswift.060")),
                ],
                origen: .integrada
            ),
        ]
    }

    static func plantilla(id: String) -> PlantillaProyecto? {
        integradas.first { $0.id == id }
    }
}

struct AsociacionConversacionProyecto: Codable, Sendable, Equatable, Identifiable {
    let conversacionID: UUID
    var fuentesAdjuntas: [String]

    var id: UUID { conversacionID }

    init(conversacionID: UUID, fuentesAdjuntas: [String] = []) {
        self.conversacionID = conversacionID
        self.fuentesAdjuntas = fuentesAdjuntas
    }
}

/// Referencias a identificadores de los almacenes que conservan los datos.
/// No contiene mensajes, documentos, pesos, recetas ni artefactos.
struct ProyectoLocal: Codable, Sendable, Equatable, Identifiable {
    static let limiteInstrucciones = 4000

    let id: UUID
    var nombre: String
    var descripcion: String
    var color: ColorProyecto
    var preferencias: PreferenciasProyecto
    /// Guía de trabajo del proyecto. Se escribe en el mensaje del primer chat
    /// que se abre desde el proyecto para revisarla antes de enviar.
    var instrucciones: String
    /// Biblioteca propia de recetas del proyecto, independiente de la Galería.
    var recetasProyecto: [RecetaProyecto]
    var conversaciones: [AsociacionConversacionProyecto]
    var coleccionesDocumentos: [String]
    var recetas: [String]
    var trabajos: [String]
    var artefactos: [String]
    /// La carpeta en la que se trabaja, con su ruta entera. No sale al exportar ni pasa a un duplicado: una carpeta es
    /// de un solo proyecto.
    var carpeta: String?
    var archivado: Bool
    let creado: Date
    var actualizado: Date

    init(id: UUID = UUID(), nombre: String, descripcion: String = "", color: ColorProyecto = .grafito,
         preferencias: PreferenciasProyecto = PreferenciasProyecto(),
         instrucciones: String = "", recetasProyecto: [RecetaProyecto] = [],
         conversaciones: [AsociacionConversacionProyecto] = [], coleccionesDocumentos: [String] = [],
         recetas: [String] = [], trabajos: [String] = [], artefactos: [String] = [],
         carpeta: String? = nil, archivado: Bool = false, creado: Date = .now, actualizado: Date = .now) {
        self.id = id
        self.nombre = nombre
        self.descripcion = descripcion
        self.color = color
        self.preferencias = preferencias
        self.instrucciones = instrucciones
        self.recetasProyecto = recetasProyecto
        self.conversaciones = conversaciones
        self.coleccionesDocumentos = coleccionesDocumentos
        self.recetas = recetas
        self.trabajos = trabajos
        self.artefactos = artefactos
        self.carpeta = carpeta
        self.archivado = archivado
        self.creado = creado
        self.actualizado = actualizado
    }

    private enum CodingKeys: String, CodingKey {
        case id, nombre, descripcion, color, preferencias, instrucciones, recetasProyecto
        case conversaciones, coleccionesDocumentos, recetas, trabajos, artefactos
        case carpeta, archivado, creado, actualizado
    }

    init(from decoder: Decoder) throws {
        let contenedor = try decoder.container(keyedBy: CodingKeys.self)
        id = try contenedor.decode(UUID.self, forKey: .id)
        nombre = try contenedor.decode(String.self, forKey: .nombre)
        descripcion = try contenedor.decode(String.self, forKey: .descripcion)
        color = try contenedor.decode(ColorProyecto.self, forKey: .color)
        preferencias = try contenedor.decode(PreferenciasProyecto.self, forKey: .preferencias)
        instrucciones = try contenedor.decodeIfPresent(String.self, forKey: .instrucciones) ?? ""
        recetasProyecto = try contenedor.decodeIfPresent([RecetaProyecto].self, forKey: .recetasProyecto) ?? []
        conversaciones = try contenedor.decode([AsociacionConversacionProyecto].self, forKey: .conversaciones)
        coleccionesDocumentos = try contenedor.decode([String].self, forKey: .coleccionesDocumentos)
        recetas = try contenedor.decode([String].self, forKey: .recetas)
        trabajos = try contenedor.decode([String].self, forKey: .trabajos)
        artefactos = try contenedor.decode([String].self, forKey: .artefactos)
        carpeta = try contenedor.decodeIfPresent(String.self, forKey: .carpeta)
        archivado = try contenedor.decode(Bool.self, forKey: .archivado)
        creado = try contenedor.decode(Date.self, forKey: .creado)
        actualizado = try contenedor.decode(Date.self, forKey: .actualizado)
    }

    func encode(to encoder: Encoder) throws {
        var contenedor = encoder.container(keyedBy: CodingKeys.self)
        try contenedor.encode(id, forKey: .id)
        try contenedor.encode(nombre, forKey: .nombre)
        try contenedor.encode(descripcion, forKey: .descripcion)
        try contenedor.encode(color, forKey: .color)
        try contenedor.encode(preferencias, forKey: .preferencias)
        try contenedor.encode(instrucciones, forKey: .instrucciones)
        try contenedor.encode(recetasProyecto, forKey: .recetasProyecto)
        try contenedor.encode(conversaciones, forKey: .conversaciones)
        try contenedor.encode(coleccionesDocumentos, forKey: .coleccionesDocumentos)
        try contenedor.encode(recetas, forKey: .recetas)
        try contenedor.encode(trabajos, forKey: .trabajos)
        try contenedor.encode(artefactos, forKey: .artefactos)
        try contenedor.encodeIfPresent(carpeta, forKey: .carpeta)
        try contenedor.encode(archivado, forKey: .archivado)
        try contenedor.encode(creado, forKey: .creado)
        try contenedor.encode(actualizado, forKey: .actualizado)
    }
}

struct ImpactoProyecto: Equatable, Sendable {
    let conversaciones: Int
    let coleccionesDocumentos: Int
    let recetas: Int
    let trabajos: Int
    let artefactos: Int

    var total: Int {
        conversaciones + coleccionesDocumentos + recetas + trabajos + artefactos
    }

    /// Lista legible de lo enlazado; nil cuando no hay nada que quitar ni copiar.
    var resumenLegible: String? {
        guard total > 0 else { return nil }
        var elementos: [String] = []
        if conversaciones > 0 {
            elementos.append(RecuentoProyecto.cantidad(conversaciones, "chat"))
        }
        if coleccionesDocumentos > 0 {
            elementos.append(RecuentoProyecto.cantidad(coleccionesDocumentos, "coleccion"))
        }
        if recetas > 0 {
            elementos.append(RecuentoProyecto.cantidad(recetas, "receta"))
        }
        if trabajos > 0 {
            elementos.append(RecuentoProyecto.cantidad(trabajos, "trabajo"))
        }
        if artefactos > 0 {
            elementos.append(RecuentoProyecto.cantidad(artefactos, "artefacto"))
        }
        return elementos.joined(separator: ", ")
    }
}

nonisolated struct ContextoChatProyecto: Equatable, Sendable {
    let proyectoID: UUID
    let proyecto: String
    let conversacionID: UUID
    let coleccionesID: [String]
}

/// Configuración portable de un proyecto. Solo guarda referencias e instrucciones:
/// nunca pesos, credenciales, rutas privadas ni bookmarks.
struct ConfiguracionProyectoPortable: Codable, Sendable, Equatable {
    var nombre: String
    var descripcion: String
    var color: ColorProyecto
    var preferencias: PreferenciasProyecto
    var instrucciones: String
    var recetasProyecto: [RecetaProyecto]
    var coleccionesDocumentos: [String]
    var recetas: [String]
    var trabajos: [String]
    var artefactos: [String]
}

struct DocumentoProyectoPortable: Codable, Sendable {
    static let tipo = "brida.proyecto"
    static let version = 1
    static let limiteBytes = 32 * 1024 * 1024

    var tipo: String
    var version: Int
    var proyecto: ConfiguracionProyectoPortable
    var historial: DocumentoExportacionHistorialVLM?
}

struct ResultadoImportacionProyecto: Sendable {
    let proyecto: ProyectoLocal
    let historial: DocumentoExportacionHistorialVLM?
}

enum ErrorProyectoLocal: Error, LocalizedError, Equatable {
    case nombreVacio
    case nombreDemasiadoLargo
    case descripcionDemasiadoLarga
    case instruccionesDemasiadoLargas
    case identificadorInvalido
    case noExiste
    case archivado
    case conversacionYaAsociada
    case conversacionNoAsociada
    case fuenteNoAsociada
    /// Una carpeta es de un solo proyecto.
    case carpetaDeOtroProyecto(String)
    case recetaNombreVacio
    case recetaNombreDemasiadoLargo
    case recetaIndicacionDemasiadoLarga
    case demasiadasRecetas
    case recetaNoExiste
    case plantillaNombreVacio
    case plantillaNombreDemasiadoLargo
    case plantillaNoExiste
    case plantillaIntegradaInmutable
    case demasiadasPlantillas
    case archivoIncompatible
    case archivoProyectoIncompatible
    case almacenDemasiadoGrande
    case almacenNoDisponible
    /// El Asistente ha cambiado estos campos mientras la persona los editaba.
    case cambiadoPorFuera([String])

    var errorDescription: String? {
        switch self {
        case .nombreVacio: TextosZona02b.texto("zona02b.proyectosmodeloproyectoswift.062")
        case .nombreDemasiadoLargo: TextosZona02b.texto("zona02b.proyectosmodeloproyectoswift.063")
        case .descripcionDemasiadoLarga: TextosZona02b.texto("zona02b.proyectosmodeloproyectoswift.064")
        case .instruccionesDemasiadoLargas: TextosZona02b.texto("zona02b.proyectosmodeloproyectoswift.065")
        case .identificadorInvalido: TextosZona02b.texto("zona02b.proyectosmodeloproyectoswift.066")
        case .noExiste: TextosZona02b.texto("zona02b.proyectosmodeloproyectoswift.067")
        case .archivado: TextosZona02b.texto("zona02b.proyectosmodeloproyectoswift.068")
        case .conversacionYaAsociada: TextosZona02b.texto("zona02b.proyectosmodeloproyectoswift.069")
        case .conversacionNoAsociada: TextosZona02b.texto("zona02b.proyectosmodeloproyectoswift.070")
        case .fuenteNoAsociada: TextosZona02b.texto("zona02b.proyectosmodeloproyectoswift.071")
        case .carpetaDeOtroProyecto(let nombre): TextosRevision.t("proyecto.de-otro", nombre)
        case .recetaNombreVacio: TextosZona02b.texto("zona02b.proyectosmodeloproyectoswift.072")
        case .recetaNombreDemasiadoLargo: TextosZona02b.texto("zona02b.proyectosmodeloproyectoswift.073")
        case .recetaIndicacionDemasiadoLarga: TextosZona02b.texto("zona02b.proyectosmodeloproyectoswift.074")
        case .demasiadasRecetas: TextosZona02b.texto("zona02b.proyectosmodeloproyectoswift.075")
        case .recetaNoExiste: TextosZona02b.texto("zona02b.proyectosmodeloproyectoswift.076")
        case .plantillaNombreVacio: TextosZona02b.texto("zona02b.proyectosmodeloproyectoswift.077")
        case .plantillaNombreDemasiadoLargo: TextosZona02b.texto("zona02b.proyectosmodeloproyectoswift.078")
        case .plantillaNoExiste: TextosZona02b.texto("zona02b.proyectosmodeloproyectoswift.079")
        case .plantillaIntegradaInmutable: TextosZona02b.texto("zona02b.proyectosmodeloproyectoswift.080")
        case .demasiadasPlantillas: TextosZona02b.texto("zona02b.proyectosmodeloproyectoswift.081")
        case .archivoIncompatible: TextosZona02b.texto("zona02b.proyectosmodeloproyectoswift.082")
        case .archivoProyectoIncompatible: TextosZona02b.texto("zona02b.proyectosmodeloproyectoswift.083")
        case .almacenDemasiadoGrande: TextosZona02b.texto("zona02b.proyectosmodeloproyectoswift.084", [FormatoNumeros.bytes(RepositorioProyectosLocal.maximoBytes)])
        case .cambiadoPorFuera(let campos): EdicionCompartida.aviso(campos)
        case .almacenNoDisponible: TextosZona02b.texto("zona02b.proyectosmodeloproyectoswift.085")
        }
    }
}
