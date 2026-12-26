//
//  AlmacenDescargas+Observacion.swift — progreso acotado y velocidad
//
//  El observador solo corre mientras la ventana está activa, la sección está
//  visible y hay trabajos en curso; se detiene al terminar, al ocultarse la ventana o al salir la vista.
//  No tiene tope de tiempo: sigue mientras el estado no sea final, con la
//  misma espera entre lecturas.
//  Nunca hay Timer ni sondeo en reposo. La velocidad se deriva de dos lecturas
//  de bytes, no se inventa cuando no hay muestra previa.
//

import Foundation
import GestorModelosCore

extension AlmacenDescargas {
    /// La app y la vista actualizan esta bandera desde `scenePhase`. Volver al
    /// foco solo reanuda la observación si la sección Descargas está visible.
    public func alCambiarEscena(_ activa: Bool) {
        escenaActiva = activa
        if puedeObservar, hayTrabajosActivos {
            iniciarObservador()
        } else if !puedeObservar {
            detenerObservador()
        }
    }

    /// `onAppear` de la sección: queda visible y observa si la ventana está activa.
    public func alMostrarVista(escenaActiva activa: Bool) {
        vistaVisible = true
        alCambiarEscena(activa)
    }

    /// `onDisappear` de la sección: nada vuelve a observar hasta que reaparezca.
    public func alOcultarVista() {
        vistaVisible = false
        detenerObservador()
    }

    func iniciarObservador() {
        detenerObservador()
        // Capturas con semilla: la muestra es fija y no debe pisarse con la cola viva.
        guard !conSemilla else { return }
        observador = Task { [weak self] in
            guard let self else { return }
            // Acotado por condiciones, no por tiempo: termina al cancelarse la
            // tarea, al ocultarse la ventana o al llegar a un estado final.
            while !Task.isCancelled {
                try? await Task.sleep(for: self.intervaloObservacion)
                if Task.isCancelled { return }
                guard self.puedeObservar, self.hayTrabajosActivos else { return }
                await self.refrescarColaSilenciosa()
                await self.consultarTrabajo()
                await self.consultarVerificacion()
            }
        }
    }

    func detenerObservador() {
        observador?.cancel()
        observador = nil
    }

    /// Velocidad por job a partir del delta de bytes entre dos lecturas.
    func actualizarVelocidades() {
        let ahora = ahora()
        for descarga in cola {
            registrarMuestra(id: descarga.id, bytes: descarga.bytesHechos ?? 0, fecha: ahora)
        }
    }

    func actualizarVelocidades(_ salida: RespuestaEjecucion) {
        guard let jobId = salida.jobId else { return }
        let bytes = salida.archivos.reduce(0) { $0 + $1.bytesHechos }
        registrarMuestra(id: jobId, bytes: bytes, fecha: ahora())
    }

    private func registrarMuestra(id: String, bytes: Int, fecha: Date) {
        _ = progresoDe(id)
        if let anterior = muestras[id] {
            let segundos = fecha.timeIntervalSince(anterior.fecha)
            if segundos > 0, bytes >= anterior.bytes {
                progresoDe(id).velocidad = Double(bytes - anterior.bytes) / segundos
            }
        }
        muestras[id] = MuestraVelocidad(bytes: bytes, fecha: fecha)
    }

    // MARK: - Ayudas puras

    public static func entrada(desde plan: RespuestaPlan) -> EntradaPlanCatalogo {
        let valor = plan.entrada.valor ?? ""
        // El archivo fijado por el plan (la cuantización elegida) viaja con la
        // entrada. Sin él, reintentar o volver a preparar podía elegir otra
        // cuantización distinta de la que la persona confirmó.
        return plan.entrada.origen == "civitai"
            ? .civitai(modelo: valor, version: plan.referencia.civitai?.versionId, archivo: nil)
            : .hf(repo: valor, revision: plan.referencia.hf?.revision, archivo: plan.referencia.hf?.archivo)
    }

    public static var textoConfirmacionRechazada: String { TextosZona02a.t("descargas.confirmacion-rechazada") }

    static func texto(_ error: Error) -> String {
        if let backend = error as? ErrorBackend {
            if case .confirmacionInvalida = backend { return textoConfirmacionRechazada }
            if case let .fallo(codigo, _) = backend, codigo == ErrorBackend.codigoConfirmacion || codigo == "firma" {
                return textoConfirmacionRechazada
            }
        }
        if let backend = error as? ErrorBackend, case let .fallo(_, mensaje) = backend {
            return ErrorLegible.legible(mensaje, respaldo: TextosZona02a.t("descargas.lectura-fallo"))
        }
        if case let ErrorCatalogo.fallo(_, mensaje) = error { return ErrorLegible.legible(mensaje) }
        if let runner = error as? RunnerError {
            switch runner {
            case .tiempoAgotado: return TextosZona02a.t("descargas.lectura-tardanza")
            case .cancelado: return TextosZona02a.t("descargas.lectura-cancelada")
            case .contratoInvalido: return TextosZona02a.t("descargas.respuesta-formato")
            case .codigoSalida(let codigo): return TextosZona02a.t("descargas.lectura-codigo", String(codigo))
            default: return TextosZona02a.t("descargas.operacion-no-completada")
            }
        }
        return TextosZona02a.t("descargas.operacion-no-completada")
    }
}
