//
//  ModeloX.swift — estado de la sección X: guardados, avisos de captura y filtros
//
//  Toda la lógica que la vista consume vive aquí y se prueba sin interfaz. La vista solo pinta
//  la fase y los avisos; nunca decide si algo se guarda.
//

import AppKit
import Foundation
import GestorModelosCore
import Observation
import UniformTypeIdentifiers

@MainActor
@Observable
final class ModeloX {
    let acciones = AccionesEnVuelo()

    enum Fase: Equatable {
        case cargando
        case listo
        case vacio
        case error(String)
    }

    /// Resultado de la última captura o acción, para mostrarlo en el navegador. Caduca solo.
    enum Aviso: Equatable {
        case guardado
        /// La publicación ya estaba guardada: no se ha duplicado nada.
        case yaGuardado
        /// Se añadieron respuestas nuevas al hilo ya guardado; con 0, lo que le faltaba a la publicación.
        case hiloActualizado(nuevas: Int)
        case rotura(MotivoRoturaX)
        case fallo(String)
        /// Se acaban de quitar esas, y se pueden recuperar.
        case quitadas(Int)
        case hecho(String)
    }

    /// Autor de los guardados y cuántos tiene, para el filtro.
    struct Autor: Identifiable, Equatable {
        let usuario: String
        let recuento: Int
        var id: String { usuario }
    }

    /// Cómo se reparte la lista.
    enum Agrupacion: String, CaseIterable, Sendable { case categoria, tema, coleccion, ninguna }

    struct Grupo: Identifiable, Equatable {
        let id: String
        let titulo: String
        let elementos: [ElementoX]
        /// La categoría que lo llena, si es una.
        var categoria: UUID?
    }

    struct Coleccion: Identifiable, Equatable {
        let nombre: String
        let recuento: Int
        var id: String { nombre }
        var titulo: String { ColeccionX.titulo(nombre) }
    }

    /// Estado de investigación del marcador por el que se puede filtrar la lista.
    /// `sinMarcador` agrupa los elementos que aún no tienen marcador: no tienen
    /// investigación ni integración que mostrar.
    enum FiltroInvestigacionX: String, CaseIterable, Sendable {
        case sinMarcador
        case pendiente
        case enCurso
        case parcial
        case completa
        case error
        case descartada

        /// El estado de investigación que identifica este filtro, o `nil` cuando el
        /// filtro es «sin marcador» (elementos sin marcador).
        var estado: EstadoInvestigacion? {
            switch self {
            case .sinMarcador: nil
            case .pendiente: .pendiente
            case .enCurso: .enCurso
            case .parcial: .parcial
            case .completa: .completa
            case .error: .error
            case .descartada: .descartada
            }
        }
    }

    private(set) var fase: Fase = .cargando
    /// En el orden elegido.
    private(set) var elementos: [ElementoX] = []
    private(set) var aviso: Aviso?
    /// Elemento cuya ficha está abierta; `nil` si ninguna. La ficha vive bajo la lista.
    private(set) var seleccionado: UUID?
    var consulta = "" {
        didSet {
            guard consulta != oldValue else { return }
            significado = []
            seleccion = []
            buscandoParecidas = porSignificado != nil && consulta.trimmingCharacters(in: .whitespacesAndNewlines).count >= 3
        }
    }
    /// Al cambiar un filtro se cierra la ficha abierta: puede dejar a su publicación fuera de la lista y no debe reaparecer
    /// al quitarlo.
    var filtros = FiltrosX() {
        didSet {
            guard filtros != oldValue else { return }
            cerrarFicha()
            seleccion = []
        }
    }
    var orden: OrdenX = .guardado {
        didSet { if orden != oldValue { elementos = orden.ordenar(elementos) } }
    }
    /// Por categorías; lo que no está en ninguna va detrás.
    var agrupacion: Agrupacion = .categoria
    /// Las marcadas para hacer algo con todas a la vez.
    var seleccion: Set<UUID> = []
    /// Lo que se parece a la consulta aunque no lleve sus palabras, lo más parecido delante.
    private(set) var significado: [UUID] = []
    /// Se está comparando la consulta con lo guardado.
    private(set) var buscandoParecidas = false
    /// Las que se acaban de quitar, para «Recuperar», y dónde está su paso en ⌘Z.
    @ObservationIgnored private var recuperables: (elementos: [ElementoX], paso: UUID)?
    /// La última que se guardó desde el navegador, para abrirla desde su aviso.
    private(set) var ultimaGuardada: UUID?
    private(set) var categorias: [CategoriaX] = []
    /// En qué categorías está cada publicación, en el orden de la lista de categorías. Se calcula al leer.
    private(set) var categoriasDe: [UUID: [UUID]] = [:]
    /// Publicación que hay que abrir en cuanto se lea la lista: la que se dejó para ir a un modelo.
    @ObservationIgnored private var porAbrir: UUID?
    /// Lo que se puede buscar de cada una y lo que lleva dentro, calculado al leer.
    private var fichas: [UUID: Ficha] = [:]
    @ObservationIgnored private var cuentas: (clave: Int, valor: Cuentas)?
    @ObservationIgnored private var repartido: (clave: Reparto, grupos: [Grupo])?
    /// Cambia con cada lectura, para saber si lo ya repartido sigue valiendo.
    private var lectura = 0
    @ObservationIgnored let deshacer: PilaDeshacer
    /// Busca por significado; `nil` si no hay con qué.
    typealias PorSignificado = @Sendable (_ consulta: String) async throws -> ParecidasX?
    @ObservationIgnored private let porSignificado: PorSignificado?
    static let enElServicio: PorSignificado = { try await BackendCliente().parecidasX($0) }

