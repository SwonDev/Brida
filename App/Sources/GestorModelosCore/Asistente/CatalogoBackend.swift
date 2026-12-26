//
//  CatalogoBackend.swift — lector tipado del catálogo de operaciones del backend (VISION §6.1)
//
//  El catálogo es la única fuente de verdad y lo publica el backend (`modelos-control operaciones
//  --json`). Este tipo decodifica su contrato para que la app pueda leerlo con tipos; la UI y la
//  barra lo consumen de forma plena en la fase siguiente de la UI. Los esquemas de entrada/salida
//  se ignoran al decodificar: solo se declaran las claves que la app usa hoy. La superficie de UI
//  sí se decodifica: es el contrato que la app y el MCP cruzan contra sus propias fuentes
//  (las pruebas de paridad fallan en ambos sentidos si divergen).
//

import Foundation

/// Una operación del catálogo del backend, con su contrato de superficie.
public struct OperacionBackend: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var version: Int
    public var errors: [String]
    public var risk: String
    public var progress: String
    public var reversibility: String
    public var owner: String
    /// Orden del CLI que la ejecuta; solo las operaciones del backend la tienen.
    public var ordenCLI: [String]?

    enum CodingKeys: String, CodingKey {
        case id, version, errors, risk, progress, reversibility, owner
        case ordenCLI = "orden_cli"
    }
}

/// La superficie de la interfaz que publica el backend: secciones, pestañas, filtros y
/// comandos de paleta. Deriva de las fuentes de la app (`Seccion.todas`, los enums de pestañas
/// de cada sección y `ComandosBrida`); las pruebas de paridad la cruzan contra esas fuentes.
public struct SuperficieBackend: Codable, Sendable, Equatable {
    /// Identificador → título de cada sección navegable.
    public var secciones: [String: String]
    /// Nombres anteriores o alternativos de una sección → su identificador.
    public var alias: [String: String]?
    /// Sección → pestañas visibles en esa sección.
    public var pestanas: [String: [String]]
    /// Secciones que aceptan el parámetro de filtro `?q=`.
    public var filtrables: [String]
    /// Comando de paleta → descripción; los que el menú de la app ejecuta sin tocar datos.
    public var comandos: [String: String]
}

/// El contrato completo del catálogo: versión, operaciones y superficie de UI.
public struct CatalogoBackend: Codable, Sendable, Equatable {
    public var versionContrato: Int
    public var operaciones: [OperacionBackend]
    public var superficieUI: SuperficieBackend

    enum CodingKeys: String, CodingKey {
        case versionContrato = "version_contrato"
        case operaciones
        case superficieUI = "superficie_ui"
    }
}