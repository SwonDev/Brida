//
//  ComandosBrida.swift — menú de la app y hoja de Ayuda con atajos
//
//  Fuente de verdad única: el modelo puro `items(estado:)` lo usan tanto el
//  menú (`ComandosBrida`, que solo renderiza) como las pruebas. La hoja de
//  Ayuda (`VistaAyudaBrida`) lee el mismo catálogo para buscar y listar.
//
//  Nada de lo que sigue intercepta atajos de campos de texto: el foco vive
//  en la galería (`TarjetaCivitai`) o en la ficha. Los atajos globales están
//  limitados a los que el sistema sí impone: navegación, Ajustes, Ventana…
//

import AppKit
import GestorModelosCore
import SwiftUI

// MARK: - Catálogo de atajos (Ayuda + pruebas)

/// Entrada del listado de atajos. El texto sale del registro vigente y viaja a las pruebas.
struct AtajoBrida: Identifiable, Hashable, Sendable {
    let id: String
    let titulo: String
    let atajo: String
    let grupo: String
    /// Contexto opcional; p. ej. "con foco en una tarjeta".
    let detalle: String?
    /// Id del comando reasignable en `CatalogoAtajos`.
    let comando: String

    var descripcion: String { detalle.map { "\(titulo) — \(atajo) (\($0))" } ?? "\(titulo) — \(atajo)" }
}

/// Catálogo único de atajos de la app: cada comando de `CatalogoAtajos` con su valor
/// vigente. Todas las superficies (menú, ayuda, galería, cromo) leen el mismo registro.
enum AtajosBrida {
    /// Valores de fábrica.
    static var todos: [AtajoBrida] { lista() }

    /// El mismo catálogo con los atajos reasignados por el usuario.
    static func lista(_ asignaciones: [String: AsignacionAtajo] = [:]) -> [AtajoBrida] {
        CatalogoAtajos.editables.map { comando in
            AtajoBrida(id: comando.id, titulo: comando.titulo,
                       atajo: CatalogoAtajos.combinacion(de: comando.id, asignaciones: asignaciones)?.visible
                           ?? TextosZona02a.t("zona02a.comandosbridaswift.001"),
                       grupo: comando.grupo, detalle: comando.detalle, comando: comando.id)
        }
    }
}

// MARK: - Modelo puro del menú

/// Estado vivo con el que el menú decide qué está habilitado. Las pruebas
/// lo inyectan tal cual; la app lo construye desde el estado real.
struct EstadoMenuBrida: Equatable, Sendable {
    let columnas: NavigationSplitViewVisibility
    let tema: BaseEstilo
    let modoVista: ModoVistaCivitai
    /// Falso solo cuando se ha leído el Inventario y no hay ninguno; hasta entonces no se apaga nada.
    let hayModelos: Bool
    let motivoActuarSobreModelos: String?
    let hayFichaAbierta: Bool
    /// Hay una ficha a la vista, del Inventario o de un explorador, que se puede sacar a su ventana.
    var hayFichaALaVista = false
    /// Cuántas sesiones hay abiertas en Trabajar y si alguna, que no es la que se mira, pide algo.
    var sesionesTrabajar = 0
    var esperaTrabajar = false
}

/// El estado del menú, puesto al día por las ventanas. Si el menú leyera la app directamente, cada consulta que empieza
/// o acaba en cualquier sección lo reconstruiría entero: decenas de textos y atajos en cada cambio de pantalla.
@Observable
@MainActor
final class EstadoVivoDelMenu {
    fileprivate(set) var valor = EstadoMenuBrida(
        columnas: .all, tema: .brida, modoVista: ModoVistaCivitai.valorInicial, hayModelos: true,
        motivoActuarSobreModelos: nil, hayFichaAbierta: false)
}

/// Lo lleva cada ventana: escribe en el menú solo cuando cambia algo que el menú enseña.
struct PoneAlDiaElMenu: ViewModifier {
    let menu: EstadoVivoDelMenu
    let estado: EstadoSecciones
    let almacen: AlmacenApp
    let explorador: AlmacenExplorador
    let fichas: GestorVentanasFicha
    let preferencias: PreferenciasApp
    @AppStorage(ModoVistaCivitai.clave) private var modoCivitai = ModoVistaCivitai.valorInicial.rawValue