    private let almacen: AlmacenColeccionesX
    private let almacenCategorias: AlmacenCategoriasX
    private let duracionAviso: Duration
    /// Abre enlaces en el navegador del usuario. Las pruebas inyectan un doble; en
    /// producción es el navegador del sistema. Solo se llama con enlaces validados.
    typealias AbridorEnlace = @MainActor (URL) -> Bool
    @ObservationIgnored private let abridorEnlace: AbridorEnlace
    @ObservationIgnored private var caducidadAviso: Task<Void, Never>?

    init(almacen: AlmacenColeccionesX? = nil, categorias: AlmacenCategoriasX? = nil, duracionAviso: Duration = .seconds(6),
         deshacer: PilaDeshacer = .compartida, porSignificado: PorSignificado? = nil, abridorEnlace: @escaping AbridorEnlace = { NSWorkspace.shared.open($0) }) {
        self.almacen = almacen ?? AlmacenColeccionesX(archivo: Self.archivoPorOmision)
        almacenCategorias = categorias ?? AlmacenCategoriasX(
            archivo: Self.archivoDeCategorias)
        self.duracionAviso = duracionAviso
        self.deshacer = deshacer
        self.porSignificado = porSignificado
        self.abridorEnlace = abridorEnlace
    }

    /// `Application Support/Brida/X/guardados.json`; en el build de pruebas, un temporal propio.
    static var archivoPorOmision: URL {
        AlmacenBrida.base()
            .appendingPathComponent("X", isDirectory: true)
            .appendingPathComponent("guardados.json")
    }

    static var archivoDeCategorias: URL { archivoPorOmision.deletingLastPathComponent().appendingPathComponent("categorias.json") }

    /// Lo que se ve, en el orden en que se ve: es el que recorren las flechas.
    var filtrados: [ElementoX] { grupos.flatMap(\.elementos) }

    /// Los grupos que se ven, cada uno en el orden elegido.
    var grupos: [Grupo] {
        let clave = Reparto(lectura: lectura, consulta: consulta, filtros: filtros, orden: orden, agrupacion: agrupacion, significado: significado)
        if let repartido, repartido.clave == clave { return repartido.grupos }
        let nuevos = repartir()
        repartido = (clave, nuevos)
        return nuevos
    }

    private struct Reparto: Equatable {
        let lectura: Int, consulta: String, filtros: FiltrosX, orden: OrdenX, agrupacion: Agrupacion, significado: [UUID]
    }

    static let grupoSinCategoria = "sin-categoria"
    static let grupoParecidas = "parecidas"

    private func repartir() -> [Grupo] {
        let visibles = coincidentes
        var salida: [Grupo]
        switch agrupacion {
        case .categoria:
            // Una publicación se enseña una vez: en la primera de sus categorías, o en la primera de las que se filtran.
            let porCategoria = Dictionary(grouping: visibles) { elemento in
                let suyas = categoriasDe[elemento.id] ?? []
                return filtros.categorias.isEmpty ? suyas.first : suyas.first(where: filtros.categorias.contains)
            }
            salida = categorias.compactMap { categoria in
                porCategoria[categoria.id].map {
                    Grupo(id: "categoria-\(categoria.id)", titulo: categoria.titulo, elementos: $0, categoria: categoria.id)
                }
            }
            if let sueltas = porCategoria[nil] {
                salida.append(Grupo(id: Self.grupoSinCategoria, titulo: TextosZona02e.t("x.categoria.sin"), elementos: sueltas))
            }
        case .tema:
            let porTema = Dictionary(grouping: visibles, by: Self.tema)
            salida = TemaX.allCases.compactMap { tema in
                porTema[tema].map { Grupo(id: tema.rawValue, titulo: tema.titulo, elementos: $0) }
            }
        case .coleccion:
            let porColeccion = Dictionary(grouping: visibles, by: Self.coleccion)
            salida = colecciones.compactMap { coleccion in
                porColeccion[coleccion.nombre].map { Grupo(id: coleccion.nombre, titulo: coleccion.titulo, elementos: $0) }
            }
        case .ninguna:
            salida = visibles.isEmpty ? [] : [Grupo(id: "todas", titulo: TextosZona02e.t("x.orden.\(orden.rawValue)"), elementos: visibles)]
        }
        if !significado.isEmpty {
            let vistas = Set(visibles.map(\.id))
            let porId = Dictionary(elementos.map { ($0.id, $0) }, uniquingKeysWith: { una, _ in una })
            let parecidas = significado.filter { !vistas.contains($0) }.compactMap { porId[$0] }.filter(pasaFiltros)
            if !parecidas.isEmpty {
                salida.append(Grupo(id: Self.grupoParecidas, titulo: TextosZona02e.t("x.buscar.parecidas"), elementos: parecidas))
            }
        }
        return salida
    }

    /// Lo que se sabe de cada publicación sin volver a leerla.
    private struct Ficha: Sendable {
        let elemento: ElementoX
        let categorias: [UUID]
        let texto: TextoBuscableX
        let contenido: Set<ContenidoX>
    }

    /// Cuántas hay de cada cosa, para los filtros.
    struct Cuentas {
        var autores: [Autor] = []
        var temas: [(tema: TemaX, recuento: Int)] = []
        var colecciones: [Coleccion] = []
        var categorias: [UUID: Int] = [:]
        var sinCategoria = 0
        var contenido: [ContenidoX: Int] = [:]
        var investigacion: [FiltroInvestigacionX: Int] = [:]
        /// Las más usadas delante.
        var etiquetas: [(nombre: String, recuento: Int)] = []
        var favoritas = 0
        var fueraDeX = 0
    }

