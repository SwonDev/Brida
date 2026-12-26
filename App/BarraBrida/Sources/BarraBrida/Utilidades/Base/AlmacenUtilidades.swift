//
//  AlmacenUtilidades.swift — encender, apagar, ordenar y abrir utilidades
//
//  Con todo apagado aquí no corre nada: ni temporizadores, ni observadores, ni atajos. Apagar una la para y
//  borra su carpeta, en ese orden y siempre desde aquí, para que ninguna se olvide de hacerlo.
//

import Foundation
import Observation

/// Lo que se ve en la pestaña.
public enum PantallaUtilidades: Equatable, Sendable {
    case lista
    case elegir
    case utilidad(IdUtilidadBarra)
}

/// Lo que se pregunta antes de seguir, dentro del panel.
struct PreguntaUtilidad {
    let titulo: String
    let texto: String
    let boton: String
    var destructiva = true
    let aceptar: @MainActor () -> Void
}

@MainActor
@Observable
public final class AlmacenUtilidades {
    /// Las construidas, en el orden del catálogo.
    @ObservationIgnored private(set) var disponibles: [any UtilidadBarra] = []
    private(set) var ajustes: AjustesUtilidades
    public private(set) var pantalla: PantallaUtilidades = .lista { didSet { if pantalla != oldValue { alCambiar() } } }
    /// Las encendidas al entrar en «Elegir», que ahí se ordenan. Lo que se enciende o se apaga dentro no cambia de sitio hasta
    /// volver a entrar: si la fila saltara, la siguiente pulsación caería en otra.
    private(set) var enElegir: [IdUtilidadBarra] = []
    /// La fila a la que ir en «Elegir»: la que se ha buscado en Brida, o la que acaba de preguntar algo.
    private(set) var senalada: IdUtilidadBarra?
    private(set) var pregunta: PreguntaUtilidad? { didSet { alCambiar() } }
    /// De qué es el atajo que se está eligiendo: la siguiente combinación es la suya.
    private(set) var grabandoAtajo: ClaveAtajo?
    /// Por qué no se ha podido hacer lo último, junto a la utilidad que falla.
    private(set) var fallo: (id: IdUtilidadBarra, texto: String)? { didSet { alCambiar() } }
    /// Cambia al volver a mirar los permisos, que macOS concede fuera de Brida sin avisar.
    private(set) var revisionPermisos = 0

    @ObservationIgnored private let carpeta: URL
    @ObservationIgnored private let archivo: any AlmacenAjustesUtilidades
    @ObservationIgnored let permisos: any ServicioPermisosUtilidad
    @ObservationIgnored private let atajos: any RegistradorAtajos
    @ObservationIgnored private let acciones: AccionesUtilidades
    /// Lo pone el dueño del panel.
    @ObservationIgnored public var alCambiarPanel: (() -> Void)?
    /// Un atajo pide abrir el panel en una utilidad.
    @ObservationIgnored public var alPedirPanel: (() -> Void)?
    @ObservationIgnored private var aLaVista = false
    @ObservationIgnored private var miradas: [IdUtilidadBarra: MiradaUtilidad] = [:]
    @ObservationIgnored private var enMarcha = false
    @ObservationIgnored private let ajustesLeidos: Bool

    public convenience init(rutas: RutasBarra, atajos: any RegistradorAtajos, acciones: AccionesUtilidades) {
        self.init(carpeta: rutas.utilidades, archivo: AjustesUtilidadesArchivo(url: rutas.utilidades.appendingPathComponent("ajustes.json")),
                  permisos: PermisosUtilidadSistema(), atajos: atajos, acciones: acciones, crear: RegistroUtilidades.crear)
    }

    init(carpeta: URL, archivo: any AlmacenAjustesUtilidades, permisos: any ServicioPermisosUtilidad, atajos: any RegistradorAtajos,
         acciones: AccionesUtilidades = AccionesUtilidades(),
         crear: (IdUtilidadBarra, EntornoUtilidad) -> (any UtilidadBarra)?) {
        self.carpeta = carpeta
        self.archivo = archivo
        self.permisos = permisos
        self.atajos = atajos
        self.acciones = acciones
        let leidos = archivo.leer()
        ajustes = leidos ?? AjustesUtilidades()
        ajustesLeidos = leidos != nil
        // Las utilidades se crean con el almacén a medio hacer: el puente se rellena al final.
        final class Puente { weak var almacen: AlmacenUtilidades? }
        let puente = Puente()
        disponibles = IdUtilidadBarra.allCases.compactMap { id in
            crear(id, EntornoUtilidad(carpeta: carpeta.appendingPathComponent(id.rawValue, isDirectory: true),
                                      permisos: permisos, acciones: acciones, mostrar: { puente.almacen?.mostrar(id) }) { puente.almacen?.preguntar($0) })
        }
        puente.almacen = self
        // Sin ajustes, manda lo que hay en el disco: quien guarda algo estaba encendida. Darla por apagada dejaría su historial
        // guardado sin que se viera en ninguna parte.
        if !ajustesLeidos { disponibles.map(\.id).filter(tieneCarpeta).forEach { ajustes.encender($0) } }
        atajos.alPulsar = { [weak self] in self?.pulsado($0) }
    }

