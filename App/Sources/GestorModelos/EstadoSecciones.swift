//
//  EstadoSecciones.swift
//  GestorModelos
//
//  Estado observable de navegación: selección restaurada de la sección
//  guardada, atajos ⌘1…⌘9 y estado incipiente por sección. Sin backend.
//

import GestorModelosCore
import Observation
import SwiftUI

struct SolicitudControlUI: Equatable, Sendable {
    let id: UUID
    let seccion: String
    let consulta: String?
    let pestana: String?
}

@Observable
@MainActor
final class EstadoSecciones {
    var seccion: Seccion {
        didSet {
            guard seccion != oldValue else { return }
            gruposPlegados.remove(seccion.grupo)
            anotarVista?(seccion.id, nil)
        }
    }

    /// Recibe la sección y la pestaña abiertas cada vez que cambian, para que el Asistente sepa qué se está viendo.
    @ObservationIgnored var anotarVista: ((_ seccion: String, _ pestana: String?) -> Void)? {
        didSet { anotarVista?(seccion.id, nil) }
    }

    /// Visibilidad de columnas: enlace real para que el toggle del toolbar
    /// funcione y se recuerde entre arranques.
    var columnas: NavigationSplitViewVisibility

    /// Lo que cada sección ya leyó en esta sesión. Al borrar los datos de la app se empieza de cero.
    @ObservationIgnored private(set) var memoria: MemoriaSecciones
    @ObservationIgnored private var testigoBorrado: NSObjectProtocol?

    /// Almacén de las preferencias de navegación. La app usa el estándar; las
    /// pruebas inyectan uno en memoria para no escribir nunca en disco.
    @ObservationIgnored let defaults: UserDefaults

    init(defaults: UserDefaults = .standard, memoria: MemoriaSecciones = MemoriaSecciones()) {
        self.defaults = defaults
        self.memoria = memoria
        seccion = Navegacion.restaurarSeccion(defaults: defaults)
        columnas = Self.restaurarColumnas(defaults: defaults)
        gruposPlegados = Self.gruposGuardados(defaults: defaults)
        gruposPlegados.remove(seccion.grupo)
        testigoBorrado = NotificationCenter.default.addObserver(
            forName: .bridaInstantaneaBorrada, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { if let self { self.memoria = self.memoria.vacia() } }
        }
    }

    isolated deinit {
        if let testigoBorrado { NotificationCenter.default.removeObserver(testigoBorrado) }
    }

    /// Grupos de la barra lateral que se ven plegados. El de la sección abierta nunca empieza plegado.
    private(set) var gruposPlegados: Set<GrupoSeccion>

    private static let claveGrupos = "navegacion.gruposPlegados"

    /// Lo que la persona dejó plegado; hasta que toca un grupo, están a la vista Inicio y Crear.
    private static func gruposGuardados(defaults: UserDefaults) -> Set<GrupoSeccion> {
        guard let guardados = defaults.stringArray(forKey: claveGrupos) else {
            return Set(GrupoSeccion.allCases).subtracting([.inicio, .crear])
        }
        return Set(guardados.compactMap(GrupoSeccion.init(rawValue:)))
    }

    /// Pliega o despliega un grupo y lo recuerda. Abrir una sección despliega el suyo sin cambiar lo recordado.
    func alternarGrupo(_ grupo: GrupoSeccion) {
        var recordados = Self.gruposGuardados(defaults: defaults)
        if gruposPlegados.remove(grupo) != nil {
            recordados.remove(grupo)
        } else {
            gruposPlegados.insert(grupo)
            recordados.insert(grupo)
        }
        defaults.set(recordados.map(\.rawValue).sorted(), forKey: Self.claveGrupos)
    }

    /// Filtro pedido desde el mapa de almacenamiento; el Inventario lo consume
    /// una vez al entrar y lo limpia para no filtrar visitas posteriores.
    var filtroInventario: String?
    /// Filtro en cola para Recomendados, que mantiene la consulta dentro de su vista.
    var filtroRecomendados: String?
    /// Último filtro o cambio de pestaña pedido por un enlace de control de UI.
    var solicitudControlUI: SolicitudControlUI?
    var origenFichaRelacionada: IdFichaUniversal?
    var seccionRelacionada: String?
    /// La publicación guardada de X desde la que se abrió la sección, para volver a ella.
    private(set) var guardadoDeOrigen: GuardadoDeOrigen?

