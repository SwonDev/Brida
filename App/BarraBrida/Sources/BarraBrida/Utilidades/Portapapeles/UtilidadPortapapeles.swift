//
//  UtilidadPortapapeles.swift — guardar lo copiado, encontrarlo y volver a copiarlo
//
//  macOS no avisa de que alguien ha copiado: solo da un contador. Se mira cada 0,75 s, con holgura para que el Mac lo junte
//  con otras tareas, y solo con la utilidad encendida, sin pausa, con la pantalla despierta y con tu sesión delante.
//

import AppKit
import CryptoKit
import GestorModelosCore
import Observation
import SwiftUI
import UniformTypeIdentifiers

@MainActor
@Observable
final class UtilidadPortapapeles: UtilidadBarra {
    enum Situacion: Equatable {
        case abriendo
        case lista
        /// Hay algo guardado que ya no se puede leer.
        case ilegible
        /// macOS no ha dejado crear la clave: sin ella no se guarda nada.
        case sinClave
    }

    let id = IdUtilidadBarra.portapapeles
    private(set) var situacion = Situacion.abriendo
    /// Lo último, primero.
    private(set) var entradas: [EntradaPortapapeles] = []
    private(set) var ajustes = AjustesPortapapeles()
    private(set) var nota: String?
    /// Los ajustes guardados no se entienden: está en pausa hasta que la persona los repase.
    private(set) var ajustesPerdidos = false
    var busqueda = "" { didSet { if busqueda != oldValue { elegida = visibles.first?.id } } }
    var filtro = FiltroPortapapeles.todo { didSet { if filtro != oldValue { elegida = visibles.first?.id } } }
    var elegida: UUID?
    var enAjustes = false
    var dentro: PantallaInterior? {
        enAjustes && situacion == .lista ? PantallaInterior(titulo: TextosPortapapeles.t("copiado.ajustes")) { [weak self] in self?.enAjustes = false } : nil
    }

    @ObservationIgnored private let carpeta: URL
    @ObservationIgnored private let tabla: any PortapapelesMac
    @ObservationIgnored private let clave: any ClavePortapapeles
    @ObservationIgnored let permisos: any ServicioPermisosUtilidad
    @ObservationIgnored private let acciones: AccionesUtilidades
    @ObservationIgnored private let preguntar: @MainActor (PreguntaUtilidad) -> Void
    @ObservationIgnored private let delante: @MainActor () -> (id: String?, nombre: String?)
    @ObservationIgnored private let ahora: @MainActor () -> Date
    @ObservationIgnored private var caja: CajaPortapapeles?
    @ObservationIgnored private var reloj: Timer?
    @ObservationIgnored private var observadores: [NSObjectProtocol] = []
    /// Por separado: la pantalla también se enciende con la sesión de otra persona delante.
    private enum Ausencia { case pantallaDormida, otraSesion }
    @ObservationIgnored private var ausencias: Set<Ausencia> = []
    @ObservationIgnored private var ultimaCuenta = 0
    /// Las apps que han estado delante desde la última vuelta. Quien copia una contraseña suele cambiar de app enseguida: con
    /// mirar solo la que está ahora, la copia parecería de otra.
    @ObservationIgnored private var delanteDesdeLaVuelta: Set<String> = []
    /// Lo último guardado y con qué cuenta: si la marca de secreto llega aún más tarde que la espera, se borra.
    @ObservationIgnored private var reciente: (cuenta: Int, id: UUID)?
    /// Vueltas seguidas con el portapapeles vacío.
    @ObservationIgnored private var vueltasVacio = 0
    /// Las copias se guardan de una en una y en orden.
    @ObservationIgnored private var cola: Task<Void, Never>?
    static let cadencia: TimeInterval = 0.75
    /// Lo leído espera en memoria antes de tocar el disco: hay quien copia primero y marca el secreto después.
    static let espera = Duration.milliseconds(250)
    /// Un portapapeles que sigue vacío es que lo han vaciado, no que se esté copiando algo.
    static let vueltasDeEspera = 4
    @ObservationIgnored private let espera: Duration
    @ObservationIgnored private let cadencia: TimeInterval
    /// Las que se pintan. Más allá, se busca.
    static let aLaVista = 60

