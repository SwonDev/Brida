//
//  AlmacenRevision.swift — una revisión abierta: qué ha cambiado, qué archivo se mira y qué se ha comentado
//
//  Cada lectura fotografía la carpeta entera, así que solo hay una en marcha y de las que esperan vale la última. Los
//  archivos normales llegan todos en la primera; los enormes y los que no son texto, al abrirlos.
//

import Foundation
import GestorModelosCore
import Observation

/// De dónde salen los cambios.
nonisolated enum OrigenRevision: Sendable, Equatable {
    case carpeta(String)
    case copia(CopiaTrabajo)

    var clave: String {
        switch self {
        case .carpeta(let ruta): ruta
        case .copia(let copia): copia.id
        }
    }

    func orden(_ que: OrdenAgentes.Que, desde: Int?) -> OrdenAgentes {
        switch self {
        case .carpeta(let ruta): .verCarpeta(ruta, que)
        case .copia(let copia): .verCopia(copia.id, desde: desde, que)
        }
    }
}

/// Los archivos de una misma carpeta, como salen en la lista.
nonisolated struct GrupoArchivos: Sendable, Equatable, Identifiable {
    var id: String { carpeta }
    /// Vacía para los que están en la raíz.
    let carpeta: String
    let archivos: [ArchivoCambiado]

    static func agrupar(_ archivos: [ArchivoCambiado]) -> [GrupoArchivos] {
        let porCarpeta = Dictionary(grouping: archivos) { RutaRevision.carpeta($0.ruta) }
        return porCarpeta.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }.map { carpeta in
            GrupoArchivos(carpeta: carpeta, archivos: porCarpeta[carpeta, default: []]
                .sorted { $0.ruta.localizedStandardCompare($1.ruta) == .orderedAscending })
        }
    }
}

nonisolated enum RutaRevision {
    static func nombre(_ ruta: String) -> String { ruta.split(separator: "/").last.map(String.init) ?? ruta }
    static func carpeta(_ ruta: String) -> String { ruta.split(separator: "/").dropLast().joined(separator: "/") }
}

@Observable
@MainActor
final class AlmacenRevision {
    enum Fase: Equatable {
        case cargando, lista, sinGit
        case fallo(causa: String, detalle: String?)
    }

    /// Lo que se ve del archivo elegido.
    enum Detalle: Equatable {
        case nada
        case cargando
        case texto([FilaRevision])
        /// Tiene tantas líneas que se abre cuando se pide.
        case enorme(lineas: Int)
        case binario(ArchivoCambiado)
        /// Otro repositorio: en qué punto de su historial estaba y en cuál está.
        case repositorio(antes: String?, ahora: String?)
        case fallo(causa: String, detalle: String?)
    }

    /// Un hueco de líneas iguales que se ha pedido ver.
    enum Hueco: Equatable {
        case abriendo, abierto, fallo
    }

    struct ALaVista: Equatable {
        let foto: String
        let desde: Int?
    }

    /// Un sitio al que ir; `vez` distingue dos veces el mismo.
    struct Salto: Equatable {
        let ruta: String
        /// Nil: a donde empieza el archivo.
        let destino: Destino?
        let vez: Int
        var sitio: SitioLinea? { destino?.sitio }
    }

    /// A dónde se va: una línea y, desde la búsqueda, qué letras de ella.
    struct Destino: Equatable {
        let sitio: SitioLinea
        var parte = 0
        var letras: Range<Int>?
        /// Al ir desde la búsqueda no se le quita el teclado al campo.
        var tomarElTeclado = true
    }

    /// Las líneas cambiadas a partir de las que un archivo se abre a petición.
    static let enorme = 4_000

    private(set) var origen: OrigenRevision
    let registro: RegistroComentarios
    private(set) var fase = Fase.cargando
    private(set) var cambios: CambiosAgentes?
    /// De qué foto son los cambios que se ven y desde qué guardado se cuentan. `desde` puede ser ya el que se acaba de elegir.
    private(set) var aLaVista: ALaVista?
    private(set) var grupos: [GrupoArchivos] = []
    private(set) var actualizando = false
    /// Falló al volver a leer: lo que se ve es lo de antes.
    private(set) var falloAlActualizar: String?
    private(set) var elegido: String?
    /// Todos los archivos, uno detrás de otro, en vez del elegido solo.
    private(set) var todosSeguidos: Bool
    /// Con todos seguidos, el que se está leyendo arriba del todo. El elegido puede ser otro: el del cursor, si se ve.
    private(set) var arriba: String?
    /// Al elegido se ha llegado leyendo, no pidiéndolo.
    @ObservationIgnored private(set) var llegadoLeyendo = false
    /// Lo que se ve de cada archivo a la vista. Son miles de filas: se observa su versión.
    @ObservationIgnored private var detalles: [String: Detalle] = [:]
    var detalle: Detalle { elegido.map(detalle(de:)) ?? .nada }
    func detalle(de ruta: String) -> Detalle {
        _ = version
        return detalles[ruta] ?? .nada
    }
    /// Solo de una copia: qué pasaría al llevarla.
    private(set) var prueba: PruebaLlevar?
    private(set) var situaciones: [UUID: SituacionComentario] = [:] {
        didSet { if situaciones != oldValue { rehacerFilas() } }
    }
    private(set) var borrador: BorradorComentario? {
        didSet {
            registro.poner(borrador: borradorVacio ? nil : borrador, enLugarDe: oldValue?.comentario.id)
            if borrador?.comentario.id != oldValue?.comentario.id { rehacerFilas() }
        }
    }
    /// No hay nada escrito que perder.
    var borradorVacio: Bool {
        borrador?.comentario.texto.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true
    }
    /// Cambia cada vez que se pide escribir. Al volver a la revisión con algo a medias, no: las teclas siguen siendo del
    /// código hasta que se pida.
    private(set) var vecesAlBorrador = 0
    /// La última vez que el campo ya ha cogido el teclado.
    @ObservationIgnored var vezAtendida = 0
    /// Cambia cada vez que se deja de escribir: las teclas vuelven a ser del código, y si no se irían con el campo.
    private(set) var vecesAlCodigo = 0
    /// Los huecos de cada archivo que se han pedido ver, por su nombre.
    @ObservationIgnored private var huecosDe: [String: [Int: Hueco]] = [:]
    /// Los del elegido.
    var huecos: [Int: Hueco] { elegido.map(huecos(de:)) ?? [:] }
    func huecos(de ruta: String) -> [Int: Hueco] { huecosDe[ruta] ?? [:] }
    /// Las filas que se ven, con los comentarios en su sitio. Son miles: se comparan por su versión.
    @ObservationIgnored private(set) var filas: [FilaRevision] = []
    /// De qué archivo es cada tramo de `filas`.
    @ObservationIgnored private(set) var secciones: [SeccionFilas] = []
    private(set) var version = 0
    /// Cambia con las líneas de cualquier archivo, y no con los comentarios: la búsqueda se repite.
    private(set) var versionLineas = 0
    /// Se están leyendo los archivos que faltan para buscar en todos.
    private(set) var leyendoLoQueFalta = false
    /// Por qué alguno no se ha podido leer, la última vez que se pidió.
    private(set) var falloAlLeerLoQueFalta: String?
    private(set) var salto: Salto?
    /// Las líneas señaladas en el archivo, que es de las que se comenta.
    var senaladas: [SitioLinea] = []
    var filtro = ""
    private(set) var desde: Int?
    private(set) var modo: ModoRevision
    /// Si la ventana da para ver las dos versiones; si no, se ve seguido sin perder lo elegido.
    private(set) var sitioParaDos = true

