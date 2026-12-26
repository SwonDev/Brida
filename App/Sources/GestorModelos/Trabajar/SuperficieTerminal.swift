//
//  SuperficieTerminal.swift — lo que Trabajar le pide a un terminal, sin saber cuál es
//
//  Todo lo de Trabajar habla con estos dos protocolos. El motor abre programas y recupera los que siguieron vivos; la
//  superficie es uno de ellos: una vista de AppKit y lo que va contando.
//

import AppKit
import GestorModelosCore

@MainActor
protocol MotorTerminal: AnyObject {
    /// Los programas siguen trabajando al salir de Brida. Si no, se retoma su conversación al volver.
    var sobreviveAlSalir: Bool { get }

    /// Los que siguieron trabajando desde la última vez.
    func vivas() async throws -> [SesionViva]
    /// Vuelve a uno de ellos. Lo primero que cuenta es en qué está.
    func enganchar(_ sesion: UUID) async throws -> any SuperficieTerminal
    /// Abre el programa, solo con el entorno de la orden: no hereda nada de Brida. Si el de esa sesión sigue vivo falla con
    /// `ProgramaSigueVivo`: volver a él sería seguir con su modelo y su permiso de antes.
    func abrir(_ orden: OrdenTerminal) async throws -> any SuperficieTerminal
    /// Acaba con uno que sigue vivo y al que no se ha vuelto. Vuelve cuando ya no está; si no estaba, no hace nada. Si no se puede,
    /// falla con `ProgramaSigueVivo`. `aLaFuerza`: sin pedírselo, con lo que tuviera en marcha.
    func terminar(_ sesion: UUID, aLaFuerza: Bool) async throws
}

@MainActor
protocol SuperficieTerminal: AnyObject {
    /// Siempre la misma: cambiar de sección o de ventana la mueve de sitio, no la vuelve a crear.
    var vista: NSView { get }
    /// Empieza en `abrir`. Lo último, siempre, es `.cerrado` o `.cortado`, salvo que lo cierre Brida.
    var eventos: AsyncStream<EventoTerminal> { get }

    /// Se pone la letra de ahora, sin reiniciar el programa. Los colores y el movimiento los sigue ella sola.
    func vestir()
    /// Busca en todo lo que hay y lleva a uno, como `VistaTerminal.buscar`.
    func buscar(_ texto: String, paso: Int) -> HalladosTerminal
    /// Lleva el teclado al programa.
    func enfocar()
    /// Corta lo que está haciendo sin cerrarlo.
    func interrumpir()
    /// Vuelve cuando el programa ya no está: la misma conversación no se puede abrir dos veces a la vez. Repetirlo no hace nada. Si
    /// falla, el programa puede seguir vivo; esta superficie, en cualquier caso, ya no sirve.
    func cerrar() async throws
}

/// El programa de antes no ha contestado y puede seguir en marcha: no se abre otro con su conversación.
struct ProgramaSigueVivo: LocalizedError {
    var errorDescription: String? { TextosZona02c.t("trabajar.fallo.sigue-vivo") }
}

struct SesionViva: Equatable, Sendable {
    let id: UUID
    /// Nil si el motor no lo sabe.
    let carpeta: URL?
    /// Lo que decía al preguntar. Nil si no lo cuenta.
    var estado: SenalPrograma?
}

enum EventoTerminal: Equatable, Sendable {
    /// Lo que un programa dice de sí mismo (OSC 7501), con su nombre y su frase tal cual llegan. `novedad`: acaba de pasar; sin
    /// ella es lo que ya decía un programa al que se vuelve.
    case estado(programa: String, situacion: SenalPrograma, frase: String?, novedad: Bool = true)
    /// Ha dejado de contarlo.
    case sinEstado
    /// Quiere cambiar el portapapeles sin que la persona se lo haya pedido.
    case quiereCopiar(String)
    /// El proceso ha acabado, con su código de salida.
    case cerrado(Int32)
    /// Se ha perdido el contacto sin que el programa acabara, y por qué: puede seguir trabajando. Esta superficie ya no sirve.
    /// `paraSiempre`: tampoco se puede volver a él; solo queda terminarlo.
    case cortado(String, paraSiempre: Bool = false)
}

/// Los estados de OSC 7501, con el motivo cuando espera.
enum SenalPrograma: String, CaseIterable, Sendable {
    case libre, trabajando, terminado, error
    case esperaPermiso, esperaPregunta, esperaCuenta
}

/// En qué está el programa.
enum EstadoPrograma: Equatable, Sendable {
    /// No lo cuenta, o todavía no lo ha hecho.
    case sinSenal
    case libre
    case trabajando(String?)
    case espera(MotivoEspera, String?)
    case terminado(String?)
    case error(String?)

    init(_ senal: SenalPrograma, frase: String?) {
        let frase = frase.flatMap(Self.limpia)
        self = switch senal {
        case .libre: .libre
        case .trabajando: .trabajando(frase)
        case .terminado: .terminado(frase)
        case .error: .error(frase)
        case .esperaPermiso: .espera(.permiso, frase)
        case .esperaPregunta: .espera(.pregunta, frase)
        case .esperaCuenta: .espera(.cuenta, frase)
        }
    }

    /// Lo que cuentan los avisos de un programa que usa la cuenta de la persona.
    init(_ senal: SenalesDeCuenta.Senal?) {
        let frase = senal?.frase
        self = switch senal?.en {
        case .libre, .interrumpido: .libre
        case .trabajando: .trabajando(nil)
        case .terminado: .terminado(nil)
        case .esperaPermiso: EstadoPrograma(.esperaPermiso, frase: frase)
        case .esperaPregunta: EstadoPrograma(.esperaPregunta, frase: frase)
        case .esperaCuenta: EstadoPrograma(.esperaCuenta, frase: frase)
        case .sinCupo, .error: EstadoPrograma(.error, frase: frase)
        case .abriendo, nil: .sinSenal
        }
    }

