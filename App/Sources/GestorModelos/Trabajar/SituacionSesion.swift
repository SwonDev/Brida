//
//  SituacionSesion.swift — en qué punto está una sesión, con lo que saben el programa, el modelo y la memoria
//
//  Una sola función decide qué se enseña. Va primero lo que necesita a la persona, después lo que explica una espera y al final
//  lo que cuenta el programa.
//

import Foundation
import GestorModelosCore

/// Lo que el gestor cuenta de una carga en curso.
struct CargaEnCurso: Equatable, Sendable {
    /// El paso que está dando, ya en el idioma de la app.
    var paso: String?
    /// «2 de 3 pasos».
    var progreso: String?
    /// Cuándo empezó.
    var desde: Date?
}

/// En qué está lo que ha pedido una sesión, según el gestor.
struct AvancePeticion: Equatable, Sendable {
    enum Punto: Equatable, Sendable {
        /// El modelo está con otra.
        case turno
        case encendiendo
        /// Lee lo que se le ha mandado antes de contestar.
        case leyendo
        case contestando
    }

    var punto: Punto
    /// Desde cuándo está en ello.
    var desde: Date?
    /// Cuánto tiene que leer, estimado por el gestor.
    var tokens: Int?
    /// Cuánto lleva leído, estimado por el gestor con la velocidad medida en este Mac.
    var porcentaje: Int?

    /// Lo de esta sesión y no lo de otra. Si hay varias, la primera que mandó: las demás son recados suyos, como ponerse nombre.
    static func de(_ sesion: UUID, peticiones: [PeticionActiva], esperas: [EsperaPeticion]) -> AvancePeticion? {
        let suya = sesion.uuidString.lowercased()
        let enCurso = peticiones.filter { $0.sesion == suya && $0.fase != .cancelando }.min { ($0.inicio ?? 0) < ($1.inicio ?? 0) }
        if let enCurso {
            let desde = enCurso.inicio.map { Date(timeIntervalSince1970: $0) }
            return enCurso.fase == .generando ? AvancePeticion(punto: .contestando, desde: desde)
                : AvancePeticion(punto: .leyendo, desde: desde, tokens: enCurso.promptTokensEstimados, porcentaje: enCurso.prefillPctEstimado)
        }
        return esperas.filter { $0.sesion == suya }.min { $0.inicio < $1.inicio }.map {
            AvancePeticion(punto: $0.fase == .turno ? .turno : .encendiendo, desde: Date(timeIntervalSince1970: $0.inicio))
        }
    }
}

/// Un modelo de chat de este Mac, con lo que hace falta para ofrecerlo y explicar por qué tarda.
struct ModeloTrabajar: Equatable, Identifiable {
    let id: String
    let nombre: String
    var carga: EstadoCargaModelo = .parado
    /// «2 de 3 pasos», mientras se carga.
    var progreso: String?
    /// El paso real de la carga, ya en el idioma de la app.
    var paso: String?
    /// Cuándo empezó la carga, según el gestor.
    var cargaDesde: Date?
    var encendido = EncendidoModelo(puedeCargar: true)
    /// Si el gestor dice que cabe ahora mismo, sin apagar nada. Nil si aún no se sabe.
    var cabeAhora: Bool?

    /// Apagado y sin sitio para encenderse solo.
    var sinSitio: Bool {
        !carga.estaCargado && !carga.enCurso && (!encendido.puedeCargar || !encendido.apaga.isEmpty)
    }

    /// Se puede encender por adelantado sin quitarle el sitio a nadie ni gastar de más.
    var sePuedePrecalentar: Bool {
        carga == .parado && encendido.puedeCargar && encendido.apaga.isEmpty && cabeAhora == true
    }
}

/// Los modelos de chat y si ya se ha podido mirar cuáles hay. Mientras no se sepa, no se dice que falte ninguno.
struct ModelosTrabajar: Equatable, @MainActor RandomAccessCollection, @MainActor ExpressibleByArrayLiteral {
    enum Lectura: Equatable {
        case hecha, mirando
        case fallo(String)
    }

    var lista: [ModeloTrabajar]
    var lectura = Lectura.hecha
    /// En qué está cada sesión que tiene algo pedido.
    var avances: [UUID: AvancePeticion] = [:]

    init(_ lista: [ModeloTrabajar], lectura: Lectura = .hecha, avances: [UUID: AvancePeticion] = [:]) {
        self.lista = lista
        self.lectura = lectura
        self.avances = avances
    }

    init(arrayLiteral elementos: ModeloTrabajar...) { lista = elementos }

    var startIndex: Int { lista.startIndex }
    var endIndex: Int { lista.endIndex }
    subscript(posicion: Int) -> ModeloTrabajar { lista[posicion] }

    func con(_ id: String?) -> ModeloTrabajar? { lista.first { $0.id == id } }

    /// Ese modelo, si conviene irlo encendiendo: cabe sin apagar nada y no se está encendiendo ninguno.
    func paraAdelantar(_ id: String?) -> String? {
        guard let modelo = con(id), modelo.sePuedePrecalentar, !contains(where: \.carga.enCurso) else { return nil }
        return modelo.id
    }

    func nombre(_ id: String) -> String { con(id)?.nombre ?? NombreModelo.presentable(id) }
}

/// Lo que se sabe del proceso, aparte de lo que él cuente.
enum VidaPrograma: Equatable {
    case abriendo
    case abierto
    /// Se ha quitado su pestaña y el programa tarda en acabar.
    case cerrando
    /// La persona salió del programa.
    case cerrado
    case fallo(String)
}