    convenience init(_ entorno: EntornoUtilidad) {
        self.init(carpeta: entorno.carpeta, tabla: PortapapelesSistema(), clave: ClavePortapapelesEnclave(carpeta: entorno.carpeta), permisos: entorno.permisos,
                  acciones: entorno.acciones, preguntar: entorno.preguntar)
    }

    init(carpeta: URL, tabla: any PortapapelesMac, clave: any ClavePortapapeles, permisos: any ServicioPermisosUtilidad,
         acciones: AccionesUtilidades = AccionesUtilidades(), preguntar: @escaping @MainActor (PreguntaUtilidad) -> Void = { _ in },
         delante: @escaping @MainActor () -> (id: String?, nombre: String?) = {
             let app = NSWorkspace.shared.frontmostApplication
             return (app?.bundleIdentifier, app?.localizedName)
         },
         ahora: @escaping @MainActor () -> Date = { Date() }, espera: Duration = UtilidadPortapapeles.espera,
         cadencia: TimeInterval = UtilidadPortapapeles.cadencia) {
        self.carpeta = carpeta
        self.tabla = tabla
        self.clave = clave
        self.permisos = permisos
        self.acciones = acciones
        self.preguntar = preguntar
        self.delante = delante
        self.ahora = ahora
        self.espera = espera
        self.cadencia = cadencia
    }

    var descripcion: String { TextosPortapapeles.t("copiado.descripcion") }
    var permiso: PermisoUtilidad? { .pegarDesdeOtras }
    var motivoPermiso: String? { TextosPortapapeles.t("copiado.permiso.motivo") }
    var atajoDeFabrica: AtajoGlobal? { AtajoGlobal(tecla: 9, modificadores: [.control, .comando], etiqueta: "V") }

    var estado: String {
        switch situacion {
        case .abriendo: TextosPortapapeles.t("copiado.estado.abriendo")
        case .ilegible, .sinClave: TextosPortapapeles.t("copiado.estado.cerrado")
        case .lista where ajustes.pausado: TextosPortapapeles.t("copiado.estado.pausado")
        case .lista: entradas.isEmpty ? TextosPortapapeles.t("copiado.estado.vacio") : TextosPortapapeles.t("copiado.estado.guardadas", entradas.count)
        }
    }

    var perdida: String? {
        guard entradas.isEmpty else {
            let fijadas = entradas.count(where: \.fijada)
            let cuenta = TextosPortapapeles.t("copiado.perdida", entradas.count, FormatoNumeros.bytes(bytes))
            return fijadas == 0 ? cuenta : FormatoNumeros.unirFrases([cuenta, TextosPortapapeles.t("copiado.perdida.fijadas", fijadas)])
        }
        return CajaPortapapeles.hayAlgo(en: carpeta) && situacion != .lista ? TextosPortapapeles.t("copiado.perdida.ilegible") : nil
    }

    var bytes: Int { entradas.reduce(0) { $0 + $1.bytes } }

    // MARK: Vida

    func arrancar() {
        leerAjustes()
        if let guardada = try? clave.leer() {
            abrirCaja(guardada)
        } else if CajaPortapapeles.hayAlgo(en: carpeta) {
            situacion = .ilegible
        } else if let nueva = try? clave.crear() {
            // También con una clave de otro Mac que aquí no sirve: sin nada guardado no se pierde nada.
            abrirCaja(nueva)
        } else {
            situacion = .sinClave
        }
        acciones.cambioDeAlto()
    }

    /// Si hay ajustes y no se entienden, se queda en pausa: seguir con los de fábrica guardaría lo de las apps excluidas.
    private func leerAjustes() {
        ajustes = AjustesPortapapeles()
        ajustesPerdidos = false
        guard FileManager.default.fileExists(atPath: archivoAjustes.path) else { return }
        do {
            ajustes = try JSONDecoder().decode(AjustesPortapapeles.self, from: Data(contentsOf: archivoAjustes))
        } catch {
            ajustes.pausado = true
            ajustesPerdidos = true
        }
    }