    var recuentos: Cuentas {
        if let cuentas, cuentas.clave == lectura { return cuentas.valor }
        var nuevas = Cuentas()
        nuevas.autores = Dictionary(grouping: elementos, by: \.raiz.usuario)
            .map { Autor(usuario: $0.key, recuento: $0.value.count) }
            .sorted { $0.usuario.localizedCaseInsensitiveCompare($1.usuario) == .orderedAscending }
        let porTema = Dictionary(grouping: elementos, by: Self.tema).mapValues(\.count)
        nuevas.temas = TemaX.allCases.compactMap { tema in porTema[tema].map { (tema, $0) } }
        nuevas.colecciones = Dictionary(grouping: elementos, by: Self.coleccion)
            .map { Coleccion(nombre: $0.key, recuento: $0.value.count) }
            .sorted { una, otra in
                if ColeccionX.esPorOmision(una.nombre) != ColeccionX.esPorOmision(otra.nombre) { return ColeccionX.esPorOmision(una.nombre) }
                return una.nombre.localizedCaseInsensitiveCompare(otra.nombre) == .orderedAscending
            }
        let porEtiqueta = Dictionary(grouping: elementos.flatMap { $0.marcador?.etiquetas ?? [] }) { $0 }.mapValues(\.count)
        nuevas.etiquetas = porEtiqueta.map { (nombre: $0.key, recuento: $0.value) }
            .sorted { ($1.recuento, $0.nombre) < ($0.recuento, $1.nombre) }
        nuevas.fueraDeX = elementos.count { $0.fueraDeX == true }
        nuevas.favoritas = elementos.count { $0.marcador?.favorita == true }
        for elemento in elementos {
            let suyas = categoriasDe[elemento.id] ?? []
            if suyas.isEmpty { nuevas.sinCategoria += 1 }
            for id in suyas { nuevas.categorias[id, default: 0] += 1 }
            for cosa in fichas[elemento.id]?.contenido ?? [] { nuevas.contenido[cosa, default: 0] += 1 }
            for filtro in FiltroInvestigacionX.allCases where Self.cumpleFiltroInvestigacion(elemento, filtro) {
                nuevas.investigacion[filtro, default: 0] += 1
            }
        }
        cuentas = (lectura, nuevas)
        return nuevas
    }

    static func tema(_ elemento: ElementoX) -> TemaX { elemento.marcador?.tema ?? .otros }

    static func coleccion(_ elemento: ElementoX) -> String {
        ColeccionX.esPorOmision(elemento.coleccion) ? ColeccionX.porOmision : elemento.coleccion
    }

    /// Las colecciones en uso; la de por omisión, delante.
    var colecciones: [Coleccion] { recuentos.colecciones }
    var temas: [(tema: TemaX, recuento: Int)] { recuentos.temas }
    var autores: [Autor] { recuentos.autores }

    /// Cuántas esperan a que un modelo las lea.
    var pendientes: Int { elementos.count { $0.marcador?.investigacion == .pendiente } }

    private var coincidentes: [ElementoX] {
        let terminos = TextoBuscableX.terminos(consulta)
        guard !terminos.isEmpty || !filtros.vacio else { return elementos }
        return elementos.filter { pasaFiltros($0) && (terminos.isEmpty || fichas[$0.id]?.texto.casa(terminos) == true) }
    }

    private func pasaFiltros(_ elemento: ElementoX) -> Bool {
        let suyas = categoriasDe[elemento.id] ?? []
        if !filtros.categorias.isEmpty || filtros.sinCategoria,
           !(filtros.sinCategoria && suyas.isEmpty), !suyas.contains(where: filtros.categorias.contains) { return false }
        if filtros.soloFueraDeX, elemento.fueraDeX != true { return false }
        if filtros.soloFavoritas, elemento.marcador?.favorita != true { return false }
        if !filtros.etiquetas.isEmpty, filtros.etiquetas.isDisjoint(with: elemento.marcador?.etiquetas ?? []) { return false }
        if !filtros.autores.isEmpty, !filtros.autores.contains(elemento.raiz.usuario) { return false }
        if !filtros.temas.isEmpty, !filtros.temas.contains(Self.tema(elemento)) { return false }
        if !filtros.colecciones.isEmpty, !filtros.colecciones.contains(Self.coleccion(elemento)) { return false }
        if !filtros.investigacion.isEmpty, !filtros.investigacion.contains(where: { Self.cumpleFiltroInvestigacion(elemento, $0) }) { return false }
        if !filtros.contenido.isEmpty, filtros.contenido.isDisjoint(with: fichas[elemento.id]?.contenido ?? []) { return false }
        if let plazo = filtros.plazo, (elemento.raiz.fecha ?? .distantPast) < plazo.desde(.now) { return false }
        return true
    }

    /// Cuántos elementos casan con un filtro de investigación; el panel lo muestra.
    func cuentaInvestigacion(_ filtro: FiltroInvestigacionX) -> Int { recuentos.investigacion[filtro] ?? 0 }

    private static func cumpleFiltroInvestigacion(_ elemento: ElementoX, _ filtro: FiltroInvestigacionX) -> Bool {
        guard let estado = filtro.estado else { return elemento.marcador == nil }
        return (elemento.marcador?.investigacion ?? .pendiente) == estado
    }

    func cargar() async {
        do {
            try await recargar()
            if let porAbrir {
                self.porAbrir = nil
                abrir(porAbrir)
            }
            MedicionArranque.registrar("datos-listos", seccion: "x", origen: "disco")
        } catch {
            fase = .error(Self.causa(de: error))
        }
    }