    @ObservationIgnored private let cliente: AgentesCliente
    @ObservationIgnored private let defaults: UserDefaults
    /// Los archivos con sus líneas, de la última lectura.
    @ObservationIgnored private var leidos: [String: ArchivoCambiado] = [:]
    @ObservationIgnored private var abiertos: Set<String> = []
    /// Los que se han leído de principio a fin, para enseñar lo que sigue igual.
    @ObservationIgnored private var enterosLeidos: [String: ArchivoCambiado] = [:]
    @ObservationIgnored private var enteras: [String: Set<SitioLinea>] = [:]
    /// Con todos seguidos, los que se están leyendo aparte porque han llegado a la vista.
    @ObservationIgnored private var trayendo: Set<String> = []
    /// Cambian varias cosas a la vez: las filas se rehacen una sola vez, al acabar.
    @ObservationIgnored private var juntando = false
    @ObservationIgnored private var porRehacer = false
    /// Cada lectura nueva lleva un número: lo que llega de una anterior no se usa.
    @ObservationIgnored private var lectura = 0
    @ObservationIgnored private var ocupado = false
    @ObservationIgnored private var espera: (@MainActor () async -> Void)?
    /// El archivo que se ha pedido y todavía no ha empezado a leerse: otra lectura puede haberle quitado el turno.
    @ObservationIgnored private var porPedir: (ruta: String, todo: Bool)?
    @ObservationIgnored private var saltoPendiente: (ruta: String, destino: Destino)?
    /// El último dibujo que se ha pedido de cada archivo: si llega otro antes, vale el nuevo.
    @ObservationIgnored private var dibujos: [String: Int] = [:]
    @ObservationIgnored private var dibujo = 0

    static let claveModo = "revision.modo"
    static let claveSeguidos = "revision.todos-seguidos"

    init(origen: OrigenRevision, desde: Int? = nil, cliente: AgentesCliente = AgentesCliente(), registro: RegistroComentarios? = nil,
         defaults: UserDefaults = .standard) {
        self.origen = origen
        self.desde = desde
        self.cliente = cliente
        self.registro = registro ?? .de(clave: origen.clave)
        self.defaults = defaults
        modo = defaults.string(forKey: Self.claveModo).flatMap(ModoRevision.init(rawValue:)) ?? .seguido
        todosSeguidos = defaults.object(forKey: Self.claveSeguidos) as? Bool ?? true
        borrador = self.registro.borrador
        self.registro.alCambiar(para: self) { [weak self] in self?.hanCambiadoLosComentarios() }
    }

    private func hanCambiadoLosComentarios() {
        // Lo que se escribía aquí ya se ha guardado desde otra ventana. Si aquí dice otra cosa, sigue como corrección de ese.
        if let suyo = borrador, suyo.nuevo, let guardado = registro.comentarios.first(where: { $0.id == suyo.comentario.id }) {
            let igual = suyo.comentario.texto.trimmingCharacters(in: .whitespacesAndNewlines) == guardado.texto
            borrador = igual ? nil : BorradorComentario(comentario: suyo.comentario, nuevo: false)
        }
        rehacerFilas()
    }

    // MARK: Lo que se ve

    var archivos: [ArchivoCambiado] { grupos.flatMap(\.archivos) }

    var gruposFiltrados: [GrupoArchivos] {
        let buscado = filtro.trimmingCharacters(in: .whitespaces)
        guard !buscado.isEmpty else { return grupos }
        return grupos.compactMap { grupo in
            let suyos = grupo.archivos.filter { $0.ruta.localizedStandardContains(buscado) }
            return suyos.isEmpty ? nil : GrupoArchivos(carpeta: grupo.carpeta, archivos: suyos)
        }
    }

    var archivoElegido: ArchivoCambiado? { elegido.flatMap(archivo) }
    func archivo(_ ruta: String) -> ArchivoCambiado? { archivos.first { $0.ruta == ruta } }

    /// La posición del elegido en la lista, para «3 de 12».
    var posicion: Int? { elegido.flatMap(posicion(de:)) }
    func posicion(de ruta: String) -> Int? { archivos.firstIndex { $0.ruta == ruta }.map { $0 + 1 } }

    var conAvisos: [ArchivoCambiado] { archivos.filter { !$0.avisos.isEmpty } }

    /// Los archivos en los que se busca, con lo que se ha leído de ellos, y cuántos no se han leído enteros.
    func paraBuscar(_ ambito: AmbitoBusqueda) -> (archivos: [ArchivoBusquedaRevision], sinLeer: Int) {
        var lista: [ArchivoBusquedaRevision] = [], sinLeer = 0
        for archivo in archivos where ambito == .todos || archivo.ruta == elegido {
            // De los que se ven, también lo que sigue igual y se ha pedido ver.
            let leido = leidos[archivo.ruta]
            if let trozos = leido.flatMap({ seVe(archivo.ruta) ? trozosALaVista($0) : $0.trozos }) {
                lista.append(ArchivoBusquedaRevision(ruta: archivo.ruta, trozos: trozos))
            }
            if archivo.clase == .texto, leido?.trozos == nil || leido?.recortado == true { sinLeer += 1 }
        }
        return (lista, sinLeer)
    }

    /// Desde dónde se busca: la línea señalada del archivo que se mira.
    var partidaBusqueda: (ruta: String, sitio: SitioLinea?)? { elegido.map { ($0, senaladas.first) } }

