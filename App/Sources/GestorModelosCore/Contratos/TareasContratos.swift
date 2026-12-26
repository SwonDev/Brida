//
//  TareasContratos.swift — lo que contesta `brida agentes tareas`
//
//  El estado lo lleva Brida por dentro, en un solo sitio. La app cuenta qué sesiones ve abiertas y hace lo que se le contesta.
//  Las frases ya vienen en el idioma de la app.
//

import Foundation

/// En qué punto está una tarea.
public enum FaseTarea: Sendable, Equatable {
    /// En la cola. El motivo dice a qué espera.
    case enEspera(motivo: String)
    case preparando
    case trabajando
    /// No sigue sin la persona: `permiso`, `pregunta`, `cuenta`, `cupo` (su cuenta no da para más), `arranque` (se ha abierto y no dice
    /// nada), `empezar` (usa su cuenta y falta que lo diga ella), `internet` o `descartada` (la que iba antes).
    case teEspera(que: String)
    /// Ha acabado y se comprueba: primero sus pruebas y después otro modelo.
    case repasando(PasoRepaso)
    /// Ha acabado su turno. `confirmada`: la persona lo ha dado por bueno.
    case lista(confirmada: Bool)
    case enCarpeta
    case descartada
    case parada(causa: String)
    /// De una versión más nueva: se enseña con su frase y no se ofrece nada que dependa de ella.
    case otra(String)

    /// Ya no cambia sola.
    public var acabada: Bool { self == .enCarpeta || self == .descartada }

    /// Le toca, o le tocará sin que nadie haga nada: ni la persona, ni otro programa que suelte memoria.
    public var vaAEmpezar: Bool {
        switch self {
        case .preparando, .repasando: true
        case .enEspera(let motivo): !["tras", "modelo", "memoria", "sin_saber", "cuenta"].contains(motivo)
        default: false
        }
    }

    /// Puede cambiar sin que la persona haga nada en Brida.
    public var enMarcha: Bool {
        switch self {
        case .enEspera, .preparando, .trabajando, .teEspera, .repasando, .otra: true
        case .lista, .enCarpeta, .descartada, .parada: false
        }
    }
}

/// En qué va el repaso de una tarea.
public enum PasoRepaso: Decodable, Sendable, Equatable {
    /// Espera sitio para pasar sus pruebas o para que la lea un modelo. El motivo, como el de una que está en la cola.
    case porProbar(motivo: String?)
    case probando
    case porLeer(motivo: String?)
    case leyendo(modelo: String)
    case otro(String)

    private enum CodingKeys: String, CodingKey { case codigo, motivo, modelo }
    private struct Motivo: Decodable { let codigo: String }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let motivo = try c.decodeIfPresent(Motivo.self, forKey: .motivo)?.codigo
        self = switch try c.decode(String.self, forKey: .codigo) {
        case "por_probar": .porProbar(motivo: motivo)
        case "probando": .probando
        case "por_leer": .porLeer(motivo: motivo)
        case "leyendo": .leyendo(modelo: try c.decode(String.self, forKey: .modelo))
        case let otro: .otro(otro)
        }
    }
}

/// Lo que se ha comprobado del trabajo de una tarea.
public struct RepasoTarea: Decodable, Sendable, Equatable {
    public struct Pruebas: Decodable, Sendable, Equatable {
        public enum Estado: String, Decodable, Sendable {
            case pasan, fallan, tardan
            /// Pasan, pero la tarea ha cambiado con qué se prueba o no se puede saber. `frase` lo dice entero.
            case pasanCambiadas = "pasan_cambiadas"
            /// También fallan sin los cambios de la tarea.
            case yaFallaban = "ya_fallaban"
            /// Aquí no se pueden pasar: `frase` dice por qué.
            case noSePueden = "no_se_pueden"
            case sinPruebas = "sin_pruebas"
        }

        /// De dónde sale la orden que se ha usado.
        public enum Origen: String, Decodable, Sendable {
            case proyecto, persona
            /// No había ninguna y la ha puesto la tarea.
            case tarea
        }

        /// Nil si es uno de una versión más nueva. Entonces lo que hay que decir es `frase`.
        public let estado: Estado?
        public let orden: String?
        public let de: Origen?
        /// La tarea ha cambiado con qué se pasan, y las cifras son con los archivos de antes.
        public let cambiada: Bool
        /// Los archivos con los que se prueba que ha cambiado la tarea. Pueden no estar entre sus cambios, como `node_modules`.
        public let cambiadas: [String]
        /// Nil las dos si no se ha podido leer cuántas hay: entonces no se dice ninguna cifra.
        public let bien: Int?
        public let total: Int?
        /// Lo último que escribieron, si no pasan.
        public let salida: String?
        /// Por qué no se han podido pasar, o qué ha cambiado la tarea de ellas y qué no se sabe.
        public let frase: String?

