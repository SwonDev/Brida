//
//  AlmacenInstalacionMotor.swift — flujo de `motor instalar` de instalación de
//  un motor
//
//  La propuesta no muta nada; la ejecución exige confirmación ligada a la
//  huella contenido en la propia propuesta. El job se consulta solo bajo
//  demanda y mientras está activo, con observador acotado que se cancela al
//  salir de la pantalla. Sin shell, sin staging y sin lectura directa de rutas.
//

import Foundation
import GestorModelosCore
import Observation

enum FaseInstalacionMotor: Sendable, Equatable {
    case inactivo, preparando, preparado, ejecutando, terminal, error
}

/// Un motor y la versión que la persona decidió usar.
struct DecisionMotor: Sendable, Equatable {
    let motor: String
    let version: String
}

@Observable
@MainActor
final class AlmacenInstalacionMotor {
    let ejecutor: any EjecutorBackend
    let firmador: any FirmadorConfirmacionesBrida

    var fase: FaseInstalacionMotor = .inactivo
    var propuesta: RespuestaInstalacionDetalle?
    var job: RespuestaInstalacionDetalle?
    var errorTexto: String?
    var autorizoRegresion = false
    /// El motor se compila en este Mac y macOS aún no tiene sus herramientas de desarrollo.
    private(set) var faltanHerramientasApple = false

    private var propuestaCruda: Data?
    private var observador: Task<Void, Never>?
    private var lanzando = false
    /// Cambia al pedir otro motor y al cerrar la hoja: lo que llegue de antes ya no se enseña.
    private var generacion = 0
    /// Una consulta pedida por la persona, o una solicitud de cancelación, en vuelo:
    /// un segundo clic no manda otra orden al backend.
    private(set) var consultando = false
    private(set) var cancelando = false
    /// Último motor pedido: «Reintentar» lo reutiliza aunque la propuesta fallara.
    private(set) var motorSolicitado: String?
    private(set) var versionSolicitada: String?
    /// Decisión que se está retirando, y por qué no se pudo retirar la última.
    private(set) var deshaciendo: DecisionMotor?
    private(set) var errorDecision: (decision: DecisionMotor, causa: String)?

    init(
        ejecutor: any EjecutorBackend = BackendProcessRunner(),
        firmador: any FirmadorConfirmacionesBrida = FirmaBrida.compartida
    ) {
        self.ejecutor = ejecutor
        self.firmador = firmador
    }

    /// Lectura de la propuesta oficial; nunca inicia una instalación. Con `version` se propone esa y no la última.
    func preparar(_ id: String, version: String? = nil) async {
        // El segundo clic en el mismo motor no repite la orden; otro motor sustituye al anterior.
        if fase == .preparando, motorSolicitado == id, versionSolicitada == version { return }
        detenerObservador()
        generacion += 1
        lanzando = false
        let pedida = generacion
        motorSolicitado = id
        versionSolicitada = version
        fase = .preparando
        errorTexto = nil
        faltanHerramientasApple = false
        propuesta = nil
        propuestaCruda = nil
        job = nil
        autorizoRegresion = false
        do {
            let orden = version.map { OrdenBackend.motorInstalarPropuestaVersion(motor: id, version: $0) }
                ?? .motorInstalarPropuesta(id)
            let respuesta = try await ejecutor.ejecutar(orden, jsonStdin: nil)
            guard pedida == generacion else { return }
            let detalle = try Self.decodificar(respuesta)
            if case let .fallo(codigo, mensaje) = detalle.error {
                faltanHerramientasApple = codigo == "herramientas_apple"
                throw ErrorBackend.fallo(codigo: "propuesta", mensaje: mensaje)
            }
            propuesta = detalle
            propuestaCruda = respuesta.datos
            fase = .preparado
        } catch {
            guard pedida == generacion else { return }
            errorTexto = Self.texto(error)
            fase = .error
        }
    }

