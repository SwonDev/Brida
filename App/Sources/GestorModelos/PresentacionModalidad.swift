//
//  PresentacionModalidad.swift — etiqueta visible de cada modalidad
//
//  Única traducción de la clave que publica el backend («audio_voz»,
//  «multimodal»…) a la etiqueta de la tabla de modalidades de DESIGN.md.
//  La app nunca deduce la modalidad: si falta, dice «Sin clasificar».
//

import Foundation
import GestorModelosCore

/// Taxonomía común de modalidad, ordenada para filtros y presentaciones.
/// Los alias solo se usan para leer contratos; el valor bruto nunca se inventa.
enum ModalidadBrida: String, CaseIterable, Identifiable, Sendable {
    case texto
    case codigo
    case imagen
    case video
    case audioVoz = "audio_voz"
    case audio
    case musica
    case sfx
    case vector
    case embeddings
    case multimodal
    case tresD = "3d"
    case otro

    var id: String { rawValue }

    var titulo: String {
        switch self {
        case .texto: TextosZona02b.texto("zona02b.presentacionmodalidadswift.001")
        case .codigo: TextosZona02b.texto("zona02b.presentacionmodalidadswift.002")
        case .imagen: TextosZona02b.texto("zona02b.presentacionmodalidadswift.003")
        case .video: TextosZona02b.texto("zona02b.presentacionmodalidadswift.004")
        case .audioVoz: TextosZona02b.texto("zona02b.presentacionmodalidadswift.005")
        case .audio: TextosBrida.texto("modalidad.audio", respaldo: "Audio")
        case .musica: TextosZona02b.texto("zona02b.presentacionmodalidadswift.006")
        case .sfx: TextosZona02b.texto("zona02b.modalidad.sfx")
        case .vector: TextosBrida.texto("modalidad.vectorial", respaldo: "Vectorial")
        case .embeddings: TextosZona02b.texto("zona02b.presentacionmodalidadswift.007")
        case .multimodal: TextosZona02b.texto("zona02b.presentacionmodalidadswift.008")
        case .tresD: "3D"
        case .otro: TextosZona02b.texto("zona02b.presentacionmodalidadswift.009")
        }
    }

    /// Índice estable de la taxonomía; no depende del orden de llegada del backend.
    var orden: Int { Self.allCases.firstIndex(of: self) ?? Self.allCases.count }

    /// Cada modalidad reutiliza un icono pixel distinto del catálogo Brida.
    var icono: IconoBrida {
        switch self {
        case .texto: .modalidadTexto
        case .codigo: .modalidadCodigo
        case .imagen: .generarImagen
        case .video: .generarVideo
        case .audioVoz: .generarVoz
        case .audio: .modalidadAudio
        case .musica: .generarMusica
        case .sfx: .generarSFX
        case .vector: .modalidadVector
        case .embeddings: .modalidadEmbeddings
        case .multimodal: .modalidadMultimodal
        case .tresD: .generar3D
        case .otro: .modeloGenerico
        }
    }

    /// Devuelve una categoría solo ante una clave conocida; no deduce por el nombre del modelo.
    static func desdeClave(_ clave: String?) -> Self? {
        guard let clave = clave?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !clave.isEmpty else { return nil }
        return switch clave {
        case "texto", "text", "text-generation", "chat": .texto
        case "codigo", "código", "code", "code-generation": .codigo
        case "imagen", "image": .imagen
        case "video", "vídeo": .video
        case "audio_voz", "voz", "voice", "audio/voice": .audioVoz
        case "audio": .audio
        case "musica", "música", "music": .musica
        case "sfx", "sound_effect", "sound-effects": .sfx
        case "vector", "vectorial", "svg": .vector
        case "embeddings": .embeddings
        case "multimodal", "image-text-to-text": .multimodal
        case "3d": .tresD
        case "otro", "other": .otro
        default: nil
        }
    }

    /// Un filtro vacío acepta todos los datos; claves desconocidas no se cuentan como «Otro».
    static func coincide(clave: String?, con filtro: Self?) -> Bool {
        guard let filtro else { return true }
        return desdeClave(clave) == filtro
    }

    /// Un registro coincide si declara la modalidad al menos una vez.
    static func coincide(claves: [String?], con filtro: Self?) -> Bool {
        guard let filtro else { return true }
        return claves.contains { desdeClave($0) == filtro }
    }

    /// Cuenta registros por modalidad, no alias; incluye ceros y orden estable.
    static func recuentos(_ registros: [[String?]]) -> [Self: Int] {
        var resultado = Dictionary(uniqueKeysWithValues: allCases.map { ($0, 0) })
        for claves in registros {
            for modalidad in Set(claves.compactMap(desdeClave)) {
                resultado[modalidad, default: 0] += 1
            }
        }
        return resultado
    }
}

enum PresentacionModalidad {
    /// Se calcula en cada lectura: guardada, se quedaría en el idioma con el que arrancó la app.
    static var sinClasificar: String { TextosZona02b.texto("zona02b.presentacionmodalidadswift.010") }

    /// Todo lo que entiende o produce un modelo: «Texto · Imagen». «Multimodal» no dice qué ve la
    /// persona, así que se nombra lo que añade; `vision` cubre al catálogo que solo declara esa marca.
    static func titulo(claves: [String?], vision: Bool = false) -> String {
        var modalidades = claves.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let multimodal = modalidades.contains { ModalidadBrida.desdeClave($0) == .multimodal }
        modalidades.removeAll { ModalidadBrida.desdeClave($0) == .multimodal }
        if multimodal, modalidades.isEmpty { modalidades = [ModalidadBrida.texto.rawValue] }
        guard !modalidades.isEmpty else { return sinClasificar }
        if multimodal || vision { modalidades.append(ModalidadBrida.imagen.rawValue) }
        var titulos: [String] = []
        for titulo in modalidades.map({ Self.titulo($0) }) where !titulos.contains(titulo) { titulos.append(titulo) }
        return titulos.joined(separator: " · ")
    }

    static func titulo(_ clave: String?) -> String {
        guard let clave = clave?.trimmingCharacters(in: .whitespacesAndNewlines), !clave.isEmpty else {
            return sinClasificar
        }
        if let modalidad = ModalidadBrida.desdeClave(clave) { return modalidad.titulo }
        if clave.lowercased() == "decision" { return TextosZona02b.texto("zona02b.presentacionmodalidadswift.011") }
        // Las categorías especializadas y futuras siguen siendo legibles sin absorberlas en «Otro».
        let texto = clave.replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")
        return texto.prefix(1).uppercased() + texto.dropFirst()
    }
}