        private enum CodingKeys: String, CodingKey { case estado, orden, de, cambiada, cambiadas, bien, total, salida, frase }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            estado = Estado(rawValue: try c.decode(String.self, forKey: .estado))
            orden = try c.decodeIfPresent(String.self, forKey: .orden)
            de = try c.decodeIfPresent(String.self, forKey: .de).flatMap(Origen.init)
            cambiada = try c.decodeIfPresent(Bool.self, forKey: .cambiada) ?? false
            cambiadas = try c.decodeIfPresent([String].self, forKey: .cambiadas) ?? []
            bien = try c.decodeIfPresent(Int.self, forKey: .bien)
            total = try c.decodeIfPresent(Int.self, forKey: .total)
            salida = try c.decodeIfPresent(String.self, forKey: .salida)
            frase = try c.decodeIfPresent(String.self, forKey: .frase)
        }
    }

    /// Algo que está mal, con su sitio.
    public struct Pega: Decodable, Sendable, Equatable {
        public let archivo: String
        public let linea: Int
        public let que: String
        /// No hace lo que se pidió, rompe algo o pierde datos.
        public let grave: Bool

        private enum CodingKeys: String, CodingKey { case archivo, linea, que, gravedad }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            archivo = try c.decode(String.self, forKey: .archivo)
            linea = try c.decode(Int.self, forKey: .linea)
            que = try c.decode(String.self, forKey: .que)
            grave = try c.decode(String.self, forKey: .gravedad) == "grave"
        }
    }

    public struct Lectura: Decodable, Sendable, Equatable {
        public let modelo: String
        /// Es el que hizo la tarea, en otra conversación, porque no cabía otro.
        public let mismo: Bool
        /// Nil si no ha llegado a contestar: `frase` dice por qué.
        public let resumen: String?
        public let pegas: [Pega]
        public let frase: String?
    }

    /// El guardado que se ha mirado.
    public let guardado: Int
    /// Las veces que lo grave ha vuelto solo al agente, y las que puede volver.
    public let vueltas: Int
    public let tope: Int
    public let pruebas: Pruebas?
    /// Nil si aún no la ha leído nadie o si no había cambios.
    public let lectura: Lectura?
}

public struct TareaBrida: Decodable, Sendable, Equatable, Identifiable {
    /// Lo que dice el agente al acabar. Es suyo, sin comprobar.
    public struct Terminado: Decodable, Sendable, Equatable {
        public let resumen: String
        /// Lo que no ha hecho o la persona tiene que saber.
        public let falta: String?
    }

    /// Algo que pregunta el agente a la persona.
    public struct Pregunta: Decodable, Sendable, Equatable, Identifiable {
        public let id: Int
        public let texto: String
        /// Respuestas que propone. Se puede contestar otra cosa.
        public let opciones: [String]
    }

    /// Lo que ha cambiado, sin lo de la anterior de su cadena.
    public struct Cambios: Decodable, Sendable, Equatable {
        public let archivos: Int
        /// Líneas que pone y que quita. De un binario, ninguna.
        public let mas: Int
        public let menos: Int
    }

    /// Lo suyo y lo de quien la repasa.
    public struct Gasto: Decodable, Sendable, Equatable {
        public struct Dia: Decodable, Sendable, Equatable {
            public let segundos: Int
            public let peticiones: Int
            public let tokens: Int
        }

        /// Lo que lleva abierto su programa, sin contar los ratos cerrado.
        public let segundos: Int
        public let peticiones: Int
        public let tokens: Int
        /// Lo que ocupan ahora sus procesos, sin el modelo.
        public let memoriaGib: Double
        /// Lo de hoy, en este Mac.
        public let hoy: Dia?

        enum CodingKeys: String, CodingKey {
            case segundos, peticiones, tokens, hoy
            case memoriaGib = "memoria_gib"
        }
    }

    /// Algo que ha intentado y no se puede hacer dentro de una tarea.
    public struct Limite: Decodable, Sendable, Equatable {
        public let codigo: String
        public let frase: String
    }

    /// Algo que ha mandado a otra tarea de su proyecto, o que ha recibido de ella.
    public struct Mensaje: Decodable, Sendable, Equatable {
        /// El título de la otra.
        public let tarea: String
        /// Lo mandó esta.
        public let suyo: Bool
        public let texto: String
    }