    /// Confirma exactamente la propuesta mostrada: se marca `confirmado` sobre
    /// los bytes recibidos, sin recalcular ni reordenar la huella. Una propuesta con veto solo se envía si la
    /// persona eligió «Usar igualmente» después de verlo.
    func confirmar(confirmacion humana: ConfirmacionHumana?, usarIgualmente: Bool = false) async {
        guard !lanzando, fase == .preparado, propuesta?.veto == nil || usarIgualmente, let cruda = propuestaCruda,
              let bruto = try? JSONSerialization.jsonObject(with: cruda),
              var objeto = bruto as? [String: Any]
        else { return }
        guard let huella = propuesta?.confirmacion?.huella, !huella.isEmpty else {
            errorTexto = TextosZona02a.t("zona02a.almaceninstalacionmotorswift.004")
            return
        }
        let pedida = generacion
        lanzando = true
        fase = .preparando
        defer { if pedida == generacion { lanzando = false } }
        guard let firma = try? await firmador.firmar(
                accion: AccionFirmableBrida.motorInstalar.rawValue, huella: huella,
                confirmacion: humana
              ), let firmaObjeto = try? firma.objetoJSON() else {
            guard pedida == generacion else { return }
            errorTexto = TextosZona02a.t("zona02a.almaceninstalacionmotorswift.005")
            fase = .preparado
            return
        }
        guard pedida == generacion, fase == .preparando, propuestaCruda == cruda,
              propuesta?.confirmacion?.huella == huella else { return }
        var confirmacion = (objeto["confirmacion"] as? [String: Any]) ?? [:]
        confirmacion["confirmado"] = true
        confirmacion["firma"] = firmaObjeto
        confirmacion["huella"] = huella
        objeto["confirmacion"] = confirmacion
        if propuesta?.veto != nil { objeto["usar_igualmente"] = true }
        guard let stdin = try? JSONSerialization.data(withJSONObject: objeto) else { return }
        errorTexto = nil
        do {
            let respuesta = try await ejecutor.ejecutar(.motorInstalarConfirmar, jsonStdin: stdin)
            guard pedida == generacion else { return }
            let detalle = try Self.decodificar(respuesta)
            if case let .fallo(_, mensaje) = detalle.error {
                throw ErrorBackend.fallo(codigo: "confirmacion", mensaje: mensaje)
            }
            job = detalle
            fase = .ejecutando
            iniciarObservador()
        } catch {
            guard pedida == generacion else { return }
            errorTexto = Self.texto(error)
            fase = .error
        }
    }

    /// Retira la decisión de usar una versión frenada. `true` si el catálogo tiene que volver a leerse.
    func deshacer(_ decision: DecisionMotor) async -> Bool {
        guard deshaciendo == nil else { return false }
        deshaciendo = decision
        errorDecision = nil
        defer { deshaciendo = nil }
        do {
            let respuesta = try await ejecutor.ejecutar(
                .motorInstalarDeshacer(motor: decision.motor, version: decision.version), jsonStdin: nil)
            let resultado = try JSONDecoder().decode(RespuestaDeshacerDecisionMotor.self, from: respuesta.datos)
            if case let .fallo(_, mensaje) = resultado.error {
                errorDecision = (decision, ErrorLegible.legible(mensaje))
                return false
            }
            return true
        } catch {
            errorDecision = (decision, Self.texto(error))
            return false
        }
    }

    /// Consulta pedida por la persona; no crea un sondeo en reposo.
    func consultar() async {
        guard !consultando else { return }
        consultando = true
        defer { consultando = false }
        await leerEstado()
    }

