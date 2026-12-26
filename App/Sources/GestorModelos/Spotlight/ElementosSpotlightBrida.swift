//
//  ElementosSpotlightBrida.swift — ítems puros de Spotlight
//
//  Cuatro dominios con el mismo formato: modelo, LoRA, generación y chat. El
//  identificador es el enlace profundo `brida://` completo, de modo que el
//  toque en Spotlight y el borrado usan exactamente la misma clave. Solo se
//  publican metadatos: nunca prompts, mensajes ni rutas de archivo.
//

import CoreSpotlight
import Foundation
import GestorModelosCore
import UniformTypeIdentifiers

nonisolated struct ElementoSpotlightBrida: Equatable, Sendable {
    enum Dominio: String, Sendable, CaseIterable {
        case modelo
        case lora
        case generacion
        case chat

        var identificadorDominio: String { "com.brida.spotlight.\(rawValue)" }
    }

    enum TipoContenido: String, Sendable {
        case item
        case imagen
        case video
        case audio
        case texto

        var utType: UTType {
            switch self {
            case .item: return .item
            case .imagen: return .image
            case .video: return .movie
            case .audio: return .audio
            case .texto: return .text
            }
        }
    }

    let dominio: Dominio
    /// Id real del dominio (job, UUID, id del modelo o de la LoRA).
    let referencia: String
    let titulo: String
    let descripcion: String
    let palabrasClave: [String]
    let tipo: TipoContenido
    let fecha: Date?
    let urlTexto: String

    /// Lo que Spotlight devuelve en `CSSearchableItemActivityIdentifier`.
    var identificador: String { urlTexto }

    /// Atributos que ve el índice del sistema. Sin rutas ni contenido privado.
    var atributos: CSSearchableItemAttributeSet {
        let conjunto = CSSearchableItemAttributeSet(contentType: tipo.utType)
        conjunto.title = titulo
        conjunto.contentDescription = descripcion
        conjunto.identifier = identificador
        conjunto.keywords = Array(Set(palabrasClave.filter { !$0.isEmpty })).sorted()
        if let fecha {
            conjunto.contentModificationDate = fecha
        }
        return conjunto
    }

    func item() -> CSSearchableItem {
        CSSearchableItem(uniqueIdentifier: identificador,
                         domainIdentifier: dominio.identificadorDominio,
                         attributeSet: atributos)
    }

    // MARK: - Identificadores

    nonisolated static func identificadorModelo(_ id: String) -> String {
        "brida://modelo/\(segmento(id))"
    }

    nonisolated static func identificadorLora(_ id: String) -> String {
        "brida://lora/\(segmento(id))"
    }

    nonisolated static func identificadorGeneracion(jobId: String, tipo: String?) -> String {
        let base = "brida://generacion/\(segmento(jobId))"
        guard let tipo = tipoGaleria(tipo) else { return base }
        return base + "?tipo=" + tipo
    }

    nonisolated static func identificadorChat(_ id: UUID) -> String {
        "brida://chat/\(id.uuidString.lowercased())"
    }

    /// Codifica un id opaco como un único segmento de ruta. Las LoRA reales
    /// llevan espacios, barras y arrobas; nada de eso puede quedar crudo.
    nonisolated static func segmento(_ texto: String) -> String {
        let permitidos = CharacterSet(
            charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        return texto.addingPercentEncoding(withAllowedCharacters: permitidos) ?? ""
    }

    // MARK: - Constructores

    /// Modelos del inventario. Título y estado salen de la lectura real.
    nonisolated static func modelos(_ filas: [FilaModelo]) -> [ElementoSpotlightBrida] {
        filas.map { fila in
            let modelo = fila.modelo
            let motor = fila.resumen.motorActual ?? modelo.motor
            var partes = [TextosZona02c.etiquetaModelo(fila.estado)]
            if let motor, !motor.isEmpty {
                partes.append(TextosZona02c.t("spotlight.motor", PlanEstudio.nombreMotor(motor)))
            }
            if let tokS = fila.tokS {
                partes.append("\(numero(tokS)) tok/s")
            }
            let palabras = ["Brida", "modelo", modelo.nombre, fila.id]
                + (motor.map { [$0] } ?? [])
                + fila.modalidades
            return ElementoSpotlightBrida(
                dominio: .modelo,
                referencia: fila.id,
                titulo: NombreModelo.visible(modelo.nombre.isEmpty ? modelo.id : modelo.nombre).nombre,
                descripcion: partes.joined(separator: " · "),
                palabrasClave: palabras,
                tipo: .item,
                fecha: nil,
                urlTexto: identificadorModelo(fila.id))
        }
    }

    /// LoRAs publicadas por el Estudio. Solo las verificadas y de la carpeta `loras`.
    @MainActor
    static func loras(_ respuesta: RespuestaRecursosGenerar?) -> [ElementoSpotlightBrida] {
        guard let respuesta else { return [] }
        return respuesta.recursos.filter { $0.esLoRA && $0.verificado != false }.map { recurso in
            var partes = ["LoRA"]
            if let familia = recurso.familia, !familia.isEmpty { partes.append(TextosZona02c.t("spotlight.familia", familia)) }
            if let base = recurso.base, !base.isEmpty { partes.append(base) }
            if let bytes = recurso.bytes, let texto = AlmacenGaleria.textoBytes(bytes) {
                partes.append(texto)
            }
            let palabras = ["Brida", "LoRA", recurso.nombre, recurso.id]
                + [recurso.familia, recurso.base, recurso.motor].compactMap { $0 }
                + recurso.palabras
            return ElementoSpotlightBrida(
                dominio: .lora,
                referencia: recurso.id,
                titulo: recurso.nombre,
                descripcion: partes.joined(separator: " · "),
                palabrasClave: palabras,
                tipo: .item,
                fecha: nil,
                urlTexto: identificadorLora(recurso.id))
        }
    }

    /// Generaciones con salida visible. Sin prompt: el listado no lo publica.
    @MainActor
    static func generaciones(
        _ elementos: [ElementoGaleria], nombres: [String: String] = [:]
    ) -> [ElementoSpotlightBrida] {
        elementos.filter { !$0.salidas.isEmpty }.map { elemento in
            generacion(elemento, nombres: nombres)
        }
    }

    /// Un solo elemento, también para el desindexado tras borrar.
    @MainActor
    static func generacion(
        _ elemento: ElementoGaleria, nombres: [String: String] = [:]
    ) -> ElementoSpotlightBrida {
        let titulo = TextosGaleria.titulo(
            modeloId: elemento.modelo?.id,
            tipo: elemento.tipo,
            nombreCatalogo: elemento.modelo?.id.flatMap { nombres[$0] })
        var partes = [elemento.etiquetaTipo]
        if let fecha = elemento.terminada ?? elemento.creada ?? elemento.fecha {
            partes.append(FormatoNumeros.fecha(texto: fecha))
        }
        if let motor = elemento.motorId, !motor.isEmpty { partes.append(motor) }
        let palabras = ["Brida", "generación", elemento.tipo, elemento.jobId]
            + [elemento.modelo?.id, elemento.motorId].compactMap { $0 }
        return ElementoSpotlightBrida(
            dominio: .generacion,
            referencia: elemento.jobId,
            titulo: titulo,
            descripcion: partes.joined(separator: " · "),
            palabrasClave: palabras,
            tipo: tipoContenido(elemento.tipo),
            fecha: (elemento.terminada ?? elemento.creada ?? elemento.fecha).flatMap(fechaDeTexto),
            urlTexto: identificadorGeneracion(
                jobId: elemento.jobId,
                tipo: tipoGaleria(elemento.tipo)))
    }

    /// Chats del historial local: título, modelo y fecha. Sin mensajes.
    /// El título automático es el primer mensaje de la persona: solo se
    /// publica el título que escribió a mano; el resto usa uno neutro.
    nonisolated static func chats(_ conversaciones: [ConversacionVLM]) -> [ElementoSpotlightBrida] {
        conversaciones.filter { !$0.mensajes.isEmpty }.map { conversacion in
            let titulo = conversacion.tituloManual ? conversacion.titulo : TextosZona02c.t("spotlight.conversacion-asistente")
            var partes = [TextosZona02c.t("spotlight.chat")]
            if !conversacion.modelo.isEmpty { partes.append(conversacion.modelo) }
            partes.append(fechaCorta(conversacion.actualizada))
            var palabras = ["Brida", "chat", conversacion.modelo]
            if conversacion.tituloManual { palabras.append(conversacion.titulo) }
            return ElementoSpotlightBrida(
                dominio: .chat,
                referencia: conversacion.id.uuidString.lowercased(),
                titulo: titulo,
                descripcion: partes.joined(separator: " · "),
                palabrasClave: palabras,
                tipo: .texto,
                fecha: conversacion.actualizada,
                urlTexto: identificadorChat(conversacion.id))
        }
    }

    // MARK: - Ayudas

    nonisolated private static func tipoContenido(_ tipo: String) -> TipoContenido {
        switch tipo {
        case "imagen": return .imagen
        case "video": return .video
        case "audio_voz", "musica": return .audio
        default: return .item
        }
    }

    /// Normaliza el tipo de la Galería para la query del enlace. «voz» es el
    /// nombre histórico de «audio_voz»; «papelera» nunca es un tipo. Se evita
    /// depender de la vista para que el enlace sea puro.
    nonisolated static func tipoGaleria(_ tipo: String?) -> String? {
        switch tipo {
        case "imagen", "video", "audio_voz", "musica", "3d": return tipo
        case "voz": return "audio_voz"
        default: return nil
        }
    }

    nonisolated private static func numero(_ valor: Double) -> String {
        FormatoNumeros.decimal(valor, fraccion: 0...1)
    }

    nonisolated private static func fechaCorta(_ fecha: Date) -> String {
        FormatoNumeros.fecha(fecha)
    }

    nonisolated private static func fechaDeTexto(_ texto: String) -> Date? { FormatoNumeros.parsearFecha(texto) }
}
