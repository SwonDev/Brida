//
//  MarcasDeTurno.swift — un texto ajeno no puede abrir un turno en el modelo
//
//  Una plantilla de chat separa los turnos con marcas (`<|im_start|>`, `[INST]`, `</s>`…) que el tokenizador
//  reconoce dentro de cualquier texto: si una página o un documento las lleva, lo que sigue se lee como un
//  mensaje de sistema. Aquí pierden su forma y siguen siendo legibles. Es la misma regla que
//  `backend/gestor_modelos/texto_ajeno.py`, donde está explicada: si cambia una, cambia la otra.
//

import Foundation

public nonisolated enum MarcasDeTurno {
    /// Cada carácter se cambia por otro: el texto no crece ni se mueve. Se compara por escalar, como el tokenizador:
    /// por grafema, un acento combinante pegado a `>` lo convierte en otro carácter y la marca pasaría entera.
    public static func quitar(_ texto: String) -> String {
        var salida = texto
        for angulo in [
            /<(\/?[|｜][^\s<>][^<>\n]*)>/,
            /<(\/?\w+[|｜])>/,
            /<(<\/?SYS>|\/?(?:s|think|thinking|tool_\w+|function_call|seed:\w+|minimax:\w+)|bos|eos|pad|unk|mask|cls|sep|(?:function|parameter)=[^<>\n]*|(?:start|end|begin)_of_\w+|(?:image|audio|video)_soft_token|tts_\w+|SPECIAL_\d+|unused\d+|extra_id_\d+|reserved_\w+)>/,
        ] {
            salida = salida.replacing(angulo.matchingSemantics(.unicodeScalar)) { "‹\($0.1)›" }
        }
        return salida
            .replacing(
                /\[(\/?(?:INST|SYSTEM_PROMPT|AVAILABLE_TOOLS|TOOL_CALLS|TOOL_CONTENT|TOOL_RESULTS|ARGS|CALL_ID|THINK|MODEL_SETTINGS|PREFIX|MIDDLE|SUFFIX|AUDIO|BEGIN_AUDIO|TRANSCRIBE|IMG|IMG_BREAK|IMG_END|[gs]?MASK|CLS|SEP|PAD|UNK|BOS|EOS|@BOS@|unused\d+|toxicity=\d))\]/
                    .matchingSemantics(.unicodeScalar)) { "(\($0.1))" }
            .replacing(/\](~b)\]/.matchingSemantics(.unicodeScalar)) { ")\($0.1))" }
            .replacing(/\](~!b|![pd]~)\[/.matchingSemantics(.unicodeScalar)) { ")\($0.1)(" }
            .replacing(/\[(e~)\[/.matchingSemantics(.unicodeScalar)) { "(\($0.1)(" }
            .replacing(/\]<\]([^\[\]<>\n]*)\[>\[/.matchingSemantics(.unicodeScalar)) { "]‹]\($0.1)[›[" }
    }
}