    /// Valida el mensaje JSON del script y lo guarda sin repetir publicaciones. Una captura rota no
    /// toca el almacén. Recibe `Data` porque el cuerpo de WebKit no cruza entre actores.
    func recibirCaptura(_ datos: Data, origen: OrigenCapturaX = .botonBrida, admiteMarcadas: Bool = true) async {
        guard let cuerpo = try? JSONSerialization.jsonObject(with: datos) else {
            mostrar(.fallo(TextosZona02d.t("x.modelo.formato")))
            return
        }
        // Se ha marcado en X, no con el botón de Brida.
        let marcada = (cuerpo as? [String: Any])?["gesto"] as? String == SelectoresX.gestoMarcador
        if marcada, !admiteMarcadas { return }
        switch ValidadorCapturaX.validar(cuerpo) {
        case let .failure(.noDisponible(motivo)):
            mostrar(.rotura(motivo))
        case .failure(.formatoNoReconocido):
            mostrar(.fallo(TextosZona02d.t("x.modelo.formato")))
        case let .success(captura):
            do {
                switch try await almacen.guardar(captura, origen: marcada ? .marcadorX : origen) {
                case let .guardado(id): (ultimaGuardada, _) = (id, mostrar(.guardado))
                case let .actualizado(id, nuevas): (ultimaGuardada, _) = (id, mostrar(.hiloActualizado(nuevas: nuevas)))
                case let .duplicado(id): (ultimaGuardada, _) = (id, mostrar(.yaGuardado))
                }
                try await recargar()
            } catch {
                mostrar(.fallo(Self.causa(de: error)))
                fase = .error(Self.causa(de: error))
            }
        }
    }

    /// Guarda las publicaciones de X cuyos enlaces haya en un texto copiado. De un enlace solo se sabe cuál es: el texto
    /// llega después, si se trae con los marcadores o se guarda desde el navegador.
    func guardarEnlaces(de texto: String) async {
        var vistas = Set<String>()
        let capturas = texto.components(separatedBy: .whitespacesAndNewlines).prefix(500)
            .compactMap { CapturaX(enlace: $0) }
            .filter { vistas.insert($0.raiz.identificador).inserted }
        guard !capturas.isEmpty else {
            mostrar(.fallo(TextosZona02e.t("x.enlaces.ninguno")))
            return
        }
        do {
            let lote = try await almacen.guardarLote(capturas, origen: .enlaceCopiado)
            mostrar(lote.nuevas > 0 ? .guardado : .yaGuardado)
            try await recargar()
            let ultimo = capturas.last?.raiz.identificador
            ultimaGuardada = elementos.first { $0.publicaciones.contains { $0.identificador == ultimo } }?.id
        } catch {
            mostrar(.fallo(Self.causa(de: error)))
        }
    }

    /// Guarda algo leído en X, con lo que su autor siguió escribiendo si se conoce.
    func guardar(_ captura: CapturaX) async {
        do {
            let lote = try await almacen.guardarLote([captura], origen: .botonBrida)
            mostrar(lote.nuevas > 0 ? .guardado : .yaGuardado)
            try await recargar()
            ultimaGuardada = elementos.first { $0.publicaciones.contains { $0.identificador == captura.raiz.identificador } }?.id
        } catch {
            mostrar(.fallo(Self.causa(de: error)))
        }
    }

    /// Identificadores de todo lo guardado, respuestas incluidas.
    var identificadores: Set<String> { Set(elementos.flatMap(\.publicaciones).map(\.identificador)) }

    // MARK: - Hacer algo con una o con varias

    /// Las marcadas; si no hay ninguna, esa.
    func elegidas(con id: UUID) -> Set<UUID> { seleccion.contains(id) ? seleccion : [id] }

    private func elementos(_ ids: Set<UUID>) -> [ElementoX] { elementos.filter { ids.contains($0.id) } }

    /// Las quita sin preguntar: se recuperan con «Recuperar» o con ⌘Z, y no vuelven solas con los marcadores de X.
    func quitar(_ ids: Set<UUID>) async {
        guard let quitados = await quitarSinMas(ids), !quitados.isEmpty else { return }
        mostrar(.quitadas(quitados.count))
        let paso = deshacer.registrarRetirable(titulo: Self.cuantas("x.deshacer.quitar", quitados.count), tipo: .colecciones,
            deshacer: { [weak self] in await self?.reponer(quitados) ?? false },
            rehacer: { [weak self] in await self?.quitarSinMas(Set(quitados.map(\.id))) != nil })
        recuperables = (quitados, paso)
    }

    private func quitarSinMas(_ ids: Set<UUID>) async -> [ElementoX]? {
        do {
            let quitados = try await almacen.eliminar(ids)
            seleccion.subtract(ids)
            if let seleccionado, ids.contains(seleccionado) { cerrarFicha() }
            try await recargar()
            return quitados
        } catch {
            mostrar(.fallo(Self.causa(de: error)))
            return nil
        }
    }

    private func reponer(_ quitados: [ElementoX]) async -> Bool {
        do {
            try await almacen.reponer(quitados)
            aviso = nil
            try await recargar()
            return true
        } catch {
            mostrar(.fallo(Self.causa(de: error)))
            return false
        }
    }

    /// «Recuperar» del aviso: devuelve las que dice el aviso, aunque después se haya hecho otra cosa que ⌘Z desharía antes.
    func recuperarQuitadas() async {
        guard let recuperables, await reponer(recuperables.elementos) else { return }
        deshacer.retirar(recuperables.paso)
        self.recuperables = nil
    }

    /// Las que se quitaron y no vuelven al traer los marcadores. Un archivo ilegible ya lo dice la lista.
    func quitadas() async -> Int {
        do { return try await almacen.quitadas() } catch { return 0 }
    }

    func dejarVolverQuitadas() async -> String? {
        do {
            try await almacen.olvidarQuitadas()
            return nil
        } catch {
            return Self.causa(de: error)
        }
    }

