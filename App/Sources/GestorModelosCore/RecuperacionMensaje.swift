//
//  RecuperacionMensaje.swift — borradores de mensaje y nombres de modalidad.
//
//  Un borrador de mensaje es el texto que la persona escribe y aún no envía en el
//  Asistente o en el chat. Se guarda como un JSON pequeño y se valida al leer: un
//  archivo que no cumple la forma se descarta, nunca se resucita.
//

import Foundation

/// Compositor que guarda un borrador de mensaje.
public enum CompositorMensaje: String, Codable, Sendable, CaseIterable {
    case asistente, chat
    /// Los del Estudio que no guarda la cola ni la instantánea de su sesión.
    case estudioTexto = "estudio-texto", estudioVoz = "estudio-voz", estudioPiezas = "estudio-piezas"
}

public enum ModalidadRecuperacion {
    /// Nombre visible, con tildes, de una modalidad guardada.
    public static func nombre(_ modalidad: String) -> String {
        switch modalidad {
        case "imagen": TextosZona02e.t("core.presentacion-artefacto.imagen")
        case "video": TextosZona02e.t("core.presentacion-artefacto.video")
        case "musica": TextosZona02e.t("core.presentacion-artefacto.musica")
        case CompositorMensaje.asistente.rawValue: TextosZona02e.t("core.recuperacion-mensaje.asistente")
        case CompositorMensaje.chat.rawValue: "Chat"
        case CompositorMensaje.estudioTexto.rawValue: TextosZona02e.t("core.recuperacion-mensaje.texto")
        case CompositorMensaje.estudioVoz.rawValue: TextosZona02e.t("core.recuperacion-mensaje.voz")
        case CompositorMensaje.estudioPiezas.rawValue: "3D"
        default: modalidad
        }
    }
}

/// Texto de un mensaje sin enviar, tal como se guardó.
public struct BorradorMensajeRecuperacion: Codable, Equatable, Sendable {
    public static let versionActual = 1
    public static let longitudMaxima = 8_000

    public let version: Int
    public let compositor: CompositorMensaje
    public let texto: String
    public let guardadoEn: Date

    public init(compositor: CompositorMensaje, texto: String, guardadoEn: Date = Date()) {
        version = Self.versionActual
        self.compositor = compositor
        self.texto = texto
        self.guardadoEn = guardadoEn
    }

    /// Solo un borrador de la versión actual, con texto y dentro del límite de envío.
    public var esValido: Bool {
        version == Self.versionActual
            && !texto.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && texto.count <= Self.longitudMaxima
    }
}