enum SituacionSesion: Equatable {
    case abriendo, cerrando
    case fallo(String)
    case cerrada
    case espera(MotivoEspera, String?)
    /// Quiere hacer esto con Brida y lo pregunta ella, no el programa.
    case esperaEnBrida(String)
    /// Con lo que lleva. `trabaja`: ya se le ha pedido algo, que se puede cortar.
    case cargandoModelo(CargaEnCurso, trabaja: Bool)
    /// El modelo está con otra petición.
    case esperandoTurno(AvancePeticion)
    /// Lo que hay que apagar para que quepa, vacío si ni así, y por qué. `parada`: hay algo a medias que no puede seguir.
    case sinSitio(apaga: [String], motivo: String?, parada: Bool)
    case modeloFallo(String)
    case faltaModelo
    /// Ya está leyendo lo que se le ha pedido (su contexto antes de contestar).
    case leyendo(AvancePeticion)
    /// Ha acabado de leer: piensa y escribe la respuesta.
    case pensando(AvancePeticion)
    case trabajando(String?)
    case terminado(String?)
    case error(String?)
    case libre(encendido: Bool)
    /// El programa no dice qué hace.
    case abierta

    /// `seSabe`: se ha podido mirar qué modelos hay. Si no, sin `modelo` solo cuenta lo que diga el programa.
    /// `avance`: lo que el gestor está haciendo para ella. `pedido`: desde cuándo trabaja en lo último que se le pidió.
    init(vida: VidaPrograma, programa: EstadoPrograma, modelo: ModeloTrabajar?, seSabe: Bool = true, avance: AvancePeticion? = nil,
         pedido: Date? = nil) {
        switch vida {
        case .abriendo: self = .abriendo
        case .cerrando: self = .cerrando
        case let .fallo(motivo): self = .fallo(motivo)
        case .cerrado: self = .cerrada
        case .abierto:
            self = Self.enElGestor(programa, modelo, avance)
                ?? Self.abierto(programa, modelo ?? (seSabe ? nil : ModeloTrabajar(id: "", nombre: "", carga: .cargado)), pedido)
        }
    }

    /// Lo que dice el gestor de su petición va antes que lo que se sepa del modelo: el inventario puede ser de hace un rato y darlo por
    /// apagado cuando ya está leyendo.
    private static func enElGestor(_ programa: EstadoPrograma, _ modelo: ModeloTrabajar?, _ avance: AvancePeticion?) -> SituacionSesion? {
        guard case .trabajando = programa, let avance else { return nil }
        return switch avance.punto {
        case .turno: .esperandoTurno(avance)
        case .encendiendo:
            // Con el modelo ya encendido es un instante: comprobar que responde.
            modelo?.carga.estaCargado == true ? nil
                : .cargandoModelo(CargaEnCurso(paso: modelo?.paso, progreso: modelo?.progreso, desde: avance.desde), trabaja: true)
        case .leyendo: .leyendo(avance)
        case .contestando: .pensando(avance)
        }
    }

    private static func abierto(_ programa: EstadoPrograma, _ modelo: ModeloTrabajar?, _ pedido: Date?) -> SituacionSesion {
        if case let .espera(motivo, mensaje) = programa { return .espera(motivo, mensaje) }
        // Lo que acaba bien se dice aunque su modelo ya no esté encendido: para mirarlo no hace falta.
        if case let .terminado(mensaje) = programa { return .terminado(mensaje) }
        guard let modelo else { return .faltaModelo }
        if modelo.carga.enCurso {
            let carga = CargaEnCurso(paso: modelo.paso, progreso: modelo.progreso, desde: modelo.cargaDesde)
            return if case .trabajando = programa { .cargandoModelo(carga, trabaja: true) } else { .cargandoModelo(carga, trabaja: false) }
        }
        if let motivo = modelo.carga.motivoError { return .modeloFallo(motivo) }
        if modelo.sinSitio {
            let parada = switch programa {
            case .trabajando, .error: true
            case .sinSenal, .libre, .espera, .terminado: false
            }
            return .sinSitio(apaga: modelo.encendido.apaga, motivo: modelo.encendido.motivo, parada: parada)
        }
        return switch programa {
        // Trabaja con el modelo apagado: el gestor lo está encendiendo para contestarle.
        case .trabajando where !modelo.carga.estaCargado: .cargandoModelo(CargaEnCurso(desde: pedido), trabaja: true)
        case let .trabajando(mensaje): .trabajando(mensaje)
        case let .terminado(mensaje): .terminado(mensaje)
        case let .error(mensaje): .error(mensaje)
        case .libre: .libre(encendido: modelo.carga.estaCargado)
        case .sinSenal: .abierta
        case let .espera(motivo, mensaje): .espera(motivo, mensaje)
        }
    }

    /// Dice cuánto lleva, así que hay que ponerlo al día cada segundo.
    var cuentaElTiempo: Bool {
        switch self {
        case .cargandoModelo, .esperandoTurno, .leyendo, .pensando: true
        default: false
        }
    }

    /// Hasta que la persona no haga algo, no sigue.
    var necesitaALaPersona: Bool {
        switch self {
        case .espera, .esperaEnBrida, .fallo, .modeloFallo, .faltaModelo, .error: true
        case let .sinSitio(_, _, parada): parada
        case .abriendo, .cerrando, .cerrada, .cargandoModelo, .esperandoTurno, .leyendo, .pensando, .trabajando, .terminado, .libre, .abierta: false
        }
    }
}