    private var actual: EstadoMenuBrida {
        EstadoMenuBrida(
            columnas: estado.columnas,
            tema: preferencias.aspecto.base,
            modoVista: ModoVistaCivitai(rawValue: modoCivitai) ?? ModoVistaCivitai.inicial(defaults: estado.defaults),
            hayModelos: !LecturaModelos(almacen.inventario).ninguno,
            motivoActuarSobreModelos: almacen.motivoBloqueo(para: .actuarSobreModelos),
            hayFichaAbierta: explorador.ficha.item != nil,
            hayFichaALaVista: fichas.fichaALaVista != nil,
            sesionesTrabajar: AlmacenTrabajar.compartido.map { $0.destinos(en: $0.principal).count } ?? 0,
            esperaTrabajar: PestanasTrabajar.queEspera(almacen) != nil)
    }

    func body(content: Content) -> some View {
        content.onChange(of: actual, initial: true) { _, nuevo in if menu.valor != nuevo { menu.valor = nuevo } }
    }
}

struct ItemMenuBrida: Equatable, Sendable {
    enum Accion: Equatable, Sendable {
        case acercarAjustes
        case acercarAcercaDe
        case nuevaVentanaFicha
        case importar
        case exportar
        case abrirURL
        case copiarFicha
        case pegarModelo
        case toggleNavegacion
        case seleccionarSeccion(String)
        case alternarVista(ModoVistaCivitai)
        case aplicarTema(BaseEstilo)
        case seleccionarPestana(seccion: String, pestana: String)
        case buscar
        case cargarModelo
        case ejecutarBenchmark
        case planificarDescarga
        case abrirEnInventario
        case minimizar
        case abrirAyuda
        /// Pasa a la sesión de Trabajar que está a esos pasos.
        case moverTrabajar(Int)
        case irALaQueEspera
    }

    let id: String
    /// Nombre exacto del menú al que pertenece ("Archivo", "Edición", …).
    let grupo: String
    let titulo: String
    /// Muestra el atajo; `nil` si la entrada no tiene atajo global.
    let atajo: String?
    /// Comando del sistema cuando tiene atajo (para el render).
    let claveAtajo: KeyboardShortcut?
    let habilitado: Bool
    /// Motivo por el que está deshabilitado (el icono de gris lo comunica).
    let motivo: String?
    let accion: Accion
}

