//
//  TituloChatVLM.swift — el título de una conversación, escrito por el mismo modelo que ha contestado
//

import Foundation
import GestorModelosCore

struct PeticionTituloChat: Sendable, Equatable {
    let modelo: String
    /// Ha contestado el servidor de modelos común, no el servicio de conversar.
    let conHerramientas: Bool
    let pregunta: String
    let respuesta: String
}

typealias GeneradorTituloChat = @MainActor (PeticionTituloChat) async throws -> String

nonisolated enum TituloChat {
    static let plazo = Duration.seconds(30)
    private static let letras = 60
    /// Holgado: algún modelo piensa antes aunque se le pida que no.
    private static let tokens = 400

    /// Al modelo de la respuesta, que ya está en la memoria. Sin herramientas ni sesión, y siempre dentro de este Mac.
    @MainActor
    static func pedir(_ peticion: PeticionTituloChat, endpoint: String?) async throws -> String {
        let indicacion = TextosZona02a.t("chat.titulo.indicacion", String(peticion.pregunta.prefix(1_500)), String(peticion.respuesta.prefix(800)))
        let eventos: AsyncThrowingStream<EventoChatVLM, Error>
        if peticion.conHerramientas {
            guard let endpoint else { throw ErrorComparacion.urlNoPermitida }
            eventos = ClienteGatewayComparacion(baseURL: endpoint).transmitir(SolicitudColumnaComparacion(
                modeloId: peticion.modelo, prompt: indicacion,
                parametros: ParametrosEfectivosComparacion(temperatura: 0.3, topP: 1, maxTokens: tokens, sistema: ""),
                sinRazonar: true))
        } else {
            eventos = TransporteModeloDirectoVLM().responder(SolicitudChatVLM(
                mensajes: [MensajeSolicitudVLM(rol: .usuario, texto: indicacion)], maxTokens: tokens, razonamiento: .off, temperatura: 0.3))
        }
        let lectura = Task {
            var texto = ""
            for try await evento in eventos {
                switch evento {
                case let .texto(trozo): texto += trozo
                case let .fin(fin): texto = fin.texto ?? texto
                case let .error(mensaje): throw ErrorChatVLM.detalle(mensaje)
                default: break
                }
            }
            return texto
        }
        let limite = Task {
            try await Task.sleep(for: plazo)
            lectura.cancel()
        }
        defer { limite.cancel() }
        return try await withTaskCancellationHandler { try await lectura.value } onCancel: { lectura.cancel() }
    }

    /// Una línea corta y sin adornos, o nada si lo que ha escrito no vale de título.
    static func limpio(_ escrito: String) -> String? {
        let sinPensar = escrito.replacing(/<think>.*?(<\/think>|$)/.dotMatchesNewlines(), with: "")
        guard let linea = sinPensar.split(whereSeparator: \.isNewline).lazy
            .map({ $0.trimmingCharacters(in: .whitespaces) }).first(where: { !$0.isEmpty }) else { return nil }
        let sinRotulo = linea.replacing(/^(?i:título|titulo|title|标题)\s*[:：]\s*/, with: "")
        let adornos = CharacterSet(charactersIn: "\"'“”‘’`*#_.。 ").union(.controlCharacters)
            .union(CharacterSet([Unicode.Scalar(0xAB as UInt8), Unicode.Scalar(0xBB as UInt8)]))
        let titulo = sinRotulo.trimmingCharacters(in: adornos)
        // Un párrafo no es un título: es que ha contestado otra vez.
        guard titulo.count >= 2, titulo.count <= letras else { return nil }
        return titulo
    }
}

extension ConversacionVLM {
    /// La primera pregunta con su respuesta entera, si la conversación no ha pasado de ahí.
    var primerIntercambio: (pregunta: MensajeConversacionVLM, respuesta: MensajeConversacionVLM)? {
        let visibles = mensajes.filter(\.visibleEnChat)
        guard visibles.count == 2, mensajes.count == 2, visibles[0].rol == .usuario, visibles[1].rol == .modelo, visibles[0].versiones == nil,
              visibles[1].versiones == nil, !visibles[0].texto.isEmpty, !visibles[1].texto.isEmpty, !visibles[1].detenido else { return nil }
        return (visibles[0], visibles[1])
    }
}
