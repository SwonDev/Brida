//
//  FlujoAccionesModelo.swift — preparar, firmar y seguir una acción de modelo
//
//  Un solo camino para el inspector, la ficha, la tarjeta y el menú contextual:
//  preparar (sin efecto) → hoja de confirmación → firma de Brida → trabajo del
//  backend → seguimiento hasta el estado final → relectura de inventario y
//  `capacidad`.
//

import Foundation
import GestorModelosCore
import Observation

@MainActor
@Observable
final class FlujoAccionesModelo {
    let modelo: ModeloSnapshot
    var fase: FaseInteraccionAccion = .inactivo
    var solicitud: SolicitudConfirmacion?
    var resultado: ResultadoAccionModelo?
    var consultaJob: String?
    /// Motor que la persona eligió y aún no se puede usar: falta instalarlo o explicarle por qué está bloqueado.
    /// La ficha abre su instalación y, al terminar, sigue con el cambio de motor.
    var motorPorPreparar: String?
    /// Lo último que se pidió, para enseñar cómo va junto a lo que se pulsó.
    private(set) var operacion: OperacionModelo?
    /// Motores instalados desde aquí: no cambian el inventario, así que el mapa se relee al contarlos.
    private(set) var motoresInstalados = 0

    private let almacen: AlmacenApp

    init(almacen: AlmacenApp, modelo: ModeloSnapshot) {
        self.almacen = almacen
        self.modelo = modelo
    }

    private var servicio: AccionesModeloServicio {
        AccionesModeloServicio(cliente: almacen.clienteAcciones)
    }

    var textoFase: String {
        switch fase {
        case .inactivo: return ""
        case .preparando: return TextosZona02b.texto("zona02b.flujoaccionesmodeloswift.001")
        case .aplicando: return TextosZona02b.texto("zona02b.flujoaccionesmodeloswift.002")
        case .siguiendo:
            let paso = almacen.cargas[modelo.idBackend]?.paso ?? TextosZona02b.texto("zona02b.flujoaccionesmodeloswift.003")
            let accion = almacen.cargas[modelo.idBackend]?.accion == "liberar" ? TextosZona02b.texto("zona02b.flujoaccionesmodeloswift.004") : TextosZona02b.texto("zona02b.flujoaccionesmodeloswift.005")
            return TextosZona02b.texto("zona02b.flujoaccionesmodeloswift.006", [String(describing: (accion)), String(describing: (paso))])
        }
    }

    func preparar(_ operacion: OperacionModelo) async {
        guard fase == .inactivo else { return }
        fase = .preparando
        self.operacion = operacion
        resultado = nil
        consultaJob = nil
        do {
            solicitud = try await servicio.preparar(operacion, modelo: modelo)
        } catch {
            if case let .motor(motor) = operacion, case .fallo("motor_bloqueado", _)? = error as? ErrorBackend {
                motorPorPreparar = motor
                fase = .inactivo
                return
            }
            solicitud = nil
            resultado = ResultadoAccionModelo(
                operacion: operacion, modeloId: modelo.idBackend, estado: .fallo,
                detalle: TextosZona02b.texto("zona02b.flujoaccionesmodeloswift.007", [String(describing: (ErrorLegible.causaEnFrase(error)))]))
        }
        fase = .inactivo
    }

    /// El motor que faltaba ya está: se sigue con el cambio que la persona pidió, salvo que ya fuera el elegido.
    func motorInstalado() async {
        guard let motor = motorPorPreparar else { return }
        motorPorPreparar = nil
        motoresInstalados += 1
        let actual = almacen.inventario.valor?.first { $0.modelo.id == modelo.id }?.modelo ?? modelo
        guard motor != actual.motorElegido ?? actual.motor else { return }
        await preparar(.motor(motor))
    }

