//
//  InstantaneaListaBlanca.swift — DTO por campo de lo que la instantánea puede guardar
//
//  La instantánea no codifica tipos del contrato del backend: cada sección tiene un DTO
//  con solo los campos que la vista necesita. Así las rutas (`log`, `socket`,
//  `pid_archivo`), las líneas de comando (`SueltoSnapshot.orden`), `baseUrl` y los textos
//  libres de perfiles no tienen dónde entrar: no existen en el DTO.
//

import Foundation
import GestorModelosCore

/// Una instancia de harness tal como la pinta Harnesses. Sin rutas ni PID.
nonisolated struct InstantaneaHarnessDTO: Codable, Equatable, Sendable {
    let id: String
    let backend: String?
    let puerto: Int?
    let estado: EstadoInstancia
    let modelo: String?
    let trabajando: Bool?
    let slotsActivos: Int?
    let conexiones: Int?
    let ultimaActividad: String?
    let ultimoModelo: String?
    let actividadFuente: String?

    /// Las claves son las del contrato para poder reconstruir `InstanciaHarness`
    /// sin caminos ni líneas de comando.
    private enum CodingKeys: String, CodingKey {
        case id, backend, puerto, estado, modelo, trabajando, conexiones
        case slotsActivos = "slots_activos"
        case ultimaActividad = "ultima_actividad"
        case ultimoModelo = "ultimo_modelo"
        case actividadFuente = "actividad_fuente"
    }

    init(_ instancia: InstanciaHarness) {
        id = instancia.id
        backend = instancia.backend
        puerto = instancia.puerto
        estado = instancia.estado
        modelo = instancia.modelo
        trabajando = instancia.trabajando
        slotsActivos = instancia.slotsActivos
        conexiones = instancia.conexiones
        ultimaActividad = instancia.ultimaActividad
        ultimoModelo = instancia.ultimoModelo
        actividadFuente = instancia.actividadFuente
    }

    /// Claves que el contrato de `InstanciaHarness` declara presentes aunque sean `null`
    /// (`Requerido`). La codificación sintetizada omite las opcionales en `nil`, así que se
    /// reponen como `null`. PID, socket, log y rutas nunca se guardan: salen `null` siempre.
    private static let clavesRequeridasNulas = [
        "backend", "puerto", "pid", "pid_archivo", "socket", "log", "modelo", "trabajando",
        "slots_activos", "conexiones", "registro_mtime", "ultima_actividad",
    ]

    /// JSON con las claves del contrato, sin `log`, `socket` ni `pid_archivo` (van como `null`).
    var json: [String: Any] {
        guard let datos = try? JSONEncoder().encode(self),
              var objeto = try? JSONSerialization.jsonObject(with: datos) as? [String: Any]
        else { return [:] }
        for clave in Self.clavesRequeridasNulas where objeto[clave] == nil {
            objeto[clave] = NSNull()
        }
        return objeto
    }

    func instancia() -> InstanciaHarness? {
        guard let datos = try? JSONSerialization.data(withJSONObject: json) else { return nil }
        return try? JSONDecoder().decode(InstanciaHarness.self, from: datos)
    }
}