/// Devuelve los elementos de cada menú a partir del estado. Es la única
/// fuente de verdad: el menú solo renderiza, y las pruebas verifican el modelo.
func items(estado: EstadoMenuBrida, asignaciones: [String: AsignacionAtajo] = [:]) -> [ItemMenuBrida] {
    var resultado: [ItemMenuBrida] = []

    // Atajo reasignable: texto y tecla salen de la configuración del usuario.
    func atajoEditable(_ id: String) -> (texto: String?, clave: KeyboardShortcut?) {
        let combinacion = CatalogoAtajos.combinacion(de: id, asignaciones: asignaciones)
        return (combinacion?.visible, combinacion?.clave)
    }

    func item(_ id: String, _ grupo: String, _ titulo: String, _ atajo: String?,
              _ clave: KeyboardShortcut?, _ habilitado: Bool, _ motivo: String? = nil,
              _ accion: ItemMenuBrida.Accion) {
        resultado.append(ItemMenuBrida(id: id, grupo: grupo, titulo: titulo,
                                       atajo: atajo, claveAtajo: clave,
                                       habilitado: habilitado, motivo: motivo,
                                       accion: accion))
    }

    // Archivo
    let ventanaFicha = atajoEditable("archivo.ventana-ficha")
    item("archivo.nueva-ventana-ficha", "Archivo", TextosZona02a.t("zona02a.comandosbridaswift.007"),
         ventanaFicha.texto, ventanaFicha.clave,
         estado.hayFichaALaVista,
         estado.hayFichaALaVista ? nil : TextosZona02a.t("zona02a.comandosbridaswift.sin-ficha-a-la-vista"),
         .nuevaVentanaFicha)
    item("archivo.importar", "Archivo", TextosZona02a.t("zona02a.comandosbridaswift.009"), nil, nil, true, nil, .importar)
    item("archivo.exportar", "Archivo", TextosZona02a.t("zona02a.comandosbridaswift.010"), nil, nil, true, nil, .exportar)
    item("archivo.abrir-url", "Archivo", TextosZona02a.t("zona02a.comandosbridaswift.011"), nil, nil, true, nil, .abrirURL)

    item("edicion.copiar", "Edición", TextosZona02a.t("zona02a.comandosbridaswift.003"), nil, nil,
         estado.hayFichaAbierta,
         estado.hayFichaAbierta ? nil : TextosZona02a.t("zona02a.comandosbridaswift.013"),
         .copiarFicha)
    item("edicion.pegar", "Edición", TextosZona02a.t("zona02a.comandosbridaswift.014"), nil, nil, true, nil, .pegarModelo)

    // Ver
    let alternar = atajoEditable("ver.alternar-navegacion")
    item("ver.alternar-navegacion", "Ver",
         estado.columnas == .detailOnly ? TextosZona02a.t("zona02a.comandosbridaswift.016") : TextosZona02a.t("zona02a.comandosbridaswift.017"),
         alternar.texto, alternar.clave, true, nil, .toggleNavegacion)
    for seccion in Seccion.todas where seccion.numeroAtajo != nil {
        let id = "ver.seccion.\(seccion.id)"
        let atajo = atajoEditable(id)
        item(id, "Ver", seccion.titulo, atajo.texto, atajo.clave, true, nil, .seleccionarSeccion(seccion.id))
    }
    item("ver.rejilla", "Ver", TextosZona02a.t("zona02a.comandosbridaswift.rejilla"), nil, nil,
         estado.modoVista != .rejilla,
         estado.modoVista != .rejilla ? nil : TextosZona02a.t("zona02a.comandosbridaswift.vista-ya-activa"),
         .alternarVista(.rejilla))
    item("ver.lista", "Ver", TextosZona02a.t("zona02a.comandosbridaswift.018"), nil, nil,
         estado.modoVista != .lista,
         estado.modoVista != .lista ? nil : TextosZona02a.t("zona02a.comandosbridaswift.vista-ya-activa"),
         .alternarVista(.lista))
    let buscar = atajoEditable("ver.buscar")
    item("ver.buscar", "Ver", TextosZona02a.t("zona02a.comandosbridaswift.019"), buscar.texto, buscar.clave, true, nil, .buscar)
    for tema in BaseEstilo.allCases {
        item("ver.tema.\(tema.id)", "Ver", TextosZona02a.t("zona02a.comandosbridaswift.026", String(describing: (tema.titulo))),
             nil, nil, tema != estado.tema,
             tema != estado.tema ? nil : TextosZona02a.t("zona02a.comandosbridaswift.tema-activo"),
             .aplicarTema(tema))
    }

    // Catálogo de pestañas publicado también al control de UI. Las opciones
    // salen de los mismos enums que dibujan los selectores de cada sección.
    for modalidad in ModalidadEstudio.allCases {
        item("pestana.estudio.\(modalidad.rawValue)", "Control UI", modalidad.titulo,
             nil, nil, true, nil,
             .seleccionarPestana(seccion: "estudio", pestana: modalidad.rawValue))
    }
    for pestana in PestanaGaleria.allCases {
        item("pestana.galeria.\(pestana.rawValue)", "Control UI", pestana.titulo,
             nil, nil, true, nil,
             .seleccionarPestana(seccion: "galeria", pestana: pestana.rawValue))
    }
    for pestana in PestanaCivitai.allCases {
        item("pestana.civitai.\(pestana.rawValue)", "Control UI", pestana.titulo,
             nil, nil, true, nil,
             .seleccionarPestana(seccion: "civitai", pestana: pestana.rawValue))
    }
    for modo in ModoVistaAsistente.allCases {
        item("pestana.asistente.\(modo.rawValue)", "Control UI", modo.titulo,
             nil, nil, true, nil,
             .seleccionarPestana(seccion: "asistente", pestana: modo.rawValue))
    }
    for pestana in PestanaVistaHarnesses.allCases {
        item("pestana.harnesses.\(pestana.rawValue)", "Control UI", pestana.titulo,
             nil, nil, true, nil,
             .seleccionarPestana(seccion: "harnesses", pestana: pestana.rawValue))
    }
    for vista in ModoVistaMotores.allCases {
        item("pestana.motores.\(vista.rawValue)", "Control UI", vista.titulo,
             nil, nil, true, nil,
             .seleccionarPestana(seccion: "motores", pestana: vista.rawValue))
    }
    for modalidad in PestanaBenchmark.allCases {
        let pestana = "benchmark_\(modalidad.rawValue)"
        item("pestana.motores.\(pestana)", "Control UI", TextosZona02a.t("zona02a.comandosbridaswift.benchmark-modalidad", modalidad.titulo),
             nil, nil, true, nil,
             .seleccionarPestana(seccion: "motores", pestana: pestana))
    }

    for (modo, titulo) in [("guardados", TextosZona02d.t("x.modo.guardados")), ("enlaces", TextosZona02e.t("x.modo.enlaces")),
                           ("descubrir", TextosZona02e.t("x.modo.descubrir")), ("navegador", TextosZona02d.t("x.modo.navegador"))] {
        item("pestana.x.\(modo)", "Control UI", "X: \(titulo)", nil, nil, true, nil, .seleccionarPestana(seccion: "x", pestana: modo))
    }
    item("x.traer-marcadores", "Control UI", TextosZona02e.t("x.marcadores.traer"), nil, nil, true, nil,
         .seleccionarPestana(seccion: "x", pestana: "marcadores"))

    // Modelo
    let motivoActuar = estado.motivoActuarSobreModelos ?? TextosZona02a.t("zona02a.comandosbridaswift.008")
    let bloqueadoModelo = !estado.hayModelos || estado.motivoActuarSobreModelos != nil
    item("modelo.cargar", "Modelo", TextosZona02a.t("zona02a.comandosbridaswift.020"), nil, nil,
         !bloqueadoModelo, bloqueadoModelo ? motivoActuar : nil, .cargarModelo)
    item("modelo.benchmark", "Modelo", TextosZona02a.t("zona02a.comandosbridaswift.ejecutar-benchmark"), nil, nil,
         !bloqueadoModelo, bloqueadoModelo ? motivoActuar : nil, .ejecutarBenchmark)
    item("modelo.planificar", "Modelo", TextosZona02a.t("zona02a.comandosbridaswift.005"), nil, nil,
         estado.hayModelos, estado.hayModelos ? nil : TextosZona02a.t("zona02a.comandosbridaswift.008"), .planificarDescarga)
    item("modelo.abrir-en", "Modelo", TextosZona02a.t("zona02a.comandosbridaswift.021"), nil, nil,
         estado.hayModelos, estado.hayModelos ? nil : TextosZona02a.t("zona02a.comandosbridaswift.008"), .abrirEnInventario)

    if Seccion.todasPorId["trabajar"] != nil {
        for (id, habilitado, accion): (String, Bool, ItemMenuBrida.Accion) in [
            ("anterior", estado.sesionesTrabajar > 0, .moverTrabajar(-1)), ("siguiente", estado.sesionesTrabajar > 0, .moverTrabajar(1)),
            ("espera", estado.esperaTrabajar, .irALaQueEspera),
        ] {
            let atajo = atajoEditable("trabajar.\(id)")
            item("trabajar.\(id)", "Trabajar", TextosZona02e.t("core.atajos-editables.trabajar-\(id)"), atajo.texto, atajo.clave, habilitado,
                 habilitado ? nil : TextosZona02c.t(id == "espera" ? "trabajar.menu.nadie-espera" : "trabajar.menu.sin-sesiones"), accion)
        }
    }

    // Ventana
    let minimizar = atajoEditable("ventana.minimizar")
    item("ventana.minimizar", "Ventana", TextosZona02a.t("zona02a.comandosbridaswift.minimizar"), minimizar.texto, minimizar.clave, true, nil, .minimizar)

    // Ayuda
    let manual = atajoEditable("ayuda.manual")
    item("ayuda.manual", "Ayuda", TextosZona02a.t("zona02a.comandosbridaswift.024"), manual.texto, manual.clave, true, nil, .abrirAyuda)

    // Brida (menú de la app)
    let ajustes = atajoEditable("app.ajustes")
    item("brida.acerca", "Brida", TextosZona02a.t("zona02a.comandosbridaswift.006"), nil, nil, true, nil, .acercarAcercaDe)
    item("brida.ajustes", "Brida", TextosZona02a.t("zona02a.comandosbridaswift.ajustes"), ajustes.texto, ajustes.clave, true, nil, .acercarAjustes)

    return resultado
}

