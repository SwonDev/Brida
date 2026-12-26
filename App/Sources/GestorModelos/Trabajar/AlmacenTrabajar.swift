//
//  AlmacenTrabajar.swift — las sesiones abiertas, que son de la app y no de una pantalla
//
//  Cambiar de sección, de tamaño de letra o cerrar la ventana desmonta las vistas. Las sesiones viven aquí con su terminal,
//  así que siguen trabajando y al volver se ve el mismo. Qué mira cada ventana está en `VentanaTrabajar`.
//

import Foundation
import GestorModelosCore
import Observation

/// Con qué se pide trabajar desde cualquier parte: el Inventario, la barra, la paleta, Atajos o un enlace.
struct PeticionTrabajar: Equatable {
    var modelo: String?
    var carpeta: URL?
    var encargo = ""
    /// Solo sirve para pedir que pregunte: quitarlo es cosa de la persona.
    var pregunta: Bool?
}

/// Quién hace la petición.
enum OrigenPeticion {
    /// Un botón de Brida, pulsado ahora.
    case brida
    /// Un enlace, Atajos, el Finder o el Asistente.
    case fuera
}

/// La pantalla que enseña una sesión. Un terminal solo puede estar en una.
struct PantallaTrabajar: Equatable {
    /// La vista concreta: al rehacerse la ventana conviven un momento la que entra y la que sale.
    let vista: UUID
    let ventana: UUID
    let nombre: String
}

@MainActor
@Observable
final class SesionTrabajar: Identifiable {
    enum AlTerminarlo { case abrirOtro, cerrarPestana }

    /// Si cerrar el programa ahora cortaría algo.
    enum Ocupacion {
        case nada, trabaja
        /// Se está abriendo o no cuenta qué hace.
        case noSeSabe
    }

    fileprivate(set) var datos: DatosSesion
    fileprivate(set) var vida = VidaPrograma.abriendo
    fileprivate(set) var programa = EstadoPrograma.sinSenal {
        didSet {
            if case .trabajando = programa { pedido = pedido ?? Date() } else { pedido = nil }
        }
    }
    /// Desde cuándo está con lo último que se le ha pedido.
    private var pedido: Date?
    fileprivate(set) var superficie: (any SuperficieTerminal)?
    /// Elegido con algo a medias: se cambia en cuanto acabe.
    fileprivate(set) var modeloPendiente: String?
    /// Ha terminado sin que nadie la mirara.
    fileprivate(set) var sinVer = false
    /// Lo que la persona dejó escrito y dicho al empezar, hasta que el programa se abre y lo recibe. Solo en memoria.
    fileprivate var escrito: DatosBorrador?
    /// El programa llegó a abrirse alguna vez: hay una conversación que seguir.
    fileprivate(set) var empezada = false
    /// Su programa sigue vivo de antes y Brida todavía no ha vuelto a él. Abrir otro sería tener dos con la misma conversación.
    fileprivate(set) var porEnganchar = false
    /// Su programa no contesta, o no se puede volver a él: solo queda terminarlo a la fuerza, y después esto.
    fileprivate(set) var alTerminarlo: AlTerminarlo?
    /// Al salir de Brida tenía algo a medias: si al volver ha terminado, nadie lo ha visto.
    fileprivate var quedoAMedias = false
    private(set) var pantalla: PantallaTrabajar?
    /// Lo que el programa quiere poner en el portapapeles, hasta que la persona diga que sí o que no.
    fileprivate(set) var porCopiar: String?
    /// Lo que quiere hacer con Brida y espera a la persona. Suele ser uno: cada conexión pide de uno en uno.
    fileprivate(set) var permisos: [PermisoDeBrida] = []
    /// La carpeta trae ajustes de OMP y no se usan, porque pregunta.
    fileprivate(set) var ajustesAparte = false
    @ObservationIgnored fileprivate var escucha: Task<Void, Never>?
    @ObservationIgnored fileprivate var apertura: Task<Void, Never>?

    nonisolated let id: UUID

    /// Está abierto y cuenta cómo va por sus avisos, y no en su terminal.
    fileprivate var seLeEscuchaAparte: Bool { datos.deCuenta && !datos.esDeTarea && vida == .abierto }

    var ocupacion: Ocupacion {
        switch vida {
        case .cerrado, .fallo: porEnganchar ? .noSeSabe : .nada
        case .abriendo, .cerrando: .noSeSabe
        case .abierto:
            switch programa {
            case _ where !permisos.isEmpty: .trabaja
            case .trabajando, .espera: .trabaja
            case .sinSenal: .noSeSabe
            case .libre, .terminado, .error: .nada
            }
        }
    }

    /// Lo que le falta para seguir depende del modelo, y no de la persona.
    var esperaRespuesta: Bool {
        guard vida == .abierto, permisos.isEmpty, case .trabajando = programa else { return false }
        return true
    }

    /// Cortarla ahora puede perder algo, así que se pregunta o se espera.
    var aMitad: Bool { ocupacion != .nada }

    /// Lo que escribió la persona no ha llegado a ningún programa.
    var sinEnviar: Bool { escrito?.encargo.contains { !$0.isWhitespace } ?? false }
    var encargo: String? { escrito?.encargo }

    /// Lo escrito, para volver a la pantalla de empezar: con el modelo de ahora, y sabiendo todavía si vino de fuera.
    fileprivate var borrador: DatosBorrador? {
        guard sinEnviar, var borrador = escrito else { return nil }
        borrador.modelo = datos.modelo
        return borrador
    }

    /// No se ha podido abrir y lo escrito sigue aquí: se puede volver a escribir en otra carpeta o con otro modelo.
    var sePuedeReescribir: Bool {
        guard case .fallo = vida else { return false }
        return sinEnviar && !porEnganchar
    }

    /// Tiene un programa, o lo va a tener enseguida.
    var viva: Bool { porEnganchar || [.abriendo, .abierto, .cerrando].contains(vida) }

    /// Hay una conversación y ningún programa con ella: se puede abrir donde estaba.
    var sePuedeSeguir: Bool { empezada && !porEnganchar }