    // MARK: Lo que se ve

    func utilidad(_ id: IdUtilidadBarra) -> (any UtilidadBarra)? { disponibles.first { $0.id == id } }

    /// Las encendidas que esta versión tiene, en el orden elegido.
    var encendidas: [any UtilidadBarra] { ajustes.encendidas.compactMap(utilidad) }
    var enElPanel: [any UtilidadBarra] { encendidas.filter { !ajustes.oculta($0.id) } }
    var apagadas: [any UtilidadBarra] { disponibles.filter { !ajustes.encendida($0.id) } }

    public var enUtilidades: Bool {
        get { ajustes.enUtilidades }
        set {
            guard newValue != ajustes.enUtilidades else { return }
            ajustes.enUtilidades = newValue
            guardar()
            repartirMiradas()
        }
    }

    /// Sin ninguna encendida no hay lista que enseñar: se empieza eligiendo.
    var pantallaVisible: PantallaUtilidades {
        if encendidas.isEmpty { return .elegir }
        if case let .utilidad(id) = pantalla, !ajustes.encendida(id) { return .lista }
        return pantalla
    }

    func ir(a nueva: PantallaUtilidades) {
        grabandoAtajo = nil
        pregunta = nil
        fallo = nil
        senalada = nil
        pantalla = nueva
        enElegir = encendidas.map(\.id)
        repartirMiradas()
    }

    func faltaPermiso(_ utilidad: any UtilidadBarra) -> PermisoUtilidad? {
        _ = revisionPermisos
        return utilidad.permiso.flatMap { permisos.estado($0) == .concedido ? nil : $0 }
    }

    // MARK: Vida

    public func arrancar() {
        guard !enMarcha else { return }
        enMarcha = true
        // Lo que quedara de una que se apagó y no se pudo borrar entonces.
        if ajustesLeidos { apagadas.forEach { _ = borrarCarpeta($0.id) } }
        for utilidad in encendidas {
            utilidad.arrancar()
            for clave in claves(utilidad) {
                if let atajo = ajustes.atajo(clave) { _ = atajos.registrar(atajo, para: clave) }
            }
        }
    }

    /// La barra se cierra: se suelta todo sin borrar nada. Lo encendido vuelve la próxima vez.
    public func cerrar() {
        guard enMarcha else { return }
        enMarcha = false
        panel(abierto: false)
        for utilidad in encendidas {
            claves(utilidad).forEach(atajos.quitar)
            utilidad.parar()
        }
    }

    public func pasada() {
        for utilidad in encendidas { utilidad.pasada() }
    }

    public func panel(abierto: Bool) {
        aLaVista = abierto
        if abierto {
            revisionPermisos += 1
        } else {
            ir(a: .lista)
        }
        repartirMiradas()
    }

    /// El botón de un permiso que falta. Si macOS ya no lo pregunta, lleva a donde se da.
    func resolver(_ permiso: PermisoUtilidad) {
        if permisos.estado(permiso) == .sinPedir { permisos.pedir(permiso) } else { permisos.irAAjustes(permiso) }
    }

    /// Brida vuelve a estar delante, quizá desde Ajustes con el permiso ya dado.
    public func revisarPermisos() { revisionPermisos += 1 }

    private func repartirMiradas() {
        for utilidad in encendidas {
            let mirada: MiradaUtilidad = if !aLaVista || !ajustes.enUtilidades { .nadie }
            else if pantallaVisible == .utilidad(utilidad.id) { .pantalla }
            else if pantallaVisible == .lista, !ajustes.oculta(utilidad.id) { .fila }
            else { .nadie }
            guard miradas[utilidad.id, default: .nadie] != mirada else { continue }
            miradas[utilidad.id] = mirada
            utilidad.mirar(mirada)
        }
    }

    // MARK: Encender, apagar y ordenar