    /// Qué hay que colorear: cambia con el archivo que se mira, con sus líneas y al leerlo entero para abrir un hueco.
    var claveColores: String? { elegido.flatMap(claveColores(de:)) }
    func claveColores(de ruta: String) -> String? {
        leidos[ruta].map { "\(ruta)|\($0.huella ?? String(versionLineas))|\($0.recortado)|\(enterosLeidos[ruta] != nil)" }
    }

    var paraColorear: ArchivoPorColorear? { elegido.flatMap(paraColorear(de:)) }
    func paraColorear(de ruta: String) -> ArchivoPorColorear? {
        guard let clave = claveColores(de: ruta), let trozos = leidos[ruta]?.trozos else { return nil }
        let entero = enterosLeidos[ruta]?.trozos.map { $0.flatMap(\.lineas).filter { $0.despues != nil }.map { String(FinDeLinea.separar($0).cuerpo) } }
        return ArchivoPorColorear(ruta: ruta, clave: clave, trozos: trozos, entero: entero, raiz: raiz)
    }

    /// Los que una unión a medias ha dejado sin resolver y no salen en la lista: nadie más los nombra.
    var sinUnirFueraDeLaLista: [String] {
        let rutas = Set(archivos.map(\.ruta))
        return (cambios?.sinUnir ?? []).filter { !rutas.contains($0) }
    }

    /// La raíz del repositorio si se ha elegido una carpeta de dentro: git las cuenta juntas, y salen cambios de fuera.
    var raizDeMas: String? {
        guard case .carpeta(let elegida) = origen, let raiz = cambios?.carpeta else { return nil }
        func deVerdad(_ ruta: String) -> String { URL(fileURLWithPath: ruta, isDirectory: true).resolvingSymlinksInPath().path }
        return deVerdad(elegida) == deVerdad(raiz) ? nil : raiz
    }

    // MARK: Vistos

    /// Deja de contar como visto si después cambia lo que tiene dentro.
    func visto(_ archivo: ArchivoCambiado) -> Bool { archivo.huella != nil && registro.vistos[archivo.ruta] == archivo.huella }

    var vistos: Int { archivos.count(where: visto) }

    /// El elegido, o el que se diga.
    func alternarVisto(_ ruta: String? = nil) {
        guard let archivo = (ruta ?? elegido).flatMap(archivo), let huella = archivo.huella else { return }
        registro.marcar(archivo.ruta, vistoComo: visto(archivo) ? nil : huella)
    }

    // MARK: Filas

    private func seVe(_ ruta: String) -> Bool { todosSeguidos || ruta == elegido }

    private func poner(_ detalle: Detalle, en ruta: String) {
        detalles[ruta] = detalle
        hanCambiadoLasLineas()
    }

    private func hanCambiadoLasLineas() {
        versionLineas += 1
        rehacerFilas()
    }

    private func deUnaVez(_ hacer: () -> Void) {
        let fuera = !juntando
        juntando = true
        hacer()
        guard fuera else { return }
        juntando = false
        if porRehacer { rehacerFilas() }
    }

    private func rehacerFilas() {
        porRehacer = juntando
        guard !juntando else { return }
        if todosSeguidos {
            (filas, secciones) = componerTodos()
        } else {
            filas = elegido.map(componerFilas(de:)) ?? []
            secciones = elegido.map { [SeccionFilas(ruta: $0, filas: 0..<filas.count)] } ?? []
        }
        version += 1
    }

    /// Los archivos uno detrás de otro. El primero no lleva cabecera: la suya es la que está siempre arriba.
    private func componerTodos() -> ([FilaRevision], [SeccionFilas]) {
        var todas: [FilaRevision] = [], secciones: [SeccionFilas] = []
        todas.reserveCapacity(filas.count + 64)
        for archivo in archivos {
            let inicio = todas.count
            if inicio > 0 { todas.append(.archivo(archivo.ruta)) }
            todas += componerFilas(de: archivo.ruta)
            if case .texto(let suyas) = detalles[archivo.ruta], !suyas.isEmpty {} else { todas.append(.aparte(archivo.ruta)) }
            secciones.append(SeccionFilas(ruta: archivo.ruta, filas: inicio..<todas.count))
        }
        return (todas, secciones)
    }

    /// Las filas de un archivo con sus comentarios en su sitio.
    private func componerFilas(de ruta: String) -> [FilaRevision] {
        let lineas: [FilaRevision] = if case .texto(let suyas) = detalles[ruta] { suyas } else { [] }
        var arriba: [FilaRevision] = [], porSitio: [SitioLinea: [FilaRevision]] = [:]
        func colocar(_ fila: FilaRevision, _ ancla: ComentarioRevision.Ancla?, _ situacion: SituacionComentario?) {
            let numero: Int? = switch situacion {
            case .lineas(_, let hasta): hasta
            case .cambiada(let cerca): cerca
            case .sinCambios(let linea): linea
            case nil: ancla?.hasta
            default: nil
            }
            if let ancla, let numero { porSitio[SitioLinea(lado: ancla.lado, numero: numero), default: []].append(fila) } else { arriba.append(fila) }
        }
        for comentario in registro.de(ruta) where comentario.id != borrador?.comentario.id {
            colocar(.comentario(comentario.id), comentario.ancla, situaciones[comentario.id])
        }
        if let borrador, borrador.comentario.archivo == ruta {
            colocar(.redactando, borrador.comentario.ancla, borrador.nuevo ? nil : situaciones[borrador.comentario.id])
        }
        guard !porSitio.isEmpty else { return arriba + lineas }
        var hechas = arriba
        hechas.reserveCapacity(lineas.count + porSitio.count)
        for fila in lineas {
            hechas.append(fila)
            for sitio in fila.sitios {
                if let suyos = porSitio.removeValue(forKey: sitio) { hechas += suyos }
            }
        }
        // Lo que no ha encontrado su sitio no se pierde de vista.
        return porSitio.values.flatMap(\.self) + hechas
    }

    // MARK: Leer

    func cargar() async {
        if case .fallo = fase { fase = .cargando }
        await enTurno { await self.leer() }
    }

    /// La copia tiene guardados nuevos. Lo que se ve se vuelve a leer aparte.
    func ponerAlDia(_ copia: CopiaTrabajo) {
        if case .copia(let mia) = origen, mia != copia { origen = .copia(copia) }
    }

    /// Lo que pasaría al llevarla, mirado desde fuera: puede haber cambiado la carpeta y no la copia.
    /// Nil: lo que se sabía ya no vale.
    func encaja(_ nueva: PruebaLlevar?) { if prueba != nueva { prueba = nueva } }

    func cambiarDesde(_ nuevo: Int?) async {
        guard nuevo != desde else { return }
        desde = nuevo
        abiertos = []
        enterosLeidos = [:]
        huecosDe = [:]
        await enTurno { await self.leer() }
    }