    private func abrirCaja(_ clave: SymmetricKey) {
        let nueva = CajaPortapapeles(carpeta: carpeta, clave: clave)
        caja = nueva
        situacion = .abriendo
        cola = Task { [weak self] in
            do {
                let leidas = try await nueva.leerIndice()
                await nueva.borrarSueltas(salvo: Set(leidas.flatMap { $0.piezas.map(\.archivo) }))
                guard let self, caja === nueva else { return }
                entradas = leidas
                situacion = .lista
                elegida = visibles.first?.id
                await limpiarViejas()
                vigilar()
            } catch {
                guard let self, caja === nueva else { return }
                caja = nil
                situacion = .ilegible
            }
            self?.acciones.cambioDeAlto()
        }
    }

    func parar() {
        dejarDeVigilar()
        cola?.cancel()
        cola = nil
        caja?.clausurar()
        caja = nil
        entradas = []
        reciente = nil
        nota = nil
        situacion = .abriendo
    }

    /// Lo guardado no se puede leer: se borra solo porque la persona lo pide.
    func pedirEmpezarDeNuevo() {
        preguntar(PreguntaUtilidad(titulo: TextosPortapapeles.t("copiado.de-nuevo"), texto: TextosPortapapeles.t("copiado.perdida.ilegible"),
                                   boton: TextosPortapapeles.t("copiado.de-nuevo")) { [weak self] in self?.empezarDeNuevo() })
    }

    private func empezarDeNuevo() {
        do {
            if FileManager.default.fileExists(atPath: carpeta.path) { try FileManager.default.removeItem(at: carpeta) }
            guardarAjustes()
            abrirCaja(try clave.crear())
        } catch {
            situacion = .sinClave
        }
    }

    func pasada() { if situacion == .lista { encolar { await $0.limpiarViejas() } } }

    func mirar(_ mirada: MiradaUtilidad) {
        busqueda = ""
        filtro = .todo
        enAjustes = false
        // Un aviso de algo que pasó con el panel cerrado tiene que verse al abrirlo.
        if mirada == .nadie { nota = nil }
        elegida = entradas.first?.id
    }

    func mando() -> AnyView? { nil }
    func pantalla() -> AnyView { AnyView(VistaPortapapeles(utilidad: self)) }

    // MARK: Mirar si hay algo nuevo