    fileprivate init(_ datos: DatosSesion, escrito: DatosBorrador? = nil) {
        self.datos = datos
        self.escrito = escrito
        id = datos.id
    }

    func situacion(_ modelos: ModelosTrabajar) -> SituacionSesion {
        if vida == .abierto, let permiso = permisos.first {
            return .esperaEnBrida(PresentacionAsistente.tituloHerramienta(permiso.confirmacion.herramienta))
        }
        // De una que siguió viva sin que Brida recuerde su modelo solo se sabe lo que diga ella.
        return SituacionSesion(vida: vida, programa: programa, modelo: modelos.con(datos.modelo),
                               seSabe: modelos.lectura == .hecha && !datos.modelo.isEmpty, avance: modelos.avances[id], pedido: pedido)
    }

    func ensenar(en pantalla: PantallaTrabajar) {
        self.pantalla = pantalla
        sinVer = false
    }

    #if !BRIDA_SIN_CAPTURAS
    /// Para fotografiarla sin una carpeta de verdad.
    func simular(ajustesAparte: Bool) { self.ajustesAparte = ajustesAparte }
    #endif

    /// Ha contestado a lo de copiar.
    func copiaDecidida() { porCopiar = nil }

    /// Solo la suelta quien la tiene.
    func soltar(vista: UUID) {
        if pantalla?.vista == vista { pantalla = nil }
    }
}

/// Lo que se cuenta fuera de la app de una sesión.
enum AvisoDeTrabajo: Equatable, Sendable {
    /// Pide permiso, pregunta algo, necesita una cuenta o se ha parado por un fallo.
    case espera(UUID)
    case termina(UUID)
    /// Lo que se avisó ya está visto o ha dejado de pasar.
    case yaNo(UUID)
    /// Lo de las tareas, todas juntas. Nil: ya no hay ninguna que espere.
    case tareas(AvisoTareas?)
}

/// Quien lleva las tareas. Sus sesiones están aquí como las demás, pero cuándo se abren y con qué modelo lo decide la cola.
@MainActor
protocol TareasDeTrabajar: AnyObject {
    /// Los datos de su sesión, o nil si no es ninguna tarea.
    func datosDeTarea(_ id: UUID) async throws -> DatosSesion?
    /// Su programa ha dicho algo nuevo, se ha abierto o ya no está.
    func haCambiado()
    func seguirTarea(_ id: UUID) async
    func cambiarModelo(deTarea id: UUID, a modelo: String) async
    /// Las que no siguen sin la persona, la que más lleva delante.
    var esperan: [UUID] { get }
    /// Hay alguna sin acabar sobre esa carpeta.
    func hayAlguna(en carpeta: String) -> Bool
    /// Todas las que hay sin acabar.
    var enMarcha: Int { get }
    /// Alguna sin acabar, o acabada que aún se puede deshacer, recuperar o devolver a la lista.
    var hayQueEnsenar: Bool { get }
    func seCierra(ventana: UUID)
}

/// Algo que se puede enseñar en Trabajar: cada pestaña es uno.
enum DestinoTrabajar: Hashable {
    case conjunto
    case tarea(UUID)
    case sesion(UUID)
    case borrador(UUID)
}

@MainActor
@Observable
final class AlmacenTrabajar {
    private(set) var sesiones: [SesionTrabajar] = []
    private(set) var anteriores: [DatosSesion]
    /// Lo que mira cada ventana de Brida abierta, de la más antigua a la más nueva. Nunca queda vacía: sin ninguna abierta, guarda lo
    /// escrito para la próxima.
    @ObservationIgnored private var ventanas: [(escena: UUID?, ventana: VentanaTrabajar)]
    /// Ya se sabe qué programas siguieron vivos. Antes, ofrecer «Seguir con» uno de ellos sería abrirlo dos veces.
    private var recuperadas: Bool

    let carpetas: CarpetasTrabajar
    /// Cuenta fuera de la app lo que pasa en una sesión que no se está mirando.
    @ObservationIgnored var avisar: (AvisoDeTrabajo) -> Void = { _ in }
    /// Si la persona tiene Brida delante.
    @ObservationIgnored var enPrimerPlano: () -> Bool = { true }
    @ObservationIgnored var tareas: (any TareasDeTrabajar)?
    private let motor: any MotorTerminal
    private let memoria: MemoriaTrabajar
    /// Pone en marcha lo que necesita el programa y dice con qué orden se abre.
    private let preparar: (DatosSesion, String?) async throws -> OrdenTerminal
    /// Los que se están cerrando: hasta que acaben, su conversación no se puede volver a abrir.
    @ObservationIgnored private var cierres: [UUID: Task<Void, Never>] = [:]
    /// No se pudo acabar con su programa y ya se había vuelto a abrir su pestaña.
    @ObservationIgnored private var sueltas: Set<UUID> = []
    /// La ventana que tuvo delante la persona por última vez.
    @ObservationIgnored private var activa: UUID?
    /// No se pudo saber si son de una tarea. Abrir una como si no lo fuera sería sacarla de su recinto.
    @ObservationIgnored private var porAclarar: Set<UUID> = []
    /// No se pudo saber si su programa siguió vivo: se mira antes de abrirlas.
    @ObservationIgnored private var dudosas: Set<UUID> = []

    init(motor: any MotorTerminal, defaults: UserDefaults, carpetas: CarpetasTrabajar = CarpetasTrabajar(),
         preparar: @escaping (DatosSesion, String?) async throws -> OrdenTerminal) {
        self.motor = motor
        self.carpetas = carpetas
        self.preparar = preparar
        memoria = MemoriaTrabajar(defaults: defaults)
        ventanas = [(nil, Self.deBrida(memoria.borradores().map(BorradorTrabajar.init)))]
        anteriores = memoria.sesiones()
        recuperadas = !motor.sobreviveAlSalir
    }

    func sesion(_ id: UUID?) -> SesionTrabajar? { sesiones.first { $0.id == id } }

