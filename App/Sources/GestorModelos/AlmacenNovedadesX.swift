//
//  AlmacenNovedadesX.swift — lectura de `motores-descubrir` del panel «Lo que se
//  comenta»
//
//  Estado propio del panel. La fase inicial es `.inicial`, NO «cargando»: la
//  guardia contra lecturas solapadas solo se activa mientras hay una lectura en
//  vuelo, de modo que el primer `cargar()` al aparecer la vista siempre entra.
//  (El defecto original nacía en `cargando = true` con `guard !cargando`, así
//  que la primera lectura nunca se ejecutaba y el esqueleto era permanente.)
//
//  Un fallo deja el motivo visible y permite reintentar; una lista vacía se dice
//  «vacío», nunca «error». El texto del backend se conserva tal cual.
//

import Foundation
import GestorModelosCore
import Observation

enum FaseNovedadesX: Sendable, Equatable {
    case inicial
    case cargando
    case listo
    case vacio
    /// No hay con qué leer X ahora. No es un fallo: guardar publicaciones no lo necesita.
    case sinLector(String)
    case error(String)
}

@Observable
@MainActor
final class AlmacenNovedadesX {
    private let cliente: BackendCliente
    private(set) var fase: FaseNovedadesX = .inicial
    private(set) var respuesta: RespuestaNovedadesX?

    init(cliente: BackendCliente = BackendCliente()) { self.cliente = cliente }

    /// Brida cerrada, sin sesión de X, o X pidiendo un descanso: se arregla sin tocar nada aquí.
    private static let esperan: Set<String> = ["no_disponible", "requiere_sesion", "limite"]

    /// Solo hay una lectura en curso; el estado inicial no bloquea la primera.
    var cargando: Bool { fase == .cargando }

    func cargar() async {
        guard !cargando else { return }
        fase = .cargando
        do {
            let datos = try await cliente.novedadesX()
            respuesta = datos
            // Lo recogido antes se enseña aunque la última lectura no haya podido hacerse.
            if Self.esperan.contains(datos.estado) {
                fase = datos.items.isEmpty ? .sinLector(Self.causa(datos)) : .listo
            } else if !["ok", "vacia", "sin_datos"].contains(datos.estado) {
                fase = .error(Self.causa(datos))
            } else if datos.items.isEmpty {
                fase = .vacio
            } else {
                fase = .listo
            }
        } catch {
            // Un fallo no deja datos anteriores como si fueran la última lectura.
            respuesta = nil
            fase = .error(Self.texto(error))
        }
    }

    /// Mensaje del backend tal cual, nunca inventado.
    static func causa(_ resp: RespuestaNovedadesX) -> String {
        if case let .fallo(codigo, mensaje) = resp.error, !mensaje.isEmpty {
            if esperan.contains(codigo) { return mensaje }
            return TextosZona02a.t("zona02a.almacennovedadesxswift.001", String(describing: (resp.estado)), String(describing: (mensaje)))
        }
        if let primerError = resp.errores.first {
            if esperan.contains(resp.estado) { return primerError }
            return TextosZona02a.t("zona02a.almacennovedadesxswift.002", String(describing: (resp.estado)), String(describing: (primerError)))
        }
        return resp.estado
    }

    static func texto(_ error: Error) -> String {
        ErrorLegible.causa(error, respaldo: TextosZona02a.t("zona02a.almacennovedadesxswift.003"))
    }
}