// MARK: - Destino de las entradas del menú

/// Dónde aterriza una entrada del menú dentro de Ajustes: la sección sola o una ficha concreta.
enum DestinoAjustesMenu: Equatable, Sendable {
    case seccion
    case ficha(String)
}

func destinoAjustesDeMenu(_ accion: ItemMenuBrida.Accion) -> DestinoAjustesMenu? {
    switch accion {
    case .acercarAjustes: return .seccion
    case .acercarAcercaDe: return .ficha("acerca.panel")
    case .importar, .exportar: return .ficha("copia.panel")
    default: return nil
    }
}

/// Título visible del menú: cuando la entrada está apagada, lleva detrás el motivo.
func tituloDeMenu(_ item: ItemMenuBrida) -> String {
    guard !item.habilitado, let motivo = item.motivo, !motivo.isEmpty else { return item.titulo }
    return "\(item.titulo) — \(motivo)"
}

/// Entrada de comando obtenida del modelo puro que ya renderiza el menú.
/// El enlace remoto no inventa etiquetas o IDs por su cuenta.
func comandoUI(id: String) -> ItemMenuBrida? {
    let estado = EstadoMenuBrida(columnas: .all, tema: .brida, modoVista: .rejilla,
                                 hayModelos: true, motivoActuarSobreModelos: nil,
                                 hayFichaAbierta: true, hayFichaALaVista: true)
    guard let item = items(estado: estado).first(where: { $0.id == id }) else { return nil }
    switch item.accion {
    case .toggleNavegacion, .seleccionarSeccion, .alternarVista, .aplicarTema, .buscar,
         .seleccionarPestana:
        return item
    default:
        return nil
    }
}