    /// Los pasos que ha dado su programa, contados por él: qué lee, qué cambia, qué ejecuta y qué pregunta.
    public struct Pasos: Decodable, Sendable, Equatable {
        public struct Paso: Decodable, Sendable, Equatable {
            /// `lee`, `cambia`, `ejecuta`, `pregunta` o `usa` (otra herramienta, por su nombre); otra si es de una versión más nueva.
            public let clase: String
            public let detalle: String
            /// No le ha salido.
            public let mal: Bool
        }

        /// Su programa los cuenta donde Brida puede leerlos. Si no, no hay nada que enseñar y se dice.
        public let cuenta: Bool
        /// Hubo más antes de los que se enseñan.
        public let hayMas: Bool
        public let lista: [Paso]

        enum CodingKeys: String, CodingKey { case cuenta, lista, hayMas = "hay_mas" }
    }

    /// El mismo que el de su sesión en Trabajar.
    public let id: UUID
    public let titulo: String
    /// La de la persona. La tarea trabaja en `arbol`, una copia.
    public let carpeta: String
    /// Vacío si la hace un programa con la cuenta de la persona.
    public let modelo: String
    public let programa: ProgramaTrabajo
    /// Ese programa puede empezar y seguir solo con la cuenta.
    public let consentida: Bool
    /// Lo que pide o lo que le pasa a ese programa, con sus palabras.
    public let dice: String?
    public let mensajes: [Mensaje]
    public let copia: String?
    public let arbol: String?
    /// Las que tienen que estar antes en la carpeta.
    public let tras: [UUID]
    public let creada: Date
    /// Desde cuándo está así.
    public let desde: Date
    public let fase: FaseTarea
    public let frase: String?
    /// Lleva desde entonces sin escribir, sin pedir nada y sin usar el procesador.
    public let quietaDesde: Date?
    public let minutos: Int?
    public let tokens: Int?
    public let gasto: Gasto?
    /// Su sitio en la cola, desde 0. Nil si no está en ella.
    public let turno: Int?
    /// Los de su último guardado. Nil si aún no tiene copia.
    public let cambios: Cambios?
    public let limites: [Limite]
    /// Nil si no ha llegado a decir que ha acabado: entonces una lista sin confirmar lo está de verdad.
    public let terminado: Terminado?
    /// Las que esperan respuesta, por orden. Vacía si lo que pregunta es su programa: eso se contesta en el terminal.
    public let preguntas: [Pregunta]
    public let repaso: RepasoTarea?
    /// Se comprueba al acabar, y con qué modelo si lo ha elegido la persona.
    public let conRepaso: Bool
    public let repasa: String?
    /// El guardado desde el que mirar solo lo nuevo, tras pedir arreglos.
    public let nuevoDesde: Int?
    /// Nil si aún no ha empezado: sin copia no hay pasos.
    public let pasos: Pasos?
    /// Empieza desde la copia acabada de la anterior, sin esperar a que esté en la carpeta.
    public let sigueSola: Bool
    /// Su copia salió de la de esa: llevar esta lleva también lo de aquella.
    public let parteDe: UUID?
    /// Las que empiezan cuando esta acabe o esté en la carpeta.
    public let laEsperan: [UUID]
    /// Está en la carpeta porque se llevó otra que la incluía. Se deshace desde aquella.
    public let llevadaCon: UUID?
    /// Solo al pedir una.
    public let encargo: String?

    enum CodingKeys: String, CodingKey {
        case id, titulo, carpeta, modelo, programa, consentida, dice, mensajes, copia, arbol, tras, creada, desde, fase, frase, minutos, tokens, gasto, limites, encargo
        case motivo, que, causa, confirmada, paso
        case terminado, preguntas, repaso, repasa, cambios, turno, pasos
        case quietaDesde = "quieta_desde"
        case conRepaso = "con_repaso"
        case nuevoDesde = "nuevo_desde"
        case sigueSola = "sigue_sola"
        case parteDe = "parte_de"
        case laEsperan = "la_esperan"
        case llevadaCon = "llevada_con"
    }

