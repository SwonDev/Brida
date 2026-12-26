//
//  AlmacenActualizacionesElemento.swift — estado de actualizaciones por elemento
//
//  Una lectura barata del inventario (motores, runtimes, nodos y modelos), la
//  comprobación de metadatos y el ciclo preparar → confirmar → aplicar. La app
//  nunca recompone el plan: conserva los bytes de la preparación y les añade la
//  confirmación (y la firma de Brida cuando el backend la exige). El progreso se
//  consulta solo mientras hay una operación viva; en reposo no hay sondeo.
//

import Foundation
import GestorModelosCore
import Observation

/// Acción manual sobre un elemento. `activar`/`desactivar` solo existen en nodos.
enum AccionActualizacionElemento: String, Sendable, CaseIterable {
    case actualizar, revertir, activar, desactivar

    var titulo: String {
        switch self {
        case .actualizar: TextosZona02a.t("zona02a.almacenactualizacioneselementosw.001")
        case .revertir: TextosZona02a.t("zona02a.almacenactualizacioneselementosw.002")
        case .activar: TextosZona02a.t("zona02a.almacenactualizacioneselementosw.003")
        case .desactivar: TextosZona02a.t("zona02a.almacenactualizacioneselementosw.004")
        }
    }
}

@Observable
@MainActor
final class AlmacenActualizacionesElemento {
    enum Fase: Equatable {
        case inicial, cargando, listo, vacio
        case error(String)
    }

    enum FaseOperacion: Equatable {
        case inactiva, trabajando, preparada, terminada
        case error(String)

        var trabajando: Bool { self == .trabajando }

        var esError: Bool {
            if case .error = self { return true }
            return false
        }
    }

    enum FasePolitica: Equatable {
        case inactiva, guardando, esperandoConfirmacion, terminada
        case error(String)
    }

    let cliente: BackendCliente
    let firmador: any FirmadorConfirmacionesBrida
    /// Solo en la app de pruebas: el backend honra la marca dentro de su aislamiento.
    let simulacion: Bool
    /// Backend simulado: no se firma (el aislamiento de pruebas no tiene claves registradas).
    let usaSimulacion: Bool

    private(set) var elementos: [ElementoActualizable] = []
    /// La vista que usa el almacén: el inventario llega completo y se acota aquí.
    private(set) var categoria: CategoriaElementoActualizable?
    private(set) var fase: Fase = .inicial
    private(set) var comprobando = false
    private(set) var ultimaComprobacion: String?
    private(set) var problemas: [ProblemaComprobacionElemento] = []
    private(set) var errorTexto: String?

    private(set) var fasePreparacion: FaseOperacion = .inactiva
    private(set) var preparacion: RespuestaPrepararElemento?
    private(set) var elementoPreparado: String?
    private(set) var accionPreparada: AccionActualizacionElemento?
    private(set) var errorPreparacion: String?
    private var preparacionCruda: Data?

    private(set) var faseAplicacion: FaseOperacion = .inactiva
    private(set) var resultado: RespuestaAplicarElemento?
    private(set) var progreso: RespuestaProgresoElemento?
    private(set) var aplicandoElemento: String?
    private(set) var errorAplicacion: String?
    private(set) var cancelacionPedida = false
    private(set) var errorCancelacion: String?

    private(set) var politicaGlobal: PoliticaGlobalActualizaciones?
    private(set) var fasePolitica: FasePolitica = .inactiva
    private(set) var errorPolitica: String?
    private(set) var confirmacionPolitica: RespuestaCanalElemento?
    private(set) var elementoPolitica: String?

    private(set) var historiales: [String: [SnapshotElementoActualizacion]] = [:]
    private(set) var historialCargando: String?
    private(set) var errorHistorial: String?

    private var tareaProgreso: Task<Void, Never>?

    @ObservationIgnored private var leyendo = false

