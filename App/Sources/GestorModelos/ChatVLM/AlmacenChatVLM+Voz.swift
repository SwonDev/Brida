//
//  AlmacenChatVLM+Voz.swift — lo que la voz del Asistente usa del chat
//

import Foundation
import GestorModelosCore

extension AlmacenChatVLM: ChatParaVoz {
    /// Entra por el mismo sitio que lo escrito. Lo que hubiera a medias en el cuadro se queda donde estaba.
    func enviarDicho(_ dicho: String) async {
        let borrador = texto
        loDicho = dicho.trimmingCharacters(in: .whitespacesAndNewlines)
        texto = dicho
        await enviar()
        // Si no se ha podido enviar, sigue en el cuadro: lo dicho no se pierde.
        if texto.isEmpty { texto = borrador }
    }

    var consultas: Int { herramientasEnCurso.count }
    var conHerramientasDeBrida: Bool { harness == .omp }
    var nombreDelModelo: String? { modelo.map { NombreModelo.presentable($0) } }

    /// Cambia quién contesta sin tocar la conversación ni el modelo elegido: es otra sesión con las mismas herramientas, permisos e
    /// historial. Al volver, la siguiente respuesta es otra vez del modelo de siempre.
    func contestar(con modelo: ModeloDeVoz?) async {
        guard modelo != modeloDeVoz else { return }
        modeloDeVoz = modelo
        guard let modelo else { return }
        await prepararHerramientas(yaMismo: true)
        await herramientasDeVozListas(modelo)
    }

    /// Sin conversación que mirar, se supone lo peor.
    var haLeidoTextoAjeno: Bool { conversacionActiva.map(haLeidoDeFuera) ?? true }

    var ultimoResultado: String? {
        switch estado {
        case let .error(motivo), let .denegado(motivo), let .aplazado(motivo): return motivo.texto
        default: break
        }
        // Hay que elegir algo que solo se puede ver: qué modelo se apaga, o qué se va a buscar en Internet.
        if confirmacionServicioPendiente != nil || preguntaInternet != nil { return TextosZona02a.t("voz.asistente.mira-pantalla") }
        guard let ultimo = conversacionActiva?.mensajes.last(where: \.visibleEnChat), ultimo.rol == .modelo else { return nil }
        return ultimo.texto
    }

    /// Nombres propios que un dictado no espera oír: los de los modelos instalados y los de los programas que nombra Brida.
    var nombresQuePuedeOir: [String] {
        ["Brida", "ComfyUI", "FFmpeg", "MLX", "llama.cpp", "LoRA", "Hugging Face", "Civitai", "OpenCode", "harness", "prompt", "runtime"]
            + modelosValidos().map { NombreModelo.presentable($0) }
    }
}