    private func leer() async {
        lectura += 1
        actualizando = cambios != nil
        defer { actualizando = false }
        do {
            let desde = desde, nuevos = try await cliente.cambios(origen.orden(.conLineas, desde: desde))
            recibir(nuevos)
            aLaVista = nuevos.foto.map { ALaVista(foto: $0, desde: desde) }
            await probar()
        } catch {
            let presentacion = ErrorLegible.presentar(error)
            if cambios == nil {
                fase = .fallo(causa: presentacion.causa, detalle: presentacion.detalle)
            } else {
                falloAlActualizar = presentacion.causa
            }
        }
        if let porPedir, porPedir.ruta == elegido { pedir(porPedir.ruta, todo: porPedir.todo) }
    }

    /// Que no se pueda saber no quita ver los cambios: se queda sin decir.
    private func probar() async {
        guard case .copia(let copia) = origen, copia.activa else { return }
        do {
            prueba = try await cliente.probarLlevar(copia.id)
        } catch {
            prueba = nil
        }
    }

    func recibir(_ nuevos: CambiosAgentes) { deUnaVez { ponerAlDia(con: nuevos) } }

    private func ponerAlDia(con nuevos: CambiosAgentes) {
        falloAlActualizar = nil
        let iguales = nuevos == cambios
        cambios = nuevos
        fase = nuevos.conGit ? .lista : .sinGit
        // También si todo sigue igual: puede haber cambiado un archivo que ya no está entre los cambios.
        defer { comprobarFuera() }
        guard !iguales else { return }
        porPedir = nil
        let antes = Dictionary(archivos.map { ($0.ruta, $0.huella) }) { primera, _ in primera }
        let elegidoAntes = archivoElegido, primeraVez = grupos.isEmpty
        grupos = GrupoArchivos.agrupar(nuevos.archivos)
        // Los que vienen sin sus líneas y no han cambiado conservan las que ya se pidieron.
        let huellas = Dictionary(nuevos.archivos.map { ($0.ruta, $0.huella) }) { primera, _ in primera }
        let deAntes = leidos.filter { ruta, leido in
            leido.trozos != nil && leido.huella != nil && huellas[ruta] == leido.huella
        }
        leidos = Dictionary(nuevos.archivos.filter { $0.trozos != nil }.map { ($0.ruta, $0) }) { primero, _ in primero }
            .merging(deAntes) { nuevo, _ in nuevo }
        versionLineas += 1
        enterosLeidos = enterosLeidos.filter { $0.value.huella != nil && huellas[$0.key] == $0.value.huella }
        seguirRenombrados(nuevos.archivos)
        for archivo in nuevos.archivos where archivo.trozos != nil { seguirComentarios(archivo) }
        if todosSeguidos {
            let cambian = archivos.map(\.ruta).filter { ruta in
                guard let huella = huellas[ruta] ?? nil, antes[ruta] == huella else { return true }
                return !sigueALaVista(ruta)
            }
            olvidarLoQueNoEsta(cambian: cambian)
            preparar(cambian)
            rehacerFilas()
            if arriba.map({ huellas[$0] == nil }) ?? true { arriba = archivos.first?.ruta }
        } else if let elegidoAntes, elegidoAntes.huella != nil, let ahora = archivoElegido, ahora.huella == elegidoAntes.huella, sigueALaVista(ahora.ruta) {
            // El que se mira no ha cambiado: ni se mueve ni pierde lo señalado.
            return
        }
        // Al volver a la revisión se sigue donde se estaba escribiendo.
        if primeraVez, archivoDelBorrador != nil { return irAlBorrador() }
        let ruta = elegido.flatMap { vista in
            nuevos.archivos.first { $0.ruta == vista } ?? nuevos.archivos.first { $0.rutaAntes == vista }
        }?.ruta ?? archivos.first?.ruta
        if todosSeguidos {
            // Lo que se está leyendo no se mueve: la tabla se queda donde estaba.
            if elegido != ruta { (elegido, senaladas) = (ruta, []) }
            return
        }
        elegido = nil
        detalles = [:]
        if let ruta { elegir(ruta) } else { hanCambiadoLasLineas() }
    }

    private func sigueALaVista(_ ruta: String) -> Bool {
        switch detalles[ruta] ?? .nada {
        case .nada, .cargando, .fallo: false
        case .texto, .enorme, .binario, .repositorio: true
        }
    }

    /// De los que ya no cambian no se guarda nada. Lo que se había abierto en los que cambian tampoco vale: sus líneas son otras.
    private func olvidarLoQueNoEsta(cambian: [String]) {
        let rutas = Set(archivos.map(\.ruta)), cambian = Set(cambian)
        detalles = detalles.filter { rutas.contains($0.key) }
        huecosDe = huecosDe.filter { rutas.contains($0.key) && !cambian.contains($0.key) }
        enteras = enteras.filter { rutas.contains($0.key) && !cambian.contains($0.key) }
    }

    /// Una lectura cada vez. Mientras hay una, de las que lleguen solo se hace la última.
    private func enTurno(_ hacer: @escaping @MainActor () async -> Void) async {
        guard !ocupado else {
            espera = hacer
            return
        }
        ocupado = true
        await hacer()
        while let siguiente = espera {
            espera = nil
            await siguiente()
        }
        ocupado = false
    }

    // MARK: Un archivo

    /// Con todos seguidos lleva a donde empieza, aunque ya se esté en él. Con uno solo, lo enseña.
    func elegir(_ ruta: String) {
        guard todosSeguidos || ruta != elegido, let archivo = archivo(ruta) else { return }
        llegadoLeyendo = false
        senaladas = []
        if saltoPendiente?.ruta != ruta { saltoPendiente = nil }
        if todosSeguidos {
            if elegido != ruta { elegido = ruta }
            return saltar(a: ruta, nil)
        }
        elegido = ruta
        (enteras, huecosDe, detalles) = ([:], [:], [:])
        ensenar(archivo)
    }

    /// Dónde está la vista: el archivo que se lee arriba y, si se ve, el del cursor.
    func seLee(arriba nuevo: String, cursor: String?) {
        if arriba != nuevo { arriba = nuevo }
        let suyo = cursor ?? nuevo
        guard elegido != suyo else { return }
        llegadoLeyendo = true
        elegido = suyo
    }