    private struct Codigo: Decodable { let codigo: String }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func codigo(_ clave: CodingKeys) throws -> String { try c.decode(Codigo.self, forKey: clave).codigo }
        func fecha(_ clave: CodingKeys) throws -> Date? {
            try c.decodeIfPresent(Double.self, forKey: clave).map { Date(timeIntervalSince1970: $0) }
        }
        id = try c.decode(UUID.self, forKey: .id)
        titulo = try c.decode(String.self, forKey: .titulo)
        carpeta = try c.decode(String.self, forKey: .carpeta)
        modelo = try c.decode(String.self, forKey: .modelo)
        programa = try c.decodeIfPresent(ProgramaTrabajo.self, forKey: .programa) ?? .omp
        consentida = try c.decodeIfPresent(Bool.self, forKey: .consentida) ?? false
        dice = try c.decodeIfPresent(String.self, forKey: .dice)
        mensajes = try c.decodeIfPresent([Mensaje].self, forKey: .mensajes) ?? []
        copia = try c.decodeIfPresent(String.self, forKey: .copia)
        arbol = try c.decodeIfPresent(String.self, forKey: .arbol)
        tras = try c.decodeIfPresent([UUID].self, forKey: .tras) ?? []
        creada = try fecha(.creada) ?? .distantPast
        desde = try fecha(.desde) ?? .distantPast
        frase = try c.decodeIfPresent(String.self, forKey: .frase)
        quietaDesde = try fecha(.quietaDesde)
        minutos = try c.decodeIfPresent(Int.self, forKey: .minutos)
        tokens = try c.decodeIfPresent(Int.self, forKey: .tokens)
        gasto = try c.decodeIfPresent(Gasto.self, forKey: .gasto)
        limites = try c.decodeIfPresent([Limite].self, forKey: .limites) ?? []
        encargo = try c.decodeIfPresent(String.self, forKey: .encargo)
        turno = try c.decodeIfPresent(Int.self, forKey: .turno)
        cambios = try c.decodeIfPresent(Cambios.self, forKey: .cambios)
        terminado = try c.decodeIfPresent(Terminado.self, forKey: .terminado)
        preguntas = try c.decodeIfPresent([Pregunta].self, forKey: .preguntas) ?? []
        repaso = try c.decodeIfPresent(RepasoTarea.self, forKey: .repaso)
        conRepaso = try c.decodeIfPresent(Bool.self, forKey: .conRepaso) ?? false
        repasa = try c.decodeIfPresent(String.self, forKey: .repasa)
        nuevoDesde = try c.decodeIfPresent(Int.self, forKey: .nuevoDesde)
        pasos = try c.decodeIfPresent(Pasos.self, forKey: .pasos)
        sigueSola = try c.decodeIfPresent(Bool.self, forKey: .sigueSola) ?? false
        parteDe = try c.decodeIfPresent(UUID.self, forKey: .parteDe)
        laEsperan = try c.decodeIfPresent([UUID].self, forKey: .laEsperan) ?? []
        llevadaCon = try c.decodeIfPresent(UUID.self, forKey: .llevadaCon)
        fase = switch try c.decode(String.self, forKey: .fase) {
        case "en_espera": .enEspera(motivo: try codigo(.motivo))
        case "preparando": .preparando
        case "trabajando": .trabajando
        case "te_espera": .teEspera(que: try codigo(.que))
        case "repasando": .repasando(try c.decode(PasoRepaso.self, forKey: .paso))
        case "lista": .lista(confirmada: try c.decodeIfPresent(Bool.self, forKey: .confirmada) ?? false)
        case "en_carpeta": .enCarpeta
        case "descartada": .descartada
        case "parada": .parada(causa: try codigo(.causa))
        case let otra: .otra(otra)
        }
    }
}

/// Lo que tiene que hacer la app. Se repite en cada vuelta hasta que se vea hecho.
public struct AccionTarea: Decodable, Sendable, Equatable {
    public enum Tipo: String, Decodable, Sendable { case preparar, abrir, cerrar, repasar }

    public let accion: Tipo
    public let id: UUID
}

/// La lista entera, con lo que hay que hacer si se ha pedido poner al día.
public struct ListaTareas: Decodable, Sendable, Equatable {
    public let tareas: [TareaBrida]
    public let acciones: [AccionTarea]
    /// La que más memoria ocupa, si el Mac anda justo.
    public let gastaMas: UUID?
    /// Las últimas que la persona quitó de la lista, mientras se puedan devolver.
    public let quitadas: [TareaQuitada]

    enum CodingKeys: String, CodingKey {
        case tareas, acciones, quitadas
        case gastaMas = "gasta_mas"
    }

    private struct Conocida: Decodable {
        let accion: AccionTarea?

