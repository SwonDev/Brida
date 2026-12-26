//
//  AlmacenDescribirImagen.swift — estado de la hoja «Describir imagen»
//
//  Una hoja compartida por la entrada de imagen del Estudio y el detalle de la Galería:
//  describe la imagen elegida con el mlx-vlm gestionado, sin red y sin descargas (el motor
//  y los pesos los gestiona Brida). La carga se cancela cancelando la tarea — el runner
//  termina la orden y mata al ejecutor —; el error conserva su código y, si falta el
//  motor, su acción «Instalar» (flujo de `motor instalar` desatendido tras un clic
//  explícito).
//

import Foundation
import GestorModelosCore
import Observation

enum FaseDescribirImagen: Sendable, Equatable {
    case inactivo, cargando, listo, vacio, fallo
}

@Observable
@MainActor
final class AlmacenDescribirImagen {
    /// Flujo de `motor instalar` de instalación del motor que falta (lo observa
    /// la hoja).
    let instalacion: AlmacenInstalacionMotor

    private let cliente: BackendCliente
    private var tarea: Task<Void, Never>?

    private(set) var fase: FaseDescribirImagen = .inactivo
    private(set) var ruta: String?
    /// Texto editable de la descripción; llega del modelo y la persona puede editarlo.
    var texto = ""
    private(set) var errorCodigo: String?
    private(set) var errorMensaje: String?
    /// Motor que la app puede instalar por su flujo firmado cuando falta (código «motor»).
    private(set) var motorPorInstalar: String?

    init(cliente: BackendCliente = BackendCliente(),
         instalacion: AlmacenInstalacionMotor = AlmacenInstalacionMotor()) {
        self.cliente = cliente
        self.instalacion = instalacion
    }

    /// Describe `ruta`. Solo una carga a la vez; cancelar la tarea termina la orden del runner.
    func describir(_ ruta: String) {
        guard fase != .cargando else { return }
        self.ruta = ruta
        self.texto = ""
        self.errorCodigo = nil
        self.errorMensaje = nil
        self.motorPorInstalar = nil
        self.fase = .cargando
        let cliente = self.cliente
        tarea = Task { @MainActor [weak self] in
            do {
                let respuesta = try await cliente.describirImagen(ruta)
                guard !Task.isCancelled else { return }
                self?.resolver(respuesta)
            } catch {
                // Cancelada la tarea, el runner ya terminó la orden: no hay estado que mostrar.
                guard !Task.isCancelled else { return }
                self?.fallar(ErrorLegible.causa(error))
            }
        }
    }

    /// Cancela la carga en curso: termina la orden y vuelve al estado inactivo.
    func cancelar() {
        tarea?.cancel()
        tarea = nil
        guard fase == .cargando else { return }
        fase = .inactivo
        texto = ""
        errorCodigo = nil
        errorMensaje = nil
        motorPorInstalar = nil
    }

    /// «Instalar»: propuesta y confirmación por el flujo firmado `motor instalar`, con la
    /// marca del clic explícito. Al terminar, la hoja ofrece «Describir de nuevo».
    func instalar() {
        guard let motor = motorPorInstalar, !instalando else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.instalacion.preparar(motor)
            guard case .preparado = self.instalacion.fase,
                  let huella = self.instalacion.propuesta?.confirmacion?.huella,
                  !huella.isEmpty else { return }
            let humana = ConfirmacionHumana.trasClicExplicito(
                accion: AccionFirmableBrida.motorInstalar.rawValue, huella: huella)
            await self.instalacion.confirmar(confirmacion: humana)
        }
    }

    var instalando: Bool {
        switch instalacion.fase {
        case .preparando, .ejecutando: return true
        case .inactivo, .preparado, .terminal, .error: return false
        }
    }

    private func resolver(_ respuesta: RespuestaDescripcionImagen) {
        if let error = respuesta.error {
            errorCodigo = error.codigo
            errorMensaje = ErrorLegible.legible(codigo: error.codigo, mensaje: error.mensaje)
            if respuesta.accion?.accion == "instalar" {
                motorPorInstalar = respuesta.accion?.motor
            }
            // Sin texto no hay descripción: estado vacío con reintento, no un fallo genérico.
            fase = error.codigo == "salida-no-valida" ? .vacio : .fallo
            return
        }
        let limpio = respuesta.texto?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !limpio.isEmpty else {
            errorMensaje = TextosZona02a.t("zona02a.almacendescribirimagenswift.001")
            fase = .vacio
            return
        }
        texto = limpio
        fase = .listo
    }

    private func fallar(_ mensaje: String) {
        errorCodigo = nil
        errorMensaje = mensaje
        motorPorInstalar = nil
        fase = .fallo
    }
}