//
//  AlmacenApp+Capacidad.swift — lecturas de `capacidad` bajo demanda y acotadas a
//  vistas visibles.
//

import Foundation
import GestorModelosCore

extension AlmacenApp {
    /// Registra una superficie visible; cada ventana entrega su propio token.
    func abrirVistaCapacidad(_ token: UUID) {
        vistasCapacidad.insert(token)
    }

    /// Al cerrar la última superficie se cancela cualquier lectura en curso.
    func cerrarVistaCapacidad(_ token: UUID) {
        vistasCapacidad.remove(token)
        guard vistasCapacidad.isEmpty else { return }
        generacionCapacidad += 1
        tareaCapacidad?.cancel()
        tareaCapacidad = nil
        reservaCapacidadLeida = nil
        if capacidad.fase == .cargando {
            capacidad.fase = capacidad.valor == nil ? .error(TextosZona02a.t("zona02a.almacenappcapacidadswift.001")) : .obsoleto
        }
    }

    /// Lee una vez al entrar, actualizar manualmente, cambiar la reserva o
    /// recibir un evento de carga/liberación. No mantiene temporizadores.
    public func cargarCapacidad(reserva: ReservaCapacidad? = nil) async {
        await cargarCapacidad(reserva: reserva, conLoReciente: false)
    }

    /// Lo que cabe ahora, sin medirlo otra vez si alguien acaba de hacerlo: es la consulta más lenta del servicio.
    func capacidadDeAhora() async throws -> RespuestaCapacidad {
        try await capacidadReciente.deAhora { [cliente] in try await cliente.capacidad() }
    }

    func cargarCapacidad(reserva: ReservaCapacidad? = nil, conLoReciente: Bool) async {
        guard !vistasCapacidad.isEmpty else { return }
        if let actual = tareaCapacidad, reservaCapacidadLeida == reserva {
            await actual.value
            return
        }
        tareaCapacidad?.cancel()
        generacionCapacidad += 1
        let generacion = generacionCapacidad
        reservaCapacidadLeida = reserva
        capacidad.fase = .cargando
        capacidad.detalle = nil
        if !conLoReciente { capacidadReciente.olvidar() }
        let cliente = self.cliente
        let tarea = Task { @MainActor [weak self] in
            do {
                let respuesta: RespuestaCapacidad
                if reserva == nil, let self {
                    respuesta = try await self.capacidadDeAhora()
                } else {
                    respuesta = try await cliente.capacidad(reserva: reserva)
                }
                guard let self, self.generacionCapacidad == generacion,
                      !Task.isCancelled, !self.vistasCapacidad.isEmpty else { return }
                self.registrarLectura()
                self.capacidad.valor = respuesta
                self.capacidad.marca = MarcaFrescura.desde(
                    texto: respuesta.capturado, fuente: "modelos-control capacidad", tipo: .lecturaViva)
                self.capacidad.fase = .listo
            } catch {
                guard let self, self.generacionCapacidad == generacion,
                      !Task.isCancelled, !self.vistasCapacidad.isEmpty else { return }
                self.capacidad.detalle = ErrorLegible.detalleTecnico(error)
                self.capacidad.fase = self.capacidad.valor == nil ? .error(Self.texto(error)) : .obsoleto
            }
        }
        tareaCapacidad = tarea
        await tarea.value
        if generacionCapacidad == generacion {
            tareaCapacidad = nil
        }
    }

    /// Las acciones de modelo marcan un cambio y refrescan solo si capacidad
    /// está visible; al volver a abrirla se leerá de nuevo.
    public func cambioMemoriaPorEvento() async {
        guard !vistasCapacidad.isEmpty else { return }
        await cargarCapacidad(reserva: reservaCapacidadLeida)
    }

    /// Memoria de la máquina para el encaje de un modelo del catálogo: usa la
    /// lectura vigente de Capacidad o hace una sola lectura local. No abre la
    /// sección, no toca `vistasCapacidad` y no pisa su estado visible.
    public func leerMemoriaParaEncaje() async -> MemoriaCapacidad? {
        if let memoria = capacidad.valor?.memoria { return memoria }
        guard let respuesta = try? await cliente.capacidad() else { return nil }
        registrarLectura()
        return respuesta.memoria
    }
}