    /// La que mira esa ventana, si sigue abierta.
    func sesion(de ventana: VentanaTrabajar) -> SesionTrabajar? { sesion(ventana.sesion) }

    // MARK: Las ventanas de Brida

    /// A la que llega lo que no dice a cuál va: la última que tuvo delante la persona.
    var principal: VentanaTrabajar { (ventanas.first { $0.escena != nil && $0.escena == activa } ?? ventanas[0]).ventana }

    /// La apunta aunque aún no haya enseñado Trabajar: si no, lo que se pida desde ella iría a otra.
    func activar(_ escena: UUID, aparte: Bool = false) {
        activa = escena
        _ = ventana(de: escena, aparte: aparte)
    }

    /// La de una ventana de Brida, siempre la misma mientras esté abierta. `aparte`: una que solo enseña Trabajar.
    func ventana(de escena: UUID, aparte: Bool = false) -> VentanaTrabajar {
        if let suya = ventanas.first(where: { $0.escena == escena }) { return suya.ventana }
        // La que espera es la de Brida, con lo que quedó escrito.
        if !aparte, let libre = ventanas.firstIndex(where: { $0.escena == nil }) {
            ventanas[libre].escena = escena
            return ventanas[libre].ventana
        }
        let nombres = Set(ventanas.map(\.ventana.nombre))
        var numero = 2
        var nombre: String { TextosZona02c.t("trabajar.ventana.otra", String(numero)) }
        while nombres.contains(nombre) { numero += 1 }
        let nueva = VentanaTrabajar(nombre: nombre, aparte: aparte)
        ventanas.append((escena, nueva))
        return nueva
    }

    /// Se ha cerrado. Lo que tenía escrito pasa a otra o, si era la única, espera a la próxima.
    func cerrarVentana(de escena: UUID) {
        guard let posicion = ventanas.firstIndex(where: { $0.escena == escena }) else { return }
        let cerrada = ventanas.remove(at: posicion).ventana
        tareas?.seCierra(ventana: cerrada.id)
        guard ventanas.isEmpty else { return principal.acoger(cerrada.borradores.filter(\.escrito)) }
        // La que espera es la de Brida, también si la última en cerrarse solo enseñaba Trabajar.
        ventanas = [(nil, cerrada.aparte ? Self.deBrida(cerrada.borradores) : cerrada)]
    }

    private static func deBrida(_ borradores: [BorradorTrabajar]) -> VentanaTrabajar {
        VentanaTrabajar(nombre: TextosZona02c.t("trabajar.ventana.principal"), borradores: borradores)
    }

    /// Los programas siguen sin Brida: se apunta cuáles estaban a medias, para señalar al volver los que hayan terminado.
    func alSalir() {
        guardarBorradores()
        memoria.guardar(aMedias: sesiones.filter(\.aMitad).map(\.id))
    }

    /// Lo escrito sin empezar, y lo que se quiso empezar y no llegó a ningún programa, siguen ahí al volver a abrir Brida.
    func guardarBorradores() {
        memoria.guardar(borradores: ventanas.flatMap(\.ventana.borradores).filter(\.escrito).map(\.datos) + sesiones.compactMap(\.borrador))
    }

    // MARK: Empezar

    func carpeta(de borrador: BorradorTrabajar) -> URL { borrador.carpeta ?? carpetas.propia }
    func pregunta(de borrador: BorradorTrabajar) -> Bool {
        borrador.pregunta ?? (borrador.deFuera || memoria.pregunta(en: carpeta(de: borrador)))
    }

    /// Las carpetas de las últimas sesiones, sin repetir ni la de Brida.
    var carpetasRecientes: [String] {
        var vistas: Set<String> = [carpetas.propia.path]
        return anteriores.map(\.carpeta).filter { vistas.insert($0).inserted }
    }

    /// Las que ya no tienen programa.
    var paraSeguir: [DatosSesion] {
        guard recuperadas else { return [] }
        let abiertas = Set(sesiones.map(\.id))
        return anteriores.filter { !abiertas.contains($0.id) }
    }

    /// Abre una sesión con lo que hay escrito en la ventana y la enseña. Nil si la carpeta no vale: el texto se queda.
    @discardableResult
    func empezar(modelo: String, en ventana: VentanaTrabajar? = nil) async -> SesionTrabajar? {
        let ventana = ventana ?? principal
        return await empezar(ventana.borrador, modelo: modelo, en: ventana)
    }

    @discardableResult
    private func empezar(_ borrador: BorradorTrabajar, modelo: String, en ventana: VentanaTrabajar) async -> SesionTrabajar? {
        borrador.empiezaEnCuantoPueda = false
        let carpeta = carpeta(de: borrador), seMira = ventana.enBlanco && ventana.borrador === borrador
        guard carpetas.problema(carpeta) == nil else { return nil }
        let datos = DatosSesion(carpeta: carpeta, modelo: modelo, programa: borrador.programa ?? .omp, pregunta: pregunta(de: borrador),
                                numero: memoria.numero(en: carpeta, abiertas: sesiones.map(\.datos)))
        // Solo se recuerda lo que ha dicho la persona, no lo que toca por venir de fuera.
        if let dicho = borrador.pregunta { memoria.recordar(pregunta: dicho, en: datos.carpeta) }
        let sesion = SesionTrabajar(datos, escrito: borrador.datos)
        borrador.gastar(modelo: modelo)
        sesiones.append(sesion)
        if seMira { ventana.mirar(sesion.id) } else { ventana.descartar(borrador: borrador.id) }
        guardarBorradores()
        await abrir(sesion)
        return sesion
    }

    /// Retoma una conversación de antes, o enseña la que ya está abierta.
    func seguir(_ datos: DatosSesion, en ventana: VentanaTrabajar? = nil) async {
        let ventana = ventana ?? principal
        ventana.mirar(datos.id)
        if let abierta = sesion(datos.id) {
            if ![.abriendo, .abierto, .cerrando].contains(abierta.vida) { await volverAAbrir(abierta) }
            return
        }
        // Si desde entonces se volvió a pedir que pregunte en esa carpeta, pregunta.
        var datos = datos
        if !datos.pregunta, memoria.pregunta(en: URL(filePath: datos.carpeta, directoryHint: .isDirectory)) {
            datos.pregunta = true
            datos.porReabrir = true
        }
        let sesion = SesionTrabajar(datos)
        sesion.empezada = true
        sesiones.append(sesion)
        await abrir(sesion)
    }