    /// La usa también el observador, sin mover el botón: la persona no ha pulsado nada.
    private func leerEstado() async {
        guard let job else { return }
        guard let jobId = Self.identificador(job) else {
            errorTexto = Self.textoSinTrabajo
            fase = .error
            detenerObservador()
            return
        }
        let pedida = generacion
        do {
            let respuesta = try await ejecutor.ejecutar(.motorInstalarEstado(jobId), jsonStdin: nil)
            let detalle = try Self.decodificar(respuesta)
            // Una lectura de antes de cerrar o de cancelar no resucita el trabajo.
            guard pedida == generacion, fase != .terminal || Self.esTerminal(detalle.estado) else { return }
            self.job = detalle
            if Self.esTerminal(detalle.estado) {
                fase = .terminal
                detenerObservador()
            }
        } catch {
            errorTexto = Self.texto(error)
        }
    }

    func cancelar() async {
        guard !cancelando, let job, job.cancelable else { return }
        guard let jobId = Self.identificador(job) else {
            errorTexto = Self.textoSinTrabajo
            return
        }
        cancelando = true
        defer { cancelando = false }
        do {
            let respuesta = try await ejecutor.ejecutar(.motorInstalarCancelar(jobId), jsonStdin: nil)
            let detalle = try Self.decodificar(respuesta)
            self.job = detalle
            if Self.esTerminal(detalle.estado) {
                fase = .terminal
                detenerObservador()
            }
        } catch {
            errorTexto = Self.texto(error)
        }
    }

    /// Sin `job_id` no se envía una orden vacía al backend: la propuesta está incompleta.
    static var textoSinTrabajo: String {
        TextosZona02a.t("zona02a.almaceninstalacionmotorswift.006")
    }

    private static func identificador(_ job: RespuestaInstalacionDetalle) -> String? {
        guard let id = job.jobId, !id.isEmpty else { return nil }
        return id
    }

    func detenerObservador() {
        observador?.cancel()
        observador = nil
    }

    func cerrar() {
        detenerObservador()
        generacion += 1
        lanzando = false
        fase = .inactivo
        propuesta = nil
        propuestaCruda = nil
        job = nil
        errorTexto = nil
        autorizoRegresion = false
    }

    private func iniciarObservador() {
        detenerObservador()
        observador = Task { [weak self] in
            // Un motor grande tarda minutos: se mira mientras siga instalándose y la hoja esté abierta.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                if Task.isCancelled { return }
                guard let self, self.fase == .ejecutando else { return }
                await self.leerEstado()
            }
        }
    }

    private static func esTerminal(_ estado: String) -> Bool {
        ["completado", "fallido", "cancelado", "error"].contains(estado)
    }

    private static func decodificar(_ respuesta: RespuestaRunner) throws -> RespuestaInstalacionDetalle {
        // El backend sale con código ≠ 0 cuando no puede preparar la propuesta,
        // pero publica la causa en `error`: se decodifica igual para mostrarla.
        do { return try JSONDecoder().decode(RespuestaInstalacionDetalle.self, from: respuesta.datos) }
        catch {
            if respuesta.codigoSalida != 0 {
                throw ErrorBackend.datosNoValidos(TextosZona02a.t("zona02a.almaceninstalacionmotorswift.001", String(describing: (respuesta.codigoSalida))))
            }
            throw ErrorBackend.datosNoValidos(String(describing: error))
        }
    }

    private static func texto(_ error: Error) -> String {
        if let backend = error as? ErrorBackend {
            switch backend {
            case let .fallo(_, mensaje):
                return TextosZona02a.t("zona02a.almaceninstalacionmotorswift.007", String(describing: (ErrorLegible.legible(mensaje))))
            case .datosNoValidos:
                return TextosZona02a.t("zona02a.almaceninstalacionmotorswift.008")
            case .confirmacionInvalida:
                return TextosZona02a.t("zona02a.almaceninstalacionmotorswift.009")
            }
        }
        if let runner = error as? RunnerError {
            switch runner {
            case .tiempoAgotado: return TextosZona02a.t("zona02a.almaceninstalacionmotorswift.002")
            case .cancelado: return TextosZona02a.t("zona02a.almaceninstalacionmotorswift.003")
            default: break
            }
        }
        return TextosZona02a.t("zona02a.almaceninstalacionmotorswift.010")
    }
}