    /// Cambia publicaciones de colección. Devuelve por qué no se pudo, o `nil` si está hecho.
    func mover(_ ids: Set<UUID>, a coleccion: String) async -> String? {
        let antes = Dictionary(elementos(ids).map { ($0.id, $0.coleccion) }, uniquingKeysWith: { una, _ in una })
        let causa = await colocar(antes.mapValues { _ in coleccion })
        if causa == nil {
            deshacer.registrarAccion(titulo: Self.cuantas("x.deshacer.mover", antes.count), tipo: .colecciones,
                deshacer: { [weak self] in await self?.colocar(antes) == .some(nil) },
                rehacer: { [weak self] in await self?.colocar(antes.mapValues { _ in coleccion }) == .some(nil) })
        }
        return causa
    }

    func mover(_ elemento: ElementoX, a coleccion: String) async -> String? {
        await unaVez(elemento) {
            if let causa = await self.mover([elemento.id], a: coleccion) { throw CausaX(texto: causa) }
        }
    }

    private struct CausaX: Error { let texto: String }

    private func colocar(_ destinos: [UUID: String]) async -> String? {
        do {
            try await almacen.mover(destinos)
            try await recargar()
            filtros.colecciones.formIntersection(colecciones.map(\.nombre))
            return nil
        } catch {
            return Self.causa(de: error)
        }
    }

    /// Guarda la nota de la persona. Devuelve por qué no se pudo, o `nil`.
    func anotar(_ elemento: ElementoX, _ nota: String) async -> String? {
        let antes = elementos.first { $0.id == elemento.id }?.marcador?.nota ?? ""
        let causa = await escribirNota(elemento.id, nota)
        if causa == nil, antes != nota.recortadaComoNota {
            deshacer.registrarAccion(titulo: TextosZona02e.t("x.deshacer.nota"), tipo: .colecciones,
                deshacer: { [weak self] in await self?.escribirNota(elemento.id, antes) == .some(nil) },
                rehacer: { [weak self] in await self?.escribirNota(elemento.id, nota) == .some(nil) })
        }
        return causa
    }

    private func escribirNota(_ id: UUID, _ nota: String) async -> String? {
        do {
            try await almacen.anotar(id, nota)
            try await recargar()
            return nil
        } catch {
            return Self.causa(de: error)
        }
    }

    // MARK: - Favoritas y etiquetas

    /// Lo que se puede deshacer de lo que la persona pone en una publicación.
    private struct Puesto: Equatable {
        let favorita: Bool, etiquetas: [String], dePersona: Bool

        init(_ marcador: MarcadorBridaX?) {
            favorita = marcador?.favorita ?? false
            etiquetas = marcador?.etiquetas ?? []
            dePersona = marcador?.etiquetasDePersona ?? false
        }
    }

    func destacar(_ ids: Set<UUID>, _ favorita: Bool) async -> String? {
        await cambiarPuesto(ids, titulo: Self.cuantas(favorita ? "x.deshacer.favorita" : "x.deshacer.no-favorita", ids.count)) { $0.favorita = favorita }
    }

    /// Añade y quita etiquetas a varias a la vez, sin tocar las demás que tengan.
    func etiquetar(_ ids: Set<UUID>, poner: [String] = [], quitar: Set<String> = []) async -> String? {
        await cambiarPuesto(ids, titulo: Self.cuantas("x.deshacer.etiquetas", ids.count)) { marcador in
            marcador.etiquetas = MarcadorBridaX.etiquetasLimpias(marcador.etiquetas.filter { !quitar.contains($0) } + poner)
            marcador.etiquetasDePersona = true
        }
    }

    private func cambiarPuesto(_ ids: Set<UUID>, titulo: String, _ cambio: @escaping (inout MarcadorBridaX) -> Void) async -> String? {
        let antes = Dictionary(elementos(ids).map { ($0.id, Puesto($0.marcador)) }, uniquingKeysWith: { una, _ in una })
        guard !antes.isEmpty else { return nil }
        var despues: [UUID: Puesto] = [:]
        for elemento in elementos(ids) {
            var marcador = elemento.marcador ?? .nuevo(ahora: .now)
            cambio(&marcador)
            despues[elemento.id] = Puesto(marcador)
        }
        guard antes != despues else { return nil }
        let causa = await poner(despues)
        if causa == nil {
            let (hecho, previo) = (despues, antes)
            deshacer.registrarAccion(titulo: titulo, tipo: .colecciones,
                deshacer: { [weak self] in await self?.poner(previo) == .some(nil) },
                rehacer: { [weak self] in await self?.poner(hecho) == .some(nil) })
        }
        return causa
    }

    private func poner(_ puestos: [UUID: Puesto]) async -> String? {
        do {
            try await almacen.cambiarMarcadores(Set(puestos.keys)) { id, marcador in
                guard let puesto = puestos[id] else { return }
                marcador.favorita = puesto.favorita
                marcador.etiquetas = puesto.etiquetas
                marcador.etiquetasDePersona = puesto.dePersona
            }
            try await recargar()
            filtros.etiquetas.formIntersection(recuentos.etiquetas.map(\.nombre))
            return nil
        } catch {
            return Self.causa(de: error)
        }
    }

    /// Lo que se copia de unas publicaciones: su dirección y las que llevan dentro.
    func enlaces(de ids: Set<UUID>) -> [String] { Self.enlaces(elementos(ids)) }

    static func enlaces(_ elementos: [ElementoX]) -> [String] {
        var vistos = Set<String>()
        return elementos.flatMap(\.publicaciones)
            .flatMap { [$0.urlCanonica] + $0.enlaces.map(\.url.absoluteString) }
            .filter { vistos.insert($0).inserted }
    }

    static func cuantas(_ clave: String, _ n: Int) -> String {
        n == 1 ? TextosZona02e.t("\(clave)-una") : TextosZona02e.t("\(clave)-varias", FormatoNumeros.entero(n))
    }

