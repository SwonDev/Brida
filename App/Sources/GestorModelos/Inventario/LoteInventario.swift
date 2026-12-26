//
//  LoteInventario.swift — operaciones por lote sobre la selección del Inventario
//
//  Un lote prepara cada elemento antes de pedir nada: el impacto de disco, la
//  huella de carga o la disponibilidad de favoritos. Después muestra UNA sola
//  confirmación con todos los elementos y sus bloqueos, y ejecuta uno a uno con
//  un resultado propio. Un fallo no oculta los éxitos ni toca a los no
//  seleccionados. El motor real usa las órdenes tipadas de siempre; aquí solo
//  se orquesta el orden, el progreso y la cancelación.
//

import Foundation
import GestorModelosCore
import Observation

/// Operaciones que el lote sabe hacer. Ninguna acepta texto libre ni ruta de shell.
enum OperacionLote: String, CaseIterable, Sendable, Identifiable {
    case cargar, descargar, respaldar, mover, papelera, favoritoAñadir, favoritoQuitar

    var id: String { rawValue }

    var titulo: String {
        switch self {
        case .cargar: TextosZona02b.texto("zona02b.inventarioloteinventarioswift.001")
        // El glosario de la app llama «Parar» a liberar la memoria del modelo.
        case .descargar: TextosZona02b.texto("zona02b.inventarioloteinventarioswift.002")
        case .respaldar: TextosZona02b.texto("zona02b.inventarioloteinventarioswift.003")
        case .mover: TextosZona02b.texto("zona02b.inventarioloteinventarioswift.004")
        // Mismo término que la hoja de gestión de un modelo (`AlmacenGestion.titulo`).
        case .papelera: TextosZona02b.texto("zona02b.inventarioloteinventarioswift.005")
        case .favoritoAñadir: TextosZona02b.texto("zona02b.inventarioloteinventarioswift.006")
        case .favoritoQuitar: TextosZona02b.texto("zona02b.inventarioloteinventarioswift.007")
        }
    }

    /// Respaldar y mover piden una carpeta de destino antes de preparar.
    var requiereDestino: Bool { self == .respaldar || self == .mover }

    /// Cargar y descargar son órdenes de servicio firmadas por Brida.
    var firmada: Bool { self == .cargar || self == .descargar }

    var destructiva: Bool { self == .papelera }
}

/// Elemento de la selección, con lo que la lista muestra.
struct ElementoLote: Identifiable, Sendable, Equatable {
    let id: String
    let nombre: String
}

/// Resultado de preparar un elemento: se ejecuta solo si no trae bloqueo.
struct PreparacionLote: Sendable, Equatable {
    let elemento: ElementoLote
    /// Qué hará la operación con este elemento, en una línea.
    let detalle: String
    /// Efectos previstos que la hoja debe enseñar antes del clic (cargar o parar
    /// puede apagar otro modelo). Vacío cuando el detalle ya lo dice todo.
    let efectos: [String]
    /// Motivo por el que el elemento queda fuera del lote. `nil` = ejecutable.
    let bloqueo: String?
    /// Huella y acción firmable de cargar o descargar; vacías en el resto.
    let huella: String?
    let accionFirmable: String?

    init(elemento: ElementoLote, detalle: String, efectos: [String] = [], bloqueo: String?,
         huella: String?, accionFirmable: String?) {
        self.elemento = elemento
        self.detalle = detalle
        self.efectos = efectos
        self.bloqueo = bloqueo
        self.huella = huella
        self.accionFirmable = accionFirmable
    }

    /// Un elemento firmable sin huella no se puede confirmar: la hoja lo bloquea
    /// en preparación en vez de dejar que falle después del clic.
    static func bloqueoDeHuella(accionFirmable: String?, huella: String?) -> String? {
        guard accionFirmable != nil else { return nil }
        guard let huella, !huella.isEmpty else {
            return TextosZona02b.texto("zona02b.inventarioloteinventarioswift.008")
        }
        return nil
    }
}

enum EstadoElementoLote: String, Sendable, Equatable, CaseIterable {
    case pendiente, enCurso, correcto, fallido, omitido, cancelado, sinEfecto
}