    /// Desde un aviso o un enlace. Puede llegar antes de saber qué programas siguieron vivos.
    func ensenar(_ id: UUID) async {
        await recuperar()
        do {
            if try await tareas?.datosDeTarea(id) != nil { return principal.mirar(tarea: id) }
        } catch {
            // Sin poder leer las tareas no se sabe si es una: se mira entre las sesiones.
        }
        guard let datos = sesion(id)?.datos ?? anteriores.first(where: { $0.id == id }) else { return }
        await seguir(datos)
    }

    /// Al arrancar Brida: los programas que siguieron trabajando vuelven con su pestaña y en el estado en que estén.
    func recuperar() async {
        guard !recuperadas else { return }
        let vivas: [SesionViva]
        do {
            vivas = try await motor.vivas()
        } catch {
            vivas = []
            dudosas = Set(anteriores.map(\.id))
        }
        let aMedias = Set(memoria.aMedias())
        var enganches: [Task<Void, Never>] = []
        for viva in vivas {
            let datos = await datos(de: viva)
            guard sesion(viva.id) == nil else { continue }
            let sesion = SesionTrabajar(datos)
            sesion.empezada = true
            sesion.porEnganchar = true
            sesion.quedoAMedias = aMedias.contains(viva.id)
            sesiones.append(sesion)
            enganches.append(lanzar(sesion))
        }
        recuperadas = true
        for enganche in enganches { await enganche.value }
    }

    private func datos(de viva: SesionViva) async -> DatosSesion {
        let recordada = anteriores.first { $0.id == viva.id }
        do {
            guard let suyos = try await tareas?.datosDeTarea(viva.id) else { return recordada ?? desconocida(viva) }
            if recordada != nil { olvidar(viva.id) }
            return suyos
        } catch {
            if let recordada { return recordada }
            // Puede ser una: se vuelve a mirar antes de abrir nada, y hasta saberlo no se recuerda como si no lo fuera.
            porAclarar.insert(viva.id)
            return desconocida(viva)
        }
    }

    /// Una que Brida no recuerda, por ejemplo tras borrar sus preferencias. No se inventa qué modelo ni qué carpeta tiene, y no se
    /// da por hecho que pregunte antes de cambiar algo.
    private func desconocida(_ viva: SesionViva) -> DatosSesion {
        let carpeta = viva.carpeta ?? carpetas.propia
        var datos = DatosSesion(id: viva.id, carpeta: carpeta, modelo: "", pregunta: false,
                                numero: memoria.numero(en: carpeta, abiertas: sesiones.map(\.datos)))
        if viva.carpeta == nil { datos.nombre = TextosZona02c.t("trabajar.sesion-recuperada") }
        return datos
    }

    // MARK: Abrir y cerrar

    /// Sigue siendo esta misma, no otra pestaña con la misma conversación.
    private func esta(_ sesion: SesionTrabajar) -> Bool { sesiones.contains { $0 === sesion } }

    /// Cierra el programa que tuviera y lo abre otra vez en el mismo punto. Si sigue vivo de antes, vuelve a él.
    private func abrir(_ sesion: SesionTrabajar) async { await lanzar(sesion).value }

    private func lanzar(_ sesion: SesionTrabajar) -> Task<Void, Never> {
        sesion.escucha?.cancel()
        // Lo que haya que esperar se apunta ya: dentro de la tarea podría ser el cierre de esta misma pestaña, que la espera a ella.
        let apertura = sesion.apertura, cierre = cierres[sesion.id]
        sesion.vida = .abriendo
        sesion.programa = .sinSenal
        sesion.alTerminarlo = nil
        // Se cerró antes de poder cambiar. Si sigue vivo, trabaja con el de antes y el cambio espera.
        if !sesion.porEnganchar, let modelo = sesion.modeloPendiente {
            sesion.datos.modelo = modelo
            sesion.modeloPendiente = nil
        }
        let tarea = Task { [self] in
            await apertura?.value
            await cierre?.value
            if sueltas.remove(sesion.id) != nil { sesion.porEnganchar = true }
            if dudosas.remove(sesion.id) != nil, await sigueViva(sesion.id) { sesion.porEnganchar = true }
            let anterior = sesion.superficie
            sesion.superficie = nil
            sesion.vida = .abriendo
            if let anterior, await !acaba(anterior) { return sigueVivo(sesion) }
            await poner(sesion)
        }
        sesion.apertura = tarea
        return tarea
    }

    /// Cierra el programa y dice si ya no está. Cerrar la pestaña cancela la apertura, pero un cierre empezado tiene que acabar: si no,
    /// quedarían dos programas a la vez.
    private func acaba(_ superficie: any SuperficieTerminal) async -> Bool {
        await Task {
            do {
                try await superficie.cerrar()
                return true
            } catch {
                return false
            }
        }.value
    }

    private func conseguir(_ sesion: SesionTrabajar) async throws -> any SuperficieTerminal {
        guard esta(sesion) else { throw CancellationError() }
        sesion.ajustesAparte = sesion.datos.pregunta && !sesion.datos.deCuenta
            && carpetas.traeAjustesDeOmp(URL(filePath: sesion.datos.carpeta, directoryHint: .isDirectory))
        if sesion.porEnganchar {
            guard sesion.datos.porReabrir == true else { return try await enganchar(sesion) }
            try await terminar(sesion)
        }
        if porAclarar.contains(sesion.id) {
            if let suyos = try await tareas?.datosDeTarea(sesion.id) { sesion.datos = suyos }
            porAclarar.remove(sesion.id)
        }
        let carpeta = URL(filePath: sesion.datos.carpeta, directoryHint: .isDirectory)
        if let problema = await carpetas.problemaAlAbrir(carpeta) { throw FalloAbrir(errorDescription: problema.texto) }
        let orden = try await preparar(sesion.datos, sesion.encargo)
        guard esta(sesion) else { throw CancellationError() }
        return try await motor.abrir(orden)
    }