    /// Completa la búsqueda con lo que se parece aunque lo diga de otra forma. Sin servicio, la búsqueda por palabras basta.
    func buscarPorSignificado() async {
        let pedida = consulta.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let porSignificado, pedida.count >= 3 else { return }
        var faltaban = Int.max
        buscandoParecidas = true
        // La consulta siguiente ya está buscando: su aviso no es de esta.
        defer { if !Task.isCancelled { buscandoParecidas = false } }
        do {
            // La primera vez hay que comparar todo lo guardado, por tandas: lo que se va sabiendo se enseña ya.
            while let parecidas = try await porSignificado(pedida) {
                guard !Task.isCancelled, consulta.trimmingCharacters(in: .whitespacesAndNewlines) == pedida else { return }
                significado = parecidas.ids
                guard parecidas.faltan > 0, parecidas.faltan < faltaban else { return }
                faltaban = parecidas.faltan
            }
        } catch {
            significado = []
        }
    }

    /// Vuelve a leer una publicación desde el principio. Devuelve por qué no se pudo pedir, o `nil`.
    func repetir(_ elemento: ElementoX, con analizador: AnalizadorGuardadosX) async -> String? {
        await unaVez(elemento) { try await analizador.repetir(elemento) }
    }

    /// Lo que se pide para una publicación, sin repetirlo mientras no acaba. Devuelve la causa si falla.
    private func unaVez(_ elemento: ElementoX, _ accion: @MainActor () async throws -> Void) async -> String? {
        var causa: String?
        await acciones.unaVez(elemento.id.uuidString) {
            do { try await accion() } catch { causa = Self.causa(de: error) }
        }
        return causa
    }

    /// Abre la ficha de una publicación aunque un filtro la oculte. Si la lista no se ha leído, al leerla.
    /// La publicación guardada que tiene esa dirección, si está.
    func guardada(_ direccion: URL) -> UUID? {
        guard let clave = URLCanonicaX.canonica(direccion.absoluteString) else { return nil }
        return elementos.first { $0.publicaciones.contains { $0.urlCanonica == clave } }?.id
    }

    func abrir(_ id: UUID) {
        guard elementos.contains(where: { $0.id == id }) else {
            if fase == .cargando { porAbrir = id }
            return
        }
        if !filtrados.contains(where: { $0.id == id }) {
            consulta = ""
            filtros = FiltrosX()
        }
        seleccionado = id
    }

    /// Elemento cuya ficha está abierta. `nil` si la ficha está cerrada o el elemento
    /// ya no existe (p.ej. tras quitarlo): la vista cierra la ficha en ese caso.
    var elementoSeleccionado: ElementoX? {
        guard let seleccionado else { return nil }
        return elementos.first { $0.id == seleccionado }
    }

    /// Abre la ficha del elemento; `nil` cierra la ficha.
    func seleccionar(_ id: UUID?) {
        seleccionado = id
    }

    /// Cierra la ficha y devuelve el id del elemento cerrado. La vista usa ese valor
    /// como respaldo para devolver el foco a la fila, incluso cuando el foco no pasó
    /// por una flecha (Tab + Intro + «Cerrar»); por eso el id viaja desde el modelo.
    @discardableResult
    func cerrarFicha() -> UUID? {
        let cerrado = seleccionado
        seleccionado = nil
        return cerrado
    }

    /// Abre un enlace en el navegador del usuario con un clic suyo. Solo HTTPS con
    /// host: el resto se rechaza con aviso y no se abre nada, porque los enlaces de la
    /// ficha son datos no confiables (una publicación o una extracción) y nunca conducen
    /// la app. Brida no navega ni automatiza X: esto es el navegador del usuario.
    func abrirEnlace(_ url: URL) {
        guard url.scheme?.lowercased() == "https", let host = url.host, !host.isEmpty else {
            mostrar(.fallo(TextosZona02d.t("x.modelo.enlace-inseguro")))
            return
        }
        if !abridorEnlace(url) {
            mostrar(.fallo(TextosZona02d.t("x.modelo.navegador-fallo")))
        }
    }

    #if BRIDA_CAPTURAS
    /// Solo capturas (`--semilla-x`): fija la fase y los elementos sintéticos del
    /// escenario pedido. No toca el almacén; la app normal nunca lo llama.
    func semillarCaptura(_ escenario: SemillaMarcadoresX.Escenario, rutaSemilla: String? = nil) {
        switch escenario {
        case .demo:
            let demo = orden.ordenar(SemillaMarcadoresX.elementosDemo(ruta: rutaSemilla))
            poner((demo, Dictionary(demo.map { elemento in
                (elemento.id, Ficha(elemento: elemento, categorias: [], texto: elemento.buscable(), contenido: ContenidoX.de(elemento)))
            }, uniquingKeysWith: { una, _ in una })))
            fase = .listo
        case .vacio:
            poner(([], [:]))
            fase = .vacio
        case .carga:
            poner(([], [:]))
            fase = .cargando
        case .error:
            poner(([], [:]))
            fase = .error(Self.causa(de: AlmacenColeccionesX.Fallo.archivoIlegible))
        }
    }
    #endif

    func avisar(_ causa: String) { mostrar(.fallo(causa)) }
    func confirmar(_ texto: String) { mostrar(.hecho(texto)) }

    func copiar(_ texto: String, dicho: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(texto, forType: .string)
        confirmar(dicho)
    }

    func copiarEnlaces(de ids: Set<UUID>) {
        copiar(enlaces(de: ids).joined(separator: "\n"), dicho: TextosZona02e.t("x.enlaces.copiados"))
    }