@MainActor
@discardableResult
func ejecutarComandoUI(_ id: String, estado: EstadoSecciones,
                       preferencias: PreferenciasApp, panel: PanelGlobal) -> Bool {
    guard let item = comandoUI(id: id) else { return false }
    switch item.accion {
    case .toggleNavegacion:
        estado.seleccionarColumnas(estado.columnas == .detailOnly ? .all : .detailOnly)
    case .seleccionarSeccion(let id):
        guard let seccion = Seccion.todasPorId[id] else { return false }
        estado.seleccionar(seccion)
    case .alternarVista(let modo):
        estado.persistirModoVistaCivitai(modo)
    case .aplicarTema(let tema):
        preferencias.elegir(tema)
    case .buscar:
        panel.abrir()
    case .seleccionarPestana(let seccion, let pestana):
        estado.solicitarControl(seccion: seccion, pestana: pestana)
        guard let seccion = Seccion.todasPorId[seccion] else { return false }
        estado.seleccionar(seccion)
    default:
        return false
    }
    return true
}

// MARK: - Render del menú

/// Acciones del menú, construidas con el estado real de la app.
@MainActor
struct ComandosBrida: Commands {
    let estado: EstadoSecciones
    let almacen: AlmacenApp
    let explorador: AlmacenExplorador
    let fichas: GestorVentanasFicha
    let preferencias: PreferenciasApp
    let panel: PanelGlobal
    let deshacer: PilaDeshacer
    let menu: EstadoVivoDelMenu
    @Binding var ayudaAbierta: Bool