    /// Si necesita un permiso que falta, antes dice para qué. Decir que no la deja apagada.
    func pedirEncender(_ id: IdUtilidadBarra) {
        guard let utilidad = utilidad(id) else { return }
        // Con la primera ya hay lista que enseñar, pero quien está eligiendo sigue eligiendo.
        if pantallaVisible == .elegir { pantalla = .elegir }
        guard let permiso = faltaPermiso(utilidad), let motivo = utilidad.motivoPermiso else { return encender(id) }
        senalada = id   // la pregunta ocupa el panel: al contestar se vuelve a su fila, no al principio
        preguntar(PreguntaUtilidad(titulo: TextosUtilidades.t("utilidades.permiso.titulo", id.nombre, permiso.nombre), texto: motivo,
                                   boton: TextosUtilidades.t("utilidades.permiso.dar"), destructiva: false) { [weak self] in
            self?.encender(id)
            self?.permisos.pedir(permiso)
        })
    }

    func encender(_ id: IdUtilidadBarra) {
        guard let utilidad = utilidad(id), !ajustes.encendida(id) else { return }
        ajustes.encender(id)
        guard guardar() else {
            ajustes.apagar(id)
            return fallo = (id, TextosUtilidades.t("utilidades.fallo.guardar"))
        }
        fallo = nil
        utilidad.arrancar()
        let deFabrica = [(ClaveAtajo(id), utilidad.atajoDeFabrica)] + utilidad.accionesConAtajo.map { (ClaveAtajo(id, $0.clave), $0.deFabrica) }
        for case let (clave, atajo?) in deFabrica where dueno(de: atajo, salvo: clave) == nil && atajos.registrar(atajo, para: clave) {
            ajustes.ponerAtajo(atajo, a: clave)
        }
        guardar()
        repartirMiradas()
        alCambiar()
    }

    /// Con algo guardado, antes se dice qué se pierde.
    func pedirApagar(_ id: IdUtilidadBarra) {
        guard let utilidad = utilidad(id), ajustes.encendida(id) else { return }
        guard let perdida = utilidad.perdida else { return apagar(id) }
        senalada = id
        preguntar(PreguntaUtilidad(titulo: TextosUtilidades.t("utilidades.apagar.titulo", id.nombre), texto: perdida,
                                   boton: TextosUtilidades.t("utilidades.apagar.boton")) { [weak self] in self?.apagar(id) })
    }

    private func apagar(_ id: IdUtilidadBarra) {
        guard let utilidad = utilidad(id) else { return }
        let eligiendo = pantallaVisible == .elegir
        claves(utilidad).forEach(atajos.quitar)
        if miradas.removeValue(forKey: id) ?? .nadie != .nadie { utilidad.mirar(.nadie) }
        utilidad.parar()
        ajustes.apagar(id)
        if !eligiendo, encendidas.isEmpty { enElegir = [] }
        let guardado = guardar(), borrada = borrarCarpeta(id)
        fallo = guardado && borrada ? nil : (id, TextosUtilidades.t("utilidades.fallo.borrar"))
        alCambiar()
    }

    private func suya(_ id: IdUtilidadBarra) -> URL { carpeta.appendingPathComponent(id.rawValue, isDirectory: true) }
    private func tieneCarpeta(_ id: IdUtilidadBarra) -> Bool { FileManager.default.fileExists(atPath: suya(id).path) }

    /// `false` si había algo y no se ha podido borrar.
    private func borrarCarpeta(_ id: IdUtilidadBarra) -> Bool {
        guard tieneCarpeta(id) else { return true }
        return (try? FileManager.default.removeItem(at: suya(id))) != nil
    }

    /// Las que tienen flechas en «Elegir», en su orden.
    var ordenables: [IdUtilidadBarra] {
        let todas = encendidas.map(\.id)
        return pantallaVisible == .elegir ? todas.filter(enElegir.contains) : todas
    }

    func mover(_ id: IdUtilidadBarra, haciaArriba: Bool) {
        let ordenadas = ordenables
        guard ajustes.mover(id, haciaArriba: haciaArriba, entre: ordenadas) else { return }
        guardar()
        var nuevas = encendidas.map(\.id).filter(ordenadas.contains).makeIterator()
        enElegir = enElegir.map { ajustes.encendida($0) ? nuevas.next() ?? $0 : $0 }
    }

    func ocultar(_ id: IdUtilidadBarra, _ si: Bool) {
        ajustes.ocultar(id, si)
        guardar()
    }

    // MARK: Preguntas

    func preguntar(_ nueva: PreguntaUtilidad) { pregunta = nueva }