struct ResultadoElementoLote: Identifiable, Sendable, Equatable {
    let elemento: ElementoLote
    let estado: EstadoElementoLote
    let detalle: String

    var id: String { elemento.id }
}

/// Recuento que muestra el resumen final. Los omitidos, cancelados y sin efecto
/// se cuentan aparte.
struct RecuentoLote: Equatable, Sendable {
    let correctos: Int
    let fallidos: Int
    let omitidos: Int
    let canceladas: Int
    /// El trabajo no terminó a tiempo: indeterminado, no un fallo.
    let sinEfecto: Int
    let pendientes: Int

    init(correctos: Int, fallidos: Int, omitidos: Int, canceladas: Int,
         sinEfecto: Int = 0, pendientes: Int) {
        self.correctos = correctos
        self.fallidos = fallidos
        self.omitidos = omitidos
        self.canceladas = canceladas
        self.sinEfecto = sinEfecto
        self.pendientes = pendientes
    }

    init(_ resultados: [ResultadoElementoLote]) {
        correctos = resultados.count { $0.estado == .correcto }
        fallidos = resultados.count { $0.estado == .fallido }
        omitidos = resultados.count { $0.estado == .omitido }
        canceladas = resultados.count { $0.estado == .cancelado }
        sinEfecto = resultados.count { $0.estado == .sinEfecto }
        pendientes = resultados.count { $0.estado == .pendiente || $0.estado == .enCurso }
    }
}

/// Órdenes reales de cada operación. El orquestador no conoce el backend: lo llama aquí.
@MainActor
protocol MotorLoteInventario: AnyObject {
    /// Calcula lo que haría la operación con un elemento, sin efecto.
    func preparar(_ operacion: OperacionLote, _ elemento: ElementoLote, destino: String?) async -> PreparacionLote
    /// Ejecuta un elemento ya preparado; `confirmacion` solo llega para operaciones firmadas.
    func ejecutar(_ operacion: OperacionLote, _ preparacion: PreparacionLote,
                  confirmacion: ConfirmacionHumana?) async -> ResultadoElementoLote
    /// Pide parar la orden en curso (trabajo de disco). Lo llama el lote al cancelar.
    func interrumpir() async
    /// Tras el último elemento: relee el catálogo una sola vez.
    func terminar(_ operacion: OperacionLote) async
    /// Ocupa la gestión individual mientras el lote prepara o ejecuta.
    func bloquearGestion()
    /// La libera al terminar o al cerrar la preparación.
    func desbloquearGestion()
}

extension MotorLoteInventario {
    /// Los motores de prueba no gestionan disco: el cerrojo es opcional para ellos.
    func bloquearGestion() {}
    func desbloquearGestion() {}
}

@MainActor
@Observable
final class LoteInventario {
    enum Fase: Equatable {
        case inactivo
        case preparando(OperacionLote)
        case lista(OperacionLote)
        case ejecutando(OperacionLote)
        case terminado(OperacionLote)
    }

    private(set) var fase: Fase = .inactivo
    private(set) var preparaciones: [PreparacionLote] = []
    /// Un resultado por elemento, en el orden de la selección. Empieza pendiente.
    private(set) var resultados: [ResultadoElementoLote] = []
    /// Copia de la preparación que ejecuta el lote: `cerrarPreparacion()` puede
    /// vaciar `preparaciones` al cerrar la hoja y lo confirmado debe seguir.
    private var preparacionesPendientes: [PreparacionLote] = []
    private(set) var cancelacionPedida = false
    private(set) var destino: String?

    private let motor: any MotorLoteInventario

    init(motor: any MotorLoteInventario) {
        self.motor = motor
    }

    /// Elementos que se pueden confirmar: los que no traen bloqueo.
    var ejecutables: [PreparacionLote] { preparaciones.filter { $0.bloqueo == nil } }

    /// Hay una preparación o una ejecución en marcha: no se puede lanzar otro lote.
    var ocupado: Bool {
        switch fase {
        case .inactivo, .terminado: false
        case .preparando, .lista, .ejecutando: true
        }
    }

    /// Operación de la confirmación pendiente o en curso.
    var operacionActual: OperacionLote? {
        switch fase {
        case .inactivo: nil
        case let .preparando(operacion), let .lista(operacion),
             let .ejecutando(operacion), let .terminado(operacion): operacion
        }
    }