    func ejecutar(_ accion: ItemMenuBrida.Accion) {
        switch accion {
        case .acercarAjustes, .acercarAcercaDe, .importar, .exportar:
            if let destino = destinoAjustesDeMenu(accion) { abrirAjustes(destino) }
        case .nuevaVentanaFicha:
            if let ficha = fichas.fichaALaVista { fichas.abrir(ficha) }
        case .abrirURL:
            estado.abrirAsistente(.ficha)
        case .copiarFicha:
            guard let item = explorador.ficha.item else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(item.id, forType: .string)
        case .pegarModelo:
            guard consultaGlobalDisponible() else { return }
            if let contenido = EntradaModelosEnrutador.contenidoPortapapeles() {
                EntradaModelosEnrutador.enrutar(contenido, almacen: almacen, estado: estado)
            }
        case .toggleNavegacion:
            estado.seleccionarColumnas(estado.columnas == .detailOnly ? .all : .detailOnly)
        case .seleccionarSeccion(let id):
            if let seccion = Seccion.todasPorId[id] { estado.seleccionar(seccion) }
        case .seleccionarPestana(let seccion, let pestana):
            estado.solicitarControl(seccion: seccion, pestana: pestana)
            if let seccion = Seccion.todasPorId[seccion] { estado.seleccionar(seccion) }
        case .alternarVista(let modo):
            estado.persistirModoVistaCivitai(modo)
            _ = estado.defaults.synchronize()
        case .aplicarTema(let tema):
            preferencias.elegir(tema)
        case .buscar:
            // ⌘K es un atajo de aplicación, no de campo de texto: debe abrir y
            // cerrar el panel aunque el foco esté en una búsqueda.
            panel.alternar()
        case .cargarModelo:
            estado.seleccionar(Seccion.inventario)
        case .ejecutarBenchmark:
            if let motores = Seccion.todasPorId["motores"] { estado.seleccionar(motores) }
        case .planificarDescarga:
            if let recomendados = Seccion.todasPorId["recomendados"] { estado.seleccionar(recomendados) }
        case .abrirEnInventario:
            estado.seleccionar(Seccion.inventario)
        case .minimizar:
            NSApp.keyWindow?.miniaturize(nil)
        case .abrirAyuda:
            ayudaAbierta = true
        case .moverTrabajar(let pasos):
            guard let trabajar = AlmacenTrabajar.compartido else { return }
            trabajar.mover(pasos, en: trabajar.principal)
            estado.irATrabajar(trabajar)
        case .irALaQueEspera:
            if let queEspera = PestanasTrabajar.queEspera(almacen) { estado.abrirTrabajar(sesion: queEspera) }
        }
    }

    /// Abre Ajustes y, si la entrada lo pide, deja la vista en su ficha.
    private func abrirAjustes(_ destino: DestinoAjustesMenu) {
        guard let ajustes = Seccion.todasPorId["ajustes"] else { return }
        if case .ficha(let ancla) = destino {
            estado.solicitarControl(seccion: ajustes.id, pestana: ancla)
        }
        estado.seleccionar(ajustes)
        NSApp.activate(ignoringOtherApps: true)
    }

