//
//  EntradaImagenEstudio.swift — entradas de `generar`
//
//  La app solo elige el rol que declara la plantilla y una ruta bajo
//  `generaciones/entradas`. El backend vuelve a comprobar firma, sha256,
//  realpath y tamaño. Nada se escribe fuera de la biblioteca.
//

import AppKit
import Foundation
import GestorModelosCore

nonisolated enum RolEntradaEstudio: String, Sendable {
    case imagen, mascara
}

/// Imagen de entrada ya validada y, si venía de fuera, copiada a la biblioteca.
nonisolated struct EntradaImagenEstudio: Identifiable, Equatable, Sendable {
    let id: String
    let ruta: String
    let nombre: String
    let bytes: Int
    let mime: String
    let desdeGaleria: Bool
    /// Solo en un fotograma extraído de un vídeo.
    var origen: OrigenContinuacionVideo? = nil
}

enum EntradaEstudioError: LocalizedError, Sendable {
    case medidaInvalida, sinImagen, sinDestino
    case archivoFueraDeRaiz, archivoNoRegular, demasiadoGrande, firmaNoReconocida
    case sinAlmacenamiento, noCopiado

    var errorDescription: String? {
        switch self {
        case .medidaInvalida: TextosZona02a.t("zona02a.entradaimagenestudioswift.001")
        case .sinImagen, .sinDestino: TextosZona02a.t("zona02a.entradaimagenestudioswift.002")
        case .archivoFueraDeRaiz: TextosZona02a.t("zona02a.entradaimagenestudioswift.003")
        case .archivoNoRegular: TextosZona02a.t("zona02a.entradaimagenestudioswift.004")
        case .demasiadoGrande: TextosZona02a.t("zona02a.entradaimagenestudioswift.005")
        case .firmaNoReconocida: TextosZona02a.t("zona02a.entradaimagenestudioswift.006")
        case .sinAlmacenamiento: TextosZona02a.t("zona02a.entradaimagenestudioswift.007", String(describing: (NombreAlmacenamiento.actual.alInicio)))
        case .noCopiado: TextosZona02a.t("zona02a.entradaimagenestudioswift.008", String(describing: (NombreAlmacenamiento.actual.a)))
        }
    }
}

/// Comprobaciones puras sobre los primeros bytes del archivo: el tipo real,
/// nunca la extensión del nombre.
nonisolated enum FirmaImagenEntrada {
    static func mime(_ cabecera: Data) -> String? {
        let b = [UInt8](cabecera.prefix(12))
        if b.count >= 8, b[0] == 0x89, b[1] == 0x50, b[2] == 0x4E, b[3] == 0x47 { return "image/png" }
        if b.count >= 3, b[0] == 0xFF, b[1] == 0xD8, b[2] == 0xFF { return "image/jpeg" }
        if b.count >= 12, b[0] == 0x52, b[1] == 0x49, b[2] == 0x46, b[3] == 0x46,
           b[8] == 0x57, b[9] == 0x45, b[10] == 0x42, b[11] == 0x50 { return "image/webp" }
        return nil
    }

    static func extensionValida(_ url: URL) -> Bool {
        ["png", "jpg", "jpeg", "webp"].contains(url.pathExtension.lowercased())
    }

    /// Audio de entrada para covers: WAV, FLAC o MP3 por firma, nunca por nombre.
    static func mimeAudio(_ cabecera: Data) -> String? {
        let b = [UInt8](cabecera.prefix(12))
        if b.count >= 12, String(decoding: b.prefix(4), as: UTF8.self) == "RIFF",
           String(decoding: b[8..<12], as: UTF8.self) == "WAVE" { return "audio/wav" }
        if b.count >= 4, String(decoding: b.prefix(4), as: UTF8.self) == "fLaC" { return "audio/flac" }
        if b.count >= 3, b[0] == 0xFF, b[1] == 0xFB || b[1] == 0xF3 || b[1] == 0xF2 { return "audio/mpeg" }
        return nil
    }

    static func extensionAudioValida(_ url: URL) -> Bool {
        ["wav", "flac", "mp3"].contains(url.pathExtension.lowercased())
    }
}
