//
//  SimilaresBusqueda.swift — estado de «Buscar similares»
//
//  Lectura, no mutación: ninguna búsqueda escribe nada. El estado crece
//  mientras la indexación sigue en segundo plano (`pendientes`); al llegar a
//  cero se muestra la rejilla. Los estados `aplazado`/`error` dejan de ser
//  excepciones y se muestran con su motivo: «sin servicio» es un estado de
//  la app, no una ventana de error.

import Foundation
import GestorModelosCore

/// Opciones estáticas de una búsqueda (ámbito y límite; la consulta viaja en
/// cada llamada).
struct OpcionesSimilares: Sendable, Equatable {
    let ambitos: [String]
    let limite: Int
    let umbral: Double

    init(ambitos: [String], limite: Int = 20, umbral: Double = 0.0) {
        self.ambitos = ambitos
        self.limite = limite
        self.umbral = umbral
    }
}

/// El store: una sola búsqueda activa a la vez (la siguiente cancela la
/// anterior). El ciclo de re-llamadas corre aquí y solo avisa al panel de
/// progreso.
@Observable
@MainActor
final class BusquedaSimilares {
    enum Modo: String, Sendable, Equatable {
        case textoAImagen = "Texto a imagen"
        case imagenAImagen = "Imagen a imagen"

        var etiqueta: String {
            switch self {
            case .textoAImagen: TextosZona02e.t("app.similares.modo.textoAImagen")
            case .imagenAImagen: TextosZona02e.t("app.similares.modo.imagenAImagen")
            }
        }
    }

    enum Procedencia: String, Sendable, Equatable {
        case descripcion = "Descripción"
        case catalogo = "Miniatura del catálogo"
        case generacion = "Generación guardada"
        case imagenLocal = "Imagen local"

        var etiqueta: String {
            switch self {
            case .descripcion: TextosZona02e.t("app.similares.procedencia.descripcion")
            case .catalogo: TextosZona02e.t("app.similares.procedencia.catalogo")
            case .generacion: TextosZona02e.t("app.similares.procedencia.generacion")
            case .imagenLocal: TextosZona02e.t("app.similares.procedencia.imagenLocal")
            }
        }
    }

    enum Fase: Equatable {
        case inactivo
        case buscando
        /// `pendientes` > 0 y el backend sigue indexando en segundo plano.
        case indexando(pendientes: Int)
        case listo
        /// El servicio no respondió o no hay memoria: la búsqueda no se ejecuta.
        case aplazado(motivo: String)
        case error(mensaje: String)
    }

    private let cliente: BackendCliente
    private let opciones: OpcionesSimilares

    private(set) var fase: Fase = .inactivo
    private(set) var resultados: [FilaSimilares] = []
    private(set) var consulta: ConsultaSimilares?
    private(set) var indexadas = 0
    private(set) var nuevas = 0
    private(set) var pendientes = 0
    private(set) var modelo: String?
    private(set) var dimensiones: Int?

    /// Modo y procedencia legibles sin exponer rutas ni hashes de la consulta.
    var modoConsulta: Modo? {
        guard let consulta else { return nil }
        if case .texto = consulta { return .textoAImagen }
        return .imagenAImagen
    }

    var procedenciaConsulta: Procedencia? {
        guard let consulta else { return nil }
        switch consulta {
        case .texto: return .descripcion
        case .clave: return .catalogo
        case .jobId: return .generacion
        case .ruta: return .imagenLocal
        }
    }

    private var tarea: Task<Void, Never>?

    /// Cada llamada indexa como máximo ~15 s; el backend devuelve `pendientes`
    /// mientras quede trabajo. El límite evita que el ciclo persiga un índice
    /// que nunca termina: al acabarse se muestra el progreso y se detiene.
    private static let maximoIntentos = 20

    init(cliente: BackendCliente, opciones: OpcionesSimilares) {
        self.cliente = cliente
        self.opciones = opciones
    }

    /// Ámbitos de la búsqueda actual (solo lectura; lo usa la semilla de captura).
    var ambitosActuales: [String] { opciones.ambitos }

    var estaOcupado: Bool {
        switch fase {
        case .buscando, .indexando: return true
        default: return false
        }
    }

    /// Cancela la tarea en curso (la nueva búsqueda la reemplaza).
    func cancelar() {
        tarea?.cancel()
        tarea = nil
    }