    init(cliente: BackendCliente = BackendCliente(),
         firmador: any FirmadorConfirmacionesBrida = FirmaBrida.compartida,
         simulacion: Bool = ArgumentosCaptura.simularActualizaciones()) {
        self.cliente = cliente
        self.firmador = firmador
        self.simulacion = simulacion
        usaSimulacion = simulacion
    }

    // MARK: Lectura

    func cargar(_ categoria: CategoriaElementoActualizable? = nil) async {
        if leyendo { return }
        leyendo = true
        defer { leyendo = false }
        // Lo ya leído de esta categoría sigue a la vista mientras llega lo nuevo.
        if elementos.isEmpty || self.categoria != categoria { fase = .cargando }
        self.categoria = categoria
        errorTexto = nil
        do {
            let respuesta = try await cliente.elementosActualizables(categoria)
            aplicarInventario(respuesta)
        } catch {
            fase = .error(Self.texto(error, que: TextosZona02a.t("zona02a.almacenactualizacioneselementosw.005")))
        }
    }

    /// Relee sin mover el estado visible: tras aplicar, la fila cambia de versión.
    func refrescar(_ categoria: CategoriaElementoActualizable? = nil) async {
        guard let respuesta = try? await cliente.elementosActualizables(categoria) else { return }
        aplicarInventario(respuesta, moverFase: fase == .inicial || fase == .vacio)
    }

    private func aplicarInventario(_ respuesta: RespuestaElementosActualizables, moverFase: Bool = true) {
        if case let .fallo(_, mensaje) = respuesta.error {
            if moverFase { fase = .error(ErrorLegible.legible(mensaje)) }
            errorTexto = ErrorLegible.legible(mensaje)
            return
        }
        // El backend entrega todas las categorías en `comprobar`; la vista solo
        // pinta la suya y el estado vacío no debe mentir sobre las demás.
        elementos = categoria.map { buscada in
            respuesta.elementos.filter { $0.categoria == buscada }
        } ?? respuesta.elementos
        if moverFase { fase = elementos.isEmpty ? .vacio : .listo }
        errorTexto = nil
    }

    /// Comprueba la última versión del canal. Es la lectura de red; nunca aplica.
    func comprobar(_ categoria: CategoriaElementoActualizable? = nil) async {
        guard !comprobando else { return }
        comprobando = true
        errorTexto = nil
        defer { comprobando = false }
        do {
            let respuesta = try await cliente.comprobarElementos(categoria)
            aplicarInventario(respuesta)
            ultimaComprobacion = respuesta.comprobado
            problemas = respuesta.problemas
            if case let .fallo(_, mensaje) = respuesta.error {
                errorTexto = ErrorLegible.legible(mensaje)
            }
        } catch {
            errorTexto = Self.texto(error, que: TextosZona02a.t("zona02a.almacenactualizacioneselementosw.006"))
        }
    }

    func elemento(_ id: String) -> ElementoActualizable? {
        elementos.first { $0.id == id }
    }

    func elementos(de categoria: CategoriaElementoActualizable) -> [ElementoActualizable] {
        elementos.filter { $0.categoria == categoria }
    }

    // MARK: Preparar y aplicar

    /// Prepara la acción y deja visible el impacto. Devuelve `true` si hay algo que confirmar.
    @discardableResult
    func preparar(_ elemento: ElementoActualizable, accion: AccionActualizacionElemento = .actualizar) async
        -> Bool
    {
        guard !fasePreparacion.trabajando, !faseAplicacion.trabajando else { return false }
        fasePreparacion = .trabajando
        errorPreparacion = nil
        preparacion = nil
        preparacionCruda = nil
        elementoPreparado = elemento.id
        accionPreparada = accion
        resultado = nil
        errorAplicacion = nil
        faseAplicacion = .inactiva
        progreso = nil
        do {
            let (respuesta, cruda) = try await cliente.prepararElemento(
                elemento.id, accion: accion.rawValue, simulacion: simulacion)
            preparacion = respuesta
            preparacionCruda = cruda
            if case let .fallo(_, mensaje) = respuesta.error {
                fasePreparacion = .error(ErrorLegible.legible(mensaje))
                errorPreparacion = ErrorLegible.legible(mensaje)
                return false
            }
            guard respuesta.estado == "preparado", respuesta.confirmacion != nil else {
                let motivo = respuesta.detalle ?? Self.estadoSinAccion(respuesta.estado)
                fasePreparacion = .error(motivo)
                errorPreparacion = motivo
                return false
            }
            fasePreparacion = .preparada
            return true
        } catch {
            let texto = Self.texto(error, que: TextosZona02a.t("zona02a.almacenactualizacioneselementosw.007", String(describing: (accion.rawValue))))
            fasePreparacion = .error(texto)
            errorPreparacion = texto
            return false
        }
    }