    func exportar(_ elementos: [ElementoX], como formato: ExportacionX) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: formato.extensionDeArchivo) ?? .plainText]
        panel.nameFieldStringValue = "\(TextosZona02e.t("x.exportar.nombre")).\(formato.extensionDeArchivo)"
        guard panel.runModal() == .OK, let destino = panel.url else { return }
        let nombres = Dictionary(categorias.map { ($0.id, $0.titulo) }, uniquingKeysWith: { una, _ in una })
        do {
            try formato.datos(elementos, categorias: categoriasDe.mapValues { $0.compactMap { nombres[$0] } }).write(to: destino, options: .atomic)
            confirmar(TextosZona02e.t("x.exportar.hecho", destino.lastPathComponent))
        } catch {
            avisar(TextosZona02e.t("x.exportar.fallo"))
        }
    }

    /// Muestra un aviso y lo retira al cabo de `duracionAviso`. Un aviso nuevo sustituye al anterior
    /// y reinicia el plazo.
    private func mostrar(_ nuevo: Aviso) {
        aviso = nuevo
        caducidadAviso?.cancel()
        caducidadAviso = Task { [duracionAviso] in
            do { try await Task.sleep(for: duracionAviso) } catch { return }
            aviso = nil
        }
    }

    private func recargar() async throws {
        let leidos = try await almacen.todos()
        do {
            categorias = try await almacenCategorias.todas()
        } catch {
            mostrar(.fallo(Self.causa(de: error)))
        }
        poner(await Self.preparar(leidos, categorias: categorias, orden: orden, sabidas: fichas))
        filtros.categorias.formIntersection(categorias.map(\.id))
        fase = elementos.isEmpty ? .vacio : .listo
    }

    private func poner(_ preparado: (elementos: [ElementoX], fichas: [UUID: Ficha])) {
        elementos = preparado.elementos
        fichas = preparado.fichas
        categoriasDe = preparado.fichas.mapValues(\.categorias)
        lectura += 1
    }

    /// Reparte y prepara la búsqueda fuera del hilo principal. Lo que no ha cambiado desde la última vez no se recalcula.
    @concurrent
    private nonisolated static func preparar(_ elementos: [ElementoX], categorias: [CategoriaX], orden: OrdenX,
                                             sabidas: [UUID: Ficha]) async -> (elementos: [ElementoX], fichas: [UUID: Ficha]) {
        let nombres = Dictionary(categorias.map { ($0.id, $0.titulo) }, uniquingKeysWith: { una, _ in una })
        let fichas = elementos.map { elemento -> (UUID, Ficha) in
            let buscable = BuscableX(elemento)
            let suyas = categorias.filter(buscable.casa).map(\.id)
            if let sabida = sabidas[elemento.id], sabida.elemento == elemento, sabida.categorias == suyas { return (elemento.id, sabida) }
            return (elemento.id, Ficha(elemento: elemento, categorias: suyas, texto: elemento.buscable(categorias: suyas.compactMap { nombres[$0] }),
                                       contenido: ContenidoX.de(elemento)))
        }
        return (orden.ordenar(elementos), Dictionary(fichas, uniquingKeysWith: { una, _ in una }))
    }

    // MARK: - Categorías

    @concurrent
    private nonisolated static func repartir(_ elementos: [ElementoX], en categorias: [CategoriaX]) async -> [UUID: [UUID]] {
        Dictionary(elementos.map { elemento in
            let buscable = BuscableX(elemento)
            return (elemento.id, categorias.filter(buscable.casa).map(\.id))
        }, uniquingKeysWith: { una, _ in una })
    }

    func cuenta(_ categoria: UUID) -> Int { recuentos.categorias[categoria] ?? 0 }

    /// Cuántas publicaciones entrarían con esas pistas, antes de guardarla.
    func entrarian(en categoria: CategoriaX) async -> Int {
        guard let limpia = categoria.limpia else { return 0 }
        return await Self.repartir(elementos, en: [limpia]).values.count { !$0.isEmpty }
    }

    /// Lo que se nombra a menudo, o donde el modelo ha puesto varias, y no está en ninguna categoría: con un clic, ya la tiene.
    var categoriasSugeridas: [(categoria: CategoriaX, recuento: Int)] {
        let hechas = Set(categorias.map { TextoAjenoX.clave($0.nombre) })
        var nombres: [String: (nombre: String, enlace: String?, elementos: [String: UUID], esColeccion: Bool)] = [:]
        for elemento in elementos where categoriasDe[elemento.id]?.isEmpty != false {
            let entidades = (elemento.marcador?.entidades ?? []).map { ($0.nombre, $0.urlsFuente.first, false) }
            let suya = ColeccionX.esPorOmision(elemento.coleccion) ? [] : [(elemento.coleccion, String?.none, true)]
            for (nombre, enlace, esColeccion) in suya + entidades {
                let clave = TextoAjenoX.clave(nombre)
                guard clave.count > 2, !hechas.contains(clave) else { continue }
                var nota = nombres[clave] ?? (nombre, nil, [:], esColeccion)
                nota.enlace = nota.enlace ?? enlace
                nota.elementos[elemento.raiz.identificador] = elemento.id
                nombres[clave] = nota
            }
        }
        return nombres.values.filter { $0.elementos.count >= 3 }
            .sorted { ($1.elementos.count, $0.nombre) < ($0.elementos.count, $1.nombre) }.prefix(6)
            .compactMap { nota in
                CategoriaX(nombre: String(nota.nombre.prefix(CategoriaX.maximoNombre)), pistas: [nota.nombre] + [nota.enlace].compactMap(\.self),
                           incluidas: nota.esColeccion ? Set(nota.elementos.keys) : [])
                    .limpia.map { ($0, nota.elementos.count) }
            }
    }

    /// Las que llevan esas pistas ahora mismo, para enseñarlas antes de crear la categoría.
    func ejemplos(de categoria: CategoriaX) async -> [ElementoX] {
        guard let limpia = categoria.limpia else { return [] }
        let suyas = await Self.repartir(elementos, en: [limpia])
        return elementos.filter { suyas[$0.id]?.isEmpty == false }
    }

    /// Devuelve por qué no se pudo guardar, o `nil` si está hecho.
    func guardar(_ categoria: CategoriaX) async -> String? { await guardar([categoria]) }

    func quitar(categoria id: UUID) async -> String? {
        await conDeshacer([id]) { try await $0.quitar(id) }
    }

    /// Guarda varias de una vez y dice por qué no se pudo alguna.
    func guardar(_ nuevas: [CategoriaX]) async -> String? {
        await conDeshacer(nuevas.map(\.id)) { almacen in for nueva in nuevas { try await almacen.guardar(nueva) } }
    }

    /// Cambia esas categorías y deja con qué volver a como estaban, se hayan creado, cambiado o quitado.
    private func conDeshacer(_ ids: [UUID], _ cambio: (AlmacenCategoriasX) async throws -> Void) async -> String? {
        func suyas() -> [UUID: CategoriaX] {
            Dictionary(categorias.filter { ids.contains($0.id) }.map { ($0.id, $0) }, uniquingKeysWith: { una, _ in una })
        }
        let antes = suyas()
        let causa = await cambiarCategorias(cambio)
        let despues = suyas()
        if antes != despues {
            let nombre = (despues.values.first ?? antes.values.first)?.titulo ?? ""
            deshacer.registrarAccion(
                titulo: ids.count == 1 ? TextosZona02e.t("x.deshacer.categoria", nombre) : TextosZona02e.t("x.deshacer.categorias", FormatoNumeros.entero(ids.count)),
                tipo: .colecciones,
                deshacer: { [weak self] in await self?.reponer(categorias: antes, de: ids) == .some(nil) },
                rehacer: { [weak self] in await self?.reponer(categorias: despues, de: ids) == .some(nil) })
        }
        return causa
    }

    private func reponer(categorias estado: [UUID: CategoriaX], de ids: [UUID]) async -> String? {
        await cambiarCategorias { almacen in
            for id in ids {
                if let categoria = estado[id] { try await almacen.guardar(categoria) } else { try await almacen.quitar(id) }
            }
        }
    }

    func poner(_ elemento: ElementoX, en categoria: UUID, _ dentro: Bool) async -> String? {
        await poner([elemento.id], en: categoria, dentro)
    }

    /// Pone o quita a mano publicaciones de una categoría.
    func poner(_ ids: Set<UUID>, en categoria: UUID, _ dentro: Bool) async -> String? {
        guard let antes = categorias.first(where: { $0.id == categoria }) else { return nil }
        let publicaciones = elementos(ids).map(\.raiz.identificador)
        let causa = await cambiarCategorias { try await $0.poner(publicaciones, en: categoria, dentro) }
        if causa == nil, let despues = categorias.first(where: { $0.id == categoria }) {
            deshacer.registrarVerificado(
                titulo: TextosZona02e.t("x.deshacer.categoria", antes.titulo), tipo: .colecciones, antes: antes, despues: despues,
                actual: { [weak self] in self?.categorias.first { $0.id == categoria } },
                aplicar: { [weak self] in await self?.reponer(categorias: [categoria: $0], de: [categoria]) == .some(nil) })
        }
        return causa
    }

    private func cambiarCategorias(_ cambio: (AlmacenCategoriasX) async throws -> Void) async -> String? {
        do {
            try await cambio(almacenCategorias)
            try await recargar()
            return nil
        } catch {
            return Self.causa(de: error)
        }
    }

    /// Una frase que nombra al autor; si la publicación no dice quién la escribió, su variante sin autor.
    static func frase(_ clave: String, autor usuario: String, _ frase: (String) -> String) -> String {
        URLCanonicaX.esSinUsuario(usuario) ? TextosZona02e.t("x.sin-autor.\(clave)") : frase(usuario)
    }

    /// Nombre visible de quien publica; hay enlaces de X que no lo dicen.
    static func autor(_ usuario: String) -> String {
        URLCanonicaX.esSinUsuario(usuario) ? TextosZona02d.t("x.usuario-desconocido") : TextosZona02d.t("x.usuario-arroba", usuario)
    }

    static func causa(de error: Error) -> String {
        if let causa = error as? CausaX { return causa.texto }
        if let fallo = error as? AlmacenCategoriasX.Fallo {
            return switch fallo {
            case .ilegible, .otraVersion: TextosZona02e.t("x.categoria.fallo.ilegible")
            case .nombreNoValido: TextosZona02e.t("x.categoria.fallo.nombre")
            case .demasiadas: TextosZona02e.t("x.categoria.fallo.demasiadas", FormatoNumeros.entero(AlmacenCategoriasX.maximas))
            case .ocupado: TextosZona02e.t("x.categoria.fallo.ocupado")
            }
        }
        return switch error as? AlmacenColeccionesX.Fallo {
        case .archivoIlegible:
            TextosZona02d.t("x.modelo.archivo-ilegible")
        case let .versionNoSoportada(version):
            TextosZona02d.t("x.modelo.version", "\(version)")
        case .elementoNoEncontrado:
            TextosZona02d.t("x.modelo.no-guardado")
        case .marcadorNoValido:
            TextosZona02d.t("x.modelo.marcador-invalido")
        case .coleccionNoValida:
            TextosZona02e.t("x.coleccion.no-valida", FormatoNumeros.entero(ColeccionX.maximo))
        case .marcadoresEnConflicto:
            TextosZona02d.t("x.modelo.marcador-conflicto")
        case .bloqueoNoDisponible:
            TextosBrida.texto("x.fallo.ocupado", respaldo: "Otra copia de Brida está usando el archivo de X.")
        case nil:
            TextosZona02d.t("x.modelo.escritura")
        }
    }
}