    struct GuardadoDeOrigen: Equatable, Sendable {
        let id: UUID
        let titulo: String
    }

    /// Estado propio de cada sección, clave por su ID estable (costura para
    /// sustituir los vacíos por pantallas reales sin tocar la raíz).
    private var estadosPorSeccion: [String: SeccionState] = [:]

    private static let claveColumnas = "columnasVisibles"

    private static func restaurarColumnas(defaults: UserDefaults) -> NavigationSplitViewVisibility {
        switch defaults.string(forKey: claveColumnas) {
        case "detailOnly": return .detailOnly
        case "doubleColumn": return .doubleColumn
        default: return .all
        }
    }

    func seleccionarColumnas(_ visibilidad: NavigationSplitViewVisibility) {
        columnas = visibilidad
        let valor: String
        switch visibilidad {
        case .detailOnly: valor = "detailOnly"
        case .doubleColumn: valor = "doubleColumn"
        default: valor = "all"
        }
        defaults.set(valor, forKey: Self.claveColumnas)
    }

    /// Todas las acciones de menú, paleta y galería persisten la vista de
    /// Civitai en el mismo almacén que leen `@AppStorage` y el menú.
    func persistirModoVistaCivitai(_ modo: ModoVistaCivitai) {
        defaults.set(modo.rawValue, forKey: ModoVistaCivitai.clave)
    }

    /// Único camino de selección: actualiza la vista y persiste la elección.
    func seleccionar(_ seccion: Seccion) {
        self.seccion = seccion
        MedicionArranque.registrar("cambio-seccion", seccion: seccion.id)
        Navegacion.seleccionar(seccion, defaults: defaults)
        PrecargaSecciones.anotar(seccion, en: defaults)
    }

    /// Binding de la lista: un clic en el sidebar pasa por `seleccionar`,
    /// igual que los atajos ⌘, y por tanto queda persistido.
    func bindingSeleccion() -> Binding<Seccion> {
        Binding(
            get: { self.seccion },
            set: { nueva in self.seleccionar(nueva) }
        )
    }

    func estado(for seccion: Seccion) -> SeccionState {
        estadosPorSeccion[seccion.id] ?? SeccionState()
    }

    func actualizar(_ estado: SeccionState, para seccion: Seccion) {
        estadosPorSeccion[seccion.id] = estado
    }

    func solicitarControl(seccion: String, consulta: String? = nil, pestana: String? = nil) {
        solicitudControlUI = SolicitudControlUI(
            id: UUID(), seccion: seccion, consulta: consulta, pestana: pestana)
    }

    /// Abre el Asistente por la vista que hace falta. Sin pedirla se abre el chat, y quien deja una consulta
    /// preparada para el análisis la dejaría fuera de la vista.
    func abrirAsistente(_ modo: ModoVistaAsistente, consulta: String? = nil) {
        guard let asistente = Seccion.todasPorId["asistente"] else { return }
        solicitarControl(seccion: asistente.id, consulta: consulta, pestana: modo.rawValue)
        seleccionar(asistente)
    }

    /// Deja la petición en «Trabajar», lista para que la persona la empiece. Falso si esta copia de Brida no lleva el terminal.
    @discardableResult
    func abrirTrabajar(_ peticion: PeticionTrabajar, origen: OrigenPeticion, almacen: AlmacenTrabajar? = .compartido) -> Bool {
        guard let almacen else { return false }
        almacen.recibir(peticion, origen: origen)
        irATrabajar(almacen)
        return true
    }

    /// Enseña una conversación: la que está abierta, o una de antes, que se retoma.
    func abrirTrabajar(sesion id: UUID, almacen: AlmacenTrabajar? = .compartido) {
        guard let almacen else { return }
        irATrabajar(almacen)
        Task { await almacen.ensenar(id) }
    }

    /// Enseña el conjunto de las tareas.
    func abrirTareas(almacen: AlmacenTrabajar? = .compartido) {
        guard let almacen else { return }
        almacen.principal.mirarTareas()
        irATrabajar(almacen)
    }

