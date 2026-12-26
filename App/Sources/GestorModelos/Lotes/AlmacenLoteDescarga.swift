//
//  AlmacenLoteDescarga.swift — lo que falta para usar algo que aún no está instalado
//
//  Un lote junta sus piezas, su tamaño y sus condiciones de uso, y las
//  descarga con una sola confirmación por la cola de siempre. Cada lote tiene
//  un único almacén: al volver a la pantalla se ve la descarga en marcha.
//

import Foundation
import GestorModelosCore
import Observation

/// Los lotes que ofrece la app; cada uno lo describe `lotes.py`.
enum LoteBrida {
    static let fish = "fish-realtime"
    /// La voz del Asistente y, si no hay ninguno, un modelo de dictado.
    static let vozAsistente = "sherry-voz"
    /// SherryOmni entera, para conversar sin el Asistente.
    static let sherry = "sherry-entera"
    static let magenta = "magenta-rt"
    /// El modelo oficial de una plantilla con sus componentes.
    static func plantilla(_ plantilla: PlantillaRecursoGenerar) -> String { "plantilla:\(plantilla.referencia)" }
    /// Los pesos de un motor propio son un lote con el nombre de su plantilla; los de ComfyUI los dice su modelo oficial.
    static func plantilla(_ plantilla: Plantilla3D) -> String {
        plantilla.motor == "comfyui" ? "plantilla:\(plantilla.referencia)" : plantilla.id
    }
}

@Observable
@MainActor
final class AlmacenLoteDescarga {
    let lote: String
    private(set) var respuesta: RespuestaComponentes?
    private(set) var trabajos: [SeguimientoComponenteEstudio] = []
    private(set) var ocupado = false
    private(set) var error: String?

    private let cliente: BackendCliente
    private let firmador: any FirmadorConfirmacionesBrida
    private let pausa: Duration
    /// Instala el motor que usa el lote si aún no está, con su propia propuesta y su firma.
    private let motor: AlmacenInstalacionMotor
    private(set) var seguimiento: Task<Void, Never>?

    private static var compartidos: [String: AlmacenLoteDescarga] = [:]

    static func compartido(_ lote: String) -> AlmacenLoteDescarga {
        if let existente = compartidos[lote] { return existente }
        let nuevo = AlmacenLoteDescarga(lote: lote)
        compartidos[lote] = nuevo
        return nuevo
    }

    init(lote: String, cliente: BackendCliente = BackendCliente(),
         firmador: any FirmadorConfirmacionesBrida = FirmaBrida.compartida,
         motor: AlmacenInstalacionMotor? = nil, pausa: Duration = .milliseconds(850)) {
        self.lote = lote
        self.cliente = cliente
        self.firmador = firmador
        self.pausa = pausa
        self.motor = motor ?? AlmacenInstalacionMotor(firmador: firmador)
    }

    static func nombre(motor id: String) -> String { PresentacionEvento.motorPresentado(id) ?? id }

    var completo: Bool { respuesta?.estado == .completo }
    /// Se sabe que falta algo; sin respuesta todavía, no se sabe.
    var falta: Bool { descargando || respuesta?.faltan.isEmpty == false || respuesta?.motorFalta != nil }
    /// La propuesta del motor que falta, tal como se va a firmar.
    var motorPropuesto: RespuestaInstalacionDetalle? { motor.propuesta }
    var instalandoMotor: Bool { motor.fase == .ejecutando }
    var descargando: Bool { instalandoMotor || trabajos.contains { !$0.terminado } }
    var sePuedeDescargar: Bool {
        guard let respuesta, respuesta.estado == .preparado, !ocupado, !descargando else { return false }
        if respuesta.motorFalta != nil, motor.fase != .preparado || motor.propuesta?.veto != nil { return false }
        guard !respuesta.faltan.isEmpty else { return respuesta.motorFalta != nil }
        return respuesta.grupoId?.isEmpty == false && respuesta.confirmacion?.huella?.isEmpty == false
    }

