import Foundation
import GestorModelosCore
import Observation

private struct DocumentoProyectosLocal: Codable {
    /// Contrato que se escribe. Se queda en 1 a propósito: `plantillas`,
    /// `instrucciones` y `recetasProyecto` son campos opcionales que un lector
    /// anterior ignora, así que la versión anterior de la app sigue viendo los
    /// proyectos. Subir el número rompería la lectura hacia atrás sin necesidad.
    static let versionEscritura = 1
    /// Hasta dónde llega este lector: 2 es lo que escribió una versión anterior,
    /// antes de volver al contrato compatible. Se acepta para no perder esos datos.
    static let versionMaxima = 2
    let versionContrato: Int
    let proyectos: [ProyectoLocal]
    let plantillas: [PlantillaProyecto]

    enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato"
        case proyectos
        case plantillas
    }

    init(versionContrato: Int, proyectos: [ProyectoLocal], plantillas: [PlantillaProyecto]) {
        self.versionContrato = versionContrato
        self.proyectos = proyectos
        self.plantillas = plantillas
    }

    init(from decoder: Decoder) throws {
        let contenedor = try decoder.container(keyedBy: CodingKeys.self)
        versionContrato = try contenedor.decode(Int.self, forKey: .versionContrato)
        proyectos = try contenedor.decode([ProyectoLocal].self, forKey: .proyectos)
        plantillas = try contenedor.decodeIfPresent([PlantillaProyecto].self, forKey: .plantillas) ?? []
    }
}

struct RepositorioProyectosLocal: Sendable {
    nonisolated static let maximoBytes = 2 * 1024 * 1024
    /// Versión visible de la app. Un cambio de versión deja copia antes de escribir.
    static let versionDeLaApp: String = {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "0"
        let compilacion = info?["CFBundleVersion"] as? String ?? "0"
        return "\(version) (\(compilacion))"
    }()
    /// Identidad del proceso: la primera escritura de cada sesión deja copia.
    static let sesionActual = UUID().uuidString
    /// Las órdenes del Asistente son procesos de un momento: cuentan como una sola sesión al día. Si cada una fuera la
    /// suya, cinco cambios seguidos se llevarían las copias de los días anteriores.
    static var sesionDelAsistente: String { "asistente-" + marcaDeTiempo().prefix(8) }
    /// Copias de sesión que se conservan; la previa a la migración no entra aquí.
    static let limiteCopiasDeSesion = 5

    @RutaDeBrida var archivo: URL
    private let fileManager: FileManager
    private let limiteBytes: Int
    private let versionApp: String
    private let sesion: String
    /// Comprueba un cambio sin escribirlo: lo que enseña el Asistente antes de que la persona lo apruebe.
    private let ensayo: Bool

    init(archivo: URL? = nil, fileManager: FileManager = .default,
         maximoBytes: Int = RepositorioProyectosLocal.maximoBytes,
         versionApp: String = RepositorioProyectosLocal.versionDeLaApp,
         sesion: String = RepositorioProyectosLocal.sesionActual, ensayo: Bool = false) {
        _archivo = RutaDeBrida(archivo ?? AlmacenBrida.base()
            .appendingPathComponent("proyectos", isDirectory: true)
            .appendingPathComponent("proyectos.json", isDirectory: false))
        self.fileManager = fileManager
        self.limiteBytes = maximoBytes
        self.versionApp = versionApp
        self.sesion = sesion
        self.ensayo = ensayo
    }

    func cargar() throws -> [ProyectoLocal] {
        try cargarDocumento().proyectos
    }

    func cargarDocumento() throws -> (proyectos: [ProyectoLocal], plantillas: [PlantillaProyecto]) {
        guard fileManager.fileExists(atPath: archivo.path) else { return ([], []) }
        let datos = try Data(contentsOf: archivo, options: [.mappedIfSafe])
        guard datos.count <= limiteBytes else { throw ErrorProyectoLocal.archivoIncompatible }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let documento = try decoder.decode(DocumentoProyectosLocal.self, from: datos)
        guard (1...DocumentoProyectosLocal.versionMaxima).contains(documento.versionContrato),
              documento.proyectos.count <= 250,
              Set(documento.proyectos.map(\.id)).count == documento.proyectos.count,
              documento.plantillas.count <= PlantillaProyecto.limitePropias,
              documento.plantillas.allSatisfy({ $0.origen == .propia }),
              Set(documento.plantillas.map(\.id)).count == documento.plantillas.count,
              Set(documento.plantillas.map(\.id)).isDisjoint(with: CatalogoPlantillasProyecto.integradas.map(\.id)) else {
            throw ErrorProyectoLocal.archivoIncompatible
        }
        return (documento.proyectos, documento.plantillas)
    }

