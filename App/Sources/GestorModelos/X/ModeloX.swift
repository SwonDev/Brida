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
    }

    /// Autor de los guardados y cuántos tiene, para el filtro.
    struct Autor: Identifiable, Equatable {
        let usuario: String
        let recuento: Int
        var id: String { usuario }
    }

    /// Cómo se reparte la lista.
    enum Agrupacion: String, CaseIterable, Sendable { case tema, coleccion }

    struct Grupo: Identifiable, Equatable {
        let id: String
        let titulo: String
        let elementos: [ElementoX]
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
    private(set) var elementos: [ElementoX] = []
    private(set) var aviso: Aviso?
    /// Elemento cuya ficha está abierta; `nil` si ninguna. La ficha vive bajo la lista.
    private(set) var seleccionado: UUID?
    var consulta = ""
    /// Al cambiar el autor o el estado de investigación se cierra la ficha abierta: el
    /// filtro puede dejar al elemento seleccionado fuera de la lista y la ficha no debe
    /// reaparecer al quitar el filtro.
    var autorElegido: String? {
        didSet { cerrarFicha() }
    }
    var investigacionElegida: FiltroInvestigacionX? {
        didSet { cerrarFicha() }
    }
    var temaElegido: TemaX? {
        didSet { cerrarFicha() }
    }
    var coleccionElegida: String? {
        didSet { cerrarFicha() }
    }
    var agrupacion: Agrupacion = .tema
    /// Publicación que hay que abrir en cuanto se lea la lista: la que se dejó para ir a un modelo.
    @ObservationIgnored private var porAbrir: UUID?

    private let almacen: AlmacenColeccionesX
    private let duracionAviso: Duration
    /// Abre enlaces en el navegador del usuario. Las pruebas inyectan un doble; en
    /// producción es el navegador del sistema. Solo se llama con enlaces validados.
    typealias AbridorEnlace = @MainActor (URL) -> Bool
    @ObservationIgnored private let abridorEnlace: AbridorEnlace
    @ObservationIgnored private var caducidadAviso: Task<Void, Never>?

    init(almacen: AlmacenColeccionesX? = nil, duracionAviso: Duration = .seconds(6),
         abridorEnlace: @escaping AbridorEnlace = { NSWorkspace.shared.open($0) }) {
        self.almacen = almacen ?? AlmacenColeccionesX(archivo: Self.archivoPorOmision)
        self.duracionAviso = duracionAviso
        self.abridorEnlace = abridorEnlace
    }

    /// `Application Support/Brida/X/guardados.json`; en el build de pruebas, un temporal propio.
    static var archivoPorOmision: URL {
        AlmacenBrida.base()
            .appendingPathComponent("X", isDirectory: true)
            .appendingPathComponent("guardados.json")
    }

    /// Lo que se ve, en el orden en que se ve: es el que recorren las flechas.
    var filtrados: [ElementoX] { grupos.flatMap(\.elementos) }

    /// Los grupos que se ven, con lo último guardado delante en cada uno.
    var grupos: [Grupo] {
        let visibles = coincidentes.sorted { $0.procedencia.capturadaEn > $1.procedencia.capturadaEn }
        switch agrupacion {
        case .tema:
            let porTema = Dictionary(grouping: visibles, by: Self.tema)
            return TemaX.allCases.compactMap { tema in
                porTema[tema].map { Grupo(id: tema.rawValue, titulo: tema.titulo, elementos: $0) }
            }
        case .coleccion:
            let porColeccion = Dictionary(grouping: visibles, by: Self.coleccion)
            return colecciones.compactMap { coleccion in
                porColeccion[coleccion.nombre].map { Grupo(id: coleccion.nombre, titulo: coleccion.titulo, elementos: $0) }
            }
        }
    }

    static func tema(_ elemento: ElementoX) -> TemaX { elemento.marcador?.tema ?? .otros }

    static func coleccion(_ elemento: ElementoX) -> String {
        ColeccionX.esPorOmision(elemento.coleccion) ? ColeccionX.porOmision : elemento.coleccion
    }

    /// Las colecciones en uso; la de por omisión, delante.
    var colecciones: [Coleccion] {
        Dictionary(grouping: elementos, by: Self.coleccion)
            .map { Coleccion(nombre: $0.key, recuento: $0.value.count) }
            .sorted { una, otra in
                if ColeccionX.esPorOmision(una.nombre) != ColeccionX.esPorOmision(otra.nombre) { return ColeccionX.esPorOmision(una.nombre) }
                return una.nombre.localizedCaseInsensitiveCompare(otra.nombre) == .orderedAscending
            }
    }

    var temas: [(tema: TemaX, recuento: Int)] {
        let cuentas = Dictionary(grouping: elementos, by: Self.tema).mapValues(\.count)
        return TemaX.allCases.compactMap { tema in cuentas[tema].map { (tema, $0) } }
    }

    /// Cuántas esperan a que un modelo las lea.
    var pendientes: Int { elementos.count { $0.marcador?.investigacion == .pendiente } }

    private var coincidentes: [ElementoX] {
        let termino = Self.normalizar(consulta)
        return elementos.filter { elemento in
            if let autorElegido, elemento.raiz.usuario != autorElegido { return false }
            if let temaElegido, Self.tema(elemento) != temaElegido { return false }
            if let coleccionElegida, Self.coleccion(elemento) != coleccionElegida { return false }
            if let investigacionElegida, !Self.cumpleFiltroInvestigacion(elemento, investigacionElegida) {
                return false
            }
            return termino.isEmpty || Self.buscable(elemento).contains(termino)
        }
    }

    /// Cuántos elementos casan con un filtro de investigación; el panel lo muestra.
    func cuentaInvestigacion(_ filtro: FiltroInvestigacionX) -> Int {
        elementos.count { Self.cumpleFiltroInvestigacion($0, filtro) }
    }

    private static func cumpleFiltroInvestigacion(_ elemento: ElementoX, _ filtro: FiltroInvestigacionX) -> Bool {
        guard let estado = filtro.estado else { return elemento.marcador == nil }
        guard let marcador = elemento.marcador else { return false }
        return marcador.investigacion == estado
    }

    var autores: [Autor] {
        Dictionary(grouping: elementos, by: \.raiz.usuario)
            .map { Autor(usuario: $0.key, recuento: $0.value.count) }
            .sorted { $0.usuario.localizedCaseInsensitiveCompare($1.usuario) == .orderedAscending }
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
    func recibirCaptura(_ datos: Data) async {
        guard let cuerpo = try? JSONSerialization.jsonObject(with: datos) else {
            mostrar(.fallo(TextosZona02d.t("x.modelo.formato")))
            return
        }
        switch ValidadorCapturaX.validar(cuerpo) {
        case let .failure(.noDisponible(motivo)):
            mostrar(.rotura(motivo))
        case .failure(.formatoNoReconocido):
            mostrar(.fallo(TextosZona02d.t("x.modelo.formato")))
        case let .success(captura):
            do {
                switch try await almacen.guardar(captura) {
                case .guardado: mostrar(.guardado)
                case let .actualizado(_, nuevas): mostrar(.hiloActualizado(nuevas: nuevas))
                case .duplicado: mostrar(.yaGuardado)
                }
                try await recargar()
            } catch {
                mostrar(.fallo(Self.causa(de: error)))
                fase = .error(Self.causa(de: error))
            }
        }
    }

    func quitar(_ elemento: ElementoX) async {
        do {
            try await almacen.eliminar(elemento.id)
            if let miniatura = elemento.miniatura { await CargadorImagenes.compartido.discoMiniaturas?.quitar(miniatura) }
            try await recargar()
        } catch {
            mostrar(.fallo(Self.causa(de: error)))
        }
    }

    /// Cambia una publicación de colección. Devuelve por qué no se pudo, o `nil` si está hecho.
    func mover(_ elemento: ElementoX, a coleccion: String) async -> String? {
        await unaVez(elemento) {
            try await self.almacen.mover(elemento.id, a: coleccion)
            try await self.recargar()
            if let elegida = self.coleccionElegida, !self.colecciones.contains(where: { $0.nombre == elegida }) {
                self.coleccionElegida = nil
            }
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
    func abrir(_ id: UUID) {
        guard elementos.contains(where: { $0.id == id }) else {
            if fase == .cargando { porAbrir = id }
            return
        }
        if !filtrados.contains(where: { $0.id == id }) {
            consulta = ""
            autorElegido = nil
            investigacionElegida = nil
            temaElegido = nil
            coleccionElegida = nil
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
            elementos = SemillaMarcadoresX.elementosDemo(ruta: rutaSemilla)
            fase = .listo
        case .vacio:
            elementos = []
            fase = .vacio
        case .carga:
            elementos = []
            fase = .cargando
        case .error:
            elementos = []
            fase = .error(Self.causa(de: AlmacenColeccionesX.Fallo.archivoIlegible))
        }
    }
    #endif

    /// Muestra un aviso y lo retira al cabo de `duracionAviso`. Un aviso nuevo sustituye al anterior
    /// y reinicia el plazo.
    private func mostrar(_ nuevo: Aviso) {
        aviso = nuevo
        caducidadAviso?.cancel()
        caducidadAviso = Task { [duracionAviso] in
            try? await Task.sleep(for: duracionAviso)
            guard !Task.isCancelled else { return }
            aviso = nil
        }
    }

    private func recargar() async throws {
        elementos = try await almacen.todos()
        fase = elementos.isEmpty ? .vacio : .listo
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
        switch error as? AlmacenColeccionesX.Fallo {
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

    private static func buscable(_ elemento: ElementoX) -> String {
        let analisis = [elemento.marcador?.resumen ?? "", tema(elemento).titulo, ColeccionX.titulo(elemento.coleccion)]
            + (elemento.marcador?.entidades ?? []).flatMap { [$0.nombre, $0.canonicalId] }
        return (elemento.publicaciones.flatMap { [$0.texto, $0.usuario] } + analisis)
            .map(normalizar)
            .joined(separator: " ")
    }

    private static func normalizar(_ texto: String) -> String {
        texto.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "es_ES"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