    func contestar(_ aceptada: Bool) {
        let hecha = pregunta
        pregunta = nil
        if aceptada { hecha?.aceptar() }
    }

    // MARK: Atajos y teclado

    private func claves(_ utilidad: any UtilidadBarra) -> [ClaveAtajo] {
        [ClaveAtajo(utilidad.id)] + utilidad.accionesConAtajo.map { ClaveAtajo(utilidad.id, $0.clave) }
    }

    /// Quién usa ya esa combinación: el nombre de la utilidad o de su acción.
    private func dueno(de atajo: AtajoGlobal, salvo propia: ClaveAtajo) -> String? {
        for utilidad in encendidas {
            for clave in claves(utilidad) where clave != propia && ajustes.atajo(clave)?.combinacion == atajo.combinacion {
                return utilidad.accionesConAtajo.first { $0.clave == clave.accion }?.nombre ?? utilidad.id.nombre
            }
        }
        return nil
    }

    func elegirAtajo(_ clave: ClaveAtajo?) {
        fallo = nil
        grabandoAtajo = clave
    }

    func quitarAtajo(_ clave: ClaveAtajo) {
        atajos.quitar(clave)
        ajustes.ponerAtajo(nil, a: clave)
        guardar()
    }

    /// La combinación pulsada mientras se elige atajo. `nil` si no sirve como atajo.
    public func atajoPulsado(_ atajo: AtajoGlobal?) {
        guard let clave = grabandoAtajo else { return }
        guard let atajo else { return fallo = (clave.id, TextosUtilidades.t("utilidades.atajo.no-sirve")) }
        if let otra = dueno(de: atajo, salvo: clave) {
            return fallo = (clave.id, TextosUtilidades.t("utilidades.atajo.repetido", otra))
        }
        let anterior = ajustes.atajo(clave)
        atajos.quitar(clave)
        guard atajos.registrar(atajo, para: clave) else {
            if let anterior { _ = atajos.registrar(anterior, para: clave) }
            return fallo = (clave.id, TextosUtilidades.t("utilidades.atajo.no-se-puede"))
        }
        ajustes.ponerAtajo(atajo, a: clave)
        guardar()
        grabandoAtajo = nil
        fallo = nil
    }

    public var eligiendoAtajo: Bool { grabandoAtajo != nil }

    /// Escape: primero lo que esté a medias. `false` si no había nada y toca cerrar el panel.
    public func escape() -> Bool {
        if grabandoAtajo != nil { elegirAtajo(nil); return true }
        if pregunta != nil { contestar(false); return true }
        return false
    }

    /// Una tecla con el panel abierto: es de la utilidad cuya pantalla se mira.
    public func tecla(_ tecla: TeclaUtilidad) -> Bool {
        guard ajustes.enUtilidades, pregunta == nil, case let .utilidad(id) = pantallaVisible else { return false }
        return utilidad(id)?.tecla(tecla) ?? false
    }

    /// El atajo abre su utilidad y, si ya está delante, cierra el panel.
    private func pulsado(_ clave: ClaveAtajo) {
        let id = clave.id
        guard ajustes.encendida(id) else { return }
        if let accion = clave.accion { return utilidad(id)?.hacer(accion) ?? () }
        if aLaVista, ajustes.enUtilidades, pantallaVisible == .utilidad(id) { return acciones.cerrar(false) }
        mostrar(id)
    }

    func mostrar(_ id: IdUtilidadBarra) {
        guard ajustes.encendida(id) else { return }
        ajustes.enUtilidades = true
        guardar()
        alPedirPanel?()
        ir(a: .utilidad(id))
    }

    /// Se pide desde Brida. Abre la utilidad o, si está apagada, la señala entre las que se pueden elegir. Nunca enciende nada.
    public func mostrar(desdeBrida id: IdUtilidadBarra?) {
        if let id, utilidad(id) != nil, ajustes.encendida(id) { return mostrar(id) }
        ajustes.enUtilidades = true
        guardar()
        alPedirPanel?()
        ir(a: .elegir)
        senalada = id
    }

    // MARK: Guardar

    @discardableResult
    private func guardar() -> Bool {
        do {
            try archivo.guardar(ajustes)
            return true
        } catch {
            return false
        }
    }

    /// Lo que hay a la vista ha cambiado de alto.
    func alCambiar() { alCambiarPanel?() }
}

extension AtajoGlobal {
    /// Lo que de verdad se pulsa: la etiqueta cambia con el teclado.
    var combinacion: [Int] { [Int(tecla), modificadores.rawValue] }
}