    /// Lo que cabe en la señal. Una frase que la llena llega cortada sin decirlo.
    private static let maximo = 2_048

    /// La escribe el programa: una sola línea, sin caracteres que no se ven ni que le den la vuelta al texto. Si no está entera, acaba
    /// en puntos suspensivos: puede ser la orden que la persona va a aprobar.
    private static func limpia(_ frase: String) -> String? {
        let visibles = frase.unicodeScalars.map { escalar in
            switch escalar.properties.generalCategory {
            case .control, .lineSeparator, .paragraphSeparator: " "
            case .format, .privateUse, .surrogate, .unassigned: ""
            default: String(escalar)
            }
        }.joined()
        let una = visibles.split(separator: " ").joined(separator: " ")
        guard !una.isEmpty else { return nil }
        // El corte respeta las letras, así que puede quedarse unos bytes por debajo.
        return frase.utf8.count > maximo - 4 ? String(una.prefix(maximo)) + "…" : una
    }
}

/// Qué espera el programa de la persona.
enum MotivoEspera: String, CaseIterable, Sendable {
    case permiso, pregunta, cuenta
}

extension EstadoPrograma {
    /// Lo mismo, para quien lleva las tareas.
    var deTarea: SesionDeTarea.Senal? {
        switch self {
        case .sinSenal: nil
        case .libre: .libre
        case .trabajando: .trabajando
        case .terminado: .terminado
        case .error: .error
        case .espera(.permiso, _): .esperaPermiso
        case .espera(.pregunta, _): .esperaPregunta
        case .espera(.cuenta, _): .esperaCuenta
        }
    }
}

/// Qué programa se abre, con qué y dónde. Son argumentos sueltos, no una línea de terminal: nada que escriba la persona se
/// interpreta como una orden.
struct OrdenTerminal: Equatable, Sendable {
    /// macOS no arranca un programa con más de 1 MB entre argumentos y entorno.
    static let maximoEncargo = 900_000

    let sesion: UUID
    let ejecutable: URL
    let argumentos: [String]
    /// Completo (`EntornoTerminal`).
    let entorno: [String: String]
    let carpeta: URL
    /// Puede dibujar su propia pantalla. Solo OMP: cualquier archivo podría escribir en el terminal la secuencia que la abre.
    var nativo = false

    /// OMP con el modelo, la conversación y el permiso de `datos`. Con el mismo identificador sigue donde estaba, aunque cambie
    /// el modelo. `ajustes` es el archivo con los de Brida, solo para esta vez. `sinExtensiones`: la carpeta trae las suyas, que
    /// se ejecutarían nada más abrir. `herramientas`: la que da las de Brida, que entra igual.
    static func omp(_ datos: DatosSesion, encargo: String?, ejecutable: URL, ajustes: URL, sinExtensiones: Bool = false,
                    herramientas: URL? = nil, entorno: [String: String] = [:]) -> OrdenTerminal {
        var argumentos = ["--config=\(ajustes.path)", "--model=local-mcode/\(datos.modelo)",
                          "--session-id=\(datos.id.uuidString.lowercased())",
                          "--approval-mode=\(datos.pregunta ? "always-ask" : "yolo")"]
        if sinExtensiones { argumentos.append("--no-extensions") }
        if let herramientas { argumentos.append("--extension=\(herramientas.path)") }
        if let encargo = encargo?.trimmingCharacters(in: .whitespacesAndNewlines), !encargo.isEmpty {
            // Tras `--` nada es una opción, y con un espacio delante «@algo» no se toma por un archivo.
            argumentos += ["--", encargo.hasPrefix("@") ? " " + encargo : encargo]
        }
        return OrdenTerminal(sesion: datos.id, ejecutable: ejecutable, argumentos: argumentos, entorno: entorno,
                             carpeta: URL(filePath: datos.carpeta, directoryHint: .isDirectory), nativo: true)
    }

    /// El programa de una tarea. Lo abre `brida`, en su copia: ni el encargo ni el modelo pasan por aquí.
    static func tarea(_ datos: DatosSesion, brida: URL, entorno: [String: String] = [:]) -> OrdenTerminal {
        OrdenTerminal(sesion: datos.id, ejecutable: brida,
                      argumentos: ["agentes", "tareas", "abrir", datos.id.uuidString.lowercased()], entorno: entorno,
                      carpeta: URL(filePath: datos.carpeta, directoryHint: .isDirectory), nativo: !datos.deCuenta)
    }

    /// Un programa de la persona, con su cuenta y sus ajustes. Lo abre `brida`, que solo le pide que avise de cómo va, y pasa a ser él.
    static func deCuenta(_ datos: DatosSesion, encargo: String?, brida: URL, entorno: [String: String] = [:]) -> OrdenTerminal {
        var argumentos = ["agentes", "cuentas", "abrir", datos.id.uuidString.lowercased(), datos.con.rawValue]
        if datos.pregunta { argumentos.append("--pregunta") }
        if let encargo = encargo?.trimmingCharacters(in: .whitespacesAndNewlines), !encargo.isEmpty { argumentos += ["--", encargo] }
        return OrdenTerminal(sesion: datos.id, ejecutable: brida, argumentos: argumentos, entorno: entorno,
                             carpeta: URL(filePath: datos.carpeta, directoryHint: .isDirectory))
    }
}