    /// Si la persona estaba en una ventana que solo enseña Trabajar, ya está viendo lo que ha llegado.
    func irATrabajar(_ almacen: AlmacenTrabajar) {
        guard !almacen.principal.aparte, let seccion = Seccion.todasPorId["trabajar"] else { return }
        seleccionar(seccion)
    }

    /// Cruce desde una ficha: selecciona su sección y entrega la consulta exacta.
    func solicitarFicha(_ ficha: IdFichaUniversal, desde origen: IdFichaUniversal? = nil) {
        guard ficha.valido, let destino = Seccion.todasPorId[ficha.seccion] else { return }
        guardadoDeOrigen = nil
        origenFichaRelacionada = origen
        seccionRelacionada = origen == nil ? nil : destino.id
        solicitarControl(seccion: destino.id, consulta: ficha.consultaSeccion,
                         pestana: ficha.pestanaSeccion)
        seleccionar(destino)
    }

    func limpiarRelacionFicha() {
        guard let seccionRelacionada else { return }
        origenFichaRelacionada = nil
        guardadoDeOrigen = nil
        self.seccionRelacionada = nil
        solicitarControl(seccion: seccionRelacionada)
    }

    /// De una publicación guardada a la sección que enseña lo que nombra. La sección recuerda de cuál se viene.
    func ir(a id: String, consulta: String, desde origen: GuardadoDeOrigen) {
        guard let destino = Seccion.todasPorId[id] else { return }
        origenFichaRelacionada = nil
        guardadoDeOrigen = origen
        seccionRelacionada = destino.id
        solicitarControl(seccion: destino.id, consulta: consulta)
        seleccionar(destino)
    }

    /// Vuelve a la publicación guardada, con su ficha abierta.
    func volverAlGuardado() {
        guard let origen = guardadoDeOrigen else { return }
        guardadoDeOrigen = nil
        seccionRelacionada = nil
        abrirGuardadoDeX(origen.id)
    }

    func abrirGuardadoDeX(_ id: UUID) {
        guard let x = Seccion.todasPorId["x"] else { return }
        solicitarControl(seccion: x.id, consulta: id.uuidString, pestana: "guardado")
        seleccionar(x)
    }

    /// Lo guardado que lleva esa publicación. Si la sección X aún no se ha abierto, se mira en su archivo.
    func guardadoDeX(_ publicacion: URLCanonicaX.Tweet, archivo: URL = ModeloX.archivoPorOmision) async -> UUID? {
        func buscar(_ elementos: [ElementoX]) -> UUID? {
            elementos.first { $0.publicaciones.contains { $0.identificador == publicacion.identificador } }?.id
        }
        if let id = buscar(memoria.x.elementos) { return id }
        do { return buscar(try await AlmacenColeccionesX(archivo: archivo).todos()) } catch { return nil }
    }

    /// Todo lo guardado de X, también si su sección aún no se ha abierto. Si no se puede leer, la sección X dice por qué.
    func todoLoGuardadoDeX(archivo: URL = ModeloX.archivoPorOmision) async -> [ElementoX] {
        guard memoria.x.elementos.isEmpty else { return memoria.x.elementos }
        do { return try await AlmacenColeccionesX(archivo: archivo).todos() } catch { return [] }
    }

    /// La pestaña que enseña una sección. La de una sección que ya no está delante no cuenta.
    func mostrar(pestana: String?, en id: String) {
        guard id == seccion.id else { return }
        anotarVista?(id, pestana)
    }

    func consumirControl(_ id: UUID) {
        guard solicitudControlUI?.id == id else { return }
        solicitudControlUI = nil
    }

    /// Solicita abrir el compositor de X dentro del navegador persistente de Brida.
    func abrirCompositorX(_ url: URL) {
        guard url.scheme == "https", url.host == "x.com", url.path == "/intent/post" else { return }
        guard let x = Seccion.todasPorId["x"] else { return }
        solicitarControl(seccion: "x", consulta: url.absoluteString, pestana: "navegador")
        seleccionar(x)
    }
}

extension View {
    /// Anota qué pestaña enseña esta sección, al aparecer y en cada cambio.
    func anotaPestana(_ pestana: String?, de seccion: String, en estado: EstadoSecciones) -> some View {
        onChange(of: pestana, initial: true) { _, nueva in estado.mostrar(pestana: nueva, en: seccion) }
    }
}