    private func enganchar(_ sesion: SesionTrabajar) async throws -> any SuperficieTerminal {
        do {
            let superficie = try await motor.enganchar(sesion.id)
            sesion.porEnganchar = false
            return superficie
        } catch {
            // Si acabó mientras tanto, ya se puede abrir otra vez.
            sesion.porEnganchar = await sigueViva(sesion.id)
            throw error
        }
    }

    /// Si no se puede saber, se da por viva: es lo que no abre dos.
    private func sigueViva(_ id: UUID) async -> Bool {
        do {
            return try await motor.vivas().contains { $0.id == id }
        } catch {
            return true
        }
    }

    private func terminar(_ sesion: SesionTrabajar) async throws {
        try await Task { [motor] in try await motor.terminar(sesion.id, aLaFuerza: false) }.value
        sesion.porEnganchar = false
    }

    private struct FalloAbrir: LocalizedError { let errorDescription: String? }

    private func poner(_ sesion: SesionTrabajar) async {
        let (modelo, pregunta) = (sesion.datos.modelo, sesion.datos.pregunta)
        do {
            let superficie = try await conseguir(sesion)
            // Se cerró la pestaña mientras tanto.
            guard esta(sesion) else {
                // Quien la cierra espera a esta apertura, y verá que sigue vivo.
                if await !acaba(superficie) { sesion.porEnganchar = true }
                return
            }
            // Si se han cambiado mientras se abría, este ya no vale.
            if (modelo, pregunta) == (sesion.datos.modelo, sesion.datos.pregunta) { sesion.datos.porReabrir = nil }
            sesion.superficie = superficie
            sesion.vida = .abierto
            sesion.empezada = true
            sesion.escrito = nil
            recordar(sesion)
            guardarBorradores()
            if sesion.datos.esDeTarea { tareas?.haCambiado() } else { escucharCuentas() }
            sesion.escucha = Task { [weak self, weak sesion] in
                for await evento in superficie.eventos {
                    guard !Task.isCancelled, let self, let sesion else { return }
                    recibir(evento, en: sesion)
                }
            }
        } catch {
            if error is ProgramaSigueVivo {
                sigueVivo(sesion)
            } else if esta(sesion) {
                sesion.vida = .fallo(ErrorLegible.causa(error))
            }
            if esta(sesion), sesion.datos.esDeTarea { tareas?.haCambiado() }
        }
    }

    /// El de antes no contesta. Volver a él no vale: su permiso puede no ser el que se enseña.
    private func sigueVivo(_ sesion: SesionTrabajar) {
        (sesion.porEnganchar, sesion.datos.porReabrir, sesion.alTerminarlo) = (true, true, .abrirOtro)
        if esta(sesion) { sesion.vida = .fallo(ErrorLegible.causa(ProgramaSigueVivo())) }
    }

    /// Las tareas se guardan aparte: «Seguir con» no las ofrece, porque abrirlas depende de la cola.
    private func recordar(_ sesion: SesionTrabajar) {
        guard !sesion.datos.esDeTarea, !porAclarar.contains(sesion.id) else { return }
        sesion.datos.usada = .now
        memoria.guardar(sesion.datos, abiertas: Set(sesiones.map(\.id)))
        anteriores = memoria.sesiones()
    }

    private func recibir(_ evento: EventoTerminal, en sesion: SesionTrabajar) {
        defer { if sesion.datos.esDeTarea { tareas?.haCambiado() } else { empezarLosQueEsperan() } }
        switch evento {
        case let .estado(_, situacion, frase, novedad):
            sesion.programa = EstadoPrograma(situacion, frase: frase)
            if novedad {
                contar(sesion)
            } else if sesion.quedoAMedias, case .terminado = sesion.programa {
                sesion.sinVer = sesion.pantalla == nil
            }
            sesion.quedoAMedias = false
            // Aparte: cambiar de modelo deja de escuchar a este programa, que es quien nos ha avisado.
            if let modelo = sesion.modeloPendiente, !sesion.aMitad { Task { await cambiarModelo(sesion.id, a: modelo) } }
        case let .cerrado(codigo):
            sesion.vida = codigo == 0 ? .cerrado : .fallo(TextosZona02c.t("trabajar.fallo.salida", String(codigo)))
            if codigo != 0, !sesion.datos.esDeTarea { avisarSiNoSeMira(.espera(sesion.id), sesion) }
        case .sinEstado: sesion.programa = .sinSenal
        case let .quiereCopiar(texto):
            // De uno en uno, y nada que no se pueda leer antes de decir que sí.
            if sesion.porCopiar == nil, !texto.isEmpty, texto.count <= Self.maximoPorCopiar { sesion.porCopiar = texto }
        case let .cortado(motivo, paraSiempre):
            sesion.superficie = nil
            sesion.porEnganchar = true
            if paraSiempre { sesion.alTerminarlo = .abrirOtro }
            sesion.vida = .fallo(motivo)
        }
    }

    // MARK: Los que usan la cuenta de la persona

    /// Lee lo que cuentan por sus avisos. Las pruebas ponen otro.
    @ObservationIgnored var leerSenales: ([UUID]) async throws -> [UUID: SenalesDeCuenta.Senal] = { _ in [:] }
    @ObservationIgnored var cadaCuantoSenales = Duration.seconds(2)
    @ObservationIgnored private var oyente: Task<Void, Never>?