    var recuento: RecuentoLote { RecuentoLote(resultados) }

    var elementoActual: ElementoLote? {
        resultados.first { $0.estado == .enCurso }?.elemento
    }

    /// Prepara todos los elementos antes de pedir confirmación. No ejecuta nada.
    func preparar(_ operacion: OperacionLote, elementos: [ElementoLote], destino: String?) async {
        guard fase == .inactivo || isTerminado else { return }
        fase = .preparando(operacion)
        motor.bloquearGestion()
        cancelacionPedida = false
        resultados = []
        preparacionesPendientes = []
        self.destino = destino
        var lista: [PreparacionLote] = []
        for elemento in elementos {
            lista.append(await motor.preparar(operacion, elemento, destino: destino))
        }
        preparaciones = lista
        fase = .lista(operacion)
    }

    /// Ejecuta los elementos ejecutables uno a uno. `marcas` lleva la confirmación
    /// humana por elemento; la crea la hoja solo al pulsar «Confirmar».
    ///
    /// El paso a `.ejecutando` ocurre en el acto, sin `await`: la hoja se cierra
    /// justo después del clic y `cerrarPreparacion()` cancelaría un lote que aún
    /// estaba en `.lista`, perdiendo la confirmación en silencio.
    @discardableResult
    func iniciarConfirmacion(marcas: [String: ConfirmacionHumana]) -> Task<Void, Never>? {
        guard case let .lista(operacion) = fase else { return nil }
        fase = .ejecutando(operacion)
        preparacionesPendientes = preparaciones
        resultados = preparaciones.map { preparacion in
            if let bloqueo = preparacion.bloqueo {
                return ResultadoElementoLote(elemento: preparacion.elemento, estado: .omitido, detalle: bloqueo)
            }
            return ResultadoElementoLote(elemento: preparacion.elemento, estado: .pendiente, detalle: preparacion.detalle)
        }
        return Task { await ejecutar(operacion, marcas: marcas) }
    }

    private func ejecutar(_ operacion: OperacionLote,
                          marcas: [String: ConfirmacionHumana]) async {
        defer { motor.desbloquearGestion() }
        for preparacion in preparacionesPendientes where preparacion.bloqueo == nil {
            let indice = resultados.firstIndex { $0.elemento.id == preparacion.elemento.id }
            guard let indice else { continue }
            if cancelacionPedida {
                resultados[indice] = ResultadoElementoLote(elemento: preparacion.elemento, estado: .cancelado,
                                                           detalle: TextosZona02b.texto("zona02b.inventarioloteinventarioswift.009"))
                continue
            }
            resultados[indice] = ResultadoElementoLote(elemento: preparacion.elemento, estado: .enCurso,
                                                       detalle: preparacion.detalle)
            let resultado = await motor.ejecutar(operacion, preparacion, confirmacion: marcas[preparacion.elemento.id])
            resultados[indice] = resultado
        }
        await motor.terminar(operacion)
        fase = .terminado(operacion)
    }

    /// Atajo para pruebas y llamadas que no cierran una hoja: inicia y espera.
    func confirmar(marcas: [String: ConfirmacionHumana]) async {
        await iniciarConfirmacion(marcas: marcas)?.value
    }

    /// Pide parar: el elemento en curso se interrumpe si puede; el resto no empieza.
    func cancelar() async {
        guard case .ejecutando = fase, !cancelacionPedida else { return }
        cancelacionPedida = true
        await motor.interrumpir()
    }

    /// Cancela la confirmación pendiente sin ejecutar nada.
    func cerrarPreparacion() {
        guard case .lista = fase else { return }
        fase = .inactivo
        preparaciones = []
        motor.desbloquearGestion()
    }

    /// Cierra el resultado y deja el lote listo para otra operación.
    func descartar() {
        guard isTerminado else { return }
        fase = .inactivo
        preparaciones = []
        preparacionesPendientes = []
        resultados = []
        destino = nil
        motor.desbloquearGestion()
    }

    private var isTerminado: Bool {
        if case .terminado = fase { return true }
        return false
    }
}