    func confirmar(_ confirmacion: ConfirmacionHumana) async {
        guard let solicitud, fase == .inactivo else { return }
        fase = .aplicando
        let firma: DatosFirmaBrida?
        if let accion = AccionFirmableBrida.ajuste(solicitud.operacion), let huella = solicitud.huella {
            do {
                firma = try await almacen.firmador.firmar(
                    accion: accion, huella: huella, confirmacion: confirmacion)
            } catch {
                resultado = ResultadoAccionModelo(
                    operacion: solicitud.operacion, modeloId: solicitud.modeloId, estado: .fallo,
                    detalle: TextosZona02b.texto("zona02b.flujoaccionesmodeloswift.008"))
                self.solicitud = nil
                fase = .inactivo
                return
            }
        } else {
            firma = nil
        }
        let salida = await servicio.confirmar(solicitud, firma: firma) { [almacen, id = solicitud.modeloId] in
            await almacen.releerModelo(id: id)
        }
        resultado = salida
        if salida.estado == .enCurso, let job = salida.jobId {
            // La pregunta ya está contestada: su hoja se cierra y el seguimiento, que puede durar
            // minutos, se ve donde se pulsó.
            self.solicitud = nil
            await seguir(job: job, solicitud: solicitud)
        }
        // Lo usa alguien más que cuando se preguntó: no se ha parado, y se pregunta otra vez con lo que se cortaría ahora.
        let hayQuePreguntar = [.liberar, .reiniciar].contains(solicitud.operacion)
            && resultado?.codigo == ResultadoAccionModelo.codigoEnUso
        if !hayQuePreguntar { self.solicitud = nil }
        if afectaCapacidad(solicitud.operacion) {
            await almacen.cambioMemoriaPorEvento()
        }
        fase = .inactivo
        if hayQuePreguntar {
            let negado = resultado
            await preparar(solicitud.operacion)
            // A esa misma pregunta ya ha contestado que sí: se le dice por qué no se ha hecho, en vez de repetírsela.
            if self.solicitud?.id == solicitud.id {
                self.solicitud = nil
                resultado = negado
            }
        }
    }

    /// Sigue el trabajo aceptado hasta su estado final, con un tope de tiempo.
    func seguir(job: String, solicitud: SolicitudConfirmacion) async {
        fase = .siguiendo
        await almacen.seguirCarga()
        let limite = Date().addingTimeInterval(600)
        while Date() < limite {
            try? await Task.sleep(for: .seconds(2))
            if Task.isCancelled { break }
            do {
                let trabajo = try await almacen.clienteAcciones.seguirTrabajo(jobId: job)
                await almacen.leerEstadoCargas()
                if let final = servicio.resultado(
                    deTrabajo: trabajo, operacion: solicitud.operacion, modeloId: solicitud.modeloId) {
                    resultado = final
                    consultaJob = TextosZona02b.texto("zona02b.flujoaccionesmodeloswift.009", [String(describing: (trabajo.estado.rawValue))])
                    await almacen.refrescarTrasCarga()
                    return
                }
            } catch {
                // Un fallo de lectura puntual no cancela el seguimiento: el trabajo sigue en el backend.
            }
        }
        resultado = ResultadoAccionModelo(
            operacion: solicitud.operacion, modeloId: solicitud.modeloId, estado: .sinEfecto,
            detalle: TextosZona02b.texto("zona02b.flujoaccionesmodeloswift.010"),
            jobId: job)
    }

    func consultar(_ job: String) async {
        do {
            let estado = try await almacen.clienteAcciones.estadoTrabajo(jobId: job)
            consultaJob = TextosZona02b.texto("zona02b.flujoaccionesmodeloswift.011", [String(describing: (estado.estado.rawValue))])
        } catch {
            consultaJob = TextosZona02b.texto("zona02b.flujoaccionesmodeloswift.012")
        }
    }

    private func afectaCapacidad(_ operacion: OperacionModelo) -> Bool {
        switch operacion {
        // Las capas en la GPU cambian dónde vive la memoria del modelo: se refresca la previsión.
        case .cargar, .liberar, .reiniciar, .contexto, .capasGPU: true
        case .probar, .razonamiento, .motor, .flashAttention: false
        }
    }
}