    var body: some Commands {
        // Una vez por evaluación: cada menú pide el suyo, y el catálogo entero son decenas de textos y atajos.
        let grupos = self.grupos
        // Brida (menú de la app): los dos únicos elementos. Nunca un elemento
        // de cerrar sesión, apagar, reiniciar o suspender: pulsarlo hace que
        // este proceso envíe `aevt,rlgo` a loginwindow y cierra la sesión de
        // macOS. La guardia de las herramientas de UI vive en
        // Sources/GestorModelosCore/GuardiaUI.swift.
        CommandGroup(replacing: .appInfo) {
            Button(TextosZona02a.t("menu.acerca-de")) { ejecutar(.acercarAcercaDe) }
        }
        CommandGroup(replacing: .appSettings) {
            ForEach((grupos["Brida"] ?? []).filter { $0.id == "brida.ajustes" }, id: \.id) { item in
                boton(item)
            }
        }

        // Archivo, Edición y Ver se integran en los menús estándar del sistema:
        // un `CommandMenu("Archivo")` añadiría un menú aparte y, con macOS en
        // español, duplicaría «Archivo»/«Edición»/«Ver». Los elementos son los
        // mismos del modelo `items(estado:)`.
        CommandGroup(after: .newItem) {
            ForEach(grupos["Archivo"] ?? [], id: \.id) { item in
                boton(item)
            }
        }

        // Deshacer/Rehacer sustituyen a los elementos estándar: así el menú
        // muestra el nombre de la acción y no hay dos ⌘Z en conflicto.
        CommandGroup(replacing: .undoRedo) {
            BotonesDeshacerBrida(pila: deshacer)
        }

        CommandGroup(after: .pasteboard) {
            ForEach(grupos["Edición"] ?? [], id: \.id) { item in
                boton(item)
            }
        }

        // Ver: navegación, secciones, vista de galería, búsqueda y tema.
        CommandGroup(after: .toolbar) {
            let nav = grupos["Ver"]?.first(where: { $0.id == "ver.alternar-navegacion" })
            let secciones = (grupos["Ver"] ?? []).filter { $0.id.hasPrefix("ver.seccion.") }
            let vista = (grupos["Ver"] ?? []).filter { $0.id == "ver.rejilla" || $0.id == "ver.lista" }
            let buscar = (grupos["Ver"] ?? []).filter { $0.id == "ver.buscar" }
            let temas = (grupos["Ver"] ?? []).filter { $0.id.hasPrefix("ver.tema.") }
            if let nav { boton(nav) }
            BotonBarraDeFiltros()
            Divider()
            ForEach(secciones, id: \.id) { item in boton(item) }
            Divider()
            ForEach(vista, id: \.id) { item in boton(item) }
            Divider()
            ForEach(buscar, id: \.id) { item in boton(item) }
            Divider()
            Menu(TextosEstilos.t("galeria.titulo")) {
                // Los temas primero; debajo, «Brida» con sus otros acentos.
                ForEach(temas.prefix(TemaBrida.allCases.count), id: \.id) { item in boton(item) }
                Divider()
                ForEach(temas.dropFirst(TemaBrida.allCases.count), id: \.id) { item in boton(item) }
            }
        }

        // Modelo: no hay menú estándar equivalente, así que es propio.
        CommandMenu(TextosZona02a.t("zona02a.comandosbridaswift.menu-modelo")) {
            let cargar = (grupos["Modelo"] ?? []).filter { $0.id == "modelo.cargar" || $0.id == "modelo.benchmark" }
            let planificar = (grupos["Modelo"] ?? []).filter { $0.id == "modelo.planificar" || $0.id == "modelo.abrir-en" }
            ForEach(cargar, id: \.id) { item in boton(item) }
            Divider()
            ForEach(planificar, id: \.id) { item in boton(item) }
        }

        if Seccion.todasPorId["trabajar"] != nil {
            CommandMenu(etiquetaGrupoAtajos("Trabajar")) {
                ForEach(grupos["Trabajar"] ?? [], id: \.id) { item in boton(item) }
            }
        }

        // Minimizar lleva el atajo del registro, así que sustituye a su equivalente
        // estándar. Zoom se repone con el mismo comportamiento. Cerrar ventana no
        // está aquí: su Close estándar (⌘W) no tiene ubicación de menú que SwiftUI
        // sustituya (ver `CatalogoAtajos.reservados`). `ComandosAyudaBrida` es el
        // único dueño del menú Ayuda.
        CommandGroup(replacing: .windowSize) {
            ForEach((grupos["Ventana"] ?? []).filter { $0.id == "ventana.minimizar" }, id: \.id) { item in
                boton(item)
            }
            Button(TextosZona02a.t("zona02a.comandosbridaswift.025")) { NSApp.keyWindow?.zoom(nil) }
        }
    }

    private var grupos: [String: [ItemMenuBrida]] {
        Dictionary(grouping: items(estado: menu.valor, asignaciones: preferencias.atajos.asignaciones),
                   by: { $0.grupo })
    }

    private func boton(_ item: ItemMenuBrida) -> some View {
        Button(tituloDeMenu(item)) { ejecutar(item.accion) }
            .keyboardShortcut(item.claveAtajo)
            .disabled(!item.habilitado)
    }
}

// MARK: - Ayuda

/// Nombre visible del grupo de atajos en la Ayuda. El grupo guardado en cada
/// atajo es el identificador del menú («Archivo», «Ver»…); la cabecera que ve
/// la persona se traduce sin cambiar ese identificador.
func etiquetaGrupoAtajos(_ grupo: String) -> String {
    switch grupo {
    case "Brida": return TextosZona02a.t("zona02a.comandosbridaswift.grupo.brida")
    case "Archivo": return TextosZona02a.t("zona02a.comandosbridaswift.grupo.archivo")
    case "Edición": return TextosZona02a.t("zona02a.comandosbridaswift.grupo.edicion")
    case "Ver": return TextosZona02a.t("zona02a.comandosbridaswift.grupo.ver")
    case "Modelo": return TextosZona02a.t("zona02a.comandosbridaswift.grupo.modelo")
    case "Ventana": return TextosZona02a.t("zona02a.comandosbridaswift.grupo.ventana")
    case "Trabajar": return Seccion.todasPorId["trabajar"]?.titulo ?? grupo
    case "Asistente": return Seccion.todasPorId["asistente"]?.titulo ?? grupo
    case "Ayuda": return TextosZona02a.t("zona02a.comandosbridaswift.grupo.ayuda")
    case "Galería": return TextosZona02e.t("asistente.seccion.galeria")
    case "Control UI": return TextosZona02a.t("zona02a.comandosbridaswift.grupo.control-ui")
    default: return grupo
    }
}