    func ponerTodosSeguidos(_ todos: Bool) {
        guard todos != todosSeguidos else { return }
        let ruta = elegido
        deUnaVez {
            todosSeguidos = todos
            defaults.set(todos, forKey: Self.claveSeguidos)
            senaladas = []
            detalles = detalles.filter { $0.key == ruta }
            if todos {
                arriba = ruta
                preparar(archivos.map(\.ruta).filter { !sigueALaVista($0) })
            } else if let archivo = ruta.flatMap(archivo), !sigueALaVista(archivo.ruta) {
                ensenar(archivo)
            }
            hanCambiadoLasLineas()
        }
        if todos, let ruta { saltar(a: ruta, nil) }
    }

    private func saltar(a ruta: String, _ destino: Destino?) { salto = Salto(ruta: ruta, destino: destino, vez: (salto?.vez ?? 0) + 1) }

    /// El siguiente o el anterior de los que salen en la lista.
    func mover(_ pasos: Int) {
        let rutas = gruposFiltrados.flatMap(\.archivos).map(\.ruta)
        guard !rutas.isEmpty else { return }
        let ahora = elegido.flatMap { rutas.firstIndex(of: $0) }
        elegir(rutas[min(rutas.count - 1, max(0, ahora.map { $0 + pasos } ?? 0))])
    }

    private func ensenar(_ archivo: ArchivoCambiado) {
        if let leido = leidos[archivo.ruta] {
            dibujar(leido)
        } else if esperaAQueSePida(archivo) {
            poner(.enorme(lineas: archivo.mas + archivo.menos), en: archivo.ruta)
        } else {
            pedir(archivo.ruta, todo: false)
        }
    }

    private func esperaAQueSePida(_ archivo: ArchivoCambiado) -> Bool {
        archivo.clase != .binario && archivo.mas + archivo.menos > Self.enorme && !abiertos.contains(archivo.ruta)
    }

    func abrirEnorme(_ ruta: String? = nil) {
        guard let ruta = ruta ?? elegido else { return }
        abiertos.insert(ruta)
        pedir(ruta, todo: false)
    }

    func verEntero(_ ruta: String? = nil) {
        guard let ruta = ruta ?? elegido else { return }
        pedir(ruta, todo: true)
    }

    /// Ha llegado a la vista un archivo del que solo se sabía que cambia.
    func haceFalta(_ ruta: String) {
        guard todosSeguidos, detalles[ruta] == .cargando, leidos[ruta]?.trozos == nil else { return }
        pedir(ruta, todo: false)
    }

    /// Lee uno a uno los archivos que no han llegado enteros, para poder buscar en ellos.
    func leerLoQueFalta() async {
        guard !leyendoLoQueFalta else { return }
        (leyendoLoQueFalta, falloAlLeerLoQueFalta) = (true, nil)
        defer { leyendoLoQueFalta = false }
        let deEsta = lectura
        for archivo in archivos where archivo.clase == .texto && (leidos[archivo.ruta]?.trozos == nil || leidos[archivo.ruta]?.recortado == true) {
            await enTurnoPropio {
                guard deEsta == self.lectura, !Task.isCancelled else { return }
                do {
                    let entero = try await self.cliente.archivo(self.origen.orden(.archivo(archivo.ruta, todo: true), desde: self.desde))
                    guard deEsta == self.lectura else { return }
                    // Ha cambiado entretanto: se vuelve a leer todo, para no mezclar dos momentos.
                    guard entero.huella == archivo.huella else { return await self.leer() }
                    self.leidos[archivo.ruta] = entero
                    self.versionLineas += 1
                    self.seguirComentarios(entero)
                    if self.seVe(archivo.ruta), case .texto = self.detalle(de: archivo.ruta) { self.dibujar(entero) }
                } catch {
                    // Los demás se leen igual.
                    self.falloAlLeerLoQueFalta = ErrorLegible.presentar(error).causa
                }
            }
            if deEsta != lectura || Task.isCancelled { return }
        }
    }

    func reintentarArchivo(_ ruta: String? = nil) {
        guard let ruta = ruta ?? elegido else { return }
        pedir(ruta, todo: false)
    }

    private func pedir(_ ruta: String, todo: Bool) {
        // Si ya se ve su principio, se deja a la vista mientras llega el resto.
        if !todo, detalles[ruta] != .cargando { poner(.cargando, en: ruta) }
        if todosSeguidos {
            // Pueden llegar varios a la vista a la vez: se leen todos, uno detrás de otro.
            guard trayendo.insert(ruta).inserted else { return }
            let deEsta = lectura
            Task {
                await enTurnoPropio {
                    self.trayendo.remove(ruta)
                    guard self.todosSeguidos, let archivo = self.archivo(ruta) else { return }
                    // Otra lectura ha podido traerlo mientras esperaba.
                    if deEsta != self.lectura, !todo, self.leidos[ruta] != nil { return self.ensenar(archivo) }
                    await self.leerArchivo(ruta, todo: todo)
                }
                trayendo.remove(ruta)
            }
            return
        }
        porPedir = (ruta, todo)
        let deEsta = lectura
        Task {
            await enTurno {
                // Si se ha pedido dos veces, la segunda ya no tiene nada que hacer.
                guard deEsta == self.lectura, self.elegido == ruta, self.porPedir != nil else { return }
                self.porPedir = nil
                await self.leerArchivo(ruta, todo: todo)
            }
        }
    }

    private func leerArchivo(_ ruta: String, todo: Bool) async {
        let deEsta = lectura
        do {
            let leido = try await cliente.archivo(origen.orden(.archivo(ruta, todo: todo), desde: desde))
            guard deEsta == lectura else { return }
            // Se ha leído aparte de la lista: si entretanto ha cambiado, se vuelve a leer todo y se ve una sola foto.
            if let huella = leido.huella, let suya = archivo(ruta)?.huella, huella != suya { return await leer() }
            leidos[ruta] = leido
            versionLineas += 1
            seguirComentarios(leido)
            if seVe(ruta) { dibujar(leido) }
        } catch let ErrorBackend.fallo(codigo, _) where codigo == "no_ha_cambiado" {
            // Ha dejado de cambiar mientras se miraba: la lista se ha quedado vieja.
            await leer()
        } catch {
            guard seVe(ruta) else { return }
            let presentacion = ErrorLegible.presentar(error)
            poner(.fallo(causa: presentacion.causa, detalle: presentacion.detalle), en: ruta)
        }
    }

    // MARK: Dibujar

    /// Lo que hace falta para hacer las filas de un archivo.
    private struct PorDibujar: Sendable {
        let ruta: String
        let vez: Int
        let trozos: [TrozoCambio]
        let recortado: Bool
        let hastaElFinal: Bool
        let enteras: Set<SitioLinea>
        var lineas: Int { trozos.reduce(0) { $0 + $1.lineas.count } }
    }