    /// No lo dicen en su terminal, como OMP: mientras haya uno abierto fuera de las tareas, se mira lo que han avisado.
    private func escucharCuentas() {
        guard oyente == nil, sesiones.contains(where: { $0.seLeEscuchaAparte }) else { return }
        oyente = Task { [weak self] in
            while let self, !Task.isCancelled {
                let suyas = sesiones.filter(\.seLeEscuchaAparte)
                if suyas.isEmpty { break }
                do {
                    let dichas = try await leerSenales(suyas.map(\.id))
                    for sesion in suyas where sesion.seLeEscuchaAparte { apuntar(dichas[sesion.id], en: sesion) }
                } catch {
                    // Se sabrá en la vuelta siguiente. Mientras, vale lo último que dijo.
                }
                do { try await Task.sleep(for: cadaCuantoSenales) } catch { break }
            }
            self?.oyente = nil
        }
    }

    private func apuntar(_ senal: SenalesDeCuenta.Senal?, en sesion: SesionTrabajar) {
        let programa = EstadoPrograma(senal)
        guard programa != sesion.programa else { return }
        // Al volver a abrir Brida, lo primero que se lee es lo que ya decía.
        let novedad = sesion.programa != .sinSenal
        sesion.programa = programa
        if novedad {
            contar(sesion)
        } else if sesion.quedoAMedias, case .terminado = programa {
            sesion.sinVer = sesion.pantalla == nil
        }
        sesion.quedoAMedias = false
        empezarLosQueEsperan()
    }

    private static let maximoPorCopiar = 200_000
    /// Lo que se espera a que un programa acabe antes de decir que aún no lo ha hecho.
    private static let cierreNormal = Duration.seconds(1)

    /// Una sesión quiere hacer algo con Brida que decide la persona. Vuelve cuando ha decidido o ya no hace falta.
    func pedirPermiso(a id: UUID, _ confirmacion: ConfirmacionPendienteAsistente,
                      firmar: @escaping @MainActor (Bool) async throws -> Void) async -> DecisionDePermiso {
        let permiso = PermisoDeBrida(confirmacion, firmar: firmar)
        // Recién abierta Brida, un agente que siguió trabajando puede pedir antes de que vuelva su pestaña.
        if sesion(id) == nil { await recuperar() }
        guard let sesion = sesion(id), !Task.isCancelled else {
            // Nadie la tiene delante, o ya no hace falta. Se retira del servidor: ocuparía el sitio de lo siguiente que pida.
            await permiso.decidir(false)
            return .imposible
        }
        sesion.permisos.append(permiso)
        avisarSiNoSeMira(.espera(id), sesion)
        let decision = await permiso.espera()
        sesion.permisos.removeAll { $0 === permiso }
        avisar(.yaNo(id))
        return decision
    }

    /// Acaba de cambiar: si nadie la mira, se marca y se avisa; si se vuelve a poner a trabajar, el aviso de antes ya no vale.
    private func contar(_ sesion: SesionTrabajar) {
        // De una tarea, cada turno no dice nada: avisa ella cuando cambia de fase.
        guard !sesion.datos.esDeTarea else { return }
        switch sesion.programa {
        case .terminado:
            sesion.sinVer = sesion.pantalla == nil
            avisarSiNoSeMira(.termina(sesion.id), sesion)
        // Parado por un error tampoco sigue sin la persona.
        case .espera, .error: avisarSiNoSeMira(.espera(sesion.id), sesion)
        case .trabajando: avisar(.yaNo(sesion.id))
        case .sinSenal, .libre: break
        }
    }

    private func avisarSiNoSeMira(_ aviso: AvisoDeTrabajo, _ sesion: SesionTrabajar) {
        if sesion.pantalla == nil || !enPrimerPlano() { avisar(aviso) }
    }

    /// La persona vuelve a Brida: lo que tiene delante ya lo está viendo.
    func alVolver() {
        for sesion in sesiones where sesion.pantalla != nil { avisar(.yaNo(sesion.id)) }
    }

    /// Cierra el programa y quita la pestaña. La conversación queda en «Seguir con». Si el programa no contesta, la pestaña vuelve y lo
    /// dice: puede seguir cambiando archivos. La de una tarea solo deja de verse: pararla se pide aparte.
    func cerrar(_ id: UUID, en ventana: VentanaTrabajar? = nil) async {
        if sesion(id)?.datos.esDeTarea == true { return (ventana ?? principal).dejar(tarea: id) }
        await quitar(id, en: ventana)
        empezarLosQueEsperan()
    }

    private func quitar(_ id: UUID, en ventana: VentanaTrabajar?) async {
        let ventana = ventana ?? principal
        guard let posicion = sesiones.firstIndex(where: { $0.id == id }), sesiones[posicion].vida != .cerrando else { return }
        let sesion = sesiones.remove(at: posicion)
        avisar(.yaNo(id))
        defer { guardarBorradores() }
        let laMiraba = ventana.sesion == id
        if laMiraba {
            let vecina = sesiones[posicion...].first { !$0.datos.esDeTarea } ?? sesiones[..<posicion].last { !$0.datos.esDeTarea }
            ventana.mirar(vecina?.id)
        }
        // La última que se cierra es la primera que se ofrece.
        if sesion.empezada { recordar(sesion) }
        sesion.escucha?.cancel()
        sesion.apertura?.cancel()
        // Si tarda, se ve: hasta que acabe puede seguir trabajando, y no se puede ofrecer en «Seguir con».
        let tarda = Task {
            do { try await Task.sleep(for: Self.cierreNormal) } catch { return }
            guard self.sesion(id) == nil else { return }
            sesion.vida = .cerrando
            sesiones.insert(sesion, at: min(posicion, sesiones.count))
        }
        let cierre = Task {
            await sesion.apertura?.value
            let acabado = await seHaIdo(sesion)
            tarda.cancel()
            if acabado { return sesiones.removeAll { $0 === sesion } }
            devolver(sesion, a: posicion)
            // Sigue donde la dejó al cerrarla: se le enseña qué ha pasado. Si ya está con otra cosa, no se le quita.
            if laMiraba, ventana.sesion == nil, !ventana.borrador.escrito { ventana.mirar(id) }
        }
        cierres[id] = cierre
        await cierre.value
        if cierres[id] == cierre { cierres[id] = nil }
    }

