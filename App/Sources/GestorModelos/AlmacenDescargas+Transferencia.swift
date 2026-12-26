//
//  AlmacenDescargas+Transferencia.swift — pausa, reanudación y cancelación de filas de la cola
//
//  Cada fila de la cola tiene su `ProgresoDescarga`: una muestra nueva solo
//  invalida la fila que cambia, no la tabla entera. Mientras haya filas activas
//  se relee la cola en silencio, sin volver al estado «Cargando» ni sustituir la
//  lista si nada cambió. Todo pasa por `BackendCliente` (doble en pruebas).
//

import Foundation
import GestorModelosCore
import Observation

/// Progreso vivo de una fila de la cola: solo la velocidad cambia entre lecturas.
@Observable
@MainActor
public final class ProgresoDescarga {
    public internal(set) var velocidad: Double?

    public init(velocidad: Double? = nil) {
        self.velocidad = velocidad
    }
}

extension AlmacenDescargas {
    /// Progreso de un trabajo; se crea la primera vez que el trabajo aparece en la cola.
    func progresoDe(_ id: String) -> ProgresoDescarga {
        if let existente = progreso[id] { return existente }
        let nuevo = ProgresoDescarga()
        progreso[id] = nuevo
        return nuevo
    }

    /// Estados en los que la cola avanza sola y conviene observarla.
    static func activaEnCola(_ estado: String) -> Bool {
        ["descargando", "verificando", "en cola", "espera", "preparando", "preparacion",
         "alta", "pendiente", "probando", "prueba"].contains(estado)
    }

    public var hayFilasActivas: Bool {
        cola.contains { Self.activaEnCola($0.estado) }
    }

    /// Relectura silenciosa de la cola: no pasa por «Cargando» y no sustituye la
    /// lista si nada cambió.
    func refrescarColaSilenciosa() async {
        guard !conSemilla else { return }
        let nueva: [Descarga]
        do {
            nueva = try await cliente.colaDescargas()
        } catch {
            // La tabla conserva la última lectura; el aviso lo dice sin alarmar.
            avisoRelectura = TextosZona02a.t("zona02a.almacendescargastransferenciaswi.001")
            return
        }
        avisoRelectura = nil
        if nueva != cola { cola = nueva }
        actualizarVelocidades()
        await sincronizarAvisosDescargasEnCurso()
    }

    /// Pausa explícita por identificador: la usan la fila y la notificación, que
    /// puede llegar sin la cola cargada y no debe abrir la app para trabajar.
    public func pausarDescarga(id: String) async {
        avisoTransferencia = nil
        do {
            try await cliente.pausarDescarga(id: id)
            await refrescarColaSilenciosa()
        } catch {
            avisoTransferencia = Self.texto(error)
        }
    }

    /// Reanuda explícita por identificador, conservando los tramos ya descargados.
    public func reanudarDescarga(id: String) async {
        avisoTransferencia = nil
        guard !modoSeguroActivo else {
            avisoTransferencia = ModoSeguro.motivoBloqueo()
            return
        }
        do {
            try await cliente.reanudarDescarga(id: id)
            await refrescarColaSilenciosa()
        } catch {
            avisoTransferencia = Self.texto(error)
        }
    }

    /// Pausa la fila o la reanuda si ya está en pausa. El backend decide si la admite.
    public func pausarOReanudar(_ descarga: Descarga) async {
        await acciones.unaVez(descarga.id) {
            if descarga.estado == "pausada" {
                await reanudarDescarga(id: descarga.id)
            } else {
                await pausarDescarga(id: descarga.id)
            }
        }
    }

    /// Un aviso por descarga activa o pausada, con Pausar o Reanudar. Se
    /// actualiza solo cuando cambia el estado, no en cada relectura.
    func sincronizarAvisosDescargasEnCurso() async {
        guard AvisosSistemaBrida.disponible else { return }
        var estados: [String: String] = [:]
        for descarga in cola
        where descarga.estado == "descargando" || descarga.estado == "pausada" {
            estados[descarga.id] = descarga.estado
        }
        await NotificacionesBrida.compartidas.sincronizarDescargasEnCurso(estados)
    }

    /// Quita de la lista descargas que ya acabaron. Una que no se pueda quitar no detiene a las demás.
    func quitarDeLaLista(_ descargas: [Descarga]) async {
        avisoTransferencia = nil
        for descarga in descargas {
            do {
                try await cliente.quitarDescarga(id: descarga.id)
            } catch {
                avisoTransferencia = Self.texto(error)
            }
        }
        await refrescarColaSilenciosa()
    }

    /// Cancela una fila de la cola. La vista pide la confirmación antes de llamar.
    public func cancelarEnCola(_ descarga: Descarga) async {
        await acciones.unaVez(Self.claveCancelar(descarga.id)) {
            avisoTransferencia = nil
            do {
                try await cliente.cancelarDescargaDeCola(id: descarga.id)
                await refrescarColaSilenciosa()
            } catch {
                avisoTransferencia = Self.texto(error)
            }
        }
    }
}