    private enum Dibujo {
        case hecho(Detalle)
        case falta(PorDibujar)
    }

    private var modoALaVista: ModoRevision { sitioParaDos ? modo : .seguido }

    private func planear(_ archivo: ArchivoCambiado) -> Dibujo {
        guard archivo.clase != .binario, let trozos = trozosALaVista(archivo) else { return .hecho(.binario(archivo)) }
        if archivo.clase == .repositorio {
            func punto(_ tipo: LineaCambio.Tipo) -> String? {
                trozos.flatMap(\.lineas).first { $0.tipo == tipo }?.texto.split(separator: " ").last.map { String($0.prefix(7)) }
            }
            return .hecho(.repositorio(antes: punto(.menos), ahora: punto(.mas)))
        }
        dibujo += 1
        dibujos[archivo.ruta] = dibujo
        // De uno nuevo o borrado ya se ve todo.
        let hastaElFinal = archivo.tipo == .nuevo || archivo.tipo == .borrado || huecos(de: archivo.ruta)[FilasRevision.huecoFinal] == .abierto
        return .falta(PorDibujar(ruta: archivo.ruta, vez: dibujo, trozos: trozos, recortado: archivo.recortado, hastaElFinal: hastaElFinal,
                                 enteras: enteras[archivo.ruta] ?? []))
    }

    private func dibujar(_ archivo: ArchivoCambiado) {
        switch planear(archivo) {
        case .hecho(let detalle): poner(detalle, en: archivo.ruta)
        // Lo normal cabe en un fotograma. Lo grande se prepara aparte.
        case .falta(let suyo) where suyo.lineas <= Self.enorme && suyo.enteras.isEmpty:
            poner(.texto(Self.filas(suyo, modoALaVista)), en: archivo.ruta)
            saltarSiSePuede()
        case .falta(let suyo): dibujarAparte([suyo])
        }
    }

    /// Los archivos que se ven, todos de una vez: lo que quepa en un fotograma, ya, empezando por el elegido, y el resto aparte. Mientras
    /// llega, los que ya se veían siguen como estaban.
    private func preparar(_ rutas: [String]) {
        var cuantas = 0, aparte: [PorDibujar] = []
        let porRuta = Dictionary(archivos.map { ($0.ruta, $0) }) { primero, _ in primero }
        for ruta in rutas.filter({ $0 == elegido }) + rutas.filter({ $0 != elegido }) {
            guard let leido = leidos[ruta] else {
                guard let archivo = porRuta[ruta] else { continue }
                detalles[ruta] = esperaAQueSePida(archivo) ? .enorme(lineas: archivo.mas + archivo.menos) : .cargando
                continue
            }
            switch planear(leido) {
            case .hecho(let detalle): detalles[ruta] = detalle
            case .falta(let suyo):
                cuantas += suyo.lineas
                if cuantas <= Self.enorme / 2, suyo.enteras.isEmpty {
                    detalles[ruta] = .texto(Self.filas(suyo, modoALaVista))
                } else {
                    if detalles[ruta] == nil { detalles[ruta] = .cargando }
                    aparte.append(suyo)
                }
            }
        }
        hanCambiadoLasLineas()
        if !aparte.isEmpty { dibujarAparte(aparte) }
    }

    private func dibujarAparte(_ suyos: [PorDibujar]) {
        let modo = modoALaVista
        Task {
            let hechas = await Self.preparar(suyos, modo)
            var alguna = false
            for (suyo, filas) in zip(suyos, hechas) where self.dibujos[suyo.ruta] == suyo.vez && self.seVe(suyo.ruta) {
                self.detalles[suyo.ruta] = .texto(filas)
                alguna = true
            }
            guard alguna else { return }
            self.hanCambiadoLasLineas()
            self.saltarSiSePuede()
        }
    }

    /// Vuelve a hacer lo que se ve: ha cambiado cómo se enseña, no lo que dice.
    private func redibujar() {
        if todosSeguidos {
            preparar(archivos.map(\.ruta).filter { if case .texto = detalles[$0] { true } else { false } })
        } else if let leido = elegido.flatMap({ leidos[$0] }) {
            dibujar(leido)
        }
    }

    private nonisolated static func filas(_ suyo: PorDibujar, _ modo: ModoRevision) -> [FilaRevision] {
        FilasRevision.hacer(suyo.trozos, modo: modo, recortado: suyo.recortado, hastaElFinal: suyo.hastaElFinal, enteras: suyo.enteras)
    }

    @concurrent
    private nonisolated static func preparar(_ suyos: [PorDibujar], _ modo: ModoRevision) async -> [[FilaRevision]] {
        suyos.map { filas($0, modo) }
    }

    // MARK: Lo que sigue igual

    /// Las líneas del archivo tal como se enseñan, con los huecos abiertos.
    private func trozosALaVista(_ archivo: ArchivoCambiado) -> [TrozoCambio]? {
        guard let trozos = archivo.trozos else { return nil }
        let abiertos = Set(huecos(de: archivo.ruta).filter { $0.value == .abierto }.keys)
        guard !abiertos.isEmpty, let entero = enterosLeidos[archivo.ruta]?.trozos else { return trozos }
        return FilasRevision.desplegar(trozos, con: entero.flatMap(\.lineas), huecos: abiertos)
    }

    /// Enseña las líneas iguales de un hueco. El primero de cada archivo espera a leerlo; los demás, no.
    func abrirHueco(_ hueco: Int, en suya: String? = nil) {
        guard let ruta = suya ?? elegido, let leido = leidos[ruta] else { return }
        let estado = huecos(de: ruta)[hueco]
        guard estado == nil || estado == .fallo else { return }
        if enterosLeidos[ruta] != nil {
            huecosDe[ruta, default: [:]][hueco] = .abierto
            return dibujar(leido)
        }
        huecosDe[ruta, default: [:]][hueco] = .abriendo
        rehacerFilas()
        func acabar(_ como: Hueco) { huecosDe[ruta] = huecosDe[ruta]?.mapValues { $0 == .abriendo ? como : $0 } }
        Task {
            await enTurnoPropio {
                guard self.seVe(ruta), self.huecos(de: ruta)[hueco] == .abriendo else { return }
                do {
                    let entero = try await self.cliente.archivo(self.origen.orden(.archivoEntero(ruta), desde: self.desde))
                    guard self.seVe(ruta), let leido = self.leidos[ruta] else { return }
                    guard entero.huella == leido.huella else {
                        // Ha cambiado entre medias: sus líneas ya no son las que se ven.
                        self.huecosDe[ruta] = nil
                        return await self.leer()
                    }
                    self.enterosLeidos[ruta] = entero
                    acabar(.abierto)
                    self.dibujar(leido)
                } catch {
                    guard self.seVe(ruta) else { return }
                    acabar(.fallo)
                    self.rehacerFilas()
                }
            }
        }
    }