    func guardar(_ proyectos: [ProyectoLocal], plantillas: [PlantillaProyecto] = []) throws {
        guard proyectos.count <= 250 else { throw ErrorProyectoLocal.archivoIncompatible }
        guard plantillas.count <= PlantillaProyecto.limitePropias,
              plantillas.allSatisfy({ $0.origen == .propia }),
              Set(plantillas.map(\.id)).count == plantillas.count,
              Set(plantillas.map(\.id)).isDisjoint(with: CatalogoPlantillasProyecto.integradas.map(\.id)) else {
            throw ErrorProyectoLocal.archivoIncompatible
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        let documento = DocumentoProyectosLocal(
            versionContrato: DocumentoProyectosLocal.versionEscritura,
            proyectos: proyectos,
            plantillas: plantillas
        )
        let datos = try encoder.encode(documento)
        guard datos.count <= limiteBytes else { throw ErrorProyectoLocal.almacenDemasiadoGrande }
        guard !ensayo else { return }
        try copiaPreviaAntesDeCamposNuevos()
        try copiaDeSesionSiCorresponde()
        try fileManager.createDirectory(
            at: archivo.deletingLastPathComponent(),
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try datos.write(to: archivo, options: .atomic)
        PermisosBrida.restringir(archivo, a: 0o600, motivo: "archivo de proyectos")
    }

    /// Antes de la primera escritura que añade `plantillas`, `instrucciones` o
    /// `recetasProyecto`, guarda junto al archivo una copia fechada e íntegra de
    /// lo anterior. No se sobrescribe ni se poda nunca: es la vuelta atrás si una
    /// versión anterior de la app llegara a guardar y descartara esos campos.
    private func copiaPreviaAntesDeCamposNuevos() throws {
        guard fileManager.fileExists(atPath: archivo.path) else { return }
        let anteriores = try Data(contentsOf: archivo)
        guard !Self.contieneCamposNuevos(anteriores) else { return }
        // Un guardado fallido puede repetir la llamada: la misma copia no se duplica.
        if copiasDeMigracion().contains(where: { (try? Data(contentsOf: $0)) == anteriores }) {
            return
        }
        let marca = Self.marcaDeTiempo()
        var destino = archivo.deletingLastPathComponent()
            .appendingPathComponent("\(archivo.lastPathComponent).bak-\(marca)")
        var intento = 2
        while fileManager.fileExists(atPath: destino.path) {
            destino = archivo.deletingLastPathComponent()
                .appendingPathComponent("\(archivo.lastPathComponent).bak-\(marca)-\(intento)")
            intento += 1
        }
        try anteriores.write(to: destino, options: .atomic)
        PermisosBrida.restringir(destino, a: 0o600, motivo: "copia previa del archivo de proyectos")
    }

    /// Copia fechada antes de la primera escritura de cada sesión y de cada
    /// cambio de versión de la app, **sea cual sea el contrato del archivo**.
    /// Se conservan las `limiteCopiasDeSesion` últimas; la copia previa a la
    /// migración (`bak-`) queda fuera de la poda y no se borra nunca.
    private func copiaDeSesionSiCorresponde() throws {
        guard fileManager.fileExists(atPath: archivo.path) else { return }
        let guardada = try? JSONDecoder().decode(MarcaCopiaSesion.self, from: Data(contentsOf: marcadorCopiaSesion))
        var marca = guardada.flatMap { $0.version == versionApp ? $0 : nil } ?? MarcaCopiaSesion(version: versionApp)
        // Cada una en su campo: si compartieran uno, alternar entre la app y el Asistente dejaría una copia por cambio.
        let suya = sesion == Self.sesionDelAsistente ? \MarcaCopiaSesion.asistente : \MarcaCopiaSesion.sesion
        guard marca[keyPath: suya] != sesion else { return }
        marca[keyPath: suya] = sesion
        let originales = try Data(contentsOf: archivo)
        let destino = archivo.deletingLastPathComponent()
            .appendingPathComponent(nombreDeCopiaDeSesion())
        try originales.write(to: destino, options: .atomic)
        PermisosBrida.restringir(destino, a: 0o600, motivo: "copia de sesión del archivo de proyectos")
        try podarCopiasDeSesion()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(marca)
            .write(to: marcadorCopiaSesion, options: .atomic)
    }

    /// Nombre estrictamente creciente: nunca reutiliza uno liberado por la poda.
    /// Si lo hiciera, el nombre nuevo ordenaría antes y la poda borraría la copia
    /// recién tomada.
    private func nombreDeCopiaDeSesion() -> String {
        let copias = copiasDeSesion(), inicio = "\(archivo.lastPathComponent).sesion-", ahora = Self.marcaDeTiempo()
        // Con el reloj atrasado, la última copia lleva una fecha futura: la nueva sigue a partir de ella.
        let ultima = copias.last.map { String($0.lastPathComponent.dropFirst(inicio.count).prefix(ahora.count)) }
        let prefijo = inicio + max(ahora, ultima ?? ahora)
        let numeros = copias.compactMap {
            Self.numeroDeCopia($0.lastPathComponent, prefijo: prefijo)
        }
        let siguiente = (numeros.max() ?? 0) + 1
        return siguiente == 1 ? prefijo : "\(prefijo)-\(siguiente)"
    }

    private static func numeroDeCopia(_ nombre: String, prefijo: String) -> Int? {
        guard nombre.hasPrefix(prefijo) else { return nil }
        let resto = nombre.dropFirst(prefijo.count)
        if resto.isEmpty { return 1 }
        guard resto.hasPrefix("-"), let numero = Int(resto.dropFirst()), numero > 1 else { return nil }
        return numero
    }

    private func podarCopiasDeSesion() throws {
        let copias = copiasDeSesion()
        guard copias.count > Self.limiteCopiasDeSesion else { return }
        for vieja in copias.prefix(copias.count - Self.limiteCopiasDeSesion) {
            try fileManager.removeItem(at: vieja)
        }
    }

    private func copiasDeSesion() -> [URL] {
        copias(conPrefijo: "\(archivo.lastPathComponent).sesion-")
    }

    private func copiasDeMigracion() -> [URL] {
        copias(conPrefijo: "\(archivo.lastPathComponent).bak-")
    }

    private func copias(conPrefijo prefijo: String) -> [URL] {
        ((try? fileManager.contentsOfDirectory(at: archivo.deletingLastPathComponent(),
                                               includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.hasPrefix(prefijo) }
            .sorted { $0.lastPathComponent.compare($1.lastPathComponent, options: .numeric) == .orderedAscending }
    }

    private var marcadorCopiaSesion: URL {
        archivo.deletingLastPathComponent()
            .appendingPathComponent("\(archivo.lastPathComponent).copia-sesion")
    }

    private struct MarcaCopiaSesion: Codable {
        var sesion: String?
        let version: String
        var asistente: String?
    }

    private static func contieneCamposNuevos(_ datos: Data) -> Bool {
        guard let raiz = try? JSONSerialization.jsonObject(with: datos) as? [String: Any] else {
            return false
        }
        if raiz["plantillas"] != nil { return true }
        let proyectos = raiz["proyectos"] as? [[String: Any]] ?? []
        return proyectos.contains { $0["instrucciones"] != nil || $0["recetasProyecto"] != nil }
    }

    private static func marcaDeTiempo(_ fecha: Date = .now) -> String {
        var calendario = Calendar(identifier: .gregorian)
        calendario.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        let partes = calendario.dateComponents([.year, .month, .day, .hour, .minute, .second], from: fecha)
        return String(format: "%04d%02d%02d-%02d%02d%02d",
                      partes.year ?? 0, partes.month ?? 0, partes.day ?? 0,
                      partes.hour ?? 0, partes.minute ?? 0, partes.second ?? 0)
    }
}

@Observable
@MainActor
final class AlmacenProyectos {
    static let compartido = AlmacenProyectos()

    /// Lo que se ha escrito en los ajustes de un proyecto y aún no se ha guardado, para cuando se vuelva a él.
    var borradores: [UUID: BorradorProyecto] = [:]

    private(set) var proyectos: [ProyectoLocal] = []
    private(set) var plantillasPropias: [PlantillaProyecto] = []
    private(set) var proyectoSeleccionadoID: UUID?
    private(set) var mensajeError: String?
    private(set) var contextoAbierto: (proyectoID: UUID, conversacionID: UUID)?

    @ObservationIgnored private let repositorio: RepositorioProyectosLocal
    @ObservationIgnored private let compartido: ArchivoCompartido
    @ObservationIgnored private(set) var cargaFallida = false
    /// Pila compartida para las recetas de proyecto.
    @ObservationIgnored private let deshacer: PilaDeshacer

    init(repositorio: RepositorioProyectosLocal = RepositorioProyectosLocal(),
         deshacer: PilaDeshacer = .compartida) {
        self.repositorio = repositorio
        self.deshacer = deshacer
        self.compartido = ArchivoCompartido { repositorio.archivo }
        do {
            let documento = try compartido.leer { try repositorio.cargarDocumento() }
            proyectos = documento.proyectos
            plantillasPropias = documento.plantillas
            proyectoSeleccionadoID = proyectos.first(where: { !$0.archivado })?.id
        } catch {
            cargaFallida = true
            mensajeError = Self.texto(error)
        }
    }

    var activos: [ProyectoLocal] { proyectos.filter { !$0.archivado } }
    var archivados: [ProyectoLocal] { proyectos.filter(\.archivado) }
    /// Integradas primero y, después, las guardadas desde un proyecto.
    var plantillas: [PlantillaProyecto] { CatalogoPlantillasProyecto.integradas + plantillasPropias }

    func plantilla(id: String) -> PlantillaProyecto? {
        plantillas.first { $0.id == id }
    }

    func proyecto(id: UUID) -> ProyectoLocal? {
        proyectos.first { $0.id == id }
    }

    func seleccionarProyecto(_ id: UUID?) {
        guard id == nil || proyectos.contains(where: { $0.id == id }) else { return }
        proyectoSeleccionadoID = id
    }

    func limpiarError() {
        mensajeError = nil
    }

    func cargar() {
        do {
            let documento = try compartido.leer { try repositorio.cargarDocumento() }
            proyectos = documento.proyectos
            plantillasPropias = documento.plantillas
            cargaFallida = false
            mensajeError = nil
            if !proyectos.contains(where: { $0.id == proyectoSeleccionadoID }) {
                proyectoSeleccionadoID = activos.first?.id
            }
        } catch {
            cargaFallida = true
            mensajeError = Self.texto(error)
        }
    }

    /// Lo que haya cambiado el Asistente, sin esperar a su aviso.
    func ponerseAlDia() {
        compartido.editar(releer: cargar) {}
    }

    @discardableResult
    func crear(nombre: String, descripcion: String = "", color: ColorProyecto = .grafito,
               preferencias: PreferenciasProyecto = PreferenciasProyecto(),
               instrucciones: String = "",
               recetasProyecto: [RecetaProyecto] = []) throws -> ProyectoLocal {
        try compartido.editar(releer: cargar) {
            try asegurarEscritura()
            let nombreNormalizado = nombre.trimmingCharacters(in: .whitespacesAndNewlines)
            let descripcionNormalizada = descripcion.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !nombreNormalizado.isEmpty else { throw ErrorProyectoLocal.nombreVacio }
            guard nombreNormalizado.count <= 80 else { throw ErrorProyectoLocal.nombreDemasiadoLargo }
            guard descripcionNormalizada.count <= 500 else { throw ErrorProyectoLocal.descripcionDemasiadoLarga }
            let proyecto = ProyectoLocal(
                nombre: nombreNormalizado,
                descripcion: descripcionNormalizada,
                color: color,
                preferencias: Self.normalizar(preferencias),
                instrucciones: try Self.normalizarInstrucciones(instrucciones),
                recetasProyecto: try Self.normalizarRecetas(recetasProyecto)
            )
            try guardar(proyectos + [proyecto])
            proyectoSeleccionadoID = proyecto.id
            return proyecto
        }
    }

    /// Crea un proyecto con la configuración de una plantilla. Las recetas se
    /// copian con identificadores nuevos para que dos proyectos no compartan
    /// la identidad de una misma receta.
    @discardableResult
    func crearDesdePlantilla(_ plantilla: PlantillaProyecto,
                             nombre: String? = nil,
                             preferencias: PreferenciasProyecto? = nil) throws -> ProyectoLocal {
        try crear(
            nombre: nombre ?? plantilla.nombre,
            descripcion: plantilla.detalle,
            color: plantilla.color,
            preferencias: preferencias ?? plantilla.preferencias,
            instrucciones: plantilla.instrucciones,
            recetasProyecto: plantilla.recetas.map {
                RecetaProyecto(nombre: $0.nombre, modalidad: $0.modalidad, indicacion: $0.indicacion)
            }
        )
    }

    /// Guarda solo lo que la persona ha tocado en `campos`, encima de lo que hay ahora.
    func guardarEdicion(_ formulario: ProyectoLocal, alAbrir: ProyectoLocal, campos: [CampoEditable<ProyectoLocal>]) throws {
        try compartido.editar(releer: cargar) {
            guard let ahora = proyecto(id: alAbrir.id) else { throw ErrorProyectoLocal.noExiste }
            let (nuevo, chocan) = EdicionCompartida.reunir(alAbrir: alAbrir, formulario: formulario, ahora: ahora, campos: campos)
            guard chocan.isEmpty else { throw ErrorProyectoLocal.cambiadoPorFuera(chocan) }
            try modificar(ahora.id) { proyecto in
                proyecto.nombre = try Self.validarNombreProyecto(nuevo.nombre)
                proyecto.descripcion = nuevo.descripcion.trimmingCharacters(in: .whitespacesAndNewlines)
                guard proyecto.descripcion.count <= 500 else { throw ErrorProyectoLocal.descripcionDemasiadoLarga }
                proyecto.color = nuevo.color
                proyecto.preferencias = Self.normalizar(nuevo.preferencias)
                proyecto.instrucciones = try Self.normalizarInstrucciones(nuevo.instrucciones)
            }
        }
    }

    func agregarReceta(_ receta: RecetaProyecto, a id: UUID) throws {
        try compartido.editar(releer: cargar) {
            let nueva = try Self.normalizarReceta(receta)
            let antes = proyectos
            try modificar(id) { proyecto in
                guard proyecto.recetasProyecto.count < RecetaProyecto.limiteRecetas else {
                    throw ErrorProyectoLocal.demasiadasRecetas
                }
                proyecto.recetasProyecto.append(nueva)
            }
            registrarCambio(antes: antes, titulo: TextosZona02b.texto("zona02b.proyectosalmacenproyectosswift.023"), tipo: .recetas)
        }
    }

    func actualizarReceta(_ formulario: RecetaProyecto, alAbrir: RecetaProyecto, en id: UUID) throws {
        try compartido.editar(releer: cargar) {
            try modificar(id) { proyecto in
                guard let indice = proyecto.recetasProyecto.firstIndex(where: { $0.id == formulario.id }) else {
                    throw ErrorProyectoLocal.recetaNoExiste
                }
                let (receta, chocan) = EdicionCompartida.reunir(
                    alAbrir: alAbrir, formulario: formulario, ahora: proyecto.recetasProyecto[indice],
                    campos: RecetaProyecto.editables)
                guard chocan.isEmpty else { throw ErrorProyectoLocal.cambiadoPorFuera(chocan) }
                proyecto.recetasProyecto[indice] = try Self.normalizarReceta(receta)
            }
        }
    }

    func quitarReceta(_ recetaID: UUID, de id: UUID) throws {
        try compartido.editar(releer: cargar) {
            let antes = proyectos
            try modificar(id) { proyecto in
                guard let indice = proyecto.recetasProyecto.firstIndex(where: { $0.id == recetaID }) else {
                    throw ErrorProyectoLocal.recetaNoExiste
                }
                proyecto.recetasProyecto.remove(at: indice)
            }
            registrarCambio(antes: antes, titulo: TextosZona02b.texto("zona02b.proyectosalmacenproyectosswift.024"), tipo: .recetas)
        }
    }

    private func registrarCambio(antes: [ProyectoLocal], titulo: String, tipo: TipoAccionDeshacer) {
        let despues = proyectos
        deshacer.registrarVerificado(
            titulo: titulo, tipo: tipo, antes: antes, despues: despues,
            actual: { [weak self] in
                self?.ponerseAlDia()
                return self?.proyectos
            },
            aplicar: { [weak self] valor in self?.reponer(valor) ?? false })
    }

    @discardableResult
    private func reponer(_ valor: [ProyectoLocal]) -> Bool {
        compartido.editar(releer: cargar) {
            do {
                try guardar(valor)
                return true
            } catch {
                // `guardar` publica `proyectos` solo tras escribir correctamente.
                // El deshacer deja la entrada en su pila si la escritura falla.
                mensajeError = Self.texto(error)
                deshacer.mostrarAviso(TextosZona02b.texto("zona02b.proyectosalmacenproyectosswift.001", [String(describing: (Self.texto(error)))]))
                return false
            }
        }
    }

    /// Duplica configuración, fuentes, resultados y los chats que `mapaConversaciones`
    /// traduzca a conversaciones nuevas. La copia siempre nace activa y con fecha propia.
    @discardableResult
    func duplicar(_ id: UUID, mapaConversaciones: [UUID: UUID] = [:]) throws -> ProyectoLocal {
        try compartido.editar(releer: cargar) {
            try asegurarEscritura()
            guard let original = proyecto(id: id) else { throw ErrorProyectoLocal.noExiste }
            let base = Self.recortar(TextosZona02b.texto("zona02b.proyectosalmacenproyectosswift.002", [String(describing: (original.nombre))]), a: 80)
            let copia = ProyectoLocal(
                nombre: nombreProyectoDisponible(base),
                descripcion: original.descripcion,
                color: original.color,
                preferencias: original.preferencias,
                instrucciones: original.instrucciones,
                recetasProyecto: original.recetasProyecto.map {
                    RecetaProyecto(nombre: $0.nombre, modalidad: $0.modalidad, indicacion: $0.indicacion)
                },
                conversaciones: original.conversaciones.compactMap { asociacion in
                    guard let nueva = mapaConversaciones[asociacion.conversacionID] else { return nil }
                    return AsociacionConversacionProyecto(conversacionID: nueva,
                                                          fuentesAdjuntas: asociacion.fuentesAdjuntas)
                },
                coleccionesDocumentos: original.coleccionesDocumentos,
                recetas: original.recetas,
                trabajos: original.trabajos,
                artefactos: original.artefactos,
                archivado: false
            )
            try guardar(proyectos + [copia])
            proyectoSeleccionadoID = copia.id
            return copia
        }
    }

    @discardableResult
    func guardarComoPlantilla(_ proyectoID: UUID, nombre: String) throws -> PlantillaProyecto {
        try compartido.editar(releer: cargar) {
            try asegurarEscritura()
            guard let proyecto = proyecto(id: proyectoID) else { throw ErrorProyectoLocal.noExiste }
            let nombreLimpio = try Self.validarNombrePlantilla(nombre)
            guard plantillasPropias.count < PlantillaProyecto.limitePropias else {
                throw ErrorProyectoLocal.demasiadasPlantillas
            }
            let detalle = proyecto.descripcion.isEmpty
                ? TextosZona02b.texto("zona02b.proyectosalmacenproyectosswift.003", [String(describing: (proyecto.nombre))])
                : proyecto.descripcion
            let plantilla = PlantillaProyecto(
                id: UUID().uuidString,
                nombre: nombrePlantillaDisponible(nombreLimpio),
                detalle: detalle,
                color: proyecto.color,
                preferencias: proyecto.preferencias,
                usaModeloActivo: false,
                instrucciones: proyecto.instrucciones,
                recetas: proyecto.recetasProyecto,
                origen: .propia
            )
            try guardar(proyectos, plantillas: plantillasPropias + [plantilla])
            return plantilla
        }
    }

    func renombrarPlantilla(_ id: String, nombre: String) throws {
        try compartido.editar(releer: cargar) {
            try asegurarEscritura()
            guard let indice = plantillasPropias.firstIndex(where: { $0.id == id }) else {
                throw CatalogoPlantillasProyecto.plantilla(id: id) == nil
                    ? ErrorProyectoLocal.plantillaNoExiste
                    : ErrorProyectoLocal.plantillaIntegradaInmutable
            }
            let limpio = try Self.validarNombrePlantilla(nombre)
            var nuevas = plantillasPropias
            nuevas[indice].nombre = nombrePlantillaDisponible(limpio, ignorando: id)
            try guardar(proyectos, plantillas: nuevas)
        }
    }

    func borrarPlantilla(_ id: String) throws {
        try compartido.editar(releer: cargar) {
            try asegurarEscritura()
            guard plantillasPropias.contains(where: { $0.id == id }) else {
                throw CatalogoPlantillasProyecto.plantilla(id: id) == nil
                    ? ErrorProyectoLocal.plantillaNoExiste
                    : ErrorProyectoLocal.plantillaIntegradaInmutable
            }
            try guardar(proyectos, plantillas: plantillasPropias.filter { $0.id != id })
        }
    }

    /// Proyecto portable: configuración e instrucciones, más el historial de sus
    /// chats ya saneado por el exportador del chat. Nunca incluye pesos ni credenciales.
    func exportar(_ id: UUID, historial: DocumentoExportacionHistorialVLM?) throws -> Data {
        guard let proyecto = proyecto(id: id) else { throw ErrorProyectoLocal.noExiste }
        let documento = DocumentoProyectoPortable(
            tipo: DocumentoProyectoPortable.tipo,
            version: DocumentoProyectoPortable.version,
            proyecto: ConfiguracionProyectoPortable(
                nombre: proyecto.nombre,
                descripcion: proyecto.descripcion,
                color: proyecto.color,
                preferencias: proyecto.preferencias,
                instrucciones: proyecto.instrucciones,
                recetasProyecto: proyecto.recetasProyecto,
                coleccionesDocumentos: proyecto.coleccionesDocumentos,
                recetas: proyecto.recetas,
                trabajos: proyecto.trabajos,
                artefactos: proyecto.artefactos
            ),
            historial: historial
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let datos = try encoder.encode(documento)
        guard datos.count <= DocumentoProyectoPortable.limiteBytes else {
            throw ErrorProyectoLocal.archivoIncompatible
        }
        return datos
    }

    /// Importa un proyecto validado. El historial se devuelve para que la vista lo
    /// entregue al chat y asocie las conversaciones nuevas al proyecto.
    @discardableResult
    func importar(_ datos: Data) throws -> ResultadoImportacionProyecto {
        try compartido.editar(releer: cargar) {
            try asegurarEscritura()
            guard datos.count <= DocumentoProyectoPortable.limiteBytes else {
                throw ErrorProyectoLocal.archivoIncompatible
            }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let documento: DocumentoProyectoPortable
            do {
                documento = try decoder.decode(DocumentoProyectoPortable.self, from: datos)
            } catch {
                throw ErrorProyectoLocal.archivoProyectoIncompatible
            }
            guard documento.tipo == DocumentoProyectoPortable.tipo,
                  documento.version == DocumentoProyectoPortable.version else {
                throw ErrorProyectoLocal.archivoProyectoIncompatible
            }
            if let historial = documento.historial {
                let encoder = JSONEncoder()
                encoder.dateEncodingStrategy = .iso8601
                guard let historialDatos = try? encoder.encode(historial),
                      (try? ExportadorHistorialChatVLM.decodificar(historialDatos)) != nil else {
                    throw ErrorProyectoLocal.archivoProyectoIncompatible
                }
            }
            let portable = documento.proyecto
            let nombre = try Self.validarNombreProyecto(portable.nombre)
            guard portable.descripcion.count <= 500 else { throw ErrorProyectoLocal.descripcionDemasiadoLarga }
            let proyecto = ProyectoLocal(
                nombre: nombreProyectoDisponible(nombre),
                descripcion: portable.descripcion.trimmingCharacters(in: .whitespacesAndNewlines),
                color: portable.color,
                preferencias: Self.normalizar(portable.preferencias),
                instrucciones: try Self.normalizarInstrucciones(portable.instrucciones),
                recetasProyecto: try Self.normalizarRecetas(portable.recetasProyecto),
                coleccionesDocumentos: try Self.validarIdentificadores(portable.coleccionesDocumentos),
                recetas: try Self.validarIdentificadores(portable.recetas),
                trabajos: try Self.validarIdentificadores(portable.trabajos),
                artefactos: try Self.validarIdentificadores(portable.artefactos)
            )
            try ProcedenciaTextos.vigente?.anotar(llegado: portable, sobre: proyectos)
            try guardar(proyectos + [proyecto])
            proyectoSeleccionadoID = proyecto.id
            return ResultadoImportacionProyecto(proyecto: proyecto, historial: documento.historial)
        }
    }

    func asociarConversacion(_ conversacionID: UUID, a proyectoID: UUID) throws {
        try modificar(proyectoID) { proyecto in
            guard !proyectos.contains(where: { $0.id != proyectoID && $0.conversaciones.contains { $0.conversacionID == conversacionID } }) else {
                throw ErrorProyectoLocal.conversacionYaAsociada
            }
            guard !proyecto.conversaciones.contains(where: { $0.conversacionID == conversacionID }) else { return }
            proyecto.conversaciones.append(AsociacionConversacionProyecto(conversacionID: conversacionID))
        }
    }

    func desasociarConversacion(_ conversacionID: UUID, de proyectoID: UUID) throws {
        try desenlazar(de: proyectoID, titulo: TextosZona02b.texto("zona02b.proyectos.deshacer-chat")) { proyecto in
            proyecto.conversaciones.removeAll { $0.conversacionID == conversacionID }
        }
        if contextoAbierto?.proyectoID == proyectoID, contextoAbierto?.conversacionID == conversacionID {
            contextoAbierto = nil
        }
    }

    func asociarColeccion(_ coleccionID: String, a proyectoID: UUID) throws {
        let id = try Self.validarIdentificador(coleccionID)
        try modificar(proyectoID) { proyecto in
            if !proyecto.coleccionesDocumentos.contains(id) { proyecto.coleccionesDocumentos.append(id) }
        }
    }

    func desasociarColeccion(_ coleccionID: String, de proyectoID: UUID) throws {
        try desenlazar(de: proyectoID, titulo: TextosZona02b.texto("zona02b.proyectos.deshacer-coleccion")) { proyecto in
            proyecto.coleccionesDocumentos.removeAll { $0 == coleccionID }
            for indice in proyecto.conversaciones.indices {
                proyecto.conversaciones[indice].fuentesAdjuntas.removeAll { $0 == coleccionID }
            }
        }
    }

    func fijarFuentesAdjuntas(_ ids: [String], conversacion conversacionID: UUID, en proyectoID: UUID) throws {
        try modificar(proyectoID) { proyecto in
            guard let indice = proyecto.conversaciones.firstIndex(where: { $0.conversacionID == conversacionID }) else {
                throw ErrorProyectoLocal.conversacionNoAsociada
            }
            let unicas = Array(NSOrderedSet(array: ids.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }))
                .compactMap { $0 as? String }
            guard unicas.allSatisfy({ proyecto.coleccionesDocumentos.contains($0) }) else {
                throw ErrorProyectoLocal.fuenteNoAsociada
            }
            proyecto.conversaciones[indice].fuentesAdjuntas = try unicas.map(Self.validarIdentificador)
        }
    }

    func fuentesAdjuntas(proyecto proyectoID: UUID, conversacion conversacionID: UUID) -> [String] {
        guard let proyecto = proyecto(id: proyectoID), !proyecto.archivado,
              let asociacion = proyecto.conversaciones.first(where: { $0.conversacionID == conversacionID }) else { return [] }
        return asociacion.fuentesAdjuntas.filter { proyecto.coleccionesDocumentos.contains($0) }
    }

    func asociarResultado(_ id: String, tipos: Set<TipoResultadoProyecto>, a proyectoID: UUID) throws {
        let idValido = try Self.validarIdentificador(id)
        try modificar(proyectoID) { proyecto in
            if tipos.contains(.receta), !proyecto.recetas.contains(idValido) { proyecto.recetas.append(idValido) }
            if tipos.contains(.trabajo), !proyecto.trabajos.contains(idValido) { proyecto.trabajos.append(idValido) }
            if tipos.contains(.artefacto), !proyecto.artefactos.contains(idValido) { proyecto.artefactos.append(idValido) }
        }
    }

    func desasociarResultado(_ id: String, de proyectoID: UUID) throws {
        try desenlazar(de: proyectoID, titulo: TextosZona02b.texto("zona02b.proyectos.deshacer-resultado")) { proyecto in
            proyecto.recetas.removeAll { $0 == id }
            proyecto.trabajos.removeAll { $0 == id }
            proyecto.artefactos.removeAll { $0 == id }
        }
    }

    /// Pone, cambia o quita la carpeta del proyecto. No toca lo que hay en ella.
    func ponerCarpeta(_ carpeta: URL?, a id: UUID) throws {
        let ruta = carpeta.map { $0.standardizedFileURL.path(percentEncoded: false) }.map { ruta in
            ruta.count > 1 && ruta.hasSuffix("/") ? String(ruta.dropLast()) : ruta
        }
        if let ruta, let otro = proyectos.first(where: { $0.id != id && $0.carpeta == ruta }) {
            throw ErrorProyectoLocal.carpetaDeOtroProyecto(otro.nombre)
        }
        let antes = proyectos
        try modificar(id) { $0.carpeta = ruta }
        if ruta == nil {
            registrarCambio(antes: antes, titulo: TextosRevision.t("proyecto.quitar-uno"), tipo: .colecciones)
        }
    }

    func impacto(proyecto id: UUID) -> ImpactoProyecto {
        guard let proyecto = proyecto(id: id) else {
            return ImpactoProyecto(conversaciones: 0, coleccionesDocumentos: 0, recetas: 0, trabajos: 0, artefactos: 0)
        }
        return ImpactoProyecto(
            conversaciones: proyecto.conversaciones.count,
            coleccionesDocumentos: proyecto.coleccionesDocumentos.count,
            recetas: proyecto.recetas.count,
            trabajos: proyecto.trabajos.count,
            artefactos: proyecto.artefactos.count
        )
    }

    func archivarConfirmado(_ id: UUID) throws {
        try modificar(id) { proyecto in
            proyecto.archivado = true
            proyecto.conversaciones = []
            proyecto.coleccionesDocumentos = []
            proyecto.recetas = []
            proyecto.trabajos = []
            proyecto.artefactos = []
        }
        limpiarContexto(proyectoID: id)
        if proyectoSeleccionadoID == id { proyectoSeleccionadoID = activos.first?.id }
    }

    /// Devuelve un proyecto archivado a la lista de proyectos activos sin alterar
    /// almacenes externos (completar activar/desactivar en Proyectos).
    func reactivar(_ id: UUID) throws {
        try compartido.editar(releer: cargar) {
            try asegurarEscritura()
            guard let indice = proyectos.firstIndex(where: { $0.id == id }) else { throw ErrorProyectoLocal.noExiste }
            var nuevos = proyectos
            guard nuevos[indice].archivado else { return }
            nuevos[indice].archivado = false
            nuevos[indice].actualizado = .now
            try guardar(nuevos)
            proyectoSeleccionadoID = id
        }
    }

    func borrarConfirmado(_ id: UUID) throws {
        try compartido.editar(releer: cargar) {
            try asegurarEscritura()
            guard proyecto(id: id) != nil else { throw ErrorProyectoLocal.noExiste }
            try guardar(proyectos.filter { $0.id != id })
            limpiarContexto(proyectoID: id)
            if proyectoSeleccionadoID == id { proyectoSeleccionadoID = activos.first?.id }
        }
    }

    func abrirContexto(proyecto proyectoID: UUID, conversacion conversacionID: UUID) throws {
        guard let proyecto = proyecto(id: proyectoID), !proyecto.archivado else { throw ErrorProyectoLocal.noExiste }
        guard proyecto.conversaciones.contains(where: { $0.conversacionID == conversacionID }) else {
            throw ErrorProyectoLocal.conversacionNoAsociada
        }
        contextoAbierto = (proyectoID, conversacionID)
    }

    /// La autorización se vuelve a comprobar al enviar; un chat leído fuera de
    /// su proyecto no hereda sus fuentes, aunque el historial conserve el UUID.
    func contextoAdjuntoParaChat(_ conversacionID: UUID) -> ContextoChatProyecto? {
        guard let contextoAbierto, contextoAbierto.conversacionID == conversacionID,
              let proyecto = proyecto(id: contextoAbierto.proyectoID), !proyecto.archivado,
              let enlace = proyecto.conversaciones.first(where: { $0.conversacionID == conversacionID }) else { return nil }
        let fuentes = enlace.fuentesAdjuntas.filter { proyecto.coleccionesDocumentos.contains($0) }
        return ContextoChatProyecto(proyectoID: proyecto.id, proyecto: proyecto.nombre,
                                    conversacionID: conversacionID, coleccionesID: fuentes)
    }

    /// La conversación nació en un proyecto, tenga o no su contexto abierto ahora.
    func esDeUnProyecto(_ conversacionID: UUID) -> Bool {
        proyectos.contains { $0.conversaciones.contains { $0.conversacionID == conversacionID } }
    }

    func alCambiarConversacionActiva(_ conversacionID: UUID?) {
        guard let contextoAbierto, contextoAbierto.conversacionID != conversacionID else { return }
        self.contextoAbierto = nil
    }

    private func limpiarContexto(proyectoID: UUID) {
        if contextoAbierto?.proyectoID == proyectoID { contextoAbierto = nil }
    }

    /// Quita un enlace sin preguntar: ⌘Z lo devuelve tal como estaba, con sus fuentes adjuntas.
    private func desenlazar(de id: UUID, titulo: String, cambio: (inout ProyectoLocal) throws -> Void) throws {
        try compartido.editar(releer: cargar) {
            let antes = proyectos
            try modificar(id, cambio: cambio)
            registrarCambio(antes: antes, titulo: titulo, tipo: .colecciones)
        }
    }

    private func modificar(_ id: UUID, cambio: (inout ProyectoLocal) throws -> Void) throws {
        try compartido.editar(releer: cargar) {
            try asegurarEscritura()
            guard let indice = proyectos.firstIndex(where: { $0.id == id }) else { throw ErrorProyectoLocal.noExiste }
            var nuevo = proyectos
            var proyecto = nuevo[indice]
            guard !proyecto.archivado else { throw ErrorProyectoLocal.archivado }
            try cambio(&proyecto)
            proyecto.actualizado = .now
            nuevo[indice] = proyecto
            try guardar(nuevo)
        }
    }

#if !BRIDA_SIN_CAPTURAS
    /// Semilla reproducible en memoria para capturas visuales de Proyectos.
    /// Nunca escribe en el repositorio ni toca almacenes reales.
    func aplicarSemillaCaptura(_ escenario: String) {
        cargaFallida = false
        mensajeError = nil
        contextoAbierto = nil
        plantillasPropias = []
        if escenario == "vacio" {
            proyectos = []
            proyectoSeleccionadoID = nil
            return
        }
        guard ["contenido", "borrado", "cambio-modelo", "revision"].contains(escenario) else { return }

        let fecha = ArgumentosCaptura.fechaCongelada
        let chatTermico1 = UUID(uuidString: "11111111-1111-4111-8111-111111111101")!
        let chatTermico2 = UUID(uuidString: "11111111-1111-4111-8111-111111111102")!
        let chatCatalogo1 = UUID(uuidString: "11111111-1111-4111-8111-111111111103")!
        let chatManual1 = UUID(uuidString: "11111111-1111-4111-8111-111111111104")!

        let instruccionesTermico = TextosZona02b.texto("zona02b.proyectosalmacenproyectosswift.004")
        let recetaTermica = RecetaProyecto(
            id: UUID(uuidString: "33333333-3333-4333-8333-333333333301")!,
            nombre: TextosZona02b.texto("zona02b.proyectosalmacenproyectosswift.005"),
            modalidad: .imagen,
            indicacion: TextosZona02b.texto("zona02b.proyectosalmacenproyectosswift.006")
        )
        let recetaVentilacion = RecetaProyecto(
            id: UUID(uuidString: "33333333-3333-4333-8333-333333333302")!,
            nombre: TextosZona02b.texto("zona02b.proyectosalmacenproyectosswift.007"),
            modalidad: .video,
            indicacion: TextosZona02b.texto("zona02b.proyectosalmacenproyectosswift.008")
        )

        let ensayoTermico = ProyectoLocal(
            id: UUID(uuidString: "22222222-2222-4222-8222-222222222201")!,
            nombre: TextosZona02b.texto("zona02b.proyectosalmacenproyectosswift.009"),
            descripcion: TextosZona02b.texto("zona02b.proyectosalmacenproyectosswift.010"),
            color: .musgo,
            preferencias: PreferenciasProyecto(modelo: "qwen3.5-9b-mlx", harness: "directo", perfil: nil),
            instrucciones: instruccionesTermico,
            recetasProyecto: [recetaTermica, recetaVentilacion],
            conversaciones: [
                AsociacionConversacionProyecto(conversacionID: chatTermico1, fuentesAdjuntas: ["col-demo"]),
                AsociacionConversacionProyecto(conversacionID: chatTermico2, fuentesAdjuntas: []),
            ],
            coleccionesDocumentos: ["col-demo"],
            recetas: ["imagen/captura-termica", "video/captura-ventilacion"],
            trabajos: ["imagen/captura-termica", "video/captura-ventilacion"],
            artefactos: ["imagen/captura-termica", "video/captura-ventilacion", "3d/captura-carcasa"],
            archivado: false,
            creado: fecha,
            actualizado: fecha
        )
        let catalogoOtono = ProyectoLocal(
            id: UUID(uuidString: "22222222-2222-4222-8222-222222222202")!,
            nombre: TextosZona02b.texto("zona02b.proyectosalmacenproyectosswift.011"),
            descripcion: TextosZona02b.texto("zona02b.proyectosalmacenproyectosswift.012"),
            color: .tinta,
            preferencias: PreferenciasProyecto(modelo: "inkling-2-mini", harness: "omp", perfil: nil),
            instrucciones: TextosZona02b.texto("zona02b.proyectosalmacenproyectosswift.013"),
            recetasProyecto: [recetaTermica],
            conversaciones: [
                AsociacionConversacionProyecto(conversacionID: chatCatalogo1, fuentesAdjuntas: ["col-demo"]),
            ],
            coleccionesDocumentos: ["col-demo"],
            recetas: ["imagen/captura-termica"],
            trabajos: ["video/captura-ventilacion"],
            artefactos: ["imagen/captura-termica"],
            archivado: false,
            creado: fecha,
            actualizado: fecha
        )
        let manualInstalacion = ProyectoLocal(
            id: UUID(uuidString: "22222222-2222-4222-8222-222222222203")!,
            nombre: TextosZona02b.texto("zona02b.proyectosalmacenproyectosswift.014"),
            descripcion: TextosZona02b.texto("zona02b.proyectosalmacenproyectosswift.015"),
            color: .arcilla,
            preferencias: PreferenciasProyecto(modelo: "gemma-4-e4b-mlx", harness: "directo", perfil: nil),
            instrucciones: TextosZona02b.texto("zona02b.proyectosalmacenproyectosswift.016"),
            recetasProyecto: [],
            conversaciones: [
                AsociacionConversacionProyecto(conversacionID: chatManual1, fuentesAdjuntas: []),
            ],
            coleccionesDocumentos: ["col-demo"],
            recetas: ["3d/captura-carcasa"],
            trabajos: [],
            artefactos: ["3d/captura-carcasa"],
            archivado: false,
            creado: fecha,
            actualizado: fecha
        )
        let prototipoAcustico = ProyectoLocal(
            id: UUID(uuidString: "22222222-2222-4222-8222-222222222204")!,
            nombre: TextosZona02b.texto("zona02b.proyectosalmacenproyectosswift.017"),
            descripcion: TextosZona02b.texto("zona02b.proyectosalmacenproyectosswift.018"),
            color: .grafito,
            preferencias: PreferenciasProyecto(),
            conversaciones: [],
            coleccionesDocumentos: [],
            recetas: [],
            trabajos: [],
            artefactos: [],
            archivado: true,
            creado: fecha,
            actualizado: fecha
        )

        plantillasPropias = [
            PlantillaProyecto(
                id: "44444444-4444-4444-8444-444444444401",
                nombre: TextosZona02b.texto("zona02b.proyectosalmacenproyectosswift.019"),
                detalle: TextosZona02b.texto("zona02b.proyectosalmacenproyectosswift.020"),
                color: .arcilla,
                preferencias: PreferenciasProyecto(modelo: "qwen3.5-9b-mlx", harness: "directo", perfil: nil),
                usaModeloActivo: false,
                instrucciones: TextosZona02b.texto("zona02b.proyectosalmacenproyectosswift.021"),
                recetas: [recetaTermica, recetaVentilacion],
                origen: .propia
            )
        ]
        proyectos = [ensayoTermico, catalogoOtono, manualInstalacion, prototipoAcustico]
        proyectoSeleccionadoID = ensayoTermico.id
        if let carpeta = ArgumentosCaptura.revisionCarpeta() { proyectos[0].carpeta = carpeta }
    }
#endif

    private func guardar(_ nuevos: [ProyectoLocal], plantillas: [PlantillaProyecto]? = nil) throws {
        let plantillasFinales = plantillas ?? plantillasPropias
        do {
            try repositorio.guardar(nuevos, plantillas: plantillasFinales)
            proyectos = nuevos
            plantillasPropias = plantillasFinales
            mensajeError = nil
        } catch {
            mensajeError = Self.texto(error)
            throw error
        }
    }

    private func asegurarEscritura() throws {
        if cargaFallida { throw ErrorProyectoLocal.almacenNoDisponible }
    }

    private func nombreProyectoDisponible(_ base: String) -> String {
        let ocupados = Set(proyectos.map { $0.nombre.lowercased() })
        if !ocupados.contains(base.lowercased()) { return base }
        var indice = 2
        while true {
            let sufijo = " \(indice)"
            let candidato = Self.recortar(base, a: 80 - sufijo.count) + sufijo
            if !ocupados.contains(candidato.lowercased()) { return candidato }
            indice += 1
        }
    }

    private func nombrePlantillaDisponible(_ base: String, ignorando id: String? = nil) -> String {
        let ocupados = Set(plantillas.filter { $0.id != id }.map { $0.nombre.lowercased() })
        if !ocupados.contains(base.lowercased()) { return base }
        var indice = 2
        while true {
            let sufijo = " \(indice)"
            let candidato = Self.recortar(base, a: PlantillaProyecto.limiteNombre - sufijo.count) + sufijo
            if !ocupados.contains(candidato.lowercased()) { return candidato }
            indice += 1
        }
    }

    private static func validarNombreProyecto(_ valor: String) throws -> String {
        let nombre = valor.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !nombre.isEmpty else { throw ErrorProyectoLocal.nombreVacio }
        guard nombre.count <= 80 else { throw ErrorProyectoLocal.nombreDemasiadoLargo }
        return nombre
    }

    private static func validarNombrePlantilla(_ valor: String) throws -> String {
        let nombre = valor.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !nombre.isEmpty else { throw ErrorProyectoLocal.plantillaNombreVacio }
        guard nombre.count <= PlantillaProyecto.limiteNombre else {
            throw ErrorProyectoLocal.plantillaNombreDemasiadoLargo
        }
        return nombre
    }

    private static func normalizarInstrucciones(_ valor: String) throws -> String {
        let texto = valor.trimmingCharacters(in: .whitespacesAndNewlines)
        guard texto.count <= ProyectoLocal.limiteInstrucciones else {
            throw ErrorProyectoLocal.instruccionesDemasiadoLargas
        }
        return texto
    }

    private static func normalizarRecetas(_ recetas: [RecetaProyecto]) throws -> [RecetaProyecto] {
        guard recetas.count <= RecetaProyecto.limiteRecetas else { throw ErrorProyectoLocal.demasiadasRecetas }
        guard Set(recetas.map(\.id)).count == recetas.count else { throw ErrorProyectoLocal.identificadorInvalido }
        return try recetas.map(normalizarReceta)
    }

    private static func normalizarReceta(_ receta: RecetaProyecto) throws -> RecetaProyecto {
        let nombre = receta.nombre.trimmingCharacters(in: .whitespacesAndNewlines)
        let indicacion = receta.indicacion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !nombre.isEmpty else { throw ErrorProyectoLocal.recetaNombreVacio }
        guard nombre.count <= RecetaProyecto.limiteNombre else {
            throw ErrorProyectoLocal.recetaNombreDemasiadoLargo
        }
        guard indicacion.count <= RecetaProyecto.limiteIndicacion else {
            throw ErrorProyectoLocal.recetaIndicacionDemasiadoLarga
        }
        return RecetaProyecto(id: receta.id, nombre: nombre, modalidad: receta.modalidad, indicacion: indicacion)
    }

    private static func validarIdentificadores(_ valores: [String]) throws -> [String] {
        guard valores.count <= 250 else { throw ErrorProyectoLocal.identificadorInvalido }
        var vistos = Set<String>()
        var resultado: [String] = []
        for valor in valores {
            let id = try validarIdentificador(valor)
            if vistos.insert(id).inserted { resultado.append(id) }
        }
        return resultado
    }

    private static func recortar(_ texto: String, a limite: Int) -> String {
        guard texto.count > limite else { return texto }
        return String(texto.prefix(max(0, limite)))
    }

    private static func validarIdentificador(_ valor: String) throws -> String {
        let id = valor.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty, id.count <= 200, !id.contains("\n") else { throw ErrorProyectoLocal.identificadorInvalido }
        return id
    }

    private static func identificador(_ valor: String?) -> String? {
        guard let valor else { return nil }
        let id = valor.trimmingCharacters(in: .whitespacesAndNewlines)
        return id.isEmpty || id.count > 200 || id.contains("\n") ? nil : id
    }

    private static func normalizar(_ preferencias: PreferenciasProyecto) -> PreferenciasProyecto {
        PreferenciasProyecto(
            modelo: identificador(preferencias.modelo),
            harness: identificador(preferencias.harness),
            perfil: identificador(preferencias.perfil)
        )
    }

    private static func texto(_ error: Error) -> String {
        if let error = error as? LocalizedError, let descripcion = error.errorDescription { return descripcion }
        return TextosZona02b.texto("zona02b.proyectosalmacenproyectosswift.022")
    }
}

extension ProyectoLocal {
    static let ficha: [CampoEditable<ProyectoLocal>] = [
        CampoEditable(\.nombre) { OrdenPersonal.t("campo.nombre") },
        CampoEditable(\.descripcion) { OrdenPersonal.t("campo.detalle") },
        CampoEditable(\.color) { OrdenPersonal.t("campo.color") },
        CampoEditable(\.preferencias.modelo) { OrdenPersonal.t("campo.modelo") },
        CampoEditable(\.preferencias.harness) { OrdenPersonal.t("campo.motor") },
        CampoEditable(\.preferencias.perfil) { OrdenPersonal.t("campo.perfil") },
    ]
    static let guia: [CampoEditable<ProyectoLocal>] = [
        CampoEditable(\.instrucciones) { OrdenPersonal.t("campo.instrucciones") },
    ]
}

extension RecetaProyecto {
    static let editables: [CampoEditable<RecetaProyecto>] = [
        CampoEditable(\.nombre) { OrdenPersonal.t("campo.nombre") },
        CampoEditable(\.modalidad) { OrdenPersonal.t("campo.modalidad") },
        CampoEditable(\.indicacion) { OrdenPersonal.t("campo.texto") },
    ]
}

/// Los ajustes de un proyecto a medio cambiar: cómo estaban al empezar y qué dicen ahora los campos.
struct BorradorProyecto {
    let alAbrir: ProyectoLocal
    let formulario: ProyectoLocal
}
