//
//  VentanaTrabajar.swift — lo que es de cada ventana: qué pestaña mira y lo que se está escribiendo en ella
//
//  Las sesiones son de la app. Con esto, dos ventanas enseñan dos sesiones a la vez y escribir en una no toca la otra.
//

import Foundation
import GestorModelosCore
import Observation

/// Un encargo sin empezar.
@MainActor
@Observable
final class BorradorTrabajar: Identifiable {
    nonisolated let id = UUID()
    var modelo: String?
    /// Uno de los que usan la cuenta de la persona. Nil: OMP con `modelo`.
    var programa: ProgramaTrabajo?
    fileprivate(set) var carpeta: URL?
    var encargo = ""
    /// Lo que la persona ha dicho en esta pantalla. Nil: lo que toque por defecto (`AlmacenTrabajar.pregunta(de:)`).
    var pregunta: Bool?
    /// El encargo no lo ha escrito la persona: pregunta aunque en esa carpeta se dejara de preguntar.
    fileprivate(set) var deFuera = false
    /// En una copia de la carpeta, como tarea. Nil: lo que toque (`AlmacenTrabajar.enCopia(_:)`).
    var enCopia: Bool?
    /// Cómo va la tarea, si va en una copia.
    var tarea = OpcionesTarea()
    /// Empieza en cuanto acabe lo que hay en marcha en su carpeta, sin copia. No se guarda: nada empieza solo al abrir Brida.
    var esperaLaCarpeta = false
    /// La persona ya ha dicho que sí y falta algo (instalar el programa o hacer sitio): en cuanto se pueda, empieza sin que pulse
    /// otra vez.
    var empiezaEnCuantoPueda = false

    var escrito: Bool { !encargo.allSatisfy(\.isWhitespace) }

    init() {}

    /// Uno guardado. No empieza solo, aunque estuviera esperando a que se pudiera.
    init(_ datos: DatosBorrador) {
        modelo = datos.modelo
        programa = datos.programa
        carpeta = datos.carpeta.map { URL(filePath: $0, directoryHint: .isDirectory) }
        encargo = datos.encargo
        pregunta = datos.pregunta
        deFuera = datos.deFuera
        enCopia = datos.enCopia
        tarea = datos.tarea ?? OpcionesTarea()
    }

    var datos: DatosBorrador {
        DatosBorrador(modelo: modelo, programa: programa, carpeta: carpeta?.path, encargo: encargo, pregunta: pregunta, deFuera: deFuera,
                      enCopia: enCopia, tarea: tarea == OpcionesTarea() ? nil : tarea)
    }

    /// Lo que se dijo de la carpeta anterior no vale para esta: ni preguntar, ni ir detrás de sus tareas.
    func elegir(carpeta: URL?) {
        if carpeta != self.carpeta {
            enCopia = nil
            tarea.tras = []
            tarea.sigueSola = false
            esperaLaCarpeta = false
        }
        self.carpeta = carpeta
        pregunta = nil
    }

    /// Lo que había se ha empezado: queda en blanco con la misma carpeta, por si se empieza otra.
    func gastar(modelo: String) {
        encargo = ""
        if !modelo.isEmpty { self.modelo = modelo }
        pregunta = nil
        deFuera = false
        enCopia = nil
        tarea = OpcionesTarea()
        esperaLaCarpeta = false
    }

    /// Lo que llega solo vale con lo que trae. De la carpeta y el modelo que ya estaban puestos se respeta lo que no diga.
    fileprivate func poner(_ peticion: PeticionTrabajar, origen: OrigenPeticion) {
        deFuera = origen == .fuera
        // Cómo iba a ir lo de antes no vale para esto.
        enCopia = nil
        tarea = OpcionesTarea()
        esperaLaCarpeta = false
        // Gastar el plan de la persona lo elige ella, aquí.
        programa = nil
        if deFuera {
            modelo = nil
            elegir(carpeta: nil)
        }
        if let suyo = peticion.modelo { modelo = suyo }
        if let suya = peticion.carpeta { elegir(carpeta: suya) }
        encargo = peticion.encargo
        // Dejar de preguntar lo decide la persona, en esta pantalla.
        if peticion.pregunta == true { pregunta = true }
    }
}

/// Cómo va a ir una tarea que aún no se ha creado.
struct OpcionesTarea: Codable, Equatable, Sendable {
    /// Las que van antes.
    var tras: [UUID] = []
    /// Empieza desde la copia acabada de la anterior, sin esperar a que la persona la lleve a su carpeta.
    var sigueSola = false
    /// Nil: lo que valga para esa carpeta.
    var conRepaso: Bool?
    /// Con qué modelo se repasa. Nil: lo elige Brida.
    var repasa: String?
    var minutos: Int?
    /// Que lea también las instrucciones que la persona tiene escritas para OMP.
    var instrucciones = false
}

/// Qué enseña una ventana que mira las tareas.
enum MiradaTareas: Equatable {
    case conjunto
    case una(UUID)
}

/// Lo que se ha elegido en la lista de todas las tareas.
struct EstadoConjunto: Equatable {
    /// Nil: las de todas las carpetas.
    var carpeta: String?
    var acabadasAbiertas = false
    var todasLasAcabadas = false
    var elegida: UUID?
}