    /// Acaba con el programa que tenga, lo esté enseñando o no.
    private func seHaIdo(_ sesion: SesionTrabajar) async -> Bool {
        if let superficie = sesion.superficie {
            sesion.porEnganchar = await !acaba(superficie)
            return !sesion.porEnganchar
        }
        guard sesion.porEnganchar else { return true }
        do {
            try await terminar(sesion)
            return true
        } catch {
            return false
        }
    }

    /// No se ha podido cerrar: vuelve a su sitio, y si nadie la está mirando se avisa.
    private func devolver(_ sesion: SesionTrabajar, a posicion: Int) {
        if !esta(sesion) {
            // Se ha vuelto a abrir desde «Seguir con» mientras se cerraba: esa será la que se encuentre con él.
            guard self.sesion(sesion.id) == nil else { return _ = sueltas.insert(sesion.id) }
            sesiones.insert(sesion, at: min(posicion, sesiones.count))
        }
        sesion.superficie = nil
        sesion.alTerminarlo = .cerrarPestana
        sesion.vida = .fallo(TextosZona02c.t("trabajar.fallo.sin-cerrar"))
        avisarSiNoSeMira(.espera(sesion.id), sesion)
    }

    /// Mata el programa que no contesta, con lo que tuviera en marcha, y después abre otro en el mismo punto o quita la pestaña.
    func terminarALaFuerza(_ id: UUID, cerrando: Bool = false, en ventana: VentanaTrabajar? = nil) async {
        guard let sesion = sesion(id), let despues = sesion.alTerminarlo, sesion.vida != .abriendo else { return }
        sesion.vida = .abriendo
        let anterior = sesion.apertura
        let tarea = Task { [self] in
            await anterior?.value
            do {
                try await motor.terminar(id, aLaFuerza: true)
                (sesion.porEnganchar, sesion.alTerminarlo) = (false, nil)
            } catch {
                sesion.vida = .fallo(ErrorLegible.causa(error))
            }
        }
        sesion.apertura = tarea
        await tarea.value
        guard sesion.alTerminarlo == nil, esta(sesion) else { return }
        guard cerrando || despues == .cerrarPestana else { return await volverAAbrir(sesion) }
        guard sesion.datos.esDeTarea else { return await cerrar(id, en: ventana) }
        await quitar(id, en: ventana)
        tareas?.haCambiado()
    }

    // MARK: Con una abierta

    /// Pasa a la siguiente o a la anterior, dando la vuelta.
    func mover(_ paso: Int, en ventana: VentanaTrabajar) {
        let todos = destinos(en: ventana).filter { if case .borrador = $0 { false } else { true } }
        guard !todos.isEmpty else { return }
        let actual = todos.firstIndex(of: destino(de: ventana)) ?? (paso > 0 ? -1 : todos.count)
        mirar(todos[(actual + paso + todos.count) % todos.count], en: ventana)
    }

    /// Las pestañas de una ventana, en su orden: las tareas, las que se han abierto, las sesiones y lo escrito sin empezar.
    func destinos(en ventana: VentanaTrabajar) -> [DestinoTrabajar] {
        (tareas?.hayQueEnsenar == true || ventana.tareas != nil || !ventana.tareasAbiertas.isEmpty ? [.conjunto] : [])
            + ventana.tareasAbiertas.map { .tarea($0) }
            + sesiones.filter { !$0.datos.esDeTarea }.map { .sesion($0.id) }
            + ventana.enPestana.map { .borrador($0.id) }
    }

    func destino(de ventana: VentanaTrabajar) -> DestinoTrabajar {
        switch ventana.tareas {
        case .conjunto: .conjunto
        case .una(let id): .tarea(id)
        case nil: sesion(de: ventana).map { .sesion($0.id) } ?? .borrador(ventana.borrador.id)
        }
    }

    func mirar(_ destino: DestinoTrabajar, en ventana: VentanaTrabajar) {
        switch destino {
        case .conjunto: ventana.mirarTareas()
        case .tarea(let id): ventana.mirar(tarea: id)
        case .sesion(let id): ventana.mirar(id)
        case .borrador(let id): ventana.mirar(borrador: id)
        }
    }

    /// Las que piden que la persona vaya: esperan algo de ella o han acabado sin que nadie las mirara. Cuentan en el icono y en
    /// los avisos.
    func reclaman(_ modelos: ModelosTrabajar) -> [SesionTrabajar] {
        sesiones.filter { !$0.datos.esDeTarea && ($0.sinVer || $0.situacion(modelos).necesitaALaPersona) }
    }

    /// La persona tiene delante esa tarea, o el conjunto, que la enseña.
    func seMira(tarea id: UUID) -> Bool {
        enPrimerPlano() && ventanas.contains { $0.ventana.seVe && ($0.ventana.tareas == .conjunto || $0.ventana.tareas == .una(id)) }
    }

    /// Sesiones y tareas a la vez, tengan o no pestaña.
    func esperan(_ modelos: ModelosTrabajar) -> [UUID] { (tareas?.esperan ?? []) + reclaman(modelos).map(\.id) }

    /// No hay nada que contar: ni sesiones ni tareas sin acabar.
    var sinNada: Bool { sesiones.isEmpty && (tareas?.enMarcha ?? 0) == 0 }

    // MARK: Varias cosas en la misma carpeta

    /// La sesión que está cambiando esa carpeta ahora, si hay alguna. Una tarea no: trabaja en su copia.
    func ocupante(de carpeta: URL) -> SesionTrabajar? {
        let ruta = carpeta.standardizedFileURL.path
        return sesiones.first { sesion in
            guard !sesion.datos.esDeTarea, sesion.aMitad, sesion.viva else { return false }
            let suya = sesion.datos.carpeta
            return suya == ruta || suya.hasPrefix(ruta + "/") || ruta.hasPrefix(suya + "/")
        }
    }

    /// Si lo escrito va a hacerse en una copia. Sin decirlo, donde ya hay tareas también. Lo que llega de fuera, solo si la persona
    /// lo elige: una tarea trabaja sin pedir permiso.
    func enCopia(_ borrador: BorradorTrabajar) -> Bool {
        guard tareas != nil else { return false }
        return borrador.enCopia ?? (!borrador.deFuera && tareas?.hayAlguna(en: carpeta(de: borrador).standardizedFileURL.path) == true)
    }