    private func vigilar() {
        // Lo que ya estaba copiado al encender no se guarda: nadie lo ha pedido.
        ultimaCuenta = tabla.cuenta
        delanteDesdeLaVuelta = []
        if observadores.isEmpty {
            let centro = NSWorkspace.shared.notificationCenter
            for nombre in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.didDeactivateApplicationNotification] {
                observadores.append(centro.addObserver(forName: nombre, object: nil, queue: .main) { [weak self] nota in
                    let app = (nota.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
                    MainActor.assumeIsolated { self?.haEstadoDelante(app) }
                })
            }
            for (nombre, ausencia, empieza) in [(NSWorkspace.screensDidSleepNotification, Ausencia.pantallaDormida, true),
                                                (NSWorkspace.screensDidWakeNotification, .pantallaDormida, false),
                                                (NSWorkspace.sessionDidResignActiveNotification, .otraSesion, true),
                                                (NSWorkspace.sessionDidBecomeActiveNotification, .otraSesion, false)] {
                observadores.append(centro.addObserver(forName: nombre, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.anotar(ausencia, empieza) }
                })
            }
        }
        ajustarReloj()
    }

    private func anotar(_ ausencia: Ausencia, _ empieza: Bool) {
        if empieza { ausencias.insert(ausencia) } else { ausencias.remove(ausencia) }
        ajustarReloj()
    }

    var mirando: Bool { reloj != nil }

    private func ajustarReloj() {
        let toca = situacion == .lista && !ajustes.pausado && ausencias.isEmpty
        if toca, reloj == nil {
            let nuevo = Timer(timeInterval: cadencia, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.revisar() } }
            nuevo.tolerance = cadencia / 3
            RunLoop.main.add(nuevo, forMode: .common)
            reloj = nuevo
        } else if !toca {
            reloj?.invalidate()
            reloj = nil
        }
    }

    private func dejarDeVigilar() {
        reloj?.invalidate()
        reloj = nil
        observadores.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
        observadores = []
        ausencias = []
    }

    func haEstadoDelante(_ app: String?) {
        if let app { delanteDesdeLaVuelta.insert(app) }
    }

    func revisar() {
        guard situacion == .lista, !ajustes.pausado else { return }
        let app = delante()
        haEstadoDelante(app.id)
        let candidatas = delanteDesdeLaVuelta
        defer { delanteDesdeLaVuelta = Set([app.id].compactMap { $0 }) }
        let cuenta = tabla.cuenta
        guard cuenta != ultimaCuenta else { return confirmarReciente(cuenta) }
        guard permisos.estado(.pegarDesdeOtras) == .concedido else { return ultimaCuenta = cuenta }
        // Quien copia vacía primero y escribe después: vacío quiere decir «aún no».
        guard !tabla.tipos.isEmpty else {
            vueltasVacio += 1
            if vueltasVacio >= Self.vueltasDeEspera { (ultimaCuenta, vueltasVacio) = (cuenta, 0) }
            return
        }
        vueltasVacio = 0
        ultimaCuenta = cuenta
        guard let copia = LectorPortapapeles.leer(tabla, app: app.id, nombreApp: app.nombre, candidatas: candidatas,
                                                  excluidas: Set(ajustes.excluidas)),
              tabla.cuenta == cuenta else { return }
        encolar { utilidad in
            try? await Task.sleep(for: utilidad.espera)
            // Si ya hay otra cosa copiada no se puede saber si esta era un secreto: no se guarda.
            guard !Task.isCancelled, utilidad.tabla.cuenta == cuenta, !utilidad.hayMarcaDeSecreto else { return }
            await utilidad.guardar(copia, cuenta: cuenta)
        }
    }

    private var hayMarcaDeSecreto: Bool { !Set(tabla.tipos).isDisjoint(with: LectorPortapapeles.marcasQueNoSeLeen) }

    /// Una vuelta después de guardar, se mira otra vez si lo copiado lleva una marca de secreto.
    private func confirmarReciente(_ cuenta: Int) {
        guard let guardada = reciente, guardada.cuenta == cuenta else { return }
        reciente = nil
        if hayMarcaDeSecreto { borrar(guardada.id) }
    }

    private func encolar(_ trabajo: @escaping @MainActor (UtilidadPortapapeles) async -> Void) {
        let anterior = cola
        cola = Task { [weak self] in
            await anterior?.value
            guard !Task.isCancelled, let self, caja != nil else { return }
            await trabajo(self)
        }
    }

    // MARK: Guardar

    private func guardar(_ copia: CopiaPortapapeles, cuenta: Int) async {
        guard let caja else { return }
        var copia = copia
        var imagen: ImagenPortapapeles.Preparada?
        if copia.clase == .imagen, let datos = copia.datos.values.first {
            guard let lista = await Task.detached(priority: .utility, operation: { ImagenPortapapeles.preparar(datos) }).value else { return }
            imagen = lista
            copia.datos = [UTType.png.identifier: lista.png]
        }
        // Con la imagen ya en PNG: sin comprimir, una captura normal pasaría del tope.
        guard copia.bytes <= AjustesPortapapeles.bytesPorCopia else {
            return nota = TextosPortapapeles.t("copiado.nota.muy-grande", FormatoNumeros.bytes(AjustesPortapapeles.bytesPorCopia))
        }
        let huella = LectorPortapapeles.huella(copia)
        if let lugar = entradas.firstIndex(where: { $0.huella == huella }) { return await alPrincipio(lugar) }
        do {
            var piezas: [EntradaPortapapeles.Pieza] = []
            let enIndice = String(copia.texto.prefix(EntradaPortapapeles.textoEnIndice))
            let entero = enIndice.count == copia.texto.count
            if !entero { copia.datos[UTType.utf8PlainText.identifier] = Data(copia.texto.utf8) }
            for (tipo, datos) in copia.datos { piezas.append(.init(tipo: tipo, archivo: try await caja.guardarPieza(datos))) }
            guard self.caja === caja else { return }
            let id = UUID()
            reciente = (cuenta, id)
            nota = nil
            entradas.insert(EntradaPortapapeles(
                id: id, fecha: ahora(), clase: copia.clase, texto: enIndice, entero: entero, app: copia.app, nombreApp: copia.nombreApp,
                bytes: copia.bytes, huella: huella, ancho: imagen?.ancho, alto: imagen?.alto, miniatura: imagen?.miniatura,
                rutas: copia.rutas, piezas: piezas), at: 0)
            await limpiarViejas()
            await guardarIndice()
        } catch is CancellationError {
        } catch {
            nota = TextosPortapapeles.t("copiado.nota.no-guardado")
        }
    }

    private func alPrincipio(_ lugar: Int) async {
        var entrada = entradas.remove(at: lugar)
        entrada.fecha = ahora()
        entradas.insert(entrada, at: 0)
        await guardarIndice()
    }

    private func guardarIndice() async {
        guard let caja else { return }
        do {
            try await caja.guardarIndice(entradas)
        } catch is CancellationError {
        } catch {
            nota = TextosPortapapeles.t("copiado.nota.no-guardado")
        }
    }

    /// Lo que pasa del número, del tiempo o del tamaño. Lo fijado no se va, pero ocupa.
    static func sobrantes(_ entradas: [EntradaPortapapeles], _ ajustes: AjustesPortapapeles, ahora: Date,
                          bytesMaximos: Int = AjustesPortapapeles.bytesMaximos) -> Set<UUID> {
        let limite = ahora.addingTimeInterval(-Double(ajustes.dias) * 86_400)
        var ocupado = entradas.filter(\.fijada).reduce(0) { $0 + $1.bytes }
        var sobran: Set<UUID> = []
        var cuantas = 0
        for entrada in entradas where !entrada.fijada {
            if cuantas >= ajustes.maximo || entrada.fecha < limite || ocupado + entrada.bytes > bytesMaximos {
                sobran.insert(entrada.id)
            } else {
                cuantas += 1
                ocupado += entrada.bytes
            }
        }
        return sobran
    }

    private func limpiarViejas() async {
        let sobran = Self.sobrantes(entradas, ajustes, ahora: ahora())
        if !sobran.isEmpty { await quitar { sobran.contains($0.id) } }
    }

    private func quitar(_ cuales: (EntradaPortapapeles) -> Bool) async {
        let fuera = entradas.filter(cuales)
        guard !fuera.isEmpty else { return }
        if let elegida, let lugar = visibles.firstIndex(where: { $0.id == elegida }), fuera.contains(where: { $0.id == elegida }) {
            let quedan = visibles.filter { !cuales($0) }
            self.elegida = quedan.isEmpty ? nil : quedan[min(lugar, quedan.count - 1)].id
        }
        entradas.removeAll(where: cuales)
        // Primero el índice: si algo falla a medias queda una pieza suelta, que se barre al abrir, y no una entrada sin contenido.
        await guardarIndice()
        await caja?.borrarPiezas(fuera.flatMap { $0.piezas.map(\.archivo) })
    }

    // MARK: Lo que hace la persona

    var visibles: [EntradaPortapapeles] {
        let buscado = busqueda.trimmingCharacters(in: .whitespacesAndNewlines)
        return entradas.filter { entrada in
            filtro.admite(entrada) && (buscado.isEmpty || entrada.texto.localizedStandardContains(buscado)
                || entrada.nombreApp?.localizedStandardContains(buscado) == true)
        }
    }

    /// Lo copia otra vez, cierra el panel y, si se eligió así, lo pega donde se estaba.
    func usar(_ entrada: EntradaPortapapeles, sinFormato: Bool = false) {
        encolar { utilidad in await utilidad.copiar(entrada, sinFormato: sinFormato) }
    }

    private func copiar(_ entrada: EntradaPortapapeles, sinFormato: Bool) async {
        guard let caja else { return }
        var copia = CopiaPortapapeles(clase: entrada.clase, texto: entrada.texto, rutas: entrada.rutas)
        do {
            for pieza in entrada.piezas {
                let esTexto = pieza.tipo == UTType.utf8PlainText.identifier
                if sinFormato, !esTexto, entrada.clase != .imagen { continue }
                copia.datos[pieza.tipo] = try await caja.leerPieza(pieza.archivo)
            }
        } catch {
            return nota = TextosPortapapeles.t("copiado.nota.no-leido")
        }
        if let largo = copia.datos.removeValue(forKey: UTType.utf8PlainText.identifier) {
            copia = CopiaPortapapeles(clase: copia.clase, texto: String(decoding: largo, as: UTF8.self), datos: copia.datos)
        }
        if entrada.clase == .archivos {
            copia.rutas = entrada.rutas.filter(FileManager.default.fileExists(atPath:))
            guard !copia.rutas.isEmpty else { return nota = TextosPortapapeles.t("copiado.nota.sin-archivos") }
        }
        guard let cuenta = tabla.poner(copia) else { return nota = TextosPortapapeles.t("copiado.nota.no-copiado") }
        ultimaCuenta = cuenta
        if let lugar = entradas.firstIndex(where: { $0.id == entrada.id }) { await alPrincipio(lugar) }
        acciones.cerrar(ajustes.pegarDirecto && permisos.estado(.accesibilidad) == .concedido)
    }

    func fijar(_ id: UUID) {
        guard let lugar = entradas.firstIndex(where: { $0.id == id }) else { return }
        entradas[lugar].fijada.toggle()
        encolar { await $0.guardarIndice() }
    }

    func borrar(_ id: UUID) { encolar { await $0.quitar { $0.id == id } } }

    func pedirVaciar() {
        let sinFijar = entradas.count { !$0.fijada }
        guard sinFijar > 0 else { return }
        preguntar(PreguntaUtilidad(titulo: TextosPortapapeles.t("copiado.vaciar.titulo", sinFijar), texto: TextosPortapapeles.t("copiado.vaciar.texto"),
                                   boton: TextosPortapapeles.t("copiado.vaciar")) { [weak self] in
            self?.encolar { await $0.quitar { !$0.fijada } }
        })
    }

    /// No guardar más de esa app, y borrar lo que ya hubiera de ella.
    func excluir(_ app: String) {
        cambiarAjustes { if !$0.excluidas.contains(app) { $0.excluidas.append(app) } }
        encolar { await $0.quitar { $0.app == app && !$0.fijada } }
    }

    func pausar(_ si: Bool) {
        ajustesPerdidos = false
        cambiarAjustes { $0.pausado = si }
        // Lo copiado durante la pausa no se guarda después.
        ultimaCuenta = tabla.cuenta
        delanteDesdeLaVuelta = []
        ajustarReloj()
    }

    func cambiarAjustes(_ cambio: (inout AjustesPortapapeles) -> Void) {
        let pegaba = ajustes.pegarDirecto
        cambio(&ajustes)
        guardarAjustes()
        if ajustes.pegarDirecto, !pegaba, permisos.estado(.accesibilidad) != .concedido { permisos.pedir(.accesibilidad) }
        encolar { await $0.limpiarViejas() }
    }

    private var archivoAjustes: URL { carpeta.appendingPathComponent("ajustes.json") }

    private func guardarAjustes() {
        do {
            try CajaPortapapeles.prepararCarpeta(carpeta)
            try JSONEncoder().encode(ajustes).write(to: archivoAjustes, options: .atomic)
        } catch {
            nota = TextosPortapapeles.t("copiado.nota.no-guardado")
        }
    }

    // MARK: Teclado

    func tecla(_ tecla: TeclaUtilidad) -> Bool {
        guard situacion == .lista, !enAjustes else { return false }
        let visibles = Array(visibles.prefix(Self.aLaVista))
        let lugar = visibles.firstIndex { $0.id == elegida }
        switch tecla.clase {
        case .arriba:
            elegida = visibles.isEmpty ? nil : visibles[max(0, (lugar ?? 0) - 1)].id
        case .abajo:
            elegida = visibles.isEmpty ? nil : visibles[min(visibles.count - 1, lugar.map { $0 + 1 } ?? 0)].id
        case .retorno:
            if let lugar { usar(visibles[lugar], sinFormato: tecla.mayusculas) }
        // Con algo escrito, ⌘⌫ es del buscador: borra la búsqueda y no una copia.
        case .borrar where tecla.comando && busqueda.isEmpty:
            if let lugar { borrar(visibles[lugar].id) }
        case let .letra(letra) where tecla.comando && letra == "p":
            if let lugar { fijar(visibles[lugar].id) }
        case let .letra(letra) where tecla.comando:
            guard let numero = Int(letra), (1...9).contains(numero), numero <= visibles.count else { return false }
            usar(visibles[numero - 1], sinFormato: tecla.mayusculas)
        default:
            return false
        }
        return true
    }

    /// Las pruebas esperan aquí a que se guarde lo pendiente.
    func terminarPendiente() async { await cola?.value }
}

enum TextosPortapapeles: TextosDeUtilidad {
    static let tabla = "UtilidadPortapapeles"
}