    /// Como `enTurno`, para lo que no puede perder su sitio aunque llegue otra lectura.
    private func enTurnoPropio(_ hacer: @escaping @MainActor () async -> Void) async {
        while ocupado {
            do { try await Task.sleep(for: .milliseconds(30)) } catch { return }
        }
        await enTurno(hacer)
    }

    func ponerModo(_ nuevo: ModoRevision) {
        guard nuevo != modo else { return }
        modo = nuevo
        defaults.set(nuevo.rawValue, forKey: Self.claveModo)
        redibujar()
    }

    func ponerSitioParaDos(_ cabe: Bool) {
        guard cabe != sitioParaDos else { return }
        sitioParaDos = cabe
        if modo == .ladoALado { redibujar() }
    }

    func verLineaEntera(_ sitio: SitioLinea, en suya: String? = nil) {
        guard let ruta = suya ?? elegido, let leido = leidos[ruta] else { return }
        enteras[ruta, default: []].insert(sitio)
        dibujar(leido)
    }

    // MARK: Ir a una línea

    func ir(a coincidencia: CoincidenciaRevision) {
        ir(a: coincidencia.ruta, Destino(sitio: coincidencia.sitio, parte: coincidencia.linea.parte, letras: coincidencia.rango, tomarElTeclado: false))
    }

    func ir(a ruta: String, _ sitio: SitioLinea?) { ir(a: ruta, sitio.map { Destino(sitio: $0) }) }

    private func ir(a ruta: String, _ destino: Destino?) {
        saltoPendiente = destino.map { (ruta, $0) }
        guard let destino else { return elegir(ruta) }
        if !todosSeguidos, ruta != elegido {
            elegir(ruta)
        } else {
            llegadoLeyendo = false
            if elegido != ruta { (elegido, senaladas) = (ruta, []) }
            // Hasta que se pueda llegar a la línea, se ve su archivo.
            if todosSeguidos, !filas(de: ruta).contains(where: { $0.ensena(destino.sitio) }) { saltar(a: ruta, nil) }
            saltarSiSePuede()
        }
        if case .enorme = detalle(de: ruta) { abrirEnorme(ruta) }
        haceFalta(ruta)
    }

    private func filas(de ruta: String) -> [FilaRevision] { if case .texto(let filas) = detalles[ruta] { filas } else { [] } }

    private func saltarSiSePuede() {
        guard let (ruta, pendiente) = saltoPendiente, seVe(ruta), case .texto(let filas) = detalles[ruta] else { return }
        let sitio = pendiente.sitio
        if filas.contains(where: { $0.ensena(sitio) }) {
            // Está en lo que falta de una línea larguísima: se enseña entera y se vuelve a pasar por aquí.
            if pendiente.parte > 0, enteras[ruta]?.contains(sitio) != true { return verLineaEntera(sitio, en: ruta) }
            saltar(a: ruta, pendiente)
            saltoPendiente = nil
        } else if leidos[ruta]?.recortado == true {
            // Está más abajo de lo que ha llegado.
            pedir(ruta, todo: true)
        } else if sitio.lado == .ahora, let leido = leidos[ruta], let trozos = trozosALaVista(leido),
                  leido.tipo != .nuevo, let hueco = FilasRevision.hueco(de: sitio.numero, en: trozos), huecos(de: ruta)[hueco] == nil {
            // Está entre las que siguen igual.
            abrirHueco(hueco, en: ruta)
        } else if !huecos(de: ruta).values.contains(.abriendo) {
            saltoPendiente = nil
        }
    }

    // MARK: Comentarios

    /// Empieza a comentar las líneas señaladas, o el archivo si no hay ninguna.
    func comentar() {
        guard dejarLibreElBorrador(), let elegido else { return }
        comentar(elegido, senaladas)
    }

    /// Comenta un archivo entero, aunque haya líneas señaladas.
    func comentar(archivo ruta: String) {
        guard dejarLibreElBorrador() else { return }
        comentar(ruta, [])
    }

    private var archivoDelBorrador: ArchivoCambiado? {
        borrador.flatMap { suyo in archivos.first { $0.ruta == suyo.comentario.archivo } }
    }

    /// Solo se escribe un comentario a la vez. `false` si hay otro a medias, y entonces lleva a él.
    private func dejarLibreElBorrador() -> Bool {
        guard borrador != nil, !borradorVacio else {
            borrador = nil
            return true
        }
        // Su archivo ya no está entre los cambios: no hay dónde seguir, así que se guarda como está.
        if archivoDelBorrador == nil {
            guardarBorrador()
            return borrador == nil
        }
        seguirConElBorrador()
        return false
    }

    /// Lleva a lo que se dejó a medio escribir, aunque sea de otro archivo.
    func seguirConElBorrador() {
        vecesAlBorrador += 1
        irAlBorrador()
    }

    private func irAlBorrador() {
        guard let comentario = borrador?.comentario else { return }
        ir(a: comentario.archivo, comentario.ancla.map { SitioLinea(lado: $0.lado, numero: $0.hasta) })
    }

    private func comentar(_ ruta: String, _ sitios: [SitioLinea]) {
        // De una selección con líneas quitadas y puestas se comenta lo que queda.
        let lado: LadoRevision = sitios.contains { $0.lado == .ahora } ? .ahora : .antes
        let numeros = sitios.filter { $0.lado == lado }.map(\.numero)
        var ancla: ComentarioRevision.Ancla?
        if let primera = numeros.min(), let ultima = numeros.max(), let trozos = leidos[ruta].flatMap(trozosALaVista) {
            ancla = AnclajeComentario.anclar(lado, desde: primera, hasta: ultima, en: trozos)
        }
        borrador = BorradorComentario(comentario: ComentarioRevision(archivo: ruta, ancla: ancla, texto: ""), nuevo: true)
        vecesAlBorrador += 1
    }

    func corregir(_ id: UUID) {
        guard dejarLibreElBorrador(), let comentario = registro.comentarios.first(where: { $0.id == id }) else { return }
        borrador = BorradorComentario(comentario: comentario, nuevo: false)
        vecesAlBorrador += 1
    }

    func escribir(_ texto: String) { borrador?.comentario.texto = texto }

    func dejarDeEscribir() {
        borrador = nil
        volverAlCodigo()
    }