    /// Lanza la búsqueda en segundo plano. Toda regla de input se valida en
    /// `EntradaSimilares` y aquí mismo: si no es válida, fase `error` con
    /// motivo claro, sin tocar el backend.
    func buscar(consulta: ConsultaSimilares) {
        tarea?.cancel()
        self.consulta = consulta
        self.resultados = []
        self.indexadas = 0
        self.nuevas = 0
        self.pendientes = 0
        self.modelo = nil
        self.dimensiones = nil
        self.fase = .buscando
        let opciones = self.opciones
        self.tarea = Task { [weak self] in
            await self?.bucle(consulta, opciones: opciones)
        }
    }

    /// Lógica async de una búsqueda: la usa la tarea lanzadora y los tests
    /// (que la esperan directamente para observar el resultado).
    func bucle(_ consulta: ConsultaSimilares, opciones: OpcionesSimilares) async {
        self.consulta = consulta
        self.resultados = []
        self.pendientes = 0
        self.indexadas = 0
        self.nuevas = 0
        var intento = 0
        while !Task.isCancelled {
            intento += 1
            guard let entrada = EntradaSimilares(
                consulta: consulta, ambitos: opciones.ambitos,
                limite: opciones.limite, umbral: opciones.umbral
            ) else {
                self.fase = .error(mensaje: TextosZona02c.t("similares.consulta-invalida"))
                self.tarea = nil
                return
            }
            do {
                let r = try await cliente.similares(entrada: entrada)
                if Task.isCancelled { return }
                self.resultados = r.resultados
                self.indexadas = r.indexadas ?? 0
                self.nuevas = r.nuevas ?? 0
                self.pendientes = r.pendientes ?? 0
                self.modelo = r.modelo
                self.dimensiones = r.dimensiones
                switch r.estado {
                case "ok":
                    if self.pendientes > 0, intento < Self.maximoIntentos {
                        self.fase = .indexando(pendientes: self.pendientes)
                        try? await Task.sleep(nanoseconds: 1_500_000_000)
                        continue
                    }
                    self.fase = .listo
                    self.tarea = nil
                    return
                case "aplazado":
                    self.fase = .aplazado(motivo: motivo(de: r) ?? TextosZona02c.t("similares.servicio-no-respondio"))
                    self.tarea = nil
                    return
                default:
                    let mensaje = motivo(de: r) ?? TextosZona02c.t("similares.estado-no-reconocible")
                    self.fase = .error(mensaje: mensaje)
                    self.tarea = nil
                    return
                }
            } catch {
                if Task.isCancelled { return }
                self.fase = .error(mensaje: ErrorLegible.causa(error))
                self.tarea = nil
                return
            }
        }
    }

    /// Solo en capturas (`--similares=…`): fija el resultado sintético sin
    /// tocar el backend. Nunca se invoca en uso normal.
    func fijarResultadoSemilla(json: String) {
        guard let r = try? JSONDecoder().decode(RespuestaSimilares.self, from: Data(json.utf8)) else { return }
        self.resultados = r.resultados
        self.indexadas = r.indexadas ?? 0
        self.nuevas = r.nuevas ?? 0
        self.pendientes = r.pendientes ?? 0
        self.modelo = r.modelo
        self.dimensiones = r.dimensiones
        self.consulta = Self.consultaDesde(r.consulta)
        self.fase = .listo
    }

    private static func consultaDesde(_ mapa: [String: String]?) -> ConsultaSimilares? {
        guard let mapa else { return nil }
        if let texto = mapa["texto"] { return .texto(texto) }
        if let clave = mapa["clave"] { return .clave(clave) }
        if let ruta = mapa["ruta"] { return .ruta(ruta) }
        if let jobId = mapa["job_id"] { return .jobId(jobId) }
        return nil
    }

    func fijarAplazadoSemilla(motivo: String) {
        self.resultados = []
        self.indexadas = 0
        self.nuevas = 0
        self.pendientes = 0
        self.modelo = nil
        self.dimensiones = nil
        self.consulta = nil
        self.fase = .aplazado(motivo: motivo)
    }

    func fijarErrorSemilla(mensaje: String) {
        self.resultados = []
        self.indexadas = 0
        self.nuevas = 0
        self.pendientes = 0
        self.modelo = nil
        self.dimensiones = nil
        self.consulta = nil
        self.fase = .error(mensaje: mensaje)
    }

    /// El mensaje del backend que explica aplazado/error, o `nil`.
    private func motivo(de r: RespuestaSimilares) -> String? {
        if case let .fallo(_, mensaje) = r.error, !mensaje.isEmpty { return mensaje }
        return nil
    }
}