    /// Nada de lo que falta pide aceptar condiciones ni limita su uso: con lo que ya ha pulsado la persona, basta.
    var puedeEmpezarSola: Bool {
        sePuedeDescargar && error == nil && respuesta?.condiciones.allSatisfy { $0.usoComercial == .libre && !$0.acceso } == true
    }

    func comprobar() async {
        guard !ocupado, !descargando else { return }
        ocupado = true
        defer { ocupado = false }
        await leer()
    }

    /// La persona ha pulsado «Descargar» con el tamaño y las condiciones delante.
    func descargar() async {
        guard sePuedeDescargar else { return }
        ocupado = true
        defer { ocupado = false }
        error = nil
        if let id = respuesta?.motorFalta { await instalar(motor: id) }
        guard error == nil else { return }
        guard let grupo = respuesta?.grupoId, let huella = respuesta?.confirmacion?.huella else {
            seguimiento = Task { [weak self] in await self?.seguir() }
            return
        }
        do {
            let accion = AccionFirmableBrida.generarComponentes.rawValue
            let firma = try await firmador.firmar(accion: accion, huella: huella,
                                                  confirmacion: .trasClicExplicito(accion: accion, huella: huella))
            let aceptada = try await cliente.confirmarComponentes(grupoId: grupo, huella: huella, firma: firma)
            trabajos = SeguimientoComponenteEstudio.desde(aceptada)
            seguimiento = Task { [weak self] in await self?.seguir() }
        } catch {
            self.error = AlmacenEstudio.mensajeErrorComponentes(error)
            // La confirmación vale una vez: para repetir hace falta otra.
            respuesta = nil
        }
    }

    /// La misma pulsación aprueba el motor, con la versión y el origen que ya enseña el panel: se firma esa propuesta y ninguna
    /// otra. Uno frenado se decide en Motores.
    private func instalar(motor id: String) async {
        if motor.fase == .preparado, motor.propuesta?.veto == nil, let huella = motor.propuesta?.confirmacion?.huella {
            let accion = AccionFirmableBrida.motorInstalar.rawValue
            await motor.confirmar(confirmacion: .trasClicExplicito(accion: accion, huella: huella))
        }
        if motor.fase != .ejecutando, motor.fase != .terminal {
            error = motor.errorTexto ?? TextosZona02c.t("lote.motor-no-instalado", Self.nombre(motor: id))
            motor.cerrar()
        }
    }

    private func leer() async {
        do {
            let leida = try await cliente.resolverLote(lote)
            respuesta = leida
            error = if case let .fallo(_, mensaje) = leida.error { ErrorLegible.legible(mensaje) } else { nil }
            // Antes de ofrecer nada: lo que se aprueba es lo que se ve.
            if error == nil, let id = leida.motorFalta {
                await motor.preparar(id)
                if motor.fase != .preparado { error = motor.errorTexto ?? TextosZona02c.t("lote.motor-no-instalado", Self.nombre(motor: id)) }
            }
        } catch {
            respuesta = nil
            self.error = AlmacenEstudio.mensajeErrorComponentes(error)
        }
    }

    private func seguir() async {
        while !Task.isCancelled, descargando {
            for indice in trabajos.indices where !trabajos[indice].terminado {
                do {
                    trabajos[indice].aplicar(try await cliente.estadoEjecucion(jobId: trabajos[indice].id))
                } catch {
                    trabajos[indice].error = AlmacenEstudio.mensajeErrorComponentes(error)
                }
            }
            if descargando { try? await Task.sleep(for: pausa) }
        }
        guard !Task.isCancelled else { return }
        let fallo = motor.job.flatMap { $0.estado == "completado" ? nil : respuesta?.motorFalta }
        motor.cerrar()
        await leer()
        if let fallo, respuesta?.motorFalta == fallo {
            error = TextosZona02c.t("lote.motor-no-instalado", Self.nombre(motor: fallo))
        }
        if completo { trabajos = [] }
    }

#if !BRIDA_SIN_CAPTURAS
    /// Solo para capturas: respuesta sintética, sin backend.
    func sembrar(_ respuesta: RespuestaComponentes?) { self.respuesta = respuesta }
#endif
}