@MainActor
@Observable
final class VentanaTrabajar: Identifiable {
    nonisolated let id = UUID()
    /// Cómo se la nombra desde otra: «la ventana principal».
    let nombre: String
    /// Nunca se queda sin ninguno: es la pantalla de empezar.
    private(set) var borradores = [BorradorTrabajar()]
    /// La sesión que mira. Nil, o una que ya no está, es la pantalla de empezar.
    private(set) var sesion: UUID?
    /// Mira las tareas: todas o una, tenga o no su programa abierto. Nil: una sesión o la pantalla de empezar.
    private(set) var tareas: MiradaTareas?
    /// Las que se han abierto aquí, cada una con su pestaña. Cerrarla solo la quita de la vista: la tarea sigue.
    private(set) var tareasAbiertas: [UUID] = []
    /// De la que se mira, sus cambios en vez de la conversación.
    var enCambios = false
    /// Cómo se dejó la lista de todas: al volver de una se sigue donde se estaba.
    var conjunto = EstadoConjunto()
    private var elegido = 0
    /// Trabajar está a la vista en ella.
    @ObservationIgnored var seVe = false
    /// No es la ventana de Brida, sino una que solo enseña Trabajar.
    let aparte: Bool

    init(nombre: String, aparte: Bool = false, borradores: [BorradorTrabajar] = []) {
        self.nombre = nombre
        self.aparte = aparte
        if !borradores.isEmpty { self.borradores = borradores }
    }

    var borrador: BorradorTrabajar { borradores[elegido] }

    /// Los que se enseñan como pestaña. El único que hay, mientras se mira, no la necesita.
    var enPestana: [BorradorTrabajar] {
        enBlanco && borradores.count == 1 ? [] : borradores.filter { $0.escrito || (enBlanco && $0.id == borrador.id) }
    }

    /// Enseña la pantalla de empezar.
    var enBlanco: Bool { sesion == nil && tareas == nil }
    var tarea: UUID? { if case .una(let id) = tareas { id } else { nil } }

    func mirar(_ id: UUID?) {
        sesion = id
        tareas = nil
        recoger()
    }

    func mirarTareas() {
        tareas = .conjunto
        sesion = nil
        recoger()
    }

    func mirar(tarea id: UUID, cambios: Bool = false) {
        if !tareasAbiertas.contains(id) { tareasAbiertas.append(id) }
        conjunto.elegida = id
        tareas = .una(id)
        enCambios = cambios
        sesion = nil
        recoger()
    }

    /// Quita su pestaña. Si se estaba mirando, vuelve al conjunto.
    func dejar(tarea id: UUID) {
        tareasAbiertas.removeAll { $0 == id }
        if tareas == .una(id) { tareas = .conjunto }
    }

    func mirar(borrador id: UUID) {
        guard let posicion = borradores.firstIndex(where: { $0.id == id }) else { return }
        elegido = posicion
        sesion = nil
        tareas = nil
        recoger()
    }

    /// Una pantalla de empezar en blanco. Lo escrito en otra se queda en su pestaña.
    func nueva() {
        if let blanco = borradores.firstIndex(where: { !$0.escrito }) {
            elegido = blanco
        } else {
            borradores.append(BorradorTrabajar())
            elegido = borradores.count - 1
        }
        sesion = nil
        tareas = nil
        recoger()
    }

    /// Un encargo que no llegó a empezar, en su propia pestaña y a la vista.
    func retomar(_ datos: DatosBorrador) {
        let borrador = BorradorTrabajar(datos)
        borradores.append(borrador)
        mirar(borrador: borrador.id)
    }

    /// Los de una ventana que se cierra, como pestañas. Lo que se mira aquí no cambia, y ninguno empieza solo.
    func acoger(_ otros: [BorradorTrabajar]) {
        for borrador in otros {
            borrador.empiezaEnCuantoPueda = false
            borrador.esperaLaCarpeta = false
        }
        borradores += otros
    }

    func descartar(borrador id: UUID) {
        guard let posicion = borradores.firstIndex(where: { $0.id == id }) else { return }
        borradores.remove(at: posicion)
        if borradores.isEmpty { borradores = [BorradorTrabajar()] }
        elegido = min(posicion < elegido ? elegido - 1 : elegido, borradores.count - 1)
    }

    /// Ver `AlmacenTrabajar.recibir`.
    fileprivate func recibir(_ peticion: PeticionTrabajar, origen: OrigenPeticion) {
        for borrador in borradores { borrador.empiezaEnCuantoPueda = false }
        nueva()
        borrador.poner(peticion, origen: origen)
    }

    /// Los que están en blanco y no se miran sobran, salvo que no quede otro.
    private func recoger() {
        let actual = borrador
        borradores.removeAll { $0 !== actual && !$0.escrito }
        elegido = borradores.firstIndex { $0 === actual } ?? 0
    }
}

extension AlmacenTrabajar {
    /// La única entrada para trabajar desde otra parte. Nunca pisa lo escrito, nunca empieza sola y nunca quita el permiso: deja
    /// la petición en una pantalla de empezar, para que la persona la vea y decida.
    func recibir(_ peticion: PeticionTrabajar, origen: OrigenPeticion, en ventana: VentanaTrabajar? = nil) {
        (ventana ?? principal).recibir(peticion, origen: origen)
        guardarBorradores()
    }
}
