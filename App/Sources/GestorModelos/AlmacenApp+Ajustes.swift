//
//  AlmacenApp+Ajustes.swift — retención y Prometheus solo archivo
//
//  Las mutaciones de retención llegan al Runner solo con una confirmación
//  ligada a modelo, campo y valor visibles. Prometheus nunca emite la forma
//  `http`: la app solo puede activar la exportación a archivo.
//

import Foundation
import GestorModelosCore

extension AlmacenApp {
    /// Lectura de la política vigente; nunca cambia un ajuste al abrir.
    public func cargarRetencion() async {
        if retencion.valor == nil { retencion.fase = .cargando }
        do {
            let valor = try await cliente.retencion()
            registrarLectura()
            retencion.valor = valor
            retencion.fase = .listo
        } catch {
            retencion.fase = .error(Self.texto(error))
        }
    }

    /// Escribe un campo de un modelo, siempre tras confirmación explícita.
    /// Devuelve `true` solo si el backend aceptó el cambio: la hoja de
    /// confirmación se queda abierta con el motivo cuando falla.
    @discardableResult
    public func aplicarRetencion(
        modelo: String, campo: CambioRetencion.Campo, valor: String
    ) async -> Bool {
        guard let cambio = CambioRetencion(modelo: modelo, campo: campo.rawValue, valor: valor) else {
            retencion.detalle = TextosZona02a.t("zona02a.almacenappajustest61swift.001")
            return false
        }
        retencion.detalle = nil
        let confirmacion = ConfirmacionMutacion(objetivo: modelo, valores: [campo.rawValue, valor])
        do {
            _ = try await cliente.cambiarRetencion(cambio, confirmacion: confirmacion)
            registrarLectura()
            await cargarRetencion()
            return true
        } catch {
            retencion.detalle = Self.texto(error)
            return false
        }
    }

    /// Estado de exportación a archivo. HTTP se muestra, nunca se activa.
    public func cargarPrometheus() async {
        if prometheus.valor == nil { prometheus.fase = .cargando }
        do {
            let valor = try await cliente.estadoPrometheus()
            registrarLectura()
            prometheus.valor = valor
            prometheus.fase = .listo
        } catch {
            prometheus.fase = .error(Self.texto(error))
        }
    }

    public func activarPrometheusArchivo(_ activar: Bool) async {
        do {
            let valor = try await cliente.prometheusArchivo(activar: activar)
            registrarLectura()
            prometheus.valor = valor
            prometheus.fase = .listo
        } catch {
            prometheus.detalle = Self.texto(error)
        }
    }
}