    /// Confirma la preparación exacta y aplica. La firma solo viaja si el backend está en modo obligatorio.
    func confirmar(confirmacion humana: ConfirmacionHumana?) async {
        guard fasePreparacion == .preparada,
              let cruda = preparacionCruda, let prep = preparacion,
              let accion = accionPreparada, let huella = prep.confirmacion?.huella, !huella.isEmpty,
              !faseAplicacion.trabajando
        else { return }
        faseAplicacion = .trabajando
        aplicandoElemento = prep.elemento
        errorAplicacion = nil
        resultado = nil
        progreso = nil
        cancelacionPedida = false
        errorCancelacion = nil
        let accionFirma = Self.accionFirma(categoria: prep.categoria, accion: accion)
        var firma: DatosFirmaBrida?
        if !usaSimulacion {
            do {
                firma = try await firmador.firmar(accion: accionFirma, huella: huella, confirmacion: humana)
            } catch {
                faseAplicacion = .error(TextosZona02a.t("zona02a.almacenactualizacioneselementosw.008"))
                errorAplicacion = TextosZona02a.t("zona02a.almacenactualizacioneselementosw.008")
                return
            }
        }
        guard let cuerpo = Self.cuerpoConfirmado(cruda, huella: huella, firma: firma) else {
            faseAplicacion = .error(TextosZona02a.t("zona02a.almacenactualizacioneselementosw.009"))
            errorAplicacion = TextosZona02a.t("zona02a.almacenactualizacioneselementosw.009")
            return
        }
        iniciarProgreso(prep.elemento)
        let cliente = self.cliente
        let tarea = Task { try await cliente.aplicarElemento(cuerpo) }
        defer {
            tareaProgreso?.cancel()
            tareaProgreso = nil
            aplicandoElemento = nil
        }
        do {
            let respuesta = try await tarea.value
            resultado = respuesta
            if case let .fallo(_, mensaje) = respuesta.error {
                errorAplicacion = ErrorLegible.legible(mensaje)
                faseAplicacion = respuesta.revertido ? .terminada : .error(ErrorLegible.legible(mensaje))
            } else {
                faseAplicacion = .terminada
            }
            fasePreparacion = .terminada
        } catch {
            errorAplicacion = Self.texto(error, que: TextosZona02a.t("zona02a.almacenactualizacioneselementosw.029"))
            faseAplicacion = .error(errorAplicacion ?? TextosZona02a.t("zona02a.almacenactualizacioneselementosw.030"))
        }
        if let ultimo = try? await cliente.progresoElemento(prep.elemento) { progreso = ultimo }
        await refrescar(prep.categoria.flatMap(CategoriaElementoActualizable.init(rawValue:)))
        await cargarHistorial(prep.elemento)
    }

    func cancelarOperacion() async {
        guard let elemento = aplicandoElemento, !cancelacionPedida else { return }
        cancelacionPedida = true
        errorCancelacion = nil
        do {
            progreso = try await cliente.cancelarElemento(elemento)
        } catch {
            // Sin respuesta no se está cancelando nada: el botón vuelve y se dice por qué.
            cancelacionPedida = false
            errorCancelacion = TextosZona02a.t("zona02a.almacenappautopilotoswift.015", ErrorLegible.causaEnFrase(error))
        }
    }