/// Busca en el catálogo por título, atajo, grupo o detalle. Sin consulta,
/// devuelve todos los atajos (el listado completo es la Ayuda por defecto).
func filtrarAyuda(_ consulta: String, asignaciones: [String: AsignacionAtajo] = [:]) -> [AtajoBrida] {
    let texto = consulta.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let catalogo = AtajosBrida.lista(asignaciones)
    guard !texto.isEmpty else { return catalogo }
    return catalogo.filter {
        $0.titulo.lowercased().contains(texto)
            || $0.atajo.lowercased().contains(texto)
            || $0.grupo.lowercased().contains(texto)
            || etiquetaGrupoAtajos($0.grupo).lowercased().contains(texto)
            || ($0.detalle?.lowercased().contains(texto) ?? false)
    }
}

/// Hoja de Ayuda: búsqueda por título, atajo o grupo, y la tabla de atajos
/// completa. El catálogo es el mismo del menú. No sustituye a MANUAL.md.
struct VistaAyudaBrida: View {
    // La hoja se presenta en la ventana principal con `hojaBrida`; `\.dismiss` cerraba la
    // VENTANA (y con ella la app). El cierre propio de la capa es `cerrarBrida`.
    @Environment(\.cerrarBrida) private var cerrar
    /// Recibido por parámetro desde `AppEntry`: la hoja se presenta fuera del árbol que inyecta el entorno.
    let atajos: AlmacenAtajos
    @State private var consulta = ""

    private var resultados: [AtajoBrida] { filtrarAyuda(consulta, asignaciones: atajos.asignaciones) }

    /// Grupos en el orden del catálogo, sin perder el orden dentro de cada uno.
    private var grupos: [(nombre: String, atajos: [AtajoBrida])] {
        var orden: [String] = []
        var porGrupo: [String: [AtajoBrida]] = [:]
        for atajo in resultados {
            if porGrupo[atajo.grupo] == nil { orden.append(atajo.grupo) }
            porGrupo[atajo.grupo, default: []].append(atajo)
        }
        return orden.map { (etiquetaGrupoAtajos($0), porGrupo[$0] ?? []) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(TextosZona02a.t("menu.manual.titulo")).font(Estilo.tituloVista)
                Spacer(minLength: 8)
                Button(TextosZona02a.t("comun.cerrar")) { cerrar() }
                    .buttonStyle(.bridaSecundario)
                    .keyboardShortcut(.cancelAction)
                    .tooltipBrida(TextosZona02a.t("menu.manual.cerrar.ayuda"))
            }
            CampoBusquedaBrida(texto: $consulta, indicacion: TextosZona02a.t("menu.manual.buscar"))
                .menuEdicionBrida { }
            BarraCopiaAtajos(atajos: atajos)
            ScrollView {
                ListaAtajosEditable(atajos: atajos, grupos: grupos)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .barrasEnMargenBrida()
            Text(TextosZona02a.t("menu.manual.texto"))
                .font(Estilo.ayuda).foregroundStyle(Estilo.textoSecundario)
        }
        .padding(20)
        .frame(minWidth: 620, minHeight: 460)
        .frame(maxHeight: 620)
    }
}

/// Pliega o despliega la barra de filtros de la sección abierta. Aparte del resto del menú: solo esto cambia con ella.
private struct BotonBarraDeFiltros: View {
    @FocusedValue(\.barraDeFiltrosPlegada) private var plegada

    var body: some View {
        Button(TextosZona02d.t(plegada?.wrappedValue == true ? "filtros.menu-mostrar" : "filtros.menu-ocultar")) {
            plegada?.wrappedValue.toggle()
        }
        .disabled(plegada == nil)
    }
}