    /// Los que esperaban a que su carpeta quedara libre. Empiezan sin cambiar lo que mira la persona.
    private func empezarLosQueEsperan() {
        for (_, ventana) in ventanas {
            for borrador in ventana.borradores where borrador.esperaLaCarpeta {
                guard let modelo = borrador.modelo, ocupante(de: carpeta(de: borrador)) == nil else { continue }
                borrador.esperaLaCarpeta = false
                Task { await empezar(borrador, modelo: modelo, en: ventana) }
            }
        }
    }

    /// Cambia de modelo sin perder la conversación: el programa se vuelve a abrir en el mismo punto. Si está a mitad de algo, al
    /// acabar, salvo que la persona haya aceptado cortarlo.
    func cambiarModelo(_ id: UUID, a modelo: String, aunqueCorte: Bool = false) async {
        guard let sesion = sesion(id) else { return }
        sesion.modeloPendiente = nil
        guard sesion.datos.modelo != modelo, !sesion.datos.deCuenta || sesion.datos.esDeTarea else { return }
        if sesion.aMitad, !aunqueCorte {
            sesion.modeloPendiente = modelo
            return
        }
        if sesion.datos.esDeTarea {
            await tareas?.cambiarModelo(deTarea: id, a: modelo)
            return
        }
        sesion.datos.modelo = modelo
        sesion.datos.porReabrir = true
        if sesion.empezada { recordar(sesion) }
        await abrir(sesion)
    }

    /// Pasa a preguntar, o deja de hacerlo, y lo recuerda para esa carpeta. Una tarea no pregunta: su copia no es la carpeta.
    func cambiarPregunta(_ id: UUID, a pregunta: Bool, aunqueCorte: Bool = false) async {
        guard let sesion = sesion(id), !sesion.datos.esDeTarea, sesion.datos.pregunta != pregunta,
              !sesion.aMitad || aunqueCorte else { return }
        sesion.datos.pregunta = pregunta
        sesion.escrito?.pregunta = pregunta
        memoria.recordar(pregunta: pregunta, en: sesion.datos.carpeta)
        sesion.datos.porReabrir = true
        if sesion.empezada { recordar(sesion) }
        await abrir(sesion)
    }

    func reabrir(_ id: UUID) async {
        guard let sesion = sesion(id), ![.abriendo, .cerrando].contains(sesion.vida) else { return }
        await volverAAbrir(sesion)
    }

    // MARK: Las de las tareas

    /// Ya se sabe cuáles hay: las que volvieron sin saberlo pasan a serlo.
    func aclarar(_ datosDeTarea: (UUID) -> DatosSesion?) {
        for id in porAclarar {
            if let sesion = sesion(id), let suyos = datosDeTarea(id) { sesion.datos = suyos }
        }
        porAclarar = []
    }

    /// La persona quiere seguir. La de una tarea, cuando le toque; si su programa sigue vivo de antes, basta con volver a él.
    private func volverAAbrir(_ sesion: SesionTrabajar) async {
        if sesion.datos.esDeTarea, !sesion.porEnganchar {
            await tareas?.seguirTarea(sesion.id)
        } else {
            await abrir(sesion)
        }
    }

    /// Qué hay abierto de cada una.
    var sesionesDeTareas: [UUID: SesionDeTarea] {
        Dictionary(sesiones.filter(\.datos.esDeTarea).map { ($0.id, SesionDeTarea(viva: $0.viva, senal: $0.viva ? $0.programa.deTarea : nil)) },
                   uniquingKeysWith: { primera, _ in primera })
    }

    /// Le ha tocado: abre su programa, con pestaña nueva o en la que ya tuviera, sin cambiar lo que mira la persona.
    func abrirTarea(_ datos: DatosSesion) {
        let sesion: SesionTrabajar
        if let suya = self.sesion(datos.id) {
            guard !suya.viva else { return }
            suya.datos = datos
            sesion = suya
        } else {
            sesion = SesionTrabajar(datos)
            sesiones.append(sesion)
        }
        sesion.empezada = true
        _ = lanzar(sesion)
    }

    /// Lo pide la cola, no la persona: la tarea ya sabe por qué. Devuelve si ha quitado su pestaña. Si no, su programa puede seguir
    /// vivo: no contesta y la pestaña ha vuelto para decirlo, o no la tenía.
    func cerrarTarea(_ id: UUID) async -> Bool {
        guard sesion(id) == nil else {
            await quitar(id, en: nil)
            return sesion(id) == nil
        }
        do {
            try await motor.terminar(id, aLaFuerza: false)
            sueltas.remove(id)
        } catch {
            sueltas.insert(id)
        }
        return false
    }

    /// Lo que no se pudo abrir vuelve a la pantalla de empezar, con su carpeta y su permiso, y su pestaña se quita. No empieza solo.
    func reescribir(_ id: UUID, en ventana: VentanaTrabajar) async {
        guard let sesion = sesion(id), sesion.sePuedeReescribir, let borrador = sesion.borrador else { return }
        sesion.escrito = nil
        ventana.retomar(borrador)
        await cerrar(id, en: ventana)
    }

    /// Vacío, vuelve a llamarse como su carpeta.
    func llamar(_ id: UUID, _ nombre: String) {
        guard let sesion = sesion(id) else { return }
        let limpio = nombre.trimmingCharacters(in: .whitespacesAndNewlines)
        sesion.datos.nombre = limpio.isEmpty ? nil : String(limpio.prefix(80))
        if sesion.empezada { recordar(sesion) }
    }

    /// Cómo se llama entre las abiertas y las de «Seguir con».
    func titulo(_ datos: DatosSesion) -> String { datos.titulo(entre: sesiones.map(\.datos) + anteriores) }

    func olvidar(_ id: UUID) {
        memoria.olvidar(id)
        anteriores = memoria.sesiones()
    }
}