    func volverAlCodigo() { vecesAlCodigo += 1 }

    func guardarBorrador() {
        guard var comentario = borrador?.comentario else { return }
        comentario.texto = comentario.texto.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !comentario.texto.isEmpty else { return }
        // Uno que ya se pidió no se vuelve a mandar. Si dice otra cosa, es otro.
        let anterior = registro.pedidos.contains(comentario.id) ? registro.comentarios.first { $0.id == comentario.id } : nil
        if let anterior, anterior.texto != comentario.texto {
            comentario = ComentarioRevision(archivo: comentario.archivo, ancla: comentario.ancla, texto: comentario.texto)
        }
        guard registro.poner(comentario) else { return }
        if let anterior, anterior.id != comentario.id { registro.sustituir(anterior.id) }
        if let ancla = comentario.ancla, situaciones[comentario.id] == nil {
            situaciones[comentario.id] = .lineas(desde: ancla.desde, hasta: ancla.hasta)
        } else if comentario.ancla == nil {
            situaciones[comentario.id] = .archivo
        }
        dejarDeEscribir()
    }

    private func seguirRenombrados(_ archivos: [ArchivoCambiado]) {
        let rutas = Set(archivos.map(\.ruta))
        let nuevas = Dictionary(archivos.compactMap { a in a.rutaAntes.map { ($0, a.ruta) } }) { primera, _ in primera }
        registro.ponerAlDia { comentario in
            if !rutas.contains(comentario.archivo), let nueva = nuevas[comentario.archivo] { comentario.archivo = nueva }
        }
    }

    private func seguirComentarios(_ archivo: ArchivoCambiado) {
        guard let trozos = archivo.trozos else { return }
        registro.ponerAlDia { comentario in
            guard comentario.archivo == archivo.ruta else { return }
            guard let ancla = comentario.ancla else {
                situaciones[comentario.id] = .archivo
                return
            }
            let hallado = AnclajeComentario.seguir(ancla, en: trozos, recortado: archivo.recortado)
            situaciones[comentario.id] = hallado.situacion
            if let nueva = hallado.ancla { comentario.ancla = nueva }
        }
    }

    /// De los que ya no están entre los cambios, cuáles siguen en su archivo.
    private func comprobarFuera() {
        guard let raiz = raiz else { return }
        let rutas = Set(archivos.map(\.ruta))
        let perdidos = registro.comentarios.filter { comentario in
            guard comentario.ancla?.lado != .antes else { return false }
            return !rutas.contains(comentario.archivo) || situaciones[comentario.id] == .desaparecida
        }
        guard !perdidos.isEmpty else { return }
        let deEsta = lectura
        Task {
            let halladas = await Self.buscar(perdidos, en: raiz)
            guard deEsta == self.lectura else { return }
            self.situaciones.merge(halladas) { _, nueva in nueva }
        }
    }

    /// La carpeta de verdad a la que se refieren las rutas.
    private var raiz: String? {
        switch origen {
        case .carpeta: cambios?.carpeta
        case .copia(let copia): copia.arbol.isEmpty ? nil : copia.arbol
        }
    }

    @concurrent
    private nonisolated static func buscar(_ comentarios: [ComentarioRevision], en raiz: String) async
        -> [UUID: SituacionComentario] {
        var situaciones: [UUID: SituacionComentario] = [:]
        for (ruta, suyos) in Dictionary(grouping: comentarios, by: \.archivo) {
            let lineas = LectorArchivoRevision.lineas(raiz: raiz, ruta: ruta)
            for comentario in suyos {
                guard let ancla = comentario.ancla else {
                    situaciones[comentario.id] = lineas == nil ? .desaparecida : .archivo
                    continue
                }
                situaciones[comentario.id] = lineas.flatMap { AnclajeComentario.buscarEnArchivo(ancla, lineas: $0) }
                    .map { .sinCambios(linea: $0) } ?? .desaparecida
            }
        }
        return situaciones
    }

    /// Lo que dicen unas líneas tal como están en el archivo, para copiarlas.
    func original(_ sitios: [SitioLinea]) -> String {
        guard let trozos = elegido.flatMap({ leidos[$0] }).flatMap(trozosALaVista) else { return "" }
        let buscadas = Set(sitios)
        return trozos.flatMap(\.lineas).filter { linea in
            let sitio = linea.despues.map { SitioLinea(lado: .ahora, numero: $0) } ?? linea.antes.map { SitioLinea(lado: .antes, numero: $0) }
            return sitio.map(buscadas.contains) ?? false
        }.map { FinDeLinea.sinRetorno($0.texto).cuerpo }.joined(separator: "\n")
    }

    /// Todos los comentarios en un texto que se puede pegar en cualquier sitio.
    var comentariosEnTexto: String {
        registro.comentarios
            .sorted { ($0.archivo, $0.ancla?.desde ?? 0, $0.creado) < ($1.archivo, $1.ancla?.desde ?? 0, $1.creado) }
            .map { comentario in
                var partes = [PresentacionComentario.sitio(comentario, situaciones[comentario.id])]
                partes += (comentario.ancla?.citado ?? []).map { "> \($0.prefix(LineaVisible.tope))" }
                return (partes + [comentario.texto]).joined(separator: "\n")
            }
            .joined(separator: "\n\n")
    }
}

/// Lee un archivo de la carpeta que se revisa. La ha podido preparar otra persona: ni enlaces ni archivos especiales.
nonisolated enum LectorArchivoRevision {
    private static let tope = 8 << 20

    static func lineas(raiz: String, ruta: String) -> [String]? {
        let partes = ruta.split(separator: "/", omittingEmptySubsequences: false)
        guard !partes.contains(""), !partes.contains(".."), !partes.contains(".") else { return nil }
        let base = URL(fileURLWithPath: raiz, isDirectory: true).resolvingSymlinksInPath()
        let archivo = base.appending(path: ruta)
        guard archivo.resolvingSymlinksInPath().path == base.path + "/" + ruta else { return nil }
        let descriptor = open(archivo.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        let lector = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var datos = stat()
        guard fstat(descriptor, &datos) == 0, datos.st_mode & S_IFMT == S_IFREG, datos.st_size <= tope else { return nil }
        do {
            let contenido = try lector.read(upToCount: tope) ?? Data()
            // Por bytes: para Swift, el final de línea de Windows es una sola letra y no se partiría.
            return contenido.split(separator: 0x0A, omittingEmptySubsequences: false).map {
                String(FinDeLinea.sinRetorno(String(decoding: $0, as: UTF8.self)).cuerpo)
            }
        } catch {
            return nil
        }
    }
}