        private enum CodingKeys: String, CodingKey { case accion, id }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            let id = try c.decode(UUID.self, forKey: .id)
            accion = AccionTarea.Tipo(rawValue: try c.decode(String.self, forKey: .accion)).map { AccionTarea(accion: $0, id: id) }
        }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tareas = try c.decode([TareaBrida].self, forKey: .tareas)
        // Una que esta versión no conoce no puede dejar a la app sin ver las tareas.
        acciones = (try c.decodeIfPresent([Conocida].self, forKey: .acciones) ?? []).compactMap(\.accion)
        gastaMas = try c.decodeIfPresent(UUID.self, forKey: .gastaMas)
        quitadas = try c.decodeIfPresent([TareaQuitada].self, forKey: .quitadas) ?? []
    }
}

/// Una que ya no está en la lista.
public struct TareaQuitada: Decodable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public let titulo: String
}

/// Lo que queda de una orden sobre una tarea. `resultado`, al llevar o descartar: `llevada`, `nada`, `choca`, `pregunta`…
public struct HechoTarea: Decodable, Sendable, Equatable {
    public let tarea: TareaBrida?
    public let acciones: [AccionTarea]?
    public let resultado: String?
    /// Al llevar: los que se han llevado, o los que lo impiden, con su motivo.
    public let archivos: [PruebaLlevar.Archivo]
    /// Por qué los archivos quedan sin confirmar en git.
    public let motivo: String?
    /// Los que la persona cambió mientras se ponían: están como ella los dejó.
    public let saltados: [String]
    /// Al descartar: lo que no está guardado en ningún sitio.
    public let sePerderia: [String]
    /// Al deshacer: los que la persona cambió después de llevarla. Siguen como los tiene ella.
    public let seQuedan: [String]
    /// Al quitar de la lista: las que tienen algo sin llevar. Con alguna no se ha quitado ninguna.
    public let pendientes: [Pendiente]

    public struct Pendiente: Decodable, Sendable, Equatable {
        public let tarea: UUID
        /// Lo que su copia tiene y la carpeta no. Nil si no se ha podido mirar.
        public let archivos: [String]?
    }

    enum CodingKeys: String, CodingKey {
        case tarea, acciones, resultado, archivos, motivo, saltados, pendientes
        case sePerderia = "se_perderia"
        case seQuedan = "se_quedan"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tarea = try c.decodeIfPresent(TareaBrida.self, forKey: .tarea)
        acciones = try c.decodeIfPresent([AccionTarea].self, forKey: .acciones)
        resultado = try c.decodeIfPresent(String.self, forKey: .resultado)
        archivos = try c.decodeIfPresent([PruebaLlevar.Archivo].self, forKey: .archivos) ?? []
        motivo = try c.decodeIfPresent(String.self, forKey: .motivo)
        saltados = try c.decodeIfPresent([String].self, forKey: .saltados) ?? []
        sePerderia = try c.decodeIfPresent([String].self, forKey: .sePerderia) ?? []
        seQuedan = try c.decodeIfPresent([String].self, forKey: .seQuedan) ?? []
        pendientes = try c.decodeIfPresent([Pendiente].self, forKey: .pendientes) ?? []
    }
}

/// Cómo se comprueba lo que se haga en una carpeta.
public struct ComprobacionCarpeta: Decodable, Sendable, Equatable {
    public let carpeta: String
    /// La orden de pruebas que ha escrito la persona. Nil si se usa la del proyecto.
    public let pruebas: String?
    public let conRepaso: Bool

    enum CodingKeys: String, CodingKey {
        case carpeta, pruebas
        case conRepaso = "con_repaso"
    }
}

/// Si una tarea nueva empezaría ya y, si no, qué esperaría.
public struct PrevisionTarea: Decodable, Sendable, Equatable {
    public let empieza: Bool
    public let frase: String?
}

/// Cuántas tareas más caben con cada modelo y lo que ocupa cada programa.
public struct CabidaTareas: Decodable, Sendable, Equatable {
    public struct Modelo: Decodable, Sendable, Equatable, Identifiable {
        public let modelo: String
        public let trabajan: Int
        /// `nil` si no se ha podido calcular.
        public let mas: Int?
        /// Por qué no cabe ninguna más.
        public let frase: String?
        public var id: String { modelo }
    }

    public struct Programa: Decodable, Sendable, Equatable, Identifiable {
        public let tarea: UUID
        public let titulo: String
        public let memoriaGib: Double
        public var id: UUID { tarea }

        enum CodingKeys: String, CodingKey {
            case tarea, titulo
            case memoriaGib = "memoria_gib"
        }
    }

    public let modelos: [Modelo]
    public let programas: [Programa]
}