    func descartarPreparacion() {
        guard !faseAplicacion.trabajando else { return }
        fasePreparacion = .inactiva
        preparacion = nil
        preparacionCruda = nil
        elementoPreparado = nil
        accionPreparada = nil
        errorPreparacion = nil
    }

    func limpiarResultado() {
        guard !faseAplicacion.trabajando else { return }
        faseAplicacion = .inactiva
        resultado = nil
        errorAplicacion = nil
        progreso = nil
        cancelacionPedida = false
    }

    private func iniciarProgreso(_ elemento: String) {
        tareaProgreso?.cancel()
        let cliente = self.cliente
        tareaProgreso = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(350))
                guard let self, self.aplicandoElemento == elemento, self.faseAplicacion.trabajando else { return }
                if let respuesta = try? await cliente.progresoElemento(elemento) {
                    self.progreso = respuesta
                }
            }
        }
    }

    // MARK: Canal y política

    /// Cambia el canal del elemento. Un canal distinto retira la autorización anterior.
    @discardableResult
    func cambiarCanal(_ elemento: ElementoActualizable, canal: CanalElementoActualizable,
                      fijada: String? = nil) async -> Bool
    {
        guard !guardandoPolitica else { return false }
        fasePolitica = .guardando
        errorPolitica = nil
        confirmacionPolitica = nil
        elementoPolitica = elemento.id
        do {
            let entrada = EntradaActualizacionesElemento(elemento: elemento.id, canal: canal.rawValue,
                                                         fijada: canal == .fijado ? (fijada ?? elemento.versionInstalada) : nil)
            let respuesta = try await cliente.canalElemento(entrada)
            if case let .fallo(_, mensaje) = respuesta.error {
                fasePolitica = .error(ErrorLegible.legible(mensaje))
                errorPolitica = ErrorLegible.legible(mensaje)
                return false
            }
            fasePolitica = .terminada
            await refrescar(elemento.categoria)
            return true
        } catch {
            let texto = Self.texto(error, que: TextosZona02a.t("zona02a.almacenactualizacioneselementosw.010"))
            fasePolitica = .error(texto)
            errorPolitica = texto
            return false
        }
    }

    /// Activa el automático: el backend devuelve la huella que Brida firma UNA vez.
    @discardableResult
    func prepararAutomatico(_ elemento: ElementoActualizable) async -> Bool {
        guard !guardandoPolitica else { return false }
        fasePolitica = .guardando
        errorPolitica = nil
        confirmacionPolitica = nil
        elementoPolitica = elemento.id
        do {
            let entrada = EntradaActualizacionesElemento(elemento: elemento.id, canal: elemento.canal,
                                                         automatico: true)
            let respuesta = try await cliente.canalElemento(entrada)
            if case let .fallo(_, mensaje) = respuesta.error {
                fasePolitica = .error(ErrorLegible.legible(mensaje))
                errorPolitica = ErrorLegible.legible(mensaje)
                return false
            }
            guard respuesta.estado == "preparado", respuesta.confirmacion != nil else {
                // Ya estaba autorizada o no requiere confirmación nueva.
                confirmacionPolitica = respuesta
                fasePolitica = .terminada
                await refrescar(elemento.categoria)
                return true
            }
            confirmacionPolitica = respuesta
            fasePolitica = .esperandoConfirmacion
            return true
        } catch {
            let texto = Self.texto(error, que: TextosZona02a.t("zona02a.almacenactualizacioneselementosw.011"))
            fasePolitica = .error(texto)
            errorPolitica = texto
            return false
        }
    }

    /// Confirma el alta con la firma de Brida.
    @discardableResult
    func confirmarAutomatico(confirmacion humana: ConfirmacionHumana?) async -> Bool {
        guard fasePolitica == .esperandoConfirmacion,
              let pendiente = confirmacionPolitica,
              let elementoId = elementoPolitica,
              let huella = pendiente.confirmacion?.huella, !huella.isEmpty
        else { return false }
        fasePolitica = .guardando
        var firma: DatosFirmaBrida?
        if !usaSimulacion {
            do {
                firma = try await firmador.firmar(accion: AccionFirmableBrida.actualizacionesPolitica.rawValue,
                                                  huella: huella, confirmacion: humana)
            } catch {
                fasePolitica = .error(TextosZona02a.t("zona02a.almacenactualizacioneselementosw.012"))
                errorPolitica = TextosZona02a.t("zona02a.almacenactualizacioneselementosw.012")
                return false
            }
        }
        do {
            let entrada = EntradaActualizacionesElemento(
                elemento: elementoId, canal: pendiente.canal, automatico: true,
                confirmacion: .init(confirmado: true, huella: huella, firma: firma))
            let respuesta = try await cliente.canalElemento(entrada)
            if case let .fallo(_, mensaje) = respuesta.error {
                fasePolitica = .error(ErrorLegible.legible(mensaje))
                errorPolitica = ErrorLegible.legible(mensaje)
                return false
            }
            fasePolitica = .terminada
            confirmacionPolitica = nil
            elementoPolitica = nil
            if let categoria = elemento(elementoId)?.categoria {
                await refrescar(categoria)
            } else {
                await refrescar(nil)
            }
            return true
        } catch {
            let texto = Self.texto(error, que: TextosZona02a.t("zona02a.almacenactualizacioneselementosw.013"))
            fasePolitica = .error(texto)
            errorPolitica = texto
            return false
        }
    }

    @discardableResult
    func desactivarAutomatico(_ elemento: ElementoActualizable) async -> Bool {
        guard !guardandoPolitica else { return false }
        fasePolitica = .guardando
        errorPolitica = nil
        confirmacionPolitica = nil
        elementoPolitica = elemento.id
        do {
            let entrada = EntradaActualizacionesElemento(elemento: elemento.id, canal: elemento.canal,
                                                         automatico: false)
            let respuesta = try await cliente.canalElemento(entrada)
            if case let .fallo(_, mensaje) = respuesta.error {
                fasePolitica = .error(ErrorLegible.legible(mensaje))
                errorPolitica = ErrorLegible.legible(mensaje)
                return false
            }
            fasePolitica = .terminada
            confirmacionPolitica = nil
            await refrescar(elemento.categoria)
            return true
        } catch {
            let texto = Self.texto(error, que: TextosZona02a.t("zona02a.almacenactualizacioneselementosw.014"))
            fasePolitica = .error(texto)
            errorPolitica = texto
            return false
        }
    }

    func descartarConfirmacionPolitica() {
        guard !guardandoPolitica else { return }
        confirmacionPolitica = nil
        elementoPolitica = nil
        fasePolitica = .inactiva
    }

    // MARK: Política global

    func cargarPoliticaGlobal() async {
        if let respuesta = try? await cliente.politicaActualizaciones() {
            politicaGlobal = respuesta.global
        }
    }

    @discardableResult
    func guardarPoliticaGlobal(_ cambios: [CategoriaElementoActualizable: Bool]) async -> Bool {
        guard !guardandoPolitica else { return false }
        fasePolitica = .guardando
        errorPolitica = nil
        confirmacionPolitica = nil
        elementoPolitica = nil
        do {
            let respuesta = try await cliente.guardarPoliticaActualizaciones(cambios)
            if case let .fallo(_, mensaje) = respuesta.error {
                fasePolitica = .error(ErrorLegible.legible(mensaje))
                errorPolitica = ErrorLegible.legible(mensaje)
                return false
            }
            politicaGlobal = respuesta.global
            fasePolitica = .terminada
            await refrescar(nil)
            return true
        } catch {
            let texto = Self.texto(error, que: TextosZona02a.t("zona02a.almacenactualizacioneselementosw.015"))
            fasePolitica = .error(texto)
            errorPolitica = texto
            return false
        }
    }

    // MARK: Historial

    func cargarHistorial(_ elemento: String) async {
        guard historialCargando != elemento else { return }
        historialCargando = elemento
        errorHistorial = nil
        defer { historialCargando = nil }
        do {
            let respuesta = try await cliente.historialElemento(elemento)
            if case let .fallo(_, mensaje) = respuesta.error {
                errorHistorial = ErrorLegible.legible(mensaje)
                return
            }
            historiales[elemento] = respuesta.snapshots
        } catch {
            errorHistorial = Self.texto(error, que: TextosZona02a.t("zona02a.almacenactualizacioneselementosw.028"))
        }
    }

    func historial(_ elemento: String) -> [SnapshotElementoActualizacion]? {
        historiales[elemento]
    }

    // MARK: Apoyo

    /// Mientras se guarda no se acepta otro cambio. Una confirmación que espera no bloquea: se puede
    /// cancelar, y pedir otra cosa la sustituye.
    var guardandoPolitica: Bool {
        fasePolitica == .guardando
    }

    var hayOperacion: Bool { faseAplicacion.trabajando || fasePreparacion.trabajando }

    static func accionFirma(categoria: String?, accion: AccionActualizacionElemento) -> String {
        if accion == .revertir {
            switch categoria {
            case "motor": return AccionFirmableBrida.motorRevertir.rawValue
            case "modelo": return AccionFirmableBrida.actualizarModeloRevertir.rawValue
            default: return AccionFirmableBrida.actualizacionesRevertir.rawValue
            }
        }
        switch categoria {
        case "motor": return AccionFirmableBrida.motorInstalar.rawValue
        case "modelo": return AccionFirmableBrida.actualizarModeloEjecutar.rawValue
        case "runtime": return AccionFirmableBrida.actualizacionesRuntime.rawValue
        default: return AccionFirmableBrida.actualizacionesNodo.rawValue
        }
    }

    static func cuerpoConfirmado(_ cruda: Data, huella: String, firma: DatosFirmaBrida?) -> Data? {
        guard var objeto = try? JSONSerialization.jsonObject(with: cruda) as? [String: Any] else { return nil }
        var confirmacion = (objeto["confirmacion"] as? [String: Any]) ?? [:]
        confirmacion["confirmado"] = true
        confirmacion["huella"] = huella
        if let firma, let firmaObjeto = try? firma.objetoJSON() { confirmacion["firma"] = firmaObjeto }
        objeto["confirmacion"] = confirmacion
        return try? JSONSerialization.data(withJSONObject: objeto)
    }

    private static func estadoSinAccion(_ estado: String) -> String {
        switch estado {
        case "al_dia": TextosZona02a.t("zona02a.almacenactualizacioneselementosw.016")
        case "fijado": TextosZona02a.t("zona02a.almacenactualizacioneselementosw.017")
        case "reciente": TextosZona02a.t("zona02a.almacenactualizacioneselementosw.018")
        case "no_disponible": TextosZona02a.t("zona02a.almacenactualizacioneselementosw.019")
        case "sin_datos": TextosZona02a.t("zona02a.almacenactualizacioneselementosw.020")
        default: TextosZona02a.t("zona02a.almacenactualizacioneselementosw.021")
        }
    }

    static func texto(_ error: Error, que accion: String) -> String {
        if let backend = error as? ErrorBackend {
            switch backend {
            case let .fallo(_, mensaje):
                return TextosZona02a.t("zona02a.almacenactualizacioneselementosw.022", String(describing: (accion)), String(describing: (ErrorLegible.legible(mensaje))))
            case .datosNoValidos:
                return TextosZona02a.t("zona02a.almacenactualizacioneselementosw.023", String(describing: (accion)))
            case .confirmacionInvalida:
                return TextosZona02a.t("zona02a.almacenactualizacioneselementosw.024")
            }
        }
        if let runner = error as? RunnerError {
            switch runner {
            case .tiempoAgotado: return TextosZona02a.t("zona02a.almacenactualizacioneselementosw.025")
            case .cancelado: return TextosZona02a.t("zona02a.almacenactualizacioneselementosw.026")
            default: break
            }
        }
        return TextosZona02a.t("zona02a.almacenactualizacioneselementosw.027", String(describing: (accion)))
    }
}
